//! The file browser, in the same panel as settings: its first page the sources (each USB
//! socket's drive and the desktop), then a source's folders. Rows are selected by the
//! controller; paths and the page come from the disk thread. No file is opened here.
const std = @import("std");
const draw = @import("draw");
const listing = @import("../disk/browser.zig");
const targets = @import("targets.zig");
const palette = @import("palette.zig");
const face = @import("face.zig");
const cell = @import("cell.zig");
const List = @import("screen.zig").List;
const whole = draw.cmd.whole;
const screen = @import("../config.zig").screen;

pub const Shown = struct { selection: targets.Browser, page: *const listing.View };

/// Each button's word.
const button_words: std.enums.EnumArray(targets.BrowserPart, []const u8) = .init(.{
    .up = "UP",
    .open = "OPEN",
    .previous = "PREV",
    .next = "NEXT",
    .refresh = "REFRESH",
    .close = "CLOSE",
});

/// What a row is, said at its right end.
const Kind = enum { folder, file, eject, ejected, empty, present, no_server };
const kind_words: std.enums.EnumArray(Kind, []const u8) = .init(.{
    .folder = "DIR",
    .file = "FILE",
    .eject = "EJECT",
    .ejected = "EJECTED",
    .empty = "EMPTY",
    .present = "PRESENT",
    .no_server = "NO SERVER",
});

/// What the browser says in its first row in place of the rows.
const messages = [_][]const u8{ "READING FILES", "CANNOT READ - REFRESH TO RETRY", "EMPTY FOLDER" };

/// The line saying where the browser is, across the menu inside its space; a row's name,
/// from a cell in from its left to a cell short of its right end. Each as many characters
/// as fit, which is what is kept of a longer one.
const where_w = targets.menu.w - 2 * screen.menu_pad;
const name_w = targets.browserRow(0).w - screen.browser_row_end - 2 * face.advance;
const where_chars = where_w / face.advance;
const name_chars = name_w / face.advance;

fn longest(words: []const []const u8) usize {
    var most: usize = 0;
    for (words) |w| most = @max(most, w.len);
    return most;
}

fn total(words: []const []const u8) usize {
    var sum: usize = 0;
    for (words) |w| sum += w.len;
    return sum;
}

comptime {
    std.debug.assert(longest(&kind_words.values) * face.advance <= screen.browser_row_end);
    std.debug.assert(longest(&messages) <= name_chars + longest(&kind_words.values));
}

pub const worst = struct {
    /// The panel; each button's cell and word; the line saying where; each row's cell,
    /// name, end and what it is; the chosen row's mark.
    pub const commands = 1 + 2 * button_words.values.len + 1 + 4 * targets.browser_rows_fit + 1;
    pub const glyphs = total(&button_words.values) + where_chars + targets.browser_rows_fit * (name_chars + longest(&kind_words.values));
};

pub fn build(list: *List, shown: Shown) void {
    const page = shown.page;
    list.fill(cell.rect(targets.menu), palette.panel, whole);
    for (std.enums.values(targets.BrowserPart)) |part| {
        const r = cell.rect(targets.browserButton(part));
        list.fill(r, palette.cell, whole);
        cell.centred(list, r, button_words.get(part), if (enabled(part, shown)) palette.label else palette.dim);
    }
    var path: [where_chars]u8 = undefined;
    const where = if (page.place == null) "SOURCES" else face.fold(page.path.slice(), &path);
    list.text(&face.face, targets.menu.x + screen.menu_pad, targets.browser_rows_top - screen.menu_row, where, where_w, palette.dim, whole);
    const message: ?[]const u8 = if (shown.selection.pending) messages[0] else switch (page.state) {
        .reading => messages[0],
        .failed => messages[1],
        .ready => if (page.count == 0) messages[2] else null,
    };
    if (message) |m| {
        cell.centred(list, cell.rect(targets.browserRow(0)), m, palette.dim);
        return;
    }
    // The publications can arrive in either order. Never mark a different generation's
    // row as the user's selection.
    const current = shown.selection.generation == page.generation;
    const first = if (current) @min(shown.selection.scroll, page.count -| 1) else 0;
    for (0..targets.browser_rows_fit) |n| {
        const index = first + n;
        if (index >= page.count) break;
        const row = &page.rows[index];
        const r = cell.rect(targets.browserRow(@intCast(n)));
        list.fill(r, palette.cell, whole);
        const chosen = current and index == shown.selection.selected;
        if (chosen) cell.mark(list, r);
        var name: [name_chars]u8 = undefined;
        const y = r.y + @as(i16, @intCast((r.h - face.line) / 2));
        list.text(&face.face, r.x + face.advance, y, face.fold(row.name.slice(), &name), name_w, if (chosen) palette.chosen else palette.label, whole);
        // a present stick's EJECT is a target: in a cell of its own, in the label's ink
        const what = kind(page, index);
        const end = cell.rect(targets.browserRowEnd(@intCast(n)));
        if (what == .eject) list.fill(end, palette.panel, whole);
        cell.centred(list, end, kind_words.get(what), if (what == .eject) palette.label else palette.dim);
    }
}

