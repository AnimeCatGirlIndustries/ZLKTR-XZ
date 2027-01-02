//! What a machine test asks of the machine around it: of the far ends, one line on the
//! console, which the test runner reads and acts on (tools/emu_test.zig, `Mark`); the line
//! is one write, and begins a line of its own whatever the console held before it. And of
//! the kernel's link driver, a link's device unbound and bound again. And what the cases
//! make the same way: a microcontroller's reply (`replyOf`) and the end of a wait (`Wait`).
//! A module of its own (`far`), so that every machine test has the one wording of each.
const std = @import("std");
const os = @import("os");
const board = @import("board");

const linux = std.os.linux;

const ack = @import("ack.zig");
/// A hand at a deck's jog, at a USB pointing device and at a USB keyboard, the tones the cases
/// listen for, the seat at a deck's thread, the network as a case changes it, and the controls
/// thread's value with what it is handed.
pub const jog = @import("jog.zig");
pub const pointer = @import("pointer.zig");
pub const keyboard = @import("keyboard.zig");
pub const tone = @import("tone.zig");
pub const seat = @import("seat.zig");
pub const network = @import("network.zig");
pub const controls = @import("controls.zig");
/// What the programs of a start whose first program is the supervisor have said.
pub const lines = @import("lines.zig");

/// One line to the runner. The module's own files word their lines with it; a case asks by
/// the functions that do.
pub fn say(comptime format: []const u8, args: anytype) void {
    var buf: [512]u8 = undefined;
    const line = std.fmt.bufPrint(&buf, "\nzlktr-far: " ++ format ++ "\n", args) catch unreachable;
    _ = os.sys.write(2, line);
}

/// The microcontroller of `link` answers `frame`: from now on if it is polled, once if it
/// is gated.
pub fn reply(link: board.links.Id, frame: []const u8) void {
    say("reply {s} {x}", .{ board.links.of(link).label, frame });
}

/// Returns when the runner has done everything asked before this: a picture taken, a take
/// begun, a clock held. The runner acts in the order it is asked, so no case waits a length
/// of time for it.
pub fn caughtUp() !void {
    const number = try ack.next();
    say("step {d}", .{number});
    try ack.done(number);
}

