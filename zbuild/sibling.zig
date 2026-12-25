//! Where the projects beside this one are: the kernel's, the emulator's, the
//! controller's. A build finds them from git's common directory, which is
//! the same from a checkout and from every worktree of it under `.claude/worktrees/`. Three
//! layouts:
//!
//!   the umbrella   `ZLKTR`, every project a submodule: the common directory is
//!                  `<umbrella>/.git/modules/<name>`, the projects lie in the umbrella, and
//!                  this project's main checkout is `<umbrella>/<name>`
//!   a worktree of  the umbrella's own worktree, its submodules clones of their own: the
//!   the umbrella   common directory is `<umbrella>/.git/worktrees/<worktree>/modules/<name>`,
//!                  and the projects lie in that worktree's directory, which git keeps in
//!                  the file `gitdir` beside `modules`. A project the worktree has not
//!                  initialised is the umbrella's own checkout of it. This project's main
//!                  checkout is still `<umbrella>/<name>`
//!   standalone     the projects side by side: the common directory is the main checkout's
//!                  `.git`, and the projects lie in the main checkout's parent
//!
//! The rule is core's (zlktr-core's docs/design.md, "Builds"). The runs lie in `.run/` in
//! the directory that holds the folder at the top, the umbrella or the standalone projects'
//! directory, so every layout reaches the same. The stores lie in the machine's one shared
//! build directory: `-Dbuild-dir=PATH`, else the environment's `ZLKTR_BUILD_DIR`, else, in the
//! umbrella and its worktrees, the umbrella's `git config zlktr.build`. It is named, never
//! defaulted: a build directory of one checkout's own holds outputs no other checkout sees.
const std = @import("std");

/// Where the layout puts this project, found once a build.
const Found = struct {
    /// The directory the projects lie in.
    projects: []const u8,
    /// In a worktree of the umbrella, the umbrella: where a project that worktree has not
    /// initialised is.
    umbrella: ?[]const u8,
    /// This project's main checkout.
    main: []const u8,
    /// The directory that holds the folder at the top: the umbrella's parent, or the
    /// standalone projects' directory itself.
    holder: []const u8,
    /// The umbrella, from its own checkout and from a worktree of it: where the machine's
    /// settings are kept. None for standalone projects.
    settings: ?[]const u8,
};
var found: ?Found = null;

/// What follows a repository's own directory in the common directory of its submodule.
const modules = "/modules/";
/// How the umbrella's own repository ends.
const repository = "/.git";
/// What lies between the umbrella's repository and a worktree of the umbrella's name.
const worktrees = "/.git/worktrees/";

/// The main checkout of this project, whichever checkout the build is run in: where what
/// is kept for every checkout and never tracked lies (`.env/`).
pub fn mainCheckout(b: *std.Build) []const u8 {
    return layout(b).main;
}

/// The checkout of the project named `name`.
pub fn project(b: *std.Build, name: []const u8) []const u8 {
    const at = layout(b);
    const here = b.pathJoin(&.{ at.projects, name });
    const umbrella = at.umbrella orelse return here;
    // a worktree of the umbrella keeps a submodule's directory empty until it is initialised
    const chosen = b.run(&.{ "sh", "-c", "if [ -e \"$0/.git\" ]; then echo \"$0\"; else echo \"$1\"; fi", here, b.pathJoin(&.{ umbrella, name }) });
    return std.mem.trimEnd(u8, chosen, "\n");
}

/// This project's runs: each start's directory, and what starts share (`release.nand`).
pub fn runs(b: *std.Build) []const u8 {
    return b.pathJoin(&.{ layout(b).holder, ".run", "zlktr-xz" });
}

/// The store named `name` (`root`, `apk`, `emulator`) in the shared build directory.
pub fn store(b: *std.Build, name: []const u8) []const u8 {
    return b.pathJoin(&.{ buildDir(b), name });
}

var build_dir: ?[]const u8 = null;

/// The machine's shared build directory, for a step that passes it on (the kernel's `xzk`
/// reads it from its environment and nowhere else).
pub fn buildDirectory(b: *std.Build) []const u8 {
    return buildDir(b);
}

/// How the build directory is named, in order: the option, the environment, the umbrella's
/// setting. Never a default.
const Named = union(enum) {
    /// An absolute path, and what named it.
    path: struct { at: []const u8, by: []const u8 },
    /// A name that is not an absolute path, and what gave it.
    relative: struct { name: []const u8, by: []const u8 },
    /// Nothing names one.
    none,
};

