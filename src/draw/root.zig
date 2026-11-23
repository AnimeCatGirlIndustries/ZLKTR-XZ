//! Drawing, apart from any display: what an application asks to have drawn, as a list of
//! commands, and what a display is given to draw it from. An application fills a list; a
//! target's display, with its own 3D pipeline, draws it. Neither knows the other.
//!
//! This file is the map: one line a part, nothing else. The library imports the standard
//! library and zlktr-core and nothing of any program, makes no system call, takes no
//! memory after its values exist, and every call's work has a bound that is stated where
//! the call is. docs/components/deck/notes/ui-plan.md.
//!
//!   cmd     a draw command: a fill, a run of glyphs or a waveform, in an ink at a cover
//!   list    a frame's commands, in a store of a fixed size
pub const cmd = @import("cmd.zig");
pub const list = @import("list.zig");

pub const Cmd = cmd.Cmd;
pub const Ink = cmd.Ink;
pub const List = list.List;
pub const Op = cmd.Op;
pub const Rect = cmd.Rect;

test {
    _ = cmd;
    _ = list;
}
