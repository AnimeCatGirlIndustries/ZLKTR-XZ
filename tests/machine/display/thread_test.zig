//! The draw thread whole, on the emulator's machine: started on its core in its class, its
//! first frame on the panel before it says it is in place, then a frame each time the last
//! was shown, made from what a deck and the disk thread publish; stopped when asked.
//!
//! The decks and the disk thread are not started: the case publishes as they would, a
//! report for the left deck, its lane's state and its overview, and changes them while the
//! thread runs.
//! The picture says the panel follows.
const std = @import("std");
const os = @import("os");
const board = @import("board");
const deck = @import("deck");
const devices = @import("devices");
const far = @import("far");
const rt = deck.core.rt;

const linux = std.os.linux;
const testing = std.testing;
const Draw = deck.threads.Draw;
const Controls = deck.threads.Controls;
const engine = deck.engine;
const lane = deck.disk.lane;
const Loaded = deck.arena.Loaded;

/// What the case publishes in place of the decks' threads and the disk thread.
var reports: [board.decks]rt.Published(engine.Report) = @splat(.{});
var points: [board.decks]rt.Published(engine.report.Points) = @splat(.{});
var lanes: [deck.arena.Deck.lanes]rt.Published(lane.Said) = @splat(.{});
var marks: [deck.arena.Deck.lanes]rt.Published(lane.Marks) = @splat(.{});
var overviews: [deck.arena.Deck.lanes]rt.Published(deck.waveform.Overview) = @splat(.{});
var details: [deck.arena.Deck.lanes]rt.Published(deck.waveform.Detail) = @splat(.{});
var browser: rt.Published(deck.disk.browser.View) = .{};
var peer: rt.Published(deck.net.Outgoing) = .{};
var controls: rt.Published(Controls.Said) = .{};
/// And what the main thread would say for INFO.
var versions: deck.info.Versions = .{ .build = .cut("0123456789AB"), .changed = false, .kernel = .cut("6.6.0"), .loader = null };
var status: rt.Published(deck.info.Status) = .{};
/// And what the deck-net thread would say of pairing.
var pairing: rt.Published(deck.scene.pairing.Pairing) = .{};
var shared: Draw.Shared = undefined;
var thread: Draw = undefined;

/// A deck's report with this load, transport and tempo: what the case says a deck is.
fn reported(loaded: ?Loaded, transport: deck.core.deck.model.Transport, tempo: i32) engine.Report {
    return .{ .view = .{ .at = .{ .frame = 0 }, .of = loaded, .frames = 44_100, .tempo = tempo, .transport = transport }, .clock = std.mem.zeroes(@FieldType(engine.Report, "clock")), .written = 0, .step = 0, .phase = .running };
}

/// The draw thread's frames given to the display since `from`, waited for until there are
/// `more`. Three after a change is published: the first may have been made from what the
/// thread read before the change; the second is made after it; and the thread gives the
/// third only once the second was shown, which its flip's event says. So at the third
/// the change is shown, and `far.picture` waits until the panel has it.
fn awaitFrames(from: u32, more: u32) !void {
    const wait: far.Wait = .within(5_000);
    while (true) {
        var said: Draw.Said = undefined;
        if (shared.said.read(&said) != null and said.frames >= from + more) return;
        wait.again(5) catch return error.TooFewFrames;
    }
}

/// A pixel of the machine's picture and the colour it is to be, red in its highest byte.
const Pixel = struct { u16, u16, u24 };

/// The machine's picture taken `more` frames on from now, when what was published before
/// this is shown (`awaitFrames`), and each of `pixels` judged in it. Returns once the runner
/// has taken it: it is asked for, not waited for, so nothing more is published before that.
fn pictured(more: u32, pixels: []const Pixel) !void {
    try awaitFrames(try frames(), more);
    far.picture();
    for (pixels) |pixel| far.pixel(pixel[0], pixel[1], pixel[2]);
    try far.caughtUp();
}

