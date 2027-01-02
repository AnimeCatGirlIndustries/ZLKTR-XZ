//! The touch controller's reports, as the kernel's tsc2007 driver gives them through its
//! input device: one event at a time, a report ending at each SYN_REPORT. The input layer
//! leaves out a value equal to the last one sent for its code, so the last X, Y and pressure
//! are kept here. A report is put on the panel's pixels by the measured line.
//! `event_node.Device` reads them from the node.
//!
//! Pure: no I/O, no allocation. The events' layout and codes are the kernel's (`os.input`);
//! the numbers are the deck's (src/deck/config.zig) and the panel's (`board.panel`).
const std = @import("std");
const os = @import("os");
const board = @import("board");
const config = @import("config");

const input = os.input;

/// One report: when, in nanoseconds of the node's clock, and the finger at raw X and Y, or
/// lifted.
pub const Report = struct {
    at_ns: u64,
    finger: Finger,

    pub const Finger = union(enum) {
        held: Place,
        lifted,
    };
};

/// A place on the panel, as the controller reads it.
const Place = struct { x: u16, y: u16 };

pub const Decoder = struct {
    /// How the screen stands (`event_node.Device`): touched or not, and where and how hard.
    pub const Levels = struct { touching: bool, x: u16, y: u16, pressure: u16 };
    pub const axes = [_]u16{ input.ABS_X, input.ABS_Y, input.ABS_PRESSURE };
    pub const levels_most = 1;

    pub fn levelsOf(keys: *const input.Keys, at: *const [axes.len]i32) Levels {
        return .{ .touching = keys.isSet(input.BTN_TOUCH), .x = raw(at[0]), .y = raw(at[1]), .pressure = raw(at[2]) };
    }

    x: u16 = 0,
    y: u16 = 0,
    pressure: u16 = 0,
    touching: bool = false,
    /// Where the finger was last told to be, null while it was told nowhere: then its lift is
    /// not worth telling.
    told: ?Place = null,
    /// The finger was on the screen by the levels read at the open, and has not been lifted
    /// since: it is no touch.
    found: bool = false,
    /// Events were lost and the levels have not been read since: nothing is told till then.
    /// The place would be of one axis as it is and the other as it was before the loss.
    lost: bool = false,

    /// A decoder for a node just opened, the screen standing so: where the last touch was,
    /// which the input layer leaves out of the next one that is there too. A finger found on
    /// the screen is no touch until it has been lifted and is down again.
    pub fn start(levels_at_open: Levels) Decoder {
        return .{ .x = levels_at_open.x, .y = levels_at_open.y, .pressure = levels_at_open.pressure, .found = levels_at_open.touching };
    }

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
    ///
    /// The kernel lifts a finger by itself as it takes the device away, and ends that report
    /// with a SYN_REPORT of 1 (`pointer.Decoder.feed`): it was lifted by no hand, and is not
    /// told. The read that finds the device gone says what became of it.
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
                if (!self.touching) self.found = false;
            },
            input.EV_SYN => if (e.code == input.SYN_REPORT) {
                if (!self.touching and e.value != 0) return null;
                return self.stands(e.ns());
            },
            else => {},
        }
        return null;
    }

    /// Events were lost: each of them said how one thing stood, which the levels say again.
    pub fn dropped(self: *Decoder) void {
        self.lost = true;
    }

    /// How the screen stands at `at_ns`, as read from the node after a loss: nothing when that
    /// is how it was last told.
    pub fn levels(self: *Decoder, read: Levels, at_ns: u64) ?Report {
        self.* = .{ .x = read.x, .y = read.y, .pressure = read.pressure, .touching = read.touching, .told = self.told, .found = self.found and read.touching };
        if (self.touching) if (self.told) |told| if (told.x == self.x and told.y == self.y) return null;
        return self.stands(at_ns);
    }

    /// A finger where it is, or its lift once, or nothing to tell.
    fn stands(self: *Decoder, at_ns: u64) ?Report {
        if (self.lost or self.found) return null;
        if (self.touching) {
            if (self.pressure >= config.touch.pressure_max) return null;
            const place: Place = .{ .x = self.x, .y = self.y };
            self.told = place;
            return .{ .at_ns = at_ns, .finger = .{ .held = place } };
        }
        if (self.told == null) return null;
        self.told = null;
        return .{ .at_ns = at_ns, .finger = .lifted };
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

/// Where a touch presses: the median, axis by axis, of its first
/// `config.control.touch_settle` held reports, given once at the last of them. A resistive
/// panel's first reports are its least sure: the driver reads the two axes one after the
/// other, so a report can hold one axis of the new place and the other of the old, and a
/// finger spreads over tens of pixels while it settles, where a row is 40. A finger held still
/// may give one report only (the input layer leaves out unchanged values), so a press not made
/// by its reports is made `config.control.touch_settle_ms` after its first, at its last
/// report; and a touch lifted before then presses at its last report.
pub const Press = struct {
    xs: [config.control.touch_settle]i32 = undefined,
    ys: [config.control.touch_settle]i32 = undefined,
    /// Reports kept of this touch; the press is made when they are all kept.
    kept: u8 = 0,
    made: bool = false,
    /// When its first report came.
    first_ns: u64 = 0,

    /// The next report, `at` a place or null for a lift, the finger having been down before
    /// it or not; the press's place when it is made by this report.
    pub fn next(self: *Press, at: ?Point, was_down: bool, now_ns: u64) ?Point {
        const p = at orelse {
            defer self.* = .{};
            if (!was_down or self.made or self.kept == 0) return null;
            return .{ .x = self.xs[self.kept - 1], .y = self.ys[self.kept - 1] };
        };
        if (!was_down) self.* = .{};
        if (self.made) return null;
        if (self.kept == 0) self.first_ns = now_ns;
        self.xs[self.kept] = p.x;
        self.ys[self.kept] = p.y;
        self.kept += 1;
        if (self.kept < self.xs.len) return null;
        self.made = true;
        return .{ .x = median(self.xs), .y = median(self.ys) };
    }

    /// The press's place when it is made by the time alone: a finger down, its press not
    /// made, `touch_settle_ms` since its first report. At its last report.
    pub fn due(self: *Press, now_ns: u64) ?Point {
        if (now_ns < self.dueAt() orelse return null) return null;
        self.made = true;
        return .{ .x = self.xs[self.kept - 1], .y = self.ys[self.kept - 1] };
    }

    /// When `due` makes the press, if no report does before; null with none to be made.
    pub fn dueAt(self: *const Press) ?u64 {
        if (self.made or self.kept == 0) return null;
        return self.first_ns + config.control.touch_settle_ms * std.time.ns_per_ms;
    }

    fn median(of: [config.control.touch_settle]i32) i32 {
        var sorted = of;
        std.mem.sort(i32, &sorted, {}, std.sort.asc(i32));
        return sorted[sorted.len / 2];
    }
};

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
    try testing.expectEqual(Report{ .at_ns = 0, .finger = .{ .held = .{ .x = 3855, .y = 327 } } }, d.feed(ev(input.EV_SYN, input.SYN_REPORT, 0)).?);
    // the input layer leaves out what did not change: Y and the pressure stand
    _ = d.feed(ev(input.EV_ABS, input.ABS_X, 3860));
    try testing.expectEqual(Report{ .at_ns = 0, .finger = .{ .held = .{ .x = 3860, .y = 327 } } }, d.feed(ev(input.EV_SYN, input.SYN_REPORT, 0)).?);
    _ = d.feed(ev(input.EV_KEY, input.BTN_TOUCH, 0));
    _ = d.feed(ev(input.EV_ABS, input.ABS_PRESSURE, 0));
    try testing.expectEqual(Report{ .at_ns = 0, .finger = .lifted }, d.feed(ev(input.EV_SYN, input.SYN_REPORT, 0)).?);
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
    try testing.expectEqual(Report{ .at_ns = 0, .finger = .lifted }, d.feed(ev(input.EV_SYN, input.SYN_REPORT, 0)).?);
    // a touch too light to read, seen only as it ends: nothing at all
    _ = d.feed(ev(input.EV_KEY, input.BTN_TOUCH, 1));
    _ = d.feed(ev(input.EV_ABS, input.ABS_PRESSURE, max));
    try testing.expect(d.feed(ev(input.EV_SYN, input.SYN_REPORT, 0)) == null);
    _ = d.feed(ev(input.EV_KEY, input.BTN_TOUCH, 0));
    _ = d.feed(ev(input.EV_ABS, input.ABS_PRESSURE, 0));
    try testing.expect(d.feed(ev(input.EV_SYN, input.SYN_REPORT, 0)) == null);
}

