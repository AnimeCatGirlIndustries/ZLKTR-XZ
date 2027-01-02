//! A frame's list as the 3D core draws it: one texture, the atlas, and one stream of draws.
//! A fill is two triangles over the atlas's white block; a run of glyphs is two triangles a
//! glyph over the glyph's place in the face's page; a waveform is two triangles over its
//! slot of the atlas, a texel a pixel. Each is multiplied by its command's
//! ink at its cover and blended over what is below it, in the list's order. Commands one
//! after another in one ink at one cover are one draw: the first draw of a frame carries
//! the whole state and each later one only its colour.
//!
//! The atlas is two bytes a texel, a value and a coverage, sampled at the nearest texel.
//! From the left: a block of full value and coverage, which a fill samples; then the
//! face's page, the value full and the coverage the page's; then a slot a waveform source.
//! A whole track's slot holds its columns (`draw.wave`), a texel row a pixel row from the
//! top, and is written when they, or the strip's size, are not what it holds: as a
//! track's columns are made, which may be while it plays, and not once they all are. A
//! scrolling slot is a ring of the track's groups of rows, one a pixel row: texel row `g`
//! modulo the atlas's height holds the track's group `g`, the texture repeats down its height,
//! and a frame writes only the groups that came into sight or changed: one or two a lane while it plays, its whole
//! height after a jump or a load. What the slots hold is kept across frames (`Slots`). At most a slot's width by its height a source in a
//! frame, the bound on what a frame writes there. (On the unit, both lanes written whole each
//! frame cost the painting 10.3 ms and the panel 15 repeated refreshes in three minutes.)
//!
//! Pure but for the memory it is given: the atlas's texels and the vertices are the
//! graphics cores', mapped, and what the slots hold is the caller's to keep; this
//! writes them and builds the stream. A frame's work is
//! bounded by the list's two sizes and the waveforms' slots, which a display states. It is
//! called only once the frame before has been shown, which was after the core had drawn
//! it, so nothing it writes is being read.
const std = @import("std");
const draw = core.draw;
const core = @import("zlktr_core");
const Stream = @import("vivante/Stream.zig");
const scene = @import("../../screen.zig").scene;

const Colour = core.units.Colour;

/// The most commands and glyphs of a frame's list: the scene's own list's, which core makes
/// from each part's largest (`scene.screen.List`), so a part the scene gains is room the
/// painter has (the display's limits are made from these). At this layout 435 commands: the
/// decks' bands with eight hot cues, eight stored loops and 53 beats a deck in sight on the
/// strip and the lane, under the settings menu, the pairing code's box, both overlays and the
/// selection's mark. And 1,523 glyphs: the menu's rows of text over the bands, the box and both
/// overlays with their lift rows, and the hot cues' numbers, in the screen's face, 8 pixels a
/// character; a glyph costs a quad's vertices.
pub const max_commands: comptime_int = scene.screen.List.commands;
pub const max_glyphs: comptime_int = scene.screen.List.glyphs;
/// The largest page: the face's, 25 cells of 10 by 18 across and eight rows of them.
const page_w = 256;
const page_h = 144;
/// A waveform's slot: the widest strip, the tallest, and how many sources a frame has: a
/// deck's overview and its scrolling rows, each, for two decks.
const wave_w = 256;
const wave_h = 512;
pub const wave_sources = 4;

/// A fill is a quad and a glyph is a quad: no frame has more than this.
const max_quads = max_commands + max_glyphs;
/// Two triangles a quad.
const quad_vertices = 6;
pub const vertex_bytes = max_quads * quad_vertices * Stream.vertex_bytes;
/// What a frame's stream needs: one whole draw, a run a command at most, the resolve.
pub const stream_words = 1024 + 16 * max_commands;
pub const stream_relocs = 16;

/// The core takes a texture's width in multiples of this.
const step = 16;
const white_x = 0;
const white_w = step;
const page_x = white_x + white_w;
const waves_x = page_x + page_w;
const atlas_w = waves_x + wave_sources * wave_w;
const atlas_h = @max(page_h, wave_h);

