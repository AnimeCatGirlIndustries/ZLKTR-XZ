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
    _ = try awaitState(&running.shared, .usb_1, .absent);

    far.stickPlug(.usb_1);
    const present = try awaitState(&running.shared, .usb_1, .present);
    // the drive is the stick's partition, not its disk: a name one longer than the disk's
    try testing.expect(present.present.len > 3);
    try testing.expect(mountedAt("/run/stick/1"));
    // the other socket is untouched
    try testing.expectEqual(State.absent, std.meta.activeTag(said(&running.shared, .usb_2).?));

    far.stickPull(.usb_1);
    _ = try awaitState(&running.shared, .usb_1, .absent);
    try testing.expect(!mountedAt("/run/stick/1"));
    far.stickClean(.usb_1);
    try testing.expectEqual(deck.Thread.State.in_place, running.disk.thread.current());
}

test "a stick already in when the thread starts is met as one plugged later; at the stop it is let go and nothing is left mounted" {
    // in before the thread exists: found by the events the thread has the kernel say again
    const events = try os.uevent.open(null);
    defer os.sys.close(events);
    const name = try bench.plugged(events, .usb_2);

    var running: Running = undefined;
    try running.begin();
    const present = try awaitState(&running.shared, .usb_2, .present);
    try testing.expectEqualStrings(name.slice(), present.present.slice());
    try testing.expect(mountedAt("/run/stick/2"));

    // the program stopping: the drive is let go, and the thread ends as one asked to
    running.end();
    try testing.expect(!mountedAt("/run/stick/2"));
    try testing.expectEqual(deck.Thread.State{ .ended = .requested }, running.disk.thread.current());
    try bench.pulled(events, .usb_2, &name);
    far.stickClean(.usb_2);
}

/// Have the kernel say every terminal again, over and over, until `stop`: a burst of events
/// larger than a small room holds, none of them a block device's, so that what the thread
/// hears of a stick is only what the kernel said of it once.
fn flood(stop: *std.atomic.Value(bool)) void {
    while (!stop.load(.monotonic)) _ = os.uevent.replay("/sys/class/tty");
}

/// Wait until the thread has been told at least once more that events were dropped.
fn awaitLost(shared: *Disk.Shared, from: u32) !u32 {
    const until = os.sys.monotonicNs() + 30 * std.time.ns_per_s;
    while (os.sys.monotonicNs() < until) {
        const now = shared.events_lost.load(.monotonic);
        if (now > from) return now;
        far.sleepMs(5);
    }
    std.debug.print("no device event was dropped: the room is not small enough for the burst\n", .{});
    return error.TestUnexpectedResult;
}

/// Wait until the socket's drive is present from another plugging than `was`: the stick
/// that was there has been let go and the one there now mounted.
fn awaitAnotherPlug(shared: *Disk.Shared, socket: Socket, was: u32) !volume.Name {
    const until = os.sys.monotonicNs() + 30 * std.time.ns_per_s;
    while (os.sys.monotonicNs() < until) {
        if (said(shared, socket)) |state| switch (state) {
            .present => |name| if (name.plug != was) return name,
            else => {},
        };
        far.sleepMs(5);
    }
    std.debug.print("socket {s}: its drive is still of plugging {d}, or none is present\n", .{ socket.device(), was });
    return error.TestUnexpectedResult;
}

/// The pulls and plugs made during the burst before the case gives up on a removal and an
/// addition each being told from a look and not heard.
const rounds_most = 24;

