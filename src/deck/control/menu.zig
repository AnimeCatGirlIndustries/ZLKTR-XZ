//! The settings menu's content, the program's: its tabs and their names, each tab's rows,
//! and what a press on a row acts on (docs/components/deck/spec/screen.md, "The settings
//! menu"). Where a tab or a row is and which was pressed is Core's (`scene.targets`,
//! `ui`); what each row says is `threads/screen_model.zig`'s.
const std = @import("std");
const config = @import("config");
const mixer_frame = @import("devices").links.mixer_frame;

/// The menu's tabs, left to right.
pub const Tab = enum(u8) { deck, mixer, system, info, network };

comptime {
    // the screen lays out as many tabs as the menu has
    std.debug.assert(std.enums.values(Tab).len == config.screen.menu_tabs);
}

/// Each tab's name, as its cell says it, in `Tab`'s order.
pub const tab_names = [_][]const u8{ "DECK", "MIXER", "SYSTEM", "INFO", "NETWORK" };

comptime {
    std.debug.assert(tab_names.len == std.enums.values(Tab).len);
    for (tab_names, std.enums.values(Tab)) |said, tab| std.debug.assert(std.ascii.eqlIgnoreCase(said, @tagName(tab)));
}

/// The menu while it is shown: the tab, and how many rows it is scrolled from the top. Said
/// from the interface's model for the scene to draw.
pub const Menu = struct { tab: Tab, scroll: u16 = 0 };

/// INFO's rows, top to bottom: a heading before each group.
pub const InfoRow = enum(u8) {
    versions,
    build,
    kernel,
    loader,
    hardware,
    link_erp,
    link_mixer,
    link_jog_l,
    link_jog_r,
    sound,
    display,
    touch,
    usb_1,
    usb_2,
    temperature,
    network,
    ethernet,
    address,
    peer,
};

/// MIXER's rows, top to bottom: the mixer's settings in their fields' order, one for the
/// machine, each a row a touch steps to its next value.
pub const MixerRow = std.meta.FieldEnum(mixer_frame.Settings);

/// DECK's rows, top to bottom, each a setting one for the machine: the jogs' displays' mode, and
/// whether a jog's ring blinks while its track runs out.
pub const DeckRow = enum(u8) { jog_display, end_warning };

/// SYSTEM's rows, top to bottom.
pub const SystemRow = enum(u8) { pair };

pub const NetworkRow = enum(u8) { client, server, endpoint, port, files };

/// A tab's rows.
pub fn rows(t: Tab) u8 {
    return switch (t) {
        .mixer => std.enums.values(MixerRow).len,
        .deck => std.enums.values(DeckRow).len,
        .system => std.enums.values(SystemRow).len,
        .info => std.enums.values(InfoRow).len,
        .network => std.enums.values(NetworkRow).len,
    };
}

/// What a press on a row of the menu acts on: each of DECK's rows, SYSTEM's PAIR row,
/// NETWORK's FILES row, and each of MIXER's rows.
const MenuPart = union(enum) { pair, jog_display, end_warning, files, mixer: MixerRow };

/// What a press on row `n` of the tab `t` acts on: none on a row that does nothing.
pub fn partOf(t: Tab, n: u8) ?MenuPart {
    if (n >= rows(t)) return null;
    return switch (t) {
        .deck => switch (@as(DeckRow, @fromBackingInt(@intCast(n)))) {
            .jog_display => .jog_display,
            .end_warning => .end_warning,
        },
        .system => switch (@as(SystemRow, @fromBackingInt(@intCast(n)))) {
            .pair => .pair,
        },
        .network => if (@as(NetworkRow, @fromBackingInt(@intCast(n))) == .files) .files else null,
        .mixer => .{ .mixer = @fromBackingInt(@intCast(n)) },
        .info => null,
    };
}

const testing = std.testing;

test "SYSTEM's PAIR row is its tab's first; DECK's and MIXER's each its row; NETWORK's FILES alone of its rows; INFO's none" {
    try testing.expectEqual(@as(?MenuPart, .pair), partOf(.system, 0));
    try testing.expectEqual(@as(?MenuPart, null), partOf(.system, 1));
    try testing.expectEqual(@as(?MenuPart, null), partOf(.info, 0));
    try testing.expectEqual(@as(?MenuPart, .{ .mixer = .channel_fader_curve }), partOf(.mixer, 0));
    const last: u8 = @backingInt(MixerRow.peak_limiter);
    try testing.expectEqual(@as(?MenuPart, .{ .mixer = .peak_limiter }), partOf(.mixer, last));
    try testing.expectEqual(@as(?MenuPart, null), partOf(.mixer, last + 1));
    try testing.expectEqual(@as(?MenuPart, .jog_display), partOf(.deck, 0));
    try testing.expectEqual(@as(?MenuPart, .end_warning), partOf(.deck, 1));
    try testing.expectEqual(@as(?MenuPart, null), partOf(.deck, 2));
    try testing.expectEqual(@as(?MenuPart, .files), partOf(.network, @backingInt(NetworkRow.files)));
    try testing.expectEqual(@as(?MenuPart, null), partOf(.network, 0));
}
