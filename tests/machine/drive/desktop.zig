//! A desktop at the far end of the loopback, for the drive's machine tests: zlktr-core's
//! server link on a thread of the test's, serving one library whose `audio/` holds the files
//! a case hands it, as a desktop serves `lib/<library>/audio/`; and what a case needs to
//! have the disk thread reach it and to browse to those files.
const std = @import("std");
const os = @import("os");
const deck = @import("deck");
const far = @import("far");
const bench = @import("bench.zig");

const linux = std.os.linux;
const testing = std.testing;
const core = deck.core;
const ninep = core.ninep;
const p = ninep.protocol;
const server = ninep.server;
const Disk = deck.threads.Disk;
const View = deck.disk.browser.View;

const msize = deck.config.net.msize;
pub const port = 5641;
pub const ours: core.ids.Uid = .from(0x0123_4567_89AB_CDEF);
pub const theirs: core.ids.Uid = .from(0x0FED_CBA9_8765_4321);
pub const key: ninep.pairing.Key = @splat(0x6B);
pub const library = "aaaabbbbccccdddd";

/// The desktop as the network thread publishes it: found, with the key a pairing gave.
pub const found: deck.net.Found = .{
    .peer = .{ .uid = theirs, .kind = .desktop, .address4 = .{ 127, 0, 0, 1 }, .port = port, .until_ns = std.math.maxInt(u64) },
    .key = key,
};

/// A file the desktop serves. The case may change what is atomic of it while it is served.
pub const File = struct {
    name: []const u8,
    /// Its bytes: held, or made as they are read, for a file larger than the machine's memory.
    bytes: union(enum) {
        held: []const u8,
        made: struct { len: u64, at: *const fn (offset: u64, into: []u8) void },
    },
    /// The version its qid gives.
    version: std.atomic.Value(u32) = .init(1),
    /// Bytes its stat says beyond those it has.
    grown: std.atomic.Value(u32) = .init(0),
    /// Another program of the desktop's has removed it since its folder was listed: no walk
    /// finds it.
    gone: std.atomic.Value(bool) = .init(false),

    fn len(file: *const File) u64 {
        return switch (file.bytes) {
            .held => |held| held.len,
            .made => |made| made.len,
        };
    }
};

