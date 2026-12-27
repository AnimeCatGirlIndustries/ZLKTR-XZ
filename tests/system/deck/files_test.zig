//! Files through the thread's ring, on a real kernel: each op against files the test makes
//! in a directory of its own, which stands for a drive's root. What a drive adds (a mount,
//! a pull) is the machine tests'.
const std = @import("std");
const os = @import("os");
const deck = @import("deck");

const linux = std.os.linux;
const testing = std.testing;
const files = deck.files;
const Op = files.Op;
const Done = files.Done;

/// Who asked, in these tests: a number.
const Files = files.Files(u8, .{ .flights = 8, .volumes = 2, .open = 4, .peer = .{ .files = 1, .requests = 1, .msize = deck.config.net.msize, .flush_within_ns = std.time.ns_per_s } });
const drive = files.Volume.of(0);
const other = files.Volume.of(1);

/// Long after any test: an op with this deadline is never late.
const never = std.math.maxInt(u64);

/// A directory of the test's own under the root of the machine's tree, which a container
/// and the emulator's machine both let a test write, and the ring to ask it through.
const Bench = struct {
    io: linux.IoUring,
    all: Files,
    dir_path: [64:0]u8,
    dir: i32,

    fn begin(self: *Bench) !void {
        self.io = try linux.IoUring.init(16, 0);
        self.all = .init(&self.io);
        _ = try std.fmt.bufPrintSentinel(&self.dir_path, "/zlktr-files-test-{d}", .{linux.getpid()}, 0);
        const path: [*:0]const u8 = &self.dir_path;
        try testing.expect(!os.sys.failed(linux.mkdir(path, 0o700)));
        self.dir = os.sys.open(path, .{ .ACCMODE = .RDONLY, .DIRECTORY = true }, 0).?;
        self.all.attach(drive, self.dir, 8);
    }

    /// Everything the test left in the directory goes with it.
    fn end(self: *Bench, names: []const [*:0]const u8) void {
        for (names) |name| _ = linux.unlinkat(self.dir, name, 0);
        os.sys.close(self.dir);
        _ = linux.rmdir(@as([*:0]const u8, &self.dir_path));
        self.io.deinit();
    }

    /// A file of the directory holding `bytes`, made by plain calls.
    fn put(self: *Bench, name: [*:0]const u8, bytes: []const u8) !void {
        const rc = linux.openat(self.dir, name, .{ .ACCMODE = .WRONLY, .CREAT = true, .TRUNC = true }, 0o600);
        try testing.expect(!os.sys.failed(rc));
        const fd: i32 = @intCast(rc);
        defer os.sys.close(fd);
        var at: usize = 0;
        while (at < bytes.len) at += os.sys.write(fd, bytes[at..]).wrote;
    }

    /// Hand an op over; it must be taken.
    fn ask(self: *Bench, op: Op, who: u8) !void {
        try testing.expectEqual(Files.Submit.flying, try self.all.submit(op, who, never));
    }

    /// The next result, whoever asked.
    fn next(self: *Bench) !struct { who: u8, done: Done } {
        while (true) {
            var cqes: [16]linux.io_uring_cqe = undefined;
            const n = try os.uring.wait(&self.io, cqes[0..1]);
            for (cqes[0..n]) |cqe| switch (try self.all.completed(cqe)) {
                .other => return error.NotAFilesCompletion,
                .nothing => {},
                .done => |d| return .{ .who = d.who, .done = d.done },
            };
        }
    }

    /// Hand an op over and take its result: with nothing else in flight, it is this op's.
    fn do(self: *Bench, op: Op) !Done {
        try self.ask(op, 0);
        return (try self.next()).done;
    }

    fn open(self: *Bench, path: files.Path, access: files.op.Access) !Done {
        return self.do(.{ .open = .{ .volume = drive, .path = path, .access = access } });
    }
};

