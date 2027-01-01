//! What the drive's machine tests share: a stick asked of the test runner and waited for in
//! the kernel's own events, found by its socket and by what it holds, never by a name; and
//! the bytes of a tag that holds a track's marks, put together a field at a time.
const std = @import("std");
const os = @import("os");
const board = @import("board");
const deck = @import("deck");
const far = @import("far");
const lanes = @import("lanes.zig");

const linux = std.os.linux;
const testing = std.testing;
const drive = deck.disk.drive;
const volume = deck.disk.volume;
const Disk = deck.threads.Disk;
const Socket = board.usb.Socket;
const State = std.meta.Tag(volume.State);

/// A block device's name, as the kernel gave it: `sda1`.
pub const Name = deck.disk.volume.Name;

/// How long the kernel may take to find a stick plugged in, or to see one gone. On the unit
/// a stick was readable 2.5 s after it was plugged in.
const found_within_ns = 15 * std.time.ns_per_s;

/// The next block device the kernel adds to, or removes from, a socket: waited for.
pub fn awaitBlock(events: i32, action: os.uevent.Action, socket: Socket) !Name {
    const until = os.sys.monotonicNs() + found_within_ns;
    var buf: [os.uevent.max_message]u8 = undefined;
    while (os.sys.monotonicNs() < until) {
        const event = switch (os.uevent.next(events, &buf)) {
            .event => |event| event,
            .none => {
                far.sleepMs(5);
                continue;
            },
            .lost => {
                std.debug.print("device events were lost while one was waited for\n", .{});
                return error.TestUnexpectedResult;
            },
        };
        if (event.action != action or !std.mem.eql(u8, event.subsystem, "block")) continue;
        if (board.usb.socketOf(event.devpath) != socket) continue;
        return Name.of(event.devname) orelse error.TestUnexpectedResult;
    }
    std.debug.print("no block device was {s} in {s} within {d} s\n", .{ if (action == .add) "added" else "removed", socket.device(), found_within_ns / std.time.ns_per_s });
    return error.TestUnexpectedResult;
}

/// What a block device holds, by its first sector.
pub fn holdsOf(name: *const Name) !drive.Holds {
    var path_buf: [48]u8 = undefined;
    const path = try std.fmt.bufPrintSentinel(&path_buf, "/dev/{s}", .{name.slice()}, 0);
    const fd = os.sys.open(path, .{ .ACCMODE = .RDONLY }, 0) orelse return error.TestUnexpectedResult;
    defer os.sys.close(fd);
    var sector: [drive.sector_bytes]u8 = undefined;
    var have: usize = 0;
    while (have < sector.len) {
        const got = os.sys.read(fd, sector[have..]).bytes;
        if (got.len == 0) return error.TestUnexpectedResult;
        have += got.len;
    }
    return drive.holds(&sector);
}

/// Ask for a stick in a socket and wait for the kernel to find its volume: of the block
/// devices it adds there, a disk and its partition, the one that holds exFAT.
pub fn plugged(events: i32, socket: Socket) !Name {
    far.stickPlug(socket);
    while (true) {
        const name = try awaitBlock(events, .add, socket);
        if (try holdsOf(&name) == .exfat) return name;
    }
}

/// Ask for a socket's stick to be pulled and wait for the kernel to take its volume away.
pub fn pulled(events: i32, socket: Socket, name: *const Name) !void {
    far.stickPull(socket);
    while (true) {
        const gone = try awaitBlock(events, .remove, socket);
        if (gone.eql(name.*)) return;
    }
}

/// How long the thread may take to come to a state: the kernel finding a stick is most of
/// it (2.5 s on the unit).
const within_ns = 15 * std.time.ns_per_s;

/// What the thread says a socket's drive is: one attempt, as any reader makes; null when
/// the read met a write.
pub fn said(shared: *Disk.Shared, socket: Socket) ?volume.State {
    return if (driveSaid(shared, socket)) |is| is.state else null;
}

