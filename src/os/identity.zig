//! The unit's identity record: the supervisor writes it at the start, from the loader's
//! environment, and the deck program reads it. Two lines, `mac` and `serial`, or the one
//! line `missing <why>` when the environment holds no identity.
const std = @import("std");

pub const record_path = "/run/deck.identity";

/// An Ethernet address as the loader, the kernel's sysfs and the record write it: six
/// hexadecimal pairs between colons, `02:12:34:ab:cd:ef`. Null for any other text.
pub fn parseMac(text: []const u8) ?[6]u8 {
    if (text.len != 17) return null;
    var mac: [6]u8 = undefined;
    for (&mac, 0..) |*byte, i| {
        if (i > 0 and text[i * 3 - 1] != ':') return null;
        byte.* = std.fmt.parseInt(u8, text[i * 3 ..][0..2], 16) catch return null;
    }
    return mac;
}

const testing = std.testing;

test "an address is six hexadecimal pairs between colons, either case; anything else is none" {
    try testing.expectEqual([6]u8{ 0x02, 0x12, 0x34, 0xab, 0xcd, 0xef }, parseMac("02:12:34:AB:cd:Ef").?);
    for ([_][]const u8{ "02:12:34:ab:cd", "02-12-34-ab-cd-ef", "02:12:34:ab:cd:eg", "", "02:12:34:ab:cd:ef\n" }) |bad| {
        try testing.expectEqual(@as(?[6]u8, null), parseMac(bad));
    }
}
