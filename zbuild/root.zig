//! The root images: what a kernel boots into from RAM, each one gzip-compressed cpio
//! archive (newc) the kernel takes as its initramfs, on the unit and on the emulator alike.
//! A root image is a description, `Root`: everything in an image is in a list of its
//! description, and nothing gets in another way. This file holds how a description is made
//! into an image, what every root here has, and the utility root's description; the
//! recovery root's is zbuild/recovery.zig.
//!
//!   zig build root           the utility image and its manifest, under the prefix:
//!                            root/utility/initramfs.cpio.gz and root/utility/manifest.json;
//!                            its path, size and SHA-256 are printed, and whose keys it has
//!   zig build root-publish   the same, copied to the root store beside the kernel store,
//!                            <store>/<key>/, where the packaging project reads it; the key
//!                            is the image's own SHA-256, and what a key holds is never
//!                            replaced by something else
//!
//! Neither is part of `zig build` or `zig build test`: the userland comes from Alpine's
//! packages, which are fetched (the network, and Docker), each pinned to a version and to
//! its file's SHA-256. An image is put together in one container (`alpine`, below, on the
//! build machine's own processor: nothing of the deck's is run there), which writes the
//! archive to its standard output. A tool of ours (tools/root_image.zig, `archive`) then
//! sets in it what the archiver took from the container's file system rather than from the
//! tree (each entry's inode and device numbers, its time, its owner) and compresses it, so
//! that one tree is the same bytes at every making, and one key in the root store.
//!
//! What the supervisor's utility plan (src/supervisor/plan.zig) expects at which path, and
//! what the packaging project's tools run over SSH, is why each entry of the utility root
//! is here; the emulator's `root` start (zbuild/emulator.zig) holds a booted image to it.
//!
//! The system volume, the root a release kernel mounts from the unit's flash, is made from
//! the utility image and is described in zbuild/system.zig.
//!
//! SSH is by key only, as root. The keys are a file that is never tracked: by default
//! `.env/authorized_keys` in the main checkout (`.env/` is ignored), or `-Droot-keys=PATH`.
//! Without the file the build stops and says where it looked: there is no image without
//! keys, since nothing could log in to one.
const std = @import("std");
const sibling = @import("sibling.zig");

/// Where the userland comes from: Alpine's packages for 32-bit ARM with hardware floating
/// point (musl), which is what the deck is.
pub const alpine = struct {
    /// The container the image is put together in, by its digest: its `apk`, shell and cpio
    /// are the tools; nothing of it goes into the image.
    pub const container = "alpine@sha256:bc21487101ae47172509130ee1092cc273a831968d64b617776d1f69c81e42ab";
    pub const release = "v3.21";
    pub const arch = "armv7";
    pub const mirror = "https://dl-cdn.alpinelinux.org/alpine";
};

pub const Package = struct {
    name: []const u8,
    version: []const u8,
    repository: enum { main, community },
    /// Of the package's file, `<name>-<version>.apk`.
    sha256: []const u8,
};

/// What of ours goes into an image, from this build: a program it compiled or a file of
/// the tree, at its path in the image.
pub const Ours = struct {
    path: []const u8,
    from: union(enum) { program: *std.Build.Step.Compile, file: std.Build.LazyPath },
};

/// A tool of an image as its manifest names it for whoever calls it over SSH.
pub const Tool = struct {
    /// How it is called: its name, which is on root's path; or BusyBox's own name before a
    /// tool of BusyBox's that has no name of its own in the image.
    command: []const u8,
    /// The file that is run, from the image's root.
    path: []const u8,
    /// The package it is of, one of the image's; null: ours, one of the image's `ours`.
    package: ?[]const u8,
};