/// All the thread says of a socket's drive: one attempt, null when the read met a write.
fn driveSaid(shared: *Disk.Shared, socket: Socket) ?Disk.Drive {
    var is: Disk.Drive = undefined;
    return if (shared.drive[@backingInt(socket)].read(&is) != null) is else null;
}

/// Wait until the thread says this of the saves of a present drive's settings.
pub fn awaitSaving(shared: *Disk.Shared, socket: Socket, want: deck.disk.preferences.Saving, within_ms: u64) !void {
    const until = os.sys.monotonicNs() + within_ms * std.time.ns_per_ms;
    var last: ?Disk.Drive = null;
    while (os.sys.monotonicNs() < until) : (far.sleepMs(5)) {
        last = driveSaid(shared, socket) orelse continue;
        if (last.?.state == .present and last.?.saving == want) return;
    }
    std.debug.print("socket {s}: wanted its saves {t}, last said {?}\n", .{ socket.device(), want, last });
    return error.TestUnexpectedResult;
}

/// Wait until the thread says a socket's drive is in this state.
pub fn awaitState(shared: *Disk.Shared, socket: Socket, want: State) !volume.State {
    return (try awaitDrive(shared, socket, want)).state;
}

/// As `awaitState`: all that was said in the value that first had the state.
pub fn awaitDrive(shared: *Disk.Shared, socket: Socket, want: State) !Disk.Drive {
    const until = os.sys.monotonicNs() + within_ns;
    var last: ?State = null;
    while (os.sys.monotonicNs() < until) {
        if (driveSaid(shared, socket)) |is| {
            if (is.state == want) return is;
            last = is.state;
        }
        far.sleepMs(5);
    }
    std.debug.print("socket {s}: wanted {t}, last said {?t}\n", .{ socket.device(), want, last });
    return error.TestUnexpectedResult;
}

/// A stick in the socket, its drive present and its root empty: what a case of a stick's
/// files begins with. The case pulls it (`stickOut`) on its way out, and on a failed one.
pub fn stickIn(shared: *Disk.Shared, comptime socket: Socket) !void {
    far.stickPlug(socket);
    errdefer far.stickPull(socket);
    _ = try awaitState(shared, socket, .present);
    try clearRoot(switch (socket) {
        .usb_1 => "/run/stick/1",
        .usb_2 => "/run/stick/2",
    });
}

/// The socket's stick pulled, and its drive gone.
pub fn stickOut(shared: *Disk.Shared, socket: Socket) !void {
    far.stickPull(socket);
    _ = try awaitState(shared, socket, .absent);
}

/// The arena's tables: one for every case, made again by each.
var tracks: deck.arena.Deck = undefined;
/// The arena's pages' memory, and the load regions: mapped by the first case and kept, as
/// the program keeps its own to its end.
var pages: ?[]u8 = null;
var region: ?[]u8 = null;

