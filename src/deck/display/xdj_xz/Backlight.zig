//! The panel's backlight, through the kernel's backlight class: its level read and kept, the
//! light put out, and the kept level given back. At level 0 the kernel's driver stops the
//! PWM and lowers the enable line, which is dark. The level's sense (0 to the table's
//! greatest, rising with the light) is the kernel's tree's.
const std = @import("std");
const os = @import("os");
const config = @import("../../config.zig");

const Backlight = @This();
const log = std.log.scoped(.display);

/// The level read before the light was put out, given back when it is lit again.
kept: ?u16 = null,
/// A failure said once until the next that works.
fault_said: bool = false,

/// The light put out, its level kept first.
pub fn off(self: *Backlight) void {
    var text: [16]u8 = undefined;
    const read = os.sys.readFile(config.display.backlight_path, &text);
    self.kept = switch (read) {
        .whole => |w| std.fmt.parseInt(u16, std.mem.trim(u8, w, " \n"), 10) catch null,
        else => null,
    };
    self.set(0);
}

/// The light given back the level kept, or the tree's default when none was read.
pub fn on(self: *Backlight) void {
    self.set(self.kept orelse config.display.backlight_default);
    self.kept = null;
}

fn set(self: *Backlight, level: u16) void {
    var text: [8]u8 = undefined;
    const bytes = std.fmt.bufPrint(&text, "{d}\n", .{level}) catch unreachable;
    const fd = os.sys.open(config.display.backlight_path, .{ .ACCMODE = .WRONLY }, 0) orelse return self.fault("cannot be opened");
    defer os.sys.close(fd);
    switch (os.sys.write(fd, bytes)) {
        .wrote => self.fault_said = false,
        .err => self.fault("refused the level"),
    }
}

fn fault(self: *Backlight, what: []const u8) void {
    if (!self.fault_said) log.warn("the backlight ({s}) {s}", .{ config.display.backlight_path, what });
    self.fault_said = true;
}
