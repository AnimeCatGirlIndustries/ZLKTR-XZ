//! The unit's devices as its programs reach them: what the deck program opens, reads and
//! writes, and the planned maintenance program is to. It is made of zlktr-core, the kernel's
//! calls, the board's numbers and the configuration, and has none of a deck's state or code.
//! One line a part.
//!
//!   display   the display's card: found by its driver's name, the panel's mode, the buffers it
//!             scans out, a flip and its event
//!   links     the links to the control surface's microcontrollers, and the kernel's input devices:
//!             each node read and written, and what its bytes say
//!   lights    what carries a light: the erp controller's state, a jog's frame, the key lights'
//!             lines, the panel's backlight
//!   screen    the screen both programs draw and hit-test: zlktr-core's scene at the panel's layout
pub const links = @import("links/root.zig");
pub const lights = @import("lights/root.zig");
pub const screen = @import("screen.zig");
pub const display = struct {
    pub const drm = @import("display/drm.zig");
    pub const kms = struct {
        pub const Card = @import("display/kms/Card.zig");
        pub const uapi = @import("display/kms/uapi.zig");
    };
};

test {
    _ = links;
    _ = screen;
    _ = lights;
    _ = display.drm;
    _ = display.kms.Card;
    _ = display.kms.uapi;
}
