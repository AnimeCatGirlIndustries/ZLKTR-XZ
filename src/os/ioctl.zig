//! Linux ioctl request numbers, in the asm-generic encoding ARM uses:
//! direction:2 | size:14 | type:8 | number:8.
const std = @import("std");

pub const Dir = enum(u2) { none = 0, write = 1, read = 2, read_write = 3 };

pub fn number(dir: Dir, typ: u8, nr: u8, size: usize) u32 {
    std.debug.assert(size < (1 << 14));
    return (@as(u32, @backingInt(dir)) << 30) | (@as(u32, @intCast(size)) << 16) | (@as(u32, typ) << 8) | nr;
}

test "a request number carries its direction, size, type and number" {
    // DRM_IOCTL_MODE_GETRESOURCES: read and write, 64 bytes, type 'd', 0xA0
    try std.testing.expectEqual(@as(u32, 0xC04064A0), number(.read_write, 'd', 0xa0, 64));
    // SNDRV_PCM_IOCTL_PREPARE: no argument, type 'A', 0x40
    try std.testing.expectEqual(@as(u32, 0x00004140), number(.none, 'A', 0x40, 0));
}
