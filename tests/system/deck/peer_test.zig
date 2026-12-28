//! Another device's files through the thread's ring, on a real kernel: `Files` with a peer
//! volume, over one end of a socket pair; at the other, zlktr-core's server machine on a
//! thread of the test's, serving a tree of one file whose bytes the test makes. The far end
//! knows the key the session resumes with, as a desktop that paired with the deck does.
const std = @import("std");
const os = @import("os");
const deck = @import("deck");

const linux = std.os.linux;
const testing = std.testing;
const core = deck.core;
const ninep = core.ninep;
const p = ninep.protocol;
const server = ninep.server;
const files = deck.files;
const Done = files.Done;

const msize = 64 * 1024;
const Files = files.Files(u8, .{ .flights = 8, .volumes = 1, .open = 4, .peer = .{ .files = 4, .requests = 4, .msize = msize, .flush_within_ns = flush_within_ns } });
/// A flush's deadline, short for the tests.
const flush_within_ns = 300 * std.time.ns_per_ms;
const volume = files.Volume.of(0);
const never = std.math.maxInt(u64);

const ours: core.ids.Uid = .from(0x5555_6666_7777_8888);
const theirs: core.ids.Uid = .from(0x1111_2222_3333_4444);
const key: ninep.pairing.Key = @splat(0x77);
/// What a resume draws its part of the exchange from: bytes that are not all zero, as a
/// working source gives. Core refuses a zero scalar (`bad_random`).
const resume_random: ninep.pairing.Random = @splat(0x24);

/// The far end's tree: the root (0) holding `a tone.wav` (1), whose every byte says its
/// place, and `ctl` (2), which keeps the last line written to it.
const Far = struct {
    pub const Node = u32;
    const name = "a tone.wav";

    /// What `ctl` does with a line.
    ctl: enum { takes, busy, keeps_none, takes_part } = .takes,
    said: [256]u8 = undefined,
    said_len: usize = 0,
    said_at: u64 = 0,
    lines: u32 = 0,
    const length = 200_000;
    /// The offset of a read held, never answered.
    const stall_at = 100_000;

    fn byteAt(at: u64) u8 {
        return @truncate(at *% 7 +% at / 251);
    }

    fn qid(node: Node) p.Qid {
        return .{ .type = if (node == 0) p.qid_type.dir else p.qid_type.file, .version = 3, .path = node };
    }

    pub fn attach(_: *Far, _: []const u8, _: server.Peer, _: server.Token) server.Answer(server.Attached(Node)) {
        return .{ .done = .{ .node = 0, .qid = qid(0) } };
    }

    pub fn walk(_: *Far, _: Node, from: Node, names: []const []const u8, qids: *[p.max_walk_names]p.Qid, _: server.Token) server.Answer(server.Walked(Node)) {
        if (names.len == 0) return .{ .done = .{ .count = 0, .node = from } };
        if (from != 0 or names.len != 1) return .{ .refused = .no_such_file };
        const to: Node = if (std.mem.eql(u8, names[0], name)) 1 else if (std.mem.eql(u8, names[0], "ctl")) 2 else return .{ .refused = .no_such_file };
        qids[0] = qid(to);
        return .{ .done = .{ .count = 1, .node = to } };
    }

    pub fn stat(_: *Far, node: Node, text: []u8, _: server.Token) server.Answer(p.Stat) {
        const n: []const u8 = if (node == 0) "/" else if (node == 2) "ctl" else name;
        @memcpy(text[0..n.len], n);
        return .{ .done = .{ .type = 0, .dev = 0, .qid = qid(node), .mode = if (node == 0) p.dm.dir | 0o555 else 0o444, .atime = 0, .mtime = 0, .length = if (node == 0) 0 else length, .name = text[0..n.len], .uid = "", .gid = "", .muid = "" } };
    }

    pub fn open(_: *Far, node: Node, _: u8, _: server.Token) server.Answer(server.Opened(Node)) {
        return .{ .done = .{ .node = node, .qid = qid(node), .iounit = 0 } };
    }

    pub fn create(_: *Far, _: Node, _: []const u8, _: u32, _: u8, _: server.Token) server.Answer(server.Opened(Node)) {
        return .{ .refused = .read_only };
    }

    pub fn read(_: *Far, node: Node, offset: u64, into: []u8, _: server.Token) server.Answer(u32) {
        // a read the far end never answers: it is held until it is flushed
        if (offset == stall_at) return .pending;
        if (node != 1 or offset >= length) return .{ .done = 0 };
        const n: usize = @intCast(@min(into.len, length - offset));
        for (into[0..n], 0..) |*b, i| b.* = byteAt(offset + i);
        return .{ .done = @intCast(n) };
    }

    pub fn write(self: *Far, node: Node, offset: u64, bytes: []const u8, _: server.Token) server.Answer(u32) {
        if (node != 2) return .{ .refused = .read_only };
        switch (self.ctl) {
            .takes, .takes_part => {},
            .busy => return .{ .refused = .busy },
            .keeps_none => return .{ .refused = .not_kept },
        }
        self.lines += 1;
        self.said_at = offset;
        self.said_len = @min(bytes.len, self.said.len);
        @memcpy(self.said[0..self.said_len], bytes[0..self.said_len]);
        return .{ .done = if (self.ctl == .takes_part) @intCast(bytes.len / 2) else @intCast(bytes.len) };
    }

    pub fn remove(_: *Far, _: Node, _: server.Token) server.Answer(void) {
        return .{ .refused = .read_only };
    }

    pub fn wstat(_: *Far, _: Node, _: p.Stat, _: server.Token) server.Answer(void) {
        return .{ .refused = .read_only };
    }

    pub fn clunk(_: *Far, _: Node) void {}
    pub fn forget(_: *Far, _: server.Token) void {}

    pub fn pairing(_: *Far, _: core.ids.Uid) server.Pairing {
        return .{ .server = theirs, .shown = null, .session = key, .now = .from(1), .random = @splat(0x5A) };
    }

    pub fn judged(_: *Far, _: server.Judged) bool {
        return false; // no code is shown here: the deck resumes with its key
    }
};

