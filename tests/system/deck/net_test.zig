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

fn readAll(fd: i32, into: []u8) !void {
    var at: usize = 0;
    while (at < into.len) {
        const rc = linux.read(fd, into[at..].ptr, into.len - at);
        if (linux.errno(rc) != .SUCCESS or rc == 0) return error.ConnectionEnded;
        at += rc;
    }
}

/// One whole message, waited for.
fn receive(fd: i32) ![]const u8 {
    try readAll(fd, buffer[0..4]);
    const size = std.mem.readInt(u32, buffer[0..4], .little);
    if (size < 7 or size > msize) return error.TestUnexpectedResult;
    try readAll(fd, buffer[4..size]);
    return buffer[0..size];
}

/// The opening driven to its end over the socket.
fn open(fd: i32, opening: *ninep.opening.Opening) !ninep.opening.Opened {
    var out: [256]u8 = undefined;
    while (true) {
        switch (opening.send(&out)) {
            .message => |m| {
                try sendAll(fd, m.head);
                try sendAll(fd, m.body);
            },
            .ended => return error.TestUnexpectedResult,
            .idle => {},
        }
        const message = receive(fd) catch |e| switch (e) {
            // a server that refuses may end the connection
            error.ConnectionEnded => return .{ .failed = .{ .ended = .closed } },
            else => return e,
        };
        switch (opening.receive(message)) {
            .more => {},
            else => |done| return done,
        }
    }
}

/// A request on a session, and its reply.
fn ask(fd: i32, message: p.Message) !p.Message {
    var out: [256]u8 = undefined;
    try sendAll(fd, try ninep.codec.encode(&out, msize, 1, message));
    return (try ninep.codec.decode(try receive(fd), msize)).message;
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
    var opening: ninep.opening.Opening = .init(desktop_uid, msize, "", .{ .code = &typed }, @splat(0x42));
    const session = (try open(fd, &opening)).session;
    try testing.expectEqual(deck_uid, session.server);
    const paired = try awaitPairing(&pairedNow);
    try testing.expectEqual(desktop_uid, paired.paired.?);
    try testing.expectEqual(@as(?[6]u8, null), paired.code);

    // the device record
    _ = try ask(fd, .{ .twalk = try .init(ninep.client.root_fid, 2, &.{"device"}) });
    _ = try ask(fd, .{ .topen = .{ .fid = 2, .mode = p.open_mode.read } });
    const read = try ask(fd, .{ .tread = .{ .fid = 2, .offset = 0, .count = 1024 } });
    const device = (try core.model.device.Device.decode(read.rread.data)).device;
    try testing.expectEqual(deck_uid, device.uid);
    try testing.expectEqualStrings(deck.config.net.name, device.name);
    try testing.expectEqualStrings("test-build", device.program);
    os.sys.close(fd);

    // back, by the key alone: no code is shown now
    const again = try connect();
    defer os.sys.close(again);
    var resuming: ninep.opening.Opening = .init(desktop_uid, msize, "", .{ .session = &session.key }, @splat(0));
    try testing.expectEqual(deck_uid, (try open(again, &resuming)).session.server);

    // a key the deck never gave
    const other = try connect();
    defer os.sys.close(other);
    const never: ninep.pairing.Key = @splat(0x99);
    var guessing: ninep.opening.Opening = .init(desktop_uid, msize, "", .{ .session = &never }, @splat(0));
    try testing.expect((try open(other, &guessing)) == .failed);
}
