//! What the build does with a root outside the containers that make it: a root image
//! (zbuild/root.zig, zbuild/recovery.zig) and the system volume made from the utility one
//! (zbuild/system.zig). The SSH keys' file looked at before it goes in, each image checked
//! and its manifest written, and an image and its manifest copied to the root store.
//!
//!   root_image keys FILE OUT
//!       FILE holds SSH public keys, one a line, at least one, and nothing that is not one:
//!       it is copied to OUT. Otherwise the build stops here, saying what FILE is.
//!
//!   root_image archive STEP CPIO OUT
//!       CPIO is a root's archive in the kernel's newc form, as BusyBox's cpio wrote it in the
//!       container: its entries' inode and device numbers, times, owners and checksums are set
//!       (newc.zig), so that one tree is one archive at every making, and it is compressed
//!       to OUT as gzip, with no time and no name in its header, by the standard library's
//!       deflate at its best level. What is written is read back and held to the archive
//!       before the step ends. What it says begins with STEP.
//!
//!   root_image manifest KIND STEP IMAGE KEYS OUT_DIR INSTALLED CHECKOUT LIMIT CONTAINER
//!                       RELEASE ARCH [--package NAME=VERSION=SHA256]... [--ours=PATH=FILE]...
//!                       [--tool=COMMAND=PATH=PACKAGE]... [--kernel-variant=NAME] [--unpinned]
//!       IMAGE, a root image of the kind KIND (`utility`, `recovery`), is held to what the
//!       kernel and the packaging project take (gzip, no more than LIMIT bytes), and copied
//!       to OUT_DIR, which the build installs as INSTALLED under its prefix, with a
//!       manifest: its kind, its SHA-256 and size, the commit of CHECKOUT it was made from
//!       and whether that had changes not committed, whether Core and the unit's tools were
//!       held to the commits that commit names (not with --unpinned: a trial, which may be
//!       of a fork of either), how many keys it lets in (never the keys), and what it was
//!       made of: the packages, and each file of ours (--ours) with its SHA-256 as it went
//!       in. With --kernel-variant, the kernel store's variant it is
//!       the root of. With --tool, a list of the image's tools, each as it is called
//!       (COMMAND) with its file's PATH in the image and, for one of a package, that
//!       package and its version; an empty PACKAGE is one of ours, and has its file's
//!       SHA-256 and size instead. A tool of a package that is not listed, or of ours with
//!       no --ours at its path, stops the build. What it says begins with STEP, the
//!       build's step.
//!
//!   root_image volume IMAGE ROOT_DIR OUT_DIR INSTALLED CHECKOUT CONTAINER COMPRESSOR
//!                     TOOLS_PACKAGE TOOLS_VERSION [--package NAME=VERSION=SHA256]...
//!                     [--without=PATH]... [--directory=PATH]... [--node=LINE]...
//!       IMAGE is a UBIFS file system made from the root image in ROOT_DIR (which holds that
//!       image's manifest too). Every node of it is checked, and every inode's times and the
//!       UUID are set (ubifs.zig), so that one tree is one image at every making. Its
//!       superblock is held to what the flash layout (zbuild/flash.zig, the module `flash`)
//!       gives the `system` volume and to COMPRESSOR, and its length to the blocks it says
//!       it takes. It is copied to OUT_DIR, which the build installs as INSTALLED under its
//!       prefix, with a manifest: its SHA-256 and size, its UUID, every parameter it was
//!       made with, the layout it was made for, the commit of CHECKOUT, how the root's tree
//!       was changed for it (the --without and --directory arguments, and the device table's
//!       lines, --node), and the manifest of the root it was made from.
//!
//!   root_image publish FROM_DIR IMAGE_NAME STORE
//!       The image named IMAGE_NAME and the manifest in FROM_DIR, copied to STORE/<key>/,
//!       the key being the image's SHA-256. A key that is already there is left as it is;
//!       one that holds anything but that image is refused. What a key holds is told by the
//!       `kind` in its manifest.
//!
//! Each says what it did in a line or two on standard error, with the path, the size and
//! the SHA-256. A key's text is never written anywhere but into OUT.
const std = @import("std");
const flash = @import("flash");
const ubifs = @import("ubifs.zig");
const newc = @import("newc.zig");
const Io = std.Io;
const Sha256 = std.crypto.hash.sha2.Sha256;

/// The utility root image's name, under the prefix and in a store. A system volume's is
/// the name the build gives its file.
const image_name = "initramfs.cpio.gz";
const manifest_name = "manifest.json";

/// How a gzip stream made by deflate begins.
const gzip_magic = [_]u8{ 0x1f, 0x8b, 0x08 };

/// How a public key's line begins: its type. A line that begins with options is a key
/// with a restriction, which nothing here has a use for, and is refused with the rest.
const key_types = [_][]const u8{ "ssh-", "ecdsa-", "sk-" };

