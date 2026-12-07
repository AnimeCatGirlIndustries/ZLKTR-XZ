//! The file navigator. Its first page is the sources (each socket's drive, then the peer);
//! entered, a source's folders are listed from its root: a drive's own root, the peer's
//! `lib`. The disk thread asks its ops on the same Files as a load, and of a volume as of
//! any other: a directory is opened and listed (`files.Op.list`), whatever holds it. One
//! directory is listed a buffer at a time, to its end, keeping a bounded sorted page; a name
//! beginning `.` is not kept (a Mac's `._name` files among them). A request names the
//! generation the user saw: stale rows never name another file.
const std = @import("std");
const board = @import("board");
const core = @import("zlktr_core");
const config = @import("../config.zig");
const files = @import("../files/root.zig");
const lane = @import("lane.zig");
const io = @import("io.zig");

const Socket = board.usb.Socket;
const sockets = board.usb.sockets;
pub const Source = io.Source;

pub const Selection = struct { generation: u32, row: u8 };
pub const Action = union(enum) { up, refresh, previous, next, enter: Selection };
pub const Row = struct { name: lane.Name, directory: bool, bytes: u64 };

/// Which sources may be entered now: each socket's drive present, the peer reached; and
/// each socket's drive ejected, let go and still in its socket.
pub const Present = struct {
    drives: [sockets]bool = @splat(false),
    peer: bool = false,
    ejected: [sockets]bool = @splat(false),

    pub fn of(self: Present, source: Source) bool {
        return switch (source) {
            .drive => |socket| self.drives[@backingInt(socket)],
            .peer => self.peer,
        };
    }
};

pub const View = struct {
    generation: u32 = 0,
    state: enum { reading, ready, failed } = .ready,
    /// Where the rows are: a source's folder, or none for the first page, whose rows are the
    /// sources in `Source.all`'s order, a present one a folder that may be entered.
    place: ?Source = null,
    present: Present = .{},
    /// The folder as the screen shows it: the source's name, then the folders below its root.
    path: lane.Name = .{},
    up: bool = false,
    before: bool = false,
    after: bool = false,
    count: u8 = 0,
    rows: [config.browser.entries]Row = undefined,
    fault: ?files.Fault = null,
};

/// A source's name, as the first page and the path show it.
pub fn label(source: Source) []const u8 {
    return switch (source) {
        .drive => |socket| switch (socket) {
            .usb_1 => "USB 1",
            .usb_2 => "USB 2",
        },
        .peer => "DESKTOP",
    };
}

/// The folder a source is listed from.
pub fn root(source: Source) []const u8 {
    return switch (source) {
        .drive => files.op.root,
        .peer => "lib",
    };
}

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
        const slash: u16 = if (self.len == 0) 0 else 1;
        if (!validName(name) or self.len + slash + name.len > config.browser.path_bytes) return null;
        var out = self.*;
        if (slash != 0) out.bytes[out.len] = '/';
        @memcpy(out.bytes[out.len + slash ..][0..name.len], name);
        out.len += @intCast(slash + name.len);
        out.bytes[out.len] = 0;
        return out;
    }
};

