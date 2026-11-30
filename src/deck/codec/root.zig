//! The decoders the loader takes: a file's frames out of its bytes. A file's header (where
//! its audio lies, what it is, its embedded picture) is zlktr-core's (`core.audio`), read
//! through the load window; these take its facts and the window's bytes. This file is the
//! map, one line a file.
//!
//!   pcm   a WAV's or an AIFF's frames out of its bytes
//!   flac  a FLAC frame decoded
//!   mp3   an MP3's frames decoded by the vendored minimp3
pub const pcm = @import("pcm.zig");
pub const flac = @import("flac.zig");
pub const mp3 = @import("mp3.zig");

test {
    _ = pcm;
    _ = flac;
    _ = mp3;
}