/// A root image's description.
pub const Root = struct {
    /// What it is for: its `kind` in its manifest, and its directory under `root/` in the
    /// prefix.
    kind: []const u8,
    /// The step that makes it; `<step>-publish` copies it to the root store. What the
    /// container and the tool say of it begins with this word.
    step: []const u8,
    /// Every package unpacked, the ones the others need among them: the list is whole, and
    /// the build stops when what was unpacked is anything else. Alpine keeps one version of
    /// a package in a release: when it moves on, the file is gone, the build says so, and
    /// the pin moves in the description, by hand.
    packages: []const Package,
    /// What is kept of the packages, as shell patterns from their root: the programs and
    /// the libraries they load. Nothing else of a package is in the image: no package
    /// database, no configuration, no script.
    kept: []const []const u8,
    /// BusyBox's tools that have a name in the image, each at the path BusyBox's own
    /// package gives it, as a link to /bin/busybox. A tool not named here has no name
    /// there; BusyBox still runs it when called by BusyBox's own name with the tool's
    /// after it.
    applets: []const []const u8,
    /// What of ours goes in.
    ours: []const Ours,
    /// The tools its manifest names with each one's path and package; none: the manifest
    /// has no such list.
    tools: []const Tool = &.{},
    /// The kernel store's variant it is the root of, when its manifest says so.
    kernel_variant: ?[]const u8 = null,

    /// Where the image and its manifest are installed, under the prefix.
    fn installed(d: Root, b: *std.Build) []const u8 {
        return b.fmt("root/{s}", .{d.kind});
    }
};

/// The packages every root here has: the shell and the small tools, the SSH server, the
/// next kernel's loader, and what they are linked to.
pub const packages = [_]Package{
    // the shell and every small tool, the DHCP client, zcip and getty
    .{ .name = "busybox", .version = "1.37.0-r15", .repository = .main, .sha256 = "f88c3608ac88fb9b799c55452bad37bfdaacd216fb4f8824f7257083b7448f0d" },
    // the SSH server
    .{ .name = "dropbear", .version = "2024.86-r0", .repository = .main, .sha256 = "538b9246bb39a16cea3141888ce5f1ece22a48b8d0c86d1b6b3c67d30ab1897f" },
    // the next kernel started from this one: the packaging project's `xs load`
    .{ .name = "kexec-tools", .version = "2.0.30-r0", .repository = .community, .sha256 = "d4a6c817a3bfda32fe3d7c06b59ea903d98a2278b025c949c4ea4a1a978eb2ec" },
    // the C library the three are linked to
    .{ .name = "musl", .version = "1.2.5-r12", .repository = .main, .sha256 = "3b2ff8a712447dd12eb067708ced90712aedd194ed05069c43884a4360e4b75f" },
    // dropbear's: the login records' library and what it needs, and zlib (kexec's too)
    .{ .name = "skalibs-libs", .version = "2.14.3.0-r0", .repository = .main, .sha256 = "c7139a130d42a789777ad02dd20129b33a16e46718fb0dd6c6f332bcb3058841" },
    .{ .name = "utmps-libs", .version = "0.1.2.3-r2", .repository = .main, .sha256 = "78d9c9bd45cd9b485df94475e28512e8db4a9ad0a9511b1ad68d169d6a38c667" },
    // kexec's
    .{ .name = "xz-libs", .version = "5.8.5-r0", .repository = .main, .sha256 = "de60a1cb6a6d5d90b8ae5b6da0e918c99b70c0472ca611e4ffbd99e8b17e666a" },
    .{ .name = "zlib", .version = "1.4-r0", .repository = .main, .sha256 = "96e07788380679cc78b24e39cf1128e5ce566cbc0e07cf1ad53e567d91326d70" },
};

/// What is kept of those packages: the three programs, the C library, and the libraries
/// the SSH server and kexec load, each by its own name (zlib, xz's, the login records' and
/// the one that one needs), so that a root with more packages keeps no library it has not
/// named.
pub const kept = [_][]const u8{
    "bin/busybox",
    "usr/sbin/dropbear",
    "usr/sbin/kexec",
    "lib/ld-musl-armhf.so.1",
    "lib/libc.musl-armv7.so.1",
    "usr/lib/libz.so.*",
    "usr/lib/liblzma.so.*",
    "usr/lib/libutmps.so.*",
    "usr/lib/libskarnet.so.*",
};

/// The ends of a run, asked of the supervisor by signal: `reboot` sends PID 1 SIGTERM, an
/// orderly stop and a restart; `poweroff` SIGUSR2, an orderly stop and a power-off
/// (docs/components/supervisor/spec/README.md, "How a run ends").
const run_ends = [_][]const u8{ "sbin/reboot", "sbin/poweroff" };

/// What the supervisor's plan starts: the DHCP client, the link-local address, the serial
/// console's shell.
const plan_runs = [_][]const u8{ "sbin/udhcpc", "sbin/zcip", "sbin/getty", "bin/sh" };