pub fn main(init: std.process.Init) !u8 {
    const arena = init.arena.allocator();
    const io = init.io;
    const args = try init.minimal.args.toSlice(arena);
    if (args.len < 2) return usage();
    if (std.mem.eql(u8, args[1], "keys") and args.len == 4) return keys(arena, io, args[2], args[3]);
    if (std.mem.eql(u8, args[1], "archive") and args.len == 5) return archive(arena, io, args[2], args[3], args[4]);
    if (std.mem.eql(u8, args[1], "manifest") and args.len >= 13) return manifest(arena, io, args[2..]);
    if (std.mem.eql(u8, args[1], "volume") and args.len >= 11) return volume(arena, io, args[2..]);
    if (std.mem.eql(u8, args[1], "publish") and args.len == 5) return publish(arena, io, args[2], args[3], args[4]);
    return usage();
}

fn usage() u8 {
    std.debug.print("root_image: keys FILE OUT | archive STEP CPIO OUT | manifest KIND STEP IMAGE KEYS OUT_DIR INSTALLED CHECKOUT LIMIT CONTAINER RELEASE ARCH ... | volume IMAGE ROOT_DIR OUT_DIR INSTALLED CHECKOUT CONTAINER COMPRESSOR TOOLS_PACKAGE TOOLS_VERSION ... | publish FROM_DIR IMAGE_NAME STORE\n", .{});
    return 2;
}

/// How many public keys `text` holds, or why it is not a file of public keys.
fn countKeys(text: []const u8) error{ PrivateKey, NotAKey, NoKey }!usize {
    if (std.mem.indexOf(u8, text, "PRIVATE KEY") != null) return error.PrivateKey;
    var count: usize = 0;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |whole| {
        const line = std.mem.trim(u8, whole, " \t\r");
        if (line.len == 0 or line[0] == '#') continue;
        const is_key = for (key_types) |kind| {
            if (std.mem.startsWith(u8, line, kind)) break true;
        } else false;
        // a type, a space, and the key itself
        if (!is_key or std.mem.indexOfScalar(u8, line, ' ') == null) return error.NotAKey;
        count += 1;
    }
    return if (count == 0) error.NoKey else count;
}

fn keys(arena: std.mem.Allocator, io: Io, from: []const u8, to: []const u8) !u8 {
    const cwd = Io.Dir.cwd();
    const text = cwd.readFileAlloc(io, from, arena, .limited(1024 * 1024)) catch |e| {
        std.debug.print("root: no SSH public keys at {s} ({t}). A utility root is logged in to by key alone, so there is no image without one: put the public keys there, one a line, or name their file with -Droot-keys=PATH\n", .{ from, e });
        return 1;
    };
    const count = countKeys(text) catch |e| {
        std.debug.print("root: {s} is not a file of SSH public keys: {s}\n", .{ from, switch (e) {
            error.PrivateKey => "it holds a private key, which never goes into an image",
            error.NotAKey => "a line of it is not a public key (its type, a space, the key)",
            error.NoKey => "it holds no key",
        } });
        return 1;
    };
    try put(arena, io, to, text);
    std.debug.print("root: {d} SSH public key{s} from {s}\n", .{ count, if (count == 1) "" else "s", from });
    return 0;
}

fn hex(arena: std.mem.Allocator, bytes: []const u8) ![]const u8 {
    var digest: [Sha256.digest_length]u8 = undefined;
    Sha256.hash(bytes, &digest, .{});
    return std.fmt.allocPrint(arena, "{x}", .{&digest});
}

/// `data` as the file at `path`, which is left alone when it holds exactly that already.
/// These subcommands run at every build and write into the same place each time; a file
/// written again, with the same bytes, is to Zig's cache a changed input of the step that
/// takes it, and the container after it would run at every build and make another image.
fn put(arena: std.mem.Allocator, io: Io, path: []const u8, data: []const u8) !void {
    const cwd = Io.Dir.cwd();
    if (cwd.readFileAlloc(io, path, arena, .limited(data.len + 1))) |there| {
        if (std.mem.eql(u8, there, data)) return;
    } else |_| {}
    try cwd.writeFile(io, .{ .sub_path = path, .data = data });
}

/// The first line of what a git command says of `checkout`, or null when it fails.
fn git(arena: std.mem.Allocator, io: Io, checkout: []const u8, what: []const []const u8) ?[]const u8 {
    const argv = std.mem.concat(arena, []const u8, &.{ &.{ "git", "-C", checkout }, what }) catch return null;
    const got = std.process.run(arena, io, .{ .argv = argv }) catch return null;
    if (got.term != .exited or got.term.exited != 0) return null;
    return std.mem.trim(u8, got.stdout, " \n");
}

