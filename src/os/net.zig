//! A network interface's hardware address.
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
