//! The peer's file navigator. The disk thread asks its ops on the same Files as a load.
//! One directory is read a message at a time, through EOF, keeping a bounded sorted page.
//! A request names the generation the user saw: stale rows never name another file.
const std = @import("std");
const core = @import("zlktr_core");
const config = @import("../config.zig");
const files = @import("../files/root.zig");
const lane = @import("lane.zig");
const io = @import("io.zig");

pub const Selection = struct { generation: u32, row: u8 };
pub const Action = union(enum) { root, up, refresh, previous, next, enter: Selection };
pub const Row = struct { name: lane.Name, directory: bool, bytes: u64 };
pub const View = struct {
    generation: u32 = 0,
    state: enum { offline, reading, ready, failed } = .offline,
    path: lane.Name = .{},
    up: bool = false,
    before: bool = false,
    after: bool = false,
    count: u8 = 0,
    rows: [config.browser.entries]Row = undefined,
    fault: ?files.Fault = null,
};

pub const Path = struct {
    bytes: [config.browser.path_bytes:0]u8 = undefined,
    len: u16 = 0,

    pub fn of(text: []const u8) ?Path {
        if (text.len > config.browser.path_bytes or !files.op.wellFormed(text)) return null;
        var out: Path = .{ .len = @intCast(text.len) };
        @memcpy(out.bytes[0..text.len], text);
        out.bytes[text.len] = 0;
        return out;
    }

    pub fn slice(self: *const Path) files.op.Path {
        return self.bytes[0..self.len :0];
    }

    fn child(self: *const Path, name: []const u8) ?Path {
        if (!validName(name) or self.len + 1 + name.len > config.browser.path_bytes) return null;
        var out = self.*;
        out.bytes[out.len] = '/';
        @memcpy(out.bytes[out.len + 1 ..][0..name.len], name);
        out.len += @intCast(1 + name.len);
        out.bytes[out.len] = 0;
        return out;
    }
};

const Name = struct {
    bytes: [files.op.name_bytes]u8 = undefined,
    len: u16 = 0,

    fn of(text: []const u8) Name {
        var out: Name = .{ .len = @intCast(text.len) };
        @memcpy(out.bytes[0..text.len], text);
        return out;
    }

    fn slice(self: *const Name) []const u8 {
        return self.bytes[0..self.len];
    }
};
const Entry = struct { name: Name, directory: bool, bytes: u64 };

