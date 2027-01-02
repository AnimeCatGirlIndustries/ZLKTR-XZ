//! The hand at the machine for the start on the emulator where the deck program is restarted
//! alone and nothing it lights may move (zig build test-deck, the area restart, "the quiet
//! restart"): a test fixture, never shipped. The supervisor is the machine's first program
//! and the deck program is the one the image carries; this stands where the plan has the
//! console's shell (`/sbin/getty`), since what it does is what a person at that shell does:
//! it reads the two programs' lines in the kernel's log, holds the program with the
//! supervisor's hold file, kills it or tells it to stop, and lets it be started again.
//!
//! It judges nothing: what may not move is read by the runner at the machine's ends
//! (tools/emu_test.zig, `Quiet`), at the lines this says:
//!
//!   from           the program runs, its lights standing, MENU's among them
//!   still ended    the program has ended and the supervisor holds the next: nothing runs
//!   still idle     the same, `frames_ms` of the machine's clock later: a display that the
//!                  kernel keeps has ended frames meanwhile
//!   still held     the next program has started, had the mixer's frame taken and shown its
//!                  first picture, and is stopped there (SIGSTOP): it has opened all it
//!                  drives, and has set the display's mode
//!   end            what comes after is the next program's own lights
//!
//! What the look at the next program finds is a program that sets what it drives as it opens
//! it: every light at once, the display reset, the backlight off. A light that rises before
//! its time is not found here: the first that would differ, MENU's, is the ninth of the
//! second carrier, most of a second into the rise. That the lights rise only once the streams
//! run or are found to have no clock, and in their order, is held beside the program
//! (docs/components/deck/spec/machine.md, "Tests").
//!
//! Each is said at an event, a line of the supervisor's or the program's and then two more
//! transfers on every link, so that what the drivers send after the event has reached the far
//! ends. Two restarts, one after the other: the program killed, and the program told to stop,
//! which ends it with its ordered stop and status 0; the supervisor starts it again after
//! either (docs/components/supervisor/spec/README.md, "Restarts").
//!
//! The menu is opened before each restart, so that the lights standing are not the ones a new
//! program shows by itself.
const std = @import("std");
const os = @import("os");
const board = @import("board");
const far = @import("far");

const linux = std.os.linux;

/// How long a line or an event is waited for, on the machine's clock: a bound on a
/// program that never says it, not a time anything is judged by.
const patience_ms = 30_000;

/// How long of the machine's clock the display is given to end a frame with no program
/// running: a dozen of its frames, which are 16 ms each (928 by 525 dots at 30 MHz).
const frames_ms = 200;

/// How long of the machine's clock a program that runs is given to bring its lights up before
/// its restart is watched. They rise a carrier after another, half a second each
/// (`config.lights` of the deck), and nothing in the machine says that the last has: a rise
/// longer than this fails the run, as a light that moved.
const risen_ms = 4_000;

/// The supervisor's file that keeps the program from being started (its plan's
/// `hold_file`, the utility plan's).
const hold_path = "/run/deck.hold";

/// The light of the MENU key, lit while the menu is open.
const menu_light = board.lights.Line.menu.path();

/// MENU in the mixer's reply: byte 16, bit 3, 1 while down
/// (docs/components/deck/spec/links.md, "The mixer", "Read").
const menu_key: struct { usize, u8 } = .{ 16, 0x08 };

const GaveUp = error{GaveUp};

fn say(comptime format: []const u8, args: anytype) void {
    var buf: [256]u8 = undefined;
    const line = std.fmt.bufPrint(&buf, "\nquiet: " ++ format ++ "\n", args) catch unreachable;
    _ = os.sys.write(1, line);
}

