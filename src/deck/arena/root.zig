//! The audio arena, which is the deck's cache of audio: one pool of pages for every lane of
//! both decks, filled by the disk thread and read by each deck without waiting. This file
//! is the map: one line a file, and the arena at the deck's own sizes. The disk thread that
//! fills the arena is not here yet (docs/components/deck/notes/cache-plan.md).
//!
//!   arena   the pool: its tables, a page's life, the disk thread's calls, a deck's read of a page
//!   sample  the format of a page: 24-bit frames in, `f32` out
//!   read    what a deck reads: a run of a lane's frames across pages, and what was not resident
//!   convert which of a file's frames a page needs, and the page made from them: stored, or converted from another rate
//!   life    a track's whole life in the arena, as one test
const std = @import("std");
const board = @import("board");
const config = @import("../config.zig");

pub const arena = @import("arena.zig");
pub const sample = @import("sample.zig");
pub const read = @import("read.zig");
pub const convert = @import("convert.zig");

pub const Arena = arena.Arena;
pub const Shape = arena.Shape;
pub const Class = arena.Class;
pub const Page = arena.Page;
pub const Ticket = arena.Ticket;
pub const Loaded = arena.Loaded;

/// The deck's arena: the one the program places, at the sizes of `config`. A lane for each
/// stem of each deck.
pub const Deck = Arena(.{
    .pages = config.arena.bytes / (config.arena.page_frames * sample.frame_bytes),
    .page_bytes = config.arena.page_frames * sample.frame_bytes,
    .lanes = board.decks * config.deck.stems,
    .max_track_pages = std.math.divCeil(u32, config.arena.max_track_frames, config.arena.page_frames) catch unreachable,
    .filling = config.arena.filling,
});

test {
    _ = arena;
    _ = sample;
    _ = read;
    _ = convert;
    _ = @import("life.zig");
}

test "the deck's arena: 21,845 pages of 4,096 frames in 512 MiB, a lane a deck, an hour's track, tables under half a megabyte" {
    try std.testing.expectEqual(21_845, Deck.pages);
    try std.testing.expectEqual(24_576, Deck.page_bytes);
    try std.testing.expectEqual(4_096, read.pageFrames(Deck));
    try std.testing.expectEqual(2, Deck.lanes);
    try std.testing.expectEqual(38_760, Deck.max_track_pages);
    // every page is whole and the arena's memory is no more than its number
    try std.testing.expect(Deck.memory_bytes <= config.arena.bytes);
    try std.testing.expect(config.arena.bytes - Deck.memory_bytes < Deck.page_bytes);
    // a lane's even share: about 17 minutes whole
    try std.testing.expectEqual(10_922, Deck.share);
    // the tables: a lane's table of 38,760 words a lane, a generation and a place on the
    // free stack a page, a bit a page of a track a lane, and the small counts
    try std.testing.expect(@sizeOf(Deck) <= 512 * 1024);
    try std.testing.expect(@sizeOf(Deck) >= 2 * 38_760 * 4 + 2 * 21_845 * 4);
    // a block's two spans at the greatest step lie in two pages each at most
    const sinc = @import("../sinc/root.zig");
    try std.testing.expectEqual(@as(usize, 2), read.pagesOf(Deck, sinc.resample.spanFrames(config.audio.block_frames)));
}
