//! The kernel command line: checked once for the isolation the engine relies on.
const std = @import("std");

/// The value of `key` on the line: "" for a bare word, null when it is not there.
pub fn get(line: []const u8, key: []const u8) ?[]const u8 {
    var it = std.mem.tokenizeAny(u8, line, " \t\n");
    while (it.next()) |tok| {
        if (std.mem.eql(u8, tok, key)) return "";
        if (tok.len > key.len and tok[key.len] == '=' and std.mem.startsWith(u8, tok, key)) return tok[key.len + 1 ..];
    }
    return null;
}

/// Does a CPU list ("3", "2-3", "0,2-3") contain `cpu`?
fn lists(value: []const u8, cpu: u8) bool {
    var it = std.mem.splitScalar(u8, value, ',');
    while (it.next()) |part| {
        if (std.mem.cutScalar(u8, part, '-')) |range| {
            const a = std.fmt.parseInt(u8, range[0], 10) catch continue;
            const b = std.fmt.parseInt(u8, range[1], 10) catch continue;
            if (a <= cpu and cpu <= b) return true;
        } else if ((std.fmt.parseInt(u8, part, 10) catch continue) == cpu) return true;
    }
    return false;
}

/// What the line lacks. Warnings, not errors: the supervisor boots regardless and reports
/// what is missing.
pub const Missing = struct {
    isolcpus: bool,
    nohz_full: bool,
    irqaffinity: bool,
};

/// `audio_cpu` is the core the program's audio threads have to themselves.
pub fn check(line: []const u8, audio_cpu: u8) Missing {
    return .{
        .isolcpus = if (get(line, "isolcpus")) |v| !lists(v, audio_cpu) else true,
        .nohz_full = get(line, "nohz_full") == null,
        .irqaffinity = get(line, "irqaffinity") == null,
    };
}

const testing = std.testing;

test "a key's value is read, a bare word is there with no value, and part of a key is not the key" {
    const line = "console=ttymxc0,115200 root=/dev/nfs isolcpus=3 nohz_full=3 irqaffinity=0-1 quiet";
    try testing.expectEqualStrings("3", get(line, "isolcpus").?);
    try testing.expectEqualStrings("", get(line, "quiet").?);
    try testing.expect(get(line, "iso") == null);
}

test "a line that isolates the audio core lacks nothing; each thing it lacks is named" {
    const nothing: Missing = .{ .isolcpus = false, .nohz_full = false, .irqaffinity = false };
    try testing.expectEqual(nothing, check("console=ttymxc0,115200 isolcpus=3 nohz_full=3 irqaffinity=0-1", 3));
    try testing.expectEqual(nothing, check("isolcpus=2-3 nohz_full=3 irqaffinity=0-1", 3));
    // another core is not isolated by that line
    try testing.expectEqual(Missing{ .isolcpus = true, .nohz_full = false, .irqaffinity = false }, check("isolcpus=3 nohz_full=3 irqaffinity=0-1", 2));
    try testing.expectEqual(Missing{ .isolcpus = true, .nohz_full = true, .irqaffinity = true }, check("console=ttymxc0,115200", 3));
}