/// The far end's side of the connection: zlktr-core's server link over its tree, holding as
/// many requests as the deck keeps outstanding.
const FarLink = ninep.link.Server(Far, .{ .fids = 8, .pending = 4 }, msize);

/// The far end: messages answered on `fd` until it ends, or until `stop_after` messages when
/// one is given, and then its end closed.
const FarEnd = struct {
    fd: i32,
    stop_after: ?usize = null,
    /// After this many messages, everything sent is read and nothing is answered: a far end
    /// that has stopped answering, its socket still open.
    deaf_after: ?usize = null,
    far: Far = .{},
    link: FarLink = undefined,
    unheard: [4096]u8 = undefined,

    fn run(self: *FarEnd) void {
        self.link.init();
        var answered: usize = 0;
        defer os.sys.close(self.fd);
        while (true) {
            // every whole message that has arrived, and each reply as it is ready
            while (true) {
                // at its last message no more is answered; what it answered is still sent
                const stopped = if (self.stop_after) |n| answered >= n else false;
                const deaf = if (self.deaf_after) |n| answered >= n else false;
                if (!stopped and !deaf) switch (self.link.step(&self.far)) {
                    .answered => {
                        answered += 1;
                        continue;
                    },
                    .drop => return,
                    .idle => {},
                };
                if (self.link.pending()) |bytes| {
                    if (!writeAll(self.fd, bytes)) return;
                    self.link.sent(bytes.len);
                    continue;
                }
                if (stopped) return;
                break;
            }
            const deaf = if (self.deaf_after) |n| answered >= n else false;
            const space: []u8 = if (deaf) &self.unheard else self.link.space();
            if (space.len == 0) return;
            const rc = linux.read(self.fd, space.ptr, space.len);
            if (linux.errno(rc) != .SUCCESS or rc == 0) return;
            if (!deaf) self.link.arrived(rc);
        }
    }

    fn writeAll(fd: i32, bytes: []const u8) bool {
        var at: usize = 0;
        while (at < bytes.len) {
            const rc = linux.write(fd, bytes[at..].ptr, bytes.len - at);
            if (linux.errno(rc) != .SUCCESS) return false;
            at += rc;
        }
        return true;
    }
};

