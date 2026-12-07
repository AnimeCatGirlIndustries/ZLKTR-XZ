//! The kernel's command line: read once from /proc/cmdline, then asked whether it has a word
//! and what a key's value is. The asking is pure, on the line's text.
const std = @import("std");
const sys = @import("sys.zig");

/// The longest line read: more than the kernel keeps of one (`COMMAND_LINE_SIZE`, 1,024
/// bytes on ARM).
pub const line_max = 4096;

/// The line, read into `buf`; null when it cannot be read or does not fit.
pub fn read(buf: []u8) ?[]const u8 {
    return switch (sys.readFile("/proc/cmdline", buf)) {
        .whole => |text| text,
        .too_long, .err => null,
    };
}

/// The words of a line: what lies between spaces, tabs and line ends.
fn words(line: []const u8) std.mem.TokenIterator(u8, .any) {
    return std.mem.tokenizeAny(u8, line, " \t\n");
}

/// Whether `line` holds `word` as a whole word of its own: not as a part of another, and
/// not as a key with a value.
pub fn has(line: []const u8, word: []const u8) bool {
    var each = words(line);
    while (each.next()) |found| if (std.mem.eql(u8, found, word)) return true;
    return false;
}

/// The value of `key` on the line, written `key=value`; null when no word is the key with a
/// value, a bare word of that name among them.
pub fn value(line: []const u8, key: []const u8) ?[]const u8 {
    var each = words(line);
    while (each.next()) |found| {
        if (found.len > key.len and found[key.len] == '=' and std.mem.startsWith(u8, found, key)) return found[key.len + 1 ..];
    }
    return null;
}

const testing = std.testing;

test "a word counts only whole: not as a part of another, not as a key with a value" {
    try testing.expect(has("a recovery b", "recovery"));
    try testing.expect(has("recovery", "recovery"));
    try testing.expect(has("normal\tsecondary\n", "secondary"));
    try testing.expect(!has("norecovery recovery2 recovery=1", "recovery"));
    try testing.expect(!has("", "recovery"));
}

test "a key's value is read; a bare word and part of a key are not the key" {
    const line = "console=ttymxc0,115200 root=/dev/nfs isolcpus=3 nohz_full=3 irqaffinity=0-1 quiet\n";
    try testing.expectEqualStrings("3", value(line, "isolcpus").?);
    try testing.expectEqualStrings("0-1", value(line, "irqaffinity").?);
    try testing.expectEqualStrings("ttymxc0,115200", value(line, "console").?);
    try testing.expect(value(line, "quiet") == null);
    try testing.expect(value(line, "iso") == null);
    try testing.expectEqualStrings("", value("ip= quiet", "ip").?);
}
