//! The file navigator. Its first page is the sources (each socket's drive, then the peer);
//! entered, a source's folders are listed from its root: a drive's own root, the peer's
//! `lib`. The disk thread asks its ops on the same Files as a load, and of a volume as of
//! any other: a directory is opened and listed (`Op.list`), whatever holds it. One
//! directory is listed a buffer at a time, to its end, into a window of its names in order
//! (`core.listing.Window`), and its pages are read from there: it is listed again only for
//! names the window had no room for. A name beginning `.` is not kept (a Mac's `._name`
//! files among them); one that is no name is passed over and counted. A request names the
//! generation the user saw: stale rows never name another file.
const std = @import("std");
const board = @import("board");
const core = @import("zlktr_core");
const config = @import("config");
const lane = @import("lane.zig");
const io = @import("io.zig");

const sockets = board.usb.sockets;
pub const Source = io.Source;

pub const Selection = struct { generation: u32, row: u8 };
/// What is asked of the browser, each with the generation of the page it was asked on.
pub const Action = union(enum) {
    up: u32,
    refresh: u32,
    previous: u32,
    next: u32,
    enter: Selection,
    /// A source's first level, or the first page where it is not there to be entered.
    source: struct { generation: u32, of: Source },
    /// The first page.
    sources: u32,
};
const Row = core.browser.Row;

/// The first page's row of a source.
pub fn rowOf(source: Source) u8 {
    return for (Source.all, 0..) |s, i| {
        if (std.meta.eql(s, source)) break @intCast(i);
    } else unreachable;
}

const Standing = core.browser.Standing;
const Op = core.files.op.Op;
const Done = core.files.op.Done;
const Fault = core.files.op.Fault;
const Volume = core.files.op.Volume;
const File = core.files.op.File;

/// How the sources stand: each socket's drive, and whether the peer is reached.
pub const Sources = struct {
    drives: [sockets]Standing = @splat(.absent),
    peer: bool = false,

    /// The first page's row of a source.
    fn row(self: Sources, source: Source) Row {
        return .{ .name = .cut(label(source)), .what = switch (source) {
            .drive => |socket| .{ .drive = self.drives[@backingInt(socket)] },
            .peer => .{ .desktop = self.peer },
        } };
    }

    /// These as they are given while the program stops: no drive is to be entered.
    pub fn stopping(self: Sources) Sources {
        var given = self;
        for (&given.drives) |*standing| {
            if (standing.* == .present) standing.* = .leaving;
        }
        return given;
    }

    /// Whether the source may be entered.
    fn opens(self: Sources, source: Source) bool {
        return self.row(source).opens();
    }

    /// Whether what may be entered, or pulled, is the same in both: a press on the one's page
    /// is then good on the other's.
    fn alike(a: Sources, b: Sources) bool {
        for (a.drives, b.drives) |one, other| {
            if ((one == .present) != (other == .present) or (one == .ejected) != (other == .ejected)) return false;
        }
        return a.peer == b.peer;
    }
};

pub const View = struct {
    generation: u32 = 0,
    state: core.browser.State = .ready,
    /// Where the rows are: a source's folder, or none for the first page, whose rows are the
    /// sources in `Source.all`'s order.
    place: ?Source = null,
    /// The folder as the screen shows it: the source's name, then the folders below its root.
    path: lane.Name = .{},
    up: bool = false,
    before: bool = false,
    after: bool = false,
    count: u8 = 0,
    rows: [core.constants.browser.rows_most]Row = undefined,
    /// None for a folder with more names than the window holds: those before the page are
    /// not counted.
    stands: ?core.browser.Stands = null,
    /// The folder's names that are no names, so not among its rows.
    passed_over: u16 = 0,

    /// The first page's rows: every source, as it stands.
    pub fn offer(self: *View, now: Sources) void {
        for (Source.all, 0..) |source, i| self.rows[i] = now.row(source);
        self.count = Source.all.len;
    }

    /// The page the screen draws: a view into this one.
    pub fn page(self: *const View) core.browser.Page {
        return .{
            .generation = self.generation,
            .state = self.state,
            .path = if (self.place == null) null else self.path.slice(),
            .up = self.up,
            .before = self.before,
            .after = self.after,
            .rows = self.rows[0..self.count],
            .stands = self.stands,
            .passed_over = self.passed_over,
        };
    }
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
        .drive => core.files.op.root,
        .peer => core.ninep.tree.names.lib,
    };
}