/// What the network's scripts run (image/net/).
const scripts_run = [_][]const u8{"sbin/ip"};

/// What the packaging project's tools run over SSH in any root, by name; with kexec, which
/// is its own program.
const tools_run = [_][]const u8{
    "bin/cat",       "bin/uname",         "usr/bin/readlink", "bin/pidof",    "usr/bin/awk",
    "bin/df",        "usr/bin/sha256sum", "bin/mkdir",        "bin/rm",       "bin/mv",
    "bin/chmod",     "bin/kill",          "bin/ls",           "usr/bin/test", "bin/umount",
    "usr/bin/nohup", "bin/sleep",
};

/// For a person at the shell: the kernel's log, what runs, what is mounted, a file looked
/// at or copied, the network tried.
const at_the_shell = [_][]const u8{
    "bin/dmesg",       "bin/ps",       "bin/mount",   "bin/cp",       "bin/ln",
    "usr/bin/head",    "usr/bin/tail", "usr/bin/top", "usr/bin/free", "usr/bin/find",
    "usr/bin/hexdump", "bin/ping",     "bin/sync",    "bin/touch",
};

/// BusyBox's tools every root here names: what the supervisor's plans start and their
/// scripts run, the ends of a run, what the packaging project's tools run, and what a
/// person at the shell reaches for.
pub const applets = plan_runs ++ scripts_run ++ run_ends ++ tools_run ++ at_the_shell;

/// What the emulator's `root` start asks the utility image with (zbuild/emulator.zig).
const start_asks = [_][]const u8{ "bin/grep", "bin/stat", "bin/date", "usr/bin/tty" };

/// The directories that are there before anything is mounted or written: the supervisor's
/// mounts make their own, so these are the ones a program expects to find. `root` is the
/// one account's home, `etc/dropbear` where the SSH server writes its host keys at the
/// first connection (an image carries none: every boot has its own).
const directories = [_][]const u8{ "dev", "proc", "sys", "run", "tmp", "root", "etc/dropbear" };

/// The supervisor, where the tools look for the first program (`readlink /proc/1/exe`), and
/// the network's scripts, where the plans' services are given them: of ours, what every
/// root here has.
pub fn supervised(b: *std.Build, supervisor: *std.Build.Step.Compile) [3]Ours {
    return .{
        .{ .path = "sbin/supervisor", .from = .{ .program = supervisor } },
        .{ .path = "usr/share/deck/udhcpc.script", .from = .{ .file = b.path("image/net/udhcpc.script") } },
        .{ .path = "usr/share/deck/zcip.script", .from = .{ .file = b.path("image/net/zcip.script") } },
    };
}

/// The utility root: what the deck boots into for development and at the bench. Every
/// root's parts, what the emulator's start asks it with, and the deck program where the
/// supervisor's plan has it.
pub fn utility(b: *std.Build, supervisor: *std.Build.Step.Compile, deck: *std.Build.Step.Compile) Root {
    const every = supervised(b, supervisor);
    return .{
        .kind = "utility",
        .step = "root",
        .packages = &packages,
        .kept = &kept,
        .applets = &(applets ++ start_asks),
        // the two programs, then the scripts: the order its manifest lists them in
        .ours = b.allocator.dupe(Ours, &.{ every[0], .{ .path = "usr/bin/deck", .from = .{ .program = deck } }, every[1], every[2] }) catch @panic("OOM"),
    };
}

/// The kernel's command line has `rdinit=/init`: the supervisor, by a link, so that the
/// first program's file reads as /sbin/supervisor.
const links = [_]struct { path: []const u8, to: []const u8 }{
    .{ .path = ram_init, .to = "/sbin/supervisor" },
};

/// What a kernel runs first of a root in RAM. A root the kernel mounts from the flash has
/// none: there it runs /sbin/supervisor itself (zbuild/system.zig).
pub const ram_init = "init";

/// The one account: root, with no password that can be given (logins are by key, and the
/// serial console's shell asks for none).
const texts = [_]struct { path: []const u8, mode: []const u8, line: []const u8 }{
    .{ .path = "etc/passwd", .mode = "0644", .line = "root:x:0:0:root:/root:/bin/sh" },
    .{ .path = "etc/group", .mode = "0644", .line = "root:x:0:" },
    .{ .path = "etc/shadow", .mode = "0600", .line = "root:*:0:0:99999:7:::" },
};

