//! The deck's 9P server on a real kernel: the network thread started as the program starts
//! it, and a client on the loopback made of zlktr-core's opening and codec, as a desktop's
//! is. The code is asked as the controls thread asks, and read where the screen reads it.
const std = @import("std");
const os = @import("os");
const deck = @import("deck");

const linux = std.os.linux;
const testing = std.testing;
const core = deck.core;
const ninep = core.ninep;
const p = ninep.protocol;
const Net = deck.threads.Net;
const Pairing = deck.net.pairing.Pairing;
const msize = deck.config.net.msize;

const deck_uid: core.ids.Uid = .from(0x0123_4567_89AB_CDEF);
const desktop_uid: core.ids.Uid = .from(0x0FED_CBA9_8765_4321);

var shared: Net.Shared = undefined;
var thread: Net = undefined;
var buffer: [msize]u8 = undefined;
// Placed with the network thread: this case uses the real controls adapter without
// opening its hardware links. No fixture publishes pairing on the network's behalf.
var pair_controls: @import("controls_test.zig").Made = .{};
var failed_controls: @import("controls_test.zig").Made = .{};

/// The loopback up for the test: the emulator's test machine starts with it down, as the
/// kernel makes it, and another case is about that, so it is brought up only where it is
/// down and taken down again after (`loopbackDown`). Elsewhere it is up already: nothing
/// changes. Whether it was brought up here.
fn loopbackUp() !bool {
    var flags: [16]u8 = undefined;
    const text = std.mem.trimEnd(u8, os.sys.readFile("/sys/class/net/lo/flags", &flags).whole, "\n");
    if (try std.fmt.parseInt(u32, text[2..], 16) & 1 == 1) return false;
    try testing.expectEqual(linux.E.SUCCESS, os.net.bringUp("lo"));
    return true;
}

/// The loopback taken down again, as the test found it: what `ip link set dev lo down`
/// does (the kernel's SIOCGIFFLAGS and SIOCSIFFLAGS, the up flag cleared).
fn loopbackDown() void {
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

fn connect() !i32 {
    const rc = linux.socket(linux.AF.INET, linux.SOCK.STREAM | linux.SOCK.CLOEXEC, 0);
    if (linux.errno(rc) != .SUCCESS) return error.TestUnexpectedResult;
    const fd: i32 = @intCast(rc);
    const address: linux.sockaddr.in = .{ .port = std.mem.nativeToBig(u16, deck.config.net.port), .addr = std.mem.nativeToBig(u32, 0x7F00_0001) };
    try testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.connect(fd, @ptrCast(&address), @sizeOf(linux.sockaddr.in))));
    return fd;
}

fn sendAll(fd: i32, bytes: []const u8) !void {
    var at: usize = 0;
    while (at < bytes.len) {
        const rc = linux.write(fd, bytes[at..].ptr, bytes.len - at);
        if (linux.errno(rc) != .SUCCESS) return error.TestUnexpectedResult;
        at += rc;
    }
}

/// A desktop's end of a connection, as a desktop makes it: zlktr-core's client link over
/// the socket, so what crosses is whatever core's two links speak to each other.
const Desk = ninep.link.Client(.{ .files = 2, .requests = 2 }, msize);
var desk: Desk = .{};
var desk_fd: i32 = -1;

const Opened = union(enum) { session: ninep.opening.Session, failed: ninep.link.Ended };

/// Bytes sent and received until the link has something to say.
fn next() Desk.Event {
    while (true) {
        while (desk.pending()) |bytes| {
            // a server that refuses may end the connection
            sendAll(desk_fd, bytes) catch {
                desk.closed();
                break;
            };
            desk.sent(bytes.len);
        }
        const event = desk.next();
        if (event != .none) return event;
        if (desk.pending() != null) continue;
        const space = desk.space();
        const rc = linux.read(desk_fd, space.ptr, space.len);
        if (linux.errno(rc) != .SUCCESS or rc == 0) {
            desk.closed();
            continue;
        }
        desk.arrived(rc);
    }
}

