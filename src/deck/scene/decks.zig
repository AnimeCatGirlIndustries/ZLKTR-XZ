//! The decks' view: the screen with a column down each side and the two decks side by side
//! between them, each with a band at its top that names its track, says whether it plays
//! and gives its tempo, and under it, along the deck's outer edge, the whole track's
//! waveform with a mark where the playhead is. xzii's areas (its ui/Controller.zig,
//! ui/layout.zig and ui/view.zig); the lanes' scrolling waveforms come after.
//!
//! `build` is the whole of it: a list made from what it is given and nothing else.
const std = @import("std");
const draw = @import("draw");
const board = @import("board");
const config = @import("../config.zig");
const engine = @import("../engine/root.zig");
const lane = @import("../disk/lane.zig");
const Loaded = @import("../arena/root.zig").Loaded;
const palette = @import("palette.zig");
const face = @import("face.zig");

const Rect = draw.Rect;
const whole = draw.cmd.whole;

/// What the view shows of a deck: what the draw thread reads of it each frame.
pub const Deck = struct {
    /// The name of the track the deck holds; empty for a deck that holds none. Read during
    /// `build` and not kept.
    name: []const u8 = "",
    playing: bool = false,
    /// The deck's tempo as it was last sent: parts a million from the track's own speed, as
    /// the deck reports it.
    tempo_ppm: i32 = 0,
    /// Whether the frame has the deck's track's overview, as waveform source the deck's
    /// number.
    overview: bool = false,
    /// The playhead and the track's length, in the arena's frames: where the mark is.
    at: u32 = 0,
    frames: u32 = 0,
};

/// What the view shows of a deck, from what the deck's thread reports and what the disk
/// thread says of the deck's lane. A deck that holds nothing shows nothing. The track's
/// name is the lane's only when the lane's load is the one the report's playhead is of:
/// while a track is being replaced the two may be of different loads, and a name is not
/// shown over another track's deck; so with the overview, `overview_of` being the load the
/// published overview is of. The name is read from `said`, which must stay as it is until
/// the frame is built.
pub fn of(report: *const engine.Report, said: *const lane.Said, overview_of: ?Loaded) Deck {
    const loaded = report.of orelse return .{};
    const track: *const lane.Track = switch (said.*) {
        .ready, .gone => |*t| t,
        .empty, .loading, .refused => return .{},
    };
    if (!std.meta.eql(track.loaded, loaded)) return .{};
    return .{
        .name = track.name.slice(),
        .playing = switch (report.transport) {
            .playing => true,
            .stopped => false,
        },
        .tempo_ppm = report.tempo,
        .overview = if (overview_of) |o| std.meta.eql(o, loaded) else false,
        .at = report.at.frame,
        .frames = report.frames,
    };
}

const screen: Rect = .{ .x = 0, .y = 0, .w = config.panel.width, .h = config.panel.height };
const flank = config.screen.flank_width;
/// The column down each side of the screen.
const left_flank: Rect = .{ .x = 0, .y = 0, .w = flank, .h = screen.h };
const right_flank: Rect = .{ .x = screen.w - flank, .y = 0, .w = flank, .h = screen.h };
/// A deck's half of what is between them.
const half_w: u16 = (screen.w - 2 * flank) / board.decks;

/// The band at the top of a deck's half: the left deck's half is the left one.
fn band(deck: board.Deck) Rect {
    return .{ .x = @intCast(flank + @as(u16, @backingInt(deck)) * half_w), .y = 0, .w = half_w, .h = config.screen.header_height };
}

/// The strip along a deck's outer edge under its band that shows the whole track: the left
/// deck's on its left, the right's on its right, so the decks mirror.
fn strip(deck: board.Deck) Rect {
    const b = band(deck);
    const w = config.screen.overview_width;
    return .{
        .x = switch (deck) {
            .left => b.x,
            .right => b.x + @as(i16, half_w - w),
        },
        .y = config.screen.header_height,
        .w = w,
        .h = screen.h - config.screen.header_height,
    };
}

/// The band holds three lines of text, the space left over shared above, between and below.
const lines = 3;
const pad = (config.screen.header_height - lines * face.line) / (lines + 1);
/// The width a line of the band has for text.
const text_w = half_w - 2 * pad;

const playing = "PLAY";
const paused = "PAUSE";
/// Characters of a tempo at most: a sign, two digits, a point, two digits, a percent.
const tempo_chars = 7;

