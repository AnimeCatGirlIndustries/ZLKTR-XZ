//! What a person's hands do, as the interface's inputs: the touch screen, a pointing device and a
//! keyboard on USB, and keys of the erp controller's link for a unit whose touch fails. The link
//! is opened to be read alone. The mixer's link, with the browse encoder, MENU and BACK, is not
//! opened yet: what the mixer answers before it has had a frame is to be read on the unit first.
//! The spec: docs/components/maintenance/spec/README.md, "The inputs".
const std = @import("std");
const os = @import("os");
const core = @import("zlktr_core");
const config = @import("config");
const devices = @import("devices");

const ui = core.ui;
const links = devices.links;
const InputDevices = links.InputDevices;
const touch = links.touch;
const linux = std.os.linux;
const log = std.log.scoped(.maintenance);

const Hands = @This();

/// How many words of the program's ring these are: the input devices', then the link's.
pub const words = InputDevices.words + 1;

inputs: InputDevices = .{},
/// The first of the words.
first: usize,
erp: links.Link = .init(.erp, .read),
erp_out: bool = false,
decoder: links.control_map.Decoder = .{},
press: touch.Press = .{},
touching: bool = false,
motion: links.pointer.Summed = .{},

pub fn start(hands: *Hands) !void {
    try hands.inputs.start(hands.first);
    if (!hands.erp.open()) log.warn("the erp controller's link does not open: no key is read until it does", .{});
}

fn erpWord(hands: *const Hands) usize {
    return hands.first + InputDevices.words;
}

pub fn has(hands: *const Hands, word: u64) bool {
    return word >= hands.first and word < hands.first + words;
}

/// What is not out and has something to wait for, queued: before each wait.
pub fn arm(hands: *Hands, io: *linux.IoUring) !void {
    try hands.inputs.arm(io);
    if (hands.erp_out) return;
    _ = try io.poll_add(hands.erpWord(), hands.erp.node orelse return, linux.POLL.IN);
    hands.erp_out = true;
}

/// The completion of one of the words: each input it leaves is given to `to.given`. Of the link
/// that is the controls thread's count of records at most: what is left is there at the next wait.
pub fn completed(hands: *Hands, cqe: linux.io_uring_cqe, to: anytype) void {
    if (cqe.user_data != hands.erpWord()) return hands.inputs.completed(cqe, hands.through(to));
    hands.erp_out = false;
    for (0..config.control.records_a_wake) |_| switch (hands.erp.next()) {
        .record => |record| switch (record) {
            .frame => |frame| {
                var changes: [links.control_map.max_changes]links.control_map.Change = undefined;
                for (hands.decoder.feed(.erp, frame, hands.erp.reader.fresh, &changes)) |change| {
                    if (change.level or change.value == 0) continue;
                    if (asks(change.control)) |action| to.given(&.happened(.from(change.t_ns), .action, .{ .action = action }));
                }
            },
            .state => {},
        },
        .skipped => {},
        .nothing, .gone => return,
    };
}

/// What a key of the erp controller's asks when it goes down: of either deck, the two that
/// search go to the next row or the one before, MEMORY presses it and DELETE goes back.
fn asks(control: links.control_map.Control) ?ui.Action {
    return switch (control) {
        .search_forward => .object_next,
        .search_back => .object_previous,
        .memory => .activate,
        .delete => .back,
        else => null,
    };
}

/// A second has passed: a link that went is tried, and a device whose levels are owed is read.
pub fn beat(hands: *Hands, to: anytype) void {
    _ = hands.erp.open();
    hands.inputs.readOwed(hands.through(to));
}

/// When something is to be done with nothing but the time (`late`); 0 is at once.
pub fn due(hands: *const Hands) ?u64 {
    const settles = hands.press.dueAt();
    const moves = hands.motion.dueAt(motion_every_ns) orelse return settles;
    return @min(moves, settles orelse moves);
}

/// What the time alone leaves at `now`: a held finger's press, and a motion that was summed.
pub fn late(hands: *Hands, now: u64, to: anytype) void {
    if (hands.press.due(now)) |at| touchAt(at, .press, now, to);
    if (hands.motion.due(now, motion_every_ns)) hands.move(now, to);
}

const motion_every_ns = core.constants.ui.motion_ms * std.time.ns_per_ms;

fn move(hands: *Hands, now: u64, to: anytype) void {
    const by = hands.motion.take(now) orelse return;
    to.given(&.happened(.from(now), .motion, .{ .dx = by.dx, .dy = by.dy }));
}

fn touchAt(at: touch.Point, phase: ui.Input.Phase, ns: u64, to: anytype) void {
    to.given(&.happened(.from(ns), .touch, .{ .phase = phase, .place = .{ .x = @intCast(at.x), .y = @intCast(at.y) } }));
}