/// A session opened over the socket as `ours`, or why none was.
fn open(fd: i32, ours: core.ids.Uid, proof: ninep.opening.Proof, random: ninep.pairing.Random) Opened {
    desk_fd = fd;
    desk.begin(ours, "", proof, random, msize);
    while (true) switch (next()) {
        .opened => |session| return .{ .session = session },
        .ended => |why| return .{ .failed = why },
        .none, .done => {},
    };
}

/// A request on the session last opened, and its result.
fn ask(request: ninep.client.Request) !ninep.client.Done {
    const token = desk.submit(request).token;
    while (true) switch (next()) {
        .done => |d| if (d.token.slot == token.slot and d.token.generation == token.generation) return d.done,
        .ended => return error.ConnectionEnded,
        .opened, .none => {},
    };
}

/// What the screen would draw, once the thread has published something matching `want`.
fn awaitPairing(want: *const fn (Pairing) bool) !Pairing {
    const until = os.sys.monotonicNs() + 5 * std.time.ns_per_s;
    var view: Pairing = undefined;
    while (os.sys.monotonicNs() < until) {
        if (shared.pairing.read(&view) != null and want(view)) return view;
        os.sys.sleepNs(2 * std.time.ns_per_ms);
    }
    return error.TestUnexpectedResult;
}

fn codeShown(view: Pairing) bool {
    return view.code != null;
}

fn pairedNow(view: Pairing) bool {
    return view.ended == .paired;
}

fn cancelledNow(view: Pairing) bool {
    return view.ended == .cancelled;
}

test "startup pairing publication lets fresh controls request and cancel the first code" {
    const brought = try loopbackUp();
    defer if (brought) loopbackDown();
    try shared.init();
    defer shared.deinit();
    try pair_controls.begin();
    defer pair_controls.end();
    const controls = &pair_controls.controls;
    controls.net = .{ .requests = &shared.requests, .wake = shared.wake, .pairing = &shared.pairing };
    thread.init(&shared, deck_uid, "test-build");

    // A pointer alone is not readiness. This is the same unpublished state a
    // startup failure leaves, and the first touch must not ask a stopped server.
    controls.look();
    try testing.expect(controls.state.pairing == null);
    controls.feed(.{ .control = .{ .control = .menu, .value = 1, .t_ns = 0, .level = false } });
    const targets = deck.scene.targets;
    const tab = deck.control.menu.tabBox(.system);
    for (0..deck.config.control.touch_settle) |_| controls.feed(.{ .touch = .{ .at = .{ .x = tab.x + 5, .y = tab.y + 5 }, .t_ns = 1 } });
    controls.feed(.{ .touch = .{ .at = null, .t_ns = 2 } });
    const pair = targets.rowBox(@backingInt(deck.control.menu.SystemRow.pair));
    for (0..deck.config.control.touch_settle) |_| controls.feed(.{ .touch = .{ .at = .{ .x = pair.x + 5, .y = pair.y + 5 }, .t_ns = 3 } });
    var requested: deck.net.Request = undefined;
    try testing.expect(!shared.requests.pop(&requested));
    try testing.expectEqual(@as(u64, 0), os.sys.taken(shared.wake));
    controls.feed(.{ .touch = .{ .at = null, .t_ns = 4 } });

    try thread.start();
    defer thread.stop();
    try testing.expectEqual(deck.Thread.Placed.in_place, thread.thread.awaitInPlace(5 * std.time.ns_per_s));
    controls.look();
    try testing.expect(controls.state.pairing != null);
    try testing.expect(controls.state.pairing.?.code == null);
    for (0..deck.config.control.touch_settle) |_| controls.feed(.{ .touch = .{ .at = .{ .x = pair.x + 5, .y = pair.y + 5 }, .t_ns = os.sys.monotonicNs() } });
    _ = try awaitPairing(&codeShown);

    controls.look();
    controls.feed(.{ .touch = .{ .at = null, .t_ns = os.sys.monotonicNs() } });
    const cancel = targets.pairingBox(.cancel);
    for (0..deck.config.control.touch_settle) |_| controls.feed(.{ .touch = .{ .at = .{ .x = cancel.x + 5, .y = cancel.y + 5 }, .t_ns = os.sys.monotonicNs() } });
    _ = try awaitPairing(&cancelledNow);
}

