//! What the programs of a start have said, for the hand of a start whose first program is the
//! supervisor: their lines in the kernel's log, which each of them copies every line to, the
//! process of one by its name, and what a link's driver has counted.
const std = @import("std");
const os = @import("os");
const board = @import("board");
const far = @import("far.zig");

pub const Error = error{ NoLog, TooManyLines, NeverSaid, NoProcess, NoCount };

/// The lines of some programs, read from the log's beginning.
pub const Lines = struct {
    /// What a line of theirs holds: each one's scope, as `supervisor: `.
    of: []const []const u8,
    fd: i32,
    text: [256 * 1024]u8 = undefined,
    len: usize = 0,

    pub fn open(of: []const []const u8) Error!Lines {
        return .{ .of = of, .fd = os.sys.open("/dev/kmsg", .{ .ACCMODE = .RDONLY, .NONBLOCK = true }, 0) orelse return error.NoLog };
    }

    /// Take what has been said since the last look: each record's text, a line each.
    fn look(lines: *Lines) Error!void {
        var record: [2048]u8 = undefined;
        while (true) {
            const whole = switch (os.sys.read(lines.fd, &record)) {
                .bytes => |bytes| bytes,
                .err => |e| switch (e) {
                    .AGAIN => return,
                    // records overwritten before they were read: the next read is of the
                    // oldest there is
                    .PIPE => continue,
                    else => return error.NoLog,
                },
            };
            const text = whole[(std.mem.indexOfScalar(u8, whole, ';') orelse continue) + 1 ..];
            const line = text[0 .. (std.mem.indexOfScalar(u8, text, '\n') orelse continue) + 1];
            for (lines.of) |one| {
                if (std.mem.indexOf(u8, line, one) != null) break;
            } else continue;
            if (lines.len + line.len > lines.text.len) return error.TooManyLines;
            @memcpy(lines.text[lines.len..][0..line.len], line);
            lines.len += line.len;
        }
    }

    /// How many lines so far hold `what`.
    pub fn count(lines: *Lines, what: []const u8) Error!usize {
        try lines.look();
        return std.mem.count(u8, lines.text[0..lines.len], what);
    }

    /// Wait until `what` has been said in `n` lines, for `patience_ms` of the machine's clock at
    /// most: a bound on a program that never says it, not a time anything is judged by.
    pub fn await(lines: *Lines, what: []const u8, n: usize, patience_ms: u64) Error!void {
        const wait: far.Wait = .within(patience_ms);
        while (try lines.count(what) < n) wait.again(2) catch {
            std.debug.print("never said, {d} times: {s}\n", .{ n, what });
            return error.NeverSaid;
        };
    }
};

/// The process of this name, by the kernel's list.
pub fn pidOf(name: []const u8) Error!u32 {
    var dir = os.dir.open("/proc") orelse return error.NoProcess;
    defer dir.close();
    while (dir.next()) |entry| {
        const pid = std.fmt.parseInt(u32, entry, 10) catch continue;
        var path: [48]u8 = undefined;
        var comm: [32]u8 = undefined;
        const text = switch (os.sys.readFile(std.fmt.bufPrintSentinel(&path, "/proc/{d}/comm", .{pid}, 0) catch unreachable, &comm)) {
            .whole => |whole| whole,
            .too_long, .err => continue,
        };
        if (std.mem.eql(u8, std.mem.trimEnd(u8, text, "\n"), name)) return pid;
    }
    std.debug.print("no process is named {s}\n", .{name});
    return error.NoProcess;
}

/// The transfers a link's driver has made, by its own count
/// (`/sys/class/misc/mcu-<label>/stats`, its first number).
pub fn transfers(link: board.links.Link) Error!u64 {
    var path: [64]u8 = undefined;
    var buf: [256]u8 = undefined;
    const text = switch (os.sys.readFile(std.fmt.bufPrintSentinel(&path, "/sys/class/misc/mcu-{s}/stats", .{link.label}, 0) catch unreachable, &buf)) {
        .whole => |whole| whole,
        .too_long, .err => "",
    };
    var words = std.mem.tokenizeAny(u8, text, " \n");
    if (words.next()) |name| if (std.mem.eql(u8, name, "transfers")) {
        if (std.fmt.parseInt(u64, words.next() orelse "", 10)) |n| return n else |_| {}
    };
    std.debug.print("the driver's count of {s}'s transfers cannot be read\n", .{link.label});
    return error.NoCount;
}
