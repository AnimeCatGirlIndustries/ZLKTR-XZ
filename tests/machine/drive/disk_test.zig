//! The disk thread on the emulator's machine, as the program will run it: sticks plugged
//! and pulled by the test runner, and what the thread says of each socket read as any
//! other thread reads it.
const std = @import("std");
const os = @import("os");
const board = @import("board");
const deck = @import("deck");
const far = @import("far");

const linux = std.os.linux;
const testing = std.testing;
const Disk = deck.threads.Disk;
const volume = deck.disk.volume;
const Socket = board.usb.Socket;
const State = std.meta.Tag(volume.State);

/// How long the thread may take to come to a state: the kernel finding a stick is most of
/// it (2.5 s on the unit, xzii's storage spec).
const within_ns = 15 * std.time.ns_per_s;

/// What the thread says a socket's drive is: one attempt, as any reader makes; null when
/// the read met a write.
fn said(shared: *Disk.Shared, socket: Socket) ?volume.State {
    var state: volume.State = undefined;
    return if (shared.drive[@backingInt(socket)].read(&state) != null) state else null;
}

/// Wait until the thread says a socket's drive is in this state.
fn awaitState(shared: *Disk.Shared, socket: Socket, want: State) !volume.State {
    const until = os.sys.monotonicNs() + within_ns;
    var last: ?State = null;
    while (os.sys.monotonicNs() < until) {
        if (said(shared, socket)) |state| {
            if (state == want) return state;
            last = state;
        }
        far.sleepMs(5);
    }
    std.debug.print("socket {s}: wanted {t}, last said {?t}\n", .{ socket.device(), want, last });
    return error.TestUnexpectedResult;
}

/// Whether the kernel lists something mounted at `dir`.
fn mountedAt(dir: []const u8) bool {
    var text: [8192]u8 = undefined;
    var lines = std.mem.splitScalar(u8, os.sys.readFile("/proc/mounts", &text).whole, '\n');
    while (lines.next()) |line| {
        var words = std.mem.splitScalar(u8, line, ' ');
        _ = words.next();
        if (std.mem.eql(u8, words.next() orelse continue, dir)) return true;
    }
    return false;
}

/// The thread, started as the program starts it.
const Running = struct {
    shared: Disk.Shared,
    disk: Disk,

    fn begin(self: *Running) !void {
        try self.shared.init();
        self.disk.init(&self.shared);
        try self.disk.start();
        try testing.expectEqual(deck.Thread.Placed.in_place, self.disk.thread.awaitInPlace(5 * std.time.ns_per_s));
    }

    fn end(self: *Running) void {
        self.disk.stop();
        self.shared.deinit();
    }
};

test "a stick plugged while the thread runs is found, mounted and said to be present; pulled, it is let go and its socket is empty" {
    var running: Running = undefined;
    try running.begin();
    defer running.end();
    _ = try awaitState(&running.shared, .port_1, .absent);

    far.stickPlug(.port_1);
    const present = try awaitState(&running.shared, .port_1, .present);
    // the drive is the stick's partition, not its disk: a name one longer than the disk's
    try testing.expect(present.present.len > 3);
    try testing.expect(mountedAt("/run/stick/1"));
    // the other socket is untouched
    try testing.expectEqual(State.absent, std.meta.activeTag(said(&running.shared, .port_2).?));

    far.stickPull(.port_1);
    _ = try awaitState(&running.shared, .port_1, .absent);
    try testing.expect(!mountedAt("/run/stick/1"));
    far.stickClean(.port_1);
    try testing.expectEqual(deck.Thread.State.in_place, running.disk.thread.current());
}

test "a stick already in when the thread starts is met as one plugged later; at the stop it is let go and nothing is left mounted" {
    // in before the thread exists: found by the events the thread has the kernel say again
    const events = try os.uevent.open();
    defer os.sys.close(events);
    const bench = @import("bench.zig");
    const name = try bench.plugged(events, .port_2);

    var running: Running = undefined;
    try running.begin();
    const present = try awaitState(&running.shared, .port_2, .present);
    try testing.expectEqualStrings(name.slice(), present.present.slice());
    try testing.expect(mountedAt("/run/stick/2"));

    // the program stopping: the drive is let go, and the thread ends as one asked to
    running.end();
    try testing.expect(!mountedAt("/run/stick/2"));
    try testing.expectEqual(deck.Thread.State{ .ended = .requested }, running.disk.thread.current());
    try bench.pulled(events, .port_2, &name);
    far.stickClean(.port_2);
}

test "two sticks, one a socket: each is its own drive, and pulling one leaves the other present" {
    var running: Running = undefined;
    try running.begin();
    defer running.end();
    far.stickPlug(.port_1);
    far.stickPlug(.port_2);
    const one = try awaitState(&running.shared, .port_1, .present);
    const two = try awaitState(&running.shared, .port_2, .present);
    try testing.expect(!one.present.eql(two.present));
    try testing.expect(mountedAt("/run/stick/1") and mountedAt("/run/stick/2"));

    far.stickPull(.port_1);
    _ = try awaitState(&running.shared, .port_1, .absent);
    try testing.expect(!mountedAt("/run/stick/1"));
    try testing.expectEqual(State.present, std.meta.activeTag(said(&running.shared, .port_2).?));
    try testing.expect(mountedAt("/run/stick/2"));

    far.stickPull(.port_2);
    _ = try awaitState(&running.shared, .port_2, .absent);
    try testing.expect(!mountedAt("/run/stick/2"));
}
