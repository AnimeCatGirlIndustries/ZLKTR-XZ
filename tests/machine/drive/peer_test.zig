//! A track loaded from another device: the disk thread handed a desktop the network thread
//! found, with the key a pairing gave, connects to it on the loopback and resumes; the
//! navigator browses to its audio with no stick in, and LOAD takes the file chosen. The far
//! end is zlktr-core's server link on a thread of the test's, serving a library whose
//! files the test makes, as a desktop's `zlktr serve` serves `lib/<library>/audio/`.
const std = @import("std");
const os = @import("os");
const deck = @import("deck");
const far = @import("far");
const bench = @import("bench.zig");

const linux = std.os.linux;
const testing = std.testing;
const core = deck.core;
const ninep = core.ninep;
const p = ninep.protocol;
const server = ninep.server;
const Disk = deck.threads.Disk;
const lane = deck.disk.lane;
const Arena = deck.arena.Deck;
const Peer = deck.net.Found;
const mdns = core.mdns;

const msize = deck.config.net.msize;
const port = 5641;
const ours: core.ids.Uid = .from(0x0123_4567_89AB_CDEF);
const theirs: core.ids.Uid = .from(0x0FED_CBA9_8765_4321);
const key: ninep.pairing.Key = @splat(0x6B);
const library = "aaaabbbbccccdddd";

/// The tone: two seconds at 44,100 Hz, 16 bits, stereo; the left channel a saw that says
/// where it is, the right its negative.
const tone_frames = 2 * 44_100;
var tone: [44 + tone_frames * 4]u8 = undefined;
var chosen_tone: [44 + tone_frames * 4]u8 = undefined;

fn sampleOf(i: usize) i16 {
    return @intCast(@as(i32, @intCast(i % 20_000)) - 10_000);
}

/// A WAV of the tone, its frames the saw's from its frame `from`: its RIFF header (a `fmt `
/// chunk of PCM, 2 channels, 44,100 Hz, 16 bits) and its frames.
fn makeTone(wav: *[44 + tone_frames * 4]u8, from: usize) void {
    const h = wav[0..44];
    @memcpy(h[0..4], "RIFF");
    std.mem.writeInt(u32, h[4..8], @intCast(wav.len - 8), .little);
    @memcpy(h[8..16], "WAVEfmt ");
    std.mem.writeInt(u32, h[16..20], 16, .little);
    std.mem.writeInt(u16, h[20..22], 1, .little);
    std.mem.writeInt(u16, h[22..24], 2, .little);
    std.mem.writeInt(u32, h[24..28], 44_100, .little);
    std.mem.writeInt(u32, h[28..32], 44_100 * 4, .little);
    std.mem.writeInt(u16, h[32..34], 4, .little);
    std.mem.writeInt(u16, h[34..36], 16, .little);
    @memcpy(h[36..40], "data");
    std.mem.writeInt(u32, h[40..44], tone_frames * 4, .little);
    for (0..tone_frames) |i| {
        std.mem.writeInt(i16, wav[44 + i * 4 ..][0..2], sampleOf(from + i), .little);
        std.mem.writeInt(i16, wav[44 + i * 4 + 2 ..][0..2], -sampleOf(from + i), .little);
    }
}