comptime {
    // a scrolling slot's ring is the texture's own repeat: its rows are the atlas's height
    std.debug.assert(atlas_h == wave_h);
}

/// What each waveform's slot holds, kept by the caller from frame to frame.
pub const Slots = struct {
    /// What each texel row of a scrolling slot holds: the track's group of rows, and as what it
    /// was written. Forgotten when its window's key, the rows of a group or its strip's width
    /// changes, or the slot held a whole track.
    held: [wave_sources][wave_h]Held = @splat(@splat(.nothing)),
    /// A scrolling slot's window's key, or a whole track's columns' (`keyOf`).
    key: [wave_sources]u64 = @splat(0),
    width: [wave_sources]u16 = @splat(0),
    /// The rows of a group in a scrolling slot.
    group: [wave_sources]u32 = @splat(0),
    /// The height of the whole track's strip a slot holds; 0 in one that holds none.
    height: [wave_sources]u16 = @splat(0),
    /// The waveforms' rows written in the last frame painted: of the scrolling slots and the
    /// whole tracks' together.
    written: u32 = 0,

    pub const Held = struct {
        group: i32,
        as: As,

        pub const nothing: Held = .{ .group = std.math.minInt(i32), .as = .outside };
    };
    pub const As = enum(u8) { read, unread, outside };

    fn forget(self: *Slots, source: u8, key: u64, width: u16, group: u32) void {
        self.held[source] = @splat(.nothing);
        self.key[source] = key;
        self.width[source] = width;
        self.group[source] = group;
        self.height[source] = 0;
    }

    /// A whole track's columns as one number: a hash of everything its strip is drawn from.
    fn keyOf(whole: draw.wave.Whole) u64 {
        return std.hash.Wyhash.hash(whole.filled, std.mem.sliceAsBytes(whole.columns));
    }
};
const atlas_texels = atlas_w * atlas_h;
pub const atlas_bytes = atlas_texels * 2;

comptime {
    std.debug.assert(atlas_w % step == 0 and wave_w % step == 0);
}

/// A texel of full value at a coverage: the coverage is the high byte.
fn texel(coverage: u8) u16 {
    return @as(u16, coverage) << 8 | 0xFF;
}

/// The buffers the stream names, by their place in the submit's table.
pub const Buffers = struct {
    target: Stream.Target,
    vertices: u32,
    atlas: u32,
};

/// Write the atlas: the white block, and `page` beside it. Once, before any frame.
pub fn load(atlas: []u16, page: draw.text.Page) void {
    std.debug.assert(atlas.len == atlas_texels);
    std.debug.assert(page.width <= page_w and page.height <= page_h);
    @memset(atlas, 0);
    for (0..atlas_h) |y| {
        @memset(atlas[y * atlas_w + white_x ..][0..white_w], texel(255));
    }
    for (0..page.height) |y| {
        for (page.coverage[y * page.width ..][0..page.width], atlas[y * atlas_w + page_x ..][0..page.width]) |c, *t| t.* = texel(c);
    }
}

