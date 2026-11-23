//! A command stream for the Vivante 3D core: words, and the words among them that hold a
//! buffer's address, which the kernel fills in when the stream is submitted. It holds one
//! drawing, triangles from a vertex buffer textured from one two-channel texture and
//! multiplied by a colour, blended over what is there; the same again in another colour;
//! and the resolve of what was drawn into a buffer the panel scans out. No device is
//! touched here: a stream is words in the caller's storage.
//!
//! Every state a draw depends on is set by the draw: the stream assumes nothing of the
//! core's. The registers and the values this core takes are regs.zig's.
//! xzii deck/gfx/viv3d/Stream.zig, less what only its probes called.
const std = @import("std");
const reg = @import("regs.zig");

const Stream = @This();

/// A linear buffer's pixel format, as the resolve engine names it.
pub const Format = enum(u5) {
    xrgb8888 = 0x05,
    argb8888 = 0x06,
};

/// A buffer as the stream refers to it: `index` is the caller's, which the submit maps to
/// a buffer of the kernel's in the submit's table.
pub const Buffer = struct {
    index: u32,
    stride_bytes: u32,
    width: u32,
    height: u32,
    format: Format,
};

/// A word of the stream that holds a buffer's address: the kernel writes the address in
/// when the stream is submitted. `write` says the core writes to the buffer through it.
pub const Reloc = struct {
    word: u32,
    buffer: u32,
    offset: u32,
    write: bool,
};

words: []u32,
len: u32 = 0,
relocs: []Reloc,
reloc_len: u32 = 0,
/// Set when a word or a relocation did not fit; such a stream must not be submitted.
overflow: bool = false,

pub fn init(words: []u32, relocs: []Reloc) Stream {
    return .{ .words = words, .relocs = relocs };
}

pub fn items(self: *const Stream) []const u32 {
    return self.words[0..self.len];
}

pub fn relocations(self: *const Stream) []const Reloc {
    return self.relocs[0..self.reloc_len];
}

fn emit(self: *Stream, word: u32) void {
    if (self.len == self.words.len) {
        self.overflow = true;
        return;
    }
    self.words[self.len] = word;
    self.len += 1;
}

fn state(self: *Stream, address: u32, value: u32) void {
    self.emit(reg.op_load_state | (1 << 16) | (address >> 2));
    self.emit(value);
}

fn stateBuffer(self: *Stream, address: u32, buffer: u32, write: bool) void {
    self.stateBufferAt(address, buffer, 0, write);
}

fn stateBufferAt(self: *Stream, address: u32, buffer: u32, offset: u32, write: bool) void {
    self.emit(reg.op_load_state | (1 << 16) | (address >> 2));
    if (self.reloc_len == self.relocs.len or self.len == self.words.len) {
        self.overflow = true;
        return;
    }
    self.relocs[self.reloc_len] = .{ .word = self.len, .buffer = buffer, .offset = offset, .write = write };
    self.reloc_len += 1;
    self.emit(0);
}

/// LOAD_STATE of one register whose value is in 16.16 fixed point.
fn stateFixp(self: *Stream, address: u32, value: u32) void {
    self.emit(reg.op_load_state | reg.load_fixp | (1 << 16) | (address >> 2));
    self.emit(value);
}

/// LOAD_STATE of consecutive registers, padded to a 64-bit boundary.
fn states(self: *Stream, address: u32, values: []const u32) void {
    self.emit(reg.op_load_state | (@as(u32, @intCast(values.len)) << 16) | (address >> 2));
    for (values) |v| self.emit(v);
    if (values.len % 2 == 0) self.emit(0);
}

/// Hold the front end until the pixel engine has caught up.
fn stallFeToPe(self: *Stream) void {
    self.state(reg.gl_semaphore_token, reg.sync_fe_to_pe);
    self.emit(reg.op_stall);
    self.emit(reg.sync_fe_to_pe);
}

/// Hold the rasteriser until the pixel engine has caught up.
fn stallRaToPe(self: *Stream) void {
    self.state(reg.gl_semaphore_token, reg.sync_ra_to_pe);
    self.state(reg.gl_stall_token, reg.sync_ra_to_pe);
}