/// The thread, started as the program starts it.
pub const Running = struct {
    shared: Disk.Shared,
    disk: Disk,
    /// Each deck's report, where a deck's thread publishes it: here a case does.
    reports: [board.decks]deck.core.rt.Published(deck.engine.Report),
    /// And each deck's points.
    points: [board.decks]deck.core.rt.Published(deck.engine.report.Points),

    /// The arena the thread fills.
    pub fn arena(_: *Running) *deck.arena.Deck {
        return &tracks;
    }

    pub fn begin(self: *Running) !void {
        return self.beginWith(.{});
    }

    /// Started with the decks' threads' own reports, as the program's start joins them,
    /// when there are decks' threads; with the case's own otherwise. `held` is where the
    /// controls thread would publish the settings it holds, when a case does.
    /// What a case hands the thread beside the arena, as the program's start hands it.
    pub const With = struct {
        decks: ?*[board.decks]deck.threads.deck.Shared = null,
        held: ?*deck.core.rt.Published(deck.disk.preferences.Preferences) = null,
        peers: ?*deck.core.rt.PublishedList(deck.net.Found, deck.config.net.peers) = null,
        ours: ?deck.core.ids.Uid = null,
        /// The room asked for waiting device events: little, for a case that wants them dropped.
        events_room: ?u31 = null,
    };

    pub fn beginWith(self: *Running, with: With) !void {
        if (pages == null) pages = os.sys.mapAnonymous(deck.arena.Deck.memory_bytes).?;
        if (region == null) region = os.sys.mapAnonymous(deck.disk.Loader.region_bytes).?;
        tracks.init(pages.?);
        try self.shared.init();
        self.reports = @splat(.{});
        self.points = @splat(.{});
        for (&self.shared.report, &self.reports, 0..) |*where, *report, d| where.* = if (with.decks) |of| &of[d].report else report;
        for (&self.shared.points, &self.points, 0..) |*where, *points, d| where.* = if (with.decks) |of| &of[d].points else points;
        self.shared.preferences = with.held;
        self.shared.peers = with.peers;
        self.shared.ours = with.ours;
        self.shared.events_room = with.events_room;
        self.disk.init(&self.shared, &tracks, region.?);
        try self.disk.start();
        try testing.expectEqual(deck.Thread.Placed.in_place, self.disk.thread.awaitInPlace(5 * std.time.ns_per_s));
    }

    pub fn end(self: *Running) void {
        self.disk.stop();
        self.shared.deinit();
    }
};

/// Write a file in a mounted drive's root by plain calls, and have the drive hold it: a
/// test's own preparation, which leaves the volume one that may be pulled.
pub fn putFile(comptime path: [*:0]const u8, bytes: []const u8) !void {
    const fd = os.sys.open(path, .{ .ACCMODE = .WRONLY, .CREAT = true, .TRUNC = true }, 0o644) orelse return error.TestUnexpectedResult;
    defer os.sys.close(fd);
    var at: usize = 0;
    while (at < bytes.len) at += os.sys.write(fd, bytes[at..]).wrote;
    try testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.syncfs(fd)));
}

/// Fill a mounted stick with one file, until the kernel says there is no room.
pub fn fillStick(comptime path: [*:0]const u8) !void {
    const fd = os.sys.open(path, .{ .ACCMODE = .WRONLY, .CREAT = true, .TRUNC = true }, 0o644) orelse return error.TestUnexpectedResult;
    defer os.sys.close(fd);
    const some: [64 * 1024]u8 = @splat(0);
    while (true) {
        const rc = linux.write(fd, &some, some.len);
        if (linux.errno(rc) == .NOSPC) break;
        try testing.expectEqual(linux.E.SUCCESS, linux.errno(rc));
    }
    try testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.syncfs(fd)));
}

/// Give a file the test put the time a computer with a clock would have: this machine has
/// none, and a stick's file system stamps every file written without one 1 January 1980.
pub fn stampFile(comptime path: [*:0]const u8, seconds: i64) !void {
    const times = [2]linux.timespec{ .{ .sec = @intCast(seconds), .nsec = 0 }, .{ .sec = @intCast(seconds), .nsec = 0 } };
    try testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.utimensat(linux.AT.FDCWD, path, &times, 0)));
    linux.sync();
}

/// Take a file the test put away again, and have the drive hold that.
pub fn takeFile(comptime path: [*:0]const u8) !void {
    try testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.unlink(path)));
    linux.sync();
}

/// How much of a file is read to see whether its stick is slow: several of the kernel's
/// requests of a stick, since the first ones pass a limit at the stick's own speed.
const probe_bytes = 256 * 1024;

/// Have a socket's stick read no faster than `bytes_a_second`, and return once it does. What
/// was asked of the runner before this is then done too: it acts on marks in their order.
pub fn slowStick(socket: Socket, comptime path: [*:0]const u8, bytes_a_second: u64) !void {
    far.stickSlow(socket, bytes_a_second, 0);
    return awaitPace(socket, path, bytes_a_second, .slow);
}