/// The far end's tree: `lib/`, the library's directory, its `audio/`, and in it a text file
/// whose name comes first and the tone.
const Far = struct {
    /// While set, a read of the tone past its first bytes is answered once it is cleared.
    hold: std.atomic.Value(bool) = .init(false),
    /// Such a read is being held.
    holding: std.atomic.Value(bool) = .init(false),
    /// While set, `b chosen.wav` is gone: another program of the desktop's removed it.
    gone: std.atomic.Value(bool) = .init(false),
    attached: std.atomic.Value(bool) = .init(false),
    walks: std.atomic.Value(u32) = .init(0),
    /// The last line written to `ctl`, and how many were: the count is stored after the
    /// line, so a reader that sees it sees the line whole.
    said: [256]u8 = undefined,
    said_len: usize = 0,
    lines: std.atomic.Value(u32) = .init(0),

    pub const Node = u8;
    const root: Node = 0;
    const lib: Node = 1;
    const lib_dir: Node = 2;
    const audio: Node = 3;
    const notes: Node = 4;
    const wav: Node = 5;
    const chosen_wav: Node = 6;
    const ctl: Node = 7;
    const notes_text = "not a wave file";

    fn isDir(node: Node) bool {
        return node <= audio;
    }

    fn nameOf(node: Node) []const u8 {
        return switch (node) {
            root => "/",
            lib => "lib",
            lib_dir => library,
            audio => "audio",
            notes => "0 notes.txt",
            chosen_wav => "b chosen.wav",
            ctl => "ctl",
            else => "a tone.wav",
        };
    }

    fn bytesOf(node: Node) []const u8 {
        return switch (node) {
            notes => notes_text,
            wav => &tone,
            chosen_wav => &chosen_tone,
            else => "",
        };
    }

    fn children(node: Node) []const Node {
        return switch (node) {
            root => &.{ lib, ctl },
            lib => &.{lib_dir},
            lib_dir => &.{audio},
            audio => &.{ chosen_wav, wav, notes },
            else => &.{},
        };
    }

    fn qid(node: Node) p.Qid {
        return .{ .type = if (isDir(node)) p.qid_type.dir else p.qid_type.file, .version = 1, .path = node };
    }

    fn statOf(node: Node, text: []u8) p.Stat {
        const n = nameOf(node);
        @memcpy(text[0..n.len], n);
        return .{ .type = 0, .dev = 0, .qid = qid(node), .mode = if (isDir(node)) p.dm.dir | 0o555 else 0o444, .atime = 0, .mtime = 0, .length = bytesOf(node).len, .name = text[0..n.len], .uid = "", .gid = "", .muid = "" };
    }

    pub fn attach(self: *Far, _: []const u8, _: server.Peer, _: server.Token) server.Answer(server.Attached(Node)) {
        self.attached.store(true, .release);
        return .{ .done = .{ .node = root, .qid = qid(root) } };
    }

    pub fn walk(self: *Far, _: Node, from: Node, names: []const []const u8, qids: *[p.max_walk_names]p.Qid, _: server.Token) server.Answer(server.Walked(Node)) {
        _ = self.walks.fetchAdd(1, .release);
        var at = from;
        for (names, 0..) |name, i| {
            const next = for (children(at)) |c| {
                if (std.mem.eql(u8, nameOf(c), name) and !(c == chosen_wav and self.gone.load(.acquire))) break c;
            } else return if (i == 0) .{ .refused = .no_such_file } else .{ .done = .{ .count = @intCast(i), .node = at } };
            at = next;
            qids[i] = qid(at);
        }
        return .{ .done = .{ .count = @intCast(names.len), .node = at } };
    }

    pub fn stat(_: *Far, node: Node, text: []u8, _: server.Token) server.Answer(p.Stat) {
        return .{ .done = statOf(node, text) };
    }

    pub fn open(_: *Far, node: Node, _: u8, _: server.Token) server.Answer(server.Opened(Node)) {
        return .{ .done = .{ .node = node, .qid = qid(node), .iounit = 0 } };
    }

    pub fn create(_: *Far, _: Node, _: []const u8, _: u32, _: u8, _: server.Token) server.Answer(server.Opened(Node)) {
        return .{ .refused = .read_only };
    }

    pub fn read(self: *Far, node: Node, offset: u64, into: []u8, _: server.Token) server.Answer(u32) {
        // a read of the tone past its start held while the test says: one the deck has in
        // flight for as long as the test likes, within its deadline
        if (node == wav and offset != 0 and self.hold.load(.acquire)) {
            self.holding.store(true, .release);
            while (self.hold.load(.acquire)) far.sleepMs(2);
            self.holding.store(false, .release);
        }
        if (isDir(node)) {
            // a directory's entries, whole, from the start
            if (offset != 0) return .{ .done = 0 };
            var n: usize = 0;
            for (children(node)) |c| {
                var text: [32]u8 = undefined;
                const entry = ninep.codec.encodeStat(into[n..], statOf(c, &text)) catch break;
                n += entry.len;
            }
            return .{ .done = @intCast(n) };
        }
        const bytes = bytesOf(node);
        if (offset >= bytes.len) return .{ .done = 0 };
        const at: usize = @intCast(offset);
        const n = @min(into.len, bytes.len - at);
        @memcpy(into[0..n], bytes[at..][0..n]);
        return .{ .done = @intCast(n) };
    }

    pub fn write(self: *Far, node: Node, offset: u64, bytes: []const u8, _: server.Token) server.Answer(u32) {
        if (node != ctl or offset != 0 or bytes.len > self.said.len) return .{ .refused = .read_only };
        @memcpy(self.said[0..bytes.len], bytes);
        self.said_len = bytes.len;
        _ = self.lines.fetchAdd(1, .release);
        return .{ .done = @intCast(bytes.len) };
    }

    pub fn remove(_: *Far, _: Node, _: server.Token) server.Answer(void) {
        return .{ .refused = .read_only };
    }

    pub fn wstat(_: *Far, _: Node, _: p.Stat, _: server.Token) server.Answer(void) {
        return .{ .refused = .read_only };
    }

    pub fn clunk(_: *Far, _: Node) void {}
    pub fn forget(_: *Far, _: server.Token) void {}

    pub fn pairing(_: *Far, _: core.ids.Uid) server.Pairing {
        return .{ .server = theirs, .shown = null, .session = key, .now = .from(1), .random = @splat(0x5A) };
    }

    pub fn judged(_: *Far, _: server.Judged) bool {
        return false; // no code is shown here: the deck resumes with its key
    }
};

/// The far end's side of the connection: zlktr-core's server link over its tree, holding as
/// many requests as the deck keeps outstanding.
const FarLink = ninep.link.Server(Far, .{ .fids = 16, .pending = deck.config.files.peer_in_flight }, msize);

/// The far end: one connection accepted on the loopback and answered until it ends.
const FarEnd = struct {
    listener: i32,
    connection: std.atomic.Value(i32) = .init(-1),
    finished: std.atomic.Value(bool) = .init(false),
    far: Far = .{},
    link: FarLink = undefined,

    fn run(self: *FarEnd) void {
        defer self.finished.store(true, .release);
        const rc = linux.accept4(self.listener, null, null, linux.SOCK.CLOEXEC);
        if (linux.errno(rc) != .SUCCESS) return;
        const fd: i32 = @intCast(rc);
        self.connection.store(fd, .release);
        defer os.sys.close(fd);
        self.link.init();
        while (true) {
            // every whole message that has arrived, and each reply as it is ready
            while (true) {
                switch (self.link.step(&self.far)) {
                    .answered => continue,
                    .drop => return,
                    .idle => {},
                }
                const bytes = self.link.pending() orelse break;
                if (!writeAll(fd, bytes)) return;
                self.link.sent(bytes.len);
            }
            const space = self.link.space();
            if (space.len == 0) return;
            const got = linux.read(fd, space.ptr, space.len);
            if (linux.errno(got) != .SUCCESS or got == 0) return;
            self.link.arrived(got);
        }
    }

    fn writeAll(fd: i32, bytes: []const u8) bool {
        var at: usize = 0;
        while (at < bytes.len) {
            const rc = linux.write(fd, bytes[at..].ptr, bytes.len - at);
            if (linux.errno(rc) != .SUCCESS) return false;
            at += rc;
        }
        return true;
    }
};

var far_end: FarEnd = undefined;
var heard: [4096][2]f32 = undefined;
// Net's connection and decode storage belongs in placed memory, as in the app.
var notifying_net: deck.threads.Net = undefined;
var notifying_shared: deck.threads.Net.Shared = undefined;

/// The loopback up for the case where it is down, as on the emulator's test machine, and
/// down again after: whether it was brought up here.
fn loopbackUp() !bool {
    var flags: [16]u8 = undefined;
    const text = std.mem.trimEnd(u8, os.sys.readFile("/sys/class/net/lo/flags", &flags).whole, "\n");
    if (try std.fmt.parseInt(u32, text[2..], 16) & 1 == 1) return false;
    try testing.expectEqual(linux.E.SUCCESS, os.net.bringUp("lo"));
    return true;
}