/// The frame at its largest, which the list is made to hold: the screen, the two columns,
/// and for each deck its band, its track's name, whether it plays, its tempo, its strip and
/// the strip's mark.
pub const worst = struct {
    pub const commands = 3 + board.decks * (1 + 3 + 2);
    pub const glyphs = board.decks * (text_w / face.advance + @max(playing.len, paused.len) + tempo_chars);
};

pub const List = draw.List(.{ .commands = worst.commands, .glyphs = worst.glyphs });

/// The frame for these decks, written into `list` from nothing.
pub fn build(list: *List, decks: *const [board.decks]Deck) void {
    list.reset();
    list.fill(screen, palette.background, whole);
    list.fill(left_flank, palette.column, whole);
    list.fill(right_flank, palette.column, whole);
    for (decks, std.enums.values(board.Deck)) |*deck, which| {
        const b = band(which);
        list.fill(b, palette.column, whole);
        // a deck that holds no track says nothing
        if (deck.name.len == 0) continue;
        const x = b.x + pad;
        const second = b.y + 2 * pad + face.line;
        list.text(&face.face, x, b.y + pad, deck.name, text_w, palette.label, whole);
        list.text(&face.face, x, second, if (deck.playing) playing else paused, text_w, palette.label, whole);
        var buf: [tempo_chars]u8 = undefined;
        const tempo = tempoText(deck.tempo_ppm, &buf);
        const right: i16 = @intCast(@as(i32, b.x) + half_w - pad - draw.text.measure(&face.face, tempo));
        list.text(&face.face, right, second, tempo, text_w, palette.label, whole);
        // the whole track down its strip, the deck's number its source; and where the
        // playhead is on it: a mark as far down the strip as the playhead is into the track
        const s = strip(which);
        if (deck.overview) list.wave(s, @backingInt(which), palette.overview, whole);
        if (deck.frames != 0) {
            const mark = config.screen.marker_height;
            const down: u32 = @intCast(@as(u64, @min(deck.at, deck.frames)) * (s.h - mark) / deck.frames);
            list.fill(.{ .x = s.x, .y = s.y + @as(i16, @intCast(down)), .w = s.w, .h = mark }, palette.position, whole);
        }
    }
}

/// A tempo as the change from the track's own speed, signed, in percent to two places:
/// "+0.00%" at none. Held to what two digits say.
pub fn tempoText(ppm: i32, out: *[tempo_chars]u8) []const u8 {
    // a hundredth of a percent is a hundred parts a million
    const hundredths: u32 = @min((@abs(ppm) + 50) / 100, 9999);
    const sign: u8 = if (ppm < 0 and hundredths != 0) '-' else '+';
    return std.fmt.bufPrint(out, "{c}{d}.{d:0>2}%", .{ sign, hundredths / 100, hundredths % 100 }) catch unreachable;
}

const testing = std.testing;
const Cmd = draw.Cmd;

fn fill(rect: Rect, ink: draw.Ink) Cmd {
    return .{ .op = .fill, .ink = ink, .cover = whole, .source = 0, .rect = rect, .first = 0, .count = 0 };
}

test "two decks that hold nothing: the screen, the two columns and each deck's band, and no text" {
    var list: List = .empty;
    build(&list, &.{ .{}, .{} });
    try testing.expectEqualSlices(Cmd, &.{
        fill(.{ .x = 0, .y = 0, .w = 800, .h = 480 }, palette.background),
        fill(.{ .x = 0, .y = 0, .w = 120, .h = 480 }, palette.column),
        fill(.{ .x = 680, .y = 0, .w = 120, .h = 480 }, palette.column),
        fill(.{ .x = 120, .y = 0, .w = 280, .h = 56 }, palette.column),
        fill(.{ .x = 400, .y = 0, .w = 280, .h = 56 }, palette.column),
    }, list.items());
    try testing.expectEqual(@as(usize, 0), list.placed().len);
}