var far_end: FarEnd = undefined;
var link: Files.Link = .{};

const Bench = struct {
    io: linux.IoUring,
    all: Files,
    thread: std.Thread,
    ours_fd: i32,

    /// The socket pair, the far end on its thread, and the session opened by its key.
    fn begin(self: *Bench, stop_after: ?usize) !void {
        return self.beginFar(.{ .fd = -1, .stop_after = stop_after });
    }

    fn beginFar(self: *Bench, far: FarEnd) !void {
        var pair: [2]i32 = undefined;
        try testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.socketpair(linux.AF.UNIX, linux.SOCK.STREAM | linux.SOCK.CLOEXEC, 0, &pair)));
        far_end = far;
        far_end.fd = pair[1];
        self.thread = try std.Thread.spawn(.{}, FarEnd.run, .{&far_end});
        self.ours_fd = pair[0];
        self.io = try linux.IoUring.init(16, 0);
        self.all = .init(&self.io);
        self.all.attachPeer(volume, &link, pair[0], ours, .{ .session = &key }, resume_random, msize);
    }

    fn end(self: *Bench) void {
        _ = self.all.detach(volume) catch {};
        // what is in flight on the socket ends
        while (!self.all.quiet(volume)) _ = self.turn() catch break;
        os.sys.close(self.ours_fd);
        self.thread.join();
        self.io.deinit();
    }

    /// One wait of the ring, its completions handed over; then what waits taken.
    fn turn(self: *Bench) !?Files.Taken {
        if (self.all.take()) |t| return t;
        try self.all.pump();
        var cqes: [16]linux.io_uring_cqe = undefined;
        const n = try os.uring.wait(&self.io, cqes[0..1]);
        for (cqes[0..n]) |cqe| switch (try self.all.completed(cqe)) {
            .other => return error.NotAFilesCompletion,
            .nothing => {},
            // a peer's results are taken, never given here
            .done => return error.TestUnexpectedResult,
        };
        return self.all.take();
    }

    fn told(self: *Bench) !Files.Told {
        while (true) if (try self.turn()) |t| switch (t) {
            .told => |news| return news,
            .done => return error.TestUnexpectedResult,
        };
    }

    fn result(self: *Bench) !Done {
        while (true) if (try self.turn()) |t| switch (t) {
            .done => |d| return d.done,
            .told => |news| switch (news) {
                .opened => {},
                .ended => return error.SessionEnded,
            },
        };
    }

    fn do(self: *Bench, op: files.Op) !Done {
        switch (try self.all.submit(op, 0, never)) {
            .flying => {},
            .refused => |fault| return .{ .failed = fault },
            .full => return error.TestUnexpectedResult,
        }
        return self.result();
    }
};

var read_back: [Far.length]u8 = undefined;

test "a peer's file through the ring: the session opened by its key, the file opened with its length, read whole in pieces, its every byte the far end's, and closed" {
    var bench: Bench = undefined;
    try bench.begin(null);
    defer bench.end();
    const opened = try bench.told();
    try testing.expectEqual(theirs, opened.opened.server);

    const file = (try bench.do(.{ .open = .{ .volume = volume, .path = "a tone.wav", .access = .read } })).opened;
    try testing.expectEqual(@as(u64, Far.length), file.bytes);
    var at: usize = 0;
    while (at < read_back.len) {
        const n = @min(read_back.len - at, 24_576);
        try testing.expectEqual(Done{ .read = @intCast(n) }, try bench.do(.{ .read = .{ .file = file.file, .offset = at, .into = read_back[at..][0..n] } }));
        at += n;
    }
    for (read_back, 0..) |b, i| try testing.expectEqual(Far.byteAt(i), b);
    // past its end: nothing
    try testing.expectEqual(Done{ .read = 0 }, try bench.do(.{ .read = .{ .file = file.file, .offset = Far.length, .into = read_back[0..512] } }));
    try testing.expectEqual(Done.ok, try bench.do(.{ .close = file.file }));
}

