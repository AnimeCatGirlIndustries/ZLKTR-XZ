//! The shared library, zlktr-core, as the module `zlktr_core`, for every build that makes a
//! program which needs it.
//!
//! Its checkout is the option `-Dzlktr-core=PATH`, by default `zlktr-core` beside the main
//! checkout (zbuild/sibling.zig). A container that mounts core elsewhere passes the option.
//!
//! Not a dependency in build.zig.zon: a `.path` there is relative to the checkout, and a
//! worktree lies at another depth from `../zlktr-core` than the main checkout does
//! (zlktr-core's docs/design.md, Builds).
//!
//! The module is core's `src/root.zig` as core's own build.zig makes it. That holds while core
//! keeps its promise that the module imports only `std` and core's own files, with no build
//! options.
const std = @import("std");
const sibling = @import("sibling.zig");

/// The checkout's absolute path, found on first use and kept for the rest of the build.
var found: ?[]const u8 = null;

pub fn path(b: *std.Build) []const u8 {
    if (found) |known| return known;
    const chosen = b.option([]const u8, "zlktr-core", "zlktr-core's checkout (default: zlktr-core beside the main checkout)") orelse
        sibling.project(b, "zlktr-core");
    found = chosen;
    return chosen;
}

/// The module for one target and optimisation mode: the same as the program importing it.
pub fn module(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) *std.Build.Module {
    return b.createModule(.{
        .root_source_file = .{ .cwd_relative = b.pathJoin(&.{ path(b), "src", "root.zig" }) },
        .target = target,
        .optimize = optimize,
    });
}
