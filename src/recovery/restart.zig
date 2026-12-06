//! What `recovery-reboot` decides, with nothing done: which restart it was asked for, and
//! whether this machine, as its kernel describes it, is one that may be restarted so. Pure:
//! the program (recovery_reboot.zig) reads the kernel's files and carries this out.
//!
//! The restart is the kernel's own, at once, with no stop of anything first: so it is made
//! only from the recovery image, which runs no deck program, and only while nothing but RAM
//! is mounted, so that no file system on a device is cut off in the middle of a write.
const std = @import("std");

/// The restart asked for, by the word the kernel is given with it (`@tagName`).
pub const Mode = enum {
    /// A restart with nothing chosen for it: the kernel's tree gives this word no value, so
    /// its reboot-mode driver writes nothing and the boot ROM's selector stays as it is.
    normal,
    /// The boot ROM starts the second of the loader's two copies: the kernel's reboot-mode
    /// driver writes this word's value where the ROM reads it.
    secondary,
};

/// The program's arguments after its own name: one of the two words, alone. Null for
/// anything else.
pub fn asked(args: []const [*:0]const u8) ?Mode {
    if (args.len != 1) return null;
    return std.meta.stringToEnum(Mode, std.mem.sliceTo(args[0], 0));
}

/// The word on the kernel's command line that says the machine runs the recovery image.
pub const recovery_word = "recovery";

/// Whether `text` holds `word` as a whole word of its own, between spaces, tabs or line
/// ends.
pub fn hasWord(text: []const u8, word: []const u8) bool {
    var words = std.mem.tokenizeAny(u8, text, " \t\n");
    while (words.next()) |found| if (std.mem.eql(u8, found, word)) return true;
    return false;
}

/// The kinds of file system that hold nothing on a device: the root in RAM and the
/// kernel's own (`pstore`'s records are in RAM the kernel reserves, ramoops).
pub const ram_kinds = [_][]const u8{ "rootfs", "ramfs", "tmpfs", "devtmpfs", "proc", "sysfs", "devpts", "cgroup2", "pstore", "debugfs", "tracefs", "configfs" };

/// Whether everything in the kernel's list of mounts (the text of /proc/mounts, whose third
/// field is the kind) is of a kind that holds nothing on a device. A line with fewer than
/// three fields is not one the kernel writes, and is no.
pub fn onlyRamMounted(mounts: []const u8) bool {
    var lines = std.mem.tokenizeScalar(u8, mounts, '\n');
    while (lines.next()) |line| {
        var fields = std.mem.tokenizeScalar(u8, line, ' ');
        _ = fields.next() orelse return false;
        _ = fields.next() orelse return false;
        const kind = fields.next() orelse return false;
        const in_ram = for (ram_kinds) |ram| {
            if (std.mem.eql(u8, kind, ram)) break true;
        } else false;
        if (!in_ram) return false;
    }
    return true;
}

/// Whether the machine may be restarted as `mode` asks: its command line has the recovery
/// image's word; for `secondary`, the kernel's reboot-mode driver lists that word among the
/// ones it writes (`modes`: the text of its `reboot_modes` file, null when it is not asked
/// for); and nothing but RAM is mounted.
pub fn allowed(mode: Mode, command_line: []const u8, modes: ?[]const u8, mounts: []const u8) bool {
    if (!hasWord(command_line, recovery_word)) return false;
    if (mode == .secondary and !hasWord(modes orelse "", @tagName(mode))) return false;
    return onlyRamMounted(mounts);
}

const testing = std.testing;