pub const Browser = struct {
    view: View = .{},
    present: bool = false,
    path: Path = Path.of("lib").?,
    boundary: Name = .{},
    backwards: bool = false,
    entries: [config.browser.entries]Entry = undefined,
    count: u8 = 0,
    overflow: bool = false,
    // The job owns the path and buffer lent to Files until the completion. Navigating
    // changes the desired path, never the one an outstanding open borrowed.
    job: ?struct {
        generation: u32,
        stage: enum { open, read, close },
        flying: bool = false,
        file: ?files.File = null,
        offset: u64 = 0,
    } = null,
    job_path: Path = undefined,
    buffer: [config.load.listing_bytes]u8 = undefined,

    pub fn connected(self: *Browser, present: bool) void {
        if (self.present == present) return;
        self.present = present;
        self.path = Path.of("lib").?;
        self.boundary = .{};
        self.backwards = false;
        self.restart();
    }

    pub fn ask(self: *Browser, action: Action) void {
        switch (action) {
            .root => self.path = Path.of("lib").?,
            .up => {
                if (!self.view.up) return;
                self.path.len = @intCast(std.mem.lastIndexOfScalar(u8, self.path.slice(), '/').?);
                self.path.bytes[self.path.len] = 0;
            },
            .refresh => {},
            .enter => |selection| {
                const entry = self.selected(selection) orelse return;
                if (!entry.directory) return;
                self.path = self.path.child(entry.name.slice()) orelse {
                    self.restart();
                    self.view.state = .failed;
                    self.view.fault = .refused;
                    return;
                };
            },
            .previous, .next => {
                if (self.view.state != .ready or self.count == 0) return;
                const back = action == .previous;
                if (if (back) !self.view.before else !self.view.after) return;
                self.boundary = self.entries[if (back) 0 else self.count - 1].name;
                self.backwards = back;
                self.restart();
                return;
            },
        }
        self.boundary = .{};
        self.backwards = false;
        self.restart();
    }

    /// The full path stays on the disk thread; the displayed name may be shortened.
    pub fn chosen(self: *const Browser, selection: Selection) ?Path {
        const entry = self.selected(selection) orelse return null;
        if (entry.directory) return null;
        return self.path.child(entry.name.slice());
    }

    fn selected(self: *const Browser, selection: Selection) ?*const Entry {
        if (self.view.state != .ready or selection.generation != self.view.generation or selection.row >= self.count) return null;
        return &self.entries[selection.row];
    }

    fn restart(self: *Browser) void {
        self.view = .{
            .generation = self.view.generation +% 1,
            .state = if (self.present) .reading else .offline,
            .path = .of(self.path.slice()),
            .up = self.path.len > "lib".len,
        };
        self.count = 0;
        self.overflow = false;
    }

    pub fn waiting(self: *const Browser) bool {
        return self.view.state == .reading or self.job != null;
    }

    pub fn next(self: *Browser) ?files.Op {
        if (self.job) |*job| {
            if (job.flying) return null;
            if (job.generation != self.view.generation) {
                if (job.file != null) job.stage = .close else self.job = null;
            }
        }
        if (self.job == null) {
            if (!self.present or self.view.state != .reading) return null;
            self.job_path = self.path;
            self.job = .{ .generation = self.view.generation, .stage = .open };
        }
        const job = &self.job.?;
        return switch (job.stage) {
            .open => .{ .open = .{ .volume = io.peer, .path = self.job_path.slice(), .access = .directory } },
            .read => .{ .read = .{ .file = job.file.?, .offset = job.offset, .into = &self.buffer } },
            .close => .{ .close = job.file.? },
        };
    }

    pub fn asked(self: *Browser) void {
        self.job.?.flying = true;
    }

    pub fn done(self: *Browser, result: files.Done) void {
        const job = &self.job.?;
        job.flying = false;
        if (job.stage == .close) {
            self.job = null;
            return;
        }
        if (result == .opened) job.file = result.opened.file;
        if (job.generation != self.view.generation) return;
        switch (job.stage) {
            .open => if (result == .opened) {
                job.stage = .read;
            } else self.fail(if (result == .failed) result.failed else .failing),
            .read => if (result == .read) {
                const n = result.read;
                if (n == 0) {
                    self.view.state = .ready;
                    self.view.count = self.count;
                    self.view.before = if (self.backwards) self.overflow else self.boundary.len != 0;
                    self.view.after = if (self.backwards) self.boundary.len != 0 else self.overflow;
                    for (self.entries[0..self.count], self.view.rows[0..self.count]) |entry, *row| row.* = .{
                        .name = .of(entry.name.slice()),
                        .directory = entry.directory,
                        .bytes = entry.bytes,
                    };
                    job.stage = .close;
                } else {
                    self.listed(self.buffer[0..n]) catch {
                        self.fail(.refused);
                        return;
                    };
                    job.offset += n;
                }
            } else self.fail(if (result == .failed) result.failed else .failing),
            .close => unreachable,
        }
    }

    fn fail(self: *Browser, why: files.Fault) void {
        self.view.state = .failed;
        self.view.fault = why;
        if (self.job.?.file != null) self.job.?.stage = .close else self.job = null;
    }

    fn listed(self: *Browser, bytes: []const u8) !void {
        var at: usize = 0;
        while (at < bytes.len) {
            const decoded = try core.ninep.codec.decodeStat(bytes[at..]);
            at += decoded.len;
            const stat = decoded.stat;
            if (!validName(stat.name)) return error.InvalidName;
            const order = std.mem.order(u8, stat.name, self.boundary.slice());
            if (if (self.backwards) order != .lt else order != .gt) continue;
            var place: usize = 0;
            while (place < self.count and std.mem.order(u8, self.entries[place].name.slice(), stat.name) == .lt) : (place += 1) {}
            if (place < self.count and std.mem.eql(u8, self.entries[place].name.slice(), stat.name)) continue;
            if (self.count == config.browser.entries) {
                self.overflow = true;
                if (self.backwards) {
                    if (place == 0) continue;
                    std.mem.copyForwards(Entry, self.entries[0 .. self.count - 1], self.entries[1..self.count]);
                    place -= 1;
                } else if (place == self.count) continue;
                self.count -= 1;
            }
            std.mem.copyBackwards(Entry, self.entries[place + 1 .. self.count + 1], self.entries[place..self.count]);
            self.entries[place] = .{ .name = .of(stat.name), .directory = stat.qid.type & core.ninep.protocol.qid_type.dir != 0, .bytes = stat.length };
            self.count += 1;
        }
    }
};

