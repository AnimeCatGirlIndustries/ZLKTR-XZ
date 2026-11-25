//! A peer: another device's files, read over one 9P session. This is its session's glue,
//! with no I/O of its own: zlktr-core's opening and then its client machine in the middle,
//! the bytes to send held until the caller has sent them, and the bytes received gathered
//! into whole messages and handed over. The caller owns the socket and the ring: it sends
//! what `pending` gives and says how much went (`sent`), and receives into `space` and says
//! how much came (`arrived`); then takes what happened (`next`) until nothing has
//! (docs/components/deck/notes/files-plan.md, A 9P source).
//!
//! One session, one socket. A session that ends, for whatever reason, ends every request
//! with it: the volume has left, as a pulled stick's has.
const std = @import("std");
const core = @import("zlktr_core");

const ninep = core.ninep;
const client = ninep.client;
const opening = ninep.opening;
const header = ninep.header;

pub const Uid = core.ids.Uid;
pub const Proof = opening.Proof;
pub const Random = ninep.pairing.Random;
pub const Request = client.Request;
pub const Done = client.Done;
pub const File = client.File;
pub const Token = client.Token;

/// Why a session is over.
pub const Ended = union(enum) {
    /// The client machine's end: the socket closed, a late request, bytes that are no 9P.
    session: client.End,
    /// The opening did not make a session: refused, the wrong code, an impostor.
    opening: opening.Failed,
};

