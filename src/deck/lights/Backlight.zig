//! The panel's backlight, through the kernel's backlight class. The panel's driver in the
//! kernel puts it on with the display's mode, at the level its file has, and off when the
//! display is let go; at level 0 the kernel's driver stops the PWM and lowers the enable line,
//! which is dark. So a start that finds it off sets the level to 0 before the mode (`begin`),
//! and raises it from there when it may come up (`rise`); one that finds it lit leaves it. The
//! level's sense (0 to the table's greatest, rising with the light) is the kernel's tree's. The
//! draw thread holds it and writes it, so that the light's changes are ordered with the frames
//! it gives.
const std = @import("std");
const os = @import("os");
const board = @import("board");
const config = @import("config");

const Backlight = @This();
const log = std.log.scoped(.display);

/// A failure said once until the next that works.
fault_said: bool = false,
/// Where the light is in coming up: nothing known of it yet; on its way to `to` since `from_ns`,
/// at `at` by the last write that worked; there, or left as it was found.
state: union(enum) { found, rising: struct { to: u32, at: u32, from_ns: u64 }, up } = .found,

/// The kernel's files of the light.
pub const Files = struct {
    fn read(_: Files, path: [*:0]const u8) ?u32 {
        var text: [16]u8 = undefined;
        return switch (os.sys.readFile(path, &text)) {
            .whole => |w| std.fmt.parseInt(u32, std.mem.trim(u8, w, " \n"), 10) catch null,
            else => null,
        };
    }

    fn write(_: Files, path: [*:0]const u8, level: u32) os.sys.WriteFile {
        var text: [16]u8 = undefined;
        return os.sys.writeFile(path, std.fmt.bufPrint(&text, "{d}\n", .{level}) catch unreachable);
    }
};

/// Before the display's mode is set: a light the kernel has off is to stay so with the mode.
/// With no greatest level to be read nothing could raise it again, and the kernel's light is left
/// to come up as it does.
pub fn begin(self: *Backlight, files: anytype) void {
    if ((files.read(board.panel.light.power_path) orelse return) == 0) return;
    if (files.read(board.panel.light.max_path) == null) return self.fault(board.panel.light.max_path, "cannot be read");
    _ = self.set(files, 0);
}

/// The light put out: the display is lost.
pub fn off(self: *Backlight, files: anytype) void {
    _ = self.set(files, 0);
}

/// The light on its way up at `now_ns`, called each frame from when it may: from a level of 0 to
/// the default share of the greatest, over `config.lights.rise_ms`; a level that lights is left as
/// it is. One write a frame at the most, and none once it is up. What cannot be read or written is
/// said, and tried again at the next frame.
pub fn rise(self: *Backlight, files: anytype, now_ns: u64) void {
    switch (self.state) {
        .found => {
            const level = files.read(board.panel.light.path) orelse return self.fault(board.panel.light.path, "cannot be read");
            if (level != 0) {
                self.state = .up;
                return;
            }
            const max = files.read(board.panel.light.max_path) orelse return self.fault(board.panel.light.max_path, "cannot be read");
            self.state = .{ .rising = .{ .to = defaultOf(max), .at = 0, .from_ns = now_ns } };
        },
        .rising => |*rising| {
            const level = levelAt(rising.to, now_ns -| rising.from_ns);
            if (level == rising.at or !self.set(files, level)) return;
            rising.at = level;
            if (level == rising.to) self.state = .up;
        },
        .up => {},
    }
}

/// The level `ns` into the rise to `to`.
fn levelAt(to: u32, ns: u64) u32 {
    const whole = config.lights.rise_ms * std.time.ns_per_ms;
    return @intCast(@as(u64, to) * @min(ns, whole) / whole);
}

test "the light rises evenly from 0 to its level over the rise's time, and stays there" {
    const half = config.lights.rise_ms * std.time.ns_per_ms / 2;
    try std.testing.expectEqual(@as(u32, 0), levelAt(1_184, 0));
    try std.testing.expectEqual(@as(u32, 592), levelAt(1_184, half));
    try std.testing.expectEqual(@as(u32, 1_184), levelAt(1_184, 2 * half));
    try std.testing.expectEqual(@as(u32, 1_184), levelAt(1_184, 9 * half));
}

