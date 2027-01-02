//! The display's card: the kernel's mode-setting device with the panel on it. Found by its
//! driver's name, never by its number; the connector that offers the panel's mode, its CRTC
//! and its primary plane picked; three buffers made at the panel's size for the panel to
//! scan out; the mode set once, by one atomic commit. No libdrm: the kernel's structures
//! are uapi.zig.
//!
//! Everything the card ever holds is taken in `open`. A frame is shown by a flip: one
//! commit that names the buffer drawn into and the fence of the drawing that fills it, so
//! the kernel, not this program, waits for the graphics core, and shows the buffer at the
//! next refresh after. The flip's event, read from the card, says when and at which
//! refresh.
//! docs/components/deck/spec/screen.md, "The unit's display".
const std = @import("std");
const os = @import("os");
const board = @import("board");
const config = @import("config");
const drm = @import("../drm.zig");
const uapi = @import("uapi.zig");

const Card = @This();
const log = std.log.scoped(.display);

/// Buffers the panel scans out, taken in turn: the one on the screen, the one it showed
/// before, and the one drawn into next.
pub const buffer_count = 3;

/// One buffer the panel can scan out: the kernel's handle to its memory, and the
/// framebuffer made over it. A new one is the kernel's zeroed memory: black.
pub const Buffer = struct {
    handle: u32,
    fb_id: u32,
    /// Bytes from one row to the next.
    pitch: u32,
};

/// One atomic commit being put together: objects, and for each the properties it sets. A
/// property is added to the object named last.
pub const Request = struct {
    pub const max_objs = 3;
    pub const max_props = 16;

    objs: [max_objs]u32 = undefined,
    counts: [max_objs]u32 = undefined,
    props: [max_props]u32 = undefined,
    values: [max_props]u64 = undefined,
    n_objs: u32 = 0,
    n_props: u32 = 0,

    pub fn object(self: *Request, id: u32) void {
        self.objs[self.n_objs] = id;
        self.counts[self.n_objs] = 0;
        self.n_objs += 1;
    }

    pub fn set(self: *Request, prop: u32, value: u64) void {
        self.props[self.n_props] = prop;
        self.values[self.n_props] = value;
        self.n_props += 1;
        self.counts[self.n_objs - 1] += 1;
    }

    /// The call's argument. It points into `self`, which must outlive the call.
    pub fn atomic(self: *const Request, flags: u32, user_data: u64) uapi.Atomic {
        return .{
            .flags = flags,
            .count_objs = self.n_objs,
            .objs_ptr = @intFromPtr(&self.objs),
            .count_props_ptr = @intFromPtr(&self.counts),
            .props_ptr = @intFromPtr(&self.props),
            .prop_values_ptr = @intFromPtr(&self.values),
            .user_data = user_data,
        };
    }
};

fd: i32,
connector_id: u32,
crtc_id: u32,
/// The panel's mode, as the connector gave it.
mode: uapi.ModeInfo,
/// The CRTC's primary plane, and its properties a flip sets: the buffer it shows, and the
/// fence the kernel waits for before it shows it.
plane_id: u32,
prop_fb: u32,
prop_in_fence: u32,
buffers: [buffer_count]Buffer,
/// The buffer the panel scans out, and the one waiting for the next refresh.
on_screen: u8 = 0,
queued: ?u8 = null,
/// The refresh's count the last flip's event carried.
last_sequence: ?u32 = null,
/// When the last flip was shown: its event's time, on the monotonic clock in nanoseconds,
/// taken by the kernel at the refresh's interrupt.
last_flip_ns: ?u64 = null,
/// Refreshes on which the panel showed a frame again because the next was not ready: the
/// gaps beyond one between flips' counts, summed.
repeated: u64 = 0,

pub const Error = error{
    /// No card of the display's driver is there.
    NoDisplayCard,
    /// The card has no connected connector that offers the panel's size.
    NoPanel,
    /// The kernel's driver does not take atomic commits.
    NoAtomic,
    NoPrimaryPlane,
    /// An object has more properties than are read at once.
    TooManyProperties,
    NoProperty,
    /// A call the card should take was refused.
    Refused,
    /// Another program holds the card: it opened it first and has not let it go.
    HeldByAnotherProgram,
    ModeSetRefused,
    FlipRefused,
    /// The card's events can no longer be read: no flip would be heard of again.
    EventsLost,
};