fn loopbackDown() void {
    var request: extern struct { name: [16]u8, flags: u16, pad: [22]u8 } = undefined;
    @memset(std.mem.asBytes(&request), 0);
    @memcpy(request.name[0..2], "lo");
    const sock = linux.socket(linux.AF.INET, linux.SOCK.DGRAM | linux.SOCK.CLOEXEC, 0);
    if (linux.errno(sock) != .SUCCESS) return;
    defer os.sys.close(@intCast(sock));
    if (os.sys.ioctl(@intCast(sock), 0x8913, @intFromPtr(&request)) != .SUCCESS) return;
    request.flags &= ~@as(u16, 1);
    _ = os.sys.ioctl(@intCast(sock), 0x8914, @intFromPtr(&request));
}

fn saidOf(shared: *Disk.Shared, l: u8) ?lane.Said {
    var said: lane.Said = undefined;
    return if (shared.lane[l].read(&said) != null) said else null;
}

/// What these cases wait for of a lane: `ready` and `gone` of the track it holds, `refused`
/// and `loading` of the load asked, `empty` holding and asking nothing.
const Wanted = enum { empty, loading, ready, gone, refused };

fn says(said: lane.Said, want: Wanted) bool {
    return switch (want) {
        .empty => said.held == .none and said.asked == .none,
        .loading => said.asked == .loading,
        .ready => said.held == .ready,
        .gone => said.held == .gone,
        .refused => said.asked == .refused,
    };
}

fn awaitLane(shared: *Disk.Shared, l: u8, want: Wanted) !lane.Said {
    const until = os.sys.monotonicNs() + 15 * std.time.ns_per_s;
    while (os.sys.monotonicNs() < until) {
        if (saidOf(shared, l)) |said| if (says(said, want)) return said;
        far.sleepMs(5);
    }
    const last = saidOf(shared, l);
    if (last) |said| std.debug.print("lane {d}: wanted {t}, last held {t} and asked {t}\n", .{ l, want, said.held, said.asked });
    if (last) |said| if (said.asked == .refused) std.debug.print("refused: {t}\n", .{said.asked.refused.why});
    return error.TestUnexpectedResult;
}

fn awaitPeer(shared: *Disk.Shared, want: deck.net.Outgoing.State, within_ns: u64) !deck.net.Outgoing {
    const until = os.sys.monotonicNs() + within_ns;
    var is: deck.net.Outgoing = undefined;
    while (os.sys.monotonicNs() < until) {
        if (shared.peer.read(&is) != null and is.state == want) return is;
        far.sleepMs(5);
    }
    return error.TestUnexpectedResult;
}

fn awaitBrowser(shared: *Disk.Shared, after: ?u32) !deck.disk.browser.View {
    const until = os.sys.monotonicNs() + 15 * std.time.ns_per_s;
    var view: deck.disk.browser.View = undefined;
    while (os.sys.monotonicNs() < until) {
        if (shared.browser.read(&view) != null and view.state == .ready and (after == null or after.? != view.generation)) return view;
        far.sleepMs(5);
    }
    return error.TestUnexpectedResult;
}

fn browse(shared: *Disk.Shared, action: deck.disk.browser.Action, generation: u32) !deck.disk.browser.View {
    try testing.expect(shared.requests.push(&.{ .browse = action }));
    os.sys.signal(shared.wake);
    return awaitBrowser(shared, generation);
}

/// The browser's first page entered at the desktop, once it is a source there: its `lib`.
fn enterDesktop(shared: *Disk.Shared) !deck.disk.browser.View {
    const until = os.sys.monotonicNs() + 15 * std.time.ns_per_s;
    while (os.sys.monotonicNs() < until) {
        const first = try awaitBrowser(shared, null);
        if (first.place == null and first.present.peer) return browse(shared, .{ .enter = .{ .generation = first.generation, .row = deck.disk.browser.Source.all.len - 1 } }, first.generation);
        far.sleepMs(5);
    }
    return error.TestUnexpectedResult;
}