pub const Path = struct {
    bytes: [core.constants.files.path_bytes:0]u8 = undefined,
    len: u16 = 0,

    pub fn of(text: []const u8) ?Path {
        // the rule holds a path to Core's cap, which is the buffer's length
        if (!core.files.op.wellFormed(text)) return null;
        var out: Path = .{ .len = @intCast(text.len) };
        @memcpy(out.bytes[0..text.len], text);
        out.bytes[text.len] = 0;
        return out;
    }

    pub fn slice(self: *const Path) core.files.op.Path {
        return self.bytes[0..self.len :0];
    }

    fn child(self: *const Path, name: []const u8) ?Path {
        const slash: u16 = if (self.len == 0) 0 else 1;
        if (!core.files.op.isName(name) or self.len + slash + name.len > core.constants.files.path_bytes) return null;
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

/// The names of the folder shown: zlktr-core's, in order and bounded, after or before a
/// name, from the folder's entries in whatever order they come.
const Window = core.listing.Window(config.browser.window);

pub const Browser = struct {
    view: View,
    now: Sources,
    /// Whether the sources have been told once: the first page is made then.
    told: bool,
    /// The source entered, none on the first page; and the folder of it listed.
    place: ?Source,
    path: Path,
    window: Window,
    /// The page's first row in the window, and the names of this listing passed over.
    first: u16,
    passed_over: u16,
    // The job owns the path and buffer lent to Files until the completion, and the volume
    // it asked. Navigating changes the desired path, never the one an outstanding open borrowed.
    job: ?struct {
        generation: u32,
        volume: Volume,
        stage: enum { open, list, close },
        flying: bool = false,
        file: ?File = null,
    },
    job_path: Path,
    buffer: [config.load.listing_bytes]u8,

    /// Made in place, field by field: a value of the whole would be the window's size again
    /// in the program's image, to be copied from.
    pub fn init(self: *Browser) void {
        self.view = .{};
        self.now = .{};
        self.told = false;
        self.place = null;
        self.path = .{};
        std.debug.assert(self.window.begin("", false));
        self.first = 0;
        self.passed_over = 0;
        self.job = null;
    }

    /// How the sources stand now. A source that leaves while it is entered sends the browser
    /// back to the first page. The first page is made again when what may be entered or pulled
    /// changes; any other change is written in its row, the page staying the one a press names.
    /// True when the first page's rows changed so, and the view is to be published again.
    pub fn sources(self: *Browser, now: Sources) bool {
        if (self.told and std.meta.eql(self.now, now)) return false;
        const same = self.told and self.now.alike(now);
        self.told = true;
        self.now = now;
        if (self.place) |place| {
            if (now.opens(place)) return false;
            self.place = null;
            self.restart();
            return false;
        }
        if (same) self.view.offer(now) else self.restart();
        return same;
    }

    /// An ask made on this page is answered by one of a new generation, which its asker waits
    /// for. One made on an older page does nothing: this page has answered it.
    pub fn ask(self: *Browser, action: Action) void {
        const asked_on = switch (action) {
            .enter => |selection| selection.generation,
            .source => |to| to.generation,
            inline else => |generation| generation,
        };
        if (asked_on != self.view.generation) return;
        switch (action) {
            .up => {
                const place = self.place orelse return self.again();
                if (std.mem.eql(u8, self.path.slice(), root(place))) {
                    self.place = null;
                } else {
                    self.path.len = if (std.mem.lastIndexOfScalar(u8, self.path.slice(), '/')) |slash| @intCast(slash) else 0;
                    self.path.bytes[self.path.len] = 0;
                }
            },
            .refresh => {},
            .source => |to| if (self.now.opens(to.of)) self.enter(to.of) else {
                self.place = null;
            },
            .sources => self.place = null,
            .enter => |selection| {
                if (self.place == null) {
                    if (selection.row >= Source.all.len) return self.again();
                    const source = Source.all[selection.row];
                    if (!self.now.opens(source)) return self.again();
                    self.enter(source);
                } else {
                    const entry = self.selected(selection) orelse return self.again();
                    if (!entry.directory) return self.again();
                    self.path = self.path.child(entry.name) orelse {
                        self.restart();
                        self.view.state = .{ .failed = .refused };
                        return;
                    };
                }
            },
            .previous => {
                if (self.view.state != .ready or !self.view.before) return self.again();
                // a page the window's start would cut short is listed for, where names were left out
                if (self.first >= core.constants.browser.rows_most or !self.window.before(0)) {
                    const end = self.first;
                    return self.turnTo(end -| core.constants.browser.rows_most, end);
                }
                return self.list(self.window.row(self.first).name, true);
            },
            .next => {
                if (self.view.state != .ready or !self.view.after) return self.again();
                const from = self.first + self.view.count;
                const end = from + core.constants.browser.rows_most;
                if (end <= self.window.count or !self.window.after(self.window.count))
                    return self.turnTo(from, @min(end, self.window.count));
                return self.list(self.window.row(from - 1).name, false);
            },
        }
        self.restart();
    }

    /// At a source's first level.
    fn enter(self: *Browser, source: Source) void {
        self.place = source;
        self.path = Path.of(root(source)).?;
    }

    /// An ask with nothing to do: the same page, a listing under way for it going on.
    fn again(self: *Browser) void {
        const was = self.view.generation;
        self.view.generation +%= 1;
        // a job of an older page stays that, to be closed
        if (self.job) |*job| if (job.generation == was) {
            job.generation = self.view.generation;
        };
    }

    /// The file a row names, with its source. The full path stays on the disk thread; the
    /// displayed name may be shortened.
    pub fn chosen(self: *const Browser, selection: Selection) ?Chosen {
        const place = self.place orelse return null;
        const entry = self.selected(selection) orelse return null;
        if (entry.directory) return null;
        return .{ .source = place, .path = self.path.child(entry.name) orelse return null };
    }

    fn selected(self: *const Browser, selection: Selection) ?Window.Row {
        if (self.place == null or self.view.state != .ready or selection.generation != self.view.generation or selection.row >= self.view.count) return null;
        return self.window.row(self.first + selection.row);
    }

    /// The folder listed anew, from its first name; or the first page made.
    fn restart(self: *Browser) void {
        self.list("", false);
    }

    /// The folder listed for the names after `boundary`, or before it: one the window holds,
    /// or the empty name.
    fn list(self: *Browser, boundary: []const u8, backwards: bool) void {
        std.debug.assert(self.window.begin(boundary, backwards));
        self.passed_over = 0;
        self.view = .{
            .generation = self.view.generation +% 1,
            .place = self.place,
            .up = self.place != null,
        };
        const place = self.place orelse return self.view.offer(self.now);
        self.view.state = .reading;
        // the source's name and the folders below its root, cut as a name is
        const below = self.path.slice()[root(place).len..];
        const folders = if (below.len != 0 and below[0] == '/') below[1..] else below;
        var shown: [lane.Name.max + 8]u8 = undefined;
        const head = std.fmt.bufPrint(&shown, "{s}/", .{label(place)}) catch unreachable;
        const tail = @min(folders.len, shown.len - head.len);
        @memcpy(shown[head.len..][0..tail], folders[0..tail]);
        self.view.path = .cut(shown[0 .. head.len + tail]);
    }

    /// Another page of the window, under the next generation. Nothing is asked.
    fn turnTo(self: *Browser, first: u16, end: u16) void {
        self.view.generation +%= 1;
        self.show(first, end);
    }

    /// The window's names from `first` to `end` as the view's rows.
    fn show(self: *Browser, first: u16, end: u16) void {
        self.first = first;
        self.view.count = @intCast(end - first);
        for (self.view.rows[0..self.view.count], first..) |*row, i| {
            const entry = self.window.row(i);
            row.* = .{ .name = .cut(entry.name), .what = if (entry.directory) .folder else .file };
        }
        self.view.before = self.window.before(first);
        self.view.after = self.window.after(end);
        self.view.stands = if (self.window.whole()) .{ .first = first, .total = self.window.count } else null;
        self.view.passed_over = self.passed_over;
    }

    pub fn waiting(self: *const Browser) bool {
        return self.view.state == .reading or self.job != null;
    }

    pub fn next(self: *Browser) ?Op {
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

    pub fn done(self: *Browser, result: Done) void {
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
                    job.stage = .close;
                    // nothing beyond the window's edge: the folder has changed since it was
                    // listed, and is shown from its start
                    if (self.window.count == 0 and self.window.boundary.len != 0) return self.restart();
                    self.view.state = .ready;
                    // the page nearest the boundary
                    const names = self.window.count;
                    if (self.window.backwards) self.show(names -| core.constants.browser.rows_most, names) else self.show(0, @min(core.constants.browser.rows_most, names));
                } else self.listed(self.buffer[0..n]) catch self.fail(.refused);
            } else self.fail(if (result == .failed) result.failed else .failing),
            .close => unreachable,
        }
    }

    fn fail(self: *Browser, why: Fault) void {
        self.view.state = .{ .failed = why };
        if (self.job.?.file != null) self.job.?.stage = .close else self.job = null;
    }

    fn listed(self: *Browser, bytes: []const u8) core.listing.Error!void {
        var at: usize = 0;
        while (try core.listing.next(bytes, &at)) |stat| {
            // hidden: a Mac's `._name` files, `.Trashes`, `.zlktr` and the like
            if (core.listing.hidden(stat.name)) continue;
            if (!core.files.op.isName(stat.name)) {
                self.passed_over +|= 1;
                continue;
            }
            // a name the rule takes is no longer than the window's
            std.debug.assert(self.window.add(stat));
        }
        self.window.merge();
    }
};