/// A drawn target: A8R8G8B8, supertiled, split over the core's two
/// pixel pipes (the only layout this core is known to draw into). Its buffer holds
/// `Target.bytes()`; the second pipe's half starts half way.
pub const Target = struct {
    index: u32,
    width: u32,
    height: u32,

    const supertile = 64;
    const pipes = 2;

    fn paddedWidth(self: Target) u32 {
        return std.mem.alignForward(u32, self.width, supertile);
    }
    fn paddedHeight(self: Target) u32 {
        return std.mem.alignForward(u32, self.height, supertile * pipes);
    }
    pub fn strideBytes(self: Target) u32 {
        return self.paddedWidth() * 4;
    }
    pub fn bytes(self: Target) u32 {
        return self.strideBytes() * self.paddedHeight();
    }
    fn secondPipe(self: Target) u32 {
        return self.bytes() / pipes;
    }
};

/// A vertex: six 32-bit floats, a position x, y, z, w in clip space and a texture
/// coordinate u, v.
pub const vertex_floats = 6;
pub const vertex_bytes = vertex_floats * 4;

/// The fragment shader's first instruction: `TEXLD t1, tex0, t1.xyyy`, the texel at the
/// varying's coordinate into the colour output.
const ps_texture = [reg.words_per_instruction]u32{ 0x07811018, 0x15001F20, 0x00000000, 0x00000000 };
/// Its second: `MUL t1, t1, u0`, the texel times the first constant, which is the colour.
const ps_tint = [reg.words_per_instruction]u32{ 0x07811003, 0x39001800, 0x01C80040, 0x00000002 };
/// The vertex shader: nothing. The two vertex elements arrive in t0 and t1, which are the
/// position and the varying it hands on.
const vs_pass = [reg.words_per_instruction]u32{ 0, 0, 0, 0 };

fn fixp(pixels: u32) u32 {
    return pixels << 16;
}

/// A texture as a draw samples it: a linear buffer of two bytes a texel, a value and a
/// coverage, whose width is a multiple of 16.
pub const Texture = struct {
    index: u32,
    stride_bytes: u32,
    width: u32,
    height: u32,
    /// Down the texture, a coordinate past the end starts again at the top: a ring of rows.
    /// Otherwise it stays on the edge. Across, it always stays on the edge.
    repeat_v: bool = false,
    /// Between texels, the four nearest weighted; otherwise the nearest alone.
    bilinear: bool = false,
};

/// Triangles of a vertex buffer, three vertices each: `count` of them from vertex `first`.
/// A quad is two.
pub const Triangles = struct { first: u32, count: u32 };

