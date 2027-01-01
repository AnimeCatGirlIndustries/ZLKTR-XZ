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
const Place = ninep.tree.Place;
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

/// The far end's tree: the places core gives every tree, `device` empty, with a `ctl` its root
/// does not list; and in `audio/` the files, in the order they were handed over.
pub const Far = struct {
    files: []const File,
    /// While `hold` is set, the reads of `held_file` from its byte `hold_from` on are kept and
    /// not answered, everything else going on. Cleared, they are answered: the last asked
    /// first, so that none comes in the order it was asked. What a case sets beside `hold` it
    /// sets before it.
    hold: std.atomic.Value(bool) = .init(false),
    held_file: usize = 0,
    hold_from: u64 = 1,
    /// The reads kept are answered when the deck gives one of them up, just before its flush is
    /// taken: replies to requests it wants no more.
    answer_at_flush: bool = false,
    held: [held_most]Held = undefined,
    /// How many are kept now.
    holding: std.atomic.Value(u32) = .init(0),
    /// The files read, in the order their reads came, by their place among `files`.
    reads: [4096]u8 = undefined,
    read_count: std.atomic.Value(u32) = .init(0),
    attached: std.atomic.Value(bool) = .init(false),
    walks: std.atomic.Value(u32) = .init(0),
    /// Bytes of files given to reads.
    given: std.atomic.Value(u32) = .init(0),
    /// The last line written to `ctl`, and how many were: the count is stored after the
    /// line, so a reader that sees it sees the line whole.
    said: [256]u8 = undefined,
    said_len: usize = 0,
    lines: std.atomic.Value(u32) = .init(0),

    const held_most = deck.config.files.peer_in_flight;
    const Held = struct { token: server.Token, offset: u64, into: []u8 };

    pub const Node = union(enum) {
        place: Place,
        ctl,
        /// By its place among `files`.
        file: u8,
    };
    const places: ninep.tree.Tree = .{ .lib = true, .library = library.* };
    /// The most bytes of `audio/`'s listing: a case hands over a few files.
    const listing_most = 4096;

    /// A path of the case's own has the top bit set, so that none is a place's.
    fn qid(self: *const Far, node: Node) p.Qid {
        return switch (node) {
            .place => |place| ninep.tree.qid(place),
            .ctl => .{ .type = p.qid_type.file, .version = 1, .path = 1 << 63 },
            .file => |i| self.fileStat(i).qid,
        };
    }

    fn fileStat(self: *const Far, i: u8) p.Stat {
        const file = &self.files[i];
        return core.listing.stat(.{
            .name = file.name,
            .directory = false,
            .bytes = file.len() + file.grown.load(.acquire),
            .version = file.version.load(.acquire),
        }, 1 << 63 | (@as(u64, i) + 1));
    }

    pub fn attach(self: *Far, _: []const u8, _: server.Peer, _: server.Token) server.Answer(server.Attached(Node)) {
        self.attached.store(true, .release);
        return .{ .done = .{ .node = .{ .place = .root }, .qid = ninep.tree.qid(.root) } };
    }

    pub fn walk(self: *Far, root: Node, from: Node, names: []const []const u8, qids: *[p.max_walk_names]p.Qid, _: server.Token) server.Answer(server.Walked(Node)) {
        _ = self.walks.fetchAdd(1, .release);
        var at = from;
        for (names, 0..) |name, i| {
            const why = switch (self.step(root.place, at, name)) {
                .to => |to| {
                    at = to;
                    qids[i] = self.qid(at);
                    continue;
                },
                .refused => |why| why,
            };
            return if (i == 0) .{ .refused = why } else .{ .done = .{ .count = @intCast(i), .node = at } };
        }
        return .{ .done = .{ .count = @intCast(names.len), .node = at } };
    }

    /// One name walked: where it leads, or why not. An attach gives a place alone.
    fn step(self: *const Far, root: Place, at: Node, name: []const u8) union(enum) { to: Node, refused: core.Refusal } {
        const from = switch (at) {
            .place => |place| place,
            .ctl, .file => return .{ .refused = .not_a_directory },
        };
        if (from == .root and std.mem.eql(u8, name, "ctl")) return .{ .to = .ctl };
        return switch (places.step(from, name, root)) {
            .place => |place| .{ .to = .{ .place = place } },
            .below => for (self.files, 0..) |*file, i| {
                if (!file.gone.load(.acquire) and std.mem.eql(u8, file.name, name)) break .{ .to = .{ .file = @intCast(i) } };
            } else .{ .refused = .no_such_file },
            .no_such_file => .{ .refused = .no_such_file },
            .not_a_directory => .{ .refused = .not_a_directory },
        };
    }

    pub fn stat(self: *Far, node: Node, text: []u8, _: server.Token) server.Answer(p.Stat) {
        return .{ .done = switch (node) {
            .place => |place| places.stat(place, 0, text).?,
            .ctl => core.listing.stat(.{ .name = "ctl", .directory = false, .bytes = 0, .version = 1 }, self.qid(.ctl).path),
            .file => |i| self.fileStat(i),
        } };
    }

    pub fn open(self: *Far, node: Node, mode: u8, _: server.Token) server.Answer(server.Opened(Node)) {
        const allowed = if (node == .ctl) mode == p.open_mode.write else ninep.tree.opensToRead(mode);
        if (!allowed) return .{ .refused = .read_only };
        return .{ .done = .{ .node = node, .qid = self.qid(node), .iounit = 0 } };
    }

    pub fn create(_: *Far, _: Node, _: []const u8, _: u32, _: u8, _: server.Token) server.Answer(server.Opened(Node)) {
        return .{ .refused = .read_only };
    }

    pub fn read(self: *Far, node: Node, offset: u64, into: []u8, token: server.Token) server.Answer(u32) {
        const file = switch (node) {
            .file => |i| &self.files[i],
            .ctl => return .{ .done = 0 },
            .place => |place| switch (place) {
                .device => return .{ .done = 0 },
                .audio => return self.readAudio(offset, into),
                else => {
                    const n = places.read(place, 0, offset, into) catch return .{ .refused = .malformed };
                    return .{ .done = @intCast(n) };
                },
            },
        };
        const count = self.read_count.load(.monotonic);
        if (count < self.reads.len) {
            self.reads[count] = node.file;
            self.read_count.store(count + 1, .release);
        }
        if (self.hold.load(.acquire) and node.file == self.held_file and offset >= self.hold_from) {
            const kept = self.holding.load(.monotonic);
            self.held[kept] = .{ .token = token, .offset = offset, .into = into };
            self.holding.store(kept + 1, .release);
            return .pending;
        }
        return .{ .done = self.give(file, offset, into) };
    }

    /// A file's bytes at `offset`, as many as it has there.
    fn give(self: *Far, file: *const File, offset: u64, into: []u8) u32 {
        if (offset >= file.len()) return 0;
        const n: usize = @intCast(@min(into.len, file.len() - offset));
        switch (file.bytes) {
            .held => |held| @memcpy(into[0..n], held[@intCast(offset)..][0..n]),
            .made => |made| made.at(offset, into[0..n]),
        }
        _ = self.given.fetchAdd(@intCast(n), .release);
        return @intCast(n);
    }

    fn readAudio(self: *const Far, offset: u64, into: []u8) server.Answer(u32) {
        var bytes: [listing_most]u8 = undefined;
        var len: usize = 0;
        for (0..self.files.len) |i| len += (ninep.codec.encodeStat(bytes[len..], self.fileStat(@intCast(i))) catch @panic("a case's files are more than listing_most holds")).len;
        const entries = ninep.codec.wholeStats(bytes[0..len], offset, into.len) catch return .{ .refused = .malformed };
        @memcpy(into[0..entries.len], entries);
        return .{ .done = @intCast(entries.len) };
    }

    pub fn write(self: *Far, node: Node, offset: u64, bytes: []const u8, _: server.Token) server.Answer(u32) {
        if (node != .ctl or offset != 0 or bytes.len > self.said.len) return .{ .refused = .read_only };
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

    /// A request given up by the deck: one kept is kept no more.
    pub fn forget(self: *Far, token: server.Token) void {
        const kept = self.holding.load(.monotonic);
        for (self.held[0..kept], 0..) |*one, i| if (std.meta.eql(one.token, token)) {
            std.mem.copyForwards(Held, self.held[i .. kept - 1], self.held[i + 1 .. kept]);
            return self.holding.store(kept - 1, .release);
        };
    }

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
                if (!self.far.hold.load(.acquire) or (self.far.answer_at_flush and self.flushNext())) self.answerHeld();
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
            // with reads kept, the case may let them go before the deck says anything more
            if (self.far.holding.load(.monotonic) != 0) {
                var waits = [_]linux.pollfd{.{ .fd = fd, .events = linux.POLL.IN, .revents = 0 }};
                if (linux.poll(&waits, 1, 2) == 0) continue;
            }
            if (space.len == 0) return;
            const got = linux.read(fd, space.ptr, space.len);
            if (linux.errno(got) != .SUCCESS or got == 0) return;
            self.link.arrived(got);
        }
    }

    /// Whether the next message the deck sent gives a request up.
    fn flushNext(self: *FarEnd) bool {
        const message = self.link.peek() orelse return false;
        return message.len > 4 and message[4] == @backingInt(p.Type.tflush);
    }

    /// Every read kept answered, the last asked first.
    fn answerHeld(self: *FarEnd) void {
        var kept = self.far.holding.load(.monotonic);
        while (kept != 0) {
            kept -= 1;
            const one = self.far.held[kept];
            self.far.holding.store(kept, .release);
            const n = self.far.give(&self.far.files[self.far.held_file], one.offset, one.into);
            self.link.complete(&self.far, one.token, .{ .read = n });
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