test "failed network startup leaves pairing unpublished and PAIR inactive" {
    // Isolate the intentionally failing service and its expected error log from
    // the test runner. The child still asserts the thread's failure and every
    // readiness/control result; only those assertions permit a successful exit.
    const child = linux.fork();
    try testing.expectEqual(linux.E.SUCCESS, linux.errno(child));
    if (child == 0) {
        failedStartup() catch |err| {
            std.debug.print("failed-start readiness check: {t}\n", .{err});
            linux.exit_group(1);
        };
        linux.exit_group(0);
    }
    var status: i32 = 0;
    try testing.expectEqual(child, linux.wait4(@intCast(child), &status, 0, null));
    try testing.expectEqual(@as(i32, 0), status);
}

fn failedStartup() !void {
    const sock = linux.socket(linux.AF.INET, linux.SOCK.STREAM | linux.SOCK.CLOEXEC, 0);
    try testing.expectEqual(linux.E.SUCCESS, linux.errno(sock));
    const occupied: i32 = @intCast(sock);
    defer os.sys.close(occupied);
    const address: linux.sockaddr.in = .{ .port = std.mem.nativeToBig(u16, deck.config.net.port), .addr = 0 };
    try testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.bind(occupied, @ptrCast(&address), @sizeOf(linux.sockaddr.in))));
    try testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.listen(occupied, 1)));

    try shared.init();
    defer shared.deinit();
    try failed_controls.begin();
    defer failed_controls.end();
    const controls = &failed_controls.controls;
    controls.net = .{ .requests = &shared.requests, .wake = shared.wake, .pairing = &shared.pairing };
    thread.init(&shared, deck_uid, "test-build");
    try thread.start();
    defer thread.stop();
    try testing.expectEqual(deck.Thread.Placed{ .ended = .body }, thread.thread.awaitInPlace(5 * std.time.ns_per_s));
    try testing.expectEqual(@as(u32, 0), shared.pairing.generation());
    controls.look();
    try testing.expect(controls.state.pairing == null);
    controls.state.menu = .{ .tab = .system };
    const pair = deck.scene.targets.rowBox(@backingInt(deck.control.menu.SystemRow.pair));
    for (0..deck.config.control.touch_settle) |_| controls.feed(.{ .touch = .{ .at = .{ .x = pair.x + 5, .y = pair.y + 5 }, .t_ns = os.sys.monotonicNs() } });
    var requested: deck.net.Request = undefined;
    try testing.expect(!shared.requests.pop(&requested));
    try testing.expectEqual(@as(u64, 0), os.sys.taken(shared.wake));
}

test "a desktop pairs by the code the deck shows, reads the deck's device record, and comes back with the key it was given; a key the deck never gave is refused" {
    const brought = try loopbackUp();
    defer if (brought) loopbackDown();
    try shared.init();
    defer shared.deinit();
    thread.init(&shared, deck_uid, "test-build");
    try thread.start();
    defer thread.stop();
    try testing.expectEqual(deck.Thread.Placed.in_place, thread.thread.awaitInPlace(5 * std.time.ns_per_s));

    // asked at the deck, as the controls thread asks; drawn where the screen reads it
    try testing.expect(shared.requests.push(&.pair));
    os.sys.signal(shared.wake);
    const shown = try awaitPairing(&codeShown);
    try testing.expect(shown.until_ns > os.sys.monotonicNs());
    var typed: [6]u8 = undefined;
    for (&typed, shown.code.?) |*t, d| t.* = '0' + d;

    // typed on the desktop
    const fd = try connect();
    const session = open(fd, desktop_uid, .{ .code = &typed }, @splat(0x42)).session;
    try testing.expectEqual(deck_uid, session.server);
    const paired = try awaitPairing(&pairedNow);
    try testing.expectEqual(desktop_uid, paired.paired.?);
    try testing.expectEqual(@as(?[6]u8, null), paired.code);

    // the device record
    const opened = (try ask(.{ .open = .{ .path = "device", .access = .read } })).opened;
    var record: [1024]u8 = undefined;
    const read = (try ask(.{ .read = .{ .file = opened.file, .offset = 0, .into = &record } })).read;
    const device = (try core.model.device.Device.decode(record[0..read])).device;
    try testing.expectEqual(deck_uid, device.uid);
    try testing.expectEqualStrings(deck.config.net.name, device.name);
    try testing.expectEqualStrings("test-build", device.program);
    os.sys.close(fd);

    // back, by the key alone: no code is shown now
    const again = try connect();
    defer os.sys.close(again);
    try testing.expectEqual(deck_uid, open(again, desktop_uid, .{ .session = &session.key }, @splat(0x24)).session.server);

    // a key the deck never gave
    const other = try connect();
    defer os.sys.close(other);
    const never: ninep.pairing.Key = @splat(0x99);
    try testing.expect(open(other, desktop_uid, .{ .session = &never }, @splat(0x25)) == .failed);
}

