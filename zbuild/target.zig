//! The two machines a build is for. Every program here runs on Linux, and its tests run
//! there too: on a development machine that is not Linux they are built, and run in a
//! Linux container. A third target is no machine: the deck's processor with nothing under
//! it, for what must ask nothing of an operating system.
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

/// The deck's processor with no operating system. Nothing is run there and no program is
/// built for it: the drawing library is compiled for it (build.zig), because another
/// controller's target supplies its own display under that library and the library must
/// bring no operating system with it.
pub fn bare(b: *std.Build) std.Build.ResolvedTarget {
    return b.resolveTargetQuery(.{
        .cpu_arch = .arm,
        .os_tag = .freestanding,
        .abi = .eabihf,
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
