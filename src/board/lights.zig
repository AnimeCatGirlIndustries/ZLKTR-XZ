//! The twelve key lights on the SoC's own lines: the lights of the keys beside the display
//! and of the rotary selector. Each is on or off, with no level: a line through a transistor
//! to the light (docs/components/deck/spec/links.md, "Who drives which light"). Under this
//! program's kernel each is an LED device (xz-linux's tree, `gpio-leds`, active high, off at
//! the start), lit by a level other than 0 written to its `brightness`.
const std = @import("std");

/// A light, in the order of its line's number: 158 to 165, then 112, 114, 115 and 116.
pub const Line = enum(u4) {
    quantize,
    usb_2,
    usb_1,
    midi,
    rekordbox,
    browse,
    tag_list,
    info,
    menu,
    /// The rotary selector's light.
    selector,
    load_1,
    load_2,

    pub const count = std.enums.values(Line).len;

    /// The kernel's name for the light's device.
    pub fn device(line: Line) []const u8 {
        return switch (line) {
            .quantize => "xz:quantize",
            .usb_2 => "xz:usb2",
            .usb_1 => "xz:usb1",
            .midi => "xz:midi",
            .rekordbox => "xz:rekordbox",
            .browse => "xz:browse",
            .tag_list => "xz:taglist",
            .info => "xz:info",
            .menu => "xz:menu",
            .selector => "xz:enc-illumi",
            .load_1 => "xz:load1",
            .load_2 => "xz:load2",
        };
    }

    /// The file a level is written to, and read from: 0 dark, any other lit.
    pub fn path(line: Line) [:0]const u8 {
        return switch (line) {
            inline else => |l| "/sys/class/leds/" ++ comptime l.device() ++ "/brightness",
        };
    }
};

test "twelve lights, each a device of its own under the kernel's LED class" {
    try std.testing.expectEqual(12, Line.count);
    try std.testing.expectEqualStrings("/sys/class/leds/xz:quantize/brightness", Line.quantize.path());
    try std.testing.expectEqualStrings("/sys/class/leds/xz:enc-illumi/brightness", Line.selector.path());
    try std.testing.expectEqualStrings("/sys/class/leds/xz:taglist/brightness", Line.tag_list.path());
    for (std.enums.values(Line), 0..) |a, i| {
        for (std.enums.values(Line)[i + 1 ..]) |b| try std.testing.expect(!std.mem.eql(u8, a.device(), b.device()));
    }
}
