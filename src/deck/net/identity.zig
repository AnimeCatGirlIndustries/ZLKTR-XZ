//! The deck's uid, from the unit's identity as the supervisor records it at the start
//! (`src/supervisor/identity.zig`, `record`: a line `mac` and a line `serial`, or one line
//! `missing <why>`), by zlktr-core's rule for a controller's uid (`ids.controllerUid`; its
//! docs/spec/units.md): from the address alone. The record's serial is not read. The
//! address never leaves this file; the uid does.
const std = @import("std");
const os = @import("os");
const core = @import("zlktr_core");

pub const Uid = core.ids.Uid;

/// What the record gives: the uid, or why there is none, in the record's own words.
pub const Identity = union(enum) {
    uid: Uid,
    missing: []const u8,
};

/// The uid of the record's text. A record that is not the supervisor's form has no uid,
/// and says so.
pub fn of(record: []const u8) Identity {
    var mac: ?[6]u8 = null;
    var lines = std.mem.splitScalar(u8, record, '\n');
    while (lines.next()) |line| {
        if (std.mem.startsWith(u8, line, "missing ")) return .{ .missing = line["missing ".len..] };
        if (std.mem.startsWith(u8, line, "mac ")) mac = os.identity.parseMac(line["mac ".len..]) orelse return .{ .missing = "unreadable" };
    }
    const m = mac orelse return .{ .missing = "unreadable" };
    return .{ .uid = core.ids.controllerUid(&m) };
}

const testing = std.testing;

test "a record's address gives core's uid for it, whatever its serial; a record that says what is missing, or has no address, gives none" {
    // an address and a serial made for the test, written as the supervisor writes them
    const made: [6]u8 = .{ 0x02, 0x00, 0x5e, 0x10, 0x20, 0x30 };
    const uid: Identity = .{ .uid = core.ids.controllerUid(&made) };
    try testing.expectEqual(uid, of("mac 02:00:5e:10:20:30\nserial TEST00000001\n"));
    // the serial is not read: another, or none, is the same device
    try testing.expectEqual(uid, of("mac 02:00:5e:10:20:30\nserial TEST00000002\n"));
    try testing.expectEqual(uid, of("mac 02:00:5e:10:20:30\n"));
    try testing.expectEqualStrings("no-environment", of("missing no-environment\n").missing);
    try testing.expectEqualStrings("unreadable", of("mac 02:00:5e:10:20\nserial X\n").missing);
    try testing.expectEqualStrings("unreadable", of("serial X\n").missing);
    try testing.expectEqualStrings("unreadable", of("").missing);
}