test "on a peer: a name it does not hold is not found, a file asked as a directory is not one, and nothing is written" {
    var bench: Bench = undefined;
    try bench.begin(null);
    defer bench.end();
    _ = try bench.told();
    try testing.expectEqual(Done{ .failed = .not_found }, try bench.do(.{ .open = .{ .volume = volume, .path = "no such.wav", .access = .read } }));
    try testing.expectEqual(Done{ .failed = .not_a_file }, try bench.do(.{ .open = .{ .volume = volume, .path = "a tone.wav", .access = .directory } }));
    try testing.expectEqual(Done{ .failed = .read_only }, try bench.do(.{ .open = .{ .volume = volume, .path = "new.wav", .access = .write_new } }));
    // a path is held to the one cap before anything is sent: a byte past it is refused here,
    // one at it goes to the far end, which holds no such name
    var path: [core.constants.files.path_bytes + 1:0]u8 = undefined;
    for (&path, 0..) |*c, i| c.* = if (i % 5 == 4 and i != path.len - 1) '/' else 'a';
    path[path.len] = 0;
    try testing.expectEqual(Files.Submit{ .refused = .refused }, try bench.all.submit(.{ .open = .{ .volume = volume, .path = &path, .access = .read } }, 0, never));
    path[path.len - 1] = 0;
    try testing.expectEqual(Done{ .failed = .not_found }, try bench.do(.{ .open = .{ .volume = volume, .path = path[0 .. path.len - 1 :0], .access = .read } }));
}

test "the far end going away ends the session: told so, a read in flight fails gone, and the volume is absent after" {
    var bench: Bench = undefined;
    // the opening's seven messages (version, auth, the challenge, the response, the
    // confirmation, attach, the auth fid's clunk) and the file's open (a walk, an open and
    // a stat); then the far end closes
    try bench.begin(10);
    defer bench.end();
    _ = try bench.told();
    const file = (try bench.do(.{ .open = .{ .volume = volume, .path = "a tone.wav", .access = .read } })).opened;
    try testing.expectEqual(Files.Submit.flying, try bench.all.submit(.{ .read = .{ .file = file.file, .offset = 0, .into = read_back[0..1024] } }, 7, never));
    var failed_read = false;
    var ended = false;
    while (!(failed_read and ended)) if (try bench.turn()) |t| switch (t) {
        .done => |d| {
            try testing.expectEqual(@as(u8, 7), d.who);
            try testing.expectEqual(Done{ .failed = .gone }, d.done);
            failed_read = true;
        },
        .told => |news| {
            try testing.expect(news == .ended);
            ended = true;
        },
    };
    try testing.expectEqual(Files.Submit{ .refused = .gone }, try bench.all.submit(.{ .open = .{ .volume = volume, .path = "a tone.wav", .access = .read } }, 0, never));
    // a file of the volume that left is still let go
    try testing.expectEqual(Files.Submit{ .refused = .gone }, try bench.all.submit(.{ .close = file.file }, 0, never));
}

