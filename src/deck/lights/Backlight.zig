//! The panel's backlight, through the kernel's backlight class: the light put out at the
//! program's stop, and lit at its start when it was left out. At level 0 the kernel's driver
//! stops the PWM and lowers the enable line, which is dark. The level's sense (0 to the
//! table's greatest, rising with the light) is the kernel's tree's. The draw thread holds it
//! and writes it, so that the light's changes are ordered with the frames it gives.
const std = @import("std");
const os = @import("os");
const config = @import("config");

const Backlight = @This();
const log = std.log.scoped(.display);

/// A failure said once until the next that works.
fault_said: bool = false,

/// The light put out.
pub fn off(self: *Backlight) void {
    self.set(0);
}

/// The light lit at a start: a level of 0, which the last program's stop left,
/// given the default share of the greatest level; a level that lights, or none to be read,
/// left as it is. With no greatest level to be read there is no share to give: said, and left.
pub fn lit(self: *Backlight) void {
    if ((read(config.lights.panel.path) orelse return) != 0) return;
    const max = read(config.lights.panel.max_path) orelse return self.fault(config.lights.panel.max_path, "cannot be read");
    self.set(defaultOf(max));
}

/// The level that is the default share of `max`, to the nearest, and never dark.
fn defaultOf(max: u32) u32 {
    const share = config.lights.panel.default;
    return @max(1, @as(u32, @intCast((@as(u64, max) * share.level + share.of / 2) / share.of)));
}

test "the default light is the same share of the greatest level, however many levels there are" {
    try std.testing.expectEqual(@as(u32, 89), defaultOf(248));
    try std.testing.expectEqual(@as(u32, 1_184), defaultOf(3_300));
    // too few levels for the share: the least that lights
    try std.testing.expectEqual(@as(u32, 1), defaultOf(1));
    try std.testing.expect(defaultOf(std.math.maxInt(u32)) < std.math.maxInt(u32));
}

/// A level as the kernel's file at `path` gives it.
fn read(path: [*:0]const u8) ?u32 {
    var text: [16]u8 = undefined;
    return switch (os.sys.readFile(path, &text)) {
        .whole => |w| std.fmt.parseInt(u32, std.mem.trim(u8, w, " \n"), 10) catch null,
        else => null,
    };
}

fn set(self: *Backlight, level: u32) void {
    var text: [16]u8 = undefined;
    const bytes = std.fmt.bufPrint(&text, "{d}\n", .{level}) catch unreachable;
    const fd = os.sys.open(config.lights.panel.path, .{ .ACCMODE = .WRONLY }, 0) orelse return self.fault(config.lights.panel.path, "cannot be opened");
    defer os.sys.close(fd);
    switch (os.sys.write(fd, bytes)) {
        .wrote => self.fault_said = false,
        .err => self.fault(config.lights.panel.path, "refused the level"),
    }
}

fn fault(self: *Backlight, path: []const u8, what: []const u8) void {
    if (!self.fault_said) log.warn("the backlight ({s}) {s}", .{ path, what });
    self.fault_said = true;
}
