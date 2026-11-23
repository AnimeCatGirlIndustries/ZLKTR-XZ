//! The graphics cores' card, as far as drawing with the 3D core needs it: the card found
//! by its driver's name and the core with the 3D pipe on it, buffers made or taken from
//! the display's card, and a command stream submitted, which gives back a fence: a
//! descriptor that signals when the core has run the stream. The kernel's driver is asked
//! directly; no libdrm and no Mesa. `prepare` is pure.
//! xzii deck/gfx/etnaviv/Device.zig, less the 2D core's half.
const std = @import("std");
const os = @import("os");
const config = @import("../../../config.zig");
const drm = @import("../drm.zig");
const uapi = @import("uapi.zig");
const Stream = @import("../vivante/Stream.zig");

const Gpu = @This();
const log = std.log.scoped(.display);

fd: i32,
/// The 3D core: which of the card's pipes it is, and what it says it is.
pipe: u32,
model: u32,
revision: u32,

pub const Error = error{
    /// No card of the graphics cores' driver is there.
    NoGpuCard,
    /// The card has no core with the 3D pipe.
    No3dCore,
    /// A call the card should take was refused.
    Refused,
    MapRefused,
    /// A submit came back with no fence.
    NoFence,
    /// The stream did not fit its storage, is not a whole number of word pairs, or names a
    /// buffer the table lacks; or the tables given are too small for it.
    StreamOverflow,
    StreamUnaligned,
    UnknownBuffer,
    TableTooSmall,
};

/// Find the graphics cores' card and the 3D core on it: the core that draws is the core
/// asked for, by its feature and not by its place.
pub fn open() Error!Gpu {
    const fd = drm.openCard(config.display.gpu_driver) orelse return error.NoGpuCard;
    for (0..uapi.max_pipes) |i| {
        const pipe: u32 = @intCast(i);
        const features = getParam(fd, pipe, uapi.param.gpu_features_0) catch continue;
        if (features & uapi.feature_pipe_3d == 0) continue;
        const model = getParam(fd, pipe, uapi.param.gpu_model) catch continue;
        const revision = getParam(fd, pipe, uapi.param.gpu_revision) catch continue;
        log.info("the 3D core: pipe {d}, model {x}, revision {x}", .{ pipe, model, revision });
        return .{ .fd = fd, .pipe = pipe, .model = @truncate(model), .revision = @truncate(revision) };
    }
    os.sys.close(fd);
    return error.No3dCore;
}

/// Give the card back. Its buffers go with the descriptor.
pub fn close(self: *Gpu) void {
    os.sys.close(self.fd);
    self.* = undefined;
}

fn call(fd: i32, request: u32, arg: *anyopaque) Error!void {
    if (os.sys.ioctl(fd, request, @intFromPtr(arg)) != .SUCCESS) return error.Refused;
}

fn getParam(fd: i32, pipe: u32, id: u32) Error!u64 {
    var p: uapi.Param = .{ .pipe = pipe, .param = id, .value = 0 };
    try call(fd, uapi.ioctl.get_param, &p);
    return p.value;
}

/// A new buffer of the card's own, `size` bytes: its handle.
pub fn newBuffer(self: *const Gpu, size: u64) Error!u32 {
    var g: uapi.GemNew = .{ .size = size, .flags = uapi.bo_wc, .handle = 0 };
    try call(self.fd, uapi.ioctl.gem_new, &g);
    return g.handle;
}

/// Map a buffer made with `newBuffer`, to write what the core reads from it.
pub fn map(self: *const Gpu, handle: u32, size: usize) Error![]u8 {
    var info: uapi.GemInfo = .{ .handle = handle };
    try call(self.fd, uapi.ioctl.gem_info, &info);
    return os.sys.mapShared(self.fd, size, info.offset) orelse error.MapRefused;
}

/// Take a buffer the display's card exported: this card's handle for it.
pub fn import(self: *const Gpu, buffer: i32) Error!u32 {
    return drm.importBuffer(self.fd, buffer) orelse error.Refused;
}

pub const Tables = struct { bos: []uapi.SubmitBo, relocs: []uapi.SubmitReloc };

