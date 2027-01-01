//! The deck program itself, the file the image carries, used as a person uses it: a stick
//! put in, its files browsed, LOAD and PLAY pressed, and both decks listened to. Nothing of
//! the program is taken apart and no part of it is played by the case: what goes in is the
//! microcontrollers' replies and the stick, and what comes out is the sound on each deck's
//! link and the program's lines in the kernel's log.
//!
//! It is not shown here what the program draws, nor anything from a desktop.
const std = @import("std");
const os = @import("os");
const board = @import("board");
const deck = @import("deck");
const far = @import("far");
const bench = @import("bench.zig");
const tracks = @import("tracks.zig");

const linux = std.os.linux;
const testing = std.testing;
const Control = deck.links.control_map.Control;
const rate = deck.config.arena.rate;

/// The deck program, in the test initramfs for the tests that start one.
const program = "/fixtures/deck";

/// How long the program is given to say something, on the machine's clock.
const patience_ns = 30 * std.time.ns_per_s;

/// The program's lines, read from the kernel's log as `dmesg` reads them, from where it
/// stood when the program was started.
const Log = struct {
    fd: i32,
    text: [256 * 1024]u8 = undefined,
    len: usize = 0,

    /// The kernel takes every line a program writes to its log, as the supervisor sets it.
    fn open() !Log {
        const limit = os.sys.open("/proc/sys/kernel/printk_devkmsg", .{ .ACCMODE = .WRONLY }, 0) orelse return error.NoLog;
        defer os.sys.close(limit);
        try testing.expectEqual(@as(usize, 3), os.sys.write(limit, "on\n").wrote);
        const fd = os.sys.open("/dev/kmsg", .{ .ACCMODE = .RDONLY, .NONBLOCK = true }, 0) orelse return error.NoLog;
        errdefer os.sys.close(fd);
        // `llseek`: a 32-bit machine has no other
        var at: i64 = undefined;
        try testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.llseek(fd, 0, &at, linux.SEEK.END)));
        return .{ .fd = fd };
    }

    fn close(self: *Log) void {
        os.sys.close(self.fd);
    }

    /// Take what has been said since the last look: the text of each record, a line each.
    fn look(self: *Log) !void {
        var record: [2048]u8 = undefined;
        while (true) {
            const rc = linux.read(self.fd, &record, record.len);
            switch (linux.errno(rc)) {
                .SUCCESS => {},
                .AGAIN => return,
                // overwritten before it was read: a line looked for may be among them
                .PIPE => return error.LinesLost,
                else => return error.NoLog,
            }
            const whole = record[0..rc];
            const text = whole[(std.mem.indexOfScalar(u8, whole, ';') orelse continue) + 1 ..];
            const line = text[0 .. (std.mem.indexOfScalar(u8, text, '\n') orelse continue) + 1];
            if (self.len + line.len > self.text.len) return error.LogFull;
            @memcpy(self.text[self.len..][0..line.len], line);
            self.len += line.len;
        }
    }

    /// Whether `what` has been said in `n` lines or more.
    fn said(self: *const Log, what: []const u8, n: usize) bool {
        return std.mem.count(u8, self.text[0..self.len], what) >= n;
    }

    /// Wait until `what` has been said in `n` lines.
    fn await(self: *Log, what: []const u8, n: usize) !void {
        const until = os.sys.monotonicNs() + patience_ns;
        while (true) {
            try self.look();
            if (self.said(what, n)) return;
            if (os.sys.monotonicNs() > until) {
                std.debug.print("the program never said \"{s}\" ({d})\n", .{ what, n });
                return error.TestUnexpectedResult;
            }
            far.sleepMs(5);
        }
    }

    /// The number after `before` in the last line that holds `line`, or null with no
    /// such line.
    fn last(self: *const Log, line: []const u8, before: []const u8) !?u32 {
        const at = std.mem.lastIndexOf(u8, self.text[0..self.len], line) orelse return null;
        const rest = self.text[at..self.len];
        const whole = rest[0 .. std.mem.indexOfScalar(u8, rest, '\n') orelse rest.len];
        const from = (std.mem.indexOf(u8, whole, before) orelse return error.TestUnexpectedResult) + before.len;
        var digits = std.mem.tokenizeAny(u8, whole[from..], " ,(");
        return try std.fmt.parseInt(u32, digits.next() orelse return error.TestUnexpectedResult, 10);
    }
};

