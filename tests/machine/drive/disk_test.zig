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
    const empty = try bench.awaitPage(&running.shared, null);
    const published = running.shared.browser.generation();

    far.stickPlug(.usb_1);
    const present = try awaitState(&running.shared, .usb_1, .present);
    // the browser's first page: a new one as the stick may be entered, and before it the same
    // page published again with the stick looked at and mounted, so that a press on it stood
    const offered = try bench.awaitPage(&running.shared, empty.generation);
    try testing.expectEqual(empty.generation + 1, offered.generation);
    try testing.expectEqual(State.present, offered.rows[0].what.drive);
    // three times at the least, and the count moves by two each time (core's `rt.Generation`)
    try testing.expect(running.shared.browser.generation() -% published >= 2 * 3);
    // the drive is the stick's partition, not its disk: a name one longer than the disk's
    try testing.expect(present.present.slice().len > 3);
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

/// The disk thread held where it stands, reading nothing, from `take` until `release`: a
/// signal's handler, run on that thread, waits there. What the case does meanwhile is
/// ordered by what the kernel says and by nothing's speed.
const Held = struct {
    const signal: linux.SIG = .USR2;
    const Word = std.atomic.Value(u32);
    var wanted: Word = .init(0);
    var standing: Word = .init(0);

    fn stand(_: linux.SIG) callconv(.c) void {
        standing.store(1, .release);
        os.futex.wake(&standing);
        while (wanted.load(.acquire) == 1) os.futex.wait(&wanted, 1, std.time.ns_per_s);
        standing.store(0, .release);
        os.futex.wake(&standing);
    }

    fn take(running: *Running) !void {
        const act: linux.Sigaction = .{ .handler = .{ .handler = stand }, .mask = linux.sigemptyset(), .flags = linux.SA.RESTART };
        try testing.expect(!os.sys.failed(linux.sigaction(signal, &act, null)));
        wanted.store(1, .release);
        errdefer release();
        // not held as the owner of the lock every print takes: a case that failed while
        // the thread was held would wait for it for good
        _ = std.debug.lockStderr(&.{});
        defer std.debug.unlockStderr();
        try testing.expect(!os.sys.failed(linux.tgkill(linux.getpid(), running.disk.thread.handle.getHandle(), signal)));
        try become(1);
    }

    /// Let the thread go on; nothing when it is not held.
    fn release() void {
        wanted.store(0, .release);
        os.futex.wake(&wanted);
        become(0) catch {};
    }

    fn become(want: u32) !void {
        const until = os.sys.monotonicNs() + 15 * std.time.ns_per_s;
        while (standing.load(.acquire) != want) {
            if (os.sys.monotonicNs() >= until) {
                std.debug.print("the disk thread was not {s}\n", .{if (want == 1) "held" else "let go"});
                return error.TestUnexpectedResult;
            }
            os.futex.wait(&standing, 1 - want, std.time.ns_per_s);
        }
    }
};

/// How many device events the kernel has dropped for want of room, over every socket that
/// hears them (/proc/net/netlink, `Drops`).
fn dropped() !u32 {
    var text: [16384]u8 = undefined;
    const table = switch (os.sys.readFile("/proc/net/netlink", &text)) {
        .whole => |whole| whole,
        .too_long, .err => return error.TestUnexpectedResult,
    };
    var sum: u32 = 0;
    var lines = std.mem.tokenizeScalar(u8, table, '\n');
    _ = lines.next();
    while (lines.next()) |line| {
        var words = std.mem.tokenizeScalar(u8, line, ' ');
        _ = words.next();
        const protocol = try std.fmt.parseInt(u32, words.next() orelse return error.TestUnexpectedResult, 10);
        if (protocol != linux.NETLINK.KOBJECT_UEVENT) continue;
        for (0..6) |_| _ = words.next();
        sum += try std.fmt.parseInt(u32, words.next() orelse return error.TestUnexpectedResult, 10);
    }
    return sum;
}

/// The times every terminal is said again before the case gives up on a drop.
const says_most = 16;