test "device events dropped by the kernel: a stick pulled and one plugged during the burst are each as the socket is, by what a look afresh told" {
    var running: Running = undefined;
    // the kernel's least room
    try running.beginWith(.{ .events_room = 1 });
    defer running.end();
    const shared = &running.shared;
    far.stickPlug(.usb_1);
    const before = try awaitState(shared, .usb_1, .present);
    // the kernel says which plugging the drive is of
    try testing.expect(before.present.plug != 0);

    // in so little room the plug's own events may have been dropped, and made up
    const at_plug = shared.events_made_up.load(.monotonic);
    const lost_at_plug = shared.events_lost.load(.monotonic);

    var stop: std.atomic.Value(bool) = .init(false);
    const flooder = try std.Thread.spawn(.{}, flood, .{&stop});
    var ended = false;
    defer if (!ended) {
        stop.store(true, .monotonic);
        flooder.join();
    };
    // events are being dropped while the drive stands: it stays the drive, mounted, and a
    // look tells it nothing
    _ = try awaitLost(shared, try awaitLost(shared, lost_at_plug));
    const still = try awaitState(shared, .usb_1, .present);
    try testing.expectEqualStrings(before.present.slice(), still.present.slice());
    try testing.expectEqual(before.present.plug, still.present.plug);
    try testing.expect(mountedAt("/run/stick/1"));
    try testing.expectEqual(at_plug, shared.events_made_up.load(.monotonic));

    // pulled and plugged during the burst, until a look has told a removal and an addition
    // before any event did: after each the socket is as it is
    var removal_told = false;
    var addition_told = false;
    var rounds: u32 = 0;
    while (!removal_told or !addition_told) : (rounds += 1) {
        if (rounds == rounds_most) {
            std.debug.print("in {d} pulls and plugs during the burst: removal told from a look {}, addition {}\n", .{ rounds, removal_told, addition_told });
            return error.TestUnexpectedResult;
        }
        var told = shared.events_made_up.load(.monotonic);
        far.stickPull(.usb_1);
        _ = try awaitState(shared, .usb_1, .absent);
        try testing.expect(!mountedAt("/run/stick/1"));
        if (shared.events_made_up.load(.monotonic) != told) removal_told = true;

        told = shared.events_made_up.load(.monotonic);
        far.stickPlug(.usb_1);
        _ = try awaitState(shared, .usb_1, .present);
        try testing.expect(mountedAt("/run/stick/1"));
        if (shared.events_made_up.load(.monotonic) != told) addition_told = true;
    }

    // pulled and plugged with no wait between: the names are the same and the plugging is
    // another, so the old mount is let go and the stick there now is the drive
    const old = (try awaitState(shared, .usb_1, .present)).present;
    far.stickPull(.usb_1);
    far.stickPlug(.usb_1);
    const new = try awaitAnotherPlug(shared, .usb_1, old.plug);
    try testing.expect(new.plug != 0);
    try testing.expect(mountedAt("/run/stick/1"));

    stop.store(true, .monotonic);
    flooder.join();
    ended = true;
    far.stickPull(.usb_1);
    _ = try awaitState(shared, .usb_1, .absent);
    far.stickClean(.usb_1);
    try testing.expectEqual(deck.Thread.State.in_place, running.disk.thread.current());
}

test "two sticks, one a socket: each is its own drive, and pulling one leaves the other present" {
    var running: Running = undefined;
    try running.begin();
    defer running.end();
    far.stickPlug(.usb_1);
    far.stickPlug(.usb_2);
    const one = try awaitState(&running.shared, .usb_1, .present);
    const two = try awaitState(&running.shared, .usb_2, .present);
    try testing.expect(!one.present.eql(two.present));
    try testing.expect(mountedAt("/run/stick/1") and mountedAt("/run/stick/2"));

    far.stickPull(.usb_1);
    _ = try awaitState(&running.shared, .usb_1, .absent);
    try testing.expect(!mountedAt("/run/stick/1"));
    try testing.expectEqual(State.present, std.meta.activeTag(said(&running.shared, .usb_2).?));
    try testing.expect(mountedAt("/run/stick/2"));

    far.stickPull(.usb_2);
    _ = try awaitState(&running.shared, .usb_2, .absent);
    try testing.expect(!mountedAt("/run/stick/2"));
}