/// The two programs' lines, read from the kernel's log from its beginning: the supervisor
/// and the deck program both copy every line there.
const Log = struct {
    fd: i32,
    text: [256 * 1024]u8 = undefined,
    len: usize = 0,

    fn open() GaveUp!Log {
        return .{ .fd = os.sys.open("/dev/kmsg", .{ .ACCMODE = .RDONLY, .NONBLOCK = true }, 0) orelse {
            say("gave up: the kernel's log cannot be opened", .{});
            return error.GaveUp;
        } };
    }

    /// Take what has been said since the last look: the text of each record of the
    /// supervisor's or the program's owner's, a line each.
    fn look(self: *Log) GaveUp!void {
        var record: [2048]u8 = undefined;
        while (true) {
            const whole = switch (os.sys.read(self.fd, &record)) {
                .bytes => |bytes| bytes,
                .err => |e| switch (e) {
                    .AGAIN => return,
                    // records overwritten before they were read: the next read is of the
                    // oldest there is
                    .PIPE => continue,
                    else => {
                        say("gave up: the kernel's log cannot be read ({t})", .{e});
                        return error.GaveUp;
                    },
                },
            };
            const text = whole[(std.mem.indexOfScalar(u8, whole, ';') orelse continue) + 1 ..];
            const line = text[0 .. (std.mem.indexOfScalar(u8, text, '\n') orelse continue) + 1];
            if (std.mem.indexOf(u8, line, "supervisor: ") == null and std.mem.indexOf(u8, line, "machine: ") == null) continue;
            if (self.len + line.len > self.text.len) {
                say("gave up: the lines kept are full", .{});
                return error.GaveUp;
            }
            @memcpy(self.text[self.len..][0..line.len], line);
            self.len += line.len;
        }
    }

    /// How many lines so far hold `what`.
    fn count(self: *Log, what: []const u8) GaveUp!usize {
        try self.look();
        return std.mem.count(u8, self.text[0..self.len], what);
    }

    /// Wait until `what` has been said in `n` lines.
    fn await(self: *Log, what: []const u8, n: usize) GaveUp!void {
        const wait: far.Wait = .within(patience_ms);
        while (try self.count(what) < n) wait.again(2) catch {
            say("gave up: never said, {d} times: {s}", .{ n, what });
            return error.GaveUp;
        };
    }
};

/// The backlight's level as the kernel's backlight class holds it.
fn backlightLevel() GaveUp!u32 {
    var buf: [16]u8 = undefined;
    switch (os.sys.readFile("/sys/class/backlight/backlight/brightness", &buf)) {
        .whole => |text| if (std.fmt.parseInt(u32, std.mem.trimEnd(u8, text, "\n"), 10)) |level| return level else |_| {},
        .too_long, .err => {},
    }
    say("gave up: the backlight's level cannot be read", .{});
    return error.GaveUp;
}

/// What the two programs say, each the part of its line that is looked for.
const said = struct {
    const running = "machine: running: the mute open";
    const held = "supervisor: deck: held while " ++ hold_path ++ " exists";
    const mixer_taken = "machine: mixer: its frame gone out";
    const screen_shown = "machine: screen: its first frame shown";
};

/// The transfers a link's driver has made, by its own count
/// (`/sys/class/misc/mcu-<label>/stats`, its first number).
fn transfers(comptime link: board.links.Link) GaveUp!u64 {
    var buf: [256]u8 = undefined;
    const text = switch (os.sys.readFile("/sys/class/misc/mcu-" ++ link.label ++ "/stats", &buf)) {
        .whole => |whole| whole,
        .too_long, .err => "",
    };
    var words = std.mem.tokenizeAny(u8, text, " \n");
    if (words.next()) |name| if (std.mem.eql(u8, name, "transfers")) {
        if (std.fmt.parseInt(u64, words.next() orelse "", 10)) |n| return n else |_| {}
    };
    say("gave up: the driver's count of {s}'s transfers cannot be read", .{link.label});
    return error.GaveUp;
}

/// Returns once every link has made two transfers more: what each driver was to send at
/// the event before this has then gone out, and the far ends have it.
fn exchanged() GaveUp!void {
    var from: [board.links.count]u64 = undefined;
    inline for (board.links.table, &from) |link, *n| n.* = try transfers(link);
    const wait: far.Wait = .within(patience_ms);
    inline for (board.links.table, from) |link, n| {
        while (try transfers(link) < n + 2) wait.again(1) catch {
            say("gave up: {s} made no two transfers", .{link.label});
            return error.GaveUp;
        };
    }
}

/// The process named `deck`, by the kernel's list.
fn deckPid() GaveUp!u32 {
    var dir = os.dir.open("/proc") orelse {
        say("gave up: /proc cannot be listed", .{});
        return error.GaveUp;
    };
    defer dir.close();
    while (dir.next()) |name| {
        const pid = std.fmt.parseInt(u32, name, 10) catch continue;
        var path: [48]u8 = undefined;
        var comm: [32]u8 = undefined;
        const text = switch (os.sys.readFile(std.fmt.bufPrintSentinel(&path, "/proc/{d}/comm", .{pid}, 0) catch unreachable, &comm)) {
            .whole => |whole| whole,
            .too_long, .err => continue,
        };
        if (std.mem.eql(u8, std.mem.trimEnd(u8, text, "\n"), "deck")) return pid;
    }
    say("gave up: no process is named deck", .{});
    return error.GaveUp;
}