test "a read past its deadline fails late and is flushed; the session goes on, and the read asked again is answered" {
    var bench: Bench = undefined;
    try bench.begin(null);
    defer bench.end();
    _ = try bench.told();
    const file = (try bench.do(.{ .open = .{ .volume = volume, .path = "a tone.wav", .access = .read } })).opened;
    // the far end holds this read: past its deadline it is given up
    const soon = os.sys.monotonicNs() + 100 * std.time.ns_per_ms;
    try testing.expectEqual(Files.Submit.flying, try bench.all.submit(.{ .read = .{ .file = file.file, .offset = Far.stall_at, .into = read_back[0..1024] } }, 9, soon));
    while (true) {
        try bench.all.overdue(os.sys.monotonicNs());
        if (bench.all.take()) |t| {
            try testing.expectEqual(@as(u8, 9), t.done.who);
            try testing.expectEqual(Done{ .failed = .late }, t.done.done);
            break;
        }
        try bench.all.pump();
        os.sys.sleepNs(10 * std.time.ns_per_ms);
        var cqes: [16]linux.io_uring_cqe = undefined;
        if (bench.io.cq_ready() > 0) {
            const n = try bench.io.copy_cqes(&cqes, 0);
            for (cqes[0..n]) |cqe| _ = try bench.all.completed(cqe);
        }
    }
    // the session and its file go on: another read is answered, byte for byte
    try testing.expectEqual(Done{ .read = 1024 }, try bench.do(.{ .read = .{ .file = file.file, .offset = 0, .into = read_back[0..1024] } }));
    for (read_back[0..1024], 0..) |b, i| try testing.expectEqual(Far.byteAt(i), b);
    // and past the flush's deadline, its flush answered, nothing ends
    os.sys.sleepNs(flush_within_ns + 50 * std.time.ns_per_ms);
    try bench.all.overdue(os.sys.monotonicNs());
    try testing.expectEqual(Done.ok, try bench.do(.{ .close = file.file }));
}

test "a far end that answers neither a read nor its flush: the read fails late, and at the flush's deadline the session ends" {
    var bench: Bench = undefined;
    // the opening's seven messages and the file's three, then silence
    try bench.beginFar(.{ .fd = -1, .deaf_after = 10 });
    defer bench.end();
    _ = try bench.told();
    const file = (try bench.do(.{ .open = .{ .volume = volume, .path = "a tone.wav", .access = .read } })).opened;
    const soon = os.sys.monotonicNs() + 100 * std.time.ns_per_ms;
    try testing.expectEqual(Files.Submit.flying, try bench.all.submit(.{ .read = .{ .file = file.file, .offset = 0, .into = read_back[0..1024] } }, 9, soon));
    var late = false;
    var ended = false;
    const until = os.sys.monotonicNs() + 5 * std.time.ns_per_s;
    while (!(late and ended) and os.sys.monotonicNs() < until) {
        try bench.all.overdue(os.sys.monotonicNs());
        while (bench.all.take()) |t| switch (t) {
            .done => |d| {
                try testing.expectEqual(Done{ .failed = .late }, d.done);
                late = true;
            },
            .told => |news| {
                try testing.expect(news == .ended);
                try testing.expectEqual(ninep.link.Ended{ .session = .late }, news.ended.why);
                ended = true;
            },
        };
        try bench.all.pump();
        os.sys.sleepNs(10 * std.time.ns_per_ms);
        if (bench.io.cq_ready() > 0) {
            var cqes: [16]linux.io_uring_cqe = undefined;
            const n = try bench.io.copy_cqes(&cqes, 0);
            for (cqes[0..n]) |cqe| _ = try bench.all.completed(cqe);
        }
    }
    try testing.expect(late and ended);
    // a file of the volume that left is still let go
    try testing.expectEqual(Files.Submit{ .refused = .gone }, try bench.all.submit(.{ .close = file.file }, 0, never));
}