/// The frame for a list: its waveforms' rows written into the atlas, its vertices into
/// `vertices`, its draws appended to `stream`. `cmds` and `placed` are the list's; `face`
/// is the one whose page the atlas holds; `palette` gives each ink its colour; `waves` are
/// the frame's waveforms, by source. A list that draws nothing adds nothing to the stream.
pub fn paint(cmds: []const draw.Cmd, placed: []const draw.text.Placed, face: *const draw.Face, palette: []const Colour, waves: []const draw.wave.Source, atlas: []u16, slots: *Slots, vertices: []u32, stream: *Stream, buffers: Buffers) void {
    std.debug.assert(cmds.len <= max_commands and placed.len <= max_glyphs);
    // repeating down its height: the scrolling slots' rings
    const texture: Stream.Texture = .{ .index = buffers.atlas, .stride_bytes = atlas_w * 2, .width = atlas_w, .height = atlas_h, .repeat_v = true };
    slots.written = 0;
    const size = [2]f32{ @floatFromInt(buffers.target.width), @floatFromInt(buffers.target.height) };
    var quads: u32 = 0;
    var run: ?Run = null;
    var drawn = false;
    for (cmds) |c| {
        const next: Run = .{ .ink = c.ink, .cover = c.cover, .first = quads };
        if (run == null or run.?.ink != next.ink or run.?.cover != next.cover) {
            if (run) |r| flush(stream, buffers, texture, palette, r, quads, &drawn);
            run = next;
        }
        const x: i32 = c.rect.x;
        const y: i32 = c.rect.y;
        switch (c.op) {
            .fill => {
                writeQuad(vertices, quads, size, .{ x, y, x + c.rect.w, y + c.rect.h }, white);
                quads += 1;
            },
            .wave_whole, .wave_up => {
                // a source the frame has no waveform for, past the slots, or of the other
                // kind: nothing
                if (c.source >= wave_sources or c.source >= waves.len) continue;
                const w: u16 = @min(c.rect.w, wave_w);
                const h: u16 = @min(c.rect.h, wave_h);
                const slot_x: u32 = waves_x + @as(u32, c.source) * wave_w;
                const tex_x: f32 = @floatFromInt(slot_x);
                const u1_: f32 = (tex_x + @as(f32, @floatFromInt(w))) / atlas_w;
                switch (c.op) {
                    .wave_whole => {
                        const whole = switch (waves[c.source]) {
                            .whole => |whole| whole,
                            .window => continue,
                        };
                        writeWhole(atlas, slots, c.source, slot_x, w, h, whole);
                        writeQuad(vertices, quads, size, .{ x, y, x + w, y + h }, .{ tex_x / atlas_w, 0, u1_, @as(f32, @floatFromInt(h)) / atlas_h });
                    },
                    .wave_up => {
                        const window = switch (waves[c.source]) {
                            .window => |window| window,
                            .whole => continue,
                        };
                        writeScroll(atlas, slots, c.source, slot_x, w, h, window, c.place());
                        // the strip's top row at its texel row, whole turns of the ring taken
                        // off to keep the coordinate near 0; down the strip the rows fall, time
                        // running up. A pixel's centre samples its texel's
                        const group0 = draw.wave.groupAt(c.place(), 0);
                        const r0: f32 = @floatFromInt(@mod(group0, wave_h));
                        const hf: f32 = @floatFromInt(h);
                        const v0: f32 = (r0 + 1) / atlas_h;
                        const v1: f32 = (r0 + 1 - hf) / atlas_h;
                        writeQuad(vertices, quads, size, .{ x, y, x + w, y + h }, .{ tex_x / atlas_w, v0, u1_, v1 });
                    },
                    .fill, .glyphs => unreachable,
                }
                quads += 1;
            },
            .glyphs => for (placed[c.run().first..][0..c.run().count]) |p| {
                const g = face.glyphs[p.glyph];
                const left = x + p.dx;
                const top = y + p.dy;
                const tex_x: f32 = @floatFromInt(page_x + @as(u32, g.x));
                const tex_y: f32 = @floatFromInt(g.y);
                writeQuad(vertices, quads, size, .{ left, top, left + g.w, top + g.h }, .{
                    tex_x / atlas_w,
                    tex_y / atlas_h,
                    (tex_x + @as(f32, @floatFromInt(g.w))) / atlas_w,
                    (tex_y + @as(f32, @floatFromInt(g.h))) / atlas_h,
                });
                quads += 1;
            },
        }
    }
    if (run) |r| flush(stream, buffers, texture, palette, r, quads, &drawn);
}

/// A row's look across a slot's texel row: each pixel it lights at the row's cover, the
/// rest of the row nothing.
fn writeRow(atlas: []u16, texel_row: u32, slot_x: u32, w: u16, row: draw.wave.Row) void {
    const look = draw.wave.look(row, w);
    for (atlas[texel_row * atlas_w + slot_x ..][0..w], 0..) |*t, x| {
        t.* = if (draw.wave.lit(@intCast(x), w, look.reach)) texel(look.cover) else 0;
    }
}

