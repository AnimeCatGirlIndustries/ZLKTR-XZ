//! The kernel's input devices. What a node is (`/dev/input/eventN`) is read from what the
//! kernel says of its device: the name its driver gives it
//! (`/sys/class/input/eventN/device/name`), the relative axes it has or its keys. The kernel
//! numbers the devices in the order their drivers come up, so the number is not the caller's
//! to know. With them: an event's layout and the codes read from it, a node's clock, and the
//! levels of its keys, its buttons and its absolute axes.
const std = @import("std");
const sys = @import("sys.zig");
const ioctl = @import("ioctl.zig");

const linux = std.os.linux;

/// One input event as the kernel writes it on this machine: the time as two native words,
/// seconds and microseconds of the node's clock, then the type, the code and the value
/// (linux/input.h, `struct input_event`, whose time the kernel holds as two
/// `__kernel_ulong_t`).
pub const Event = extern struct {
    sec: usize,
    usec: usize,
    type: u16,
    code: u16,
    value: i32,

    /// The event's time in nanoseconds of the node's clock.
    pub fn ns(e: Event) u64 {
        return @as(u64, e.sec) * std.time.ns_per_s + @as(u64, e.usec) * std.time.ns_per_us;
    }
};

// The codes below are the kernel's, by its names and numbers (linux/input-event-codes.h).

/// An event's type: a mark between the other events.
pub const EV_SYN: u16 = 0x00;
/// An event's type: a key or a button, its value 1 down, 0 up, 2 held and repeating.
pub const EV_KEY: u16 = 0x01;
/// An event's type: a relative axis, its value the counts moved.
pub const EV_REL: u16 = 0x02;
/// An event's type: an absolute axis, its value where the axis stands.
pub const EV_ABS: u16 = 0x03;

/// An `EV_SYN` code: the events since the last one are one report.
pub const SYN_REPORT: u16 = 0;
/// An `EV_SYN` code: this open's queue ran over and events were dropped. The reader passes
/// over the events up to and including the next `SYN_REPORT` and asks the node how it stands
/// (the kernel's Documentation/input/event-codes.rst).
pub const SYN_DROPPED: u16 = 3;

/// An `EV_REL` code: motion across, in the device's counts.
pub const REL_X: u16 = 0x00;
/// An `EV_REL` code: motion up and down, in the device's counts.
pub const REL_Y: u16 = 0x01;
/// An `EV_REL` code: the wheel, in notches.
pub const REL_WHEEL: u16 = 0x08;
/// An `EV_REL` code: the wheel again, in 120ths of a notch. The HID driver reports a turn by
/// both codes in one report (drivers/hid/hid-input.c, `hidinput_handle_scroll`).
pub const REL_WHEEL_HI_RES: u16 = 0x0b;
/// The relative axes' codes, how many: `REL_CNT`, in bits of a node's axes.
const REL_CNT = 0x10;

/// An `EV_ABS` code: the place across.
pub const ABS_X: u16 = 0x00;
/// An `EV_ABS` code: the place up and down.
pub const ABS_Y: u16 = 0x01;
/// An `EV_ABS` code: how hard a touch presses.
pub const ABS_PRESSURE: u16 = 0x18;

/// An `EV_KEY` code: a pointing device's left button.
pub const BTN_LEFT: u16 = 0x110;
/// An `EV_KEY` code: its right button.
pub const BTN_RIGHT: u16 = 0x111;
/// An `EV_KEY` code: its middle button.
pub const BTN_MIDDLE: u16 = 0x112;
/// An `EV_KEY` code: a touch screen touched.
pub const BTN_TOUCH: u16 = 0x14a;
/// The keys' and buttons' codes, how many: `KEY_CNT`, in bits of a node's levels.
const KEY_CNT = 0x300;

/// The devices looked through, `event0` on: more than the machine has.
pub const looked_through = 32;

/// The longest name read.
const name_max = 96;

