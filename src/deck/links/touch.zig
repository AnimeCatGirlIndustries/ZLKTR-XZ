//! The touch controller's reports, as the kernel's tsc2007 driver gives them through its
//! input device: one event at a time, a report ending at each SYN_REPORT. The input layer
//! leaves out a value equal to the last one sent for its code, so the last X, Y and pressure
//! are kept here. A report is put on the panel's pixels by the measured line, and the
//! points of a touch are averaged over a few reports, since a finger held still spreads
//! over tens of pixels.
//!
//! Pure: no I/O, no allocation. The numbers are the deck's (../config.zig).
const std = @import("std");
const config = @import("../config.zig");

/// One input event as the kernel writes it on this machine: the time as two native words,
/// then the type, the code and the value (linux/input.h, `struct input_event`).
pub const Event = extern struct {
    sec: usize,
    usec: usize,
    type: u16,
    code: u16,
    value: i32,
};

// linux/input-event-codes.h
const ev_syn: u16 = 0;
const ev_key: u16 = 1;
const ev_abs: u16 = 3;
const syn_report: u16 = 0;
const btn_touch: u16 = 0x14a;
const abs_x: u16 = 0x00;
const abs_y: u16 = 0x01;
const abs_pressure: u16 = 0x18;

/// One report: the finger at raw X and Y with a pressure, or lifted.
pub const Report = union(enum) {
    held: struct { x: u16, y: u16, pressure: u16 },
    lifted,
};

pub const Decoder = struct {
    x: u16 = 0,
    y: u16 = 0,
    pressure: u16 = 0,
    touching: bool = false,
    /// A report was given while touching, so a lift is worth telling.
    told: bool = false,

    /// One event; a report at its SYN_REPORT, or nothing. A report at the greatest pressure
    /// is no report: the driver gives one when it read the plates already apart, as a touch
    /// ends, and as the only report of a touch too light to be read. A touch with nothing
    /// but those is no touch, and its lift is not told.
    pub fn feed(self: *Decoder, e: Event) ?Report {
        switch (e.type) {
            ev_abs => switch (e.code) {
                abs_x => self.x = raw(e.value),
                abs_y => self.y = raw(e.value),
                abs_pressure => self.pressure = raw(e.value),
                else => {},
            },
            ev_key => if (e.code == btn_touch) {
                self.touching = e.value != 0;
            },
            ev_syn => if (e.code == syn_report) {
                if (self.touching) {
                    if (self.pressure >= config.touch.pressure_max) return null;
                    self.told = true;
                    return .{ .held = .{ .x = self.x, .y = self.y, .pressure = self.pressure } };
                }
                if (self.told) {
                    self.told = false;
                    return .lifted;
                }
            },
            else => {},
        }
        return null;
    }

    fn raw(v: i32) u16 {
        return @intCast(std.math.clamp(v, 0, std.math.maxInt(u16)));
    }
};

/// A pixel of the panel, from its top left.
pub const Point = struct { x: i32, y: i32 };

/// Where raw X and Y fall on the panel, by the measured line; held to the panel's edges.
pub fn calibrate(x: u16, y: u16) Point {
    const px = config.touch.x_at_zero + config.touch.x_per_raw * @as(f32, @floatFromInt(x));
    const py = config.touch.y_at_zero + config.touch.y_per_raw * @as(f32, @floatFromInt(y));
    return .{
        .x = @intFromFloat(std.math.clamp(@round(px), 0, @as(f32, config.panel.width - 1))),
        .y = @intFromFloat(std.math.clamp(@round(py), 0, @as(f32, config.panel.height - 1))),
    };
}

/// The mean of a touch's last `config.touch.smoothing` points; starts afresh at each touch.
pub const Smoother = struct {
    points: [config.touch.smoothing]Point = undefined,
    len: usize = 0,
    next: usize = 0,

    pub fn add(self: *Smoother, p: Point) Point {
        self.points[self.next] = p;
        self.next = (self.next + 1) % self.points.len;
        self.len = @min(self.len + 1, self.points.len);
        var sx: i64 = 0;
        var sy: i64 = 0;
        for (self.points[0..self.len]) |q| {
            sx += q.x;
            sy += q.y;
        }
        const n: i64 = @intCast(self.len);
        return .{ .x = @intCast(@divTrunc(sx, n)), .y = @intCast(@divTrunc(sy, n)) };
    }

    pub fn reset(self: *Smoother) void {
        self.len = 0;
        self.next = 0;
    }
};

const testing = std.testing;

fn ev(t: u16, c: u16, v: i32) Event {
    return .{ .sec = 0, .usec = 0, .type = t, .code = c, .value = v };
}

