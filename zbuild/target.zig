//! The machine a build is for besides the host: the deck.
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
