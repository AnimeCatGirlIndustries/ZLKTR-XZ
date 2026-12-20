//! Where the projects beside this one are: the kernel's, the emulator's, the shared
//! library's, the controller's. A build finds them from git's common directory, which is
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
//! build directory, which every project reads from `ZLKTR_BUILD_DIR`, or
//! from `-Dbuild-dir=PATH`.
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

/// The machine's shared build directory: `-Dbuild-dir`, by default the environment's
/// `ZLKTR_BUILD_DIR`. Zig keeps a build's configuration while its options are unchanged, so
/// the variable is read when the configuration is made; another directory is given by the
/// option.
fn buildDir(b: *std.Build) []const u8 {
    return build_dir orelse asked: {
        const path = b.option([]const u8, "build-dir", "The machine's shared build directory, where the stores lie (default: the environment's ZLKTR_BUILD_DIR)") orelse
            b.graph.environ_map.get("ZLKTR_BUILD_DIR") orelse
            b.pathJoin(&.{ layout(b).umbrella orelse layout(b).projects, "build" });
        build_dir = b.pathResolve(&.{path});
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
        } else .{ .projects = at.top, .umbrella = null, .main = main, .holder = at.holder };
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
};

fn of(common: []const u8) ?Place {
    if (std.mem.lastIndexOf(u8, common, modules)) |at| {
        const keeper = common[0..at];
        const name = common[at + modules.len ..];
        if (std.mem.endsWith(u8, keeper, repository)) {
            const umbrella = keeper[0 .. keeper.len - repository.len];
            return .{ .top = umbrella, .name = name, .holder = std.fs.path.dirname(umbrella) orelse return null, .worktree = null };
        }
        if (std.mem.lastIndexOf(u8, keeper, worktrees)) |before| {
            const umbrella = keeper[0..before];
            if (std.mem.indexOfScalar(u8, keeper[before + worktrees.len ..], '/') == null)
                return .{ .top = umbrella, .name = name, .holder = std.fs.path.dirname(umbrella) orelse return null, .worktree = keeper };
        }
    }
    const main = std.fs.path.dirname(common) orelse return null;
    const projects = std.fs.path.dirname(main) orelse return null;
    return .{ .top = projects, .name = std.fs.path.basename(main), .holder = projects, .worktree = null };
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
