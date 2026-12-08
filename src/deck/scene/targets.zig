//! Where each touch target of the screen is: each deck's brake, start and lift panel and its
//! parts, its flank block, the settings menu, the browser and the pairing box. The
//! scene draws from it and the controller hit-tests a touch against it, so a target is where
//! it is drawn and the panel's size is worked out once (docs/components/deck/spec/screen.md,
//! "A touch, in order"). Pure data and arithmetic: nothing of drawing is imported, so the
//! controller depends on this and not on the scene.
//!
//! And the settings menu's: where its tabs and rows are, and how far each tab scrolls.
//!
//! Places are in the panel's pixels from its top left, which is what the scene draws in and
//! what a touch's point is (`links.touch.Point`).
const std = @import("std");
const board = @import("board");
const config = @import("../config.zig");

const screen = config.screen;

/// A rectangle of the screen.
pub const Box = struct {
    x: i16,
    y: i16,
    w: u16,
    h: u16,

    /// Whether the pixel at x, y is in it.
    pub fn holds(self: Box, x: i32, y: i32) bool {
        return x >= self.x and x < @as(i32, self.x) + self.w and y >= self.y and y < @as(i32, self.y) + self.h;
    }
};

/// The parts of a panel. BRAKE and START side by side, and under them LIFT, which the knob
/// sets (LIFT with JOG MODE held) and a touch does nothing to; beside LIFT the
/// lock; the time presets two by two, BEAT in the bank's fourth place; the beat fractions two
/// by two. The lift's row is the screen's choice of where it goes (the rule says only that
/// the panel shows it), made because a third value does not fit beside BRAKE and START.
pub const Part = enum { brake, start, lift, lock, immediate, turntable, power, beat, eighth, quarter, half, one };

/// The parts a touch acts on.
pub const touched = [_]Part{ .lock, .immediate, .turntable, .power, .beat, .eighth, .quarter, .half, .one };

const parts = std.enums.values(Part).len;

/// Where a part is on the panel: its row, and its column of two.
fn place(part: Part) struct { row: u16, column: u16 } {
    return switch (part) {
        .brake => .{ .row = 0, .column = 0 },
        .start => .{ .row = 0, .column = 1 },
        .lift => .{ .row = 1, .column = 0 },
        .lock => .{ .row = 1, .column = 1 },
        .immediate => .{ .row = 2, .column = 0 },
        .turntable => .{ .row = 2, .column = 1 },
        .power => .{ .row = 3, .column = 0 },
        .beat => .{ .row = 3, .column = 1 },
        .eighth => .{ .row = 4, .column = 0 },
        .quarter => .{ .row = 4, .column = 1 },
        .half => .{ .row = 5, .column = 0 },
        .one => .{ .row = 5, .column = 1 },
    };
}

/// The panel: six rows of two cells, the space round and between them.
const panel_rows = 6;
const width = screen.overlay_width;
const height = panel_rows * screen.overlay_row + (panel_rows + 1) * screen.overlay_pad;
const cell_w = (width - 3 * screen.overlay_pad) / 2;

comptime {
    // inside the deck's half, and above the playhead's line, which stays in sight
    std.debug.assert(width <= (config.panel.width - 2 * screen.flank_width) / board.decks);
    std.debug.assert(screen.overlay_top + height <= screen.header_height + screen.playhead_row);
}

/// A deck's panel when whole: against the deck's outer edge, the left deck's on its left.
pub fn panel(deck: board.Deck) Box {
    return .{
        .x = switch (deck) {
            .left => screen.flank_width,
            .right => config.panel.width - screen.flank_width - width,
        },
        .y = screen.overlay_top,
        .w = width,
        .h = height,
    };
}

/// A part of a deck's panel when whole.
pub fn box(deck: board.Deck, part: Part) Box {
    const p = panel(deck);
    const at = place(part);
    return .{
        .x = p.x + @as(i16, @intCast(screen.overlay_pad + at.column * (cell_w + screen.overlay_pad))),
        .y = p.y + @as(i16, @intCast(screen.overlay_pad + at.row * (screen.overlay_row + screen.overlay_pad))),
        .w = cell_w,
        .h = screen.overlay_row,
    };
}