/// The input device named `name`, opened for reading without waiting; null when none has
/// the name, or the one that has does not open.
pub fn findByName(name: []const u8) ?i32 {
    for (0..looked_through) |n| {
        if (isNamed(@intCast(n), name)) return open(@intCast(n));
    }
    return null;
}

/// Whether node `n` (`eventN`) is of the input device named `name`: false when it is not
/// there. One file read.
pub fn isNamed(n: u32, name: []const u8) bool {
    var path: [64]u8 = undefined;
    var text: [name_max]u8 = undefined;
    const name_path = std.fmt.bufPrintSentinel(&path, "/sys/class/input/event{d}/device/name", .{n}, 0) catch unreachable;
    return switch (sys.readFile(name_path, &text)) {
        .whole => |found| std.mem.eql(u8, std.mem.trimEnd(u8, found, "\n"), name),
        .too_long, .err => false,
    };
}

/// The relative axes a node has, a bit an axis by its code (`REL_X`).
const Axes = std.bit_set.Static(REL_CNT);

/// Whether a node with these axes is a pointing device: it has relative X and relative Y.
/// The axes alone say it: the kernel clears the axes of a device registered without `EV_REL`
/// (drivers/input/input.c, `input_cleanse_bitmasks`).
pub fn isPointer(axes: Axes) bool {
    return axes.isSet(REL_X) and axes.isSet(REL_Y);
}

/// The longest text of a node's relative axes, in bytes: `REL_CNT` bits are one word of the
/// kernel's, at most 16 digits, and a line's end.
const rel_text_max = 24;

/// The relative axes node `n` (`eventN`) says it has
/// (`/sys/class/input/eventN/device/capabilities/rel`): none when the node is not there or
/// its file is not the kernel's form. One file read, into a buffer of `rel_text_max`.
pub fn relativeAxes(n: u32) Axes {
    var path: [64]u8 = undefined;
    var text: [rel_text_max]u8 = undefined;
    const rel = std.fmt.bufPrintSentinel(&path, "/sys/class/input/event{d}/device/capabilities/rel", .{n}, 0) catch unreachable;
    return switch (sys.readFile(rel, &text)) {
        .whole => |whole| parseBits(REL_CNT, whole, @bitSizeOf(usize)) orelse .empty,
        .too_long, .err => .empty,
    };
}

/// The longest text of a node's keys, in bytes: `KEY_CNT` bits are 24 words of 32 bits or 12
/// of 64, each its digits and a space or the line's end.
const key_text_max = 24 * 9;

/// The keys and buttons node `n` (`eventN`) says it has
/// (`/sys/class/input/eventN/device/capabilities/key`): none when the node is not there or
/// its file is not the kernel's form. One file read, into a buffer of `key_text_max`.
pub fn keysOf(n: u32) Keys {
    var path: [64]u8 = undefined;
    var text: [key_text_max]u8 = undefined;
    const has = std.fmt.bufPrintSentinel(&path, "/sys/class/input/event{d}/device/capabilities/key", .{n}, 0) catch unreachable;
    return switch (sys.readFile(has, &text)) {
        .whole => |whole| parseBits(KEY_CNT, whole, @bitSizeOf(usize)) orelse .empty,
        .too_long, .err => .empty,
    };
}

/// A capability file's text as a set of `count` bits. The kernel prints a bitmap as its
/// words in hexadecimal with no leading zeros, the most significant first and a space
/// between, the empty words before the first that is not left out, a lone `0` for a bitmap
/// with nothing in it, and a line's end (drivers/input/input.c, `input_print_bitmap`). A
/// word is an `unsigned long` as the program that reads is built, `word_bits` wide: 32 on
/// the deck. A bit past `count` is none of the set's. Null when the text is not that form.
fn parseBits(comptime count: usize, text: []const u8, word_bits: u16) ?std.bit_set.Static(count) {
    var set: std.bit_set.Static(count) = .empty;
    // from the text's end, where the word of the lowest bits is
    var words = std.mem.splitBackwardsScalar(u8, std.mem.trimEnd(u8, text, "\n"), ' ');
    var lowest: usize = 0;
    while (words.next()) |word| : (lowest += word_bits) {
        var bits = parseWord(word, word_bits) orelse return null;
        while (bits != 0) : (bits &= bits - 1) {
            const bit = lowest + @ctz(bits);
            if (bit < count) set.set(bit);
        }
    }
    return set;
}

