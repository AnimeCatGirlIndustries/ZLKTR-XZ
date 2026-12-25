//! The system volume: the read-only root a release kernel mounts itself from the unit's
//! flash (`ubi0:system`, a UBIFS file system on the `system` volume of the UBI partition)
//! and runs /sbin/supervisor from as its first program, with no root in RAM
//! (docs/components/supervisor/spec/README.md, "The root on the unit's flash"). This file is
//! the volume's one description.
//!
//!   zig build system-volume           the image and its manifest, under the prefix:
//!                                     root/system/system.ubifs and root/system/manifest.json;
//!                                     its path, size and SHA-256 are printed
//!   zig build system-volume-publish   the same, copied to the root store, <store>/<key>/,
//!                                     the key the image's own SHA-256, as a root image is
//!                                     (zbuild/root.zig); the `kind` in a key's manifest
//!                                     says which of the two it holds
//!
//! Neither is part of `zig build` or `zig build test`: they need what the root image needs
//! (Docker, the SSH keys' file) and the UBI tools' packages, pinned and given as every
//! package is (zbuild/apk.zig).
//!
//! What it holds is the utility root image's tree (zbuild/root.zig), unpacked from the image
//! itself, with four changes a root on the flash needs:
//!
//!   - no /init: that is the link a kernel runs of a root in RAM (`rdinit=/init`); of this
//!     one it runs /sbin/supervisor (`init=/sbin/supervisor`)
//!   - every mount point the supervisor mounts on, as an empty directory: the root is
//!     read-only, and a mount cannot make its own target on it
//!   - /dev/console, a real node: with no root in RAM the kernel opens it on this root to
//!     give the first program its descriptors, before anything is mounted on /dev
//!   - /etc/dropbear, where the SSH server makes its host keys at its first connection, a
//!     link to a directory on the `config` volume (`host_keys`), which the supervisor makes
//!     there after mounting it: on a read-only root the server cannot make them, and every
//!     connection is refused
//!
//! A release userland that is not the utility's does not exist yet: this volume holds
//! everything the utility image holds, its SSH server, its shell and the keys it lets in
//! among them, which a release is not meant to carry. When a release tree is described, it
//! is what this is made from, and nothing else here changes.
//!
//! The file system is made by mtd-utils' `mkfs.ubifs`, in the container the root image is
//! put together in, from the flash layout's numbers (zbuild/flash.zig), with zstd, and the
//! node by its device table. The tool of ours that follows (tools/root_image.zig, `volume`)
//! checks every node of the image, reads its superblock and holds it to the same numbers,
//! and writes the manifest.
//!
//! One root image is one volume, the same bytes at every making, on any machine. Three
//! things mkfs.ubifs takes from where and when it runs, and not from the tree, are made
//! ours:
//!
//!   - the order of a directory's entries, which numbers the inodes and lays out the nodes:
//!     mkfs.ubifs takes it from the container's file system, where it follows a seed that
//!     file system drew. It is given a directory's entries in the order of their names, by
//!     a library of ours loaded before the C library (tools/sorted_dirs.zig), and the
//!     build stops when mkfs.ubifs would not load it.
//!   - each inode's times, the change time being the moment the container unpacked the
//!     file, which nothing can set: the tool sets them to 0, as the root image's are.
//!   - the superblock's UUID, which mkfs.ubifs draws at random and has no option to be
//!     given: the tool makes it from the image (tools/ubifs.zig).
//!
//! The tool makes each changed node's checksum again; no node moves. Which root a volume
//! was made from is in its manifest, whole (`root`).
const std = @import("std");
const flash = @import("flash.zig");
const root = @import("root.zig");
const stick = @import("stick.zig");
const apk = @import("apk.zig");
const sibling = @import("sibling.zig");

/// The UBI tools: mtd-utils' `mkfs.ubifs`, and the libraries it loads that the container
/// does not have. Alpine's packages for the processor the stick's tools run as
/// (zbuild/stick.zig, `tools.arch`), each held to its file's SHA-256 (zbuild/apk.zig). The first
/// is the tools' own: its version is the one the manifest gives for `mkfs.ubifs`.
const packages = [_]apk.Package{
    .{ .name = "mtd-utils-ubi", .version = "2.2.1-r0", .repository = .main, .sha256 = "693a4f87d178f0f4dd1a6c0d63bd8aa804670955ab8bb7d3bad84d8f5f685d20" },
    // its compressors: LZO, which it loads whether or not it is asked for, and zstd
    .{ .name = "lzo", .version = "2.10-r5", .repository = .main, .sha256 = "f3dacbc675ec269fc05ea32093a1f9da00feb621057ce1e5c0be508e295f6907" },
    .{ .name = "zstd-libs", .version = "1.6.0-r1", .repository = .main, .sha256 = "139aa97b7eb459a70f97f59ad7072b1cddd2ca607e4950d4f9b4b9c2f581a226" },
    // what draws the UUID, which the tool replaces
    .{ .name = "libuuid", .version = "2.40.4-r1", .repository = .main, .sha256 = "d392ac96027cbe5ca9bc270d2aa4e99747b0eae3cf65a0087f2c6f13a7382702" },
};
const pinned_in = "zbuild/system.zig";
const tools = packages[0];

