//! The display's card: the kernel's mode-setting device with the panel on it. Found by its
//! driver's name, never by its number; the connector that offers the panel's mode, its CRTC
//! and its primary plane picked; three buffers made at the panel's size for the panel to
//! scan out; the mode set once, by one atomic commit. No libdrm: the kernel's structures
//! are uapi.zig.
//!
//! Everything the card ever holds is taken in `open`. What draws into the buffers and what
//! shows one after another come with the graphics core that fills them.
//! xzii deck/display/kms/Display.zig; docs/components/deck/notes/ui-plan.md, What the
//! kernel gives the display.
const std = @import("std");
const os = @import("os");
const config = @import("../../../config.zig");
const uapi = @import("uapi.zig");

const Card = @This();
const log = std.log.scoped(.display);
const limits = config.display;

/// Buffers the panel scans out: one on the screen, one waiting for the next refresh, one
/// free to draw into.
pub const buffer_count = 3;

/// One buffer the panel can scan out: the kernel's handle to its memory, and the
/// framebuffer made over it. A new one is the kernel's zeroed memory: black.
pub const Buffer = struct {
    handle: u32,
    fb_id: u32,
    /// Bytes from one row to the next, and in all.
    pitch: u32,
    size: u64,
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
/// The CRTC's primary plane, and the property that names the buffer it shows.
plane_id: u32,
prop_fb: u32,
buffers: [buffer_count]Buffer,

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
};

/// Find the display's card and take it: the first card whose driver is the display's
/// (`config.display.driver`), with the panel's mode and three buffers for it. The mode is
/// not set: the panel goes on showing what it showed until `modeSet`.
pub fn open() Error!Card {
    var path_buf: ["/dev/dri/card".len + 3]u8 = undefined;
    for (0..limits.max_cards) |n| {
        const path = std.fmt.bufPrintSentinel(&path_buf, "/dev/dri/card{d}", .{n}, 0) catch unreachable;
        const fd = os.sys.open(path, .{ .ACCMODE = .RDWR }, 0) orelse continue;
        var name_buf: [32]u8 = undefined;
        const name = driverName(fd, &name_buf) catch "";
        if (!std.mem.eql(u8, name, limits.driver)) {
            os.sys.close(fd);
            continue;
        }
        const card = setup(fd) catch |e| {
            os.sys.close(fd);
            return e;
        };
        log.info("{s}: {s}, {d}x{d}, {d} kHz over {d}x{d}; connector {d}, crtc {d}, plane {d}", .{
            path,             name,             card.mode.hdisplay, card.mode.vdisplay, card.mode.clock,
            card.mode.htotal, card.mode.vtotal, card.connector_id,  card.crtc_id,       card.plane_id,
        });
        return card;
    }
    return error.NoDisplayCard;
}

/// Give the card back. Its buffers go with the descriptor.
pub fn close(self: *Card) void {
    os.sys.close(self.fd);
    self.* = undefined;
}

fn call(fd: i32, request: u32, arg: *anyopaque) Error!void {
    if (os.sys.ioctl(fd, request, @intFromPtr(arg)) != .SUCCESS) return error.Refused;
}

/// The card's driver, by name, written into `buf`.
fn driverName(fd: i32, buf: []u8) Error![]const u8 {
    var v: uapi.Version = .{ .name_len = buf.len, .name = @intFromPtr(buf.ptr) };
    try call(fd, uapi.ioctl.version, &v);
    return buf[0..@min(v.name_len, buf.len)];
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
    try call(fd, uapi.ioctl.set_client_cap, &cap);
    cap = .{ .capability = uapi.client_cap_atomic, .value = 1 };
    call(fd, uapi.ioctl.set_client_cap, &cap) catch return error.NoAtomic;
    const plane = try findPrimaryPlane(fd, found.crtc_index);
    var buffers: [buffer_count]Buffer = undefined;
    for (&buffers) |*b| {
        // 32 bits a pixel of which 24 are colour: XRGB8888
        var made = std.mem.zeroes(uapi.CreateDumb);
        made.width = found.mode.hdisplay;
        made.height = found.mode.vdisplay;
        made.bpp = 32;
        try call(fd, uapi.ioctl.mode_create_dumb, &made);
        var fb = std.mem.zeroes(uapi.FbCmd);
        fb.width = made.width;
        fb.height = made.height;
        fb.pitch = made.pitch;
        fb.bpp = 32;
        fb.depth = 24;
        fb.handle = made.handle;
        try call(fd, uapi.ioctl.mode_addfb, &fb);
        b.* = .{ .handle = made.handle, .fb_id = fb.fb_id, .pitch = made.pitch, .size = made.size };
    }
    return .{
        .fd = fd,
        .connector_id = found.connector_id,
        .crtc_id = found.crtc_id,
        .mode = found.mode,
        .plane_id = plane.id,
        .prop_fb = plane.prop_fb,
        .buffers = buffers,
    };
}

