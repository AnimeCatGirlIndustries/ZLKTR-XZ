//! The deck's 9P tree, as zlktr-core's server machine serves it: the `Host` its connections
//! share (core docs/spec/ninep.md, The server machine; the tree is core's tree.md). Pure:
//! the network thread sets the time and fresh random bytes before it hands a message to a
//! connection's machine.
//!
//! What is served first is the root and `device` in it, whose names, walks, stats and
//! listing are core's (`ninep.tree`), and the auth file core's machine keeps; the rest
//! of the tree comes with what it serves (docs/components/deck/spec/net.md, "The 9P
//! server"). Every
//! answer is given at once: nothing waits on another thread yet.
const std = @import("std");
const core = @import("zlktr_core");
const config = @import("config");
const paired = @import("pairing.zig");

const ninep = core.ninep;
const p = ninep.protocol;
const server = ninep.server;
const Device = core.model.device.Device;
const Place = ninep.tree.Place;

pub const Uid = core.ids.Uid;

/// The places served: the root, and `device` in it.
const places: ninep.tree.Tree = .{};

/// The longest `device` record: its fixed fields, the name and the program.
const device_most = config.net.device_bytes;

pub const Host = struct {
    /// The root or `device`: a walk leads to no other place of `places`.
    pub const Node = Place;

    uid: Uid,
    /// The build this program is, as `device` says.
    program: []const u8,
    pairs: paired.Pairs = .{},
    /// Set by the thread before each message: the time, fresh random bytes, and the
    /// connections it would still take.
    now_ns: u64 = 0,
    random: [48]u8 = undefined,
    connections_free: u8 = 0,

    pub fn init(uid: Uid, program: []const u8) Host {
        return .{ .uid = uid, .program = program };
    }

    /// The `device` record now.
    fn device(self: *const Host, buffer: []u8) []const u8 {
        const d: Device = .{
            .uid = self.uid,
            .kind = .xdj_xz,
            .name = config.net.name,
            .program = self.program,
            // the tree is `device` alone and versions nothing yet; the deck reads no library,
            // and takes no rows
            .tree_version = 0,
            .schema_version = 0,
            .batch_rows = 0,
            .changes_rows = 0,
            .write_ahead_ms = 0,
            .connections_free = self.connections_free,
        };
        return d.encode(buffer) catch unreachable; // `device_most` holds the name and the program, asserted at init
    }

    fn deviceBytes(self: *const Host) u32 {
        var buffer: [device_most]u8 = undefined;
        return @intCast(self.device(&buffer).len);
    }

    pub fn attach(_: *Host, aname: []const u8, _: server.Peer, _: server.Token) server.Answer(server.Attached(Node)) {
        // the device's tree; a library's directory is a library this deck does not serve
        if (aname.len != 0) return .{ .refused = .no_such_library };
        return .{ .done = .{ .node = .root, .qid = ninep.tree.qid(.root) } };
    }

    pub fn walk(_: *Host, root: Node, from: Node, names: []const []const u8, qids: *[p.max_walk_names]p.Qid, _: server.Token) server.Answer(server.Walked(Node)) {
        var at = from;
        for (names, 0..) |name, i| {
            const why: core.Refusal = switch (places.step(at, name, root)) {
                .place => |place| {
                    at = place;
                    qids[i] = ninep.tree.qid(at);
                    continue;
                },
                .below => unreachable, // nothing is served below `audio/`, which no walk reaches
                .no_such_file => .no_such_file,
                .not_a_directory => .not_a_directory,
            };
            return if (i == 0) .{ .refused = why } else .{ .done = .{ .count = @intCast(i), .node = at } };
        }
        return .{ .done = .{ .count = @intCast(names.len), .node = at } };
    }

    pub fn stat(self: *Host, node: Node, text: []u8, _: server.Token) server.Answer(p.Stat) {
        return .{ .done = places.stat(node, self.deviceBytes(), text).? }; // the machine's `text` holds the longest name
    }

    pub fn open(_: *Host, node: Node, mode: u8, _: server.Token) server.Answer(server.Opened(Node)) {
        if (!ninep.tree.opensToRead(mode)) return .{ .refused = .read_only };
        return .{ .done = .{ .node = node, .qid = ninep.tree.qid(node), .iounit = 0 } };
    }

    pub fn create(_: *Host, _: Node, _: []const u8, _: u32, _: u8, _: server.Token) server.Answer(server.Opened(Node)) {
        return .{ .refused = .read_only };
    }

    pub fn read(self: *Host, node: Node, offset: u64, into: []u8, _: server.Token) server.Answer(u32) {
        if (node != .device) {
            const n = places.read(node, self.deviceBytes(), offset, into) catch return .{ .refused = .malformed };
            return .{ .done = @intCast(n) };
        }
        var buffer: [device_most]u8 = undefined;
        const whole = self.device(&buffer);
        if (offset >= whole.len) return .{ .done = 0 };
        const at: usize = @intCast(offset);
        const n = @min(into.len, whole.len - at);
        @memcpy(into[0..n], whole[at..][0..n]);
        return .{ .done = @intCast(n) };
    }

    pub fn write(_: *Host, _: Node, _: u64, _: []const u8, _: server.Token) server.Answer(u32) {
        return .{ .refused = .read_only };
    }

    pub fn remove(_: *Host, _: Node, _: server.Token) server.Answer(void) {
        return .{ .refused = .read_only };
    }

    pub fn wstat(_: *Host, _: Node, _: p.Stat, _: server.Token) server.Answer(void) {
        return .{ .refused = .read_only };
    }

    pub fn clunk(_: *Host, _: Node) void {}

    pub fn forget(_: *Host, _: server.Token) void {}

    pub fn pairing(self: *Host, client: Uid) server.Pairing {
        return self.pairs.forServer(self.uid, client, .from(self.now_ns), self.random);
    }

    /// What a response by the code came to, applied to the code itself: a try taken, or
    /// the code spent and its key kept. One thread serves every connection, so nothing
    /// else guards it.
    pub fn judged(self: *Host, j: server.Judged) bool {
        return self.pairs.judged(j);
    }
};