/// A whole track's rows into its slot: row `k` of a strip `h` tall at texel row `k`. Written
/// only when the slot does not hold these columns at this size.
fn writeWhole(atlas: []u16, slots: *Slots, source: u8, slot_x: u32, w: u16, h: u16, whole: draw.wave.Whole) void {
    const key = Slots.keyOf(whole);
    if (slots.height[source] == h and slots.width[source] == w and slots.key[source] == key) return;
    slots.key[source] = key;
    slots.width[source] = w;
    slots.height[source] = h;
    slots.written += h;
    for (0..h) |k| writeRow(atlas, @intCast(k), slot_x, w, draw.wave.wholeRow(@intCast(k), h, whole));
}

/// A scrolling strip's rows into its slot's ring: each group of the track's rows in sight at its
/// texel row, written only when that texel row holds another group, or the same one as something
/// else (not yet made then, made now). The slot is forgotten first when the window's key, the
/// rows of a group or the strip's width is not what it was, or it held a whole track.
fn writeScroll(atlas: []u16, slots: *Slots, source: u8, slot_x: u32, w: u16, h: u16, window: draw.wave.Window, place: i32) void {
    if (slots.key[source] != window.key or slots.width[source] != w or slots.group[source] != window.group or slots.height[source] != 0) slots.forget(source, window.key, w, window.group);
    for (0..h) |k| {
        const group = draw.wave.groupAt(place, @intCast(k));
        const row = draw.wave.windowRow(place, @intCast(k), window);
        const as: Slots.As = switch (row) {
            .read => .read,
            .unread => .unread,
            .outside => .outside,
        };
        const texel_row: u32 = @intCast(@mod(group, wave_h));
        const held = &slots.held[source][texel_row];
        const now: Slots.Held = .{ .group = std.math.lossyCast(i32, group), .as = as };
        if (std.meta.eql(held.*, now)) continue;
        writeRow(atlas, texel_row, slot_x, w, row);
        held.* = now;
        slots.written += 1;
    }
}

/// Quads one after another in one ink at one cover, from `first`.
const Run = struct { ink: draw.Ink, cover: u8, first: u32 };

/// Where a fill samples: the middle of the white block, at every corner.
const white = [4]f32{ (white_x + white_w / 2.0) / @as(f32, atlas_w), 0.5, (white_x + white_w / 2.0) / @as(f32, atlas_w), 0.5 };

/// The draw for a run's quads, up to `end`, if it has any.
fn flush(stream: *Stream, buffers: Buffers, texture: Stream.Texture, palette: []const Colour, run: Run, end: u32, drawn: *bool) void {
    if (end == run.first) return;
    const colour = palette[run.ink];
    const tint = [4]f32{
        @as(f32, @floatFromInt(colour.red())) / 255.0,
        @as(f32, @floatFromInt(colour.green())) / 255.0,
        @as(f32, @floatFromInt(colour.blue())) / 255.0,
        @as(f32, @floatFromInt(run.cover)) / 255.0,
    };
    const triangles: Stream.Triangles = .{ .first = run.first * quad_vertices, .count = (end - run.first) * 2 };
    if (drawn.*) {
        stream.run(tint, triangles);
    } else {
        stream.draw(buffers.target, buffers.vertices, texture, tint, triangles);
        drawn.* = true;
    }
}

/// Two triangles over the pixels from `edges[0]`, `edges[1]` to `edges[2]`, `edges[3]` of
/// a target of `size` pixels, the atlas from u0, v0 at the top left to u1, v1 at the bottom
/// right, at quad `n` of the vertices.
fn writeQuad(words: []u32, n: u32, size: [2]f32, edges: [4]i32, uv: [4]f32) void {
    const corners = [quad_vertices][2]u1{ .{ 0, 0 }, .{ 1, 0 }, .{ 0, 1 }, .{ 1, 0 }, .{ 1, 1 }, .{ 0, 1 } };
    const x = [2]f32{ @floatFromInt(edges[0]), @floatFromInt(edges[2]) };
    const y = [2]f32{ @floatFromInt(edges[1]), @floatFromInt(edges[3]) };
    for (corners, 0..) |c, k| {
        const v = [Stream.vertex_floats]f32{
            x[c[0]] * 2.0 / size[0] - 1.0, y[c[1]] * 2.0 / size[1] - 1.0,
            0.5,                           1.0,
            uv[@as(usize, c[0]) * 2],      uv[@as(usize, c[1]) * 2 + 1],
        };
        for (v, 0..) |f, j| words[(n * quad_vertices + k) * Stream.vertex_floats + j] = @bitCast(f);
    }
}