fn named(option: ?[]const u8, environment: ?[]const u8, setting: ?[]const u8) Named {
    const sources = [_]struct { value: ?[]const u8, by: []const u8 }{
        .{ .value = option, .by = "-Dbuild-dir" },
        .{ .value = environment, .by = "ZLKTR_BUILD_DIR in the environment" },
        .{ .value = setting, .by = "the umbrella's git config zlktr.build" },
    };
    for (sources) |source| {
        const value = source.value orelse continue;
        if (value.len == 0) continue;
        if (!std.fs.path.isAbsolute(value)) return .{ .relative = .{ .name = value, .by = source.by } };
        return .{ .path = .{ .at = value, .by = source.by } };
    }
    return .none;
}

/// Zig keeps a build's configuration while its options are unchanged, so the environment
/// and the umbrella's setting are read when the configuration is made; another directory
/// is given by the option. With no umbrella (the projects side by side, as the checks on
/// GitHub have them) it is the option or the environment only.
fn buildDir(b: *std.Build) []const u8 {
    return build_dir orelse asked: {
        const option = b.option([]const u8, "build-dir", "The machine's shared build directory, where the stores lie (default: the environment's ZLKTR_BUILD_DIR, then the umbrella's git config zlktr.build)");
        const setting: ?[]const u8 = if (layout(b).settings) |umbrella|
            std.mem.trimEnd(u8, b.run(&.{ "git", "-C", umbrella, "config", "--default", "", "--get", "zlktr.build" }), "\n")
        else
            null;
        const names = "-Dbuild-dir=/absolute/build, ZLKTR_BUILD_DIR in the environment, or git config zlktr.build /absolute/build in the umbrella";
        switch (named(option, b.graph.environ_map.get("ZLKTR_BUILD_DIR"), setting)) {
            .none => std.debug.panic("no build directory is named: {s}", .{names}),
            .relative => |given| std.debug.panic("{s} names {s}, which is not an absolute directory", .{ given.by, given.name }),
            .path => |given| {
                const there = b.run(&.{ "sh", "-c", "if [ -d \"$0\" ]; then echo yes; else echo no; fi", given.at });
                if (!std.mem.startsWith(u8, there, "yes"))
                    std.debug.panic("{s} names {s}, which is not a directory (the umbrella's tools/prepare-machine makes it on a new host)", .{ given.by, given.at });
                build_dir = b.pathResolve(&.{given.at});
            },
        }
        break :asked build_dir.?;
    };
}

/// Zig reuses a build's configuration while build.zig and the options are unchanged, so git
/// is asked once a checkout; the answer is fixed by where the checkout is.
fn layout(b: *std.Build) Found {
    return found orelse asked: {
        const said = b.run(&.{ "git", "-C", b.root.root_dir.path orelse ".", "rev-parse", "--path-format=absolute", "--git-common-dir" });
        const common = std.mem.trimEnd(u8, said, "\n");
        const at = of(common) orelse @panic("git's common directory is neither a checkout's .git nor an umbrella's module");
        const main = b.pathJoin(&.{ at.top, at.name });
        found = if (at.worktree) |kept| .{
            .projects = checkoutOf(b, kept),
            .umbrella = at.top,
            .main = main,
            .holder = at.holder,
            .settings = at.top,
        } else .{ .projects = at.top, .umbrella = null, .main = main, .holder = at.holder, .settings = if (at.umbrella) at.top else null };
        break :asked found.?;
    };
}

/// The directory of the umbrella's worktree that git keeps in `kept`: the file `gitdir`
/// there names the worktree's `.git`, by a path from the root or from `kept`.
fn checkoutOf(b: *std.Build, kept: []const u8) []const u8 {
    const said = b.run(&.{ "cat", b.pathJoin(&.{ kept, "gitdir" }) });
    const git = std.fs.path.resolve(b.allocator, &.{ kept, std.mem.trimEnd(u8, said, "\n") }) catch @panic("out of memory");
    return std.fs.path.dirname(git) orelse @panic("an umbrella's worktree names no directory");
}

/// Where git's common directory `common` puts this project.
const Place = struct {
    /// The umbrella, or the standalone projects' directory: this project's main checkout
    /// is `name` in it.
    top: []const u8,
    name: []const u8,
    /// The directory holding the folder at the top.
    holder: []const u8,
    /// For a worktree of the umbrella, where git keeps it: the projects lie in its
    /// checkout. Else they lie in `top`.
    worktree: ?[]const u8,
    /// `top` is the umbrella (its own checkout or a worktree of it), not standalone projects.
    umbrella: bool,
};