const mdns = core.mdns;
const Peer = core.discovery.Peer;

/// IPv4 multicast routed over the loopback, its source the loopback's address, as the route
/// for it over the Ethernet is on the unit: asked of the kernel only where there is no route
/// to the group at all (the emulator's test machine), and taken away after. Whether it was
/// added here.
fn routeUp() !bool {
    if (fromAddress() != null) return false;
    try testing.expectEqual(@as(i32, 0), route(.add));
    return true;
}

/// What `ip route add 224.0.0.0/4 dev lo src 127.0.0.1` asks, or its `del`: one netlink
/// request, and the kernel's answer to it (0, or its error negated).
fn route(how: enum { add, delete }) i32 {
    const Attribute = extern struct { len: u16, type: u16, value: [4]u8 };
    const Request = extern struct {
        // nlmsghdr
        len: u32,
        type: u16,
        flags: u16,
        seq: u32 = 1,
        pid: u32 = 0,
        // rtmsg
        family: u8 = linux.AF.INET,
        dst_len: u8 = 4,
        src_len: u8 = 0,
        tos: u8 = 0,
        table: u8 = 254, // RT_TABLE_MAIN
        protocol: u8 = 3, // RTPROT_BOOT
        scope: u8 = 253, // RT_SCOPE_LINK
        kind: u8 = 1, // RTN_UNICAST
        rt_flags: u32 = 0,
        dst: Attribute,
        oif: Attribute,
        prefsrc: Attribute,
    };
    var index_text: [16]u8 = undefined;
    const index = std.fmt.parseInt(u32, std.mem.trimEnd(u8, os.sys.readFile("/sys/class/net/lo/ifindex", &index_text).whole, "\n"), 10) catch return -1;
    const request: Request = .{
        .len = @sizeOf(Request),
        .type = if (how == .add) 24 else 25, // RTM_NEWROUTE, RTM_DELROUTE
        .flags = if (how == .add) 0x1 | 0x4 | 0x400 | 0x200 else 0x1 | 0x4, // REQUEST, ACK, CREATE, EXCL
        .dst = .{ .len = 8, .type = 1, .value = .{ 224, 0, 0, 0 } }, // RTA_DST
        .oif = .{ .len = 8, .type = 4, .value = @bitCast(index) }, // RTA_OIF
        .prefsrc = .{ .len = 8, .type = 7, .value = .{ 127, 0, 0, 1 } }, // RTA_PREFSRC
    };
    const rc = linux.socket(linux.AF.NETLINK, linux.SOCK.RAW | linux.SOCK.CLOEXEC, 0); // NETLINK_ROUTE
    if (linux.errno(rc) != .SUCCESS) return -1;
    const fd: i32 = @intCast(rc);
    defer os.sys.close(fd);
    const kernel: linux.sockaddr.nl = .{ .pid = 0, .groups = 0 };
    if (linux.errno(linux.sendto(fd, std.mem.asBytes(&request), @sizeOf(Request), 0, @ptrCast(&kernel), @sizeOf(linux.sockaddr.nl))) != .SUCCESS) return -1;
    // the answer: a header, then the error (0 for the acknowledgement)
    var answer: [64]u8 align(4) = undefined;
    const got = linux.recvfrom(fd, &answer, answer.len, 0, null, null);
    if (linux.errno(got) != .SUCCESS or got < 20) return -1;
    return std.mem.readInt(i32, answer[16..20], .native);
}