/// The level that is the default share of `max`, to the nearest, and never dark.
fn defaultOf(max: u32) u32 {
    const share = board.panel.light.default;
    return @max(1, @as(u32, @intCast((@as(u64, max) * share.level + share.of / 2) / share.of)));
}

test "the default light is the same share of the greatest level, however many levels there are" {
    try std.testing.expectEqual(@as(u32, 89), defaultOf(248));
    try std.testing.expectEqual(@as(u32, 1_184), defaultOf(3_300));
    // too few levels for the share: the least that lights
    try std.testing.expectEqual(@as(u32, 1), defaultOf(1));
    try std.testing.expect(defaultOf(std.math.maxInt(u32)) < std.math.maxInt(u32));
}

/// The level written: false when it was not.
fn set(self: *Backlight, files: anytype, level: u32) bool {
    switch (files.write(board.panel.light.path, level)) {
        .wrote => {
            self.fault_said = false;
            return true;
        },
        .not_opened => self.fault(board.panel.light.path, "cannot be opened"),
        .err => self.fault(board.panel.light.path, "refused the level"),
    }
    return false;
}

fn fault(self: *Backlight, path: []const u8, what: []const u8) void {
    if (!self.fault_said) log.warn("the backlight ({s}) {s}", .{ path, what });
    self.fault_said = true;
}

const testing = std.testing;

/// A test's files: the kernel's light, off until a mode is set.
const Panel = struct {
    level: u32 = 1_184,
    power: u32 = 4,
    max: ?u32 = 3_300,
    level_read: bool = true,
    takes: bool = true,

    fn read(self: *Panel, path: [*:0]const u8) ?u32 {
        if (std.mem.eql(u8, std.mem.span(path), board.panel.light.power_path)) return self.power;
        if (std.mem.eql(u8, std.mem.span(path), board.panel.light.max_path)) return self.max;
        return if (self.level_read) self.level else null;
    }

    fn write(self: *Panel, _: [*:0]const u8, level: u32) os.sys.WriteFile {
        if (!self.takes) return .{ .err = .IO };
        self.level = level;
        return .{ .wrote = 1 };
    }
};

const rise_ns = config.lights.rise_ms * std.time.ns_per_ms;

test "a light found off is at 0 over the mode and raised from there; one found on is left as it is" {
    var panel: Panel = .{};
    var light: Backlight = .{};
    light.begin(&panel);
    try testing.expectEqual(@as(u32, 0), panel.level);
    light.rise(&panel, 1_000);
    try testing.expectEqual(@as(u32, 0), panel.level);
    light.rise(&panel, 1_000 + rise_ns / 2);
    try testing.expectEqual(@as(u32, 592), panel.level);
    light.rise(&panel, 1_000 + 2 * rise_ns);
    try testing.expectEqual(@as(u32, 1_184), panel.level);

    var lit: Panel = .{ .level = 700, .power = 0 };
    var left: Backlight = .{};
    left.begin(&lit);
    for (0..3) |n| left.rise(&lit, n * rise_ns);
    try testing.expectEqual(@as(u32, 700), lit.level);
}

test "no failure leaves the panel dark: with no greatest level the kernel's light is left alone, and a read or a write that fails is tried again" {
    var unknown: Panel = .{ .max = null };
    var alone: Backlight = .{};
    alone.begin(&unknown);
    alone.rise(&unknown, 0);
    try testing.expectEqual(@as(u32, 1_184), unknown.level);

    var panel: Panel = .{};
    var light: Backlight = .{};
    light.begin(&panel);
    // the level, then the greatest, not read once
    panel.level_read = false;
    light.rise(&panel, 0);
    panel.level_read = true;
    panel.max = null;
    light.rise(&panel, 1);
    panel.max = 3_300;
    light.rise(&panel, 2);
    // the last write refused once
    light.rise(&panel, 2 + rise_ns / 2);
    panel.takes = false;
    light.rise(&panel, 2 + rise_ns);
    try testing.expectEqual(@as(u32, 592), panel.level);
    panel.takes = true;
    light.rise(&panel, 3 + rise_ns);
    try testing.expectEqual(@as(u32, 1_184), panel.level);
}