/// The compressor of the file system's data, as mkfs.ubifs and the file system name it. The
/// kernel builds UBIFS with it in every variant (the kernel's flash-root note).
const compressor = "zstd";

/// What of the root image's tree is left out.
const without = [_][]const u8{root.ram_init};

/// The mount points: every directory the supervisor mounts on, in the release plan as the
/// spec has it ("What it must not assume is in RAM"). The root image has some of them
/// already; the list is whole, so that the volume does not lean on what else the image is
/// for.
const mount_points = [_][]const u8{ "dev", "proc", "sys", "run", "tmp", "mnt/cache", "var/log", "var/lib/config", "var/lib/data" };

/// Where the SSH server's host keys are kept on the flash: on `config`, so a key made at the
/// first connection is the same at every start. The supervisor's plan makes the directory
/// (src/supervisor/plan.zig, `host_keys`).
const host_keys = "/var/lib/config/dropbear";

/// A device node, made by mkfs.ubifs from its device table: nothing has to be root, or
/// make a node, to put one in the image.
const Node = struct {
    path: []const u8,
    kind: enum { c, b },
    /// As the table takes it: octal.
    mode: []const u8,
    major: u8,
    minor: u8,

    /// The node's line of a device table: its name, type, mode, owner, group, major and
    /// minor, and no run of numbered nodes after it.
    fn line(node: Node, b: *std.Build) []const u8 {
        return b.fmt("/{s} {t} {s} 0 0 {d} {d} 0 0 -", .{ node.path, node.kind, node.mode, node.major, node.minor });
    }
};

/// The console, character device 5, 1, root's alone (the supervisor's spec, "How it
/// starts").
const nodes = [_]Node{
    .{ .path = "dev/console", .kind = .c, .mode = "600", .major = 5, .minor = 1 },
};

/// Where the image and its manifest are installed, under the prefix.
const installed = "root/system";

/// The image's name in a store and under the prefix; its manifest's is the root image's.
pub const image_name = "system.ubifs";

/// The file system made from a root image (`root_image`, as `root.image` makes it): the image,
/// as the container wrote it. Zig makes it again only when the root image, a package or this
/// description has changed.
pub fn image(b: *std.Build, root_image: std.Build.LazyPath) std.Build.LazyPath {
    const checkout = std.mem.trimEnd(u8, b.run(&.{ "git", "-C", b.root.root_dir.path orelse ".", "rev-parse", "--path-format=absolute", "--show-toplevel" }), "\n");
    // the checkout is mounted at its own path, read-only, as for the root image: the image
    // and the packages lie in this build's cache, inside it
    const container = b.addSystemCommand(&.{
        "docker",                                     "run",                "--rm",
        "--platform",                                 stick.tools.platform, "--volume",
        b.fmt("{s}:{s}:ro", .{ checkout, checkout }), "--workdir",          checkout,
        root.alpine.container,                        "sh",                 "-euc",
        script(b),                                    "sh",
    });
    container.setName("make the system volume's file system (Docker)");
    container.addFileArg(root_image);
    container.addArtifactArg(sortedDirs(b));
    for (packages) |package| container.addFileArg(apk.fetch(b, package, stick.tools.arch));
    return container.captureStdOut(.{ .basename = image_name });
}

/// The library that gives mkfs.ubifs each directory in the order of its names
/// (tools/sorted_dirs.zig), for the processor the UBI tools run as in the container.
fn sortedDirs(b: *std.Build) *std.Build.Step.Compile {
    return b.addLibrary(.{
        .name = "sorted_dirs",
        .linkage = .dynamic,
        .root_module = b.createModule(.{
            .root_source_file = b.path("tools/sorted_dirs.zig"),
            .target = b.resolveTargetQuery(.{ .cpu_arch = std.meta.stringToEnum(std.Target.Cpu.Arch, stick.tools.arch).?, .os_tag = .linux, .abi = .musl }),
            .optimize = .ReleaseSafe,
            .strip = true,
        }),
    });
}