/// The address the kernel sends to the mDNS group from, as the deck finds its own.
fn fromAddress() ?[4]u8 {
    const rc = linux.socket(linux.AF.INET, linux.SOCK.DGRAM | linux.SOCK.CLOEXEC, 0);
    if (linux.errno(rc) != .SUCCESS) return null;
    const fd: i32 = @intCast(rc);
    defer os.sys.close(fd);
    const to: linux.sockaddr.in = .{ .port = std.mem.nativeToBig(u16, mdns.port), .addr = @bitCast(mdns.group) };
    if (linux.errno(linux.connect(fd, @ptrCast(&to), @sizeOf(linux.sockaddr.in))) != .SUCCESS) return null;
    var from: linux.sockaddr.in = undefined;
    var len: linux.socklen_t = @sizeOf(linux.sockaddr.in);
    if (linux.errno(linux.getsockname(fd, @ptrCast(&from), &len)) != .SUCCESS) return null;
    return @bitCast(from.addr);
}

/// The interface the route to the mDNS group leaves by, named as the deck is told to find
/// its network: the container's own, or the loopback where the test routed the group over
/// it. The machine running the tests has no board Ethernet. Written into `name`.
fn routedName(name: *[16:0]u8) ![]const u8 {
    const dir = os.sys.open("/sys/class/net", .{ .ACCMODE = .RDONLY, .DIRECTORY = true }, 0) orelse return error.TestUnexpectedResult;
    defer os.sys.close(dir);
    var entries: [2048]u8 align(@alignOf(linux.dirent64)) = undefined;
    while (true) {
        const got = linux.getdents64(dir, &entries, entries.len);
        if (linux.errno(got) != .SUCCESS or got == 0) return error.TestUnexpectedResult;
        var at: usize = 0;
        while (at < got) {
            const entry: *align(1) linux.dirent64 = @ptrCast(&entries[at]);
            at += entry.reclen;
            const each = std.mem.sliceTo(@as([*:0]const u8, @ptrCast(&entry.name)), 0);
            if (each.len == 0 or each[0] == '.' or each.len >= name.len) continue;
            switch (os.net.find(.{ .name = each }, mdns.group, mdns.port)) {
                .found => |found| if (found.address != null) {
                    @memcpy(name[0..each.len], each);
                    name[each.len] = 0;
                    return name[0..each.len];
                },
                .none, .failed => {},
            }
        }
    }
}

/// A desktop's socket on the group, joined where the deck joins.
fn desktopSocket(address: [4]u8) !i32 {
    const rc = linux.socket(linux.AF.INET, linux.SOCK.DGRAM | linux.SOCK.CLOEXEC, 0);
    if (linux.errno(rc) != .SUCCESS) return error.TestUnexpectedResult;
    const fd: i32 = @intCast(rc);
    const one: c_int = 1;
    _ = linux.setsockopt(fd, linux.SOL.SOCKET, linux.SO.REUSEADDR, std.mem.asBytes(&one), @sizeOf(c_int));
    _ = linux.setsockopt(fd, linux.SOL.SOCKET, linux.SO.REUSEPORT, std.mem.asBytes(&one), @sizeOf(c_int));
    const bound: linux.sockaddr.in = .{ .port = std.mem.nativeToBig(u16, mdns.port), .addr = 0 };
    try testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.bind(fd, @ptrCast(&bound), @sizeOf(linux.sockaddr.in))));
    const membership = extern struct { multiaddr: [4]u8, interface: [4]u8 }{ .multiaddr = mdns.group, .interface = address };
    try testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.setsockopt(fd, linux.IPPROTO.IP, linux.IP.ADD_MEMBERSHIP, std.mem.asBytes(&membership), @sizeOf(@TypeOf(membership)))));
    _ = linux.setsockopt(fd, linux.IPPROTO.IP, linux.IP.MULTICAST_IF, &address, 4);
    return fd;
}

fn toGroup(fd: i32, bytes: []const u8) !void {
    const to: linux.sockaddr.in = .{ .port = std.mem.nativeToBig(u16, mdns.port), .addr = @bitCast(mdns.group) };
    try testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.sendto(fd, bytes.ptr, bytes.len, 0, @ptrCast(&to), @sizeOf(linux.sockaddr.in))));
}