const testing = std.testing;
const fake_file: File = .{ .slot = 1, .generation = 2 };

/// A page asked for on the page shown.
fn press(b: *Browser, what: enum { up, refresh, previous, next }) void {
    b.ask(switch (what) {
        inline else => |tag| @unionInit(Action, @tagName(tag), b.view.generation),
    });
}

test "a source asked for by its name is listed at its first level, from the first page, from a folder of it and from another; one that is not there is the first page, as the sources asked for are" {
    const usb_1: Source = .{ .drive = .usb_1 };
    const usb_2: Source = .{ .drive = .usb_2 };
    var b = enteredAt(usb_1);
    try startPage(&b);
    try giveEntry(&b, "a folder", true);
    try endPage(&b);
    b.ask(.{ .enter = .{ .generation = b.view.generation, .row = 0 } });
    for ([_]Source{ usb_1, usb_2, usb_1 }) |to| {
        const was = b.view.generation;
        b.ask(.{ .source = .{ .generation = was, .of = to } });
        try testing.expectEqual(@as(?Source, to), b.view.place);
        try testing.expectEqualStrings(root(to), b.path.slice());
        try testing.expect(b.view.generation != was);
        // one asked on a page since gone does nothing
        b.ask(.{ .source = .{ .generation = was, .of = usb_2 } });
        try testing.expectEqual(@as(?Source, to), b.view.place);
    }
    b.ask(.{ .sources = b.view.generation });
    try testing.expectEqual(@as(?Source, null), b.view.place);
    try testing.expectEqual(@as(u8, Source.all.len), b.view.count);

    _ = b.sources(.{ .drives = .{ .present, .absent }, .peer = true });
    b.ask(.{ .source = .{ .generation = b.view.generation, .of = usb_1 } });
    try testing.expectEqual(@as(?Source, usb_1), b.view.place);
    b.ask(.{ .source = .{ .generation = b.view.generation, .of = usb_2 } });
    try testing.expectEqual(@as(?Source, null), b.view.place);
}

