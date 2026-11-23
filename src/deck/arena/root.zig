//! The audio arena, which is the deck's cache of audio: one pool of pages for every lane of
//! both decks, filled by the disk thread and read by each deck without waiting. This file
//! is the map: one line a file. What a deck reads of it as frames, how a page is filled
//! from a file, and the disk thread that fills it are not here yet
//! (docs/components/deck/notes/cache-plan.md).
//!
//!   arena   the pool: its tables, a page's life, the disk thread's calls, a deck's read of a page
pub const arena = @import("arena.zig");

pub const Arena = arena.Arena;
pub const Shape = arena.Shape;
pub const Class = arena.Class;
pub const Page = arena.Page;

test {
    _ = arena;
}