/// Bytes that say where they are: byte i is a function of i that no two near places share.
fn pattern(comptime n: usize) [n]u8 {
    @setEvalBranchQuota(n * 4);
    var bytes: [n]u8 = undefined;
    for (&bytes, 0..) |*b, i| b.* = @truncate(i *% 31 +% (i >> 8));
    return bytes;
}

test "a file is opened with its length, read whole, read short only at its end, and closed" {
    var bench: Bench = undefined;
    try bench.begin();
    defer bench.end(&.{"tone.bin"});
    const bytes = pattern(100_000);
    try bench.put("tone.bin", &bytes);

    const opened = (try bench.open("tone.bin", .read)).opened;
    try testing.expectEqual(@as(u64, bytes.len), opened.bytes);
    try testing.expect(opened.version != 0);

    // the whole of it, in one op
    var whole: [100_000]u8 = undefined;
    try testing.expectEqual(Done{ .read = 100_000 }, try bench.do(.{ .read = .{ .file = opened.file, .offset = 0, .into = &whole } }));
    try testing.expectEqualSlices(u8, &bytes, &whole);

    // from a place in it: the bytes of that place
    var some: [4096]u8 = undefined;
    try testing.expectEqual(Done{ .read = 4096 }, try bench.do(.{ .read = .{ .file = opened.file, .offset = 50_001, .into = &some } }));
    try testing.expectEqualSlices(u8, bytes[50_001..][0..4096], &some);

    // across its end: what there is, and no more; past it: nothing
    try testing.expectEqual(Done{ .read = 96 }, try bench.do(.{ .read = .{ .file = opened.file, .offset = 99_904, .into = &some } }));
    try testing.expectEqualSlices(u8, bytes[99_904..], some[0..96]);
    try testing.expectEqual(Done{ .read = 0 }, try bench.do(.{ .read = .{ .file = opened.file, .offset = 200_000, .into = &some } }));

    try testing.expectEqual(Done.ok, try bench.do(.{ .close = opened.file }));
    // a file since closed is not read, and not closed again
    try testing.expectEqual(Files.Submit{ .refused = .gone }, try bench.all.submit(.{ .read = .{ .file = opened.file, .offset = 0, .into = &some } }, 0, never));
    try testing.expectEqual(Files.Submit{ .refused = .gone }, try bench.all.submit(.{ .close = opened.file }, 0, never));
}

test "a file's entry used again is another file: the old handle reaches nothing" {
    var bench: Bench = undefined;
    try bench.begin();
    defer bench.end(&.{ "a", "b" });
    try bench.put("a", "first");
    try bench.put("b", "second");
    const a = (try bench.open("a", .read)).opened;
    try testing.expectEqual(Done.ok, try bench.do(.{ .close = a.file }));
    const b = (try bench.open("b", .read)).opened;
    try testing.expectEqual(a.file.slot, b.file.slot);
    var into: [8]u8 = undefined;
    try testing.expectEqual(Files.Submit{ .refused = .gone }, try bench.all.submit(.{ .read = .{ .file = a.file, .offset = 0, .into = &into } }, 0, never));
    try testing.expectEqual(Done{ .read = 6 }, try bench.do(.{ .read = .{ .file = b.file, .offset = 0, .into = &into } }));
    try testing.expectEqualStrings("second", into[0..6]);
    try testing.expectEqual(Done.ok, try bench.do(.{ .close = b.file }));
}

