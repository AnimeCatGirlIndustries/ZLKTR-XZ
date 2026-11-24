//! The XDJ-XZ's display: a list of draw commands made into a picture on its panel by its
//! 3D core. It is the display's card, the graphics cores' card, the buffers between them
//! and the painter, joined; it meets `draw.display`'s contract, checked below.
//!
//! Everything it ever holds is taken in `open`: the panel's three buffers, the target the
//! core draws into, the vertices, the atlas with the face's page in it. `show` draws the
//! first frame, waits for it and sets the panel's mode on it, so the panel goes from what
//! it showed before straight to the first frame; it is called once, at the start, and may
//! wait. After it, `draw` is a frame: the list painted, the stream submitted, a flip asked
//! for with the stream's fence. It waits for nothing: the kernel waits for the core and
//! flips at the next refresh, and `shown` says when that was, once the card's descriptor
//! (`fd`) is readable. A frame is drawn only when the one before has been shown, so no
//! frame is drawn that cannot be shown and nothing the core still reads is written.
//! xzii deck/display/Screen.zig.
const std = @import("std");
const os = @import("os");
const draw_ = @import("draw");
const core = @import("zlktr_core");
const config = @import("../../config.zig");
const drm = @import("drm.zig");
const Card = @import("kms/Card.zig");
const Gpu = @import("etnaviv/Gpu.zig");
const etnaviv = @import("etnaviv/uapi.zig");
const Stream = @import("vivante/Stream.zig");
const Painter = @import("Painter.zig");

const Colour = core.units.Colour;
const Display = @This();
const linux = std.os.linux;
const log = std.log.scoped(.display);

pub const limits: draw_.display.Limits = .{
    .width = config.panel.width,
    .height = config.panel.height,
    .commands = Painter.max_commands,
    .glyphs = Painter.max_glyphs,
    .inks = inks_most,
    .page_width = Painter.page_w,
    .page_height = Painter.page_h,
    .wave_width = Painter.wave_w,
    .wave_height = Painter.wave_h,
    .wave_sources = Painter.wave_sources,
};

comptime {
    draw_.display.check(Display);
}

/// The most inks a palette gives a colour to.
const inks_most = 16;

/// The buffers a stream names, by their place in the submit's table: the drawn target,
/// the vertices and the atlas, then the three the panel scans out.
const target_index = 0;
const vertices_index = 1;
const atlas_index = 2;
const first_scan_out = 3;
const buffers = first_scan_out + Card.buffer_count;

/// How long the first frame's drawing may take: the core wakes for it.
const first_frame_ms = 1000;

card: Card,
gpu: Gpu,
/// The graphics cores' card's handle of each buffer.
handles: [buffers]u32,
target: Stream.Target,
vertices: []u32,
/// The atlas's texels, mapped: the face's page, and the waveforms' rows.
atlas: []u16,
/// What the atlas's scrolling slots hold, kept from frame to frame.
slots: Painter.Slots = .{},
/// The face whose page the atlas holds: the caller's, and it outlives the display.
face: *const draw_.Face,
palette: [inks_most]Colour,
inks: u16,
words: [Painter.stream_words]u32 = undefined,
relocs: [Painter.stream_relocs]Stream.Reloc = undefined,
/// Frames given to the core, and frames not drawn because the one before was not shown yet.
frames: u32 = 0,
busy: u32 = 0,
/// How long the parts of a frame took, each the longest since the display was opened.
times: Times = .{},
/// When the last frame's flip was asked for, on the monotonic clock.
committed_ns: ?u64 = null,

/// The parts of a frame, in microseconds, each the longest yet: the painter and its
/// encoding, the graphics core's submit call (which xzii measured at up to 15.2 ms on the
/// unit, the plan's N1), the flip's commit, and from the commit to the frame shown.
pub const Times = struct {
    paint_us: u32 = 0,
    submit_us: u32 = 0,
    commit_us: u32 = 0,
    shown_us: u32 = 0,
    /// The most waveform rows the painter wrote in a frame.
    rows: u32 = 0,

    fn longest(most: *u32, from_ns: u64, to_ns: u64) void {
        most.* = @max(most.*, std.math.lossyCast(u32, (to_ns -| from_ns) / std.time.ns_per_us));
    }
};

