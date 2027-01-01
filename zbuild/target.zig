//! The two machines a build is for. Every program here runs on Linux, and its tests run
//! there too: on a development machine that is not Linux they are built, and run in a
//! Linux container.
const std = @import("std");

/// The XDJ-XZ's i.MX6 Quad: 32-bit ARM Linux on Cortex-A9, linked statically, with no C
/// library of the system's.
pub fn deck(b: *std.Build) std.Build.ResolvedTarget {
    return b.resolveTargetQuery(.{
        .cpu_arch = .arm,
        .os_tag = .linux,
        .abi = .musleabihf,
        .cpu_model = .{ .explicit = &std.Target.arm.cpu.cortex_a9 },
    });
}

/// Every build for the deck keeps the safety checks on.
pub const deck_optimize: std.builtin.OptimizeMode = .ReleaseSafe;

/// The development machine's processor, running Linux, statically linked: where the tests
/// and the runs with no devices are.
pub fn host(b: *std.Build) std.Build.ResolvedTarget {
    return b.resolveTargetQuery(.{ .os_tag = .linux, .abi = .musl });
}
