//! The settings menu, while it is open: between the side columns under the decks' bands, its
//! four tabs along its top, the one shown marked, and the tab's rows under them, scrolled
//! (docs/components/deck/notes/ui-plan.md, "The settings menu"). Where each part is, and
//! how far a tab scrolls, are `targets`'; what INFO says is `info`'s, gathered by the main
//! thread. DECK has its JOG DISPLAY row, SYSTEM its PAIR row; MIXER holds nothing yet and
//! says so.
//!
//! The face has capitals, digits and ". + - % /": every value is said in those, a space
//! between its parts.
const std = @import("std");
const draw = @import("draw");
const board = @import("board");
const engine = @import("../engine/root.zig");
const volume = @import("../disk/volume.zig");
const info = @import("../app/info.zig");
const net_pairing = @import("../net/pairing.zig");
const Connection = @import("../net/connection.zig").Connection;
const jog_display = @import("../links/jog_display.zig");
const palette = @import("palette.zig");
const face = @import("face.zig");
const targets = @import("targets.zig");
const List = @import("screen.zig").List;

const Rect = draw.Rect;
const whole = draw.cmd.whole;
const InfoRow = targets.InfoRow;

/// What the menu is drawn from: its state, and what INFO says.
pub const Shown = struct {
    menu: targets.Menu,
    versions: *const info.Versions,
    status: *const info.Status,
    /// What the deck-net thread says of pairing: null when the deck does not serve, when its
    /// PAIR row can ask for nothing and INFO has no peer to name.
    pairing: ?*const net_pairing.Pairing = null,
    /// The jogs' display's mode, as the controller publishes it: DECK's JOG DISPLAY row.
    jog_display: jog_display.Mode = .simple,
    connection: ?*const Connection = null,
};

/// The width a row's label has, and its value the rest, right of it.
const label_w = 13 * face.advance;
const value_w = targets.rowBox(0).w - label_w;

/// The commands and glyphs of the menu at its largest: its ground; each tab's cell, its
/// name and the mark on the one shown; every row a label and a value, each at its longest.
pub const worst = struct {
    const tabs = std.enums.values(targets.Tab).len;
    pub const commands = 1 + 2 * tabs + 1 + @max(2 * targets.rows_fit, 2 * targets.rows(.network) + 2);
    pub const glyphs = "DECKMIXERSYSTEMINFONETWORK".len + @max(infoGlyphs(), targets.rows(.network) * ((label_w + value_w) / face.advance));

    fn infoGlyphs() usize {
        var most: usize = 0;
        for (0..targets.scrollMost(.info) + 1) |first| {
            var count: usize = 0;
            for (first..@min(first + targets.rows_fit, targets.rows(.info))) |i| {
                const row: InfoRow = @fromBackingInt(@intCast(i));
                count += switch (row) {
                    .versions, .hardware, .network => labelOf(row).len,
                    else => @min(labelOf(row).len, label_w / face.advance) + value_w / face.advance,
                };
            }
            most = @max(most, count);
        }
        return most;
    }
};