/// The deck's announcement, heard on the group within a few seconds: its records.
fn awaitAnnouncement(fd: i32) !mdns.Message(.{ .questions = 4, .records = 8 }) {
    return awaitAnnouncementWithTtl(fd, 4500);
}

fn awaitAnnouncementWithTtl(fd: i32, ttl: u32) !mdns.Message(.{ .questions = 4, .records = 8 }) {
    const until = os.sys.monotonicNs() + 5 * std.time.ns_per_s;
    var datagram: [mdns.datagram_most]u8 = undefined;
    while (os.sys.monotonicNs() < until) {
        var waiting = [_]linux.pollfd{.{ .fd = fd, .events = linux.POLL.IN, .revents = 0 }};
        if (linux.poll(&waiting, 1, 200) != 1) continue;
        const rc = linux.recvfrom(fd, &datagram, datagram.len, 0, null, null);
        if (linux.errno(rc) != .SUCCESS) continue;
        const m = mdns.Message(.{ .questions = 4, .records = 8 }).decode(datagram[0..rc]) catch continue;
        if (!m.isResponse()) continue;
        for (m.recordSlice()) |r| if (r.data == .txt) if (r.data.txt.get("uid")) |uid| {
            if (std.mem.eql(u8, uid, "0123456789abcdef") and r.ttl == ttl) return m;
        };
    }
    return error.TestUnexpectedResult;
}

fn awaitPeer(uid: core.ids.Uid) !Peer {
    const until = os.sys.monotonicNs() + 5 * std.time.ns_per_s;
    var list: [deck.config.net.peers]deck.net.Found = undefined;
    while (os.sys.monotonicNs() < until) {
        if (shared.peers.read(&list)) |got| for (list[0..got.len]) |held| if (held.peer.uid == uid) return held.peer;
        os.sys.sleepNs(5 * std.time.ns_per_ms);
    }
    return error.TestUnexpectedResult;
}

test "the deck announces itself on the mDNS group, its uid, kind, port and address; answers a question for the service; and keeps a desktop that announces itself" {
    const brought = try loopbackUp();
    defer if (brought) loopbackDown();
    const routed = try routeUp();
    defer if (routed) {
        _ = route(.delete);
    };
    const address = fromAddress().?;
    const desktop = try desktopSocket(address);
    defer os.sys.close(desktop);

    try shared.init();
    defer shared.deinit();
    thread.init(&shared, deck_uid, "test-build");
    var network_name: [16:0]u8 = undefined;
    thread.network = .{ .name = try routedName(&network_name) };
    try thread.start();
    var stopped = false;
    defer if (!stopped) thread.stop();
    try testing.expectEqual(deck.Thread.Placed.in_place, thread.thread.awaitInPlace(5 * std.time.ns_per_s));

    // announced
    const announced = try awaitAnnouncement(desktop);
    var port: ?u16 = null;
    var a: ?[4]u8 = null;
    for (announced.recordSlice()) |r| switch (r.data) {
        .srv => |s| port = s.port,
        .a => |got| a = got,
        .txt => |t| try testing.expectEqualStrings("deck", t.get("kind").?),
        else => {},
    };
    try testing.expectEqual(@as(?u16, deck.config.net.port), port);
    try testing.expectEqual(@as(?[4]u8, address), a);

    // a desktop announces itself, as one answering a question for the service writes it
    const service: mdns.Name = try .of(&.{ "_zlktr", "_tcp", "local" });
    const instance: mdns.Name = try .of(&.{ "Studio", "_zlktr", "_tcp", "local" });
    const host: mdns.Name = try .of(&.{ "studio", "local" });
    var out: [512]u8 = undefined;
    var w: mdns.Writer(16) = try .init(&out, 0, mdns.response_flags);
    try w.record(&.{ .name = service, .type = .ptr, .ttl = 4500, .data = .{ .ptr = instance } });
    try w.record(&.{ .name = instance, .type = .srv, .flush = true, .ttl = 120, .data = .{ .srv = .{ .port = 5640, .target = host } } });
    try w.record(&.{ .name = instance, .type = .txt, .flush = true, .ttl = 4500, .data = .{ .txt = try .of(&.{ "uid=fedcba9876543210", "kind=desktop", "name=Studio" }) } });
    try w.record(&.{ .name = host, .type = .a, .flush = true, .ttl = 120, .data = .{ .a = .{ 192, 0, 2, 20 } } });
    try toGroup(desktop, w.finish());
    const found = try awaitPeer(.from(0xFEDC_BA98_7654_3210));
    try testing.expectEqual(core.discovery.Kind.desktop, found.kind);
    try testing.expectEqualStrings("Studio", found.nameText());
    try testing.expectEqual(@as(u16, 5640), found.port);
    try testing.expectEqual(@as(?[4]u8, .{ 192, 0, 2, 20 }), found.address4);
    try testing.expectEqual(@as(?[16]u8, null), found.address6);

    // that desktop pairs: what the screen draws names it, as it announced itself
    try testing.expect(shared.requests.push(&.pair));
    os.sys.signal(shared.wake);
    const shown = try awaitPairing(&codeShown);
    var typed: [6]u8 = undefined;
    for (&typed, shown.code.?) |*t, d| t.* = '0' + d;
    const fd = try connect();
    defer os.sys.close(fd);
    _ = open(fd, .from(0xFEDC_BA98_7654_3210), .{ .code = &typed }, @splat(0x42)).session;
    const paired = try awaitPairing(&pairedNow);
    try testing.expectEqual(@as(?core.ids.Uid, .from(0xFEDC_BA98_7654_3210)), paired.paired);
    try testing.expectEqualStrings("Studio", paired.pairedName());

    // a question for the service: the deck answers
    var q: [128]u8 = undefined;
    var asking: mdns.Writer(8) = try .init(&q, 0, 0);
    try asking.question(.{ .name = service, .type = .ptr });
    try toGroup(desktop, asking.finish());
    _ = try awaitAnnouncement(desktop);

    // Orderly stop withdraws before closing the socket; buffered startup packets
    // cannot satisfy this check because only the zero-TTL answer is accepted.
    thread.stop();
    stopped = true;
    const goodbye = try awaitAnnouncementWithTtl(desktop, 0);
    try testing.expectEqual(@as(usize, 4), goodbye.recordSlice().len);
    for (goodbye.recordSlice()) |record| try testing.expectEqual(@as(u32, 0), record.ttl);
}

