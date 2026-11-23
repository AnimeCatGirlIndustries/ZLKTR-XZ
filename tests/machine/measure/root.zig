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
const limit_ns = 80 * std.time.ns_per_s;
const look_ns = 20 * std.time.ns_per_ms;

test "the measuring program runs whole on the deck's build: its thread placed, every reading made, status 0" {
    const argv = [_:null]?[*:0]const u8{program};
    const envp = [_:null]?[*:0]const u8{};
    const pid = os.process.spawn(program, &argv, &envp).?;
    const began = os.sys.monotonicNs();
    const ended = while (os.sys.monotonicNs() - began < limit_ns) {
        if (os.process.reap()) |child| {
            if (child.pid == pid) break child;
        }
        os.sys.sleepNs(look_ns);
    } else null;
    if (ended == null) _ = os.process.signal(pid, .KILL);
    try testing.expectEqual(os.process.Ended.How{ .exited = 0 }, ended.?.how);
}
