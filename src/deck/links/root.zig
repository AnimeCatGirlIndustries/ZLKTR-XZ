//! The links to the control surface's microcontrollers, and what comes in over them. This
//! file is the map: one line a file. What a link is (its node, its lengths, its check) is
//! the board's (`board.links`); what each link reads and writes is
//! docs/components/deck/spec/links.md.
//!
//!   record      one read of a link's node: a reply, or the device's state
//!   Reader      the reading of a node: each read a record, and what is counted of them
//!   Link        a node owned: opened, read through its reader, closed; the erp controller's state call
//!   mixer_frame the mixer's frame, made from its fields
//!   Mixer       the mixer's frame as its driver last took it, and where it has the decks' channels
//!   hex         a recorded frame or reply written as hexadecimal, as its bytes
//!   jog_display what a jog's display is sent: the frame made from what it is to show, and the records' order
//!   control_map which bytes of which reply are which control, and the decoder that reads them
//!   touch       the touch controller's events as reports, and a report as a pixel of the panel
//!   TouchDevice the touch controller's input device owned: found by its name, read, closed
//!   pointer     a pointing device's events as reports, and the motion summed between the motions sent on
//!   PointerDevice a pointing device's event node owned: opened by its number, read, closed
//!   InputDevices the kernel's input devices one thread reads on its ring: found, opened, read, closed
pub const record = @import("record.zig");
pub const Reader = @import("Reader.zig");
pub const Link = @import("Link.zig");
pub const mixer_frame = @import("mixer_frame.zig");
pub const Mixer = @import("Mixer.zig");
pub const jog_display = @import("jog_display.zig");
pub const control_map = @import("control_map.zig");
pub const touch = @import("touch.zig");
pub const TouchDevice = @import("TouchDevice.zig");
pub const pointer = @import("pointer.zig");
pub const PointerDevice = @import("PointerDevice.zig");
pub const InputDevices = @import("InputDevices.zig");

test {
    _ = record;
    _ = Reader;
    _ = Link;
    _ = mixer_frame;
    _ = Mixer;
    _ = jog_display;
    _ = control_map;
    _ = touch;
    _ = TouchDevice;
    _ = pointer;
    _ = PointerDevice;
    _ = InputDevices;
}