/// Find the display's card and take it: the card whose driver is the display's
/// (`config.display.driver`), with the panel's mode and three buffers for it. The mode is
/// not set: the panel goes on showing what it showed until `modeSet`.
pub fn open() Error!Card {
    const fd = drm.openCard(config.display.driver) orelse return error.NoDisplayCard;
    const card = setup(fd) catch |e| {
        os.sys.close(fd);
        return e;
    };
    log.info("{s}: {d}x{d}, {d} kHz over {d}x{d}; connector {d}, crtc {d}, plane {d}", .{
        config.display.driver, card.mode.hdisplay, card.mode.vdisplay, card.mode.clock, card.mode.htotal,
        card.mode.vtotal,      card.connector_id,  card.crtc_id,       card.plane_id,
    });
    return card;
}

/// Give the card back. Its buffers go with the descriptor.
pub fn close(self: *Card) void {
    os.sys.close(self.fd);
    self.* = undefined;
}

/// What `open` finds of a card, before its buffers are made.
const Found = struct {
    connector_id: u32,
    crtc_id: u32,
    /// The CRTC's place among the card's, which a plane's `possible_crtcs` is a bit of.
    crtc_index: usize,
    mode: uapi.ModeInfo,
};

fn setup(fd: i32) Error!Card {
    const found = try findPanel(fd);
    // atomic commits, and with them every plane
    var cap: uapi.SetClientCap = .{ .capability = uapi.client_cap_universal_planes, .value = 1 };
    try drm.call(fd, uapi.ioctl.set_client_cap, &cap);
    cap = .{ .capability = uapi.client_cap_atomic, .value = 1 };
    drm.call(fd, uapi.ioctl.set_client_cap, &cap) catch return error.NoAtomic;
    const plane = try findPrimaryPlane(fd, found.crtc_index);
    var buffers: [buffer_count]Buffer = undefined;
    for (&buffers) |*b| {
        // 32 bits a pixel of which 24 are colour: XRGB8888
        var made = std.mem.zeroes(uapi.CreateDumb);
        made.width = found.mode.hdisplay;
        made.height = found.mode.vdisplay;
        made.bpp = 32;
        try drm.call(fd, uapi.ioctl.mode_create_dumb, &made);
        var fb = std.mem.zeroes(uapi.FbCmd);
        fb.width = made.width;
        fb.height = made.height;
        fb.pitch = made.pitch;
        fb.bpp = 32;
        fb.depth = 24;
        fb.handle = made.handle;
        try drm.call(fd, uapi.ioctl.mode_addfb, &fb);
        b.* = .{ .handle = made.handle, .fb_id = fb.fb_id, .pitch = made.pitch };
    }
    return .{
        .fd = fd,
        .connector_id = found.connector_id,
        .crtc_id = found.crtc_id,
        .mode = found.mode,
        .plane_id = plane.id,
        .prop_fb = plane.prop_fb,
        .prop_in_fence = plane.prop_in_fence,
        .buffers = buffers,
    };
}

/// The first connected connector that offers the panel's size, its mode, and its CRTC:
/// the one its encoder names, else the card's first.
fn findPanel(fd: i32) Error!Found {
    // the card's lists are asked for twice: how many, then into arrays
    var res = std.mem.zeroes(uapi.CardRes);
    try drm.call(fd, uapi.ioctl.mode_getresources, &res);
    if (res.count_connectors == 0 or res.count_crtcs == 0) return error.NoPanel;
    var connectors: [config.display.max_connectors]u32 = undefined;
    var crtcs: [config.display.max_connectors]u32 = undefined;
    res.count_connectors = @min(res.count_connectors, config.display.max_connectors);
    res.count_crtcs = @min(res.count_crtcs, config.display.max_connectors);
    res.connector_id_ptr = @intFromPtr(&connectors);
    res.crtc_id_ptr = @intFromPtr(&crtcs);
    res.count_fbs = 0;
    res.count_encoders = 0;
    try drm.call(fd, uapi.ioctl.mode_getresources, &res);
    var modes: [config.display.max_modes]uapi.ModeInfo = undefined;
    for (connectors[0..@min(res.count_connectors, config.display.max_connectors)]) |id| {
        var c = std.mem.zeroes(uapi.GetConnector);
        c.connector_id = id;
        try drm.call(fd, uapi.ioctl.mode_getconnector, &c);
        if (c.connection != uapi.connected or c.count_modes == 0) continue;
        c.count_modes = @min(c.count_modes, config.display.max_modes);
        c.modes_ptr = @intFromPtr(&modes);
        c.count_props = 0;
        c.count_encoders = 0;
        try drm.call(fd, uapi.ioctl.mode_getconnector, &c);
        const mode = for (modes[0..@min(c.count_modes, config.display.max_modes)]) |m| {
            if (m.hdisplay == board.panel.width and m.vdisplay == board.panel.height) break m;
        } else continue;
        var found: Found = .{ .connector_id = id, .crtc_id = crtcs[0], .crtc_index = 0, .mode = mode };
        if (c.encoder_id != 0) {
            var e = std.mem.zeroes(uapi.GetEncoder);
            e.encoder_id = c.encoder_id;
            if (drm.call(fd, uapi.ioctl.mode_getencoder, &e)) |_| {
                if (std.mem.indexOfScalar(u32, crtcs[0..@min(res.count_crtcs, config.display.max_connectors)], e.crtc_id)) |index| {
                    found.crtc_id = e.crtc_id;
                    found.crtc_index = index;
                }
            } else |_| {}
        }
        return found;
    }
    return error.NoPanel;
}

