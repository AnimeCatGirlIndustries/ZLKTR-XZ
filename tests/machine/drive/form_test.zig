//! A desktop's file already in a deck's page form (zlktr-core's audio-form.md): its samples
//! are the arena's pages as they lie, whatever its source was. The files are what a desktop
//! serves, made here by the one writer a desktop has, zlktr-core's `form_file`.
const std = @import("std");
const deck = @import("deck");
const bench = @import("bench.zig");
const desktop = @import("desktop.zig");
const lanes = @import("lanes.zig");
const tracks = @import("tracks.zig");

const testing = std.testing;
const audio = deck.core.audio;
const form = audio.form;
const lane = deck.disk.lane;
const Arena = deck.arena.Deck;
const page_frames = 4096;

/// Room for three seconds of the page form, and for a source of as long.
const room = 1024 * 1024;

/// The writer, with the deck's own MP3 decoder; and what it works in.
var writing: audio.form_file.Writing(@FieldType(deck.disk.Decoding, "mp3")) = undefined;
var plan_room: audio.form_file.Room = undefined;
var rows: [512]deck.core.model.waveform.Column = undefined;

/// `source` as a desktop serves it, written into `out`.
fn converted(source: []const u8, out: []u8) ![]const u8 {
    const from: deck.core.tags.Bytes = .{ .bytes = source };
    const planned = try audio.form_file.planOf(from, source.len, 1, &plan_room);
    const plan = planned.convert;
    writing.begin(plan, &rows);
    var at: usize = 0;
    while (true) switch (writing.step(from)) {
        .piece => |piece| {
            @memcpy(out[at..][0..piece.bytes.len], piece.bytes);
            at += piece.bytes.len;
        },
        .done => break,
        .failed => |why| {
            std.debug.print("not converted: {t}\n", .{why});
            return error.TestUnexpectedResult;
        },
    };
    try testing.expectEqual(plan.size(), at);
    return out[0..at];
}

var session: desktop.Session = undefined;
var source_bytes: [4][room]u8 = undefined;
var form_bytes: [4][room]u8 = undefined;
var heard: [page_frames][2]f32 = undefined;
var heard_other: [page_frames][2]f32 = undefined;