test "a session that ends with a flush still awaited takes the flush with it: the next session on the same files is not ended at the old flush's deadline" {
    var bench: Bench = undefined;
    // the opening's seven messages and the file's three, then silence
    try bench.beginFar(.{ .fd = -1, .deaf_after = 10 });
    _ = try bench.told();
    const file = (try bench.do(.{ .open = .{ .volume = volume, .path = "a tone.wav", .access = .read } })).opened;
    const soon = os.sys.monotonicNs() + 50 * std.time.ns_per_ms;
    try testing.expectEqual(Files.Submit.flying, try bench.all.submit(.{ .read = .{ .file = file.file, .offset = 0, .into = read_back[0..1024] } }, 9, soon));
    // the read fails late: its flush is now awaited, with a deadline of its own
    os.sys.sleepNs(60 * std.time.ns_per_ms);
    try bench.all.overdue(os.sys.monotonicNs());
    try testing.expectEqual(Done{ .failed = .late }, bench.all.take().?.done.done);
    // the session is let go before that deadline, and its file with it
    _ = try bench.all.detach(volume);
    try testing.expect(bench.all.take().?.told == .ended);
    try testing.expectEqual(Files.Submit{ .refused = .gone }, try bench.all.submit(.{ .close = file.file }, 0, never));
    while (!bench.all.quiet(volume)) _ = try bench.turn();
    try bench.all.pump();
    os.sys.close(bench.ours_fd);
    bench.thread.join();

    // another session on the same files, to a far end that says nothing yet
    var pair: [2]i32 = undefined;
    try testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.socketpair(linux.AF.UNIX, linux.SOCK.STREAM | linux.SOCK.CLOEXEC, 0, &pair)));
    far_end = .{ .fd = pair[1], .deaf_after = 0 };
    bench.thread = try std.Thread.spawn(.{}, FarEnd.run, .{&far_end});
    bench.ours_fd = pair[0];
    bench.all.attachPeer(volume, &link, pair[0], ours, .{ .session = &key }, resume_random, msize);
    defer bench.end();
    try bench.all.pump();
    // past the old flush's deadline nothing is asked late of the new session: it is still opening
    os.sys.sleepNs(flush_within_ns + 50 * std.time.ns_per_ms);
    try bench.all.overdue(os.sys.monotonicNs());
    try testing.expectEqual(@as(?Files.Taken, null), bench.all.take());
    try testing.expectEqual(@as(?u64, null), bench.all.soonest());
}

test "a session let go before it has sent or received anything: its end is told and nothing is in hand, with no completion, and the next session on the same files opens" {
    var pair: [2]i32 = undefined;
    try testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.socketpair(linux.AF.UNIX, linux.SOCK.STREAM | linux.SOCK.CLOEXEC, 0, &pair)));
    var bench: Bench = undefined;
    try bench.begin(null);
    defer bench.end();
    // the bench has asked nothing of its ring yet
    const first = bench.ours_fd;
    _ = try bench.all.detach(volume);
    try testing.expect(bench.all.take().?.told == .ended);
    try testing.expectEqual(@as(?Files.Taken, null), bench.all.take());
    try testing.expect(bench.all.quiet(volume));
    try bench.all.pump();
    try testing.expectEqual(@as(u32, 0), bench.io.sq_ready());
    os.sys.close(first);
    bench.thread.join();

    far_end = .{ .fd = pair[1] };
    bench.thread = try std.Thread.spawn(.{}, FarEnd.run, .{&far_end});
    bench.ours_fd = pair[0];
    bench.all.attachPeer(volume, &link, pair[0], ours, .{ .session = &key }, resume_random, msize);
    try testing.expectEqual(theirs, (try bench.told()).opened.server);
}