/// The plane the CRTC scans out by default, and its properties a flip sets.
fn findPrimaryPlane(fd: i32, crtc_index: usize) Error!struct { id: u32, prop_fb: u32, prop_in_fence: u32 } {
    var planes: [config.display.max_planes]u32 = undefined;
    var res: uapi.GetPlaneRes = .{ .plane_id_ptr = @intFromPtr(&planes), .count_planes = planes.len };
    try drm.call(fd, uapi.ioctl.mode_getplaneresources, &res);
    for (planes[0..@min(res.count_planes, planes.len)]) |id| {
        var plane = std.mem.zeroes(uapi.GetPlane);
        plane.plane_id = id;
        try drm.call(fd, uapi.ioctl.mode_getplane, &plane);
        if (plane.possible_crtcs & (@as(u32, 1) << @intCast(crtc_index)) == 0) continue;
        const kind = lookup(fd, id, uapi.object_plane, "type") catch continue;
        if (kind.value != uapi.plane_type_primary) continue;
        return .{
            .id = id,
            .prop_fb = try property(fd, id, uapi.object_plane, "FB_ID"),
            .prop_in_fence = try property(fd, id, uapi.object_plane, "IN_FENCE_FD"),
        };
    }
    return error.NoPrimaryPlane;
}

/// The id of the property `name` of an object.
fn property(fd: i32, obj_id: u32, obj_type: u32, name: []const u8) Error!u32 {
    return (try lookup(fd, obj_id, obj_type, name)).id;
}

/// The id and the present value of the property `name` of an object.
fn lookup(fd: i32, obj_id: u32, obj_type: u32, name: []const u8) Error!struct { id: u32, value: u64 } {
    var ids: [config.display.max_properties]u32 = undefined;
    var values: [config.display.max_properties]u64 = undefined;
    var get: uapi.ObjGetProperties = .{
        .props_ptr = @intFromPtr(&ids),
        .prop_values_ptr = @intFromPtr(&values),
        .count_props = ids.len,
        .obj_id = obj_id,
        .obj_type = obj_type,
    };
    try drm.call(fd, uapi.ioctl.mode_obj_getproperties, &get);
    // more than fit: the kernel copied none
    if (get.count_props > ids.len) return error.TooManyProperties;
    for (ids[0..get.count_props], values[0..get.count_props]) |id, value| {
        var prop = std.mem.zeroes(uapi.GetProperty);
        prop.prop_id = id;
        try drm.call(fd, uapi.ioctl.mode_getproperty, &prop);
        if (std.mem.eql(u8, std.mem.sliceTo(&prop.name, 0), name)) return .{ .id = id, .value = value };
    }
    return error.NoProperty;
}

/// The memory of buffer `index`, for the processor to draw into: what is written there is what
/// the panel scans out, with no further call. Reading it back is slow: it is not cached. It is
/// mapped until the program ends.
pub fn map(self: *const Card, index: u8) Error![]u8 {
    const buffer = &self.buffers[index];
    var at: uapi.MapDumb = .{ .handle = buffer.handle };
    try drm.call(self.fd, uapi.ioctl.mode_map_dumb, &at);
    return os.sys.mapShared(self.fd, @as(usize, buffer.pitch) * self.mode.vdisplay, at.offset) orelse error.Refused;
}