/// A file chosen, as the loader is handed it: its source and its path there.
pub const Chosen = struct { source: Source, path: Path };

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
    present: Present = .{},
    /// Whether the sources have been told once: the first page is made then.
    told: bool = false,
    /// The source entered, none on the first page; and the folder of it listed.
    place: ?Source = null,
    path: Path = .{},
    boundary: Name = .{},
    backwards: bool = false,
    entries: [config.browser.entries]Entry = undefined,
    count: u8 = 0,
    overflow: bool = false,
    // The job owns the path and buffer lent to Files until the completion, and the volume
    // it asked. Navigating changes the desired path, never the one an outstanding open borrowed.
    job: ?struct {
        generation: u32,
        volume: files.Volume,
        stage: enum { open, list, close },
        flying: bool = false,
        file: ?files.File = null,
    } = null,
    job_path: Path = undefined,
    buffer: [config.load.listing_bytes]u8 = undefined,

    /// Which sources are there now. A source that leaves while it is entered sends the
    /// browser back to the first page; the first page is made again whenever one comes or
    /// goes.
    pub fn sources(self: *Browser, present: Present) void {
        if (self.told and std.meta.eql(self.present, present)) return;
        self.told = true;
        self.present = present;
        if (self.place) |place| {
            if (present.of(place)) return;
            self.place = null;
        }
        self.restart();
    }

    pub fn ask(self: *Browser, action: Action) void {
        switch (action) {
            .up => {
                const place = self.place orelse return;
                if (std.mem.eql(u8, self.path.slice(), root(place))) {
                    self.place = null;
                } else {
                    self.path.len = if (std.mem.lastIndexOfScalar(u8, self.path.slice(), '/')) |slash| @intCast(slash) else 0;
                    self.path.bytes[self.path.len] = 0;
                }
            },
            .refresh => {},
            .enter => |selection| {
                if (self.place == null) {
                    if (selection.generation != self.view.generation or selection.row >= Source.all.len) return;
                    const source = Source.all[selection.row];
                    if (!self.present.of(source)) return;
                    self.place = source;
                    self.path = Path.of(root(source)).?;
                } else {
                    const entry = self.selected(selection) orelse return;
                    if (!entry.directory) return;
                    self.path = self.path.child(entry.name.slice()) orelse {
                        self.restart();
                        self.view.state = .failed;
                        self.view.fault = .refused;
                        return;
                    };
                }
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

    /// The file a row names, with its source. The full path stays on the disk thread; the
    /// displayed name may be shortened.
    pub fn chosen(self: *const Browser, selection: Selection) ?Chosen {
        const place = self.place orelse return null;
        const entry = self.selected(selection) orelse return null;
        if (entry.directory) return null;
        return .{ .source = place, .path = self.path.child(entry.name.slice()) orelse return null };
    }

    fn selected(self: *const Browser, selection: Selection) ?*const Entry {
        if (self.place == null or self.view.state != .ready or selection.generation != self.view.generation or selection.row >= self.count) return null;
        return &self.entries[selection.row];
    }

    fn restart(self: *Browser) void {
        self.view = .{
            .generation = self.view.generation +% 1,
            .place = self.place,
            .present = self.present,
            .up = self.place != null,
        };
        self.count = 0;
        self.overflow = false;
        const place = self.place orelse {
            // the first page: the sources, each a folder when it may be entered
            for (Source.all, 0..) |source, i| self.view.rows[i] = .{ .name = .of(label(source)), .directory = self.present.of(source), .bytes = 0 };
            self.view.count = Source.all.len;
            return;
        };
        self.view.state = .reading;
        // the source's name and the folders below its root, cut as a name is
        const below = self.path.slice()[root(place).len..];
        const folders = if (below.len != 0 and below[0] == '/') below[1..] else below;
        var shown: [lane.Name.max + 8]u8 = undefined;
        const head = std.fmt.bufPrint(&shown, "{s}/", .{label(place)}) catch unreachable;
        const tail = @min(folders.len, shown.len - head.len);
        @memcpy(shown[head.len..][0..tail], folders[0..tail]);
        self.view.path = .of(shown[0 .. head.len + tail]);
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
            const place = self.place orelse return null;
            if (self.view.state != .reading) return null;
            self.job_path = self.path;
            self.job = .{ .generation = self.view.generation, .volume = place.volume(), .stage = .open };
        }
        const job = &self.job.?;
        return switch (job.stage) {
            .open => .{ .open = .{ .volume = job.volume, .path = self.job_path.slice(), .access = .directory } },
            .list => .{ .list = .{ .file = job.file.?, .into = &self.buffer } },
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
                job.stage = .list;
            } else self.fail(if (result == .failed) result.failed else .failing),
            .list => if (result == .listed) {
                const n = result.listed;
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
                } else self.listed(self.buffer[0..n]) catch self.fail(.refused);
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
        while (try core.listing.next(bytes, &at)) |stat| {
            if (!validName(stat.name)) return error.InvalidName;
            // hidden: a Mac's `._name` files, `.Trashes`, `.zlktr` and the like
            if (stat.name[0] == '.') continue;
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
            self.entries[place] = .{ .name = .of(stat.name), .directory = stat.directory, .bytes = stat.bytes };
            self.count += 1;
        }
    }
};

fn validName(name: []const u8) bool {
    return name.len != 0 and std.mem.indexOfScalar(u8, name, '/') == null and files.op.wellFormed(name);
}

const testing = std.testing;
const fake_file: files.File = .{ .slot = 1, .generation = 2 };

/// The first page's row of a source.
fn rowOf(source: Source) u8 {
    for (Source.all, 0..) |s, i| if (std.meta.eql(s, source)) return @intCast(i);
    unreachable;
}

/// A browser with every source present, entered at `source`.
fn enteredAt(source: Source) Browser {
    var b: Browser = .{};
    b.sources(.{ .drives = @splat(true), .peer = true });
    b.ask(.{ .enter = .{ .generation = b.view.generation, .row = rowOf(source) } });
    return b;
}

fn startPage(browser: *Browser) !void {
    const op = browser.next().?;
    try testing.expect(op == .open);
    browser.asked();
    browser.done(.{ .opened = .{ .file = fake_file, .bytes = 0, .version = 1 } });
}

fn giveEntry(browser: *Browser, name: []const u8, directory: bool) !void {
    const op = browser.next().?;
    try testing.expect(op == .list);
    const wrote = (try core.listing.put(op.list.into, .{ .name = name, .directory = directory, .bytes = 100, .version = 1 })).?;
    browser.asked();
    browser.done(.{ .listed = @intCast(wrote) });
}

fn endPage(browser: *Browser) !void {
    try testing.expect(browser.next().? == .list);
    browser.asked();
    browser.done(.{ .listed = 0 });
    try testing.expect(browser.next().? == .close);
    browser.asked();
    browser.done(.ok);
}

test "the first page is the sources, each a folder when it is there; entering one lists its root, on its own volume" {
    var b: Browser = .{};
    try testing.expectEqual(@as(?Source, null), b.view.place);
    // told that nothing is there, it is the first page all the same
    b.sources(.{});
    try testing.expectEqual(@as(u8, Source.all.len), b.view.count);
    try testing.expect(!b.view.rows[rowOf(.peer)].directory);
    b.sources(.{ .drives = .{ true, false }, .peer = true });
    try testing.expectEqual(.ready, b.view.state);
    try testing.expectEqual(@as(u8, Source.all.len), b.view.count);
    try testing.expectEqualStrings("USB 1", b.view.rows[0].name.slice());
    try testing.expect(b.view.rows[rowOf(.{ .drive = .usb_1 })].directory);
    try testing.expect(!b.view.rows[rowOf(.{ .drive = .usb_2 })].directory);
    try testing.expectEqualStrings("DESKTOP", b.view.rows[rowOf(.peer)].name.slice());
    // nothing is listed on the first page, and no row of it is a file to load
    try testing.expect(b.next() == null);
    try testing.expect(b.chosen(.{ .generation = b.view.generation, .row = 0 }) == null);
    // a source not there is not entered
    b.ask(.{ .enter = .{ .generation = b.view.generation, .row = rowOf(.{ .drive = .usb_2 }) } });
    try testing.expectEqual(@as(?Source, null), b.view.place);
    // a drive's root, on its volume
    b.ask(.{ .enter = .{ .generation = b.view.generation, .row = rowOf(.{ .drive = .usb_1 }) } });
    try testing.expectEqualStrings("USB 1/", b.view.path.slice());
    const open = b.next().?;
    try testing.expectEqual(io.volumeOf(.usb_1), open.open.volume);
    try testing.expectEqualStrings("", open.open.path);
    b.asked();
    b.done(.{ .opened = .{ .file = fake_file, .bytes = 0, .version = 1 } });
    try giveEntry(&b, "a folder", true);
    try giveEntry(&b, "tone.wav", false);
    try endPage(&b);
    // a file at the root is its name alone; a folder below it is entered
    const chosen = b.chosen(.{ .generation = b.view.generation, .row = 1 }).?;
    try testing.expect(std.meta.eql(chosen.source, Source{ .drive = .usb_1 }));
    try testing.expectEqualStrings("tone.wav", chosen.path.slice());
    b.ask(.{ .enter = .{ .generation = b.view.generation, .row = 0 } });
    try testing.expectEqualStrings("USB 1/a folder", b.view.path.slice());
    try testing.expectEqualStrings("a folder", b.next().?.open.path);
}

test "UP climbs to the source's root and then to the first page; the peer is entered at lib" {
    var b = enteredAt(.peer);
    try testing.expectEqualStrings("lib", b.path.slice());
    try testing.expectEqualStrings("DESKTOP/", b.view.path.slice());
    try testing.expectEqual(io.peer, b.next().?.open.volume);
    b.path = Path.of("lib/a library/audio").?;
    b.ask(.refresh);
    try testing.expectEqualStrings("DESKTOP/a library/audio", b.view.path.slice());
    b.ask(.up);
    try testing.expectEqualStrings("lib/a library", b.path.slice());
    b.ask(.up);
    try testing.expectEqualStrings("lib", b.path.slice());
    b.ask(.up);
    try testing.expectEqual(@as(?Source, null), b.view.place);
    try testing.expect(!b.view.up);
    var d = enteredAt(.{ .drive = .usb_2 });
    d.path = Path.of("one/two").?;
    d.ask(.up);
    try testing.expectEqualStrings("one", d.path.slice());
    d.ask(.up);
    try testing.expectEqualStrings("", d.path.slice());
    d.ask(.up);
    try testing.expectEqual(@as(?Source, null), d.view.place);
}

test "a source that leaves while it is entered sends the browser back to the first page; another's leaving keeps it" {
    var b = enteredAt(.{ .drive = .usb_1 });
    b.sources(.{ .drives = .{ true, false }, .peer = true });
    try testing.expect(std.meta.eql(b.view.place.?, Source{ .drive = .usb_1 }));
    b.sources(.{ .drives = .{ false, false }, .peer = true });
    try testing.expectEqual(@as(?Source, null), b.view.place);
    try testing.expect(!b.view.rows[rowOf(.{ .drive = .usb_1 })].directory);
}

test "names beginning with a dot are not listed" {
    var b = enteredAt(.{ .drive = .usb_1 });
    try startPage(&b);
    try giveEntry(&b, "._tone.wav", false);
    try giveEntry(&b, ".zlktr", true);
    try giveEntry(&b, "tone.wav", false);
    try endPage(&b);
    try testing.expectEqual(@as(u8, 1), b.view.count);
    try testing.expectEqualStrings("tone.wav", b.view.rows[0].name.slice());
}

test "a navigator reads every directory message through EOF and sorts the names; a selected path retains the full name" {
    var b = enteredAt(.peer);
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
    const chosen = b.chosen(.{ .generation = b.view.generation, .row = 0 }).?;
    try testing.expectEqualStrings("lib/first/" ++ long, chosen.path.slice());
    try testing.expect(b.chosen(.{ .generation = old, .row = 0 }) == null);
}

test "a navigator pages in both directions without losing entries or assuming the server sorted them" {
    var b = enteredAt(.peer);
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

test "a navigator preserves an outstanding open's borrowed path and volume through navigation and a source leaving, and closes its stale result" {
    var b = enteredAt(.peer);
    try startPage(&b);
    try giveEntry(&b, "album", true);
    try endPage(&b);
    b.ask(.{ .enter = .{ .generation = b.view.generation, .row = 0 } });
    const open = b.next().?;
    b.asked();
    b.ask(.up);
    b.sources(.{ .drives = @splat(true), .peer = false });
    b.sources(.{ .drives = @splat(true), .peer = true });
    try testing.expectEqualStrings("lib/album", open.open.path);
    try testing.expectEqual(io.peer, open.open.volume);
    try testing.expect(b.next() == null);
    b.done(.{ .opened = .{ .file = fake_file, .bytes = 0, .version = 1 } });
    try testing.expectEqual(fake_file, b.next().?.close);
    b.asked();
    b.done(.ok);
    // back on the first page: nothing is asked until a source is entered
    try testing.expect(b.next() == null);
    b.ask(.{ .enter = .{ .generation = b.view.generation, .row = rowOf(.peer) } });
    try testing.expectEqualStrings("lib", b.next().?.open.path);
}

test "a navigator fails a malformed directory page and closes it; a source gone leaves nothing to load" {
    var b = enteredAt(.{ .drive = .usb_1 });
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
    b.sources(.{ .drives = .{ false, true }, .peer = true });
    try testing.expect(b.chosen(selection) == null);
}

test "a navigator refuses an overlong child path visibly and can still go up" {
    var b = enteredAt(.peer);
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