test "a failed multicast membership is not retained; a real interface can join, leave and rejoin" {
    const brought = try loopbackUp();
    defer if (brought) loopbackDown();
    const routed = try routeUp();
    defer if (routed) {
        _ = route(.delete);
    };
    var network_name: [16:0]u8 = undefined;
    const selected = switch (deck.net.multicast.current(.{ .name = try routedName(&network_name) })) {
        .interface => |interface| interface,
        .none, .failed => return error.TestUnexpectedResult,
    };
    var group = try deck.net.multicast.Socket.open();
    defer group.close();
    // An interface index no kernel interface can have, with the real source address.
    var absent = selected;
    absent.index = std.math.maxInt(i32);
    for (0..2) |_| {
        try testing.expectError(error.NoMembership, group.select(absent));
        try testing.expectEqual(@as(?deck.net.multicast.Interface, null), group.joined);
    }
    try group.select(selected);
    try testing.expectEqual(selected, group.joined.?);
    try group.select(null);
    try testing.expectEqual(@as(?deck.net.multicast.Interface, null), group.joined);
    try group.select(selected);
    try testing.expectEqual(selected, group.joined.?);
}

test "discovery looks again after a failed join, and only then; a failed send keeps its datagram and is tried again after the wait, not sooner" {
    const brought = try loopbackUp();
    defer if (brought) loopbackDown();
    const routed = try routeUp();
    defer if (routed) {
        _ = route(.delete);
    };
    try shared.init();
    defer shared.deinit();
    thread.init(&shared, deck_uid, "test-build");
    var network_name: [16:0]u8 = undefined;
    thread.network = .{ .name = try routedName(&network_name) };
    var group = try deck.net.multicast.Socket.open();
    const fd = group.fd;
    defer {
        group.fd = fd;
        group.close();
    }
    const retry = deck.config.net.retry_ms * std.time.ns_per_ms;
    // the kernel refuses the join: no socket of that number
    group.fd = -1;
    try testing.expectEqual(@as(?u64, 0), thread.look_at_ns);
    thread.discover(&group, 0);
    try testing.expect(group.joined == null);
    try testing.expectEqual(@as(?u64, retry), thread.look_at_ns);
    // no look before the wait is out: a look then would set its own retry
    thread.discover(&group, retry - 1);
    try testing.expectEqual(@as(?u64, retry), thread.look_at_ns);
    thread.discover(&group, retry);
    try testing.expectEqual(@as(?u64, 2 * retry), thread.look_at_ns);
    try testing.expect(group.joined == null);
    // the join taken: nothing asks for a look until the kernel says the network changed
    group.fd = fd;
    thread.discover(&group, 2 * retry);
    try testing.expect(group.joined != null);
    try testing.expectEqual(@as(?u64, null), thread.look_at_ns);

    var query: [128]u8 = undefined;
    var writer: mdns.Writer(8) = try .init(&query, 0, 0);
    try writer.question(.{ .name = try .of(&.{ "_zlktr", "_tcp", "local" }), .type = .ptr });
    thread.discovery.heard(writer.finish(), 2 * retry + 1);
    group.fd = -1;
    thread.discover(&group, 2 * retry + 1);
    const pending = thread.datagram_pending;
    try testing.expect(pending != 0);
    try testing.expectEqual(3 * retry + 1, thread.send_after_ns);
    var copy: [mdns.datagram_most]u8 = undefined;
    @memcpy(copy[0..pending], thread.datagram_out[0..pending]);
    group.fd = fd;
    thread.discover(&group, 3 * retry);
    try testing.expectEqual(pending, thread.datagram_pending);
    try testing.expectEqualSlices(u8, copy[0..pending], thread.datagram_out[0..pending]);
    thread.discover(&group, 3 * retry + 1);
    try testing.expectEqual(@as(usize, 0), thread.datagram_pending);
    try testing.expectEqual(@as(u64, 0), thread.send_after_ns);
}

