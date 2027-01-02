//! A jog's lights as its frame carries them: the fields of its header that light something
//! (xz-linux, xz/docs/mculink/spec/jog.md, "The header"). `links/jog_display.zig` writes them
//! into the frame's bytes; the deck's lights' value (src/deck/lights/root.zig) says what they are. With them, the
//! deck's SLIP, which the frame says in its header and in its body. The jog's own standby
//! (header byte 0 bit 7) is not a light and is not here.
const config = @import("config");

/// The PLAY, CUE, LOOP IN and LOOP OUT lights: header byte 6 bits 0 to 3.
pub const Keys = packed struct(u8) {
    play: bool = false,
    cue: bool = false,
    loop_in: bool = false,
    loop_out: bool = false,
    _: u4 = 0,
};

/// The three levels a jog takes, each in the header's own form.
pub const Levels = struct {
    /// The pads' and buttons' brightness less one: header byte 4, low half.
    buttons: u4 = config.lights.levels.jog_buttons_less_one,
    /// The display's brightness less one: header byte 5, high half.
    display: u4 = config.lights.levels.jog_display_less_one,
    /// The ring's brightness: header byte 5, low half.
    ring: u4 = config.lights.levels.jog_ring,
};

pub const Jog = struct {
    keys: Keys = .{},
    /// The deck's SLIP on, as its view last said it: header byte 7 bit 2, and in the frame's
    /// body (status byte 17 bit 3, byte 82 bit 0).
    slip: bool = false,
    levels: Levels = .{},
};
