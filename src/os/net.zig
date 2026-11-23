//! A network interface: its hardware address, and bringing it up.
const std = @import("std");
const sys = @import("sys.zig");

const linux = std.os.linux;

/// The kernel's request for setting an interface's hardware address (SIOCSIFHWADDR), and
/// the hardware type of Ethernet (ARPHRD_ETHER).
const set_hardware_address = 0x8924;
const ethernet = 1;

/// Give the interface named `interface` this Ethernet address. The interface is down: the
/// kernel refuses to change the address of one that is up. The kernel's error: SUCCESS when
/// the address is set; NAMETOOLONG for a name no interface can have.
pub fn setAddress(interface: []const u8, mac: [6]u8) linux.E {
    // struct ifreq: the name, then a sockaddr whose family is the hardware type
    var request: extern struct { name: [16]u8, family: u16, data: [14]u8, pad: [8]u8 } = undefined;
    @memset(std.mem.asBytes(&request), 0);
    if (interface.len >= request.name.len) return .NAMETOOLONG;
    @memcpy(request.name[0..interface.len], interface);
    request.family = ethernet;
    @memcpy(request.data[0..6], &mac);
    const sock = linux.socket(linux.AF.INET, linux.SOCK.DGRAM | linux.SOCK.CLOEXEC, 0);
    if (sys.failed(sock)) return linux.errno(sock);
    defer sys.close(@intCast(sock));
    return sys.ioctl(@intCast(sock), set_hardware_address, @intFromPtr(&request));
}

/// The kernel's requests for an interface's flags (SIOCGIFFLAGS, SIOCSIFFLAGS), and the flag
/// that says it is up (IFF_UP).
const get_flags = 0x8913;
const set_flags = 0x8914;
const flag_up = 0x1;

/// Bring the interface named `interface` up: what `ip link set dev NAME up` does. The
/// kernel's error: SUCCESS when it is up, as it also is for one that was up already; NODEV
/// when there is none of that name; NAMETOOLONG for a name no interface can have.
pub fn bringUp(interface: []const u8) linux.E {
    // struct ifreq: the name, then the flags
    var request: extern struct { name: [16]u8, flags: u16, pad: [22]u8 } = undefined;
    @memset(std.mem.asBytes(&request), 0);
    if (interface.len >= request.name.len) return .NAMETOOLONG;
    @memcpy(request.name[0..interface.len], interface);
    const sock = linux.socket(linux.AF.INET, linux.SOCK.DGRAM | linux.SOCK.CLOEXEC, 0);
    if (sys.failed(sock)) return linux.errno(sock);
    defer sys.close(@intCast(sock));
    const got = sys.ioctl(@intCast(sock), get_flags, @intFromPtr(&request));
    if (got != .SUCCESS) return got;
    request.flags |= flag_up;
    return sys.ioctl(@intCast(sock), set_flags, @intFromPtr(&request));
}
