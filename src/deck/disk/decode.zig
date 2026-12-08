//! A file's frames for a page, from the bytes of it that have arrived: unpacked where its
//! samples lie as they are (WAV, AIFF), decoded in order where they do not (FLAC, MP3). The
//! loader's one path from a file's bytes to the frames `convert.make` makes a page of, and
//! the path the decoders are checked on against the reference encoders' files
//! (tests/encoded/). It reads no file: it is handed a window of the file's bytes, and says
//! when it wants more of them.
const std = @import("std");
const os = @import("os");
const core = @import("zlktr_core");
const config = @import("../config.zig");
const mp3 = @import("zlktr_mp3");
const sample = @import("../arena/sample.zig");
const convert = @import("convert.zig");

/// The most of a file's frames one page needs (`config.load.source_frames`).
pub const source_most = config.load.source_frames;

/// A compressed file's decoded frames held at once: what a page needs and one frame more,
/// so the frames a page needs are there with what the last frame decoded held past them.
const decoded_most = source_most + core.constants.audio.flac_max_block;

/// What has arrived of a file: its bytes from `base`, and whether more will come.
pub const Window = struct {
    bytes: []const u8,
    /// The file's offset `bytes` starts at: what is before it has been let go.
    base: u64 = 0,
    file_bytes: u64,
    /// No more of the file will arrive: all of it has, or its drive left, or its reads
    /// failed to the end of their tries.
    read_end: bool,

    /// The file's next byte to arrive.
    pub fn arrived(self: Window) u64 {
        return self.base + self.bytes.len;
    }

    /// The file's bytes from `offset`, as the header's parser and the picture's finder read
    /// them: a read past what has arrived fails, to be tried again when more has, until no
    /// more will; a read before the window fails.
    pub fn readAt(self: Window, offset: u64, buffer: []u8) error{ReadFailed}!usize {
        if (offset >= self.file_bytes) return 0;
        const want: usize = @intCast(@min(buffer.len, self.file_bytes - offset));
        if (offset < self.base) return error.ReadFailed;
        const at: usize = @intCast(offset - self.base);
        if (at + want > self.bytes.len) {
            if (!self.read_end) return error.ReadFailed;
            if (at >= self.bytes.len) return 0;
            const have = self.bytes.len - at;
            @memcpy(buffer[0..have], self.bytes[at..][0..have]);
            return have;
        }
        @memcpy(buffer[0..want], self.bytes[at..][0..want]);
        return want;
    }
};

/// Whether a page's source frames could be had: had; not until more of the file arrives;
/// not within this turn's budget, to go on with at the next; or never, the file's bytes
/// ending before them or a frame not decoding (said in `failed`).
pub const Supply = union(enum) { ready: []const [2]i32, wait, later, lost };

/// Where a compressed file's frames can be had again without the frames before: a frame's
/// first byte, and the first frame of the track it gives. Each fits 32 bits: a file read so
/// far, and an hour at the highest rate, are under 2^32.
pub const Point = struct { byte: u32, frame: u32 };

/// Frames of the track an MP3's decoding is begun before the frame a page needs: eight of
/// the largest frames. A frame's data begins at most 511 bytes back (minimp3's bit
/// reservoir), six of the smallest frames (96 bytes, 32 kbit/s at 48 kHz); two more and the
/// overlap and the synthesis's history are the frames' own again, so what the decoder gives
/// from there is what it gives from the start.
const mp3_preroll = 8 * core.audio.mp3.max_frame_samples;

/// The frames last decoded, kept to note a resume point from: enough to reach back past the
/// preroll and a page's frames at the smallest frames, MPEG-2's of 576.
const recent_most = 64;

/// Why a compressed file's decoding stopped short of its end, and at which byte.
pub const Failed = struct {
    at: u64,
    why: enum { bad_frame, bad_checksum, mismatch, out_of_place, too_many },
};

