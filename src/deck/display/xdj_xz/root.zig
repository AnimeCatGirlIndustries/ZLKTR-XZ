//! The XDJ-XZ's display: what makes a list of draw commands into a picture on its panel.
//! One line a part; the parts arrive from the panel inwards.
//!
//!   drm       what both cards are: found by a driver's name, a buffer handed from one to the other
//!   kms       the display's card: the panel's mode, the buffers it scans out, a flip and its event
//!   etnaviv   the graphics cores' card: buffers, a stream submitted for a fence
//!   vivante   the 3D core's command stream: a draw, a resolve, and the registers they load
pub const drm = @import("drm.zig");
pub const kms = struct {
    pub const Card = @import("kms/Card.zig");
    pub const uapi = @import("kms/uapi.zig");
};
pub const etnaviv = struct {
    pub const Gpu = @import("etnaviv/Gpu.zig");
    pub const uapi = @import("etnaviv/uapi.zig");
};
pub const vivante = struct {
    pub const Stream = @import("vivante/Stream.zig");
    pub const regs = @import("vivante/regs.zig");
};

test {
    _ = drm;
    _ = kms.Card;
    _ = kms.uapi;
    _ = etnaviv.Gpu;
    _ = etnaviv.uapi;
    _ = vivante.Stream;
}