/// One word of a bitmap's text: hexadecimal digits, at least one and no more than a word of
/// `word_bits` has. Null for anything else.
fn parseWord(word: []const u8, word_bits: u16) ?u64 {
    std.debug.assert(word_bits <= 64);
    if (word.len == 0 or word.len > word_bits / 4) return null;
    var bits: u64 = 0;
    for (word) |digit| bits = bits << 4 | (std.fmt.charToDigit(digit, 16) catch return null);
    return bits;
}

/// The number of the event node a device event names (`DEVNAME`, `input/eventN`); null
/// for any other name: an input device's own (`input/inputN`), a mouse or joystick node,
/// or a number past a `u32`.
pub fn nodeNumber(devname: []const u8) ?u32 {
    const prefix = "input/event";
    if (!std.mem.startsWith(u8, devname, prefix) or devname.len == prefix.len) return null;
    var n: u32 = 0;
    for (devname[prefix.len..]) |digit| {
        if (!std.ascii.isDigit(digit)) return null;
        n = std.math.add(u32, std.math.mul(u32, n, 10) catch return null, digit - '0') catch return null;
    }
    return n;
}

/// The most bytes of a node's path with the zero that ends it: `/dev/input/event`, the ten
/// digits of the greatest number, the zero.
pub const node_path_max = "/dev/input/event".len + 10 + 1;

/// The path of node `n` (`/dev/input/eventN`), written to `buf` and ended by a zero: the one
/// place it is formed.
pub fn nodePath(buf: *[node_path_max]u8, n: u32) [:0]const u8 {
    return std.fmt.bufPrintSentinel(buf, "/dev/input/event{d}", .{n}, 0) catch unreachable;
}

/// How a node is opened: for reading, and never to wait at a read.
pub const open_flags: linux.O = .{ .ACCMODE = .RDONLY, .NONBLOCK = true };

/// Node `n` (`/dev/input/eventN`) opened for reading without waiting at a read; null when
/// it does not open. The open itself can wait: the first open of a USB device's node sleeps
/// 50 ms in the kernel's HID driver (drivers/hid/usbhid/hid-core.c, `usbhid_open`).
pub fn open(n: u32) ?i32 {
    var path: [node_path_max]u8 = undefined;
    return sys.open(nodePath(&path, n), open_flags, 0);
}

/// `EVIOCSCLOCKID`, `_IOW('E', 0xa0, int)` (linux/input.h): 0x400445A0.
const set_clock_id = ioctl.number(.write, 'E', 0xa0, @sizeOf(c_int));

/// The events read from this open of a node are stamped, from now, on the monotonic clock
/// (`CLOCK_MONOTONIC`, 1: linux/time.h), the one `sys.monotonicNs` reads. False when the
/// kernel refuses.
pub fn setMonotonic(fd: i32) bool {
    const clock: c_int = @intCast(@backingInt(linux.CLOCK.MONOTONIC));
    return sys.ioctl(fd, set_clock_id, @intFromPtr(&clock)) == .SUCCESS;
}

/// A node's keys and buttons, a bit a code (`BTN_LEFT`), set while it is down: the kernel's
/// own bitmap of `KEY_CNT` bits, in words of the machine.
pub const Keys = std.bit_set.Array(usize, KEY_CNT);

/// `EVIOCGKEY(len)`, `_IOC(_IOC_READ, 'E', 0x18, len)` (linux/input.h), `len` the 96 bytes
/// of `Keys`: 0x80604518.
const get_keys = ioctl.number(.read, 'E', 0x18, @sizeOf(Keys));