const testing = std.testing;

/// A frame's storage for the tests, and what a test reads of it.
const Frame = struct {
    vertices: [vertex_bytes / 4]u32 = undefined,
    atlas: [atlas_texels]u16 = @splat(0),
    slots: Slots = .{},
    words: [stream_words]u32 = undefined,
    relocs: [stream_relocs]Stream.Reloc = undefined,

    const buffers: Buffers = .{ .target = .{ .index = 0, .width = 800, .height = 480 }, .vertices = 1, .atlas = 2 };

    /// A vertex of a quad: x, y, z, w, u, v.
    fn vertex(self: *const Frame, quad: usize, corner: usize) [6]f32 {
        return @bitCast(self.vertices[(quad * quad_vertices + corner) * Stream.vertex_floats ..][0..Stream.vertex_floats].*);
    }
};

/// A face for the tests: one glyph, `A`, 10 by 12 at 32, 16 of its page; it is the box too.
const sample: draw.Face = made: {
    var f: draw.Face = .{ .ascent = 12, .descent = 4, .box = 'A', .glyphs = @splat(.none) };
    f.glyphs['A'] = .{ .x = 32, .y = 16, .w = 10, .h = 12, .left = 1, .top = 12, .advance = 12 };
    break :made f;
};
/// Two inks: black, and a red at half strength in green.
const inks = [_]Colour{ .rgb(0, 0, 0), .rgb(255, 128, 0) };
const List = draw.List(.{ .commands = 8, .glyphs = 8 });

fn painted(frame: *Frame, list: *const List) Stream {
    var stream = Stream.init(&frame.words, &frame.relocs);
    paint(list.items(), list.placed(), &sample, &inks, &.{}, &frame.atlas, &frame.slots, &frame.vertices, &stream, Frame.buffers);
    return stream;
}

test "the atlas: a white block every row, then the page with its coverage" {
    var atlas: [atlas_texels]u16 = undefined;
    // a page of two rows of four: one pixel covered whole, one half, the rest not
    const coverage = [8]u8{ 0, 255, 0, 0, 0, 0, 128, 0 };
    load(&atlas, .{ .width = 4, .height = 2, .coverage = &coverage });
    try testing.expectEqual(@as(u16, 0xFFFF), atlas[0]);
    try testing.expectEqual(@as(u16, 0xFFFF), atlas[(atlas_h - 1) * atlas_w + white_w - 1]);
    try testing.expectEqual(@as(u16, 0x00FF), atlas[page_x]);
    try testing.expectEqual(@as(u16, 0xFFFF), atlas[page_x + 1]);
    try testing.expectEqual(@as(u16, 0x80FF), atlas[atlas_w + page_x + 2]);
    // past the page nothing is covered
    try testing.expectEqual(@as(u16, 0), atlas[page_x + 4]);
    try testing.expectEqual(@as(u16, 0), atlas[2 * atlas_w + page_x]);
}

test "a fill is two triangles over its rectangle, sampling the white block" {
    var frame: Frame = .{};
    var list: List = .empty;
    // the panel's left half
    list.fill(.{ .x = 0, .y = 0, .w = 400, .h = 480 }, 1, 255);
    const got = painted(&frame, &list);
    try testing.expect(got.items().len > 0 and !got.overflow);
    // clip space runs from -1 to 1 each way, y down the panel: the half's corners
    try testing.expectEqual([6]f32{ -1, -1, 0.5, 1, white[0], 0.5 }, frame.vertex(0, 0));
    try testing.expectEqual([6]f32{ 0, -1, 0.5, 1, white[0], 0.5 }, frame.vertex(0, 1));
    try testing.expectEqual([6]f32{ -1, 1, 0.5, 1, white[0], 0.5 }, frame.vertex(0, 2));
    try testing.expectEqual([6]f32{ 0, 1, 0.5, 1, white[0], 0.5 }, frame.vertex(0, 4));
    // where it samples is inside the white block
    try testing.expect(white[0] * atlas_w > white_x and white[0] * atlas_w < white_x + white_w);
    const w = got.items();
    try testing.expectEqualSlices(u32, &.{ 0, 2 }, w[w.len - 2 ..]);
}