test "a report's time is the kernel's stamp of its end" {
    var d: Decoder = .{};
    _ = d.feed(ev(input.EV_KEY, input.BTN_TOUCH, 1));
    const end: input.Event = .{ .sec = 3, .usec = 25, .type = input.EV_SYN, .code = input.SYN_REPORT, .value = 0 };
    try testing.expectEqual(@as(u64, 3_000_025_000), d.feed(end).?.at_ns);
}

test "a finger lost in a loss is where the levels say: lifted once, or held at a place no event gave" {
    var d: Decoder = .{};
    _ = d.feed(ev(input.EV_KEY, input.BTN_TOUCH, 1));
    _ = d.feed(ev(input.EV_ABS, input.ABS_X, 2000));
    try testing.expect(d.feed(ev(input.EV_SYN, input.SYN_REPORT, 0)) != null);
    d.dropped();
    // an axis that moved after the loss's end is no place without the other
    _ = d.feed(ev(input.EV_ABS, input.ABS_X, 2500));
    try testing.expect(d.feed(ev(input.EV_SYN, input.SYN_REPORT, 0)) == null);
    const up: Decoder.Levels = .{ .touching = false, .x = 2000, .y = 0, .pressure = 0 };
    try testing.expectEqual(Report{ .at_ns = 7, .finger = .lifted }, d.levels(up, 7).?);
    try testing.expectEqual(@as(?Report, null), d.levels(up, 8));
    // down again in the loss, elsewhere, and its next event gives only what then changes
    try testing.expectEqual(Report{ .at_ns = 9, .finger = .{ .held = .{ .x = 900, .y = 800 } } }, d.levels(.{ .touching = true, .x = 900, .y = 800, .pressure = 700 }, 9).?);
    _ = d.feed(ev(input.EV_ABS, input.ABS_Y, 810));
    try testing.expectEqual(Report{ .at_ns = 0, .finger = .{ .held = .{ .x = 900, .y = 810 } } }, d.feed(ev(input.EV_SYN, input.SYN_REPORT, 0)).?);
    // levels that stand where the finger was last told are nothing more
    try testing.expectEqual(@as(?Report, null), d.levels(.{ .touching = true, .x = 900, .y = 810, .pressure = 650 }, 9));
    // and levels read as the plates part are no place
    try testing.expectEqual(@as(?Report, null), d.levels(.{ .touching = true, .x = 5, .y = 5, .pressure = config.touch.pressure_max }, 10));
}