/// The levels of a node's keys and buttons as they stand; null when the kernel refuses. As
/// it answers, the kernel takes the key events still unread off this open's queue
/// (drivers/input/evdev.c, `evdev_handle_get_val`): the levels given are after them.
pub fn keyLevels(fd: i32) ?Keys {
    var keys: Keys = .empty;
    return if (sys.ioctl(fd, get_keys, @intFromPtr(&keys)) == .SUCCESS) keys else null;
}

/// A node's absolute axis as `EVIOCGABS` gives it (linux/input.h, `struct input_absinfo`).
const AbsInfo = extern struct { value: i32, minimum: i32, maximum: i32, fuzz: i32, flat: i32, resolution: i32 };

/// `EVIOCGABS(axis)`, `_IOR('E', 0x40 + axis, struct input_absinfo)` (linux/input.h):
/// 0x80184540 for axis 0.
fn getAxis(axis: u16) u32 {
    return ioctl.number(.read, 'E', 0x40 + @as(u8, @intCast(axis)), @sizeOf(AbsInfo));
}

/// Where a node's absolute axis stands (`ABS_X`); null when the kernel refuses. Nothing is
/// taken off this open's queue.
pub fn axisLevel(fd: i32, axis: u16) ?i32 {
    var info: AbsInfo = undefined;
    return if (sys.ioctl(fd, getAxis(axis), @intFromPtr(&info)) == .SUCCESS) info.value else null;
}

const testing = std.testing;

test "an input event is the kernel's size on the host and on the deck, and its time is nanoseconds" {
    try testing.expectEqual(2 * @sizeOf(usize) + 8, @sizeOf(Event));
    const e: Event = .{ .sec = 12, .usec = 345_678, .type = EV_SYN, .code = SYN_REPORT, .value = 0 };
    try testing.expectEqual(@as(u64, 12_345_678_000), e.ns());
}

test "a device event's name is an event node's number, and no other name is one" {
    try testing.expectEqual(@as(?u32, 0), nodeNumber("input/event0"));
    try testing.expectEqual(@as(?u32, 17), nodeNumber("input/event17"));
    // the input device itself, which has no node; the mouse interface's node; a block device
    try testing.expectEqual(@as(?u32, null), nodeNumber(""));
    try testing.expectEqual(@as(?u32, null), nodeNumber("input/input5"));
    try testing.expectEqual(@as(?u32, null), nodeNumber("input/mouse0"));
    try testing.expectEqual(@as(?u32, null), nodeNumber("sda1"));
    // no number, a sign, and one past 32 bits
    try testing.expectEqual(@as(?u32, null), nodeNumber("input/event"));
    try testing.expectEqual(@as(?u32, null), nodeNumber("input/event-1"));
    try testing.expectEqual(@as(?u32, null), nodeNumber("input/event1_0"));
    try testing.expectEqual(@as(?u32, 4294967295), nodeNumber("input/event4294967295"));
    try testing.expectEqual(@as(?u32, null), nodeNumber("input/event4294967296"));
}

test "a node's path is /dev/input/eventN, ended by a zero, and the greatest number fits" {
    var buf: [node_path_max]u8 = undefined;
    try testing.expectEqualStrings("/dev/input/event0", nodePath(&buf, 0));
    try testing.expectEqualStrings("/dev/input/event17", nodePath(&buf, 17));
    const longest = nodePath(&buf, std.math.maxInt(u32));
    try testing.expectEqualStrings("/dev/input/event4294967295", longest);
    try testing.expectEqual(node_path_max - 1, longest.len);
    try testing.expectEqual(@as(u8, 0), buf[longest.len]);
}

test "the three calls' numbers are the header's" {
    // EVIOCSCLOCKID: write, 4 bytes (an int), type 'E' (0x45), 0xa0
    try testing.expectEqual(@as(u32, 0x400445A0), set_clock_id);
    // EVIOCGKEY(96): read, 96 bytes (KEY_CNT's 768 bits), type 'E', 0x18
    try testing.expectEqual(@as(u32, 0x80604518), get_keys);
    try testing.expectEqual(96, @sizeOf(Keys));
    // EVIOCGABS(0) and of the pressure, 0x18: read, 24 bytes, type 'E', 0x40 and the axis
    try testing.expectEqual(@as(u32, 0x80184540), getAxis(ABS_X));
    try testing.expectEqual(@as(u32, 0x80184558), getAxis(ABS_PRESSURE));
}