/// Where the keys go, for the SSH server to read: root's own, and nobody else's to write.
const keys_path = "root/.ssh/authorized_keys";

/// An image's name in a store and under the prefix, and its manifest's.
pub const image_name = "initramfs.cpio.gz";
pub const manifest_name = "manifest.json";

/// The most an image may be, compressed: what the packaging project gives a root.
pub const limit_bytes = 32 * 1024 * 1024;

/// The image of the description `d`, letting in `keys` (the public keys that may log in as
/// root): the archive the container wrote, made the same bytes at every making of the same
/// tree and compressed by the tool (tools/root_image.zig, `archive`). Zig makes it again
/// only when a part, the keys or the description has changed.
pub fn image(b: *std.Build, d: Root, keys: std.Build.LazyPath) std.Build.LazyPath {
    const checkout = std.mem.trimEnd(u8, b.run(&.{ "git", "-C", b.root.root_dir.path orelse ".", "rev-parse", "--path-format=absolute", "--show-toplevel" }), "\n");
    // the checkout is mounted at its own path, read-only: what this build made lies in its
    // cache, inside it, and has the same path in the container as outside
    const container = b.addSystemCommand(&.{
        "docker",   "run",                                        "--rm",
        "--volume", b.fmt("{s}:{s}:ro", .{ checkout, checkout }), "--workdir",
        checkout,   alpine.container,                             "sh",
        "-euc",     script(b, d),                                 "sh",
    });
    container.setName(b.fmt("put the {s} root image together (Docker)", .{d.kind}));
    for (d.ours) |entry| switch (entry.from) {
        .program => |program| container.addArtifactArg(program),
        .file => |file| container.addFileArg(file),
    };
    container.addFileArg(keys);
    const archive = container.captureStdOut(.{ .basename = "initramfs.cpio" });

    const set = b.addRunArtifact(b.addExecutable(.{ .name = "root_image", .root_module = toolModule(b) }));
    set.setName(b.fmt("set and compress the {s} root image's archive", .{d.kind}));
    set.addArgs(&.{ "archive", d.step });
    set.addFileArg(archive);
    return set.addOutputFileArg(image_name);
}

/// What the steps of every root with the owner's keys share: the tool that checks an
/// image, writes its manifest and publishes it (tools/root_image.zig), the owner's keys
/// once looked at, and the root store.
pub const Owner = struct {
    tool: *std.Build.Step.Compile,
    /// The keys' file, held to be public keys and nothing else.
    keys: std.Build.LazyPath,
    /// The root store, where a publishing step puts an image.
    store: []const u8,
};

/// The owner's keys and the store, from the build's options, asked once a build.
pub fn owner(b: *std.Build) Owner {
    const tool = b.addExecutable(.{ .name = "root_image", .root_module = toolModule(b) });
    const keys_file = b.option([]const u8, "root-keys", "The SSH public keys a root image lets in as root (default: .env/authorized_keys in the main checkout)") orelse
        b.pathJoin(&.{ sibling.mainCheckout(b), ".env", "authorized_keys" });
    const store = b.option([]const u8, "root-store", "Where a root's publishing step puts an image (default: build/root beside the projects' directory)") orelse
        b.pathJoin(&.{ std.fs.path.dirname(sibling.directory(b)) orelse ".", "build", "root" });

    // the keys, looked at every time: the file is outside what Zig watches, and may be gone
    const keys = b.addRunArtifact(tool);
    keys.has_side_effects = true;
    keys.addArgs(&.{ "keys", keys_file });
    return .{ .tool = tool, .keys = keys.addOutputFileArg("authorized_keys"), .store = store };
}

/// An image with the owner's keys, as its steps made it: what the system volume is made
/// from (zbuild/system.zig).
pub const Made = struct {
    /// The tool that checked it, wrote its manifest and publishes (tools/root_image.zig).
    tool: *std.Build.Step.Compile,
    /// The directory holding the image and its manifest, by their names.
    described: std.Build.LazyPath,
    /// The root store, where a publishing step puts an image.
    store: []const u8,
};