/// The steps `system-volume` and `system-volume-publish`, for the volume made from the root
/// image with the owner's keys.
pub fn steps(b: *std.Build, made: root.Made, refused: ?*std.Build.Step, pinned: ?*std.Build.Step) void {
    const file_system = image(b, made.described.path(b, root.image_name));

    // the manifest, written every time: it names the commit, which is not an input of the image
    const manifest = b.addRunArtifact(made.tool);
    manifest.has_side_effects = true;
    manifest.stdio = .inherit;
    if (pinned) |step| manifest.step.dependOn(step);
    manifest.addArg("volume");
    manifest.addFileArg(file_system);
    manifest.addDirectoryArg(made.described);
    const out = manifest.addOutputDirectoryArg("system");
    manifest.addArgs(&.{ installed, b.root.root_dir.path orelse ".", root.alpine.container, compressor, tools.name, tools.version });
    for (packages) |p| manifest.addArgs(&.{ "--package", b.fmt("{s}={s}={s}", .{ p.name, p.version, p.sha256 }) });
    for (without) |path| manifest.addArg(b.fmt("--without={s}", .{path}));
    for (mount_points) |path| manifest.addArg(b.fmt("--directory={s}", .{path}));
    for (nodes) |node| manifest.addArg(b.fmt("--node={s}", .{node.line(b)}));
    const install = b.addInstallDirectory(.{ .source_dir = out, .install_dir = .prefix, .install_subdir = installed });
    b.step("system-volume", "Make the system volume, the root on the unit's flash (needs Docker and the SSH keys' file; the network for a pinned package not in the store)").dependOn(refused orelse &install.step);

    const publish = b.addRunArtifact(made.tool);
    publish.has_side_effects = true;
    publish.stdio = .inherit;
    publish.addArg("publish");
    publish.addDirectoryArg(out);
    publish.addArgs(&.{ image_name, made.store });
    sibling.needs(b, &publish.step, made.store);
    publish.step.dependOn(&install.step);
    b.step("system-volume-publish", "Make the system volume and copy it to the root store, under its SHA-256").dependOn(refused orelse &publish.step);
}

/// The tests of the flash layout's numbers and of what is worked out from them: run on the
/// machine the build runs on.
pub fn layoutTests(b: *std.Build) *std.Build.Step.Compile {
    return b.addTest(.{
        .name = "flash",
        .root_module = b.createModule(.{ .root_source_file = b.path("zbuild/flash.zig"), .target = b.graph.host, .optimize = .Debug }),
    });
}

/// What the container runs: the description above as a shell script. Its arguments are the
/// root image, the library that sorts a directory's entries, and then the packages' files;
/// the file system is its standard output and everything it says is on its standard error.
fn script(b: *std.Build) []const u8 {
    const ubifs = flash.system_ubifs;
    var table: std.ArrayList(u8) = .empty;
    for (nodes) |node| table.appendSlice(b.allocator, b.fmt(" '{s}'", .{node.line(b)})) catch @panic("OOM");
    return b.fmt(
        \\set -o pipefail
        \\fail() {{ echo "system-volume: $*" >&2; exit 1; }}
        \\for f; do case "$f" in /*) ;; *) f="$PWD/$f" ;; esac; set -- "$@" "$f"; shift; done
        \\archive="$1"; sorted="$2"; shift 2
        \\apk add --quiet --no-network --allow-untrusted "$@" >&2 || fail "the UBI tools' packages do not install together: one needs another that is not pinned in {s}"
        \\case "$(LD_PRELOAD="$sorted" ldd /usr/sbin/mkfs.ubifs)" in *"$sorted => "*) ;; *) fail "mkfs.ubifs does not load the library that sorts a directory's entries ($sorted)" ;; esac
        \\mkdir /tree && cd /tree
        \\gunzip -c "$archive" | cpio -idm 2>/dev/null || fail "the root image does not unpack"
        \\for f in {s}; do [ -e "$f" ] || [ -L "$f" ] || fail "the root image has no /$f to leave out"; rm "$f"; done
        \\mkdir -p {s}
        \\rm -r etc/dropbear && ln -s {s} etc/dropbear || fail "the root image's /etc/dropbear cannot be made a link to {s}"
        \\printf '%s\n'{s} > /table
        \\LD_PRELOAD="$sorted" mkfs.ubifs -r /tree -m {d} -e {d} -c {d} -x {s} -D /table -o /{s} >&2 || fail "mkfs.ubifs refused"
        \\cat /{s}
    , .{
        pinned_in,
        std.mem.join(b.allocator, " ", &without) catch @panic("OOM"),
        std.mem.join(b.allocator, " ", &mount_points) catch @panic("OOM"),
        host_keys,
        host_keys,
        table.items,
        ubifs.min_io_unit_bytes,
        ubifs.logical_erase_block_bytes,
        ubifs.max_logical_erase_blocks,
        compressor,
        image_name,
        image_name,
    });
}