/// Take away the limit `slowStick` gave a socket's stick, `bytes_a_second`, and return once
/// it is gone. What was asked of the runner before this is then done too.
pub fn freeStick(socket: Socket, comptime path: [*:0]const u8, bytes_a_second: u64) !void {
    far.stickSlow(socket, 0, 0);
    return awaitPace(socket, path, bytes_a_second, .free);
}

const Pace = enum { slow, free };

/// Wait until a socket's stick is seen to read under a limit of `bytes_a_second`, or free of
/// it. The limit holds only for what is asked of the stick after it, so the pace is seen
/// in the stick: `path`, a file on it of `probe_bytes` or more, is read afresh until that has
/// taken an eighth of the time the limit makes it, or less for a free one, twice in a row:
/// one long read may be a host that stood still, and one short one what the limit lets
/// through at once. An eighth, because the limit is kept on the host's clock and a counted
/// machine's goes slower; a stick at its own speed is far under it. The kernel holds nothing
/// of what was read afterwards; what it read ahead of that may remain.
fn awaitPace(socket: Socket, comptime path: [*:0]const u8, bytes_a_second: u64, want: Pace) !void {
    const slow_ns = probe_bytes * std.time.ns_per_s / bytes_a_second / 8;
    const until = os.sys.monotonicNs() + within_ns;
    var took: u64 = 0;
    var probes: u32 = 0;
    var seen: u32 = 0;
    while (os.sys.monotonicNs() < until) {
        try forgetFiles();
        const began = os.sys.monotonicNs();
        try readStart(path, probe_bytes);
        took = os.sys.monotonicNs() - began;
        probes += 1;
        const pace: Pace = if (took >= slow_ns) .slow else .free;
        seen = if (pace == want) seen + 1 else 0;
        if (seen == 2) {
            std.debug.print("{s}: {t} at probe {d}: {d} ms, {d} ms is slow\n", .{ socket.device(), want, probes, took / std.time.ns_per_ms, slow_ns / std.time.ns_per_ms });
            return forgetFiles();
        }
    }
    std.debug.print("{s}: not {t} after {d} probes: the last took {d} ms, {d} ms is slow\n", .{ socket.device(), want, probes, took / std.time.ns_per_ms, slow_ns / std.time.ns_per_ms });
    return error.TestUnexpectedResult;
}

/// Read a file's first `bytes` and keep none of them.
fn readStart(comptime path: [*:0]const u8, bytes: usize) !void {
    const fd = os.sys.open(path, .{ .ACCMODE = .RDONLY }, 0) orelse return error.TestUnexpectedResult;
    defer os.sys.close(fd);
    var buf: [16 * 1024]u8 = undefined;
    var got: usize = 0;
    while (got < bytes) switch (os.sys.read(fd, &buf)) {
        .bytes => |read| if (read.len == 0) return error.TestUnexpectedResult else {
            got += read.len;
        },
        .err => return error.TestUnexpectedResult,
    };
}

/// How many commands a mounted drive's disk has answered with an error since it was plugged,
/// by the kernel's count of them.
pub fn failedCommands(partition: []const u8) !u32 {
    var where: [96]u8 = undefined;
    const path = try std.fmt.bufPrintSentinel(&where, "/sys/class/block/{s}/../device/ioerr_cnt", .{partition}, 0);
    var text: [32]u8 = undefined;
    return switch (os.sys.readFile(path, &text)) {
        .whole => |whole| std.fmt.parseInt(u32, std.mem.trim(u8, whole, "\n"), 0),
        else => error.TestUnexpectedResult,
    };
}

