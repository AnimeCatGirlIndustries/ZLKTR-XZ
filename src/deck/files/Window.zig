//! What has arrived of a file, for a parser to read through. A container's header is found
//! by walking it: a few bytes read, a length skipped, a few more. The parsers are plain
//! code over a source that gives bytes at an offset (`readAt`), and stay so; this is that
//! source over what a thread already holds of the file. A read of bytes it holds is
//! answered. A read of bytes it does not hold fails, and the window says which bytes were
//! wanted: whoever runs the parser reads those into the window through `files` and runs
//! the parser again, from its start. A parser is so a function of the window, run a few
//! times, each time further; nothing in it waits on a file
//! (docs/components/deck/notes/files-plan.md, How a header is read).
const std = @import("std");

pub fn Window(comptime shape: struct {
    /// Bytes of the file it can hold.
    bytes: usize,
    /// Stretches of the file it can hold: each read of the file is one.
    stretches: usize,
}) type {
    return struct {
        const Self = @This();

        const Stretch = struct { offset: u64, at: usize, len: usize };

        /// The file's length: a read past it is short, as a file's is.
        file_bytes: u64,
        buf: [shape.bytes]u8 = undefined,
        used: usize = 0,
        held: [shape.stretches]Stretch = undefined,
        count: usize = 0,
        /// The first bytes a read wanted and the window did not hold, since `wanted` was
        /// last taken.
        missing: ?Wanted = null,

        pub const Wanted = struct { offset: u64, len: usize };

        pub fn init(file_bytes: u64) Self {
            return .{ .file_bytes = file_bytes };
        }

        /// What a parser calls. How many bytes were given: fewer than asked only at the
        /// file's end. Fails when the window does not hold them, and remembers which.
        pub fn readAt(self: *Self, offset: u64, buffer: []u8) error{ReadFailed}!usize {
            if (offset >= self.file_bytes) return 0;
            const want: usize = @intCast(@min(buffer.len, self.file_bytes - offset));
            for (self.held[0..self.count]) |stretch| {
                if (offset < stretch.offset or offset + want > stretch.offset + stretch.len) continue;
                const from = stretch.at + @as(usize, @intCast(offset - stretch.offset));
                @memcpy(buffer[0..want], self.buf[from..][0..want]);
                return want;
            }
            if (self.missing == null) self.missing = .{ .offset = offset, .len = want };
            return error.ReadFailed;
        }

        /// The bytes of the file to read next, and where to read them: what the last run
        /// of the parser wanted and did not find, widened to `at_least` bytes so that the
        /// next few of its reads are answered too, and cut to the file's end. Null when
        /// the parser wanted nothing more, or when the window has no room left for it:
        /// the file is then one whose header this program does not take.
        pub fn wanted(self: *Self, at_least: usize) ?struct { offset: u64, into: []u8 } {
            const missing = self.missing orelse return null;
            self.missing = null;
            if (self.count == shape.stretches) return null;
            const to_end: u64 = self.file_bytes - missing.offset;
            const len: usize = @intCast(@min(@max(missing.len, at_least), to_end));
            if (len > shape.bytes - self.used) return null;
            return .{ .offset = missing.offset, .into = self.buf[self.used..][0..len] };
        }

        /// The bytes `wanted` named have been read: `got` of them, from `offset`, into the
        /// place it gave.
        pub fn arrived(self: *Self, offset: u64, got: usize) void {
            self.held[self.count] = .{ .offset = offset, .at = self.used, .len = got };
            self.count += 1;
            self.used += got;
        }
    };
}

const testing = std.testing;

const Small = Window(.{ .bytes = 64, .stretches = 3 });

/// Read into the window what it wants of `file`, as a thread would through `files`.
fn fetch(window: *Small, file: []const u8, at_least: usize) bool {
    const next = window.wanted(at_least) orelse return false;
    const from: usize = @intCast(next.offset);
    @memcpy(next.into, file[from..][0..next.into.len]);
    window.arrived(next.offset, next.into.len);
    return true;
}

test "a read of bytes the window holds is answered; one it does not hold fails and says which bytes" {
    var file: [200]u8 = undefined;
    for (&file, 0..) |*b, i| b.* = @intCast(i);
    var window: Small = .init(file.len);
    var four: [4]u8 = undefined;
    // nothing has arrived
    try testing.expectError(error.ReadFailed, window.readAt(0, &four));
    try testing.expect(fetch(&window, &file, 16));
    try testing.expectEqual(@as(usize, 4), try window.readAt(0, &four));
    try testing.expectEqualSlices(u8, &.{ 0, 1, 2, 3 }, &four);
    try testing.expectEqual(@as(usize, 4), try window.readAt(12, &four));
    try testing.expectEqualSlices(u8, &.{ 12, 13, 14, 15 }, &four);
    // across the end of what is held: not held, and the whole of it is wanted
    try testing.expectError(error.ReadFailed, window.readAt(14, &four));
    try testing.expectEqual(Small.Wanted{ .offset = 14, .len = 4 }, window.missing.?);
    // a jump far ahead, as a chunk's length takes a parser: the first miss is the one kept
    try testing.expectError(error.ReadFailed, window.readAt(150, &four));
    try testing.expectEqual(@as(u64, 14), window.missing.?.offset);
    try testing.expect(fetch(&window, &file, 16));
    try testing.expectEqual(@as(usize, 4), try window.readAt(14, &four));
    try testing.expectEqualSlices(u8, &.{ 14, 15, 16, 17 }, &four);
}

test "a read at the file's end is short, and past it gives nothing, as a file's does" {
    const file = "0123456789";
    var window: Small = .init(file.len);
    var eight: [8]u8 = undefined;
    try testing.expectError(error.ReadFailed, window.readAt(6, &eight));
    // widened, but never past the file's end
    try testing.expect(fetch(&window, file, 16));
    try testing.expectEqual(@as(usize, 4), try window.readAt(6, &eight));
    try testing.expectEqualStrings("6789", eight[0..4]);
    try testing.expectEqual(@as(usize, 0), try window.readAt(10, &eight));
    try testing.expectEqual(@as(usize, 0), try window.readAt(1000, &eight));
    // a parser that found all it wanted wants nothing more
    try testing.expect(window.wanted(16) == null);
}

test "a file whose header wants more than the window holds is not taken: no room, or too many stretches" {
    var file: [400]u8 = @splat(7);
    var window: Small = .init(file.len);
    var one: [1]u8 = undefined;
    // three stretches of 16 bytes, far apart
    for ([_]u64{ 0, 100, 200 }) |offset| {
        try testing.expectError(error.ReadFailed, window.readAt(offset, &one));
        try testing.expect(fetch(&window, &file, 16));
    }
    // a fourth is wanted and there is no stretch left
    try testing.expectError(error.ReadFailed, window.readAt(300, &one));
    try testing.expect(!fetch(&window, &file, 16));

    // and a single read larger than the room left
    var roomy: Small = .init(file.len);
    var big: [80]u8 = undefined;
    try testing.expectError(error.ReadFailed, roomy.readAt(0, &big));
    try testing.expect(roomy.wanted(16) == null);
}