comptime {
    std.debug.assert(config.net.name.len + 64 <= device_most);
}

const testing = std.testing;

/// What one connection holds: its fids, and one request at a time (every answer is the
/// tree's, at once).
const capacity: server.Capacity = .{ .fids = config.net.fids, .pending = 1 };

/// One connection over the host, as the thread has it: core's link, the machine in it.
pub const Link = ninep.link.Server(Host, capacity, config.net.msize);

/// The machine alone, as these tests speak to it.
const Server = server.Server(Host, capacity);

/// A client made of core's codec and pairing, talking to one connection's machine.
const Rig = struct {
    host: Host,
    machine: Server = .init(config.net.msize),
    in: [config.net.msize]u8 = undefined,
    out: [Server.outBytes(config.net.msize)]u8 = undefined,
    reply: ninep.codec.Decoded = undefined,

    fn send(self: *Rig, tag: u16, message: p.Message) !p.Message {
        const bytes = try ninep.codec.encode(&self.in, config.net.msize, tag, message);
        const outcome = self.machine.answer(&self.host, bytes, &self.out);
        self.reply = try ninep.codec.decode(outcome.reply, config.net.msize);
        return self.reply.message;
    }
};

const client_uid: Uid = .from(0x5555_6666_7777_8888);
const deck_uid: Uid = .from(0x1111_2222_3333_4444);

