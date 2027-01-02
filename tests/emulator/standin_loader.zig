//! A stand-in for a loader that reads the restart words, for the starts on the emulator's
//! machine where the release's program is given up (zig build test-deck, the area restart): a
//! test fixture, never shipped. The emulator starts the kernel with no loader of ours, on the
//! line its device tree has, so this is the machine's first program: it puts in place of that
//! line what such a loader would give the release, the words of `/loader.words` after it and
//! the utility image's word (`dev`) left out, and becomes the supervisor, which reads the line
//! from /proc as ever.
const std = @import("std");
const os = @import("os");
const standin = @import("standin.zig");
const say = standin.say;

const linux = std.os.linux;

/// The words, in the root the build packs (zbuild/emulator.zig).
const words_path = "/loader.words";
const line_path = "/loader.line";
const supervisor = "/sbin/supervisor";

pub fn main() u8 {
    os.mount.makeDirs("/proc");
    if (os.mount.mount("proc", "/proc", "proc", .{}, null) != .SUCCESS) return failed("could not mount /proc");
    var given: [os.cmdline.line_max]u8 = undefined;
    const line = os.cmdline.read(&given) orelse return failed("could not read the kernel's line");
    var wanted: [256]u8 = undefined;
    const words = switch (os.sys.readFile(words_path, &wanted)) {
        .whole => |text| std.mem.trim(u8, text, " \n"),
        else => return failed("could not read the loader's words"),
    };
    var text: [os.cmdline.line_max + wanted.len]u8 = undefined;
    var w: std.Io.Writer = .fixed(&text);
    var each = std.mem.tokenizeAny(u8, line, " \n");
    while (each.next()) |word| if (!std.mem.eql(u8, word, "dev")) w.print("{s} ", .{word}) catch unreachable;
    w.print("{s}\n", .{words}) catch unreachable;
    const fd = os.sys.open(line_path, .{ .ACCMODE = .WRONLY, .CREAT = true, .TRUNC = true }, 0o444) orelse return failed("could not make the line");
    const whole = switch (os.sys.write(fd, w.buffered())) {
        .wrote => |n| n == w.buffered().len,
        .err => false,
    };
    os.sys.close(fd);
    // the supervisor's own mount of /proc is then refused, the same file system standing there,
    // and the line stays in its place
    if (!whole or os.sys.failed(linux.mount(line_path, "/proc/cmdline", null, linux.MS.BIND, 0))) return failed("could not put the line in its place");
    say("the loader's words are on the line");
    const argv = [_:null]?[*:0]const u8{supervisor};
    const envp = [_:null]?[*:0]const u8{};
    _ = linux.execve(supervisor, &argv, &envp);
    return failed("could not become the supervisor");
}

fn failed(comptime what: []const u8) u8 {
    say(what);
    return 1;
}
