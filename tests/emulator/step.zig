//! How a case that asks for a picture or a sound take and the test runner keep in step. The
//! runner acts on what a test asks in the order it was asked, and nothing comes back from it
//! but what its far ends do. So a case asks, last, for a touch on the panel: when the touch
//! arrives, everything asked before it has been done, the picture taken or the take begun
//! among it, and the case may draw again, play, or let the display go. No such case waits a
//! length of time for the runner.
const std = @import("std");
const os = @import("os");
const deck = @import("deck");
const far = @import("far.zig");

const touch = deck.links.touch;
const Step = @This();

/// The touch controller's input device, open and never waiting.
device: deck.links.TouchDevice = .{},

/// Find the touch controller's input device, and open it.
pub fn open() !Step {
    var step: Step = .{};
    if (!step.device.open()) return error.TestUnexpectedResult;
    return step;
}

pub fn close(self: *Step) void {
    self.device.close();
}

/// Returns when the device has said `want`.
fn awaitReport(self: *Step, want: std.meta.Tag(touch.Report)) !void {
    // the runner may be busy with another machine's worth of work: this is how long a case
    // stands still for it, not a time anything is measured by
    const until = os.sys.monotonicNs() + 20 * std.time.ns_per_s;
    while (os.sys.monotonicNs() < until) {
        var out: [deck.links.TouchDevice.events_a_read]touch.Report = undefined;
        switch (self.device.read(&out)) {
            .reports => |reports| for (reports) |r| {
                if (r == want) return;
            },
            .nothing => far.sleepMs(1),
            .gone => return error.TestUnexpectedResult,
        }
    }
    return error.TheRunnerDidNotCatchUp;
}

/// Returns when the runner has done all that was asked before this: a touch asked for and
/// seen, then its release.
pub fn caughtUp(self: *Step) !void {
    far.touch(2000, 2000, 300);
    try self.awaitReport(.held);
    far.touchUp();
    try self.awaitReport(.lifted);
}

/// The same, for a case that keeps no `Step` of its own.
pub fn once() !void {
    var step = try open();
    defer step.close();
    try step.caughtUp();
}
