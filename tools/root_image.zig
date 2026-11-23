//! What the build does with a root image outside the container that puts it together
//! (zbuild/root.zig): the SSH keys' file looked at before it goes in, the image checked and
//! its manifest written, and both copied to the root store.
//!
//!   root_image keys FILE OUT
//!       FILE holds SSH public keys, one a line, at least one, and nothing that is not one:
//!       it is copied to OUT. Otherwise the build stops here, saying what FILE is.
//!
//!   root_image manifest IMAGE KEYS OUT_DIR INSTALLED CHECKOUT LIMIT CONTAINER RELEASE ARCH
//!                       [--package NAME=VERSION=SHA256]... [--ours=PATH=FILE]...
//!       IMAGE is held to what the kernel and the packaging project take (gzip, no more than
//!       LIMIT bytes), and copied to OUT_DIR, which the build installs as INSTALLED under
//!       its prefix, with a manifest: its SHA-256 and size, the
//!       commit of CHECKOUT it was made from and whether that had changes not committed,
//!       how many keys it lets in (never the keys), and what it was made of.
//!
//!   root_image publish FROM_DIR STORE
//!       The image and manifest in FROM_DIR, copied to STORE/<key>/, the key being the
//!       image's SHA-256. A key that is already there is left as it is; one that holds
//!       anything but that image is refused.
//!
//! Each says what it did in a line or two on standard error, with the path, the size and
//! the SHA-256. A key's text is never written anywhere but into OUT.
const std = @import("std");
const Io = std.Io;
const Sha256 = std.crypto.hash.sha2.Sha256;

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
    if (std.mem.eql(u8, args[1], "manifest") and args.len >= 11) return manifest(arena, io, args[2..]);
    if (std.mem.eql(u8, args[1], "publish") and args.len == 4) return publish(arena, io, args[2], args[3]);
    return usage();
}

fn usage() u8 {
    std.debug.print("root_image: keys FILE OUT | manifest IMAGE KEYS OUT_DIR INSTALLED CHECKOUT LIMIT CONTAINER RELEASE ARCH ... | publish FROM_DIR STORE\n", .{});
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
    try cwd.writeFile(io, .{ .sub_path = to, .data = text });
    std.debug.print("root: {d} SSH public key{s} from {s}\n", .{ count, if (count == 1) "" else "s", from });
    return 0;
}

fn hex(arena: std.mem.Allocator, bytes: []const u8) ![]const u8 {
    var digest: [Sha256.digest_length]u8 = undefined;
    Sha256.hash(bytes, &digest, .{});
    return std.fmt.allocPrint(arena, "{x}", .{&digest});
}

/// The first line of what a git command says of `checkout`, or null when it fails.
fn git(arena: std.mem.Allocator, io: Io, checkout: []const u8, what: []const []const u8) ?[]const u8 {
    const argv = std.mem.concat(arena, []const u8, &.{ &.{ "git", "-C", checkout }, what }) catch return null;
    const got = std.process.run(arena, io, .{ .argv = argv }) catch return null;
    if (got.term != .exited or got.term.exited != 0) return null;
    return std.mem.trim(u8, got.stdout, " \n");
}