/// The part a touch at x, y on a whole panel is on, of those a touch acts on: none off them.
pub fn hit(deck: board.Deck, x: i32, y: i32) ?Part {
    for (touched) |part| {
        if (box(deck, part).holds(x, y)) return part;
    }
    return null;
}

/// The block on a deck's flank, the column down its side of the main screen, that shows its
/// brake, start and lift and opens its panel: level with the panel's top, three rows tall but
/// for the space under the last.
pub fn opener(deck: board.Deck) Box {
    return .{
        .x = switch (deck) {
            .left => screen.overlay_pad,
            .right => config.panel.width - screen.flank_width + screen.overlay_pad,
        },
        .y = screen.overlay_top,
        .w = screen.flank_width - 2 * screen.overlay_pad,
        .h = 3 * screen.overlay_row - screen.overlay_pad,
    };
}

/// The settings menu's tabs, left to right.
pub const Tab = enum(u8) { deck, mixer, system, info, network };

/// The settings menu while it is open: the tab shown, and how many rows it is scrolled
/// from the top. The controller holds it and the scene draws it (spec/screen.md, "The
/// settings menu").
pub const Menu = struct { tab: Tab, scroll: u16 = 0 };

/// INFO's rows, top to bottom: a heading before each group. A fixed list, so its count is
/// known here, where the controller holds the scroll to it.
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

/// The menu when open: between the side columns, under the decks' bands.
pub const menu: Box = .{
    .x = screen.flank_width,
    .y = screen.header_height,
    .w = config.panel.width - 2 * screen.flank_width,
    .h = config.panel.height - screen.header_height,
};

/// The `i`th of `n` cells along the menu's top, the space round them: the tabs, and the
/// browser's buttons in their place.
fn topCell(i: u16, comptime n: u16) Box {
    const w = (menu.w - (n + 1) * screen.menu_pad) / n;
    return .{
        .x = menu.x + @as(i16, @intCast(screen.menu_pad + i * (w + screen.menu_pad))),
        .y = menu.y + screen.menu_pad,
        .w = w,
        .h = screen.menu_tab,
    };
}

/// The `n`th row `h` high down the menu from `top`, across it inside its space: a tab's
/// rows, and the browser's.
fn rowAt(top: i16, n: u16, h: u16) Box {
    return .{
        .x = menu.x + screen.menu_pad,
        .y = top + @as(i16, @intCast(n * h)),
        .w = menu.w - 2 * screen.menu_pad,
        .h = h,
    };
}

/// Where the rows are: under the tabs to the menu's foot, the space round them.
const rows_top = menu.y + screen.menu_pad + screen.menu_tab + screen.menu_pad;
const rows_h = menu.y + menu.h - screen.menu_pad - rows_top;

/// The rows a tab shows at once.
pub const rows_fit: u16 = rows_h / screen.menu_row;

/// A tab's place along the menu's top.
pub fn tabBox(t: Tab) Box {
    return topCell(@backingInt(t), std.enums.values(Tab).len);
}

/// The tab a touch at x, y on the open menu is on: none off them.
pub fn tab(x: i32, y: i32) ?Tab {
    for (std.enums.values(Tab)) |t| {
        if (tabBox(t).holds(x, y)) return t;
    }
    return null;
}

/// The place of the row shown `n` rows from the top, of `rows_fit`.
pub fn rowBox(n: u16) Box {
    std.debug.assert(n < rows_fit);
    return rowAt(rows_top, n, screen.menu_row);
}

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

/// The furthest a tab scrolls: its rows less those that fit, and none for a tab that fits.
pub fn scrollMost(t: Tab) u16 {
    return rows(t) -| rows_fit;
}

/// What a touch on the open menu's rows acts on: DECK's JOG DISPLAY row, SYSTEM's PAIR row,
/// NETWORK's FILES row, and each of MIXER's rows.
pub const MenuPart = union(enum) { pair, jog_display, files, mixer: MixerRow };

/// MIXER's rows, top to bottom: the mixer's seven settings, one for the machine, each a row
/// a touch steps to its next value (core's settings table, rows `mixer.*`).
pub const MixerRow = enum(u8) { channel_fader_curve, crossfader_curve, master_attenuator, booth_attenuator, eq_curve, master_eq, peak_limiter };

