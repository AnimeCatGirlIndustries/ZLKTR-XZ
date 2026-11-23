//! The measuring program: what the deck's hot paths cost, read on the unit. It is run by
//! hand there, with the deck program stopped, and says each reading in one line with its
//! units and what it was made on. Nothing here is a test: a time means nothing on the
//! emulator, and a reading wants the core, the class and the locked memory a deck thread
//! has, which is what this sets up and then says it did.
//!
//!   block   a deck's block (`engine.block.make`) at each step that matters, its stack, and
//!           a page converted from another rate
//!
//! The deck thread's readings (a turn with its device) and the loader's become files of
//! this program as they exist.
const std = @import("std");
const os = @import("os");
const board = @import("board");
const deck = @import("deck");
const block = @import("block.zig");

/// Every line goes to the console.
pub const std_options: std.Options = .{ .logFn = os.log.write };

const log = std.log.scoped(.measure);

/// The longest the readings' thread may take to come into place.
const place_limit_ns = 5 * std.time.ns_per_s;

/// What the readings were made on, said with them, and whether every one was made.
const Made = struct {
    memory_locked: bool,
    whole: bool = false,
};

/// The program's exit statuses. 0 is every reading made; a reading that could not be made
/// (the thread not placed, the arena not filled, audio missing, the stack's pattern not
/// found) is 1, with the line that says which.
const Exit = enum(u8) { read = 0, not_read = 1 };

pub fn main() u8 {
    var made: Made = .{ .memory_locked = true };
    os.sched.lockAllMemory() catch {
        made.memory_locked = false;
    };
    if (!block.prepare()) {
        log.err("the arena could not be filled", .{});
        return @backingInt(Exit.not_read);
    }
    var thread = deck.Thread.init(.{
        .name = "measure",
        .cpu = board.cores.audio,
        .class = .{ .fifo = board.fifo.deck_thread },
        .stack_bytes = block.stack_bytes,
    });
    thread.start(Made, &made, null, body) catch |e| {
        log.err("the thread could not be started: {s}", .{@errorName(e)});
        return @backingInt(Exit.not_read);
    };
    const placed = thread.awaitInPlace(place_limit_ns);
    thread.join();
    switch (placed) {
        .in_place => return @backingInt(if (made.whole) Exit.read else Exit.not_read),
        .ended => |fault| log.err("the thread was not placed on core {d} at SCHED_FIFO {d}: {s}", .{ board.cores.audio, board.fifo.deck_thread, @tagName(fault) }),
        .late => log.err("the thread did not come into place", .{}),
    }
    return @backingInt(Exit.not_read);
}

fn body(made: *Made, thread: *deck.Thread) deck.Thread.Ended {
    thread.inPlace();
    log.info("made on core {d} at SCHED_FIFO {d}, memory {s}; with the deck program stopped no audio interrupt runs beside it", .{
        board.cores.audio,
        board.fifo.deck_thread,
        if (made.memory_locked) "locked" else "NOT locked",
    });
    made.whole = block.run();
    return .requested;
}
