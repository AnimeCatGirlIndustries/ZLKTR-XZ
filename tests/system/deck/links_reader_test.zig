//! The reader of a link's node on a real descriptor: one read a record, nothing waiting, a
//! node that has ended. The far end is a socket that keeps each write as one read, as the
//! node does; the real node is tests/machine/links/.
const std = @import("std");
const devices = @import("devices");

const linux = std.os.linux;
const testing = std.testing;
const Reader = devices.links.Reader;
const record = devices.links.record;

/// A pair of descriptors: what is written to the second is read from the first, a write a
/// read, and the first never waits.
fn pair() ![2]i32 {
    var fds: [2]i32 = undefined;
    const rc = linux.socketpair(linux.AF.UNIX, linux.SOCK.SEQPACKET | linux.SOCK.NONBLOCK, 0, &fds);
    try testing.expectEqual(linux.E.SUCCESS, linux.errno(rc));
    return fds;
}

/// A record as the driver writes it, sent whole: the header for a payload of `len` bytes
/// whose byte 10, when it has one, is `mark`.
fn send(fd: i32, seq: u32, kind: u16, len: usize, mark: u8) !void {
    var buf: [record.max_len]u8 = @splat(0);
    std.mem.writeInt(u64, buf[0..8], 1_000 + seq, .little);
    std.mem.writeInt(u32, buf[8..12], seq, .little);
    std.mem.writeInt(u16, buf[12..14], @intCast(len), .little);
    std.mem.writeInt(u16, buf[14..16], kind, .little);
    if (len > 10) buf[record.header_len + 10] = mark;
    const whole = buf[0 .. record.header_len + len];
    try testing.expectEqual(whole.len, linux.write(fd, whole.ptr, whole.len));
}

test "each read is a record; a gap in the numbers is replies lost; then nothing waits" {
    const fds = try pair();
    defer for (fds) |fd| {
        _ = linux.close(fd);
    };
    var reader: Reader = .{ .link = .jog_l };
    try testing.expectEqual(Reader.Next.nothing, reader.next(fds[0]));

    try send(fds[1], 4, 0, 24, 0x7a);
    try send(fds[1], 0, 1, 4, 0);
    try send(fds[1], 7, 0, 24, 0x7b);
    const first = reader.next(fds[0]).record.frame;
    try testing.expectEqual(@as(u32, 4), first.seq);
    try testing.expectEqual(@as(u8, 0x7a), first.bytes[10]);
    // the first reply: nothing is known of the one before
    try testing.expect(reader.fresh);
    try testing.expectEqual(record.State.answering, reader.next(fds[0]).record.state.now);
    try testing.expectEqual(@as(u8, 0x7b), reader.next(fds[0]).record.frame.bytes[10]);
    try testing.expectEqual(Reader.Next.nothing, reader.next(fds[0]));
    // 5 and 6 were never read: nothing is known of the reply before 7
    try testing.expectEqual(@as(u32, 2), reader.frames);
    try testing.expectEqual(@as(u32, 2), reader.lost);
    try testing.expect(reader.fresh);
    // 8 follows 7: the reply before it is the one last read
    try send(fds[1], 8, 0, 24, 0x7c);
    try testing.expectEqual(@as(u8, 0x7c), reader.next(fds[0]).record.frame.bytes[10]);
    try testing.expect(!reader.fresh);
    try testing.expectEqual(@as(u32, 2), reader.lost);

    // a descriptor begun again: the numbers start where the driver starts them
    reader.begin();
    try send(fds[1], 0, 0, 24, 0);
    _ = reader.next(fds[0]);
    try testing.expectEqual(@as(u32, 2), reader.lost);
    try testing.expect(reader.fresh);
    // and the reply after a begin is the first whatever its number: 2 here, after 0 and 1
    try send(fds[1], 1, 0, 24, 0);
    _ = reader.next(fds[0]);
    try testing.expect(!reader.fresh);
    reader.begin();
    try send(fds[1], 2, 0, 24, 0);
    _ = reader.next(fds[0]);
    try testing.expect(reader.fresh);
    try testing.expectEqual(@as(u32, 2), reader.lost);
}

test "the first reply after the device did not answer follows the one before it: what changed in between is a change, not a level" {
    const fds = try pair();
    defer for (fds) |fd| {
        _ = linux.close(fd);
    };
    var reader: Reader = .{ .link = .jog_l };
    try send(fds[1], 1, 0, 24, 0);
    _ = reader.next(fds[0]);
    try testing.expect(reader.fresh);
    for ([_]u8{ 1, 0 }) |stopped| {
        var said: [record.header_len + 4]u8 = @splat(0);
        std.mem.writeInt(u16, said[12..14], 4, .little);
        std.mem.writeInt(u16, said[14..16], 1, .little);
        said[record.header_len] = stopped;
        try testing.expectEqual(said.len, linux.write(fds[1], &said, said.len));
        const now = reader.next(fds[0]).record.state.now;
        try testing.expectEqual(stopped == 0, now == .answering);
    }
    try send(fds[1], 2, 0, 24, 0);
    _ = reader.next(fds[0]);
    try testing.expect(!reader.fresh);
}

test "what is not a record of the link is counted and said as passed over, one a read, so the caller's bound counts it" {
    const fds = try pair();
    defer for (fds) |fd| {
        _ = linux.close(fd);
    };
    var reader: Reader = .{ .link = .erp };
    // another link's reply, a kind not known, then a reply of this link
    try send(fds[1], 0, 0, 24, 0);
    try send(fds[1], 0, 9, 4, 0);
    try send(fds[1], 3, 0, 36, 0x11);
    try testing.expectEqual(Reader.Next.skipped, reader.next(fds[0]));
    try testing.expectEqual(Reader.Next.skipped, reader.next(fds[0]));
    try testing.expectEqual(@as(u8, 0x11), reader.next(fds[0]).record.frame.bytes[10]);
    try testing.expectEqual(@as(u32, 1), reader.malformed);
    try testing.expectEqual(@as(u32, 1), reader.unknown);
    try testing.expectEqual(@as(u32, 1), reader.frames);
}

test "a count at its most wraps to nothing with one more" {
    const fds = try pair();
    defer for (fds) |fd| {
        _ = linux.close(fd);
    };
    const most = std.math.maxInt(u32);
    var reader: Reader = .{ .link = .erp, .frames = most, .malformed = most, .unknown = most, .lost = most, .expect = 2 };
    try send(fds[1], 0, 0, 24, 0);
    try send(fds[1], 0, 9, 4, 0);
    try send(fds[1], 3, 0, 36, 0);
    for (0..3) |_| _ = reader.next(fds[0]);
    try testing.expectEqual(@as(u32, 0), reader.malformed);
    try testing.expectEqual(@as(u32, 0), reader.unknown);
    try testing.expectEqual(@as(u32, 0), reader.frames);
    // reply 2 was never read
    try testing.expectEqual(@as(u32, 0), reader.lost);
}

test "a read that gives nothing is the node ended, and so is a descriptor that is none" {
    const fds = try pair();
    defer _ = linux.close(fds[0]);
    var reader: Reader = .{ .link = .mixer };
    try send(fds[1], 0, 0, 56, 0);
    _ = linux.close(fds[1]);
    // what was written before the end is still read
    try testing.expect(reader.next(fds[0]) == .record);
    try testing.expectEqual(Reader.Next.gone, reader.next(fds[0]));
    try testing.expectEqual(Reader.Next.gone, reader.next(fds[0]));
    try testing.expectEqual(Reader.Next.gone, reader.next(-1));
}