const Preferences = deck.disk.preferences.Preferences;
const wait_ms = deck.config.preferences.write_after_ms;
/// How long past the wait the settings' file is looked for before the case fails, in ms:
/// six times the wait, for a runner that stalls, and inside the area's own time. The write
/// itself takes a few ms.
const found_within_ms = 30_000;

/// Whether a file of the stick's root is there.
fn there(comptime name: []const u8) bool {
    var buf: [64]u8 = undefined;
    return switch (os.sys.readFile("/run/stick/1/" ++ name, &buf)) {
        .err => |e| if (e == .NOENT) false else true,
        else => true,
    };
}

test "settings a hand changed are kept on the stick: deck.conf written whole in core's form the wait after the change, and not before; the start's value writes nothing" {
    // where the controls thread publishes what it holds, with its first value, at its start
    var held: deck.core.rt.Published(Preferences) = .{};
    held.publish(&.{});
    var running: Running = undefined;
    try running.beginWith(.{ .held = &held });
    defer running.end();
    far.stickPlug(.usb_1);
    _ = try awaitState(&running.shared, .usb_1, .present);

    // a hand's change: deck 2's brake to 700 ms, deck 1 locked. The time is read before the
    // change is published, so the thread's wait begins no earlier than it, but for a thread stopped
    // between its own reading of the clock and its look at what is published
    var changed: Preferences = .{};
    changed.deck[1].brake_ms = 700;
    changed.deck[0].locked = true;
    const at = os.sys.monotonicNs();
    held.publish(&changed);
    os.sys.signal(running.shared.wake);

    // the file, when it is there: what differs from the defaults, a deck's own with its deck.
    // It is looked for from the change on, and the time is read after it was found: a file
    // written before the wait was over is found before it, however late this thread runs,
    // and a late runner only finds it later. The limit is a stall's, not the write's
    const until = at + (wait_ms + found_within_ms) * std.time.ns_per_ms;
    var buf: [256]u8 = undefined;
    const text = while (os.sys.monotonicNs() < until) {
        switch (os.sys.readFile("/run/stick/1/deck.conf", &buf)) {
            .whole => |whole| break whole,
            else => far.sleepMs(50),
        }
    } else {
        std.debug.print("deck.conf was not written within {d} ms of the change\n", .{wait_ms + found_within_ms});
        return error.TestUnexpectedResult;
    };
    const found_after_ms = (os.sys.monotonicNs() - at) / std.time.ns_per_ms;
    if (found_after_ms < wait_ms) {
        std.debug.print("deck.conf was written {d} ms after the change, inside the wait of {d} ms\n", .{ found_after_ms, wait_ms });
        return error.TestUnexpectedResult;
    }
    try testing.expectEqualStrings("deck2.vinyl.brake_ms = 700\ndeck1.vinyl.locked = on\n", text);
    // the write's own names went with its renames
    try testing.expect(!there("deck.conf.part") and !there("deck.conf.new"));

    far.stickPull(.usb_1);
    _ = try awaitState(&running.shared, .usb_1, .absent);
    far.stickClean(.usb_1);
}

test "settings changed just before the stop are written at the stop, the wait not waited for; started again, the stick holds them" {
    var held: deck.core.rt.Published(Preferences) = .{};
    held.publish(&.{});
    var running: Running = undefined;
    try running.beginWith(.{ .held = &held });
    far.stickPlug(.usb_1);
    _ = try awaitState(&running.shared, .usb_1, .present);

    // a hand's change, and the program stopped straight after it
    var changed: Preferences = .{};
    changed.deck[0].start_ms = 1200;
    held.publish(&changed);
    os.sys.signal(running.shared.wake);
    const at = os.sys.monotonicNs();
    running.end();
    try testing.expect(os.sys.monotonicNs() - at < wait_ms * std.time.ns_per_ms);
    try testing.expect(!mountedAt("/run/stick/1"));

    // the stick still in: met at the next start, its file read as the program's own
    try running.begin();
    defer running.end();
    _ = try awaitState(&running.shared, .usb_1, .present);
    var buf: [256]u8 = undefined;
    const text = switch (os.sys.readFile("/run/stick/1/deck.conf", &buf)) {
        .whole => |whole| whole,
        else => return error.TestUnexpectedResult,
    };
    try testing.expectEqualStrings("deck1.vinyl.start_ms = 1200\n", text);
    // and read by the thread at the start, for the controls thread
    try testing.expectEqual(@as(u16, 1200), (try awaitRead(&running.shared)).deck[0].start_ms);

    far.stickPull(.usb_1);
    _ = try awaitState(&running.shared, .usb_1, .absent);
    far.stickClean(.usb_1);
}