pub fn Peer(comptime capacity: client.Capacity, comptime msize: u32) type {
    comptime std.debug.assert(msize >= core.constants.ninep.msize_min);
    const Client = client.Client(capacity);
    return struct {
        const Self = @This();

        pub const Event = union(enum) {
            /// Nothing more until more bytes are sent or arrive.
            none,
            /// The opening made a session: requests may be submitted.
            opened: opening.Session,
            /// A request's result.
            done: struct { token: Token, done: Done },
            /// The session is over, and every request with it: said once.
            ended: Ended,
        };

        phase: union(enum) {
            /// No socket yet.
            idle,
            opening: opening.Opening,
            session: Client,
            ended: Ended,
        } = .idle,
        /// The end not yet said through `next`.
        unsaid: bool = false,
        /// What is to be sent: `out[sent..due]`.
        out: [Client.outBytes(msize)]u8 = undefined,
        due: usize = 0,
        sent_bytes: usize = 0,
        /// What has arrived: `in[0..have]`, whole messages and the start of the next.
        in: [msize]u8 = undefined,
        have: usize = 0,

        /// The socket is connected: the opening begins, with what proves this device to the
        /// far one, asking `asked` as the message size, at most the buffers' `msize`. `aname`
        /// and a typed code are borrowed until the opening ends.
        pub fn begin(self: *Self, ours: Uid, aname: []const u8, proof: Proof, random: Random, asked: u32) void {
            std.debug.assert(aname.len + 64 <= self.out.len and asked <= msize);
            self.* = .{ .phase = .{ .opening = .init(ours, asked, aname, proof, random) } };
        }

        /// A request for the session; `full` or `refused` as the machine says, and `ended`
        /// when there is no session to take it.
        pub fn submit(self: *Self, request: Request) client.Submit {
            return switch (self.phase) {
                .session => |*machine| machine.submit(request),
                .idle, .opening => .{ .full = .requests },
                .ended => .{ .ended = .closed },
            };
        }

        /// A request is given up: its result never comes, and nothing it borrowed is used.
        pub fn forget(self: *Self, token: Token) void {
            switch (self.phase) {
                .session => |*machine| machine.forget(token),
                else => {},
            }
        }

        /// A request's deadline has passed: core's client flushes it and the session goes on
        /// (its C8); asked again while its flush is unanswered, the far end has stopped answering
        /// and the session ends `late`.
        pub fn late(self: *Self, token: Token) void {
            switch (self.phase) {
                .session => |*machine| if (machine.late(token)) |why| self.end(.{ .session = why }),
                .opening => |*o| {
                    o.closed();
                    self.end(.{ .session = .late });
                },
                else => {},
            }
        }

        /// The socket ended or failed.
        pub fn closed(self: *Self) void {
            switch (self.phase) {
                .session => |*machine| machine.closed(),
                .opening => |*o| o.closed(),
                .idle, .ended => return,
            }
            self.end(.{ .session = .closed });
        }

        /// The bytes to send next, or null when none are due. The caller sends from their
        /// start and says how many went.
        pub fn pending(self: *Self) ?[]const u8 {
            if (self.sent_bytes == self.due) {
                self.sent_bytes = 0;
                self.due = 0;
                const sending = switch (self.phase) {
                    .opening => |*o| o.send(&self.out),
                    .session => |*machine| machine.send(&self.out),
                    .idle, .ended => return null,
                };
                switch (sending) {
                    .idle => return null,
                    .ended => |why| {
                        self.end(.{ .session = why });
                        return null;
                    },
                    .message => |m| {
                        // the head is written in `out`; a body that lies elsewhere follows it
                        const at = @intFromPtr(m.head.ptr) - @intFromPtr(&self.out);
                        @memcpy(self.out[at + m.head.len ..][0..m.body.len], m.body);
                        self.sent_bytes = at;
                        self.due = at + m.head.len + m.body.len;
                    },
                }
            }
            return self.out[self.sent_bytes..self.due];
        }

        /// `n` of the bytes `pending` gave were sent.
        pub fn sent(self: *Self, n: usize) void {
            std.debug.assert(self.sent_bytes + n <= self.due);
            self.sent_bytes += n;
        }

        /// Where the next bytes received go.
        pub fn space(self: *Self) []u8 {
            return self.in[self.have..];
        }

        /// `n` bytes were received into `space`.
        pub fn arrived(self: *Self, n: usize) void {
            std.debug.assert(self.have + n <= self.in.len);
            self.have += n;
        }

        /// What happened: one whole message taken, or the session's end said; `none` when
        /// nothing more can be until bytes go or come.
        pub fn next(self: *Self) Event {
            if (self.unsaid) {
                self.unsaid = false;
                return .{ .ended = self.phase.ended };
            }
            while (true) {
                switch (self.phase) {
                    .opening, .session => {},
                    .idle, .ended => return .none,
                }
                if (self.have < 4) return .none;
                const size = header.frameSize(self.in[0..4], msize) catch {
                    self.end(.{ .session = .malformed });
                    return self.next();
                };
                if (self.have < size) return .none;
                const event = self.take(self.in[0..size]);
                // what follows the message moves to the buffer's start
                std.mem.copyForwards(u8, self.in[0 .. self.have - size], self.in[size..self.have]);
                self.have -= size;
                if (event != .none) return event;
            }
        }

        /// One whole message handed to the machine of the phase.
        fn take(self: *Self, message: []const u8) Event {
            switch (self.phase) {
                .opening => |*o| switch (o.receive(message)) {
                    .more => return .none,
                    .session => |session| {
                        self.phase = .{ .session = .init(session.msize) };
                        return .{ .opened = session };
                    },
                    .failed => |why| {
                        self.phase = .{ .ended = .{ .opening = why } };
                        return .{ .ended = .{ .opening = why } };
                    },
                },
                .session => |*machine| switch (machine.receive(message)) {
                    .none => return .none,
                    .done => |d| return .{ .done = .{ .token = d.token, .done = d.done } },
                    .ended => |why| {
                        self.phase = .{ .ended = .{ .session = why } };
                        return .{ .ended = .{ .session = why } };
                    },
                },
                .idle, .ended => return .none,
            }
        }

        /// The session is over, to be said by the next `next`.
        fn end(self: *Self, why: Ended) void {
            if (self.phase == .ended) return;
            self.phase = .{ .ended = why };
            self.unsaid = true;
        }
    };
}

// ---- tests: zlktr-core's server machine as the far end, in memory

const testing = std.testing;
const server = ninep.server;
const p = ninep.protocol;
const cpace = ninep.pairing;

const our_uid: Uid = .from(0x5555_6666_7777_8888);
const their_uid: Uid = .from(0x1111_2222_3333_4444);
const small = 64 * 1024;

