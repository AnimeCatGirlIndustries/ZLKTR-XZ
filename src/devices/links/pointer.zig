//! A pointing device's events, as the kernel's event node gives them: one event at a time, a
//! report of the kernel's ending at each SYN_REPORT and made into one `Report` of what it
//! held (`event_node.Device` reads them from a node). And `Summed`, the motion a caller sums
//! between the motions it sends on.
//!
//! Pure: no I/O, no allocation, no clock read. The events' layout and codes are the kernel's
//! (`os.input`).
const std = @import("std");
const os = @import("os");

const input = os.input;

/// A pointing device's three buttons, each a bit: a set of them, or each one's level.
pub const Buttons = packed struct(u3) {
    /// The kernel's `BTN_LEFT`.
    primary: bool = false,
    /// The kernel's `BTN_RIGHT`.
    secondary: bool = false,
    /// The kernel's `BTN_MIDDLE`.
    middle: bool = false,
};

/// The kernel's code of each button, in the order of `Buttons`' bits.
const button_codes = [3]u16{ input.BTN_LEFT, input.BTN_RIGHT, input.BTN_MIDDLE };

/// What one report of the kernel's held, all of it: a motion, the buttons that changed and
/// the wheel's notches, any of them and at least one. Its reader takes them in that order:
/// the motion, each button that changed, the wheel.
pub const Report = struct {
    /// When, in nanoseconds of the node's clock: the kernel's stamp of the report's end; for
    /// a report made of levels read and not of events, the time given with them.
    at_ns: u64,
    /// The motion across and up and down, in the device's counts as the kernel gives them,
    /// each summed over the report and held at an `i32`'s ends.
    dx: i32 = 0,
    dy: i32 = 0,
    /// The buttons whose level changed.
    changed: Buttons = .{},
    /// Every button's level after the report: a button that changed went down if it is held
    /// here and up if it is not.
    held: Buttons = .{},
    /// The wheel's notches, positive towards a list's end: the kernel's `REL_WHEEL` summed
    /// over the report with its sign turned, held at an `i32`'s ends.
    wheel: i32 = 0,
};