/// Draw `triangles` of `vertices` (`vertex_bytes` each) into `target`: each fragment is the
/// texel of `texture` at the vertex's coordinate times `colour` (red, green, blue, alpha),
/// source alpha over what the target holds. Every state the draw depends on is set here.
pub fn draw(self: *Stream, target: Target, vertices: u32, texture: Texture, colour: [4]f32, triangles: Triangles) void {
    std.debug.assert(texture.width % reg.rs_width_step == 0);
    const w = target.width;
    const h = target.height;
    const one: u32 = @bitCast(@as(f32, 1.0));
    const half: u32 = @bitCast(@as(f32, 0.5));

    // the core as a context finds it
    self.state(reg.gl_api_mode, 0);
    self.state(reg.pa_w_clip_limit, 0x34000001);
    self.state(reg.pa_flags, 0);
    self.state(reg.pa_viewport_unk00a80, 0x38a01404);
    self.state(reg.pa_viewport_unk00a84, 0x46000000);
    self.state(reg.pa_zfarclipping, 0);
    self.state(reg.ra_hdepth_control, 0x00007000);
    self.state(reg.ps_control_ext, 0);
    for (0..reg.fe_vertex_elements) |i| self.state(reg.fe_vertex_element_config_0 + 4 * @as(u32, @intCast(i)), 0);

    // nothing in flight and the caches empty before the states change
    self.stallFeToPe();
    self.state(reg.gl_flush_cache, reg.flush_before_state);
    self.state(reg.gl_flush_cache, reg.flush_texture_vs);
    self.stallRaToPe();
    self.state(reg.ts_flush_cache, 1);

    // vertex fetch: a position of four floats, then a coordinate of two
    self.state(reg.fe_vertex_element_config_0, reg.fe_element_float | (16 << reg.fe_element_end_shift));
    self.state(reg.fe_vertex_element_config_0 + 4, reg.fe_element_float | reg.fe_element_last |
        (2 << reg.fe_element_num_shift) | (16 << reg.fe_element_start_shift) | (vertex_bytes << reg.fe_element_end_shift));
    self.stateBuffer(reg.fe_vertex_streams_base_addr_0, vertices, false);
    self.state(reg.fe_vertex_streams_control_0, vertex_bytes);

    self.state(reg.gl_multi_sample_config, reg.multi_sample_none);
    self.state(reg.vs_output_count, 2);
    self.state(reg.vs_input_count, 0x102);
    self.state(reg.vs_temp_register_control, 2);
    // four shader cores, a vertex cache of 16, an output buffer of 512, one varying
    self.state(reg.vs_load_balancing, 0x0F3F0522);
    self.stateFixp(reg.pa_viewport_scale_x, fixp(w) / 2);
    self.stateFixp(reg.pa_viewport_scale_y, fixp(h) / 2);
    self.state(reg.pa_viewport_scale_z, one);
    self.stateFixp(reg.pa_viewport_offset_x, fixp(w) / 2);
    self.stateFixp(reg.pa_viewport_offset_y, fixp(h) / 2);
    self.state(reg.pa_viewport_offset_z, 0);
    self.state(reg.pa_line_width, half);
    self.state(reg.pa_point_size, half);
    self.state(reg.pa_system_mode, 0x11);
    self.state(reg.pa_attribute_element_count, 0x100);
    self.state(reg.pa_config, 0x00412000);
    self.state(reg.pa_wide_line_width_0, half);
    self.state(reg.pa_wide_line_width_1, half);
    self.stateFixp(reg.se_scissor_left, 0);
    self.stateFixp(reg.se_scissor_top, 0);
    self.stateFixp(reg.se_scissor_right, fixp(w) + reg.se_scissor_margin_right);
    self.stateFixp(reg.se_scissor_bottom, fixp(h) + reg.se_scissor_margin_bottom);
    self.state(reg.se_depth_scale, 0);
    self.state(reg.se_depth_bias, 0);
    self.state(reg.se_config, 0);
    self.stateFixp(reg.se_clip_right, fixp(w) + reg.se_clip_margin);
    self.stateFixp(reg.se_clip_bottom, fixp(h) + reg.se_clip_margin);
    self.state(reg.ra_control, 0x3);
    self.state(reg.ra_early_depth, 0x30);
    self.state(reg.ps_output_reg, 1);
    self.state(reg.ps_input_count, 0x1F02);
    self.state(reg.ps_temp_register_control, 2);
    self.state(reg.ps_control, 0x2);
    self.state(reg.ps_control_ext, 0);
    // no depth, no stencil, no alpha test
    self.state(reg.pe_depth_config, 0x01000700);
    self.state(reg.pe_depth_near, 0);
    self.state(reg.pe_depth_far, one);
    self.state(reg.pe_depth_normalize, 0);
    self.state(reg.pe_depth_stride, 0);
    self.state(reg.pe_stencil_op, 0x00070007);
    self.state(reg.pe_stencil_config, 0xFFFF0000);
    self.state(reg.pe_alpha_op, 0);
    self.state(reg.pe_alpha_blend_color, 0);
    self.state(reg.pe_alpha_config, reg.pe_alpha_config_over);
    self.state(reg.pe_color_format, reg.pe_color_format_argb_supertiled);
    self.state(reg.pe_color_stride, target.strideBytes());
    self.state(reg.pe_hdepth_control, 0);
    self.stateBufferAt(reg.pe_pipe_color_addr_0, target.index, 0, true);
    self.stateBufferAt(reg.pe_pipe_color_addr_1, target.index, target.secondPipe(), true);
    self.state(reg.pe_stencil_config_ext, 0);
    self.state(reg.pe_logic_op, 0x000E400C);
    self.state(reg.pe_dither_0, 0xFFFFFFFF);
    self.state(reg.pe_dither_1, 0xFFFFFFFF);
    self.state(reg.pe_stencil_config_ext2, 0);
    // tile status off
    self.state(reg.ts_mem_config, 0);
    self.stateBufferAt(reg.ts_color_surface_base, target.index, 0, true);
    self.state(reg.ts_color_clear_value, 0);
    self.state(reg.ts_depth_clear_value, 0);
    self.state(reg.ts_color_clear_value_ext, 0);
    self.state(reg.gl_varying_total_components, 2);

    // how the shaders meet: the position and one varying of two components
    self.states(reg.vs_output_0, &.{ 0x100, 0, 0, 0 });
    self.states(reg.vs_input_0, &.{ 0x100, 0, 0, 0 });
    self.state(reg.pa_shader_attributes_0, 0x2F1);
    self.state(reg.ra_multisample_unk00e04, 0);
    self.states(reg.ra_multisample_unk00e10_0, &.{ 0, 0, 0, 0 });
    self.states(reg.ra_centroid_table_0, &@as([16]u32, @splat(0)));
    self.state(reg.gl_varying_num_components, 2);
    self.state(reg.gl_varying_component_use_0, 0);
    self.state(reg.gl_varying_component_use_1, 0);
    self.stallFeToPe();

    // sampler 0
    self.state(reg.ts_sampler_config_0, 0);
    self.state(reg.ts_sampler_clear_value_0, 0);
    self.state(reg.ts_sampler_clear_value2_0, 0);
    self.state(reg.te_sampler_config0_0, reg.te_config0_2d_linear_layout | reg.te_config0_u_clamp |
        (if (texture.repeat_v) 0 else reg.te_config0_v_clamp) |
        (if (texture.bilinear) reg.te_config0_bilinear else reg.te_config0_nearest) |
        (reg.te_format_a8l8 << reg.te_config0_format_shift));
    self.state(reg.te_sampler_size_0, texture.width | (texture.height << 16));
    self.state(reg.te_sampler_log_size_0, logSize(texture.width) | (logSize(texture.height) << 10) | reg.te_log_size_int_filter);
    self.state(reg.te_sampler_lod_config_0, 0);
    self.state(reg.te_sampler_3d_config_0, reg.te_3d_config_one_layer);
    self.state(reg.te_sampler_config1_0, reg.te_config1_identity_halign16);
    self.stateBuffer(reg.te_sampler_lod_addr_0, texture.index, false);
    self.state(reg.te_sampler_linear_stride_0, texture.stride_bytes);

    // the shaders: the vertex shader's one instruction at 0, the fragment shader's two after it
    self.state(reg.vs_range, 0);
    self.state(reg.ps_range, (2 << 16) | 1);
    self.state(reg.sh_control, 0);
    self.states(reg.sh_inst_mem, &vs_pass);
    self.state(reg.sh_control, reg.sh_control_ps_code);
    self.states(reg.sh_inst_mem + 4 * reg.words_per_instruction, &ps_texture);
    self.states(reg.sh_inst_mem + 8 * reg.words_per_instruction, &ps_tint);
    self.state(reg.sh_control, 0);
    self.tint(colour);
    self.emitTriangles(triangles);
}

