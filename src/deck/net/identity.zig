//! The deck's uid, from the unit's identity as the supervisor records it at the start
//! (`src/supervisor/identity.zig`, `record`: a line `mac` and a line `serial`, or one line
//! `missing <why>`), by zlktr-core's rule for a controller's uid (`ids.controllerUid`; its
//! docs/spec/units.md). The address and the serial never leave this file; the uid does.
const std = @import("std");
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
    var serial: ?[]const u8 = null;
    var lines = std.mem.splitScalar(u8, record, '\n');
    while (lines.next()) |line| {
        if (std.mem.startsWith(u8, line, "missing ")) return .{ .missing = line["missing ".len..] };
        if (std.mem.startsWith(u8, line, "mac ")) mac = address(line["mac ".len..]) orelse return .{ .missing = "unreadable" };
        if (std.mem.startsWith(u8, line, "serial ")) serial = line["serial ".len..];
    }
    const m = mac orelse return .{ .missing = "unreadable" };
    const s = serial orelse return .{ .missing = "unreadable" };
    return .{ .uid = core.ids.controllerUid(&m, s) catch return .{ .missing = "unreadable" } };
}

/// Six bytes written as `aa:bb:cc:dd:ee:ff`.
fn address(text: []const u8) ?[6]u8 {
    if (text.len != 17) return null;
    var out: [6]u8 = undefined;
    for (&out, 0..) |*b, i| {
        if (i > 0 and text[i * 3 - 1] != ':') return null;
        b.* = std.fmt.parseInt(u8, text[i * 3 ..][0..2], 16) catch return null;
    }
    return out;
}

const testing = std.testing;

test "a record's address and serial give core's uid for them; a record that says what is missing, or is not the form, gives none" {
    // an address and a serial made for the test, written as the supervisor writes them
    const made: [6]u8 = .{ 0x02, 0x00, 0x5e, 0x10, 0x20, 0x30 };
    const got = of("mac 02:00:5e:10:20:30\nserial TEST00000001\n");
    try testing.expectEqual(Identity{ .uid = try core.ids.controllerUid(&made, "TEST00000001") }, got);
    try testing.expectEqualStrings("no-environment", of("missing no-environment\n").missing);
    try testing.expectEqualStrings("unreadable", of("mac 02:00:5e:10:20\nserial X\n").missing);
    try testing.expectEqualStrings("unreadable", of("serial X\n").missing);
    try testing.expectEqualStrings("unreadable", of("").missing);
}
