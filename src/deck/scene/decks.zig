//! The decks' view: the screen with a column down each side and the two decks side by side
//! between them, each with a band at its top that names its track, says whether it plays
//! and gives its tempo, and under it, along the deck's outer edge, the whole track's
//! waveform with a mark where the playhead is; beside that strip the deck's lane, its
//! track scrolling past the playhead's line, time running up. One lane a deck.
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
const core = @import("zlktr_core");

const Rect = draw.Rect;
const whole = draw.cmd.whole;

/// What the view shows of a deck: what the draw thread reads of it each frame.
pub const DeckView = struct {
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
    /// Whether the frame has the deck's track's rows about the playhead, as waveform source
    /// `scrollSource`.
    detail: bool = false,
    /// The playhead and the track's length, in the arena's frames: where the mark is.
    at: u32 = 0,
    frames: u32 = 0,
    /// The deck's cue point, in the arena's frames: where CUE takes it.
    cue: u32 = 0,
    /// The deck's loop: its state and ends, in the arena's frames.
    loop: engine.report.Loop = .{},
    /// What the deck's lane says of the load asked of it, beside the track it holds.
    next: Next = .none,
};

/// A load asked of a deck's lane and not yet held: the file's name while it loads, or why it
/// was refused, which stands until the next load is asked. The name is read during `build`
/// and not kept.
pub const Next = union(enum) {
    none,
    loading: []const u8,
    refused: core.Refusal,
};

/// What the view shows of a deck, from what the deck's thread reports and what the disk
/// thread says of the deck's lane. A deck that holds nothing shows nothing. The track's
/// name is the lane's only when the lane's load is the one the report's playhead is of:
/// while a track is being replaced the two may be of different loads, and a name is not
/// shown over another track's deck; so with the overview and the rows about the playhead,
/// `overview_of` and `detail_of` being the loads those published are of. Its place is where
/// it is heard at `lit_ns`, when the playhead's row is lit (`engine.Report.heardFrame`). The name is read
/// from `said`, which must stay as it is until the frame is built.
pub fn of(report: *const engine.Report, said: *const lane.Said, overview_of: ?Loaded, detail_of: ?Loaded, lit_ns: u64) DeckView {
    const next: Next = switch (said.asked) {
        .none => .none,
        .loading => |*l| .{ .loading = l.name.slice() },
        .refused => |r| .{ .refused = r.why },
    };
    const loaded = report.of orelse return .{ .next = next };
    const track: *const lane.Track = switch (said.held) {
        .ready, .gone => |*t| t,
        .none => return .{ .next = next },
    };
    if (!std.meta.eql(track.loaded, loaded)) return .{ .next = next };
    return .{
        .next = next,
        .name = track.name.slice(),
        .playing = switch (report.transport) {
            .playing => true,
            .stopped => false,
        },
        .tempo_ppm = report.tempo,
        .overview = if (overview_of) |o| std.meta.eql(o, loaded) else false,
        .detail = if (detail_of) |o| std.meta.eql(o, loaded) else false,
        .at = report.heardFrame(lit_ns),
        .cue = report.cue,
        .loop = report.loop,
        .frames = report.frames,
    };
}

/// The frame's waveforms, by their number in a waveform command: each deck's overview, then
/// each deck's scrolling rows.
pub const sources = 2 * board.decks;

pub fn overviewSource(deck: board.Deck) u8 {
    return @backingInt(deck);
}

