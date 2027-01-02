//! A lane as every other thread hears of it: what the disk thread says of the track a lane
//! holds, and which lane is which deck's. The disk thread publishes one of these a lane
//! and writes nothing else for another thread to read of a load; there is no answer and no
//! queue of them (docs/components/deck/spec/files.md, "What the thread is asked, and what a
//! lane says"). How a lane comes to each state is the loader's (`Loader.zig`).
const std = @import("std");
const board = @import("board");
const core = @import("zlktr_core");
const config = @import("config");
const arena = @import("../arena/root.zig");

/// A track's name for the screen: its file's name, by `cut`. The 64 bytes kept are a choice;
/// the screen's line shows fewer.
pub const Name = core.text.Text(64);

/// A track's picture, as the loader found it embedded in its file: a JPEG's bytes as they
/// lie, `len` 0 for none. Published once a load, at its ready, and again when one is found
/// only later, in a chunk after the audio, where a page-form file's always is; `of` is the
/// load it is of, as the lane's `ready` names it. A read copies it whole: read it when its
/// generation moves.
pub const Artwork = struct {
    of: ?arena.Loaded = null,
    len: u16 = 0,
    bytes: [config.load.artwork_most]u8 = undefined,

    pub fn jpeg(self: *const Artwork) []const u8 {
        return self.bytes[0..self.len];
    }
};

comptime {
    std.debug.assert(config.load.artwork_most <= std.math.maxInt(u16));
}

/// A track's marks, its stored points and its beat grid, as the loader read them from its
/// file's tags (core's `model.marks`), in the arena's frames. Published once a load, when
/// the tags are read or the file is known to hold none: with the load's first pages for a
/// FLAC, an MP3 and a page-form file, after the audio for any other WAV and an AIFF, whose
/// tag lies there. `of` is the load they are of. A read copies it whole: read it when its
/// generation moves.
pub const Marks = struct {
    of: ?arena.Loaded = null,
    marks: core.model.marks.Marks = .{},
};

/// A track a lane holds, as a deck is given it.
pub const Track = struct {
    /// The handle a deck reads the arena by (the arena's spec, A load's handle).
    loaded: arena.Loaded,
    /// Its length in the arena's frames: at 44,100 Hz, after conversion.
    frames: u32,
    name: Name,
};

/// What a lane says: the track it holds, which a deck may play, and the load asked of it
/// that it does not hold yet. A load asked keeps the track held until the new file is known
/// to load (its header taken and its pages reserved); a load refused
/// before that leaves it as it was, and one that fails after it, before its track is ready,
/// leaves the lane holding none.
pub const Said = struct {
    held: Held = .none,
    asked: Asked = .none,
    /// What a deck may play of a track that is `gone`: the runs of it that are resident
    /// (`arena.read.there`). Null for one that is whole, and for any other.
    there: ?There = null,
};

pub const There = core.deck.model.There;

comptime {
    // small enough to copy whole, by the deck's thread when it has changed and by the controls'
    // at each of its looks
    std.debug.assert(@sizeOf(Said) <= 384);
}

/// The track a lane holds.
pub const Held = union(enum) {
    /// Nothing a deck can play: nothing loaded, or a track committed and not yet ready.
    none,
    /// The track can be played, and jumped in, at once.
    ready: Track,
    /// As `ready`, and nothing more of it is read: its volume left, its reads failed, or
    /// a refill's file did not open or was another one. What is resident still reads.
    gone: Track,
};

/// The load asked of a lane that it does not hold as `ready`.
pub const Asked = union(enum) {
    /// None since the last was held, or let go.
    none,
    /// Under way: the file is waited for, opened, its header read, its first pages made.
    loading: struct { name: Name },
    /// Not made. What the lane held stays, unless the file had been committed: `held` is then
    /// `none`.
    refused: struct { why: core.Refusal },
};

/// The arena's lane of a deck: the deck's own number.
pub fn of(deck: board.Deck) u8 {
    comptime std.debug.assert(arena.Deck.lanes == std.enums.values(board.Deck).len);
    return @backingInt(deck);
}