/// The first connected connector that offers the panel's size, its mode, and its CRTC:
/// the one its encoder names, else the card's first.
fn findPanel(fd: i32) Error!Found {
    // the card's lists are asked for twice: how many, then into arrays
    var res = std.mem.zeroes(uapi.CardRes);
    try call(fd, uapi.ioctl.mode_getresources, &res);
    if (res.count_connectors == 0 or res.count_crtcs == 0) return error.NoPanel;
    var connectors: [limits.max_connectors]u32 = undefined;
    var crtcs: [limits.max_connectors]u32 = undefined;
    res.count_connectors = @min(res.count_connectors, limits.max_connectors);
    res.count_crtcs = @min(res.count_crtcs, limits.max_connectors);
    res.connector_id_ptr = @intFromPtr(&connectors);
    res.crtc_id_ptr = @intFromPtr(&crtcs);
    res.count_fbs = 0;
    res.count_encoders = 0;
    try call(fd, uapi.ioctl.mode_getresources, &res);
    var modes: [limits.max_modes]uapi.ModeInfo = undefined;
    for (connectors[0..@min(res.count_connectors, limits.max_connectors)]) |id| {
        var c = std.mem.zeroes(uapi.GetConnector);
        c.connector_id = id;
        try call(fd, uapi.ioctl.mode_getconnector, &c);
        if (c.connection != uapi.connected or c.count_modes == 0) continue;
        c.count_modes = @min(c.count_modes, limits.max_modes);
        c.modes_ptr = @intFromPtr(&modes);
        c.count_props = 0;
        c.count_encoders = 0;
        try call(fd, uapi.ioctl.mode_getconnector, &c);
        const mode = for (modes[0..@min(c.count_modes, limits.max_modes)]) |m| {
            if (m.hdisplay == config.panel.width and m.vdisplay == config.panel.height) break m;
        } else continue;
        var found: Found = .{ .connector_id = id, .crtc_id = crtcs[0], .crtc_index = 0, .mode = mode };
        if (c.encoder_id != 0) {
            var e = std.mem.zeroes(uapi.GetEncoder);
            e.encoder_id = c.encoder_id;
            if (call(fd, uapi.ioctl.mode_getencoder, &e)) |_| {
                if (std.mem.indexOfScalar(u32, crtcs[0..@min(res.count_crtcs, limits.max_connectors)], e.crtc_id)) |index| {
                    found.crtc_id = e.crtc_id;
                    found.crtc_index = index;
                }
            } else |_| {}
        }
        return found;
    }
    return error.NoPanel;
}

/// The plane the CRTC scans out by default, and its property that names a buffer.
fn findPrimaryPlane(fd: i32, crtc_index: usize) Error!struct { id: u32, prop_fb: u32 } {
    var planes: [limits.max_planes]u32 = undefined;
    var res: uapi.GetPlaneRes = .{ .plane_id_ptr = @intFromPtr(&planes), .count_planes = planes.len };
    try call(fd, uapi.ioctl.mode_getplaneresources, &res);
    for (planes[0..@min(res.count_planes, planes.len)]) |id| {
        var plane = std.mem.zeroes(uapi.GetPlane);
        plane.plane_id = id;
        try call(fd, uapi.ioctl.mode_getplane, &plane);
        if (plane.possible_crtcs & (@as(u32, 1) << @intCast(crtc_index)) == 0) continue;
        const kind = lookup(fd, id, uapi.object_plane, "type") catch continue;
        if (kind.value != uapi.plane_type_primary) continue;
        return .{ .id = id, .prop_fb = try property(fd, id, uapi.object_plane, "FB_ID") };
    }
    return error.NoPrimaryPlane;
}

/// The id of the property `name` of an object.
fn property(fd: i32, obj_id: u32, obj_type: u32, name: []const u8) Error!u32 {
    return (try lookup(fd, obj_id, obj_type, name)).id;
}

/// The id and the present value of the property `name` of an object.
fn lookup(fd: i32, obj_id: u32, obj_type: u32, name: []const u8) Error!struct { id: u32, value: u64 } {
    var ids: [limits.max_properties]u32 = undefined;
    var values: [limits.max_properties]u64 = undefined;
    var get: uapi.ObjGetProperties = .{
        .props_ptr = @intFromPtr(&ids),
        .prop_values_ptr = @intFromPtr(&values),
        .count_props = ids.len,
        .obj_id = obj_id,
        .obj_type = obj_type,
    };
    try call(fd, uapi.ioctl.mode_obj_getproperties, &get);
    // more than fit: the kernel copied none
    if (get.count_props > ids.len) return error.TooManyProperties;
    for (ids[0..get.count_props], values[0..get.count_props]) |id, value| {
        var prop = std.mem.zeroes(uapi.GetProperty);
        prop.prop_id = id;
        try call(fd, uapi.ioctl.mode_getproperty, &prop);
        if (std.mem.eql(u8, std.mem.sliceTo(&prop.name, 0), name)) return .{ .id = id, .value = value };
    }
    return error.NoProperty;
}

/// Set the panel's mode, on the first buffer: one commit that joins the panel to the CRTC,
/// gives the CRTC its mode and puts the plane over the whole of it. The panel shows the
/// first buffer from here; whatever showed before (the loader's picture) is gone. It waits
/// for the kernel: it is called once, at the start.
pub fn modeSet(self: *Card) Error!void {
    const fd = self.fd;
    var blob: uapi.CreateBlob = .{ .data = @intFromPtr(&self.mode), .length = @sizeOf(uapi.ModeInfo), .blob_id = 0 };
    try call(fd, uapi.ioctl.mode_createpropblob, &blob);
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
    var commit = req.atomic(uapi.atomic_allow_modeset, 0);
    // a commit from a descriptor that is not the card's master is refused: another program
    // opened the card first and still holds it (an earlier instance still stopping, say).
    // Said as that, not as a mode the card would not take
    switch (os.sys.ioctl(fd, uapi.ioctl.mode_atomic, @intFromPtr(&commit))) {
        .SUCCESS => {},
        .ACCES, .PERM => return error.HeldByAnotherProgram,
        else => return error.ModeSetRefused,
    }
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
