//! The measuring program (src/measure/) run whole on the emulator's machine, as it is run
//! by hand on the unit: started with no argument, held to its exit status. Its readings
//! mean nothing here; what this shows is that the deck's 32-bit build of it places its
//! thread on the audio core at its class, fills its arena, makes every reading and reads
//! its stack: status 0 is every reading made (src/measure/main.zig, `Exit`).
//!
//! Each reading waits for a hand to press PLAY on both decks (a deck's PLAY is its jog's,
//! spec/controls.md), and says so. The case is that hand: it reads the program's lines through
//! a pipe, says each on the console, and at each line asking for PLAY presses PLAY once on
//! each deck's jog at its far end, as a person at the unit does, and nothing between.
const std = @import("std");
const os = @import("os");
const board = @import("board");
const deck = @import("deck");
const far = @import("far");

const linux = std.os.linux;

const testing = std.testing;

/// Where the tests' initramfs has the program (zbuild/emulator.zig).
const program = "/fixtures/measure";

/// The longest the program may run here, and how often it is looked for.
const limit_ns = 12 * std.time.ns_per_s;
const look_ns = 20 * std.time.ns_per_ms;

/// The line the program asks for PLAY with (src/measure/turn.zig).
const asks = "press PLAY on deck 1 and deck 2";

/// A jog's reply at its far end with PLAY down or up, its platter still.
fn jogPlay(link: board.links.Id, down: bool) void {
    var frame: [deck.jog.reply.len]u8 = @splat(0);
    frame[4] = @intFromBool(down);
    std.mem.writeInt(u16, frame[8..10], 1000, .big);
    board.links.stamp(&frame);
    far.reply(link, &frame);
}

/// PLAY pressed once on each deck's jog: up first, so that the press is an edge.
fn pressBoth() !void {
    for ([_]bool{ false, true, false }) |down| {
        jogPlay(.jog_l, down);
        jogPlay(.jog_r, down);
        try far.replied(.jog_l);
        try far.replied(.jog_r);
    }
}

/// The program run with these arguments, its lines read through a pipe and said on the
/// console, PLAY pressed at each line asking for it; how it ended, or null when it was still
/// running at the limit, and was ended.
fn ran(argv: [*:null]const ?[*:0]const u8) !?os.process.Ended.How {
    var fds: [2]i32 = undefined;
    std.debug.assert(!os.sys.failed(linux.pipe2(&fds, .{ .CLOEXEC = true })));
    const pid = linux.fork();
    std.debug.assert(!os.sys.failed(pid));
    if (pid == 0) {
        _ = linux.dup2(fds[1], 1);
        _ = linux.dup2(fds[1], 2);
        const none = linux.sigemptyset();
        _ = linux.sigprocmask(linux.SIG.SETMASK, &none, null);
        const envp = [_:null]?[*:0]const u8{};
        _ = linux.execve(program, argv, &envp);
        linux.exit_group(127);
    }
    os.sys.close(fds[1]);
    defer os.sys.close(fds[0]);
    errdefer _ = os.process.signal(@intCast(pid), .KILL);
    // the case's end never waits on the program
    const nonblock: u32 = @bitCast(linux.O{ .NONBLOCK = true });
    _ = linux.fcntl(fds[0], linux.F.SETFL, linux.fcntl(fds[0], linux.F.GETFL, 0) | nonblock);
    var line: [512]u8 = undefined;
    var held: usize = 0;
    const began = os.sys.monotonicNs();
    while (os.sys.monotonicNs() - began < limit_ns) {
        var buf: [256]u8 = undefined;
        switch (os.sys.read(fds[0], &buf)) {
            .bytes => |got| for (got) |c| {
                if (c != '\n' and held < line.len) {
                    line[held] = c;
                    held += 1;
                    continue;
                }
                _ = os.sys.write(2, line[0..held]);
                _ = os.sys.write(2, "\n");
                if (std.mem.indexOf(u8, line[0..held], asks) != null) try pressBoth();
                held = 0;
            },
            .err => {},
        }
        if (os.process.reap()) |child| {
            if (child.pid == pid) return child.how;
        }
        os.sys.sleepNs(look_ns);
    }
    _ = os.process.signal(@intCast(pid), .KILL);
    return null;
}

test "the measuring program runs whole on the deck's build: its thread placed, every reading made, status 0" {
    // the blocks a reading are whoever runs it's to say: 2,000 and more at the unit; few
    // here, where a time means nothing and every second is the emulator's
    try testing.expectEqual(@as(?os.process.Ended.How, .{ .exited = 0 }), try ran(&[_:null]?[*:0]const u8{ program, "40" }));
}

test "not told how many blocks to read, it says how it is run and ends with status 2" {
    try testing.expectEqual(@as(?os.process.Ended.How, .{ .exited = 2 }), try ran(&[_:null]?[*:0]const u8{program}));
    try testing.expectEqual(@as(?os.process.Ended.How, .{ .exited = 2 }), try ran(&[_:null]?[*:0]const u8{ program, "0" }));
    try testing.expectEqual(@as(?os.process.Ended.How, .{ .exited = 2 }), try ran(&[_:null]?[*:0]const u8{ program, "many" }));
}
