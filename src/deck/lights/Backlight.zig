//! The panel's backlight, through the kernel's backlight class. The panel's driver in the
//! kernel puts it on with the display's mode, at the level its file has, and leaves it on with the
//! picture when a program ends; at level 0 the kernel's driver stops the PWM and lowers the enable
//! line, which is dark. So a start that finds it off sets the level to 0 before the mode (`begin`).
//! One that finds it below its default, dark or left on its way up by a program that was killed,
//! raises it from where it stands when it may come up (`rise`), and any other leaves it. The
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
/// Where the light is in coming up: nothing known of it yet; on its way since `began_ns`, at `at`
/// by the last write that worked; there, or left as it was found.
state: union(enum) { found, rising: struct { way: Way, at: u32, began_ns: u64 }, up } = .found,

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

/// The light on its way up at `now_ns`, called each frame from when it may: from the level it is
/// found at to the default share of the greatest, over `config.lights.rise_ms`; one found there or
/// above is left as it is. One write a frame at the most, and none once it is up. What cannot be read or written is
/// said, and tried again at the next frame.
pub fn rise(self: *Backlight, files: anytype, now_ns: u64) void {
    switch (self.state) {
        .found => {
            const level = files.read(board.panel.light.path) orelse return self.fault(board.panel.light.path, "cannot be read");
            const max = files.read(board.panel.light.max_path) orelse return self.fault(board.panel.light.max_path, "cannot be read");
            const way: Way = .{ .from = level, .to = defaultOf(max) };
            self.state = if (way.from >= way.to) .up else .{ .rising = .{ .way = way, .at = level, .began_ns = now_ns } };
        },
        .rising => |*rising| {
            const level = rising.way.at(now_ns -| rising.began_ns);
            if (level == rising.at or !self.set(files, level)) return;
            rising.at = level;
            if (level == rising.way.to) self.state = .up;
        },
        .up => {},
    }
}

/// A rise: the level it begins at, and the one above it where it ends.
const Way = struct {
    from: u32,
    to: u32,

    /// The level `ns` into it.
    fn at(way: Way, ns: u64) u32 {
        const whole = config.lights.rise_ms * std.time.ns_per_ms;
        return way.from + @as(u32, @intCast(@as(u64, way.to - way.from) * @min(ns, whole) / whole));
    }
};

test "the light rises evenly from where it was found to its level over the rise's time, and stays there" {
    const half = config.lights.rise_ms * std.time.ns_per_ms / 2;
    for ([_]struct { u32, u32 }{ .{ 0, 592 }, .{ 300, 742 } }) |case| {
        const way: Way = .{ .from = case[0], .to = 1_184 };
        try std.testing.expectEqual(case[0], way.at(0));
        try std.testing.expectEqual(case[1], way.at(half));
        try std.testing.expectEqual(@as(u32, 1_184), way.at(2 * half));
        try std.testing.expectEqual(@as(u32, 1_184), way.at(9 * half));
    }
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

/// A test's files: the kernel's light, off until a mode is set but where a case says otherwise.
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

test "a light found off is at 0 over the mode and raised from there; one found on below its default is raised from where it stands, and one at it or above is left" {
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

    // left on its way up, and put out by what found the program given up
    for ([_]struct { u32, u32 }{ .{ 300, 742 }, .{ 0, 592 } }) |case| {
        var below: Panel = .{ .level = case[0], .power = 0 };
        var raised: Backlight = .{};
        raised.begin(&below);
        raised.rise(&below, 1_000);
        try testing.expectEqual(case[0], below.level);
        raised.rise(&below, 1_000 + rise_ns / 2);
        try testing.expectEqual(case[1], below.level);
        raised.rise(&below, 1_000 + rise_ns);
        try testing.expectEqual(@as(u32, 1_184), below.level);
    }

    for ([_]u32{ 1_184, 2_000 }) |level| {
        var lit: Panel = .{ .level = level, .power = 0, .takes = false };
        var left: Backlight = .{};
        left.begin(&lit);
        for (0..3) |n| left.rise(&lit, n * rise_ns);
        try testing.expectEqual(level, lit.level);
        // nothing was written: a write is refused here, and would have been said
        try testing.expect(!left.fault_said);
    }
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
