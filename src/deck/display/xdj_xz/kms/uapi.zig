//! The kernel's mode-setting interface (drm/drm.h, drm/drm_mode.h), as far as the display
//! uses it: structures, request numbers and constants, and nothing that opens a device.
const std = @import("std");
const os = @import("os");

fn iowr(nr: u8, comptime T: type) u32 {
    return os.ioctl.number(.read_write, 'd', nr, @sizeOf(T));
}
fn iow(nr: u8, comptime T: type) u32 {
    return os.ioctl.number(.write, 'd', nr, @sizeOf(T));
}

// drm_mode structures, as the kernel lays them out (every 64-bit field is 8-aligned).
pub const CardRes = extern struct {
    fb_id_ptr: u64,
    crtc_id_ptr: u64,
    connector_id_ptr: u64,
    encoder_id_ptr: u64,
    count_fbs: u32,
    count_crtcs: u32,
    count_connectors: u32,
    count_encoders: u32,
    min_width: u32,
    max_width: u32,
    min_height: u32,
    max_height: u32,
};
pub const ModeInfo = extern struct {
    /// The pixel clock, in kHz.
    clock: u32,
    hdisplay: u16,
    hsync_start: u16,
    hsync_end: u16,
    htotal: u16,
    hskew: u16,
    vdisplay: u16,
    vsync_start: u16,
    vsync_end: u16,
    vtotal: u16,
    vscan: u16,
    vrefresh: u32,
    flags: u32,
    type: u32,
    name: [32]u8,
};
pub const GetConnector = extern struct {
    encoders_ptr: u64,
    modes_ptr: u64,
    props_ptr: u64,
    prop_values_ptr: u64,
    count_modes: u32,
    count_props: u32,
    count_encoders: u32,
    encoder_id: u32,
    connector_id: u32,
    connector_type: u32,
    connector_type_id: u32,
    connection: u32,
    mm_width: u32,
    mm_height: u32,
    subpixel: u32,
    pad: u32,
};
pub const GetEncoder = extern struct {
    encoder_id: u32,
    encoder_type: u32,
    crtc_id: u32,
    possible_crtcs: u32,
    possible_clones: u32,
};
pub const CreateDumb = extern struct {
    height: u32,
    width: u32,
    bpp: u32,
    flags: u32,
    handle: u32,
    pitch: u32,
    size: u64,
};
pub const MapDumb = extern struct { handle: u32, pad: u32, offset: u64 };
pub const FbCmd = extern struct {
    fb_id: u32,
    width: u32,
    height: u32,
    pitch: u32,
    bpp: u32,
    depth: u32,
    handle: u32,
};
pub const SetClientCap = extern struct { capability: u64, value: u64 };
pub const GetPlaneRes = extern struct { plane_id_ptr: u64, count_planes: u32, pad: u32 = 0 };
pub const GetPlane = extern struct {
    plane_id: u32,
    crtc_id: u32,
    fb_id: u32,
    possible_crtcs: u32,
    gamma_size: u32,
    count_format_types: u32,
    format_type_ptr: u64,
};
pub const ObjGetProperties = extern struct {
    props_ptr: u64,
    prop_values_ptr: u64,
    count_props: u32,
    obj_id: u32,
    obj_type: u32,
    pad: u32 = 0,
};
pub const GetProperty = extern struct {
    values_ptr: u64,
    enum_blob_ptr: u64,
    prop_id: u32,
    flags: u32,
    name: [32]u8,
    count_values: u32,
    count_enum_blobs: u32,
};
pub const CreateBlob = extern struct { data: u64, length: u32, blob_id: u32 };
pub const Atomic = extern struct {
    flags: u32,
    count_objs: u32,
    objs_ptr: u64,
    count_props_ptr: u64,
    props_ptr: u64,
    prop_values_ptr: u64,
    reserved: u64 = 0,
    user_data: u64,
};

/// DRM_IOCTL_VERSION's argument: the driver's version and, into buffers of the caller's,
/// its name, date and description.
pub const Version = extern struct {
    version_major: c_int = 0,
    version_minor: c_int = 0,
    version_patchlevel: c_int = 0,
    name_len: usize = 0,
    name: usize = 0,
    date_len: usize = 0,
    date: usize = 0,
    desc_len: usize = 0,
    desc: usize = 0,
};

