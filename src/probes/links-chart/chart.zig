//! What the charting probe says of what it reads: one line a record. A reply's line names
//! each byte that differs from that link's reply before it, by its place, what it was and
//! what it is; a link's first reply is said whole. It decodes nothing and knows no control:
//! a line is what a row of the control map (src/deck/links/control_map.zig) is written from.
//!
//! A byte's place is its place in the reply as the kernel's link driver hands it over,
//! which is the order the control map's offsets are in. The bytes of a reply's check are
//! not compared: they change with any other.
//!
//! Pure: no I/O, no allocation. A line is made in the caller's buffer.
const std = @import("std");
const board = @import("board");
const deck = @import("deck");

const links = board.links;
const record = deck.links.record;

/// The longest line: a time, a link's name and a reply's number, then every byte of the
/// longest reply as changed (its place, what it was, what it is).
pub const line_max = 48 + @as(usize, links.max_read) * 10;

pub const Chart = struct {
    /// Each link's reply before, once it has given one.
    last: [links.count][links.max_read]u8 = undefined,
    seen: [links.count]bool = @splat(false),
    /// Replies whose check failed, a link.
    bad_check: [links.count]u32 = @splat(0),
    /// Replies in which some byte changed, a link.
    changed: [links.count]u32 = @splat(0),
    /// The time the lines' times are counted from: the program's start.
    origin_ns: u64,

    /// One reply of `id`: what changed in it since the link's reply before.
    pub fn reply(self: *Chart, buf: *[line_max]u8, id: links.Id, frame: record.Frame) []const u8 {
        const l = @backingInt(id);
        var line: Line = .{ .buf = buf };
        self.head(&line, frame.t_ns, links.of(id).label);
        line.print("reply {d}", .{frame.seq});
        // a reply is exactly its link's length (links/record.zig); its check is its tail
        const covered = frame.bytes.len -| links.tail_len;
        const sound = links.checked(frame.bytes);
        if (!sound) self.bad_check[l] += 1;
        if (!self.seen[l]) {
            line.print(" whole {x}", .{frame.bytes});
        } else {
            var differs = false;
            for (frame.bytes[0..covered], self.last[l][0..covered], 0..) |now, before, place| {
                if (now == before) continue;
                differs = true;
                line.print(" {d}:{x:0>2}>{x:0>2}", .{ place, before, now });
            }
            if (differs) self.changed[l] += 1 else line.print(" same", .{});
        }
        if (!sound) line.print(" bad-check", .{});
        // a reply that failed its check is said and not kept: the next is compared with the
        // last good one, as the control map's decoder does
        if (sound or !self.seen[l]) {
            @memcpy(self.last[l][0..frame.bytes.len], frame.bytes);
            self.seen[l] = true;
        }
        return line.end();
    }

    /// What the driver said of a link's device.
    pub fn state(self: *Chart, buf: *[line_max]u8, id: links.Id, t_ns: u64, now: record.State) []const u8 {
        var line: Line = .{ .buf = buf };
        self.head(&line, t_ns, links.of(id).label);
        switch (now) {
            .answering => line.print("answering", .{}),
            .not_answering => |why| line.print("not-answering: {s}", .{why.text()}),
        }
        return line.end();
    }

    /// Something said of a link by the probe itself: that its node is open, not there, gone.
    pub fn note(self: *Chart, buf: *[line_max]u8, id: links.Id, t_ns: u64, what: []const u8) []const u8 {
        var line: Line = .{ .buf = buf };
        self.head(&line, t_ns, links.of(id).label);
        line.print("{s}", .{what});
        return line.end();
    }

    /// A mark the operator typed: what is about to be done at the controls.
    pub fn mark(self: *Chart, buf: *[line_max]u8, t_ns: u64, text: []const u8) []const u8 {
        var line: Line = .{ .buf = buf };
        self.head(&line, t_ns, "mark");
        line.print("{s}", .{text});
        return line.end();
    }

    /// A line's start: seconds and milliseconds since the program's start, then who.
    fn head(self: *const Chart, line: *Line, t_ns: u64, who: []const u8) void {
        const ms = (t_ns -| self.origin_ns) / std.time.ns_per_ms;
        line.print("{d: >6}.{d:0>3} {s} ", .{ ms / 1000, ms % 1000, who });
    }
};