/// The submit's tables for a stream: an entry for each buffer the stream may name
/// (`handles[i]` is the card's handle of the stream's buffer `i`), marked by how the stream
/// uses it, and an entry for each word that holds a buffer's address, in the stream's
/// order as the kernel requires.
pub fn prepare(stream: *const Stream, handles: []const u32, bos: []uapi.SubmitBo, relocs: []uapi.SubmitReloc) Error!Tables {
    if (stream.overflow) return error.StreamOverflow;
    // the kernel takes a stream in pairs of words
    if (stream.len % 2 != 0) return error.StreamUnaligned;
    const src = stream.relocations();
    if (bos.len < handles.len or relocs.len < src.len) return error.TableTooSmall;
    for (bos[0..handles.len], handles) |*bo, h| bo.* = .{ .flags = 0, .handle = h };
    for (relocs[0..src.len], src) |*out, r| {
        if (r.buffer >= handles.len) return error.UnknownBuffer;
        bos[r.buffer].flags |= if (r.write) uapi.submit_bo_write else uapi.submit_bo_read;
        out.* = .{ .submit_offset = r.word * 4, .reloc_idx = r.buffer, .reloc_offset = r.offset };
    }
    return .{ .bos = bos[0..handles.len], .relocs = relocs[0..src.len] };
}

/// Queue a stream for the 3D core. It does not wait for the core: what comes back is a
/// fence, a descriptor that signals when the core has run the stream, the caller's to hand
/// to whoever waits and then to close.
pub fn submit(self: *const Gpu, words: []const u32, tables: Tables) Error!i32 {
    var s: uapi.Submit = .{
        .pipe = self.pipe,
        .exec_state = uapi.pipe_3d,
        .nr_bos = @intCast(tables.bos.len),
        .nr_relocs = @intCast(tables.relocs.len),
        .stream_size = @intCast(words.len * 4),
        .bos = @intFromPtr(tables.bos.ptr),
        .relocs = @intFromPtr(tables.relocs.ptr),
        .stream = @intFromPtr(words.ptr),
        .flags = uapi.submit_fence_fd_out,
        .fence_fd = -1,
    };
    try call(self.fd, uapi.ioctl.gem_submit, &s);
    if (s.fence_fd < 0) return error.NoFence;
    return s.fence_fd;
}

const testing = std.testing;

test "a stream becomes the submit's tables: each buffer marked by its use, each address word by its place" {
    var words: [128]u32 = undefined;
    var stream_relocs: [4]Stream.Reloc = undefined;
    var s = Stream.init(&words, &stream_relocs);
    // a resolve: the target, buffer 0, read through both pipes; a scan-out buffer, 1, written
    const target: Stream.Target = .{ .index = 0, .width = 64, .height = 64 };
    s.resolveTarget(target, .{ .index = 1, .stride_bytes = 256, .width = 64, .height = 64, .format = .xrgb8888 });

    var bos: [2]uapi.SubmitBo = undefined;
    var relocs: [4]uapi.SubmitReloc = undefined;
    // the card's handles for the two, made up
    const p = try prepare(&s, &.{ 71, 72 }, &bos, &relocs);
    try testing.expectEqual(@as(usize, 2), p.bos.len);
    try testing.expectEqual(uapi.SubmitBo{ .flags = uapi.submit_bo_read, .handle = 71 }, p.bos[0]);
    try testing.expectEqual(uapi.SubmitBo{ .flags = uapi.submit_bo_write, .handle = 72 }, p.bos[1]);
    try testing.expectEqual(@as(usize, 3), p.relocs.len);
    // a word's place is in bytes, and they rise; the second pipe's half is an offset into the target
    try testing.expectEqual(s.relocations()[0].word * 4, p.relocs[0].submit_offset);
    try testing.expect(p.relocs[0].submit_offset < p.relocs[1].submit_offset and p.relocs[1].submit_offset < p.relocs[2].submit_offset);
    try testing.expectEqual(@as(u64, target.bytes() / 2), p.relocs[1].reloc_offset);
    try testing.expectEqual(@as(u32, 1), p.relocs[2].reloc_idx);
}

test "a stream that names a buffer the table lacks, was cut off, or does not fit the tables is refused" {
    var words: [128]u32 = undefined;
    var stream_relocs: [4]Stream.Reloc = undefined;
    var s = Stream.init(&words, &stream_relocs);
    const target: Stream.Target = .{ .index = 0, .width = 64, .height = 64 };
    const scan_out: Stream.Buffer = .{ .index = 1, .stride_bytes = 256, .width = 64, .height = 64, .format = .xrgb8888 };
    s.resolveTarget(target, scan_out);
    var bos: [2]uapi.SubmitBo = undefined;
    var relocs: [4]uapi.SubmitReloc = undefined;
    try testing.expectError(error.UnknownBuffer, prepare(&s, &.{71}, &bos, &relocs));
    try testing.expectError(error.TableTooSmall, prepare(&s, &.{ 71, 72 }, &bos, relocs[0..2]));
    // a stream whose storage was too small for the resolve
    var small: [4]u32 = undefined;
    var cut = Stream.init(&small, &stream_relocs);
    cut.resolveTarget(target, scan_out);
    try testing.expectError(error.StreamOverflow, prepare(&cut, &.{ 71, 72 }, &bos, &relocs));
}
