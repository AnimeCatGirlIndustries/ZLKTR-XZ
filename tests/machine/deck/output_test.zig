//! A deck's device (`deck.audio.Output`) on the emulator's machine's card, with the test
//! runner listening at the far end of the two links: what a deck's device is written is
//! what its link was sent, and each thing the device can say is said when it is so.
//!
//! The emulator's machine can stand still for tens of milliseconds, and the card underruns
//! when it does. So no case says that no underrun happened: one that plays prepares over
//! an underrun and writes on, and a take is judged by the runner in the stretches between
//! them. What a turn costs is asserted nowhere here.
const std = @import("std");
const os = @import("os");
const board = @import("board");
const deck = @import("deck");
const far = @import("far");

const linux = std.os.linux;
const testing = std.testing;
const Output = deck.audio.Output;
const words = deck.audio.words;

const rate = deck.config.arena.rate;
/// A second of sound, in blocks.
const second = rate / words.block_frames;

fn open(which: board.Deck) !Output {
    return switch (Output.open(which)) {
        .device => |device| device,
        .refused => |why| {
            std.debug.print("{t}'s device was refused: {t}\n", .{ which, why });
            return error.TestUnexpectedResult;
        },
    };
}

fn statusOf(out: *Output) !Output.Status {
    return switch (out.status()) {
        .is => |status| status,
        .failed => |e| {
            std.debug.print("the device's status was refused: {t}\n", .{e});
            return error.TestUnexpectedResult;
        },
    };
}

/// Wait, as a deck's thread does in its ring, until the device is ready for a block or has
/// something to say: at most a second.
fn ready(out: *const Output) !void {
    var fds = [_]linux.pollfd{.{ .fd = out.fd, .events = linux.POLL.OUT, .revents = 0 }};
    if (linux.poll(&fds, fds.len, 1000) != 1) {
        std.debug.print("the device was not ready for a block within a second\n", .{});
        return error.TestUnexpectedResult;
    }
}

/// A block of a tone of `hertz` at half of full scale, from frame `at` of the tone.
fn tone(hertz: f64, at: u64) [words.block_frames]words.Frame {
    var block: [words.block_frames][2]f32 = undefined;
    for (&block, 0..) |*f, i| {
        const frame = at + i;
        const value: f32 = @floatCast(0.5 * @sin(2 * std.math.pi * hertz * @as(f64, @floatFromInt(frame)) / rate));
        f.* = .{ value, value };
    }
    var out: [words.block_frames]words.Frame = undefined;
    std.debug.assert(words.make(&out, &block, 1, 1) == 0);
    return out;
}

/// What a run of blocks met on its way.
const Played = struct {
    /// Blocks the device took.
    blocks: u32 = 0,
    /// Streams begun over: an underrun, or a suspension, prepared over.
    prepared: u32 = 0,
    /// The driver suspended the stream and the run was to end there.
    suspended: bool = false,
};

/// What a run does when the driver suspends its stream.
const Suspended = enum {
    /// Prepare and play on, as after an underrun: the link's clock is running, and the
    /// machine stood still for longer than the driver waits for a period (eight of them),
    /// which the emulator's machine does on a loaded host.
    play_on,
    /// End the run and say so: the link's clock is held.
    end,
};

/// Write blocks of the tone, each when the device is ready for it, until `clean` of them
/// in a row have been taken with no underrun and no suspension between them: a stretch
/// the far end can judge, gathered over as long as it takes, and `most` blocks at the
/// most. An underrun is prepared over and the block written again; so is a suspension,
/// unless the run is to end at one. A machine that stands still changes how long this
/// takes, never what it leaves at the far end.
fn play(out: *Output, hertz: f64, clean: u32, most: u32, when_suspended: Suspended) !Played {
    var played: Played = .{};
    var in_a_row: u32 = 0;
    while (in_a_row < clean) {
        if (played.blocks == most or played.prepared > most) {
            std.debug.print("{d} blocks in a row were never taken: {d} taken in all, the stream begun over {d} times\n", .{ clean, played.blocks, played.prepared });
            return error.TestUnexpectedResult;
        }
        const block = tone(hertz, @as(u64, played.blocks) * words.block_frames);
        try ready(out);
        switch (out.write(&block)) {
            .done => {
                played.blocks += 1;
                in_a_row += 1;
            },
            .underrun => {
                played.prepared += 1;
                in_a_row = 0;
                try testing.expectEqual(Output.Said.done, out.prepare());
            },
            .suspended => switch (when_suspended) {
                .end => {
                    played.suspended = true;
                    return played;
                },
                .play_on => {
                    played.prepared += 1;
                    in_a_row = 0;
                    try testing.expectEqual(Output.Said.done, out.prepare());
                },
            },
            // the wait said there was room: this is a finding
            .no_room => return error.TestUnexpectedResult,
            .failed => |e| {
                std.debug.print("a write to the device gave {t}\n", .{e});
                return error.TestUnexpectedResult;
            },
        }
    }
    return played;
}

/// The blocks a judged run is: a tenth of a second taken with no stall. And the frames
/// of it the far end is to find as the tone: half, since what the card plays beside a
/// stream's edge is not judged.
const clean_run = second / 10;
const judged_frames = clean_run * words.block_frames / 2;

/// A 1 kHz tone at half of full scale, as the far end is to find it: to within half a
/// hertz, its greatest sample within a hundredth of the level.
const heard_1k: far.Tone = .{ .millihertz = 1_000_000, .within = 500, .low = 4_150_000, .high = 4_240_000 };

