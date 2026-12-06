//! One read of a link's node: a header and its payload, as the kernel's link driver writes
//! them (xz-linux, drivers/misc/mculink/link.zig; xz/docs/mculink/spec/README.md). A record
//! is a reply of the microcontroller's, or word that it has stopped or started answering.
//!
//! The driver delivers a reply only when it differs from the last it delivered, and once
//! after every open and after the device was not answering: a reader starts with the
//! present reply, and silence is a device at rest. `seq` counts the replies delivered, so a
//! gap in it is replies the reader was too slow for. The reply is as it came off the wire,
//! its check included; the driver has checked it and delivers none that fails.
//!
//! Pure: bytes in, a value out. What is counted of each outcome is the reader's.
const std = @import("std");
const board = @import("board");

/// Little endian: when (the monotonic clock, nanoseconds), the reply's number, the
/// payload's length, the record's kind.
pub const header_len = 16;

/// The longest read: a header and the longest reply of any link.
pub const max_len = header_len + board.links.max_read;

const kind_frame = 0;
const kind_state = 1;

/// A state's payload: whether, why, and two zero bytes.
const state_len = 4;
const state_answering = 0;

/// A reply. `bytes` are the read's own and last as long as its buffer does.
pub const Frame = struct {
    /// When the reply changed to this.
    t_ns: u64,
    seq: u32,
    bytes: []const u8,
};

/// Why a microcontroller is not answering: the driver's numbers.
pub const Reason = enum(u8) {
    /// A frame waited for the device's ready line longer than the driver allows.
    ready_timeout = 1,
    /// The transfer itself failed.
    no_answer = 2,
    _,

    pub fn text(self: Reason) []const u8 {
        return switch (self) {
            .ready_timeout => "its ready line did not come",
            .no_answer => "the transfer failed",
            _ => "for a reason this program does not know",
        };
    }
};

/// Whether the microcontroller is answering, as the driver last said.
pub const State = union(enum) {
    answering,
    not_answering: Reason,
};

pub const Record = union(enum) {
    frame: Frame,
    state: struct { t_ns: u64, now: State },
};

pub const Read = union(enum) {
    record: Record,
    /// Not a header and the payload its length says, or a payload that is not this link's
    /// reply or a state.
    malformed,
    /// A kind this program does not know: passed over.
    unknown,
};

/// One read's bytes from the node of `link`.
pub fn parse(link: board.links.Id, got: []const u8) Read {
    if (got.len < header_len) return .malformed;
    const payload = got[header_len..];
    if (payload.len != std.mem.readInt(u16, got[12..14], .little)) return .malformed;
    const t_ns = std.mem.readInt(u64, got[0..8], .little);
    switch (std.mem.readInt(u16, got[14..16], .little)) {
        kind_frame => {
            if (payload.len != board.links.of(link).read) return .malformed;
            return .{ .record = .{ .frame = .{ .t_ns = t_ns, .seq = std.mem.readInt(u32, got[8..12], .little), .bytes = payload } } };
        },
        kind_state => {
            if (payload.len != state_len) return .malformed;
            const now: State = if (payload[0] == state_answering) .answering else .{ .not_answering = @fromBackingInt(payload[1]) };
            return .{ .record = .{ .state = .{ .t_ns = t_ns, .now = now } } };
        },
        else => return .unknown,
    }
}

const testing = std.testing;

/// A record as the driver writes it: the header for `payload_len` bytes, which are zero.
fn written(buf: *[max_len]u8, t_ns: u64, seq: u32, kind: u16, payload_len: usize) []u8 {
    @memset(buf, 0);
    std.mem.writeInt(u64, buf[0..8], t_ns, .little);
    std.mem.writeInt(u32, buf[8..12], seq, .little);
    std.mem.writeInt(u16, buf[12..14], @intCast(payload_len), .little);
    std.mem.writeInt(u16, buf[14..16], kind, .little);
    return buf[0 .. header_len + payload_len];
}

test "a read is a header and one reply of the link's length" {
    var buf: [max_len]u8 = undefined;
    const got = written(&buf, 41_900_988_990, 7, kind_frame, board.links.of(.jog_l).read);
    got[header_len + 10] = 0x7a;
    const frame = parse(.jog_l, got).record.frame;
    try testing.expectEqual(@as(u64, 41_900_988_990), frame.t_ns);
    try testing.expectEqual(@as(u32, 7), frame.seq);
    try testing.expectEqual(@as(usize, 24), frame.bytes.len);
    try testing.expectEqual(@as(u8, 0x7a), frame.bytes[10]);
    // the longest reply fills the longest read
    const longest = written(&buf, 1, 0, kind_frame, board.links.of(.mixer).read);
    try testing.expectEqual(@as(usize, max_len), longest.len);
    try testing.expectEqual(@as(usize, 56), parse(.mixer, longest).record.frame.bytes.len);
}

test "a state says the device is answering, or why it is not" {
    var buf: [max_len]u8 = undefined;
    const got = written(&buf, 5, 0, kind_state, state_len);
    try testing.expectEqual(State.answering, parse(.mixer, got).record.state.now);
    got[header_len] = 1;
    got[header_len + 1] = 1;
    const state = parse(.mixer, got).record.state;
    try testing.expectEqual(@as(u64, 5), state.t_ns);
    try testing.expectEqual(State{ .not_answering = .ready_timeout }, state.now);
    got[header_len + 1] = 2;
    try testing.expectEqual(State{ .not_answering = .no_answer }, parse(.mixer, got).record.state.now);
    // a reason the driver may gain is still a device not answering
    got[header_len + 1] = 9;
    const unknown = parse(.mixer, got).record.state.now.not_answering;
    try testing.expectEqualStrings("for a reason this program does not know", unknown.text());
}

test "what is not a record of this link is malformed; a kind not known is passed over" {
    var buf: [max_len]u8 = undefined;
    // shorter than a header
    try testing.expectEqual(Read.malformed, parse(.power, buf[0..15]));
    // a length that is not what was read
    const short = written(&buf, 0, 0, kind_frame, board.links.of(.power).read);
    try testing.expectEqual(Read.malformed, parse(.power, short[0 .. short.len - 1]));
    // another link's reply
    try testing.expectEqual(Read.malformed, parse(.power, written(&buf, 0, 0, kind_frame, board.links.of(.jog_l).read)));
    // a state of the wrong length
    try testing.expectEqual(Read.malformed, parse(.power, written(&buf, 0, 0, kind_state, state_len + 1)));
    try testing.expectEqual(Read.unknown, parse(.power, written(&buf, 0, 0, 2, 4)));
}
