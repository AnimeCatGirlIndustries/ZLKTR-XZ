//! The recovery root image: what the unit boots into, on the kernel's recovery variant, for
//! every write to its flash. The controller's software logs in over SSH and runs the
//! writers in it; a person repairs or lays out the flash from it. This file is the image's
//! one description, made into an image as every root is (zbuild/root.zig).
//!
//!   zig build recovery-root           the image and its manifest, under the prefix:
//!                                     root/recovery/initramfs.cpio.gz and
//!                                     root/recovery/manifest.json
//!   zig build recovery-root-publish   the same, copied to the root store, <store>/<key>/,
//!                                     as the utility root is; the `kind` in a key's
//!                                     manifest, `recovery`, says what the key holds
//!
//! Neither is part of `zig build` or `zig build test`: they need what the utility root
//! needs (Docker, the SSH keys' file, which is the same file, and the pinned packages from
//! the store or the mirror: zbuild/apk.zig).
//!
//! What it holds, and why each is there:
//!
//!   the supervisor, as /init     its recovery plan (src/supervisor/plan.zig): the network,
//!                                SSH, the serial console's shell, the maintenance program;
//!                                no deck program, and nothing of the flash mounted
//!   maintenance                  the unit's own menu (src/maintenance/), which runs the tools
//!                                below
//!   every root's userland        zbuild/root.zig: BusyBox's shell and tools, the SSH
//!                                server, kexec (the controller starts the next kernel from
//!                                this one with it, as from the utility root)
//!   mtd-block-write              of the unit's tools (zlktr_tools): one raw erase block
//!                                written, for a loader package's blocks and the ROM's
//!                                control blocks, which the kernel's own error correction
//!                                cannot lay out
//!   recovery-reboot              of the unit's tools: the restart into the loader's second
//!                                copy
//!   zlktr-state, zlktr-backup    of the unit's tools: what the flash holds, and a region of
//!                                it copied out
//!   zlktr-load                   of the unit's tools: a kernel checked and put in memory for
//!                                the next restart
//!   mtd-utils' programs          `tools`, below: a partition laid out for UBI, its volumes
//!                                made and written, a partition erased, written and read
//!                                through the kernel's error correction, the table shown
//!
//! No deck program, no probe, no tracer, no strace, no link for every tool BusyBox has, no
//! host name file: none of them is called by the controller's software.
//!
//! The kernel's recovery variant has UBI and attaches nothing by itself (its command line
//! names no partition for it), so the flash is free for a writer: the controller's install
//! formats the partition, attaches it, makes its volumes and writes them with the UBI
//! tools here, from recovery.
//!
//! The emulator's `recovery` start (zbuild/emulator.zig) holds a booted image to this
//! description: every tool of `tools` is asked for there.
const std = @import("std");
const root = @import("root.zig");
const apk = @import("apk.zig");

/// The kernel store's variant this root is the root of.
pub const kernel_variant = "recovery";

/// mtd-utils, as Alpine packages it in three parts, and what the part with the UBI tools
/// names as needed: its `mkfs.ubifs` loads those four libraries. They are pinned because
/// the part does not unpack without them; none of the programs kept loads one, and none is
/// kept.
const flash_packages = [_]apk.Package{
    // ubiformat, ubiattach, ubidetach, ubimkvol, ubirmvol, ubiupdatevol, ubinfo, mtdinfo
    .{ .name = "mtd-utils-ubi", .version = "2.2.1-r0", .repository = .main, .sha256 = "819cdd8b12d7bae90097689bef07287e81406ed665fed9d63350fb0ed78d9256" },
    // nandwrite, nanddump
    .{ .name = "mtd-utils-nand", .version = "2.2.1-r0", .repository = .main, .sha256 = "0a944ea65a89d71023e93965f6e803ef207e31a79b864344d003f20100948cf3" },
    // flash_erase
    .{ .name = "mtd-utils-flash", .version = "2.2.1-r0", .repository = .main, .sha256 = "b412983e0ab6f8e88952fea2d5adcff995ab12d8dd0ad302bd801ebbe25dbf37" },
    // what mtd-utils-ubi names: not kept
    .{ .name = "libcrypto3", .version = "3.3.7-r2", .repository = .main, .sha256 = "88f4a7e3fefa7393b141d3644dd2c06c3401aadfd8e3c4b09b111a1a557d8519" },
    .{ .name = "libuuid", .version = "2.40.4-r1", .repository = .main, .sha256 = "61a4291cb4c5c20e50b542d21bb17c5a7b3d3e7d31cdea3ce2d1ab04246a97a3" },
    .{ .name = "lzo", .version = "2.10-r5", .repository = .main, .sha256 = "bc06d2f83761f7325e00f8062aaf31a14fc90083fe0a5d58b20c84c7e9ff6ca4" },
    .{ .name = "zstd-libs", .version = "1.6.0-r1", .repository = .main, .sha256 = "6cd09eaab17d3dc8236c0b4c8e84d0f7defceec2d6591aabc6bf96f9a29339a4" },
};

