//! The kernel's PCM interface as data: the records a playback device is configured and
//! asked with, laid out as the kernel lays them out, the numbers of its requests, and the
//! records made for a device and read back from it. Pure: nothing here calls the kernel.
//!
//! The program speaks this interface itself and links no sound library. The authority is
//! the kernel's own header, xz-linux include/uapi/sound/asound.h, and for the status
//! record include/sound/pcm.h (`snd_pcm_status64`): the deck is a 32-bit machine and asks
//! for the record whose times are 64 bits, which the kernel tells from the older one by
//! the size in the request's number.
//!
//! Where the header says `unsigned long` a field here is `usize`, so a record is laid out
//! as the kernel's on the deck and where the pure tests also run; the sizes on both are
//! asserted below.
const std = @import("std");
const os = @import("os");
const config = @import("../config.zig");

/// A set of the values a parameter may take, a bit a value (`snd_mask`).
pub const Mask = extern struct {
    bits: [8]u32,

    const any: Mask = .{ .bits = @splat(std.math.maxInt(u32)) };

    fn only(value: u8) Mask {
        var mask: Mask = .{ .bits = @splat(0) };
        mask.bits[value / 32] = @as(u32, 1) << @intCast(value % 32);
        return mask;
    }
};

/// A range a parameter may lie in (`snd_interval`). `flags` is the header's four bits:
/// the low end open, the high end open, whole numbers only, empty.
pub const Interval = extern struct {
    min: u32,
    max: u32,
    flags: u32,

    const whole = 1 << 2;
    const any: Interval = .{ .min = 0, .max = std.math.maxInt(u32), .flags = 0 };

    fn exactly(value: u32) Interval {
        return .{ .min = value, .max = value, .flags = whole };
    }

    /// The one value the range is, or null when it is still a range.
    fn one(self: Interval) ?u32 {
        return if (self.min == self.max and self.flags & ~@as(u32, whole) == 0) self.min else null;
    }
};

/// The masks of `HwParams`, by their numbers in the header: how frames are handed over,
/// and a sample's format.
const mask_access = 0;
const mask_format = 1;
/// Frames interleaved, handed over by a write (SNDRV_PCM_ACCESS_RW_INTERLEAVED).
const access_rw_interleaved = 3;

/// A format's number in the header (SNDRV_PCM_FORMAT_S16_LE, _S24_LE, _S32_LE).
fn formatNumber(format: config.audio.Format) u8 {
    return switch (format) {
        .s16_le => 2,
        .s24_le => 6,
        .s32_le => 10,
    };
}

/// The intervals of `HwParams`, by their numbers in the header less the first interval's.
const first_interval = 8;
const interval_channels = 10 - first_interval;
const interval_rate = 11 - first_interval;
const interval_period_size = 13 - first_interval;
const interval_periods = 15 - first_interval;
const interval_buffer_size = 17 - first_interval;

/// What a device is to be, asked and answered in one record (`snd_pcm_hw_params`). The
/// kernel narrows every mask and interval to what the device can do and hands the record
/// back; a request it cannot meet is refused whole.
pub const HwParams = extern struct {
    flags: u32,
    masks: [3]Mask,
    reserved_masks: [5]Mask,
    intervals: [12]Interval,
    reserved_intervals: [9]Interval,
    /// Which parameters are asked about: all of them.
    asked: u32,
    changed: u32,
    info: u32,
    msbits: u32,
    rate_num: u32,
    rate_den: u32,
    fifo_size: usize,
    sync: [16]u8,
    reserved: [48]u8,
};

/// What a deck asks of its device.
pub const Want = struct {
    /// Frames a second.
    rate: u32,
    format: config.audio.Format,
    channels: u32,
    /// Frames between two of the device's interrupts: a block.
    period_frames: u32,
    /// Periods the device's buffer holds.
    periods: u32,
};

/// The record that asks a device for exactly `want`, frames interleaved and handed over by
/// a write. Every
/// other parameter is left as wide as it is, for the kernel to settle. The period is asked
/// as one number, not as a least: a device that gives another is refused, since a block
/// and a period are one thing to everything that follows.
pub fn hwParams(want: Want) HwParams {
    var p = std.mem.zeroes(HwParams);
    p.masks = @splat(.any);
    p.masks[mask_access] = .only(access_rw_interleaved);
    p.masks[mask_format] = .only(formatNumber(want.format));
    p.intervals = @splat(.any);
    p.intervals[interval_channels] = .exactly(want.channels);
    p.intervals[interval_rate] = .exactly(want.rate);
    p.intervals[interval_period_size] = .exactly(want.period_frames);
    p.intervals[interval_periods] = .exactly(want.periods);
    p.asked = std.math.maxInt(u32);
    return p;
}

