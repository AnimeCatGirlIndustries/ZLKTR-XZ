//! Gives the build a pinned Alpine package's file, from the store of pinned files kept on
//! this machine when it is there, and from Alpine's mirror when it is not (zbuild/apk.zig).
//!
//!   apk_store STORE SHA256 URL OUT
//!
//! STORE is the directory the pinned files are kept in, each as `<sha256>.apk`; SHA256 is
//! the file's pin; URL is where Alpine's mirror has it; OUT is where the file is given.
//! A file in the store whose bytes are its name's is given and nothing is fetched. Otherwise
//! the file is fetched from URL, held to its pin, kept in the store under it, and given. A
//! file in the store that is not its name's bytes is said and fetched again over it. A file
//! given from the store is given silently; a fetch, which is the network's, is said in one
//! line.
//!
//! The fetch is curl's, which the build machine and `origin`'s runners have: Zig's own HTTP
//! client fails the mirror's TLS handshake on this machine. The pin, not the connection, is
//! what a file is trusted by.
//!
//! The mirror keeps one version of a package in a release: when Alpine publishes the next,
//! the pinned file is gone from it. What the store holds stays, so a pin once fetched here
//! goes on making its images until the pin moves.
const std = @import("std");
const Io = std.Io;

const Sha256 = std.crypto.hash.sha2.Sha256;

/// The most a package's file may be: the largest pinned is a few megabytes.
const limit_bytes = 64 * 1024 * 1024;

pub fn main(init: std.process.Init) !u8 {
    const arena = init.arena.allocator();
    const io = init.io;
    const args = try init.minimal.args.toSlice(arena);
    if (args.len != 5) return error.Usage;
    const store_path, const pin, const url, const out = .{ args[1], args[2], args[3], args[4] };
    if (pin.len != 64) return error.PinNotASha256;
    const cwd = Io.Dir.cwd();
    const file = std.fs.path.basename(url);
    const name = entry(pin);

    try cwd.createDirPath(io, store_path);
    var store = try cwd.openDir(io, store_path, .{});
    defer store.close(io);

    switch (try fromStore(io, arena, store, pin)) {
        .kept => |bytes| {
            try cwd.writeFile(io, .{ .sub_path = out, .data = bytes });
            return 0;
        },
        .other => |other| std.debug.print("apk: {s}/{s} is not the file of its name (its SHA-256 is {s}): fetched again\n", .{ store_path, &name, &other }),
        .absent => {},
    }

    const fetched = try std.process.run(arena, io, .{
        .argv = &.{ "curl", "--fail", "--silent", "--show-error", "--location", "--retry", "3", url },
        .stdout_limit = .limited(limit_bytes),
    });
    if (!fetched.term.success()) {
        // curl says each try's failure: the last is said
        const said = std.mem.trimEnd(u8, fetched.stderr, "\n");
        const last = said[if (std.mem.findScalarLast(u8, said, '\n')) |at| at + 1 else 0..];
        std.debug.print("apk: {s} is in neither the store nor the mirror ({s}: {s}): when Alpine has moved on from that version and the store never had it, its pin in zbuild/ moves with it\n", .{ file, url, last });
        return 1;
    }
    const have = digest(fetched.stdout);
    if (!std.mem.eql(u8, &have, pin)) {
        std.debug.print("apk: {s} from {s} is not the file that is pinned: its SHA-256 is {s}, the pin {s}. Nothing is kept\n", .{ file, url, &have, pin });
        return 1;
    }
    try keep(io, store, pin, fetched.stdout);
    try cwd.writeFile(io, .{ .sub_path = out, .data = fetched.stdout });
    std.debug.print("apk: {s}: fetched from {s}, kept in the store as {s}/{s}\n", .{ file, url, store_path, &name });
    return 0;
}

/// A pinned file's name in the store.
fn entry(pin: []const u8) [64 + ".apk".len]u8 {
    var name: [64 + ".apk".len]u8 = undefined;
    @memcpy(name[0..64], pin[0..64]);
    @memcpy(name[64..], ".apk");
    return name;
}

fn digest(bytes: []const u8) [64]u8 {
    var d: [Sha256.digest_length]u8 = undefined;
    Sha256.hash(bytes, &d, .{});
    return std.fmt.bytesToHex(d, .lower);
}

const Found = union(enum) {
    /// The file, its bytes its name's.
    kept: []u8,
    /// A file of that name whose bytes are another's: their SHA-256.
    other: [64]u8,
    absent,
};

/// What the store holds under `pin`.
fn fromStore(io: Io, gpa: std.mem.Allocator, store: Io.Dir, pin: []const u8) !Found {
    const bytes = store.readFileAlloc(io, &entry(pin), gpa, .limited(limit_bytes)) catch |err| switch (err) {
        error.FileNotFound => return .absent,
        else => |e| return e,
    };
    const have = digest(bytes);
    if (!std.mem.eql(u8, &have, pin)) {
        gpa.free(bytes);
        return .{ .other = have };
    }
    return .{ .kept = bytes };
}

/// `bytes`, which are the pin's, put in the store under it whole or not at all: a build
/// stopped half way leaves no file a later one would take.
fn keep(io: Io, store: Io.Dir, pin: []const u8, bytes: []const u8) !void {
    const name = entry(pin);
    var atomic = try store.createFileAtomic(io, &name, .{ .replace = true });
    defer atomic.deinit(io);
    try atomic.file.writeStreamingAll(io, bytes);
    try atomic.replace(io);
}

const testing = std.testing;

test "a file kept under its pin is found by it; one under another's pin, or none, is not" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const io = testing.io;
    const bytes = "the package's bytes";
    const pin = digest(bytes);
    try testing.expectEqual(Found.absent, try fromStore(io, testing.allocator, tmp.dir, &pin));

    try keep(io, tmp.dir, &pin, bytes);
    const found = try fromStore(io, testing.allocator, tmp.dir, &pin);
    defer testing.allocator.free(found.kept);
    try testing.expectEqualStrings(bytes, found.kept);

    // a file of the store's whose bytes are not its name's: what it is said, and not given
    const other = digest("other bytes");
    try tmp.dir.writeFile(io, .{ .sub_path = &entry(&other), .data = bytes });
    try testing.expectEqualStrings(&pin, &(try fromStore(io, testing.allocator, tmp.dir, &other)).other);
}