/// DECK's rows, top to bottom: the jogs' display's mode, one for the machine: a setting of
/// the menu's, SIMPLE by default.
pub const DeckRow = enum(u8) { jog_display };

/// SYSTEM's rows, top to bottom.
pub const SystemRow = enum(u8) { pair };

pub const NetworkRow = enum(u8) { client, server, endpoint, port, files };

/// The menu's row a touch at x, y on the open menu on `t` is on, of those a touch acts on:
/// none off them. The rows a touch acts on are not scrolled: DECK's, MIXER's and SYSTEM's
/// fit.
pub fn menuHit(t: Tab, x: i32, y: i32) ?MenuPart {
    return switch (t) {
        .deck => if (rowBox(@backingInt(DeckRow.jog_display)).holds(x, y)) .jog_display else null,
        .system => if (rowBox(@backingInt(SystemRow.pair)).holds(x, y)) .pair else null,
        .network => if (rowBox(@backingInt(NetworkRow.files)).holds(x, y)) .files else null,
        .mixer => for (std.enums.values(MixerRow)) |row| {
            if (rowBox(@backingInt(row)).holds(x, y)) break .{ .mixer = row };
        } else null,
        .info => null,
    };
}

/// A navigator's selection belongs to a published directory generation. The controller
/// and scene use the same scroll and places; a new generation starts at its first row.
pub const Browser = struct { generation: u32 = 0, selected: u8 = 0, scroll: u8 = 0, pending: bool = false };
/// The browser's buttons, along the menu's top where the tabs are.
pub const BrowserPart = enum { up, open, previous, next, refresh, close };
/// The browser's rows: under the line saying where it is, which takes a tab's row; a touch
/// target's height each, to the menu's foot.
pub const browser_rows_top = rows_top + screen.menu_row;
pub const browser_rows_fit: u8 = (menu.y + menu.h - screen.menu_pad - browser_rows_top) / screen.overlay_row;

/// A button's place.
pub fn browserButton(part: BrowserPart) Box {
    return topCell(@backingInt(part), std.enums.values(BrowserPart).len);
}

/// The place of the row shown `n` rows from the top, of `browser_rows_fit`.
pub fn browserRow(n: u8) Box {
    std.debug.assert(n < browser_rows_fit);
    return rowAt(browser_rows_top, n, screen.overlay_row);
}

/// A row's right end, where what it is is drawn: on the browser's first page a present
/// stick's `EJECT`, a target of its own.
pub fn browserRowEnd(n: u8) Box {
    const row = browserRow(n);
    return .{ .x = row.x + @as(i16, @intCast(row.w - screen.browser_row_end)), .y = row.y, .w = screen.browser_row_end, .h = row.h };
}

/// A touch on the browser: a toolbar button, a row's right end, or the rest of a row.
pub const BrowserHit = union(enum) { button: BrowserPart, row: u8, row_end: u8 };
pub fn browserHit(x: i32, y: i32) ?BrowserHit {
    for (std.enums.values(BrowserPart)) |part| if (browserButton(part).holds(x, y)) return .{ .button = part };
    for (0..browser_rows_fit) |n| {
        if (browserRowEnd(@intCast(n)).holds(x, y)) return .{ .row_end = @intCast(n) };
        if (browserRow(@intCast(n)).holds(x, y)) return .{ .row = @intCast(n) };
    }
    return null;
}

/// The pairing code's box, while a code stands: centred across both decks under the bands.
pub const pairing: Box = .{
    .x = (config.panel.width - screen.pairing_width) / 2,
    .y = screen.header_height + (config.panel.height - screen.header_height - screen.pairing_height) / 2,
    .w = screen.pairing_width,
    .h = screen.pairing_height,
};

/// What a touch on the code's box acts on: its CANCEL; or the box, which takes a touch that
/// is not on CANCEL and does nothing with it, so that it never reaches what is beneath.
pub const PairingPart = enum(u8) { cancel, box };

