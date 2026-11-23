//! The Vivante 3D core's registers, as far as the stream uses them: the resolve engine, then
//! drawing. xzii deck/gfx/viv3d/regs.zig, less what only its probes used.
//! Names and values are the etnaviv project's register database's (rnndb/state_3d.xml,
//! stripe RS); the sequence is Mesa's for a core with more than one pixel pipe
//! (etnaviv_rs.c). Read, never linked.

/// Front-end command: load one or more states.
pub const op_load_state: u32 = 0x08000000;

/// Resolve engine.
pub const rs_kicker = 0x1600;
pub const rs_config = 0x1604;
pub const rs_source_stride = 0x160C;
pub const rs_dest_stride = 0x1614;
pub const rs_window_size = 0x1620;
pub const rs_dither_0 = 0x1630;
pub const rs_dither_1 = 0x1634;
pub const rs_clear_control = 0x163C;
pub const rs_fill_value_0 = 0x1640;
pub const rs_extra_config = 0x16A0;
/// Per pixel pipe: the source's and the destination's address, and where in the window
/// the pipe starts.
pub const rs_pipe_source_addr_0 = 0x16C0;
pub const rs_pipe_dest_addr_0 = 0x16E0;
pub const rs_pipe_offset_0 = 0x1700;
pub const rs_pipe_offset_1 = 0x1704;

/// RS_CONFIG: the destination's format field.
pub const rs_config_dest_format_shift = 8;
/// The value the kicker takes; any write starts the engine, this is the one Mesa writes.
pub const rs_kick: u32 = 0xbeebbeeb;
/// The resolve engine takes widths in multiples of this, linear buffers included.
pub const rs_width_step = 16;
/// With two pixel pipes each takes half the window: its height is a multiple of this.
pub const rs_height_step = 8;

// ---- Drawing. Addresses and fields from the register database (state.xml, state_3d.xml,
// common_3d.xml, cmdstream.xml); the values a GC2000 revision 0x5108 takes are Mesa's for a
// core with its feature words, digested in xz-emu's docs, reference/gpu-drivers.md.

/// LOAD_STATE's bit for values in 16.16 fixed point.
pub const load_fixp: u32 = 1 << 26;
/// Front-end commands a stream may hold besides LOAD_STATE.
pub const op_stall: u32 = 0x48000000;
pub const op_draw_primitives: u32 = 0x28000000;
pub const primitive_triangles: u32 = 4;

/// Where a stall waits from and to: the front end, the rasteriser, the pixel engine.
pub const sync_fe_to_pe: u32 = 0x0701;
pub const sync_ra_to_pe: u32 = 0x0705;

// GL: state shared by the whole core
pub const gl_semaphore_token = 0x3808;
pub const gl_flush_cache = 0x380C;
pub const gl_vertex_element_config = 0x3814;
pub const gl_multi_sample_config = 0x3818;
pub const gl_varying_total_components = 0x381C;
pub const gl_varying_num_components = 0x3820;
pub const gl_varying_component_use_0 = 0x3828;
pub const gl_varying_component_use_1 = 0x382C;
pub const gl_api_mode = 0x384C;
pub const gl_stall_token = 0x3C00;
pub const flush_color_depth: u32 = 0x3;
/// Colour, depth, texture and the first shader cache.
pub const flush_before_state: u32 = 0x27;
/// The vertex stage's texture cache: flushed in a write of its own.
pub const flush_texture_vs: u32 = 0x10;
/// No multisampling, every sample enabled.
pub const multi_sample_none: u32 = 0xF0;

// FE: vertex fetch
pub const fe_vertex_element_config_0 = 0x0600;
pub const fe_vertex_elements = 16;
pub const fe_vertex_streams_base_addr_0 = 0x0680;
pub const fe_vertex_streams_control_0 = 0x06A0;
/// An element: 32-bit floats; the count of components (4 is written as 0) at bit 12; its
/// offset at bit 16; the end of its stretch at bit 24; bit 7 on the last element.
pub const fe_element_float: u32 = 0x8;
pub const fe_element_last: u32 = 0x80;
pub const fe_element_num_shift = 12;
pub const fe_element_start_shift = 16;
pub const fe_element_end_shift = 24;

// VS
pub const vs_output_count = 0x0804;
pub const vs_input_count = 0x0808;
pub const vs_temp_register_control = 0x080C;
pub const vs_output_0 = 0x0810;
pub const vs_input_0 = 0x0820;
pub const vs_load_balancing = 0x0830;
pub const vs_range = 0x085C;
pub const sh_control = 0x0860;
pub const sh_control_ps_code: u32 = 0x1;
/// Instruction memory shared by both shaders on a core with more than 256 instructions.
pub const sh_inst_mem = 0xC000;
pub const words_per_instruction = 4;

// PA: primitive assembly
pub const pa_viewport_scale_x = 0x0A00;
pub const pa_viewport_scale_y = 0x0A04;
pub const pa_viewport_scale_z = 0x0A08;
pub const pa_viewport_offset_x = 0x0A0C;
pub const pa_viewport_offset_y = 0x0A10;
pub const pa_viewport_offset_z = 0x0A14;
pub const pa_line_width = 0x0A18;
pub const pa_point_size = 0x0A1C;
pub const pa_system_mode = 0x0A28;
pub const pa_w_clip_limit = 0x0A2C;
pub const pa_attribute_element_count = 0x0A30;
pub const pa_config = 0x0A34;
pub const pa_wide_line_width_0 = 0x0A38;
pub const pa_wide_line_width_1 = 0x0A3C;
pub const pa_shader_attributes_0 = 0x0A40;
pub const pa_viewport_unk00a80 = 0x0A80;
pub const pa_viewport_unk00a84 = 0x0A84;
pub const pa_flags = 0x0A88;
pub const pa_zfarclipping = 0x0A8C;

