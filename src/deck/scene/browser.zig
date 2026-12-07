//! The file browser, in the same panel as settings: its first page the sources (each USB
//! socket's drive and the desktop), then a source's folders. Rows are selected by the
//! controller; paths and the page come from the disk thread. No file is opened here.
const std = @import("std");
const draw = @import("draw");
const listing = @import("../disk/browser.zig");
const targets = @import("targets.zig");
const palette = @import("palette.zig");
const face = @import("face.zig");
const List = @import("screen.zig").List;
const whole = draw.cmd.whole;
const screen = @import("../config.zig").screen;

pub const Shown = struct { selection: targets.Browser, page: *const listing.View };

pub const worst = struct {
    pub const commands = 1 + 2 * std.enums.values(targets.BrowserPart).len + 1 + 4 * targets.browser_rows_fit;
    pub const glyphs = "UPOPENPREVNEXTREFRESHCLOSE".len + (targets.browser_rows_fit + 1) * (targets.menu.w / face.advance) + "SOURCES".len;
};

pub fn build(list: *List, shown: Shown) void {
    const page = shown.page;
    list.fill(rect(targets.menu), palette.panel, whole);
    for (std.enums.values(targets.BrowserPart)) |part| {
        const b = targets.browserButton(part);
        list.fill(rect(b), palette.cell, whole);
        const label = switch (part) {
            .up => "UP",
            .open => "OPEN",
            .previous => "PREV",
            .next => "NEXT",
            .refresh => "REFRESH",
            .close => "CLOSE",
        };
        text(list, b, label, if (enabled(part, shown)) palette.label else palette.dim);
    }
    var path: [64]u8 = undefined;
    const where = if (page.place == null) "SOURCES" else face.fold(page.path.slice(), &path);
    list.text(&face.face, targets.menu.x + screen.menu_pad, targets.browser_rows_top - screen.menu_row, where, targets.menu.w - 2 * screen.menu_pad, palette.dim, whole);
    const message: ?[]const u8 = if (shown.selection.pending) "READING FILES" else switch (page.state) {
        .reading => "READING FILES",
        .failed => "CANNOT READ - REFRESH TO RETRY",
        .ready => if (page.count == 0) "EMPTY FOLDER" else null,
    };
    if (message) |m| {
        text(list, targets.browserRow(0), m, palette.dim);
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
        const b = targets.browserRow(@intCast(n));
        list.fill(rect(b), palette.cell, whole);
        const chosen = current and index == shown.selection.selected;
        if (chosen) list.fill(.{ .x = b.x, .y = b.y, .w = 4, .h = b.h }, palette.chosen, whole);
        var name: [64]u8 = undefined;
        const y = b.y + @as(i16, @intCast((b.h - face.line) / 2));
        list.text(&face.face, b.x + face.advance, y, face.fold(row.name.slice(), &name), b.w - 7 * face.advance, if (chosen) palette.chosen else palette.label, whole);
        // a present stick's EJECT is a target: in a cell of its own, in the label's ink
        const eject = page.place == null and std.mem.eql(u8, kind(page, index), "EJECT");
        if (eject) list.fill(rect(targets.browserRowEnd(@intCast(n))), palette.panel, whole);
        list.text(&face.face, b.x + @as(i16, @intCast(b.w - 9 * face.advance)), y, kind(page, index), 9 * face.advance, if (eject) palette.label else palette.dim, whole);
    }
}

/// What a row is, at its right: on the first page a present stick's `EJECT`, an ejected
/// one's `EJECTED` (it may be pulled), or whether the source is there; else a folder or a
/// file.
fn kind(page: *const listing.View, index: usize) []const u8 {
    if (page.place != null) return if (page.rows[index].directory) "DIR" else "FILE";
    return switch (listing.Source.all[index]) {
        .drive => |socket| if (page.present.drives[@backingInt(socket)]) "EJECT" else if (page.present.ejected[@backingInt(socket)]) "EJECTED" else "EMPTY",
        .peer => if (page.rows[index].directory) "PRESENT" else "NO SERVER",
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

fn text(list: *List, b: targets.Box, words: []const u8, ink: draw.Ink) void {
    // All toolbar labels fit; messages may use the width of a row.
    const width = @min(b.w, draw.text.measure(&face.face, words));
    list.text(&face.face, b.x + @as(i16, @intCast((b.w - width) / 2)), b.y + @as(i16, @intCast((b.h - face.line) / 2)), words, b.w, ink, whole);
}

fn rect(b: targets.Box) draw.Rect {
    return .{ .x = b.x, .y = b.y, .w = b.w, .h = b.h };
}

test "the first page names each source and whether it is there; OPEN enters a present one" {
    var page: listing.View = .{ .generation = 3, .state = .ready, .count = listing.Source.all.len };
    for (listing.Source.all, page.rows[0..listing.Source.all.len]) |source, *row| row.* = .{ .name = .of(listing.label(source)), .directory = source == .peer, .bytes = 0 };
    page.present.peer = true;
    try std.testing.expectEqualStrings("EMPTY", kind(&page, 0));
    page.present.ejected[1] = true;
    try std.testing.expectEqualStrings("EJECTED", kind(&page, 1));
    page.present.drives[0] = true;
    try std.testing.expectEqualStrings("EJECT", kind(&page, 0));
    try std.testing.expectEqualStrings("PRESENT", kind(&page, listing.Source.all.len - 1));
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
