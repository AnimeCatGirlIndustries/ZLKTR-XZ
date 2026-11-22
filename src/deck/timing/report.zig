//! What a deck tells the timing thread, once a block: where its device's clock is. Plain
//! state, published by the deck's thread; the timing thread reads the last one.
//!
//! xzii's report holds more, which its deck thread never fills in, and which is not here
//! (NOT-MOVED.md): the deck's grid (it comes from zlktr-core's grid and the disk, which
//! reads it); the deck's own tempo, the track's beat at a frame, its transport and the
//! clock it follows (the engine's, and the transport is the one union zlktr-core's review
//! asks for, R4); and its asks for master. Each comes with what fills it in.
pub const Report = struct {
    /// How many times the deck's device has been prepared: its stream. Every frame count
    /// here is of this stream, counted from its prepare.
    stream: u32 = 0,
    /// The device's pointer and the kernel's stamp for it (`CLOCK_MONOTONIC`, nanoseconds),
    /// from the one status call the deck makes after its write. Both 0 when the stream has
    /// no edge yet: it has just been prepared and no period of it has ended (the kernel's
    /// stamp may then still be the stream before's).
    edge_frames: u64 = 0,
    edge_ns: u64 = 0,
};
