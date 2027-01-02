//! The hand at the machine for the start on the emulator of the maintenance program (zig build
//! test-deck, the area maintenance): a test fixture, never shipped. The supervisor is the
//! machine's first program on the recovery kernel, its plan recovery's, and the maintenance
//! program and the tools it runs are the ones the recovery image carries. This stands where the
//! plan has the console's shell (`/sbin/getty`), since what it does is what a person at the unit
//! and at that shell does.
//!
//! In order: the first picture, compared with the program's own painter at points all over it; a
//! copy started by hand, which ends; a read of the flash asked by the erp controller's keys, and
//! the picture of its end; a tool started elsewhere, seen and left alone; the program killed
//! while its own tool reads, and the next run, which finds that tool, ends it and starts none; by
//! touch a question cancelled, and the player asked for: the blank flash has none to load, so the
//! restart is the loader's, and the supervisor makes it.
const std = @import("std");
const os = @import("os");
const board = @import("board");
const core = @import("zlktr_core");
const tools = @import("zlktr_tools");
const maintenance = @import("maintenance");
const devices = @import("devices");
const far = @import("far");

const Interface = maintenance.Interface;
const screen = maintenance.screen;
const scene = screen.scene;
const Target = core.ui.Target;

/// How long a line is waited for, on the machine's clock: a bound, not a time anything is
/// judged by.
const patience_ms = 30_000;
/// The same for a read of the whole flash.
const read_ms = 120_000;

/// Longer than a question or an end stands before its button takes a press.
const guard_ms = core.constants.ui.question_guard_ms + 200;

/// The erp controller's keys of the left deck (docs/components/maintenance/spec/README.md, "The
/// inputs"): a byte of its reply and the bit that is 1 while the key is down.
const Key = enum {
    memory,
    delete,

    fn at(key: Key) struct { usize, u8 } {
        return switch (key) {
            .memory => .{ 8, 0x40 },
            .delete => .{ 8, 0x80 },
        };
    }
};

fn say(comptime format: []const u8, args: anytype) void {
    var buf: [256]u8 = undefined;
    _ = os.sys.write(1, std.fmt.bufPrint(&buf, "\nhand: " ++ format ++ "\n", args) catch unreachable);
}

/// The mixer's link, which the program does not open and this kernel exchanges by itself: how
/// the runner's having acted is known here. The recovery kernel has no /dev/mem, by which the
/// other cases are told (`far.caughtUp`).
var mixer: devices.links.Link = .init(.mixer, .read);
var asked: u16 = 0;

/// Returns when the runner has done everything asked before this: it acts in the order it is
/// asked, and the last thing asked is a reply of the mixer's with the next number in two bytes.
fn caughtUp() !void {
    asked += 1;
    const number: [2]u8 = .{ @truncate(asked >> 8), @truncate(asked) };
    far.reply(.mixer, &far.replyOf(.mixer, &.{ .{ 2, number[0] }, .{ 3, number[1] } }));
    const wait: far.Wait = .within(patience_ms);
    while (true) switch (mixer.next()) {
        .record => |record| switch (record) {
            .frame => |frame| if (std.mem.eql(u8, frame.bytes[2..4], &number)) return,
            .state => {},
        },
        .skipped => {},
        .nothing => try wait.again(1),
        .gone => return error.NoMixer,
    };
}

/// The same, and the erp controller's link has carried the reply that stands.
fn carried() !void {
    try caughtUp();
    const link = board.links.of(.erp);
    const from = try far.lines.transfers(link);
    const wait: far.Wait = .within(patience_ms);
    // the first may have begun before the reply stood
    while (try far.lines.transfers(link) < from + 2) try wait.again(1);
}

/// A key down and let go at the erp controller's far end, each read by the kernel.
fn press(key: Key) !void {
    far.reply(.erp, &far.replyOf(.erp, &.{key.at()}));
    try carried();
    far.reply(.erp, &far.replyOf(.erp, &.{}));
    try carried();
}

/// A finger on the middle of what is pressed, and lifted once it has settled.
fn touch(on: Target) !void {
    const box = scene.targets.boxOf(on);
    const raw = far.controls.touchRaw(box.x + @as(i32, box.w / 2), box.y + @as(i32, box.h / 2));
    far.touch(raw[0], raw[1], 300);
    try caughtUp();
    far.sleepMs(guard_ms);
    far.touchUp();
    try caughtUp();
    far.sleepMs(guard_ms);
}

var painted: Interface.Picture = undefined;