test "a deck's device is found by the card's id, opened and prepared: a first stream, nothing written, room for the whole buffer" {
    var out = try open(.left);
    defer out.close();
    try testing.expectEqual(@as(u32, 1), out.stream);
    const status = try statusOf(&out);
    try testing.expectEqual(deck.audio.pcm.State.prepared, status.state);
    try testing.expectEqual(@as(u64, 0), status.written);
    try testing.expectEqual(@as(u32, Output.buffer_frames), status.room);
    // no period has ended: the stream has no edge
    try testing.expectEqual(deck.timing.report.Report{ .stream = 1, .edge_frames = 0, .edge_ns = 0 }, status.clock);
    // the device is one stream's at a time: a second open of it is refused
    try testing.expectEqual(Output.Opened{ .refused = .device }, Output.open(.left));
}

test "a tone written to deck 1's device is what the far end says its link was sent, and the device says how far it is" {
    var out = try open(.left);
    defer out.close();
    // the take begins before anything is written
    try far.soundTake(.left);
    const before = os.sys.monotonicNs();
    const played = try play(&out, 1000, clean_run, 4 * second, .play_on);
    // where it is: the stream's frames written, of which the device has taken some but
    // not more; a period's end stamped, between the first write and now
    const status = try statusOf(&out);
    if (played.prepared == 0) try testing.expectEqual(@as(u64, played.blocks) * words.block_frames, status.written);
    if (status.state == .running) {
        try testing.expect(status.clock.edge_frames != 0);
        try testing.expect(status.clock.edge_frames <= status.written);
        try testing.expectEqual(@as(u64, 0), status.clock.edge_frames % words.block_frames);
        try testing.expect(status.clock.edge_ns > before and status.clock.edge_ns <= os.sys.monotonicNs());
    }
    try testing.expectEqual(1 + played.prepared, status.clock.stream);
    // what is still in the device's buffer goes out; then the take is to be the tone, in
    // at least half of the run that was taken with no stall
    far.sleepMs(300);
    try far.soundTone(.left, judged_frames, heard_1k);
}

test "deck 2's device is deck 2's link, and a tone a tenth up is told from deck 1's" {
    var out = try open(.right);
    defer out.close();
    try far.soundTake(.right);
    _ = try play(&out, 1100, clean_run, 4 * second, .play_on);
    far.sleepMs(300);
    try far.soundTone(.right, judged_frames, .{ .millihertz = 1_100_000, .within = 500, .low = 4_150_000, .high = 4_240_000 });
}

test "a device written with no room says so and takes nothing; one left to run empty says underrun, and prepared is a new stream" {
    var out = try open(.left);
    defer out.close();
    // silence, block after block with no wait between: the buffer holds four, and the
    // stream starts when it is full. Unless the machine stood still long enough for the
    // card to take a period between two writes, the fifth has no room
    const silence: [words.block_frames]words.Frame = @splat(.{ 0, 0 });
    var taken: u32 = 0;
    const refused: Output.Said = while (taken < 64) : (taken += 1) {
        const said = out.write(&silence);
        if (said != .done) break said;
    } else .done;
    try testing.expect(taken >= deck.config.audio.periods);
    try testing.expect(refused == .no_room or refused == .underrun);
    try testing.expectEqual(@as(u64, taken) * words.block_frames, out.written);
    // left alone, the stream plays what it holds and runs empty: the next write is refused
    // as an underrun, and so is every one until the device is prepared. (On a machine that
    // stood still through it the driver may have suspended the stream first: refused all
    // the same, and prepared over the same way.)
    far.sleepMs(100);
    const stopped = out.write(&silence);
    try testing.expect(stopped == .underrun or stopped == .suspended);
    try testing.expectEqual(stopped, out.write(&silence));
    const state = (try statusOf(&out)).state;
    try testing.expect(state == if (stopped == .underrun) deck.audio.pcm.State.xrun else deck.audio.pcm.State.suspended);
    const stream = out.stream;
    try testing.expectEqual(Output.Said.done, out.prepare());
    try testing.expectEqual(stream + 1, out.stream);
    try testing.expectEqual(@as(u64, 0), out.written);
    try testing.expectEqual(Output.Said.done, out.write(&silence));
    try testing.expectEqual(@as(u64, words.block_frames), (try statusOf(&out)).written);
}

test "a link whose clock is held is a stream the driver suspends; prepared once the clock runs, it plays again" {
    var out = try open(.left);
    defer out.close();
    _ = try play(&out, 1000, 2 * deck.config.audio.periods, second, .play_on);
    far.soundClock(.left, .stop);
    // the driver suspends a stream 8 to 12 of its periods after its last interrupt: written
    // on until the runner has held the clock, so that it is held under a stream that runs,
    // the stream is refused as suspended, and says so. Twenty seconds of blocks is how long
    // the case stands for the runner, not a time anything is measured by
    const held = try play(&out, 1000, 20 * second, 20 * second, .end);
    try testing.expectEqual(true, held.suspended);
    try testing.expectEqual(Output.Said.suspended, out.write(&tone(1000, 0)));
    try testing.expectEqual(deck.audio.pcm.State.suspended, (try statusOf(&out)).state);
    // the clock back: prepared, the stream takes blocks again and is heard
    far.soundClock(.left, .run);
    try far.Step.once();
    try testing.expectEqual(Output.Said.done, out.prepare());
    try far.soundTake(.left);
    _ = try play(&out, 1000, clean_run, 4 * second, .play_on);
    far.sleepMs(300);
    try far.soundTone(.left, judged_frames, heard_1k);
}
