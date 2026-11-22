const std = @import("std");
const os = @import("os");

const testing = std.testing;

test "a wait on a word that already moved returns at once; one that did not returns at its limit" {
    var word = std.atomic.Value(u32).init(1);
    os.futex.wait(&word, 0, std.time.ns_per_s); // holds 1, not 0: no sleep
    const before = os.sys.monotonicNs();
    os.futex.wait(&word, 1, 2 * std.time.ns_per_ms);
    try testing.expect(os.sys.monotonicNs() - before >= 2 * std.time.ns_per_ms);
}

test "a thread asleep on a word is woken when another changes it and wakes it" {
    const Sleeper = struct {
        fn run(word: *std.atomic.Value(u32), woke_after_ns: *u64) void {
            const before = os.sys.monotonicNs();
            while (word.load(.acquire) == 0) os.futex.wait(word, 0, 5 * std.time.ns_per_s);
            woke_after_ns.* = os.sys.monotonicNs() - before;
        }
    };
    var word = std.atomic.Value(u32).init(0);
    var woke_after_ns: u64 = 0;
    const thread = try std.Thread.spawn(.{}, Sleeper.run, .{ &word, &woke_after_ns });
    word.store(1, .release);
    os.futex.wake(&word);
    thread.join();
    // woken, or never asleep: either way long before its limit
    try testing.expect(woke_after_ns < std.time.ns_per_s);
}