test "what is not there, a directory for a file, a file for a directory, a link and a way out of the root are each refused by name" {
    var bench: Bench = undefined;
    try bench.begin();
    defer {
        _ = linux.unlinkat(bench.dir, "sub/inner", 0);
        _ = linux.unlinkat(bench.dir, "sub", linux.AT.REMOVEDIR);
        bench.end(&.{ "file", "link" });
    }
    try bench.put("file", "x");
    // a drive's file is not opened to write where it lies: that access is another device's
    try testing.expectEqual(Files.Submit{ .refused = .refused }, try bench.all.submit(.{ .open = .{ .volume = drive, .path = "file", .access = .write } }, 0, never));
    try testing.expect(!os.sys.failed(linux.mkdirat(bench.dir, "sub", 0o700)));
    try bench.put("sub/inner", "y");
    try testing.expect(!os.sys.failed(linux.symlinkat("file", bench.dir, "link")));

    try testing.expectEqual(Done{ .failed = .not_found }, try bench.open("nothing", .read));
    try testing.expectEqual(Done{ .failed = .not_found }, try bench.open("sub/nothing", .read));
    try testing.expectEqual(Done{ .failed = .not_a_file }, try bench.open("sub", .read));
    try testing.expectEqual(Done{ .failed = .not_a_file }, try bench.open("file", .directory));
    try testing.expectEqual(Done{ .failed = .not_a_file }, try bench.open("file/inner", .read));
    // a link is not followed, wherever it points
    try testing.expectEqual(Done{ .failed = .refused }, try bench.open("link", .read));
    // a path that is not one of ours never reaches the kernel
    for ([_]files.Path{ "../file", "/etc/hostname", "sub/../file", "sub//inner" }) |path| {
        try testing.expectEqual(Files.Submit{ .refused = .refused }, try bench.all.submit(.{ .open = .{ .volume = drive, .path = path, .access = .read } }, 0, never));
    }
    // nothing of a refusal is left held: every entry of the files' table is free again
    var held: [4]files.File = undefined;
    for (&held) |*f| f.* = (try bench.open("sub/inner", .read)).opened.file;
    for (held) |f| try testing.expectEqual(Done.ok, try bench.do(.{ .close = f }));

    // the root itself is a directory, and a file under one is reached by its names
    const root = (try bench.open(files.op.root, .directory)).opened;
    try testing.expectEqual(Done.ok, try bench.do(.{ .close = root.file }));
}

test "eight reads in flight at once, each result routed to who asked" {
    var bench: Bench = undefined;
    try bench.begin();
    defer bench.end(&.{"pages"});
    const bytes = pattern(8 * 3000);
    try bench.put("pages", &bytes);
    const file = (try bench.open("pages", .read)).opened.file;

    var into: [8][3000]u8 = undefined;
    for (&into, 0..) |*page, i| try bench.ask(.{ .read = .{ .file = file, .offset = i * 3000, .into = page } }, @intCast(i));
    // the table holds eight: a ninth is not kept
    var one: [1]u8 = undefined;
    try testing.expectEqual(Files.Submit.full, try bench.all.submit(.{ .read = .{ .file = file, .offset = 0, .into = &one } }, 9, never));

    var seen: [8]bool = @splat(false);
    for (0..8) |_| {
        const result = try bench.next();
        try testing.expectEqual(Done{ .read = 3000 }, result.done);
        try testing.expect(!seen[result.who]);
        seen[result.who] = true;
    }
    for (&into, 0..) |*page, i| try testing.expectEqualSlices(u8, bytes[i * 3000 ..][0..3000], page);
    try testing.expectEqual(Done.ok, try bench.do(.{ .close = file }));
}

test "a volume has no more in flight than it may" {
    var bench: Bench = undefined;
    try bench.begin();
    defer bench.end(&.{"f"});
    try bench.put("f", "one request at a time");
    const file = (try bench.open("f", .read)).opened.file;
    // a stick takes one request at a time
    bench.all.flying.limit[drive.index()] = 1;
    var a: [3]u8 = undefined;
    var b: [3]u8 = undefined;
    try bench.ask(.{ .read = .{ .file = file, .offset = 0, .into = &a } }, 1);
    try testing.expectEqual(Files.Submit.full, try bench.all.submit(.{ .read = .{ .file = file, .offset = 4, .into = &b } }, 2, never));
    try testing.expectEqual(Done{ .read = 3 }, (try bench.next()).done);
    // answered: there is room for the next
    try bench.ask(.{ .read = .{ .file = file, .offset = 4, .into = &b } }, 2);
    try testing.expectEqual(Done{ .read = 3 }, (try bench.next()).done);
    try testing.expectEqualStrings("one", &a);
    try testing.expectEqualStrings("req", &b);
    try testing.expectEqual(Done.ok, try bench.do(.{ .close = file }));
}