test "a connection that has not proved itself by its time is closed, its place free again; one that has stays" {
    try shared.init();
    defer shared.deinit();
    thread.init(&shared, deck_uid, "test-build");
    var pair: [2]i32 = undefined;
    try testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.socketpair(linux.AF.UNIX, linux.SOCK.STREAM | linux.SOCK.CLOEXEC, 0, &pair)));
    defer os.sys.close(pair[1]);
    const prove_ns = deck.config.net.prove_within_ms * std.time.ns_per_ms;
    const c = &thread.connections[0];
    c.fd = pair[0];
    c.link.init();
    c.accepted_ns = 1_000;
    thread.unproved(1_000 + prove_ns - 1);
    try testing.expectEqual(@as(?i32, pair[0]), c.fd);
    thread.unproved(1_000 + prove_ns);
    try testing.expectEqual(@as(?i32, null), c.fd);
    // the far end sees its connection closed
    var byte: [1]u8 = undefined;
    try testing.expectEqual(@as(usize, 0), linux.read(pair[1], &byte, 1));
}

test "a code ended at the deck is said cancelled, and a desktop that types it then is refused" {
    const brought = try loopbackUp();
    defer if (brought) loopbackDown();
    try shared.init();
    defer shared.deinit();
    thread.init(&shared, deck_uid, "test-build");
    try thread.start();
    defer thread.stop();
    try testing.expectEqual(deck.Thread.Placed.in_place, thread.thread.awaitInPlace(5 * std.time.ns_per_s));

    try testing.expect(shared.requests.push(&.pair));
    os.sys.signal(shared.wake);
    const shown = try awaitPairing(&codeShown);
    var typed: [6]u8 = undefined;
    for (&typed, shown.code.?) |*t, d| t.* = '0' + d;

    // CANCEL touched, as the controls thread asks
    try testing.expect(shared.requests.push(&.cancel));
    os.sys.signal(shared.wake);
    const gone = try awaitPairing(&cancelledNow);
    try testing.expectEqual(@as(?[6]u8, null), gone.code);

    const fd = try connect();
    defer os.sys.close(fd);
    try testing.expect(open(fd, desktop_uid, .{ .code = &typed }, @splat(0x42)) == .failed);
}
