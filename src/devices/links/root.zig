//! The links to the control surface's microcontrollers, and what comes in over them: one line a file.
//! What a link is (its node, its lengths, its check) is the board's (`board.links`); what each
//! link reads and writes is docs/components/deck/spec/links.md.
//!
//!   record       one read of a link's node: a reply, or the device's state
//!   Reader       the reading of a node: each read a record, and what is counted of them
//!   Link         a node owned: opened, read through its reader, closed; the erp controller's
//!                state call
//!   mixer_frame  the mixer's frame, made from its fields
//!   hex          a recorded frame or reply written as hexadecimal, as its bytes
//!   jog_reply    a jog's reply: the one table of what its bytes say, its sample and its keys
//!   jog_display  what a jog's display is sent: the frame made from what it is to show, and the
//!                records' order
//!   control_map  which bytes of which reply are which control, and the decoder that reads them
//!   touch        the touch controller's events as reports, and a report as a pixel of the panel
//!   pointer      a pointing device's events as reports, and the motion summed between the
//!                motions sent on
//!   keyboard     a keyboard's events as its keys down, up and repeated, and which node is one
//!   event_node   an input device's event node owned: taken once it is open, read through its
//!                decoder
//!   InputDevices the kernel's input devices one thread reads on its ring: found, opened, read,
//!                closed
pub const record = @import("record.zig");
pub const Reader = @import("Reader.zig");
pub const Link = @import("Link.zig");
pub const mixer_frame = @import("mixer_frame.zig");
pub const hex = @import("hex.zig");
pub const jog_reply = @import("jog_reply.zig");
pub const jog_display = @import("jog_display.zig");
pub const control_map = @import("control_map.zig");
pub const touch = @import("touch.zig");
pub const pointer = @import("pointer.zig");
pub const keyboard = @import("keyboard.zig");
pub const event_node = @import("event_node.zig");
pub const InputDevices = @import("InputDevices.zig");

test {
    _ = record;
    _ = Reader;
    _ = Link;
    _ = mixer_frame;
    _ = hex;
    _ = jog_reply;
    _ = jog_display;
    _ = control_map;
    _ = touch;
    _ = pointer;
    _ = keyboard;
    _ = event_node;
    _ = InputDevices;
}
