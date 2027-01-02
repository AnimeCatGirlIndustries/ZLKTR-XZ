//! The touch controller's reports, as the kernel's tsc2007 driver gives them through its
//! input device: one event at a time, a report ending at each SYN_REPORT. The input layer
//! leaves out a value equal to the last one sent for its code, so the last X, Y and pressure
//! are kept here. A report is put on the panel's pixels by the measured line.
//!
//! Pure: no I/O, no allocation. The events' layout and codes are the kernel's (`os.input`);
//! the numbers are the deck's (../config.zig) and the panel's (`board.panel`).
const std = @import("std");
const os = @import("os");
const board = @import("board");
const config = @import("config");

const input = os.input;

/// One report: the finger at raw X and Y, or lifted.
pub const Report = union(enum) {
    held: struct { x: u16, y: u16 },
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
    pub fn feed(self: *Decoder, e: input.Event) ?Report {
        switch (e.type) {
            input.EV_ABS => switch (e.code) {
                input.ABS_X => self.x = raw(e.value),
                input.ABS_Y => self.y = raw(e.value),
                input.ABS_PRESSURE => self.pressure = raw(e.value),
                else => {},
            },
            input.EV_KEY => if (e.code == input.BTN_TOUCH) {
                self.touching = e.value != 0;
            },
            input.EV_SYN => if (e.code == input.SYN_REPORT) {
                if (self.touching) {
                    if (self.pressure >= config.touch.pressure_max) return null;
                    self.told = true;
                    return .{ .held = .{ .x = self.x, .y = self.y } };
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
        .x = @intFromFloat(std.math.clamp(@round(px), 0, @as(f32, board.panel.width - 1))),
        .y = @intFromFloat(std.math.clamp(@round(py), 0, @as(f32, board.panel.height - 1))),
    };
}

const testing = std.testing;

fn ev(t: u16, c: u16, v: i32) input.Event {
    return .{ .sec = 0, .usec = 0, .type = t, .code = c, .value = v };
}

test "a press, reports that carry only what changed, and a lift" {
    var d: Decoder = .{};
    try testing.expect(d.feed(ev(input.EV_KEY, input.BTN_TOUCH, 1)) == null);
    _ = d.feed(ev(input.EV_ABS, input.ABS_X, 3855));
    _ = d.feed(ev(input.EV_ABS, input.ABS_Y, 327));
    _ = d.feed(ev(input.EV_ABS, input.ABS_PRESSURE, 900));
    try testing.expectEqual(Report{ .held = .{ .x = 3855, .y = 327 } }, d.feed(ev(input.EV_SYN, input.SYN_REPORT, 0)).?);
    // the input layer leaves out what did not change: Y and the pressure stand
    _ = d.feed(ev(input.EV_ABS, input.ABS_X, 3860));
    try testing.expectEqual(Report{ .held = .{ .x = 3860, .y = 327 } }, d.feed(ev(input.EV_SYN, input.SYN_REPORT, 0)).?);
    _ = d.feed(ev(input.EV_KEY, input.BTN_TOUCH, 0));
    _ = d.feed(ev(input.EV_ABS, input.ABS_PRESSURE, 0));
    try testing.expectEqual(Report.lifted, d.feed(ev(input.EV_SYN, input.SYN_REPORT, 0)).?);
    // nothing more to tell until the next press
    try testing.expect(d.feed(ev(input.EV_SYN, input.SYN_REPORT, 0)) == null);
}

test "a report at the greatest pressure is not a point: not at a release, not as a touch's only report" {
    const max: i32 = config.touch.pressure_max;
    var d: Decoder = .{};
    _ = d.feed(ev(input.EV_KEY, input.BTN_TOUCH, 1));
    _ = d.feed(ev(input.EV_ABS, input.ABS_X, 2000));
    _ = d.feed(ev(input.EV_ABS, input.ABS_Y, 2000));
    _ = d.feed(ev(input.EV_ABS, input.ABS_PRESSURE, 2700));
    try testing.expect(d.feed(ev(input.EV_SYN, input.SYN_REPORT, 0)) != null);
    // the plates parting: one report at the greatest, then the lift
    _ = d.feed(ev(input.EV_ABS, input.ABS_PRESSURE, max));
    try testing.expect(d.feed(ev(input.EV_SYN, input.SYN_REPORT, 0)) == null);
    // the pressure stands while the input layer leaves it out: a move then is no point either
    _ = d.feed(ev(input.EV_ABS, input.ABS_X, 2010));
    try testing.expect(d.feed(ev(input.EV_SYN, input.SYN_REPORT, 0)) == null);
    _ = d.feed(ev(input.EV_KEY, input.BTN_TOUCH, 0));
    _ = d.feed(ev(input.EV_ABS, input.ABS_PRESSURE, 0));
    try testing.expectEqual(Report.lifted, d.feed(ev(input.EV_SYN, input.SYN_REPORT, 0)).?);
    // a touch too light to read, seen only as it ends: nothing at all
    _ = d.feed(ev(input.EV_KEY, input.BTN_TOUCH, 1));
    _ = d.feed(ev(input.EV_ABS, input.ABS_PRESSURE, max));
    try testing.expect(d.feed(ev(input.EV_SYN, input.SYN_REPORT, 0)) == null);
    _ = d.feed(ev(input.EV_KEY, input.BTN_TOUCH, 0));
    _ = d.feed(ev(input.EV_ABS, input.ABS_PRESSURE, 0));
    try testing.expect(d.feed(ev(input.EV_SYN, input.SYN_REPORT, 0)) == null);
}

test "the line puts a place pressed on the unit where it was on the screen, within the fit" {
    // The one witness kept of the measurement the line was fitted to (../config.zig,
    // `touch`): the raw X and Y read while a finger pressed the middle of a place on the
    // unit's screen, and that place's pixel. It is the one of the five the line fits worst,
    // by 7.8 pixels across and 3.2 down, so it is also the witness of the tolerance: 8
    // pixels, a fingertip on a place some tens of pixels wide.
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