/// A level of the kernel's backlight, from its file at `path`: read here, not by the
/// program's reader, which is what the case judges.
fn level(path: [*:0]const u8) !u32 {
    var text: [16]u8 = undefined;
    return switch (os.sys.readFile(path, &text)) {
        .whole => |w| std.fmt.parseInt(u32, std.mem.trim(u8, w, " \n"), 10),
        else => error.NoLevel,
    };
}

/// The panel's light at the default's share of the greatest level this kernel's tree gives, to
/// the nearest, waited for.
fn awaitLit() !void {
    return awaitLitFrom(0);
}

/// The same, and on its way there never below `from` and never falling.
fn awaitLitFrom(from: u32) !void {
    const share = board.panel.light.default;
    const max: u64 = try level(board.panel.light.max_path);
    const wait: far.Wait = .within(5_000);
    var last = from;
    while (true) {
        const now = try level(board.panel.light.path);
        try testing.expect(now >= last);
        if (now == (max * share.level + share.of / 2) / share.of) return;
        last = now;
        wait.again(5) catch return error.NotLit;
    }
}

fn frames() !u32 {
    var said: Draw.Said = undefined;
    try far.readWhole(&shared.said, &said);
    return said.frames;
}

test "the draw thread: in place with its first frame shown, each frame begun before the refresh after the last was shown, from what the decks say, stopped when asked" {
    try os.sched.lockPresentMemory();

    const left = lane.of(.left);
    const first: Loaded = .{ .lane = left, .load = 1 };
    // the left deck holds a track and does not play; its lane says the same load
    reports[0].publish(&reported(first, .stopped, 0));
    lanes[left].publish(&.{ .held = .{ .ready = .{ .loaded = first, .frames = 44_100, .name = .cut("TONE.WAV") } } });
    // and its overview, every column made and loud: a full bar the strip's whole height
    const loud: deck.core.model.waveform.Column = .{ .peak = 255, .low = 0, .mid = 0, .high = 255 };
    var overview: deck.waveform.Overview = .{ .of = first, .filled = deck.core.constants.waveform.overview_columns, .columns = @splat(loud) };
    overviews[left].publish(&overview);
    // and its rows about the playhead: a window from the track's start, the first 600 rows,
    // 300 of the lane's pixel rows, made and loud, the rest not made
    var rows: deck.waveform.Detail = .{ .of = first, .first = 0 };
    @memset(rows.columns[0..600], loud);
    for (0..600) |r| rows.made.set(r);
    details[left].publish(&rows);

    const open_before = descriptorsOpen();
    try begin();
    defer end();

    const label = 0xE0E0E0;
    const column = 0x202020;
    // frames go on, each after the last was shown
    try pictured(4, &.{
        // the band's second line says PAUSE: the second letter's top left, an A's, is not lit.
        // (A glyph's box sits at the pen, two pixels in from the band's corner, its strokes
        // starting on its third row, the pen 8 on a glyph: the P's corner is at 122, 22 and the
        // second letter's at 130, 22.)
        .{ 122, 22, label },
        .{ 130, 22, column },
        // the left deck's flank block, the controls thread not heard from: a cell, unlocked
        .{ 10, 62, 0x3C3C3C },
    });

    // the deck plays now, a little fast: the panel follows within a few frames
    reports[0].publish(&reported(first, .playing, 25_000));
    const overview_ink = 0x909090;
    const position = 0xFFB300;
    const lane_ink = 0x43A047;
    try pictured(3, &.{
        // the band's first line: the name's T, two pixels in from the band's corner: its top
        // stroke, its third row, is all eight
        .{ 122, 4, label },
        .{ 129, 4, label },
        // at the line's right end what the deck's pads do, as its report says it, dim: HOT
        // CUE, seven characters ending two pixels from the band's edge, its H's two stems lit
        // on its third row and the band's ink between them
        .{ 342, 4, 0x686868 },
        .{ 347, 4, 0x686868 },
        .{ 344, 4, column },
        // the second line says PLAY now: the second letter's top left, an L's, is lit, and its
        // stem down to its foot
        .{ 122, 22, label },
        .{ 130, 22, label },
        .{ 130, 30, label },
        // and the right deck, which holds nothing, has no text in its band
        .{ 402, 4, column },
        .{ 402, 22, column },
        // the left deck's overview down its strip, 120 to 139 under the band, in its ink; the
        // playhead's mark at its top, the playhead being at the track's start; nothing of a
        // strip on the right deck
        .{ 120, 300, overview_ink },
        .{ 139, 479, overview_ink },
        .{ 140, 300, 0x101010 },
        .{ 130, 56, position },
        .{ 130, 57, position },
        .{ 130, 58, overview_ink },
        .{ 670, 300, 0x101010 },
        // the left deck's lane, 142 to 397 under the band, time running up: at the playhead's
        // line (row 360) the track's start; above it 299 pixel rows, made, full bars in the
        // lane's colour, up to the picture's row 61; the five above that, not made, the
        // faint band; below the line the time before the track, nothing; the line white
        .{ 142, 359, lane_ink },
        .{ 397, 100, lane_ink },
        .{ 270, 61, lane_ink },
        // the faint band: the lane's colour at 48 of 255 over the background, by the core's
        // rounding as the emulator's model of it gives: (67 * 48 + 16 * 207 + 127) / 255 = 26,
        // (160 * 48 + 16 * 207 + 127) / 255 = 43, (71 * 48 + 16 * 207 + 127) / 255 = 26
        .{ 270, 56, 0x1A2B1A },
        .{ 270, 60, 0x1A2B1A },
        .{ 270, 360, 0xFFFFFF },
        .{ 270, 362, 0x101010 },
        .{ 270, 479, 0x101010 },
        .{ 141, 200, 0x101010 },
        .{ 398, 200, 0x101010 },
    });

    // the deck says its track's fourth hot cue, half way through the track: a tick across
    // the strip half way down it, 2 tall (211 of the strip's 422 rows under its band, the
    // picture's rows 267 and 268), in the hot cues' ink, the overview above and below; and
    // its line across the lane 50 pixel rows, half a second, above the playhead's, the picture's row
    // 310, the lane's bars above and below
    var marked: engine.report.Points = .{ .of = first };
    marked.hot[3] = 22_050;
    points[0].publish(&marked);
    const hot_ink = 0xAB47BC;
    try pictured(3, &.{
        .{ 130, 266, overview_ink },
        .{ 120, 267, hot_ink },
        .{ 139, 268, hot_ink },
        .{ 130, 269, overview_ink },
        .{ 270, 309, lane_ink },
        .{ 270, 310, hot_ink },
        .{ 397, 310, hot_ink },
        .{ 270, 311, lane_ink },
    });

    // a loop kept from 0.3 s to 0.4 s of the track's second: its span down the strip, 127
    // to 169 of its 424 rows (the picture's rows 183 to 224), the loop's ink at 32 of 255
    // over the overview's: (0 * 32 + 144 * 223 + 127) / 255 = 126, (172 * 32 + 144 * 223 +
    // 127) / 255 = 148, (193 * 32 + 144 * 223 + 127) / 255 = 150; and its in and out lines
    // across the lane 30 and 40 rows above the playhead's, the loop's ink at 128 over the
    // lane's: (0 * 128 + 67 * 127 + 127) / 255 = 33, (172 * 128 + 160 * 127 + 127) / 255 =
    // 166, (193 * 128 + 71 * 127 + 127) / 255 = 132
    marked.loops[0] = .{ .in = 13_230, .out = 17_640 };
    points[0].publish(&marked);
    // and the track's grid, its file's: beats half a second apart, the first a tenth of a
    // second in and a bar's first: its line whole in the beats' ink ten rows above the
    // playhead's, the lane's bars above and below
    marks[left].publish(&.{ .of = first, .marks = .{ .grid = .{ .grid = try .of(&.{4_410}, &.{0}, deck.core.units.beatFramesFromMicroBpm(44_100, 120_000_000)) } } });
    const beat_ink = 0xB0BEC5;
    // the picture is taken before anything more is published: it is asked for, not waited for
    try pictured(3, &.{
        .{ 130, 182, overview_ink },
        .{ 130, 183, 0x7E9496 },
        .{ 130, 224, 0x7E9496 },
        .{ 130, 225, overview_ink },
        .{ 270, 330, 0x21A684 },
        .{ 270, 320, 0x21A684 },
        .{ 270, 325, lane_ink },
        .{ 270, 349, lane_ink },
        .{ 270, 350, beat_ink },
        .{ 397, 350, beat_ink },
        .{ 270, 351, lane_ink },
    });
    // another load's points are not this track's: nothing of them is drawn
    marked.of = .{ .lane = left, .load = 2 };
    points[0].publish(&marked);
    try pictured(3, &.{
        .{ 120, 267, overview_ink },
        .{ 270, 310, lane_ink },
        .{ 130, 200, overview_ink },
        .{ 270, 330, lane_ink },
    });

    // the lane has committed another track and the next is not yet ready: the first is let
    // go, its pages the next's, and reads as silence though the report still names it. The
    // band is a deck's loading the next: the next's name, dim, on the first line, its N's
    // top row lit at either side
    lanes[left].publish(&.{ .asked = .{ .loading = .{ .name = .cut("NEXT.WAV") } } });
    try pictured(3, &.{
        .{ 122, 4, 0x686868 },
        .{ 127, 4, 0x686868 },
    });

    // the left deck's brake and start locked, its panel whole for half a minute: drawn dark
    // but for the lock's toggle, and its flank's block dark. The background's ink at the
    // overlay's cover of 176 over each, by the core's rounding: over the panel's 0x2C,
    // (16 * 176 + 44 * 79 + 127) / 255 = 25; over a cell's 0x3C, (16 * 176 + 60 * 79 + 127)
    // / 255 = 30
    const now = os.sys.monotonicNs();
    var said: Controls.Said = .{};
    said.overlays[0] = .{ .vinyl = .{ .times = .{ .brake_ms = 700, .start_ms = 700 }, .locked = true }, .overlay = .{ .shown_ns = now -| std.time.ns_per_s, .adjusted_ns = now + 30 * std.time.ns_per_s } };
    controls.publish(&said);
    try pictured(3, &.{
        .{ 122, 62, 0x191919 },
        .{ 130, 70, 0x1E1E1E },
        .{ 10, 62, 0x1E1E1E },
        // the lock's cell, beside LIFT, as it is, and its mark along its foot; a fraction's cell
        // dark; the right deck's block as it is
        .{ 258, 118, 0x3C3C3C },
        .{ 300, 155, 0xFFB300 },
        .{ 258, 310, 0x1E1E1E },
        .{ 690, 62, 0x3C3C3C },
    });

    // the overlay's times as they start, never adjusted: the panel is gone whatever the
    // machine's clock (this case may run seconds after its boot), the lane's ground under it
    // again; the block stays, dark while locked
    said.overlays[0].overlay = .{};
    controls.publish(&said);
    try pictured(3, &.{
        .{ 200, 200, 0x101010 },
        .{ 258, 310, 0x101010 },
        .{ 10, 62, 0x1E1E1E },
    });

    // the settings menu open on INFO, as the controls thread says it:
    // its ground between the side columns under the bands, the INFO tab marked along its
    // foot, the DECK tab not; the flank's block still over its column
    status.publish(&.{ .temperature_mc = 48_250 });
    said.menu = .{ .tab = .info };
    controls.publish(&said);
    try pictured(3, &.{
        .{ 122, 300, 0x2C2C2C },
        .{ 500, 103, 0xFFB300 },
        .{ 190, 103, 0x3C3C3C },
        .{ 10, 62, 0x1E1E1E },
        // INFO's first row is a heading, on the menu's ground
        .{ 130, 114, 0x2C2C2C },
    });

    // on DECK: its JOG DISPLAY row a cell to touch
    said.menu = .{ .tab = .deck };
    said.jog_display = .artwork;
    controls.publish(&said);
    try pictured(3, &.{.{ 130, 114, 0x3C3C3C }});

    // The outgoing connection's NETWORK tab, then the navigator's second row selected.
    // The disk and controller publish independently, as they do in the program.
    peer.publish(&.{ .state = .present, .port = 5640, .address = .{ 192, 0, 2, 1 } });
    said.menu = .{ .tab = .network };
    controls.publish(&said);
    try pictured(3, &.{
        .{ 600, 103, 0xFFB300 },
        // FILES, its fifth row, a cell to touch: row 4 at y 208
        .{ 130, 210, 0x3C3C3C },
    });
    // SYSTEM's PAIR: a pairing publication with no snapshot yet (a start pending or failed)
    // says NOT SERVING in dim ink, not WITH THE DESKTOP in the label's. The value's first
    // glyph's top-left stroke: the value starts at x 232 (the label's 12 characters of 8 from
    // x 136, a character in from the row's end), row 0's text at y 116, a glyph's strokes from its third row
    said.menu = .{ .tab = .system };
    controls.publish(&said);
    try pictured(3, &.{.{ 232, 118, 0x686868 }});
    pairing.publish(&.{});
    try pictured(3, &.{.{ 232, 118, label }});
    // MIXER's EQ CURVE, its fifth row: EQUALIZER in the label's ink, the E's top stroke, one
    // in from where the value starts, on the third row of its text 4 under the row's top
    said.menu = .{ .tab = .mixer };
    controls.publish(&said);
    const eq = deck.scene.targets.rowBox(@backingInt(deck.control.menu.MixerRow.eq_curve));
    const value_x: u16 = @intCast(@as(i32, eq.x) + (1 + deck.config.screen.menu_label_chars) * deck.scene.face.advance + 1);
    const value_y: u16 = @intCast(@as(i32, eq.y) + 6);
    try pictured(3, &.{.{ value_x, value_y, label }});
    var file_page: deck.disk.browser.View = .{ .generation = 7, .state = .ready, .place = .peer, .path = .cut("DESKTOP/library/audio"), .count = 2 };
    file_page.rows[0] = .{ .name = .cut("FIRST.WAV"), .what = .file };
    file_page.rows[1] = .{ .name = .cut("CHOSEN.WAV"), .what = .file };
    browser.publish(&file_page);
    said.browser = .{ .generation = 7, .selected = 1 };
    controls.publish(&said);
    try pictured(3, &.{
        // the chosen row, the second (176 to 215), has the mark along its foot; the first's
        // foot is its cell's grey
        .{ 129, 214, 0xFFB300 },
        .{ 129, 174, 0x3C3C3C },
    });
    file_page.generation += 1;
    browser.publish(&file_page);
    try pictured(3, &.{.{ 129, 214, 0x3C3C3C }});
    said.browser = null;

    // closed: the decks' view again; and no selection said, so the left deck's flank block,
    // where the mark will be, has its own ground to its edge: dark, the deck still locked
    const on: deck.core.ui.Target = .{ .kind = .opener, .deck = 0 };
    const block = deck.scene.targets.boxOf(on);
    const x0: u16 = @intCast(block.x);
    const y0: u16 = @intCast(block.y);
    const x1: u16 = x0 + block.w - 1;
    const y1: u16 = y0 + block.h - 1;
    // a pixel in each side's middle, and the pixel next inside it
    const edges = [_][2]u16{ .{ x0 + block.w / 2, y0 }, .{ x0, y0 + block.h / 2 }, .{ x1, y0 + block.h / 2 }, .{ x0 + block.w / 2, y1 } };
    const ground = 0x1E1E1E;
    said.menu = null;
    controls.publish(&said);
    try pictured(3, &.{
        .{ 122, 300, 0x101010 },
        .{ edges[0][0], edges[0][1], ground },
        .{ edges[1][0], edges[1][1], ground },
        .{ edges[2][0], edges[2][1], ground },
        .{ edges[3][0], edges[3][1], ground },
    });

    // the selection's mark, as the controls thread says it while it shows: a frame 2 wide
    // in white just inside the block's edge, over everything. It stands for as long as it
    // is published, so the picture is of it whenever the runner takes it
    const white = 0xFFFFFF;
    said.focused = on;
    controls.publish(&said);
    try pictured(3, &.{
        .{ x0, y0, white },
        .{ x1, y1, white },
        .{ edges[0][0], y0 + 1, white },
        .{ edges[0][0], y0 + 2, ground },
        .{ x0 + 1, edges[1][1], white },
        .{ x0 + 2, edges[1][1], ground },
        .{ x1 - 1, edges[2][1], white },
        .{ x1 - 2, edges[2][1], ground },
        .{ edges[3][0], y1 - 1, white },
        .{ edges[3][0], y1 - 2, ground },
        // nothing of it outside the block
        .{ edges[3][0], y1 + 1, column },
    });
    // none shown: the block to its edge again
    said.focused = null;
    controls.publish(&said);
    try pictured(3, &.{ .{ edges[0][0], edges[0][1], ground }, .{ edges[3][0], edges[3][1], ground } });

    // a pairing code standing, as the deck-net thread says it: its box across both decks
    // under the bands, the first figure an eight, its top stroke lit; the second a one, its
    // right stroke lit and its top not; CANCEL's cell
    const in_a_minute = os.sys.monotonicNs() + 60 * std.time.ns_per_s;
    pairing.publish(&.{ .code = .{ 8, 1, 2, 3, 4, 5 }, .until_ns = in_a_minute, .tries = 3 });
    try pictured(3, &.{
        .{ 162, 158, 0x2C2C2C },
        .{ 260, 198, 0xE0E0E0 },
        .{ 332, 210, 0xE0E0E0 },
        .{ 310, 198, 0x2C2C2C },
        .{ 322, 334, 0x3C3C3C },
    });

    // no code, and none ended: no box, the decks' view under it again
    pairing.publish(&.{});
    try pictured(3, &.{.{ 162, 158, 0x101010 }});

    thread.stop();
    try testing.expectEqual(os.Thread.State{ .ended = .requested }, thread.thread.current());
    // everything the thread opened is closed, each frame's fence with it
    try testing.expectEqual(open_before, descriptorsOpen());
    var drawn: Draw.Said = undefined;
    try testing.expect(shared.said.read(&drawn) != null);
    try testing.expectEqual(@as(u32, 0), drawn.dropped);
    // each part of a frame was timed. How long each took is not judged: the graphics cores
    // work on the host's clock
    const times = drawn.times;
    inline for (.{ "begun", "paint", "submit", "drawn", "commit", "shown" }) |name| {
        const part = @field(times, name);
        try testing.expect(part.longest_us > 0);
        std.debug.print("{s}: the longest {d} us, the mean {d} us\n", .{ name, part.longest_us, part.mean_us });
    }
    // no refresh passed between a frame shown and the next one begun, at any frame of the run:
    // a thread that lets one pass shows at best every second refresh a new frame, however
    // soon its pictures are done
    try testing.expect(times.begun.longest_us < drawn.refresh_us);
}