test "a desktop found with a key is reached; the navigator's chosen file reaches the deck cache; stale and unsupported choices never load another file; the far end going leaves the track gone" {
    makeTone(&tone, 0);
    makeTone(&chosen_tone, 2_000);
    const brought = try loopbackUp();
    defer if (brought) loopbackDown();

    // the far end, listening on the loopback
    const rc = linux.socket(linux.AF.INET, linux.SOCK.STREAM | linux.SOCK.CLOEXEC, 0);
    try testing.expectEqual(linux.E.SUCCESS, linux.errno(rc));
    const listener: i32 = @intCast(rc);
    defer os.sys.close(listener);
    const one: c_int = 1;
    _ = linux.setsockopt(listener, linux.SOL.SOCKET, linux.SO.REUSEADDR, std.mem.asBytes(&one), @sizeOf(c_int));
    const address: linux.sockaddr.in = .{ .port = std.mem.nativeToBig(u16, port), .addr = std.mem.nativeToBig(u32, 0x7F00_0001) };
    try testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.bind(listener, @ptrCast(&address), @sizeOf(linux.sockaddr.in))));
    try testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.listen(listener, 1)));
    far_end = .{ .listener = listener };
    const thread = try std.Thread.spawn(.{}, FarEnd.run, .{&far_end});
    // on every way out: a far end still waiting to accept is woken, and joined
    defer {
        _ = linux.shutdown(listener, linux.SHUT.RDWR);
        thread.join();
    }

    // the desktop as the network thread publishes it: found, with the key a pairing gave
    var peers: core.rt.PublishedList(Peer, deck.config.net.peers) = .{};
    var desktop: Peer = .{ .peer = .{ .uid = theirs, .kind = .desktop, .address4 = .{ 127, 0, 0, 1 }, .port = port, .until_ns = std.math.maxInt(u64) }, .key = key };
    @memcpy(desktop.peer.name[0..6], "Studio");
    desktop.peer.name_len = 6;
    try testing.expect(peers.publish(&.{desktop}));

    var running: bench.Running = undefined;
    try running.beginWith(.{ .peers = &peers, .ours = ours });
    defer running.end();
    const shared = &running.shared;
    const reached = try awaitPeer(shared, .present, 15 * std.time.ns_per_s);
    try testing.expectEqualStrings("Studio", reached.name[0..reached.name_len]);

    // A discovery goodbye/expiry, then a conflicting endpoint claiming the same UID,
    // must not replace a live authenticated socket. The following browse and LOAD
    // still use it, even though the newly advertised port cannot be connected to.
    try testing.expect(peers.publish(&.{}));
    var conflict = desktop;
    conflict.peer.port = 0;
    @memcpy(conflict.peer.name[0..5], "Other");
    conflict.peer.name_len = 5;
    try testing.expect(peers.publish(&.{conflict}));

    // Browse the served libraries to their audio, then LOAD the highlighted second
    // playable file. Its distinct samples prove this did not load the first file.
    var page = try enterDesktop(shared);
    try testing.expect(page.place.? == .peer);
    try testing.expectEqualStrings(library, page.rows[0].name.slice());
    page = try browse(shared, .{ .enter = .{ .generation = page.generation, .row = 0 } }, page.generation);
    try testing.expectEqualStrings("audio", page.rows[0].name.slice());
    page = try browse(shared, .{ .enter = .{ .generation = page.generation, .row = 0 } }, page.generation);
    try testing.expectEqual(@as(u8, 3), page.count);
    try testing.expectEqualStrings("b chosen.wav", page.rows[2].name.slice());
    const held_peer = try awaitPeer(shared, .present, 15 * std.time.ns_per_s);
    try testing.expectEqual(@as(u16, port), held_peer.port);
    try testing.expectEqualStrings("Studio", held_peer.nameText());
    const choice: deck.disk.browser.Selection = .{ .generation = page.generation, .row = 2 };
    const left = lane.of(.left);
    try testing.expect(shared.requests.push(&.{ .load = .{ .deck = .left, .request = 3, .choice = choice } }));
    os.sys.signal(shared.wake);
    const ready = (try awaitLane(shared, left, .ready)).held.ready;
    try testing.expectEqual(@as(u32, 3), ready.request);
    try testing.expectEqual(@as(u32, tone_frames), ready.frames);
    try testing.expectEqualStrings("b chosen.wav", ready.name.slice());
    const arena = running.arena();
    try testing.expectEqual(@as(u32, 0), deck.arena.read.run(Arena, arena, ready.loaded, 0, &heard));
    for (heard[0..4096], 0..) |frame, i| {
        const want: f32 = @as(f32, @floatFromInt(@as(i32, sampleOf(2_000 + i)) * 256)) * deck.arena.sample.scale;
        try testing.expectEqual(want, frame[0]);
        try testing.expectEqual(-want, frame[1]);
    }

    // The left deck's load is heard for as long as counts as a play, as the controls
    // thread says it once: the device the file was read from is told on its ctl, with the
    // library, the file's version as its open gave it and its path under the library's
    // audio. A play of a load the lane no longer holds makes nothing.
    try testing.expect(shared.requests.push(&.{ .played = .{ .deck = .left, .request = 99 } }));
    try testing.expect(shared.requests.push(&.{ .played = .{ .deck = .left, .request = 3 } }));
    os.sys.signal(shared.wake);
    {
        const until = os.sys.monotonicNs() + 5 * std.time.ns_per_s;
        while (far_end.far.lines.load(.acquire) == 0 and os.sys.monotonicNs() < until) far.sleepMs(5);
        try testing.expectEqual(@as(u32, 1), far_end.far.lines.load(.acquire));
        const said = try core.ctl.parsePlayed(far_end.far.said[0..far_end.far.said_len]);
        try testing.expectEqual(try std.fmt.parseInt(u64, library, 16), said.library.value());
        try testing.expectEqual(@as(u32, 1), said.what.file.version);
        try testing.expectEqualStrings("b chosen.wav", said.what.file.path);
        try testing.expectEqual(@as(u8, '\n'), far_end.far.said[far_end.far.said_len - 1]);
        // nothing more is written for it: one play, one line
        far.sleepMs(100);
        try testing.expectEqual(@as(u32, 1), far_end.far.lines.load(.acquire));
    }

    // Selecting an unsupported file fails that file; it does not pick a nearby track.
    try testing.expect(shared.requests.push(&.{ .load = .{ .deck = .right, .request = 30, .choice = .{ .generation = page.generation, .row = 0 } } }));
    os.sys.signal(shared.wake);
    try testing.expectEqual(@as(u32, 30), (try awaitLane(shared, lane.of(.right), .refused)).asked.refused.request);

    // A file gone since its folder was listed is refused when it is chosen, no other taken.
    far_end.far.gone.store(true, .release);
    try testing.expect(shared.requests.push(&.{ .load = .{ .deck = .right, .request = 32, .choice = choice } }));
    os.sys.signal(shared.wake);
    const gone_by = os.sys.monotonicNs() + 5 * std.time.ns_per_s;
    var gone = try awaitLane(shared, lane.of(.right), .refused);
    while (gone.asked.refused.request != 32 and os.sys.monotonicNs() < gone_by) : (far.sleepMs(5)) gone = try awaitLane(shared, lane.of(.right), .refused);
    try testing.expectEqual(@as(u32, 32), gone.asked.refused.request);
    try testing.expectEqual(deck.core.Refusal.open_failed, gone.asked.refused.why);
    far_end.far.gone.store(false, .release);

    // A refresh makes the old row stale. It cannot replace the existing left cache.
    page = try browse(shared, .{ .refresh = page.generation }, page.generation);
    try testing.expect(shared.requests.push(&.{ .load = .{ .deck = .left, .request = 31, .choice = choice } }));
    os.sys.signal(shared.wake);
    const stale = try awaitLane(shared, left, .refused);
    try testing.expectEqual(@as(u32, 31), stale.asked.refused.request);
    try testing.expectEqual(deck.core.Refusal.unknown_item, stale.asked.refused.why);
    // and the lane still says the track it holds, so the screen draws it
    try testing.expectEqual(@as(u32, 3), stale.held.ready.request);
    try testing.expectEqual(@as(u32, 0), deck.arena.read.run(Arena, arena, ready.loaded, 0, &heard));

    // a load let go of while a read of its is in flight: the next asked of the same lane is
    // the file chosen for it, and the first is never ready. (That the held read is given up
    // at once, its request flushed, is `tests/system/deck/peer_test.zig`'s case: this far end
    // answers one request at a time, so nothing else of it moves while it holds a read.)
    const right = lane.of(.right);
    far_end.far.hold.store(true, .release);
    // a case that fails lets the far end go on, so that it can be joined
    errdefer far_end.far.hold.store(false, .release);
    try testing.expect(shared.requests.push(&.{ .load = .{ .deck = .right, .request = 4, .choice = .{ .generation = page.generation, .row = 1 } } }));
    os.sys.signal(shared.wake);
    const held_by = os.sys.monotonicNs() + 15 * std.time.ns_per_s;
    while (!far_end.far.holding.load(.acquire) and os.sys.monotonicNs() < held_by) far.sleepMs(5);
    try testing.expect(far_end.far.holding.load(.acquire));
    try testing.expect(shared.requests.push(&.{ .load = .{ .deck = .right, .request = 5, .choice = .{ .generation = page.generation, .row = 2 } } }));
    os.sys.signal(shared.wake);
    const asked_by = os.sys.monotonicNs() + 15 * std.time.ns_per_s;
    while (os.sys.monotonicNs() < asked_by) {
        if (saidOf(shared, right)) |said| if (said.asked == .loading and said.asked.loading.request == 5) break;
        far.sleepMs(5);
    }
    try testing.expectEqual(@as(?u32, 5), if (saidOf(shared, right)) |said| (if (said.asked == .loading) said.asked.loading.request else null) else null);
    far_end.far.hold.store(false, .release);
    const second = (try awaitLane(shared, right, .ready)).held.ready;
    try testing.expectEqual(@as(u32, 5), second.request);
    try testing.expectEqualStrings("b chosen.wav", second.name.slice());
    try testing.expectEqual(@as(u32, 0), deck.arena.read.run(Arena, arena, second.loaded, 0, &heard));
    for (heard[0..4096], 0..) |frame, i| try testing.expectEqual(@as(f32, @floatFromInt(@as(i32, sampleOf(2_000 + i)) * 256)) * deck.arena.sample.scale, frame[0]);

    // the cable cut: the far end's connection ends; the peer goes, and its track is gone
    _ = linux.shutdown(far_end.connection.load(.acquire), linux.SHUT.RDWR);
    _ = try awaitPeer(shared, .none, 15 * std.time.ns_per_s);
    _ = try awaitLane(shared, left, .gone);
}