/// A line being made in a buffer. What does not fit is left off: no line is longer than
/// `line_max`, which holds the longest there is.
const Line = struct {
    buf: *[line_max]u8,
    len: usize = 0,

    fn print(self: *Line, comptime format: []const u8, args: anytype) void {
        // room is kept for the line's end
        const room = self.buf[self.len .. line_max - 1];
        const made = std.fmt.bufPrint(room, format, args) catch return;
        self.len += made.len;
    }

    fn end(self: *Line) []const u8 {
        self.buf[self.len] = '\n';
        return self.buf[0 .. self.len + 1];
    }
};

const testing = std.testing;

/// A reply of `id`: zeros but what `set` writes, with its check.
fn replyOf(comptime id: links.Id, set: []const struct { usize, u8 }) [links.of(id).read]u8 {
    var frame: [links.of(id).read]u8 = @splat(0);
    for (set) |s| frame[s[0]] = s[1];
    links.stamp(&frame);
    return frame;
}

fn at(seconds: u64, ms: u64) u64 {
    return seconds * std.time.ns_per_s + ms * std.time.ns_per_ms;
}

test "a link's first reply is said whole, with its number and when" {
    var chart: Chart = .{ .origin_ns = at(100, 0) };
    var buf: [line_max]u8 = undefined;
    const first = replyOf(.jog_l, &.{ .{ 0, 0xA5 }, .{ 10, 0x01 } });
    const line = chart.reply(&buf, .jog_l, .{ .t_ns = at(101, 250), .seq = 7, .bytes = &first });
    var want: [200]u8 = undefined;
    try testing.expectEqualStrings(try std.fmt.bufPrint(&want, "     1.250 jog-l reply 7 whole {x}\n", .{&first}), line);
}

test "a later reply names each byte that changed: its place, what it was, what it is; and nothing else" {
    var chart: Chart = .{ .origin_ns = 0 };
    var buf: [line_max]u8 = undefined;
    // the power controller's reply with its left TEMPO slider's two bytes at 0x1f 0xdc,
    // then at 0x20 0x00: both bytes change, and the byte at 27 does not
    const before = replyOf(.power, &.{ .{ 2, 0x1f }, .{ 3, 0xdc }, .{ 27, 1 } });
    const after = replyOf(.power, &.{ .{ 2, 0x20 }, .{ 3, 0x00 }, .{ 27, 1 } });
    _ = chart.reply(&buf, .power, .{ .t_ns = at(0, 5), .seq = 1, .bytes = &before });
    const line = chart.reply(&buf, .power, .{ .t_ns = at(2, 40), .seq = 2, .bytes = &after });
    try testing.expectEqualStrings("     2.040 power reply 2 2:1f>20 3:dc>00\n", line);
    try testing.expectEqual(@as(u32, 1), chart.changed[@backingInt(links.Id.power)]);
}

test "a reply's check is not a change: a reply that differs only there is the same" {
    var chart: Chart = .{ .origin_ns = 0 };
    var buf: [line_max]u8 = undefined;
    const reply = replyOf(.panel, &.{.{ 3, 9 }});
    _ = chart.reply(&buf, .panel, .{ .t_ns = 0, .seq = 1, .bytes = &reply });
    const line = chart.reply(&buf, .panel, .{ .t_ns = at(0, 2), .seq = 2, .bytes = &reply });
    try testing.expectEqualStrings("     0.002 panel reply 2 same\n", line);
    try testing.expectEqual(@as(u32, 0), chart.changed[@backingInt(links.Id.panel)]);
}