fn archive(arena: std.mem.Allocator, io: Io, step: []const u8, from: []const u8, to: []const u8) !u8 {
    const cwd = Io.Dir.cwd();
    const cpio = try cwd.readFileAlloc(io, from, arena, .unlimited);
    const entries = newc.normalize(arena, cpio) catch |e| {
        std.debug.print("{s}: the container's archive is not a whole newc archive ({t}): {d} bytes\n", .{ step, e, cpio.len });
        return 1;
    };
    const gzip = try compress(arena, cpio);
    // read back: what the kernel unpacks is the archive, byte for byte
    if (!std.mem.eql(u8, try decompress(arena, gzip), cpio)) {
        std.debug.print("{s}: the compressed archive does not read back as the archive\n", .{step});
        return 1;
    }
    if (entries == 0) {
        std.debug.print("{s}: the container's archive holds nothing\n", .{step});
        return 1;
    }
    // nothing is said when all is well: the build takes a word on standard error for a failure
    try cwd.writeFile(io, .{ .sub_path = to, .data = gzip });
    return 0;
}

/// `data` as a gzip stream: the header the standard library writes holds no time, no name
/// and no flag, so the same data is the same stream.
fn compress(arena: std.mem.Allocator, data: []const u8) ![]u8 {
    // the compressor writes into what the writer holds, so it holds something from the start
    var out: Io.Writer.Allocating = try .initCapacity(arena, 64 * 1024);
    const window = try arena.alloc(u8, std.compress.flate.max_window_len);
    var deflate: std.compress.flate.Compress = try .init(&out.writer, window, .gzip, .best);
    try deflate.writer.writeAll(data);
    try deflate.finish();
    return out.written();
}

fn decompress(arena: std.mem.Allocator, gzip: []const u8) ![]u8 {
    var input: Io.Reader = .fixed(gzip);
    const window = try arena.alloc(u8, std.compress.flate.max_window_len);
    var inflate: std.compress.flate.Decompress = .init(&input, .gzip, window);
    return inflate.reader.allocRemaining(arena, .unlimited);
}

/// What a root image was made of, as the build's description says it in the arguments
/// after the positional ones.
const MadeOf = struct {
    packages: []const Package,
    ours: []const Ours,
    tools: []const Tool,
    kernel_variant: ?[]const u8,
    /// Whether the build held Core and the unit's tools to build.zig.zon's commits.
    pinned: bool,

    const Package = struct { name: []const u8, version: []const u8, sha256: []const u8 };
    /// A file of ours: its path in the image, from the image's root, and the file it was.
    const Ours = struct { path: []const u8, file: []const u8 };
    /// A tool as it is called, its file's path in the image, and its package's name; an
    /// empty name is one of ours.
    const Tool = struct { command: []const u8, path: []const u8, package: []const u8 };

    /// `--package NAME=VERSION=SHA256`, `--ours=PATH=FILE`, `--tool=COMMAND=PATH=PACKAGE`
    /// `--kernel-variant=NAME` and `--unpinned`, in any order. Anything else is not read.
    fn read(arena: std.mem.Allocator, args: []const []const u8) error{ NotRead, OutOfMemory }!MadeOf {
        var packages: std.ArrayList(Package) = .empty;
        var ours: std.ArrayList(Ours) = .empty;
        var tools: std.ArrayList(Tool) = .empty;
        var kernel_variant: ?[]const u8 = null;
        var pinned = true;
        var i: usize = 0;
        while (i < args.len) : (i += 1) {
            const arg = args[i];
            if (std.mem.eql(u8, arg, "--package")) {
                i += 1;
                if (i == args.len) return error.NotRead;
                var fields = std.mem.splitScalar(u8, args[i], '=');
                const name = fields.next() orelse return error.NotRead;
                const version = fields.next() orelse return error.NotRead;
                const sha256 = fields.next() orelse return error.NotRead;
                if (fields.next() != null) return error.NotRead;
                try packages.append(arena, .{ .name = name, .version = version, .sha256 = sha256 });
            } else if (std.mem.cutPrefix(u8, arg, "--ours=")) |entry| {
                const at = std.mem.indexOfScalar(u8, entry, '=') orelse return error.NotRead;
                try ours.append(arena, .{ .path = entry[0..at], .file = entry[at + 1 ..] });
            } else if (std.mem.cutPrefix(u8, arg, "--tool=")) |entry| {
                var fields = std.mem.splitScalar(u8, entry, '=');
                const command = fields.next() orelse return error.NotRead;
                const path = fields.next() orelse return error.NotRead;
                const package = fields.next() orelse return error.NotRead;
                if (fields.next() != null or command.len == 0 or path.len == 0) return error.NotRead;
                try tools.append(arena, .{ .command = command, .path = path, .package = package });
            } else if (std.mem.cutPrefix(u8, arg, "--kernel-variant=")) |name| {
                if (name.len == 0 or kernel_variant != null) return error.NotRead;
                kernel_variant = name;
            } else if (std.mem.eql(u8, arg, "--unpinned")) {
                pinned = false;
            } else return error.NotRead;
        }
        return .{ .packages = packages.items, .ours = ours.items, .tools = tools.items, .kernel_variant = kernel_variant, .pinned = pinned };
    }

    /// The version of the package named `name`, or null when the image has none of that name.
    fn versionOf(made: MadeOf, name: []const u8) ?[]const u8 {
        for (made.packages) |package| if (std.mem.eql(u8, package.name, name)) return package.version;
        return null;
    }

    /// The file of ours that went in at `path`, or null when none did.
    fn oursAt(made: MadeOf, path: []const u8) ?[]const u8 {
        for (made.ours) |entry| if (std.mem.eql(u8, entry.path, path)) return entry.file;
        return null;
    }
};

