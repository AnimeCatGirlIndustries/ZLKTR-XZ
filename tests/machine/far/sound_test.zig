//! The far end of the sound path, as a test asks the runner for it (tools/emu_test.zig,
//! `Sound`): what the machine's card is written is what the far end says a link was sent,
//! and a link's clock held is a stream the driver suspends.
//!
//! The device is written here by the kernel's own calls, with the deck's records
//! (`deck.audio.pcm`) and its words (`deck.audio.words`): the first time either meets the
//! card. The deck's own device and thread come after this
//! (docs/components/deck/notes/deck-thread-plan.md, DS4 and DS5), and their cases take
//! this one's place.
//!
//! The emulator's machine can stand still for tens of milliseconds, and the card underruns
//! when it does. So nothing here says that no underrun happened: an underrun is prepared
//! over and written on, and a take is judged by the runner in the stretches between them.
const std = @import("std");
const os = @import("os");
const board = @import("board");
const deck = @import("deck");
const far = @import("far");

const linux = std.os.linux;
const testing = std.testing;
const pcm = deck.audio.pcm;
const words = deck.audio.words;

/// The card, by the id the kernel's audio spec gives it (xz-linux xz/docs/audio/spec, "The
/// card"); never by its number.
const card_id = "ALPHATHETAD810";
const rate = 44_100;
const periods = 4;

/// A deck's playback device, opened never waiting, asked for the deck's stream and
/// prepared: device 0 is deck 1's, device 1 deck 2's.
fn open(which: board.Deck) !i32 {
    for (0..8) |card| {
        var path_buf: [64]u8 = undefined;
        var id_buf: [64]u8 = undefined;
        const id_path = try std.fmt.bufPrintSentinel(&path_buf, "/sys/class/sound/card{d}/id", .{card}, 0);
        const id = switch (os.sys.readFile(id_path, &id_buf)) {
            .whole => |text| text,
            .too_long, .err => continue,
        };
        if (!std.mem.eql(u8, std.mem.trimEnd(u8, id, "\n"), card_id)) continue;
        const node = try std.fmt.bufPrintSentinel(&path_buf, "/dev/snd/pcmC{d}D{d}p", .{ card, @backingInt(which) }, 0);
        const fd = os.sys.open(node, .{ .ACCMODE = .RDWR, .NONBLOCK = true }, 0) orelse return error.TestUnexpectedResult;
        errdefer os.sys.close(fd);
        var hw = pcm.hwParams(.{ .rate = rate, .channels = 2, .period_frames = words.block_frames, .periods = periods });
        try testing.expectEqual(linux.E.SUCCESS, os.sys.ioctl(fd, pcm.request.hw_params, @intFromPtr(&hw)));
        // the device settled on the block as its period, and four of them
        const settled = pcm.settled(&hw) orelse return error.TestUnexpectedResult;
        try testing.expectEqual(pcm.Settled{ .period_frames = words.block_frames, .buffer_frames = periods * words.block_frames }, settled);
        var sw = pcm.swParams(settled);
        try testing.expectEqual(linux.E.SUCCESS, os.sys.ioctl(fd, pcm.request.sw_params, @intFromPtr(&sw)));
        try testing.expectEqual(linux.E.SUCCESS, os.sys.ioctl(fd, pcm.request.prepare, 0));
        return fd;
    }
    std.debug.print("no sound card has the id \"{s}\"\n", .{card_id});
    return error.TestUnexpectedResult;
}

fn statusOf(fd: i32) !pcm.Status {
    var status = std.mem.zeroes(pcm.Status);
    try testing.expectEqual(linux.E.SUCCESS, os.sys.ioctl(fd, pcm.request.status, @intFromPtr(&status)));
    return status;
}

/// What a stream of blocks met on its way.
const Wrote = struct {
    underruns: u32 = 0,
    /// The driver suspended the stream: its link's clock is away.
    suspended: bool = false,
};

