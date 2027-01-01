//! A jog's lights as its frame carries them: the fields of its header that light something
//! (xz-linux, xz/docs/mculink/spec/jog.md, "The header"). `links/jog_display.zig` writes them
//! into the frame's bytes; the lights' value (`root.zig`) says what they are. The jog's own
//! standby (header byte 0 bit 7) is not a light and is not here.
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
    keys: Keys,
    /// The JogRing light (header byte 7 bit 0) and the Vinyl light (bit 1).
    ring: bool,
    vinyl: bool,
    /// Whether the header says the deck's SLIP (bit 2) at all: false sends the bit clear
    /// whatever the deck's SLIP is. The deck's SLIP itself is the frame's, which carries it
    /// in its body too.
    slip_said: bool,
    /// The flag the jog takes for its backlight's gate (bit 7): false forces the backlight
    /// off.
    gate: bool,
    levels: Levels,

    /// A jog lit: its ring, its Vinyl light and its backlight on, SLIP said, `keys` as given.
    pub fn lit(keys: Keys, levels: Levels) Jog {
        return .{ .keys = keys, .ring = true, .vinyl = true, .slip_said = true, .gate = true, .levels = levels };
    }

    /// A jog dark, for the stop: header byte 7 clear (the backlight's gate off, the ring and
    /// Vinyl lights off, SLIP not said) and the four key lights off. The levels stay as they are.
    pub fn dark(levels: Levels) Jog {
        return .{ .keys = .{}, .ring = false, .vinyl = false, .slip_said = false, .gate = false, .levels = levels };
    }
};