// This case guards what is heard and drawn, not which way the pages were made: a page-form
// file is also a plain 24-bit WAV, so a loader that knew no mark would decode it to the same
// samples. That the mark is read is the two cases' after it.
test "a desktop's MP3, FLAC, AIFF and WAV, converted, each loaded: its length is the mark's, every page its file's samples and then silence, the overview and every frame what the deck makes of the source itself" {
    const second = 44_100;
    const sources = [_]struct { name: []const u8, as_it_is: []const u8, bytes: []const u8 }{
        .{ .name = "one.mp3", .as_it_is = "one, as it is.mp3", .bytes = tracks.makeHeardMp3(&source_bytes[0], 100, 576, 1000) },
        .{ .name = "two.flac", .as_it_is = "two, as it is.flac", .bytes = tracks.makeFlac(&source_bytes[1], 3 * second, 0) },
        .{ .name = "three.aif", .as_it_is = "three, as it is.aif", .bytes = tracks.makeAiff(&source_bytes[2], second, 2 * second + 1) },
        .{ .name = "four.wav", .as_it_is = "four, as it is.wav", .bytes = tracks.makeWav(&source_bytes[3], 48_000, 2 * 48_000 + 77) },
    };
    // each as the desktop serves it, then as it is
    var files: [2 * sources.len]desktop.File = undefined;
    for (&sources, 0..) |source, i| {
        files[2 * i] = .{ .name = source.name, .bytes = .{ .held = try converted(source.bytes, &form_bytes[i]) } };
        files[2 * i + 1] = .{ .name = source.as_it_is, .bytes = .{ .held = source.bytes } };
    }
    try session.begin(&files);
    defer session.finish();
    const shared = &session.running.shared;
    const arena = session.running.arena();

    for (&sources, 0..) |source, i| {
        const file = files[2 * i].bytes.held;
        const mark = (try form.markOf(file[0..form.head_bytes])).?;
        const request: u32 = @intCast(10 * (i + 1));
        const page = try desktop.enterAudio(shared);
        try desktop.load(shared, .left, request, &page, try rowOf(&page, source.name));
        try desktop.load(shared, .right, request + 1, &page, try rowOf(&page, source.as_it_is));
        const ready = (try lanes.awaitLane(shared, lane.of(.left), .ready, request)).held.ready;
        const other = (try lanes.awaitLane(shared, lane.of(.right), .ready, request + 1)).held.ready;
        try testing.expectEqual(mark.frames, ready.frames);
        try testing.expectEqual(ready.frames, other.frames);
        try testing.expectEqualStrings(source.name, ready.name.slice());
        const overview = try lanes.awaitOverview(shared, lane.of(.left), ready.loaded);
        const by_deck = try lanes.awaitOverview(shared, lane.of(.right), other.loaded);
        try testing.expectEqualSlices(deck.core.model.waveform.Column, &by_deck.columns, &overview.columns);

        const data = file[mark.audio_offset..][0..@intCast(mark.audioBytes())];
        var loudest: f32 = 0;
        var first: u32 = 0;
        while (first < ready.frames) : (first += page_frames) {
            // the page whole: past the track's last frame it is silence, not what the page
            // held for the track before
            try testing.expectEqual(@as(u32, 0), deck.arena.read.run(Arena, arena, ready.loaded, first, &heard));
            try testing.expectEqual(@as(u32, 0), deck.arena.read.run(Arena, arena, other.loaded, first, &heard_other));
            for (&heard, &heard_other, first..) |frame, as_made, f| {
                for (frame, 0..) |sample, channel| {
                    const word: i24 = if (f < ready.frames) std.mem.readInt(i24, data[f * form.frame_bytes + channel * 3 ..][0..3], .little) else 0;
                    try testing.expectEqual(@as(f32, @floatFromInt(word)) * deck.arena.sample.scale, sample);
                    loudest = @max(loudest, @abs(sample));
                }
                // past the length the deck's own page may hold what a length rounded down leaves
                if (f < ready.frames) try testing.expectEqual(as_made, frame);
            }
        }
        try testing.expect(loudest > 0.01);
    }
}

/// The row of a page that names `name`.
fn rowOf(page: *const deck.disk.browser.View, name: []const u8) !u8 {
    for (page.rows[0..page.count], 0..) |*row, i| if (std.mem.eql(u8, row.name.slice(), name)) return @intCast(i);
    std.debug.print("no row names {s}\n", .{name});
    return error.TestUnexpectedResult;
}

/// A page-form file true to its mark, a frame longer than the longest track: only its first
/// bytes are ever asked for.
const too_long: form.Layout = .{ .frames = deck.config.arena.max_track_frames + 1, .waveform = false };

fn tooLongBytes(offset: u64, into: []u8) void {
    const head = comptime too_long.head(.{ .converter = 1, .version = 1, .rate = 44_100, .frames = too_long.frames }) ++ too_long.dataHead();
    for (into, @as(usize, @intCast(offset))..) |*b, at| b.* = if (at < head.len) head[at] else 0;
}

/// A page-form file true to its mark but for a second `fmt ` chunk where its tags' would be,
/// which says 22,050 Hz: a parser goes by the last before `data`.
fn otherRate(buf: []u8) []const u8 {
    const layout: form.Layout = .{ .frames = 44_100, .tags = 16, .waveform = false };
    const len: usize = @intCast(layout.size());
    @memset(buf[0..len], 0);
    const head = layout.head(.{ .converter = 1, .version = 1, .rate = 44_100, .frames = layout.frames });
    @memcpy(buf[0..head.len], &head);
    var fmt: bench.Made = .{ .buf = buf, .len = @intCast(layout.tagsAt()) };
    fmt.add("fmt ");
    fmt.word(16, .little);
    // integer PCM, two channels
    fmt.add(&.{ 1, 0, 2, 0 });
    fmt.word(22_050, .little);
    fmt.word(22_050 * form.frame_bytes, .little);
    fmt.add(&.{ form.frame_bytes, 0, 24, 0 });
    fmt.add(&layout.dataHead());
    std.debug.assert(fmt.len == layout.audioOffset());
    return buf[0..len];
}