pub const Decoder = struct {
    /// How a pointing device stands (`event_node.Device`): its buttons' levels, and no axis.
    pub const Levels = Buttons;
    pub const axes = [0]u16{};
    pub const levels_most = 1;

    /// The three buttons' levels among a node's keys' levels.
    pub fn levelsOf(keys: *const input.Keys, _: *const [axes.len]i32) Levels {
        var bits: u3 = 0;
        for (button_codes, 0..) |code, i| {
            if (keys.isSet(code)) bits |= @as(u3, 1) << @intCast(i);
        }
        return @bitCast(bits);
    }

    /// The motion of the report being read, so far.
    dx: i32 = 0,
    dy: i32 = 0,
    /// The wheel's notches of the report being read, so far, in the kernel's sign.
    notches: i32 = 0,
    /// The buttons' levels as the events read leave them.
    now: Buttons = .{},
    /// The buttons' levels as the last report told them.
    told: Buttons = .{},

    /// One event; at a SYN_REPORT a report of what the kernel's report held, or nothing.
    ///
    /// A report that held none of a motion, a button's change or a notch is no report. A
    /// button's change is its level at the report's end against the level last told, so a
    /// button is told at most once a report. The wheel's notch comes twice in one report,
    /// as `REL_WHEEL` and in 120ths as `REL_WHEEL_HI_RES`: the notches are taken and the
    /// 120ths passed over. `REL_WHEEL` is positive for the wheel turned away from the hand,
    /// which moves a list towards its start, so its sign is turned: the kernel's HID driver
    /// passes on the count of the device's wheel usage as it is
    /// (drivers/hid/hid-input.c, `hidinput_handle_scroll`), and that usage counts up for a
    /// turn away from the hand (the USB HID usage tables' Wheel). The sign has been read from
    /// no device through this decoder.
    ///
    /// The kernel lets a device's keys go by itself as the device is taken away, before its
    /// node is, and ends that report with a SYN_REPORT of 1 where a device's own ends with 0
    /// (drivers/input/input.c, `input_disconnect_device` and `input_sync`). A button up in
    /// such a report was let go by no hand, and is not told: the read that finds the device
    /// gone says what became of it. A key's repeat ends with 1 as well and lets nothing go.
    pub fn feed(self: *Decoder, e: input.Event) ?Report {
        if (e.type == input.EV_SYN and e.code == input.SYN_REPORT) {
            if (e.value != 0) self.told = @bitCast(@as(u3, @bitCast(self.told)) & @as(u3, @bitCast(self.now)));
            const changed = self.tell();
            const report: Report = .{
                .at_ns = e.ns(),
                .dx = self.dx,
                .dy = self.dy,
                .changed = changed,
                .held = self.now,
                .wheel = 0 -| self.notches,
            };
            self.dx = 0;
            self.dy = 0;
            self.notches = 0;
            if (report.dx != 0 or report.dy != 0 or report.changed != Buttons{} or report.wheel != 0) return report;
        } else switch (e.type) {
            input.EV_REL => switch (e.code) {
                input.REL_X => self.dx +|= e.value,
                input.REL_Y => self.dy +|= e.value,
                input.REL_WHEEL => self.notches +|= e.value,
                // the notches again, in 120ths
                input.REL_WHEEL_HI_RES => {},
                else => {},
            },
            input.EV_KEY => for (button_codes, 0..) |code, i| {
                if (e.code != code) continue;
                const bit = @as(u3, 1) << @intCast(i);
                const levels_now: u3 = @bitCast(self.now);
                self.now = @bitCast(if (e.value != 0) levels_now | bit else levels_now & ~bit);
            },
            else => {},
        }
        return null;
    }

    /// Events were lost: what the report being read held so far is let go. The motion is gone
    /// and is not made up; the buttons stand as last told until `levels`.
    pub fn dropped(self: *Decoder) void {
        self.* = .{ .now = self.told, .told = self.told };
    }

    /// The levels as the events read leave them are told: the buttons that differ from what
    /// was told before.
    fn tell(self: *Decoder) Buttons {
        const changed = @as(u3, @bitCast(self.now)) ^ @as(u3, @bitCast(self.told));
        self.told = self.now;
        return @bitCast(changed);
    }

    /// A decoder for a node just opened, its buttons' levels as read then: taken as they
    /// stand, with nothing told. A button found held is not a press. A press acts
    /// on the selection, and a device that comes with a button held has moved it nowhere:
    /// its press would be of whatever another device left selected. The button's
    /// release is a change, and is told.
    pub fn start(held_at_open: Buttons) Decoder {
        return .{ .now = held_at_open, .told = held_at_open };
    }

    /// The buttons' levels as read from the node at `at_ns`, after a loss: a report of the
    /// buttons that differ from what was last told, with no motion and no notch, or nothing
    /// when none differs.
    pub fn levels(self: *Decoder, read: Buttons, at_ns: u64) ?Report {
        self.now = read;
        const changed = self.tell();
        return if (changed == Buttons{}) null else .{ .at_ns = at_ns, .changed = changed, .held = read };
    }
};

/// The motion a caller sums between the motions it sends on, by the rule: motion is summed
/// and sent as one motion no more often than once in an interval; a button or the wheel is
/// sent at once, after the motion summed before it. The caller adds each report's motion,
/// takes the sum when it is due or when what acts on the selection is to go, and arms its timer to
/// `dueAt` while something is summed. Times are the caller's monotonic nanoseconds, given.
pub const Summed = struct {
    /// The motion summed and not yet taken, each held at an `i32`'s ends.
    dx: i32 = 0,
    dy: i32 = 0,
    /// When a motion was last taken; null when none has been.
    taken_ns: ?u64 = null,

    const Motion = struct { dx: i32, dy: i32 };

    /// A report's motion, added to the sum.
    pub fn add(self: *Summed, dx: i32, dy: i32) void {
        self.dx +|= dx;
        self.dy +|= dy;
    }

    /// From when the motion summed is due: `interval_ns` after the last was taken, and at
    /// once (time 0) when none has been. Null when nothing is summed, so no timer is armed.
    pub fn dueAt(self: *const Summed, interval_ns: u64) ?u64 {
        if (self.dx == 0 and self.dy == 0) return null;
        return if (self.taken_ns) |taken| taken +| interval_ns else 0;
    }

    /// Whether a motion is due at `now_ns`: something is summed and the last was taken at
    /// least `interval_ns` before.
    pub fn due(self: *const Summed, now_ns: u64, interval_ns: u64) bool {
        return if (self.dueAt(interval_ns)) |from| now_ns >= from else false;
    }

    /// The motion summed, taken at `now_ns` to be sent, and the sum cleared; null when
    /// nothing is summed, which is no motion to send and leaves the last one's time.
    pub fn take(self: *Summed, now_ns: u64) ?Motion {
        if (self.dx == 0 and self.dy == 0) return null;
        const motion: Motion = .{ .dx = self.dx, .dy = self.dy };
        self.* = .{ .taken_ns = now_ns };
        return motion;
    }
};

