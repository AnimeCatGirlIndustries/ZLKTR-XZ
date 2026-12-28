//! The emulator's acknowledgement (its docs/interface.md, "An acknowledgement between the guest
//! and its driver"): two words of the emulated machine by which a case waits for the test
//! runner. The case says its request with the next number, writes `asked` that number, and
//! waits until the runner has set `done` to it. One asker at a time, in the whole machine.
//!
//! The page is in a reserved part of the SoC's map, and what an access there does on a unit is
//! not known: it is mapped only where the device tree's model is the emulator's.
const std = @import("std");
const os = @import("os");

const model_path = "/proc/device-tree/model";
const emulator_model = "Pioneer DJ XDJ-XZ (QEMU xdj-xz)";
const page_at = 0x02301000;
const page_size = 4096;

/// How long a case waits to be acknowledged, on the machine's clock: a bound on a runner that
/// has gone, not a time anything is measured by.
const patience_ns = 60 * std.time.ns_per_s;

const Words = extern struct { asked: u32, done: u32 };

/// The page, once it is mapped: for the program's life.
var mapped: ?*volatile Words = null;

fn words() error{NoAcknowledgement}!*volatile Words {
    if (mapped) |w| return w;
    var buf: [64]u8 = undefined;
    const model = switch (os.sys.readFile(model_path, &buf)) {
        .whole => |text| std.mem.trimEnd(u8, text, "\x00"),
        .too_long, .err => "",
    };
    if (!std.mem.eql(u8, model, emulator_model)) {
        std.debug.print("not the emulator's machine, so no acknowledgement: its model is \"{s}\"\n", .{model});
        return error.NoAcknowledgement;
    }
    const fd = os.sys.open("/dev/mem", .{ .ACCMODE = .RDWR, .SYNC = true }, 0) orelse {
        std.debug.print("no /dev/mem to reach the acknowledgement by\n", .{});
        return error.NoAcknowledgement;
    };
    defer os.sys.close(fd);
    const page = os.sys.mapShared(fd, page_size, page_at) orelse {
        std.debug.print("the acknowledgement's page could not be mapped\n", .{});
        return error.NoAcknowledgement;
    };
    mapped = @ptrCast(@alignCast(page.ptr));
    return mapped.?;
}

/// The number the next request is to say.
pub fn next() error{NoAcknowledgement}!u32 {
    return (try words()).asked +% 1;
}

/// The request said with `number` is asked; returns when the runner has done it.
pub fn done(number: u32) error{ NoAcknowledgement, NotAcknowledged }!void {
    const w = try words();
    w.asked = number;
    if (w.asked != number) {
        std.debug.print("the emulator took no request {d}: it reads {d}\n", .{ number, w.asked });
        return error.NoAcknowledgement;
    }
    const until = os.sys.monotonicNs() + patience_ns;
    while (w.done < number) {
        if (os.sys.monotonicNs() > until) {
            std.debug.print("not acknowledged: asked {d}, done {d}\n", .{ number, w.done });
            return error.NotAcknowledged;
        }
        os.sys.sleepNs(std.time.ns_per_ms);
    }
}