test "the rows a lane shows as not read are counted, and a playhead's window moved as the loader moves it leaves none" {
    try os.sched.lockPresentMemory();
    const left = lane.of(.left);
    const loaded: Loaded = .{ .lane = left, .load = 9 };
    const detail = deck.waveform.detail;
    // a minute of track, the playhead at its row 1,534, on the lane's pixel row 767, and still
    const at = 2 * 767;
    var report = reported(loaded, .stopped, 0);
    report.view.at = .{ .frame = @intCast(detail.frameOf(at)) };
    report.view.frames = 60 * deck.config.arena.rate;
    reports[0].publish(&report);
    lanes[left].publish(&.{ .held = .{ .ready = .{ .loaded = loaded, .frames = report.view.frames, .name = .cut("TONE.WAV") } } });
    // the window still at the track's first row, every row of it made: the lane's top shows
    // pixel row 767 + 304, and the window ends before 1,024, at two rows each
    var rows: deck.waveform.Detail = .{ .of = loaded, .first = 0, .made = .full };
    details[left].publish(&rows);
    controls.publish(&.{});
    try begin();
    defer end();
    try awaitFrames(try frames(), 3);
    try testing.expectEqual(@as(u16, 767 + 304 - 1_023), try unread());

    // moved as the loader moves it, its rows made: none
    var window: deck.core.audio.waveform.Detail(deck.waveform.Detail.count, 4_096) = .{};
    window.begin(report.view.frames, deck.config.arena.rate, 0);
    try testing.expect(window.follow(at, detail.sight));
    rows.first = window.first;
    details[left].publish(&rows);
    try awaitFrames(try frames(), 3);
    try testing.expectEqual(@as(u16, 0), try unread());
    // and the frames that showed any are counted no further
    var before: Draw.Said = undefined;
    try far.readWhole(&shared.said, &before);
    try testing.expect(before.unread_frames != 0);
    try awaitFrames(before.frames, 3);
    var after: Draw.Said = undefined;
    try far.readWhole(&shared.said, &after);
    try testing.expectEqual(before.unread_frames, after.unread_frames);
}