test "an op its asker wants no more is given up at once, however far its deadline: a read the far end holds fails late now, its request flushed, and the session and its file go on" {
    var bench: Bench = undefined;
    try bench.begin(null);
    defer bench.end();
    _ = try bench.told();
    const file = (try bench.do(.{ .open = .{ .volume = volume, .path = "a tone.wav", .access = .read } })).opened;
    // the far end holds this read, and its deadline never comes
    try testing.expectEqual(Files.Submit.flying, try bench.all.submit(.{ .read = .{ .file = file.file, .offset = Far.stall_at, .into = read_back[0..1024] } }, 9, never));
    try bench.all.pump();
    // another asker's op is not this one's to give up
    try bench.all.abandon(8, os.sys.monotonicNs());
    try testing.expectEqual(@as(?Files.Taken, null), bench.all.take());
    try bench.all.abandon(9, os.sys.monotonicNs());
    const given_up = bench.all.take().?.done;
    try testing.expectEqual(@as(u8, 9), given_up.who);
    try testing.expectEqual(Done{ .failed = .late }, given_up.done);
    // the buffer it borrowed is its asker's again, and the session answers the next read
    try testing.expectEqual(Done{ .read = 1024 }, try bench.do(.{ .read = .{ .file = file.file, .offset = 0, .into = read_back[0..1024] } }));
    for (read_back[0..1024], 0..) |b, i| try testing.expectEqual(Far.byteAt(i), b);
    try testing.expectEqual(Done.ok, try bench.do(.{ .close = file.file }));
}

test "a line to a peer's ctl: opened for writing, written whole in one message at its offset, closed; the far end's not now, no and half a line each said as a fault" {
    const line = "played aaaabbbbccccdddd 0123456789abcdef file 3 a tone.wav\n";
    {
        var bench: Bench = undefined;
        try bench.begin(null);
        defer bench.end();
        _ = try bench.told();
        const ctl = (try bench.do(.{ .open = .{ .volume = volume, .path = "ctl", .access = .write } })).opened;
        try testing.expectEqual(Done.wrote, try bench.do(.{ .write = .{ .file = ctl.file, .offset = 0, .bytes = line } }));
        try testing.expectEqual(Done.ok, try bench.do(.{ .close = ctl.file }));
        try testing.expectEqual(@as(u32, 1), far_end.far.lines);
        try testing.expectEqual(@as(u64, 0), far_end.far.said_at);
        try testing.expectEqualStrings(line, far_end.far.said[0..far_end.far.said_len]);
        // what the far end kept is a line core's grammar reads
        const read = try core.ctl.parsePlayed(far_end.far.said[0..far_end.far.said_len]);
        try testing.expectEqualStrings("a tone.wav", read.what.file.path);
        // a file opened to read takes no write, and nothing is sent for it
        const tone = (try bench.do(.{ .open = .{ .volume = volume, .path = "a tone.wav", .access = .read } })).opened;
        try testing.expectEqual(Done{ .failed = .refused }, try bench.do(.{ .write = .{ .file = tone.file, .offset = 0, .bytes = line } }));
        try testing.expectEqual(Done.ok, try bench.do(.{ .close = tone.file }));
        // one opened to write that the far end will not have written
        const not_ctl = (try bench.do(.{ .open = .{ .volume = volume, .path = "a tone.wav", .access = .write } })).opened;
        try testing.expectEqual(Done{ .failed = .read_only }, try bench.do(.{ .write = .{ .file = not_ctl.file, .offset = 0, .bytes = line } }));
        try testing.expectEqual(Done.ok, try bench.do(.{ .close = not_ctl.file }));
        // a peer has no file made on it
        try testing.expectEqual(Done{ .failed = .read_only }, try bench.do(.{ .open = .{ .volume = volume, .path = "new", .access = .write_new } }));
        // a ctl that is not there
        try testing.expectEqual(Done{ .failed = .not_found }, try bench.do(.{ .open = .{ .volume = volume, .path = "ctl2", .access = .write } }));
    }
    const Case = struct { ctl: @FieldType(Far, "ctl"), want: Done };
    for ([_]Case{
        // not now: the deck hears it as failing, which a play's ask tries again
        .{ .ctl = .busy, .want = .{ .failed = .failing } },
        .{ .ctl = .keeps_none, .want = .{ .failed = .refused } },
        // a far end that takes part of a line is asked on by the client, and takes part
        // again until nothing is left to halve: the write ends short, and is not written
        .{ .ctl = .takes_part, .want = .{ .failed = .failing } },
    }) |case| {
        var bench: Bench = undefined;
        try bench.beginFar(.{ .fd = -1, .far = .{ .ctl = case.ctl } });
        defer bench.end();
        _ = try bench.told();
        const ctl = (try bench.do(.{ .open = .{ .volume = volume, .path = "ctl", .access = .write } })).opened;
        try testing.expectEqual(case.want, try bench.do(.{ .write = .{ .file = ctl.file, .offset = 0, .bytes = line } }));
        try testing.expectEqual(Done.ok, try bench.do(.{ .close = ctl.file }));
    }
}