test "a peer that proves the saved key but names another server UID is closed before browsing" {
    const brought = try loopbackUp();
    defer if (brought) loopbackDown();
    const rc = linux.socket(linux.AF.INET, linux.SOCK.STREAM | linux.SOCK.CLOEXEC, 0);
    try testing.expectEqual(linux.E.SUCCESS, linux.errno(rc));
    const listener: i32 = @intCast(rc);
    defer os.sys.close(listener);
    const one: c_int = 1;
    _ = linux.setsockopt(listener, linux.SOL.SOCKET, linux.SO.REUSEADDR, std.mem.asBytes(&one), @sizeOf(c_int));
    const address: linux.sockaddr.in = .{ .port = std.mem.nativeToBig(u16, port), .addr = std.mem.nativeToBig(u32, 0x7F00_0001) };
    try testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.bind(listener, @ptrCast(&address), @sizeOf(linux.sockaddr.in))));
    try testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.listen(listener, 1)));
    far_end = .{ .listener = listener };
    const thread = try std.Thread.spawn(.{}, FarEnd.run, .{&far_end});
    defer {
        _ = linux.shutdown(listener, linux.SHUT.RDWR);
        thread.join();
    }
    var peers: core.rt.PublishedList(Peer, deck.config.net.peers) = .{};
    const wrong: Peer = .{ .peer = .{ .uid = .from(0x1111_2222_3333_4444), .kind = .desktop, .address4 = .{ 127, 0, 0, 1 }, .port = port, .until_ns = std.math.maxInt(u64) }, .key = key };
    try testing.expect(peers.publish(&.{wrong}));
    var running: bench.Running = undefined;
    try running.beginWith(.{ .peers = &peers, .ours = ours });
    defer running.end();
    const until = os.sys.monotonicNs() + 5 * std.time.ns_per_s;
    while (!far_end.finished.load(.acquire) and os.sys.monotonicNs() < until) {
        var peer: deck.net.Outgoing = undefined;
        if (running.shared.peer.read(&peer) != null) try testing.expect(peer.state != .present);
        try testing.expectEqual(@as(u32, 0), far_end.far.walks.load(.acquire));
        far.sleepMs(2);
    }
    // It reached authenticated attach, then the disk owner refused its identity.
    try testing.expect(far_end.far.attached.load(.acquire));
    try testing.expect(far_end.finished.load(.acquire));
    try testing.expectEqual(@as(u32, 0), far_end.far.walks.load(.acquire));
    _ = try awaitPeer(&running.shared, .none, 15 * std.time.ns_per_s);
    var view: deck.disk.browser.View = undefined;
    // the desktop is no source to enter: the first page says so
    if (running.shared.browser.read(&view) != null) try testing.expect(view.place == null and !view.present.peer);
}

/// Bound but not listening, so the retry case can first observe ECONNREFUSED.
fn bindPeer() !i32 {
    const rc = linux.socket(linux.AF.INET, linux.SOCK.STREAM | linux.SOCK.CLOEXEC, 0);
    try testing.expectEqual(linux.E.SUCCESS, linux.errno(rc));
    const fd: i32 = @intCast(rc);
    errdefer os.sys.close(fd);
    const one: c_int = 1;
    try testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.setsockopt(fd, linux.SOL.SOCKET, linux.SO.REUSEADDR, std.mem.asBytes(&one), @sizeOf(c_int))));
    const address: linux.sockaddr.in = .{ .port = std.mem.nativeToBig(u16, port), .addr = std.mem.nativeToBig(u32, 0x7F00_0001) };
    try testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.bind(fd, @ptrCast(&address), @sizeOf(linux.sockaddr.in))));
    return fd;
}

