//! recovery-reboot: the machine restarted by the kernel with a word for what starts next.
//!
//!     recovery-reboot normal
//!     recovery-reboot secondary
//!
//! `secondary` has the boot ROM start the second of the loader's two copies at the next
//! start: the kernel's reboot-mode driver writes that word's value where the ROM reads it.
//! `normal` is a word the driver has no value for, and writes nothing. Either is a restart
//! by the kernel at once: what is written is put on its devices first, and nothing is
//! stopped. So it restarts only a machine that runs the recovery image with nothing but RAM
//! mounted (restart.zig, `allowed`).
//!
//! It says nothing. A restart does not come back. Status 2: the argument is not one of the
//! two words, alone. Status 1: the machine may not be restarted so, one of the kernel's
//! files could not be read whole, or the kernel refused. The form and the statuses are
//! published: docs/components/recovery/spec/README.md.
const std = @import("std");
const os = @import("os");
const restart = @import("recovery").restart;

/// The statuses it can end with.
const Exit = enum(u8) { not_restarted = 1, not_told = 2 };

/// The kernel's files it reads: its command line, the words its reboot-mode driver writes a
/// value for, and what is mounted.
const command_line_path = "/proc/cmdline";
const modes_path = "/sys/class/reboot-mode/syscon-reboot-mode/reboot_modes";
const mounts_path = "/proc/mounts";

/// The most one of those files may hold, and it must hold less: 8 KiB, the old project's
/// number (xzii recovery/reboot.zig). A file read in part is not judged.
const text_limit = 8192;

pub fn main(init: std.process.Init.Minimal) u8 {
    const vector = init.args.vector;
    const mode = restart.asked(if (vector.len == 0) vector else vector[1..]) orelse return @backingInt(Exit.not_told);
    var line: [text_limit - 1]u8 = undefined;
    var listed: [text_limit - 1]u8 = undefined;
    var mounted: [text_limit - 1]u8 = undefined;
    const command_line = text(command_line_path, &line) orelse return @backingInt(Exit.not_restarted);
    const modes = if (mode == .secondary) text(modes_path, &listed) orelse return @backingInt(Exit.not_restarted) else null;
    const mounts = text(mounts_path, &mounted) orelse return @backingInt(Exit.not_restarted);
    if (!restart.allowed(mode, command_line, modes, mounts)) return @backingInt(Exit.not_restarted);
    os.sys.writeOut();
    _ = os.power.restartNamed(@tagName(mode));
    // it came back: the machine is still running
    return @backingInt(Exit.not_restarted);
}

/// The whole of the file at `path`, or null when it cannot be read or does not fit.
fn text(path: [*:0]const u8, buf: []u8) ?[]const u8 {
    return switch (os.sys.readFile(path, buf)) {
        .whole => |whole| whole,
        .too_long, .err => null,
    };
}