/// A browser with every source present, entered at `source`.
fn enteredAt(source: Source) Browser {
    var b: Browser = undefined;
    b.init();
    _ = b.sources(.{ .drives = @splat(.present), .peer = true });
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
    var b: Browser = undefined;
    b.init();
    try testing.expectEqual(@as(?Source, null), b.view.place);
    // told that nothing is there, it is the first page all the same
    _ = b.sources(.{});
    try testing.expectEqual(@as(u8, Source.all.len), b.view.count);
    try testing.expect(!b.view.rows[rowOf(.peer)].opens());
    _ = b.sources(.{ .drives = .{ .present, .absent }, .peer = true });
    try testing.expectEqual(.ready, std.meta.activeTag(b.view.state));
    try testing.expectEqual(@as(u8, Source.all.len), b.view.count);
    try testing.expectEqualStrings("USB 1", b.view.rows[0].name.slice());
    try testing.expect(b.view.rows[rowOf(.{ .drive = .usb_1 })].opens());
    try testing.expect(!b.view.rows[rowOf(.{ .drive = .usb_2 })].opens());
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
    press(&b, .refresh);
    try testing.expectEqualStrings("DESKTOP/a library/audio", b.view.path.slice());
    press(&b, .up);
    try testing.expectEqualStrings("lib/a library", b.path.slice());
    press(&b, .up);
    try testing.expectEqualStrings("lib", b.path.slice());
    press(&b, .up);
    try testing.expectEqual(@as(?Source, null), b.view.place);
    try testing.expect(!b.view.up);
    var d = enteredAt(.{ .drive = .usb_2 });
    d.path = Path.of("one/two").?;
    press(&d, .up);
    try testing.expectEqualStrings("one", d.path.slice());
    press(&d, .up);
    try testing.expectEqualStrings("", d.path.slice());
    press(&d, .up);
    try testing.expectEqual(@as(?Source, null), d.view.place);
}

test "a source that leaves while it is entered sends the browser back to the first page; another's leaving keeps it" {
    var b = enteredAt(.{ .drive = .usb_1 });
    _ = b.sources(.{ .drives = .{ .present, .absent }, .peer = true });
    try testing.expect(std.meta.eql(b.view.place.?, Source{ .drive = .usb_1 }));
    _ = b.sources(.{ .drives = .{ .absent, .absent }, .peer = true });
    try testing.expectEqual(@as(?Source, null), b.view.place);
    try testing.expect(!b.view.rows[rowOf(.{ .drive = .usb_1 })].opens());
}

