//! The screen's model, made by the draw thread from what it reads of the program: the
//! program's side of the scene's plain fields (docs/components/deck/spec/screen.md,
//! "What is core's"). The scene draws rows of text and knows nothing of the program; here is
//! what each row says of it.
//!
//! A deck's view: what its thread reports and what the disk thread says of its lane, as the
//! band, the strip and the lane draw them.
//!
//! The menu's rows: each tab's, by `targets`' order, a label and what it says, in the
//! face's characters, a space between a value's parts.
const std = @import("std");
const board = @import("board");
const config = @import("config");
const core = @import("zlktr_core");
const engine = @import("../engine/root.zig");
const lane = @import("../disk/lane.zig");
const Loaded = @import("../arena/root.zig").Loaded;
const volume = @import("../disk/volume.zig");
const info = @import("../app/info.zig");
const Outgoing = @import("../net/outgoing.zig").Outgoing;
const devices = @import("devices");
const jog_display = devices.links.jog_display;
const mixer_frame = devices.links.mixer_frame;
const scene = @import("../screen.zig").scene;

const menus = @import("../control/menu.zig");
const DeckView = scene.decks.DeckView;
const Row = scene.menu.Row;
const InfoRow = menus.InfoRow;

/// What the view shows of a deck, from what the deck's thread reports and what the disk
/// thread says of the deck's lane. A deck that holds nothing shows nothing. The track's
/// name is the lane's only when the lane's load is the one the report's playhead is of:
/// while a track is being replaced the two may be of different loads, and a name is not
/// shown over another track's deck; so with the overview and the rows about the playhead,
/// `overview_of` and `detail_of` being the loads those published are of. Its place is where
/// it is heard at `lit_ns`, when the playhead's row is lit (`engine.Report.heardFrame`). Its
/// hot cues, its stored loops and the beats of the loop it plays are `points`, which the
/// deck's thread publishes apart from its report: shown when they are of the report's load,
/// and the beats while the report says the deck loops. Its grid is its file's, `file`, the
/// lane's marks as the disk thread publishes them, which a deck takes and never changes:
/// shown when they are of the report's load. What its pads do, its SLIP and its QUANTIZE are its report's. The name is read from `said` and the grid from `file`, which must stay as they are
/// until the frame is built.
pub fn deckView(report: *const engine.Report, said: *const lane.Said, points: *const engine.report.Points, file: *const lane.Marks, overview_of: ?Loaded, detail_of: ?Loaded, lit_ns: u64) DeckView {
    const next: scene.decks.Next = switch (said.asked) {
        .none => .none,
        .loading => |*l| .{ .loading = l.name.slice() },
        .refused => |r| .{ .refused = r.why },
    };
    const loaded = report.view.of orelse return .{ .next = next };
    const track: *const lane.Track = switch (said.held) {
        .ready, .gone => |*t| t,
        .none => return .{ .next = next },
    };
    if (!std.meta.eql(track.loaded, loaded)) return .{ .next = next };
    // the deck's points are published apart from its report: another load's are not shown
    const marked = std.meta.eql(points.of, @as(?Loaded, loaded));
    return .{
        .next = next,
        .name = track.name.slice(),
        .playing = switch (report.view.transport) {
            .playing => true,
            .stopped => false,
        },
        .tempo_ppm = report.view.tempo,
        .overview = if (overview_of) |o| std.meta.eql(o, loaded) else false,
        .detail = if (detail_of) |o| std.meta.eql(o, loaded) else false,
        .at = report.heardFrame(lit_ns),
        .cue = report.view.cue,
        .hot = if (marked) points.hot else @splat(null),
        .loops = if (marked) points.loops else @splat(null),
        .grid = if (std.meta.eql(file.of, @as(?Loaded, loaded))) &file.marks.grid else null,
        .pads = report.view.pads,
        .quantize = report.view.quantize,
        .slip = report.view.slip_on,
        .loop = report.view.loop,
        .loop_beats = if (marked and report.view.loop.state == .looping) points.loop_beats else null,
        .frames = report.view.frames,
    };
}

/// What the menu's rows are made from.
const Sources = struct {
    versions: *const info.Versions,
    status: *const info.Status,
    /// What the deck-net thread says of pairing: null when the deck does not serve, when the
    /// PAIR row can ask for nothing and INFO has no peer to name.
    pairing: ?*const scene.pairing.Pairing = null,
    /// The jogs' display's mode, as the controller publishes it: DECK's JOG DISPLAY row.
    jog_display: jog_display.Mode = .simple,
    /// The jogs' rings say that a track runs out: DECK's END WARNING row.
    end_warning: bool = true,
    /// The mixer's settings, as the controller publishes them: MIXER's rows.
    mixer: mixer_frame.Settings = .{},
    /// Where the master attenuator stands is not known: as a program before left it.
    attenuator_left: bool = false,
    connection: ?*const Outgoing = null,
};

