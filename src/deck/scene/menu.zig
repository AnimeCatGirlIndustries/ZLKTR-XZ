//! The settings menu, while it is open: between the side columns under the decks' bands, its
//! tabs along its top, the one shown marked, and the tab's rows under them, scrolled
//! (docs/components/deck/spec/screen.md, "The settings menu"). Where each part is, and how
//! far a tab scrolls, are `targets`'. A row is text: a label and what it says, as the
//! program's side makes them (`threads/screen_model.zig`); the menu knows nothing of what
//! the words are about.
const std = @import("std");
const draw = @import("draw");
const config = @import("../config.zig");
const palette = @import("palette.zig");
const face = @import("face.zig");
const targets = @import("targets.zig");
const cell = @import("cell.zig");
const List = @import("screen.zig").List;

const whole = draw.cmd.whole;

/// A row of a tab, as it is drawn.
pub const Row = struct {
    label: []const u8,
    /// What it says, right of its label; null for a heading, whose label is the whole row,
    /// in the mark's ink.
    value: ?[]const u8 = null,
    /// What could not be had, or cannot be done now: label and value in the dim ink.
    dim: bool = false,
    /// A touch acts on it: drawn as a cell.
    touch: bool = false,
};

/// What the menu is drawn from: its state, and the shown tab's rows, top to bottom, as many
/// as `targets.rows` says it has.
pub const Shown = struct {
    menu: targets.Menu,
    rows: []const Row,
};

/// The width a row's label has, and its value the rest, right of it.
const label_w = config.screen.menu_label_chars * face.advance;
const value_w = targets.rowBox(0).w - label_w;
/// The most characters a value is: the rest of its row.
pub const value_chars = value_w / face.advance;

/// The commands and glyphs of the menu at its largest: its ground; each tab's cell, its
/// name and the mark on the one shown; every row shown a cell, a label and a value, as much
/// text as its row holds.
pub const worst = struct {
    const tabs = std.enums.values(targets.Tab).len;
    pub const commands = 1 + 2 * tabs + 1 + 3 * targets.rows_fit;
    pub const glyphs = "DECKMIXERSYSTEMINFONETWORK".len + targets.rows_fit * (targets.rowBox(0).w / face.advance);
};

/// The open menu, written into `list` over the decks' view.
pub fn build(list: *List, shown: Shown) void {
    std.debug.assert(shown.rows.len == targets.rows(shown.menu.tab));
    list.fill(cell.rect(targets.menu), palette.panel, whole);
    for (std.enums.values(targets.Tab)) |t| {
        const r = cell.rect(targets.tabBox(t));
        list.fill(r, palette.cell, whole);
        cell.centred(list, r, tabName(t), palette.label);
        if (t == shown.menu.tab) cell.mark(list, r);
    }
    const first = @min(shown.menu.scroll, targets.scrollMost(shown.menu.tab));
    var n: u16 = 0;
    while (n < targets.rows_fit and first + n < shown.rows.len) : (n += 1) {
        const row = shown.rows[first + n];
        if (row.touch) list.fill(cell.rect(targets.rowBox(n)), palette.cell, whole);
        line(list, n, row);
    }
}

/// The row shown `n` from the top: its label, in the label's ink, dim, or for a heading the
/// mark's; its value, if any, right of it.
fn line(list: *List, n: u16, row: Row) void {
    const r = cell.rect(targets.rowBox(n));
    const y = r.y + @as(i16, @intCast((r.h - face.line) / 2));
    const ink = if (row.dim) palette.dim else palette.label;
    const heading = row.value == null and !row.dim;
    list.text(&face.face, r.x, y, row.label, if (row.value == null) r.w else label_w, if (heading) palette.chosen else ink, whole);
    if (row.value) |t| list.text(&face.face, r.x + label_w, y, t, value_w, ink, whole);
}

fn tabName(t: targets.Tab) []const u8 {
    return switch (t) {
        .deck => "DECK",
        .mixer => "MIXER",
        .system => "SYSTEM",
        .info => "INFO",
        .network => "NETWORK",
    };
}

const testing = std.testing;
const Cmd = draw.Cmd;
const Rect = draw.Rect;

/// What a run of glyphs says, spaces left out.
fn saidBy(list: *const List, c: Cmd, out: []u8) []const u8 {
    const run = c.run();
    for (list.placed()[run.first..][0..run.count], out[0..run.count]) |p, *o| o.* = @intCast(p.glyph);
    return out[0..run.count];
}

/// A text drawn: what it says and its ink.
const Text = struct { said: []const u8, ink: draw.Ink };

