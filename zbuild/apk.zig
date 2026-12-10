//! The Alpine packages the build pins, and the one way their files are fetched: the root
//! images' (zbuild/root.zig, zbuild/recovery.zig), the system volume's UBI tools
//! (zbuild/system.zig), the stick's exFAT tools (zbuild/stick.zig) and the reference
//! encoders (zbuild/encoded.zig).
//!
//! A package is pinned by its name, its version and its file's SHA-256. Its file is given
//! by a tool of ours (tools/apk_store.zig), run on the build machine: from the store of
//! pinned files when it is there, else fetched from Alpine's mirror (by curl), held to the
//! pin and then kept in the store under it. Alpine's mirror keeps one version of a package in a release, and
//! the file is gone from it the moment Alpine publishes the next; what the store holds stays,
//! so the mirror's churn stops no image whose pins were once fetched here. The store is
//! `build/apk` beside the projects' directory, as the root store is `build/root`, or
//! `-Dapk-store=PATH`; each file in it is `<sha256>.apk`. On `origin` the store is kept from
//! run to run by the workflow's cache (.github/workflows/ci.yml). Nothing of it is published.
//!
//! Zig keeps a package's file while its pin and the store's place are unchanged, so the
//! tool runs once a pin for each cache.
const std = @import("std");
const sibling = @import("sibling.zig");

/// Where Alpine's packages come from: its release and its mirror.
pub const release = "v3.21";
pub const mirror = "https://dl-cdn.alpinelinux.org/alpine";

pub const Package = struct {
    name: []const u8,
    version: []const u8,
    repository: enum { main, community },
    /// Of the package's file, `<name>-<version>.apk`.
    sha256: []const u8,

    /// The package's file's name.
    pub fn file(p: Package, b: *std.Build) []const u8 {
        return b.fmt("{s}-{s}.apk", .{ p.name, p.version });
    }
};

/// The store and the tool, asked once a build.
var store_path: ?[]const u8 = null;
var tool: ?*std.Build.Step.Compile = null;

/// The store of pinned files, from the build's options.
fn store(b: *std.Build) []const u8 {
    return store_path orelse asked: {
        const path = b.option([]const u8, "apk-store", "Where the pinned Alpine packages' files are kept, by SHA-256 (default: build/apk beside the projects' directory)") orelse
            b.pathJoin(&.{ std.fs.path.dirname(sibling.directory(b)) orelse ".", "build", "apk" });
        store_path = path;
        break :asked path;
    };
}

/// The package's file for the processor `arch` (Alpine's name for it), from the store or
/// the mirror, held to its pin.
pub fn fetch(b: *std.Build, p: Package, arch: []const u8) std.Build.LazyPath {
    const t = tool orelse made: {
        const made = b.addExecutable(.{ .name = "apk_store", .root_module = toolModule(b) });
        tool = made;
        break :made made;
    };
    const file = p.file(b);
    const run = b.addRunArtifact(t);
    run.setName(b.fmt("the pinned {s} for {s}", .{ file, arch }));
    run.addArgs(&.{ store(b), p.sha256, b.fmt("{s}/{s}/{t}/{s}/{s}", .{ mirror, release, p.repository, arch, file }) });
    return run.addOutputFileArg(file);
}

fn toolModule(b: *std.Build) *std.Build.Module {
    return b.createModule(.{ .root_source_file = b.path("tools/apk_store.zig"), .target = b.graph.host, .optimize = .Debug });
}

/// The tests of the tool that gives the files: run on the machine the build runs on.
pub fn toolTests(b: *std.Build) *std.Build.Step.Compile {
    return b.addTest(.{ .name = "apk_store", .root_module = toolModule(b) });
}