/// The description's two steps, `<step>` and `<step>-publish`, for its image with the
/// owner's keys.
pub fn steps(b: *std.Build, with: Owner, d: Root) Made {
    const made = image(b, d, with.keys);

    // the manifest, written every time: it names the commit, which is not an input of the image
    const manifest = b.addRunArtifact(with.tool);
    manifest.has_side_effects = true;
    manifest.stdio = .inherit;
    manifest.addArgs(&.{ "manifest", d.kind, d.step });
    manifest.addFileArg(made);
    manifest.addFileArg(with.keys);
    const out = manifest.addOutputDirectoryArg(d.kind);
    manifest.addArgs(&.{ d.installed(b), b.root.root_dir.path orelse ".", b.fmt("{d}", .{limit_bytes}), alpine.container, alpine.release, alpine.arch });
    for (d.packages) |p| manifest.addArgs(&.{ "--package", b.fmt("{s}={s}={s}", .{ p.name, p.version, p.sha256 }) });
    for (d.ours) |entry| switch (entry.from) {
        .program => |program| manifest.addPrefixedArtifactArg(b.fmt("--ours={s}=", .{entry.path}), program),
        .file => |file| manifest.addPrefixedFileArg(b.fmt("--ours={s}=", .{entry.path}), file),
    };
    for (d.tools) |t| manifest.addArg(b.fmt("--tool={s}={s}={s}", .{ t.command, t.path, t.package orelse "" }));
    if (d.kernel_variant) |variant| manifest.addArg(b.fmt("--kernel-variant={s}", .{variant}));
    const install = b.addInstallDirectory(.{ .source_dir = out, .install_dir = .prefix, .install_subdir = d.installed(b) });
    b.step(d.step, b.fmt("Make the {s} root image (needs Docker, the network and the SSH keys' file)", .{d.kind})).dependOn(&install.step);

    const publish = b.addRunArtifact(with.tool);
    publish.has_side_effects = true;
    publish.stdio = .inherit;
    publish.addArg("publish");
    publish.addDirectoryArg(out);
    publish.addArgs(&.{ image_name, with.store });
    publish.step.dependOn(&install.step);
    b.step(b.fmt("{s}-publish", .{d.step}), b.fmt("Make the {s} root image and copy it to the root store, under its SHA-256", .{d.kind})).dependOn(&publish.step);
    return .{ .tool = with.tool, .described = out, .store = with.store };
}

/// The tool, over the flash layout's numbers (zbuild/flash.zig), which it holds a system
/// volume to: it runs on the machine the build runs on.
fn toolModule(b: *std.Build) *std.Build.Module {
    return b.createModule(.{
        .root_source_file = b.path("tools/root_image.zig"),
        .target = b.graph.host,
        .optimize = .Debug,
        .imports = &.{.{ .name = "flash", .module = b.createModule(.{ .root_source_file = b.path("zbuild/flash.zig") }) }},
    });
}

/// The tests of the tool that checks the keys and writes the manifests: run on the machine
/// the build runs on, where the tool runs.
pub fn toolTests(b: *std.Build) *std.Build.Step.Compile {
    return b.addTest(.{ .name = "root_image", .root_module = toolModule(b) });
}