/// The most rows a tab has.
const rows_most = @max(menus.rows(.info), menus.rows(.mixer), menus.rows(.network), menus.rows(.deck), menus.rows(.system));

/// A tab's rows and the text they say, kept by the draw thread from frame to frame.
pub const Rows = struct {
    rows: [rows_most]Row = undefined,
    text: [rows_most][scene.menu.value_chars]u8 = undefined,
};

/// The rows of the tab `tab`, top to bottom, written into `into`.
pub fn menuRows(tab: menus.Tab, from: Sources, into: *Rows) []const Row {
    const n = menus.rows(tab);
    for (0..n) |i| into.rows[i] = rowOf(tab, i, from, &into.text[i]);
    return into.rows[0..n];
}

fn rowOf(tab: menus.Tab, i: usize, from: Sources, buf: []u8) Row {
    return switch (tab) {
        .deck => switch (@as(menus.DeckRow, @fromBackingInt(@intCast(i)))) {
            // each a row to touch: its setting as the controller holds it
            .jog_display => .{ .label = "JOG DISPLAY", .value = words(from.jog_display), .touch = true },
            .end_warning => .{ .label = "END WARNING", .value = words(from.end_warning), .touch = true },
        },
        // the mixer's settings, each a row to touch: its value as the controller holds it
        .mixer => mixer: {
            const row: menus.MixerRow = @fromBackingInt(@intCast(i));
            break :mixer .{ .label = mixerLabel(row), .value = if (row == .master_attenuator and from.attenuator_left) "AS LEFT" else mixerValue(row, from.mixer), .touch = true };
        },
        .system => switch (@as(menus.SystemRow, @fromBackingInt(@intCast(i)))) {
            // PAIR, a row to touch: what it does, or that the deck does not serve
            .pair => if (from.pairing != null) .{ .label = "PAIR", .value = "WITH THE DESKTOP", .touch = true } else .{ .label = "PAIR", .value = "NOT SERVING", .dim = true, .touch = true },
        },
        .network => network: {
            const row: menus.NetworkRow = @fromBackingInt(@intCast(i));
            const said = networkValue(row, from.connection, buf);
            break :network .{ .label = switch (row) {
                .client => "9P CLIENT",
                .server => "SERVER",
                .endpoint => "SERVER IP",
                .port => "PORT",
                .files => "FILES",
            }, .value = said.text, .dim = said.dim, .touch = row == .files };
        },
        .info => inf: {
            const row: InfoRow = @fromBackingInt(@intCast(i));
            const said = value(row, from.versions, from.status, from.pairing, buf);
            break :inf .{ .label = labelOf(row), .value = said.text, .dim = said.dim };
        },
    };
}

/// MIXER's row's label: within the label column less its space.
fn mixerLabel(row: menus.MixerRow) []const u8 {
    return switch (row) {
        .channel_fader_curve => "CH FADER",
        .crossfader_curve => "CROSSFADER",
        .master_attenuator => "MASTER ATT",
        .booth_attenuator => "BOOTH ATT",
        .eq_curve => "EQ CURVE",
        .master_eq => "MASTER EQ",
        .peak_limiter => "LIMITER",
    };
}

comptime {
    for (std.enums.values(menus.MixerRow)) |row| std.debug.assert(mixerLabel(row).len < config.screen.menu_label_chars);
}

/// MIXER's row's value, as `m` holds it.
fn mixerValue(row: menus.MixerRow, m: mixer_frame.Settings) []const u8 {
    return switch (row) {
        inline else => |setting| words(@field(m, @tagName(setting))),
    };
}

/// A setting's value in the screen's words.
fn words(v: anytype) []const u8 {
    return switch (@TypeOf(v)) {
        bool => if (v) "ON" else "OFF",
        mixer_frame.Curve => switch (v) {
            .curve1 => "CURVE 1",
            .curve2 => "CURVE 2",
            .curve3 => "CURVE 3",
        },
        mixer_frame.Attenuation => switch (v) {
            .db0 => "0DB",
            .minus6db => "-6DB",
            .minus12db => "-12DB",
        },
        mixer_frame.EqCurve => switch (v) {
            .equalizer => "EQUALIZER",
            .isolator => "ISOLATOR",
        },
        mixer_frame.MasterEq => switch (v) {
            .master_out => "MASTER",
            .master_out_and_booth => "MASTER+BOOTH",
        },
        jog_display.Mode => switch (v) {
            .info => "INFO",
            .simple => "SIMPLE",
            .artwork => "ARTWORK",
        },
        else => @compileError("no words for a setting of " ++ @typeName(@TypeOf(v))),
    };
}

/// What a row says: null for a heading, which says nothing beside its label; dim for a value
/// that could not be had.
const Said = struct { text: ?[]const u8, dim: bool = false };

