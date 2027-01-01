//! The audio arena, which is the deck's cache of audio: one pool of pages for every lane of
//! both decks, filled by the disk thread and read by each deck without waiting. This file
//! is the map: one line a file, and the arena at the deck's own sizes. The disk thread
//! fills it (`threads/Disk.zig`, `disk/Loader.zig`); its spec is
//! docs/components/deck/spec/arena.md.
//!
//!   arena   the pool: its tables, a page's life, the disk thread's calls, a deck's read of a page
//!   sample  the format of a page: 24-bit frames in, `f32` out
//!   read    what a deck reads: a run of a lane's frames across pages, and what was not resident
//!   life    a track's whole life in the arena, as one test
const std = @import("std");
const board = @import("board");
const config = @import("config");

pub const arena = @import("arena.zig");
pub const sample = @import("sample.zig");
pub const read = @import("read.zig");

pub const Arena = arena.Arena;
pub const Shape = arena.Shape;
pub const Class = arena.Class;
pub const Page = arena.Page;
pub const Ticket = arena.Ticket;
pub const Loaded = arena.Loaded;

/// The deck's arena: the one the program places, at the sizes of `config`. A lane a deck.
pub const Deck = Arena(.{
    .pages = config.arena.bytes / (config.arena.page_frames * sample.frame_bytes),
    .page_bytes = config.arena.page_frames * sample.frame_bytes,
    .lanes = board.decks,
    .max_track_pages = std.math.divCeil(u32, config.arena.max_track_frames, config.arena.page_frames) catch unreachable,
    .filling = config.arena.filling,
});

test {
    _ = arena;
    _ = sample;
    _ = read;
    _ = @import("life.zig");
}

comptime {
    // the pages fill the memory they are given and are no more than it
    std.debug.assert(Deck.memory_bytes <= config.arena.bytes and config.arena.bytes - Deck.memory_bytes < Deck.page_bytes);
    // the tables stay under half a megabyte, beside the audio
    std.debug.assert(@sizeOf(Deck) <= 512 * 1024);
    // each of a block's two spans, at the greatest step, lies in two pages at most
    const sinc = @import("zlktr_core").sinc;
    const resample = sinc.Resampler(sinc.shape.shared);
    std.debug.assert(read.pagesOf(Deck, resample.spanFrames(config.audio.block_frames)) == 2);
}