const testing = std.testing;

/// An event at `us` microseconds of the node's clock.
fn at(us: usize, t: u16, c: u16, v: i32) input.Event {
    return .{ .sec = us / std.time.us_per_s, .usec = us % std.time.us_per_s, .type = t, .code = c, .value = v };
}

fn ev(t: u16, c: u16, v: i32) input.Event {
    return at(0, t, c, v);
}

const syn = ev(input.EV_SYN, input.SYN_REPORT, 0);

/// The events fed in order: each is to give nothing but the last, whose word is returned.
fn fedBy(d: *Decoder, events: []const input.Event) !?Report {
    for (events[0 .. events.len - 1]) |e| try testing.expectEqual(@as(?Report, null), d.feed(e));
    return d.feed(events[events.len - 1]);
}

fn reportOf(d: *Decoder, events: []const input.Event) !Report {
    return (try fedBy(d, events)) orelse error.NoReport;
}

test "motion is summed within a report, and told at its SYN_REPORT with the kernel's time" {
    var d: Decoder = .{};
    try testing.expectEqual(Report{ .at_ns = 2_000_007_000, .dx = 4, .dy = -6 }, try reportOf(&d, &.{
        ev(input.EV_REL, input.REL_X, 3),
        ev(input.EV_REL, input.REL_Y, -2),
        ev(input.EV_REL, input.REL_X, 1),
        ev(input.EV_REL, input.REL_Y, -4),
        at(2_000_007, input.EV_SYN, input.SYN_REPORT, 0),
    }));
    // the next report starts from nothing; one axis alone is a report
    try testing.expectEqual(Report{ .at_ns = 0, .dx = 0, .dy = 5 }, try reportOf(&d, &.{ ev(input.EV_REL, input.REL_Y, 5), syn }));
}

test "a report that held nothing of a pointer's is no report" {
    var d: Decoder = .{};
    try testing.expectEqual(@as(?Report, null), d.feed(syn));
    // an axis, a key and an event type that are none of a pointer's
    const rel_hwheel = 0x06;
    const key_a = 30;
    const ev_msc = 0x04;
    try testing.expectEqual(@as(?Report, null), try fedBy(&d, &.{ ev(input.EV_REL, rel_hwheel, 1), ev(input.EV_KEY, key_a, 1), ev(ev_msc, 4, 0x90001), syn }));
    // motion that comes to nothing
    try testing.expectEqual(@as(?Report, null), try fedBy(&d, &.{ ev(input.EV_REL, input.REL_X, 2), ev(input.EV_REL, input.REL_X, -2), syn }));
}

test "a button down and up, each told once with every button's level" {
    var d: Decoder = .{};
    try testing.expectEqual(
        Report{ .at_ns = 0, .changed = .{ .primary = true }, .held = .{ .primary = true } },
        try reportOf(&d, &.{ ev(input.EV_KEY, input.BTN_LEFT, 1), syn }),
    );
    // the second goes down while the first is held: only it changed
    try testing.expectEqual(
        Report{ .at_ns = 0, .changed = .{ .secondary = true }, .held = .{ .primary = true, .secondary = true } },
        try reportOf(&d, &.{ ev(input.EV_KEY, input.BTN_RIGHT, 1), syn }),
    );
    // the first up and the middle down in one report
    try testing.expectEqual(
        Report{ .at_ns = 0, .changed = .{ .primary = true, .middle = true }, .held = .{ .secondary = true, .middle = true } },
        try reportOf(&d, &.{ ev(input.EV_KEY, input.BTN_LEFT, 0), ev(input.EV_KEY, input.BTN_MIDDLE, 1), syn }),
    );
    try testing.expectEqual(
        Report{ .at_ns = 0, .changed = .{ .secondary = true, .middle = true }, .held = .{} },
        try reportOf(&d, &.{ ev(input.EV_KEY, input.BTN_RIGHT, 0), ev(input.EV_KEY, input.BTN_MIDDLE, 0), syn }),
    );
    // a level said again is no change
    try testing.expectEqual(@as(?Report, null), try fedBy(&d, &.{ ev(input.EV_KEY, input.BTN_LEFT, 0), syn }));
}