/// Made here: the mounts of a machine whose root is in RAM with the kernel's own file
/// systems on it, as the supervisor's recovery plan makes them.
const ram_mounts =
    \\rootfs / rootfs rw,size=506344k,nr_inodes=126586 0 0
    \\proc /proc proc rw,relatime 0 0
    \\sysfs /sys sysfs rw,relatime 0 0
    \\devtmpfs /dev devtmpfs rw,relatime,size=506344k,nr_inodes=126586,mode=755 0 0
    \\tmpfs /run tmpfs rw,nosuid,nodev,relatime,mode=755 0 0
    \\tmpfs /tmp tmpfs rw,relatime,size=32768k 0 0
    \\cgroup2 /sys/fs/cgroup cgroup2 rw,relatime 0 0
    \\pstore /sys/fs/pstore pstore rw,relatime 0 0
    \\devpts /dev/pts devpts rw,relatime,mode=600,ptmxmode=000 0 0
    \\debugfs /sys/kernel/debug debugfs rw,relatime 0 0
    \\
;

/// Made here: a recovery image's command line, with the word under test among the others.
const recovery_line = "console=ttymxc0,115200 earlycon loglevel=7 recovery rdinit=/init\n";

test "what is asked is one of the two words, alone" {
    try testing.expectEqual(@as(?Mode, .normal), asked(&.{"normal"}));
    try testing.expectEqual(@as(?Mode, .secondary), asked(&.{"secondary"}));
    try testing.expectEqual(@as(?Mode, null), asked(&.{}));
    try testing.expectEqual(@as(?Mode, null), asked(&.{"primary"}));
    try testing.expectEqual(@as(?Mode, null), asked(&.{"Normal"}));
    try testing.expectEqual(@as(?Mode, null), asked(&.{ "normal", "secondary" }));
    try testing.expectEqual(@as(?Mode, null), asked(&.{""}));
}

test "the word the kernel is given is the mode's own name" {
    try testing.expectEqualStrings("normal", @tagName(Mode.normal));
    try testing.expectEqualStrings("secondary", @tagName(Mode.secondary));
}

test "a word counts only whole: not as a part of another, not as a key with a value" {
    try testing.expect(hasWord("a recovery b", "recovery"));
    try testing.expect(hasWord("recovery", "recovery"));
    try testing.expect(hasWord("normal\tsecondary\n", "secondary"));
    try testing.expect(!hasWord("norecovery recovery2 recovery=1", "recovery"));
    try testing.expect(!hasWord("", "recovery"));
}

test "a machine with nothing but RAM mounted may be restarted; one with a volume of the flash, a stick or a line that is no mount may not" {
    try testing.expect(onlyRamMounted(ram_mounts));
    try testing.expect(onlyRamMounted(""));
    try testing.expect(!onlyRamMounted(ram_mounts ++ "ubi0:data /var/lib/data ubifs rw,nosuid,nodev,noexec 0 0\n"));
    try testing.expect(!onlyRamMounted("/dev/sda1 /run/stick/1 exfat rw 0 0\n" ++ ram_mounts));
    try testing.expect(!onlyRamMounted("rootfs /\n"));
}

test "a normal restart is allowed from the recovery image with only RAM mounted, whatever the reboot-mode driver lists" {
    try testing.expect(allowed(.normal, recovery_line, null, ram_mounts));
    // the same line without the word under test: another image
    try testing.expect(!allowed(.normal, "console=ttymxc0,115200 loglevel=7 dev rdinit=/init\n", null, ram_mounts));
    try testing.expect(!allowed(.normal, recovery_line, null, ram_mounts ++ "ubi0:config /var/lib/config ubifs rw 0 0\n"));
}

test "a restart into the second loader copy needs the kernel to list that word" {
    try testing.expect(allowed(.secondary, recovery_line, "secondary\n", ram_mounts));
    try testing.expect(allowed(.secondary, recovery_line, "normal secondary\n", ram_mounts));
    // a kernel whose tree names no such mode, and one with no reboot-mode driver at all
    try testing.expect(!allowed(.secondary, recovery_line, "normal\n", ram_mounts));
    try testing.expect(!allowed(.secondary, recovery_line, null, ram_mounts));
    try testing.expect(!allowed(.secondary, "console=ttymxc0,115200 dev\n", "secondary\n", ram_mounts));
}