test "a file whose mark is not true of it is loaded as the plain WAV it also is: its size, its data's length, a mark of no file, a layout not known, a second format's rate; one true to its mark whose track is too long is refused, and the track held stays" {
    const whole = try converted(tracks.makeWav(&source_bytes[0], 44_100, 44_100), &form_bytes[0]);
    const mark = (try form.markOf(whole[0..form.head_bytes])).?;
    // where the mark's body is: after RIFF's bytes, `fmt ` and the mark's own head
    const body = form.head_bytes - form.Mark.bytes;
    for (form_bytes[1..4]) |*copy| @memcpy(copy[0..whole.len], whole);
    // the data chunk's length, a frame less than the mark's; the source's rate, 0; the mark's
    // layout
    std.mem.writeInt(u32, form_bytes[1][@intCast(mark.dataHeadAt() + 4)..][0..4], @intCast(mark.audioBytes() - form.frame_bytes), .little);
    std.mem.writeInt(u32, form_bytes[2][body + 12 ..][0..4], 0, .little);
    form_bytes[3][body] = 2;
    const files = [_]desktop.File{
        .{ .name = "longer.wav", .bytes = .{ .held = whole }, .grown = .init(1) },
        .{ .name = "head.wav", .bytes = .{ .held = form_bytes[1][0..whole.len] } },
        .{ .name = "rate.wav", .bytes = .{ .held = form_bytes[2][0..whole.len] } },
        .{ .name = "layout.wav", .bytes = .{ .held = form_bytes[3][0..whole.len] } },
        .{ .name = "fmt.wav", .bytes = .{ .held = otherRate(&source_bytes[1]) } },
        .{ .name = "long.wav", .bytes = .{ .made = .{ .len = too_long.size(), .at = tooLongBytes } } },
    };
    // the second format's 22,050 Hz makes two of the arena's frames of each of its own
    const frames = [_]u32{ 44_100, 44_099, 44_100, 44_100, 88_200 };
    try session.begin(&files);
    defer session.finish();
    const shared = &session.running.shared;
    const left = lane.of(.left);

    const page = try desktop.enterAudio(shared);
    var held: deck.arena.Loaded = undefined;
    for (files[0..frames.len], frames, 1..) |*file, want, request| {
        errdefer std.debug.print("{s}\n", .{file.name});
        try desktop.load(shared, .left, @intCast(request), &page, try rowOf(&page, file.name));
        const ready = (try lanes.awaitLane(shared, left, .ready, @intCast(request))).held.ready;
        try testing.expectEqual(want, ready.frames);
        held = ready.loaded;
        if (file == &files[4]) continue;
        // its samples are its data's
        try testing.expectEqual(@as(u32, 0), deck.arena.read.run(Arena, session.running.arena(), held, 0, &heard));
        for (&heard, 0..) |frame, f| for (frame, 0..) |sample, channel| {
            const word = std.mem.readInt(i24, whole[@intCast(mark.audio_offset + f * form.frame_bytes + channel * 3)..][0..3], .little);
            try testing.expectEqual(@as(f32, @floatFromInt(word)) * deck.arena.sample.scale, sample);
        };
    }
    try desktop.load(shared, .left, frames.len + 1, &page, try rowOf(&page, "long.wav"));
    const said = try lanes.awaitLane(shared, left, .refused, frames.len + 1);
    try testing.expectEqual(deck.core.Refusal.too_long, said.asked.refused.why);
    try testing.expectEqual(held, said.held.ready.loaded);
}