/// What a device settled on.
pub const Settled = struct {
    period_frames: u32,
    buffer_frames: u32,
};

/// The period and the buffer in the record the kernel handed back, or null when either is
/// still a range: the device was not settled by the request.
pub fn settled(p: *const HwParams) ?Settled {
    return .{
        .period_frames = p.intervals[interval_period_size].one() orelse return null,
        .buffer_frames = p.intervals[interval_buffer_size].one() orelse return null,
    };
}

/// How a stream is run (`snd_pcm_sw_params`).
pub const SwParams = extern struct {
    tstamp_mode: i32,
    period_step: u32,
    sleep_min: u32,
    /// The room, in frames, at which a wait for the device ends.
    avail_min: usize,
    xfer_align: usize,
    /// The frames written at which a prepared stream starts.
    start_threshold: usize,
    /// The room at which a running stream is stopped as underrun.
    stop_threshold: usize,
    silence_threshold: usize,
    silence_size: usize,
    boundary: usize,
    /// The version of this interface the caller speaks.
    proto: u32,
    tstamp_type: u32,
    reserved: [56]u8,
};

/// The header's SNDRV_PROTOCOL_VERSION(2, 0, 12): from it on, the record's `tstamp_type`
/// is taken, so the stamps' clock is set by this record and by no call of its own.
const proto_stamp_type = (2 << 16) | (0 << 8) | 12;
/// SNDRV_PCM_TSTAMP_ENABLE: a stamp is kept for every period's end.
const stamp_enable = 1;
/// SNDRV_PCM_TSTAMP_TYPE_MONOTONIC: stamps are CLOCK_MONOTONIC.
const stamp_monotonic = 1;

/// How a deck's stream is run on a device that settled on `at`: a wait ends when there is
/// room for a block; the stream starts when its buffer has been written full, so it begins
/// with every period it has between the device and an underrun; it is stopped as underrun
/// when the buffer has run empty; nothing is filled with silence for the deck; and every
/// period's end is stamped on the monotonic clock.
pub fn swParams(at: Settled) SwParams {
    var s = std.mem.zeroes(SwParams);
    s.tstamp_mode = stamp_enable;
    s.period_step = 1;
    s.avail_min = at.period_frames;
    s.start_threshold = at.buffer_frames;
    s.stop_threshold = at.buffer_frames;
    s.proto = proto_stamp_type;
    s.tstamp_type = stamp_monotonic;
    return s;
}

/// What a stream is doing (`snd_pcm_state_t`). A number the header does not have yet is
/// one the deck does not know.
pub const State = enum(i32) {
    open = 0,
    setup = 1,
    prepared = 2,
    running = 3,
    /// Underrun: the buffer ran empty.
    xrun = 4,
    draining = 5,
    paused = 6,
    /// The card's driver stopped it: on the deck's card, a link whose clock is away.
    suspended = 7,
    disconnected = 8,
    _,
};

/// Where a stream is (`snd_pcm_status64`: the record with 64-bit times).
pub const Status = extern struct {
    state: State,
    reserved_state: [4]u8,
    trigger_sec: i64,
    trigger_nsec: i64,
    /// The time the last period ended, on the clock `SwParams` named; on a stream that is
    /// not running, the time of the question.
    stamp_sec: i64,
    stamp_nsec: i64,
    /// Frames written, counted round the stream's boundary.
    written: usize,
    /// Frames the device has taken, counted the same: it moves once a period.
    taken: usize,
    delay: isize,
    /// Room in the buffer, in frames.
    room: usize,
    room_max: usize,
    overrange: usize,
    suspended_state: State,
    audio_stamp_data: u32,
    audio_stamp_sec: i64,
    audio_stamp_nsec: i64,
    driver_stamp_sec: i64,
    driver_stamp_nsec: i64,
    audio_stamp_accuracy: u32,
    reserved: [20]u8,
};

/// A period's end: the frames the device had taken, and when.
pub const Edge = struct {
    /// Counted round the stream's boundary, as the kernel counts.
    taken: usize,
    /// CLOCK_MONOTONIC, nanoseconds.
    ns: u64,
};

