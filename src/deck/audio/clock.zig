//! Where a deck's device's clock is, once a block. Plain state, published by the deck's
//! thread in its report; the screen reads it to place the playhead where it is heard.
const std = @import("std");
const config = @import("config");

pub const Clock = struct {
    /// How many times the deck's device has been prepared: its stream. Every frame count
    /// here is of this stream, counted from its prepare.
    stream: u32 = 0,
    /// The device's pointer and the kernel's stamp for it (`CLOCK_MONOTONIC`, nanoseconds),
    /// from the one status call the deck makes after its write. Both 0 when the stream has
    /// no edge yet: it has just been prepared and no period of it has ended (the kernel's
    /// stamp may then still be the stream before's).
    edge_frames: u64 = 0,
    edge_ns: u64 = 0,

    /// Whether `written` frames of `stream` have all been played at `now_ns`: a block written
    /// then begins behind the device. The kernel takes it for a period more, and says nothing
    /// (`pcm.swParams`). False for a stream with no edge.
    pub fn ranDry(self: Clock, stream: u32, written: u64, now_ns: u64) bool {
        if (self.stream != stream or self.edge_ns == 0) return false;
        const left = (written -| self.edge_frames) * std.time.ns_per_s / config.arena.rate;
        return now_ns >= self.edge_ns + left;
    }
};

test "a stream has run dry once the time of every frame written has passed since its last edge; one with no edge, or another stream's, has not" {
    const clock: Clock = .{ .stream = 2, .edge_frames = 44_100, .edge_ns = 5 * std.time.ns_per_s };
    const ends = 5 * std.time.ns_per_s + std.time.ns_per_s / 100;
    try std.testing.expect(!clock.ranDry(2, 44_541, ends - 1));
    try std.testing.expect(clock.ranDry(2, 44_541, ends));
    try std.testing.expect(!clock.ranDry(3, 44_541, ends));
    try std.testing.expect(!(Clock{ .stream = 2 }).ranDry(2, 0, ends));
}