/// The rows the last frame made showed as not read.
fn unread() !u16 {
    var said: Draw.Said = undefined;
    try far.readWhole(&shared.said, &said);
    return said.unread;
}

/// The case's thread, made anew over what is published.
fn make() void {
    thread.init(&shared, .{ .{ .report = &reports[0], .points = &points[0] }, .{ .report = &reports[1], .points = &points[1] } }, .{ .lanes = &lanes, .marks = &marks, .overviews = &overviews, .details = &details, .browser = &browser, .peer = &peer }, &controls, .{ .versions = &versions, .status = &status }, &pairing);
}

/// The case's thread made anew (`make`) and started, and in its place, its first frame
/// shown; stopped again if it is not. `end` ends it.
fn begin() !void {
    shared = .{};
    make();
    try thread.start();
    errdefer if (thread.thread.current() != .ended) thread.stop();
    try testing.expectEqual(os.Thread.Placed.in_place, thread.thread.awaitInPlace(5 * std.time.ns_per_s));
}

/// The thread stopped, unless the case saw it end.
fn end() void {
    if (thread.thread.current() != .ended) thread.stop();
}

/// How many descriptors the program has open, of the first 1,024.
fn descriptorsOpen() u32 {
    var open: u32 = 0;
    for (0..1024) |fd| open += @intFromBool(!os.sys.failed(linux.fcntl(@intCast(fd), linux.F.GETFD, 0)));
    return open;
}

