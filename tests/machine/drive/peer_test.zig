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
const desktop = @import("desktop.zig");
const lanes = @import("lanes.zig");
const tracks = @import("tracks.zig");

const linux = std.os.linux;
const testing = std.testing;
const core = deck.core;
const lane = deck.disk.lane;
const Arena = deck.arena.Deck;
const mdns = core.mdns;
const constants = core.constants;

const port = desktop.port;
const ours = desktop.ours;
const theirs = desktop.theirs;
const key = desktop.key;
const library = desktop.library;
const FarEnd = desktop.FarEnd;
const awaitPeer = desktop.awaitPeer;
const awaitLane = lanes.awaitLane;
const browse = bench.browse;
const enterDesktop = desktop.enter;

/// Two seconds of the tone at 44,100 Hz, and another as long.
const tone_frames = 2 * 44_100;
var tone: [tracks.wavBytes(tone_frames)]u8 = undefined;
var chosen_tone: [tracks.wavBytes(tone_frames)]u8 = undefined;

/// What the far end serves: the chosen tone, the tone, whose reads a case may hold, and a file
/// that is no audio.
var files = [_]desktop.File{
    .{ .name = "b chosen.wav", .bytes = .{ .held = &chosen_tone } },
    .{ .name = "a tone.wav", .bytes = .{ .held = &tone } },
    .{ .name = "0 notes.txt", .bytes = .{ .held = "not a wave file" } },
};
var far_end: FarEnd = undefined;

/// A far end that has accepted nothing yet.
fn farEnd() FarEnd {
    return .{ .far = .{ .files = &files, .held_file = 1 } };
}

var heard: [4096][2]f32 = undefined;
// Net's connection and decode storage belongs in placed memory, as in the app.
var notifying_net: deck.threads.Net = undefined;
var notifying_shared: deck.threads.Net.Shared = undefined;

test "a desktop found with a key is reached; the navigator's chosen file reaches the deck cache; stale and unsupported choices never load another file; the far end going leaves the track gone" {
    _ = tracks.makeWav(&tone, 44_100, tone_frames);
    _ = tracks.makeOther(&chosen_tone, tone_frames);
    const at: desktop.Port = try .begin(.alone);
    defer at.end();
    far_end = farEnd();
    try far_end.start(at);
    defer far_end.stop();

    // the desktop as the network thread publishes it: found, with the key a pairing gave
    var announced_peer = desktop.found;
    @memcpy(announced_peer.peer.name[0..6], "Studio");
    announced_peer.peer.name_len = 6;
    var peers = try desktop.peersOf(announced_peer);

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
    var conflict = announced_peer;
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
    try lanes.load(shared, .left, choice);
    const ready = (try awaitLane(shared, left, .ready)).held.ready;
    try testing.expectEqual(@as(u32, tone_frames), ready.frames);
    try testing.expectEqualStrings("b chosen.wav", ready.name.slice());
    const arena = running.arena();
    try testing.expectEqual(@as(u32, 0), deck.arena.read.run(Arena, arena, ready.loaded, 0, &heard));
    for (heard[0..4096], 0..) |frame, i| {
        const want: f32 = tracks.levelOf(tracks.other_from + i);
        try testing.expectEqual(want, frame[0]);
        try testing.expectEqual(-want, frame[1]);
    }

    // The left deck's load is heard for as long as counts as a play, as the controls
    // thread says it once: the device the file was read from is told on its ctl, with the
    // library, the file's version as its open gave it and its path under the library's
    // audio. A play of a load the lane no longer holds makes nothing.
    try testing.expect(shared.requests.push(&.{ .played = .{ .deck = .left, .loaded = .{ .lane = ready.loaded.lane, .load = ready.loaded.load +% 1 } } }));
    try testing.expect(shared.requests.push(&.{ .played = .{ .deck = .left, .loaded = ready.loaded } }));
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
    try lanes.load(shared, .right, .{ .generation = page.generation, .row = 0 });
    _ = try awaitLane(shared, lane.of(.right), .refused);

    // A file gone since its folder was listed is refused when it is chosen, no other taken.
    files[0].gone.store(true, .release);
    try lanes.load(shared, .right, choice);
    const gone = (try awaitLane(shared, lane.of(.right), .refused)).asked.refused;
    try testing.expectEqual(deck.core.Refusal.open_failed, gone.why);
    files[0].gone.store(false, .release);

    // A refresh makes the old row stale. It cannot replace the existing left cache.
    page = try browse(shared, .{ .refresh = page.generation }, page.generation);
    try lanes.load(shared, .left, choice);
    const stale = try awaitLane(shared, left, .refused);
    try testing.expectEqual(deck.core.Refusal.unknown_item, stale.asked.refused.why);
    // and the lane still says the track it holds, so the screen draws it
    try testing.expectEqual(ready.loaded, stale.held.ready.loaded);
    try testing.expectEqual(@as(u32, 0), deck.arena.read.run(Arena, arena, ready.loaded, 0, &heard));

    // a load let go of while a read of its is in flight: the next asked of the same lane is
    // the file chosen for it, and the first is never ready, though the far end never answers
    // its reads.
    const right = lane.of(.right);
    far_end.far.hold.store(true, .release);
    try lanes.load(shared, .right, .{ .generation = page.generation, .row = 1 });
    const held_by = os.sys.monotonicNs() + 15 * std.time.ns_per_s;
    while (far_end.far.holding.load(.acquire) == 0 and os.sys.monotonicNs() < held_by) far.sleepMs(5);
    try testing.expect(far_end.far.holding.load(.acquire) != 0);
    try lanes.load(shared, .right, .{ .generation = page.generation, .row = 2 });
    const second = (try awaitLane(shared, right, .ready)).held.ready;
    far_end.far.hold.store(false, .release);
    try testing.expectEqualStrings("b chosen.wav", second.name.slice());
    try testing.expectEqual(@as(u32, 0), deck.arena.read.run(Arena, arena, second.loaded, 0, &heard));
    for (heard[0..4096], 0..) |frame, i| try testing.expectEqual(tracks.levelOf(tracks.other_from + i), frame[0]);

    // the cable cut: the far end's connection ends; the peer goes, and its track is gone
    _ = linux.shutdown(far_end.connection.load(.acquire), linux.SHUT.RDWR);
    _ = try awaitPeer(shared, .none, 15 * std.time.ns_per_s);
    _ = try awaitLane(shared, left, .gone);
}

