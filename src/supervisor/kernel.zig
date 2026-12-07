//! The kernel's files and tasks as the supervisor reads and writes them, for the start's
//! steps and the loop's turns alike: a small file's text, a value written, a task found by
//! its name, and the name the Ethernet interface was found by.
const std = @import("std");
const os = @import("os");
const plan = @import("plan.zig");

const log = std.log.scoped(.supervisor);

/// The longest path this program makes up.
pub const path_max = 192;

/// The most of one of the kernel's small listing files read (/proc/mtd).
pub const text_max = 4096;

/// The file's text; empty when it cannot be read or does not fit: for the kernel's own
/// files, each read into a buffer made for it.
pub fn readText(path: [*:0]const u8, buf: []u8) []const u8 {
    return switch (os.sys.readFile(path, buf)) {
        .whole => |text| text,
        .too_long, .err => "",
    };
}

/// A value written to a file, the file made when it is not there and its directories with
/// it. What goes wrong is said.
pub fn write(path: []const u8, value: []const u8) void {
    const e = written(path, value);
    if (e != .SUCCESS) log.warn("write {s}: {t}", .{ path, e });
}

fn written(path: []const u8, value: []const u8) std.os.linux.E {
    var buf: [path_max]u8 = undefined;
    const z = std.fmt.bufPrintSentinel(&buf, "{s}", .{path}, 0) catch return .NAMETOOLONG;
    if (std.mem.lastIndexOfScalar(u8, path, '/')) |slash| os.mount.makeDirs(path[0..slash]);
    const fd = os.sys.open(z, .{ .ACCMODE = .WRONLY, .CREAT = true, .TRUNC = true }, 0o644) orelse return .NOENT;
    defer os.sys.close(fd);
    return switch (os.sys.write(fd, value)) {
        .wrote => .SUCCESS,
        .err => |err| err,
    };
}

/// The longest task name read: the kernel keeps 16 bytes of one.
const comm_max = 80;

/// The number of the task whose name is `name`, the kernel's threads among them; null when
/// none is. Read from each /proc/<number>/comm in turn.
pub fn findTask(name: []const u8) ?u32 {
    var tasks = os.dir.open("/proc") orelse return null;
    defer tasks.close();
    var path: [path_max]u8 = undefined;
    var comm: [comm_max]u8 = undefined;
    while (tasks.next()) |entry| {
        const number = std.fmt.parseInt(u32, entry, 10) catch continue;
        const file = std.fmt.bufPrintSentinel(&path, "/proc/{d}/comm", .{number}, 0) catch continue;
        if (std.mem.eql(u8, std.mem.trimEnd(u8, readText(file, &comm), "\n"), name)) return number;
    }
    return null;
}

/// The Ethernet interface's name, once the start has found it (`start.findEthernet`).
pub var ethernet_name: [16:0]u8 = undefined;
pub var ethernet: ?[:0]const u8 = null;

/// The interface a plan's word means: the Ethernet interface's name for `plan.ethernet`
/// once it has been found, and every other word as it is.
pub fn interface(name: [:0]const u8) [:0]const u8 {
    if (!std.mem.eql(u8, name, plan.ethernet)) return name;
    return ethernet orelse name;
}