/// The far end's records as a desktop announces them: `theirs`, at the loopback's address
/// and the far end's port.
fn desktopAnnounces(out: []u8) ![]const u8 {
    const service: mdns.Name = try .of(&.{ "_zlktr", "_tcp", "local" });
    const instance: mdns.Name = try .of(&.{ "Studio", "_zlktr", "_tcp", "local" });
    const host: mdns.Name = try .of(&.{ "studio", "local" });
    var uid_pair: [20]u8 = undefined;
    const uid_text = try std.fmt.bufPrint(&uid_pair, "uid={s}", .{&theirs.text()});
    var w: mdns.Writer(16) = try .init(out, 0, mdns.response_flags);
    try w.record(&.{ .name = service, .type = .ptr, .ttl = 4500, .data = .{ .ptr = instance } });
    try w.record(&.{ .name = instance, .type = .srv, .flush = true, .ttl = 120, .data = .{ .srv = .{ .port = port, .target = host } } });
    try w.record(&.{ .name = instance, .type = .txt, .flush = true, .ttl = 4500, .data = .{ .txt = try .of(&.{ uid_text, "kind=desktop", "name=Studio" }) } });
    try w.record(&.{ .name = host, .type = .a, .flush = true, .ttl = 120, .data = .{ .a = .{ 127, 0, 0, 1 } } });
    return w.finish();
}

test "idle peer discovery publication wakes the disk without a UI request or loaded track" {
    const brought = try loopbackUp();
    defer if (brought) loopbackDown();
    const listener = try bindPeer();
    defer os.sys.close(listener);
    try testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.listen(listener, 1)));
    far_end = .{ .listener = listener };
    const thread = try std.Thread.spawn(.{}, FarEnd.run, .{&far_end});
    defer {
        _ = linux.shutdown(listener, linux.SHUT.RDWR);
        thread.join();
    }

    try notifying_shared.init();
    defer notifying_shared.deinit();
    notifying_net.init(&notifying_shared, ours, "idle-peer-test");
    // Discovery input is supplied here; this case needs neither an interface
    // lookup nor multicast sends. Its publication path is the real Net path.
    notifying_net.look_at_ns = null;
    var group: deck.net.multicast.Socket = .{ .fd = -1 };
    var running: bench.Running = undefined;
    try running.beginWith(.{ .peers = &notifying_shared.peers, .ours = ours });
    defer running.end();
    notifying_shared.peer_wake = running.shared.wake;
    // Let startup's helper/event completions settle before the late discovery.
    far.sleepMs(200);
    try testing.expectEqual(@as(i32, -1), far_end.connection.load(.acquire));

    const now = os.sys.monotonicNs();
    notifying_net.host.pairs.keep(theirs, &key);
    // the desktop's announcement, as discovery hears one from the group
    var announced: [512]u8 = undefined;
    notifying_net.discovery.heard(try desktopAnnounces(&announced), now);
    notifying_net.discover(&group, now);
    // No test signal, LOAD, browser action, or track keeps Disk turning.
    _ = try awaitPeer(&running.shared, .present, 3 * std.time.ns_per_s);
    try testing.expect(far_end.far.attached.load(.acquire));
}

test "idle peer connection retries its failed first connect without unrelated activity" {
    const brought = try loopbackUp();
    defer if (brought) loopbackDown();
    const listener = try bindPeer();
    defer os.sys.close(listener);
    var peers: core.rt.PublishedList(Peer, deck.config.net.peers) = .{};
    const desktop: Peer = .{ .peer = .{ .uid = theirs, .kind = .desktop, .address4 = .{ 127, 0, 0, 1 }, .port = port, .until_ns = std.math.maxInt(u64) }, .key = key };
    try testing.expect(peers.publish(&.{desktop}));
    var running: bench.Running = undefined;
    try running.beginWith(.{ .peers = &peers, .ours = ours });
    // A successful peer is closed before joining its far end, also on failure.
    var running_ended = false;
    defer if (!running_ended) running.end();
    _ = try awaitPeer(&running.shared, .none, 3 * std.time.ns_per_s);

    // The same endpoint becomes available after the refused attempt. There is
    // no new discovery publication, request, loaded track, or eventfd signal.
    try testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.listen(listener, 1)));
    far_end = .{ .listener = listener };
    const thread = try std.Thread.spawn(.{}, FarEnd.run, .{&far_end});
    defer {
        if (!running_ended) {
            running.end();
            running_ended = true;
        }
        _ = linux.shutdown(listener, linux.SHUT.RDWR);
        thread.join();
    }
    const retry_ns = deck.config.net.reconnect_ms * std.time.ns_per_ms;
    _ = try awaitPeer(&running.shared, .present, retry_ns + 3 * std.time.ns_per_s);
    try testing.expect(far_end.far.attached.load(.acquire));
}

/// A far end that accepts the connection and says nothing until the case lets it go.
const Silent = struct {
    listener: i32,
    connection: std.atomic.Value(i32) = .init(-1),
    let_go: std.atomic.Value(bool) = .init(false),

    fn run(self: *Silent) void {
        const rc = linux.accept4(self.listener, null, null, linux.SOCK.CLOEXEC);
        if (linux.errno(rc) != .SUCCESS) return;
        const fd: i32 = @intCast(rc);
        self.connection.store(fd, .release);
        while (!self.let_go.load(.acquire)) far.sleepMs(5);
        os.sys.close(fd);
    }
};

