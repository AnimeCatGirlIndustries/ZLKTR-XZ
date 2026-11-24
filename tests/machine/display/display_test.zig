//! The display whole, over the kernel's real drivers on the emulator's machine: the scene's
//! own frame painted by the 3D core's stand-in and shown.
//!
//! What is shown: the display opens with the scene's face and colours; the first frame is
//! drawn, waited for and the mode set on it; then a frame is drawn only when the one
//! before has been shown, each shown at a later refresh, with a frame asked for too soon
//! refused and counted; and the last frame's picture holds the scene: its columns, its
//! bands, the first letter of the track's name, each in its ink's colour.
const std = @import("std");
const os = @import("os");
const deck = @import("deck");
const draw = @import("draw");
const far = @import("far");
const Step = @import("step.zig");

const linux = std.os.linux;
const testing = std.testing;
const Display = deck.display.xdj_xz.Display;
const scene = deck.scene;

/// The display's next frame shown, waited for; null when none came in `ms`.
fn awaitShown(display: *Display, ms: i32) ?draw.display.Shown {
    var fds = [1]linux.pollfd{.{ .fd = display.fd(), .events = linux.POLL.IN, .revents = 0 }};
    const until = os.sys.monotonicNs() + @as(u64, @intCast(ms)) * std.time.ns_per_ms;
    while (os.sys.monotonicNs() < until) {
        if (os.sys.failed(linux.poll(&fds, 1, ms))) continue;
        if (fds[0].revents & linux.POLL.IN != 0) {
            if (display.shown()) |s| return s;
        }
    }
    return null;
}

test "the scene's frames are drawn and shown: the first with the mode set, each next only when the last was shown" {
    var display = try Display.open(&scene.face.face, scene.face.page, &scene.palette.built_in);
    defer display.close();

    var list: scene.screen.List = .empty;
    // the left deck holds a track and plays it a little fast; the right holds nothing
    scene.decks.build(&list, &.{ .{ .name = "A TRACK.WAV", .playing = true, .tempo_ppm = 12_300 }, .{} });
    try display.show(&list, &.{});

    var last: ?u32 = null;
    for (0..8) |frame| {
        // the tempo moves, so each frame's text is another
        scene.decks.build(&list, &.{ .{ .name = "A TRACK.WAV", .playing = frame % 2 == 0, .tempo_ppm = @intCast(frame * 1_000) }, .{} });
        try testing.expectEqual(draw.display.Drawn.queued, try display.draw(&list, &.{}));
        // asked again before that one is shown: not drawn, and counted
        const busy_before = display.busy;
        try testing.expectEqual(draw.display.Drawn.busy, try display.draw(&list, &.{}));
        try testing.expectEqual(busy_before + 1, display.busy);

        const shown = awaitShown(&display, 1000) orelse return error.FrameNotShown;
        if (last) |before| try testing.expect(shown.count -% before >= 1 and shown.count -% before < 1000);
        last = shown.count;
        try testing.expect(shown.at_ns != 0);
    }
    // the first frame and the eight after it
    try testing.expectEqual(@as(u32, 9), display.frames);

    // the last frame, as the panel has it: the scene's own inks, each its colour. Drawn and
    // shown once more first: one flip's event can come a refresh before the panel has the
    // buffer, a second's cannot leave the frame unshown
    try testing.expectEqual(draw.display.Drawn.queued, try display.draw(&list, &.{}));
    _ = awaitShown(&display, 1000) orelse return error.FrameNotShown;
    var step = try Step.open();
    defer step.close();
    const background = 0x101010;
    const column = 0x202020;
    const label = 0xE0E0E0;
    far.picture();
    // the two columns down the sides, the decks' bands across the top, the screen under them
    far.pixel(10, 100, column);
    far.pixel(790, 400, column);
    far.pixel(300, 50, column);
    far.pixel(500, 10, column);
    far.pixel(300, 60, background);
    far.pixel(400, 300, background);
    // the name's first letter, an A: two pixels in from the band's corner with a pixel's
    // margin, each of its five by seven drawn twice. Its top row is the middle three of
    // five; its second the two ends
    far.pixel(125, 3, label);
    far.pixel(130, 4, label);
    far.pixel(123, 3, column);
    far.pixel(131, 3, column);
    far.pixel(123, 5, label);
    far.pixel(132, 6, label);
    far.pixel(127, 5, column);
    // each band's pixels whose centres lie on the edge its two triangles share, which the
    // emulator's stand-in drew for neither until its QEMU 096b226d44b0: drawn once, in the
    // band's colour
    for ([_][2]u16{ .{ 397, 0 }, .{ 392, 1 }, .{ 387, 2 }, .{ 382, 3 }, .{ 377, 4 }, .{ 677, 0 }, .{ 657, 4 } }) |at| far.pixel(at[0], at[1], column);
    try step.caughtUp();
}