/// The last period's end a status holds, or null when the stream has none yet: it is not
/// running, where the stamp is the time of the question and of no period; or it has just
/// started and no period of it has ended.
pub fn edge(status: *const Status) ?Edge {
    if (status.state != .running or status.taken == 0) return null;
    return .{
        .taken = status.taken,
        .ns = @as(u64, @intCast(status.stamp_sec)) * std.time.ns_per_s + @as(u64, @intCast(status.stamp_nsec)),
    };
}

/// The requests' numbers. A request that hands a record over carries the record's size, so
/// the deck's and the tests' machine have each their own for the same request.
pub const request = struct {
    pub const hw_params = os.ioctl.number(.read_write, 'A', 0x11, @sizeOf(HwParams));
    pub const sw_params = os.ioctl.number(.read_write, 'A', 0x13, @sizeOf(SwParams));
    pub const status = os.ioctl.number(.read, 'A', 0x20, @sizeOf(Status));
    /// A stream made ready to be written from its start: after the parameters, after an
    /// underrun, after the driver suspended it.
    pub const prepare = os.ioctl.number(.none, 'A', 0x40, 0);
};

/// True on a machine whose `unsigned long` is 32 bits: the deck.
const narrow = @sizeOf(usize) == 4;

// The records are the kernel's sizes and the requests its numbers, on the deck and where
// the pure tests also run: checked as each is built, so a build for the deck that lays a
// record out otherwise does not compile.
comptime {
    const assert = std.debug.assert;
    assert(@sizeOf(Mask) == 32);
    assert(@sizeOf(Interval) == 12);
    // the header's fields in order: one word, eight masks, twenty-one intervals, six
    // words, a long, sixteen and forty-eight bytes
    assert(@offsetOf(HwParams, "masks") == 4);
    assert(@offsetOf(HwParams, "intervals") == 4 + 8 * 32);
    assert(@offsetOf(HwParams, "asked") == 4 + 8 * 32 + 21 * 12);
    assert(@sizeOf(HwParams) == if (narrow) 604 else 608);
    assert(@sizeOf(SwParams) == if (narrow) 104 else 136);
    // the status with 64-bit times: its first time is on an 8-byte line on both machines
    assert(@offsetOf(Status, "trigger_sec") == 8);
    assert(@offsetOf(Status, "stamp_sec") == 24);
    assert(@offsetOf(Status, "written") == 40);
    assert(@sizeOf(Status) == if (narrow) 128 else 152);
    // _IOWR('A', 0x11, hw_params), _IOWR('A', 0x13, sw_params), _IOR('A', 0x20, status),
    // _IO('A', 0x40)
    assert(request.hw_params == if (narrow) 0xc25c4111 else 0xc2604111);
    assert(request.sw_params == if (narrow) 0xc0684113 else 0xc0884113);
    assert(request.status == if (narrow) 0x80804120 else 0x80984120);
    assert(request.prepare == 0x00004140);
}

const testing = std.testing;

test "a device is asked for one access, one format, and exactly the rate, the channels, the period and the periods; all else is left open" {
    const p = hwParams(.{ .rate = 44_100, .format = .s24_le, .channels = 2, .period_frames = 128, .periods = 4 });
    // access 3 and format 6, each the one bit of its mask
    try testing.expectEqual([8]u32{ 1 << 3, 0, 0, 0, 0, 0, 0, 0 }, p.masks[0].bits);
    try testing.expectEqual([8]u32{ 1 << 6, 0, 0, 0, 0, 0, 0, 0 }, p.masks[1].bits);
    // the subformat is not chosen
    try testing.expectEqual(Mask.any, p.masks[2]);
    // channels 10, rate 11, period size 13 and periods 15 are the third, fourth, sixth and
    // eighth intervals: each one whole number
    try testing.expectEqual(Interval{ .min = 2, .max = 2, .flags = 4 }, p.intervals[2]);
    try testing.expectEqual(Interval{ .min = 44_100, .max = 44_100, .flags = 4 }, p.intervals[3]);
    try testing.expectEqual(Interval{ .min = 128, .max = 128, .flags = 4 }, p.intervals[5]);
    try testing.expectEqual(Interval{ .min = 4, .max = 4, .flags = 4 }, p.intervals[7]);
    // the buffer's size is the kernel's to work out, and the sample's bits follow the format
    try testing.expectEqual(Interval.any, p.intervals[9]);
    try testing.expectEqual(Interval.any, p.intervals[0]);
    // every parameter is asked about, and what the header reserves is zeros
    try testing.expectEqual(@as(u32, 0xffff_ffff), p.asked);
    try testing.expectEqual(@as(u32, 0), p.flags);
    for (p.reserved_masks) |mask| try testing.expectEqual([8]u32{ 0, 0, 0, 0, 0, 0, 0, 0 }, mask.bits);
    for (p.reserved) |byte| try testing.expectEqual(@as(u8, 0), byte);
}