fn manifest(arena: std.mem.Allocator, io: Io, args: []const []const u8) !u8 {
    const cwd = Io.Dir.cwd();
    const kind = args[0];
    const step = args[1];
    const image_path = args[2];
    const out_dir = args[4];
    const installed = args[5];
    const checkout = args[6];
    const limit = try std.fmt.parseInt(u64, args[7], 10);
    const made = MadeOf.read(arena, args[11..]) catch |e| switch (e) {
        error.OutOfMemory => return e,
        error.NotRead => return usage(),
    };

    const image = try cwd.readFileAlloc(io, image_path, arena, .unlimited);
    if (image.len < gzip_magic.len or !std.mem.eql(u8, image[0..gzip_magic.len], &gzip_magic)) {
        std.debug.print("{s}: the image is not a gzip stream: the container wrote {d} bytes that begin otherwise\n", .{ step, image.len });
        return 1;
    }
    if (image.len > limit) {
        std.debug.print("{s}: the image is {d} bytes, and a root may be no more than {d}\n", .{ step, image.len, limit });
        return 1;
    }
    const count = countKeys(try cwd.readFileAlloc(io, args[3], arena, .unlimited)) catch 0;
    const commit = git(arena, io, checkout, &.{ "rev-parse", "HEAD" }) orelse {
        std.debug.print("{s}: git does not say what commit {s} is at\n", .{ step, checkout });
        return 1;
    };
    const changes = git(arena, io, checkout, &.{ "status", "--porcelain" }) orelse "?";
    const sha = try hex(arena, image);

    var text: Io.Writer.Allocating = .init(arena);
    const w = &text.writer;
    try w.print("{{\n  \"image\": \"{s}\",\n  \"sha256\": \"{s}\",\n  \"bytes\": {d},\n  \"limit_bytes\": {d},\n", .{ image_name, sha, image.len, limit });
    try w.print("  \"kind\": \"{s}\",\n", .{kind});
    if (made.kernel_variant) |variant| try w.print("  \"kernel_variant\": \"{s}\",\n", .{variant});
    try w.print("  \"format\": \"newc cpio, gzip\",\n  \"target\": \"arm-linux-musleabihf, cortex-a9\",\n", .{});
    try w.print("  \"commit\": \"{s}\",\n  \"uncommitted_changes\": {},\n  \"pinned\": {},\n  \"authorized_keys\": {d},\n", .{ commit, changes.len != 0, made.pinned, count });
    try w.print("  \"userland\": {{\n    \"container\": \"{s}\",\n    \"alpine\": \"{s}\",\n    \"arch\": \"{s}\",\n    \"packages\": [", .{ args[8], args[9], args[10] });
    for (made.packages, 0..) |package, n| {
        try w.print("{s}\n      {{ \"name\": \"{s}\", \"version\": \"{s}\", \"sha256\": \"{s}\" }}", .{ if (n == 0) "" else ",", package.name, package.version, package.sha256 });
    }
    try w.print("\n    ]\n  }},\n  \"ours\": [", .{});
    for (made.ours, 0..) |entry, n| {
        const bytes = try cwd.readFileAlloc(io, entry.file, arena, .unlimited);
        try w.print("{s}\n    {{ \"path\": \"/{s}\", \"sha256\": \"{s}\", \"bytes\": {d} }}", .{ if (n == 0) "" else ",", entry.path, try hex(arena, bytes), bytes.len });
    }
    try w.print("\n  ]", .{});
    if (made.tools.len != 0) {
        try w.print(",\n  \"tools\": [", .{});
        for (made.tools, 0..) |tool, n| {
            try w.print("{s}\n    {{ \"command\": \"{s}\", \"path\": \"/{s}\", ", .{ if (n == 0) "" else ",", tool.command, tool.path });
            if (tool.package.len != 0) {
                const version = made.versionOf(tool.package) orelse {
                    std.debug.print("{s}: the tool {s} is said to be of the package {s}, which is not one of the image's\n", .{ step, tool.command, tool.package });
                    return 1;
                };
                try w.print("\"package\": \"{s}\", \"version\": \"{s}\" }}", .{ tool.package, version });
            } else {
                const file = made.oursAt(tool.path) orelse {
                    std.debug.print("{s}: the tool {s} is said to be ours, and nothing of ours went in at /{s}\n", .{ step, tool.command, tool.path });
                    return 1;
                };
                const bytes = try cwd.readFileAlloc(io, file, arena, .unlimited);
                try w.print("\"sha256\": \"{s}\", \"bytes\": {d} }}", .{ try hex(arena, bytes), bytes.len });
            }
        }
        try w.print("\n  ]", .{});
    }
    try w.print("\n}}\n", .{});

    try cwd.createDirPath(io, out_dir);
    try put(arena, io, try std.fs.path.join(arena, &.{ out_dir, image_name }), image);
    try put(arena, io, try std.fs.path.join(arena, &.{ out_dir, manifest_name }), text.written());
    std.debug.print("{s}: {s}/{s} under the prefix (zig-out/ unless --prefix says otherwise)\n{s}: the {s} root image, {d} bytes ({d} KiB of the {d} MiB a root may be), sha256 {s}\n{s}: commit {s}{s}{s}; it lets in {d} SSH public key{s}; its manifest is {s} beside it\n", .{
        step, installed, image_name, step,                                                                 kind,                                                                 image.len, image.len / 1024,            limit / (1024 * 1024),
        sha,  step,      commit,     if (changes.len != 0) " with changes that are not committed" else "", if (made.pinned) "" else ", Core and the tools not held to its pins", count,     if (count == 1) "" else "s", manifest_name,
    });
    return 0;
}