/// Write `blocks` blocks of a tone of `hertz` at half of full scale to `fd`, a block as a
/// plain write of its bytes, each when the device has room. An underrun is prepared over
/// and the block written again. Stops, and says so, when the driver suspends the stream.
fn play(fd: i32, hertz: f64, blocks: u32) !Wrote {
    var wrote: Wrote = .{};
    var frame: u64 = 0;
    const until = os.sys.monotonicNs() + 8 * std.time.ns_per_s;
    for (0..blocks) |_| {
        var block: [words.block_frames][2]f32 = undefined;
        for (&block) |*f| {
            const value: f32 = @floatCast(0.5 * @sin(2 * std.math.pi * hertz * @as(f64, @floatFromInt(frame)) / rate));
            f.* = .{ value, value };
            frame += 1;
        }
        var out: [words.block_frames]words.Frame = undefined;
        try testing.expectEqual(@as(u32, 0), words.make(&out, &block, 1, 1));
        while (true) {
            if (os.sys.monotonicNs() > until) {
                std.debug.print("the device did not take {d} blocks in 8 s\n", .{blocks});
                return error.TestUnexpectedResult;
            }
            switch (os.sys.write(fd, std.mem.asBytes(&out))) {
                // a block is taken whole or not at all
                .wrote => |n| {
                    try testing.expectEqual(@as(usize, @sizeOf(@TypeOf(out))), n);
                    break;
                },
                .err => |e| switch (e) {
                    .AGAIN => far.sleepMs(1),
                    .INTR => {},
                    .PIPE => {
                        wrote.underruns += 1;
                        try testing.expectEqual(linux.E.SUCCESS, os.sys.ioctl(fd, pcm.request.prepare, 0));
                    },
                    .STRPIPE => {
                        wrote.suspended = true;
                        return wrote;
                    },
                    else => {
                        std.debug.print("a write to the device gave {t}\n", .{e});
                        return error.TestUnexpectedResult;
                    },
                },
            }
        }
    }
    return wrote;
}

/// A second of sound, in blocks.
const second = rate / words.block_frames;

test "a tone written to deck 1's device is what the far end says its link was sent: its pitch and its level" {
    const fd = try open(.left);
    defer os.sys.close(fd);
    // the take begins before anything is written, and the runner is given the time to see
    // the line: it looks at the console every 10 ms
    far.soundTake(.left);
    far.sleepMs(300);
    const wrote = try play(fd, 1000, second);
    try testing.expectEqual(false, wrote.suspended);
    // the stream ran: the device took frames, and stamped a period's end
    const status = try statusOf(fd);
    if (status.state == .running) try testing.expect(pcm.edge(&status) != null);
    try testing.expect(status.taken != 0);
    // what is still in the device's buffer goes out; then the take is to be the tone, in at
    // least half a second of stretches with no underrun in them: 1 kHz to within half a hertz, its
    // greatest sample half of full scale to within a hundredth of it
    far.sleepMs(300);
    far.soundTone(.left, rate / 2, .{ .millihertz = 1_000_000, .within = 500, .low = 4_150_000, .high = 4_240_000 });
}

test "deck 2's device is deck 2's link, and a tone a tenth up is told from the first" {
    const fd = try open(.right);
    defer os.sys.close(fd);
    far.soundTake(.right);
    far.sleepMs(300);
    _ = try play(fd, 1100, second / 2);
    far.sleepMs(300);
    far.soundTone(.right, rate / 4, .{ .millihertz = 1_100_000, .within = 500, .low = 4_150_000, .high = 4_240_000 });
}

test "a link whose clock is held is a stream the driver suspends, and prepared again once the clock runs it plays" {
    const fd = try open(.left);
    defer os.sys.close(fd);
    _ = try play(fd, 1000, 2 * periods);
    far.soundClock(.left, .stop);
    // the driver suspends a stream 8 to 12 of its periods after its last interrupt: written
    // on for up to three seconds, the stream is refused as suspended
    const held = try play(fd, 1000, 3 * second);
    try testing.expectEqual(true, held.suspended);
    try testing.expectEqual(pcm.State.suspended, (try statusOf(fd)).state);
    // the clock back: prepared, the stream takes blocks again and runs
    far.soundClock(.left, .run);
    far.sleepMs(100);
    try testing.expectEqual(linux.E.SUCCESS, os.sys.ioctl(fd, pcm.request.prepare, 0));
    far.soundTake(.left);
    far.sleepMs(300);
    const again = try play(fd, 1000, second / 2);
    try testing.expectEqual(false, again.suspended);
    far.sleepMs(300);
    far.soundTone(.left, rate / 4, .{ .millihertz = 1_000_000, .within = 500, .low = 4_150_000, .high = 4_240_000 });
}