test "a file of a peer closed while a read of it is in flight: full, and nothing is kept or lost; asked again once the read has ended, it closes" {
    var bench: Bench = undefined;
    try bench.begin(null);
    defer bench.end();
    _ = try bench.told();
    const file = (try bench.do(.{ .open = .{ .volume = volume, .path = "a tone.wav", .access = .read } })).opened.file;
    // the far end holds this read
    try testing.expectEqual(Files.Submit.flying, try bench.all.submit(.{ .read = .{ .file = file, .offset = Far.stall_at, .into = read_back[0..1024] } }, 9, never));
    try testing.expectEqual(Files.Submit.full, try bench.all.submit(.{ .close = file }, 0, never));
    try testing.expectEqual(@as(?Files.Taken, null), bench.all.take());
    // the file is still open: another read of it is answered
    try testing.expectEqual(Done{ .read = 1024 }, try bench.do(.{ .read = .{ .file = file, .offset = 0, .into = read_back[1024..2048] } }));
    try bench.all.abandon(9, os.sys.monotonicNs());
    const given_up = bench.all.take().?.done;
    try testing.expectEqual(@as(u8, 9), given_up.who);
    try testing.expectEqual(Done{ .failed = .late }, given_up.done);
    try testing.expectEqual(Done.ok, try bench.do(.{ .close = file }));
}

test "a session let go with an open, a read, a list and a close in flight: each fails gone once, then the end; an op after it is gone whatever it asks, and no place in the files' table stays taken" {
    var bench: Bench = undefined;
    try bench.begin(null);
    defer bench.end();
    _ = try bench.told();
    const tone: files.Op = .{ .open = .{ .volume = volume, .path = "a tone.wav", .access = .read } };
    const file = (try bench.do(tone)).opened.file;
    const other = (try bench.do(tone)).opened.file;
    const folder = (try bench.do(.{ .open = .{ .volume = volume, .path = "", .access = .directory } })).opened.file;
    var entries: [core.files.op.list_least]u8 = undefined;
    const read: files.Op = .{ .read = .{ .file = file, .offset = 0, .into = read_back[0..1024] } };
    const list: files.Op = .{ .list = .{ .file = folder, .into = &entries } };
    for ([_]files.Op{ tone, read, list, .{ .close = other } }, 0..) |op, who| try testing.expectEqual(Files.Submit.flying, try bench.all.submit(op, @intCast(who), never));

    _ = try bench.all.detach(volume);
    var failed: [4]bool = @splat(false);
    for (0..failed.len) |_| {
        const done = bench.all.take().?.done;
        try testing.expectEqual(Done{ .failed = .gone }, done.done);
        try testing.expect(!failed[done.who]);
        failed[done.who] = true;
    }
    try testing.expect(bench.all.take().?.told == .ended);
    try testing.expectEqual(@as(?Files.Taken, null), bench.all.take());

    // the write to `ctl` is a play's: refused, it would be forgotten, and gone it is kept
    for ([_]files.Op{
        tone,
        .{ .open = .{ .volume = volume, .path = "ctl", .access = .write } },
        read,
        list,
        .{ .sync = file },
        .{ .close = file },
        .{ .close = folder },
    }) |op| try testing.expectEqual(Files.Submit{ .refused = .gone }, try bench.all.submit(op, 0, never));
    for (bench.all.file) |entry| try testing.expect(entry.held == .free);
}