/// One file's decoding: where its next frame begins, the frames decoded and still held, and
/// the memory they are held in. The loader's, used by one load at a time.
pub const Decoding = struct {
    /// A compressed file's byte its next frame begins at, and the frames decoded and still
    /// held, `decoded_count` of them from the file's frame `decoded_from`.
    cursor: u64 = 0,
    decoded_from: u64 = 0,
    decoded_count: usize = 0,
    /// Every frame of it has been decoded.
    decoded_end: bool = false,
    /// An MP3's decoded samples still to pass over at its start: the encoder's delay and
    /// the decoder's.
    skip: u32 = 0,
    /// Samples decoded beyond full scale and held to it.
    clipped: u32 = 0,
    /// The longest one frame took to decode, the least that cannot be divided.
    frame_most_ns: u64 = 0,
    /// Why decoding stopped short, when it did.
    failed: ?Failed = null,
    /// Where the last frames decoded began, oldest first from `recent_from`, as a ring.
    recent: [recent_most]Point = undefined,
    recent_from: u8 = 0,
    recent_count: u8 = 0,
    /// The resume point of the page whose first frame needed is `noted_for`: noted when its
    /// frames are first asked for. Null for one had from the file's start.
    noted: ?Point = null,
    noted_for: ?u64 = null,
    /// A page's frames unpacked from the window; a compressed file's decoded frames at
    /// 24-bit scale, and the block one frame is decoded into. A page's frames stay where
    /// they are until the next page's are asked for.
    staging: [source_most][2]i32 = undefined,
    decoded: [decoded_most][2]i32 = undefined,
    block: core.audio.flac.Samples = undefined,
    mp3: mp3.Decoder = .{},

    /// A file whose header is `header` is to be decoded from its start.
    pub fn begin(self: *Decoding, header: core.audio.Header) void {
        self.cursor = switch (header) {
            .flac, .mp3 => header.audioOffset(),
            .pcm => 0,
        };
        self.skip = switch (header) {
            .mp3 => |m| m.skip,
            .flac, .pcm => 0,
        };
        if (header == .mp3) self.mp3.init();
        self.decoded_from = 0;
        self.decoded_count = 0;
        self.decoded_end = false;
        self.clipped = 0;
        self.frame_most_ns = 0;
        self.failed = null;
        self.recent_count = 0;
        self.noted_for = null;
    }

    /// The file whose header is `header` is to be decoded again from a page's resume point,
    /// `noted` when the page was first made: from the point's frame, or from the start when
    /// there is none. The window is then to be read from `keepFrom`.
    pub fn resumeAt(self: *Decoding, header: core.audio.Header, point: ?Point) void {
        self.begin(header);
        const at = point orelse return;
        switch (header) {
            .pcm => {},
            .flac, .mp3 => {
                self.cursor = at.byte;
                self.decoded_from = at.frame;
                // a point is noted only where the start's delay has been passed over
                self.skip = 0;
            },
        }
    }

    /// The first byte of the file any page from `needs` on wants: the first frame's samples,
    /// or a compressed file's next frame to decode. What is before it may be let go.
    pub fn keepFrom(self: *const Decoding, header: core.audio.Header, needs: convert.Frames) u64 {
        return switch (header) {
            .pcm => |info| info.bytesOf(needs.first, 0).offset,
            .flac, .mp3 => self.cursor,
        };
    }

    /// A page's source frames, `needs`: unpacked from the window into `staging` for samples
    /// that lie as they are, decoded in order into `decoded` for a compressed file, a frame
    /// at a time until `until` on the monotonic clock.
    pub fn frames(self: *Decoding, header: core.audio.Header, window: Window, needs: convert.Frames, until: u64) Supply {
        switch (header) {
            .pcm => |info| {
                const bytes = info.bytesOf(needs.first, needs.count);
                const end = bytes.offset + bytes.len;
                if (end > window.arrived()) {
                    if (!window.read_end) return .wait;
                    // nothing more arrives, and the file had more than this: the drive left,
                    // or its reads failed to the end
                    if (window.arrived() < window.file_bytes) return .lost;
                }
                // what the file ends short of its header's word is silence: of a page past
                // its end, every frame, and nothing of the window is read for it
                const have: usize = @intCast(@min(end, window.arrived()) -| bytes.offset);
                const held: []const u8 = if (have == 0) &.{} else window.bytes[@intCast(bytes.offset - window.base)..][0..@intCast(@min(have, bytes.len))];
                const out = self.staging[0..needs.count];
                core.audio.pcm.unpack(info, held, out);
                return .{ .ready = out };
            },
            .flac, .mp3 => {
                if (self.noted_for != needs.first) {
                    self.noted = self.pointFor(header, needs.first);
                    self.noted_for = needs.first;
                }
                return self.decode(header, window, needs, until);
            },
        }
    }

    /// The latest frame decoded from which the track's frame `first` can be had again: one
    /// that begins at or before it, an MP3's the preroll before it. Null for the file's start:
    /// `first` is within the preroll, or no frame kept reaches back far enough.
    fn pointFor(self: *const Decoding, header: core.audio.Header, first: u64) ?Point {
        const preroll: u64 = if (header == .mp3) mp3_preroll else 0;
        if (first < preroll) return null;
        const target = first - preroll;
        var i = self.recent_count;
        while (i > 0) {
            i -= 1;
            const point = self.recent[(@as(usize, self.recent_from) + i) % recent_most];
            if (point.frame <= target) return point;
        }
        return null;
    }

    /// A frame decoded begins at the cursor and gives the track's frame `frame` first: kept,
    /// the oldest given up, when both fit a point.
    fn keep(self: *Decoding, frame: u64) void {
        if (self.cursor > std.math.maxInt(u32) or frame > std.math.maxInt(u32)) return;
        const point: Point = .{ .byte = @intCast(self.cursor), .frame = @intCast(frame) };
        if (self.recent_count < recent_most) {
            self.recent[(@as(usize, self.recent_from) + self.recent_count) % recent_most] = point;
            self.recent_count += 1;
        } else {
            self.recent[self.recent_from] = point;
            self.recent_from = @intCast((@as(usize, self.recent_from) + 1) % recent_most);
        }
    }

    /// The frames held before `first` let go: no page's from here.
    fn dropBefore(self: *Decoding, first: u64) void {
        if (first <= self.decoded_from) return;
        const drop: usize = @intCast(@min(first - self.decoded_from, self.decoded_count));
        std.mem.copyForwards([2]i32, self.decoded[0 .. self.decoded_count - drop], self.decoded[drop..self.decoded_count]);
        self.decoded_from += drop;
        self.decoded_count -= drop;
    }

    /// A compressed file's frames for a page: what is held of frames before them let go,
    /// its frames decoded from the window in order until they reach the page's last, and
    /// the page's frames where they are held. A frame not wholly arrived waits for more.
    fn decode(self: *Decoding, header: core.audio.Header, window: Window, needs: convert.Frames, until: u64) Supply {
        if (needs.count == 0) return .{ .ready = &.{} };
        self.dropBefore(needs.first);
        const end = @as(u64, needs.first) + needs.count;
        while (self.decoded_from + self.decoded_count < end and !self.decoded_end) {
            const began = os.sys.monotonicNs();
            const one = self.decodeOne(header, window);
            const now = os.sys.monotonicNs();
            self.frame_most_ns = @max(self.frame_most_ns, now - began);
            // what a frame gave before this page's first is let go as it comes: the frames a
            // resume point is before the page are never all held at once
            self.dropBefore(needs.first);
            switch (one) {
                .more => if (now >= until and self.decoded_from + self.decoded_count < end) return .later,
                .wait => return .wait,
                .lost => return .lost,
                // the file ends before its header's length: what it does not hold is silence
                .end => self.decoded_end = true,
            }
        }
        // past the frames the file holds, once no more will come: silence, held as the rest
        if (self.decoded_from + self.decoded_count < end) {
            std.debug.assert(self.decoded_end);
            if (self.decoded_count == 0) self.decoded_from = needs.first;
            const short_by: usize = @intCast(end - (self.decoded_from + self.decoded_count));
            @memset(self.decoded[self.decoded_count..][0..short_by], .{ 0, 0 });
            self.decoded_count += short_by;
        }
        return .{ .ready = self.decoded[@intCast(needs.first - self.decoded_from)..][0..needs.count] };
    }

    /// What decoding one frame came to: its samples held, or more of the file wanted, or no
    /// more to be had (its drive left, or a frame that does not decode), or the file's end.
    const One = enum { more, wait, lost, end };

    /// The next frame of a compressed file decoded from the window, its samples added to
    /// those held, at 24-bit scale.
    fn decodeOne(self: *Decoding, header: core.audio.Header, window: Window) One {
        // the audio's start not arrived yet: the bytes before it are read through
        if (self.cursor > window.arrived()) return short(window);
        std.debug.assert(window.base <= self.cursor);
        const bytes = window.bytes[@intCast(self.cursor - window.base)..];
        switch (header) {
            .pcm => unreachable,
            .flac => |info| {
                const frame = core.audio.flac.decode(&info, bytes, &self.block) catch |e| switch (e) {
                    error.Truncated => return short(window),
                    error.BadFrame => return self.fail(.bad_frame),
                    error.BadChecksum => return self.fail(.bad_checksum),
                    error.Mismatch => return self.fail(.mismatch),
                };
                if (self.decoded_count == 0) self.decoded_from = frame.first;
                // frames come in order, each where the last ended
                if (frame.first != self.decoded_from + self.decoded_count) return self.fail(.out_of_place);
                if (self.decoded_count + frame.samples > self.decoded.len) return self.fail(.too_many);
                self.keep(frame.first);
                self.cursor += frame.bytes;
                const scale: i32 = if (info.depth == .s16) 256 else 1;
                for (self.decoded[self.decoded_count..][0..frame.samples], self.block[0][0..frame.samples], self.block[1][0..frame.samples]) |*f, on_left, on_right| {
                    f.* = .{ on_left * scale, on_right * scale };
                }
                self.decoded_count += frame.samples;
                if (frame.first + frame.samples >= info.frames) self.decoded_end = true;
                return .more;
            },
            .mp3 => |info| {
                const frame = self.mp3.frame(bytes, window.read_end) orelse return short(window);
                // bytes passed over that held no frame
                if (frame.samples == 0) {
                    self.cursor += frame.bytes;
                    return .more;
                }
                // a frame wholly of the track begins here: a point to resume from. Bytes
                // passed over before the frame (minimp3 finds it past them) are its own
                if (self.skip == 0) self.keep(self.decoded_from + self.decoded_count);
                self.cursor += frame.bytes;
                // the encoder's delay and the decoder's, at the start, are no part of the track
                const skipped = @min(self.skip, frame.samples);
                self.skip -= skipped;
                const n = frame.samples - skipped;
                if (self.decoded_count + n > self.decoded.len) return self.fail(.too_many);
                for (self.decoded[self.decoded_count..][0..n], skipped..) |*f, i| {
                    // one channel is both
                    const first_channel = self.mp3.pcm[i * frame.channels];
                    const last_channel = self.mp3.pcm[i * frame.channels + frame.channels - 1];
                    f.* = .{ self.toSample(first_channel), self.toSample(last_channel) };
                }
                self.decoded_count += n;
                if (self.decoded_from + self.decoded_count >= info.frames) self.decoded_end = true;
                return .more;
            },
        }
    }

    fn fail(self: *Decoding, why: @FieldType(Failed, "why")) One {
        self.failed = .{ .at = self.cursor, .why = why };
        return .lost;
    }

    /// A decoded sample, between -1 and 1, at 24-bit scale: one beyond full scale, or not a
    /// number, is held and counted.
    fn toSample(self: *Decoding, x: f32) i32 {
        const w, const held = sample.wordOf(x * sample.full_scale);
        self.clipped +|= @intFromBool(held);
        return w;
    }
};

/// The window ends inside a frame: more of the file is wanted, or there is no more of it,
/// or the file ends there.
fn short(window: Window) Decoding.One {
    if (!window.read_end) return .wait;
    if (window.arrived() < window.file_bytes) return .lost;
    return .end;
}

const testing = std.testing;

test "a page of the deepest file at the highest rate that loads needs no more of its frames than the staging holds" {
    const Arena = @import("../arena/root.zig").Deck;
    for (config.arena.file_rates) |r| {
        const needs = convert.needs(Arena, 1, r, std.math.maxInt(u32));
        try testing.expect(needs.count <= source_most);
    }
}
