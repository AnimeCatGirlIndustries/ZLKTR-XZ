//! What the settings menu's INFO tab says (docs/components/deck/spec/screen.md,
//! "The settings menu"): the versions, read once at the program's start, and the status,
//! gathered by the main thread at each beat from what the threads publish and a few small
//! reads of the kernel's files. The draw thread reads both and reads no file itself.
//!
//! Each value is made by a pure function from what was read, so that what a file's bytes
//! mean is tested here; the reads are the main thread's, beside each.
const std = @import("std");
const os = @import("os");
const board = @import("board");
const mdns = @import("zlktr_core").mdns;
const build_version = @import("build_version");
const engine = @import("../engine/root.zig");
const volume = @import("../disk/volume.zig");

const linux = std.os.linux;

/// A line of text held in place: what a version or an interface's name is.
pub const Text = struct {
    pub const max = 64;

    bytes: [max]u8 = undefined,
    len: u8 = 0,

    /// As much of `s` as fits.
    pub fn of(s: []const u8) Text {
        var t: Text = .{ .len = @intCast(@min(s.len, max)) };
        @memcpy(t.bytes[0..t.len], s[0..t.len]);
        return t;
    }

    pub fn slice(self: *const Text) []const u8 {
        return self.bytes[0..self.len];
    }
};

/// The program's, the kernel's and the boot loader's versions.
pub const Versions = struct {
    /// The commit the program was built from, and whether its tracked files had changes.
    build: Text,
    changed: bool,
    /// The commit of zlktr-core it was built with, `core.lock`'s.
    core: Text = .{},
    /// The kernel's release, as `uname` gives it.
    kernel: Text,
    /// U-Boot's, as it puts it in the tree it hands the kernel; null when it is not there.
    loader: ?Text,
    /// Which build of ours the loader is, as our board's fix-up puts it in the tree: the git
    /// tree hash of xz-uboot's loader sources, eight places, "-dirty" after it for a build from
    /// uncommitted sources, "unknown" for one made outside its build (xz-uboot, from its
    /// build 4422dbd0). Null when it is not there, as on a loader older than that build.
    loader_build: ?Text = null,
};

/// Where U-Boot puts its version: its standard fix-up of the tree's /chosen at boot (seen on
/// the unit's two loaders and the emulator's).
const loader_path = "/proc/device-tree/chosen/u-boot,version";

/// Where our board's fix-up puts the loader's build: xz-uboot's property, by the name the
/// loader writes from its build 36ecbea7. An older loader names it otherwise, and INFO then
/// shows no build of it.
const loader_build_path = "/proc/device-tree/chosen/zlktr,u-boot-build";

/// The versions, read: the build's from what it was compiled with, the kernel's from
/// `uname`, the loader's from the tree.
pub fn readVersions() Versions {
    var uts: linux.utsname = undefined;
    const named = !os.sys.failed(linux.uname(&uts));
    var buf: [Text.max]u8 = undefined;
    return .{
        .build = .of(build_version.commit),
        .changed = build_version.changed,
        .core = .of(build_version.core),
        .kernel = if (named) .of(std.mem.sliceTo(&uts.release, 0)) else .{},
        .loader = property(loader_path, &buf),
        .loader_build = property(loader_build_path, &buf),
    };
}

/// A string property of the tree the loader handed the kernel; null when it is not there.
fn property(path: [*:0]const u8, buf: *[Text.max]u8) ?Text {
    return switch (os.sys.readFile(path, buf)) {
        .whole => |bytes| loaderOf(bytes),
        .too_long, .err => null,
    };
}

/// A string from its property's bytes: ending in a NUL, which is not part of it. A trailing
/// space is (U-Boot's PLAIN_VERSION has one). Nothing is none.
pub fn loaderOf(bytes: []const u8) ?Text {
    const s = std.mem.sliceTo(bytes, 0);
    if (s.len == 0) return null;
    return .of(s);
}