test "a stop while a desktop that accepted says nothing lets the drives and the peer go at once, not at the stop's limit" {
    const brought = try loopbackUp();
    defer if (brought) loopbackDown();
    const listener = try bindPeer();
    defer os.sys.close(listener);
    try testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.listen(listener, 1)));
    var silent: Silent = .{ .listener = listener };
    const thread = try std.Thread.spawn(.{}, Silent.run, .{&silent});
    defer {
        silent.let_go.store(true, .release);
        _ = linux.shutdown(listener, linux.SHUT.RDWR);
        thread.join();
    }
    var peers: core.rt.PublishedList(Peer, deck.config.net.peers) = .{};
    const desktop: Peer = .{ .peer = .{ .uid = theirs, .kind = .desktop, .address4 = .{ 127, 0, 0, 1 }, .port = port, .until_ns = std.math.maxInt(u64) }, .key = key };
    try testing.expect(peers.publish(&.{desktop}));
    var running: bench.Running = undefined;
    try running.beginWith(.{ .peers = &peers, .ours = ours });
    // connected, and the session's opening waiting on a far end that says nothing
    const accepted_by = os.sys.monotonicNs() + 5 * std.time.ns_per_s;
    while (silent.connection.load(.acquire) == -1 and os.sys.monotonicNs() < accepted_by) far.sleepMs(5);
    try testing.expect(silent.connection.load(.acquire) != -1);
    _ = try awaitPeer(&running.shared, .reaching, 5 * std.time.ns_per_s);
    far.sleepMs(100);
    const began = os.sys.monotonicNs();
    running.end();
    const took_ms = (os.sys.monotonicNs() - began) / std.time.ns_per_ms;
    std.debug.print("the stop took {d} ms\n", .{took_ms});
    try testing.expect(took_ms < deck.config.disk.stop_within_ms / 4);
}

test "a stop while the desktop's connect is not answered gives the connect up at once, not at the stop's limit" {
    const brought = try loopbackUp();
    defer if (brought) loopbackDown();
    const listener = try bindPeer();
    defer os.sys.close(listener);
    // a backlog of one, filled by the case's own connections and never accepted: the
    // deck's connect is not answered
    try testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.listen(listener, 0)));
    var fillers: [3]i32 = undefined;
    for (&fillers) |*f| {
        const rc = linux.socket(linux.AF.INET, linux.SOCK.STREAM | linux.SOCK.CLOEXEC | linux.SOCK.NONBLOCK, 0);
        try testing.expectEqual(linux.E.SUCCESS, linux.errno(rc));
        f.* = @intCast(rc);
        const address: linux.sockaddr.in = .{ .port = std.mem.nativeToBig(u16, port), .addr = std.mem.nativeToBig(u32, 0x7F00_0001) };
        _ = linux.connect(f.*, @ptrCast(&address), @sizeOf(linux.sockaddr.in));
    }
    defer for (fillers) |f| os.sys.close(f);
    far.sleepMs(200);
    var peers: core.rt.PublishedList(Peer, deck.config.net.peers) = .{};
    const desktop: Peer = .{ .peer = .{ .uid = theirs, .kind = .desktop, .address4 = .{ 127, 0, 0, 1 }, .port = port, .until_ns = std.math.maxInt(u64) }, .key = key };
    try testing.expect(peers.publish(&.{desktop}));
    var running: bench.Running = undefined;
    try running.beginWith(.{ .peers = &peers, .ours = ours });
    _ = try awaitPeer(&running.shared, .reaching, 5 * std.time.ns_per_s);
    far.sleepMs(300);
    const began = os.sys.monotonicNs();
    running.end();
    const took_ms = (os.sys.monotonicNs() - began) / std.time.ns_per_ms;
    std.debug.print("the stop took {d} ms\n", .{took_ms});
    try testing.expect(took_ms < deck.config.disk.stop_within_ms / 4);
}

// The network thread and the disk thread run together, as the program starts them.
var joined_net: deck.threads.Net = undefined;
var joined_shared: deck.threads.Net.Shared = undefined;

/// What `ip route add 224.0.0.0/4 dev lo src 127.0.0.1` asks, or its `del`: one netlink
/// request, and the kernel's answer to it (0, or its error negated). The network thread
/// finds its interface by the route to the mDNS group; the emulator's test machine has none.
fn groupRoute(how: enum { add, delete }) i32 {
    const Attribute = extern struct { len: u16, type: u16, value: [4]u8 };
    const Request = extern struct {
        len: u32,
        type: u16,
        flags: u16,
        seq: u32 = 1,
        pid: u32 = 0,
        family: u8 = linux.AF.INET,
        dst_len: u8 = 4,
        src_len: u8 = 0,
        tos: u8 = 0,
        table: u8 = 254, // RT_TABLE_MAIN
        protocol: u8 = 3, // RTPROT_BOOT
        scope: u8 = 253, // RT_SCOPE_LINK
        kind: u8 = 1, // RTN_UNICAST
        rt_flags: u32 = 0,
        dst: Attribute,
        oif: Attribute,
        prefsrc: Attribute,
    };
    var index_text: [16]u8 = undefined;
    const index = std.fmt.parseInt(u32, std.mem.trimEnd(u8, os.sys.readFile("/sys/class/net/lo/ifindex", &index_text).whole, "\n"), 10) catch return -1;
    const request: Request = .{
        .len = @sizeOf(Request),
        .type = if (how == .add) 24 else 25, // RTM_NEWROUTE, RTM_DELROUTE
        .flags = if (how == .add) 0x1 | 0x4 | 0x400 | 0x200 else 0x1 | 0x4,
        .dst = .{ .len = 8, .type = 1, .value = .{ 224, 0, 0, 0 } }, // RTA_DST
        .oif = .{ .len = 8, .type = 4, .value = @bitCast(index) }, // RTA_OIF
        .prefsrc = .{ .len = 8, .type = 7, .value = .{ 127, 0, 0, 1 } }, // RTA_PREFSRC
    };
    const rc = linux.socket(linux.AF.NETLINK, linux.SOCK.RAW | linux.SOCK.CLOEXEC, 0);
    if (linux.errno(rc) != .SUCCESS) return -1;
    const fd: i32 = @intCast(rc);
    defer os.sys.close(fd);
    const kernel: linux.sockaddr.nl = .{ .pid = 0, .groups = 0 };
    if (linux.errno(linux.sendto(fd, std.mem.asBytes(&request), @sizeOf(Request), 0, @ptrCast(&kernel), @sizeOf(linux.sockaddr.nl))) != .SUCCESS) return -1;
    var answer: [64]u8 align(4) = undefined;
    const got = linux.recvfrom(fd, &answer, answer.len, 0, null, null);
    if (linux.errno(got) != .SUCCESS or got < 20) return -1;
    return std.mem.readInt(i32, answer[16..20], .native);
}