fn through(hands: *Hands, to: anytype) Through(@TypeOf(to)) {
    return .{ .hands = hands, .to = to };
}

/// What the input devices give, each report made the interface's inputs.
fn Through(comptime To: type) type {
    return struct {
        hands: *Hands,
        to: To,

        const Self = @This();

        pub fn touched(self: Self, reports: []const touch.Report) void {
            const hands = self.hands;
            for (reports) |report| {
                const at: ?touch.Point = switch (report.finger) {
                    .held => |held| touch.calibrate(held.x, held.y),
                    .lifted => null,
                };
                const pressed = hands.press.next(at, hands.touching, report.at_ns);
                hands.touching = at != null;
                if (pressed) |settled| touchAt(settled, .press, report.at_ns, self.to) else if (at) |held| touchAt(held, .move, report.at_ns, self.to);
            }
        }

        pub fn pointed(self: Self, reports: []const links.pointer.Report) void {
            const hands = self.hands;
            for (reports) |report| {
                hands.motion.add(report.dx, report.dy);
                if (report.changed != links.pointer.Buttons{} or report.wheel != 0 or hands.motion.due(report.at_ns, motion_every_ns)) hands.move(report.at_ns, self.to);
                inline for (.{ "primary", "secondary", "middle" }) |button| {
                    if (@field(report.changed, button)) self.to.given(&.happened(.from(report.at_ns), .button, .{ .button = @field(ui.Input.Button, button), .down = @field(report.held, button) }));
                }
                if (report.wheel != 0) self.to.given(&.happened(.from(report.at_ns), .wheel, .{ .notches = report.wheel }));
            }
        }

        pub fn keyed(self: Self, reports: []const links.keyboard.Report) void {
            for (reports) |report| self.to.given(&.happened(.from(report.at_ns), .key, .{ .key = report.key, .with = report.with, .down = report.down, .repeat = report.repeat }));
        }

        pub fn came(self: Self, kind: InputDevices.Kind, others: u8) void {
            if (kind == .pointer and others == 0) self.device(true);
        }

        pub fn went(self: Self, kind: InputDevices.Kind, others: u8) void {
            switch (kind) {
                .touch => {
                    self.hands.press = .{};
                    self.hands.touching = false;
                },
                // a button that one of them held is let go, whichever it was
                .pointer => {
                    self.device(false);
                    if (others != 0) self.device(true);
                },
                .keyboard => {},
            }
        }

        fn device(self: Self, present: bool) void {
            self.to.given(&.happened(.from(os.sys.monotonicNs()), .device, .{ .kind = .pointer, .present = present }));
        }
    };
}

const testing = std.testing;

/// Who the inputs are given to, in a test: the last of them, and how many came.
const Taker = struct {
    last: ui.Input = undefined,
    n: usize = 0,

    fn given(taker: *Taker, input: *const ui.Input) void {
        taker.last = input.*;
        taker.n += 1;
    }
};

test "the erp controller's four keys, of either deck, ask what the menu needs; no other asks anything" {
    for ([_]@import("board").Deck{ .left, .right }) |deck| {
        try testing.expectEqual(ui.Action.object_next, asks(.{ .search_forward = deck }).?);
        try testing.expectEqual(ui.Action.object_previous, asks(.{ .search_back = deck }).?);
        try testing.expectEqual(ui.Action.activate, asks(.{ .memory = deck }).?);
        try testing.expectEqual(ui.Action.back, asks(.{ .delete = deck }).?);
        try testing.expect(asks(.{ .shift = deck }) == null);
    }
    try testing.expect(asks(.standby) == null);
}

test "a finger held still presses once its time has passed, and a pointer's motion waits for its turn" {
    var hands: Hands = .{ .first = 0 };
    var taker: Taker = .{};
    const to = hands.through(&taker);
    try testing.expect(hands.due() == null);
    to.touched(&.{.{ .at_ns = 1000, .finger = .{ .held = .{ .x = 2000, .y = 2000 } } }});
    try testing.expect(taker.last.of.touch.phase == .move);
    const settled = hands.due().?;
    hands.late(settled - 1, &taker);
    try testing.expectEqual(@as(usize, 1), taker.n);
    hands.late(settled, &taker);
    try testing.expect(taker.n == 2 and taker.last.of.touch.phase == .press);
    to.touched(&.{.{ .at_ns = settled + 1, .finger = .lifted }});
    try testing.expect(taker.n == 2 and hands.due() == null);
    // the first motion goes at once, the next when its time has come
    to.pointed(&.{.{ .at_ns = 1 << 40, .dx = 3 }});
    to.pointed(&.{.{ .at_ns = (1 << 40) + 1, .dx = 4 }});
    try testing.expectEqual(@as(usize, 3), taker.n);
    hands.late(hands.due().?, &taker);
    try testing.expect(taker.n == 4 and taker.last.what == .motion and taker.last.of.motion.dx == 4);
}
