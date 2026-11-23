//! The containers the loader takes: each a file's header read through a window, and its
//! frames out of its bytes. This file is the map: one line a file. WAV is the first; the
//! others arrive with what loads them (docs/components/deck/notes/files-plan.md).
//!
//!   wav   a RIFF/WAVE file: integer PCM, stereo, 16 or 24 bits
pub const wav = @import("wav.zig");

test {
    _ = wav;
}
