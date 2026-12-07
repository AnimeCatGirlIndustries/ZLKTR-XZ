//! A 32-bit word one thread sleeps on until another changes it: how a thread waits for
//! another without spinning, which a thread at a real-time priority is never waited for by.
const std = @import("std");
const sys = @import("sys.zig");

const linux = std.os.linux;

/// Sleep while `word` holds `expected`, at most `limit_ns`. Returns at a wake, at the limit,
/// or at once when the word already holds something else: the caller reads the word again
/// and decides.
pub fn wait(word: *const std.atomic.Value(u32), expected: u32, limit_ns: u64) void {
    const timeout = sys.timespec(linux.timespec, limit_ns);
    _ = linux.futex_4arg(&word.raw, .{ .cmd = .WAIT, .private = true }, expected, &timeout);
}

/// Sleep while `word` holds `expected`, until a `wake`: no time limit. A change of the word
/// before the call returns at once.
pub fn waitWoken(word: *const std.atomic.Value(u32), expected: u32) void {
    _ = linux.futex_4arg(&word.raw, .{ .cmd = .WAIT, .private = true }, expected, null);
}

/// Wake every thread sleeping on `word`.
pub fn wake(word: *const std.atomic.Value(u32)) void {
    _ = linux.futex_3arg(&word.raw, .{ .cmd = .WAKE, .private = true }, std.math.maxInt(i32));
}
