//! The shared library, zlktr-core, as the module `zlktr_core`, for every build that makes a
//! program which needs it.
//!
//! Its checkout is the option `-Dzlktr-core=PATH`, by default `zlktr-core` beside the main
//! checkout: found through git's common directory, which is the same from the main checkout
//! and from every worktree under `.claude/worktrees/`. A container that mounts core elsewhere
//! passes the option.
//!
//! Not a dependency in build.zig.zon: a `.path` there is relative to the checkout, and a
//! worktree lies at another depth from `../zlktr-core` than the main checkout does
//! (zlktr-core's docs/design.md, Builds).
//!
//! The module is core's `src/root.zig` as core's own build.zig makes it. That holds while core
//! keeps its promise that the module imports only `std` and core's own files, with no build
//! options.
const std = @import("std");

/// The checkout's absolute path, found on first use and kept for the rest of the build.
var found: ?[]const u8 = null;

pub fn path(b: *std.Build) []const u8 {
    if (found) |known| return known;
    const chosen = b.option([]const u8, "zlktr-core", "zlktr-core's checkout (default: zlktr-core beside the main checkout)") orelse
        besideMainCheckout(b);
    found = chosen;
    return chosen;
}

/// `<projects>/zlktr-core`, where git's common directory is `<projects>/<this>/.git`. Zig
/// reuses a build's configuration while build.zig and the options are unchanged, so this is
/// asked of git once a checkout; the answer is fixed by where the checkout is.
fn besideMainCheckout(b: *std.Build) []const u8 {
    const common = b.run(&.{ "git", "-C", b.root.root_dir.path orelse ".", "rev-parse", "--path-format=absolute", "--git-common-dir" });
    const main_checkout = std.fs.path.dirname(std.mem.trimEnd(u8, common, "\n")) orelse @panic("git's common directory has no parent");
    const projects = std.fs.path.dirname(main_checkout) orelse @panic("the main checkout has no parent");
    return b.pathJoin(&.{ projects, "zlktr-core" });
}

/// The module for one target and optimisation mode: the same as the program importing it.
pub fn module(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) *std.Build.Module {
    return b.createModule(.{
        .root_source_file = .{ .cwd_relative = b.pathJoin(&.{ path(b), "src", "root.zig" }) },
        .target = target,
        .optimize = optimize,
    });
}
