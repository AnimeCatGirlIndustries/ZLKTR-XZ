//! A recorded frame or reply, written in the source as hexadecimal, as its bytes.
const std = @import("std");

/// The bytes `h` spells, two hexadecimal digits a byte, made at compile time.
pub fn hex(comptime h: []const u8) [h.len / 2]u8 {
    var out: [h.len / 2]u8 = undefined;
    _ = std.fmt.hexToBytes(&out, h) catch unreachable;
    return out;
}