/// A part's place: CANCEL across the box's middle at its foot, the menu's space below it;
/// the box, the whole of it.
pub fn pairingBox(part: PairingPart) Box {
    return switch (part) {
        .box => pairing,
        .cancel => .{
            .x = pairing.x + (pairing.w - screen.pairing_cancel_width) / 2,
            .y = pairing.y + @as(i16, @intCast(pairing.h - screen.menu_pad - screen.menu_tab)),
            .w = screen.pairing_cancel_width,
            .h = screen.menu_tab,
        },
    };
}

/// The part of the code's box a touch at x, y is on, while the box is up (`pairingUp`): CANCEL,
/// the rest of the box, or null off it, when the touch goes on to what is beneath.
pub fn pairingHit(x: i32, y: i32) ?PairingPart {
    if (pairingBox(.cancel).holds(x, y)) return .cancel;
    if (pairing.holds(x, y)) return .box;
    return null;
}

/// How long the box stays saying why a code ended.
pub const pairing_said_ns: u64 = config.screen.pairing_said_ms * std.time.ns_per_ms;

/// Whether the code's box is up at `t_ns`: while a code stands, and for `pairing_said_ns`
/// after one ended at `ended_ns` (null when none has). The scene draws it then, and the
/// controller gives it the touches on it then; CANCEL is live only while a code stands.
pub fn pairingUp(standing: bool, ended_ns: ?u64, t_ns: u64) bool {
    if (standing) return true;
    const ended = ended_ns orelse return false;
    return t_ns -% ended < pairing_said_ns;
}

const testing = std.testing;

test "each deck's panel is against its outer edge, under its band, clear of the playhead's line" {
    try testing.expectEqual(Box{ .x = 120, .y = 60, .w = 264, .h = 296 }, panel(.left));
    try testing.expectEqual(Box{ .x = 800 - 120 - 264, .y = 60, .w = 264, .h = 296 }, panel(.right));
    try testing.expect(@as(i32, panel(.left).y) + panel(.left).h < 56 + 304);
}

test "a panel's six rows of two: BRAKE and START, LIFT and the lock, the presets and BEAT, the fractions; each in the panel and none overlapping" {
    try testing.expectEqual(Box{ .x = 128, .y = 68, .w = 120, .h = 40 }, box(.left, .brake));
    try testing.expectEqual(Box{ .x = 256, .y = 68, .w = 120, .h = 40 }, box(.left, .start));
    try testing.expectEqual(Box{ .x = 128, .y = 116, .w = 120, .h = 40 }, box(.left, .lift));
    try testing.expectEqual(Box{ .x = 256, .y = 116, .w = 120, .h = 40 }, box(.left, .lock));
    try testing.expectEqual(Box{ .x = 128, .y = 164, .w = 120, .h = 40 }, box(.left, .immediate));
    try testing.expectEqual(Box{ .x = 256, .y = 164, .w = 120, .h = 40 }, box(.left, .turntable));
    try testing.expectEqual(Box{ .x = 128, .y = 212, .w = 120, .h = 40 }, box(.left, .power));
    try testing.expectEqual(Box{ .x = 256, .y = 212, .w = 120, .h = 40 }, box(.left, .beat));
    try testing.expectEqual(Box{ .x = 128, .y = 260, .w = 120, .h = 40 }, box(.left, .eighth));
    try testing.expectEqual(Box{ .x = 256, .y = 260, .w = 120, .h = 40 }, box(.left, .quarter));
    try testing.expectEqual(Box{ .x = 128, .y = 308, .w = 120, .h = 40 }, box(.left, .half));
    try testing.expectEqual(Box{ .x = 256, .y = 308, .w = 120, .h = 40 }, box(.left, .one));
    for (std.enums.values(board.Deck)) |deck| {
        const p = panel(deck);
        for (std.enums.values(Part)) |a| {
            const b = box(deck, a);
            try testing.expect(b.x >= p.x and b.y >= p.y);
            try testing.expect(@as(i32, b.x) + b.w <= @as(i32, p.x) + p.w and @as(i32, b.y) + b.h <= @as(i32, p.y) + p.h);
            for (std.enums.values(Part)) |c| {
                if (a == c) continue;
                const d = box(deck, c);
                const apart = @as(i32, b.x) + b.w <= d.x or @as(i32, d.x) + d.w <= b.x or @as(i32, b.y) + b.h <= d.y or @as(i32, d.y) + d.h <= b.y;
                try testing.expect(apart);
            }
        }
    }
}