fn validName(name: []const u8) bool {
    return name.len != 0 and std.mem.indexOfScalar(u8, name, '/') == null and files.op.wellFormed(name);
}

const testing = std.testing;
const fake_file: files.File = .{ .slot = 1, .generation = 2 };

fn startPage(browser: *Browser) !void {
    const op = browser.next().?;
    try testing.expect(op == .open);
    browser.asked();
    browser.done(.{ .opened = .{ .file = fake_file, .bytes = 0, .version = 1 } });
}

fn giveEntry(browser: *Browser, name: []const u8, directory: bool) !void {
    const op = browser.next().?;
    try testing.expect(op == .read);
    const stat: core.ninep.protocol.Stat = .{
        .type = 0,
        .dev = 0,
        .qid = .{ .type = if (directory) core.ninep.protocol.qid_type.dir else 0, .version = 1, .path = 1 },
        .mode = 0,
        .atime = 0,
        .mtime = 0,
        .length = 100,
        .name = name,
        .uid = "",
        .gid = "",
        .muid = "",
    };
    const bytes = try core.ninep.codec.encodeStat(op.read.into, stat);
    browser.asked();
    browser.done(.{ .read = @intCast(bytes.len) });
}

fn endPage(browser: *Browser) !void {
    try testing.expect(browser.next().? == .read);
    browser.asked();
    browser.done(.{ .read = 0 });
    try testing.expect(browser.next().? == .close);
    browser.asked();
    browser.done(.ok);
}

test "a navigator reads every directory message through EOF and sorts the names; a selected path retains the full name" {
    var b: Browser = .{};
    b.connected(true);
    try startPage(&b);
    try giveEntry(&b, "second", true);
    try giveEntry(&b, "first", true);
    try testing.expectEqual(.reading, b.view.state);
    try endPage(&b);
    try testing.expectEqualStrings("first", b.view.rows[0].name.slice());
    const old = b.view.generation;
    b.ask(.{ .enter = .{ .generation = old, .row = 0 } });
    try testing.expectEqualStrings("lib/first", b.path.slice());
    try startPage(&b);
    const long = @as([100]u8, @splat('a')) ++ ".wav";
    try giveEntry(&b, long, false);
    try endPage(&b);
    const path = b.chosen(.{ .generation = b.view.generation, .row = 0 }).?;
    try testing.expectEqualStrings("lib/first/" ++ long, path.slice());
    try testing.expect(b.chosen(.{ .generation = old, .row = 0 }) == null);
    b.ask(.up);
    try testing.expectEqualStrings("lib", b.path.slice());
    b.ask(.up);
    try testing.expectEqualStrings("lib", b.path.slice());
}