/// The open menu, written into `list` over the decks' view.
pub fn build(list: *List, shown: Shown) void {
    list.fill(rect(targets.menu), palette.panel, whole);
    for (std.enums.values(targets.Tab)) |t| {
        const r = rect(targets.tabBox(t));
        list.fill(r, palette.cell, whole);
        const name = tabName(t);
        const x = r.x + @as(i16, @intCast((r.w - draw.text.measure(&face.face, name)) / 2));
        list.text(&face.face, x, r.y + @as(i16, @intCast((r.h - face.line) / 2)), name, r.w, palette.label, whole);
        if (t == shown.menu.tab) list.fill(.{ .x = r.x, .y = r.y + @as(i16, @intCast(r.h)) - 2, .w = r.w, .h = 2 }, palette.chosen, whole);
    }
    const rows = targets.rows(shown.menu.tab);
    if (rows == 0) {
        line(list, 0, "NOTHING HERE YET", null, palette.dim);
        return;
    }
    if (shown.menu.tab == .deck) {
        // JOG DISPLAY, a row to touch: the jogs' display's mode as the controller holds it
        list.fill(rect(targets.rowBox(@backingInt(targets.DeckRow.jog_display))), palette.cell, whole);
        line(list, 0, "JOG DISPLAY", switch (shown.jog_display) {
            .info => "INFO",
            .simple => "SIMPLE",
            .artwork => "ARTWORK",
        }, palette.label);
        return;
    }
    if (shown.menu.tab == .system) {
        // PAIR, a row to touch: what it does, or that the deck does not serve
        list.fill(rect(targets.rowBox(@backingInt(targets.SystemRow.pair))), palette.cell, whole);
        if (shown.pairing != null) line(list, 0, "PAIR", "WITH THE DESKTOP", palette.label) else line(list, 0, "PAIR", "NOT SERVING", palette.dim);
        return;
    }
    if (shown.menu.tab == .network) {
        for (std.enums.values(targets.NetworkRow)) |row| {
            const n = @backingInt(row);
            if (row == .pair or row == .files) list.fill(rect(targets.rowBox(n)), palette.cell, whole);
            var buf: [value_w / face.advance]u8 = undefined;
            const said = networkValue(row, shown, &buf);
            line(list, n, switch (row) {
                .ethernet => "ETHERNET",
                .address => "ADDRESS",
                .pair => "PAIR",
                .client => "9P CLIENT",
                .server => "SERVER",
                .endpoint => "SERVER IP",
                .port => "PORT",
                .files => "FILES",
            }, said.text, said.ink);
        }
        return;
    }
    const first = @min(shown.menu.scroll, targets.scrollMost(shown.menu.tab));
    var n: u16 = 0;
    while (n < targets.rows_fit and first + n < rows) : (n += 1) {
        const row: InfoRow = @fromBackingInt(@intCast(first + n));
        var buf: [value_w / face.advance]u8 = undefined;
        const said = value(row, shown.versions, shown.status, shown.pairing, &buf);
        line(list, n, labelOf(row), said.text, said.ink);
    }
}

