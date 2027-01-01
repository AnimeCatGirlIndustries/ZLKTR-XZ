//! The stick a machine test may ask the emulator's runner for (tools/emu_test.zig, `stick
//! plug`): a raw image holding a partition table and one empty exFAT volume. This file is
//! its one description.
//!
//!   zig build stick   the image, under the prefix: stick/stick.img
//!
//! It is not part of `zig build` or `zig build test`: the volume is made by the exFAT
//! tools' own formatter, `mkfs.exfat`, run in a container (Docker) from Alpine's package,
//! which is pinned to a version and to its file's SHA-256 and given from the store of
//! pinned files or fetched the first time (zbuild/apk.zig). The tests'
//! start on the emulator makes it when an area that has one (zbuild/tests.zig, `Area.sticks`) is among those run
//! (zbuild/emulator.zig).
//!
//! Two steps. The formatter makes the volume on a plain file in a container, with its
//! label, its GUID and its serial number given, so that nothing of the moment is in it: the
//! same inputs give the same bytes, and the volume's SHA-256 is pinned here to hold them to
//! it. Then a tool of ours (tools/stick_image.zig) checks that pin and puts the volume a
//! megabyte in, behind a partition table it writes, which is sixteen bytes and no part of
//! a file system.
//!
//! What it is not: a stick as a computer prepared it. Nothing is on it; a test writes its
//! own files through the kernel's exFAT driver on the emulator's machine. And no file
//! system is written by hand here: every byte of the volume is the formatter's.
const std = @import("std");
const root = @import("root.zig");
const apk = @import("apk.zig");

/// The exFAT tools: the formatter that makes the volume, and the checker the runner runs
/// on a stick's volume at a run's end. Run in the container the root image is put
/// together in (zbuild/root.zig, `alpine.container`), as this processor, whatever the
/// build machine's is: the package's file is one processor's.
pub const tools = struct {
    pub const package: apk.Package = .{ .name = "exfatprogs", .version = "1.2.6-r0", .repository = .community, .sha256 = "87a1b0dc134562a1a0bbb552fc812e0e88fb3f38066e0c8ef9bd67f03cddca24" };
    pub const arch = "aarch64";
    pub const platform = "linux/arm64";
};

/// The volume: its size, and what the formatter is told so that nothing of the moment is
/// in it. Its size is a choice: room for a test's files, and small to copy for each run.
pub const volume = struct {
    pub const mib = 31;
    pub const label = "ZLKTR-TEST";
    pub const guid = "00000000-0000-0000-0000-000000000001";
    /// "ZLKT", as the volume's serial number.
    pub const serial = "0x5A4C4B54";
    /// The volume's bytes, as the pinned formatter makes them from the above: made three
    /// times, once by this build and twice by hand seconds apart, with the
    /// same result each time. The tool stops the build when a volume is anything else.
    pub const sha256 = "2ef4d20cf194ef4a013e45f45465639efe99305013dac9313f5aa70088ed6cd6";
};

/// Where the image is installed, under the prefix.
const installed = "stick";
pub const image_name = "stick.img";

/// The exFAT tools' package held to its pin: the file itself, for the formatter's step here
/// and for the runner's checker.
pub fn package(b: *std.Build) std.Build.LazyPath {
    return apk.fetch(b, tools.package, tools.arch);
}

/// The image: the formatter's volume behind a partition table. Zig makes it again only
/// when this description or the package has changed.
pub fn image(b: *std.Build, tools_package: std.Build.LazyPath) std.Build.LazyPath {
    const checkout = std.mem.trimEnd(u8, b.run(&.{ "git", "-C", b.root.root_dir.path orelse ".", "rev-parse", "--path-format=absolute", "--show-toplevel" }), "\n");
    // the checkout is mounted at its own path, read-only, as for the root image: the
    // package lies in this build's cache, inside it
    const script = b.fmt(
        \\fail() {{ echo "stick: $*" >&2; exit 1; }}
        \\case "$1" in /*) package="$1" ;; *) package="$PWD/$1" ;; esac
        \\apk add --quiet --no-network --allow-untrusted "$package" >&2 || fail "the exFAT tools' package does not install"
        \\truncate -s {d}M /volume
        \\mkfs.exfat -q -L {s} -U {s} /volume >&2 || fail "the formatter refused"
        \\tune.exfat -I {s} /volume >/dev/null 2>&1 || fail "the volume's serial number could not be set"
        \\fsck.exfat -n /volume >&2 || fail "the checker does not find the new volume clean"
        \\cat /volume
    , .{ volume.mib, volume.label, volume.guid, volume.serial });
    const format = b.addSystemCommand(&.{
        "docker",                                     "run",          "--rm",
        "--platform",                                 tools.platform, "--volume",
        b.fmt("{s}:{s}:ro", .{ checkout, checkout }), "--workdir",    checkout,
        root.alpine.container,                        "sh",           "-euc",
        script,                                       "sh",
    });
    format.setName("format the stick's volume (Docker)");
    format.addFileArg(tools_package);
    const formatted = format.captureStdOut(.{ .basename = "volume.exfat" });

    const put = b.addRunArtifact(tool(b));
    put.addFileArg(formatted);
    put.addArg(volume.sha256);
    return put.addOutputFileArg(image_name);
}

/// The step `stick`: the image installed, and what it is said.
pub fn steps(b: *std.Build) void {
    const made = image(b, package(b));
    const install = b.addInstallFileWithDir(made, .prefix, installed ++ "/" ++ image_name);
    const describe = b.addRunArtifact(tool(b));
    describe.has_side_effects = true;
    describe.stdio = .inherit;
    describe.addArg("describe");
    describe.addFileArg(made);
    describe.step.dependOn(&install.step);
    b.step("stick", "Make the emulator's stick image (needs Docker; the network for a pinned package not in the store)").dependOn(&describe.step);
}

fn tool(b: *std.Build) *std.Build.Step.Compile {
    return b.addExecutable(.{
        .name = "stick_image",
        .root_module = b.createModule(.{ .root_source_file = b.path("tools/stick_image.zig"), .target = b.graph.host, .optimize = .Debug }),
    });
}

/// The tests of the tool that puts the volume behind its table: run on the machine the
/// build runs on, where the tool runs.
pub fn toolTests(b: *std.Build) *std.Build.Step.Compile {
    return b.addTest(.{
        .name = "stick_image",
        .root_module = b.createModule(.{ .root_source_file = b.path("tools/stick_image.zig"), .target = b.graph.host, .optimize = .Debug }),
    });
}