/// How the UUID is made, as the manifest says it.
const uuid_from = "the first 16 bytes of the SHA-256 of the image with every inode's times and the UUID 0, as a UUID of version 8";

/// The arguments that begin with `prefix`, as a JSON list of strings, each with `before`
/// put in front of it.
fn listed(w: *Io.Writer, args: []const []const u8, prefix: []const u8, before: []const u8) !void {
    try w.writeAll("[");
    var first = true;
    for (args) |arg| {
        const value = std.mem.cutPrefix(u8, arg, prefix) orelse continue;
        try w.print("{s} \"{s}{s}\"", .{ if (first) "" else ",", before, value });
        first = false;
    }
    try w.writeAll(if (first) "]" else " ]");
}

fn volume(arena: std.mem.Allocator, io: Io, args: []const []const u8) !u8 {
    const cwd = Io.Dir.cwd();
    const image_path = args[0];
    const root_dir = args[1];
    const out_dir = args[2];
    const installed = args[3];
    const checkout = args[4];
    const compressor = args[6];
    const rest = args[9..];
    const name = std.fs.path.basename(image_path);
    const asked = flash.system_ubifs;

    const image = try cwd.readFileAlloc(io, image_path, arena, .unlimited);
    // what mkfs.ubifs took from the moment it ran set, every node checked before and after
    const walked = ubifs.normalize(image) catch |e| {
        std.debug.print("system-volume: the image is not a UBIFS file system whose times and UUID can be set: the container wrote {d} bytes, and they are refused ({t})\n", .{ image.len, e });
        return 1;
    };
    const again = ubifs.check(image) catch |e| {
        std.debug.print("system-volume: the image's times and UUID were set, and its nodes are not sound after it ({t})\n", .{e});
        return 1;
    };
    if (!std.meta.eql(again, walked)) {
        std.debug.print("system-volume: the image's times and UUID were set, and its nodes are not what they were: {d} nodes and {d} inodes, from {d} and {d}\n", .{ again.nodes, again.inodes, walked.nodes, walked.inodes });
        return 1;
    }
    const says = ubifs.Superblock.read(image) catch |e| {
        std.debug.print("system-volume: the image is not a UBIFS file system: the container wrote {d} bytes, and their superblock is refused ({t})\n", .{ image.len, e });
        return 1;
    };
    // what the file system says of itself is what the layout gives the volume
    const said_compressor = std.enums.tagName(ubifs.Compressor, says.compressor) orelse "one this tool has no name for";
    if (says.min_io_unit_bytes != asked.min_io_unit_bytes or says.logical_erase_block_bytes != asked.logical_erase_block_bytes or
        says.max_logical_erase_blocks != asked.max_logical_erase_blocks or !std.mem.eql(u8, said_compressor, compressor))
    {
        std.debug.print("system-volume: the image is not made for the {s} volume: it says {d}-byte I/O, {d}-byte blocks, at most {d} of them, compressed by {s}; asked for were {d}, {d}, {d} and {s}\n", .{
            flash.system.name,       says.min_io_unit_bytes,          says.logical_erase_block_bytes, says.max_logical_erase_blocks, said_compressor,
            asked.min_io_unit_bytes, asked.logical_erase_block_bytes, asked.max_logical_erase_blocks, compressor,
        });
        return 1;
    }
    if (image.len != @as(u64, says.logical_erase_blocks) * says.logical_erase_block_bytes or says.logical_erase_blocks > says.max_logical_erase_blocks) {
        std.debug.print("system-volume: the image is {d} bytes, and says it takes {d} blocks of {d} bytes, of the {d} it may\n", .{ image.len, says.logical_erase_blocks, says.logical_erase_block_bytes, says.max_logical_erase_blocks });
        return 1;
    }

    // the root it was made from: the image, and the manifest that is that image's
    const root_image = try cwd.readFileAlloc(io, try std.fs.path.join(arena, &.{ root_dir, image_name }), arena, .unlimited);
    const root_described = std.mem.trim(u8, try cwd.readFileAlloc(io, try std.fs.path.join(arena, &.{ root_dir, manifest_name }), arena, .unlimited), " \n");
    const root_sha = try hex(arena, root_image);
    if (std.mem.indexOf(u8, root_described, root_sha) == null) {
        std.debug.print("system-volume: the manifest in {s} is not of the root image beside it (sha256 {s})\n", .{ root_dir, root_sha });
        return 1;
    }
    const commit = git(arena, io, checkout, &.{ "rev-parse", "HEAD" }) orelse {
        std.debug.print("system-volume: git does not say what commit {s} is at\n", .{checkout});
        return 1;
    };
    const changes = git(arena, io, checkout, &.{ "status", "--porcelain" }) orelse "?";
    const sha = try hex(arena, image);
    const uuid = says.uuidText();

    var text: Io.Writer.Allocating = .init(arena);
    const w = &text.writer;
    try w.print("{{\n  \"image\": \"{s}\",\n  \"sha256\": \"{s}\",\n  \"bytes\": {d},\n  \"limit_bytes\": {d},\n", .{ name, sha, image.len, asked.maxImageBytes() });
    try w.print("  \"kind\": \"system-volume\",\n  \"format\": \"UBIFS, {s}\",\n", .{compressor});
    try w.print("  \"commit\": \"{s}\",\n  \"uncommitted_changes\": {},\n", .{ commit, changes.len != 0 });
    try w.print("  \"reproducible\": true,\n  \"uuid\": \"{s}\",\n  \"uuid_from\": \"{s}\",\n  \"nodes\": {d},\n  \"inodes\": {d},\n", .{ &uuid, uuid_from, walked.nodes, walked.inodes });
    try w.print("  \"layout\": {{\n    \"source\": \"xz-linux, xz/docs/kernel/notes/flash-root.md\",\n    \"page_bytes\": {d},\n    \"erase_block_bytes\": {d},\n", .{ flash.nand.page_bytes, flash.nand.erase_block_bytes });
    try w.print("    \"partition\": {{ \"name\": \"{s}\", \"start_bytes\": {d}, \"end_bytes\": {d} }},\n    \"volumes\": [", .{ flash.ubi.name, flash.ubi.start_bytes, flash.ubi.end_bytes });
    for (flash.volumes, 0..) |v, n| {
        try w.print("{s}\n      {{ \"name\": \"{s}\", \"bytes\": ", .{ if (n == 0) "" else ",", v.name });
        if (v.bytes) |bytes| try w.print("{d} }}", .{bytes}) else try w.writeAll("null }");
    }
    try w.print("\n    ],\n    \"volume\": \"{s}\"\n  }},\n", .{flash.system.name});
    try w.print("  \"mkfs\": {{\n    \"program\": \"mkfs.ubifs\",\n    \"package\": \"{s}\",\n    \"version\": \"{s}\",\n    \"container\": \"{s}\",\n    \"packages\": [", .{ args[7], args[8], args[5] });
    var first = true;
    for (rest, 0..) |arg, n| {
        if (!std.mem.eql(u8, arg, "--package") or n + 1 == rest.len) continue;
        var fields = std.mem.splitScalar(u8, rest[n + 1], '=');
        const package = fields.next() orelse return usage();
        const version = fields.next() orelse return usage();
        const package_sha = fields.next() orelse return usage();
        try w.print("{s}\n      {{ \"name\": \"{s}\", \"version\": \"{s}\", \"sha256\": \"{s}\" }}", .{ if (first) "" else ",", package, version, package_sha });
        first = false;
    }
    try w.print("\n    ],\n    \"min_io_unit_bytes\": {d},\n    \"logical_erase_block_bytes\": {d},\n    \"max_logical_erase_blocks\": {d},\n    \"compressor\": \"{s}\",\n    \"device_table\": ", .{ asked.min_io_unit_bytes, asked.logical_erase_block_bytes, asked.max_logical_erase_blocks, compressor });
    try listed(w, rest, "--node=", "");
    // the root's tree, as it was changed before the file system was made of it; the device
    // table above adds its nodes
    try w.print("\n  }},\n  \"logical_erase_blocks\": {d},\n  \"tree\": {{\n    \"without\": ", .{says.logical_erase_blocks});
    try listed(w, rest, "--without=", "/");
    try w.writeAll(",\n    \"directories_added\": ");
    try listed(w, rest, "--directory=", "/");
    try w.writeAll("\n  },\n  \"root\": ");
    // the root's manifest, whole, two spaces further in
    var lines = std.mem.splitScalar(u8, root_described, '\n');
    try w.writeAll(lines.first());
    while (lines.next()) |line| try w.print("\n  {s}", .{line});
    try w.writeAll("\n}\n");

    try cwd.createDirPath(io, out_dir);
    try put(arena, io, try std.fs.path.join(arena, &.{ out_dir, name }), image);
    try put(arena, io, try std.fs.path.join(arena, &.{ out_dir, manifest_name }), text.written());
    std.debug.print("system-volume: {s}/{s} under the prefix (zig-out/ unless --prefix says otherwise)\nsystem-volume: {d} bytes ({d} logical erase blocks of the {d} the {s} volume gives it), sha256 {s}\nsystem-volume: commit {s}{s}; made from the root image with sha256 {s}; its manifest is {s} beside it\nsystem-volume: {d} nodes checked; {d} inodes' times set to 0 and the UUID made from the image ({s}), so one root is one volume\n", .{
        installed,                                                            name,     image.len,     says.logical_erase_blocks, asked.max_logical_erase_blocks, flash.system.name, sha, commit,
        if (changes.len != 0) " with changes that are not committed" else "", root_sha, manifest_name, walked.nodes,              walked.inodes,                  &uuid,
    });
    return 0;
}

