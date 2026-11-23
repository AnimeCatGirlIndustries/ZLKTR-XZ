//! How a case that asks for a picture and the test runner keep in step. The runner acts on
//! what a test asks in the order it was asked, and nothing comes back from it but what its
//! far ends do. So a case asks, last, for a touch on the panel: when the touch arrives,
//! everything asked before it has been done, the picture taken among it, and the case may
//! draw again or let the display go. No case waits for a length of time.
const std = @import("std");
const os = @import("os");
const deck = @import("deck");
const far = @import("far");

const touch = deck.links.touch;
const Step = @This();

/// The touch controller's input device, open and never waiting.
fd: i32,
decoder: touch.Decoder = .{},

/// Find the touch controller's input device by its name, and open it.
pub fn open() !Step {
    for (0..16) |n| {
        var path_buf: [64]u8 = undefined;
        var name_buf: [64]u8 = undefined;
        const name_path = try std.fmt.bufPrintSentinel(&path_buf, "/sys/class/input/event{d}/device/name", .{n}, 0);
        const name = switch (os.sys.readFile(name_path, &name_buf)) {
            .whole => |text| text,
            .too_long, .err => continue,
        };
        if (!std.mem.eql(u8, std.mem.trimEnd(u8, name, "\n"), deck.config.touch.name)) continue;
        const node = try std.fmt.bufPrintSentinel(&path_buf, "/dev/input/event{d}", .{n}, 0);
        return .{ .fd = os.sys.open(node, .{ .ACCMODE = .RDONLY, .NONBLOCK = true }, 0) orelse return error.TestUnexpectedResult };
    }
    return error.TestUnexpectedResult;
}

pub fn close(self: *Step) void {
    os.sys.close(self.fd);
}

fn next(self: *Step) !touch.Report {
    // the runner may be busy with another machine's worth of work: this is how long a case
    // stands still for it, not a time anything is measured by
    const until = os.sys.monotonicNs() + 20 * std.time.ns_per_s;
    while (os.sys.monotonicNs() < until) {
        var events: [16]touch.Event = undefined;
        switch (os.sys.read(self.fd, std.mem.sliceAsBytes(&events))) {
            .bytes => |got| for (events[0 .. got.len / @sizeOf(touch.Event)]) |e| {
                if (self.decoder.feed(e)) |report| return report;
            },
            .err => far.sleepMs(1),
        }
    }
    return error.TheRunnerDidNotCatchUp;
}

/// Returns when the runner has done all that was asked before this: a touch asked for and
/// seen, then its release.
pub fn caughtUp(self: *Step) !void {
    far.touch(2000, 2000, 300);
    while ((try self.next()) != .held) {}
    far.touchUp();
    while ((try self.next()) != .lifted) {}
}
