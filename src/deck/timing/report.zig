//! Where a deck's device's clock is, once a block. Plain state, published by the deck's
//! thread in its report; the screen reads it to place the playhead where it is heard.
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
