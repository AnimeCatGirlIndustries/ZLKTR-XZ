//! The settings menu's content, the program's: its tabs and their names, each tab's rows,
//! how far a tab scrolls, and what a touch on a row acts on (docs/components/deck/spec/
//! screen.md, "The settings menu"). Where a tab or a row is drawn is the screen's
//! (`scene.targets`); what each row says is `threads/screen_model.zig`'s.
const std = @import("std");
const config = @import("config");
const targets = @import("../screen.zig").scene.targets;

/// The menu's tabs, left to right.
pub const Tab = enum(u8) { deck, mixer, system, info, network };

comptime {
    // the screen lays out as many tabs as the menu has
    std.debug.assert(std.enums.values(Tab).len == config.screen.menu_tabs);
}

/// Each tab's name, as its cell says it, in `Tab`'s order.
pub const tab_names = [_][]const u8{ "DECK", "MIXER", "SYSTEM", "INFO", "NETWORK" };

/// The menu while it is open: the tab shown, and how many rows it is scrolled from the top.
/// The controller holds it and the scene draws it.
pub const Menu = struct { tab: Tab, scroll: u16 = 0 };

/// INFO's rows, top to bottom: a heading before each group.
pub const InfoRow = enum(u8) {
    versions,
    build,
    kernel,
    loader,
    hardware,
    link_power,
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

/// MIXER's rows, top to bottom: the mixer's seven settings, one for the machine, each a row
/// a touch steps to its next value (core's settings table, rows `mixer.*`).
pub const MixerRow = enum(u8) { channel_fader_curve, crossfader_curve, master_attenuator, booth_attenuator, eq_curve, master_eq, peak_limiter };

/// DECK's rows, top to bottom: the jogs' display's mode, one for the machine: a setting of
/// the menu's, SIMPLE by default.
pub const DeckRow = enum(u8) { jog_display };

/// SYSTEM's rows, top to bottom.
pub const SystemRow = enum(u8) { pair };

pub const NetworkRow = enum(u8) { client, server, endpoint, port, files };

/// A tab's rows.
pub fn rows(t: Tab) u16 {
    return switch (t) {
        .mixer => std.enums.values(MixerRow).len,
        .deck => std.enums.values(DeckRow).len,
        .system => std.enums.values(SystemRow).len,
        .info => std.enums.values(InfoRow).len,
        .network => std.enums.values(NetworkRow).len,
    };
}

/// The furthest a tab scrolls: its rows less those the screen shows at once.
pub fn scrollMost(t: Tab) u16 {
    return targets.scrollMost(rows(t));
}

/// A tab's place along the menu's top.
pub fn tabBox(t: Tab) targets.Box {
    return targets.tabBox(@backingInt(t));
}

/// The tab a touch at x, y on the open menu is on: none off them.
pub fn tabAt(x: i32, y: i32) ?Tab {
    const i = targets.tabAt(x, y) orelse return null;
    return @fromBackingInt(@intCast(i));
}

/// What a touch on the open menu's rows acts on: DECK's JOG DISPLAY row, SYSTEM's PAIR row,
/// NETWORK's FILES row, and each of MIXER's rows.
pub const MenuPart = union(enum) { pair, jog_display, files, mixer: MixerRow };

/// The row a touch at x, y on the open menu on `t` acts on: none off them, and none on a row
/// that does nothing. The rows a touch acts on are not scrolled: DECK's, MIXER's, SYSTEM's
/// and NETWORK's fit.
pub fn menuHit(t: Tab, x: i32, y: i32) ?MenuPart {
    const n = targets.rowAt(x, y) orelse return null;
    if (n >= rows(t)) return null;
    return switch (t) {
        .deck => switch (@as(DeckRow, @fromBackingInt(@intCast(n)))) {
            .jog_display => .jog_display,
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
const Box = targets.Box;

test "the five tabs along the menu's top, by name, none overlapping" {
    try testing.expectEqual(Box{ .x = 128, .y = 64, .w = 102, .h = 40 }, tabBox(.deck));
    try testing.expectEqual(Box{ .x = 238, .y = 64, .w = 102, .h = 40 }, tabBox(.mixer));
    try testing.expectEqual(Box{ .x = 348, .y = 64, .w = 102, .h = 40 }, tabBox(.system));
    try testing.expectEqual(Box{ .x = 458, .y = 64, .w = 102, .h = 40 }, tabBox(.info));
    try testing.expectEqual(Box{ .x = 568, .y = 64, .w = 102, .h = 40 }, tabBox(.network));
    try testing.expectEqual(std.enums.values(Tab).len, tab_names.len);
    try testing.expectEqualStrings("INFO", tab_names[@backingInt(Tab.info)]);
}

test "a touch on the open menu is on the tab it falls in; between tabs, under them, or off the menu, on none" {
    try testing.expectEqual(@as(?Tab, .deck), tabAt(128, 64));
    try testing.expectEqual(@as(?Tab, .info), tabAt(458 + 101, 64 + 39));
    try testing.expectEqual(@as(?Tab, .mixer), tabAt(300, 80));
    try testing.expectEqual(@as(?Tab, null), tabAt(234, 80));
    try testing.expectEqual(@as(?Tab, null), tabAt(300, 120));
    try testing.expectEqual(@as(?Tab, null), tabAt(60, 80));
}

test "INFO's nineteen rows scroll four; the tabs that fit, none" {
    try testing.expectEqual(@as(u16, 19), rows(.info));
    try testing.expectEqual(@as(u16, 4), scrollMost(.info));
    for ([_]Tab{ .deck, .mixer, .system, .network }) |t| try testing.expectEqual(@as(u16, 0), scrollMost(t));
    try testing.expectEqual(@as(u16, 1), rows(.system));
    try testing.expectEqual(@as(u16, 1), rows(.deck));
}

test "SYSTEM's PAIR row and DECK's JOG DISPLAY row are each its tab's first, touched; MIXER's each its row; INFO's none" {
    const pair = targets.rowBox(0);
    try testing.expectEqual(@as(?MenuPart, .pair), menuHit(.system, pair.x, pair.y));
    try testing.expectEqual(@as(?MenuPart, .pair), menuHit(.system, @as(i32, pair.x) + pair.w - 1, @as(i32, pair.y) + pair.h - 1));
    try testing.expectEqual(@as(?MenuPart, null), menuHit(.system, pair.x, @as(i32, pair.y) + pair.h));
    try testing.expectEqual(@as(?MenuPart, null), menuHit(.info, pair.x, pair.y));
    // MIXER's first row is where PAIR is on SYSTEM; its last, six rows down
    try testing.expectEqual(@as(?MenuPart, .{ .mixer = .channel_fader_curve }), menuHit(.mixer, pair.x, pair.y));
    const last = targets.rowBox(@backingInt(MixerRow.peak_limiter));
    try testing.expectEqual(@as(?MenuPart, .{ .mixer = .peak_limiter }), menuHit(.mixer, last.x, last.y));
    try testing.expectEqual(@as(?MenuPart, null), menuHit(.mixer, last.x, @as(i32, last.y) + last.h));
    // DECK's first row is the jogs' display's mode, in the same place
    try testing.expectEqual(@as(?MenuPart, .jog_display), menuHit(.deck, pair.x, pair.y));
    try testing.expectEqual(@as(?MenuPart, null), menuHit(.deck, pair.x, @as(i32, pair.y) + pair.h));
    // NETWORK's FILES, its fifth row, alone of its rows
    const files = targets.rowBox(@backingInt(NetworkRow.files));
    try testing.expectEqual(@as(?MenuPart, .files), menuHit(.network, files.x, files.y));
    try testing.expectEqual(@as(?MenuPart, null), menuHit(.network, pair.x, pair.y));
}
