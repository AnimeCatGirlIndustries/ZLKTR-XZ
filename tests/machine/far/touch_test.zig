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
const far = @import("far.zig");

const testing = std.testing;
const touch = deck.links.touch;

/// The input device the kernel made for the touch controller, open and never waiting:
/// found by its name among the input nodes.
fn open() !i32 {
    for (0..16) |n| {
        var path_buf: [64]u8 = undefined;
        var name_buf: [64]u8 = undefined;
        const name_path = try std.fmt.bufPrintSentinel(&path_buf, "/sys/class/input/event{d}/device/name", .{n}, 0);
        const name = switch (os.sys.readFile(name_path, &name_buf)) {
            .whole => |text| text,
            .too_long, .err => continue,
        };
        if (!std.mem.eql(u8, std.mem.trimEnd(u8, name, "\n"), deck.config.touch.name)) continue;
        const node = try std.fmt.bufPrintSentinel(&path_buf, "/dev/input/event{d}", .{n}, 0);
        return os.sys.open(node, .{ .ACCMODE = .RDONLY, .NONBLOCK = true }, 0) orelse error.TestUnexpectedResult;
    }
    std.debug.print("no input device is named \"{s}\"\n", .{deck.config.touch.name});
    return error.TestUnexpectedResult;
}

/// The decoder's next report from the device, waited for.
fn awaitReport(fd: i32, decoder: *touch.Decoder) !touch.Report {
    const until = os.sys.monotonicNs() + 2 * std.time.ns_per_s;
    while (os.sys.monotonicNs() < until) {
        var events: [16]touch.Event = undefined;
        switch (os.sys.read(fd, std.mem.sliceAsBytes(&events))) {
            .bytes => |got| {
                try testing.expectEqual(@as(usize, 0), got.len % @sizeOf(touch.Event));
                for (events[0 .. got.len / @sizeOf(touch.Event)]) |e| {
                    if (decoder.feed(e)) |report| return report;
                }
            },
            .err => |e| {
                try testing.expect(e == .AGAIN or e == .INTR);
                far.sleepMs(1);
            },
        }
    }
    return error.TestUnexpectedResult;
}

test "a touch at the far end: a held report at its place, a move, and one lift at its release" {
    const fd = try open();
    defer os.sys.close(fd);
    var decoder: touch.Decoder = .{};

    far.touch(1000, 2000, 300);
    const pressed = (try awaitReport(fd, &decoder)).held;
    try testing.expectEqual(@as(u16, 1000), pressed.x);
    try testing.expectEqual(@as(u16, 2000), pressed.y);
    try testing.expect(pressed.pressure < deck.config.touch.pressure_max);
    // by the measured line: 799.3 - 0.20062 * 1000 across, 0.12107 * 2000 - 12.7 down
    try testing.expectEqual(touch.Point{ .x = 599, .y = 229 }, touch.calibrate(pressed.x, pressed.y));

    far.touch(3000, 500, 300);
    // the driver reads the two axes one after the other, so a report may hold one axis of
    // the new place and the other of the old (seen: X 3000 with Y still 2000); the next
    // has both
    var moved = (try awaitReport(fd, &decoder)).held;
    while (moved.x != 3000 or moved.y != 500) moved = (try awaitReport(fd, &decoder)).held;

    far.touchUp();
    var report = try awaitReport(fd, &decoder);
    // a report still on its way from before the release is a held one; the report at the
    // limit, which the driver gives here as the plates part, is none
    while (report == .held) {
        try testing.expect(report.held.pressure < deck.config.touch.pressure_max);
        report = try awaitReport(fd, &decoder);
    }
    try testing.expectEqual(touch.Report.lifted, report);
}
