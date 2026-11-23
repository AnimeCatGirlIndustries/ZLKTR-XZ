//! The measuring program: what the deck's hot paths cost, read on the unit. It is run by
//! hand there, with the deck program stopped, and says each reading in one line with its
//! units and what it was made on.
//!
//!   measure BLOCKS
//!   measure load
//!
//! BLOCKS is how many blocks each reading is taken over, each timed alone: the choice of
//! whoever sits at the unit, and there is no default. 2,000 is 5.8 s of audio a reading, a
//! first look; a worst is only as good as how long was read, so a sitting that wants the
//! worst block reads for longer. Nothing here is a test: a time means nothing on the
//! emulator, and a reading wants the core, the class and the locked memory a deck thread
//! has, which is what this sets up and then says it did.
//!
//!   block   a deck's block (`engine.block.make`) at each step that matters, its stack, and
//!           a page converted from another rate
//!
//!   turn    both decks' threads on the card, a tone at each tempo that matters: each deck's
//!           turns, their mean and longest, and what went wrong at its device
//!
//!   load    `measure load`: a drive's track loaded through the deck program's own disk
//!           thread, as LOAD asks it: the time to ready and to the whole track, the audio
//!           loaded a second, and the memory before and after. Its memory is not locked,
//!           as the deck program's arena is not
const std = @import("std");
const os = @import("os");
const board = @import("board");
const deck = @import("deck");
const block = @import("block.zig");
const turn = @import("turn.zig");
const load = @import("load.zig");

/// Every line goes to the console.
pub const std_options: std.Options = .{ .logFn = os.log.write };

const log = std.log.scoped(.measure);

/// The longest the readings' thread may take to come into place.
const place_limit_ns = 5 * std.time.ns_per_s;

/// What the readings were made on, said with them, and whether every one was made.
const Made = struct {
    memory_locked: bool,
    /// Blocks a reading, as the program was told.
    blocks: u32,
    whole: bool = false,
};

/// The most blocks a reading may be asked to take: an hour of audio.
const blocks_most = 1_250_000;

/// The program's exit statuses. 0 is every reading made; a reading that could not be made
/// (the thread not placed, the arena not filled, audio missing, the stack's pattern not
/// found; no drive, a refused load, a page cache not dropped) is 1, with the line that says
/// which; told neither form is 2.
const Exit = enum(u8) { read = 0, not_read = 1, not_told = 2 };

/// What the program was told to read.
const Asked = union(enum) {
    /// The block's readings and the decks' turns, each over this many blocks.
    blocks: u32,
    /// A drive's track loaded.
    load,
};

pub fn main(init: std.process.Init.Minimal) u8 {
    const asked = told(init.args) orelse {
        log.err("run as: measure BLOCKS (the blocks each reading is taken over, from 1 to {d}; 2000 is a first look) or measure load", .{blocks_most});
        return @backingInt(Exit.not_told);
    };
    // decided before anything is locked or placed
    return @backingInt(switch (asked) {
        .blocks => |blocks| readBlocks(blocks),
        .load => if (load.run()) Exit.read else Exit.not_read,
    });
}

/// The block's readings on a thread placed as a deck's, its memory locked, then the decks'
/// turns.
fn readBlocks(blocks: u32) Exit {
    var made: Made = .{ .memory_locked = true, .blocks = blocks };
    os.sched.lockAllMemory() catch {
        made.memory_locked = false;
    };
    if (!block.prepare()) {
        log.err("the arena could not be filled", .{});
        return .not_read;
    }
    var thread = deck.Thread.init(.{
        .name = "measure",
        .cpu = board.cores.audio,
        .class = .{ .fifo = board.fifo.deck_thread },
        .stack_bytes = block.stack_bytes,
    });
    thread.start(Made, &made, null, body) catch |e| {
        log.err("the thread could not be started: {s}", .{@errorName(e)});
        return .not_read;
    };
    const placed = thread.awaitInPlace(place_limit_ns);
    thread.join();
    switch (placed) {
        // the block's readings made, the decks' turns: their threads place themselves
        .in_place => return if (made.whole and turn.run(blocks)) .read else .not_read,
        .ended => |fault| log.err("the thread was not placed on core {d} at SCHED_FIFO {d}: {s}", .{ board.cores.audio, board.fifo.deck_thread, @tagName(fault) }),
        .late => log.err("the thread did not come into place", .{}),
    }
    return .not_read;
}

/// What to read, from the program's one argument: `load`, or a number of blocks in range;
/// null for anything else.
fn told(args: std.process.Args) ?Asked {
    if (args.vector.len != 2) return null;
    const word = std.mem.sliceTo(args.vector[1], 0);
    if (std.mem.eql(u8, word, "load")) return .load;
    const blocks = std.fmt.parseInt(u32, word, 10) catch return null;
    return if (blocks >= 1 and blocks <= blocks_most) .{ .blocks = blocks } else null;
}

fn body(made: *Made, thread: *deck.Thread) deck.Thread.Ended {
    thread.inPlace();
    log.info("each reading over {d} blocks, {d} ms of audio; made on core {d} at SCHED_FIFO {d}, memory {s}; with the deck program stopped no audio interrupt runs beside it", .{
        made.blocks,
        @as(u64, made.blocks) * block.block_ns / std.time.ns_per_ms,
        board.cores.audio,
        board.fifo.deck_thread,
        if (made.memory_locked) "locked" else "NOT locked",
    });
    made.whole = block.run(made.blocks);
    return .requested;
}