test "a press, reports that carry only what changed, and a lift" {
    var d: Decoder = .{};
    try testing.expect(d.feed(ev(ev_key, btn_touch, 1)) == null);
    _ = d.feed(ev(ev_abs, abs_x, 3855));
    _ = d.feed(ev(ev_abs, abs_y, 327));
    _ = d.feed(ev(ev_abs, abs_pressure, 900));
    try testing.expectEqual(Report{ .held = .{ .x = 3855, .y = 327, .pressure = 900 } }, d.feed(ev(ev_syn, syn_report, 0)).?);
    // the input layer leaves out what did not change: Y and the pressure stand
    _ = d.feed(ev(ev_abs, abs_x, 3860));
    try testing.expectEqual(Report{ .held = .{ .x = 3860, .y = 327, .pressure = 900 } }, d.feed(ev(ev_syn, syn_report, 0)).?);
    _ = d.feed(ev(ev_key, btn_touch, 0));
    _ = d.feed(ev(ev_abs, abs_pressure, 0));
    try testing.expectEqual(Report.lifted, d.feed(ev(ev_syn, syn_report, 0)).?);
    // nothing more to tell until the next press
    try testing.expect(d.feed(ev(ev_syn, syn_report, 0)) == null);
}

test "a report at the greatest pressure is not a point: not at a release, not as a touch's only report" {
    const max: i32 = config.touch.pressure_max;
    var d: Decoder = .{};
    _ = d.feed(ev(ev_key, btn_touch, 1));
    _ = d.feed(ev(ev_abs, abs_x, 2000));
    _ = d.feed(ev(ev_abs, abs_y, 2000));
    _ = d.feed(ev(ev_abs, abs_pressure, 2700));
    try testing.expect(d.feed(ev(ev_syn, syn_report, 0)) != null);
    // the plates parting: one report at the greatest, then the lift
    _ = d.feed(ev(ev_abs, abs_pressure, max));
    try testing.expect(d.feed(ev(ev_syn, syn_report, 0)) == null);
    _ = d.feed(ev(ev_key, btn_touch, 0));
    _ = d.feed(ev(ev_abs, abs_pressure, 0));
    try testing.expectEqual(Report.lifted, d.feed(ev(ev_syn, syn_report, 0)).?);
    // a touch too light to read, seen only as it ends: nothing at all
    _ = d.feed(ev(ev_key, btn_touch, 1));
    _ = d.feed(ev(ev_abs, abs_pressure, max));
    try testing.expect(d.feed(ev(ev_syn, syn_report, 0)) == null);
    _ = d.feed(ev(ev_key, btn_touch, 0));
    _ = d.feed(ev(ev_abs, abs_pressure, 0));
    try testing.expect(d.feed(ev(ev_syn, syn_report, 0)) == null);
}

test "the line puts the five pressed places where they were on the screen, within the fit" {
    // The measurement the line was fitted to (../config.zig, `touch`): the raw X and Y read
    // while the owner pressed the middle of each place, and that place's pixel. The `points`
    // of `second_pass` in xzii's docs/components/bench/reference/touch-calibration-2026-11-14.json
    // at bfd982e7.
    const places = [_]struct { u16, u16, i32, i32 }{
        .{ 3730, 423, 55, 38 },
        .{ 247, 375, 745, 32 },
        .{ 449, 2375, 717, 278 },
        .{ 3489, 3398, 96, 395 },
        .{ 1494, 3355, 496, 395 },
    };
    for (places) |p| {
        const at = calibrate(p[0], p[1]);
        try testing.expect(@abs(at.x - p[2]) <= 8 and @abs(at.y - p[3]) <= 8);
    }
}

test "a reading past the panel's edge is held to the edge" {
    try testing.expectEqual(Point{ .x = 799, .y = 0 }, calibrate(0, 0));
    try testing.expectEqual(Point{ .x = 0, .y = 479 }, calibrate(4095, 4095));
}

test "the smoother averages a touch's last points and starts afresh" {
    var s: Smoother = .{};
    try testing.expectEqual(Point{ .x = 100, .y = 200 }, s.add(.{ .x = 100, .y = 200 }));
    try testing.expectEqual(Point{ .x = 110, .y = 210 }, s.add(.{ .x = 120, .y = 220 }));
    for (0..config.touch.smoothing) |_| _ = s.add(.{ .x = 400, .y = 300 });
    try testing.expectEqual(Point{ .x = 400, .y = 300 }, s.add(.{ .x = 400, .y = 300 }));
    s.reset();
    try testing.expectEqual(Point{ .x = 10, .y = 20 }, s.add(.{ .x = 10, .y = 20 }));
}

test "an input event is the kernel's size on the host and on the deck" {
    try testing.expectEqual(2 * @sizeOf(usize) + 8, @sizeOf(Event));
}