test "a glyph is two triangles over its own size at its place, sampling its rectangle of the page" {
    var frame: Frame = .{};
    var list: List = .empty;
    list.text(&sample, 100, 200, "A", 800, 1, 255);
    const got = painted(&frame, &list);
    try testing.expect(got.items().len > 0);
    // A sits a pixel right of the pen, its top at the line's top: 101, 200 to 111, 212
    const top_left = frame.vertex(0, 0);
    const bottom_right = frame.vertex(0, 4);
    // in clip space, to well within a hundredth of a pixel (a pixel is 2/800 across)
    const near = 1e-5;
    try testing.expectApproxEqAbs(@as(f32, 101.0 * 2.0 / 800.0 - 1.0), top_left[0], near);
    try testing.expectApproxEqAbs(@as(f32, 200.0 * 2.0 / 480.0 - 1.0), top_left[1], near);
    try testing.expectApproxEqAbs(@as(f32, 111.0 * 2.0 / 800.0 - 1.0), bottom_right[0], near);
    try testing.expectApproxEqAbs(@as(f32, 212.0 * 2.0 / 480.0 - 1.0), bottom_right[1], near);
    // its texels: the page starts after the white block, and A is at 32, 16 of the page
    try testing.expectEqual(@as(f32, page_x + 32) / @as(f32, atlas_w), top_left[4]);
    try testing.expectEqual(@as(f32, 16.0 / @as(f32, atlas_h)), top_left[5]);
    try testing.expectEqual(@as(f32, page_x + 42) / @as(f32, atlas_w), bottom_right[4]);
    try testing.expectEqual(@as(f32, 28.0 / @as(f32, atlas_h)), bottom_right[5]);
}

test "commands in one ink at one cover are one draw; another ink or cover is a run of its own, in the list's order" {
    var frame: Frame = .{};
    var list: List = .empty;
    const r: draw.Rect = .{ .x = 0, .y = 0, .w = 16, .h = 16 };
    list.fill(r, 0, 255);
    list.fill(r, 0, 255);
    list.text(&sample, 0, 0, "AA", 800, 1, 255);
    list.fill(r, 1, 128);
    var stream = Stream.init(&frame.words, &frame.relocs);
    paint(list.items()[0..2], list.placed(), &sample, &inks, &.{}, &frame.atlas, &frame.slots, &frame.vertices, &stream, Frame.buffers);
    const one_run = stream.items().len;
    const got = painted(&frame, &list);
    const w = got.items();
    // two more runs: each the colour and the draw command, a few words
    try testing.expect(w.len > one_run and w.len - one_run <= 2 * 14);
    // the last run: the fourth command's one quad, after the two fills and the two glyphs
    try testing.expectEqualSlices(u32, &.{ 4 * quad_vertices, 2 }, w[w.len - 2 ..]);
    // in the second ink at half cover: red whole, green half, no blue, alpha half
    const reg = @import("vivante/regs.zig");
    var constant: [4]u32 = undefined;
    for (&constant, [4]f32{ 1.0, 128.0 / 255.0, 0.0, 128.0 / 255.0 }) |*c, f| c.* = @bitCast(f);
    const at = std.mem.lastIndexOf(u32, w, &constant).?;
    try testing.expectEqual(reg.op_load_state | (4 << 16) | (reg.ps_uniforms >> 2), w[at - 1]);
}

test "a list that draws nothing makes no draw" {
    var frame: Frame = .{};
    var list: List = .empty;
    const got = painted(&frame, &list);
    try testing.expectEqual(@as(usize, 0), got.items().len);
}

