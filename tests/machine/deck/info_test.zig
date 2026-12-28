//! What INFO reads of the kernel, on the emulator's machine: its release from `uname`, and
//! the network's interface found by the board's Ethernet driver with its link's state read.
//! The tests' start runs no supervisor: whether the interface is up depends on what else the
//! start runs, so the case takes either, and checks what each means. Its address is never
//! checked to be any one: no host's address is written in a test.
const std = @import("std");
const deck = @import("deck");

const testing = std.testing;
const info = deck.info;

test "INFO reads the kernel's release, and finds the network's interface and its link's state" {
    const versions = info.readVersions();
    try testing.expect(versions.kernel.len > 0);
    try testing.expectEqual(@as(usize, 12), versions.build.slice().len);
    const network = info.readNetwork() orelse return error.NoInterface;
    try testing.expect(network.name.len > 0);
    switch (network.state) {
        // a link that is down has no speed
        .down => try testing.expectEqual(@as(?u32, null), network.speed_mbps),
        .up => {},
        .other => return error.TestUnexpectedResult,
    }
    std.debug.print("kernel {s}; loader {s}; interface {s}\n", .{ versions.kernel.slice(), if (versions.loader) |*l| l.slice() else "not said", network.name.slice() });
}