test "a page-form file's marks are placed at its source's rate, as they are in the source itself: a cue between two frames of a 22,050 Hz file is at the frame that file has" {
    // the marks after a WAV's audio at 22,050 Hz: a cue at 11 ms, a loop from 511 to 1,511:
    // each half a frame past one of the file's, so placed by 44,100 Hz alone it is an odd frame
    var markers_bytes: [128]u8 = undefined;
    var frames_bytes: [512]u8 = undefined;
    var tag_bytes: [640]u8 = undefined;
    var markers: bench.Made = .{ .buf = &markers_bytes };
    bench.seratoMarkers(&markers, 2, 11, 0, 511, 1511);
    var frames: bench.Made = .{ .buf = &frames_bytes };
    bench.geobFrame(&frames, "Serato Markers2", markers.slice());
    var tag: bench.Made = .{ .buf = &tag_bytes };
    bench.id3Tag(&tag, frames.slice());
    var file: bench.Made = .{ .buf = &source_bytes[0], .len = tracks.makeWav(&source_bytes[0], 22_050, 2 * 22_050).len };
    file.add("id3 ");
    file.word(@intCast(tag.len), .little);
    file.add(tag.slice());
    if (tag.len & 1 == 1) file.add(&.{0});
    std.mem.writeInt(u32, source_bytes[0][4..8], @intCast(file.len - 8), .little);

    const files = [_]desktop.File{
        .{ .name = "converted.wav", .bytes = .{ .held = try converted(file.slice(), &form_bytes[0]) } },
        .{ .name = "source.wav", .bytes = .{ .held = file.slice() } },
    };
    try session.begin(&files);
    defer session.finish();
    const shared = &session.running.shared;
    const page = try desktop.enterAudio(shared);
    var marks: [2]deck.core.model.marks.Marks = undefined;
    for (&files, &marks, 1..) |*served, *read, request| {
        try desktop.load(shared, .left, @intCast(request), &page, try rowOf(&page, served.name));
        const ready = (try lanes.awaitLane(shared, lane.of(.left), .ready, @intCast(request))).held.ready;
        read.* = (try lanes.awaitMarks(shared, lane.of(.left), ready.loaded)).*;
    }
    try testing.expect(marks[1].points.hotCue(2).? & 1 == 0);
    try testing.expectEqual(marks[1].points, marks[0].points);
    try testing.expect(marks[0].points.loopAt(0) != null);
}

test "a page-form file whose bytes end inside a page, short of the length it was opened with: the pages before it are the file's, that page is not made, and the lane is gone; ended so before it could be played, its load is refused and the lane holds none" {
    const whole = try converted(tracks.makeWav(&source_bytes[0], 44_100, 3 * 44_100), &form_bytes[0]);
    const mark = (try form.markOf(whole[0..form.head_bytes])).?;
    // past the pages a load is ready at, and half a page more
    const cut_page = deck.config.load.ready_pages + 4;
    const held: usize = @intCast(mark.audio_offset + cut_page * Arena.page_bytes + Arena.page_bytes / 2);
    const early: usize = @intCast(mark.audio_offset + 4 * Arena.page_bytes + Arena.page_bytes / 2);
    const files = [_]desktop.File{
        .{ .name = "cut.wav", .bytes = .{ .held = whole[0..held] }, .grown = .init(@intCast(whole.len - held)) },
        .{ .name = "early.wav", .bytes = .{ .held = whole[0..early] }, .grown = .init(@intCast(whole.len - early)) },
    };
    try session.begin(&files);
    defer session.finish();
    const shared = &session.running.shared;
    const page = try desktop.enterAudio(shared);
    try desktop.load(shared, .left, 1, &page, 0);
    const gone = (try lanes.awaitLane(shared, lane.of(.left), .gone, 1)).held.gone;
    const data = whole[mark.audio_offset..];
    for (0..cut_page) |p| {
        try testing.expectEqual(@as(u32, 0), deck.arena.read.run(Arena, session.running.arena(), gone.loaded, @intCast(p * page_frames), &heard));
        for (&heard, p * page_frames..) |frame, f| for (frame, 0..) |sample, channel| {
            const word = std.mem.readInt(i24, data[f * form.frame_bytes + channel * 3 ..][0..3], .little);
            try testing.expectEqual(@as(f32, @floatFromInt(word)) * deck.arena.sample.scale, sample);
        };
    }
    try testing.expectEqual(@as(u32, page_frames), deck.arena.read.run(Arena, session.running.arena(), gone.loaded, cut_page * page_frames, &heard));

    // the same file ending a few pages in
    try desktop.load(shared, .left, 2, &page, 1);
    const refused = try lanes.awaitLane(shared, lane.of(.left), .refused, 2);
    try testing.expectEqual(deck.core.Refusal.incomplete, refused.asked.refused.why);
    try testing.expectEqual(lane.Held.none, refused.held);
}