fn networkValue(row: menus.NetworkRow, peer: ?*const Outgoing, buf: []u8) Said {
    const connected = if (peer) |p| p.state == .present else false;
    return switch (row) {
        .client => .{ .text = if (peer) |p| switch (p.state) {
            .none => "DISCONNECTED",
            .reaching => "CONNECTING",
            .present => "CONNECTED",
        } else "DISCONNECTED", .dim = !connected },
        .server => if (peer) |p| (if (p.state != .none) .{ .text = if (p.name.len == 0) "UNNAMED" else p.name.slice() } else none()) else none(),
        .endpoint => if (peer) |p| (if (p.state != .none) .{ .text = dotted(buf, p.address) } else none()) else none(),
        .port => if (peer) |p| (if (p.state != .none) .{ .text = print(buf, "{d}", .{p.port}) } else none()) else none(),
        .files => .{ .text = if (connected) "BROWSE SERVER" else "NO SERVER", .dim = !connected },
    };
}

/// An INFO row's label: a heading's is the whole of it.
fn labelOf(row: InfoRow) []const u8 {
    return switch (row) {
        .versions => "VERSIONS",
        .build => "BUILD",
        .kernel => "KERNEL",
        .loader => "BOOT LOADER",
        .hardware => "HARDWARE",
        .link_erp => "LINK ERP",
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

/// Places of the core's commit BUILD shows after the program's own, so the row fits.
const core_shown = 7;

/// What an INFO row says, written into `buf` where it is made.
fn value(row: InfoRow, v: *const info.Versions, s: *const info.Status, pairing: ?*const scene.pairing.Pairing, buf: []u8) Said {
    return switch (row) {
        .versions, .hardware, .network => .{ .text = null },
        .build => .{ .text = print(buf, "{s} CORE {s}{s}", .{ v.build.slice(), v.core.slice()[0..@min(v.core.len, core_shown)], if (v.changed) " CHANGED" else "" }) },
        .kernel => if (v.kernel.len == 0) none() else .{ .text = v.kernel.slice() },
        .loader => if (v.loader) |*l| .{ .text = if (v.loader_build) |*b| print(buf, "{s} {s}", .{ std.mem.trimEnd(u8, l.slice(), " "), b.slice() }) else l.slice() } else none(),
        .link_erp => if (s.replies[@backingInt(board.links.Id.erp)] == 0) link(0, buf) else .{ .text = print(buf, "{d}/S OUTPUTS {s}", .{ s.replies[@backingInt(board.links.Id.erp)], if (s.outputs_open) "OPEN" else "NOT OPEN" }) },
        .link_mixer => link(s.replies[@backingInt(board.links.Id.mixer)], buf),
        .link_jog_l => jogLink(s.jogs[@backingInt(board.Deck.left)], buf),
        .link_jog_r => jogLink(s.jogs[@backingInt(board.Deck.right)], buf),
        .sound => .{ .text = print(buf, "{s} {s} UNDERRUNS {d}", .{ phaseName(s.sound[@backingInt(board.Deck.left)].phase), phaseName(s.sound[@backingInt(board.Deck.right)].phase), s.sound[@backingInt(board.Deck.left)].underruns +| s.sound[@backingInt(board.Deck.right)].underruns }) },
        .display => if (s.refresh_us == 0) none() else blk: {
            // refreshes a second to a tenth: a million microseconds over the refresh, tenfold
            const tenths = (10 * std.time.us_per_s + s.refresh_us / 2) / s.refresh_us;
            break :blk .{ .text = print(buf, "{d}.{d} HZ REPEATED {d}", .{ tenths / 10, tenths % 10, s.repeated }) };
        },
        .touch => if (s.touch) .{ .text = "FOUND" } else .{ .text = "NOT FOUND", .dim = true },
        .usb_1 => drive(&s.drives[@backingInt(board.usb.Socket.usb_1)], buf),
        .usb_2 => drive(&s.drives[@backingInt(board.usb.Socket.usb_2)], buf),
        .temperature => if (s.temperature_mc) |mc| blk: {
            const tenths = @divFloor(mc + 50, 100);
            break :blk .{ .text = print(buf, "{s}{d}.{d} C", .{ if (tenths < 0) "-" else "", @abs(tenths) / 10, @abs(tenths) % 10 }) };
        } else none(),
        .ethernet => if (s.network) |*n| .{ .text = switch (n.state) {
            .up => if (n.speed_mbps) |mbps| print(buf, "{s} UP {d} MB/S", .{ n.name.slice(), mbps }) else print(buf, "{s} UP", .{n.name.slice()}),
            .down => print(buf, "{s} DOWN", .{n.name.slice()}),
            .other => print(buf, "{s} NOT READY", .{n.name.slice()}),
        } } else .{ .text = "NOT FOUND", .dim = true },
        .address => if (s.network) |*n| (if (n.address) |a| .{ .text = dotted(buf, a) } else .{ .text = "NONE", .dim = true }) else none(),
        .peer => if (pairing) |p| (if (p.paired == null) .{ .text = "NONE", .dim = true } else if (p.paired_name.len == 0) .{ .text = "UNNAMED" } else .{ .text = p.paired_name.slice() }) else .{ .text = "NOT SERVING", .dim = true },
    };
}

/// An IPv4 address, its four bytes dotted.
fn dotted(buf: []u8, a: [4]u8) []const u8 {
    return print(buf, "{d}.{d}.{d}.{d}", .{ a[0], a[1], a[2], a[3] });
}

fn none() Said {
    return .{ .text = "--", .dim = true };
}

fn print(buf: []u8, comptime fmt: []const u8, args: anytype) []const u8 {
    return std.fmt.bufPrint(buf, fmt, args) catch buf;
}

/// A deck's jog link: its replies a second, or that it said nothing; the display frames
/// written it a second, when any; and when it was opened again after its node went, or the
/// driver dropped replies, how often.
fn jogLink(j: info.JogLink, buf: []u8) Said {
    if (j.replies == 0) return .{ .text = "SILENT", .dim = true };
    var at = std.Io.Writer.fixed(buf);
    at.print("{d}/S", .{j.replies}) catch {};
    if (j.drawn != 0) at.print(" DRAWN {d}/S", .{j.drawn}) catch {};
    const reopened = j.opens -| 1;
    if (reopened != 0) at.print(" REOPENED {d}", .{reopened}) catch {};
    if (j.gaps != 0) at.print(" GAPS {d}", .{j.gaps}) catch {};
    return .{ .text = at.buffered() };
}

/// A link's replies a second, or that it said nothing.
fn link(per_second: u32, buf: []u8) Said {
    if (per_second == 0) return .{ .text = "SILENT", .dim = true };
    return .{ .text = print(buf, "{d}/S", .{per_second}) };
}

fn phaseName(phase: ?engine.report.Phase) []const u8 {
    const p = phase orelse return "--";
    return switch (p) {
        .running => "RUNNING",
        .suspended => "SUSPENDED",
        .trying => "TRYING",
        .fading => "FADING",
        .opened => "OPENED",
        .done => "DONE",
        .failed => "FAILED",
    };
}

/// A socket's drive, by what the disk thread last said of it.
fn drive(state: *const volume.State, buf: []u8) Said {
    const word = std.meta.activeTag(state.*).word();
    const name = switch (state.*) {
        .absent => return .{ .text = word, .dim = true },
        .refused => |r| {
            var why: [core.Refusal.max_word_bytes]u8 = undefined;
            return .{ .text = print(buf, "{s} {s} {s}", .{ word, r.name.slice(), r.why.capitals(&why) }) };
        },
        .checking, .present, .ejected, .stuck => |*n| n.slice(),
        inline .mounting, .leaving => |*of| of.name.slice(),
    };
    return .{ .text = print(buf, "{s} {s}", .{ word, name }) };
}

const testing = std.testing;

/// A deck's report with this load, transport and tempo, and nothing else said: for the tests.
fn reported(loaded: ?Loaded, transport: core.deck.model.Transport, tempo: i32) engine.Report {
    return .{ .view = .{ .at = .{ .frame = 0 }, .of = loaded, .frames = 0, .tempo = tempo, .transport = transport }, .clock = undefined, .written = 0, .step = 0, .phase = .running };
}

fn held(loaded: Loaded, name: []const u8) lane.Track {
    return .{ .loaded = loaded, .frames = 44_100, .name = .cut(name) };
}

test "a deck is shown from its report and its lane: the lane's name, the report's transport and tempo" {
    const first: Loaded = .{ .lane = 0, .load = 7 };
    const said: lane.Said = .{ .held = .{ .ready = held(first, "tone.wav") } };
    const playing_fast = deckView(&reported(first, .playing, 30_000), &said, &.{}, &.{}, null, null, 0);
    try testing.expectEqualStrings("tone.wav", playing_fast.name);
    try testing.expect(playing_fast.playing);
    try testing.expectEqual(@as(i32, 30_000), playing_fast.tempo_ppm);
    try testing.expect(!deckView(&reported(first, .stopped, 0), &said, &.{}, &.{}, null, null, 0).playing);
    // a track whose volume has left is still the deck's
    try testing.expectEqualStrings("tone.wav", deckView(&reported(first, .stopped, 0), &.{ .held = .{ .gone = held(first, "tone.wav") } }, &.{}, &.{}, null, null, 0).name);
}

test "a deck that holds nothing, or whose lane speaks of another load, shows no track" {
    const first: Loaded = .{ .lane = 0, .load = 7 };
    const next: Loaded = .{ .lane = 0, .load = 8 };
    // the deck is empty, whatever its lane says
    try testing.expectEqual(DeckView{}, deckView(&reported(null, .stopped, 0), &.{ .held = .{ .ready = held(first, "tone.wav") } }, &.{}, &.{}, null, null, 0));
    // the lane is ready with the next load while the deck still plays the one before
    try testing.expectEqual(DeckView{}, deckView(&reported(first, .playing, 0), &.{ .held = .{ .ready = held(next, "other.wav") } }, &.{}, &.{}, null, null, 0));
    // the lane has nothing to say of a track
    try testing.expectEqual(DeckView{}, deckView(&reported(first, .playing, 0), &.{}, &.{}, &.{}, null, null, 0));
}

test "a deck's overview is shown only when it is of the load the deck plays; the mark follows the playhead" {
    const first: Loaded = .{ .lane = 0, .load = 7 };
    const next: Loaded = .{ .lane = 0, .load = 8 };
    const said: lane.Said = .{ .held = .{ .ready = held(first, "tone.wav") } };
    var report = reported(first, .playing, 0);
    report.view.at = .{ .frame = 11_025 };
    report.view.frames = 44_100;
    const shown = deckView(&report, &said, &.{}, &.{}, first, null, 0);
    try testing.expect(shown.overview);
    try testing.expectEqual(@as(u32, 11_025), shown.at);
    try testing.expectEqual(@as(u32, 44_100), shown.frames);
    try testing.expect(!deckView(&report, &said, &.{}, &.{}, next, null, 0).overview);
    try testing.expect(!deckView(&report, &said, &.{}, &.{}, null, null, 0).overview);
}

test "a deck's hot cues, its stored loops and the beats of the loop it plays are shown when the points are of the report's load, the beats only while the report says it loops" {
    const first: Loaded = .{ .lane = 0, .load = 7 };
    const next: Loaded = .{ .lane = 0, .load = 8 };
    const said: lane.Said = .{ .held = .{ .ready = held(first, "tone.wav") } };
    var points: engine.report.Points = .{ .of = first, .loop_beats = 2 };
    points.hot[0] = 0;
    points.hot[5] = 22_050;
    points.loops[7] = .{ .in = 4_410, .out = 8_820 };
    var report = reported(first, .playing, 0);
    report.view.loop = .{ .state = .looping, .in = 100, .out = 88_300 };
    const shown = deckView(&report, &said, &points, &.{}, null, null, 0);
    try testing.expectEqual(points.hot, shown.hot);
    try testing.expectEqual(@as(?core.sinc.Loop, .{ .in = 4_410, .out = 8_820 }), shown.loops[7]);
    try testing.expectEqual(@as(?core.sinc.Loop, null), shown.loops[0]);
    try testing.expectEqual(core.deck.model.LoopView{ .state = .looping, .in = 100, .out = 88_300 }, shown.loop);
    try testing.expectEqual(@as(?i8, 2), shown.loop_beats);
    // the loop left in the report before the points say so: no beats
    report.view.loop.state = .set;
    try testing.expectEqual(@as(?i8, null), deckView(&report, &said, &points, &.{}, null, null, 0).loop_beats);
    // another load's points, as while a track is replaced, and none: nothing of them shown
    report.view.loop.state = .looping;
    points.of = next;
    for ([_]*const engine.report.Points{ &points, &.{} }) |other| {
        const without = deckView(&report, &said, other, &.{}, null, null, 0);
        try testing.expectEqual(@as([core.model.points.hot_cues]?u32, @splat(null)), without.hot);
        try testing.expectEqual(@as([core.model.points.loops]?core.sinc.Loop, @splat(null)), without.loops);
        try testing.expectEqual(core.deck.model.LoopView{ .state = .looping, .in = 100, .out = 88_300 }, without.loop);
    }
}

test "a lane's asked load is the deck's next, whether or not it holds a track" {
    const first: Loaded = .{ .lane = 0, .load = 7 };
    // nothing held, a file being loaded: no track, its next named, whether the deck's report
    // names no load or one
    const loading_only: lane.Said = .{ .asked = .{ .loading = .{ .name = .cut("next.wav") } } };
    for ([_]?Loaded{ null, first }) |of| {
        const empty = deckView(&reported(of, .stopped, 0), &loading_only, &.{}, &.{}, null, null, 0);
        try testing.expectEqualStrings("", empty.name);
        try testing.expectEqualStrings("next.wav", empty.next.loading);
    }
    // a track held and playing, the next refused: the track as it was, and why
    const refused: lane.Said = .{ .held = .{ .ready = held(first, "tone.wav") }, .asked = .{ .refused = .{ .why = .unsupported_rate } } };
    const held_on = deckView(&reported(first, .playing, 0), &refused, &.{}, &.{}, null, null, 0);
    try testing.expectEqualStrings("tone.wav", held_on.name);
    try testing.expectEqual(core.Refusal.unsupported_rate, held_on.next.refused);
}

const versions: info.Versions = .{ .build = .cut("0123456789ab"), .changed = true, .core = .cut("981a693fa685"), .kernel = .cut("6.6.0-xz"), .loader = .cut("2026.10-xdj-xz-dev ") };

test "INFO's rows from the top: a heading, then each version, the loader's build beside its version" {
    var rows: Rows = .{};
    const got = menuRows(.info, .{ .versions = &versions, .status = &.{} }, &rows);
    try testing.expectEqual(@as(usize, menus.rows(.info)), got.len);
    try testing.expectEqualStrings("VERSIONS", got[0].label);
    try testing.expectEqual(@as(?[]const u8, null), got[0].value);
    try testing.expectEqualStrings("BUILD", got[1].label);
    try testing.expectEqualStrings("0123456789ab CORE 981a693 CHANGED", got[1].value.?);
    try testing.expectEqualStrings("6.6.0-xz", got[2].value.?);
    try testing.expectEqualStrings("BOOT LOADER", got[3].label);
    try testing.expectEqualStrings("2026.10-xdj-xz-dev ", got[3].value.?);
    try testing.expectEqualStrings("TEMPERATURE", got[14].label);
    try testing.expectEqualStrings("PEER", got[18].label);
    var built = versions;
    built.loader_build = .cut("386283b6");
    try testing.expectEqualStrings("2026.10-xdj-xz-dev 386283b6", menuRows(.info, .{ .versions = &built, .status = &.{} }, &rows)[3].value.?);
    // each row's text is its own: the build's is not overwritten by the loader's
    try testing.expectEqualStrings("0123456789ab CORE 981a693 CHANGED", rows.rows[1].value.?);
}

test "what each row says of the hardware and the network, and dim where nothing could be had" {
    var buf: [scene.menu.value_chars]u8 = undefined;
    const nothing: info.Status = .{};
    // nothing said yet: links silent, no refresh, no touch, empty sockets, no zone, no network
    try testing.expectEqual(Said{ .text = "SILENT", .dim = true }, value(.link_mixer, &versions, &nothing, null, &buf));
    try testing.expectEqualStrings("--", value(.display, &versions, &nothing, null, &buf).text.?);
    try testing.expectEqualStrings("NOT FOUND", value(.touch, &versions, &nothing, null, &buf).text.?);
    try testing.expectEqualStrings("EMPTY", value(.usb_2, &versions, &nothing, null, &buf).text.?);
    try testing.expectEqualStrings("--", value(.temperature, &versions, &nothing, null, &buf).text.?);
    try testing.expectEqualStrings("NOT FOUND", value(.ethernet, &versions, &nothing, null, &buf).text.?);
    try testing.expect(value(.address, &versions, &nothing, null, &buf).dim);
    try testing.expectEqual(@as(?[]const u8, null), value(.hardware, &versions, &nothing, null, &buf).text);
    // a working unit
    var s: info.Status = .{ .refresh_us = 16_667, .repeated = 3, .touch = true, .temperature_mc = 48_250 };
    s.replies[@backingInt(board.links.Id.mixer)] = 500;
    s.sound = .{ .{ .phase = .running, .underruns = 1 }, .{ .phase = .running, .underruns = 2 } };
    s.drives[0] = .{ .present = volume.Name.of("sda1").? };
    s.network = .{ .name = .cut("eth0"), .state = .up, .speed_mbps = 100, .address = .{ 10, 0, 0, 7 } };
    try testing.expectEqualStrings("500/S", value(.link_mixer, &versions, &s, null, &buf).text.?);
    // the erp controller's link with the outputs as last confirmed
    s.replies[@backingInt(board.links.Id.erp)] = 500;
    try testing.expectEqualStrings("500/S OUTPUTS NOT OPEN", value(.link_erp, &versions, &s, null, &buf).text.?);
    s.outputs_open = true;
    try testing.expectEqualStrings("500/S OUTPUTS OPEN", value(.link_erp, &versions, &s, null, &buf).text.?);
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

test "the longest the program says in each row is whole in the value's room; a name given it may be cut" {
    const room = scene.menu.value_chars;
    try testing.expectEqual(54, room);
    // wider than the room, so that a value past it is seen whole and not as it was cut
    var buf: [2 * room]u8 = undefined;
    const most = std.math.maxInt(u32);
    var longest = versions;
    longest.loader = .cut("2026.10-xdj-xz-00042-g386283b6f1-dirty");
    longest.loader_build = .cut("386283b6-dirty");
    var s: info.Status = .{ .outputs_open = false, .refresh_us = 1, .repeated = most, .temperature_mc = -48_250 };
    s.replies = @splat(most);
    // five figures of a jog's four counts, more than a second has of any
    s.jogs = @splat(.{ .replies = 10_000, .drawn = 10_000, .opens = 10_001, .gaps = 10_000 });
    s.sound = @splat(.{ .phase = .suspended, .underruns = most });
    s.drives = @splat(.{ .refused = .{ .name = volume.Name.of("sda12").?, .why = .not_mounted } });
    s.network = .{ .name = .cut("eth0"), .state = .up, .speed_mbps = 10_000, .address = @splat(255) };
    for (std.enums.values(InfoRow)) |row| {
        const text = value(row, &longest, &s, null, &buf).text orelse continue;
        testing.expect(text.len <= room) catch |e| {
            std.debug.print("{s}: {d} characters: {s}\n", .{ @tagName(row), text.len, text });
            return e;
        };
    }
}

test "INFO says how a socket's drive stands, and its device's name" {
    var buf: [64]u8 = undefined;
    const name = volume.Name.of("sda1").?;
    for ([_]struct { volume.State, []const u8 }{
        .{ .{ .checking = name }, "CHECKING sda1" },
        .{ .{ .mounting = .{ .name = name } }, "MOUNTING sda1" },
        .{ .{ .present = name }, "PRESENT sda1" },
        .{ .{ .leaving = .{ .name = name, .why = .ejected } }, "LEAVING sda1" },
        .{ .{ .ejected = name }, "EJECTED sda1" },
        .{ .{ .stuck = name }, "STUCK sda1" },
    }) |case| {
        const said = drive(&case[0], &buf);
        try testing.expectEqualStrings(case[1], said.text.?);
        try testing.expect(!said.dim);
    }
    try testing.expectEqual(Said{ .text = "EMPTY", .dim = true }, drive(&.absent, &buf));
}

test "INFO says why what is in a socket is not a drive, each reason its own" {
    var buf: [64]u8 = undefined;
    inline for (.{ .{ .not_exfat, "NOT EXFAT" }, .{ .unreadable, "UNREADABLE" }, .{ .not_mounted, "NOT MOUNTED" } }) |case| {
        const state: volume.State = .{ .refused = .{ .name = volume.Name.of("sda1").?, .why = case[0] } };
        try testing.expectEqualStrings("REFUSED sda1 " ++ case[1], drive(&state, &buf).text.?);
    }
}

test "INFO's jog links, from each deck's own counts: replies a second, and when reopened or dropping, how often" {
    var buf: [scene.menu.value_chars]u8 = undefined;
    var s: info.Status = .{};
    try testing.expectEqual(Said{ .text = "SILENT", .dim = true }, value(.link_jog_l, &versions, &s, null, &buf));
    s.jogs[0] = .{ .replies = 500, .opens = 1 };
    try testing.expectEqualStrings("500/S", value(.link_jog_l, &versions, &s, null, &buf).text.?);
    s.jogs[1] = .{ .replies = 498, .opens = 3, .gaps = 7 };
    try testing.expectEqualStrings("498/S REOPENED 2 GAPS 7", value(.link_jog_r, &versions, &s, null, &buf).text.?);
    s.jogs[1].gaps = 0;
    try testing.expectEqualStrings("498/S REOPENED 2", value(.link_jog_r, &versions, &s, null, &buf).text.?);
    s.jogs[1] = .{ .replies = 498, .opens = 1, .gaps = 4 };
    try testing.expectEqualStrings("498/S GAPS 4", value(.link_jog_r, &versions, &s, null, &buf).text.?);
    // the display frames the controls thread wrote it a second
    s.jogs[1].drawn = 93;
    try testing.expectEqualStrings("498/S DRAWN 93/S GAPS 4", value(.link_jog_r, &versions, &s, null, &buf).text.?);
    // the controls thread's replies of the jog links say nothing of them now
    s.replies[@backingInt(board.links.Id.jog_l)] = 0;
    try testing.expectEqualStrings("500/S", value(.link_jog_l, &versions, &s, null, &buf).text.?);
}

test "INFO's PEER: the last desktop paired by its name, none, unnamed, or not serving" {
    var buf: [scene.menu.value_chars]u8 = undefined;
    const s: info.Status = .{};
    try testing.expectEqual(Said{ .text = "NOT SERVING", .dim = true }, value(.peer, &versions, &s, null, &buf));
    var p: scene.pairing.Pairing = .{};
    try testing.expectEqual(Said{ .text = "NONE", .dim = true }, value(.peer, &versions, &s, &p, &buf));
    p.paired = .from(0xA);
    try testing.expectEqualStrings("UNNAMED", value(.peer, &versions, &s, &p, &buf).text.?);
    p.paired_name = .cut("lee's laptop");
    try testing.expectEqualStrings("lee's laptop", value(.peer, &versions, &s, &p, &buf).text.?);
}

test "NETWORK shows the outgoing authenticated connection, clears stale endpoint fields, and FILES is a row to touch" {
    var connection: Outgoing = .{ .state = .present, .name = .cut("STUDIO"), .port = 5640, .address = .{ 192, 0, 2, 1 } };
    // The address is synthetic, in the documentation range.
    var rows: Rows = .{};
    const got = menuRows(.network, .{ .versions = &versions, .status = &.{}, .connection = &connection }, &rows);
    try testing.expectEqualStrings("CONNECTED", got[0].value.?);
    try testing.expectEqualStrings("STUDIO", got[1].value.?);
    try testing.expectEqualStrings("192.0.2.1", got[2].value.?);
    try testing.expectEqualStrings("5640", got[3].value.?);
    try testing.expect(got[4].touch and !got[3].touch);
    connection.state = .none;
    var buf: [scene.menu.value_chars]u8 = undefined;
    try testing.expectEqualStrings("--", networkValue(.endpoint, &connection, &buf).text.?);
    try testing.expectEqualStrings("--", networkValue(.server, &connection, &buf).text.?);
    try testing.expectEqual(Said{ .text = "NO SERVER", .dim = true }, networkValue(.files, &connection, &buf));
}

test "MIXER: the mixer's seven settings, each a row to touch, saying the value the controller holds" {
    var rows: Rows = .{};
    // the defaults, the unit's as recorded
    const want = [_][2][]const u8{
        .{ "CH FADER", "CURVE 2" }, .{ "CROSSFADER", "CURVE 2" }, .{ "MASTER ATT", "0DB" },
        .{ "BOOTH ATT", "0DB" },    .{ "EQ CURVE", "EQUALIZER" }, .{ "MASTER EQ", "MASTER" },
        .{ "LIMITER", "ON" },
    };
    const got = menuRows(.mixer, .{ .versions = &versions, .status = &.{} }, &rows);
    try testing.expectEqual(want.len, got.len);
    for (want, got) |w, row| {
        try testing.expectEqualStrings(w[0], row.label);
        try testing.expectEqualStrings(w[1], row.value.?);
        try testing.expect(row.touch);
    }
    // each other value
    const other = menuRows(.mixer, .{ .versions = &versions, .status = &.{}, .mixer = .{ .channel_fader_curve = .curve3, .crossfader_curve = .curve1, .master_attenuator = .minus12db, .booth_attenuator = .minus6db, .eq_curve = .isolator, .master_eq = .master_out_and_booth, .peak_limiter = false } }, &rows);
    for ([_][]const u8{ "CURVE 3", "CURVE 1", "-12DB", "-6DB", "ISOLATOR", "MASTER+BOOTH", "OFF" }, other) |v, row| {
        try testing.expectEqualStrings(v, row.value.?);
    }
    // where the master attenuator stands not known: its row says so, and no other row moves
    const left = menuRows(.mixer, .{ .versions = &versions, .status = &.{}, .attenuator_left = true }, &rows);
    for (want, left, 0..) |w, row, i| try testing.expectEqualStrings(if (i == 2) "AS LEFT" else w[1], row.value.?);
}

test "SYSTEM's PAIR and DECK's two: rows to touch, saying what they do or hold" {
    var rows: Rows = .{};
    const pair = menuRows(.system, .{ .versions = &versions, .status = &.{}, .pairing = &.{} }, &rows)[0];
    try testing.expectEqualStrings("PAIR", pair.label);
    try testing.expectEqualStrings("WITH THE DESKTOP", pair.value.?);
    try testing.expect(pair.touch and !pair.dim);
    const not_serving = menuRows(.system, .{ .versions = &versions, .status = &.{} }, &rows)[0];
    try testing.expectEqualStrings("NOT SERVING", not_serving.value.?);
    try testing.expect(not_serving.dim);
    const jog = menuRows(.deck, .{ .versions = &versions, .status = &.{}, .jog_display = .artwork }, &rows)[0];
    try testing.expectEqualStrings("JOG DISPLAY", jog.label);
    try testing.expectEqualStrings("ARTWORK", jog.value.?);
    try testing.expect(jog.touch);
    for ([_]bool{ true, false }, [_][]const u8{ "ON", "OFF" }) |on, said| {
        const warning = menuRows(.deck, .{ .versions = &versions, .status = &.{}, .end_warning = on }, &rows)[1];
        try testing.expectEqualStrings("END WARNING", warning.label);
        try testing.expectEqualStrings(said, warning.value.?);
        try testing.expect(warning.touch);
    }
}

test "a deck's grid is its lane's file's when the marks are of the report's load; what its pads do is its report's, its SLIP and its QUANTIZE too" {
    const first: Loaded = .{ .lane = 0, .load = 7 };
    const next: Loaded = .{ .lane = 0, .load = 8 };
    const said: lane.Said = .{ .held = .{ .ready = held(first, "tone.wav") } };
    var report = reported(first, .playing, 0);
    report.view.pads = .slip_loop;
    report.view.slip_on = true;
    report.view.quantize = true;
    var file: lane.Marks = .{ .of = first };
    file.marks.grid = .{ .tempo = core.units.beatFramesFromMicroBpm(44_100, 120_000_000) };
    const shown = deckView(&report, &said, &.{}, &file, null, null, 0);
    try testing.expectEqual(@as(?*const core.model.grid.Grid, &file.marks.grid), shown.grid);
    try testing.expectEqual(@as(?core.deck.sent.PadMode, .slip_loop), shown.pads);
    try testing.expect(shown.quantize);
    try testing.expect(shown.slip);
    // another load's marks, as while a track is replaced, and none: no grid
    file.of = next;
    for ([_]*const lane.Marks{ &file, &.{} }) |other| {
        const without = deckView(&report, &said, &.{}, other, null, null, 0);
        try testing.expectEqual(@as(?*const core.model.grid.Grid, null), without.grid);
        try testing.expectEqual(@as(?core.deck.sent.PadMode, .slip_loop), without.pads);
        try testing.expect(without.quantize);
        try testing.expect(without.slip);
    }
}
