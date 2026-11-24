//! Discovery on the network (docs/components/deck/notes/peer-plan.md, P4): the deck
//! announced as a `_zlktr._tcp` service (zlktr-core's `constants.ninep.service`), its uid,
//! kind and name in its TXT record, and the other devices that announce one kept while their
//! records live (Colin, 2026-11-23: the deck finds desktops itself). Pure: the network
//! thread tells it the time, the deck's address and each datagram that arrives, and sends
//! what it gives to the mDNS group.
//!
//! The deck announces twice, a second apart, at its start and whenever its address changes
//! (RFC 6762, 8.3), and answers a question for its service, its instance or its host at once.
//! It asks for the service at its start, a second later, and then every
//! `config.net.browse_every_s`. A device is kept from an answer that gives its instance's
//! PTR, SRV and TXT and its host's address together, as an answer to a PTR question does,
//! until its records' time to live runs out; a TTL of 0 says it is going.
//!
//! The names are made from the uid, so no two devices on a link share one: the deck does not
//! probe for them (RFC 6762, 8.1).
const std = @import("std");
const core = @import("zlktr_core");
const config = @import("../config.zig");
const mdns = @import("mdns.zig");

pub const Uid = core.ids.Uid;

/// The longest name a device's TXT may give that is kept.
pub const name_most = 32;

pub const Peer = struct {
    uid: Uid,
    kind: Kind,
    name: [name_most]u8 = undefined,
    name_len: u8 = 0,
    address: [4]u8,
    port: u16,
    /// When its records run out, on the monotonic clock.
    until_ns: u64,
    /// The session key the deck kept for it at a pairing, where it is published for the
    /// disk thread to connect with (the network thread fills it); none here.
    key: ?[64]u8 = null,

    pub const Kind = enum { desktop, deck, other };

    pub fn nameText(self: *const Peer) []const u8 {
        return self.name[0..self.name_len];
    }
};

/// Records' times to live, in seconds: RFC 6762's, 120 for those of the host, 4500 for
/// the others (10).
const host_ttl = 120;
const other_ttl = 4500;

/// The service's name.
const service_labels = service: {
    var it = std.mem.splitScalar(u8, core.constants.ninep.service, '.');
    const first = it.next().?;
    const second = it.next().?;
    break :service [_][]const u8{ first, second, "local" };
};