/// What a row is, at its right: on the first page a present stick's `EJECT`, an ejected
/// one's `EJECTED` (it may be pulled), or whether the source is there; else a folder or a
/// file.
fn kind(page: *const listing.View, index: usize) Kind {
    if (page.place != null) return if (page.rows[index].directory) .folder else .file;
    return switch (listing.Source.all[index]) {
        .drive => |socket| if (page.present.drives[@backingInt(socket)]) .eject else if (page.present.ejected[@backingInt(socket)]) .ejected else .empty,
        .peer => if (page.rows[index].directory) .present else .no_server,
    };
}

pub fn enabled(part: targets.BrowserPart, shown: Shown) bool {
    const page = shown.page;
    if (shown.selection.pending) return part == .close;
    return switch (part) {
        .close => true,
        .refresh => page.place != null,
        .up => page.up,
        .previous => page.state == .ready and page.before,
        .next => page.state == .ready and page.after,
        .open => page.state == .ready and shown.selection.generation == page.generation and shown.selection.selected < page.count and page.rows[shown.selection.selected].directory,
    };
}

test "the first page names each source and whether it is there; OPEN enters a present one" {
    var page: listing.View = .{ .generation = 3, .state = .ready, .count = listing.Source.all.len };
    for (listing.Source.all, page.rows[0..listing.Source.all.len]) |source, *row| row.* = .{ .name = .of(listing.label(source)), .directory = source == .peer, .bytes = 0 };
    page.present.peer = true;
    try std.testing.expectEqual(Kind.empty, kind(&page, 0));
    page.present.ejected[1] = true;
    try std.testing.expectEqual(Kind.ejected, kind(&page, 1));
    page.present.drives[0] = true;
    try std.testing.expectEqual(Kind.eject, kind(&page, 0));
    try std.testing.expectEqual(Kind.present, kind(&page, listing.Source.all.len - 1));
    page.rows[0].directory = false;
    try std.testing.expect(!enabled(.open, .{ .selection = .{ .generation = 3, .selected = 0 }, .page = &page }));
    try std.testing.expect(enabled(.open, .{ .selection = .{ .generation = 3, .selected = listing.Source.all.len - 1 }, .page = &page }));
    try std.testing.expect(!enabled(.up, .{ .selection = .{ .generation = 3 }, .page = &page }));
    var list: List = .empty;
    build(&list, .{ .selection = .{ .generation = 3 }, .page = &page });
    try std.testing.expectEqual(@as(u32, 0), list.dropped);
}

test "a full navigator and both deck overlays fit; a stale page has no highlighted row" {
    const frame = @import("screen.zig");
    const overlays = @import("overlay.zig");
    var page: listing.View = .{ .generation = 8, .state = .ready, .place = .peer, .count = 32, .path = .of("DESKTOP/a library/audio") };
    const long: [64]u8 = @splat('W');
    for (&page.rows) |*row| row.* = .{ .name = .of(&long), .directory = false, .bytes = 100 };
    const t = 100 * std.time.ns_per_s;
    const up: overlays.PanelView = .{ .settings = .{ .locked = true, .overlay = (@import("overlay_times.zig").Times{}).adjust(t) } };
    var list: List = .empty;
    frame.build(&list, &.{ .{}, .{} }, null, .{ .selection = .{ .generation = 8, .selected = 10, .scroll = 7 }, .page = &page }, null, &.{ up, up }, .{ .lit_ns = t + std.time.ns_per_s, .refresh = 0 });
    try std.testing.expectEqual(@as(u32, 0), list.dropped);
    list.reset();
    build(&list, .{ .selection = .{ .generation = 7, .selected = 10, .scroll = 7 }, .page = &page });
    for (list.items()) |item| try std.testing.expect(item.ink != palette.chosen);
    try std.testing.expectEqual(@as(u32, 0), list.dropped);
}

test "the chosen row has the mark along its foot; a long name stops a cell short of the row's end" {
    var page: listing.View = .{ .generation = 2, .state = .ready, .place = .peer, .count = 2, .path = .of("DESKTOP") };
    const long: [64]u8 = @splat('W');
    for (page.rows[0..2]) |*row| row.* = .{ .name = .of(&long), .directory = false, .bytes = 1 };
    var list: List = .empty;
    build(&list, .{ .selection = .{ .generation = 2, .selected = 1 }, .page = &page });
    const second = cell.rect(targets.browserRow(1));
    const end = targets.browserRowEnd(1);
    var marked = false;
    for (list.items()) |item| {
        if (item.ink == palette.chosen and item.op == .fill) {
            try std.testing.expectEqual(second.y + @as(i16, @intCast(second.h)) - 2, item.rect.y);
            marked = true;
        }
        if (item.op == .glyphs and item.rect.y > second.y and item.rect.y < second.y + @as(i16, @intCast(second.h)) and item.rect.x < end.x)
            try std.testing.expect(item.rect.x + @as(i16, @intCast(item.rect.w)) + face.advance <= end.x);
    }
    try std.testing.expect(marked);
    try std.testing.expectEqual(@as(u32, 0), list.dropped);
}
