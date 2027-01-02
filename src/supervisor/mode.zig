//! What a restart is for, as a word the kernel keeps through the reset for the loader to read
//! (xz-linux's kernel spec, "The restart words"): which of the loader's two copies starts, and
//! what it starts. Pure: a file's text in, a mode out.
const std = @import("std");
const os = @import("os");

pub const Mode = enum {
    /// The player, by the loader's first copy; into a kernel loaded for a kexec when there is one.
    normal,
    /// The maintenance program.
    maintenance,
    /// The update under way, to go on.
    update,
    /// The maintenance program, because the player would not stay up. The supervisor's own: no
    /// file asks for it.
    failed,
    /// As `normal`, `maintenance` and `update`, by the loader's second copy.
    secondary,
    @"secondary-maintenance",
    @"secondary-update",

    pub fn word(mode: Mode) [:0]const u8 {
        return @tagName(mode);
    }
};

/// The mode a file's text names: one of the words, white space about it. Null for any other,
/// and for the supervisor's own.
pub fn named(text: []const u8) ?Mode {
    const mode = std.meta.stringToEnum(Mode, std.mem.trim(u8, text, " \t\n")) orelse return null;
    return if (mode == .failed) null else mode;
}

/// Whether a player given up may restart into the maintenance program, by the command line and
/// the kernel's list of words. Not when this start was such a restart already: the loader came
/// back to the player for want of a maintenance program, and would go round without end. Nor
/// where the loader (it names its copy on the line when it reads the words) or the kernel has no
/// such word: the restart would start the failing player again.
pub fn mayFail(line: []const u8, list: []const u8) bool {
    if (os.cmdline.value(line, "zlktr.copy") == null) return false;
    if (os.cmdline.value(line, "zlktr.start")) |word| if (std.mem.eql(u8, word, Mode.failed.word())) return false;
    return known(.failed, list);
}

/// What the restart at the stop's end is for: what its asker wrote (`asked`; `normal` with no
/// word), and with no more than that after the program was given up, the maintenance program.
pub fn ofRestart(given_up: bool, asked: Mode) Mode {
    return if (given_up and asked == .normal) .failed else asked;
}

/// Whether the kernel writes a value for this mode, by its list of the words it knows
/// (`reboot_modes`: words between white space, a byte 0 after the last).
pub fn known(mode: Mode, list: []const u8) bool {
    var words = std.mem.tokenizeAny(u8, list, " \t\n\x00");
    while (words.next()) |one| if (std.mem.eql(u8, one, mode.word())) return true;
    return false;
}

const testing = std.testing;

test "a mode is one of the words and nothing else" {
    try testing.expectEqual(@as(?Mode, .maintenance), named("maintenance\n"));
    try testing.expectEqual(@as(?Mode, .@"secondary-update"), named("secondary-update"));
    for ([_][]const u8{ "", "\n", "Maintenance", "maintenance now", "secondary maintenance", "reboot", "failed" }) |text| try testing.expectEqual(@as(?Mode, null), named(text));
}

test "a mode is known by its whole word in the kernel's list" {
    try testing.expect(known(.secondary, "secondary\n\x00"));
    try testing.expect(!known(.maintenance, "secondary\n\x00"));
    try testing.expect(!known(.maintenance, "normal secondary-maintenance\n"));
    try testing.expect(known(.maintenance, "normal maintenance update failed secondary\n\x00"));
    try testing.expect(!known(.normal, ""));
}

test "a restart is for its asker's mode, and for maintenance when the program was given up and nobody asked for more" {
    for (std.enums.values(Mode)) |asked| try testing.expectEqual(asked, ofRestart(false, asked));
    try testing.expectEqual(Mode.failed, ofRestart(true, .normal));
    try testing.expectEqual(Mode.update, ofRestart(true, .update));
    try testing.expectEqual(Mode.secondary, ofRestart(true, .secondary));
}

test "a player given up may restart into maintenance once, where the loader and the kernel have the word" {
    const words = "normal maintenance update failed\n\x00";
    try testing.expect(mayFail("console=ttymxc0 zlktr.copy=1", words));
    try testing.expect(mayFail("zlktr.copy=1 zlktr.start=maintenance", words));
    try testing.expect(!mayFail("zlktr.copy=1 zlktr.start=failed", words));
    try testing.expect(!mayFail("console=ttymxc0", words));
    try testing.expect(!mayFail("zlktr.copy=1", "secondary\n\x00"));
}