/// Pairs the rig's client by the code its host shows, and attaches fid 1.
fn pairAndAttach(rig: *Rig) !void {
    _ = try rig.send(p.no_tag, .{ .tversion = .{ .msize = config.net.msize, .version = "9P2000" } });
    rig.host.random = @splat(0x5A);
    rig.host.pairs.pair(424_242, .from(rig.host.now_ns));
    _ = try rig.send(1, .{ .tauth = .{ .afid = 0, .uname = "5555666677778888", .aname = "" } });
    const challenge_bytes = (try rig.send(2, .{ .tread = .{ .fid = 0, .offset = 0, .count = 100 } })).rread.data;
    const challenge = try ninep.pairing.Challenge.decode(challenge_bytes[0..ninep.pairing.challenge_bytes]);
    const client = try ninep.pairing.pair("424242", challenge, client_uid, @splat(0x33));
    var response: [ninep.pairing.response_bytes]u8 = undefined;
    client.response.encode(&response);
    _ = try rig.send(3, .{ .twrite = .{ .fid = 0, .offset = 0, .data = &response } });
    const confirmation_bytes = (try rig.send(4, .{ .tread = .{ .fid = 0, .offset = 0, .count = 100 } })).rread.data;
    const confirmation = try ninep.pairing.Confirmation.decode(confirmation_bytes[0..ninep.pairing.confirmation_bytes]);
    try testing.expect(client.pending.confirm(confirmation) != null);
    const attached = try rig.send(5, .{ .tattach = .{ .fid = 1, .afid = 0, .uname = "5555666677778888", .aname = "" } });
    try testing.expect(attached == .rattach);
}

test "a client pairs by the code the deck shows and attaches; the key is kept for it and the code is gone, said paired; device reads as core's record of the deck" {
    var rig: Rig = .{ .host = .init(deck_uid, "abc123") };
    rig.host.now_ns = 5 * std.time.ns_per_s;
    rig.host.connections_free = 1;
    try pairAndAttach(&rig);
    try testing.expect(rig.host.pairs.keyFor(client_uid) != null);
    try testing.expect(!rig.host.pairs.showing());
    try testing.expectEqual(paired.Pairing.Ended.paired, rig.host.pairs.view.ended.?);

    const walked = try rig.send(6, .{ .twalk = try .init(1, 2, &.{"device"}) });
    try testing.expectEqual(@as(usize, 1), walked.rwalk.slice().len);
    _ = try rig.send(7, .{ .topen = .{ .fid = 2, .mode = p.open_mode.read } });
    const read = try rig.send(8, .{ .tread = .{ .fid = 2, .offset = 0, .count = 4096 } });
    const d = (try Device.decode(read.rread.data)).device;
    try testing.expectEqual(deck_uid, d.uid);
    try testing.expectEqual(core.model.enums.DeviceKind.xdj_xz, d.kind.?);
    try testing.expectEqualStrings(config.net.name, d.name);
    try testing.expectEqualStrings("abc123", d.program);
    try testing.expectEqual(@as(u8, 1), d.connections_free);
}

