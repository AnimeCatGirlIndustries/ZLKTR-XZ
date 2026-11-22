//! A file system put in its place in the tree.
const std = @import("std");

const linux = std.os.linux;

/// Mount `source`, a file system of type `fstype`, on the directory `target`, with the
/// type's own `options` when there are any. The kernel's error: SUCCESS when it is mounted.
pub fn mount(source: [*:0]const u8, target: [*:0]const u8, fstype: [*:0]const u8, options: ?[*:0]const u8) linux.E {
    return linux.errno(linux.mount(source, target, fstype, 0, @intFromPtr(options)));
}
