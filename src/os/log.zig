//! Where a program's log lines go: to the console, written directly, and, once the program
//! has asked for it, a copy to the kernel's log, /dev/kmsg, so `dmesg` over SSH reads them
//! beside the kernel's own lines. The copy is at the kernel's debug level, which the console
//! (loglevel=7) does not print: printed through the kernel, the console's lines came late
//! under load, up to tens of seconds behind the program, and twice.
//!
//! The kernel limits how many lines a program may write to its log until that limit is
//! lifted (the sysctl printk_devkmsg, which the supervisor sets at its start): the copy
//! begins when the program says so, `openKernelLog`, not at its first line. A real-time
//! thread logs nothing: a write here takes the kernel's printk locks.
const std = @import("std");
const sys = @import("sys.zig");

/// The longest line: the kernel takes one record of about 1 KiB from a write.
pub const line_max = 1000;

/// /dev/kmsg, once it is open. Opened before the program starts a thread, so every thread
/// started after sees it.
var kmsg: ?i32 = null;

/// The kernel's debug level, below what the console prints.
const quiet = "<7>";

/// From here every line is copied to the kernel's log. Called once, before any thread is
/// started.
pub fn openKernelLog() void {
    kmsg = sys.open("/dev/kmsg", .{ .ACCMODE = .WRONLY }, 0);
}

/// std.log's sink: the console (standard error), and the copy to the kernel's log once it
/// is open. A line is its level, the scope it was logged under when that is not the
/// default one, and the text: `info: supervisor: the link is up`.
pub fn write(comptime level: std.log.Level, comptime scope: @TypeOf(.enum_literal), comptime fmt: []const u8, args: anytype) void {
    var buf: [line_max]u8 = undefined;
    const line = format(&buf, level, scope, fmt, args);
    _ = sys.write(2, line[quiet.len..]);
    // one write is one record
    if (kmsg) |fd| _ = sys.write(fd, line);
}

/// One line, `<7>level: scope: text` and its line's end, cut at `line_max`: the copy for
/// the kernel's log is the whole, the console's line is the whole without the level.
fn format(buf: *[line_max]u8, comptime level: std.log.Level, comptime scope: @TypeOf(.enum_literal), comptime fmt: []const u8, args: anytype) []const u8 {
    const head = quiet ++ comptime level.asText() ++ ": " ++ (if (scope == .default) "" else @tagName(scope) ++ ": ");
    @memcpy(buf[0..head.len], head);
    const room = buf[head.len .. buf.len - 1];
    const body = std.fmt.bufPrint(room, fmt, args) catch room;
    buf[head.len + body.len] = '\n';
    return buf[0 .. head.len + body.len + 1];
}

test "a line is the kernel's debug level, std.log's name for its level, the scope when it has one, the text, its end" {
    var buf: [line_max]u8 = undefined;
    try std.testing.expectEqualStrings("<7>info: deck: ready (2 decks)\n", format(&buf, .info, .default, "deck: ready ({d} decks)", .{2}));
    try std.testing.expectEqualStrings("<7>error: audio: deck-1: gone\n", format(&buf, .err, .default, "audio: deck-{d}: gone", .{1}));
    try std.testing.expectEqualStrings("<7>warning: kms: slow\n", format(&buf, .warn, .default, "kms: slow", .{}));
    try std.testing.expectEqualStrings("<7>info: supervisor: deck exited with status 1\n", format(&buf, .info, .supervisor, "{s} exited with status {d}", .{ "deck", 1 }));
    // a line longer than a record is cut, not lost
    const long: [line_max + 10]u8 = @splat('x');
    try std.testing.expectEqual(@as(usize, line_max), format(&buf, .info, .default, "{s}", .{&long}).len);
}