test "a finger on the screen as the node is opened is no touch until it is down again; the place of the last touch stands for what the input layer leaves out" {
    var d: Decoder = .start(.{ .touching = true, .x = 1500, .y = 600, .pressure = 900 });
    _ = d.feed(ev(input.EV_ABS, input.ABS_X, 1510));
    try testing.expect(d.feed(ev(input.EV_SYN, input.SYN_REPORT, 0)) == null);
    _ = d.feed(ev(input.EV_KEY, input.BTN_TOUCH, 0));
    try testing.expect(d.feed(ev(input.EV_SYN, input.SYN_REPORT, 0)) == null);
    _ = d.feed(ev(input.EV_KEY, input.BTN_TOUCH, 1));
    try testing.expectEqual(Report{ .at_ns = 0, .finger = .{ .held = .{ .x = 1510, .y = 600 } } }, d.feed(ev(input.EV_SYN, input.SYN_REPORT, 0)).?);
}

test "a finger on the screen as the node is opened and by the levels after a loss is still no touch, until it is down again" {
    const on: Decoder.Levels = .{ .touching = true, .x = 1500, .y = 600, .pressure = 900 };
    var d: Decoder = .start(on);
    d.dropped();
    try testing.expectEqual(@as(?Report, null), d.levels(on, 1));
    _ = d.feed(ev(input.EV_KEY, input.BTN_TOUCH, 0));
    try testing.expect(d.feed(ev(input.EV_SYN, input.SYN_REPORT, 0)) == null);
    _ = d.feed(ev(input.EV_KEY, input.BTN_TOUCH, 1));
    try testing.expectEqual(Report{ .at_ns = 0, .finger = .{ .held = .{ .x = 1500, .y = 600 } } }, d.feed(ev(input.EV_SYN, input.SYN_REPORT, 0)).?);
}