/// What the container runs: the description as a shell script. Its arguments are the files
/// of the description's `ours`, in order, and then the keys; the archive, uncompressed, is
/// its standard output and everything it says is on its standard error.
fn script(b: *std.Build, d: Root) []const u8 {
    var text: std.ArrayList(u8) = .empty;
    const add = struct {
        fn add(list: *std.ArrayList(u8), builder: *std.Build, comptime fmt: []const u8, args: anytype) void {
            list.appendSlice(builder.allocator, builder.fmt(fmt ++ "\n", args)) catch @panic("OOM");
        }
    }.add;
    add(&text, b, "set -o pipefail", .{});
    add(&text, b, "fail() {{ echo \"{s}: $*\" >&2; exit 1; }}", .{d.step});
    // the files it is given are named from the checkout, where it starts
    add(&text, b, "for f; do case \"$f\" in /*) ;; *) f=\"$PWD/$f\" ;; esac; set -- \"$@\" \"$f\"; shift; done", .{});
    add(&text, b, "mkdir /apks /packages /image", .{});

    // the packages: each fetched by its name and version, and held to its SHA-256
    add(&text, b, "cd /apks", .{});
    var pinned: std.ArrayList(u8) = .empty;
    for (d.packages) |p| {
        const file = b.fmt("{s}-{s}.apk", .{ p.name, p.version });
        const url = b.fmt("{s}/{s}/{t}/{s}/{s}", .{ alpine.mirror, alpine.release, p.repository, alpine.arch, file });
        add(&text, b, "wget -q -O {s} {s} || fail \"{s} is not at {s}: when Alpine has moved on from that version, the pin in the image's description (zbuild/) moves with it\"", .{ file, url, file, url });
        add(&text, b, "echo \"{s}  {s}\" | sha256sum -c - >/dev/null 2>&1 || fail \"{s} is not the file that is pinned: its SHA-256 is $(sha256sum < {s} | cut -d' ' -f1)\"", .{ p.sha256, file, file, file });
        pinned.appendSlice(b.allocator, b.fmt("{s}-{s} ", .{ p.name, p.version })) catch @panic("OOM");
    }
    // unpacked for the deck's processor without running anything of theirs, and the set
    // that is there held to the list: a package that needs another is not let in unseen
    add(&text, b, "apk add --arch {s} --root /packages --initdb --no-network --no-cache --no-scripts --allow-untrusted /apks/*.apk >/dev/null 2>&1 || fail \"the packages do not unpack together: one needs another that is not pinned\"", .{alpine.arch});
    add(&text, b, "have=$(apk --root /packages info -v 2>/dev/null | sort | tr '\\n' ' ')", .{});
    const sorted = b.allocator.alloc([]const u8, d.packages.len) catch @panic("OOM");
    for (d.packages, sorted) |p, *s| s.* = b.fmt("{s}-{s}", .{ p.name, p.version });
    std.mem.sort([]const u8, sorted, {}, struct {
        fn before(_: void, x: []const u8, y: []const u8) bool {
            return std.mem.lessThan(u8, x, y);
        }
    }.before);
    add(&text, b, "[ \"$have\" = \"{s} \" ] || fail \"unpacked: $have; pinned: {s}\"", .{ std.mem.join(b.allocator, " ", sorted) catch @panic("OOM"), pinned.items });

    // what is kept of them
    add(&text, b, "cd /packages", .{});
    add(&text, b, "for f in {s}; do [ -e \"$f\" ] || fail \"the packages have no $f\"; mkdir -p \"/image/$(dirname \"$f\")\"; cp -a \"$f\" \"/image/$f\"; done", .{std.mem.join(b.allocator, " ", d.kept) catch @panic("OOM")});
    add(&text, b, "cd /image", .{});
    // a name a packaged program has is that program's: BusyBox's tool of the same name is
    // given no link over it, and a description that asks for both is refused
    add(&text, b, "for a in {s}; do grep -qx \"$a\" /packages/etc/busybox-paths.d/busybox || fail \"BusyBox has no tool at $a\"; [ ! -e \"$a\" ] && [ ! -L \"$a\" ] || fail \"$a is in the image already: named twice, or a packaged program's\"; mkdir -p \"$(dirname \"$a\")\"; ln -s /bin/busybox \"$a\"; done", .{std.mem.join(b.allocator, " ", d.applets) catch @panic("OOM")});
    add(&text, b, "mkdir -p {s}", .{std.mem.join(b.allocator, " ", &directories) catch @panic("OOM")});
    add(&text, b, "chmod 0700 root", .{});

    // ours, the links, the account
    for (d.ours, 1..) |entry, n| {
        add(&text, b, "mkdir -p \"$(dirname {s})\"; install -m 0755 \"${{{d}}}\" {s}", .{ entry.path, n, entry.path });
    }
    for (links) |link| add(&text, b, "ln -s {s} {s}", .{ link.to, link.path });
    for (texts) |t| add(&text, b, "echo '{s}' > {s}; chmod {s} {s}", .{ t.line, t.path, t.mode, t.path });
    add(&text, b, "mkdir -m 0700 \"$(dirname {s})\"; install -m 0600 \"${{{d}}}\" {s}", .{ keys_path, d.ours.len + 1, keys_path });

    // the archive: the names in order, and the directory itself left out (the kernel's root
    // is there already). What cpio takes from the container's file system and not from the
    // tree (each entry's inode and device numbers, its time) the tool sets after it, which
    // compresses it too
    add(&text, b, "find . -mindepth 1 | sort | cpio -o -H newc 2>/dev/null", .{});
    return text.items;
}