/// Whether the program has a card's memory mapped, which holds the card open.
fn cardMapped() !bool {
    const fd = os.sys.open("/proc/self/maps", .{ .ACCMODE = .RDONLY }, 0) orelse return error.NoMaps;
    defer os.sys.close(fd);
    // the end of each read is kept, so a name across two is seen
    const name = "/dev/dri/";
    var buf: [4096]u8 = undefined;
    var kept: usize = 0;
    while (true) {
        const got = switch (os.sys.read(fd, buf[kept..])) {
            .bytes => |bytes| bytes.len,
            .err => return error.NoMaps,
        };
        if (got == 0) return false;
        const have = buf[0 .. kept + got];
        if (std.mem.indexOf(u8, have, name) != null) return true;
        kept = @min(have.len, name.len - 1);
        std.mem.copyForwards(u8, buf[0..kept], have[have.len - kept ..]);
    }
}

test "stopped while it draws, at any place in a refresh, it ends with no frame on its way, and holds nothing of the display" {
    try os.sched.lockPresentMemory();
    // stops an eighth of a refresh apart over the watch's two. The panel's light stays as it is
    var judged: u32 = 0;
    for (0..16) |eighth| {
        controls.publish(&.{ .panel_lit = true });
        try begin();
        defer end();
        // the late periods counted before the last frames asked for: one counted since may be
        // of the frame the stop finds on its way
        var before: Draw.Said = undefined;
        try far.readWhole(&shared.said, &before);
        try awaitFrames(try frames(), 3);
        try testing.expect(try cardMapped());
        const until = os.sys.monotonicNs() + eighth * before.refresh_us * std.time.ns_per_us / 8;
        while (os.sys.monotonicNs() < until) {}
        thread.stop();
        try testing.expectEqual(os.Thread.State{ .ended = .requested }, thread.thread.current());
        try testing.expect(try level(board.panel.light.path) != 0);
        try testing.expect(!try cardMapped());
        var after: Draw.Said = undefined;
        try testing.expect(shared.said.read(&after) != null);
        // a frame a busy host made late may be left on its way
        if (after.late != before.late) continue;
        judged += 1;
        // the thread has ended: the frames the panel has shown, as it counted them
        try testing.expectEqual(after.frames, thread.shown);
    }
    try testing.expect(judged != 0);
}