fn publish(arena: std.mem.Allocator, io: Io, from: []const u8, name: []const u8, store: []const u8) !u8 {
    const cwd = Io.Dir.cwd();
    const image = try cwd.readFileAlloc(io, try std.fs.path.join(arena, &.{ from, name }), arena, .unlimited);
    const described = try cwd.readFileAlloc(io, try std.fs.path.join(arena, &.{ from, manifest_name }), arena, .unlimited);
    const key = try hex(arena, image);
    // the manifest is this image's, or nothing is published
    if (std.mem.indexOf(u8, described, key) == null) {
        std.debug.print("root: the manifest in {s} is not of the image beside it (sha256 {s}): nothing is published\n", .{ from, key });
        return 1;
    }
    const dir = try std.fs.path.join(arena, &.{ store, key });
    const image_to = try std.fs.path.join(arena, &.{ dir, name });
    const manifest_to = try std.fs.path.join(arena, &.{ dir, manifest_name });
    if (cwd.access(io, dir, .{})) |_| {
        // a key that is there holds this image and a manifest, or it is not ours to touch
        const there = cwd.readFileAlloc(io, image_to, arena, .unlimited) catch "";
        const there_key = try hex(arena, there);
        if (!std.mem.eql(u8, there_key, key)) {
            std.debug.print("root: {s} is there and does not hold this image (what is there has sha256 {s}): it is not replaced, and nothing is published\n", .{ dir, there_key });
            return 1;
        }
        const there_described = cwd.readFileAlloc(io, manifest_to, arena, .unlimited) catch "";
        if (there_described.len == 0) {
            std.debug.print("root: {s} holds this image and no manifest: it is not completed here, and nothing is published\n", .{dir});
            return 1;
        }
        const same = std.mem.eql(u8, there_described, described);
        std.debug.print("root: already published, and left as it is{s}\nroot: key {s}\nroot: {s}\nroot: sha256 {s}, {d} bytes\n", .{ if (same) "" else " (its manifest there is of an earlier build of the same image)", key, image_to, key, image.len });
        return 0;
    } else |_| {}
    try cwd.createDirPath(io, dir);
    try cwd.writeFile(io, .{ .sub_path = image_to, .data = image });
    try cwd.writeFile(io, .{ .sub_path = manifest_to, .data = described });
    std.debug.print("root: published\nroot: key {s}\nroot: {s}\nroot: sha256 {s}, {d} bytes\n", .{ key, image_to, key, image.len });
    return 0;
}