pub fn Discovery(comptime capacity: u8) type {
    return struct {
        const Self = @This();

        uid: Uid,
        port: u16,
        instance: mdns.Name,
        host: mdns.Name,
        service: mdns.Name,
        address: ?[4]u8 = null,
        peers: [capacity]?Peer = @splat(null),
        /// Announcements still to make, and when the next is due.
        announce_left: u8 = 0,
        announce_ns: u64 = 0,
        /// When the next question for the service is due, and how many were asked.
        browse_ns: u64 = 0,
        browsed: u32 = 0,
        /// A question for us was heard: answered at the next send.
        asked: bool = false,
        /// The peers changed since they were last taken.
        changed: bool = false,

        /// The deck as `uid`, serving on `port`, named `name`.
        pub fn init(uid: Uid, port: u16, name: []const u8) Self {
            var hex: [16]u8 = undefined;
            _ = std.fmt.bufPrint(&hex, "{x:0>16}", .{uid.value()}) catch unreachable;
            var instance_label: [mdns.label_most]u8 = undefined;
            const label = std.fmt.bufPrint(&instance_label, "{s}-{s}", .{ name, hex }) catch unreachable; // config's name is short
            var host_label: [21]u8 = undefined;
            _ = std.fmt.bufPrint(&host_label, "deck-{s}", .{hex}) catch unreachable;
            return .{
                .uid = uid,
                .port = port,
                .instance = mdns.Name.of(&.{ label, service_labels[0], service_labels[1], service_labels[2] }) catch unreachable,
                .host = mdns.Name.of(&.{ &host_label, "local" }) catch unreachable,
                .service = mdns.Name.of(&service_labels) catch unreachable,
            };
        }

        /// The deck's address now, or none: a new one is announced.
        pub fn addressIs(self: *Self, address: ?[4]u8, now_ns: u64) void {
            if (std.meta.eql(address, self.address)) return;
            self.address = address;
            if (address != null) {
                self.announce_left = 2;
                self.announce_ns = now_ns;
            }
        }

        /// When the machine next has something to send, if anything.
        pub fn due(self: *const Self) ?u64 {
            if (self.address == null) return null;
            if (self.asked) return 0;
            var soonest = self.browse_ns;
            if (self.announce_left > 0) soonest = @min(soonest, self.announce_ns);
            return soonest;
        }

        /// The datagram to send to the group now, written into `out`, if one is due.
        pub fn send(self: *Self, now_ns: u64, out: []u8) ?[]const u8 {
            if (self.address == null) return null;
            if (self.asked or (self.announce_left > 0 and now_ns >= self.announce_ns)) {
                if (!self.asked) {
                    self.announce_left -= 1;
                    self.announce_ns = now_ns + std.time.ns_per_s;
                }
                self.asked = false;
                return self.announcement(out, other_ttl, host_ttl) catch null;
            }
            if (now_ns >= self.browse_ns) {
                self.browsed += 1;
                // at once, a second later, then on the period
                self.browse_ns = now_ns + if (self.browsed == 1) std.time.ns_per_s else @as(u64, config.net.browse_every_s) * std.time.ns_per_s;
                var w: mdns.Writer(8) = mdns.Writer(8).init(out, 0, 0) catch return null;
                w.question(.{ .name = self.service, .type = .ptr }) catch return null;
                return w.finish();
            }
            return null;
        }

        /// The deck's records; with TTLs of 0, its goodbye.
        pub fn announcement(self: *const Self, out: []u8, ttl: u32, address_ttl: u32) mdns.Error![]const u8 {
            var hex: [16]u8 = undefined;
            _ = std.fmt.bufPrint(&hex, "{x:0>16}", .{self.uid.value()}) catch unreachable;
            var uid_pair: [20]u8 = undefined;
            const uid_text = std.fmt.bufPrint(&uid_pair, "uid={s}", .{hex}) catch unreachable;
            var name_pair: [5 + name_most]u8 = undefined;
            const name_text = std.fmt.bufPrint(&name_pair, "name={s}", .{config.net.name}) catch unreachable;
            var w: mdns.Writer(16) = try .init(out, 0, mdns.response_flags);
            try w.record(&.{ .name = self.service, .type = .ptr, .ttl = ttl, .data = .{ .ptr = self.instance } });
            try w.record(&.{ .name = self.instance, .type = .srv, .flush = true, .ttl = address_ttl, .data = .{ .srv = .{ .port = self.port, .target = self.host } } });
            try w.record(&.{ .name = self.instance, .type = .txt, .flush = true, .ttl = ttl, .data = .{ .txt = try .of(&.{ uid_text, "kind=deck", name_text }) } });
            try w.record(&.{ .name = self.host, .type = .a, .flush = true, .ttl = address_ttl, .data = .{ .a = self.address.? } });
            return w.finish();
        }

        /// A datagram heard on the group, at `now_ns`.
        pub fn heard(self: *Self, bytes: []const u8, now_ns: u64) void {
            const m = mdns.Message(.{ .questions = 8, .records = 16 }).decode(bytes) catch return;
            if (!m.isResponse()) {
                for (m.questionSlice()) |q| {
                    const ours = (q.name.eql(&self.service) and (q.type == .ptr or q.type == .any)) or q.name.eql(&self.instance) or (q.name.eql(&self.host) and (q.type == .a or q.type == .any));
                    if (ours) self.asked = true;
                }
                return;
            }
            const records = m.recordSlice();
            for (records) |r| {
                if (r.type != .ptr or !r.name.eql(&self.service)) continue;
                const instance = r.data.ptr;
                if (instance.eql(&self.instance)) continue;
                self.learn(records, &instance, r.ttl, now_ns);
            }
        }

        /// A device from an answer's records for its instance.
        fn learn(self: *Self, records: []const mdns.Record, instance: *const mdns.Name, ptr_ttl: u32, now_ns: u64) void {
            var srv: ?mdns.Srv = null;
            var txt: ?mdns.Txt = null;
            var ttl: u32 = ptr_ttl;
            for (records) |r| {
                if (!r.name.eql(instance)) continue;
                switch (r.data) {
                    .srv => |s| {
                        srv = s;
                        ttl = @min(ttl, r.ttl);
                    },
                    .txt => |t| txt = t,
                    else => {},
                }
            }
            const s = srv orelse return;
            const t = txt orelse return;
            const uid_text = t.get("uid") orelse return;
            const uid: Uid = .from(std.fmt.parseInt(u64, uid_text, 16) catch return);
            if (uid == self.uid) return;
            if (ptr_ttl == 0) return self.forget(uid);
            const address = for (records) |r| {
                if (r.type == .a and r.name.eql(&s.target)) break r.data.a;
            } else return;
            const kind_text = t.get("kind") orelse "";
            var device: Peer = .{
                .uid = uid,
                .kind = if (std.mem.eql(u8, kind_text, "desktop")) .desktop else if (std.mem.eql(u8, kind_text, "deck")) .deck else .other,
                .address = address,
                .port = s.port,
                .until_ns = now_ns + @as(u64, ttl) * std.time.ns_per_s,
            };
            const name = t.get("name") orelse "";
            device.name_len = @intCast(@min(name.len, name_most));
            @memcpy(device.name[0..device.name_len], name[0..device.name_len]);
            self.keep(device);
        }

        fn keep(self: *Self, found: Peer) void {
            const at = for (self.peers, 0..) |p, i| {
                if (p != null and p.?.uid == found.uid) break i;
            } else for (self.peers, 0..) |p, i| {
                if (p == null) break i;
            } else soonest: {
                // full: the one whose records run out first gives way
                var i: usize = 0;
                for (self.peers, 0..) |p, j| if (p.?.until_ns < self.peers[i].?.until_ns) {
                    i = j;
                };
                break :soonest i;
            };
            if (self.peers[at] == null or !std.meta.eql(self.peers[at].?, found)) self.changed = true;
            self.peers[at] = found;
        }

        fn forget(self: *Self, uid: Uid) void {
            for (&self.peers) |*p| if (p.* != null and p.*.?.uid == uid) {
                p.* = null;
                self.changed = true;
            };
        }

        /// Devices whose records ran out by `now_ns`, let go.
        pub fn expire(self: *Self, now_ns: u64) void {
            for (&self.peers) |*p| if (p.* != null and p.*.?.until_ns <= now_ns) {
                p.* = null;
                self.changed = true;
            };
        }

        /// The device of `uid`, if one is kept.
        pub fn peer(self: *const Self, uid: Uid) ?Peer {
            for (self.peers) |p| if (p) |held| if (held.uid == uid) return held;
            return null;
        }
    };
}