test "each format a deck can write is asked by its number in the header" {
    try testing.expectEqual(@as(u8, 2), formatNumber(.s16_le));
    try testing.expectEqual(@as(u8, 6), formatNumber(.s24_le));
    try testing.expectEqual(@as(u8, 10), formatNumber(.s32_le));
    // and asked so
    const p = hwParams(.{ .rate = 44_100, .format = .s16_le, .channels = 4, .period_frames = 128, .periods = 2 });
    try testing.expectEqual([8]u32{ 1 << 2, 0, 0, 0, 0, 0, 0, 0 }, p.masks[1].bits);
    try testing.expectEqual(Interval{ .min = 4, .max = 4, .flags = 4 }, p.intervals[2]);
}

test "what a device settled on is read from the record handed back; a period or a buffer still a range is not settled" {
    // the record as the kernel hands it back for a period of 128 and four of them: the
    // buffer's size narrowed to 512
    var p = hwParams(.{ .rate = 44_100, .format = .s24_le, .channels = 2, .period_frames = 128, .periods = 4 });
    p.intervals[interval_buffer_size] = .{ .min = 512, .max = 512, .flags = 4 };
    try testing.expectEqual(Settled{ .period_frames = 128, .buffer_frames = 512 }, settled(&p).?);
    // the buffer left as a range
    p.intervals[interval_buffer_size] = .{ .min = 256, .max = 512, .flags = 0 };
    try testing.expectEqual(@as(?Settled, null), settled(&p));
    // one number, with an end open: no number at all
    p.intervals[interval_buffer_size] = .{ .min = 512, .max = 512, .flags = 4 | 1 };
    try testing.expectEqual(@as(?Settled, null), settled(&p));
    // the period as a range
    p.intervals[interval_buffer_size] = .{ .min = 512, .max = 512, .flags = 4 };
    p.intervals[interval_period_size] = .{ .min = 128, .max = 256, .flags = 4 };
    try testing.expectEqual(@as(?Settled, null), settled(&p));
}

test "a stream wakes its deck at a block's room, starts full, stops empty, and stamps each period on the monotonic clock" {
    const s = swParams(.{ .period_frames = 128, .buffer_frames = 512 });
    try testing.expectEqual(@as(usize, 128), s.avail_min);
    try testing.expectEqual(@as(usize, 512), s.start_threshold);
    try testing.expectEqual(@as(usize, 512), s.stop_threshold);
    try testing.expectEqual(@as(i32, 1), s.tstamp_mode);
    try testing.expectEqual(@as(u32, 1), s.tstamp_type);
    // the version from which the kernel takes the stamps' clock from this record
    try testing.expectEqual(@as(u32, 0x0002_000c), s.proto);
    try testing.expectEqual(@as(u32, 1), s.period_step);
    // no silence is filled in for the deck
    try testing.expectEqual(@as(usize, 0), s.silence_threshold);
    try testing.expectEqual(@as(usize, 0), s.silence_size);
}

test "a period's end is read from a running stream that has taken frames, and from no other" {
    // a running stream, 256 frames taken, the period ended at 12.000345678 s
    var status = std.mem.zeroes(Status);
    status.state = .running;
    status.taken = 256;
    status.stamp_sec = 12;
    status.stamp_nsec = 345_678;
    try testing.expectEqual(Edge{ .taken = 256, .ns = 12_000_345_678 }, edge(&status).?);
    // just started: no period has ended, and the stamp may be the stream before's
    status.taken = 0;
    try testing.expectEqual(@as(?Edge, null), edge(&status));
    // prepared, underrun, suspended: the stamp is the time of the question
    status.taken = 256;
    for ([_]State{ .prepared, .xrun, .suspended, .setup }) |state| {
        status.state = state;
        try testing.expectEqual(@as(?Edge, null), edge(&status));
    }
}
