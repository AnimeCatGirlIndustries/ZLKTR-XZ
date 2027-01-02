//! The events of the display's card on a real descriptor: a flip shown, nothing waiting, a
//! card that can no longer be read. The far end is a pipe; the real card is
//! tests/machine/display/.
const std = @import("std");
const devices = @import("devices");

const linux = std.os.linux;
const testing = std.testing;
const kms = devices.display.kms;
const Card = kms.Card;

/// A card read from `fd`, with a flip asked for and nothing else of a device in it.
fn reading(fd: i32) Card {
    return .{ .fd = fd, .connector_id = 0, .crtc_id = 0, .mode = std.mem.zeroes(kms.uapi.ModeInfo), .plane_id = 0, .prop_fb = 0, .prop_in_fence = 0, .buffers = @splat(.{ .handle = 0, .fb_id = 0, .pitch = 0 }), .queued = 1 };
}

test "a flip's event is a frame shown; with none waiting the read does not wait; a card that cannot be read is lost" {
    var ends: [2]i32 = undefined;
    try testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.pipe2(&ends, .{ .CLOEXEC = true, .NONBLOCK = true })));
    defer _ = linux.close(ends[0]);
    var card = reading(ends[0]);
    try testing.expect(!try card.events());
    try testing.expectEqual(1, card.queued);

    const event: kms.uapi.FlipEvent = .{ .type = kms.uapi.event_flip_complete, .length = @sizeOf(kms.uapi.FlipEvent), .user_data = 0, .tv_sec = 2, .tv_usec = 3, .sequence = 7, .crtc_id = 0 };
    try testing.expectEqual(@sizeOf(kms.uapi.FlipEvent), linux.write(ends[1], std.mem.asBytes(&event), @sizeOf(kms.uapi.FlipEvent)));
    try testing.expect(try card.events());
    try testing.expectEqual(null, card.queued);
    try testing.expectEqual(1, card.on_screen);
    try testing.expectEqual(2 * std.time.ns_per_s + 3 * std.time.ns_per_us, card.last_flip_ns);

    // nothing more can come; and a descriptor that is no card's
    _ = linux.close(ends[1]);
    try testing.expectError(error.EventsLost, card.events());
    var gone = reading(-1);
    try testing.expectError(error.EventsLost, gone.events());
}