const testing = std.testing;
const sec = std.time.ns_per_s;
const D = Discovery(4);
const deck_uid: Uid = .from(0x0123_4567_89AB_CDEF);
const deck_address: [4]u8 = .{ 192, 0, 2, 30 };

/// A vector's bytes by its name, from `testdata/mdns.txt`.
fn vector(comptime wanted: []const u8, out: []u8) []const u8 {
    var lines = std.mem.tokenizeScalar(u8, @embedFile("testdata/mdns.txt"), '\n');
    while (lines.next()) |line| {
        if (line[0] == '#') continue;
        const space = std.mem.indexOfScalar(u8, line, ' ').?;
        if (!std.mem.eql(u8, line[0..space], wanted)) continue;
        return std.fmt.hexToBytes(out, line[space + 1 ..]) catch unreachable;
    }
    unreachable;
}

test "with no address nothing is sent; given one, the deck announces itself twice a second apart and asks for the service, at once and a second later" {
    var d: D = .init(deck_uid, 564, "DECK");
    var out: [512]u8 = undefined;
    try testing.expectEqual(@as(?u64, null), d.due());
    try testing.expectEqual(@as(?[]const u8, null), d.send(0, &out));
    d.addressIs(deck_address, 10 * sec);
    var buf: [512]u8 = undefined;
    // the announcement is the bytes another implementation writes for these records
    try testing.expectEqualSlices(u8, vector("deck-announce", &buf), d.send(10 * sec, &out).?);
    const asking = mdns.Message(.{ .questions = 2, .records = 2 }).decode(d.send(10 * sec, &out).?) catch unreachable;
    try testing.expectEqual(mdns.Type.ptr, asking.questionSlice()[0].type);
    try testing.expectEqual(@as(?[]const u8, null), d.send(10 * sec + sec / 2, &out));
    try testing.expect(d.send(11 * sec, &out) != null); // the second announcement
    try testing.expect(d.send(11 * sec, &out) != null); // the second question
    try testing.expectEqual(@as(?[]const u8, null), d.send(12 * sec, &out));
    try testing.expectEqual(11 * sec + @as(u64, config.net.browse_every_s) * sec, d.due().?);
}