test "a deck that holds a track: its name on the band's first line, whether it plays and its tempo on the second" {
    var list: List = .empty;
    // the right deck, playing a track named in four characters, three percent fast
    build(&list, &.{ .{}, .{ .name = "LOOP", .playing = true, .tempo_ppm = 30_000 } });
    const got = list.items();
    try testing.expectEqual(@as(usize, 5 + 3), got.len);
    // the name: two pixels in from the band's corner, four glyphs a cell each
    try testing.expectEqual(Cmd{ .op = .glyphs, .ink = palette.label, .cover = whole, .source = 0, .rect = .{ .x = 402, .y = 2, .w = 48, .h = 16 }, .first = 0, .count = 4 }, got[5]);
    // "PLAY", under it
    try testing.expectEqual(Rect{ .x = 402, .y = 20, .w = 48, .h = 16 }, got[6].rect);
    try testing.expectEqual(@as(u16, 4), got[6].count);
    // "+3.00%", six glyphs, ending two pixels from the band's right edge
    try testing.expectEqual(Rect{ .x = 680 - 2 - 6 * 12, .y = 20, .w = 6 * 12, .h = 16 }, got[7].rect);
    try testing.expectEqual(@as(u16, 6), got[7].count);
    try testing.expectEqual(@as(u16, '+'), list.placed()[got[7].first].glyph);
}

test "a deck that holds a track and does not play says so" {
    var list: List = .empty;
    build(&list, &.{ .{ .name = "A" }, .{} });
    const state = list.items()[5];
    try testing.expectEqual(@as(u16, paused.len), state.count);
    try testing.expectEqual(@as(u16, 'P'), list.placed()[state.first].glyph);
    try testing.expectEqual(@as(u16, 'A'), list.placed()[state.first + 1].glyph);
}

test "a name longer than the band is cut to it" {
    var list: List = .empty;
    build(&list, &.{ .{ .name = "A TRACK WITH A NAME LONGER THAN ITS BAND.WAV" }, .{} });
    const name = list.items()[4];
    // 276 pixels of text are 23 glyphs' room; the name's first 23 characters, "A TRACK WITH A
    // NAME LON", hold five spaces
    try testing.expectEqual(@as(u16, 23 * 12), name.rect.w);
    try testing.expectEqual(@as(u16, 23 - 5), name.count);
    try testing.expect(@as(i32, name.rect.x) + name.rect.w <= 400 - 2);
}

test "the frame at its largest fits the list: nothing is dropped" {
    var list: List = .empty;
    // names with no space in them, longer than a band; a tempo of the most characters
    const name: [64]u8 = @splat('W');
    const full: Deck = .{ .name = &name, .playing = false, .tempo_ppm = -150_000, .overview = true, .at = 1, .frames = 2 };
    build(&list, &.{ full, full });
    try testing.expectEqual(@as(u32, 0), list.dropped);
    try testing.expectEqual(@as(usize, worst.commands), list.items().len);
    try testing.expectEqual(@as(usize, worst.glyphs), list.placed().len);
}

test "the same decks are the same list" {
    var a: List = .empty;
    var b: List = .empty;
    const decks: [board.decks]Deck = .{ .{ .name = "ONE", .playing = true }, .{ .name = "TWO", .tempo_ppm = -12_345 } };
    build(&a, &decks);
    build(&b, &decks);
    try testing.expectEqualSlices(Cmd, a.items(), b.items());
    try testing.expectEqualSlices(draw.text.Placed, a.placed(), b.placed());
}

test "a tempo is its change in percent to two places, signed" {
    var buf: [tempo_chars]u8 = undefined;
    try testing.expectEqualStrings("+0.00%", tempoText(0, &buf));
    try testing.expectEqualStrings("+3.00%", tempoText(30_000, &buf));
    try testing.expectEqualStrings("-1.23%", tempoText(-12_345, &buf));
    // to the nearest hundredth, and nothing is not negative
    try testing.expectEqualStrings("+0.01%", tempoText(50, &buf));
    try testing.expectEqualStrings("+0.00%", tempoText(-49, &buf));
    // the slider's range is a tenth either way; whatever is sent, two digits are said
    try testing.expectEqualStrings("-10.00%", tempoText(-100_000, &buf));
    try testing.expectEqualStrings("+99.99%", tempoText(std.math.maxInt(i32), &buf));
    try testing.expectEqualStrings("-99.99%", tempoText(std.math.minInt(i32), &buf));
}

/// A deck's report with this load, transport and tempo, and nothing else said: for the tests.
fn reported(loaded: ?Loaded, transport: engine.deck.Transport, tempo: i32) engine.Report {
    return .{ .clock = undefined, .written = 0, .at = .{ .frame = 0 }, .step = 0, .of = loaded, .frames = 0, .tempo = tempo, .transport = transport, .starved = 0, .phase = .running };
}