/// What `modeSet` asks of the kernel beside the mode.
pub const Told = enum {
    nothing,
    /// The event of the first buffer's flip, which is there to be read (`events`) when the call
    /// is back: the driver waits for the flip and says nothing when it does not come, so with no
    /// event then the panel never showed the buffer.
    flip,
};

/// Set the panel's mode, on the first buffer: one commit that joins the panel to the CRTC,
/// gives the CRTC its mode and puts the plane over the whole of it. The panel shows the
/// first buffer from here; whatever showed before (the loader's picture) is gone. It waits
/// for the kernel: it is called once, at the start.
pub fn modeSet(self: *Card, told: Told) Error!void {
    const fd = self.fd;
    var blob: uapi.CreateBlob = .{ .data = @intFromPtr(&self.mode), .length = @sizeOf(uapi.ModeInfo), .blob_id = 0 };
    try drm.call(fd, uapi.ioctl.mode_createpropblob, &blob);
    const w: u64 = self.mode.hdisplay;
    const h: u64 = self.mode.vdisplay;
    var req: Request = .{};
    req.object(self.connector_id);
    req.set(try property(fd, self.connector_id, uapi.object_connector, "CRTC_ID"), self.crtc_id);
    req.object(self.crtc_id);
    req.set(try property(fd, self.crtc_id, uapi.object_crtc, "MODE_ID"), blob.blob_id);
    req.set(try property(fd, self.crtc_id, uapi.object_crtc, "ACTIVE"), 1);
    req.object(self.plane_id);
    req.set(self.prop_fb, self.buffers[0].fb_id);
    req.set(try property(fd, self.plane_id, uapi.object_plane, "CRTC_ID"), self.crtc_id);
    // the plane's source is in 16.16 fixed point; where it lies on the CRTC is in pixels
    inline for (.{ .{ "SRC_X", 0 }, .{ "SRC_Y", 0 }, .{ "SRC_W", w << 16 }, .{ "SRC_H", h << 16 }, .{ "CRTC_X", 0 }, .{ "CRTC_Y", 0 }, .{ "CRTC_W", w }, .{ "CRTC_H", h } }) |nv| {
        req.set(try property(fd, self.plane_id, uapi.object_plane, nv[0]), nv[1]);
    }
    var commit = req.atomic(uapi.atomic_allow_modeset | switch (told) {
        .nothing => 0,
        .flip => uapi.atomic_flip_event,
    }, 0);
    // a commit from a descriptor that is not the card's master is refused: another program
    // opened the card first and still holds it (an earlier instance still stopping, say).
    // Said as that, not as a mode the card would not take
    switch (os.sys.ioctl(fd, uapi.ioctl.mode_atomic, @intFromPtr(&commit))) {
        .SUCCESS => {},
        .ACCES, .PERM => return error.HeldByAnotherProgram,
        else => return error.ModeSetRefused,
    }
    self.on_screen = 0;
    self.queued = null;
}

/// The buffer to draw into: the next in turn after the newest, which is the one waiting to
/// be shown or else the one on the screen. So the buffer the panel showed last is left
/// alone for a frame more. That matters when a flip's event comes a refresh before the
/// panel has taken the buffer (seen on the emulator's machine, where a frame's end counted
/// late can fall inside the kernel's own update of the plane; the unit's needs a frame's end
/// in those few register writes): the buffer said to be off the screen is then still on
/// it, and is not the one drawn into next.
pub fn drawIndex(self: *const Card) u8 {
    return ((self.queued orelse self.on_screen) + 1) % buffer_count;
}

/// Ask for buffer `index` to be shown at the first refresh after `fence` has signalled: the
/// kernel waits for the drawing, this call does not. `fence` stays the caller's to close.
/// The event read from the card says the flip was made.
pub fn flip(self: *Card, index: u8, fence: i32) Error!void {
    var req: Request = .{};
    req.object(self.plane_id);
    req.set(self.prop_fb, self.buffers[index].fb_id);
    req.set(self.prop_in_fence, @bitCast(@as(i64, fence)));
    var commit = req.atomic(uapi.atomic_nonblock | uapi.atomic_flip_event, index);
    drm.call(self.fd, uapi.ioctl.mode_atomic, &commit) catch return error.FlipRefused;
    self.queued = index;
}