/// With the thread held, have the kernel say events, none of them a block device's, until
/// it drops one. From then it drops every event for the thread until the thread has read
/// all that waits, so what happens before `release` is never told to it. `events`, the
/// case's own socket, is read empty before each time, so that the drop is the thread's.
fn fillRoom(events: i32) !void {
    var buf: [os.uevent.max_message]u8 = undefined;
    const before = try dropped();
    for (0..says_most) |_| {
        while (true) switch (os.uevent.next(events, &buf)) {
            .event => {},
            .none => break,
            .lost => {
                std.debug.print("the case's own socket had no room for every terminal\n", .{});
                return error.TestUnexpectedResult;
            },
        };
        try testing.expect((os.uevent.replay("/sys/class/tty") orelse 0) != 0);
        if (try dropped() > before) return;
    }
    std.debug.print("no device event was dropped in {d} times every terminal\n", .{says_most});
    return error.TestUnexpectedResult;
}

/// Wait until the thread has been told once more that events were dropped.
fn awaitLost(shared: *Disk.Shared, from: u32) !void {
    const until = os.sys.monotonicNs() + 15 * std.time.ns_per_s;
    while (shared.events_lost.load(.monotonic) == from) {
        if (os.sys.monotonicNs() >= until) {
            std.debug.print("the thread was not told that events were dropped\n", .{});
            return error.TestUnexpectedResult;
        }
        far.sleepMs(5);
    }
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

/// Take a failed case's stick out and wait, at most 15 s, until the kernel has no block device in the
/// socket, so that the next case's thread does not meet it.
fn takeOut(socket: Socket) void {
    far.stickPull(socket);
    const until = os.sys.monotonicNs() + 15 * std.time.ns_per_s;
    while (os.sys.monotonicNs() < until and holdsBlock(socket)) far.sleepMs(5);
    far.stickClean(socket);
}

/// Whether the kernel has a block device in the socket.
fn holdsBlock(socket: Socket) bool {
    var present = os.uevent.Present.open("/sys/class/block") orelse return false;
    defer present.close();
    while (present.next()) |device| {
        if (board.usb.socketOf(device.devpath) == socket) return true;
    }
    return false;
}

test "device events dropped by the kernel: a stick pulled, one plugged, and one changed for another are each as the socket is, by what a look afresh told" {
    // opened before the thread's: the kernel gives an event to the socket opened last
    // first, so one read here was already dropped for the thread
    const events = try os.uevent.open(null);
    defer os.sys.close(events);
    var running: Running = undefined;
    // the kernel's least room
    try running.beginWith(.{ .events_room = 1 });
    defer running.end();
    defer Held.release();
    // whether the runner has the stick in: it ends the whole run at a pull of none
    var in = false;
    errdefer if (in) takeOut(.usb_1);
    const shared = &running.shared;

    in = true;
    const first = try bench.plugged(events, .usb_1);
    const before = (try awaitState(shared, .usb_1, .present)).present;
    // the kernel says which plugging the drive is of
    try testing.expect(before.plug != 0);

    // events dropped while the drive stands: it stays the drive, mounted, and a look tells
    // it nothing. Twice: the second loss is told after the first look has ended
    var told = shared.events_made_up.load(.monotonic);
    for (0..2) |_| {
        try Held.take(&running);
        const lost = shared.events_lost.load(.monotonic);
        try fillRoom(events);
        Held.release();
        try awaitLost(shared, lost);
    }
    const still = (try awaitState(shared, .usb_1, .present)).present;
    try testing.expectEqualStrings(before.slice(), still.slice());
    try testing.expectEqual(before.plug, still.plug);
    try testing.expect(mountedAt("/run/stick/1"));
    try testing.expectEqual(told, shared.events_made_up.load(.monotonic));

    // pulled unheard
    try Held.take(&running);
    try fillRoom(events);
    in = false;
    try bench.pulled(events, .usb_1, &first);
    told = shared.events_made_up.load(.monotonic);
    Held.release();
    _ = try awaitState(shared, .usb_1, .absent);
    try testing.expect(!mountedAt("/run/stick/1"));
    try testing.expect(shared.events_made_up.load(.monotonic) != told);

    // plugged unheard
    try Held.take(&running);
    try fillRoom(events);
    in = true;
    const second = try bench.plugged(events, .usb_1);
    told = shared.events_made_up.load(.monotonic);
    Held.release();
    const old = (try awaitState(shared, .usb_1, .present)).present;
    try testing.expect(mountedAt("/run/stick/1"));
    try testing.expect(shared.events_made_up.load(.monotonic) != told);

    // pulled and plugged unheard: the plugging is another, so the old mount is let go and
    // the stick there now is the drive
    try Held.take(&running);
    try fillRoom(events);
    in = false;
    try bench.pulled(events, .usb_1, &second);
    in = true;
    _ = try bench.plugged(events, .usb_1);
    told = shared.events_made_up.load(.monotonic);
    Held.release();
    const new = try awaitAnotherPlug(shared, .usb_1, old.plug);
    try testing.expect(new.plug != 0);
    try testing.expect(mountedAt("/run/stick/1"));
    try testing.expect(shared.events_made_up.load(.monotonic) != told);

    in = false;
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
    changed.deck[1].times.brake_ms = 700;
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
        // whole once a write is past it: found while it is written, it may be empty
        switch (os.sys.readFile("/run/stick/1/deck.conf", &buf)) {
            .whole => |whole| if (whole.len != 0) break whole,
            else => {},
        }
        far.sleepMs(50);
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
    // the names a write keeps beside the file go once it is in place
    while (there("deck.conf.copy") or there("deck.conf.ready")) : (far.sleepMs(50)) {
        if (os.sys.monotonicNs() >= until) return error.TestUnexpectedResult;
    }

    // the save's last sync may be under way: all of it on the stick before the pull
    linux.sync();
    far.stickPull(.usb_1);
    _ = try awaitState(&running.shared, .usb_1, .absent);
    far.stickClean(.usb_1);
}

test "a save to a stick with no room is said to have failed for that; room made and another change, it is saved and said to be" {
    var held: deck.core.rt.Published(Preferences) = .{};
    held.publish(&.{});
    var running: Running = undefined;
    try running.beginWith(.{ .held = &held });
    defer running.end();
    const shared = &running.shared;
    var in = true;
    errdefer if (in) takeOut(.usb_1);
    far.stickPlug(.usb_1);
    _ = try awaitState(shared, .usb_1, .present);
    // room again for the cases after, whatever becomes of this one
    errdefer if (in) {
        _ = linux.unlink("/run/stick/1/all the room");
        linux.sync();
    };
    try bench.fillStick("/run/stick/1/all the room");

    var changed: Preferences = .{};
    changed.deck[1].times.brake_ms = 700;
    held.publish(&changed);
    os.sys.signal(shared.wake);
    try bench.awaitSaving(shared, .usb_1, .full, wait_ms + found_within_ms);

    try bench.takeFile("/run/stick/1/all the room");
    changed.deck[1].times.brake_ms = 800;
    held.publish(&changed);
    os.sys.signal(shared.wake);
    try bench.awaitSaving(shared, .usb_1, .yes, wait_ms + found_within_ms);
    var buf: [256]u8 = undefined;
    try testing.expectEqualStrings("deck2.vinyl.brake_ms = 800\n", os.sys.readFile("/run/stick/1/deck.conf", &buf).whole);
    try bench.takeFile("/run/stick/1/deck.conf");
    in = false;
    far.stickPull(.usb_1);
    _ = try awaitState(shared, .usb_1, .absent);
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
    changed.deck[0].times.start_ms = 1200;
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
    try testing.expectEqual(@as(u16, 1200), (try awaitRead(&running.shared)).deck[0].times.start_ms);

    far.stickPull(.usb_1);
    _ = try awaitState(&running.shared, .usb_1, .absent);
    far.stickClean(.usb_1);
}

test "while a slow save holds the stop, a drive still present is a row that is leaving and cannot be entered" {
    const events = try os.uevent.open(null);
    defer os.sys.close(events);
    var held: deck.core.rt.Published(Preferences) = .{};
    held.publish(&.{});
    var running: Running = undefined;
    try running.beginWith(.{ .held = &held });
    // a failure takes the stick out, at its own speed, once the thread has let it go
    var in = false;
    errdefer if (in) takeOut(.usb_1);
    var going = true;
    defer if (going) running.end();
    const shared = &running.shared;
    in = true;
    const name = try bench.plugged(events, .usb_1);
    _ = try awaitState(shared, .usb_1, .present);
    const row = deck.disk.browser.rowOf(.{ .drive = .usb_1 });
    var view = try bench.awaitPage(shared, null);
    while (view.rows[row].what.drive != .present) view = try bench.awaitPage(shared, view.generation);

    // a sector a second, for a save of nine syncs: it outlasts what is looked at below
    far.stickSlow(.usb_1, 0, 512);
    errdefer if (in) far.stickSlow(.usb_1, 0, 0);
    try far.caughtUp();
    var changed: Preferences = .{};
    changed.deck[0].times.start_ms = 1300;
    held.publish(&changed);
    running.disk.thread.askToStop();
    os.sys.signal(shared.wake);
    view = try bench.awaitPage(shared, view.generation);
    // looked at after the page: the drive had not been let go when the page was made
    try testing.expectEqual(State.present, std.meta.activeTag(said(shared, .usb_1).?));
    try testing.expectEqual(deck.core.browser.Standing.leaving, view.rows[row].what.drive);
    try testing.expect(!view.rows[row].opens());

    far.stickSlow(.usb_1, 0, 0);
    running.end();
    going = false;
    try testing.expect(!mountedAt("/run/stick/1"));
    in = false;
    try bench.pulled(events, .usb_1, &name);
    far.stickClean(.usb_1);
}

test "settings changed, then all turned back to their defaults, each kept at a stop: the next start finds the defaults, not the settings before" {
    var held: deck.core.rt.Published(Preferences) = .{};
    held.publish(&.{});
    var changed: Preferences = .{};
    changed.deck[1].times.brake_ms = 700;
    var running: Running = undefined;
    try running.beginWith(.{ .held = &held });
    var going = true;
    defer if (going) running.end();
    far.stickPlug(.usb_1);
    _ = try awaitState(&running.shared, .usb_1, .present);
    held.publish(&changed);
    os.sys.signal(running.shared.wake);
    running.end();
    going = false;

    try running.beginWith(.{ .held = &held });
    going = true;
    try testing.expectEqual(changed, try awaitRead(&running.shared));
    held.publish(&.{});
    os.sys.signal(running.shared.wake);
    running.end();
    going = false;

    try running.beginWith(.{ .held = &held });
    going = true;
    try testing.expectEqual(Preferences{}, try awaitRead(&running.shared));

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

test "a stick pulled in the middle of a save: the settings are read from the copy, half a deck.conf beside it, and the save is finished with no hand's change: deck.conf alone, whole" {
    // what a pull after deck.conf was begun again leaves, made on the stick mounted here
    // before the thread starts
    const events = try os.uevent.open(null);
    defer os.sys.close(events);
    const name = try bench.plugged(events, .usb_1);
    var device_buf: [48]u8 = undefined;
    const device = try std.fmt.bufPrintSentinel(&device_buf, "/dev/{s}", .{name.slice()}, 0);
    _ = linux.mkdir("/run/stick", 0o755);
    _ = linux.mkdir("/run/stick/1", 0o755);
    try testing.expectEqual(linux.E.SUCCESS, os.mount.mount(device, "/run/stick/1", deck.disk.drive.file_system, .{ .nosuid = true, .nodev = true, .noexec = true, .noatime = true }, null));
    try leave("deck.conf.copy", "deck2.vinyl.locked = on\n");
    try leave("deck.conf.ready", "");
    try leave("deck.conf", "deck2.vinyl.loc");
    try testing.expectEqual(linux.E.SUCCESS, os.mount.unmount("/run/stick/1"));

    var running: Running = undefined;
    try running.begin();
    defer running.end();
    _ = try awaitState(&running.shared, .usb_1, .present);
    const read = try awaitRead(&running.shared);
    try testing.expect(read.deck[1].locked and !read.deck[0].locked);
    const until = os.sys.monotonicNs() + found_within_ms * std.time.ns_per_ms;
    while (there("deck.conf.copy") or there("deck.conf.ready")) : (far.sleepMs(50)) {
        if (os.sys.monotonicNs() >= until) return error.TestUnexpectedResult;
    }
    var buf: [256]u8 = undefined;
    try testing.expectEqualStrings("deck2.vinyl.locked = on\n", os.sys.readFile("/run/stick/1/deck.conf", &buf).whole);

    linux.sync(); // the save's last may be under way
    far.stickPull(.usb_1);
    _ = try awaitState(&running.shared, .usb_1, .absent);
    far.stickClean(.usb_1);
}