/// The run fails unless the panel shows the picture that the program's painter makes of `state`,
/// by a point in every 64 each way and as many of what is drawn there.
fn shows(state: *const tools.operation.State, marked: bool) !void {
    var interface: Interface = .{};
    const seen: screen.Seen = .{ .started = .{}, .state = state };
    interface.told(&seen, 1);
    if (marked) _ = interface.take(state, &.happened(.from(1), .action, .{ .action = .activate }));
    // long enough after for a button to take a press
    interface.paint(&seen, 1 + guard_ms * std.time.ns_per_ms, &painted);
    far.picture();
    const every = 64;
    var y: u16 = every / 2;
    while (y < Interface.height) : (y += every) {
        var x: u16 = every / 2;
        while (x < Interface.width) : (x += every) far.pixel(x, y, @truncate(painted[@as(usize, y) * Interface.width + x]));
    }
    // and of what is not the page's own colour, its words among it, points spread over all of it
    var inked: usize = 0;
    for (&painted) |colour| inked += @intFromBool(colour != painted[0]);
    const step = inked / 64 + 1;
    var n: usize = 0;
    for (&painted, 0..) |colour, i| {
        if (colour == painted[0]) continue;
        n += 1;
        if (n % step == 0) far.pixel(@intCast(i % Interface.width), @intCast(i / Interface.width), @truncate(colour));
    }
    try caughtUp();
}

/// MEMORY, until the row it is on has started the read for the `n`th time: with no mark shown the
/// first press shows it.
fn read(lines: *far.lines.Lines, n: usize) !void {
    const started = "maintenance: starts read";
    try press(.memory);
    far.sleepMs(guard_ms);
    if (try lines.count(started) < n) try press(.memory);
    try lines.await(started, n, patience_ms);
}

/// A copy of the program started by hand, to its end: its status.
fn copy() !u8 {
    const argv = [_:null]?[*:0]const u8{"/usr/bin/maintenance"};
    const environment = [_:null]?[*:0]const u8{};
    const pid = os.process.spawn("/usr/bin/maintenance", &argv, &environment, .{}) orelse return error.NotStarted;
    const wait: far.Wait = .within(patience_ms);
    while (true) : (try wait.again(5)) {
        while (os.process.reap()) |ended| if (ended.pid == pid) return switch (ended.how) {
            .exited => |status| status,
            .killed => error.CopyKilled,
        };
    }
}

fn all() !void {
    if (!mixer.open()) return error.NoMixer;
    var lines: far.lines.Lines = try .open(&.{ "supervisor: ", "maintenance: " });

    try lines.await("maintenance: the display is in use", 1, patience_ms);
    if (os.sys.exists("/run/maintenance.display")) return error.TheMarkStands;
    var state: tools.operation.State = .{ .inputs = true, .display = .used };
    far.sleepMs(guard_ms);
    try shows(&state, false);
    say("the menu is shown", .{});

    if (try copy() != 1) return error.ACopyRan;
    try lines.await("maintenance: another copy runs already", 1, patience_ms);
    say("a copy ends", .{});

    // the first press shows where the keys are, the second takes the row
    try press(.memory);
    far.sleepMs(guard_ms);
    try shows(&state, true);
    try read(&lines, 1);
    try lines.await("maintenance: read: done", 1, read_ms);
    far.sleepMs(guard_ms);
    state.last = .{ .row = .read, .how = .done };
    try shows(&state, false);
    try press(.delete);
    say("the flash is read", .{});

    // the tools' lock in another's hand
    const fd = os.sys.open(tools.lock.path, .{ .ACCMODE = .RDWR, .CREAT = true }, 0o644) orelse return error.NoLock;
    if (!os.flock.take(fd)) return error.LockHeld;
    try lines.await("maintenance: a tool started elsewhere is at work", 1, patience_ms);
    os.sys.close(fd);
    try lines.await("maintenance: the tool started elsewhere has ended", 1, patience_ms);
    say("another's tool is seen", .{});

    // the program ends where it is and its tool goes on: the next run finds it, ends it, as
    // nobody has what it read, and starts none
    try read(&lines, 2);
    if (os.process.signal(try far.lines.pidOf("maintenance"), .KILL) != .SUCCESS) return error.NotKilled;
    try lines.await("maintenance: read is still at work, started by an earlier run", 1, patience_ms);
    try lines.await("maintenance: read: died", 1, patience_ms);
    try lines.await("maintenance: the display is in use", 2, patience_ms);
    if (try lines.count("maintenance: starts read") != 2) return error.ASecondTool;
    far.sleepMs(guard_ms);
    state.last = null;
    try shows(&state, false);
    say("the next run ends the read it finds", .{});

    const cancel: Target = .{ .kind = .question, .index = @backingInt(scene.targets.QuestionPart.cancel) };
    const act: Target = .{ .kind = .question, .index = @backingInt(scene.targets.QuestionPart.act) };
    try touch(.{ .kind = .menu_tab, .index = @backingInt(screen.Tab.restart) });
    try touch(.{ .kind = .menu_row, .index = 1 });
    try touch(cancel);
    try touch(.{ .kind = .menu_row, .index = 1 });
    if (try lines.count("maintenance: asks the supervisor") != 0) return error.NotCancelled;
    try touch(cancel);
    say("a question is cancelled", .{});

    // the blank flash has no player to load: the restart is then the loader's
    try touch(.{ .kind = .menu_row, .index = 0 });
    try touch(act);
}

pub fn main() void {
    say("started", .{});
    all() catch |e| say("gave up: {t}", .{e});
    // never ended by itself: the supervisor would start it again. Its stop ends it
    while (true) os.sys.sleepNs(3600 * std.time.ns_per_s);
}