fn held(loaded: Loaded, name: []const u8) lane.Track {
    return .{ .request = 1, .loaded = loaded, .frames = 44_100, .name = .of(name) };
}

test "a deck is shown from its report and its lane: the lane's name, the report's transport and tempo" {
    const first: Loaded = .{ .lane = 0, .load = 7 };
    const said: lane.Said = .{ .ready = held(first, "tone.wav") };
    const playing_fast = of(&reported(first, .playing, 30_000), &said, null);
    try testing.expectEqualStrings("tone.wav", playing_fast.name);
    try testing.expect(playing_fast.playing);
    try testing.expectEqual(@as(i32, 30_000), playing_fast.tempo_ppm);
    try testing.expect(!of(&reported(first, .stopped, 0), &said, null).playing);
    // a track whose volume has left is still the deck's
    try testing.expectEqualStrings("tone.wav", of(&reported(first, .stopped, 0), &.{ .gone = held(first, "tone.wav") }, null).name);
}

test "a deck that holds nothing, or whose lane speaks of another load, shows nothing" {
    const first: Loaded = .{ .lane = 0, .load = 7 };
    const next: Loaded = .{ .lane = 0, .load = 8 };
    // the deck is empty, whatever its lane says
    try testing.expectEqual(Deck{}, of(&reported(null, .stopped, 0), &.{ .ready = held(first, "tone.wav") }, null));
    // the lane is ready with the next load while the deck still plays the one before
    try testing.expectEqual(Deck{}, of(&reported(first, .playing, 0), &.{ .ready = held(next, "other.wav") }, null));
    // the lane has nothing to say of a track
    try testing.expectEqual(Deck{}, of(&reported(first, .playing, 0), &.empty, null));
    try testing.expectEqual(Deck{}, of(&reported(first, .playing, 0), &.{ .loading = .{ .request = 2 } }, null));
}

test "a deck's overview is shown only when it is of the load the deck plays; the mark follows the playhead" {
    const first: Loaded = .{ .lane = 0, .load = 7 };
    const next: Loaded = .{ .lane = 0, .load = 8 };
    const said: lane.Said = .{ .ready = held(first, "tone.wav") };
    var report = reported(first, .playing, 0);
    report.at = .{ .frame = 11_025 };
    report.frames = 44_100;
    const shown = of(&report, &said, first);
    try testing.expect(shown.overview);
    try testing.expectEqual(@as(u32, 11_025), shown.at);
    try testing.expectEqual(@as(u32, 44_100), shown.frames);
    try testing.expect(!of(&report, &said, next).overview);
    try testing.expect(!of(&report, &said, null).overview);
}

test "a deck with its overview: the whole track down the strip on its outer edge, the mark a quarter down when the playhead is a quarter in" {
    var list: List = .empty;
    const deck: Deck = .{ .name = "A", .overview = true, .at = 11_025, .frames = 44_100 };
    build(&list, &.{ deck, deck });
    const got = list.items();
    // after the screen, the columns and the left deck's band and three texts: its strip,
    // on the band's left edge under it, the deck's number its source
    try testing.expectEqual(Cmd{ .op = .wave_whole, .ink = palette.overview, .cover = whole, .source = 0, .rect = .{ .x = 120, .y = 56, .w = 20, .h = 424 }, .first = 0, .count = 0 }, got[7]);
    // the mark: (424 - 2) * 11,025 / 44,100 = 105.5, so 105 rows down the strip
    try testing.expectEqual(fill(.{ .x = 120, .y = 56 + 105, .w = 20, .h = 2 }, palette.position), got[8]);
    // the right deck's strip, on its band's right edge, its source 1
    const right = got[got.len - 2];
    try testing.expectEqual(@as(u8, 1), right.source);
    try testing.expectEqual(draw.Rect{ .x = 680 - 20, .y = 56, .w = 20, .h = 424 }, right.rect);
}

test "a deck at its track's end has its mark at the strip's foot, and with no overview no strip" {
    var list: List = .empty;
    build(&list, &.{ .{ .name = "A", .at = 44_100, .frames = 44_100 }, .{} });
    const got = list.items();
    for (got) |c| try testing.expect(c.op != .wave_whole);
    try testing.expectEqual(fill(.{ .x = 120, .y = 480 - 2, .w = 20, .h = 2 }, palette.position), got[got.len - 2]);
}