/// The colour: the fragment shader's first constant.
fn tint(self: *Stream, colour: [4]f32) void {
    self.state(reg.sh_control, reg.sh_control_ps_uniform);
    var constant: [4]u32 = undefined;
    for (&constant, colour) |*c, f| c.* = @bitCast(f);
    self.states(reg.ps_uniforms, &constant);
}

/// Another draw in the state the last `draw` left: the same target, vertices and texture,
/// in `colour`. Only the colour and the draw command are loaded, so a frame of many colours
/// costs one draw's states and a few words a colour.
pub fn run(self: *Stream, colour: [4]f32, triangles: Triangles) void {
    self.tint(colour);
    self.emitTriangles(triangles);
}

fn emitTriangles(self: *Stream, t: Triangles) void {
    self.state(reg.gl_vertex_element_config, reg.vertex_element_config_list);
    self.emit(reg.op_draw_primitives);
    self.emit(reg.primitive_triangles);
    self.emit(t.first);
    self.emit(t.count);
}

/// A side's logarithm to base 2 in 5.5 fixed point, as the sampler takes it.
fn logSize(side: u32) u32 {
    return @intFromFloat(@log2(@as(f32, @floatFromInt(side))) * 32.0);
}

/// Copy what was drawn into `target` to `dst`, a linear buffer of the target's size and
/// A8R8G8B8 or X8R8G8B8: the pixel engine's caches flushed first, then the resolve engine
/// over the target's two halves.
pub fn resolveTarget(self: *Stream, target: Target, dst: Buffer) void {
    std.debug.assert(dst.width == target.width and dst.height == target.height);
    std.debug.assert(dst.width % reg.rs_width_step == 0 and dst.height % reg.rs_height_step == 0);
    const argb: u32 = @backingInt(Format.argb8888);
    const dst_format: u32 = @backingInt(dst.format);
    self.state(reg.gl_flush_cache, reg.flush_color_depth);
    self.stallRaToPe();
    self.state(reg.ts_mem_config, 0);
    self.state(reg.rs_config, argb | reg.rs_config_source_tiled | (dst_format << reg.rs_config_dest_format_shift));
    self.state(reg.rs_source_stride, (target.strideBytes() << 2) | reg.rs_source_stride_supertiled_multi);
    self.state(reg.rs_dest_stride, dst.stride_bytes);
    self.stateBufferAt(reg.rs_pipe_source_addr_0, target.index, 0, false);
    self.stateBufferAt(reg.rs_pipe_source_addr_1, target.index, target.secondPipe(), false);
    self.stateBuffer(reg.rs_pipe_dest_addr_0, dst.index, true);
    self.state(reg.rs_pipe_offset_0, 0);
    self.state(reg.rs_pipe_offset_1, (dst.height / 2) << 16);
    self.state(reg.rs_window_size, dst.width | ((dst.height / 2) << 16));
    self.state(reg.rs_dither_0, 0xffffffff);
    self.state(reg.rs_dither_1, 0xffffffff);
    self.state(reg.rs_clear_control, 0);
    for (0..4) |i| self.state(reg.rs_fill_value_0 + 4 * @as(u32, @intCast(i)), 0);
    self.state(reg.rs_extra_config, 0);
    self.state(reg.rs_kicker, reg.rs_kick);
}

