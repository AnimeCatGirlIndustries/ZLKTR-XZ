//! The measuring program (src/measure/) run whole on the emulator's machine, as it is run
//! by hand on the unit: started with no argument, held to its exit status. Its readings
//! mean nothing here; what this shows is that the deck's 32-bit build of it places its
//! thread on the audio core at its class, fills its arena, makes every reading and reads
//! its stack: status 0 is every reading made (src/measure/main.zig, `Exit`).
const std = @import("std");
const os = @import("os");

const testing = std.testing;

/// Where the tests' initramfs has the program (zbuild/emulator.zig).
const program = "/fixtures/measure";

/// The longest the program may run here, and how often it is looked for.
const limit_ns = 12 * std.time.ns_per_s;
const look_ns = 20 * std.time.ns_per_ms;

/// The program run with these arguments, and how it ended; null when it was still running
/// at the limit, and was ended.
fn ran(argv: [*:null]const ?[*:0]const u8) ?os.process.Ended.How {
    const envp = [_:null]?[*:0]const u8{};
    const pid = os.process.spawn(program, argv, &envp).?;
    const began = os.sys.monotonicNs();
    while (os.sys.monotonicNs() - began < limit_ns) {
        if (os.process.reap()) |child| {
            if (child.pid == pid) return child.how;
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