/// Have the kernel forget what it holds of every file: the next read of one is the stick's.
pub fn forgetFiles() !void {
    const fd = os.sys.open("/proc/sys/vm/drop_caches", .{ .ACCMODE = .WRONLY }, 0) orelse return error.TestUnexpectedResult;
    defer os.sys.close(fd);
    try testing.expectEqual(@as(usize, 1), os.sys.write(fd, "3").wrote);
}

// ---- the browser, and LOAD as a hand asks it

const browser = deck.disk.browser;

/// The browser's next page that is ready and of another generation than `after`.
pub fn awaitPage(shared: *Disk.Shared, after: ?u32) !browser.View {
    const until = os.sys.monotonicNs() + within_ns;
    var view: browser.View = undefined;
    while (os.sys.monotonicNs() < until) {
        if (shared.browser.read(&view) != null and view.state == .ready and (after == null or after.? != view.generation)) return view;
        far.sleepMs(5);
    }
    return error.TestUnexpectedResult;
}

/// The browser moved, as the controls thread asks it: its next page waited for.
pub fn browse(shared: *Disk.Shared, action: browser.Action, generation: u32) !browser.View {
    try testing.expect(shared.requests.push(&.{ .browse = action }));
    os.sys.signal(shared.wake);
    return awaitPage(shared, generation);
}

/// The browser at a source's root, listed afresh: back to the first page by UP, the source
/// waited for until it is there, then entered.
pub fn browseTo(shared: *Disk.Shared, source: browser.Source) !browser.View {
    var view = try awaitPage(shared, null);
    while (view.place != null) view = try browse(shared, .{ .up = view.generation }, view.generation);
    const row = browser.rowOf(source);
    const until = os.sys.monotonicNs() + within_ns;
    while (!view.rows[row].opens()) {
        if (os.sys.monotonicNs() >= until) return error.TestUnexpectedResult;
        far.sleepMs(5);
        view = try awaitPage(shared, null);
    }
    return browse(shared, .{ .enter = .{ .generation = view.generation, .row = row } }, view.generation);
}

/// LOAD into a deck as a hand asks it: the browser at the source's root, the row that names
/// `name` chosen, and its load asked.
pub fn loadNamed(shared: *Disk.Shared, deck_of: board.Deck, source: browser.Source, name: []const u8) !void {
    const view = try browseTo(shared, source);
    const row: u8 = for (view.rows[0..view.count], 0..) |*r, i| {
        if (std.mem.eql(u8, r.name.slice(), name)) break @intCast(i);
    } else {
        std.debug.print("no row names {s} in {s}\n", .{ name, view.path.slice() });
        return error.TestUnexpectedResult;
    };
    try lanes.load(shared, deck_of, .{ .generation = view.generation, .row = row });
}

/// Take away every file of a mounted drive's root, whatever case left it: the kernel's own
/// records of a directory's entries, a file's kind 8, its name after 19 bytes.
pub fn clearRoot(comptime path: [*:0]const u8) !void {
    const dir = os.sys.open(path, .{ .ACCMODE = .RDONLY, .DIRECTORY = true }, 0) orelse return error.TestUnexpectedResult;
    defer os.sys.close(dir);
    var buf: [4096]u8 align(8) = undefined;
    while (true) {
        const got = linux.getdents64(dir, &buf, buf.len);
        try testing.expect(!os.sys.failed(got));
        if (got == 0) break;
        var at: usize = 0;
        while (at < got) {
            const len = std.mem.readInt(u16, buf[at + 16 ..][0..2], .little);
            const name: [*:0]const u8 = @ptrCast(buf[at + 19 ..].ptr);
            if (buf[at + 18] == 8) try testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.unlinkat(dir, name, 0)));
            at += len;
        }
    }
    linux.sync();
}

/// A FLAC frame header's check: CRC-8, polynomial 0x07.
pub fn crc8(bytes: []const u8) u8 {
    var crc: u8 = 0;
    for (bytes) |b| {
        crc ^= b;
        for (0..8) |_| crc = if (crc & 0x80 != 0) (crc << 1) ^ 0x07 else crc << 1;
    }
    return crc;
}