const testing = std.testing;

/// The value loaded into `address` by the last state load that covers it, walking the
/// stream command by command as the core's front end does.
fn lastState(words: []const u32, address: u32) ?u32 {
    var found: ?u32 = null;
    var i: usize = 0;
    while (i < words.len) {
        const w = words[i];
        switch (w & 0xf8000000) {
            reg.op_load_state => {
                const count: usize = (w >> 16) & 0x3ff;
                const first: usize = (w & 0xffff) << 2;
                if (address >= first and address < first + 4 * count) found = words[i + 1 + (address - first) / 4];
                i += std.mem.alignForward(usize, 1 + count, 2);
            },
            reg.op_stall => i += 2,
            reg.op_draw_primitives => i += 4,
            else => unreachable,
        }
    }
    return found;
}

/// A target, a vertex buffer and a texture with made-up indices, for the tests: a target
/// of 64 by 64, and a texture of 64 by 64 at two bytes a texel.
const rt: Target = .{ .index = 0, .width = 64, .height = 64 };
const vertex_buffer = 3;
const tex: Texture = .{ .index = 2, .stride_bytes = 128, .width = 64, .height = 64 };
const white = [4]f32{ 1, 1, 1, 1 };

test "a drawn target is padded to supertiles, and the second pipe's half starts half way" {
    const panel_sized: Target = .{ .index = 0, .width = 800, .height = 480 };
    // 800 goes up to 832, 13 supertiles; 480 up to 512, four rows of them a pipe
    try testing.expectEqual(@as(u32, 832 * 4), panel_sized.strideBytes());
    try testing.expectEqual(@as(u32, 832 * 4 * 512), panel_sized.bytes());
    try testing.expectEqual(@as(u32, 832 * 4 * 256), panel_sized.secondPipe());
}

