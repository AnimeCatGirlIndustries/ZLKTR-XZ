//! Drives and what is loaded from them: a drive's life in a socket, the browser over the
//! drives and the peer, a lane's load. This file is the map: one line
//! a file.
//!
//!   drive   what a block device in a socket holds, by its first sector
//!   volume  a drive's life in one socket: found, checked, mounted, pulled, ejected
//!   Mounter the helper thread: a drive mounted and unmounted, a drive's directory listed, off the disk thread
//!   lane    what the disk thread says of a lane: the track it holds and the load asked; and which lane is a deck's
//!   request what the disk thread is asked, and the ring it is asked on
//!   io      who asks an op of the thread's files, which volume is which, and where a file is read from
//!   browser the file navigator: the sources, then a source's folders, a page at a time
//!   Loader  a lane's load: the file chosen, read through its load region, its pages made in the arena, its overview and rows, what it says
//!   Reads   a load's reads in flight: what has arrived of its file, and what is asked next
//!   order   which of the loads under way goes first
//!   decode  a file's frames for a page, from the bytes of it that have arrived: unpacked, or decoded in order
//!   preferences a DJ's settings kept on a drive's deck.conf: written 5 s after the last change a hand made, at once at an eject
pub const drive = @import("drive.zig");
pub const volume = @import("volume.zig");
pub const Mounter = @import("Mounter.zig");
pub const lane = @import("lane.zig");
pub const request = @import("request.zig");
pub const io = @import("io.zig");
pub const Loader = @import("Loader.zig");
/// The arena's conversion: a file's frames at its rate, a page at a time (zlktr-core's).
pub const Convert = @import("zlktr_core").audio.convert.Convert(@import("config").arena.rate, @import("../arena/root.zig").read.pageFrames(@import("../arena/root.zig").Deck));
/// The loader's decoding: a file's frames for a page from the bytes of it that have arrived
/// (zlktr-core's), at the most of a file's frames a page needs and with the MP3 decoder
/// this program links.
pub const Decoding = @import("zlktr_core").audio.decoding.Decoding(@import("config").load.source_frames, @import("zlktr_mp3").Decoder);
pub const preferences = @import("preferences.zig");
pub const browser = @import("browser.zig");

pub const Request = request.Request;

test {
    _ = drive;
    _ = volume;
    _ = Mounter;
    _ = lane;
    _ = request;
    _ = io;
    _ = Loader;
    _ = @import("Reads.zig");
    _ = @import("order.zig");
    _ = preferences;
    _ = browser;
}

test "a page of the deepest file at the highest rate that loads needs no more of its frames than the decoding holds for one" {
    const config = @import("config");
    for (config.arena.file_rates) |r| {
        const needs = Convert.needs(1, r, @import("std").math.maxInt(u32));
        try @import("std").testing.expect(needs.count <= config.load.source_frames);
    }
}