test "the display lost after a frame was shown: the light is put out" {
    try os.sched.lockPresentMemory();
    controls.publish(&.{});
    try begin();
    defer end();
    try awaitFrames(try frames(), 3);
    // the card's descriptor made another's, which takes no flip and has no events to read
    const other = os.sys.open("/dev/null", .{ .ACCMODE = .RDWR }, 0) orelse return error.NoNull;
    defer os.sys.close(other);
    try testing.expect(!os.sys.failed(linux.dup3(other, thread.display.fd(), 0)));
    thread.thread.join();
    try testing.expectEqual(os.Thread.State{ .ended = .body }, thread.thread.current());
    try testing.expectEqual(@as(u32, 0), try level(board.panel.light.path));
}

/// A level of the kernel's backlight written, as a program that ended left it.
fn leave(to: u32) !void {
    var text: [16]u8 = undefined;
    switch (os.sys.writeFile(board.panel.light.path, try std.fmt.bufPrint(&text, "{d}", .{to}))) {
        .wrote => {},
        else => return error.LevelRefused,
    }
}

/// The display switched off, as a start of the machine finds it: the kernel leaves it on when a
/// program ends.
fn displayOff() !void {
    // DRM_IOCTL_MODE_SETCRTC's argument: no connector, no buffer and no mode is off
    const Crtc = extern struct {
        connectors: u64 = 0,
        count: u32 = 0,
        id: u32,
        fb_id: u32 = 0,
        x: u32 = 0,
        y: u32 = 0,
        gamma_size: u32 = 0,
        mode_valid: u32 = 0,
        mode: [68]u8 = @splat(0),
    };
    var card = try devices.display.kms.Card.open();
    defer card.close();
    var off: Crtc = .{ .id = card.crtc_id };
    try devices.display.drm.call(card.fd, os.ioctl.number(.read_write, 'd', 0xa2, @sizeOf(Crtc)), &off);
}