test "a file written whole: made, written, synced, given its name over the old one, its directory synced" {
    var bench: Bench = undefined;
    try bench.begin();
    defer bench.end(&.{ "deck.conf", "deck.conf.part" });
    try bench.put("deck.conf", "old");
    const bytes = pattern(70_000);

    const part = (try bench.open("deck.conf.part", .write_new)).opened;
    try testing.expectEqual(@as(u64, 0), part.bytes);
    try testing.expectEqual(Done.wrote, try bench.do(.{ .write = .{ .file = part.file, .offset = 0, .bytes = bytes[0..50_000] } }));
    try testing.expectEqual(Done.wrote, try bench.do(.{ .write = .{ .file = part.file, .offset = 50_000, .bytes = bytes[50_000..] } }));
    try testing.expectEqual(Done.ok, try bench.do(.{ .sync = part.file }));
    try testing.expectEqual(Done.ok, try bench.do(.{ .close = part.file }));
    try testing.expectEqual(Done.ok, try bench.do(.{ .rename = .{ .volume = drive, .from = "deck.conf.part", .to = "deck.conf" } }));
    const root = (try bench.open(files.op.root, .directory)).opened;
    try testing.expectEqual(Done.ok, try bench.do(.{ .sync = root.file }));
    try testing.expectEqual(Done.ok, try bench.do(.{ .close = root.file }));

    // the file is the new one, whole, and the part's name is gone
    const now = (try bench.open("deck.conf", .read)).opened;
    try testing.expectEqual(@as(u64, bytes.len), now.bytes);
    var back: [70_000]u8 = undefined;
    try testing.expectEqual(Done{ .read = 70_000 }, try bench.do(.{ .read = .{ .file = now.file, .offset = 0, .into = &back } }));
    try testing.expectEqualSlices(u8, &bytes, &back);
    try testing.expectEqual(Done.ok, try bench.do(.{ .close = now.file }));
    try testing.expectEqual(Done{ .failed = .not_found }, try bench.open("deck.conf.part", .read));

    // removed, it is not there; the root is neither removed nor renamed
    try testing.expectEqual(Done.ok, try bench.do(.{ .remove = .{ .volume = drive, .path = "deck.conf" } }));
    try testing.expectEqual(Done{ .failed = .not_found }, try bench.do(.{ .remove = .{ .volume = drive, .path = "deck.conf" } }));
    try testing.expectEqual(Files.Submit{ .refused = .refused }, try bench.all.submit(.{ .remove = .{ .volume = drive, .path = files.op.root } }, 0, never));
}

test "an op past its deadline is given up, and its result is that it was late" {
    var bench: Bench = undefined;
    try bench.begin();
    defer bench.end(&.{"pipe"});
    // a pipe by name with nobody writing: its open waits, as a failing drive's would
    try testing.expect(!os.sys.failed(linux.mknodat(bench.dir, "pipe", linux.S.IFIFO | 0o600, 0)));
    const now = os.sys.monotonicNs();
    try testing.expectEqual(Files.Submit.flying, try bench.all.submit(.{ .open = .{ .volume = drive, .path = "pipe", .access = .read } }, 7, now + 20 * std.time.ns_per_ms));
    try testing.expectEqual(@as(?u64, now + 20 * std.time.ns_per_ms), bench.all.soonest());
    // not late yet: nothing is given up
    try bench.all.overdue(now);
    try testing.expectEqual(@as(u32, 0), bench.all.late);
    // past its deadline: given up, once
    try bench.all.overdue(now + 21 * std.time.ns_per_ms);
    try bench.all.overdue(now + 22 * std.time.ns_per_ms);
    try testing.expectEqual(@as(u32, 1), bench.all.late);
    const result = try bench.next();
    try testing.expectEqual(@as(u8, 7), result.who);
    try testing.expectEqual(Done{ .failed = .late }, result.done);
    // nothing is left in flight or held
    try testing.expectEqual(@as(u16, 0), bench.all.flying.in_all);
    try testing.expectEqual(@as(?u64, null), bench.all.soonest());
}