/// Wait until the thread publishes settings read from a drive.
fn awaitRead(shared: *Disk.Shared) !Preferences {
    const until = os.sys.monotonicNs() + 15 * std.time.ns_per_s;
    var read: Preferences = undefined;
    while (os.sys.monotonicNs() < until) {
        if (shared.read.read(&read) != null) return read;
        far.sleepMs(5);
    }
    std.debug.print("no settings were read from a drive\n", .{});
    return error.TestUnexpectedResult;
}

/// A file made on the stick as a pull would have left it, its bytes written straight.
fn leave(comptime name: []const u8, bytes: []const u8) !void {
    const fd = os.sys.open("/run/stick/1/" ++ name, .{ .ACCMODE = .WRONLY, .CREAT = true, .TRUNC = true }, 0o644) orelse return error.TestUnexpectedResult;
    defer os.sys.close(fd);
    try testing.expectEqual(os.sys.Write{ .wrote = bytes.len }, os.sys.write(fd, bytes));
    try testing.expectEqual(@as(usize, 0), linux.fsync(fd));
}

test "a pull between the rename over deck.conf's two changes is repaired before the file is read: the part file removed, the staged file given the name and read" {
    // what a pull at that moment leaves, made on the stick mounted here before the thread
    // starts: no deck.conf, a whole staged file, and a part file of a write after it
    const events = try os.uevent.open(null);
    defer os.sys.close(events);
    const name = try bench.plugged(events, .usb_1);
    var device_buf: [48]u8 = undefined;
    const device = try std.fmt.bufPrintSentinel(&device_buf, "/dev/{s}", .{name.slice()}, 0);
    _ = linux.mkdir("/run/stick", 0o755);
    _ = linux.mkdir("/run/stick/1", 0o755);
    try testing.expectEqual(linux.E.SUCCESS, os.mount.mount(device, "/run/stick/1", deck.disk.drive.file_system, .{ .nosuid = true, .nodev = true, .noexec = true, .noatime = true }, null));
    _ = linux.unlink("/run/stick/1/deck.conf");
    try leave("deck.conf.new", "deck2.vinyl.locked = on\n");
    try leave("deck.conf.part", "deck2.vinyl.loc");
    try testing.expectEqual(linux.E.SUCCESS, os.mount.unmount("/run/stick/1"));

    var running: Running = undefined;
    try running.begin();
    defer running.end();
    _ = try awaitState(&running.shared, .usb_1, .present);
    const read = try awaitRead(&running.shared);
    try testing.expect(read.deck[1].locked and !read.deck[0].locked);
    var buf: [256]u8 = undefined;
    const text = switch (os.sys.readFile("/run/stick/1/deck.conf", &buf)) {
        .whole => |whole| whole,
        else => return error.TestUnexpectedResult,
    };
    try testing.expectEqualStrings("deck2.vinyl.locked = on\n", text);
    try testing.expect(!there("deck.conf.part") and !there("deck.conf.new"));

    far.stickPull(.usb_1);
    _ = try awaitState(&running.shared, .usb_1, .absent);
    far.stickClean(.usb_1);
}