fn of(common: []const u8) ?Place {
    if (std.mem.lastIndexOf(u8, common, modules)) |at| {
        const keeper = common[0..at];
        const name = common[at + modules.len ..];
        if (std.mem.endsWith(u8, keeper, repository)) {
            const umbrella = keeper[0 .. keeper.len - repository.len];
            return .{ .top = umbrella, .name = name, .holder = std.fs.path.dirname(umbrella) orelse return null, .worktree = null, .umbrella = true };
        }
        if (std.mem.lastIndexOf(u8, keeper, worktrees)) |before| {
            const umbrella = keeper[0..before];
            if (std.mem.indexOfScalar(u8, keeper[before + worktrees.len ..], '/') == null)
                return .{ .top = umbrella, .name = name, .holder = std.fs.path.dirname(umbrella) orelse return null, .worktree = keeper, .umbrella = true };
        }
    }
    const main = std.fs.path.dirname(common) orelse return null;
    const projects = std.fs.path.dirname(main) orelse return null;
    return .{ .top = projects, .name = std.fs.path.basename(main), .holder = projects, .worktree = null, .umbrella = false };
}

test "the umbrella: the projects lie in it, and the runs beside it" {
    const at = of("/work/ZLKTR/.git/modules/zlktr-xz").?;
    try std.testing.expectEqualStrings("/work/ZLKTR", at.top);
    try std.testing.expectEqualStrings("zlktr-xz", at.name);
    try std.testing.expectEqualStrings("/work", at.holder);
    try std.testing.expectEqual(@as(?[]const u8, null), at.worktree);
}

test "a worktree of the umbrella: git keeps its place, and the main checkout is the umbrella's" {
    const at = of("/work/ZLKTR/.git/worktrees/cues/modules/zlktr-xz").?;
    try std.testing.expectEqualStrings("/work/ZLKTR", at.top);
    try std.testing.expectEqualStrings("zlktr-xz", at.name);
    try std.testing.expectEqualStrings("/work", at.holder);
    try std.testing.expectEqualStrings("/work/ZLKTR/.git/worktrees/cues", at.worktree.?);
}

test "standalone: the projects lie beside the main checkout, whatever its path holds" {
    const at = of("/work/zlktr-xz/.git").?;
    try std.testing.expectEqualStrings("/work", at.top);
    try std.testing.expectEqualStrings("zlktr-xz", at.name);
    try std.testing.expectEqualStrings("/work", at.holder);
    try std.testing.expectEqual(@as(?[]const u8, null), at.worktree);

    const odd = of("/work/modules/zlktr-xz/.git").?;
    try std.testing.expectEqualStrings("/work/modules", odd.top);
    try std.testing.expectEqualStrings("zlktr-xz", odd.name);
}

test "the build directory: the option, then the environment, then the umbrella's setting, never a default" {
    const t = std.testing;
    try t.expectEqualStrings("/o", named("/o", "/e", "/s").path.at);
    try t.expectEqualStrings("-Dbuild-dir", named("/o", "/e", "/s").path.by);
    try t.expectEqualStrings("/e", named(null, "/e", "/s").path.at);
    try t.expectEqualStrings("/s", named(null, null, "/s").path.at);
    try t.expectEqualStrings("the umbrella's git config zlktr.build", named(null, "", "/s").path.by);
    try t.expectEqual(Named.none, named(null, null, null));
    try t.expectEqual(Named.none, named(null, "", ""));
    // standalone projects have no setting: the option or the environment only
    try t.expectEqual(Named.none, named(null, null, null));
    // a name that is not absolute is refused where it was given, not passed over for the next
    try t.expectEqualStrings("build", named(null, "build", "/s").relative.name);
    try t.expectEqualStrings("ZLKTR_BUILD_DIR in the environment", named(null, "build", "/s").relative.by);
}

test "the machine's settings are the umbrella's, from its checkout and its worktrees, and no standalone project's" {
    try std.testing.expect(of("/work/ZLKTR/.git/modules/zlktr-xz").?.umbrella);
    try std.testing.expect(of("/work/ZLKTR/.git/worktrees/cues/modules/zlktr-xz").?.umbrella);
    try std.testing.expect(!of("/work/zlktr-xz/.git").?.umbrella);
}
