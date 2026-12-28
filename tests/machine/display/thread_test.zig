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
const draw = @import("zlktr_core").draw;
const far = @import("far");
const rt = deck.core.rt;
const Step = far.Step;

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
var versions: deck.info.Versions = .{ .build = .of("0123456789AB"), .changed = false, .kernel = .of("6.6.0"), .loader = null };
var status: rt.Published(deck.info.Status) = .{};
/// And what the deck-net thread would say of pairing.
var pairing: rt.Published(deck.scene.pairing.Pairing) = .{};
var shared: Draw.Shared = undefined;
var thread: Draw = undefined;

/// A deck's report with this load, transport and tempo: what the case says a deck is.
fn reported(loaded: ?Loaded, transport: engine.deck.Transport, tempo: i32) engine.Report {
    return .{ .view = .{ .at = .{ .frame = 0 }, .of = loaded, .frames = 44_100, .tempo = tempo, .transport = transport }, .clock = std.mem.zeroes(@FieldType(engine.Report, "clock")), .written = 0, .step = 0, .starved = 0, .phase = .running };
}

/// The draw thread's frames given to the display since `from`, waited for until there are
/// `more`. Three after a change is published: the first may have been made from what the
/// thread read before the change; the second is made after it; and the thread gives the
/// third only once the second was shown, which its flip's event says. So at the third
/// the change is shown, and `far.picture` waits until the panel has it.
fn awaitFrames(from: u32, more: u32) !void {
    const until = os.sys.monotonicNs() + 5 * std.time.ns_per_s;
    while (os.sys.monotonicNs() < until) {
        var said: Draw.Said = undefined;
        if (shared.said.read(&said) != null and said.frames >= from + more) return;
        far.sleepMs(5);
    }
    return error.TooFewFrames;
}

/// A level of the kernel's backlight, from its file at `path`.
fn level(path: [*:0]const u8) !u32 {
    var text: [16]u8 = undefined;
    return switch (os.sys.readFile(path, &text)) {
        .whole => |w| std.fmt.parseInt(u32, std.mem.trim(u8, w, " \n"), 10),
        else => error.NoLevel,
    };
}

/// The backlight put out, as a stop of the program before leaves it.
fn putOut() !void {
    const fd = os.sys.open(deck.config.display.backlight_path, .{ .ACCMODE = .WRONLY }, 0) orelse return error.NoBacklight;
    defer os.sys.close(fd);
    try testing.expectEqual(os.sys.Write{ .wrote = 2 }, os.sys.write(fd, "0\n"));
    try testing.expectEqual(@as(u32, 0), try level(deck.config.display.backlight_path));
}

/// The draw thread's word that the panel is dark, waited for: given once the frame of the
/// ground alone is shown, and no frame is given after it.
fn awaitDark() !void {
    const until = os.sys.monotonicNs() + 5 * std.time.ns_per_s;
    while (os.sys.monotonicNs() < until) {
        var said: Draw.Said = undefined;
        if (shared.said.read(&said) != null and said.dark) return;
        far.sleepMs(5);
    }
    return error.NotDark;
}

fn frames() u32 {
    var said: Draw.Said = undefined;
    while (shared.said.read(&said) == null) far.sleepMs(1);
    return said.frames;
}

/// How many times the draw thread has gone to sleep and been woken, by the kernel's count.
fn wakes() !u64 {
    var path: [48]u8 = undefined;
    const at = try std.fmt.bufPrintSentinel(&path, "/proc/self/task/{d}/status", .{thread.thread.handle.getHandle()}, 0);
    var buf: [4096]u8 = undefined;
    const text = switch (os.sys.readFile(at, &buf)) {
        .whole => |whole| whole,
        .too_long, .err => return error.NoStatus,
    };
    const label = "\nvoluntary_ctxt_switches:";
    const line = text[(std.mem.indexOf(u8, text, label) orelse return error.NoCount) + label.len ..];
    return std.fmt.parseInt(u64, std.mem.trim(u8, line[0 .. std.mem.indexOfScalar(u8, line, '\n') orelse line.len], " \t"), 10);
}

