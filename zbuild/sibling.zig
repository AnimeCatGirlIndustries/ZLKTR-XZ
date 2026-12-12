//! Where the projects beside this one are: the kernel's, the emulator's, the shared
//! library's, the controller's. A build finds them from git's common directory, which is
//! the same from the main checkout and from every worktree under `.claude/worktrees/`. Two
//! layouts:
//!
//!   the umbrella   `ZLKTR`, every project a submodule: the common directory is
//!                  `<umbrella>/.git/modules/<name>`, the projects lie in the umbrella, and
//!                  this project's main checkout is `<umbrella>/<name>`
//!   standalone     the projects side by side: the common directory is the main checkout's
//!                  `.git`, and the projects lie in the main checkout's parent
//!
//! The rule is core's (zlktr-core's docs/design.md, "Builds"). What is kept outside every
//! repository lies around the folder at the top, the umbrella or the standalone projects'
//! directory, so both layouts reach the same: the runs in `.run/` in the directory that
//! holds that folder, the stores in `build/` beside it.
const std = @import("std");

/// Where the layout puts this project, found once a build.
const Found = struct {
    /// The directory the projects lie in.
    projects: []const u8,
    /// This project's main checkout.
    main: []const u8,
    /// The directory that holds the folder at the top: the umbrella's parent, or the
    /// standalone projects' directory itself.
    holder: []const u8,
};
var found: ?Found = null;

/// How git's common directory of a submodule's checkout ends, after the umbrella.
const modules = "/.git/modules/";

/// The main checkout of this project, whichever checkout the build is run in: where what
/// is kept for every checkout and never tracked lies (`.env/`).
pub fn mainCheckout(b: *std.Build) []const u8 {
    return layout(b).main;
}

/// The checkout of the project named `name`.
pub fn project(b: *std.Build, name: []const u8) []const u8 {
    return b.pathJoin(&.{ layout(b).projects, name });
}

/// This project's runs: each start's directory, and what starts share (`release.nand`).
pub fn runs(b: *std.Build) []const u8 {
    return b.pathJoin(&.{ layout(b).holder, ".run", "zlktr-xz" });
}

/// The store named `name` (`root`, `apk`, `emulator`): `build/<name>` beside the directory
/// that holds the folder at the top.
pub fn store(b: *std.Build, name: []const u8) []const u8 {
    return b.pathJoin(&.{ std.fs.path.dirname(layout(b).holder) orelse "/", "build", name });
}

/// Zig reuses a build's configuration while build.zig and the options are unchanged, so git
/// is asked once a checkout; the answer is fixed by where the checkout is.
fn layout(b: *std.Build) Found {
    return found orelse asked: {
        const said = b.run(&.{ "git", "-C", b.root.root_dir.path orelse ".", "rev-parse", "--path-format=absolute", "--git-common-dir" });
        const common = std.mem.trimEnd(u8, said, "\n");
        const at = of(common) orelse @panic("git's common directory is neither a checkout's .git nor an umbrella's module");
        found = .{ .projects = at.projects, .main = b.pathJoin(&.{ at.projects, at.name }), .holder = at.holder };
        break :asked found.?;
    };
}

/// Where git's common directory `common` puts the projects, this project's main checkout's
/// name among them, and the directory holding the folder at the top.
fn of(common: []const u8) ?struct { projects: []const u8, name: []const u8, holder: []const u8 } {
    if (std.mem.lastIndexOf(u8, common, modules)) |at| {
        const umbrella = common[0..at];
        return .{ .projects = umbrella, .name = common[at + modules.len ..], .holder = std.fs.path.dirname(umbrella) orelse return null };
    }
    const main = std.fs.path.dirname(common) orelse return null;
    const projects = std.fs.path.dirname(main) orelse return null;
    return .{ .projects = projects, .name = std.fs.path.basename(main), .holder = projects };
}
