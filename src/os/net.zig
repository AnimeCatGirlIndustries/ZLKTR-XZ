//! A network interface: its hardware address, bringing it up, finding it by its driver, and
//! its address.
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

/// The network interfaces, as the kernel lists them.
const interfaces_dir = "/sys/class/net";

/// The longest path read under `interfaces_dir`.
const path_max = 192;

/// The name of the interface the kernel's driver named `driver` runs
/// (`/sys/class/net/<name>/device/driver`), written into `name`; null when it runs none or
/// the interfaces cannot be read. An interface that is no device's (the loopback) has no
/// driver and is never it.
pub fn runBy(driver: []const u8, name: *[16:0]u8) ?[:0]const u8 {
    const dir = sys.open(interfaces_dir, .{ .ACCMODE = .RDONLY, .DIRECTORY = true }, 0) orelse return null;
    defer sys.close(dir);
    var entries: [2048]u8 align(@alignOf(linux.dirent64)) = undefined;
    while (true) {
        const got = linux.getdents64(dir, &entries, entries.len);
        if (sys.failed(got) or got == 0) return null;
        var at: usize = 0;
        while (at < got) {
            const entry: *align(1) linux.dirent64 = @ptrCast(&entries[at]);
            at += entry.reclen;
            const each = std.mem.sliceTo(@as([*:0]const u8, @ptrCast(&entry.name)), 0);
            if (each.len == 0 or each[0] == '.' or each.len >= name.len) continue;
            var path: [path_max]u8 = undefined;
            const link = std.fmt.bufPrintSentinel(&path, interfaces_dir ++ "/{s}/device/driver", .{each}, 0) catch continue;
            var target: [path_max]u8 = undefined;
            const len = linux.readlinkat(linux.AT.FDCWD, link, &target, target.len);
            if (sys.failed(len)) continue;
            if (!std.mem.eql(u8, std.fs.path.basename(target[0..len]), driver)) continue;
            @memcpy(name[0..each.len], each);
            name[each.len] = 0;
            return name[0..each.len :0];
        }
    }
}

/// The kernel's request for an interface's IPv4 address (SIOCGIFADDR).
const get_address = 0x8915;

/// The IPv4 address the interface named `interface` has, its bytes in the order written;
/// null when it has none, or there is no interface of that name.
pub fn address(interface: []const u8) ?[4]u8 {
    // struct ifreq: the name, then a sockaddr_in: family, port, address
    var request: extern struct { name: [16]u8, family: u16, port: u16, addr: [4]u8, pad: [16]u8 } = undefined;
    @memset(std.mem.asBytes(&request), 0);
    if (interface.len >= request.name.len) return null;
    @memcpy(request.name[0..interface.len], interface);
    request.family = linux.AF.INET;
    const sock = linux.socket(linux.AF.INET, linux.SOCK.DGRAM | linux.SOCK.CLOEXEC, 0);
    if (sys.failed(sock)) return null;
    defer sys.close(@intCast(sock));
    if (sys.ioctl(@intCast(sock), get_address, @intFromPtr(&request)) != .SUCCESS) return null;
    return request.addr;
}
