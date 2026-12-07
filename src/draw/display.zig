//! What a target's display is to an application: the type that draws a list on that
//! target's panel, with the target's own graphics pipeline. A target has one; the program
//! is built over it, and it is checked here when the program is built. There is no table
//! of functions: the type is the display.
//!
//! A display is given, once and before any frame, the face its glyphs are drawn from and
//! the colour of each ink. Then it is given a list a frame, with the frame's waveforms. It says of itself what it can
//! draw in a frame (`limits`, known when the program is built, so a list too large for it
//! is a build that fails) and, when a frame has reached the panel, when that was.
//! docs/components/deck/spec/screen.md, "The display's contract".
const std = @import("std");

/// What a display can draw in one frame: the most of each thing, which the program's list is
/// held to when it is built.
pub const Limits = struct {
    /// The most commands and the most placed glyphs a frame's list may hold.
    commands: u16,
    glyphs: u16,
    /// How many waveforms a frame may have.
    wave_sources: u8,
};

/// What became of a frame given to a display.
pub const Drawn = enum {
    /// It is on its way to the panel; `shown` says when it got there.
    queued,
    /// The frame before has not reached the panel yet: this one was not drawn.
    busy,
};

/// A frame reached the panel: when, on the monotonic clock in nanoseconds, and the panel's
/// count of refreshes then. Frames one count apart mean every refresh showed a new one.
pub const Shown = struct {
    at_ns: u64,
    count: u32,
};

/// Fails the build unless `D` is a display: it states its limits, and has the calls an
/// application makes of one.
pub fn check(comptime D: type) void {
    if (!@hasDecl(D, "limits") or @TypeOf(D.limits) != Limits) @compileError(@typeName(D) ++ " does not state its limits");
    inline for (.{ "open", "close", "show", "draw", "shown" }) |name| {
        if (!@hasDecl(D, name)) @compileError(@typeName(D) ++ " has no `" ++ name ++ "`");
    }
}

test "a type that states its limits and has a display's calls is one" {
    const Whole = struct {
        pub const limits: Limits = .{ .commands = 1, .glyphs = 1, .wave_sources = 1 };
        pub fn open() void {}
        pub fn close() void {}
        pub fn show() void {}
        pub fn draw() void {}
        pub fn shown() void {}
    };
    comptime check(Whole);
}