pub const ioctl = struct {
    pub const version = iowr(0x00, Version);
    pub const set_client_cap = iow(0x0d, SetClientCap);
    pub const mode_getresources = iowr(0xa0, CardRes);
    pub const mode_getencoder = iowr(0xa6, GetEncoder);
    pub const mode_getconnector = iowr(0xa7, GetConnector);
    pub const mode_getproperty = iowr(0xaa, GetProperty);
    pub const mode_addfb = iowr(0xae, FbCmd);
    pub const mode_create_dumb = iowr(0xb2, CreateDumb);
    pub const mode_map_dumb = iowr(0xb3, MapDumb);
    pub const mode_getplaneresources = iowr(0xb5, GetPlaneRes);
    pub const mode_getplane = iowr(0xb6, GetPlane);
    pub const mode_obj_getproperties = iowr(0xb9, ObjGetProperties);
    pub const mode_atomic = iowr(0xbc, Atomic);
    pub const mode_createpropblob = iowr(0xbd, CreateBlob);
};

pub const client_cap_universal_planes: u64 = 2;
pub const client_cap_atomic: u64 = 3;
/// Flags of an atomic commit.
pub const atomic_flip_event: u32 = 0x0001;
pub const atomic_nonblock: u32 = 0x0200;
pub const atomic_allow_modeset: u32 = 0x0400;
/// Object types, for looking up an object's properties.
pub const object_crtc: u32 = 0xcccccccc;
pub const object_connector: u32 = 0xc0c0c0c0;
pub const object_plane: u32 = 0xeeeeeeee;
/// The value of a plane's "type" property for the plane a CRTC scans out by default.
pub const plane_type_primary: u64 = 1;
/// A connector's `connection` when something is plugged into it.
pub const connected: u32 = 1;

/// What is read from the card when a flip has completed (DRM_EVENT_FLIP_COMPLETE).
pub const FlipEvent = extern struct {
    type: u32,
    length: u32,
    user_data: u64,
    tv_sec: u32,
    tv_usec: u32,
    sequence: u32,
    crtc_id: u32,
};
pub const event_flip_complete: u32 = 0x02;

const testing = std.testing;

test "the request numbers are the kernel's: read and write, type 'd', each its number and its structure's size" {
    try testing.expectEqual(@as(u32, 0xC04064A0), ioctl.mode_getresources);
    try testing.expectEqual(@as(u32, 0xC05064A7), ioctl.mode_getconnector);
    try testing.expectEqual(@as(u32, 0xC01464A6), ioctl.mode_getencoder);
    try testing.expectEqual(@as(u32, 0xC02064B2), ioctl.mode_create_dumb);
    try testing.expectEqual(@as(u32, 0xC01064B3), ioctl.mode_map_dumb);
    try testing.expectEqual(@as(u32, 0xC01C64AE), ioctl.mode_addfb);
    try testing.expectEqual(@as(u32, 0xC04064AA), ioctl.mode_getproperty);
    try testing.expectEqual(@as(u32, 0xC01064B5), ioctl.mode_getplaneresources);
    try testing.expectEqual(@as(u32, 0xC02064B6), ioctl.mode_getplane);
    try testing.expectEqual(@as(u32, 0xC02064B9), ioctl.mode_obj_getproperties);
    try testing.expectEqual(@as(u32, 0xC03864BC), ioctl.mode_atomic);
    try testing.expectEqual(@as(u32, 0xC01064BD), ioctl.mode_createpropblob);
    try testing.expectEqual(@as(u32, 0x4010640D), ioctl.set_client_cap);
}

test "the version request is sized for the machine's pointers: 36 bytes on the deck, 64 on a 64-bit host" {
    const want: u32 = if (@sizeOf(usize) == 4) 0xC0246400 else 0xC0406400;
    try testing.expectEqual(want, ioctl.version);
}

test "the structures are the sizes the kernel reads" {
    try testing.expectEqual(@as(usize, 64), @sizeOf(CardRes));
    try testing.expectEqual(@as(usize, 68), @sizeOf(ModeInfo));
    try testing.expectEqual(@as(usize, 80), @sizeOf(GetConnector));
    try testing.expectEqual(@as(usize, 32), @sizeOf(FlipEvent));
    try testing.expectEqual(@as(usize, 56), @sizeOf(Atomic));
}