test "on the first page a drive looked at or refused changes its row alone: a press on the page is still good; one come, ejected or gone makes a new page" {
    var b: Browser = undefined;
    b.init();
    try testing.expect(!b.sources(.{ .drives = .{ .present, .absent } }));
    const page = b.view.generation;
    const other = rowOf(.{ .drive = .usb_2 });
    for ([_]Standing{ .checking, .refused, .checking, .mounting, .absent, .leaving, .stuck }) |standing| {
        try testing.expect(b.sources(.{ .drives = .{ .present, standing } }));
        try testing.expectEqual(page, b.view.generation);
        try testing.expectEqual(standing, b.view.rows[other].what.drive);
        // said once
        try testing.expect(!b.sources(.{ .drives = .{ .present, standing } }));
    }
    for ([_]Standing{ .present, .leaving, .ejected, .absent }) |standing| {
        const before = b.view.generation;
        try testing.expect(!b.sources(.{ .drives = .{ .present, standing } }));
        try testing.expect(b.view.generation != before);
        try testing.expectEqual(standing, b.view.rows[other].what.drive);
    }
    // a press on the page shown while the other drive is checked enters
    const shown = b.view.generation;
    try testing.expect(b.sources(.{ .drives = .{ .present, .checking } }));
    b.ask(.{ .enter = .{ .generation = shown, .row = rowOf(.{ .drive = .usb_1 }) } });
    try testing.expect(std.meta.eql(b.view.place.?, Source{ .drive = .usb_1 }));
}

test "while the program stops a present drive is given as leaving: its folder gives way to the first page and it cannot be entered; the others are given as they stand" {
    var b = enteredAt(.{ .drive = .usb_1 });
    const now: Sources = .{ .drives = .{ .present, .ejected }, .peer = true };
    try testing.expect(!b.sources(now.stopping()));
    try testing.expectEqual(@as(?Source, null), b.view.place);
    try testing.expectEqual(Standing.leaving, b.view.rows[rowOf(.{ .drive = .usb_1 })].what.drive);
    try testing.expectEqual(Standing.ejected, b.view.rows[rowOf(.{ .drive = .usb_2 })].what.drive);
    try testing.expect(b.view.rows[rowOf(.peer)].opens());
    b.ask(.{ .enter = .{ .generation = b.view.generation, .row = rowOf(.{ .drive = .usb_1 }) } });
    try testing.expectEqual(@as(?Source, null), b.view.place);
}

test "in a folder another source's coming, going or ejecting changes nothing shown, and the first page has it when it is shown again" {
    var b = enteredAt(.{ .drive = .usb_1 });
    const folder = b.view.generation;
    for (std.enums.values(Standing)) |standing| {
        try testing.expect(!b.sources(.{ .drives = .{ .present, standing }, .peer = false }));
        try testing.expectEqual(folder, b.view.generation);
    }
    press(&b, .up);
    try testing.expectEqual(Standing.stuck, b.view.rows[rowOf(.{ .drive = .usb_2 })].what.drive);
    try testing.expect(!b.view.rows[rowOf(.peer)].opens());
}

test "the page drawn is the view's: no path on the first page, a folder's with where it stands and what is passed over" {
    var b: Browser = undefined;
    b.init();
    _ = b.sources(.{ .drives = .{ .absent, .ejected }, .peer = true });
    var page = b.view.page();
    try testing.expectEqual(@as(?[]const u8, null), page.path);
    try testing.expectEqual(@as(usize, Source.all.len), page.rows.len);
    try testing.expectEqualStrings("USB 1", page.rows[0].name.slice());
    try testing.expectEqual(core.browser.What{ .drive = .ejected }, page.rows[1].what);
    try testing.expectEqual(core.browser.What{ .desktop = true }, page.rows[2].what);
    var folder: View = .{ .generation = 4, .state = .{ .failed = .late }, .place = .peer, .path = .cut("DESKTOP/lib"), .up = true, .after = true, .count = 2, .stands = .{ .first = 32, .total = 34 }, .passed_over = 3 };
    folder.rows[0] = .{ .name = .cut("a folder"), .what = .folder };
    folder.rows[1] = .{ .name = .cut("a.wav"), .what = .file };
    page = folder.page();
    try testing.expectEqual(@as(u32, 4), page.generation);
    try testing.expectEqualStrings("DESKTOP/lib", page.path.?);
    try testing.expectEqual(core.browser.State{ .failed = .late }, page.state);
    try testing.expectEqual(core.browser.Stands{ .first = 32, .total = 34 }, page.stands.?);
    try testing.expectEqual(@as(u16, 3), page.passed_over);
    try testing.expect(page.up and page.after and !page.before);
    try testing.expectEqualStrings("a.wav", page.rows[1].name.slice());
}