const testing = std.testing;

test {
    _ = ubifs;
    _ = newc;
    _ = @import("sorted_dirs.zig");
}

test "a gzip stream made here holds no time or name, is the same at every making, and reads back as what was given" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    // made here: bytes that repeat at more than one distance, as an archive of programs does
    var data: [200_000]u8 = undefined;
    for (&data, 0..) |*byte, n| byte.* = @truncate((n % 251) ^ (n / 977));
    const one = try compress(arena, &data);
    // the magic, deflate, no flags, a time of 0, no extra flags, Unix
    try testing.expectEqualSlices(u8, &.{ 0x1f, 0x8b, 0x08, 0, 0, 0, 0, 0, 0, 3 }, one[0..10]);
    try testing.expectEqualSlices(u8, one, try compress(arena, &data));
    try testing.expect(one.len < data.len / 4);
    try testing.expectEqualSlices(u8, &data, try decompress(arena, one));
}

test "a file of public keys is counted by its keys; a comment and an empty line are none" {
    // made here: two keys' lines by their shape, the key itself any text
    try testing.expectEqual(@as(usize, 2), try countKeys("# the bench\nssh-ed25519 AAAAkey one@bench\n\necdsa-sha2-nistp256 AAAAkey\n"));
    try testing.expectEqual(@as(usize, 1), try countKeys("sk-ssh-ed25519@openssh.com AAAAkey"));
}

