//! A frame's list as the 3D core draws it: one texture, the atlas, and one stream of draws.
//! A fill is two triangles over the atlas's white block; a run of glyphs is two triangles a
//! glyph over the glyph's place in the face's page; a waveform is two triangles over its
//! slot of the atlas, whose rows are written for the frame, a texel a pixel. Each is multiplied by its command's
//! ink at its cover and blended over what is below it, in the list's order. Commands one
//! after another in one ink at one cover are one draw: the first draw of a frame carries
//! the whole state and each later one only its colour.
//!
//! The atlas is two bytes a texel, a value and a coverage, sampled at the nearest texel.
//! From the left: a block of full value and coverage, which a fill samples; then the
//! face's page, the value full and the coverage the page's; then a slot a waveform source,
//! its rows written each frame from the waveform's columns (`draw.wave`): at most a slot's
//! width by the atlas's height a source, the bound on what a frame writes there.
//!
//! Pure but for the memory it is given: the atlas's texels and the vertices are the
//! graphics cores', mapped; this writes them and builds the stream. A frame's work is
//! bounded by the list's two sizes and the waveforms' slots, which a display states. It is
//! called only once the frame before has been shown, which was after the core had drawn
//! it, so nothing it writes is being read. xzii deck/display/Painter.zig,
//! its fills and its text.
const std = @import("std");
const draw = @import("draw");
const core = @import("zlktr_core");
const Stream = @import("vivante/Stream.zig");

const Colour = core.units.Colour;
const Painter = @This();

/// The most commands and glyphs of a frame's list, and the largest page (the display's
/// limits are made from these).
pub const max_commands = 256;
pub const max_glyphs = 512;
pub const page_w = 256;
pub const page_h = 64;
/// A waveform's slot: the widest strip, the tallest, and how many sources a frame has: a
/// deck's overview and its scrolling rows, each, for two decks.
pub const wave_w = 256;
pub const wave_h = 512;
pub const wave_sources = 4;

