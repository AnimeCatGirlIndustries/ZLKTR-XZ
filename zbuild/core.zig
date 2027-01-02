//! The shared library, zlktr-core, for every build that makes a program which needs it.
//!
//! Core is a package (build.zig.zon: one commit, fetched and checked against its hash) and
//! its own build.zig makes its modules, so the way a module is put together is written
//! once, there. One instance of the package serves each target and optimisation mode: asked
//! for twice with the same pair, the build gives the same modules.
//!
//! `zig build --fork=DIRECTORY` compiles a checkout of core in the commit's place, to try a
//! change in both. What is made for a unit is refused of a fork (`refused`, `pinned`).
//!
//! A fork is given from this component's root. Zig 0.17.1 keeps a fork's place as an
//! earlier build spelt it and gives that again to a build started in another directory,
//! which then compiles whatever lies there. So where core is, and whether it is a fork, is
//! found when a step is made (`located`), from the directory the build compiles, and a
//! build with a fork started anywhere but the root stops and says so.
//!
//! Zig checks a package against its hash when it fetches it, and not again: the copy under
//! `zig-pkg/` is taken as fetched, and the commit in the URL is read only by `zig fetch`.
//! The commit moves by `zig fetch --save` alone; a build from a clean checkout, as the
//! checks on GitHub are, is what shows a commit and a hash that do not agree.
//!
//! The unit's own tools (zlktr_tools) are a package taken the same way, and their programs
//! are in the recovery image: what is made for a unit is refused of a fork of them too.
//! `located` looks at core alone.
const std = @import("std");

const Named = struct {
    name: []const u8,
    hash: []const u8,
    /// The commit build.zig.zon names: the text after `#` in the package's URL.
    commit: []const u8,

    fn of(comptime name: []const u8) Named {
        const dependency = @field(@import("../build.zig.zon").dependencies, name);
        return .{ .name = name, .hash = dependency.hash, .commit = dependency.url[std.mem.indexOfScalar(u8, dependency.url, '#').? + 1 ..] };
    }
};

const named: Named = .of("zlktr_core");
const tools: Named = .of("zlktr_tools");

/// The commit of core build.zig.zon names.
pub const commit = named.commit;

/// Shell for a step given `locate`'s three arguments: sets `root`, this component's
/// directory, `core_dir`, the directory of the core the build compiles, and `forked`, each
/// in whole. It stops where core is not there, and where `--fork` was given to a build
/// started outside the root or told its build file by name. The build finds build.zig in
/// the directory it was started in exactly when it gives the root as `./.`. Any other
/// build gives a `--fork`'s place as it was spelt, and the fetched package's place whole
/// or, where its build file was named by a relative path, under the root as that spelt it.
pub const located =
    \\root=$(cd "$1" && pwd -P) || exit 1
    \\case $2 in
    \\/*) ;;
    \\*) [ "$1" = ./. ] || [ "$2" = "${1%.}zig-pkg/$3/." ] || { echo "error: --fork is given to a plain zig build in the component's root, $root; this build was started in $PWD with the root given as $1 and core as $2. Zig 0.17.1 keeps a fork's place as an earlier build spelt it. If this build was given no --fork, remove $root/.zig-cache, where an earlier one left its configuration" >&2; exit 1; } ;;
    \\esac
    \\core_dir=$(cd "$2" 2>/dev/null && pwd -P) || { echo "error: the core this build was given is not at $2 from $PWD. Zig 0.17.1 keeps a fork's place as an earlier build spelt it: give --fork from the component's root, $root, and if this build was given none, remove $root/.zig-cache, where a build with --fork started elsewhere left its configuration" >&2; exit 1; }
    \\forked=true
    \\[ "$core_dir" != "$root/zig-pkg/$3" ] || forked=false
    \\if $forked && { [ "$(pwd -P)" != "$root" ] || [ "$1" != ./. ]; }; then
    \\    echo "error: a forked core is given to a plain zig build in the component's root, $root; this build was started in $PWD with the root given as $1. Zig 0.17.1 keeps a fork's place as an earlier build spelt it, so the core compiled here is $core_dir whatever --fork named" >&2
    \\    exit 1
    \\fi
    \\
;

/// The three arguments `located` reads, for a step run where the build was started.
pub fn locate(b: *std.Build, run: *std.Build.Step.Run) void {
    run.addDirectoryArg(b.path("."));
    run.addDirectoryArg(b.dependency("zlktr_core", .{}).path("."));
    run.addArg(named.hash);
}

/// A step that fails, each time it is made, unless the core and the tools compiled are the
/// fetched commits: what a unit's image is written and published after, whatever
/// configuration Zig kept.
pub fn pinned(b: *std.Build) *std.Build.Step {
    const run = b.addSystemCommand(&.{
        "sh",   "-euc",
        located ++
            \\if $forked; then
            \\    echo "refused: this step makes an image for a unit, and core is the fork at $core_dir, not commit $0 of build.zig.zon. Build without --fork, or pass -Dcore-unpinned for a trial" >&2
            \\    exit 1
            \\fi
            \\tools_dir=$(cd "$4" 2>/dev/null && pwd -P) || tools_dir=$4
            \\if [ "$tools_dir" != "$root/zig-pkg/$5" ]; then
            \\    echo "refused: this step makes an image for a unit, and zlktr_tools is at $tools_dir, not commit $6 of build.zig.zon. Build without --fork, or pass -Dcore-unpinned for a trial" >&2
            \\    exit 1
            \\fi
        ,
        commit,
    });
    locate(b, run);
    run.addDirectoryArg(b.dependency(tools.name, .{}).path("."));
    run.addArgs(&.{ tools.hash, tools.commit });
    run.setName("core and the tools are the commits build.zig.zon names");
    run.has_side_effects = true;
    return &run.step;
}

/// The checkout of a package given with `--fork`, or null where the build compiles the
/// commit, as the configuration has it. The fetched package is the directory
/// `zig-pkg/HASH` of this build; any other is a fork.
fn fork(b: *std.Build, comptime package_named: Named) ?*std.Build.Dependency {
    const io = b.graph.io;
    const dependency = b.dependency(package_named.name, .{});
    var fetched_buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    var given_buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const fetched = fetched_buffer[0 .. b.root.root_dir.handle.realPathFile(io, b.pathJoin(&.{ "zig-pkg", package_named.hash }), &fetched_buffer) catch return dependency];
    const given = given_buffer[0 .. dependency.builder.root.root_dir.handle.realPath(io, &given_buffer) catch return dependency];
    return if (std.mem.eql(u8, given, fetched)) null else dependency;
}

/// Where core or the tools are a fork and `trial` is not given: the step that says so and
/// fails, which a step that makes something for a unit is then made of alone, so that
/// nothing of the image is begun. Null otherwise. `pinned` holds the same where the
/// configuration is not to be believed.
pub fn refused(b: *std.Build, trial: bool) ?*std.Build.Step {
    if (trial) return null;
    inline for (.{ named, tools }) |each| if (fork(b, each)) |forked| {
        const directory = forked.builder.root.root_dir.path orelse ".";
        return &b.addFail(b.fmt("refused: this step makes an image for a unit, and {s} is the fork at {s}, not commit {s} of build.zig.zon. Build without --fork, or pass -Dcore-unpinned for a trial, whose manifest says it is one", .{ each.name, directory, each.commit })).step;
    };
    return null;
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