/// MENU pressed and let go at the mixer's far end, and its light waited for: the menu is
/// open, and its light stands with the others.
fn openMenu() !void {
    const down = far.replyOf(.mixer, &.{menu_key});
    far.reply(.mixer, &down);
    try far.replied(.mixer);
    const up = far.replyOf(.mixer, &.{});
    far.reply(.mixer, &up);
    try far.replied(.mixer);
    try menuLight(.lit);
}

/// Wait until MENU's light is as said, by the kernel's word for its line.
fn menuLight(comptime to: enum { lit, out }) GaveUp!void {
    const wait: far.Wait = .within(patience_ms);
    while (true) {
        var level: [8]u8 = undefined;
        switch (os.sys.readFile(menu_light, &level)) {
            .whole => |text| if (std.mem.eql(u8, std.mem.trimEnd(u8, text, "\n"), "0") == (to == .out)) return,
            .too_long, .err => {},
        }
        wait.again(2) catch {
            say("gave up: MENU's light was never " ++ @tagName(to), .{});
            return error.GaveUp;
        };
    }
}

/// How the program is ended.
const Restart = enum {
    /// SIGKILL: it ends where it is, with nothing of its stop.
    kill,
    /// SIGTERM: its ordered stop, which ends with status 0.
    stop,

    fn signal(restart: Restart) linux.SIG {
        return switch (restart) {
            .kill => .KILL,
            .stop => .TERM,
        };
    }
};

fn send(pid: u32, signal: linux.SIG) GaveUp!void {
    const sent = os.process.signal(pid, signal);
    if (sent == .SUCCESS) return;
    say("gave up: the program (pid {d}) was not sent {t} ({t})", .{ pid, signal, sent });
    return error.GaveUp;
}

/// One restart of the program alone, the runner told where it has got to.
fn restarted(log: *Log, comptime restart: Restart) !void {
    const name = @tagName(restart);
    os.sys.sleepNs(risen_ms * std.time.ns_per_ms);
    try openMenu();
    const pid = try deckPid();
    const runs = try log.count(said.running);
    const holds = try log.count(said.held);
    const taken = try log.count(said.mixer_taken);
    const shown = try log.count(said.screen_shown);
    try exchanged();
    try far.quietFrom(name, try backlightLevel());

    // the next program is not started until the hold is gone: the supervisor says so
    // once the one ended is due again
    const hold = os.sys.open(hold_path, .{ .ACCMODE = .WRONLY, .CREAT = true }, 0o644) orelse {
        say("gave up: {s} cannot be made", .{hold_path});
        return error.GaveUp;
    };
    os.sys.close(hold);
    try send(pid, restart.signal());
    try log.await(said.held, holds + 1);
    try exchanged();
    try far.quietStill(name, "ended", try backlightLevel());
    os.sys.sleepNs(frames_ms * std.time.ns_per_ms);
    try exchanged();
    try far.quietStill(name, "idle", try backlightLevel());

    // the next program, stopped once the mixer has taken its frame and its first picture is
    // shown. The sound processor's clock takes no frame of either deck, so no stream runs and
    // the mute stays as it is; the lights come up once each deck is found to have no clock,
    // and the first that differs is most of a second after that. The supervisor ends a
    // program that gives no beat for 10 s of the machine's clock, which bounds the look
    for (std.enums.values(board.Deck)) |deck| far.soundClock(deck, .stop);
    try far.caughtUp();
    const gone = os.sys.unlink(hold_path);
    if (gone != .SUCCESS) {
        say("gave up: {s} cannot be removed ({t})", .{ hold_path, gone });
        return error.GaveUp;
    }
    try log.await(said.mixer_taken, taken + 1);
    try log.await(said.screen_shown, shown + 1);
    const next = try deckPid();
    try send(next, .STOP);
    errdefer send(next, .CONT) catch {};
    try exchanged();
    try far.quietStill(name, "held", try backlightLevel());

    try far.quietEnd(name);
    try send(next, .CONT);

    for (std.enums.values(board.Deck)) |deck| far.soundClock(deck, .run);
    try far.caughtUp();
    try log.await(said.running, runs + 1);
    // the new program's menu is closed: with MENU's light out it has shown its own
    try menuLight(.out);
    say("{s}: restarted", .{name});
}

fn both() !void {
    var log: Log = try .open();
    try log.await(said.running, 1);
    try restarted(&log, .kill);
    try restarted(&log, .stop);
}

pub fn main() void {
    say("started", .{});
    if (both()) |_| say("done", .{}) else |e| switch (e) {
        // what it gave up at is said, and ends the run
        error.GaveUp => {},
        else => say("gave up: {t}", .{e}),
    }
    // never ended by itself: the supervisor would start it again. Its stop ends it
    while (true) os.sys.sleepNs(3600 * std.time.ns_per_s);
}