test "the draw thread: in place with its first frame shown, a frame each refresh from what the decks say, stopped when asked" {
    var step = try Step.open();
    defer step.close();
    try os.sched.lockAllMemory();
    try shared.init();
    defer shared.deinit();

    const left = lane.of(.left);
    const first: Loaded = .{ .lane = left, .load = 1 };
    // the left deck holds a track and does not play; its lane says the same load
    reports[0].publish(&reported(first, .stopped, 0));
    lanes[left].publish(&.{ .held = .{ .ready = .{ .request = 1, .loaded = first, .frames = 44_100, .name = .of("TONE.WAV") } } });
    // and its overview, every column made and loud: a full bar the strip's whole height
    var overview: deck.waveform.Overview = .{ .of = first, .filled = deck.waveform.overview.columns };
    for (&overview.columns) |*c| c.* = .{ .peak = 255, .low = 0, .mid = 0, .high = 255 };
    overviews[left].publish(&overview);
    // and its rows about the playhead: a window from the track's start, the first 300 rows
    // made and loud, the rest not made
    var rows: deck.waveform.Detail = .{ .of = first, .first = 0 };
    for (rows.columns[0..300]) |*c| c.* = .{ .peak = 255, .low = 0, .mid = 0, .high = 255 };
    for (0..300) |r| rows.made.set(r);
    details[left].publish(&rows);

    make();
    try putOut();
    try thread.start();
    defer if (thread.thread.current() != .ended) thread.stop();
    try testing.expectEqual(deck.Thread.Placed.in_place, thread.thread.awaitInPlace(5 * std.time.ns_per_s));
    // the light found out is lit: the default's share, 89 of 248, of the greatest level this
    // kernel's tree gives, to the nearest
    const max: u64 = try level(deck.config.display.backlight_max_path);
    try testing.expectEqual((max * 89 + 124) / 248, try level(deck.config.display.backlight_path));

    // frames go on, each after the last was shown
    try awaitFrames(frames(), 4);
    const label = 0xE0E0E0;
    const column = 0x202020;
    // the band's second line says PAUSE: the second letter's top left, an A's, is not lit.
    // (A glyph's box sits at the pen, two pixels in from the band's corner, its strokes
    // starting on its third row, the pen 8 on a glyph: the P's corner is at 122, 22 and the
    // second letter's at 130, 22.)
    far.picture();
    far.pixel(122, 22, label);
    far.pixel(130, 22, column);
    // the left deck's flank block, the controls thread not heard from: a cell, unlocked
    far.pixel(10, 62, 0x3C3C3C);
    try step.caughtUp();

    // the deck plays now, a little fast: the panel follows within a few frames
    reports[0].publish(&reported(first, .playing, 25_000));
    try awaitFrames(frames(), 3);
    far.picture();
    // the band's first line: the name's T, two pixels in from the band's corner: its top
    // stroke, its third row, is all eight
    far.pixel(122, 4, label);
    far.pixel(129, 4, label);
    // at the line's right end what the deck's pads do, as its report says it, dim: HOT
    // CUE, seven characters ending two pixels from the band's edge, its H's two stems lit
    // on its third row and the band's ink between them
    far.pixel(342, 4, 0x686868);
    far.pixel(347, 4, 0x686868);
    far.pixel(344, 4, column);
    // the second line says PLAY now: the second letter's top left, an L's, is lit, and its
    // stem down to its foot
    far.pixel(122, 22, label);
    far.pixel(130, 22, label);
    far.pixel(130, 30, label);
    // and the right deck, which holds nothing, has no text in its band
    far.pixel(402, 4, column);
    far.pixel(402, 22, column);
    // the left deck's overview down its strip, 120 to 139 under the band, in its ink; the
    // playhead's mark at its top, the playhead being at the track's start; nothing of a
    // strip on the right deck
    const overview_ink = 0x909090;
    const position = 0xFFB300;
    far.pixel(120, 300, overview_ink);
    far.pixel(139, 479, overview_ink);
    far.pixel(140, 300, 0x101010);
    far.pixel(130, 56, position);
    far.pixel(130, 57, position);
    far.pixel(130, 58, overview_ink);
    far.pixel(670, 300, 0x101010);
    // the left deck's lane, 142 to 397 under the band, time running up: at the playhead's
    // line (row 360) the track's start; above it rows 1 to 299, made, full bars in the
    // lane's colour, up to the picture's row 61; rows 300 to 305 above that, not made, the
    // faint band; below the line the time before the track, nothing; the line white
    const lane_ink = 0x43A047;
    far.pixel(142, 359, lane_ink);
    far.pixel(397, 100, lane_ink);
    far.pixel(270, 61, lane_ink);
    // the faint band: the lane's colour at 48 of 255 over the background, by the core's
    // rounding as the emulator's model of it gives: (67 * 48 + 16 * 207 + 127) / 255 = 26,
    // (160 * 48 + 16 * 207 + 127) / 255 = 43, (71 * 48 + 16 * 207 + 127) / 255 = 26
    far.pixel(270, 56, 0x1A2B1A);
    far.pixel(270, 60, 0x1A2B1A);
    far.pixel(270, 360, 0xFFFFFF);
    far.pixel(270, 362, 0x101010);
    far.pixel(270, 479, 0x101010);
    far.pixel(141, 200, 0x101010);
    far.pixel(398, 200, 0x101010);
    try step.caughtUp();

    // the deck says its track's fourth hot cue, half way through the track: a tick across
    // the strip half way down it, 2 tall (211 of the strip's 422 rows under its band, the
    // picture's rows 267 and 268), in the hot cues' ink, the overview above and below; and
    // its line across the lane 50 rows of the track above the playhead's, the picture's row
    // 310, the lane's bars above and below
    var marked: engine.report.Points = .{ .of = first };
    marked.hot[3] = 22_050;
    points[0].publish(&marked);
    try awaitFrames(frames(), 3);
    far.picture();
    const hot_ink = 0xAB47BC;
    far.pixel(130, 266, overview_ink);
    far.pixel(120, 267, hot_ink);
    far.pixel(139, 268, hot_ink);
    far.pixel(130, 269, overview_ink);
    far.pixel(270, 309, lane_ink);
    far.pixel(270, 310, hot_ink);
    far.pixel(397, 310, hot_ink);
    far.pixel(270, 311, lane_ink);
    try step.caughtUp();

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
    marks[left].publish(&.{ .of = first, .marks = .{ .grid = .{ .grid = try .of(&.{4_410}, &.{0}, deck.core.units.beatFramesFromMicroBpm(44_100, 120_000_000), 0) } } });
    try awaitFrames(frames(), 3);
    far.picture();
    far.pixel(130, 182, overview_ink);
    far.pixel(130, 183, 0x7E9496);
    far.pixel(130, 224, 0x7E9496);
    far.pixel(130, 225, overview_ink);
    far.pixel(270, 330, 0x21A684);
    far.pixel(270, 320, 0x21A684);
    far.pixel(270, 325, lane_ink);
    const beat_ink = 0xB0BEC5;
    far.pixel(270, 349, lane_ink);
    far.pixel(270, 350, beat_ink);
    far.pixel(397, 350, beat_ink);
    far.pixel(270, 351, lane_ink);
    // the picture is taken before anything more is published: it is asked for, not waited for
    try step.caughtUp();
    // another load's points are not this track's: nothing of them is drawn
    marked.of = .{ .lane = left, .load = 2 };
    points[0].publish(&marked);
    try awaitFrames(frames(), 3);
    far.picture();
    far.pixel(120, 267, overview_ink);
    far.pixel(270, 310, lane_ink);
    far.pixel(130, 200, overview_ink);
    far.pixel(270, 330, lane_ink);
    try step.caughtUp();

    // the deck playing, its lane scrolling: the display takes a flip at nearly every frame's
    // end over two seconds, the panel's rate. A thread held to half the rate (the kernel's
    // flip event a frame late, as one kernel had it) would be near five hundred thousandths.
    // Judged on the host's clock with the links unheld (-Dcounted=false -Dlink-hold-us=0), on
    // the development machine: 1000 thousandths in each of three runs. On the counted clock the
    // rate moves with the host's load, and is said. On origin's runners, the links held, a frame's
    // painting takes up to 17.6 ms against the 16.24 ms period, and they gave 528: there the
    // runner says the rate and does not judge it
    far.displayCount();
    far.sleepMs(2000);
    far.displayRate(800, 1000);
    try step.caughtUp();

    // the lane has committed another track and the next is not yet ready: the first is let
    // go, its pages the next's, and reads as silence though the report still names it. The
    // band is a deck's loading the next: the next's name, dim, on the first line, its N's
    // top row lit at either side
    lanes[left].publish(&.{ .asked = .{ .loading = .{ .request = 2, .name = .of("NEXT.WAV") } } });
    try awaitFrames(frames(), 3);
    far.picture();
    far.pixel(122, 4, 0x686868);
    far.pixel(127, 4, 0x686868);
    try step.caughtUp();

    // the left deck's brake and start locked, its panel whole for half a minute: drawn dark
    // but for the lock's toggle, and its flank's block dark. The background's ink at the
    // overlay's cover of 176 over each, by the core's rounding: over the panel's 0x2C,
    // (16 * 176 + 44 * 79 + 127) / 255 = 25; over a cell's 0x3C, (16 * 176 + 60 * 79 + 127)
    // / 255 = 30
    const now = os.sys.monotonicNs();
    var said: Controls.Said = .{};
    said.overlays[0] = .{ .vinyl = .{ .times = .{ .brake_ms = 700, .start_ms = 700 }, .locked = true }, .overlay = .{ .shown_ns = now -| std.time.ns_per_s, .adjusted_ns = now + 30 * std.time.ns_per_s } };
    controls.publish(&said);
    try awaitFrames(frames(), 3);
    far.picture();
    far.pixel(122, 62, 0x191919);
    far.pixel(130, 70, 0x1E1E1E);
    far.pixel(10, 62, 0x1E1E1E);
    // the lock's cell, beside LIFT, as it is, and its mark along its foot; a fraction's cell
    // dark; the right deck's block as it is
    far.pixel(258, 118, 0x3C3C3C);
    far.pixel(300, 155, 0xFFB300);
    far.pixel(258, 310, 0x1E1E1E);
    far.pixel(690, 62, 0x3C3C3C);
    try step.caughtUp();

    // the overlay's times as they start, never adjusted: the panel is gone whatever the
    // machine's clock (this case may run seconds after its boot), the lane's ground under it
    // again; the block stays, dark while locked
    said.overlays[0].overlay = .{};
    controls.publish(&said);
    try awaitFrames(frames(), 3);
    far.picture();
    far.pixel(200, 200, 0x101010);
    far.pixel(258, 310, 0x101010);
    far.pixel(10, 62, 0x1E1E1E);
    try step.caughtUp();

    // the settings menu open on INFO, as the controls thread will say it once MENU is bound:
    // its ground between the side columns under the bands, the INFO tab marked along its
    // foot, the DECK tab not; the flank's block still over its column
    status.publish(&.{ .temperature_mc = 48_250 });
    said.menu = .{ .tab = .info };
    controls.publish(&said);
    try awaitFrames(frames(), 3);
    far.picture();
    far.pixel(122, 300, 0x2C2C2C);
    far.pixel(500, 103, 0xFFB300);
    far.pixel(190, 103, 0x3C3C3C);
    far.pixel(10, 62, 0x1E1E1E);
    // INFO's first row is a heading, on the menu's ground
    far.pixel(130, 114, 0x2C2C2C);
    try step.caughtUp();

    // on DECK: its JOG DISPLAY row a cell to touch
    said.menu = .{ .tab = .deck };
    said.jog_display = .artwork;
    controls.publish(&said);
    try awaitFrames(frames(), 3);
    far.picture();
    far.pixel(130, 114, 0x3C3C3C);
    try step.caughtUp();

    // The outgoing connection's NETWORK tab, then the navigator's second row selected.
    // The disk and controller publish independently, as they do in the program.
    peer.publish(&.{ .state = .present, .name_len = 0, .port = 5640, .address = .{ 192, 0, 2, 1 } });
    said.menu = .{ .tab = .network };
    controls.publish(&said);
    try awaitFrames(frames(), 3);
    far.picture();
    far.pixel(600, 103, 0xFFB300);
    // FILES, its fifth row, a cell to touch: row 4 at y 208
    far.pixel(130, 210, 0x3C3C3C);
    try step.caughtUp();
    // SYSTEM's PAIR: a pairing publication with no snapshot yet (a start pending or failed)
    // says NOT SERVING in dim ink, not WITH THE DESKTOP in the label's. The value's first
    // glyph's top-left stroke: the value starts at x 224 (the label's 12 characters of 8 from
    // x 128), row 0's text at y 116, a glyph's strokes from its third row
    said.menu = .{ .tab = .system };
    controls.publish(&said);
    try awaitFrames(frames(), 3);
    far.picture();
    far.pixel(224, 118, 0x686868);
    try step.caughtUp();
    pairing.publish(&.{});
    try awaitFrames(frames(), 3);
    far.picture();
    far.pixel(224, 118, label);
    try step.caughtUp();
    // MIXER's EQ CURVE, its fifth row: EQUALIZER in the label's ink, the E's top stroke, one
    // in from where the value starts, on the third row of its text 4 under the row's top
    said.menu = .{ .tab = .mixer };
    controls.publish(&said);
    try awaitFrames(frames(), 3);
    far.picture();
    const eq = deck.scene.targets.rowBox(@backingInt(deck.control.menu.MixerRow.eq_curve));
    const value_x: u16 = @intCast(@as(i32, eq.x) + deck.config.screen.menu_label_chars * deck.scene.face.advance + 1);
    const value_y: u16 = @intCast(@as(i32, eq.y) + 6);
    far.pixel(value_x, value_y, label);
    try step.caughtUp();
    var file_page: deck.disk.browser.View = .{ .generation = 7, .state = .ready, .place = .peer, .path = .of("DESKTOP/library/audio"), .count = 2 };
    file_page.rows[0] = .{ .name = .of("FIRST.WAV"), .directory = false };
    file_page.rows[1] = .{ .name = .of("CHOSEN.WAV"), .directory = false };
    browser.publish(&file_page);
    said.browser = .{ .generation = 7, .selected = 1 };
    controls.publish(&said);
    try awaitFrames(frames(), 3);
    far.picture();
    // the chosen row, the second (176 to 215), has the mark along its foot; the first's
    // foot is its cell's grey
    far.pixel(129, 214, 0xFFB300);
    far.pixel(129, 174, 0x3C3C3C);
    try step.caughtUp();
    file_page.generation += 1;
    browser.publish(&file_page);
    try awaitFrames(frames(), 3);
    far.picture();
    far.pixel(129, 214, 0x3C3C3C);
    try step.caughtUp();
    said.browser = null;

    // closed: the decks' view again
    said.menu = null;
    controls.publish(&said);
    try awaitFrames(frames(), 3);
    far.picture();
    far.pixel(122, 300, 0x101010);
    try step.caughtUp();

    // a pairing code standing, as the deck-net thread says it: its box across both decks
    // under the bands, the first figure an eight, its top stroke lit; the second a one, its
    // right stroke lit and its top not; CANCEL's cell
    const in_a_minute = os.sys.monotonicNs() + 60 * std.time.ns_per_s;
    pairing.publish(&.{ .code = .{ 8, 1, 2, 3, 4, 5 }, .until_ns = in_a_minute, .tries = 3 });
    try awaitFrames(frames(), 3);
    far.picture();
    far.pixel(162, 158, 0x2C2C2C);
    far.pixel(260, 198, 0xE0E0E0);
    far.pixel(332, 210, 0xE0E0E0);
    far.pixel(310, 198, 0x2C2C2C);
    far.pixel(322, 334, 0x3C3C3C);
    try step.caughtUp();

    // no code, and none ended: no box, the decks' view under it again
    pairing.publish(&.{});
    try awaitFrames(frames(), 3);
    far.picture();
    far.pixel(162, 158, 0x101010);
    try step.caughtUp();

    // the stop's dark step: the ground alone, where the band was, and once it is shown no
    // frame more
    said.dark = true;
    controls.publish(&said);
    // the thread says the panel is dark once the ground, its last frame, is shown, however
    // long a frame takes to paint
    try awaitDark();
    try testing.expectEqual(@as(u32, 0), try level(deck.config.display.backlight_path));
    const asleep_at = frames();
    far.picture();
    far.pixel(300, 50, 0x101010);
    try step.caughtUp();
    // and nothing wakes the thread but the stop. A watch set before the last frame was shown
    // may end first
    far.sleepMs(100);
    const slept_at = try wakes();
    far.sleepMs(500);
    try testing.expectEqual(asleep_at, frames());
    try testing.expectEqual(slept_at, try wakes());

    thread.stop();
    try testing.expectEqual(deck.Thread.State{ .ended = .requested }, thread.thread.current());
    var drawn: Draw.Said = undefined;
    try testing.expect(shared.said.read(&drawn) != null);
    try testing.expectEqual(@as(u32, 0), drawn.dropped);
    // each part of a frame was timed: something, and less than a second
    for ([_]u32{ drawn.times.paint_us, drawn.times.submit_us, drawn.times.commit_us, drawn.times.shown_us }) |us| try testing.expect(us > 0 and us < std.time.us_per_s);
    std.debug.print("the longest: painting {d} us, submit {d} us, commit {d} us, commit to shown {d} us\n", .{ drawn.times.paint_us, drawn.times.submit_us, drawn.times.commit_us, drawn.times.shown_us });
}