test "a wheel's notch is one, its finer count passed over, and away from the hand is towards a list's start" {
    var d: Decoder = .{};
    // as the kernel reports one notch away from the hand
    try testing.expectEqual(Report{ .at_ns = 0, .wheel = -1 }, try reportOf(&d, &.{
        ev(input.EV_REL, input.REL_WHEEL, 1),
        ev(input.EV_REL, input.REL_WHEEL_HI_RES, 120),
        syn,
    }));
    // and one towards it
    try testing.expectEqual(Report{ .at_ns = 0, .wheel = 1 }, try reportOf(&d, &.{
        ev(input.EV_REL, input.REL_WHEEL, -1),
        ev(input.EV_REL, input.REL_WHEEL_HI_RES, -120),
        syn,
    }));
    // three notches in one report are three
    try testing.expectEqual(Report{ .at_ns = 0, .wheel = 3 }, try reportOf(&d, &.{
        ev(input.EV_REL, input.REL_WHEEL, -3),
        ev(input.EV_REL, input.REL_WHEEL_HI_RES, -360),
        syn,
    }));
    // a part of a notch, which a finer wheel reports alone, is no notch
    try testing.expectEqual(@as(?Report, null), try fedBy(&d, &.{ ev(input.EV_REL, input.REL_WHEEL_HI_RES, 40), syn }));
}

test "a report with motion, a button and the wheel is one report" {
    var d: Decoder = .{};
    try testing.expectEqual(
        Report{ .at_ns = 5_000, .dx = -7, .dy = 2, .changed = .{ .middle = true }, .held = .{ .middle = true }, .wheel = 2 },
        try reportOf(&d, &.{
            ev(input.EV_KEY, input.BTN_MIDDLE, 1),
            ev(input.EV_REL, input.REL_X, -7),
            ev(input.EV_REL, input.REL_Y, 2),
            ev(input.EV_REL, input.REL_WHEEL, -2),
            ev(input.EV_REL, input.REL_WHEEL_HI_RES, -240),
            at(5, input.EV_SYN, input.SYN_REPORT, 0),
        }),
    );
}

test "the levels read after a loss give the buttons that changed, and no motion" {
    var d: Decoder = .{};
    _ = try reportOf(&d, &.{ ev(input.EV_KEY, input.BTN_LEFT, 1), ev(input.EV_KEY, input.BTN_MIDDLE, 1), syn });
    // a motion and a button of a report whose end was lost
    try testing.expectEqual(@as(?Report, null), try fedBy(&d, &.{ ev(input.EV_REL, input.REL_X, 50), ev(input.EV_KEY, input.BTN_LEFT, 0) }));
    d.dropped();
    // as read: the primary went up and the secondary down in the loss; the middle stands
    try testing.expectEqual(
        Report{ .at_ns = 9_000, .changed = .{ .primary = true, .secondary = true }, .held = .{ .secondary = true, .middle = true } },
        d.levels(.{ .secondary = true, .middle = true }, 9_000).?,
    );
    // the levels as they were told already are nothing to tell
    try testing.expectEqual(@as(?Report, null), d.levels(.{ .secondary = true, .middle = true }, 10_000));
    // and the events after go on from the levels read
    try testing.expectEqual(
        Report{ .at_ns = 0, .changed = .{ .secondary = true }, .held = .{ .middle = true } },
        try reportOf(&d, &.{ ev(input.EV_KEY, input.BTN_RIGHT, 0), syn }),
    );
}