test "a navigator pages in both directions without losing entries or assuming the server sorted them" {
    var b: Browser = .{};
    b.connected(true);
    // Three pages, with entries delivered in reverse order, one message each.
    const total = 2 * config.browser.entries + 3;
    const actions: []const Action = &.{ .refresh, .next, .next, .previous, .previous };
    const firsts = [_]usize{ 0, config.browser.entries, 2 * config.browser.entries, config.browser.entries, 0 };
    for (actions, firsts) |action, first| {
        b.ask(action);
        try startPage(&b);
        for (0..total) |i| {
            var buf: [16]u8 = undefined;
            const name = try std.fmt.bufPrint(&buf, "{d:0>3}.wav", .{total - 1 - i});
            try giveEntry(&b, name, false);
        }
        try endPage(&b);
        try testing.expectEqual(@min(config.browser.entries, total - first), b.view.count);
        for (b.view.rows[0..b.view.count], first..) |*row, i| {
            var buf: [16]u8 = undefined;
            try testing.expectEqualStrings(try std.fmt.bufPrint(&buf, "{d:0>3}.wav", .{i}), row.name.slice());
        }
        try testing.expectEqual(first != 0, b.view.before);
        try testing.expectEqual(first + b.view.count < total, b.view.after);
    }
}

test "a navigator preserves an outstanding open's borrowed path through navigation and disconnect and closes its stale result" {
    var b: Browser = .{};
    b.connected(true);
    try startPage(&b);
    try giveEntry(&b, "album", true);
    try endPage(&b);
    b.ask(.{ .enter = .{ .generation = b.view.generation, .row = 0 } });
    const open = b.next().?;
    b.asked();
    b.ask(.root);
    b.connected(false);
    b.connected(true);
    try testing.expectEqualStrings("lib/album", open.open.path);
    try testing.expect(b.next() == null);
    b.done(.{ .opened = .{ .file = fake_file, .bytes = 0, .version = 1 } });
    try testing.expectEqual(fake_file, b.next().?.close);
    b.asked();
    b.done(.ok);
    try testing.expectEqualStrings("lib", b.next().?.open.path);
}

test "a navigator fails a malformed directory page and closes it; disconnected choices cannot load" {
    var b: Browser = .{};
    b.connected(true);
    try startPage(&b);
    try giveEntry(&b, "../outside.wav", false);
    try testing.expectEqual(.failed, b.view.state);
    try testing.expectEqual(files.Fault.refused, b.view.fault.?);
    try testing.expectEqual(fake_file, b.next().?.close);
    b.asked();
    b.done(.ok);
    b.ask(.refresh);
    try startPage(&b);
    try giveEntry(&b, "tone.wav", false);
    try endPage(&b);
    const selection: Selection = .{ .generation = b.view.generation, .row = 0 };
    try testing.expect(b.chosen(selection) != null);
    b.connected(false);
    try testing.expect(b.chosen(selection) == null);
}

test "a navigator refuses an overlong child path visibly and can still go up" {
    var b: Browser = .{};
    b.connected(true);
    const name: [255]u8 = @splat('a');
    for (0..15) |_| b.path = b.path.child(&name).?;
    b.ask(.refresh);
    try startPage(&b);
    try giveEntry(&b, &name, true);
    try endPage(&b);
    const generation = b.view.generation;
    const length = b.path.len;
    b.ask(.{ .enter = .{ .generation = generation, .row = 0 } });
    try testing.expectEqual(.failed, b.view.state);
    try testing.expectEqual(files.Fault.refused, b.view.fault.?);
    try testing.expectEqual(generation +% 1, b.view.generation);
    try testing.expectEqual(length, b.path.len);
    try testing.expect(!b.waiting());
    b.ask(.up);
    try testing.expectEqual(.reading, b.view.state);
    try testing.expectEqual(length - name.len - 1, b.path.len);
}