/// The texts in the row shown `n` from the top, as they say, left to right, and their inks.
fn rowTexts(list: *const List, n: u16, out: *[2][draw.text.run_most]u8) [2]?Text {
    var got: [2]?Text = .{ null, null };
    var i: usize = 0;
    const r = targets.rowBox(n);
    for (list.items()) |c| {
        if (c.op != .glyphs or !r.holds(c.rect.x, c.rect.y)) continue;
        got[i] = .{ .said = saidBy(list, c, &out[i]), .ink = c.ink };
        i += 1;
    }
    return got;
}

/// INFO's count of rows, each named by its number: the first a heading, the second dim.
fn infoRows(store: *[targets.rows(.info)]Row, names: *[targets.rows(.info)][3]u8) []const Row {
    for (store, names, 0..) |*row, *name, i| {
        name.* = .{ 'R', '0' + @as(u8, @intCast(i / 10)), '0' + @as(u8, @intCast(i % 10)) };
        row.* = .{ .label = name, .value = if (i == 0) null else "VALUE", .dim = i == 1 };
    }
    return store;
}

test "open: its ground, the tabs with the shown one's marked, and its rows from the top; a heading in the mark's ink, a dim row dim" {
    var list: List = .empty;
    var store: [targets.rows(.info)]Row = undefined;
    var names: [targets.rows(.info)][3]u8 = undefined;
    build(&list, .{ .menu = .{ .tab = .info }, .rows = infoRows(&store, &names) });
    const got = list.items();
    try testing.expectEqual(Rect{ .x = 120, .y = 56, .w = 560, .h = 424 }, got[0].rect);
    // the mark along the INFO tab's foot, and no other
    var marks: usize = 0;
    for (got) |c| {
        if (c.op == .fill and c.ink == palette.chosen) {
            marks += 1;
            try testing.expectEqual(Rect{ .x = 458, .y = 102, .w = 102, .h = 2 }, c.rect);
        }
    }
    try testing.expectEqual(@as(usize, 1), marks);
    var buf: [2][draw.text.run_most]u8 = undefined;
    const heading = rowTexts(&list, 0, &buf);
    try testing.expectEqualStrings("R00", heading[0].?.said);
    try testing.expectEqual(palette.chosen, heading[0].?.ink);
    try testing.expect(heading[1] == null);
    const dim = rowTexts(&list, 1, &buf);
    try testing.expectEqual(palette.dim, dim[0].?.ink);
    try testing.expectEqual(palette.dim, dim[1].?.ink);
    const plain = rowTexts(&list, 2, &buf);
    try testing.expectEqualStrings("VALUE", plain[1].?.said);
    try testing.expectEqual(palette.label, plain[1].?.ink);
    // fifteen rows shown
    try testing.expectEqualStrings("R14", rowTexts(&list, 14, &buf)[0].?.said);
}

test "scrolled, a tab's rows move up; a scroll past the furthest is held to it" {
    var list: List = .empty;
    var buf: [2][draw.text.run_most]u8 = undefined;
    var store: [targets.rows(.info)]Row = undefined;
    var names: [targets.rows(.info)][3]u8 = undefined;
    const rows = infoRows(&store, &names);
    build(&list, .{ .menu = .{ .tab = .info, .scroll = 3 }, .rows = rows });
    try testing.expectEqualStrings("R03", rowTexts(&list, 0, &buf)[0].?.said);
    list.reset();
    build(&list, .{ .menu = .{ .tab = .info, .scroll = 400 }, .rows = rows });
    try testing.expectEqualStrings("R04", rowTexts(&list, 0, &buf)[0].?.said);
    try testing.expectEqualStrings("R18", rowTexts(&list, 14, &buf)[0].?.said);
}

test "a row a touch acts on is a cell; a value longer than its row is cut to it" {
    var list: List = .empty;
    var buf: [2][draw.text.run_most]u8 = undefined;
    const long: [80]u8 = @splat('W');
    build(&list, .{ .menu = .{ .tab = .system }, .rows = &.{.{ .label = "PAIR", .value = &long, .touch = true }} });
    var touchable = false;
    for (list.items()) |c| {
        if (c.op == .fill and c.ink == palette.cell and std.meta.eql(c.rect, cell.rect(targets.rowBox(0)))) touchable = true;
    }
    try testing.expect(touchable);
    try testing.expectEqual(@as(usize, value_chars), rowTexts(&list, 0, &buf)[1].?.said.len);
}

test "the menu at its largest fits the list: every row shown at its longest" {
    var list: List = .empty;
    const long: [80]u8 = @splat('W');
    var store: [targets.rows(.info)]Row = undefined;
    for (&store) |*row| row.* = .{ .label = &long, .value = &long, .touch = true };
    // a heading's label across the whole row
    store[0].value = null;
    build(&list, .{ .menu = .{ .tab = .info }, .rows = &store });
    try testing.expectEqual(@as(u32, 0), list.dropped);
    try testing.expect(list.items().len <= worst.commands);
    try testing.expect(list.placed().len <= worst.glyphs);
}