/// What the mixer's controller answers: one key down or none, and the selector's count.
var selector: u16 = 0;

fn mixer(key: ?Control) !void {
    var frame: [board.links.of(.mixer).read]u8 = @splat(0);
    for (deck.links.control_map.map) |row| {
        if (row.link != .mixer or row.reads != .control) continue;
        if (row.reads.control == .browse) std.mem.writeInt(u16, frame[row.offset..][0..2], selector, .big);
        if (key) |of| if (std.meta.eql(row.reads.control, of)) {
            frame[row.offset] |= row.field.bits;
        };
    }
    board.links.stamp(&frame);
    far.reply(.mixer, &frame);
    try far.replied(.mixer);
}

/// How long a hand waits for the screen after it did something: many of the controls'
/// ticks and of the disk thread's turns. What it then finds is asserted by what it loads.
const screen_ms = 500;

fn press(key: Control) !void {
    try mixer(key);
    try mixer(null);
    far.sleepMs(screen_ms);
}

fn turnSelector(clicks: u8) !void {
    for (0..clicks) |_| {
        selector +%= 1;
        try mixer(null);
    }
    far.sleepMs(screen_ms);
}

fn ended(pid: u32) !os.process.Ended.How {
    const until = os.sys.monotonicNs() + patience_ns;
    while (os.sys.monotonicNs() < until) : (far.sleepMs(5)) {
        const child = os.process.reap() orelse continue;
        try testing.expectEqual(pid, child.pid);
        return child.how;
    }
    std.debug.print("the program did not end when it was told to\n", .{});
    return error.TestUnexpectedResult;
}

/// The two played, of 7.9 MB each: longer than the case plays either for, and long enough to
/// be still loading when they are heard. And the one loaded while they play.
const played_frames = 45 * rate;
const third_frames = 10 * rate;
var file_bytes: [tracks.wavBytes(played_frames)]u8 = undefined;

const first_hertz = 1000;
const second_hertz = 700;
/// What the stick gives a second of the host's time while both tracks are asked for. The
/// machine's second may be up to eight of the host's (`bench.slowStick`), so the first is ten
/// of its seconds or more from whole, and the two seconds a deck needs to be ready are a few.
const loading_bytes_a_second = 100_000;
/// And while they are played: two decks play 353,000 bytes in each of the machine's seconds.
/// At eight of the host's to one, what is left of the two takes three.
const playing_bytes_a_second = 600_000;

/// A tenth of a second of what a deck is heard as, out of half a second listened to: an
/// emulated machine that stands still underruns, which breaks a take and is no fault.
const judged_frames = rate / 10;
const listened_ms = 500;

/// Each deck's link listened to and held to its tone; null for one not listened to.
fn hear(left_hertz: ?u32, right_hertz: ?u32) !void {
    const wants = [board.decks]?u32{ left_hertz, right_hertz };
    for (wants, std.enums.values(board.Deck)) |hertz, which| if (hertz != null) try far.soundTake(which);
    far.sleepMs(listened_ms);
    for (wants, std.enums.values(board.Deck)) |hertz, which| if (hertz) |of| try far.soundTone(which, judged_frames, far.tone.heard(of, 0));
}

var log: Log = undefined;

/// What the line of a deck's counts holds, the left's and the right's.
const said_by = [_][]const u8{ "deck-1: cuts:", "deck-2: cuts:" };

