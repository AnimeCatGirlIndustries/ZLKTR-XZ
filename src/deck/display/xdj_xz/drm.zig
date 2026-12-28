//! What the display's card and the graphics cores' card have in common, both being cards
//! of the kernel's DRM: a card is found by its driver's name, and a buffer of one card is
//! handed to the other as a descriptor (drm/drm.h). No libdrm.
const std = @import("std");
const os = @import("os");
const config = @import("config");

const linux = std.os.linux;

/// DRM_IOCTL_VERSION's argument: the driver's version and, into buffers of the caller's,
/// its name, date and description.
const Version = extern struct {
    version_major: c_int = 0,
    version_minor: c_int = 0,
    version_patchlevel: c_int = 0,
    name_len: usize = 0,
    name: usize = 0,
    date_len: usize = 0,
    date: usize = 0,
    desc_len: usize = 0,
    desc: usize = 0,
};
/// DRM_IOCTL_PRIME_HANDLE_TO_FD's and _FD_TO_HANDLE's argument.
const PrimeHandle = extern struct { handle: u32, flags: u32, fd: i32 };

const request = struct {
    const version = os.ioctl.number(.read_write, 'd', 0x00, @sizeOf(Version));
    const prime_handle_to_fd = os.ioctl.number(.read_write, 'd', 0x2d, @sizeOf(PrimeHandle));
    const prime_fd_to_handle = os.ioctl.number(.read_write, 'd', 0x2e, @sizeOf(PrimeHandle));
};

/// The longest driver's name looked for.
const name_bytes = 32;

/// Open the card whose driver is `driver`: the first of /dev/dri/card0 up that says so.
/// Cards register in no fixed order, so a card is never taken by its number. Null when no
/// card is that driver's. The descriptor is the caller's to close; a read of it never waits.
pub fn openCard(driver: []const u8) ?i32 {
    var path_buf: ["/dev/dri/card".len + 3]u8 = undefined;
    for (0..config.display.max_cards) |n| {
        const path = std.fmt.bufPrintSentinel(&path_buf, "/dev/dri/card{d}", .{n}, 0) catch unreachable;
        const fd = os.sys.open(path, .{ .ACCMODE = .RDWR, .NONBLOCK = true }, 0) orelse continue;
        var buf: [name_bytes]u8 = undefined;
        var v: Version = .{ .name_len = buf.len, .name = @intFromPtr(&buf) };
        if (os.sys.ioctl(fd, request.version, @intFromPtr(&v)) == .SUCCESS and
            std.mem.eql(u8, buf[0..@min(v.name_len, buf.len)], driver)) return fd;
        os.sys.close(fd);
    }
    return null;
}

/// A buffer of the card `fd`, by its handle there, as a descriptor another card can take.
/// The descriptor is the caller's to close; the buffer lives while either card holds it.
pub fn exportBuffer(fd: i32, handle: u32) ?i32 {
    var p: PrimeHandle = .{ .handle = handle, .flags = @bitCast(linux.O{ .CLOEXEC = true }), .fd = -1 };
    if (os.sys.ioctl(fd, request.prime_handle_to_fd, @intFromPtr(&p)) != .SUCCESS) return null;
    return p.fd;
}

/// Take a buffer another card exported: the card `fd`'s own handle for it.
pub fn importBuffer(fd: i32, buffer: i32) ?u32 {
    var p: PrimeHandle = .{ .handle = 0, .flags = 0, .fd = buffer };
    if (os.sys.ioctl(fd, request.prime_fd_to_handle, @intFromPtr(&p)) != .SUCCESS) return null;
    return p.handle;
}

const testing = std.testing;

test "the requests are the kernel's: the version's sized for the machine's pointers, the buffer's twelve bytes" {
    const version: u32 = if (@sizeOf(usize) == 4) 0xC0246400 else 0xC0406400;
    try testing.expectEqual(version, request.version);
    try testing.expectEqual(@as(u32, 0xC00C642D), request.prime_handle_to_fd);
    try testing.expectEqual(@as(u32, 0xC00C642E), request.prime_fd_to_handle);
}

/// An ioctl of a card that takes one argument by its address: refused unless it succeeds.
pub fn call(fd: i32, number: u32, arg: *anyopaque) error{Refused}!void {
    if (os.sys.ioctl(fd, number, @intFromPtr(arg)) != .SUCCESS) return error.Refused;
}