/// A packaged program of the image: its name, which is its file's under /usr/sbin, and the
/// package it is of.
const Program = struct { name: []const u8, package: []const u8 };

/// A tool's name: the last part of its path.
fn nameOf(comptime path: []const u8) []const u8 {
    return path[std.mem.lastIndexOfScalar(u8, path, '/').? + 1 ..];
}

/// mtd-utils' programs that are kept, each linked to the C library alone.
const flash_programs = [_]Program{
    // a partition erased and laid out for UBI, keeping each block's erase count
    .{ .name = "ubiformat", .package = "mtd-utils-ubi" },
    // a laid-out partition attached and let go, on a kernel that has UBI
    .{ .name = "ubiattach", .package = "mtd-utils-ubi" },
    .{ .name = "ubidetach", .package = "mtd-utils-ubi" },
    // a volume made, removed, and written whole
    .{ .name = "ubimkvol", .package = "mtd-utils-ubi" },
    .{ .name = "ubirmvol", .package = "mtd-utils-ubi" },
    .{ .name = "ubiupdatevol", .package = "mtd-utils-ubi" },
    // what UBI has attached, and the flash's partitions with their geometry
    .{ .name = "ubinfo", .package = "mtd-utils-ubi" },
    .{ .name = "mtdinfo", .package = "mtd-utils-ubi" },
    // a partition's blocks erased
    .{ .name = "flash_erase", .package = "mtd-utils-flash" },
    // a partition written and read through the kernel's error correction, bad blocks
    // passed over. Its `-o` leaves the spare bytes out, where BusyBox's puts them in
    .{ .name = "nandwrite", .package = "mtd-utils-nand" },
    .{ .name = "nanddump", .package = "mtd-utils-nand" },
};

/// BusyBox's tools the controller's software calls that no other root names: its scripts'
/// own words, and a file copied in blocks. The rest of what it calls (`sh`, `awk`, `cat`,
/// `chmod`, `df`, `head`, `kill`, `ls`, `mkdir`, `mv`, `nohup`, `pidof`, `readlink`, `rm`,
/// `sleep`, `test`, `umount`, `uname`, `sha256sum`, `sync`, `reboot`) is among every root's.
const controller_calls = [_][]const u8{ "bin/echo", "usr/bin/printf", "bin/true", "bin/dd" };

/// BusyBox's tools that have a name in the image.
pub const applets = root.applets ++ controller_calls;

/// BusyBox's own `nanddump`, which has no name in the image: mtd-utils' program has the
/// name. The controller reads a block raw, with its spare bytes, by `busybox nanddump -n -o`,
/// and BusyBox's `-o` and mtd-utils' mean opposite things: so both are here, each by its
/// own way of calling it.
pub const busybox_nanddump = "busybox nanddump";

/// The unit's tools' programs in the image, by the names their package (zlktr_tools in
/// build.zig.zon) builds them under. The name is the file's, which the controller's software
/// calls it by.
pub const unit_tools = [_][]const u8{ "mtd-block-write", "recovery-reboot", "zlktr-state", "zlktr-backup", "zlktr-load" };