/// Whether the kernel has a route to the mDNS group: the address it would send from.
fn groupRouted() bool {
    const rc = linux.socket(linux.AF.INET, linux.SOCK.DGRAM | linux.SOCK.CLOEXEC, 0);
    if (linux.errno(rc) != .SUCCESS) return false;
    const fd: i32 = @intCast(rc);
    defer os.sys.close(fd);
    const to: linux.sockaddr.in = .{ .port = std.mem.nativeToBig(u16, mdns.port), .addr = @bitCast(mdns.group) };
    return linux.errno(linux.connect(fd, @ptrCast(&to), @sizeOf(linux.sockaddr.in))) == .SUCCESS;
}

/// The desktop's socket on the mDNS group, over the loopback, to announce itself from.
fn desktopOnGroup() !i32 {
    const rc = linux.socket(linux.AF.INET, linux.SOCK.DGRAM | linux.SOCK.CLOEXEC, 0);
    try testing.expectEqual(linux.E.SUCCESS, linux.errno(rc));
    const fd: i32 = @intCast(rc);
    errdefer os.sys.close(fd);
    const one: c_int = 1;
    _ = linux.setsockopt(fd, linux.SOL.SOCKET, linux.SO.REUSEADDR, std.mem.asBytes(&one), @sizeOf(c_int));
    _ = linux.setsockopt(fd, linux.SOL.SOCKET, linux.SO.REUSEPORT, std.mem.asBytes(&one), @sizeOf(c_int));
    const loopback: [4]u8 = .{ 127, 0, 0, 1 };
    _ = linux.setsockopt(fd, linux.IPPROTO.IP, linux.IP.MULTICAST_IF, &loopback, 4);
    return fd;
}

test "the network thread and the disk thread together: a desktop announcing itself on the mDNS group is found by the running network thread, and the running disk thread reaches it with the key the deck holds, browses it and loads its chosen file" {
    makeTone(&tone, 0);
    makeTone(&chosen_tone, 2_000);
    const brought = try loopbackUp();
    defer if (brought) loopbackDown();
    const routed = !groupRouted();
    if (routed) try testing.expectEqual(@as(i32, 0), groupRoute(.add));
    defer if (routed) {
        _ = groupRoute(.delete);
    };

    // the desktop's server, listening on the loopback
    const listener = try bindPeer();
    defer os.sys.close(listener);
    try testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.listen(listener, 1)));
    far_end = .{ .listener = listener };
    const thread = try std.Thread.spawn(.{}, FarEnd.run, .{&far_end});
    defer {
        _ = linux.shutdown(listener, linux.SHUT.RDWR);
        thread.join();
    }

    // the disk thread, reading the peers the network thread publishes, woken when it does
    try joined_shared.init();
    defer joined_shared.deinit();
    joined_net.init(&joined_shared, ours, "net-disk-test");
    // the machine's network for this case is the loopback, the group routed over it
    joined_net.network = .{ .name = "lo" };
    var running: bench.Running = undefined;
    try running.beginWith(.{ .peers = &joined_shared.peers, .ours = ours });
    defer running.end();
    joined_shared.peer_wake = running.shared.wake;
    // the key a pairing by the code gave (that pairing is tests/system/deck/net_test.zig's)
    joined_net.host.pairs.keep(theirs, &key);
    // the network thread started as the program starts it: its ring, its listener, the group
    try joined_net.start();
    defer joined_net.stop();
    try testing.expectEqual(deck.Thread.Placed.in_place, joined_net.thread.awaitInPlace(5 * std.time.ns_per_s));
    try testing.expectEqual(@as(i32, -1), far_end.connection.load(.acquire));

    // the desktop announces itself on the group until the deck has reached it: the network
    // thread may not have joined the group when the first announcement goes
    const desktop = try desktopOnGroup();
    defer os.sys.close(desktop);
    var announced: [512]u8 = undefined;
    const announcement = try desktopAnnounces(&announced);
    const to: linux.sockaddr.in = .{ .port = std.mem.nativeToBig(u16, mdns.port), .addr = @bitCast(mdns.group) };
    const shared = &running.shared;
    const until = os.sys.monotonicNs() + 20 * std.time.ns_per_s;
    var is: deck.net.Outgoing = undefined;
    const reached = while (os.sys.monotonicNs() < until) {
        try testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.sendto(desktop, announcement.ptr, announcement.len, 0, @ptrCast(&to), @sizeOf(linux.sockaddr.in))));
        far.sleepMs(500);
        if (shared.peer.read(&is) != null and is.state == .present) break is;
    } else return error.TestUnexpectedResult;
    try testing.expectEqualStrings("Studio", reached.nameText());
    try testing.expectEqual(@as(u16, port), reached.port);
    try testing.expect(far_end.far.attached.load(.acquire));

    // browsed to the library's audio, and the chosen file loaded from the desktop
    var page = try enterDesktop(shared);
    page = try browse(shared, .{ .enter = .{ .generation = page.generation, .row = 0 } }, page.generation);
    page = try browse(shared, .{ .enter = .{ .generation = page.generation, .row = 0 } }, page.generation);
    try testing.expectEqualStrings("b chosen.wav", page.rows[2].name.slice());
    const left = lane.of(.left);
    try testing.expect(shared.requests.push(&.{ .load = .{ .deck = .left, .request = 7, .choice = .{ .generation = page.generation, .row = 2 } } }));
    os.sys.signal(shared.wake);
    const ready = (try awaitLane(shared, left, .ready)).held.ready;
    try testing.expectEqual(@as(u32, 7), ready.request);
    try testing.expectEqualStrings("b chosen.wav", ready.name.slice());
    try testing.expectEqual(@as(u32, 0), deck.arena.read.run(Arena, running.arena(), ready.loaded, 0, &heard));
    for (heard[0..4096], 0..) |frame, i| try testing.expectEqual(@as(f32, @floatFromInt(@as(i32, sampleOf(2_000 + i)) * 256)) * deck.arena.sample.scale, frame[0]);

    // the far end's connection ends: the peer goes and its track is gone
    _ = linux.shutdown(far_end.connection.load(.acquire), linux.SHUT.RDWR);
    _ = try awaitPeer(shared, .none, 15 * std.time.ns_per_s);
    _ = try awaitLane(shared, left, .gone);
}