/// The case's thread, made anew over what is published.
fn make() void {
    thread.init(&shared, .{ .{ .report = &reports[0], .points = &points[0] }, .{ .report = &reports[1], .points = &points[1] } }, .{ .lanes = &lanes, .marks = &marks, .overviews = &overviews, .details = &details, .browser = &browser, .peer = &peer }, &controls, .{ .versions = &versions, .status = &status }, &pairing);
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
    try os.sched.lockAllMemory();
    // stops an eighth of a refresh apart over the watch's two, every other with the dark word
    // given just before it
    var judged: u32 = 0;
    for (0..16) |eighth| {
        try shared.init();
        defer shared.deinit();
        controls.publish(&.{});
        make();
        try thread.start();
        errdefer if (thread.thread.current() != .ended) thread.stop();
        try testing.expectEqual(deck.Thread.Placed.in_place, thread.thread.awaitInPlace(5 * std.time.ns_per_s));
        // the late periods counted before the last frames asked for: one counted since may be
        // of the frame the stop finds on its way
        var before: Draw.Said = undefined;
        while (shared.said.read(&before) == null) {}
        try awaitFrames(frames(), 3);
        try testing.expect(try cardMapped());
        const until = os.sys.monotonicNs() + eighth * before.refresh_us * std.time.ns_per_us / 8;
        while (os.sys.monotonicNs() < until) {}
        const dark = eighth % 2 == 1;
        if (dark) controls.publish(&.{ .dark = true });
        thread.stop();
        try testing.expectEqual(deck.Thread.State{ .ended = .requested }, thread.thread.current());
        try testing.expectEqual(dark, try level(deck.config.display.backlight_path) == 0);
        try testing.expect(!try cardMapped());
        var after: Draw.Said = undefined;
        try testing.expect(shared.said.read(&after) != null);
        // a frame a busy host made late may be left on its way
        if (after.late != before.late) continue;
        judged += 1;
        try testing.expectEqual(after.frames, after.shown);
    }
    try testing.expect(judged != 0);
}