test "a volume that leaves: what was in flight on it is gone, nothing more is asked of it, and its files are still closed" {
    var bench: Bench = undefined;
    try bench.begin();
    defer bench.end(&.{ "pipe", "f" });
    try bench.put("f", "held");
    try testing.expect(!os.sys.failed(linux.mknodat(bench.dir, "pipe", linux.S.IFIFO | 0o600, 0)));
    const file = (try bench.open("f", .read)).opened.file;
    // an op that will not come back by itself
    try bench.ask(.{ .open = .{ .volume = drive, .path = "pipe", .access = .read } }, 3);

    // the drive is pulled
    try testing.expectEqual(@as(?i32, bench.dir), try bench.all.detach(drive));
    const result = try bench.next();
    try testing.expectEqual(@as(u8, 3), result.who);
    try testing.expectEqual(Done{ .failed = .gone }, result.done);
    try testing.expectEqual(@as(u32, 1), bench.all.left);

    // nothing more is asked of it
    var into: [4]u8 = undefined;
    try testing.expectEqual(Files.Submit{ .refused = .gone }, try bench.all.submit(.{ .read = .{ .file = file, .offset = 0, .into = &into } }, 0, never));
    try testing.expectEqual(Files.Submit{ .refused = .gone }, try bench.all.submit(.{ .open = .{ .volume = drive, .path = "f", .access = .read } }, 0, never));
    // a volume that was never there is the same
    try testing.expectEqual(Files.Submit{ .refused = .gone }, try bench.all.submit(.{ .open = .{ .volume = other, .path = "f", .access = .read } }, 0, never));
    // but the file it held is closed: its descriptor is ours to let go
    try testing.expectEqual(Done.ok, try bench.do(.{ .close = file }));
    // and a volume put back is asked again
    bench.all.attach(drive, bench.dir, 8);
    const again = (try bench.open("f", .read)).opened;
    try testing.expectEqual(Done.ok, try bench.do(.{ .close = again.file }));
}

test "nothing of a volume is in hand until a file of it is open or an op in flight, and again when they are done; a file is not a device" {
    var bench: Bench = undefined;
    try bench.begin();
    defer bench.end(&.{"f"});
    try bench.put("f", "x");
    try testing.expect(bench.all.quiet(drive));
    const file = (try bench.open("f", .read)).opened.file;
    try testing.expect(!bench.all.quiet(drive));
    // another volume's quiet is its own
    try testing.expect(bench.all.quiet(other));
    try testing.expectEqual(Done.ok, try bench.do(.{ .close = file }));
    try testing.expect(bench.all.quiet(drive));
    // asked for as a block device's node, a file is not one, and nothing of it is held
    try testing.expectEqual(Done{ .failed = .not_a_file }, try bench.open("f", .device));
    try testing.expect(bench.all.quiet(drive));
}

/// What the thread's helper does with a list owed: the call that waits on the drive, made
/// here by the test, and its answer handed back.
fn listNow(bench: *Bench) !Done {
    const owed = bench.all.listOwed().?;
    try testing.expectEqual(@as(?Files.Owed, null), bench.all.listOwed());
    bench.all.listed(owed.id, files.dir.list(owed.fd, owed.into));
    return bench.all.take().?.done.done;
}

