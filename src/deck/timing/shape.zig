//! The sizes timing is made for: how many of each thing, and how long each window is. One
//! description, declared once; every machine here is generic over it. The deck's own values
//! are the deck's configuration, given where the timing thread is made; a test gives its own.
pub const Shape = struct {
    /// Audio streams: one a deck.
    streams: usize,
    /// Period edges of each stream the clocks' relation is fitted over.
    clock_window: usize,
    /// Edges of a stream before its place on the host clock is taken as known.
    clock_lock_edges: usize,
    /// An edge further than this from the fitted line is left out, in nanoseconds.
    clock_reject_ns: u64,
};
