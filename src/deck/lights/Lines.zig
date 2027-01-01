//! The twelve key lights on the SoC's own lines (`board.lights`), through the kernel's LED
//! class: a light is written when what it is to show differs from what it was last
//! written, and every one once at the first showing, since what a program before left lit
//! is not known. The controls thread holds this and writes it, from the lights' value.
//!
//! A write is an open, a write of two bytes and a close of a file of sysfs, which sets a
//! line's level and waits for nothing. A light that cannot be written is said once and not
//! tried again until what it is to show changes: at most twelve writes a showing, and none
//! while nothing changes.
const std = @import("std");
const os = @import("os");
const board = @import("board");

const Lines = @This();
const log = std.log.scoped(.controls);

pub const Line = board.lights.Line;
/// The lights lit.
pub const Set = std.EnumSet(Line);

/// What each light was last written; nothing before the first showing.
written: ?Set = null,
/// The lights whose file refused a write, each said once until it takes one.
faulted: Set = .{},

/// Every light that is not as `want` has it, written.
pub fn show(self: *Lines, want: Set) void {
    self.showWith(want, put);
}

fn showWith(self: *Lines, want: Set, write: *const fn (Line, bool) bool) void {
    for (std.enums.values(Line)) |line| {
        const lit = want.contains(line);
        if (self.written) |was| if (was.contains(line) == lit) continue;
        if (write(line, lit)) {
            self.faulted.remove(line);
        } else if (!self.faulted.contains(line)) {
            self.faulted.insert(line);
            log.warn("the light {s} ({s}) cannot be written: it stays as it is", .{ line.device(), line.path() });
        }
    }
    self.written = want;
}

/// The light's level written to its file: 1 lit, 0 dark.
fn put(line: Line, lit: bool) bool {
    const fd = os.sys.open(line.path(), .{ .ACCMODE = .WRONLY }, 0) orelse return false;
    defer os.sys.close(fd);
    return switch (os.sys.write(fd, if (lit) "1\n" else "0\n")) {
        .wrote => true,
        .err => false,
    };
}

const testing = std.testing;

/// What a test's writer was asked, in order, and the lights it refuses.
const Asked = struct {
    var list: [3 * Line.count]struct { Line, bool } = undefined;
    var len: usize = 0;
    var refuse: Set = .{};

    fn write(line: Line, lit: bool) bool {
        list[len] = .{ line, lit };
        len += 1;
        return !refuse.contains(line);
    }

    fn reset() void {
        len = 0;
        refuse = .{};
    }
};

test "the first showing writes every light, lit or dark; after it only a light that changed, and nothing while nothing does" {
    Asked.reset();
    var lines: Lines = .{};
    lines.showWith(.initMany(&.{ .menu, .selector }), Asked.write);
    try testing.expectEqual(Line.count, Asked.len);
    for (Asked.list[0..Asked.len], std.enums.values(Line)) |asked, line| {
        try testing.expectEqual(line, asked[0]);
        try testing.expectEqual(line == .menu or line == .selector, asked[1]);
    }
    // the same again: nothing
    lines.showWith(.initMany(&.{ .menu, .selector }), Asked.write);
    try testing.expectEqual(Line.count, Asked.len);
    // MENU out and BROWSE lit: those two, in the lights' order, and no other
    lines.showWith(.initMany(&.{ .browse, .selector }), Asked.write);
    try testing.expectEqual(Line.count + 2, Asked.len);
    try testing.expectEqual(.{ Line.browse, true }, Asked.list[Line.count]);
    try testing.expectEqual(.{ Line.menu, false }, Asked.list[Line.count + 1]);
}

test "a light that refuses its write is not tried again until it is to show something else" {
    Asked.reset();
    Asked.refuse = .initOne(.quantize);
    var lines: Lines = .{};
    lines.showWith(.initOne(.quantize), Asked.write);
    try testing.expect(lines.faulted.contains(.quantize));
    const after_first = Asked.len;
    lines.showWith(.initOne(.quantize), Asked.write);
    try testing.expectEqual(after_first, Asked.len);
    // to be dark now, and its file takes the write: tried, and no longer faulted
    Asked.refuse = .{};
    lines.showWith(.{}, Asked.write);
    try testing.expectEqual(after_first + 1, Asked.len);
    try testing.expectEqual(.{ Line.quantize, false }, Asked.list[after_first]);
    try testing.expect(!lines.faulted.contains(.quantize));
}