test "LOAD pressed on both decks, the second ready before the first is whole, and PLAY on both: each heard at its own pitch while they still load; then a third file loaded into the left while the right plays on: nothing either played was missing, and told to stop the program ends with status 0" {
    log = try .open();
    defer log.close();
    try mixer(null);
    // both TEMPO sliders at their centres: each track at its own speed
    const centres = deck.config.control.sliders;
    far.reply(.power, &far.sliders(centres[0].centre, centres[1].centre));

    const argv = [_:null]?[*:0]const u8{program};
    const envp = [_:null]?[*:0]const u8{};
    const pid = os.process.spawn(program, &argv, &envp, null) orelse return error.TestUnexpectedResult;
    errdefer _ = os.process.signal(pid, .KILL);
    try log.await("started: a beat every", 1);

    far.stickPlug(.usb_1);
    errdefer far.stickPull(.usb_1);
    const mounted_by = os.sys.monotonicNs() + patience_ns;
    while (!bench.mountedAt("/run/stick/1")) : (far.sleepMs(5)) {
        if (os.sys.monotonicNs() > mounted_by) return error.TestUnexpectedResult;
    }
    const first = "/run/stick/1/a first.wav";
    const second = "/run/stick/1/b second.wav";
    const third = "/run/stick/1/c third.wav";
    try bench.putFile(first, tracks.makeTone(&file_bytes, first_hertz, played_frames));
    try bench.putFile(second, tracks.makeTone(&file_bytes, second_hertz, played_frames));
    try bench.putFile(third, tracks.makeTone(&file_bytes, first_hertz, third_frames));

    // the browser opened on its sources and the stick entered, its files shown before it is
    // slowed; then its first file loaded into the left deck and its second into the right
    try press(.browse_open);
    try turnSelector(deck.disk.browser.rowOf(.{ .drive = .usb_1 }));
    try press(.browse_push);
    try bench.slowStick(.usb_1, first, loading_bytes_a_second);
    try press(.{ .load = .left });
    try turnSelector(1);
    try press(.{ .load = .right });
    try log.await("lane 0: a first.wav", 1);
    try log.await("lane 0: ready", 1);
    try log.await("lane 1: b second.wav", 1);
    try log.await("lane 1: ready", 1);
    // the second deck did not wait for the whole of the first's
    try testing.expect(!log.said("lane 0: the whole track", 1));

    far.stickSlow(.usb_1, playing_bytes_a_second, 0);
    try far.jog.pressPlay(.left);
    try far.jog.pressPlay(.right);
    try hear(first_hertz, second_hertz);
    // what was heard was played with the rest still to come
    try log.look();
    try testing.expect(!log.said("lane 1: the whole track", 1));

    // what a deck has counted is said at the beat after it. Nothing was missing on either: read
    // before the left's track is replaced, for that one is silence from when the next is taken
    far.sleepMs(2 * deck.config.heartbeat.period_ms);
    try log.look();
    for (said_by) |line| try testing.expectEqual(@as(?u32, 0), try log.last(line, "blocks starved "));

    // a file not read before loaded into the left, which plays; the right plays on
    try turnSelector(1);
    try press(.{ .load = .left });
    try log.await("lane 0: c third.wav", 1);
    try log.await("lane 0: ready", 2);
    try hear(null, second_hertz);

    far.stickSlow(.usb_1, 0, 0);
    far.sleepMs(2 * deck.config.heartbeat.period_ms);
    // the stick as it was found, for the next binary
    inline for (.{ first, second, third }) |path| try bench.takeFile(path);
    try testing.expectEqual(linux.E.SUCCESS, os.process.signal(pid, .TERM));
    try testing.expectEqual(os.process.Ended.How{ .exited = 0 }, try ended(pid));
    try log.look();
    try testing.expectEqual(@as(?u32, 0), try log.last(said_by[1], "blocks starved "));
    for (said_by, [_]u32{ 1, 0 }) |line, replaced| {
        try testing.expectEqual(@as(?u32, 1), try log.last(line, "cuts: starts "));
        try testing.expectEqual(@as(?u32, replaced), try log.last(line, "tracks replaced "));
    }
    far.stickPull(.usb_1);
    far.stickClean(.usb_1);
    try far.caughtUp();
}