// SE: set-up
pub const se_scissor_left = 0x0C00;
pub const se_scissor_top = 0x0C04;
pub const se_scissor_right = 0x0C08;
pub const se_scissor_bottom = 0x0C0C;
pub const se_depth_scale = 0x0C10;
pub const se_depth_bias = 0x0C14;
pub const se_config = 0x0C18;
pub const se_clip_right = 0x0C20;
pub const se_clip_bottom = 0x0C24;
/// The sub-pixel margins the scissor's and the clip's far edges carry.
pub const se_scissor_margin_right: u32 = 0x1119;
pub const se_scissor_margin_bottom: u32 = 0x1111;
pub const se_clip_margin: u32 = 0xffff;

// RA: rasteriser
pub const ra_control = 0x0E00;
pub const ra_multisample_unk00e04 = 0x0E04;
pub const ra_early_depth = 0x0E08;
pub const ra_multisample_unk00e10_0 = 0x0E10;
pub const ra_hdepth_control = 0x0E20;
pub const ra_centroid_table_0 = 0x0E40;

// PS
pub const ps_output_reg = 0x1004;
pub const ps_input_count = 0x1008;
pub const ps_temp_register_control = 0x100C;
pub const ps_control = 0x1010;
pub const ps_range = 0x101C;
pub const ps_control_ext = 0x1030;

// PE: pixel engine
pub const pe_depth_config = 0x1400;
pub const pe_depth_near = 0x1404;
pub const pe_depth_far = 0x1408;
pub const pe_depth_normalize = 0x140C;
pub const pe_depth_stride = 0x1414;
pub const pe_stencil_op = 0x1418;
pub const pe_stencil_config = 0x141C;
pub const pe_alpha_op = 0x1420;
pub const pe_alpha_blend_color = 0x1424;
pub const pe_alpha_config = 0x1428;
pub const pe_color_format = 0x142C;
pub const pe_color_stride = 0x1434;
pub const pe_hdepth_control = 0x1454;
pub const pe_pipe_color_addr_0 = 0x1460;
pub const pe_pipe_color_addr_1 = 0x1464;
pub const pe_stencil_config_ext = 0x14A0;
pub const pe_logic_op = 0x14A4;
pub const pe_dither_0 = 0x14A8;
pub const pe_dither_1 = 0x14AC;
pub const pe_stencil_config_ext2 = 0x14B8;
/// A8R8G8B8, every component written, supertiled.
pub const pe_color_format_argb_supertiled: u32 = 0x00100F06;
/// Source alpha over: colour and alpha by SRC_ALPHA and ONE_MINUS_SRC_ALPHA.
pub const pe_alpha_config_over: u32 = 0x05400541;

// TS: tile status, left off
pub const ts_flush_cache = 0x1650;
pub const ts_mem_config = 0x1654;
pub const ts_color_surface_base = 0x165C;
pub const ts_color_clear_value = 0x1660;
pub const ts_depth_clear_value = 0x166C;
pub const ts_color_clear_value_ext = 0x16BC;
pub const ts_sampler_config_0 = 0x1720;
pub const ts_sampler_clear_value_0 = 0x1760;
pub const ts_sampler_clear_value2_0 = 0x1780;

// TE: texture sampler 0
pub const te_sampler_config0_0 = 0x2000;
pub const te_sampler_size_0 = 0x2040;
pub const te_sampler_log_size_0 = 0x2080;
pub const te_sampler_lod_config_0 = 0x20C0;
pub const te_sampler_3d_config_0 = 0x2180;
pub const te_sampler_config1_0 = 0x21C0;
pub const te_sampler_lod_addr_0 = 0x2400;
pub const te_sampler_linear_stride_0 = 0x2C00;
/// CONFIG0's parts: a 2D texture whose buffer is in linear layout; each direction clamped
/// to the edge (repeating is the field left at 0); the two filters, nearest or bilinear;
/// and the rounding bilinear sampling wants and nearest must not have.
pub const te_config0_2d_linear_layout: u32 = 0x2 | (3 << 20);
pub const te_config0_u_clamp: u32 = 2 << 3;
pub const te_config0_v_clamp: u32 = 2 << 5;
pub const te_config0_nearest: u32 = (1 << 7) | (1 << 11);
pub const te_config0_bilinear: u32 = (2 << 7) | (2 << 11) | (1 << 19);
pub const te_config0_format_shift = 13;
pub const te_format_a8l8: u32 = 4;
/// LOG_SIZE's bit for formats filtered as integers.
pub const te_log_size_int_filter: u32 = 1 << 29;
/// One layer, clamped in depth.
pub const te_3d_config_one_layer: u32 = 0x20000001;
/// The identity swizzle, rows aligned to 16 texels.
pub const te_config1_identity_halign16: u32 = 0x04321000;

// Resolve: a tiled source
pub const rs_pipe_source_addr_1 = 0x16C4;
pub const rs_config_source_tiled: u32 = 1 << 7;
/// RS_SOURCE_STRIDE for a supertiled source split over two pipes: the stride times four,
/// with these two bits.
pub const rs_source_stride_supertiled_multi: u32 = (1 << 31) | (1 << 30);

/// Fragment shader constants on a core without unified uniforms, and the steering word
/// that sends loads there.
pub const ps_uniforms = 0x7000;
pub const sh_control_ps_uniform: u32 = 0x10;
/// A list does not reuse vertices.
pub const vertex_element_config_list: u32 = 0x01;