test "a peer that proves the saved key but names another server UID is closed before browsing" {
    const at: desktop.Port = try .begin(.alone);
    defer at.end();
    far_end = farEnd();
    try far_end.start(at);
    defer far_end.stop();
    var wrong = desktop.found;
    wrong.peer.uid = .from(0x1111_2222_3333_4444);
    var peers = try desktop.peersOf(wrong);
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
    if (running.shared.browser.read(&view) != null) try testing.expect(view.place == null and !view.rows[deck.disk.browser.Source.all.len - 1].what.desktop);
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
    const at: desktop.Port = try .begin(.alone);
    defer at.end();
    far_end = farEnd();
    try far_end.start(at);
    defer far_end.stop();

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
    const at: desktop.Port = try .begin(.alone);
    defer at.end();
    var peers = try desktop.peersOf(desktop.found);
    var running: bench.Running = undefined;
    try running.beginWith(.{ .peers = &peers, .ours = ours });
    defer running.end();
    _ = try awaitPeer(&running.shared, .none, 3 * std.time.ns_per_s);

    // The same endpoint becomes available after the refused attempt. There is
    // no new discovery publication, request, loaded track, or eventfd signal.
    try expectReachedNext(&running, at);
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

/// The desktop's server at the port from now, and the deck reaching it at its next try.
fn expectReachedNext(running: *bench.Running, at: desktop.Port) !void {
    far_end = farEnd();
    try far_end.start(at);
    defer {
        _ = linux.shutdown(far_end.connection.load(.acquire), linux.SHUT.RDWR);
        far_end.stop();
    }
    _ = try awaitPeer(&running.shared, .present, (deck.config.net.reconnect_ms + 5_000) * std.time.ns_per_ms);
    try testing.expect(far_end.far.attached.load(.acquire));
}

/// The peer is reached for no longer than its connect and opening may take, and no less.
fn expectGivenUp(running: *bench.Running) !void {
    const open_ns = deck.config.net.open_within_ms * std.time.ns_per_ms;
    _ = try awaitPeer(&running.shared, .reaching, 5 * std.time.ns_per_s);
    const began = os.sys.monotonicNs();
    _ = try awaitPeer(&running.shared, .none, open_ns + 3 * std.time.ns_per_s);
    const took = os.sys.monotonicNs() - began;
    std.debug.print("given up {d} ms after it was seen being reached\n", .{took / std.time.ns_per_ms});
    // seen a moment after it began
    try testing.expect(took > open_ns - std.time.ns_per_s);
}

test "a desktop that accepts and says nothing is given up at the opening's deadline, and reached at the next try once it answers" {
    const at: desktop.Port = try .begin(.alone);
    defer at.end();
    try at.listen(1);
    var peers = try desktop.peersOf(desktop.found);
    var running: bench.Running = undefined;
    {
        var silent: Silent = .{ .listener = at.fd };
        const thread = try std.Thread.spawn(.{}, Silent.run, .{&silent});
        var joined = false;
        defer if (!joined) {
            silent.let_go.store(true, .release);
            _ = linux.shutdown(at.fd, linux.SHUT.RDWR);
            thread.join();
        };
        try running.beginWith(.{ .peers = &peers, .ours = ours });
        errdefer running.end();
        try expectGivenUp(&running);
        try testing.expect(silent.connection.load(.acquire) != -1);
        silent.let_go.store(true, .release);
        thread.join();
        joined = true;
    }
    defer running.end();
    try expectReachedNext(&running, at);
}

test "a desktop whose connect is not answered is given up at the same deadline, and reached at the next try once it is" {
    const at: desktop.Port = try .begin(.alone);
    defer at.end();
    const fillers = try fillBacklog(at);
    var filled = true;
    defer if (filled) for (fillers) |f| os.sys.close(f);
    var peers = try desktop.peersOf(desktop.found);
    var running: bench.Running = undefined;
    try running.beginWith(.{ .peers = &peers, .ours = ours });
    defer running.end();
    try expectGivenUp(&running);
    // the case's own connections taken away: the deck's next is the only one that waits
    for (fillers) |f| os.sys.close(f);
    filled = false;
    var wait: [1]linux.pollfd = .{.{ .fd = at.fd, .events = linux.POLL.IN, .revents = 0 }};
    while (linux.poll(&wait, 1, 100) == 1) {
        const rc = linux.accept4(at.fd, null, null, linux.SOCK.CLOEXEC);
        try testing.expectEqual(linux.E.SUCCESS, linux.errno(rc));
        os.sys.close(@intCast(rc));
    }
    try at.listen(1);
    try expectReachedNext(&running, at);
}

/// The port with a backlog of one, filled by the case's own connections and never
/// accepted: another's connect is not answered. The connections, the caller's to close.
fn fillBacklog(at: desktop.Port) ![3]i32 {
    try at.listen(0);
    var fillers: [3]i32 = undefined;
    for (&fillers) |*f| {
        const rc = linux.socket(linux.AF.INET, linux.SOCK.STREAM | linux.SOCK.CLOEXEC | linux.SOCK.NONBLOCK, 0);
        try testing.expectEqual(linux.E.SUCCESS, linux.errno(rc));
        f.* = @intCast(rc);
        const address: linux.sockaddr.in = .{ .port = std.mem.nativeToBig(u16, port), .addr = std.mem.nativeToBig(u32, 0x7F00_0001) };
        _ = linux.connect(f.*, @ptrCast(&address), @sizeOf(linux.sockaddr.in));
    }
    far.sleepMs(200);
    return fillers;
}

test "a stop while a desktop that accepted says nothing lets the drives and the peer go at once, not at the stop's limit" {
    const at: desktop.Port = try .begin(.alone);
    defer at.end();
    try at.listen(1);
    var silent: Silent = .{ .listener = at.fd };
    const thread = try std.Thread.spawn(.{}, Silent.run, .{&silent});
    defer {
        silent.let_go.store(true, .release);
        _ = linux.shutdown(at.fd, linux.SHUT.RDWR);
        thread.join();
    }
    var peers = try desktop.peersOf(desktop.found);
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
    const at: desktop.Port = try .begin(.alone);
    defer at.end();
    const fillers = try fillBacklog(at);
    defer for (fillers) |f| os.sys.close(f);
    var peers = try desktop.peersOf(desktop.found);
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
    _ = tracks.makeWav(&tone, 44_100, tone_frames);
    _ = tracks.makeOther(&chosen_tone, tone_frames);
    const at: desktop.Port = try .begin(.groups);
    defer at.end();
    far_end = farEnd();
    try far_end.start(at);
    defer far_end.stop();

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
    const group = try desktopOnGroup();
    defer os.sys.close(group);
    var announced: [512]u8 = undefined;
    const announcement = try desktopAnnounces(&announced);
    const to: linux.sockaddr.in = .{ .port = std.mem.nativeToBig(u16, constants.mdns.port), .addr = @bitCast(constants.mdns.group) };
    const shared = &running.shared;
    const until = os.sys.monotonicNs() + 20 * std.time.ns_per_s;
    var is: deck.net.Outgoing = undefined;
    const reached = while (os.sys.monotonicNs() < until) {
        try testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.sendto(group, announcement.ptr, announcement.len, 0, @ptrCast(&to), @sizeOf(linux.sockaddr.in))));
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
    try lanes.load(shared, .left, .{ .generation = page.generation, .row = 2 });
    const ready = (try awaitLane(shared, left, .ready)).held.ready;
    try testing.expectEqualStrings("b chosen.wav", ready.name.slice());
    try testing.expectEqual(@as(u32, 0), deck.arena.read.run(Arena, running.arena(), ready.loaded, 0, &heard));
    for (heard[0..4096], 0..) |frame, i| try testing.expectEqual(tracks.levelOf(tracks.other_from + i), frame[0]);

    // the far end's connection ends: the peer goes and its track is gone
    _ = linux.shutdown(far_end.connection.load(.acquire), linux.SHUT.RDWR);
    _ = try awaitPeer(shared, .none, 15 * std.time.ns_per_s);
    _ = try awaitLane(shared, left, .gone);
}
