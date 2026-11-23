//! The kernel's interface to the Vivante graphics cores (drm/etnaviv_drm.h), as far as
//! submitting a 3D command stream needs it: structures, request numbers and constants, and
//! nothing that opens a device.
const std = @import("std");
const os = @import("os");

/// DRM_COMMAND_BASE: where a driver's own requests start.
const command_base = 0x40;

pub const Param = extern struct { pipe: u32, param: u32, value: u64 };
pub const GemNew = extern struct { size: u64, flags: u32, handle: u32 };
pub const GemInfo = extern struct { handle: u32, pad: u32 = 0, offset: u64 = 0 };
pub const SubmitReloc = extern struct { submit_offset: u32, reloc_idx: u32, reloc_offset: u64, flags: u32 = 0 };
pub const SubmitBo = extern struct { flags: u32, handle: u32, presumed: u64 = 0 };
pub const Submit = extern struct {
    fence: u32 = 0,
    pipe: u32,
    exec_state: u32,
    nr_bos: u32,
    nr_relocs: u32,
    stream_size: u32,
    bos: u64,
    relocs: u64,
    stream: u64,
    flags: u32 = 0,
    fence_fd: i32 = 0,
    pmrs: u64 = 0,
    nr_pmrs: u32 = 0,
    pad: u32 = 0,
};

pub const ioctl = struct {
    pub const get_param = os.ioctl.number(.read_write, 'd', command_base + 0x00, @sizeOf(Param));
    pub const gem_new = os.ioctl.number(.read_write, 'd', command_base + 0x02, @sizeOf(GemNew));
    pub const gem_info = os.ioctl.number(.read_write, 'd', command_base + 0x03, @sizeOf(GemInfo));
    pub const gem_submit = os.ioctl.number(.read_write, 'd', command_base + 0x06, @sizeOf(Submit));
};

pub const param = struct {
    pub const gpu_model = 0x01;
    pub const gpu_revision = 0x02;
    pub const gpu_features_0 = 0x03;
};
/// The first feature word's bit 2: the core has the 3D pipe (the kernel's chipFeatures_PIPE_3D).
pub const feature_pipe_3d: u64 = 1 << 2;
/// The most cores a card has: each is a pipe, asked for by its number.
pub const max_pipes = 4;
/// ETNA_PIPE_3D: the submit's `exec_state` for a stream of the 3D pipeline.
pub const pipe_3d: u32 = 0x00;
/// ETNA_BO_WC: a buffer mapped write-combined.
pub const bo_wc: u32 = 0x00020000;
pub const submit_bo_read: u32 = 0x0001;
pub const submit_bo_write: u32 = 0x0002;
/// ETNA_SUBMIT_FENCE_FD_OUT: the submit returns a descriptor that signals when it has run.
pub const submit_fence_fd_out: u32 = 0x0004;

const testing = std.testing;

test "the structures and the request numbers are the kernel's" {
    // sizes with the 64-bit members 8-aligned, on 32-bit ARM as on a 64-bit host
    try testing.expectEqual(@as(usize, 16), @sizeOf(Param));
    try testing.expectEqual(@as(usize, 16), @sizeOf(GemNew));
    try testing.expectEqual(@as(usize, 24), @sizeOf(SubmitReloc));
    try testing.expectEqual(@as(usize, 16), @sizeOf(SubmitBo));
    try testing.expectEqual(@as(usize, 72), @sizeOf(Submit));
    // read and write, type 'd', the driver's base 0x40 and the request's number
    try testing.expectEqual(@as(u32, 0xC0106440), ioctl.get_param);
    try testing.expectEqual(@as(u32, 0xC0106442), ioctl.gem_new);
    try testing.expectEqual(@as(u32, 0xC0106443), ioctl.gem_info);
    try testing.expectEqual(@as(u32, 0xC0486446), ioctl.gem_submit);
}