/// The row shown `n` from the top: its label, in the label's ink or, for a heading, the
/// mark's; its value, if any, right of it.
fn line(list: *List, n: u16, label: []const u8, text: ?[]const u8, ink: draw.Ink) void {
    const r = rect(targets.rowBox(n));
    const y = r.y + @as(i16, @intCast((r.h - face.line) / 2));
    const heading = text == null and ink != palette.dim;
    list.text(&face.face, r.x, y, label, if (text == null) r.w else label_w, if (heading) palette.chosen else ink, whole);
    if (text) |t| list.text(&face.face, r.x + label_w, y, t, value_w, ink, whole);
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

pub fn networkValue(row: targets.NetworkRow, shown: Shown, buf: []u8) Said {
    const peer = shown.connection;
    const connected = if (peer) |p| p.state == .present else false;
    return switch (row) {
        .ethernet => value(.ethernet, shown.versions, shown.status, shown.pairing, buf),
        .address => value(.address, shown.versions, shown.status, shown.pairing, buf),
        .pair => if (shown.pairing != null) .{ .text = "WITH THE DESKTOP" } else .{ .text = "NOT SERVING", .ink = palette.dim },
        .client => .{ .text = if (peer) |p| switch (p.state) {
            .none => "DISCONNECTED",
            .reaching => "CONNECTING",
            .present => "CONNECTED",
        } else "DISCONNECTED", .ink = if (connected) palette.label else palette.dim },
        .server => if (peer) |p| (if (p.state != .none) .{ .text = if (p.name_len == 0) "UNNAMED" else face.fold(p.nameText(), buf) } else none()) else none(),
        .endpoint => if (peer) |p| (if (p.state != .none) .{ .text = print(buf, "{d}.{d}.{d}.{d}", .{ p.address[0], p.address[1], p.address[2], p.address[3] }) } else none()) else none(),
        .port => if (peer) |p| (if (p.state != .none) .{ .text = print(buf, "{d}", .{p.port}) } else none()) else none(),
        .files => .{ .text = if (connected) "BROWSE SERVER" else "NO SERVER", .ink = if (connected) palette.label else palette.dim },
    };
}

/// A row's label: a heading's is the whole of it.
pub fn labelOf(row: InfoRow) []const u8 {
    return switch (row) {
        .versions => "VERSIONS",
        .build => "BUILD",
        .kernel => "KERNEL",
        .loader => "BOOT LOADER",
        .hardware => "HARDWARE",
        .link_power => "LINK POWER",
        .link_panel => "LINK PANEL",
        .link_mixer => "LINK MIXER",
        .link_jog_l => "LINK JOG L",
        .link_jog_r => "LINK JOG R",
        .sound => "SOUND",
        .display => "DISPLAY",
        .touch => "TOUCH",
        .usb_1 => "USB 1",
        .usb_2 => "USB 2",
        .temperature => "TEMPERATURE",
        .network => "NETWORK",
        .ethernet => "ETHERNET",
        .address => "ADDRESS",
        .peer => "PEER",
    };
}

/// What a row says, and in which ink: the label's for a value, dim for one that could not
/// be had. Null for a heading, which says nothing beside its label.
pub const Said = struct { text: ?[]const u8, ink: draw.Ink = palette.label };

/// What a row says, written into `buf` where it is made.
pub fn value(row: InfoRow, v: *const info.Versions, s: *const info.Status, pairing: ?*const net_pairing.Pairing, buf: []u8) Said {
    return switch (row) {
        .versions, .hardware, .network => .{ .text = null },
        .build => .{ .text = print(buf, "{s}{s}", .{ v.build.slice(), if (v.changed) " CHANGED" else "" }) },
        .kernel => if (v.kernel.len == 0) none() else .{ .text = v.kernel.slice() },
        .loader => if (v.loader) |*l| .{ .text = if (v.loader_build) |*b| print(buf, "{s} {s}", .{ std.mem.trimEnd(u8, l.slice(), " "), b.slice() }) else l.slice() } else none(),
        .link_power, .link_panel, .link_mixer => link(s.replies[@backingInt(linkOf(row))], buf),
        .link_jog_l => jogLink(s.jogs[0], buf),
        .link_jog_r => jogLink(s.jogs[1], buf),
        .sound => .{ .text = print(buf, "{s} {s} UNDERRUNS {d}", .{ phaseName(s.sound[0].phase), phaseName(s.sound[1].phase), s.sound[0].underruns +| s.sound[1].underruns }) },
        .display => if (s.refresh_us == 0) none() else blk: {
            // refreshes a second to a tenth: a million microseconds over the refresh, tenfold
            const tenths = (10 * std.time.us_per_s + s.refresh_us / 2) / s.refresh_us;
            break :blk .{ .text = print(buf, "{d}.{d} HZ REPEATED {d}", .{ tenths / 10, tenths % 10, s.repeated }) };
        },
        .touch => if (s.touch) .{ .text = "FOUND" } else .{ .text = "NOT FOUND", .ink = palette.dim },
        .usb_1 => drive(&s.drives[0], buf),
        .usb_2 => drive(&s.drives[1], buf),
        .temperature => if (s.temperature_mc) |mc| blk: {
            const tenths = @divFloor(mc + 50, 100);
            break :blk .{ .text = print(buf, "{s}{d}.{d} C", .{ if (tenths < 0) "-" else "", @abs(tenths) / 10, @abs(tenths) % 10 }) };
        } else none(),
        .ethernet => if (s.network) |*n| .{ .text = switch (n.state) {
            .up => if (n.speed_mbps) |mbps| print(buf, "{s} UP {d} MB/S", .{ n.name.slice(), mbps }) else print(buf, "{s} UP", .{n.name.slice()}),
            .down => print(buf, "{s} DOWN", .{n.name.slice()}),
            .other => print(buf, "{s} NOT READY", .{n.name.slice()}),
        } } else .{ .text = "NOT FOUND", .ink = palette.dim },
        .address => if (s.network) |*n| (if (n.address) |a| .{ .text = print(buf, "{d}.{d}.{d}.{d}", .{ a[0], a[1], a[2], a[3] }) } else .{ .text = "NONE", .ink = palette.dim }) else none(),
        .peer => if (pairing) |p| (if (p.paired == null) .{ .text = "NONE", .ink = palette.dim } else if (p.paired_name_len == 0) .{ .text = "UNNAMED" } else .{ .text = face.fold(p.pairedName(), buf) }) else .{ .text = "NOT SERVING", .ink = palette.dim },
    };
}

fn none() Said {
    return .{ .text = "--", .ink = palette.dim };
}

fn print(buf: []u8, comptime fmt: []const u8, args: anytype) []const u8 {
    return std.fmt.bufPrint(buf, fmt, args) catch buf;
}

fn linkOf(row: InfoRow) board.links.Id {
    return switch (row) {
        .link_power => .power,
        .link_panel => .panel,
        .link_mixer => .mixer,
        else => unreachable,
    };
}

/// A deck's jog link: its replies a second, or that it said nothing; and when it was opened
/// again after its node went, or the driver dropped replies, how often.
fn jogLink(j: info.JogLink, buf: []u8) Said {
    if (j.replies == 0) return .{ .text = "SILENT", .ink = palette.dim };
    const reopened = j.opens -| 1;
    if (reopened == 0 and j.gaps == 0) return .{ .text = print(buf, "{d}/S", .{j.replies}) };
    if (j.gaps == 0) return .{ .text = print(buf, "{d}/S REOPENED {d}", .{ j.replies, reopened }) };
    if (reopened == 0) return .{ .text = print(buf, "{d}/S GAPS {d}", .{ j.replies, j.gaps }) };
    return .{ .text = print(buf, "{d}/S REOPENED {d} GAPS {d}", .{ j.replies, reopened, j.gaps }) };
}

/// A link's replies a second, or that it said nothing.
fn link(per_second: u32, buf: []u8) Said {
    if (per_second == 0) return .{ .text = "SILENT", .ink = palette.dim };
    return .{ .text = print(buf, "{d}/S", .{per_second}) };
}

fn phaseName(phase: ?engine.report.Phase) []const u8 {
    const p = phase orelse return "--";
    return switch (p) {
        .running => "RUNNING",
        .suspended => "SUSPENDED",
        .trying => "TRYING",
        .fading => "FADING",
        .done => "DONE",
        .failed => "FAILED",
    };
}

/// A socket's drive, by what the disk thread last said of it.
fn drive(state: *const volume.State, buf: []u8) Said {
    return switch (state.*) {
        .absent => .{ .text = "EMPTY", .ink = palette.dim },
        .checking => |n| .{ .text = print(buf, "CHECKING {s}", .{n.slice()}) },
        .refused => |r| .{ .text = print(buf, "REFUSED {s} {s}", .{ r.name.slice(), switch (r.why) {
            .not_exfat => "NOT EXFAT",
            .unreadable => "UNREADABLE",
            .not_mounted => "NOT MOUNTED",
        } }) },
        .mounting => |m| .{ .text = print(buf, "MOUNTING {s}", .{m.name.slice()}) },
        .present => |n| .{ .text = print(buf, "PRESENT {s}", .{n.slice()}) },
        .leaving => |l| .{ .text = print(buf, "LEAVING {s}", .{l.name.slice()}) },
        .ejected => |n| .{ .text = print(buf, "EJECTED {s}", .{n.slice()}) },
        .stuck => |n| .{ .text = print(buf, "STUCK {s}", .{n.slice()}) },
    };
}

fn rect(b: targets.Box) Rect {
    return .{ .x = b.x, .y = b.y, .w = b.w, .h = b.h };
}

const testing = std.testing;

test "NETWORK shows the outgoing authenticated connection, clears stale endpoint fields, and fits" {
    var connection: Connection = .{ .state = .present, .name_len = 6, .port = 564, .address = .{ 192, 0, 2, 1 } };
    // The address is synthetic, in the documentation range.
    @memcpy(connection.name[0..6], "STUDIO");
    const v: info.Versions = .{ .build = .of("TEST"), .changed = false, .kernel = .of("TEST"), .loader = null };
    const s: info.Status = .{};
    const shown: Shown = .{ .menu = .{ .tab = .network }, .versions = &v, .status = &s, .connection = &connection, .pairing = &.{} };
    var buf: [64]u8 = undefined;
    try testing.expectEqualStrings("CONNECTED", networkValue(.client, shown, &buf).text.?);
    try testing.expectEqualStrings("STUDIO", networkValue(.server, shown, &buf).text.?);
    try testing.expectEqualStrings("192.0.2.1", networkValue(.endpoint, shown, &buf).text.?);
    try testing.expectEqualStrings("564", networkValue(.port, shown, &buf).text.?);
    var list: List = .empty;
    build(&list, shown);
    try testing.expectEqual(@as(u32, 0), list.dropped);
    connection.state = .none;
    try testing.expectEqualStrings("--", networkValue(.endpoint, shown, &buf).text.?);
    try testing.expectEqualStrings("--", networkValue(.server, shown, &buf).text.?);
    try testing.expectEqualStrings("NO SERVER", networkValue(.files, shown, &buf).text.?);
}
const Cmd = draw.Cmd;

const versions: info.Versions = .{ .build = .of("0123456789ab"), .changed = true, .kernel = .of("6.6.0-xz"), .loader = .of("2026.10-xdj-xz-dev ") };

/// What a run of glyphs says, spaces left out.
fn saidBy(list: *const List, c: Cmd, out: []u8) []const u8 {
    const run = c.run();
    for (list.placed()[run.first..][0..run.count], out[0..run.count]) |p, *o| o.* = @intCast(p.glyph);
    return out[0..run.count];
}

/// The texts in the row shown `n` from the top, as they say, left to right.
fn rowTexts(list: *const List, n: u16, out: *[2][draw.text.run_most]u8) [2]?[]const u8 {
    var got: [2]?[]const u8 = .{ null, null };
    var i: usize = 0;
    const r = targets.rowBox(n);
    for (list.items()) |c| {
        if (c.op != .glyphs or !r.holds(c.rect.x, c.rect.y)) continue;
        got[i] = saidBy(list, c, &out[i]);
        i += 1;
    }
    return got;
}

test "open on INFO: its ground, the tabs with INFO's marked, and its rows from the top: a heading, then each version" {
    var list: List = .empty;
    build(&list, .{ .menu = .{ .tab = .info }, .versions = &versions, .status = &.{} });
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
    try testing.expectEqualStrings("VERSIONS", heading[0].?);
    try testing.expectEqual(@as(?[]const u8, null), heading[1]);
    const build_row = rowTexts(&list, 1, &buf);
    try testing.expectEqualStrings("BUILD", build_row[0].?);
    try testing.expectEqualStrings("0123456789abCHANGED", build_row[1].?);
    try testing.expectEqualStrings("6.6.0-xz", rowTexts(&list, 2, &buf)[1].?);
    try testing.expectEqualStrings("BOOTLOADER", rowTexts(&list, 3, &buf)[0].?);
    try testing.expectEqualStrings("2026.10-xdj-xz-dev", rowTexts(&list, 3, &buf)[1].?);
    // and with the loader's build, beside its version
    var built = versions;
    built.loader_build = .of("386283b6");
    list.reset();
    build(&list, .{ .menu = .{ .tab = .info }, .versions = &built, .status = &.{} });
    try testing.expectEqualStrings("2026.10-xdj-xz-dev386283b6", rowTexts(&list, 3, &buf)[1].?);
    // fifteen rows shown, the last the second USB socket's
    try testing.expectEqualStrings("USB2", rowTexts(&list, 14, &buf)[0].?);
}

test "scrolled, INFO's rows move up; a scroll past the furthest is held to it" {
    var list: List = .empty;
    var buf: [2][draw.text.run_most]u8 = undefined;
    build(&list, .{ .menu = .{ .tab = .info, .scroll = 4 }, .versions = &versions, .status = &.{} });
    try testing.expectEqualStrings("HARDWARE", rowTexts(&list, 0, &buf)[0].?);
    try testing.expectEqualStrings("ADDRESS", rowTexts(&list, 14, &buf)[0].?);
    list.reset();
    build(&list, .{ .menu = .{ .tab = .info, .scroll = 400 }, .versions = &versions, .status = &.{} });
    try testing.expectEqualStrings("LINKPOWER", rowTexts(&list, 0, &buf)[0].?);
    try testing.expectEqualStrings("PEER", rowTexts(&list, 14, &buf)[0].?);
}

test "a tab with nothing yet says so, dim, and has no rows" {
    var list: List = .empty;
    var buf: [2][draw.text.run_most]u8 = undefined;
    build(&list, .{ .menu = .{ .tab = .mixer }, .versions = &versions, .status = &.{} });
    const said = rowTexts(&list, 0, &buf);
    try testing.expectEqualStrings("NOTHINGHEREYET", said[0].?);
    try testing.expectEqual(@as(?[]const u8, null), rowTexts(&list, 1, &buf)[0]);
}

test "what each row says of the hardware and the network, and dim where nothing could be had" {
    var buf: [value_w / face.advance]u8 = undefined;
    const nothing: info.Status = .{};
    // nothing said yet: links silent, no refresh, no touch, empty sockets, no zone, no network
    try testing.expectEqual(Said{ .text = "SILENT", .ink = palette.dim }, value(.link_mixer, &versions, &nothing, null, &buf));
    try testing.expectEqualStrings("--", value(.display, &versions, &nothing, null, &buf).text.?);
    try testing.expectEqualStrings("NOT FOUND", value(.touch, &versions, &nothing, null, &buf).text.?);
    try testing.expectEqualStrings("EMPTY", value(.usb_2, &versions, &nothing, null, &buf).text.?);
    try testing.expectEqualStrings("--", value(.temperature, &versions, &nothing, null, &buf).text.?);
    try testing.expectEqualStrings("NOT FOUND", value(.ethernet, &versions, &nothing, null, &buf).text.?);
    try testing.expectEqual(palette.dim, value(.address, &versions, &nothing, null, &buf).ink);
    try testing.expectEqual(@as(?[]const u8, null), value(.hardware, &versions, &nothing, null, &buf).text);
    // a working unit
    var s: info.Status = .{ .refresh_us = 16_667, .repeated = 3, .touch = true, .temperature_mc = 48_250 };
    s.replies[@backingInt(board.links.Id.mixer)] = 500;
    s.sound = .{ .{ .phase = .running, .underruns = 1 }, .{ .phase = .running, .underruns = 2 } };
    s.drives[0] = .{ .present = volume.Name.of("sda1").? };
    s.network = .{ .name = .of("eth0"), .state = .up, .speed_mbps = 100, .address = .{ 10, 0, 0, 7 } };
    try testing.expectEqualStrings("500/S", value(.link_mixer, &versions, &s, null, &buf).text.?);
    try testing.expectEqualStrings("RUNNING RUNNING UNDERRUNS 3", value(.sound, &versions, &s, null, &buf).text.?);
    try testing.expectEqualStrings("60.0 HZ REPEATED 3", value(.display, &versions, &s, null, &buf).text.?);
    try testing.expectEqualStrings("FOUND", value(.touch, &versions, &s, null, &buf).text.?);
    try testing.expectEqualStrings("PRESENT sda1", value(.usb_1, &versions, &s, null, &buf).text.?);
    try testing.expectEqualStrings("48.3 C", value(.temperature, &versions, &s, null, &buf).text.?);
    try testing.expectEqualStrings("eth0 UP 100 MB/S", value(.ethernet, &versions, &s, null, &buf).text.?);
    try testing.expectEqualStrings("10.0.0.7", value(.address, &versions, &s, null, &buf).text.?);
    // a link that is down has no speed; below freezing is signed
    s.network.?.state = .down;
    s.network.?.speed_mbps = null;
    try testing.expectEqualStrings("eth0 DOWN", value(.ethernet, &versions, &s, null, &buf).text.?);
    s.temperature_mc = -1_250;
    try testing.expectEqualStrings("-1.2 C", value(.temperature, &versions, &s, null, &buf).text.?);
}

test "SYSTEM: its PAIR row, a cell to touch, saying what it does, or dim when the deck does not serve" {
    var list: List = .empty;
    var buf: [2][draw.text.run_most]u8 = undefined;
    build(&list, .{ .menu = .{ .tab = .system }, .versions = &versions, .status = &.{}, .pairing = &.{} });
    const pair = rowTexts(&list, 0, &buf);
    try testing.expectEqualStrings("PAIR", pair[0].?);
    try testing.expectEqualStrings("WITHTHEDESKTOP", pair[1].?);
    var cell = false;
    for (list.items()) |c| {
        if (c.op == .fill and c.ink == palette.cell and std.meta.eql(c.rect, rect(targets.rowBox(0)))) cell = true;
    }
    try testing.expect(cell);
    list.reset();
    build(&list, .{ .menu = .{ .tab = .system }, .versions = &versions, .status = &.{} });
    try testing.expectEqualStrings("NOTSERVING", rowTexts(&list, 0, &buf)[1].?);
}

test "INFO's PEER: the last desktop paired by its name folded to the face, none, unnamed, or not serving" {
    var buf: [value_w / face.advance]u8 = undefined;
    const s: info.Status = .{};
    try testing.expectEqual(Said{ .text = "NOT SERVING", .ink = palette.dim }, value(.peer, &versions, &s, null, &buf));
    var p: net_pairing.Pairing = .{};
    try testing.expectEqual(Said{ .text = "NONE", .ink = palette.dim }, value(.peer, &versions, &s, &p, &buf));
    p.paired = .from(0xA);
    try testing.expectEqualStrings("UNNAMED", value(.peer, &versions, &s, &p, &buf).text.?);
    const name = "lee's laptop";
    @memcpy(p.paired_name[0..name.len], name);
    p.paired_name_len = name.len;
    try testing.expectEqualStrings("lee-s laptop", value(.peer, &versions, &s, &p, &buf).text.?);
}

test "DECK: its JOG DISPLAY row, a cell to touch, saying the mode the controller holds" {
    var list: List = .empty;
    var buf: [2][draw.text.run_most]u8 = undefined;
    build(&list, .{ .menu = .{ .tab = .deck }, .versions = &versions, .status = &.{}, .jog_display = .artwork });
    const row = rowTexts(&list, 0, &buf);
    try testing.expectEqualStrings("JOGDISPLAY", row[0].?);
    try testing.expectEqualStrings("ARTWORK", row[1].?);
    var cell = false;
    for (list.items()) |c| {
        if (c.op == .fill and c.ink == palette.cell and std.meta.eql(c.rect, rect(targets.rowBox(0)))) cell = true;
    }
    try testing.expect(cell);
    list.reset();
    build(&list, .{ .menu = .{ .tab = .deck }, .versions = &versions, .status = &.{}, .jog_display = .simple });
    try testing.expectEqualStrings("SIMPLE", rowTexts(&list, 0, &buf)[1].?);
}

test "INFO's jog links, from each deck's own counts: replies a second, and when reopened or dropping, how often" {
    var buf: [value_w / face.advance]u8 = undefined;
    var s: info.Status = .{};
    try testing.expectEqual(Said{ .text = "SILENT", .ink = palette.dim }, value(.link_jog_l, &versions, &s, null, &buf));
    s.jogs[0] = .{ .replies = 500, .opens = 1 };
    try testing.expectEqualStrings("500/S", value(.link_jog_l, &versions, &s, null, &buf).text.?);
    s.jogs[1] = .{ .replies = 498, .opens = 3, .gaps = 7 };
    try testing.expectEqualStrings("498/S REOPENED 2 GAPS 7", value(.link_jog_r, &versions, &s, null, &buf).text.?);
    s.jogs[1].gaps = 0;
    try testing.expectEqualStrings("498/S REOPENED 2", value(.link_jog_r, &versions, &s, null, &buf).text.?);
    s.jogs[1] = .{ .replies = 498, .opens = 1, .gaps = 4 };
    try testing.expectEqualStrings("498/S GAPS 4", value(.link_jog_r, &versions, &s, null, &buf).text.?);
    // the controls thread's replies of the jog links say nothing of them now
    s.replies[@backingInt(board.links.Id.jog_l)] = 0;
    try testing.expectEqualStrings("500/S", value(.link_jog_l, &versions, &s, null, &buf).text.?);
}