pub const Error = Card.Error || Gpu.Error || error{
    /// A buffer of the display's card could not be handed to the graphics cores'.
    ExportRefused,
    /// The first frame was not drawn in the time it is given.
    FirstFrameNotDrawn,
    /// The panel's mode is not one the core's resolve engine takes whole.
    ModeNotResolved,
};

/// Take the display: both cards, every buffer, the atlas written with `page`, `palette`'s
/// colour for each ink. Nothing is shown: the panel keeps what it showed until `show`.
pub fn open(face: *const draw_.Face, page: draw_.text.Page, palette: []const Colour) Error!Display {
    std.debug.assert(palette.len <= inks_most);
    var card = try Card.open();
    errdefer card.close();
    var gpu = try Gpu.open();
    errdefer gpu.close();

    const target: Stream.Target = .{ .index = target_index, .width = card.mode.hdisplay, .height = card.mode.vdisplay };
    var handles: [buffers]u32 = undefined;
    handles[target_index] = try gpu.newBuffer(target.bytes());
    handles[vertices_index] = try gpu.newBuffer(Painter.vertex_bytes);
    handles[atlas_index] = try gpu.newBuffer(Painter.atlas_bytes);
    // the panel scans out the display's card's buffers, and the core resolves into them:
    // the graphics cores' own cannot be scanned out
    for (handles[first_scan_out..], card.buffers) |*handle, b| {
        const exported = drm.exportBuffer(card.fd, b.handle) orelse return error.ExportRefused;
        defer os.sys.close(exported);
        handle.* = try gpu.import(exported);
    }
    const vertices = std.mem.bytesAsSlice(u32, @as([]align(4) u8, @alignCast(try gpu.map(handles[vertices_index], Painter.vertex_bytes))));
    const atlas = std.mem.bytesAsSlice(u16, @as([]align(2) u8, @alignCast(try gpu.map(handles[atlas_index], Painter.atlas_bytes))));
    Painter.load(atlas, page);

    var colours: [inks_most]Colour = @splat(.rgb(0, 0, 0));
    @memcpy(colours[0..palette.len], palette);
    return .{
        .card = card,
        .gpu = gpu,
        .handles = handles,
        .target = target,
        .vertices = vertices,
        .atlas = atlas,
        .face = face,
        .palette = colours,
        .inks = @intCast(palette.len),
    };
}

/// Give the display back: both cards, and with them every buffer.
pub fn close(self: *Display) void {
    self.gpu.close();
    self.card.close();
    self.* = undefined;
}

/// One frame of the panel's mode, in nanoseconds: its total size over its pixel clock.
pub fn periodNs(self: *const Display) u64 {
    const mode = &self.card.mode;
    // the clock is in kHz: pixels a frame over thousands of pixels a second
    return @as(u64, mode.htotal) * mode.vtotal * std.time.ns_per_ms / mode.clock;
}

/// When the picture's row `y` of the frame drawn next is lit: the refresh after the last
/// shown, then the mode's blanking and `y` rows of it (xzii display/Screen.zig, `scanoutNs`).
/// Null before any frame has been shown. The panel's own delay from its input to light is
/// not counted.
pub fn litNs(self: *const Display, y: u16) ?u64 {
    const last = self.card.last_flip_ns orelse return null;
    const mode = &self.card.mode;
    const period = self.periodNs();
    return last + period + (@as(u64, mode.vtotal - mode.vdisplay) + y) * period / mode.vtotal;
}

/// The descriptor that is readable when a frame has been shown: what the thread that draws
/// waits on, with whatever else it waits on.
pub fn fd(self: *const Display) i32 {
    return self.card.fd;
}