test "the frame at the scene's list's largest fits the vertices and the stream" {
    var list: scene.screen.List = .empty;
    // every command a run of its own: no two neighbours in one ink at one cover; the
    // glyphs in runs of eight, and one run of what is left of them
    const r: draw.Rect = .{ .x = 0, .y = 0, .w = 4, .h = 4 };
    const eight = "AAAAAAAA";
    for (0..max_glyphs / eight.len) |_| list.text(&sample, 0, 0, eight, 800, @intCast(list.items().len % 2), 255);
    if (max_glyphs % eight.len != 0) list.text(&sample, 0, 0, eight[0 .. max_glyphs % eight.len], 800, @intCast(list.items().len % 2), 255);
    try testing.expect(list.items().len < max_commands);
    while (list.items().len < max_commands) list.fill(r, @intCast(list.items().len % 2), 255);
    try testing.expectEqual(@as(u32, 0), list.dropped);
    try testing.expectEqual(@as(usize, max_commands), list.items().len);
    try testing.expectEqual(@as(usize, max_glyphs), list.placed().len);
    const frame = try testing.allocator.create(Frame);
    defer testing.allocator.destroy(frame);
    var stream = Stream.init(&frame.words, &frame.relocs);
    paint(list.items(), list.placed(), &sample, &inks, &.{}, &frame.atlas, &frame.slots, &frame.vertices, &stream, Frame.buffers);
    try testing.expect(stream.items().len > 0);
    // and the resolve after it
    stream.resolveTarget(Frame.buffers.target, .{ .index = 3, .stride_bytes = 3200, .width = 800, .height = 480, .format = .xrgb8888 });
    try testing.expect(!stream.overflow);
}

test "a whole track's strip is written when its columns or its size are not what its slot holds, and not again" {
    const frame = try testing.allocator.create(Frame);
    defer testing.allocator.destroy(frame);
    frame.* = .{};
    var columns: [8]draw.wave.Column = @splat(.{ .peak = 255, .low = 0, .mid = 0, .high = 255 });
    const silent: draw.wave.Column = .{ .peak = 0, .low = 0, .mid = 0, .high = 0 };
    const List1 = draw.List(.{ .commands = 1, .glyphs = 1 });
    const Paint = struct {
        fn of(f: *Frame, w: u16, h: u16, source: draw.wave.Source) u32 {
            var list: List1 = .empty;
            const strip: draw.Rect = .{ .x = 0, .y = 0, .w = w, .h = h };
            switch (source) {
                .whole => list.wave(strip, 0, 1, 255),
                .window => list.scroll(strip, 0, draw.wave.top(7 * draw.wave.one, 0, 7), 1, 255),
            }
            var stream = Stream.init(&f.words, &f.relocs);
            paint(list.items(), list.placed(), &sample, &inks, &.{source}, &f.atlas, &f.slots, &f.vertices, &stream, Frame.buffers);
            return f.slots.written;
        }
    };
    const whole: draw.wave.Source = .{ .whole = .{ .filled = 8, .columns = &columns } };
    try testing.expectEqual(@as(u32, 8), Paint.of(frame, 16, 8, whole));
    try testing.expectEqual(texel(255), frame.atlas[3 * atlas_w + waves_x + 8]);
    try testing.expectEqual(@as(u32, 0), Paint.of(frame, 16, 8, whole));
    // one column another, in the place the others were read from: the strip follows
    columns[3] = silent;
    try testing.expectEqual(@as(u32, 8), Paint.of(frame, 16, 8, whole));
    try testing.expectEqual(@as(u16, 0), frame.atlas[3 * atlas_w + waves_x + 8]);
    try testing.expectEqual(@as(u32, 0), Paint.of(frame, 16, 8, whole));
    // as many columns, fewer of them made
    const coming: draw.wave.Source = .{ .whole = .{ .filled = 5, .columns = &columns } };
    try testing.expectEqual(@as(u32, 8), Paint.of(frame, 16, 8, coming));
    // another height, and another width
    try testing.expectEqual(@as(u32, 16), Paint.of(frame, 16, 16, coming));
    try testing.expectEqual(@as(u32, 16), Paint.of(frame, 32, 16, coming));
    try testing.expectEqual(@as(u32, 0), Paint.of(frame, 32, 16, coming));
    // the slot given to a window whose key is the one the columns had, and back: each is
    // written over the other
    const made: [1]usize = .{std.math.maxInt(usize)};
    const window: draw.wave.Source = .{ .window = .{ .key = frame.slots.key[0], .first = 0, .group = 1, .columns = &columns, .made = &made } };
    try testing.expectEqual(@as(u32, 8), Paint.of(frame, 32, 8, window));
    try testing.expectEqual(@as(u32, 0), Paint.of(frame, 32, 8, window));
    try testing.expectEqual(@as(u32, 16), Paint.of(frame, 32, 16, coming));
    try testing.expectEqual(@as(u32, 8), Paint.of(frame, 32, 8, window));
}

