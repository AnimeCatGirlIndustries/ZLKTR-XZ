//! What happens to the files of a directory, by name, as the kernel tells it (inotify): a
//! descriptor readable when something has.
const std = @import("std");
const sys = @import("sys.zig");

const linux = std.os.linux;

/// What is told of a file: it was written to, or closed by one that could write it.
pub const Event = struct { name: []const u8, what: enum { written, closed } };

/// A watch on the directory at `path`. Null when the kernel refuses. Its reads never wait.
pub fn open(path: [*:0]const u8) ?i32 {
    const rc = linux.inotify_init1(linux.IN.CLOEXEC | linux.IN.NONBLOCK);
    if (sys.failed(rc)) return null;
    const fd: i32 = @intCast(rc);
    if (!sys.failed(linux.inotify_add_watch(fd, path, linux.IN.MODIFY | linux.IN.CLOSE_WRITE | linux.IN.ONLYDIR))) return fd;
    sys.close(fd);
    return null;
}

/// Room for one read's events: more come with the next.
pub const Buffer = [4096]u8;

/// What one read of a watch gives; empty when nothing waits. Its names last as long as `buf`.
pub fn read(fd: i32, buf: *align(4) Buffer) Events {
    return .{ .left = switch (sys.read(fd, buf)) {
        .bytes => |bytes| bytes,
        .err => &.{},
    } };
}

pub const Events = struct {
    left: []const u8,

    /// The next that is of a file and one of the two told.
    pub fn next(events: *Events) ?Event {
        while (events.left.len >= @sizeOf(Head)) {
            const head = std.mem.bytesToValue(Head, events.left[0..@sizeOf(Head)]);
            const end = @min(@sizeOf(Head) + head.len, events.left.len);
            const name = std.mem.sliceTo(events.left[@sizeOf(Head)..end], 0);
            events.left = events.left[end..];
            if (name.len == 0) continue;
            if (head.mask & linux.IN.MODIFY != 0) return .{ .name = name, .what = .written };
            if (head.mask & linux.IN.CLOSE_WRITE != 0) return .{ .name = name, .what = .closed };
        }
        return null;
    }
};

/// The kernel's `struct inotify_event`, which its name follows, filled with zeros to `len`.
const Head = extern struct { wd: i32, mask: u32, cookie: u32, len: u32 };

test "a read's events are taken apart by their lengths: one with no name is the directory's own, and a short last one ends it" {
    var buf: [3 * @sizeOf(Head) + 16 + 8]u8 = @splat(0);
    const put = struct {
        fn put(to: []u8, mask: u32, len: u32, name: []const u8) void {
            @memcpy(to[0..@sizeOf(Head)], std.mem.asBytes(&Head{ .wd = 1, .mask = mask, .cookie = 0, .len = len }));
            @memcpy(to[@sizeOf(Head)..][0..name.len], name);
        }
    }.put;
    put(buf[0..], linux.IN.MODIFY, 16, "one.progress");
    put(buf[32..], linux.IN.IGNORED, 0, "");
    put(buf[48..], linux.IN.CLOSE_WRITE, 8, "two");
    var events: Events = .{ .left = &buf };
    const first = events.next().?;
    try std.testing.expectEqualStrings("one.progress", first.name);
    try std.testing.expect(first.what == .written);
    const second = events.next().?;
    try std.testing.expectEqualStrings("two", second.name);
    try std.testing.expect(second.what == .closed);
    try std.testing.expect(events.next() == null);
    var short: Events = .{ .left = buf[0..10] };
    try std.testing.expect(short.next() == null);
}
