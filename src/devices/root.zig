//! The unit's devices as its programs reach them: what the deck program opens, reads and
//! writes, and the planned maintenance program is to. It is made of zlktr-core, the kernel's
//! calls, the board's numbers and the configuration, and knows nothing of the deck program.
//! One line a part.
//!
//!   display   the display's card: found by its driver's name, the panel's mode, the buffers it
//!             scans out, a flip and its event
pub const display = struct {
    pub const drm = @import("display/drm.zig");
    pub const kms = struct {
        pub const Card = @import("display/kms/Card.zig");
        pub const uapi = @import("display/kms/uapi.zig");
    };
};

test {
    _ = display.drm;
    _ = display.kms.Card;
    _ = display.kms.uapi;
}