test "the right deck's parts are the left's, moved with its panel" {
    const by: i16 = panel(.right).x - panel(.left).x;
    for (std.enums.values(Part)) |part| {
        var moved = box(.left, part);
        moved.x += by;
        try testing.expectEqual(moved, box(.right, part));
    }
}

test "a touch is on the part it falls in, of those a touch acts on; on BRAKE, START or LIFT, the space or another deck's panel it is on none" {
    try testing.expectEqual(@as(?Part, .lock), hit(.left, 256, 116));
    try testing.expectEqual(@as(?Part, .lock), hit(.left, 256 + 119, 116 + 39));
    try testing.expectEqual(@as(?Part, .beat), hit(.left, 300, 220));
    try testing.expectEqual(@as(?Part, .eighth), hit(.left, 200, 270));
    try testing.expectEqual(@as(?Part, .one), hit(.right, 300 + 296, 320));
    try testing.expectEqual(@as(?Part, .power), hit(.right, 200 + 296, 220));
    // BRAKE, START and LIFT: the knob sets them, a touch does not
    try testing.expectEqual(@as(?Part, null), hit(.left, 200, 80));
    try testing.expectEqual(@as(?Part, null), hit(.left, 300, 80));
    try testing.expectEqual(@as(?Part, null), hit(.left, 200, 130));
    // the space between two cells, past the lock's edge
    try testing.expectEqual(@as(?Part, null), hit(.left, 252, 230));
    try testing.expectEqual(@as(?Part, null), hit(.left, 256 + 120, 130));
    // the left deck's lock is not the right deck's
    try testing.expectEqual(@as(?Part, null), hit(.right, 300, 130));
}

test "each deck's flank block is in its column, level with its panel, beside the edge the panel pops from" {
    try testing.expectEqual(Box{ .x = 8, .y = 60, .w = 104, .h = 112 }, opener(.left));
    try testing.expectEqual(Box{ .x = 688, .y = 60, .w = 104, .h = 112 }, opener(.right));
    try testing.expect(@as(i32, opener(.left).x) + opener(.left).w < panel(.left).x);
    try testing.expect(opener(.right).x > @as(i32, panel(.right).x) + panel(.right).w);
}

test "the menu is between the side columns under the bands; its five tabs along its top, none overlapping" {
    try testing.expectEqual(Box{ .x = 120, .y = 56, .w = 560, .h = 424 }, menu);
    try testing.expectEqual(Box{ .x = 128, .y = 64, .w = 102, .h = 40 }, tabBox(.deck));
    try testing.expectEqual(Box{ .x = 238, .y = 64, .w = 102, .h = 40 }, tabBox(.mixer));
    try testing.expectEqual(Box{ .x = 348, .y = 64, .w = 102, .h = 40 }, tabBox(.system));
    try testing.expectEqual(Box{ .x = 458, .y = 64, .w = 102, .h = 40 }, tabBox(.info));
    try testing.expectEqual(Box{ .x = 568, .y = 64, .w = 102, .h = 40 }, tabBox(.network));
    try testing.expect(@as(i32, tabBox(.network).x) + tabBox(.network).w <= @as(i32, menu.x) + menu.w);
}

test "a touch on the open menu is on the tab it falls in; between tabs, under them, or off the menu, on none" {
    try testing.expectEqual(@as(?Tab, .deck), tab(128, 64));
    try testing.expectEqual(@as(?Tab, .info), tab(458 + 101, 64 + 39));
    try testing.expectEqual(@as(?Tab, .mixer), tab(300, 80));
    try testing.expectEqual(@as(?Tab, null), tab(234, 80));
    try testing.expectEqual(@as(?Tab, null), tab(300, 120));
    try testing.expectEqual(@as(?Tab, null), tab(60, 80));
}