test "what is not a file of public keys is refused: none, a private key, a line with options or anything else" {
    try testing.expectError(error.NoKey, countKeys(""));
    try testing.expectError(error.NoKey, countKeys("# nobody\n\n"));
    try testing.expectError(error.PrivateKey, countKeys("-----BEGIN OPENSSH PRIVATE KEY-----\nAAAA\n-----END OPENSSH PRIVATE KEY-----\n"));
    try testing.expectError(error.NotAKey, countKeys("command=\"true\" ssh-ed25519 AAAAkey\n"));
    try testing.expectError(error.NotAKey, countKeys("ssh-ed25519\n"));
    try testing.expectError(error.NotAKey, countKeys("ssh-ed25519 AAAAkey\nhello\n"));
}

test "what an image was made of is read from the arguments: its packages, the files of ours, its tools, its kernel's variant and that its pins were not held to" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    // made here: one package, one file of ours, a tool of each, and a tool called by another's name
    const made = try MadeOf.read(arena_state.allocator(), &.{
        "--package",                                 "flash-tools=2.2.1-r0=abc1",
        "--ours=sbin/writer=/cache/o/writer",        "--tool=writer=sbin/writer=",
        "--tool=eraser=usr/sbin/eraser=flash-tools", "--tool=box dump=bin/box=flash-tools",
        "--kernel-variant=recovery",                 "--unpinned",
    });
    try testing.expect(!made.pinned);
    try testing.expectEqual(@as(usize, 1), made.packages.len);
    try testing.expectEqualStrings("abc1", made.packages[0].sha256);
    try testing.expectEqualStrings("2.2.1-r0", made.versionOf("flash-tools").?);
    try testing.expectEqual(@as(?[]const u8, null), made.versionOf("flash"));
    try testing.expectEqualStrings("/cache/o/writer", made.oursAt("sbin/writer").?);
    try testing.expectEqual(@as(?[]const u8, null), made.oursAt("usr/sbin/eraser"));
    try testing.expectEqual(@as(usize, 3), made.tools.len);
    try testing.expectEqualStrings("", made.tools[0].package);
    try testing.expectEqualStrings("box dump", made.tools[2].command);
    try testing.expectEqualStrings("bin/box", made.tools[2].path);
    try testing.expectEqualStrings("recovery", made.kernel_variant.?);
    // an image with no tools and no variant named, its pins held to: the utility root's
    const plain = try MadeOf.read(arena_state.allocator(), &.{ "--package", "flash-tools=2.2.1-r0=abc1" });
    try testing.expectEqual(@as(usize, 0), plain.tools.len);
    try testing.expectEqual(@as(?[]const u8, null), plain.kernel_variant);
    try testing.expect(plain.pinned);
}

test "arguments that say nothing whole of what an image was made of are not read" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    // a package with no SHA-256, with a field too many, and with nothing after its word
    try testing.expectError(error.NotRead, MadeOf.read(arena, &.{ "--package", "flash-tools=2.2.1-r0" }));
    try testing.expectError(error.NotRead, MadeOf.read(arena, &.{ "--package", "flash-tools=2.2.1-r0=abc1=more" }));
    try testing.expectError(error.NotRead, MadeOf.read(arena, &.{"--package"}));
    // a file of ours with no file, a tool with no package field, a tool with no name
    try testing.expectError(error.NotRead, MadeOf.read(arena, &.{"--ours=sbin/writer"}));
    try testing.expectError(error.NotRead, MadeOf.read(arena, &.{"--tool=writer=sbin/writer"}));
    try testing.expectError(error.NotRead, MadeOf.read(arena, &.{"--tool==sbin/writer="}));
    // two variants, and a word that is none of these
    try testing.expectError(error.NotRead, MadeOf.read(arena, &.{ "--kernel-variant=recovery", "--kernel-variant=utility" }));
    try testing.expectError(error.NotRead, MadeOf.read(arena, &.{"--verbose"}));
}
