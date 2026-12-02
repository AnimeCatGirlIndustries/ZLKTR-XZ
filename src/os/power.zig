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
