//! Where a program's log lines go: to the console, written directly, and a copy to the
//! kernel's log, /dev/kmsg, so `dmesg` over SSH reads them beside the kernel's own lines. The
//! copy is at the kernel's debug level, which the console (loglevel=7) does not print:
//! printed through the kernel, the console's lines came late under load, up to tens of
//! seconds behind the program, and twice. The supervisor turns the kernel's limit on user
//! lines off at start (printk_devkmsg). A real-time thread logs nothing: a write here takes
//! the kernel's printk locks.
const std = @import("std");
const sys = @import("sys.zig");

/// The longest line: the kernel takes one record of about 1 KiB from a write.
pub const line_max = 1000;

/// /dev/kmsg, opened at the first line by whichever thread logs first.
var kmsg = std.atomic.Value(i32).init(-1);

/// The kernel's debug level, below what the console prints.
const quiet = "<7>";

/// std.log's sink: the console (standard error), and a copy to /dev/kmsg.
pub fn write(comptime level: std.log.Level, comptime scope: @TypeOf(.enum_literal), comptime fmt: []const u8, args: anytype) void {
    _ = scope;
    var buf: [line_max]u8 = undefined;
    const line = format(&buf, level, fmt, args);
    _ = sys.write(2, line[quiet.len..]);
    var fd = kmsg.load(.acquire);
    if (fd < 0) {
        fd = sys.open("/dev/kmsg", .{ .ACCMODE = .WRONLY }, 0) orelse return;
        kmsg.store(fd, .release);
    }
    // one write is one record
    _ = sys.write(fd, line);
}

/// One line, `<7>level: text` and its line's end, cut at `line_max`: the copy for the
/// kernel's log is the whole, the console's line is the whole without the level.
fn format(buf: *[line_max]u8, comptime level: std.log.Level, comptime fmt: []const u8, args: anytype) []const u8 {
    const head = quiet ++ comptime level.asText() ++ ": ";
    @memcpy(buf[0..head.len], head);
    const room = buf[head.len .. buf.len - 1];
    const body = std.fmt.bufPrint(room, fmt, args) catch room;
    buf[head.len + body.len] = '\n';
    return buf[0 .. head.len + body.len + 1];
}

test "a line is the kernel's debug level, std.log's name for its level, the text, its end" {
    var buf: [line_max]u8 = undefined;
    try std.testing.expectEqualStrings("<7>info: deck: ready (2 decks)\n", format(&buf, .info, "deck: ready ({d} decks)", .{2}));
    try std.testing.expectEqualStrings("<7>error: audio: deck-1: gone\n", format(&buf, .err, "audio: deck-{d}: gone", .{1}));
    try std.testing.expectEqualStrings("<7>warning: kms: slow\n", format(&buf, .warn, "kms: slow", .{}));
    // a line longer than a record is cut, not lost
    const long: [line_max + 10]u8 = @splat('x');
    try std.testing.expectEqual(@as(usize, line_max), format(&buf, .info, "{s}", .{&long}).len);
}