/// The far end's tree: a root (0) holding one file, `a tone.wav` (1), whose bytes say
/// their own place; and the code its screen shows.
const Far = struct {
    pub const Node = u32;
    shown: ?cpace.Shown = null,
    kept: ?cpace.Key = null,

    const name = "a tone.wav";
    const length = 100_000;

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
        if (from != 0 or names.len != 1 or !std.mem.eql(u8, names[0], name)) return .{ .refused = .no_such_file };
        qids[0] = qid(1);
        return .{ .done = .{ .count = 1, .node = 1 } };
    }

    pub fn stat(_: *Far, node: Node, _: []u8, _: server.Token) server.Answer(p.Stat) {
        return .{ .done = .{ .type = 0, .dev = 0, .qid = qid(node), .mode = 0o444, .atime = 0, .mtime = 0, .length = if (node == 1) length else 0, .name = "", .uid = "", .gid = "", .muid = "" } };
    }

    pub fn open(_: *Far, node: Node, _: u8, _: server.Token) server.Answer(server.Opened(Node)) {
        return .{ .done = .{ .node = node, .qid = qid(node), .iounit = 0 } };
    }

    pub fn create(_: *Far, _: Node, _: []const u8, _: u32, _: u8, _: server.Token) server.Answer(server.Opened(Node)) {
        return .{ .refused = .read_only };
    }

    pub fn read(_: *Far, _: Node, offset: u64, into: []u8, _: server.Token) server.Answer(u32) {
        if (offset >= length) return .{ .done = 0 };
        const n: usize = @intCast(@min(into.len, length - offset));
        for (into[0..n], 0..) |*b, i| b.* = byteAt(offset + i);
        return .{ .done = @intCast(n) };
    }

    pub fn write(_: *Far, _: Node, _: u64, _: []const u8, _: server.Token) server.Answer(u32) {
        return .{ .refused = .read_only };
    }

    pub fn remove(_: *Far, _: Node, _: server.Token) server.Answer(void) {
        return .{ .refused = .read_only };
    }

    pub fn wstat(_: *Far, _: Node, _: p.Stat, _: server.Token) server.Answer(void) {
        return .{ .refused = .read_only };
    }

    pub fn clunk(_: *Far, _: Node) void {}
    pub fn forget(_: *Far, _: server.Token) void {}

    pub fn pairing(self: *Far, _: Uid) server.Pairing {
        return .{ .server = their_uid, .shown = if (self.shown) |*s| s else null, .session = self.kept, .now = .from(1_000_000_000), .random = @splat(0x5A) };
    }

    pub fn keepSession(self: *Far, _: Uid, key: *const cpace.Key) void {
        self.kept = key.*;
    }
};

const FarServer = server.Server(Far, .{ .fids = 8, .pending = 4 });
const TestPeer = Peer(.{ .files = 2, .requests = 2 }, small);

/// A peer and its far end, joined by a socket that carries a few bytes at a time each way:
/// what one end sends arrives at the other in pieces, as a socket may give it.
const Rig = struct {
    tree: Far = .{},
    far: FarServer = .init(small),
    peer: TestPeer = .{},
    /// What the far end is to receive, and its replies on their way back.
    to_far: [small]u8 = undefined,
    to_far_len: usize = 0,
    reply: [small]u8 = undefined,
    back: [small]u8 = undefined,
    back_len: usize = 0,
    /// The most bytes a send or a receive moves.
    piece: usize,

    fn make(piece: usize) !*Rig {
        const rig = try testing.allocator.create(Rig);
        rig.* = .{ .piece = piece };
        return rig;
    }

    fn destroy(self: *Rig) void {
        testing.allocator.destroy(self);
    }

    /// Bytes go each way, a piece at a time, until the peer says something.
    fn step(self: *Rig) !TestPeer.Event {
        var turns: u32 = 0;
        while (turns < 100_000) : (turns += 1) {
            const event = self.peer.next();
            if (event != .none) return event;
            if (self.peer.pending()) |bytes| {
                const n = @min(bytes.len, self.piece);
                @memcpy(self.to_far[self.to_far_len..][0..n], bytes[0..n]);
                self.to_far_len += n;
                self.peer.sent(n);
                // a whole request at the far end: answered
                if (self.to_far_len >= 4) {
                    const size = try header.frameSize(self.to_far[0..4], small);
                    if (self.to_far_len >= size) {
                        switch (self.far.answer(&self.tree, self.to_far[0..size], &self.reply)) {
                            .reply => |r| {
                                @memcpy(self.back[self.back_len..][0..r.len], r);
                                self.back_len += r.len;
                            },
                            else => {},
                        }
                        std.mem.copyForwards(u8, self.to_far[0 .. self.to_far_len - size], self.to_far[size..self.to_far_len]);
                        self.to_far_len -= size;
                    }
                }
                continue;
            }
            if (self.back_len == 0) return .none;
            const into = self.peer.space();
            const n = @min(self.back_len, self.piece, into.len);
            @memcpy(into[0..n], self.back[0..n]);
            self.peer.arrived(n);
            std.mem.copyForwards(u8, self.back[0 .. self.back_len - n], self.back[n..self.back_len]);
            self.back_len -= n;
        }
        return error.TestUnexpectedResult;
    }

    /// A session opened by the code the far end's screen shows.
    fn open(self: *Rig) !opening.Session {
        self.tree.shown = cpace.Shown.issue(123_456, .from(1_000_000_000));
        self.peer.begin(our_uid, "", .{ .code = "123456" }, @splat(0x22), small);
        return (try self.step()).opened;
    }
};