test "told to be dark and stopped at any place in its start, it leaves the light out" {
    try os.sched.lockAllMemory();
    for (0..8) |step| {
        try shared.init();
        defer shared.deinit();
        controls.publish(&.{});
        make();
        try thread.start();
        far.sleepMs(@intCast(step * 8));
        controls.publish(&.{ .dark = true });
        thread.stop();
        try testing.expectEqual(deck.Thread.State{ .ended = .requested }, thread.thread.current());
        try testing.expectEqual(@as(u32, 0), try level(deck.config.display.backlight_path));
    }
}

test "the display lost after a frame was shown: the light is put out and the panel said to be dark, which the machine's stop waits for" {
    try os.sched.lockAllMemory();
    try shared.init();
    defer shared.deinit();
    controls.publish(&.{});
    make();
    try thread.start();
    defer if (thread.thread.current() != .ended) thread.stop();
    try testing.expectEqual(deck.Thread.Placed.in_place, thread.thread.awaitInPlace(5 * std.time.ns_per_s));
    try awaitFrames(frames(), 3);
    // the card's descriptor made another's, which takes no flip and has no events to read
    const other = os.sys.open("/dev/null", .{ .ACCMODE = .RDWR }, 0) orelse return error.NoNull;
    defer os.sys.close(other);
    try testing.expect(!os.sys.failed(linux.dup3(other, thread.display.fd(), 0)));
    try awaitDark();
    try testing.expectEqual(@as(u32, 0), try level(deck.config.display.backlight_path));
    thread.thread.join();
    try testing.expectEqual(deck.Thread.State{ .ended = .body }, thread.thread.current());
}

test "started with the dark word given, it leaves the light out" {
    try os.sched.lockAllMemory();
    try shared.init();
    defer shared.deinit();
    controls.publish(&.{ .dark = true });
    make();
    try thread.start();
    defer thread.stop();
    try testing.expectEqual(deck.Thread.Placed.in_place, thread.thread.awaitInPlace(5 * std.time.ns_per_s));
    try awaitDark();
    try testing.expectEqual(@as(u32, 0), try level(deck.config.display.backlight_path));
}