test "a button held at a node's open is not told; a motion while it is held says it held and not changed, and its release is a change" {
    var d: Decoder = .start(.{ .primary = true });
    try testing.expectEqual(
        Report{ .at_ns = 0, .dx = 3, .held = .{ .primary = true } },
        try reportOf(&d, &.{ ev(input.EV_REL, input.REL_X, 3), syn }),
    );
    // the kernel saying the level it already has is no change
    try testing.expectEqual(@as(?Report, null), try fedBy(&d, &.{ ev(input.EV_KEY, input.BTN_LEFT, 1), syn }));
    try testing.expectEqual(
        Report{ .at_ns = 0, .changed = .{ .primary = true }, .held = .{} },
        try reportOf(&d, &.{ ev(input.EV_KEY, input.BTN_LEFT, 0), syn }),
    );
    // and the press after it is one
    try testing.expectEqual(
        Report{ .at_ns = 0, .changed = .{ .primary = true }, .held = .{ .primary = true } },
        try reportOf(&d, &.{ ev(input.EV_KEY, input.BTN_LEFT, 1), syn }),
    );
    // a node opened with nothing held is a new decoder
    try testing.expectEqual(Decoder{}, Decoder.start(.{}));
}

test "a button the kernel lets go by itself is not told up, and its next press is told; what else its report held is told, and a key's repeat lets nothing go" {
    const kernels = ev(input.EV_SYN, input.SYN_REPORT, 1);
    const both: Buttons = .{ .primary = true, .secondary = true };
    var d: Decoder = .{};
    _ = try reportOf(&d, &.{ ev(input.EV_KEY, input.BTN_LEFT, 1), ev(input.EV_KEY, input.BTN_RIGHT, 1), syn });
    // another key's repeat on the same node
    try testing.expectEqual(@as(?Report, null), try fedBy(&d, &.{ ev(input.EV_KEY, 30, 2), kernels }));
    try testing.expectEqual(Report{ .at_ns = 0, .dx = 1, .held = both }, try reportOf(&d, &.{ ev(input.EV_REL, input.REL_X, 1), syn }));
    // both let go by the kernel
    var alone = d;
    try testing.expectEqual(@as(?Report, null), try fedBy(&alone, &.{ ev(input.EV_KEY, input.BTN_LEFT, 0), ev(input.EV_KEY, input.BTN_RIGHT, 0), kernels }));
    try testing.expectEqual(Decoder{}, alone);
    try testing.expectEqual(Report{ .at_ns = 0, .dy = 3 }, try reportOf(&d, &.{ ev(input.EV_REL, input.REL_Y, 3), ev(input.EV_KEY, input.BTN_LEFT, 0), ev(input.EV_KEY, input.BTN_RIGHT, 0), kernels }));
    try testing.expectEqual(
        Report{ .at_ns = 0, .changed = .{ .secondary = true }, .held = .{ .secondary = true } },
        try reportOf(&d, &.{ ev(input.EV_KEY, input.BTN_RIGHT, 1), syn }),
    );
}

test "the three buttons are read from a node's keys' levels by their codes" {
    var keys: input.Keys = .empty;
    try testing.expectEqual(Buttons{}, Decoder.levelsOf(&keys, &.{}));
    keys.set(input.BTN_RIGHT);
    try testing.expectEqual(Buttons{ .secondary = true }, Decoder.levelsOf(&keys, &.{}));
    keys.set(input.BTN_LEFT);
    keys.set(input.BTN_MIDDLE);
    try testing.expectEqual(Buttons{ .primary = true, .secondary = true, .middle = true }, Decoder.levelsOf(&keys, &.{}));
    // a key beside them is none of them
    keys = .empty;
    keys.set(input.BTN_MIDDLE + 1);
    keys.set(input.BTN_LEFT - 1);
    try testing.expectEqual(Buttons{}, Decoder.levelsOf(&keys, &.{}));
}

