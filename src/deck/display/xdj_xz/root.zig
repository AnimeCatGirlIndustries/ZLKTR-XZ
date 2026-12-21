//! The XDJ-XZ's display: what makes a list of draw commands into a picture on its panel.
//! One line a part; the parts arrive from the panel inwards.
//!
//!   drm       what both cards are: found by a driver's name, a buffer handed from one to the other
//!   kms       the display's card: the panel's mode, the buffers it scans out, a flip and its event
//!   etnaviv   the graphics cores' card: buffers, a stream submitted for a fence
//!   vivante   the 3D core's command stream: a draw, a resolve, and the registers they load
//!   Painter   a frame's list as vertices and draws of that stream, over one texture
//!   Display   the whole: what an application opens, shows its first frame on and draws each frame with
//!   Backlight the panel's light: put out at the stop, lit at a start that finds it out
pub const Display = @import("Display.zig");
pub const Backlight = @import("Backlight.zig");
pub const Painter = @import("Painter.zig");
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
    _ = Display;
    _ = Backlight;
    _ = Painter;
    _ = drm;
    _ = kms.Card;
    _ = kms.uapi;
    _ = etnaviv.Gpu;
    _ = etnaviv.uapi;
    _ = vivante.Stream;
}