/// A FLAC frame's check: CRC-16, polynomial 0x8005.
pub fn crc16(bytes: []const u8) u16 {
    var crc: u16 = 0;
    for (bytes) |b| {
        crc ^= @as(u16, b) << 8;
        for (0..8) |_| crc = if (crc & 0x8000 != 0) (crc << 1) ^ 0x8005 else crc << 1;
    }
    return crc;
}

/// Bytes a test puts together, in a buffer of its own.
pub const Made = struct {
    buf: []u8,
    len: usize = 0,

    pub fn add(self: *Made, bytes: []const u8) void {
        @memcpy(self.buf[self.len..][0..bytes.len], bytes);
        self.len += bytes.len;
    }

    pub fn word(self: *Made, value: u32, order: std.builtin.Endian) void {
        std.mem.writeInt(u32, self.buf[self.len..][0..4], value, order);
        self.len += 4;
    }

    /// `bytes` in base64, as Serato keeps an object.
    pub fn base64(self: *Made, bytes: []const u8) void {
        const encoder = std.base64.standard.Encoder;
        self.len += encoder.encode(self.buf[self.len..][0..encoder.calcSize(bytes.len)], bytes).len;
    }

    pub fn slice(self: *const Made) []const u8 {
        return self.buf[0..self.len];
    }
};

/// Serato's markers object ("Serato Markers2") holding one hot cue and one stored loop: the
/// version, then base64 of the version and each entry (its name, its length, its body).
pub fn seratoMarkers(out: *Made, cue_index: u8, cue_ms: u32, loop_index: u8, start_ms: u32, end_ms: u32) void {
    var raw_bytes: [64]u8 = undefined;
    var raw: Made = .{ .buf = &raw_bytes };
    raw.add(&.{ 1, 1 });
    // a cue: a zero, its index, its place in milliseconds, a zero, its colour, two zeros,
    // an empty name
    raw.add("CUE\x00");
    raw.word(13, .big);
    raw.add(&.{ 0, cue_index });
    raw.word(cue_ms, .big);
    raw.add(&.{ 0, 0xCC, 0x00, 0x00, 0, 0, 0 });
    // a loop: a zero, its index, its start and its end in milliseconds
    raw.add("LOOP\x00");
    raw.word(10, .big);
    raw.add(&.{ 0, loop_index });
    raw.word(start_ms, .big);
    raw.word(end_ms, .big);
    raw.add(&.{0});
    out.add(&.{ 1, 1 });
    out.base64(raw.slice());
    out.add(&.{0});
}

/// Serato's beat grid object ("Serato BeatGrid") of one marker: the version, the count, the
/// marker's seconds and its tempo, and one byte more.
pub fn seratoGrid(out: *Made, seconds: f32, bpm: f32) void {
    out.add(&.{ 1, 0 });
    out.word(1, .big);
    out.word(@bitCast(seconds), .big);
    out.word(@bitCast(bpm), .big);
    out.add(&.{0});
}

/// An ID3v2.3 general object frame: `data` under the description `name`.
pub fn geobFrame(out: *Made, name: []const u8, data: []const u8) void {
    const lead = "\x00application/octet-stream\x00\x00";
    out.add("GEOB");
    out.word(@intCast(lead.len + name.len + 1 + data.len), .big);
    out.add(&.{ 0, 0 });
    out.add(lead);
    out.add(name);
    out.add(&.{0});
    out.add(data);
}

/// An ID3v2.3 tag around `frames`.
pub fn id3Tag(out: *Made, frames: []const u8) void {
    const size: u32 = @intCast(frames.len);
    out.add(&.{ 'I', 'D', '3', 3, 0, 0, @intCast(size >> 21 & 0x7F), @intCast(size >> 14 & 0x7F), @intCast(size >> 7 & 0x7F), @intCast(size & 0x7F) });
    out.add(frames);
}
