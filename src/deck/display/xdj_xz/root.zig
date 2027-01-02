//! The XDJ-XZ's display: what makes a list of draw commands into a picture on its panel.
//! One line a part; the display's own card is `devices.display`.
//!
//!   etnaviv   the graphics cores' card: buffers, a stream submitted for a fence
//!   vivante   the 3D core's command stream: a draw, a resolve, and the registers they load
//!   Painter   a frame's list as vertices and draws of that stream, over one texture
//!   Display   the whole: what an application opens, shows its first frame on and draws each frame with
pub const Display = @import("Display.zig");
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
    _ = @import("Painter.zig");
    _ = etnaviv.Gpu;
    _ = etnaviv.uapi;
    _ = vivante.Stream;
}
