//! The machine tests of a deck's thread reading its own jog, its far end sending the
//! platter's replies (spec/controls.md, "How it is checked", On the emulator): a binary of
//! their own, far-machine's links and controls beside them in theirs, so that each stays
//! within a few times its budget. One line a file.
test {
    _ = @import("jog_far.zig");
    _ = @import("jog_test.zig");
}