test "a session opened by the code the far end shows, over a socket that gives a few bytes at a time; a file opened, read whole, closed" {
    for ([_]usize{ 7, 1500, small }) |piece| {
        const rig = try Rig.make(piece);
        defer rig.destroy();
        const session = try rig.open();
        try testing.expectEqual(their_uid, session.server);
        try testing.expectEqual(@as(u32, small), session.msize);

        _ = rig.peer.submit(.{ .open = .{ .path = Far.name, .access = .read } });
        const opened = (try rig.step()).done.done.opened;
        try testing.expectEqual(@as(u64, Far.length), opened.bytes);
        try testing.expectEqual(@as(u32, 3), opened.version);
        // a page's worth and more: asked on across messages by the machine
        var into: [60_000]u8 = undefined;
        _ = rig.peer.submit(.{ .read = .{ .file = opened.file, .offset = 50_000, .into = &into } });
        const got = (try rig.step()).done.done.read;
        try testing.expectEqual(@as(u32, 50_000), got);
        for (into[0..got], 0..) |b, i| try testing.expectEqual(Far.byteAt(50_000 + i), b);
        _ = rig.peer.submit(.{ .close = opened.file });
        try testing.expect((try rig.step()).done.done == .ok);
    }
}

test "a name the far end does not hold is refused and the session goes on; the wrong code ends the opening; the socket's end ends the session, said once" {
    const rig = try Rig.make(1500);
    defer rig.destroy();
    _ = try rig.open();
    _ = rig.peer.submit(.{ .open = .{ .path = "not there.wav", .access = .read } });
    try testing.expectEqual(@as(?core.Refusal, .no_such_file), (try rig.step()).done.done.refused);

    rig.peer.closed();
    try testing.expectEqual(TestPeer.Event{ .ended = .{ .session = .closed } }, rig.peer.next());
    try testing.expectEqual(TestPeer.Event.none, rig.peer.next());
    try testing.expect(rig.peer.submit(.{ .open = .{ .path = Far.name, .access = .read } }) == .ended);
    try testing.expectEqual(@as(?[]const u8, null), rig.peer.pending());

    const wrong = try Rig.make(1500);
    defer wrong.destroy();
    wrong.tree.shown = cpace.Shown.issue(123_456, .from(1_000_000_000));
    wrong.peer.begin(our_uid, "", .{ .code = "654321" }, @splat(0x22), small);
    const failed = (try wrong.step()).ended;
    try testing.expect(failed == .opening);
}

test "a request past its deadline is flushed and the session goes on; asked late again with its flush unanswered, the session ends; bytes that are no message end it too" {
    const rig = try Rig.make(1500);
    defer rig.destroy();
    _ = try rig.open();
    _ = rig.peer.submit(.{ .open = .{ .path = Far.name, .access = .read } });
    const opened = (try rig.step()).done.done.opened;
    // a read given up before its reply is taken: flushed, and the session goes on
    var page: [512]u8 = undefined;
    const asked = rig.peer.submit(.{ .read = .{ .file = opened.file, .offset = 0, .into = &page } });
    // sent, and the far end never given it: no reply will come
    const out = rig.peer.pending().?;
    rig.peer.sent(out.len);
    rig.peer.late(asked.token);
    try testing.expectEqual(TestPeer.Event.none, rig.peer.next());
    // asked late again, its flush not yet answered: the far end has stopped answering
    rig.peer.late(asked.token);
    try testing.expectEqual(TestPeer.Event{ .ended = .{ .session = .late } }, rig.peer.next());

    const garbled = try Rig.make(1500);
    defer garbled.destroy();
    _ = try garbled.open();
    // a size field under a header's length
    const into = garbled.peer.space();
    @memcpy(into[0..4], &[_]u8{ 2, 0, 0, 0 });
    garbled.peer.arrived(4);
    try testing.expectEqual(TestPeer.Event{ .ended = .{ .session = .malformed } }, garbled.peer.next());
}