/// A deck's sound, as its thread last said.
pub const Sound = struct {
    /// Null before the deck has published a report.
    phase: ?engine.report.Phase = null,
    underruns: u32 = 0,
};

/// The network's interface: the one the supervisor stood the network up on.
pub const Network = struct {
    name: Text,
    /// What the kernel says of its link: up, down, or another of its words.
    state: State,
    /// Its link's speed in Mb/s; null when the kernel has none to say (a link that is down).
    speed_mbps: ?u32,
    /// The deck's IPv4 address, as discovery announces it; null when it has none.
    address: ?[4]u8,

    pub const State = enum { up, down, other };
};

/// A deck's jog link as its thread reads it: replies in the last second, the times it has
/// opened the link (once at its start, again after the node went), and the replies the
/// driver dropped.
pub const JogLink = struct {
    replies: u32 = 0,
    /// Display frames the controls thread wrote it in the last second.
    drawn: u32 = 0,
    opens: u32 = 0,
    gaps: u32 = 0,
};

/// What INFO says of the hardware and the network, as of a beat.
pub const Status = struct {
    /// Each controller link's replies the controls thread read in the last second, by the
    /// board's table: the jogs' are not among them, since each deck reads its own.
    replies: [board.links.count]u32 = @splat(0),
    /// Whether the outputs are open, as the controls thread last confirmed.
    outputs_open: bool = false,
    /// Each deck's jog link, as its deck's thread counts it.
    jogs: [board.decks]JogLink = @splat(.{}),
    sound: [board.decks]Sound = @splat(.{}),
    /// The panel's refresh in microseconds, and its refreshes on which a frame was shown
    /// again; 0 before the draw thread has said.
    refresh_us: u32 = 0,
    repeated: u64 = 0,
    /// Whether the touch screen's device is open, as the controls thread last said.
    touch: bool = false,
    /// Each USB socket's drive.
    drives: [board.usb.sockets]volume.State = @splat(.absent),
    /// The SoC's temperature in thousandths of a degree; null when there is no thermal zone.
    temperature_mc: ?i32 = null,
    /// Null when no interface is run by the board's Ethernet drivers.
    network: ?Network = null,
};

/// A count's moves a second, from `last` to `now` over `elapsed_ns`: a count wraps. None
/// over no time.
pub fn perSecond(now: u32, last: u32, elapsed_ns: u64) u32 {
    if (elapsed_ns == 0) return 0;
    return std.math.lossyCast(u32, @as(u64, now -% last) * std.time.ns_per_s / elapsed_ns);
}

/// The SoC's first thermal zone: its temperature in thousandths of a degree, a number and a
/// line's end.
const temperature_path = "/sys/class/thermal/thermal_zone0/temp";

pub fn readTemperature() ?i32 {
    var buf: [16]u8 = undefined;
    return switch (os.sys.readFile(temperature_path, &buf)) {
        .whole => |bytes| numberOf(i32, bytes),
        .too_long, .err => null,
    };
}

/// A number the kernel writes in a file: its digits, perhaps a sign, and a line's end; null
/// for anything else.
pub fn numberOf(comptime T: type, bytes: []const u8) ?T {
    return std.fmt.parseInt(T, std.mem.trimEnd(u8, bytes, "\n"), 10) catch null;
}

/// What the kernel's word for an interface's link means (/sys/class/net/<name>/operstate).
pub fn stateOf(bytes: []const u8) Network.State {
    const word = std.mem.trimEnd(u8, bytes, "\n");
    if (std.mem.eql(u8, word, "up")) return .up;
    if (std.mem.eql(u8, word, "down")) return .down;
    return .other;
}

