//! The screen as data: what the deck program shows, as a list of draw commands made from
//! what it is given and from nothing else, so the same inputs are the same list every time.
//! No device and no thread is known here: a display draws the list (core's `draw` says what a
//! list is), and the draw thread gives this what it reads of the decks.
//! docs/components/deck/spec/screen.md.
//!
//! A machine's numbers reach it as one compile-time value, `Layout`, and every part is
//! reached through `Scene(layout)`'s namespace, none keeping a copy of the layout.
//!
//!   layout    a machine's numbers for its screen
//!   palette   the inks the screen draws in, by what each is for
//!   face      the face its text is set in
//!   screen    the whole frame: its list, the decks' view and the overlays over it, the blink
//!   decks     the decks' view: each deck's band, strip and lane
//!   overlay   each deck's brake and start overlay: its flank's block and its panel
//!   menu      the settings menu: its tabs and a tab's rows of text
//!   browser   the file browser: its buttons, the path, a page of rows
//!   pairing   the pairing code's box, the code large, CANCEL
//!   targets   every touch target's place, which the controller hit-tests
//!   cell      a cell's text and mark, as every panel draws them
//!   overlay_times  when a deck's panel is out, from the controller's two times
pub const Layout = @import("layout.zig").Layout;

/// The screen at `the_layout`: every part, each reaching the layout through this namespace.
pub fn Scene(comptime the_layout: Layout) type {
    return struct {
        pub const layout = the_layout;
        /// How many decks the layout's `Deck` has: two.
        pub const deck_count = std.enums.values(layout.Deck).len;
        pub const palette = @import("palette.zig");
        pub const face = @import("face.zig");
        pub const screen = @import("screen.zig").Of(@This());
        pub const decks = @import("decks.zig").Of(@This());
        pub const overlay = @import("overlay.zig").Of(@This());
        pub const menu = @import("menu.zig").Of(@This());
        pub const browser = @import("browser.zig").Of(@This());
        pub const pairing = @import("pairing.zig").Of(@This());
        pub const targets = @import("targets.zig").Of(@This());
        pub const overlay_times = @import("overlay_times.zig").Of(@This());
        pub const cell = @import("cell.zig").Of(@This());

        comptime {
            std.debug.assert(deck_count == 2 and @hasField(layout.Deck, "left") and @hasField(layout.Deck, "right"));
        }
    };
}

const std = @import("std");

/// The scene at the layout its tests are made at.
pub const TestScene = Scene(@import("layout.zig").for_tests);

test {
    _ = @import("layout.zig");
    _ = @import("palette.zig");
    _ = @import("face.zig");
    // each part's tests are in its instance, at the tests' layout
    std.testing.refAllDecls(TestScene.screen);
    std.testing.refAllDecls(TestScene.decks);
    std.testing.refAllDecls(TestScene.overlay);
    std.testing.refAllDecls(TestScene.menu);
    std.testing.refAllDecls(TestScene.browser);
    std.testing.refAllDecls(TestScene.pairing);
    std.testing.refAllDecls(TestScene.targets);
    std.testing.refAllDecls(TestScene.overlay_times);
    std.testing.refAllDecls(TestScene.cell);
}