test "a draw: its states, the buffers as relocations, two fragment instructions, the colour, the draw command last" {
    var words: [1024]u32 = undefined;
    var relocs: [8]Reloc = undefined;
    var s = Stream.init(&words, &relocs);
    s.draw(rt, vertex_buffer, tex, .{ 1.0, 0.5, 0.25, 1.0 }, .{ .first = 6, .count = 2 });
    try testing.expect(!s.overflow);
    const w = s.items();
    // the kernel takes a stream in pairs of words
    try testing.expectEqual(@as(usize, 0), w.len % 2);
    // the vertices read; the target written through both pipes and as the tile status's
    // base; the texture read: in the stream's order
    const r = s.relocations();
    try testing.expectEqual(@as(usize, 5), r.len);
    try testing.expectEqual(Reloc{ .word = r[0].word, .buffer = vertex_buffer, .offset = 0, .write = false }, r[0]);
    try testing.expectEqual(@as(u32, rt.index), r[1].buffer);
    try testing.expect(r[1].write and r[2].write and r[3].write);
    try testing.expectEqual(rt.secondPipe(), r[2].offset);
    try testing.expectEqual(Reloc{ .word = r[4].word, .buffer = tex.index, .offset = 0, .write = false }, r[4]);
    for (r[0 .. r.len - 1], r[1..]) |a, b| try testing.expect(a.word < b.word);
    // the viewport is the target's, in 16.16: half its side as scale and as offset
    try testing.expectEqual(@as(u32, 32 << 16), lastState(w, reg.pa_viewport_scale_x).?);
    try testing.expectEqual(@as(u32, 32 << 16), lastState(w, reg.pa_viewport_offset_y).?);
    // blended, source alpha over, into a supertiled target
    try testing.expectEqual(reg.pe_alpha_config_over, lastState(w, reg.pe_alpha_config).?);
    try testing.expectEqual(reg.pe_color_format_argb_supertiled, lastState(w, reg.pe_color_format).?);
    try testing.expectEqual(rt.strideBytes(), lastState(w, reg.pe_color_stride).?);
    // the texture: its size, its stride, two bytes a texel, held at its edges
    try testing.expectEqual(@as(u32, 64 | (64 << 16)), lastState(w, reg.te_sampler_size_0).?);
    try testing.expectEqual(@as(u32, 128), lastState(w, reg.te_sampler_linear_stride_0).?);
    const sampler = lastState(w, reg.te_sampler_config0_0).?;
    try testing.expect(sampler & reg.te_config0_v_clamp != 0 and sampler & reg.te_config0_u_clamp != 0);
    // the words themselves, as xzii's stream carried them to the unit's core: the port has
    // changed none of them
    try testing.expectEqual(@as(u32, 0x003088D2), sampler);
    try testing.expectEqual(@as(u32, 0x00100F06), lastState(w, reg.pe_color_format).?);
    try testing.expectEqual(@as(u32, 0x05400541), lastState(w, reg.pe_alpha_config).?);
    // the fragment shader is two instructions after the vertex shader's one: the texel,
    // then the texel times the colour
    try testing.expectEqual(@as(u32, (2 << 16) | 1), lastState(w, reg.ps_range).?);
    try testing.expectEqual(ps_texture[0], lastState(w, reg.sh_inst_mem + 4 * reg.words_per_instruction).?);
    try testing.expectEqual(ps_tint[0], lastState(w, reg.sh_inst_mem + 8 * reg.words_per_instruction).?);
    try testing.expectEqual(@as(u32, @bitCast(@as(f32, 1.0))), lastState(w, reg.ps_uniforms).?);
    try testing.expectEqual(@as(u32, @bitCast(@as(f32, 0.5))), lastState(w, reg.ps_uniforms + 4).?);
    try testing.expectEqual(@as(u32, @bitCast(@as(f32, 0.25))), lastState(w, reg.ps_uniforms + 8).?);
    // the draw command: triangles, from the sixth vertex, two of them
    try testing.expectEqualSlices(u32, &.{ reg.op_draw_primitives, reg.primitive_triangles, 6, 2 }, w[w.len - 4 ..]);
    try testing.expectEqual(reg.vertex_element_config_list, lastState(w, reg.gl_vertex_element_config).?);
}

test "a texture that repeats down its length and is filtered differs in the sampler alone" {
    var words_a: [1024]u32 = undefined;
    var words_b: [1024]u32 = undefined;
    var relocs_a: [8]Reloc = undefined;
    var relocs_b: [8]Reloc = undefined;
    var plain = Stream.init(&words_a, &relocs_a);
    var ring = Stream.init(&words_b, &relocs_b);
    plain.draw(rt, vertex_buffer, tex, white, .{ .first = 0, .count = 2 });
    var ringed = tex;
    ringed.repeat_v = true;
    ringed.bilinear = true;
    ring.draw(rt, vertex_buffer, ringed, white, .{ .first = 0, .count = 2 });
    const a = lastState(plain.items(), reg.te_sampler_config0_0).?;
    const b = lastState(ring.items(), reg.te_sampler_config0_0).?;
    try testing.expectEqual(@as(u32, 0x00389112), b);
    try testing.expect(a & reg.te_config0_v_clamp != 0 and b & reg.te_config0_v_clamp == 0);
    try testing.expectEqual(plain.items().len, ring.items().len);
    // every other word is the same
    var differ: usize = 0;
    for (plain.items(), ring.items()) |x, y| differ += @intFromBool(x != y);
    try testing.expectEqual(@as(usize, 1), differ);
}