test "the root lists device; a name it does not hold is refused, nothing is written, and an attach to a library is refused" {
    var rig: Rig = .{ .host = .init(deck_uid, "abc123") };
    try pairAndAttach(&rig);
    _ = try rig.send(6, .{ .twalk = try .init(1, 2, &.{}) });
    _ = try rig.send(7, .{ .topen = .{ .fid = 2, .mode = p.open_mode.read } });
    const listed = try rig.send(8, .{ .tread = .{ .fid = 2, .offset = 0, .count = 4096 } });
    const entry = try ninep.codec.decodeStat(listed.rread.data);
    try testing.expectEqualStrings("device", entry.stat.name);
    const listed_bytes = entry.stat.length; // the next reply is written over this one
    try testing.expectEqual(listed.rread.data.len, entry.len);
    const past = try rig.send(9, .{ .tread = .{ .fid = 2, .offset = entry.len, .count = 4096 } });
    try testing.expectEqual(@as(usize, 0), past.rread.data.len);

    const missing = try rig.send(10, .{ .twalk = try .init(1, 3, &.{"lib"}) });
    try testing.expect(missing == .rerror);
    _ = try rig.send(11, .{ .twalk = try .init(1, 4, &.{"device"}) });

    // each one's stat; device's length, there and in the root's entry, is what a read of it gives
    const root = (try rig.send(13, .{ .tstat = .{ .fid = 1 } })).rstat.stat;
    try testing.expectEqualStrings("/", root.name);
    try testing.expectEqual(ninep.tree.qid(.root), root.qid);
    try testing.expectEqual(@as(u64, 0), root.length);
    const device = (try rig.send(14, .{ .tstat = .{ .fid = 4 } })).rstat.stat;
    try testing.expectEqualStrings("device", device.name);
    try testing.expectEqual(ninep.tree.qid(.device), device.qid);
    const device_bytes = device.length;
    _ = try rig.send(15, .{ .twalk = try .init(1, 5, &.{"device"}) });
    _ = try rig.send(16, .{ .topen = .{ .fid = 5, .mode = p.open_mode.read } });
    const record = (try rig.send(17, .{ .tread = .{ .fid = 5, .offset = 0, .count = 4096 } })).rread.data.len;
    try testing.expect(record != 0);
    try testing.expectEqual(@as(u64, record), device_bytes);
    try testing.expectEqual(@as(u64, record), listed_bytes);

    const writing = try rig.send(12, .{ .topen = .{ .fid = 4, .mode = p.open_mode.write } });
    try testing.expect(writing == .rerror);
}

test "the tree refuses by core's rules: a walk past device, an open for more than reading, and a directory's read with no room or from inside an entry" {
    var rig: Rig = .{ .host = .init(deck_uid, "abc123") };
    try pairAndAttach(&rig);
    _ = try rig.send(6, .{ .twalk = try .init(1, 2, &.{"device"}) });
    try testing.expectEqualStrings("not_a_directory", (try rig.send(7, .{ .twalk = try .init(2, 3, &.{".."}) })).rerror.ename);
    try testing.expectEqual(@as(usize, 1), (try rig.send(8, .{ .twalk = try .init(1, 3, &.{ "device", ".." }) })).rwalk.slice().len);
    for ([_]u8{ p.open_mode.trunc, p.open_mode.rclose }) |more|
        try testing.expectEqualStrings("read_only", (try rig.send(9, .{ .topen = .{ .fid = 2, .mode = p.open_mode.read | more } })).rerror.ename);
    try testing.expect(try rig.send(10, .{ .topen = .{ .fid = 2, .mode = p.open_mode.exec } }) == .ropen);

    _ = try rig.send(11, .{ .twalk = try .init(1, 4, &.{}) });
    _ = try rig.send(12, .{ .topen = .{ .fid = 4, .mode = p.open_mode.read } });
    const one: u32 = @intCast(core.listing.entryBytes("device".len));
    for ([_]struct { offset: u64, count: u32 }{ .{ .offset = 0, .count = one - 1 }, .{ .offset = 1, .count = 4096 }, .{ .offset = one + 1, .count = 4096 } }) |asked|
        try testing.expectEqualStrings("malformed", (try rig.send(13, .{ .tread = .{ .fid = 4, .offset = asked.offset, .count = asked.count } })).rerror.ename);
    try testing.expectEqual(@as(usize, one), (try rig.send(14, .{ .tread = .{ .fid = 4, .offset = 0, .count = one } })).rread.data.len);
}

test "with no code shown a client cannot pair, and an attach without a pairing is refused" {
    var rig: Rig = .{ .host = .init(deck_uid, "abc123") };
    _ = try rig.send(p.no_tag, .{ .tversion = .{ .msize = config.net.msize, .version = "9P2000" } });
    const attached = try rig.send(1, .{ .tattach = .{ .fid = 1, .afid = p.no_fid, .uname = "5555666677778888", .aname = "" } });
    try testing.expect(attached == .rerror);
}
