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
const mdns = core.mdns;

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
        /// Caller-owned decode storage; no message table or return copy on the
        /// network thread's stack. A failed decode exposes no partial records.
        message: mdns.Message(.{ .questions = 8, .records = 16 }) = .{},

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
            // Candidates belong to the link on which they were heard. The network
            // thread passes through null on a rejoin, even with the same address.
            for (self.peers) |p| if (p != null) {
                self.changed = true;
                break;
            };
            self.peers = @splat(null);
            self.asked = false;
            self.browsed = 0;
            self.browse_ns = now_ns;
            self.announce_left = 0;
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
            self.message.decodeInto(bytes) catch return;
            const m = &self.message;
            if (!m.isResponse()) {
                for (m.questionSlice()) |q| {
                    if (!q.isInternet()) continue;
                    const ours = (q.name.eql(&self.service) and (q.type == .ptr or q.type == .any)) or (q.name.eql(&self.instance) and (q.type == .srv or q.type == .txt or q.type == .any)) or (q.name.eql(&self.host) and (q.type == .a or q.type == .any));
                    if (ours) self.asked = true;
                }
                return;
            }
            const records = m.recordSlice();
            for (records) |*r| {
                if (!usable(r) or r.data != .ptr or !r.name.eql(&self.service)) continue;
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
            for (records) |*r| {
                if (!usable(r) or !r.name.eql(instance)) continue;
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
            const address = for (records) |*r| {
                if (usable(r) and r.data == .a and r.name.eql(&s.target)) break r.data.a;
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

        fn usable(record: *const mdns.Record) bool {
            return record.isInternet() and record.section != .authority;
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

fn query(out: []u8) ![]const u8 {
    var w: mdns.Writer(8) = try .init(out, 0, 0);
    try w.question(.{ .name = try .of(&service_labels), .type = .ptr });
    return w.finish();
}

/// Synthetic desktop fields for the discovery state tests. Independent codec
/// vectors and their generator now belong to core.mdns.
fn desktopAnswer(out: []u8, goodbye: bool, section: mdns.Section) ![]const u8 {
    const instance: mdns.Name = try .of(&.{ "Studio", "_zlktr", "_tcp", "local" });
    const host: mdns.Name = try .of(&.{ "studio", "local" });
    var w: mdns.Writer(16) = try .init(out, 0, mdns.response_flags);
    try w.record(&.{ .name = try .of(&service_labels), .type = .ptr, .section = section, .ttl = if (goodbye) 0 else 4500, .data = .{ .ptr = instance } });
    try w.record(&.{ .name = instance, .type = .srv, .section = section, .flush = true, .ttl = if (goodbye) 0 else 120, .data = .{ .srv = .{ .port = 5640, .target = host } } });
    try w.record(&.{ .name = instance, .type = .txt, .section = section, .flush = true, .ttl = if (goodbye) 0 else 4500, .data = .{ .txt = try .of(&.{ "uid=fedcba9876543210", "kind=desktop", "name=Studio" }) } });
    try w.record(&.{ .name = host, .type = .a, .section = section, .flush = true, .ttl = if (goodbye) 0 else 120, .data = .{ .a = .{ 192, 0, 2, 20 } } });
    return w.finish();
}

test "with no address nothing is sent; given one, the deck announces itself twice a second apart and asks for the service, at once and a second later" {
    var d: D = .init(deck_uid, 564, "DECK");
    var out: [512]u8 = undefined;
    try testing.expectEqual(@as(?u64, null), d.due());
    try testing.expectEqual(@as(?[]const u8, null), d.send(0, &out));
    d.addressIs(deck_address, 10 * sec);
    const announced = try mdns.Message(.{ .questions = 1, .records = 4 }).decode(d.send(10 * sec, &out).?);
    try testing.expect(announced.isResponse());
    try testing.expectEqual(@as(usize, 4), announced.recordSlice().len);
    try testing.expectEqualStrings("deck", announced.recordSlice()[2].data.txt.get("kind").?);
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
    d.heard(try query(&buf), 6 * sec);
    try testing.expectEqual(@as(?u64, 0), d.due());
    const answer = try mdns.Message(.{ .questions = 1, .records = 4 }).decode(d.send(6 * sec, &out).?);
    try testing.expect(answer.isResponse());
    try testing.expectEqual(@as(usize, 4), answer.recordSlice().len);
    var q: [128]u8 = undefined;
    var w: mdns.Writer(8) = try .init(&q, 0, 0);
    try w.question(.{ .name = try .of(&.{ "_other", "_tcp", "local" }), .type = .ptr });
    d.heard(w.finish(), 7 * sec);
    try testing.expect(!d.asked);
}

test "losing a link clears its candidates; the same address rejoined starts browsing and announcements again" {
    var d: D = .init(deck_uid, 564, "DECK");
    var out: [512]u8 = undefined;
    d.addressIs(deck_address, 0);
    while (d.send(0, &out) != null) {}
    while (d.send(sec, &out) != null) {}
    var answer: [512]u8 = undefined;
    d.heard(try desktopAnswer(&answer, false, .answer), 2 * sec);
    try testing.expect(d.peer(.from(0xFEDC_BA98_7654_3210)) != null);
    d.changed = false;
    d.addressIs(null, 3 * sec);
    try testing.expect(d.changed);
    try testing.expectEqual(@as(?Peer, null), d.peer(.from(0xFEDC_BA98_7654_3210)));
    try testing.expectEqual(@as(?u64, null), d.due());
    d.addressIs(deck_address, 4 * sec);
    const announced = try mdns.Message(.{ .questions = 1, .records = 4 }).decode(d.send(4 * sec, &out).?);
    try testing.expect(announced.isResponse());
    const asked = try mdns.Message(.{ .questions = 1, .records = 4 }).decode(d.send(4 * sec, &out).?);
    try testing.expect(!asked.isResponse());
    try testing.expectEqual(@as(?u64, 5 * sec), d.due());
}

test "a desktop's answer is kept: its uid, kind, name, address and port, until its records run out" {
    var d: D = .init(deck_uid, 564, "DECK");
    var buf: [512]u8 = undefined;
    d.heard(try desktopAnswer(&buf, false, .answer), 100 * sec);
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
    d.addressIs(deck_address, 0);
    d.heard(try d.announcement(&buf, 4500, 120), 0);
    try testing.expectEqual(@as(?Peer, null), d.peer(deck_uid));
    d.heard(try desktopAnswer(&buf, false, .answer), 0);
    try testing.expect(d.peer(.from(0xFEDC_BA98_7654_3210)) != null);
    // the same device saying goodbye: its records with a TTL of 0
    d.heard(try desktopAnswer(&buf, true, .answer), 1 * sec);
    try testing.expectEqual(@as(?Peer, null), d.peer(.from(0xFEDC_BA98_7654_3210)));
}

test "discovery ignores foreign classes and authority records, but accepts an additional-section service" {
    var d: D = .init(deck_uid, 564, "DECK");
    var bytes: [512]u8 = undefined;
    const uid: Uid = .from(0xFEDC_BA98_7654_3210);
    d.heard(try desktopAnswer(&bytes, false, .authority), 0);
    try testing.expect(d.peer(uid) == null);
    const packet = try desktopAnswer(&bytes, false, .answer);
    const service = try mdns.Name.of(&service_labels);
    // The first RR's class follows its uncompressed owner name and type.
    const class_at = core.constants.mdns.header_bytes + service.len + 2;
    std.mem.writeInt(u16, bytes[class_at..][0..2], 3, .big); // CH, not IN
    d.heard(packet, 0);
    try testing.expect(d.peer(uid) == null);
    d.heard(try desktopAnswer(&bytes, false, .additional), 0);
    try testing.expect(d.peer(uid) != null);
}

/// An unrelated TXT RR appended to a complete answer. The test controls its raw
/// RDATA so a malformed final string can exercise decode failure atomically.
fn appendTxt(out: []u8, packet_len: usize, data: []const u8) ![]const u8 {
    const owner = try mdns.Name.of(&.{ "_other", "local" });
    var at = packet_len;
    @memcpy(out[at..][0..owner.len], owner.wire());
    at += owner.len;
    std.mem.writeInt(u16, out[at..][0..2], @backingInt(mdns.Type.txt), .big);
    std.mem.writeInt(u16, out[at + 2 ..][0..2], mdns.class_in, .big);
    std.mem.writeInt(u32, out[at + 4 ..][0..4], 120, .big);
    std.mem.writeInt(u16, out[at + 8 ..][0..2], @intCast(data.len), .big);
    at += 10;
    @memcpy(out[at..][0..data.len], data);
    const count = std.mem.readInt(u16, out[6..8], .big);
    std.mem.writeInt(u16, out[6..8], count + 1, .big);
    return out[0 .. at + data.len];
}

test "an unrelated oversized TXT does not hide a desktop; malformed trailing TXT exposes no partial discovery" {
    var d: D = .init(deck_uid, 564, "DECK");
    var bytes: [1024]u8 = undefined;
    var text: [257]u8 = undefined;
    text[0] = 255;
    @memset(text[1..256], 'x');
    text[256] = 0;
    var packet = try desktopAnswer(&bytes, false, .answer);
    d.heard(try appendTxt(&bytes, packet.len, &text), 0);
    const uid: Uid = .from(0xFEDC_BA98_7654_3210);
    try testing.expect(d.peer(uid) != null);
    d.expire(121 * sec);
    try testing.expect(d.peer(uid) == null);
    packet = try desktopAnswer(&bytes, false, .answer);
    d.heard(try appendTxt(&bytes, packet.len, &.{ 4, 'x' }), 122 * sec);
    try testing.expect(d.peer(uid) == null);
    try testing.expectEqual(@as(u8, 0), d.message.record_count);
}