/// The same, and every reply asked of `link` so far has gone over the link: what is left is
/// what the kernel and the program do with it. A gated link moves only when the guest uses
/// it, and a jog answers only once a frame has been written it: without that this fails.
pub fn replied(link: board.links.Id) !void {
    const number = try ack.next();
    say("step {d} {s}", .{ number, board.links.of(link).label });
    try ack.done(number);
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

/// A restart of the program is about to be made: from here the runner watches what the
/// program lights, and the display (tools/emu_test.zig, `Quiet`). `name` is the restart's, one
/// word. Said while the program runs and its lights stand; returns once the runner holds what
/// stands. `level`, here and below, is the backlight's level as the kernel's backlight class
/// holds it now, which the runner cannot read at the machine's edge.
pub fn quietFrom(name: []const u8, level: u32) !void {
    say("quiet {s} from {d}", .{ name, level });
    try caughtUp();
}

/// The run fails unless nothing the watch holds has moved since `quietFrom`. `at` is one word
/// for where the restart has got to. Said only where nothing may move while the runner looks.
pub fn quietStill(name: []const u8, at: []const u8, level: u32) !void {
    say("quiet {s} still {s} {d}", .{ name, at, level });
    try caughtUp();
}

/// The watch ends: what the next program lights from here on is its own.
pub fn quietEnd(name: []const u8) !void {
    say("quiet {s} end", .{name});
    try caughtUp();
}

/// The hub's port a socket is on, as the runner's lines name it: 1 or 2, the last part of
/// the kernel's name for the socket (`1-1.2`). The panel's USB 1 is the hub's port 2
/// (`board.usb`).
fn port(socket: board.usb.Socket) u8 {
    const name = socket.device();
    return name[name.len - 1] - '0';
}

/// A reply of `id` as its microcontroller makes it with nothing held: zeros but the bytes
/// it carries whatever is held (`standingOf`) and what `set` writes, with its check. The
/// emulator's models set a firmware's own bytes whatever a far end stands; a far end's reply
/// carries them too, so that the reply read is the one sent, byte for byte, on a model that
/// sets them and on one that passes a far end's bytes through.
pub fn replyOf(comptime id: board.links.Id, set: []const struct { usize, u8 }) [board.links.of(id).read]u8 {
    var frame: [board.links.of(id).read]u8 = @splat(0);
    for (standingOf(id)) |s| frame[s[0]] = s[1];
    for (set) |s| frame[s[0]] = s[1];
    board.links.stamp(&frame);
    return frame;
}

/// The bytes of `id`'s reply that stand whatever is held. Its firmware's constants
/// (xz-linux's mixer.md and jog.md, "The reply"): the mixer's own version at 48 and 49; a
/// jog's calibration pair at 2, 4 and 4 when its flash holds none in range, and its version
/// at 16 and 17; the erp controller's 01 00 at 28 and 29 (xz-linux's power-controller.md).
/// And the erp controller's power switch on, as it is while the machine runs.
fn standingOf(comptime id: board.links.Id) []const struct { usize, u8 } {
    return switch (id) {
        .mixer => &.{ .{ 48, 0x01 }, .{ 49, 0x16 } },
        .jog_l, .jog_r => &.{ .{ 2, 0x44 }, .{ 16, 0x04 }, .{ 17, 0x08 } },
        .erp => &.{ .{ board.links.power_switch_byte, 1 }, .{ 28, 0x01 } },
    };
}

/// The erp controller's reply with the left TEMPO slider at `left` and the right at
/// `right`, and nothing else held.
pub fn sliders(left: u16, right: u16) [board.links.of(.erp).read]u8 {
    return replyOf(.erp, &.{ .{ 2, @intCast(left >> 8) }, .{ 3, @truncate(left) }, .{ 14, @intCast(right >> 8) }, .{ 15, @truncate(right) } });
}

/// The erp controller's frame as the driver makes it of these light blocks, one a deck: its
/// own level for the lights, the standby light and the mute's release as given, its check.
pub fn erpFrame(blocks: *const [2][52]u8, standby_light: u8, release: bool) [board.links.of(.erp).write]u8 {
    var frame: [board.links.of(.erp).write]u8 = @splat(0);
    frame[0..52].* = blocks[0];
    frame[52..104].* = blocks[1];
    frame[104] = standby_light;
    frame[105] = 0x80;
    frame[109] = @intFromBool(release);
    board.links.stamp(&frame);
    return frame;
}

/// Whether the kernel lists a file system mounted at `dir`. A list that cannot be read is no
/// answer, and ends the run.
pub fn mounted(dir: []const u8) bool {
    var text: [os.mount.list_max]u8 = undefined;
    return os.mount.mounted(os.mount.list(&text) orelse @panic("the kernel's list of mounts was not read"), dir);
}

/// The start's stick is plugged into a socket: an exFAT volume behind a partition table,
/// empty the first time, and from then as this run left it.
pub fn stickPlug(socket: board.usb.Socket) void {
    say("stick plug {d}", .{port(socket)});
}

/// The start's stick is plugged in as `stickPlug` does, and says that it is write-protected,
/// as one with its switch set does.
pub fn stickPlugProtected(socket: board.usb.Socket) void {
    say("stick plug {d} protected", .{port(socket)});
}

/// The socket's stick is pulled, with no word to the machine first.
pub fn stickPull(socket: board.usb.Socket) void {
    say("stick pull {d}", .{port(socket)});
}

/// The socket's stick reads and writes no faster than this, in bytes a second of the host's
/// time; 0 is no limit. It holds for what is asked of the stick after it: a request already
/// waiting keeps the delay it was given.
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

/// How long after a deck says it plays or jumped, or is told a tempo, its link has carried the
/// last of what was before, on the machine's clock: a deck says what it writes, which waits
/// behind what the device's buffer holds, 6 ms. Far more than that, for a stream its driver
/// suspended once and the deck began again. A stream suspended late in the wait, or a machine
/// that stands still for longer than it, can fail a good take.
const link_has_it_ms = 100;

/// What a deck's sound link is sent from here on is a take, until the line that says what
/// it was to be. Said a fixed time after the test's last word to the deck, so that the link
/// carries what the deck now says it plays: a take is judged up to its first broken cycle, so
/// one that began just before a jump would hold nothing. A jump the link carries after the
/// take began fails it only while less of the old tone was taken than the take is to hold:
/// 2,205 frames are 50 ms, so with a prompt runner a jump some 100 to 150 ms late fails and
/// one later still is not told, and a later runner tells only of a jump later by as much.
/// Returns once the runner has begun it, and the ends below once it has ended it (`caughtUp`).
/// A take begins where the far end's clock is when the runner acts, however late.
pub fn soundTake(deck: board.Deck) !void {
    sleepMs(link_has_it_ms);
    say("sound take {d}", .{soundLink(deck)});
    try caughtUp();
}

/// The take ends here: the run fails unless it holds at least `frames` frames and every
/// word of it is 0.
pub fn soundSilence(deck: board.Deck, frames: u32) !void {
    say("sound silence {d} {d}", .{ soundLink(deck), frames });
    try caughtUp();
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
/// channels, and the tone there from the first frame of a stretch the take begins with. An
/// underrun breaks a take into stretches and fails nothing by itself.
pub fn soundTone(deck: board.Deck, frames: u32, want: Tone) !void {
    say("sound tone {d} {d} {d} {d} {d} {d}", .{ soundLink(deck), frames, want.millihertz, want.within, want.low, want.high });
    try caughtUp();
}

/// How long after a flip's event the panel has the frame it was for, whichever way the event
/// came: at the frame's end, 480 us before the panel takes the buffer, or a refresh
/// (`board.panel`) before that end (`Card.drawIndex`).
const panel_has_it_ms = 20;

/// The machine's picture is taken: what its display scans out. Said only once the frame
/// wanted has been shown, which its flip's event says a little before the panel has it: the
/// wait for that is here, on the machine's clock, since the runner may ask for the picture
/// in less of that clock than it takes. The pixels said after it are of this picture.
pub fn picture() void {
    sleepMs(panel_has_it_ms);
    say("picture", .{});
}

/// The run fails unless the pixel at `x`, `y` of the last picture taken is `colour`, red in
/// its highest byte.
pub fn pixel(x: u16, y: u16, colour: u24) void {
    say("pixel {d} {d} {x:0>6}", .{ x, y, colour });
}

pub fn sleepMs(ms: u64) void {
    os.sys.sleepNs(ms * std.time.ns_per_ms);
}

/// The end of a wait. A case loops on what it waits for and sleeps between its looks with
/// `again`: the end is only how long a machine stalled under a busy host is given, never
/// what is waited for.
pub const Wait = struct {
    until_ns: u64,

    pub fn within(ms: u64) Wait {
        return .{ .until_ns = os.sys.monotonicNs() + ms * std.time.ns_per_ms };
    }

    /// Whether the end has passed.
    pub fn over(self: Wait) bool {
        return os.sys.monotonicNs() >= self.until_ns;
    }

    /// `ms` slept before the next look; the case's failure once the end has passed.
    pub fn again(self: Wait, ms: u64) error{TestUnexpectedResult}!void {
        if (self.over()) return error.TestUnexpectedResult;
        sleepMs(ms);
    }
};

/// What a thread last said of itself. A read is one attempt and gives nothing when it meets
/// the thread publishing, which on a machine that stalls can be for a while: it is read
/// until it is whole.
pub fn readWhole(said: anytype, into: anytype) error{TestUnexpectedResult}!void {
    const wait: Wait = .within(15_000);
    while (said.read(into) == null) try wait.again(1);
}

/// The name the SPI bus gives a link's device, which the driver is bound and unbound by:
/// the device whose node in the device tree carries the link's label.
fn busName(link: board.links.Id, buf: *[16]u8) error{NoDevice}![]const u8 {
    for (0..8) |bus| {
        for (0..4) |select| {
            const name = std.fmt.bufPrint(buf, "spi{d}.{d}", .{ bus, select }) catch unreachable;
            var path_buf: [64]u8 = undefined;
            const path = std.fmt.bufPrintSentinel(&path_buf, "/sys/bus/spi/devices/{s}/of_node/label", .{name}, 0) catch unreachable;
            var label_buf: [32]u8 = undefined;
            const label = switch (os.sys.readFile(path, &label_buf)) {
                .whole => |text| text,
                .too_long, .err => continue,
            };
            if (std.mem.eql(u8, std.mem.trimEnd(u8, label, "\x00"), board.links.of(link).label)) return name;
        }
    }
    std.debug.print("no SPI device is labelled {s}\n", .{board.links.of(link).label});
    return error.NoDevice;
}

fn tellDriver(comptime what: []const u8, link: board.links.Id) error{ NoDevice, Refused }!void {
    var name_buf: [16]u8 = undefined;
    const name = try busName(link, &name_buf);
    const path = "/sys/bus/spi/drivers/mculink/" ++ what;
    switch (os.sys.writeFile(path, name)) {
        .wrote => |n| if (n != name.len) return error.Refused,
        .not_opened => return error.Refused,
        .err => |e| {
            std.debug.print("{s} refused {s}: {t}\n", .{ path, name, e });
            return error.Refused;
        },
    }
}

/// The link's device unbound from the kernel's link driver: its node leaves /dev, and a
/// reader of it is told it has gone.
pub fn unbind(link: board.links.Id) error{ NoDevice, Refused }!void {
    try tellDriver("unbind", link);
}

/// The link's device bound to the driver again: its node comes back, as newly bound.
pub fn bind(link: board.links.Id) error{ NoDevice, Refused }!void {
    try tellDriver("bind", link);
}

fn nodeThere(link: board.links.Id) bool {
    return !os.sys.failed(linux.faccessat(linux.AT.FDCWD, board.links.of(link).node, linux.F_OK, 0));
}

/// The link's device unbound and bound again, and its node waited for: the driver as newly
/// bound, with nothing asked of the link and nothing written it. For a case about a link's
/// first open since the driver bound, which holds whatever ran on the machine before it: a
/// program that opened the link (the deck program opens all five) leaves what it asked and
/// wrote in the driver. No one may hold the link open.
pub fn rebound(link: board.links.Id) error{ NoDevice, Refused, TestUnexpectedResult }!void {
    try unbind(link);
    const leaving: Wait = .within(1_000);
    while (nodeThere(link)) try leaving.again(1);
    try bind(link);
    const coming: Wait = .within(2_000);
    while (!nodeThere(link)) try coming.again(1);
}
