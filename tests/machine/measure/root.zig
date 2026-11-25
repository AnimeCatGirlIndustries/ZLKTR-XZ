//! The measuring program (src/measure/) run whole on the emulator's machine, as it is run
//! by hand on the unit: started with no argument, held to its exit status. Its readings
//! mean nothing here; what this shows is that the deck's 32-bit build of it places its
//! thread on the audio core at its class, fills its arena, makes every reading and reads
//! its stack: status 0 is every reading made (src/measure/main.zig, `Exit`).
//!
//! Each reading waits for a hand to press PLAY on both decks (a deck's PLAY is its jog's,
//! spec/controls.md). The case is that hand at the jogs' far ends: it presses both every
//! 150 ms while the program runs. A deck a later press pauses still makes its turns, so every
//! reading is made; what is heard means nothing here.
const std = @import("std");
const os = @import("os");
const board = @import("board");
const deck = @import("deck");
const far = @import("far");

const testing = std.testing;

/// Where the tests' initramfs has the program (zbuild/emulator.zig).
const program = "/fixtures/measure";

/// The longest the program may run here, and how often it is looked for.
const limit_ns = 12 * std.time.ns_per_s;
const look_ns = 20 * std.time.ns_per_ms;

/// How often the hand at the jogs presses PLAY on both while the program runs.
const press_ns = 150 * std.time.ns_per_ms;

/// A jog's reply at its far end with PLAY down or up, its platter still.
fn jogPlay(link: board.links.Id, down: bool) void {
    var frame: [deck.jog.reply.len]u8 = @splat(0);
    frame[4] = @intFromBool(down);
    std.mem.writeInt(u16, frame[8..10], 1000, .big);
    board.links.stamp(&frame);
    far.reply(link, &frame);
}

/// The program run with these arguments, and how it ended; null when it was still running
/// at the limit, and was ended. While it runs, PLAY is pressed on both jogs every `press_ns`.
fn ran(argv: [*:null]const ?[*:0]const u8) ?os.process.Ended.How {
    const envp = [_:null]?[*:0]const u8{};
    const pid = os.process.spawn(program, argv, &envp).?;
    const began = os.sys.monotonicNs();
    var next_press = began;
    var down = false;
    while (os.sys.monotonicNs() - began < limit_ns) {
        if (os.process.reap()) |child| {
            if (child.pid == pid) return child.how;
        }
        if (os.sys.monotonicNs() >= next_press) {
            // up and down in turn: each down an edge, a press
            down = !down;
            jogPlay(.jog_l, down);
            jogPlay(.jog_r, down);
            next_press += press_ns / 2;
        }
        os.sys.sleepNs(look_ns);
    }
    _ = os.process.signal(pid, .KILL);
    return null;
}

test "the measuring program runs whole on the deck's build: its thread placed, every reading made, status 0" {
    // the blocks a reading are whoever runs it's to say: 2,000 and more at the unit; few
    // here, where a time means nothing and every second is the emulator's
    try testing.expectEqual(@as(?os.process.Ended.How, .{ .exited = 0 }), ran(&[_:null]?[*:0]const u8{ program, "40" }));
}

test "not told how many blocks to read, it says how it is run and ends with status 2" {
    try testing.expectEqual(@as(?os.process.Ended.How, .{ .exited = 2 }), ran(&[_:null]?[*:0]const u8{program}));
    try testing.expectEqual(@as(?os.process.Ended.How, .{ .exited = 2 }), ran(&[_:null]?[*:0]const u8{ program, "0" }));
    try testing.expectEqual(@as(?os.process.Ended.How, .{ .exited = 2 }), ran(&[_:null]?[*:0]const u8{ program, "many" }));
}
