//! The end of a run: the machine turned off, or restarted.
const std = @import("std");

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

/// Ask the kernel to restart the machine with a word for what starts next: the kernel's
/// reboot-mode driver, where the machine's tree has one, writes that word's value where the
/// boot ROM or the loader reads it, and a word the tree does not name writes nothing. It
/// does not come back when the machine restarts; when it does come back, the error is why
/// it did not.
pub fn restartNamed(word: [*:0]const u8) linux.E {
    return linux.errno(linux.reboot(.MAGIC1, .MAGIC2, .RESTART2, word));
}

/// Whether a kernel is loaded for a kexec (`/sys/kernel/kexec_loaded` reads 1): what a
/// controller's `kexec -l` leaves before it asks for a restart.
pub fn kexecLoaded() bool {
    const fd = linux.open("/sys/kernel/kexec_loaded", .{ .ACCMODE = .RDONLY }, 0);
    if (linux.errno(fd) != .SUCCESS) return false;
    defer _ = linux.close(@intCast(fd));
    var one: [1]u8 = undefined;
    const n = linux.read(@intCast(fd), &one, 1);
    return linux.errno(n) == .SUCCESS and n == 1 and one[0] == '1';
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
/// the power switch on, the power-off ends in the power controller's standby.
pub fn askPowerOff(pid: u32) linux.E {
    return linux.errno(linux.kill(@intCast(pid), .USR2));
}