/// A flip was shown at the refresh counted `sequence`. Flips one count apart mean every
/// refresh showed a new frame.
fn noteSequence(self: *Card, sequence: u32) void {
    if (self.last_sequence) |last| {
        const gap = sequence -% last;
        if (gap > 1) self.repeated += gap - 1;
    }
    self.last_sequence = sequence;
}

/// Take the card's events, if there are any: it never waits. True when a flip was shown: the
/// buffer that waited is then the one on the screen.
pub fn events(self: *Card) error{EventsLost}!bool {
    var buf: [config.display.event_bytes]u8 = undefined;
    const got = switch (os.sys.read(self.fd, &buf)) {
        // the kernel gives none of an event longer than the buffer, and would for ever
        .bytes => |bytes| if (bytes.len != 0) bytes else return error.EventsLost,
        .err => |e| switch (e) {
            .AGAIN, .INTR => return false,
            else => return error.EventsLost,
        },
    };
    var at: usize = 0;
    var shown = false;
    while (at + @sizeOf(uapi.FlipEvent) <= got.len) {
        const event: *align(1) const uapi.FlipEvent = @ptrCast(&got[at]);
        if (event.type == uapi.event_flip_complete) {
            if (self.queued) |q| {
                self.on_screen = q;
                self.queued = null;
            }
            self.noteSequence(event.sequence);
            self.last_flip_ns = @as(u64, event.tv_sec) * std.time.ns_per_s + @as(u64, event.tv_usec) * std.time.ns_per_us;
            shown = true;
        }
        at += @max(event.length, @sizeOf(uapi.FlipEvent));
    }
    return shown;
}

const testing = std.testing;

test "a commit lists its objects, how many properties each sets, and the properties in order" {
    var r: Request = .{};
    // a plane with one property, then a CRTC with two; the ids are made up
    r.object(40);
    r.set(7, 99);
    r.object(31);
    r.set(17, 3);
    r.set(18, 1);
    const a = r.atomic(uapi.atomic_allow_modeset, 2);
    try testing.expectEqual(uapi.atomic_allow_modeset, a.flags);
    try testing.expectEqual(@as(u32, 2), a.count_objs);
    try testing.expectEqual(@as(u64, 2), a.user_data);
    try testing.expectEqualSlices(u32, &.{ 40, 31 }, r.objs[0..r.n_objs]);
    try testing.expectEqualSlices(u32, &.{ 1, 2 }, r.counts[0..r.n_objs]);
    try testing.expectEqualSlices(u32, &.{ 7, 17, 18 }, r.props[0..r.n_props]);
    try testing.expectEqualSlices(u64, &.{ 99, 3, 1 }, r.values[0..r.n_props]);
    try testing.expectEqual(@as(u64, @intFromPtr(&r.props)), a.props_ptr);
}

/// A card with nothing of a device in it, for the tests of what it works out: no call is made.
fn blank() Card {
    return .{ .fd = 0, .connector_id = 0, .crtc_id = 0, .mode = std.mem.zeroes(uapi.ModeInfo), .plane_id = 0, .prop_fb = 0, .prop_in_fence = 0, .buffers = @splat(.{ .handle = 0, .fb_id = 0, .pitch = 0 }) };
}

test "the buffers are drawn into in turn: never the one on the screen, nor the one it showed before" {
    var card = blank();
    // each flip shown in its turn: the buffer drawn next is the one after the one on the
    // screen, which leaves the one shown before it alone
    var before: u8 = 2;
    for (0..7) |_| {
        const next = card.drawIndex();
        try testing.expect(next != card.on_screen and next != before);
        before = card.on_screen;
        card.on_screen = next;
    }
    // with one waiting to be shown, the one after it
    card.on_screen = 0;
    card.queued = 1;
    try testing.expectEqual(@as(u8, 2), card.drawIndex());
}

test "refreshes that showed a frame again are the gaps between flips' counts" {
    var card = blank();
    // the first flip has nothing before it; then two a refresh apart
    card.noteSequence(100);
    card.noteSequence(101);
    card.noteSequence(102);
    try testing.expectEqual(@as(u64, 0), card.repeated);
    // one refresh showed the frame before again, then two more did
    card.noteSequence(104);
    card.noteSequence(107);
    try testing.expectEqual(@as(u64, 3), card.repeated);
    // the count goes round its end
    card.repeated = 0;
    card.noteSequence(0xFFFF_FFFF);
    card.repeated = 0;
    card.noteSequence(0);
    card.noteSequence(2);
    try testing.expectEqual(@as(u64, 1), card.repeated);
}
