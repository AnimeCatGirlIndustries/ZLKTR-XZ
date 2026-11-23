//! A frame's pacing, as a pure turn: from what happened, what the thread that draws does
//! next. A frame is drawn when the one before has been shown, and at no other time: so no
//! frame is drawn that cannot be shown, none waits behind another, and the panel's refresh
//! is the clock. A period that passes with nothing shown is counted; enough of them in a
//! row is a display that has stopped. No device and no clock here: the thread's body says
//! what happened and does what it is told.
//! docs/components/deck/notes/ui-plan.md, What a driver is.
const std = @import("std");

pub const State = struct {
    /// Periods that passed with no frame shown: all of them, and those since the last
    /// frame that was.
    late: u32 = 0,
    late_run: u32 = 0,
};

pub const Event = enum {
    /// The frame given last has reached the panel.
    shown,
    /// The time a frame is given to be shown has passed, and it has not been.
    period,
};

pub const Action = enum {
    /// Draw the next frame now.
    draw,
    /// Go on waiting for the frame given.
    wait,
    /// The display has shown nothing for `limit` periods running: it is lost.
    lost,
};

/// What follows `event`. `limit` is how many periods in a row may pass with nothing shown.
pub fn turn(state: *State, event: Event, limit: u32) Action {
    switch (event) {
        .shown => {
            state.late_run = 0;
            return .draw;
        },
        .period => {
            state.late +|= 1;
            state.late_run +|= 1;
            return if (state.late_run >= limit) .lost else .wait;
        },
    }
}

const testing = std.testing;

test "a frame shown is the next one's turn; a period with nothing shown is waited out and counted" {
    var state: State = .{};
    try testing.expectEqual(Action.draw, turn(&state, .shown, 3));
    try testing.expectEqual(Action.wait, turn(&state, .period, 3));
    try testing.expectEqual(Action.draw, turn(&state, .shown, 3));
    try testing.expectEqual(@as(u32, 1), state.late);
    try testing.expectEqual(@as(u32, 0), state.late_run);
}

test "as many periods in a row as the limit with nothing shown is the display lost; a frame between starts the count again" {
    var state: State = .{};
    try testing.expectEqual(Action.wait, turn(&state, .period, 3));
    try testing.expectEqual(Action.wait, turn(&state, .period, 3));
    // a frame is shown: the two before it are counted and no longer running
    try testing.expectEqual(Action.draw, turn(&state, .shown, 3));
    try testing.expectEqual(Action.wait, turn(&state, .period, 3));
    try testing.expectEqual(Action.wait, turn(&state, .period, 3));
    try testing.expectEqual(Action.lost, turn(&state, .period, 3));
    try testing.expectEqual(@as(u32, 5), state.late);
}