/// The network's interface as it stands: the first the board's Ethernet drivers run.
pub fn readNetwork() ?Network {
    var name_buf: [16:0]u8 = undefined;
    const name = for (board.ethernet_drivers) |driver| {
        if (os.net.runBy(driver, &name_buf)) |n| break n;
    } else return null;
    var path: [64]u8 = undefined;
    var buf: [16]u8 = undefined;
    const state_path = std.fmt.bufPrintSentinel(&path, "/sys/class/net/{s}/operstate", .{name}, 0) catch return null;
    const state: Network.State = switch (os.sys.readFile(state_path, &buf)) {
        .whole => |bytes| stateOf(bytes),
        .too_long, .err => .other,
    };
    // the kernel refuses to say the speed of a link that is down, or says -1
    const speed_path = std.fmt.bufPrintSentinel(&path, "/sys/class/net/{s}/speed", .{name}, 0) catch return null;
    const speed: ?u32 = switch (os.sys.readFile(speed_path, &buf)) {
        .whole => |bytes| numberOf(u32, bytes),
        .too_long, .err => null,
    };
    // the address discovery announces: the DHCP one while there is a lease, else the
    // link-local one (os.net.sourceTo)
    const address: ?[4]u8 = switch (os.net.sourceTo(mdns.group, mdns.port)) {
        .from => |source| source,
        .none, .failed => null,
    };
    return .{ .name = .of(name), .state = state, .speed_mbps = speed, .address = address };
}

const testing = std.testing;

test "a text holds as much as fits" {
    try testing.expectEqualStrings("6.6.0", Text.of("6.6.0").slice());
    const long: [100]u8 = @splat('x');
    try testing.expectEqual(@as(usize, Text.max), Text.of(&long).slice().len);
}

test "the loader's version is its property up to the NUL, its trailing space kept; nothing is none" {
    try testing.expectEqualStrings("2026.10-xdj-xz-dev ", loaderOf("2026.10-xdj-xz-dev \x00").?.slice());
    try testing.expectEqualStrings("2026.10", loaderOf("2026.10").?.slice());
    try testing.expectEqual(@as(?Text, null), loaderOf("\x00"));
    try testing.expectEqual(@as(?Text, null), loaderOf(""));
}

test "a link's replies a second, over the time since they were last read and across the count's wrap" {
    const ms = std.time.ns_per_ms;
    try testing.expectEqual(@as(u32, 500), perSecond(1_500, 1_000, 1_000 * ms));
    try testing.expectEqual(@as(u32, 1_000), perSecond(1_000, 500, 500 * ms));
    try testing.expectEqual(@as(u32, 20), perSecond(9, std.math.maxInt(u32) - 10, 1_000 * ms));
    try testing.expectEqual(@as(u32, 0), perSecond(7, 7, 1_000 * ms));
    // a count read two beats apart, the beat between missed: a second's worth, not two
    try testing.expectEqual(@as(u32, 500), perSecond(2_000, 1_000, 2_000 * ms));
    try testing.expectEqual(@as(u32, 0), perSecond(9, 1, 0));
}

test "a kernel's number: digits and a line's end, a sign; anything else is none" {
    try testing.expectEqual(@as(?i32, 48_250), numberOf(i32, "48250\n"));
    try testing.expectEqual(@as(?i32, -5_000), numberOf(i32, "-5000\n"));
    try testing.expectEqual(@as(?u32, 100), numberOf(u32, "100\n"));
    // a link that is down says -1 for its speed: no speed
    try testing.expectEqual(@as(?u32, null), numberOf(u32, "-1\n"));
    try testing.expectEqual(@as(?i32, null), numberOf(i32, "\n"));
    try testing.expectEqual(@as(?i32, null), numberOf(i32, "hot\n"));
}

test "an interface's link: up, down, or another of the kernel's words" {
    try testing.expectEqual(Network.State.up, stateOf("up\n"));
    try testing.expectEqual(Network.State.down, stateOf("down\n"));
    try testing.expectEqual(Network.State.other, stateOf("unknown\n"));
    try testing.expectEqual(Network.State.other, stateOf("dormant"));
}
