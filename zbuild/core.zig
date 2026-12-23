//! The shared library, zlktr-core, for every build that makes a program which needs it.
//!
//! Core is a package (build.zig.zon: one commit, fetched and checked against its hash) and
//! its own build.zig makes its modules, so the way a module is put together is written
//! once, there. One instance of the package serves each target and optimisation mode: asked
//! for twice with the same pair, the build gives the same modules.
//!
//! `zig build --fork=DIRECTORY` compiles a checkout of core in the commit's place, to try a
//! change in both. What is made for a unit is refused of a fork (`requirePinned`).
const std = @import("std");

const named: struct { url: []const u8, hash: []const u8 } = blk: {
    const dependency = @import("../build.zig.zon").dependencies.zlktr_core;
    break :blk .{ .url = dependency.url, .hash = dependency.hash };
};

/// The commit of core build.zig.zon names: the text after `#` in its URL.
pub const commit: []const u8 = named.url[std.mem.indexOfScalar(u8, named.url, '#').? + 1 ..];

/// The directory of the core given with `--fork`, or null where the build compiles the
/// commit. A fetched package's directory is named by its hash; a fork's is not.
pub fn fork(b: *std.Build) ?[]const u8 {
    const directory = b.dependency("zlktr_core", .{}).builder.root.root_dir.path orelse ".";
    return if (std.mem.endsWith(u8, directory, named.hash)) null else directory;
}

/// What must hold before something for a unit is made: null where it does, a step that
/// fails where the core is a fork and `trial` is not given.
pub fn requirePinned(b: *std.Build, trial: bool) ?*std.Build.Step {
    const directory = fork(b) orelse return null;
    if (trial) return null;
    return &b.addFail(b.fmt("refused: this step makes an image for a unit, and core is the fork at {s}, not commit {s} of build.zig.zon. Build without --fork, or pass -Dcore-unpinned for a trial; the build's version names the core it was made of", .{ directory, commit })).step;
}

fn package(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) *std.Build.Dependency {
    return b.dependency("zlktr_core", .{ .target = target, .optimize = optimize });
}

/// `zlktr_core` for one target and optimisation mode: the same as the program importing it.
pub fn module(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) *std.Build.Module {
    return package(b, target, optimize).module("zlktr_core");
}

/// `zlktr_mp3`, core's MP3 decoder, over the core module of the same target and mode.
pub fn mp3(b: *std.Build, core_module: *std.Build.Module) *std.Build.Module {
    return package(b, core_module.resolved_target.?, core_module.optimize.?).module("zlktr_mp3");
}