test "a path is held to the one cap: one of exactly its length is taken, a byte more is not" {
    var text: [core.constants.files.path_bytes + 1]u8 = undefined;
    for (&text, 0..) |*c, i| c.* = if (i % 5 == 4 and i != text.len - 1) '/' else 'a';
    try testing.expect(Path.of(&text) == null);
    const most = Path.of(text[0..core.constants.files.path_bytes]).?;
    try testing.expectEqual(core.constants.files.path_bytes, most.len);
    // a child that would pass the cap is refused: the parent is at it already
    try testing.expect(most.child("a") == null);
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
    try testing.expectEqual(.reading, std.meta.activeTag(b.view.state));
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

/// The i-th name of a generated folder, `padding` bytes longer than its number.
const Numbered = struct {
    padding: usize = 4,

    fn name(self: Numbered, buf: *[128]u8, i: usize) []const u8 {
        const digits = std.fmt.bufPrint(buf, "{d:0>5}", .{i}) catch unreachable;
        @memset(buf[digits.len..][0..self.padding], 'w');
        return buf[0 .. digits.len + self.padding];
    }
};

/// The folder the browser asks for listed whole: the names from `from` to `total`, last
/// first, a message as full as it can be.
fn giveNumbered(browser: *Browser, n: Numbered, from: usize, total: usize) !void {
    try startPage(browser);
    var left = total;
    while (left != from) {
        const op = browser.next().?;
        var wrote: usize = 0;
        while (left != from) : (left -= 1) {
            var buf: [128]u8 = undefined;
            const name = n.name(&buf, left - 1);
            wrote += (try core.listing.put(op.list.into[wrote..], .{ .name = name, .directory = false, .bytes = 100, .version = 1 })) orelse break;
        }
        browser.asked();
        browser.done(.{ .listed = @intCast(wrote) });
    }
    try endPage(browser);
}

/// The view's rows are the folder's names from `first`.
fn expectNumbered(browser: *const Browser, n: Numbered, first: usize, total: usize) !void {
    try testing.expectEqual(.ready, std.meta.activeTag(browser.view.state));
    try testing.expectEqual(@min(core.constants.browser.rows_most, total - first), browser.view.count);
    for (browser.view.rows[0..browser.view.count], first..) |*row, i| {
        var buf: [128]u8 = undefined;
        try testing.expectEqualStrings(lane.Name.cut(n.name(&buf, i)).slice(), row.name.slice());
    }
    try testing.expectEqual(first != 0, browser.view.before);
    try testing.expectEqual(first + browser.view.count < total, browser.view.after);
}

test "a folder is listed once however it is paged: each turn a new generation, its place in the folder said, a choice the row shown" {
    var b = enteredAt(.peer);
    const total = 2 * core.constants.browser.rows_most + 3;
    try giveNumbered(&b, .{}, 0, total);
    try expectNumbered(&b, .{}, 0, total);
    const firsts = [_]u16{ 32, 64, 64, 32, 0, 0 };
    for (firsts, 0..) |first, i| {
        const old = b.view.generation;
        if (i < 3) press(&b, .next) else press(&b, .previous);
        try testing.expect(b.next() == null);
        try testing.expect(!b.waiting());
        // past the folder's ends the same page is given again
        try testing.expectEqual(old +% 1, b.view.generation);
        try expectNumbered(&b, .{}, first, total);
        try testing.expectEqual(core.browser.Stands{ .first = first, .total = total }, b.view.stands.?);
        try testing.expect(b.chosen(.{ .generation = old, .row = 0 }) == null);
        var buf: [128]u8 = undefined;
        try testing.expectEqualStrings((Numbered{}).name(&buf, first + 1), b.chosen(.{ .generation = b.view.generation, .row = 1 }).?.path.slice()["lib/".len..]);
    }
    // refresh lists it again, from its start
    press(&b, .refresh);
    try testing.expectEqual(.reading, std.meta.activeTag(b.view.state));
    try giveNumbered(&b, .{}, 0, total + 1);
    try expectNumbered(&b, .{}, 0, total + 1);
}

test "a folder larger than the window is listed again at the window's edge and nowhere else, forwards and back, every page full and no name missed; its place is not said" {
    // the names held the limit, whose edge is a page's; then their text, whose edge is not
    const names = config.browser.window.entries;
    for ([_]struct { Numbered, usize, usize }{ .{ .{}, 2 * @as(usize, names) + 3, 5 }, .{ .{ .padding = 110 }, 5000, 7 } }) |case| {
        const n, const total, const listings_most = case;
        var b = enteredAt(.peer);
        try giveNumbered(&b, n, 0, total);
        try testing.expect(b.window.count == names or b.window.count % core.constants.browser.rows_most != 0);
        var listings: usize = 1;
        var first: usize = 0;
        while (b.view.after) {
            try expectNumbered(&b, n, first, total);
            try testing.expectEqual(@as(?core.browser.Stands, null), b.view.stands);
            first += core.constants.browser.rows_most;
            press(&b, .next);
            if (b.waiting()) {
                listings += 1;
                // asked again while it is listed: the page asked for still comes
                press(&b, .next);
                press(&b, .previous);
                try giveNumbered(&b, n, 0, total);
            }
        }
        try expectNumbered(&b, n, first, total);
        while (b.view.before) {
            first -= core.constants.browser.rows_most;
            press(&b, .previous);
            if (b.waiting()) {
                listings += 1;
                // asked again while it is listed: the page asked for still comes
                press(&b, .next);
                press(&b, .previous);
                try giveNumbered(&b, n, 0, total);
            }
            try expectNumbered(&b, n, first, total);
        }
        try testing.expectEqual(@as(usize, 0), first);
        try testing.expect(listings > 2 and listings <= listings_most);
    }
}

test "a folder that shrank is shown from its start when nothing is left beyond the window's edge, and its buttons stay good" {
    const n: Numbered = .{};
    const names: usize = config.browser.window.entries;
    const total = names + 40;
    var b = enteredAt(.peer);
    try giveNumbered(&b, n, 0, total);
    while (!b.waiting()) press(&b, .next);
    // those after the edge gone
    try giveNumbered(&b, n, 0, names);
    try testing.expectEqual(.reading, std.meta.activeTag(b.view.state));
    try giveNumbered(&b, n, 0, names);
    try expectNumbered(&b, n, 0, names);
    // and those before it, going back
    press(&b, .refresh);
    try giveNumbered(&b, n, 0, total);
    while (!b.waiting()) press(&b, .next);
    try giveNumbered(&b, n, 0, total);
    try expectNumbered(&b, n, names, total);
    press(&b, .previous);
    try giveNumbered(&b, n, names, total);
    try testing.expectEqual(.reading, std.meta.activeTag(b.view.state));
    try giveNumbered(&b, n, names, total);
    try testing.expectEqual(core.browser.Stands{ .first = 0, .total = 40 }, b.view.stands.?);
    press(&b, .next);
    try testing.expectEqual(@as(u8, 8), b.view.count);
    // a folder emptied is empty, with nowhere to turn
    press(&b, .refresh);
    try giveNumbered(&b, n, 0, 0);
    try testing.expectEqual(.ready, std.meta.activeTag(b.view.state));
    try testing.expect(b.view.count == 0 and !b.view.before and !b.view.after);
    press(&b, .next);
    press(&b, .previous);
    try testing.expect(!b.waiting());
}

test "a navigator preserves an outstanding open's borrowed path and volume through navigation and a source leaving, and closes its stale result" {
    var b = enteredAt(.peer);
    try startPage(&b);
    try giveEntry(&b, "album", true);
    try endPage(&b);
    b.ask(.{ .enter = .{ .generation = b.view.generation, .row = 0 } });
    const open = b.next().?;
    b.asked();
    press(&b, .up);
    _ = b.sources(.{ .drives = @splat(.present), .peer = false });
    _ = b.sources(.{ .drives = @splat(.present), .peer = true });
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

test "a name that is no name is passed over and counted, a hidden one only passed over, and the folder's others shown; a listing after it counts anew" {
    var b = enteredAt(.{ .drive = .usb_1 });
    try startPage(&b);
    try giveEntry(&b, "out/side.wav", false);
    try giveEntry(&b, "tone.wav", false);
    try giveEntry(&b, "", false);
    // hidden, a name or not: not counted
    try giveEntry(&b, ".hidden", false);
    try giveEntry(&b, "../outside.wav", false);
    try testing.expectEqual(@as(u16, 0), b.view.passed_over);
    try endPage(&b);
    try testing.expectEqual(.ready, std.meta.activeTag(b.view.state));
    try testing.expectEqual(@as(u8, 1), b.view.count);
    try testing.expectEqualStrings("tone.wav", b.view.rows[0].name.slice());
    try testing.expectEqual(@as(u16, 2), b.view.passed_over);
    try testing.expectEqual(core.browser.Stands{ .first = 0, .total = 1 }, b.view.stands.?);
    press(&b, .refresh);
    try testing.expectEqual(@as(u16, 0), b.view.passed_over);
    try startPage(&b);
    try giveEntry(&b, "a/b", false);
    try endPage(&b);
    try testing.expectEqual(@as(u8, 0), b.view.count);
    try testing.expectEqual(@as(u16, 1), b.view.passed_over);
}

test "an ask is answered by a page of a new generation, one there is nothing to do for by the same page; one made on an older page does nothing" {
    var b = enteredAt(.{ .drive = .usb_1 });
    try startPage(&b);
    // while the folder is read, an op in flight or not: the listing goes on, nothing lost
    try giveEntry(&b, "a.wav", false);
    var was = b.view.generation;
    press(&b, .next);
    try testing.expectEqual(was +% 1, b.view.generation);
    const list = b.next().?.list;
    b.asked();
    press(&b, .previous);
    b.done(.{ .listed = @intCast((try core.listing.put(list.into, .{ .name = "tone.wav", .directory = false, .bytes = 100, .version = 1 })).?) });
    try endPage(&b);
    try testing.expectEqual(@as(u8, 2), b.view.count);
    press(&b, .refresh);
    try startPage(&b);
    try giveEntry(&b, "tone.wav", false);
    try endPage(&b);
    // no page before or after; a file, no row
    for ([_]Action{
        .{ .previous = b.view.generation },
        .{ .next = b.view.generation +% 1 },
        .{ .enter = .{ .generation = b.view.generation +% 2, .row = 0 } },
        .{ .enter = .{ .generation = b.view.generation +% 3, .row = 9 } },
    }) |action| {
        was = b.view.generation;
        b.ask(action);
        try testing.expectEqual(was +% 1, b.view.generation);
        try testing.expectEqual(.ready, std.meta.activeTag(b.view.state));
        try testing.expectEqualStrings("tone.wav", b.view.rows[0].name.slice());
        try testing.expect(b.next() == null);
    }
    // on the first page: nothing above it, and a source that is not there
    press(&b, .up);
    for ([_]Action{ .{ .up = b.view.generation }, .{ .enter = .{ .generation = b.view.generation +% 1, .row = Source.all.len } } }) |action| {
        was = b.view.generation;
        b.ask(action);
        try testing.expectEqual(was +% 1, b.view.generation);
        try testing.expectEqual(@as(u8, Source.all.len), b.view.count);
    }
    // two asks made on one page: the second finds the first's answer
    b.ask(.{ .enter = .{ .generation = b.view.generation, .row = rowOf(.peer) } });
    try giveNumbered(&b, .{}, 0, 3 * core.constants.browser.rows_most);
    const on = b.view.generation;
    for (0..2) |_| {
        b.ask(.{ .next = on });
        try testing.expectEqual(on +% 1, b.view.generation);
        try testing.expectEqual(@as(u32, core.constants.browser.rows_most), b.view.stands.?.first);
    }
    for ([_]Action{ .{ .up = on }, .{ .refresh = on }, .{ .previous = on }, .{ .enter = .{ .generation = on, .row = 0 } } }) |action| {
        b.ask(action);
        try testing.expectEqual(on +% 1, b.view.generation);
    }
}

test "a navigator fails a listing whose bytes are no entry and closes it; a source gone leaves nothing to load" {
    var b = enteredAt(.{ .drive = .usb_1 });
    try startPage(&b);
    const op = b.next().?;
    @memset(op.list.into[0..7], 0xff);
    b.asked();
    b.done(.{ .listed = 7 });
    try testing.expectEqual(core.browser.State{ .failed = .refused }, b.view.state);
    try testing.expectEqual(fake_file, b.next().?.close);
    b.asked();
    b.done(.ok);
    press(&b, .refresh);
    try startPage(&b);
    try giveEntry(&b, "tone.wav", false);
    try endPage(&b);
    const selection: Selection = .{ .generation = b.view.generation, .row = 0 };
    try testing.expect(b.chosen(selection) != null);
    _ = b.sources(.{ .drives = .{ .absent, .present }, .peer = true });
    try testing.expect(b.chosen(selection) == null);
}

test "a navigator refuses an overlong child path visibly and can still go up" {
    var b = enteredAt(.peer);
    const name: [255]u8 = @splat('a');
    for (0..15) |_| b.path = b.path.child(&name).?;
    press(&b, .refresh);
    try startPage(&b);
    try giveEntry(&b, &name, true);
    try endPage(&b);
    const generation = b.view.generation;
    const length = b.path.len;
    b.ask(.{ .enter = .{ .generation = generation, .row = 0 } });
    try testing.expectEqual(core.browser.State{ .failed = .refused }, b.view.state);
    try testing.expectEqual(generation +% 1, b.view.generation);
    try testing.expectEqual(length, b.path.len);
    try testing.expect(!b.waiting());
    press(&b, .up);
    try testing.expectEqual(.reading, std.meta.activeTag(b.view.state));
    try testing.expectEqual(length - name.len - 1, b.path.len);
}
