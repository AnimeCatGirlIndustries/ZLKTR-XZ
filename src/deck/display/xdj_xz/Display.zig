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
const std = @import("std");
const os = @import("os");
const draw_ = core.draw;
const core = @import("zlktr_core");
const config = @import("config");
const devices = @import("devices");
const drm = devices.display.drm;
const Card = devices.display.kms.Card;
const Gpu = @import("etnaviv/Gpu.zig");
const etnaviv = @import("etnaviv/uapi.zig");
const Stream = @import("vivante/Stream.zig");
const Painter = @import("Painter.zig");

const Colour = core.units.Colour;
const Display = @This();
const linux = std.os.linux;
const log = std.log.scoped(.display);

pub const limits: draw_.display.Limits = .{
    .commands = Painter.max_commands,
    .glyphs = Painter.max_glyphs,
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

card: Card,
gpu: Gpu,
/// The graphics cores' card's handle of each buffer.
handles: [buffers]u32,
target: Stream.Target,
vertices: []u32,
/// The atlas's texels, mapped: the face's page, and the waveforms' rows.
atlas: []u16,
/// What the atlas's waveform slots hold, kept from frame to frame.
slots: Painter.Slots = .{},
/// The face whose page the atlas holds: the caller's, and it outlives the display.
face: *const draw_.Face,
palette: [inks_most]Colour,
inks: u16,
words: [Painter.stream_words]u32 = undefined,
relocs: [Painter.stream_relocs]Stream.Reloc = undefined,
/// Frames given to the core.
frames: u32 = 0,
/// How long the parts of a frame took since the display was opened.
times: Times = .{},
/// The frame given and not yet shown.
given: ?Given = null,

/// A frame given: its stream's fence, kept open until the frame is shown so that the time
/// the core was done can be read from it; when its stream was given to the core; and when its
/// flip was asked for. On the monotonic clock.
const Given = struct { fence: i32, submitted_ns: u64, committed_ns: u64 };

/// The parts of a frame.
pub const Times = struct {
    /// From the refresh that showed the frame before to this one's painting begun: its list
    /// is made in it.
    begun: Part = .{},
    /// The painter and its encoding.
    paint: Part = .{},
    /// The graphics core's submit call.
    submit: Part = .{},
    /// From the submit call's start to the graphics core done, the time in the fence: the
    /// kernel's work on the stream and its buffers, which is most of `submit`, then the
    /// core's own. The flip is asked for meanwhile, so this part is not one to add to those.
    /// A frame whose fence ended in an error is not counted.
    drawn: Part = .{},
    /// The flip's commit.
    commit: Part = .{},
    /// From the commit to the frame shown.
    shown: Part = .{},
    /// The most waveform rows the painter wrote in a frame.
    rows: u32 = 0,

    /// How many frames a mean is of: about a second of them.
    pub const mean_frames = 64;

    /// A part's time in microseconds: the longest yet, and the mean of the last `mean_frames`
    /// frames counted together, 0 before there are so many.
    pub const Part = struct {
        longest_us: u32 = 0,
        mean_us: u32 = 0,
        /// The frames since that mean, and their times' sum.
        frames: u32 = 0,
        sum_us: u64 = 0,

        fn add(part: *Part, from_ns: u64, to_ns: u64) void {
            const us = std.math.lossyCast(u32, (to_ns -| from_ns) / std.time.ns_per_us);
            part.longest_us = @max(part.longest_us, us);
            part.sum_us += us;
            part.frames += 1;
            if (part.frames < mean_frames) return;
            part.mean_us = @intCast(part.sum_us / mean_frames);
            part.sum_us = 0;
            part.frames = 0;
        }
    };

    const parts = .{ "begun", "paint", "submit", "drawn", "commit", "shown" };

    /// Whether a longest is longer than in `than`, or the most rows are more.
    pub fn longer(now: *const Times, than: *const Times) bool {
        inline for (parts) |name| if (@field(now, name).longest_us > @field(than, name).longest_us) return true;
        return now.rows > than.rows;
    }

    /// Whether a mean is `by_us` or more from the one in `than`.
    pub fn meanMoved(now: *const Times, than: *const Times, by_us: u32) bool {
        inline for (parts) |name| {
            const a = @field(now, name).mean_us;
            const b = @field(than, name).mean_us;
            if (@max(a, b) - @min(a, b) >= by_us) return true;
        }
        return false;
    }
};

comptime {
    // every part is one of `parts`: what is timed and not compared would never be said
    for (std.meta.fieldNames(Times)) |name| {
        if (@FieldType(Times, name) != Times.Part) continue;
        for (Times.parts) |part| {
            if (std.mem.eql(u8, part, name)) break;
        } else @compileError("a part of a frame that is not compared: " ++ name);
    }
}

test "a part of a frame: its longest at once, its mean once the frames of one are counted, and then of the next" {
    const us = std.time.ns_per_us;
    var part: Times.Part = .{};
    for (0..Times.mean_frames) |i| {
        try std.testing.expectEqual(@as(u32, 0), part.mean_us);
        part.add(5 * us, 5 * us + (if (i == 1) @as(u64, 900) else 100) * us);
    }
    try std.testing.expectEqual(@as(u32, 900), part.longest_us);
    try std.testing.expectEqual(@as(u32, 100 + 800 / Times.mean_frames), part.mean_us);
    // the mean stands until as many more are counted, and is of those alone
    for (0..Times.mean_frames) |_| {
        try std.testing.expectEqual(@as(u32, 100 + 800 / Times.mean_frames), part.mean_us);
        part.add(0, 300 * us);
    }
    try std.testing.expectEqual(@as(u32, 300), part.mean_us);
    try std.testing.expectEqual(@as(u32, 900), part.longest_us);
    // a time before the one it is counted from is none
    part.add(7 * us, 5 * us);
    try std.testing.expectEqual(@as(u64, 0), part.sum_us);
}

test "two readings of the times: a longest that grew, and a mean far enough from the other's either way; the frames under way are neither" {
    const than: Times = .{ .drawn = .{ .longest_us = 9000, .mean_us = 5000 }, .rows = 40 };
    var now = than;
    now.drawn.frames = 12;
    now.drawn.sum_us = 70_000;
    try std.testing.expect(!now.longer(&than) and !now.meanMoved(&than, 1));
    for ([_]u32{ 4800, 5200 }) |mean| {
        now.drawn.mean_us = mean;
        try std.testing.expect(now.meanMoved(&than, 200) and !now.meanMoved(&than, 201));
        try std.testing.expect(!now.longer(&than));
    }
    now = than;
    now.paint.longest_us = 1;
    try std.testing.expect(now.longer(&than));
    now = than;
    now.rows = 41;
    try std.testing.expect(now.longer(&than));
}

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
/// Made where it is to stay: a display is tens of kilobytes, its frame's stream among them,
/// and none is ever on a thread's stack to be copied from. After an error `self` is not a
/// display.
pub fn open(self: *Display, face: *const draw_.Face, page: draw_.text.Page, palette: []const Colour) Error!void {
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
    errdefer os.sys.unmap(std.mem.sliceAsBytes(vertices));
    const atlas = std.mem.bytesAsSlice(u16, @as([]align(2) u8, @alignCast(try gpu.map(handles[atlas_index], Painter.atlas_bytes))));
    Painter.load(atlas, page);

    var colours: [inks_most]Colour = @splat(.rgb(0, 0, 0));
    @memcpy(colours[0..palette.len], palette);
    self.card = card;
    self.gpu = gpu;
    self.handles = handles;
    self.target = target;
    self.vertices = vertices;
    self.atlas = atlas;
    self.slots = .{};
    self.face = face;
    self.palette = colours;
    self.inks = @intCast(palette.len);
    self.frames = 0;
    self.times = .{};
    self.given = null;
}

/// Give the display back: both cards, and with them every buffer. A mapping holds its card
/// open, so they go first.
pub fn close(self: *Display) void {
    if (self.given) |given| os.sys.close(given.fence);
    os.sys.unmap(std.mem.sliceAsBytes(self.atlas));
    os.sys.unmap(std.mem.sliceAsBytes(self.vertices));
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
/// shown, then the mode's blanking and `y` rows of it.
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
    const fence, _ = try self.submit(0, list, waves);
    defer os.sys.close(fence);
    if (!os.sys.poll(fence, linux.POLL.IN, config.display.first_frame_ms)) return error.FirstFrameNotDrawn;
    try self.card.modeSet(.nothing);
    self.frames += 1;
    log.info("the first frame is on the panel, with the mode set", .{});
}

/// A frame: `list` drawn and a flip to it asked for. It does not wait. Called only once the
/// frame before has been shown (`draw.pace`), so no flip is waiting.
pub fn draw(self: *Display, list: anytype, waves: []const draw_.wave.Source) Error!void {
    std.debug.assert(self.card.queued == null and self.given == null);
    if (self.card.last_flip_ns) |last| self.times.begun.add(last, os.sys.monotonicNs());
    const index = self.card.drawIndex();
    const fence, const submitted = try self.submit(index, list, waves);
    errdefer os.sys.close(fence);
    const before = os.sys.monotonicNs();
    try self.card.flip(index, fence);
    const after = os.sys.monotonicNs();
    self.times.commit.add(before, after);
    self.given = .{ .fence = fence, .submitted_ns = submitted, .committed_ns = after };
    self.frames += 1;
}

/// A frame was shown, if the card says so: when, and the panel's count of refreshes then.
/// It never waits: null when the card has nothing to say.
pub fn shown(self: *Display) Error!?draw_.display.Shown {
    if (!try self.card.events()) return null;
    const at = self.card.last_flip_ns.?;
    if (self.given) |given| {
        self.times.shown.add(given.committed_ns, at);
        // the kernel shows a frame only once its fence is done
        if (drm.doneNs(given.fence)) |done| self.times.drawn.add(given.submitted_ns, done);
        os.sys.close(given.fence);
        self.given = null;
    }
    return .{ .at_ns = at, .count = self.card.last_sequence.? };
}

/// Refreshes on which the panel showed a frame again because the next was not ready.
pub fn repeated(self: *const Display) u64 {
    return self.card.repeated;
}

/// `list` painted into the panel's buffer `index`, with the frame's waveforms: the draws,
/// then the resolve of the target into the buffer, submitted. The fence that signals when the
/// core has done it, the caller's to close, and when the submit's call was made.
fn submit(self: *Display, index: u8, list: anytype, waves: []const draw_.wave.Source) Error!struct { i32, u64 } {
    const List = @TypeOf(list.*);
    comptime {
        // a list this display cannot draw whole is a program that does not build
        std.debug.assert(List.commands <= limits.commands and List.glyphs <= limits.glyphs);
    }
    const started = os.sys.monotonicNs();
    var stream = Stream.init(&self.words, &self.relocs);
    std.debug.assert(waves.len <= limits.wave_sources);
    Painter.paint(list.items(), list.placed(), self.face, self.palette[0..self.inks], waves, self.atlas, &self.slots, self.vertices, &stream, .{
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
    self.times.paint.add(started, painted);
    self.times.submit.add(painted, os.sys.monotonicNs());
    return .{ fence, painted };
}