fn manifest(arena: std.mem.Allocator, io: Io, args: []const []const u8) !u8 {
    const cwd = Io.Dir.cwd();
    const image_path = args[0];
    const out_dir = args[2];
    const installed = args[3];
    const checkout = args[4];
    const limit = try std.fmt.parseInt(u64, args[5], 10);

    const image = try cwd.readFileAlloc(io, image_path, arena, .unlimited);
    if (image.len < gzip_magic.len or !std.mem.eql(u8, image[0..gzip_magic.len], &gzip_magic)) {
        std.debug.print("root: the image is not a gzip stream: the container wrote {d} bytes that begin otherwise\n", .{image.len});
        return 1;
    }
    if (image.len > limit) {
        std.debug.print("root: the image is {d} bytes, and a root may be no more than {d}\n", .{ image.len, limit });
        return 1;
    }
    const count = countKeys(try cwd.readFileAlloc(io, args[1], arena, .unlimited)) catch 0;
    const commit = git(arena, io, checkout, &.{ "rev-parse", "HEAD" }) orelse {
        std.debug.print("root: git does not say what commit {s} is at\n", .{checkout});
        return 1;
    };
    const changes = git(arena, io, checkout, &.{ "status", "--porcelain" }) orelse "?";
    const sha = try hex(arena, image);

    var text: Io.Writer.Allocating = .init(arena);
    const w = &text.writer;
    try w.print("{{\n  \"image\": \"{s}\",\n  \"sha256\": \"{s}\",\n  \"bytes\": {d},\n  \"limit_bytes\": {d},\n", .{ image_name, sha, image.len, limit });
    try w.print("  \"kind\": \"utility\",\n  \"format\": \"newc cpio, gzip\",\n  \"target\": \"arm-linux-musleabihf, cortex-a9\",\n", .{});
    try w.print("  \"commit\": \"{s}\",\n  \"uncommitted_changes\": {},\n  \"authorized_keys\": {d},\n", .{ commit, changes.len != 0, count });
    try w.print("  \"userland\": {{\n    \"container\": \"{s}\",\n    \"alpine\": \"{s}\",\n    \"arch\": \"{s}\",\n    \"packages\": [", .{ args[6], args[7], args[8] });
    var first = true;
    for (args[9..]) |arg| {
        if (!std.mem.eql(u8, arg, "--package")) {
            if (std.mem.startsWith(u8, arg, "--ours=")) continue;
            var fields = std.mem.splitScalar(u8, arg, '=');
            const name = fields.next() orelse return usage();
            const version = fields.next() orelse return usage();
            const package_sha = fields.next() orelse return usage();
            try w.print("{s}\n      {{ \"name\": \"{s}\", \"version\": \"{s}\", \"sha256\": \"{s}\" }}", .{ if (first) "" else ",", name, version, package_sha });
            first = false;
        }
    }
    try w.print("\n    ]\n  }},\n  \"ours\": [", .{});
    first = true;
    for (args[9..]) |arg| {
        const entry = std.mem.cutPrefix(u8, arg, "--ours=") orelse continue;
        const at = std.mem.indexOfScalar(u8, entry, '=') orelse return usage();
        const bytes = try cwd.readFileAlloc(io, entry[at + 1 ..], arena, .unlimited);
        try w.print("{s}\n    {{ \"path\": \"/{s}\", \"sha256\": \"{s}\", \"bytes\": {d} }}", .{ if (first) "" else ",", entry[0..at], try hex(arena, bytes), bytes.len });
        first = false;
    }
    try w.print("\n  ]\n}}\n", .{});

    try cwd.createDirPath(io, out_dir);
    try cwd.writeFile(io, .{ .sub_path = try std.fs.path.join(arena, &.{ out_dir, image_name }), .data = image });
    try cwd.writeFile(io, .{ .sub_path = try std.fs.path.join(arena, &.{ out_dir, manifest_name }), .data = text.written() });
    std.debug.print("root: {s}/{s} under the prefix (zig-out/ unless --prefix says otherwise)\nroot: {d} bytes ({d} KiB of the {d} MiB a root may be), sha256 {s}\nroot: commit {s}{s}; it lets in {d} SSH public key{s}; its manifest is {s} beside it\n", .{
        installed,     image_name, image.len,                                                            image.len / 1024, limit / (1024 * 1024),
        sha,           commit,     if (changes.len != 0) " with changes that are not committed" else "", count,            if (count == 1) "" else "s",
        manifest_name,
    });
    return 0;
}

fn publish(arena: std.mem.Allocator, io: Io, from: []const u8, store: []const u8) !u8 {
    const cwd = Io.Dir.cwd();
    const image = try cwd.readFileAlloc(io, try std.fs.path.join(arena, &.{ from, image_name }), arena, .unlimited);
    const described = try cwd.readFileAlloc(io, try std.fs.path.join(arena, &.{ from, manifest_name }), arena, .unlimited);
    const key = try hex(arena, image);
    // the manifest is this image's, or nothing is published
    if (std.mem.indexOf(u8, described, key) == null) {
        std.debug.print("root: the manifest in {s} is not of the image beside it (sha256 {s}): nothing is published\n", .{ from, key });
        return 1;
    }
    const dir = try std.fs.path.join(arena, &.{ store, key });
    const image_to = try std.fs.path.join(arena, &.{ dir, image_name });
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
