//! The touch decoder against the kernel's own driver for the touch controller, with the
//! emulator's model of the controller touched by the test runner.
//!
//! What the driver was seen to report here (kernel 02a7a410a17d, emulator e68279535f95): at a
//! press the key, X and Y as the far end set them, and a pressure of the device tree's limit
//! less the touch's resistance, give or take (3000 and 2871 for 300 ohms); a report of the
//! pressure alone when only it moved; and at a release one report at the limit itself, 3300,
//! then the key up with a pressure of 0. That report at the limit is the one the decoder
//! drops. The circuit predicts it and the emulator's model gives it; the unit's events
//! around a release have not been recorded, so this is not yet seen on the unit.
const std = @import("std");
const os = @import("os");
const deck = @import("deck");
const devices = @import("devices");
const far = @import("far");

const testing = std.testing;
const touch = devices.links.touch;
const event_node = devices.links.event_node;

/// The touch controller's device, as the program reads it, and its reports one at a time.
const Device = struct {
    device: event_node.Device(touch) = .{},
    buf: [event_node.Device(touch).reports_a_read]touch.Report = undefined,
    pending: []const touch.Report = &.{},

    fn open(self: *Device) !void {
        const fd = os.input.findByName(deck.config.touch.name) orelse {
            std.debug.print("no input device named \"{s}\" opens\n", .{deck.config.touch.name});
            return error.TestUnexpectedResult;
        };
        if (self.device.adopt(fd)) return;
        os.sys.close(fd);
        return error.TestUnexpectedResult;
    }

    /// The decoder's next report from the device, waited for.
    fn next(self: *Device) !touch.Report {
        const wait: far.Wait = .within(2_000);
        while (!wait.over()) {
            if (self.pending.len != 0) {
                defer self.pending = self.pending[1..];
                return self.pending[0];
            }
            switch (self.device.read(&self.buf)) {
                .reports => |got| self.pending = got,
                .nothing => far.sleepMs(1),
                .gone => return error.TestUnexpectedResult,
            }
        }
        return error.TestUnexpectedResult;
    }
};

test "a touch at the far end: a held report at its place, a move, and one lift at its release" {
    var device: Device = .{};
    try device.open();
    defer device.device.close();

    far.touch(1000, 2000, 300);
    const pressed = (try device.next()).finger.held;
    try testing.expectEqual(@as(u16, 1000), pressed.x);
    try testing.expectEqual(@as(u16, 2000), pressed.y);
    // by the measured line: 799.3 - 0.20062 * 1000 across, 0.12107 * 2000 - 12.7 down
    try testing.expectEqual(touch.Point{ .x = 599, .y = 229 }, touch.calibrate(pressed.x, pressed.y));

    far.touch(3000, 500, 300);
    // the driver reads the two axes one after the other, so a report may hold one axis of
    // the new place and the other of the old (seen: X 3000 with Y still 2000); the next
    // has both
    var moved = (try device.next()).finger.held;
    while (moved.x != 3000 or moved.y != 500) moved = (try device.next()).finger.held;

    far.touchUp();
    var finger = (try device.next()).finger;
    // a report still on its way from before the release is a held one; the report at the
    // limit, which the driver gives here as the plates part, is none
    while (finger == .held) finger = (try device.next()).finger;
    try testing.expectEqual(touch.Report.Finger.lifted, finger);
}
