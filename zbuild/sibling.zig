//! Where the projects beside this one are: the kernel's, the emulator's, the shared
//! library's. They lie side by side in one directory, and a build finds it from the main
//! checkout: git's common directory is the main checkout's `.git`, from the main checkout
//! and from every worktree under `.claude/worktrees/` alike.
const std = @import("std");

/// The directory the projects lie in, found once a build.
var found: ?[]const u8 = null;
var main: ?[]const u8 = null;

/// The main checkout of this project, whichever checkout the build is run in: where what
/// is kept for every checkout and never tracked lies (`.env/`).
pub fn mainCheckout(b: *std.Build) []const u8 {
    _ = directory(b);
    return main.?;
}

/// The checkout of the project named `name`.
pub fn project(b: *std.Build, name: []const u8) []const u8 {
    return b.pathJoin(&.{ directory(b), name });
}

/// The directory the projects lie in. Zig reuses a build's configuration while build.zig and
/// the options are unchanged, so git is asked once a checkout; the answer is fixed by where
/// the checkout is.
pub fn directory(b: *std.Build) []const u8 {
    return found orelse beside: {
        const common = b.run(&.{ "git", "-C", b.root.root_dir.path orelse ".", "rev-parse", "--path-format=absolute", "--git-common-dir" });
        const main_checkout = std.fs.path.dirname(std.mem.trimEnd(u8, common, "\n")) orelse @panic("git's common directory has no parent");
        const projects = std.fs.path.dirname(main_checkout) orelse @panic("the main checkout has no parent");
        main = main_checkout;
        found = projects;
        break :beside projects;
    };
}