test "the light stays with the picture when the program ends, and a start leaves one at its level as it is, before the controls say it may come up and after" {
    try os.sched.lockPresentMemory();
    {
        controls.publish(&.{ .panel_lit = true });
        try begin();
        defer end();
        try awaitLit();
    }
    const left = try level(board.panel.light.path);
    // the kernel's word, whatever the level's file says: 0 is on
    try testing.expectEqual(@as(u32, 0), try level(board.panel.light.power_path));
    controls.publish(&.{});
    try begin();
    defer end();
    for ([_]bool{ false, true }) |lit| {
        controls.publish(&.{ .panel_lit = lit });
        try awaitFrames(try frames(), 3);
        try testing.expectEqual(left, try level(board.panel.light.path));
        try testing.expectEqual(@as(u32, 0), try level(board.panel.light.power_path));
    }
}

test "a light found off with the display, out, or on its way up stays where it is with frames shown until the controls say it may come up, and rises to its level from there" {
    try os.sched.lockPresentMemory();
    const Found = enum { display_off, out, part_way };
    for ([_]Found{ .display_off, .out, .part_way }) |found| {
        const from: u32 = switch (found) {
            .display_off, .out => 0,
            .part_way => 300,
        };
        switch (found) {
            // the level's file keeps one that would light the panel with the mode
            .display_off => {
                try displayOff();
                try testing.expect(try level(board.panel.light.power_path) != 0);
                try testing.expect(try level(board.panel.light.path) != 0);
            },
            .out, .part_way => try leave(from),
        }
        controls.publish(&.{});
        try begin();
        defer end();
        try awaitFrames(try frames(), 3);
        try testing.expectEqual(@as(u32, 0), try level(board.panel.light.power_path));
        try testing.expectEqual(from, try level(board.panel.light.path));
        controls.publish(&.{ .panel_lit = true });
        try awaitLitFrom(from);
    }
}
