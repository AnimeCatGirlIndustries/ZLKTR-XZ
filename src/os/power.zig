//! The end of a run: the machine turned off, or restarted.
const std = @import("std");

const sys = @import("sys.zig");

const linux = std.os.linux;

/// Ask the kernel to power the machine off. It does not come back when the machine goes;
/// when it does come back, the error is why the machine is still on.
pub fn powerOff() linux.E {
    return linux.errno(linux.reboot(.MAGIC1, .MAGIC2, .POWER_OFF, null));
}

/// Ask the kernel to restart the machine: the loader starts again. It does not come back
/// when the machine restarts; when it does come back, the error is why it did not.
pub fn restart() linux.E {
    return linux.errno(linux.reboot(.MAGIC1, .MAGIC2, .RESTART, null));
}

/// Ask the kernel to restart the machine with a word its reboot-mode driver keeps through the
/// reset for the loader. One the driver does not know leaves what it kept before. It does not
/// come back when the machine restarts; when it does come back, the error is why it did not.
pub fn restartWith(word: [:0]const u8) linux.E {
    return linux.errno(linux.reboot(.MAGIC1, .MAGIC2, .RESTART2, word.ptr));
}

/// The words the kernel's reboot-mode driver knows, in this text's buffer; empty with no such
/// driver.
pub fn restartWords(buf: []u8) []const u8 {
    return switch (sys.readFile("/sys/class/reboot-mode/syscon-reboot-mode/reboot_modes", buf)) {
        .whole => |text| text,
        else => "",
    };
}

/// Whether a kernel is loaded for a kexec (`/sys/kernel/kexec_loaded` reads 1): what a
/// controller's `kexec -l` leaves before it asks for a restart.
pub fn kexecLoaded() bool {
    var one: [2]u8 = undefined;
    return switch (sys.readFile("/sys/kernel/kexec_loaded", &one)) {
        .whole => |text| std.mem.startsWith(u8, text, "1"),
        else => false,
    };
}

/// Ask the kernel to start the kernel loaded for a kexec, in place of a restart: the loader
/// is not run. It does not come back when the new kernel starts; when it does come back, the
/// error is why it did not.
pub fn kexec() linux.E {
    return linux.errno(linux.reboot(.MAGIC1, .MAGIC2, .KEXEC, null));
}

/// The supervisor of a machine whose init it is.
pub const supervisor_pid: u32 = 1;

/// Ask the supervisor `pid` for the machine's power-off after its orderly stop: SIGUSR2, as
/// busybox's `poweroff` sends init. The kernel's error: SUCCESS when it was sent. Asked with
/// the power switch on, the power-off ends in the erp controller's standby.
pub fn askPowerOff(pid: u32) linux.E {
    return linux.errno(linux.kill(@intCast(pid), .USR2));
}