fn axesOf(text: []const u8, word_bits: u16) !Axes {
    return parseBits(REL_CNT, text, word_bits) orelse error.NotTheKernelsForm;
}

test "a node with relative X and Y is a pointer, in the text of either word size; one with less is not" {
    for ([_]u16{ 32, 64 }) |word_bits| {
        // a pointer with a wheel: X, Y, the wheel and its finer count
        const wheeled = try axesOf("903\n", word_bits);
        try testing.expect(wheeled.isSet(REL_X) and wheeled.isSet(REL_Y) and wheeled.isSet(REL_WHEEL) and wheeled.isSet(REL_WHEEL_HI_RES));
        try testing.expectEqual(@as(usize, 4), wheeled.count());
        try testing.expect(isPointer(wheeled));
        // X and Y and nothing else
        try testing.expect(isPointer(try axesOf("3\n", word_bits)));
        // only X; only Y; X and a wheel
        try testing.expect(!isPointer(try axesOf("1\n", word_bits)));
        try testing.expect(!isPointer(try axesOf("2\n", word_bits)));
        try testing.expect(!isPointer(try axesOf("101\n", word_bits)));
        // a keyboard's, which has no relative axis: the kernel's lone 0
        try testing.expectEqual(@as(usize, 0), (try axesOf("0\n", word_bits)).count());
        try testing.expect(!isPointer(try axesOf("0\n", word_bits)));
    }
    try testing.expect(!isPointer(.empty));
}

test "a bitmap of several words is read the most significant first, by the word's size" {
    // a pointer's three buttons, codes 0x110 to 0x112, as its key capabilities: the ninth
    // word of 32 bits, the fifth of 64
    const narrow = parseBits(KEY_CNT, "70000 0 0 0 0 0 0 0 0\n", 32).?;
    const wide = parseBits(KEY_CNT, "70000 0 0 0 0\n", 64).?;
    for ([_]Keys{ narrow, wide }) |keys| {
        try testing.expectEqual(@as(usize, 3), keys.count());
        try testing.expect(keys.isSet(BTN_LEFT) and keys.isSet(BTN_RIGHT) and keys.isSet(BTN_MIDDLE));
    }
    // a word's top bit and the next word's lowest are one apart
    const across_narrow = parseBits(KEY_CNT, "1 80000000\n", 32).?;
    try testing.expect(across_narrow.isSet(31) and across_narrow.isSet(32));
    try testing.expectEqual(@as(usize, 2), across_narrow.count());
    const across_wide = parseBits(KEY_CNT, "1 8000000000000000\n", 64).?;
    try testing.expect(across_wide.isSet(63) and across_wide.isSet(64));
    try testing.expectEqual(@as(usize, 2), across_wide.count());
    // the same text by the other size is other bits: the size is the reader's to know
    try testing.expect(parseBits(KEY_CNT, "1 80000000\n", 64).?.isSet(64));
    // a bit past the set's count is none of its
    try testing.expectEqual(@as(usize, 1), parseBits(REL_CNT, "1 1\n", 32).?.count());
}

test "text that is not the kernel's form is no bitmap" {
    // nothing at all: the kernel writes at least a 0
    try testing.expect(parseBits(REL_CNT, "", 32) == null);
    try testing.expect(parseBits(REL_CNT, "\n", 32) == null);
    // no hexadecimal; two spaces; a word wider than the size
    try testing.expect(parseBits(REL_CNT, "3g\n", 32) == null);
    try testing.expect(parseBits(KEY_CNT, "1  0\n", 32) == null);
    try testing.expect(parseBits(KEY_CNT, "100000000\n", 32) == null);
    try testing.expect(parseBits(KEY_CNT, "100000000\n", 64).?.isSet(32));
}
