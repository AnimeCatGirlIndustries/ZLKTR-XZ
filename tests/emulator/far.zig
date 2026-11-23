//! What a test asks of the far ends: one line on the console, which the test runner reads
//! and acts on (tools/emu_test.zig, `Mark`). The line is one write, and begins a line of its
//! own whatever the console held before it. A module of its own (`far`), so that every
//! machine test that asks has the one wording of each line.
const std = @import("std");
const os = @import("os");
const board = @import("board");

const linux = std.os.linux;

fn say(comptime format: []const u8, args: anytype) void {
    var buf: [512]u8 = undefined;
    const line = std.fmt.bufPrint(&buf, "\nzlktr-far: " ++ format ++ "\n", args) catch unreachable;
    _ = os.sys.write(2, line);
}

/// The microcontroller of `link` answers `frame`: from now on if it is polled, once if it
/// is gated.
pub fn reply(link: board.links.Id, frame: []const u8) void {
    say("reply {s} {x}", .{ board.links.of(link).label, frame });
}

/// The run fails unless `link` has been sent `frame` by its end.
pub fn sent(link: board.links.Id, frame: []const u8) void {
    say("sent {s} {x}", .{ board.links.of(link).label, frame });
}

/// A touch at the controller's raw X and Y, with this resistance.
pub fn touch(x: u16, y: u16, ohms: u32) void {
    say("touch {d} {d} {d}", .{ x, y, ohms });
}

pub fn touchUp() void {
    say("touch up", .{});
}

/// The hub's port a socket is on, as the runner's lines name it: 1 or 2.
fn port(socket: board.usb.Socket) u8 {
    return @as(u8, @backingInt(socket)) + 1;
}

/// The start's stick is plugged into a socket: an exFAT volume behind a partition table,
/// empty the first time, and from then as this run left it.
pub fn stickPlug(socket: board.usb.Socket) void {
    say("stick plug {d}", .{port(socket)});
}

/// The socket's stick is pulled, with no word to the machine first.
pub fn stickPull(socket: board.usb.Socket) void {
    say("stick pull {d}", .{port(socket)});
}

/// The socket's stick reads and writes no faster than this, in bytes a second; 0 is no
/// limit. It holds for what is asked of the stick after it: a request already waiting
/// keeps the delay it was given.
pub fn stickSlow(socket: board.usb.Socket, read_bytes_a_second: u64, write_bytes_a_second: u64) void {
    say("stick slow {d} {d} {d}", .{ port(socket), read_bytes_a_second, write_bytes_a_second });
}

/// The next `reads` reads of the socket's stick that hold its `sector` (of 512 bytes, from
/// the disk's start) answer an I/O error; other reads, and those after, are answered.
/// Reads of the disk: the machine's kernel asks a failed read again, and reads ahead.
pub fn stickFail(socket: board.usb.Socket, sector: u64, reads: u16) void {
    say("stick fail {d} {d} {d}", .{ port(socket), sector, reads });
}

/// The run fails unless, at its end, the socket's stick has been pulled and what is on it
/// is a clean exFAT volume by the reference checker.
pub fn stickClean(socket: board.usb.Socket) void {
    say("stick clean {d}", .{port(socket)});
}

/// The sound path's link a deck's audio goes out on, as the runner's lines name it: 1 or 2.
fn soundLink(deck: board.Deck) u8 {
    return @as(u8, @backingInt(deck)) + 1;
}

/// The clock of a deck's sound link is held (nothing more is taken from the link), or let
/// run again. Only in a start that was given the sound far end.
pub fn soundClock(deck: board.Deck, to: enum { run, stop }) void {
    say("sound clock {d} {t}", .{ soundLink(deck), to });
}

/// How long the runner is given to act on a line that begins or ends a take, before the
/// test goes on to change what the link carries: it reads the machine's lines a few
/// milliseconds after they are said, later on a busy host, and a take begins and ends
/// where the far end's clock is when it does.
const take_settle_ms = 300;

/// What a deck's sound link is sent from here on is a take, until the line that says what
/// it was to be.
pub fn soundTake(deck: board.Deck) void {
    say("sound take {d}", .{soundLink(deck)});
    sleepMs(take_settle_ms);
}

/// The take ends here: the run fails unless it holds at least `frames` frames and every
/// word of it is 0.
pub fn soundSilence(deck: board.Deck, frames: u32) void {
    say("sound silence {d} {d}", .{ soundLink(deck), frames });
    sleepMs(take_settle_ms);
}

/// A tone a take is to be: its pitch at 44,100 frames a second and how far from it a
/// stretch's may be, in millihertz; and the size of its greatest sample, of 24 bits.
pub const Tone = struct {
    millihertz: u32,
    within: u32,
    low: u32,
    high: u32,
};

/// The take ends here: the run fails unless it holds at least `frames` frames in stretches
/// long enough to judge (1,024 frames with no underrun in them), each that tone on both
/// channels. An underrun breaks a take into stretches and fails nothing by itself.
pub fn soundTone(deck: board.Deck, frames: u32, tone: Tone) void {
    say("sound tone {d} {d} {d} {d} {d} {d}", .{ soundLink(deck), frames, tone.millihertz, tone.within, tone.low, tone.high });
    sleepMs(take_settle_ms);
}

/// The machine's picture is taken now: what its display scans out. Said only once the
/// frame wanted has been shown; the pixels said after it are of this picture.
pub fn picture() void {
    say("picture", .{});
}

/// The run fails unless the pixel at `x`, `y` of the last picture taken is `colour`, red in
/// its highest byte.
pub fn pixel(x: u16, y: u16, colour: u24) void {
    say("pixel {d} {d} {x:0>6}", .{ x, y, colour });
}

pub fn sleepMs(ms: u64) void {
    const t: linux.timespec = .{ .sec = @intCast(ms / 1000), .nsec = @intCast((ms % 1000) * std.time.ns_per_ms) };
    _ = linux.nanosleep(&t, null);
}