/// Where each of them lies in the image.
pub fn unitToolPath(comptime name: []const u8) []const u8 {
    return "sbin/" ++ name;
}

/// Every tool of the image as its manifest names it: the unit's tools, the packaged
/// programs, kexec, BusyBox's `nanddump` by BusyBox's name, and every tool of BusyBox's that
/// has a name.
pub const tools = ours_tools ++ packaged_tools ++ applet_tools;

const ours_tools = named: {
    var list: [unit_tools.len]root.Tool = undefined;
    for (unit_tools, 0..) |name, i| list[i] = .{ .command = name, .path = unitToolPath(name), .package = null };
    break :named list;
};

const packaged_tools = flash: {
    var list: [flash_programs.len + 2]root.Tool = undefined;
    for (flash_programs, 0..) |program, i| list[i] = .{ .command = program.name, .path = "usr/sbin/" ++ program.name, .package = program.package };
    list[flash_programs.len] = .{ .command = "kexec", .path = "usr/sbin/kexec", .package = "kexec-tools" };
    list[flash_programs.len + 1] = .{ .command = busybox_nanddump, .path = "bin/busybox", .package = "busybox" };
    break :flash list;
};

const applet_tools = named: {
    @setEvalBranchQuota(20_000);
    var list: [applets.len]root.Tool = undefined;
    for (applets, 0..) |path, i| list[i] = .{ .command = nameOf(path), .path = path, .package = "busybox" };
    break :named list;
};

/// mtd-utils' programs' names, for what asks a booted image for each (zbuild/emulator.zig).
pub const flash_program_names = names: {
    var list: [flash_programs.len][]const u8 = undefined;
    for (flash_programs, 0..) |program, i| list[i] = program.name;
    break :names list;
};

/// mtd-utils' version as its programs say it: the packages' version without Alpine's own
/// revision.
pub const flash_tools_version = upstream: {
    const version = flash_packages[0].version;
    break :upstream version[0..std.mem.indexOfScalar(u8, version, '-').?];
};

const kept = kept: {
    var list: [flash_programs.len][]const u8 = undefined;
    for (flash_programs, 0..) |program, i| list[i] = "usr/sbin/" ++ program.name;
    break :kept root.kept ++ list;
};

comptime {
    @setEvalBranchQuota(100_000);
    // the three parts of mtd-utils are one version
    for (flash_packages[0..3]) |package| std.debug.assert(std.mem.eql(u8, package.version, flash_packages[0].version));
    // a name is one tool's: no packaged program's name is also given to one of BusyBox's
    for (applets) |applet| for (flash_programs) |program| {
        std.debug.assert(!std.mem.eql(u8, nameOf(applet), program.name));
    };
}

/// What the image is made from, built for the deck: the supervisor, the maintenance program, and
/// the unit's tools in `unit_tools`' order.
pub const Parts = struct {
    supervisor: *std.Build.Step.Compile,
    maintenance: *std.Build.Step.Compile,
    unit_tools: [unit_tools.len]*std.Build.Step.Compile,
};

/// The recovery root's description.
pub fn description(b: *std.Build, parts: Parts) root.Root {
    var ours: [unit_tools.len]root.Ours = undefined;
    inline for (unit_tools, parts.unit_tools, &ours) |name, tool, *each| each.* = .{ .path = unitToolPath(name), .from = .{ .program = tool } };
    return .{
        .kind = "recovery",
        .step = "recovery-root",
        .packages = &(root.packages ++ flash_packages),
        .kept = &kept,
        .applets = &applets,
        .ours = b.allocator.dupe(root.Ours, &(root.supervised(b, parts.supervisor) ++ [_]root.Ours{.{ .path = "usr/bin/maintenance", .from = .{ .program = parts.maintenance } }} ++ ours)) catch @panic("OOM"),
        .tools = &tools,
        .kernel_variant = kernel_variant,
    };
}