test "a run in another colour: only the colour and the draw command, after a whole draw" {
    var words: [1024]u32 = undefined;
    var relocs: [8]Reloc = undefined;
    var s = Stream.init(&words, &relocs);
    s.draw(rt, vertex_buffer, tex, white, .{ .first = 0, .count = 2 });
    const after_draw = s.items().len;
    const relocs_after_draw = s.relocations().len;
    s.run(.{ 0.0, 1.0, 0.0, 0.5 }, .{ .first = 6, .count = 4 });
    const w = s.items();
    // a few words, no buffer named again
    try testing.expect(w.len - after_draw <= 14);
    try testing.expectEqual(relocs_after_draw, s.relocations().len);
    try testing.expectEqual(@as(u32, @bitCast(@as(f32, 0.0))), lastState(w, reg.ps_uniforms).?);
    try testing.expectEqual(@as(u32, @bitCast(@as(f32, 1.0))), lastState(w, reg.ps_uniforms + 4).?);
    try testing.expectEqual(@as(u32, @bitCast(@as(f32, 0.5))), lastState(w, reg.ps_uniforms + 12).?);
    try testing.expectEqualSlices(u32, &.{ reg.op_draw_primitives, reg.primitive_triangles, 6, 4 }, w[w.len - 4 ..]);
}

test "the resolve of a drawn target: a tiled source in two halves, a linear destination, the kick last" {
    var words: [128]u32 = undefined;
    var relocs: [4]Reloc = undefined;
    var s = Stream.init(&words, &relocs);
    // a scan-out buffer of the target's size, 32 bits a pixel with no alpha
    const scan_out: Buffer = .{ .index = 1, .stride_bytes = 64 * 4, .width = 64, .height = 64, .format = .xrgb8888 };
    s.resolveTarget(rt, scan_out);
    try testing.expect(!s.overflow);
    const w = s.items();
    try testing.expectEqual(@as(usize, 0), w.len % 2);
    // the source is the target through both pipes, read; the destination is written
    const r = s.relocations();
    try testing.expectEqual(@as(usize, 3), r.len);
    try testing.expectEqual(Reloc{ .word = r[0].word, .buffer = rt.index, .offset = 0, .write = false }, r[0]);
    try testing.expectEqual(Reloc{ .word = r[1].word, .buffer = rt.index, .offset = rt.secondPipe(), .write = false }, r[1]);
    try testing.expectEqual(Reloc{ .word = r[2].word, .buffer = scan_out.index, .offset = 0, .write = true }, r[2]);
    // a tiled ARGB source to an XRGB destination
    const config = lastState(w, reg.rs_config).?;
    try testing.expectEqual(@as(u32, @backingInt(Format.argb8888)) | reg.rs_config_source_tiled | (@as(u32, @backingInt(Format.xrgb8888)) << reg.rs_config_dest_format_shift), config);
    try testing.expectEqual(@as(u32, 64 * 4), lastState(w, reg.rs_dest_stride).?);
    // each pipe takes half the window's lines
    try testing.expectEqual(@as(u32, 64 | (32 << 16)), lastState(w, reg.rs_window_size).?);
    try testing.expectEqual(@as(u32, 32 << 16), lastState(w, reg.rs_pipe_offset_1).?);
    try testing.expectEqual(reg.rs_kick, w[w.len - 1]);
}

test "a stream too small for what is asked of it is marked, and holds what fitted" {
    var words: [16]u32 = undefined;
    var relocs: [8]Reloc = undefined;
    var s = Stream.init(&words, &relocs);
    s.draw(rt, vertex_buffer, tex, white, .{ .first = 0, .count = 2 });
    try testing.expect(s.overflow);
    try testing.expectEqual(@as(usize, 16), s.items().len);
}
