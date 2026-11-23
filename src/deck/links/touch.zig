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
    /// is no report: it is what the driver gives when it reads the plates already apart, as
    /// a touch ends, and as the only report of a touch too light to be read. A touch with
    /// nothing but those is no touch, and its lift is not told.
    ///
    /// How that is known: it follows from the circuit (with the plates apart the controller
    /// reads no resistance, which the driver reports as its limit), and it is what the
    /// emulator's model of the controller gives through the kernel's own driver
    /// (tests/machine/far/touch_test.zig). It has not been seen on the unit: nobody has
    /// recorded the unit's events around a release.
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

test "the line puts a place pressed on the unit where it was on the screen, within the fit" {
    // The one witness kept of the measurement the line was fitted to (../config.zig,
    // `touch`): the raw X and Y read while the owner pressed the middle of a place on the
    // unit's screen, and that place's pixel. It is the one of the five the line fits worst,
    // by 7.8 pixels across and 3.2 down, so it is also the witness of the tolerance: 8
    // pixels, a fingertip on a place some tens of pixels wide. One of the `points` of
    // `second_pass` in xzii's docs/components/bench/reference/touch-calibration-2026-11-14.json
    // at bfd982e7.
    const raw_x = 449;
    const raw_y = 2375;
    const pressed: Point = .{ .x = 717, .y = 278 };
    const at = calibrate(raw_x, raw_y);
    try testing.expect(@abs(at.x - pressed.x) <= 8 and @abs(at.y - pressed.y) <= 8);
    // and not by luck of the tolerance: the line is off by what the fit says it is
    try testing.expectEqual(Point{ .x = 709, .y = 275 }, at);
}

test "the line's two axes: raw X high at the left and falling to the right, raw Y low at the top and rising down" {
    // the raw values the line puts at the panel's four edges, from the line itself:
    // 799.3 / 0.20062 at the left, 0 just past the right; 12.7 / 0.12107 at the top
    try testing.expectEqual(Point{ .x = 0, .y = 0 }, calibrate(3984, 105));
    try testing.expectEqual(Point{ .x = 799, .y = 0 }, calibrate(1, 105));
    try testing.expectEqual(@as(i32, 479), calibrate(3984, 4061).y);
    // a thousand raw steps are 200.62 pixels across and 121.07 down
    const a = calibrate(3000, 1000);
    const b = calibrate(2000, 2000);
    try testing.expectEqual(@as(i32, 201), b.x - a.x);
    try testing.expectEqual(@as(i32, 121), b.y - a.y);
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