test "a finger the kernel lifts as it takes the device away is not told" {
    var d: Decoder = .{};
    _ = d.feed(ev(input.EV_KEY, input.BTN_TOUCH, 1));
    try testing.expect(d.feed(ev(input.EV_SYN, input.SYN_REPORT, 0)) != null);
    _ = d.feed(ev(input.EV_KEY, input.BTN_TOUCH, 0));
    try testing.expect(d.feed(ev(input.EV_SYN, input.SYN_REPORT, 1)) == null);
}

test "the screen's levels are read from its key and its axes by their codes" {
    var keys: input.Keys = .empty;
    keys.set(input.BTN_LEFT);
    try testing.expectEqual(Decoder.Levels{ .touching = false, .x = 7, .y = 8, .pressure = 9 }, Decoder.levelsOf(&keys, &.{ 7, 8, 9 }));
    keys.set(input.BTN_TOUCH);
    try testing.expect(Decoder.levelsOf(&keys, &.{ 0, 0, 0 }).touching);
}

test "the line puts a place pressed on the unit where it was on the screen, within the fit" {
    // The one witness kept of the measurement the line was fitted to (src/deck/config.zig,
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

test "a touch presses at the median of its first reports, once: a half-read first report is outvoted, a held finger's wandering after it presses nothing" {
    var p: Press = .{};
    // the first report has the new X and the old Y; the next two agree
    try testing.expectEqual(@as(?Point, null), p.next(.{ .x = 300, .y = 40 }, false, 0));
    try testing.expectEqual(@as(?Point, null), p.next(.{ .x = 302, .y = 220 }, true, 0));
    try testing.expectEqual(@as(?Point, .{ .x = 302, .y = 220 }), p.next(.{ .x = 305, .y = 221 }, true, 0));
    // held on and moved: no second press, nor at the lift
    try testing.expectEqual(@as(?Point, null), p.next(.{ .x = 330, .y = 260 }, true, 0));
    try testing.expectEqual(@as(?Point, null), p.next(null, true, 0));
    // the next touch starts afresh
    try testing.expectEqual(@as(?Point, null), p.next(.{ .x = 10, .y = 10 }, false, 0));
}

test "a touch lifted before its press is settled presses at its last report; a lift with no touch presses nothing" {
    var p: Press = .{};
    try testing.expectEqual(@as(?Point, null), p.next(null, false, 0));
    _ = p.next(.{ .x = 100, .y = 100 }, false, 0);
    _ = p.next(.{ .x = 104, .y = 120 }, true, 0);
    try testing.expectEqual(@as(?Point, .{ .x = 104, .y = 120 }), p.next(null, true, 0));
    try testing.expectEqual(@as(?Point, null), p.next(null, false, 0));
}