test "the rows under the tabs, fifteen at once; INFO's nineteen scroll four, the empty tabs none" {
    try testing.expectEqual(@as(u16, 15), rows_fit);
    try testing.expectEqual(Box{ .x = 128, .y = 112, .w = 544, .h = 24 }, rowBox(0));
    try testing.expectEqual(Box{ .x = 128, .y = 112 + 14 * 24, .w = 544, .h = 24 }, rowBox(14));
    // the last row ends inside the menu, the space at its foot
    try testing.expect(@as(i32, rowBox(rows_fit - 1).y) + screen.menu_row <= @as(i32, menu.y) + menu.h - screen.menu_pad);
    try testing.expectEqual(@as(u16, 19), rows(.info));
    try testing.expectEqual(@as(u16, 4), scrollMost(.info));
    for ([_]Tab{ .deck, .mixer, .system }) |t| try testing.expectEqual(@as(u16, 0), scrollMost(t));
    try testing.expectEqual(@as(u16, 1), rows(.system));
    try testing.expectEqual(@as(u16, 1), rows(.deck));
}

test "SYSTEM's PAIR row and DECK's JOG DISPLAY row are each its tab's first, touched; MIXER's and INFO's rows act on none" {
    const pair = rowBox(0);
    try testing.expectEqual(@as(?MenuPart, .pair), menuHit(.system, pair.x, pair.y));
    try testing.expectEqual(@as(?MenuPart, .pair), menuHit(.system, @as(i32, pair.x) + pair.w - 1, @as(i32, pair.y) + pair.h - 1));
    try testing.expectEqual(@as(?MenuPart, null), menuHit(.system, pair.x, @as(i32, pair.y) + pair.h));
    try testing.expectEqual(@as(?MenuPart, null), menuHit(.info, pair.x, pair.y));
    // MIXER's first row is where PAIR is on SYSTEM; its last, six rows down
    try testing.expectEqual(@as(?MenuPart, .{ .mixer = .channel_fader_curve }), menuHit(.mixer, pair.x, pair.y));
    const last = rowBox(@backingInt(MixerRow.peak_limiter));
    try testing.expectEqual(@as(?MenuPart, .{ .mixer = .peak_limiter }), menuHit(.mixer, last.x, last.y));
    try testing.expectEqual(@as(?MenuPart, null), menuHit(.mixer, last.x, @as(i32, last.y) + last.h));
    // DECK's first row is the jogs' display's mode, in the same place
    try testing.expectEqual(@as(?MenuPart, .jog_display), menuHit(.deck, pair.x, pair.y));
    try testing.expectEqual(@as(?MenuPart, null), menuHit(.deck, pair.x, @as(i32, pair.y) + pair.h));
}

test "the code's box is centred across both decks under the bands, its CANCEL at its foot" {
    try testing.expectEqual(Box{ .x = 160, .y = 156, .w = 480, .h = 224 }, pairing);
    try testing.expectEqual(Box{ .x = 320, .y = 156 + 224 - 8 - 40, .w = 160, .h = 40 }, pairingBox(.cancel));
    try testing.expectEqual(@as(?PairingPart, .cancel), pairingHit(320, 332));
    try testing.expectEqual(@as(?PairingPart, .cancel), pairingHit(479, 371));
    // the rest of the box takes the touch and does nothing; off it, nothing of the box
    try testing.expectEqual(@as(?PairingPart, .box), pairingHit(319, 340));
    try testing.expectEqual(@as(?PairingPart, .box), pairingHit(400, 200));
    try testing.expectEqual(@as(?PairingPart, .box), pairingHit(160, 156));
    try testing.expectEqual(@as(?PairingPart, null), pairingHit(159, 200));
    try testing.expectEqual(@as(?PairingPart, null), pairingHit(400, 380));
}

test "the box is up while a code stands, and for a few seconds after one ends, saying why" {
    const t: u64 = 100 * std.time.ns_per_s;
    try testing.expect(pairingUp(true, null, t));
    try testing.expect(!pairingUp(false, null, t));
    try testing.expect(pairingUp(false, t, t));
    try testing.expect(pairingUp(false, t, t + pairing_said_ns - 1));
    try testing.expect(!pairingUp(false, t, t + pairing_said_ns));
    // a new code stands whatever ended before it
    try testing.expect(pairingUp(true, t - 60 * std.time.ns_per_s, t));
}
