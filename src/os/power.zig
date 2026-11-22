//! The end of a run: what is in memory written out, and the machine turned off.
const std = @import("std");

const linux = std.os.linux;

/// Have the kernel write out everything it holds for every file system.
pub fn sync() void {
    linux.sync();
}

/// Ask the kernel to power the machine off. It does not come back when the machine goes;
/// when it does come back, the error is why the machine is still on.
pub fn powerOff() linux.E {
    return linux.errno(linux.reboot(.MAGIC1, .MAGIC2, .POWER_OFF, null));
}