test "a question for the service is answered at once with the deck's records; one for another service is not" {
    var d: D = .init(deck_uid, 564, "DECK");
    var out: [512]u8 = undefined;
    d.addressIs(deck_address, 0);
    while (d.send(5 * sec, &out) != null) {}
    var buf: [512]u8 = undefined;
    d.heard(vector("query-ptr", &buf), 6 * sec);
    try testing.expectEqual(@as(?u64, 0), d.due());
    try testing.expectEqualSlices(u8, vector("deck-announce", &buf), d.send(6 * sec, &out).?);
    var q: [128]u8 = undefined;
    var w: mdns.Writer(8) = try .init(&q, 0, 0);
    try w.question(.{ .name = try .of(&.{ "_other", "_tcp", "local" }), .type = .ptr });
    d.heard(w.finish(), 7 * sec);
    try testing.expect(!d.asked);
}

test "a desktop's answer, as another implementation writes it, is kept: its uid, kind, name, address and port, until its records run out" {
    var d: D = .init(deck_uid, 564, "DECK");
    var buf: [512]u8 = undefined;
    d.heard(vector("desktop-answer", &buf), 100 * sec);
    const p = d.peer(.from(0xFEDC_BA98_7654_3210)).?;
    try testing.expectEqual(Peer.Kind.desktop, p.kind);
    try testing.expectEqualStrings("Studio", p.nameText());
    try testing.expectEqual([4]u8{ 192, 0, 2, 20 }, p.address);
    try testing.expectEqual(@as(u16, 5640), p.port);
    try testing.expect(d.changed);
    // the SRV's 120 s, the least of its records'
    d.expire(219 * sec);
    try testing.expect(d.peer(p.uid) != null);
    d.expire(220 * sec);
    try testing.expectEqual(@as(?Peer, null), d.peer(p.uid));
}

test "the deck's own announcement heard back is not a peer; a goodbye lets a device go" {
    var d: D = .init(deck_uid, 564, "DECK");
    var buf: [512]u8 = undefined;
    d.heard(vector("deck-announce", &buf), 0);
    try testing.expectEqual(@as(?Peer, null), d.peer(deck_uid));
    d.heard(vector("desktop-answer", &buf), 0);
    try testing.expect(d.peer(.from(0xFEDC_BA98_7654_3210)) != null);
    // the same device saying goodbye: its records with a TTL of 0
    var other: D = .init(.from(0xFEDC_BA98_7654_3210), 5640, "Studio");
    other.addressIs(.{ 192, 0, 2, 20 }, 0);
    var out: [512]u8 = undefined;
    d.heard(try other.announcement(&out, 0, 0), 1 * sec);
    try testing.expectEqual(@as(?Peer, null), d.peer(.from(0xFEDC_BA98_7654_3210)));
}