/// A fill is a quad and a glyph is a quad: no frame has more than this.
pub const max_quads = max_commands + max_glyphs;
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
pub const atlas_w = waves_x + wave_sources * wave_w;
pub const atlas_h = @max(page_h, wave_h);
pub const atlas_texels = atlas_w * atlas_h;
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
/// the frame's waveforms, by source. False when the list draws nothing.
pub fn paint(cmds: []const draw.Cmd, placed: []const draw.text.Placed, face: *const draw.Face, palette: []const Colour, waves: []const draw.wave.Source, atlas: []u16, vertices: []u32, stream: *Stream, buffers: Buffers) bool {
    std.debug.assert(cmds.len <= max_commands and placed.len <= max_glyphs);
    const texture: Stream.Texture = .{ .index = buffers.atlas, .stride_bytes = atlas_w * 2, .width = atlas_w, .height = atlas_h };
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
            .wave_whole, .wave_up, .wave_down => {
                // a source the frame has no waveform for, past the slots, or of the other
                // kind: nothing
                if (c.source >= wave_sources or c.source >= waves.len) continue;
                const w: u16 = @min(c.rect.w, wave_w);
                const h: u16 = @min(c.rect.h, wave_h);
                const slot_x: u32 = waves_x + @as(u32, c.source) * wave_w;
                const shown: Shown = switch (c.op) {
                    .wave_whole => switch (waves[c.source]) {
                        .whole => |whole| .{ .whole = whole },
                        .window => continue,
                    },
                    .wave_up, .wave_down => switch (waves[c.source]) {
                        .window => |window| .{ .window = .{ .of = window, .place = c.place(), .way = if (c.op == .wave_up) .up else .down } },
                        .whole => continue,
                    },
                    .fill, .glyphs => unreachable,
                };
                writeWave(atlas, slot_x, w, h, shown);
                const tex_x: f32 = @floatFromInt(slot_x);
                writeQuad(vertices, quads, size, .{ x, y, x + w, y + h }, .{
                    tex_x / atlas_w,
                    0,
                    (tex_x + @as(f32, @floatFromInt(w))) / atlas_w,
                    @as(f32, @floatFromInt(h)) / atlas_h,
                });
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
    return drawn;
}

/// What a waveform command shows: the whole track, or a window of rows from a place.
const Shown = union(enum) {
    whole: draw.wave.Whole,
    window: struct { of: draw.wave.Window, place: i32, way: draw.wave.Way },

    fn row(self: Shown, k: u16, h: u16) draw.wave.Row {
        return switch (self) {
            .whole => |whole| draw.wave.wholeRow(k, h, whole),
            .window => |w| draw.wave.windowRow(w.place, w.way, k, w.of),
        };
    }
};

/// A waveform's rows into its slot: row `k` of a strip `w` by `h` at texel row `k`, each
/// pixel it lights at the row's cover, the rest of the row nothing.
fn writeWave(atlas: []u16, slot_x: u32, w: u16, h: u16, shown: Shown) void {
    for (0..h) |k| {
        const look = draw.wave.look(shown.row(@intCast(k), h), w);
        for (atlas[k * atlas_w + slot_x ..][0..w], 0..) |*t, x| {
            t.* = if (draw.wave.lit(@intCast(x), w, look.reach)) texel(look.cover) else 0;
        }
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

fn painted(frame: *Frame, list: *const List) struct { drawn: bool, stream: Stream } {
    var stream = Stream.init(&frame.words, &frame.relocs);
    const drawn = paint(list.items(), list.placed(), &sample, &inks, &.{}, &frame.atlas, &frame.vertices, &stream, Frame.buffers);
    return .{ .drawn = drawn, .stream = stream };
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
    try testing.expect(got.drawn and !got.stream.overflow);
    // clip space runs from -1 to 1 each way, y down the panel: the half's corners
    try testing.expectEqual([6]f32{ -1, -1, 0.5, 1, white[0], 0.5 }, frame.vertex(0, 0));
    try testing.expectEqual([6]f32{ 0, -1, 0.5, 1, white[0], 0.5 }, frame.vertex(0, 1));
    try testing.expectEqual([6]f32{ -1, 1, 0.5, 1, white[0], 0.5 }, frame.vertex(0, 2));
    try testing.expectEqual([6]f32{ 0, 1, 0.5, 1, white[0], 0.5 }, frame.vertex(0, 4));
    // where it samples is inside the white block
    try testing.expect(white[0] * atlas_w > white_x and white[0] * atlas_w < white_x + white_w);
    const w = got.stream.items();
    try testing.expectEqualSlices(u32, &.{ 0, 2 }, w[w.len - 2 ..]);
}

test "a glyph is two triangles over its own size at its place, sampling its rectangle of the page" {
    var frame: Frame = .{};
    var list: List = .empty;
    list.text(&sample, 100, 200, "A", 800, 1, 255);
    const got = painted(&frame, &list);
    try testing.expect(got.drawn);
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
    _ = paint(list.items()[0..2], list.placed(), &sample, &inks, &.{}, &frame.atlas, &frame.vertices, &stream, Frame.buffers);
    const one_run = stream.items().len;
    const got = painted(&frame, &list);
    const w = got.stream.items();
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
    try testing.expect(!got.drawn);
    try testing.expectEqual(@as(usize, 0), got.stream.items().len);
}

test "the frame at the list's largest fits the vertices and the stream" {
    const Full = draw.List(.{ .commands = max_commands, .glyphs = max_glyphs });
    var list: Full = .empty;
    // every command a run of its own: no two neighbours in one ink at one cover; the
    // glyphs in runs of eight
    const r: draw.Rect = .{ .x = 0, .y = 0, .w = 4, .h = 4 };
    for (0..max_glyphs / 8) |i| list.text(&sample, 0, 0, "AAAAAAAA", 800, @intCast(i % 2), 255);
    for (0..max_commands - max_glyphs / 8) |i| list.fill(r, @intCast(i % 2), 255);
    try testing.expectEqual(@as(u32, 0), list.dropped);
    try testing.expectEqual(@as(usize, max_commands), list.items().len);
    try testing.expectEqual(@as(usize, max_glyphs), list.placed().len);
    const frame = try testing.allocator.create(Frame);
    defer testing.allocator.destroy(frame);
    var stream = Stream.init(&frame.words, &frame.relocs);
    try testing.expect(paint(list.items(), list.placed(), &sample, &inks, &.{}, &frame.atlas, &frame.vertices, &stream, Frame.buffers));
    // and the resolve after it
    stream.resolveTarget(Frame.buffers.target, .{ .index = 3, .stride_bytes = 3200, .width = 800, .height = 480, .format = .xrgb8888 });
    try testing.expect(!stream.overflow);
}