/// The far end's tree: `lib/`, the library's directory, its `audio/`, and in it the files, in
/// the order they were handed over.
pub const Far = struct {
    files: []const File,
    /// The file whose reads past its first bytes are held while `hold` is set.
    held_file: usize = 0,
    hold: std.atomic.Value(bool) = .init(false),
    /// Such a read is being held.
    holding: std.atomic.Value(bool) = .init(false),
    attached: std.atomic.Value(bool) = .init(false),
    walks: std.atomic.Value(u32) = .init(0),
    /// Bytes of files given to reads.
    given: std.atomic.Value(u32) = .init(0),
    /// The last line written to `ctl`, and how many were: the count is stored after the
    /// line, so a reader that sees it sees the line whole.
    said: [256]u8 = undefined,
    said_len: usize = 0,
    lines: std.atomic.Value(u32) = .init(0),

    pub const Node = u8;
    const root: Node = 0;
    const lib: Node = 1;
    const lib_dir: Node = 2;
    const audio: Node = 3;
    const ctl: Node = 4;
    /// The first file's; each after it is the next.
    const first_file: Node = 5;

    fn isDir(node: Node) bool {
        return node <= audio;
    }

    fn fileOf(self: *const Far, node: Node) ?*const File {
        return if (node < first_file) null else &self.files[node - first_file];
    }

    fn nameOf(self: *const Far, node: Node) []const u8 {
        return switch (node) {
            root => "/",
            lib => "lib",
            lib_dir => library,
            audio => "audio",
            ctl => "ctl",
            else => self.fileOf(node).?.name,
        };
    }

    /// A directory's `i`th entry; null past its last.
    fn child(self: *const Far, node: Node, i: usize) ?Node {
        return switch (node) {
            root => ([_]?Node{ lib, ctl, null })[@min(i, 2)],
            lib => if (i == 0) lib_dir else null,
            lib_dir => if (i == 0) audio else null,
            audio => if (i < self.files.len) first_file + @as(Node, @intCast(i)) else null,
            else => null,
        };
    }

    fn qid(self: *const Far, node: Node) p.Qid {
        return .{ .type = if (isDir(node)) p.qid_type.dir else p.qid_type.file, .version = if (self.fileOf(node)) |file| file.version.load(.acquire) else 1, .path = node };
    }

    fn statOf(self: *const Far, node: Node) p.Stat {
        const length = if (self.fileOf(node)) |file| file.len() + file.grown.load(.acquire) else 0;
        return .{ .type = 0, .dev = 0, .qid = self.qid(node), .mode = if (isDir(node)) p.dm.dir | 0o555 else 0o444, .atime = 0, .mtime = 0, .length = length, .name = self.nameOf(node), .uid = "", .gid = "", .muid = "" };
    }

    pub fn attach(self: *Far, _: []const u8, _: server.Peer, _: server.Token) server.Answer(server.Attached(Node)) {
        self.attached.store(true, .release);
        return .{ .done = .{ .node = root, .qid = self.qid(root) } };
    }

    pub fn walk(self: *Far, _: Node, from: Node, names: []const []const u8, qids: *[p.max_walk_names]p.Qid, _: server.Token) server.Answer(server.Walked(Node)) {
        _ = self.walks.fetchAdd(1, .release);
        var at = from;
        for (names, 0..) |name, i| {
            var c: usize = 0;
            at = while (self.child(at, c)) |next| : (c += 1) {
                const gone = if (self.fileOf(next)) |file| file.gone.load(.acquire) else false;
                if (!gone and std.mem.eql(u8, self.nameOf(next), name)) break next;
            } else return if (i == 0) .{ .refused = .no_such_file } else .{ .done = .{ .count = @intCast(i), .node = at } };
            qids[i] = self.qid(at);
        }
        return .{ .done = .{ .count = @intCast(names.len), .node = at } };
    }

    pub fn stat(self: *Far, node: Node, _: []u8, _: server.Token) server.Answer(p.Stat) {
        return .{ .done = self.statOf(node) };
    }

    pub fn open(self: *Far, node: Node, _: u8, _: server.Token) server.Answer(server.Opened(Node)) {
        return .{ .done = .{ .node = node, .qid = self.qid(node), .iounit = 0 } };
    }

    pub fn create(_: *Far, _: Node, _: []const u8, _: u32, _: u8, _: server.Token) server.Answer(server.Opened(Node)) {
        return .{ .refused = .read_only };
    }

    pub fn read(self: *Far, node: Node, offset: u64, into: []u8, _: server.Token) server.Answer(u32) {
        if (isDir(node)) {
            // a directory's entries, whole, from the start
            if (offset != 0) return .{ .done = 0 };
            var n: usize = 0;
            var c: usize = 0;
            while (self.child(node, c)) |entry| : (c += 1) n += (ninep.codec.encodeStat(into[n..], self.statOf(entry)) catch break).len;
            return .{ .done = @intCast(n) };
        }
        const file = self.fileOf(node) orelse return .{ .done = 0 };
        // a read past the file's start held while the test says: one the deck has in flight
        // for as long as the test likes, within its deadline
        if (node == first_file + self.held_file and offset != 0 and self.hold.load(.acquire)) {
            self.holding.store(true, .release);
            while (self.hold.load(.acquire)) far.sleepMs(2);
            self.holding.store(false, .release);
        }
        if (offset >= file.len()) return .{ .done = 0 };
        const n: usize = @intCast(@min(into.len, file.len() - offset));
        switch (file.bytes) {
            .held => |held| @memcpy(into[0..n], held[@intCast(offset)..][0..n]),
            .made => |made| made.at(offset, into[0..n]),
        }
        _ = self.given.fetchAdd(@intCast(n), .release);
        return .{ .done = @intCast(n) };
    }

    pub fn write(self: *Far, node: Node, offset: u64, bytes: []const u8, _: server.Token) server.Answer(u32) {
        if (node != ctl or offset != 0 or bytes.len > self.said.len) return .{ .refused = .read_only };
        @memcpy(self.said[0..bytes.len], bytes);
        self.said_len = bytes.len;
        _ = self.lines.fetchAdd(1, .release);
        return .{ .done = @intCast(bytes.len) };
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
const FarLink = ninep.link.Server(Far, .{ .fids = 16, .pending = deck.config.files.peer_in_flight }, msize);

/// The far end: one connection accepted on the loopback and answered until it ends. Its value
/// is large: it belongs in placed memory.
pub const FarEnd = struct {
    listener: i32,
    connection: std.atomic.Value(i32) = .init(-1),
    finished: std.atomic.Value(bool) = .init(false),
    far: Far,
    link: FarLink = undefined,

    pub fn run(self: *FarEnd) void {
        defer self.finished.store(true, .release);
        const rc = linux.accept4(self.listener, null, null, linux.SOCK.CLOEXEC);
        if (linux.errno(rc) != .SUCCESS) return;
        const fd: i32 = @intCast(rc);
        self.connection.store(fd, .release);
        defer os.sys.close(fd);
        self.link.init();
        while (true) {
            // every whole message that has arrived, and each reply as it is ready
            while (true) {
                switch (self.link.step(&self.far)) {
                    .answered => continue,
                    .drop => return,
                    .idle => {},
                }
                const bytes = self.link.pending() orelse break;
                if (!writeAll(fd, bytes)) return;
                self.link.sent(bytes.len);
            }
            const space = self.link.space();
            if (space.len == 0) return;
            const got = linux.read(fd, space.ptr, space.len);
            if (linux.errno(got) != .SUCCESS or got == 0) return;
            self.link.arrived(got);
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

/// The loopback up for the case where it is down, as on the emulator's test machine, and
/// down again after: whether it was brought up here.
pub fn loopbackUp() !bool {
    var flags: [16]u8 = undefined;
    const text = std.mem.trimEnd(u8, os.sys.readFile("/sys/class/net/lo/flags", &flags).whole, "\n");
    if (try std.fmt.parseInt(u32, text[2..], 16) & 1 == 1) return false;
    try testing.expectEqual(linux.E.SUCCESS, os.net.bringUp("lo"));
    return true;
}

pub fn loopbackDown() void {
    var request: extern struct { name: [16]u8, flags: u16, pad: [22]u8 } = undefined;
    @memset(std.mem.asBytes(&request), 0);
    @memcpy(request.name[0..2], "lo");
    const sock = linux.socket(linux.AF.INET, linux.SOCK.DGRAM | linux.SOCK.CLOEXEC, 0);
    if (linux.errno(sock) != .SUCCESS) return;
    defer os.sys.close(@intCast(sock));
    if (os.sys.ioctl(@intCast(sock), 0x8913, @intFromPtr(&request)) != .SUCCESS) return;
    request.flags &= ~@as(u16, 1);
    _ = os.sys.ioctl(@intCast(sock), 0x8914, @intFromPtr(&request));
}

/// The desktop's port bound and not listening, so that a case may first see it refuse.
pub fn bindPort() !i32 {
    const rc = linux.socket(linux.AF.INET, linux.SOCK.STREAM | linux.SOCK.CLOEXEC, 0);
    try testing.expectEqual(linux.E.SUCCESS, linux.errno(rc));
    const fd: i32 = @intCast(rc);
    errdefer os.sys.close(fd);
    const one: c_int = 1;
    try testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.setsockopt(fd, linux.SOL.SOCKET, linux.SO.REUSEADDR, std.mem.asBytes(&one), @sizeOf(c_int))));
    const address: linux.sockaddr.in = .{ .port = std.mem.nativeToBig(u16, port), .addr = std.mem.nativeToBig(u32, 0x7F00_0001) };
    try testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.bind(fd, @ptrCast(&address), @sizeOf(linux.sockaddr.in))));
    return fd;
}

/// Wait until the disk thread says the desktop is in this state.
pub fn awaitPeer(shared: *Disk.Shared, want: deck.net.Outgoing.State, within_ns: u64) !deck.net.Outgoing {
    const until = os.sys.monotonicNs() + within_ns;
    var is: deck.net.Outgoing = undefined;
    while (os.sys.monotonicNs() < until) {
        if (shared.peer.read(&is) != null and is.state == want) return is;
        far.sleepMs(5);
    }
    return error.TestUnexpectedResult;
}

/// The browser at the desktop's libraries, once the desktop is a source there.
pub fn enter(shared: *Disk.Shared) !View {
    return bench.browseTo(shared, .peer);
}

/// The browser at the library's audio.
pub fn enterAudio(shared: *Disk.Shared) !View {
    var page = try enter(shared);
    for (0..2) |_| page = try bench.browse(shared, .{ .enter = .{ .generation = page.generation, .row = 0 } }, page.generation);
    return page;
}

/// LOAD of a row of the page shown.
pub fn load(shared: *Disk.Shared, deck_of: @import("board").Deck, request: u32, page: *const View, row: u8) !void {
    try testing.expect(shared.requests.push(&.{ .load = .{ .deck = deck_of, .request = request, .choice = .{ .generation = page.generation, .row = row } } }));
    os.sys.signal(shared.wake);
}

/// The desktop serving, reached, and the disk thread running: what every case of a file it
/// serves begins with and ends with. A value in placed memory, begun once a case.
pub const Session = struct {
    brought: bool,
    listener: i32,
    thread: std.Thread,
    peers: core.rt.PublishedList(deck.net.Found, deck.config.net.peers),
    end: FarEnd,
    running: bench.Running,

    pub fn begin(self: *Session, files: []const File) !void {
        self.brought = try loopbackUp();
        errdefer if (self.brought) loopbackDown();
        self.listener = try bindPort();
        errdefer os.sys.close(self.listener);
        try testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.listen(self.listener, 1)));
        self.end = .{ .listener = self.listener, .far = .{ .files = files } };
        self.thread = try std.Thread.spawn(.{}, FarEnd.run, .{&self.end});
        errdefer self.join();
        self.peers = .{};
        try testing.expect(self.peers.publish(&.{found}));
        try self.running.beginWith(.{ .peers = &self.peers, .ours = ours });
        errdefer self.running.end();
        _ = try awaitPeer(&self.running.shared, .present, 15 * std.time.ns_per_s);
    }

    /// On every way out: a far end still waiting to accept is woken, and joined.
    fn join(self: *Session) void {
        _ = linux.shutdown(self.listener, linux.SHUT.RDWR);
        self.thread.join();
    }

    pub fn finish(self: *Session) void {
        self.running.end();
        self.join();
        os.sys.close(self.listener);
        if (self.brought) loopbackDown();
    }
};
