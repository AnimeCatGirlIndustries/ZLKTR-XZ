//! The XDJ-XZ's display: what makes a list of draw commands into a picture on its panel.
//! One line a part; the parts arrive from the panel inwards.
//!
//!   kms   the display's card: the panel's mode and the buffers it scans out
pub const kms = struct {
    pub const Card = @import("kms/Card.zig");
    pub const uapi = @import("kms/uapi.zig");
};

test {
    _ = kms.Card;
    _ = kms.uapi;
}