test "a report's motion and notches are held at an i32's ends" {
    const most = std.math.maxInt(i32);
    const least = std.math.minInt(i32);
    var d: Decoder = .{};
    try testing.expectEqual(Report{ .at_ns = 0, .dx = most, .dy = least, .wheel = -most }, try reportOf(&d, &.{
        ev(input.EV_REL, input.REL_X, most),
        ev(input.EV_REL, input.REL_X, 1),
        ev(input.EV_REL, input.REL_Y, least),
        ev(input.EV_REL, input.REL_Y, -1),
        ev(input.EV_REL, input.REL_WHEEL, most),
        ev(input.EV_REL, input.REL_WHEEL, most),
        syn,
    }));
    // the least notch count has no opposite: the most
    try testing.expectEqual(Report{ .at_ns = 0, .wheel = most }, try reportOf(&d, &.{ ev(input.EV_REL, input.REL_WHEEL, least), syn }));
}

/// 16 ms, a panel's refresh: the interval these tests sum over.
const refresh_ns = 16 * std.time.ns_per_ms;

test "motion added is summed, held at an i32's ends, and nothing is due while nothing is summed" {
    var s: Summed = .{};
    try testing.expect(!s.due(1_000, refresh_ns));
    try testing.expectEqual(@as(?u64, null), s.dueAt(refresh_ns));
    try testing.expect(s.take(1_000) == null);
    s.add(3, -1);
    s.add(2, -1);
    try testing.expectEqual(@as(i32, 5), s.take(1_000).?.dx);
    s.add(std.math.maxInt(i32), std.math.minInt(i32));
    s.add(1, -1);
    const held_at_ends = s.take(2_000).?;
    try testing.expectEqual(@as(i32, std.math.maxInt(i32)), held_at_ends.dx);
    try testing.expectEqual(@as(i32, std.math.minInt(i32)), held_at_ends.dy);
    // motion that comes back to where it began is nothing to send
    s.add(4, 4);
    s.add(-4, -4);
    try testing.expect(s.take(3_000) == null);
    try testing.expectEqual(@as(?u64, null), s.dueAt(refresh_ns));
}

test "the first motion is due at once, the next an interval after the last was taken" {
    const start = 5_000_000_000;
    var s: Summed = .{};
    s.add(1, 0);
    try testing.expectEqual(@as(?u64, 0), s.dueAt(refresh_ns));
    try testing.expect(s.due(start, refresh_ns));
    const first = s.take(start).?;
    try testing.expectEqual(@as(i32, 1), first.dx);
    try testing.expectEqual(@as(i32, 0), first.dy);
    // taken: nothing is summed, nothing is due, no timer
    try testing.expect(!s.due(start + refresh_ns, refresh_ns));
    try testing.expectEqual(@as(?u64, null), s.dueAt(refresh_ns));
    // motion within the interval waits for its end: the timer's time
    s.add(2, 3);
    try testing.expect(!s.due(start + 1, refresh_ns));
    try testing.expect(!s.due(start + refresh_ns - 1, refresh_ns));
    try testing.expectEqual(@as(?u64, start + refresh_ns), s.dueAt(refresh_ns));
    s.add(2, 3);
    try testing.expect(s.due(start + refresh_ns, refresh_ns));
    const second = s.take(start + refresh_ns).?;
    try testing.expectEqual(@as(i32, 4), second.dx);
    try testing.expectEqual(@as(i32, 6), second.dy);
    // and the one after is an interval from that
    s.add(1, 1);
    try testing.expectEqual(@as(?u64, start + 2 * refresh_ns), s.dueAt(refresh_ns));
    // a time before the last one's, which a clock read earlier may be, is not due
    try testing.expect(!s.due(start, refresh_ns));
}

test "a sum taken before it is due, as a caller takes it to send before a button, is the whole of it, and the next motion waits from then" {
    const start = 5_000_000_000;
    var s: Summed = .{};
    s.add(2, 0);
    _ = s.take(start).?;
    // a millisecond on, long before the next is due: the sum is there to take all the same
    s.add(3, 1);
    s.add(4, 1);
    try testing.expect(!s.due(start + 1_000_000, refresh_ns));
    const early = s.take(start + 1_000_000).?;
    try testing.expectEqual(@as(i32, 7), early.dx);
    try testing.expectEqual(@as(i32, 2), early.dy);
    // with nothing summed there is none to take, and the time of the last stands
    try testing.expect(s.take(start + 2_000_000) == null);
    s.add(1, 0);
    try testing.expectEqual(@as(?u64, start + 1_000_000 + refresh_ns), s.dueAt(refresh_ns));
}