pub fn scrollSource(deck: board.Deck) u8 {
    return @as(u8, board.decks) + @backingInt(deck);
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

/// A deck's lanes' area: under its band, between its whole-track strip and its inner edge, a
/// margin from each. One lane a deck: it is the whole area.
fn lanes(deck: board.Deck) Rect {
    const s = strip(deck);
    const margin = config.screen.lane_margin;
    return .{
        .x = switch (deck) {
            .left => s.x + @as(i16, @intCast(s.w)) + margin,
            .right => band(deck).x + margin,
        },
        .y = s.y,
        .w = half_w - config.screen.overview_width - 2 * margin,
        .h = s.h,
    };
}

/// The picture's row the playhead is on, across a deck's lanes.
pub const playhead_y: i16 = config.screen.header_height + config.screen.playhead_row;

/// Frames of the arena in a detail row: a hundredth of a second (zlktr-core's detail waveform).
const row_frames: u64 = core.model.waveform.detailRowFrames(config.arena.rate).?;

/// The place in the track a playhead at `frame` is, in 256ths of a row.
pub fn placeOf(frame: u32) i32 {
    return @intCast(@as(u64, frame) * draw.wave.one / row_frames);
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
/// and for each deck its band, its track's name, whether it plays, its tempo, its third line
/// (a word and a name), its strip, the strip's loop span, cue tick and mark, its lane's
/// waveform, the lane's loop span, in and out lines, the cue's line and the playhead's line.
pub const worst = struct {
    pub const commands = 3 + board.decks * (1 + 3 + 2 + 4 + 6);
    pub const glyphs = board.decks * (text_w / face.advance + @max(playing.len, paused.len) + tempo_chars + text_w / face.advance - 1);
};

const loading = "LOADING";
const not_loaded = "NOT LOADED";
/// Characters of the cue's line at most: CUE, a space, and a time of an hour at most to the
/// hundredth (`60:00.00`).
const cue_chars = "CUE 60:00.00".len;
/// Characters of the loop's line at most: LOOP and its length to the hundredth of a second,
/// an hour at most (`3600.00`).
const loop_chars = "LOOP 3600.00 S".len;

comptime {
    // the third line at its widest is LOADING, a space and the rest of the line a name
    std.debug.assert(loading.len + 1 + (text_w - (loading.len + 1) * face.advance) / face.advance == text_w / face.advance);
}

/// A refusal in words: core's word for it in capitals, its parts spaced (core.Refusal: one
/// word for a refusal everywhere).
fn reason(why: core.Refusal, out: *[32]u8) []const u8 {
    const word = @tagName(why);
    const n = @min(word.len, out.len);
    for (word[0..n], out[0..n]) |c, *o| o.* = if (c == '_') ' ' else std.ascii.toUpper(c);
    return out[0..n];
}

/// The screen's list, which holds this view and the overlays over it.
const List = @import("screen.zig").List;

/// The frame for these decks, written into `list` from nothing; `blink_on`, the screen's one
/// blink in this frame (`screen.Frame.blinkOn`).
pub fn build(list: *List, decks: *const [board.decks]DeckView, blink_on: bool) void {
    list.reset();
    list.fill(screen, palette.background, whole);
    list.fill(left_flank, palette.column, whole);
    list.fill(right_flank, palette.column, whole);
    for (decks, std.enums.values(board.Deck)) |*deck, which| {
        const b = band(which);
        list.fill(b, palette.column, whole);
        const x = b.x + pad;
        const second = b.y + 2 * pad + face.line;
        const third = b.y + 3 * pad + 2 * face.line;
        var why: [32]u8 = undefined;
        // a deck that holds no track says only what is asked of it: the file it loads, dim,
        // and LOADING on the blink; or NOT LOADED and why
        if (deck.name.len == 0) {
            switch (deck.next) {
                .none => {},
                .loading => |name| {
                    list.text(&face.face, x, b.y + pad, name, text_w, palette.dim, whole);
                    if (blink_on) list.text(&face.face, x, third, loading, text_w, palette.dim, whole);
                },
                .refused => |r| {
                    list.text(&face.face, x, b.y + pad, not_loaded, text_w, palette.dim, whole);
                    list.text(&face.face, x, third, reason(r, &why), text_w, palette.chosen, whole);
                },
            }
            continue;
        }
        list.text(&face.face, x, b.y + pad, deck.name, text_w, palette.label, whole);
        list.text(&face.face, x, second, if (deck.playing) playing else paused, text_w, palette.label, whole);
        var buf: [tempo_chars]u8 = undefined;
        const tempo = tempoText(deck.tempo_ppm, &buf);
        const right: i16 = @intCast(@as(i32, b.x) + half_w - pad - draw.text.measure(&face.face, tempo));
        list.text(&face.face, right, second, tempo, text_w, palette.label, whole);
        // under them, the next track: LOADING and its name on the blink, or why it was refused;
        // with none, where the cue point is
        switch (deck.next) {
            .none => if (deck.frames != 0) {
                // while looping, the loop's length in place of the cue point
                var buf3: [@max(cue_chars, loop_chars)]u8 = undefined;
                const said = if (deck.loop.state == .looping) loopText(deck.loop, buf3[0..loop_chars]) else cueText(deck.cue, buf3[0..cue_chars]);
                list.text(&face.face, x, third, said, text_w, palette.label, whole);
            },
            .loading => |name| if (blink_on) {
                list.text(&face.face, x, third, loading, text_w, palette.dim, whole);
                const after = x + @as(i16, (loading.len + 1) * face.advance);
                list.text(&face.face, after, third, name, text_w - (loading.len + 1) * face.advance, palette.dim, whole);
            },
            .refused => |r| list.text(&face.face, x, third, reason(r, &why), text_w, palette.chosen, whole),
        }
        // the whole track down its strip, the deck's number its source; and where the
        // playhead is on it: a mark as far down the strip as the playhead is into the track
        const s = strip(which);
        if (deck.overview) list.wave(s, overviewSource(which), palette.overview, whole);
        if (deck.frames != 0) {
            // a set loop's span over the waveform, from its in to its out
            switch (deck.loop.state) {
                .set, .looping => {
                    const in_down = @as(u64, @min(deck.loop.in, deck.frames)) * s.h / deck.frames;
                    const out_down = @as(u64, @min(deck.loop.out, deck.frames)) * s.h / deck.frames;
                    const h: u16 = @intCast(@max(1, out_down -| in_down));
                    list.fill(.{ .x = s.x, .y = s.y + @as(i16, @intCast(@min(in_down, s.h - h))), .w = s.w, .h = h }, palette.loop, config.screen.loop_strip_cover);
                },
                .none, .started => {},
            }
            // the cue's tick, as far down as the cue point is into the track, under the
            // playhead's mark where they meet
            const tick = config.screen.cue_tick_height;
            const cue_down: u32 = @intCast(@as(u64, @min(deck.cue, deck.frames)) * (s.h - tick) / deck.frames);
            list.fill(.{ .x = s.x, .y = s.y + @as(i16, @intCast(cue_down)), .w = s.w, .h = tick }, palette.cue, whole);
            const mark = config.screen.marker_height;
            const down: u32 = @intCast(@as(u64, @min(deck.at, deck.frames)) * (s.h - mark) / deck.frames);
            list.fill(.{ .x = s.x, .y = s.y + @as(i16, @intCast(down)), .w = s.w, .h = mark }, palette.position, whole);
        }
        // the lane: the track's rows scrolling past the playhead's line, time running up, the
        // cue's line at its row while the lane shows it, and the playhead's line over them
        const l = lanes(which);
        if (deck.detail) list.scroll(l, scrollSource(which), draw.wave.top(placeOf(deck.at), l.y, playhead_y), palette.lane, whole);
        if (deck.frames != 0) {
            // the loop: a set one's span under its ink, from its out row above to its in row,
            // and its in and out lines; a started one's in line alone; the out line thicker
            // while the deck loops, out from the span
            const in_y = rowOf(deck.at, deck.loop.in);
            const out_y = rowOf(deck.at, deck.loop.out);
            switch (deck.loop.state) {
                .none => {},
                .started => across(list, l, in_y, 1, palette.loop, whole),
                .set, .looping => {
                    across(list, l, out_y, in_y - out_y + 1, palette.loop, config.screen.loop_lane_cover);
                    across(list, l, in_y, 1, palette.loop, whole);
                    const out_h: i32 = if (deck.loop.state == .looping) config.screen.loop_out_looping else 1;
                    across(list, l, out_y - (out_h - 1), out_h, palette.loop, whole);
                },
            }
            across(list, l, rowOf(deck.at, deck.cue), 1, palette.cue, whole);
        }
        list.fill(.{ .x = l.x, .y = playhead_y, .w = l.w, .h = 1 }, palette.playhead, whole);
    }
}

/// The picture's row the track's frame `frame` is on across a lane whose playhead is at
/// `at`: as many rows above the playhead's line as it is ahead of the playhead, below it as
/// it is behind, time running up, to the nearest row.
pub fn rowOf(at: u32, frame: u32) i32 {
    return playhead_y + @divFloor(placeOf(at) - placeOf(frame) + draw.wave.one / 2, draw.wave.one);
}

/// Rows `y` down for `h` across the lane `l`, as much of them as the lane shows; nothing when
/// it shows none.
fn across(list: *List, l: Rect, y: i32, h: i32, ink: draw.Ink, cover: u8) void {
    const top = @max(y, l.y);
    const foot = @min(y + h, @as(i32, l.y) + l.h);
    if (foot <= top) return;
    list.fill(.{ .x = l.x, .y = @intCast(top), .w = l.w, .h = @intCast(foot - top) }, ink, cover);
}

/// A loop as LOOP and its length in seconds, to the hundredth: "LOOP 2.00 S". A track is an
/// hour at most.
pub fn loopText(loop: engine.report.Loop, out: *[loop_chars]u8) []const u8 {
    const hundredths: u64 = @min(@as(u64, loop.out -| loop.in) * 100 / config.arena.rate, 60 * 60 * 100);
    return std.fmt.bufPrint(out, "LOOP {d}.{d:0>2} S", .{ hundredths / 100, hundredths % 100 }) catch unreachable;
}

/// A cue point as CUE and its time into the track: minutes, and seconds to the hundredth,
/// "CUE 1:23.45". A track is an hour at most.
pub fn cueText(frame: u32, out: *[cue_chars]u8) []const u8 {
    const hundredths: u64 = @min(@as(u64, frame) * 100 / config.arena.rate, 60 * 60 * 100);
    return std.fmt.bufPrint(out, "CUE {d}:{d:0>2}.{d:0>2}", .{ hundredths / 6000, hundredths / 100 % 60, hundredths % 100 }) catch unreachable;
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
    return .{ .op = .fill, .ink = ink, .cover = whole, .source = 0, .rect = rect, .arg = 0 };
}

test "two decks that hold nothing: the screen, the two columns and each deck's band, and no text" {
    var list: List = .empty;
    build(&list, &.{ .{}, .{} }, true);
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
    build(&list, &.{ .{}, .{ .name = "LOOP", .playing = true, .tempo_ppm = 30_000 } }, true);
    const got = list.items();
    // the band, the three texts and the playhead's line (no strip, no mark: no overview and
    // no length)
    try testing.expectEqual(@as(usize, 5 + 3 + 1), got.len);
    // the name: two pixels in from the band's corner, four glyphs of 8 pixels each
    try testing.expectEqual(Cmd{ .op = .glyphs, .ink = palette.label, .cover = whole, .source = 0, .rect = .{ .x = 402, .y = 2, .w = 32, .h = 16 }, .arg = Cmd.ofRun(.{ .first = 0, .count = 4 }) }, got[5]);
    // "PLAY", under it
    try testing.expectEqual(Rect{ .x = 402, .y = 20, .w = 32, .h = 16 }, got[6].rect);
    try testing.expectEqual(@as(u16, 4), got[6].run().count);
    // "+3.00%", six glyphs, ending two pixels from the band's right edge
    try testing.expectEqual(Rect{ .x = 680 - 2 - 6 * 8, .y = 20, .w = 6 * 8, .h = 16 }, got[7].rect);
    try testing.expectEqual(@as(u16, 6), got[7].run().count);
    try testing.expectEqual(@as(u16, '+'), list.placed()[got[7].run().first].glyph);
}

test "a deck that holds a track and does not play says so" {
    var list: List = .empty;
    build(&list, &.{ .{ .name = "A" }, .{} }, true);
    const state = list.items()[5];
    try testing.expectEqual(@as(u16, paused.len), state.run().count);
    try testing.expectEqual(@as(u16, 'P'), list.placed()[state.run().first].glyph);
    try testing.expectEqual(@as(u16, 'A'), list.placed()[state.run().first + 1].glyph);
}

test "a name longer than the band is cut to it" {
    var list: List = .empty;
    build(&list, &.{ .{ .name = "A TRACK WITH A NAME LONGER THAN ITS BAND.WAV" }, .{} }, true);
    const name = list.items()[4];
    // 276 pixels of text are 34 glyphs' room; the name's first 34 characters, "A TRACK WITH A
    // NAME LONGER THAN IT", hold seven spaces
    try testing.expectEqual(@as(u16, 34 * 8), name.rect.w);
    try testing.expectEqual(@as(u16, 34 - 7), name.run().count);
    try testing.expect(@as(i32, name.rect.x) + name.rect.w <= 400 - 2);
}

test "the frame at its largest fits the list: nothing is dropped" {
    var list: List = .empty;
    // names with no space in them, longer than a band; a tempo of the most characters; a
    // loop looping about the playhead, the cue in the lane's sight
    const name: [64]u8 = @splat('W');
    const full: DeckView = .{ .name = &name, .playing = false, .tempo_ppm = -150_000, .overview = true, .detail = true, .at = 30 * 44_100, .frames = 60 * 44_100, .cue = 30 * 44_100, .loop = .{ .state = .looping, .in = 29 * 44_100, .out = 31 * 44_100 }, .next = .{ .loading = &name } };
    build(&list, &.{ full, full }, true);
    try testing.expectEqual(@as(u32, 0), list.dropped);
    try testing.expectEqual(@as(usize, worst.commands), list.items().len);
    try testing.expectEqual(@as(usize, worst.glyphs), list.placed().len);
}

test "the same decks are the same list" {
    var a: List = .empty;
    var b: List = .empty;
    const decks: [board.decks]DeckView = .{ .{ .name = "ONE", .playing = true }, .{ .name = "TWO", .tempo_ppm = -12_345 } };
    build(&a, &decks, true);
    build(&b, &decks, true);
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
    const said: lane.Said = .{ .held = .{ .ready = held(first, "tone.wav") } };
    const playing_fast = of(&reported(first, .playing, 30_000), &said, null, null, 0);
    try testing.expectEqualStrings("tone.wav", playing_fast.name);
    try testing.expect(playing_fast.playing);
    try testing.expectEqual(@as(i32, 30_000), playing_fast.tempo_ppm);
    try testing.expect(!of(&reported(first, .stopped, 0), &said, null, null, 0).playing);
    // a track whose volume has left is still the deck's
    try testing.expectEqualStrings("tone.wav", of(&reported(first, .stopped, 0), &.{ .held = .{ .gone = held(first, "tone.wav") } }, null, null, 0).name);
}

test "a deck that holds nothing, or whose lane speaks of another load, shows no track" {
    const first: Loaded = .{ .lane = 0, .load = 7 };
    const next: Loaded = .{ .lane = 0, .load = 8 };
    // the deck is empty, whatever its lane says
    try testing.expectEqual(DeckView{}, of(&reported(null, .stopped, 0), &.{ .held = .{ .ready = held(first, "tone.wav") } }, null, null, 0));
    // the lane is ready with the next load while the deck still plays the one before
    try testing.expectEqual(DeckView{}, of(&reported(first, .playing, 0), &.{ .held = .{ .ready = held(next, "other.wav") } }, null, null, 0));
    // the lane has nothing to say of a track
    try testing.expectEqual(DeckView{}, of(&reported(first, .playing, 0), &.{}, null, null, 0));
    // a load asked and nothing held: no track, the load its next
    const asked = of(&reported(first, .playing, 0), &.{ .asked = .{ .loading = .{ .request = 2, .name = .of("next.wav") } } }, null, null, 0);
    try testing.expectEqualStrings("", asked.name);
    try testing.expectEqualStrings("next.wav", asked.next.loading);
}

test "a deck's overview is shown only when it is of the load the deck plays; the mark follows the playhead" {
    const first: Loaded = .{ .lane = 0, .load = 7 };
    const next: Loaded = .{ .lane = 0, .load = 8 };
    const said: lane.Said = .{ .held = .{ .ready = held(first, "tone.wav") } };
    var report = reported(first, .playing, 0);
    report.at = .{ .frame = 11_025 };
    report.frames = 44_100;
    const shown = of(&report, &said, first, null, 0);
    try testing.expect(shown.overview);
    try testing.expectEqual(@as(u32, 11_025), shown.at);
    try testing.expectEqual(@as(u32, 44_100), shown.frames);
    try testing.expect(!of(&report, &said, next, null, 0).overview);
    try testing.expect(!of(&report, &said, null, null, 0).overview);
}

test "a deck with its overview: the whole track down the strip on its outer edge, the mark a quarter down when the playhead is a quarter in" {
    var list: List = .empty;
    const deck: DeckView = .{ .name = "A", .overview = true, .at = 11_025, .frames = 44_100 };
    build(&list, &.{ deck, deck }, true);
    const got = list.items();
    // after the screen, the columns and the left deck's band and four texts: its strip,
    // on the band's left edge under it, the deck's number its source
    try testing.expectEqual(Cmd{ .op = .wave_whole, .ink = palette.overview, .cover = whole, .source = 0, .rect = .{ .x = 120, .y = 56, .w = 20, .h = 424 }, .arg = 0 }, got[8]);
    // after the cue's tick, the mark: (424 - 2) * 11,025 / 44,100 = 105.5, so 105 rows down
    // the strip
    try testing.expectEqual(fill(.{ .x = 120, .y = 56 + 105, .w = 20, .h = 2 }, palette.position), got[10]);
    // the right deck's strip, on its band's right edge, its source 1: before its cue's tick,
    // its mark, its cue's line and its playhead's line
    const right = got[got.len - 5];
    try testing.expectEqual(@as(u8, 1), right.source);
    try testing.expectEqual(draw.Rect{ .x = 680 - 20, .y = 56, .w = 20, .h = 424 }, right.rect);
}

test "a deck at its track's end has its mark at the strip's foot, and with no overview no strip" {
    var list: List = .empty;
    build(&list, &.{ .{ .name = "A", .at = 44_100, .frames = 44_100 }, .{} }, true);
    const got = list.items();
    for (got) |c| try testing.expect(c.op != .wave_whole);
    // the left deck's mark, then its cue's line, its playhead's line and the right deck's
    // band
    try testing.expectEqual(fill(.{ .x = 120, .y = 480 - 2, .w = 20, .h = 2 }, palette.position), got[got.len - 4]);
}

test "a deck with its rows: its lane beside its strip, scrolling with the playhead's row on the line, and the line over it" {
    var list: List = .empty;
    // a quarter of a second in: row 25 of the track
    build(&list, &.{ .{ .name = "A", .detail = true, .at = 11_025, .frames = 44_100 }, .{} }, true);
    const got = list.items();
    // the left deck: its strip's cue tick and mark, then its lane, the cue's line and the
    // playhead's line
    const scroll = got[10];
    try testing.expectEqual(draw.Op.wave_up, scroll.op);
    try testing.expectEqual(scrollSource(.left), scroll.source);
    try testing.expectEqual(draw.Rect{ .x = 142, .y = 56, .w = 256, .h = 424 }, scroll.rect);
    // the place at the lane's top: row 25 at the line, which is 304 rows down, time running
    // up, so the top is 305 rows later at its top edge
    try testing.expectEqual(@as(i32, (25 + 305) * draw.wave.one), scroll.place());
    try testing.expectEqual(@as(i64, 25), draw.wave.rowAt(scroll.place(), 304));
    try testing.expectEqual(fill(.{ .x = 142, .y = 360, .w = 256, .h = 1 }, palette.playhead), got[12]);
}

test "the right deck's lane is between its inner edge and its strip, the decks mirrored" {
    var list: List = .empty;
    build(&list, &.{ .{}, .{ .name = "B", .detail = true, .at = 0, .frames = 44_100 } }, true);
    const got = list.items();
    // its lane, before the cue's line and the playhead's
    const lane_cmd = got[got.len - 3];
    try testing.expectEqual(draw.Rect{ .x = 402, .y = 56, .w = 256, .h = 424 }, lane_cmd.rect);
    try testing.expectEqual(scrollSource(.right), lane_cmd.source);
    // 402 + 256 + 2 is the strip's left edge: 660
    try testing.expectEqual(@as(i32, 660), @as(i32, lane_cmd.rect.x) + lane_cmd.rect.w + 2);
}

test "a playhead's place is its frames in rows of 441, in 256ths" {
    try testing.expectEqual(@as(i32, 0), placeOf(0));
    try testing.expectEqual(@as(i32, 256), placeOf(441));
    // part way into a row: its 256ths, rounded down (220 of 441 frames is 127.7)
    try testing.expectEqual(@as(i32, 127), placeOf(220));
    // an hour of frames is well inside what a place can say
    try testing.expectEqual(@as(i32, 360_000 * 256), placeOf(3_600 * 44_100));
}
test "a lane's asked load is the deck's next, whether or not it holds a track" {
    const first: Loaded = .{ .lane = 0, .load = 7 };
    // nothing held, a file being loaded: an empty deck with its next named
    const loading_only: lane.Said = .{ .asked = .{ .loading = .{ .request = 2, .name = .of("next.wav") } } };
    const empty = of(&reported(null, .stopped, 0), &loading_only, null, null, 0);
    try testing.expectEqualStrings("", empty.name);
    try testing.expectEqualStrings("next.wav", empty.next.loading);
    // a track held and playing, the next refused: the track as it was, and why
    const refused: lane.Said = .{ .held = .{ .ready = held(first, "tone.wav") }, .asked = .{ .refused = .{ .request = 3, .why = .unsupported_rate } } };
    const held_on = of(&reported(first, .playing, 0), &refused, null, null, 0);
    try testing.expectEqualStrings("tone.wav", held_on.name);
    try testing.expectEqual(core.Refusal.unsupported_rate, held_on.next.refused);
}

/// What the texts of the band of `deck` on line `y` say, spaces left out, in order.
fn bandLine(list: *const List, deck: board.Deck, y: i16, out: []u8) []const u8 {
    const b = band(deck);
    var n: usize = 0;
    for (list.items()) |c| {
        if (c.op != .glyphs or c.rect.y != y or c.rect.x < b.x or c.rect.x >= b.x + @as(i16, @intCast(b.w))) continue;
        const run = c.run();
        for (list.placed()[run.first..][0..run.count]) |p| {
            out[n] = @intCast(p.glyph);
            n += 1;
        }
    }
    return out[0..n];
}

test "an empty deck loading: the file's name dim on the first line, LOADING on the third on the blink" {
    var list: List = .empty;
    var buf: [128]u8 = undefined;
    const third: i16 = 3 * pad + 2 * face.line;
    build(&list, &.{ .{ .next = .{ .loading = "NEXT.WAV" } }, .{} }, true);
    try testing.expectEqualStrings("NEXT.WAV", bandLine(&list, .left, pad, &buf));
    try testing.expectEqualStrings("LOADING", bandLine(&list, .left, third, &buf));
    for (list.items()) |c| {
        if (c.op == .glyphs) try testing.expectEqual(palette.dim, c.ink);
    }
    list.reset();
    build(&list, &.{ .{ .next = .{ .loading = "NEXT.WAV" } }, .{} }, false);
    try testing.expectEqualStrings("", bandLine(&list, .left, third, &buf));
}

test "a deck playing while the next loads: its own lines, and LOADING and the next's name under them on the blink" {
    var list: List = .empty;
    var buf: [128]u8 = undefined;
    const third: i16 = 3 * pad + 2 * face.line;
    build(&list, &.{ .{}, .{ .name = "NOW.WAV", .playing = true, .next = .{ .loading = "NEXT.WAV" } } }, true);
    try testing.expectEqualStrings("NOW.WAV", bandLine(&list, .right, pad, &buf));
    try testing.expectEqualStrings("LOADINGNEXT.WAV", bandLine(&list, .right, third, &buf));
}

test "a refused load: NOT LOADED on an empty deck, and why in the mark's ink on the third line, held or not" {
    var list: List = .empty;
    var buf: [128]u8 = undefined;
    const third: i16 = 3 * pad + 2 * face.line;
    build(&list, &.{ .{ .next = .{ .refused = .unsupported_rate } }, .{ .name = "NOW.WAV", .next = .{ .refused = .no_stick } } }, false);
    try testing.expectEqualStrings("NOTLOADED", bandLine(&list, .left, pad, &buf));
    try testing.expectEqualStrings("UNSUPPORTEDRATE", bandLine(&list, .left, third, &buf));
    try testing.expectEqualStrings("NOSTICK", bandLine(&list, .right, third, &buf));
    var marked: usize = 0;
    for (list.items()) |c| {
        if (c.op == .glyphs and c.ink == palette.chosen) marked += 1;
    }
    try testing.expectEqual(@as(usize, 2), marked);
}

test "a cue point's time: CUE, minutes, and seconds to the hundredth" {
    var buf: [cue_chars]u8 = undefined;
    try testing.expectEqualStrings("CUE 0:00.00", cueText(0, &buf));
    // 83.45 s: a minute, 23.45
    try testing.expectEqualStrings("CUE 1:23.45", cueText(83 * 44_100 + 45 * 441, &buf));
    // a frame short of a hundredth is still the hundredth before
    try testing.expectEqualStrings("CUE 0:00.00", cueText(440, &buf));
    try testing.expectEqualStrings("CUE 60:00.00", cueText(60 * 60 * 44_100, &buf));
}

test "a cue point's row: on the playhead's line at the playhead, a row above for a row ahead, below for behind" {
    try testing.expectEqual(@as(i32, playhead_y), rowOf(44_100, 44_100));
    try testing.expectEqual(@as(i32, playhead_y - 1), rowOf(44_100, 44_100 + 441));
    try testing.expectEqual(@as(i32, playhead_y + 100), rowOf(44_100, 0));
    // under half a row from the playhead's is its row
    try testing.expectEqual(@as(i32, playhead_y), rowOf(44_100, 44_100 + 220));
}

test "a deck with a track: the cue's tick on the strip under the playhead's mark, its line across the lane, and CUE on the third line" {
    var list: List = .empty;
    var buf: [128]u8 = undefined;
    const third: i16 = 3 * pad + 2 * face.line;
    // a minute's track, played to its middle, the cue a second before
    const deck: DeckView = .{ .name = "A", .at = 30 * 44_100, .frames = 60 * 44_100, .cue = 29 * 44_100 };
    build(&list, &.{ deck, .{} }, true);
    try testing.expectEqualStrings("CUE0:29.00", bandLine(&list, .left, third, &buf));
    const s = strip(.left);
    const l = lanes(.left);
    var tick: ?usize = null;
    var mark: ?usize = null;
    var line: ?Rect = null;
    for (list.items(), 0..) |c, i| {
        if (c.op != .fill) continue;
        if (c.ink == palette.cue and c.rect.x == s.x) tick = i;
        if (c.ink == palette.position) mark = i;
        if (c.ink == palette.cue and c.rect.x == l.x) line = c.rect;
    }
    // the tick 29/60 of the way down the strip less its height, before the mark, which is
    // drawn over it
    try testing.expectEqual(s.y + @as(i16, @intCast(29 * (s.h - 2) / 60)), list.items()[tick.?].rect.y);
    try testing.expect(tick.? < mark.?);
    // a second behind the playhead is a hundred rows under its line
    try testing.expectEqual(Rect{ .x = l.x, .y = playhead_y + 100, .w = l.w, .h = 1 }, line.?);
    // a cue far behind, out of the lane's sight, has no line
    list.reset();
    var far_behind = deck;
    far_behind.cue = 0;
    build(&list, &.{ far_behind, .{} }, true);
    for (list.items()) |c| try testing.expect(!(c.ink == palette.cue and c.rect.x == l.x));
    // a next track loading takes the third line
    list.reset();
    var next = deck;
    next.next = .{ .loading = "B" };
    build(&list, &.{ next, .{} }, true);
    try testing.expectEqualStrings("LOADINGB", bandLine(&list, .left, third, &buf));
}

test "a loop's length: LOOP and its seconds to the hundredth" {
    var buf: [loop_chars]u8 = undefined;
    try testing.expectEqualStrings("LOOP 2.00 S", loopText(.{ .state = .looping, .in = 44_100, .out = 3 * 44_100 }, &buf));
    try testing.expectEqualStrings("LOOP 0.50 S", loopText(.{ .state = .looping, .in = 0, .out = 22_050 }, &buf));
    try testing.expectEqualStrings("LOOP 3600.00 S", loopText(.{ .state = .looping, .in = 0, .out = 60 * 60 * 44_100 }, &buf));
}

/// The fills across the left deck's lane in `ink`, in order.
fn lanesFills(list: *const List, ink: draw.Ink, out: []Cmd) []Cmd {
    const l = lanes(.left);
    var n: usize = 0;
    for (list.items()) |c| {
        if (c.op == .fill and c.ink == ink and c.rect.x == l.x and c.rect.w == l.w) {
            out[n] = c;
            n += 1;
        }
    }
    return out[0..n];
}

test "a loop on the lane: a started one's in line; a set one's span, in and out lines; looping, the out line two tall and LOOP on the band" {
    var list: List = .empty;
    var fills: [8]Cmd = undefined;
    var buf: [128]u8 = undefined;
    const third: i16 = 3 * pad + 2 * face.line;
    const l = lanes(.left);
    // a minute's track heard at 30 s; the loop from a second behind to a second ahead
    var deck: DeckView = .{ .name = "A", .at = 30 * 44_100, .frames = 60 * 44_100, .cue = 30 * 44_100 };
    deck.loop = .{ .state = .started, .in = 29 * 44_100 };
    build(&list, &.{ deck, .{} }, true);
    try testing.expectEqualSlices(Cmd, &.{fill(.{ .x = l.x, .y = playhead_y + 100, .w = l.w, .h = 1 }, palette.loop)}, lanesFills(&list, palette.loop, &fills));
    list.reset();
    deck.loop = .{ .state = .set, .in = 29 * 44_100, .out = 31 * 44_100 };
    build(&list, &.{ deck, .{} }, true);
    const set = lanesFills(&list, palette.loop, &fills);
    try testing.expectEqual(@as(usize, 3), set.len);
    // the span from the out row, 100 above the line, to the in row, 100 under it, at its cover
    try testing.expectEqual(Rect{ .x = l.x, .y = playhead_y - 100, .w = l.w, .h = 201 }, set[0].rect);
    try testing.expectEqual(@as(u8, config.screen.loop_lane_cover), set[0].cover);
    try testing.expectEqual(@as(i16, playhead_y + 100), set[1].rect.y);
    try testing.expectEqual(Rect{ .x = l.x, .y = playhead_y - 100, .w = l.w, .h = 1 }, set[2].rect);
    try testing.expectEqualStrings("CUE0:30.00", bandLine(&list, .left, third, &buf));
    list.reset();
    deck.loop.state = .looping;
    build(&list, &.{ deck, .{} }, true);
    try testing.expectEqual(Rect{ .x = l.x, .y = playhead_y - 101, .w = l.w, .h = 2 }, lanesFills(&list, palette.loop, &fills)[2].rect);
    try testing.expectEqualStrings("LOOP2.00S", bandLine(&list, .left, third, &buf));
    // a loop far ahead, out of the lane's sight above, is clipped to its top
    list.reset();
    deck.loop = .{ .state = .set, .in = 31 * 44_100, .out = 59 * 44_100 };
    build(&list, &.{ deck, .{} }, true);
    const far_ahead = lanesFills(&list, palette.loop, &fills);
    try testing.expectEqual(@as(usize, 2), far_ahead.len);
    try testing.expectEqual(l.y, far_ahead[0].rect.y);
}

test "a set loop's span on the strip, at its cover, under the cue's tick and the mark" {
    var list: List = .empty;
    const deck: DeckView = .{ .name = "A", .at = 0, .frames = 60 * 44_100, .loop = .{ .state = .set, .in = 15 * 44_100, .out = 30 * 44_100 } };
    build(&list, &.{ deck, .{} }, true);
    const s = strip(.left);
    var span: ?usize = null;
    var mark: ?usize = null;
    for (list.items(), 0..) |c, i| {
        if (c.ink == palette.loop and c.rect.x == s.x) span = i;
        if (c.ink == palette.position) mark = i;
    }
    // a quarter to a half of 424 rows: 106 to 212
    try testing.expectEqual(fill(.{ .x = s.x, .y = s.y + 106, .w = s.w, .h = 106 }, palette.loop).rect, list.items()[span.?].rect);
    try testing.expectEqual(@as(u8, config.screen.loop_strip_cover), list.items()[span.?].cover);
    try testing.expect(span.? < mark.?);
}
