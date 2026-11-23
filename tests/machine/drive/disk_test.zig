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

const bench = @import("bench.zig");
const said = bench.said;
const awaitState = bench.awaitState;
const mountedAt = bench.mountedAt;
const Running = bench.Running;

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