test "a drive's directory is listed a buffer at a time to its end: every file and directory once, a link and a dot entry never; a name no listing carries as an entry of none; a file is not listed and a directory is not read" {
    var bench: Bench = undefined;
    try bench.begin();
    const count = 40;
    var names: [count][16:0]u8 = undefined;
    for (&names, 0..) |*name, i| {
        _ = try std.fmt.bufPrintSentinel(name, "track-{d:0>2}.wav", .{i}, 0);
        try bench.put(name, pattern(100)[0 .. i + 1]);
    }
    try testing.expect(!os.sys.failed(linux.mkdirat(bench.dir, "crate", 0o700)));
    try testing.expect(!os.sys.failed(linux.symlinkat("track-00.wav", bench.dir, "a link")));
    // names that are not UTF-8, one of them hidden
    const bad = [_][:0]const u8{ "tone\xff.wav", "._tone\xff.wav" };
    for (bad) |name| try bench.put(name, "x");
    defer {
        for (bad) |name| _ = linux.unlinkat(bench.dir, name, 0);
        for (&names) |*name| _ = linux.unlinkat(bench.dir, name, 0);
        _ = linux.unlinkat(bench.dir, "a link", 0);
        _ = linux.unlinkat(bench.dir, "crate", linux.AT.REMOVEDIR);
        bench.end(&.{});
    }

    const root = (try bench.open(files.op.root, .directory)).opened;
    // room for an entry of the longest name and a few short ones: several lists
    var into: [files.op.list_least + 200]u8 = undefined;
    var seen: [count]bool = @splat(false);
    var crate = false;
    var nameless: usize = 0;
    var lists: usize = 0;
    while (true) : (lists += 1) {
        try bench.ask(.{ .list = .{ .file = root.file, .into = &into } }, 3);
        const n = (try listNow(&bench)).listed;
        if (n == 0) break;
        var at: usize = 0;
        while (try deck.core.listing.next(into[0..n], &at)) |entry| {
            if (std.mem.eql(u8, entry.name, "crate")) {
                try testing.expect(entry.directory and !crate);
                crate = true;
                continue;
            }
            if (entry.name.len == 0) {
                nameless += 1;
                continue;
            }
            const i = try std.fmt.parseInt(usize, entry.name["track-".len..][0..2], 10);
            try testing.expectEqualStrings(std.mem.sliceTo(&names[i], 0), entry.name);
            try testing.expect(!entry.directory and !seen[i]);
            try testing.expectEqual(@as(u64, i + 1), entry.bytes);
            seen[i] = true;
        }
    }
    // forty-one entries of about sixty bytes each, a thousand bytes a list
    try testing.expect(lists >= 3);
    try testing.expect(crate);
    try testing.expectEqual(@as(usize, 1), nameless);
    for (seen) |was| try testing.expect(was);
    // at its end it stays at its end
    try bench.ask(.{ .list = .{ .file = root.file, .into = &into } }, 3);
    try testing.expectEqual(Done{ .listed = 0 }, try listNow(&bench));

    // a buffer too short for one entry, a file listed and a directory read are each refused
    try testing.expectEqual(Files.Submit{ .refused = .refused }, try bench.all.submit(.{ .list = .{ .file = root.file, .into = into[0..100] } }, 0, never));
    const file = (try bench.open("track-07.wav", .read)).opened;
    try testing.expectEqual(Files.Submit{ .refused = .not_a_file }, try bench.all.submit(.{ .list = .{ .file = file.file, .into = &into } }, 0, never));
    try testing.expectEqual(Done{ .failed = .not_a_file }, try bench.do(.{ .read = .{ .file = root.file, .offset = 0, .into = &into } }));

    // a list not yet with the helper when its drive leaves ends there, as gone; and the
    // directory, with a list in flight, is not closed under it
    try bench.ask(.{ .list = .{ .file = root.file, .into = &into } }, 5);
    try testing.expectEqual(Files.Submit.full, try bench.all.submit(.{ .close = root.file }, 0, never));
    _ = try bench.all.detach(drive);
    const left = bench.all.take().?.done;
    try testing.expectEqual(@as(u8, 5), left.who);
    try testing.expectEqual(Done{ .failed = .gone }, left.done);
    try testing.expectEqual(Done.ok, try bench.do(.{ .close = root.file }));
    try testing.expectEqual(Done.ok, try bench.do(.{ .close = file.file }));
}