test "a reply that fails its check is said to, and the next is compared with the last good one" {
    var chart: Chart = .{ .origin_ns = 0 };
    var buf: [line_max]u8 = undefined;
    const good = replyOf(.jog_r, &.{.{ 11, 0x10 }});
    var bad = replyOf(.jog_r, &.{.{ 11, 0x99 }});
    bad[4] ^= 0x40;
    const next = replyOf(.jog_r, &.{.{ 11, 0x11 }});
    _ = chart.reply(&buf, .jog_r, .{ .t_ns = 0, .seq = 1, .bytes = &good });
    try testing.expectEqualStrings("     0.001 jog-r reply 2 4:00>40 11:10>99 bad-check\n", chart.reply(&buf, .jog_r, .{ .t_ns = at(0, 1), .seq = 2, .bytes = &bad }));
    try testing.expectEqualStrings("     0.002 jog-r reply 3 11:10>11\n", chart.reply(&buf, .jog_r, .{ .t_ns = at(0, 2), .seq = 3, .bytes = &next }));
    try testing.expectEqual(@as(u32, 1), chart.bad_check[@backingInt(links.Id.jog_r)]);
}

test "each link's replies are compared with its own" {
    var chart: Chart = .{ .origin_ns = 0 };
    var buf: [line_max]u8 = undefined;
    const left = replyOf(.jog_l, &.{.{ 10, 1 }});
    const right = replyOf(.jog_r, &.{.{ 10, 2 }});
    _ = chart.reply(&buf, .jog_l, .{ .t_ns = 0, .seq = 1, .bytes = &left });
    // the right jog's first reply is whole, not the left's changed
    try testing.expect(std.mem.indexOf(u8, chart.reply(&buf, .jog_r, .{ .t_ns = 0, .seq = 1, .bytes = &right }), " whole ") != null);
    try testing.expectEqualStrings("     0.000 jog-l reply 2 same\n", chart.reply(&buf, .jog_l, .{ .t_ns = 0, .seq = 2, .bytes = &left }));
}

test "a device's state, a note of a link and a mark are a line each" {
    var chart: Chart = .{ .origin_ns = at(10, 0) };
    var buf: [line_max]u8 = undefined;
    try testing.expectEqualStrings("     0.500 mixer answering\n", chart.state(&buf, .mixer, at(10, 500), .answering));
    try testing.expectEqualStrings("     1.000 mixer not-answering: its ready line did not come\n", chart.state(&buf, .mixer, at(11, 0), .{ .not_answering = .ready_timeout }));
    try testing.expectEqualStrings("     0.000 jog-l open\n", chart.note(&buf, .jog_l, at(10, 0), "open"));
    try testing.expectEqualStrings("    75.012 mark PLAY, the left deck, three presses\n", chart.mark(&buf, at(85, 12), "PLAY, the left deck, three presses"));
}

test "the longest line there is fits: every byte of the longest reply changed" {
    var chart: Chart = .{ .origin_ns = 0 };
    var buf: [line_max]u8 = undefined;
    const zeros: [links.max_read]u8 = @splat(0);
    const ones: [links.max_read]u8 = @splat(0xFF);
    const longest = comptime longest: {
        for (links.table) |link| {
            if (link.read == links.max_read) break :longest link.id;
        }
        unreachable;
    };
    _ = chart.reply(&buf, longest, .{ .t_ns = 0, .seq = std.math.maxInt(u32), .bytes = &zeros });
    const line = chart.reply(&buf, longest, .{ .t_ns = at(99_999, 999), .seq = std.math.maxInt(u32), .bytes = &ones });
    // its last changed byte is there, and the line ends
    var last: [16]u8 = undefined;
    try testing.expect(std.mem.indexOf(u8, line, try std.fmt.bufPrint(&last, " {d}:00>ff", .{links.max_read - links.tail_len - 1})) != null);
    try testing.expect(std.mem.endsWith(u8, line, "bad-check\n"));
}