/// The first frame: `list` drawn into the first buffer and waited for, then the panel's
/// mode set on it. Called once, last in the program's start; it waits.
pub fn show(self: *Display, list: anytype, waves: []const draw_.wave.Source) Error!void {
    const fence = try self.submit(0, list, waves);
    defer os.sys.close(fence);
    var fds = [1]linux.pollfd{.{ .fd = fence, .events = linux.POLL.IN, .revents = 0 }};
    const ready = linux.poll(&fds, 1, first_frame_ms);
    if (os.sys.failed(ready) or ready != 1) return error.FirstFrameNotDrawn;
    try self.card.modeSet();
    self.frames += 1;
    log.info("the first frame is on the panel, with the mode set", .{});
}

/// A frame: `list` drawn and a flip to it asked for. It does not wait. `busy` when the
/// frame before has not been shown yet: nothing is drawn, and the count says so.
pub fn draw(self: *Display, list: anytype, waves: []const draw_.wave.Source) Error!draw_.display.Drawn {
    if (self.card.queued != null) {
        self.busy += 1;
        return .busy;
    }
    const index = self.card.drawIndex();
    const fence = try self.submit(index, list, waves);
    defer os.sys.close(fence);
    const before = os.sys.monotonicNs();
    try self.card.flip(index, fence);
    const after = os.sys.monotonicNs();
    Times.longest(&self.times.commit_us, before, after);
    self.committed_ns = after;
    self.frames += 1;
    return .queued;
}

/// A frame was shown, if the card says so: when, and the panel's count of refreshes then.
/// Called when the card's descriptor is readable.
pub fn shown(self: *Display) ?draw_.display.Shown {
    if (!self.card.events()) return null;
    const at = self.card.last_flip_ns.?;
    if (self.committed_ns) |committed| Times.longest(&self.times.shown_us, committed, at);
    return .{ .at_ns = at, .count = self.card.last_sequence.? };
}

/// Refreshes on which the panel showed a frame again because the next was not ready.
pub fn repeated(self: *const Display) u64 {
    return self.card.repeated;
}

/// `list` painted into the panel's buffer `index`, with the frame's waveforms: the draws,
/// then the resolve of the target into the buffer, submitted. The fence that signals when the core has done it;
/// the caller closes it.
fn submit(self: *Display, index: u8, list: anytype, waves: []const draw_.wave.Source) Error!i32 {
    const List = @TypeOf(list.*);
    comptime {
        // a list this display cannot draw whole is a program that does not build
        std.debug.assert(List.commands <= limits.commands and List.glyphs <= limits.glyphs);
    }
    const started = os.sys.monotonicNs();
    var stream = Stream.init(&self.words, &self.relocs);
    std.debug.assert(waves.len <= limits.wave_sources);
    _ = Painter.paint(list.items(), list.placed(), self.face, self.palette[0..self.inks], waves, self.atlas, &self.slots, self.vertices, &stream, .{
        .target = self.target,
        .vertices = vertices_index,
        .atlas = atlas_index,
    });
    // the resolve engine takes a width in sixteens and a height in eights
    if (self.target.width % 16 != 0 or self.target.height % 8 != 0) return error.ModeNotResolved;
    stream.resolveTarget(self.target, .{
        .index = first_scan_out + @as(u32, index),
        .stride_bytes = self.card.buffers[index].pitch,
        .width = self.target.width,
        .height = self.target.height,
        .format = .xrgb8888,
    });
    var bos: [buffers]etnaviv.SubmitBo = undefined;
    var relocs: [Painter.stream_relocs]etnaviv.SubmitReloc = undefined;
    const tables = try Gpu.prepare(&stream, &self.handles, &bos, &relocs);
    const painted = os.sys.monotonicNs();
    self.times.rows = @max(self.times.rows, self.slots.written);
    const fence = try self.gpu.submit(stream.items(), tables);
    Times.longest(&self.times.paint_us, started, painted);
    Times.longest(&self.times.submit_us, painted, os.sys.monotonicNs());
    return fence;
}
