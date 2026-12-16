//! The shared library, zlktr-core, as the module `zlktr_core`, for every build that makes a
//! program which needs it.
//!
//! Core is taken at the commit `core.lock` names, out of core's repository, into the build's
//! cache: never from whatever a checkout of core happens to hold. So a change on core's main
//! reaches this project only in the commit that moves `core.lock`, checked like any change;
//! and two builds of one commit of this project are of one core.
//!
//! The repository is found through a checkout of it: the option `-Dzlktr-core=PATH`, by
//! default the projects' `zlktr-core`: in the umbrella, in the umbrella's worktree this
//! checkout lies in, or beside the main checkout (zbuild/sibling.zig). Any checkout or
//! worktree of core serves, since they share their commits; a clone in a worktree of the
//! umbrella also holds what was committed there and is not yet on core's `main`.
//!
//! Not a dependency in build.zig.zon: a `.path` there is relative to the checkout, and a
//! worktree lies at another depth from `../zlktr-core` than the main checkout does.
//!
//! The module is core's `src/root.zig` as core's own build.zig makes it. That holds while core
//! keeps its promise that the module imports only `std` and core's own files, with no build
//! options. And `zlktr_mp3`, core's MP3 decoder, a module of its own because it links C: its
//! `src/mp3.zig` over `zlktr_core`, with `third_party/minimp3/` compiled in as core's
//! build.zig compiles it.
const std = @import("std");
const sibling = @import("sibling.zig");

/// A checkout of core's repository: its absolute path, found on first use and kept for the
/// rest of the build.
var found: ?[]const u8 = null;

pub fn path(b: *std.Build) []const u8 {
    if (found) |known| return known;
    const chosen = b.option([]const u8, "zlktr-core", "zlktr-core's checkout (default: the projects' zlktr-core, zbuild/sibling.zig)") orelse
        sibling.project(b, "zlktr-core");
    found = chosen;
    return chosen;
}

/// Core's sources at the locked commit, taken once a build.
var taken: ?std.Build.LazyPath = null;

/// What takes them: the commit's `src` and `third_party/minimp3` out of the repository into a
/// directory of the cache.
/// It runs again only when `core.lock` changes.
const take_script =
    \\repo=$0; lock=$1; out=$2
    \\commit=$(cat "$lock")
    \\git -C "$repo" cat-file -e "$commit^{commit}" 2>/dev/null || {
    \\    echo "core.lock names $commit, which the repository at $repo does not hold" >&2
    \\    exit 1
    \\}
    \\git -C "$repo" archive "$commit" src third_party/minimp3 | tar -x -C "$out"
;

fn sources(b: *std.Build) std.Build.LazyPath {
    if (taken) |known| return known;
    const take = b.addSystemCommand(&.{ "sh", "-euc", take_script, path(b) });
    take.addFileArg(b.path("core.lock"));
    const out = take.addOutputDirectoryArg("zlktr-core");
    taken = out;
    return out;
}

/// The module for one target and optimisation mode: the same as the program importing it.
pub fn module(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) *std.Build.Module {
    return b.createModule(.{
        .root_source_file = sources(b).path(b, "src/root.zig"),
        .target = target,
        .optimize = optimize,
    });
}

/// Core's MP3 decoder over a core module: minimp3 compiled freestanding, against core's two
/// stand-ins for the C library's headers, with nothing of a C library linked.
pub fn mp3(b: *std.Build, core_module: *std.Build.Module) *std.Build.Module {
    const module_ = b.createModule(.{
        .root_source_file = sources(b).path(b, "src/mp3.zig"),
        .target = core_module.resolved_target,
        .optimize = core_module.optimize,
        .imports = &.{.{ .name = "zlktr_core", .module = core_module }},
    });
    module_.addIncludePath(sources(b).path(b, "third_party/minimp3/include"));
    module_.addCSourceFile(.{ .file = sources(b).path(b, "third_party/minimp3/minimp3.c"), .flags = &.{ "-std=c99", "-ffreestanding", "-fno-sanitize=undefined" } });
    return module_;
}