test "a scrolling slot is a ring of the track's rows: a frame writes only what came into sight or changed" {
    const frame = try testing.allocator.create(Frame);
    defer testing.allocator.destroy(frame);
    frame.* = .{};
    // a window of 64 rows from the track's start, all made, each a full bar
    var columns: [64]draw.wave.Column = @splat(.{ .peak = 255, .low = 0, .mid = 0, .high = 255 });
    const words = 64 / @bitSizeOf(usize);
    const made: [words]usize = @splat(std.math.maxInt(usize));
    const waves = [_]draw.wave.Source{ .{ .whole = .{ .filled = 0, .columns = &.{} } }, .{ .window = .{ .key = 7, .first = 0, .group = 1, .columns = &columns, .made = &made } } };
    const strip: draw.Rect = .{ .x = 0, .y = 0, .w = 16, .h = 8 };
    const List8 = draw.List(.{ .commands = 2, .glyphs = 2 });
    const Paint = struct {
        fn at(f: *Frame, ws: []const draw.wave.Source, place: i32) u32 {
            var list: List8 = .empty;
            list.scroll(strip, 1, place, 1, 255);
            var stream = Stream.init(&f.words, &f.relocs);
            paint(list.items(), list.placed(), &sample, &inks, ws, &f.atlas, &f.slots, &f.vertices, &stream, Frame.buffers);
            return f.slots.written;
        }
    };
    // the playhead on row 20 at the strip's foot: rows 27 down to 20 in sight, all written
    const t = draw.wave.top(20 * draw.wave.one, 0, 7);
    try testing.expectEqual(@as(u32, 8), Paint.at(frame, &waves, t));
    // the same frame again: nothing
    try testing.expectEqual(@as(u32, 0), Paint.at(frame, &waves, t));
    // two rows on: the two that came into sight at the top, 28 and 29
    try testing.expectEqual(@as(u32, 2), Paint.at(frame, &waves, t + 2 * draw.wave.one));
    // row 28 is at texel row 28 of the slot, lit across: the ring is the track's rows
    const slot_x = waves_x + 1 * wave_w;
    try testing.expectEqual(texel(255), frame.atlas[28 * atlas_w + slot_x]);
    try testing.expectEqual(texel(255), frame.atlas[28 * atlas_w + slot_x + 15]);
    // another load: the slot forgotten, all eight written again
    var other = waves;
    other[1].window.key = 8;
    try testing.expectEqual(@as(u32, 8), Paint.at(frame, &other, t + 2 * draw.wave.one));
    // two rows a pixel row, as many groups in sight: the slot forgotten, and back
    var wide = other;
    wide[1].window.group = 2;
    try testing.expectEqual(@as(u32, 8), Paint.at(frame, &wide, t + 2 * draw.wave.one));
    try testing.expectEqual(@as(u32, 0), Paint.at(frame, &wide, t + 2 * draw.wave.one));
    try testing.expectEqual(@as(u32, 8), Paint.at(frame, &other, t + 2 * draw.wave.one));
    // a row made since it was written as unmade is written again
    var unmade: [words]usize = @splat(0);
    var partly = other;
    partly[1].window.made = &unmade;
    try testing.expectEqual(@as(u32, 8), Paint.at(frame, &partly, t + 2 * draw.wave.one));
    unmade[0] |= @as(usize, 1) << 25;
    try testing.expectEqual(@as(u32, 1), Paint.at(frame, &partly, t + 2 * draw.wave.one));
}
