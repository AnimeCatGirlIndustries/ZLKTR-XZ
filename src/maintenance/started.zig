//! How this kernel came to run, by the words on its command line: the loader's `zlktr.source`
//! and `zlktr.start`. Pure. The spec: docs/components/maintenance/spec/README.md, "How the
//! program starts".
const std = @import("std");
const os = @import("os");

/// Where the kernel was taken from.
pub const Source = enum { @"nand-a", @"nand-b", tftp, kexec };

/// What the start is for; with no word it is the loader's own choice.
pub const Word = enum { update, maintenance, failed };

pub const Started = struct {
    /// Null where the line does not say, or says what is not known here.
    source: ?Source = null,
    word: ?Word = null,

    /// By the kernel's command line.
    pub fn of(line: []const u8) Started {
        return .{ .source = named(Source, line, "zlktr.source"), .word = named(Word, line, "zlktr.start") };
    }

    fn named(comptime T: type, line: []const u8, key: []const u8) ?T {
        return std.meta.stringToEnum(T, os.cmdline.value(line, key) orelse return null);
    }

    /// Why this menu is up and not the player, where the start says it.
    pub fn why(started: Started) ?enum { failed, not_started } {
        if (started.word) |word| return if (word == .failed) .failed else null;
        return if (started.source == .@"nand-b") .not_started else null;
    }
};

const testing = std.testing;

test "where the kernel came from and what the start is for, each by its word; another word is none" {
    const all: Started = .of("console=ttymxc3 recovery zlktr.source=nand-b zlktr.copy=1 zlktr.start=failed");
    try testing.expectEqual(Started{ .source = .@"nand-b", .word = .failed }, all);
    try testing.expectEqual(Started{}, Started.of("console=ttymxc3 recovery"));
    try testing.expectEqual(Started{}, Started.of("zlktr.source=usb zlktr.start=later"));
}

test "the player failed, or did not start; a start that was asked for says neither" {
    try testing.expectEqual(.failed, Started.of("zlktr.source=nand-b zlktr.start=failed").why().?);
    try testing.expectEqual(.not_started, Started.of("zlktr.source=nand-b").why().?);
    try testing.expect(Started.of("zlktr.source=nand-b zlktr.start=maintenance").why() == null);
    try testing.expect(Started.of("zlktr.source=tftp").why() == null);
    try testing.expect(Started.of("zlktr.source=kexec").why() == null);
}
