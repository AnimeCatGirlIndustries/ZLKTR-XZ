//! What carries the unit's lights: one line a file. What each light shows is its
//! program's (the deck's: src/deck/lights/root.zig).
//!
//!   jog          a jog's lights as its frame's header carries them, and its deck's SLIP
//!   deck_block   a deck's light block in the erp controller's state: its layout, a colour's
//!                counts, and the block a deck's lights make
//!   Erp          the erp controller's state as its driver last took it: both decks' blocks
//!                and the mute's release, given through the driver's state call whenever it
//!                differs from the one last taken
//!   Lines        the twelve key lights on the SoC's own lines, through the kernel's LED class:
//!                the keys beside the display and the rotary selector's light, as a set
//!   Backlight    the panel's backlight, through the kernel
pub const jog = @import("jog.zig");
pub const deck_block = @import("deck_block.zig");
pub const Erp = @import("Erp.zig");
pub const Lines = @import("Lines.zig");
pub const Backlight = @import("Backlight.zig");

test {
    _ = jog;
    _ = deck_block;
    _ = Erp;
    _ = Lines;
    _ = Backlight;
}
