//! The deck program's own numbers: what the machine is where only this program reads it,
//! and the choices this program makes. A number the supervisor reads too is the board's
//! (src/board/) and is read from there, never written again here. Each value says where it
//! is from; a choice says that it is one.
//!
//! It starts with what has moved from xzii and has a reader here, and grows as pieces move.

/// The program's beat to the supervisor (src/deck/app/lifecycle.zig).
pub const heartbeat = struct {
    /// A choice: the time between two beats. xzii's program beat every 60 frames of the
    /// panel (deck/config.zig:386, `heartbeat_frames`), which at the panel's 16.24 ms a
    /// frame is 974 ms; with no frame to count yet, the same to the second. The supervisor
    /// stops kicking the watchdog when the beat is 10 s old (src/supervisor/plan.zig,
    /// `heartbeat_limit_s`): ten beats may be missed before it does.
    pub const period_ms = 1000;
};

/// The panel: its pixels (the stock device tree's LDB-WVGA mode; xzii deck/board.zig:89-91).
pub const panel = struct {
    pub const width = 800;
    pub const height = 480;
};

/// Where things are on the screen, in the panel's pixels.
pub const screen = struct {
    /// The width of the column down each side of the screen (xzii deck/config.zig:399,
    /// `ui.flank_width`).
    pub const flank_width = 120;
    /// The height of the band at the top of each deck's half that names its track: three
    /// lines of text (xzii deck/config.zig:401, `ui.header_height`).
    pub const header_height = 56;
    /// The width of the strip along a deck's outer edge that shows the whole track (xzii
    /// deck/config.zig:402, `ui.overview_width`).
    pub const overview_width = 20;
    /// The height of the mark at the playhead's place on that strip (xzii
    /// deck/config.zig:404, `ui.marker_height`).
    pub const marker_height = 2;
    /// Pixels between a deck's lanes' area and what is beside it (xzii deck/config.zig:403,
    /// `ui.lane_margin`).
    pub const lane_margin = 2;
    /// The playhead's row, in pixels from the top of the lanes' area: three quarters down,
    /// so more of what is coming shows than of what has played, with time running up (xzii
    /// deck/ui/layout.zig, `playhead_row.default`).
    pub const playhead_row = 304;

    /// The brake and start overlay, a deck each, out from the deck's outer edge over its
    /// half (docs/components/deck/spec/screen.md, "The brake, start and lift panel"). Each a
    /// choice: its top, under the deck's band and clear of the playhead's line; its width,
    /// most of the deck's half; a row's height, which is a touch target's, a fingertip and
    /// more; and the space round and between its rows.
    pub const overlay_top = header_height + 4;
    pub const overlay_width = 264;
    pub const overlay_row = 40;
    pub const overlay_pad = 8;
    /// A choice: the flank block's space round its text, and between one time's two lines
    /// and the next's.
    pub const overlay_block_pad = 4;
    pub const overlay_block_gap = 8;

    /// The settings menu, between the side columns under the decks' bands
    /// (docs/components/deck/spec/screen.md, "The settings menu"). Each a choice: a tab's
    /// height, a touch target's as the overlay's cells are; a row's, a line of text and
    /// the space between; the space round its parts.
    pub const menu_tab = 40;
    pub const menu_row = 24;
    pub const menu_pad = 8;
    /// A choice: the characters a row's label has, its value the rest of the row: the longest
    /// label (TEMPERATURE, BOOT LOADER) and a space, which leaves a value 33 characters, the
    /// loader's version with its build.
    pub const menu_label_chars = 12;

    /// The pairing code's box, centred across both decks under their bands
    /// (docs/components/deck/spec/screen.md, "The pairing box"). Each a choice: its size;
    /// its CANCEL's width, its height a touch target's; how long the box stays saying why a
    /// code ended.
    pub const pairing_width = 480;
    pub const pairing_height = 224;
    pub const pairing_cancel_width = 160;
    pub const pairing_said_ms = 3_000;
    /// A choice: the code's figures, each this wide and tall, its strokes this wide, the
    /// space between two; the prompt's top and the figures' top from the box's, the space
    /// under the figures to the line of what is left, and the space between PAIRED and the
    /// name under it.
    pub const pairing_figure_width = 40;
    pub const pairing_figure_height = 64;
    pub const pairing_stroke = 8;
    pub const pairing_figure_gap = 16;
    pub const pairing_prompt_top = 12;
    pub const pairing_figures_top = 40;
    pub const pairing_left_gap = 16;
    pub const pairing_name_gap = 4;

    /// A choice: how dark the overlay is drawn while locked, but for the lock's toggle: the
    /// background's ink over it at this cover of 255.
    pub const overlay_dark = 176;

    /// A choice: the screen's one blink, on for this many of the panel's refreshes and off
    /// for as many: a quarter second each way at 60 a second. Counted in refreshes, so every
    /// edge falls on one and everything that blinks does so together (Colin, 2026-11-24:
    /// "blinking is never synced. Synced blinking to the panel").
    pub const blink_frames = 15;
};

/// The display's card, as the program asks the kernel for it.
pub const display = struct {
    /// The name of the kernel's driver of the card with the panel: a card is found by it,
    /// never by its number, since the graphics cores' card and the panel's register in no
    /// fixed order (the kernel's session, 2026-11-23, of the kernel `kernel.lock` names).
    pub const driver = "imx-drm";
    /// The name of the kernel's driver of the graphics cores' card (the same source).
    pub const gpu_driver = "etnaviv";
    /// The panel's backlight in the kernel's backlight class: its level, 0 dark (the kernel's
    /// tree, `pwm-backlight`).
    pub const backlight_path = "/sys/class/backlight/backlight/brightness";
    /// The level given back at a wake when none was read before the light was put out: the
    /// tree's default.
    pub const backlight_default: u16 = 89;
    /// Cards looked at for it: /dev/dri/card0 up (xzii deck/config.zig:378, `display.max_cards`).
    pub const max_cards = 8;
    /// What a card may list and still be read whole: the deck's has one connector, one CRTC
    /// and a handful of planes and modes (xzii deck/config.zig:379-382).
    pub const max_connectors = 16;
    pub const max_modes = 32;
    pub const max_planes = 32;
    pub const max_properties = 64;
    /// Bytes read from the card at once: room for several flips' events (xzii
    /// deck/config.zig:383, `display.event_bytes`).
    pub const event_bytes = 256;
    /// Frames' periods a frame is given to be shown before the draw thread's wait is
    /// counted as late, and how many such waits in a row are a display that has stopped:
    /// about two seconds (xzii deck/config.zig:375-376, `display.watchdog_frames` and
    /// `late_limit`).
    pub const watch_frames = 2;
    pub const late_limit = 64;
    /// A choice: how long the first frame's drawing may take before the display is taken to
    /// have failed (`FirstFrameNotDrawn`): the 3D core wakes for it.
    pub const first_frame_ms = 1000;
    /// A choice: the draw thread's stack. It holds a frame's list and what it read, a
    /// few kilobytes; the display's own storage is the thread's value, not its stack.
    pub const stack_bytes = 64 * 1024;
};

/// The touch controller as the program reads it (xzii deck/board.zig:102-109).
pub const touch = struct {
    /// The name of the kernel's input device for it, as /sys/class/input/<node>/device/name
    /// gives it: the kernel's tsc2007 driver's.
    pub const name = "TSC2007 Touchscreen";

    /// The line from the controller's raw 12-bit X and Y to the panel's pixels, on each
    /// axis `pixel = at_zero + per_raw * raw`. Raw X runs from high at the left to low at
    /// the right, raw Y from low at the top to high at the bottom.
    ///
    /// Our measurement, 2026-11-14, on one unit: the owner pressed the middle of five
    /// places on the screen whose pixels were known, and the raw values read for each were
    /// fitted; a fingertip on a place some tens of pixels wide, so good to about 8 pixels
    /// (the line misses the five by 4.0, 4.8, 7.8, 3.4 and 3.6 pixels across and by 0.5,
    /// 0.7, 3.2, 3.6 and 1.6 down).
    /// A fit with both raw axes in each pixel axis moves nothing by more than a pixel: no
    /// rotation or shear. Under our kernel the raw values for the same places are the same.
    /// The record is xzii's docs/components/bench/reference/touch-calibration-2026-11-14.json
    /// (`fit`).
    pub const x_at_zero: f32 = 799.3;
    pub const x_per_raw: f32 = -0.20062;
    pub const y_at_zero: f32 = -12.7;
    pub const y_per_raw: f32 = 0.12107;

    /// The greatest pressure the driver reports: the device tree's limit on the touch's
    /// resistance (`ti,max-rt` of the touch controller's node in xz-linux's tree), which
    /// the driver reports less the resistance it read. A report at it is taken for a reading
    /// with the plates already apart, not a press (links/touch.zig says how that is known,
    /// and that the unit has not shown it).
    pub const pressure_max: u16 = 3300;
};

/// A deck's audio: what one deck plays at once.
pub const deck = struct {
    /// A choice: a deck moving slower than one frame in this many output frames makes
    /// silence, its position still moving: a record held still, or all but, has nothing
    /// to say. Colin, 2026-11-22, of a speed of 0 (the sinc plan's S4): "we can tun this
    /// as some slow speed stuff wil be wanted, but silence and a certain thresh hold
    /// works. we can tune later." A first value, to tune by ear: at a thousandth of its
    /// speed even the top of the band, 20 kHz, comes out at 20 Hz, so nothing that could
    /// be heard is below it.
    pub const still_below = 1024;

    /// A choice: the commands a deck's ring holds (src/deck/engine/command.zig). xzii's
    /// (deck/config.zig:339, its deck threads' mailbox). A power of two. What sends a deck
    /// its commands sends a few a block at the most: the power controller answers every
    /// 2 ms, so a slider gives two tempos a block.
    pub const command_ring = 64;

    /// A choice: the commands a deck's thread takes in a turn; the rest wait a block.
    /// A turn's work has a bound, and four turns empty the ring.
    pub const commands_a_turn = 16;

    /// A deck's trace (src/deck/app/trace.zig): every jog reply and every block, pushed by
    /// the deck's thread and kept by the main thread, written to /run when asked.
    pub const trace = struct {
        /// A choice: the lines a deck's ring holds between two beats. A reply comes about a
        /// millisecond while the jog turns and a block every 2.9 ms: about 1,350 in a second's
        /// beat, with room to spare. A power of two.
        pub const ring = 2048;
        /// A choice: the lines of a deck's history the main thread keeps, the oldest replaced:
        /// about four seconds of a turning jog.
        pub const kept = 8192;
        /// The file whose being there asks for the traces, and where each deck's is written
        /// (`{s}` its name).
        pub const ask_path = "/run/deck-trace.ask";
        pub const path = "/run/{s}.trace";
        /// A choice: a deck's platter episodes waiting for the beat. A few a second come at
        /// most, and the beat takes them every second. A power of two.
        pub const episodes = 16;
    };

    /// A choice: the greatest tempo either way, in parts a million of the track's own
    /// speed. A tempo is held to it before it is made a step, so that arithmetic has a
    /// bound whatever was sent; at it a deck is stopped, or at twice its speed. The TEMPO
    /// slider asks a tenth of it (xzii deck/config.zig:413, `tempo_range`, the stock
    /// unit's range).
    pub const tempo_limit_ppm = 1_000_000;

    /// The jog wheel as a record: how its count becomes frames (src/deck/engine/deck.zig).
    pub const jog = struct {
        /// The count's steps in one turn of the platter: the stock application's engine
        /// constant (spec/controls.md, "The jog's reply"), to be checked by ten turns of a
        /// marked platter at the sitting.
        pub const counts_a_turn = 6_480;

        /// The counts the jog's period spans: stock's, and the sitting's log of 2026-11-23
        /// (2.006 and 1.999 counts a period).
        pub const counts_a_period = 2;

        /// The jog's period's tick, in picoseconds: 1.92 us, stock's.
        pub const period_tick_ps = 1_920_000;

        /// The longest the platter's next count is waited for before its speed falls, in
        /// milliseconds: the next is due one reply's interval after the last that moved it,
        /// held to this (spec/controls.md, "What it answers"). Stock's player waits this
        /// long whatever the replies' cadence; ours waits only that cadence, and this bounds
        /// the wait after a reply that came late.
        pub const cadence_most_ms = 10;

        /// Under this the platter is still: 0.05 of the record's speed, in parts a million
        /// (stock's player). It decides when the platter is still; it never moves an anchor.
        pub const still_ppm = 50_000;

        /// The replies the tracker keeps, what a time between replies is answered from: 8
        /// (spec/controls.md, "What it keeps").
        pub const recent = 8;

        /// A choice: the records of the jog's link a deck's turn reads at most, never
        /// waiting: about three come a block.
        pub const records_a_turn = 16;

        /// A choice: how often a deck's thread tries its jog's node again while it is not
        /// there, in milliseconds (spec/deck.md, "The deck's thread's turn").
        pub const reopen_ms = 1_000;

        /// A choice: how far behind the turn's wake the platter is read, in milliseconds,
        /// so that the time nearly always falls between two replies, about 1 ms apart while
        /// it moves (spec/controls.md, "The look-back"). Set at the sitting from the deck's
        /// count of times it fell past the newest reply.
        pub const look_back_ms = 2;

        /// A choice: how long the touch must be off before a hold lets go, in milliseconds:
        /// the least that outlasts the switch's flicker under a scratching hand, set at the
        /// sitting (N25's value meanwhile; spec/controls.md, "The release time").
        pub const release_ms = 25;

        /// A choice: the hand's speed, in parts a million of the record's speed (D119's
        /// threshold): on a running motor an untouched movement faster than it, or turned
        /// round, is a hand, and slower and one way is the rim. Set at the sitting.
        pub const hand_speed_ppm = 250_000;

        /// A choice: a hand catching a spin, as against the jog's own friction: more than
        /// this share of its speed lost within the window, in parts a million, or turned
        /// round. First values, set from the coast measured at the sitting.
        pub const grab_drop_ppm = 250_000;
        pub const grab_window_ms = 20;

        /// A choice: the held platter's correction takes its error over this many
        /// milliseconds of frames, held either way to the greater of the floor (a share of
        /// the record's speed) and a share of the platter's speed, both in parts a million;
        /// within one count's frames it is 0 (spec/deck.md, "The platter held").
        pub const correction_ms = 50;
        pub const correction_floor_ppm = 30_000;
        pub const correction_share_ppm = 150_000;

        /// A choice: the hold's band, in counts: while the count stays within it of the
        /// follow point a resting hand is not heard. The creep under a resting hand was 20
        /// to 45 counts back and forth in a second (jog-review.md); set at the sitting to the
        /// least that keeps a minute's resting hand silent.
        pub const hold_band = 24;

        /// A choice: a held platter has come to rest when its speed is still and its count
        /// has stood this long, in milliseconds. A slow
        /// deliberate move, a count every few milliseconds one way, never rests, and is
        /// followed exactly (spec/controls.md, "Still, and the band").
        pub const rest_after_ms = 10;

        /// The frames one turn of a held platter moves the track, as a record at 33 1/3
        /// turns a minute: 1.8 s of audio a turn at the arena's rate. Colin, 2026-11-23:
        /// "this should be a setting, but 33.3 for now".
        pub const turn_frames = arena.rate * 9 / 5;

        /// A choice: how much the rim, turned, nudges the deck's speed: a turn a second
        /// bends it by this many parts a million of its speed. A first value, to tune by ear.
        pub const nudge_ppm_a_turn_a_second = 250_000;

        /// The most a nudge bends the speed either way, in parts a million: Colin,
        /// 2026-11-23, "nudge is within a few percent"; 4% a first value.
        pub const nudge_most_ppm = 40_000;

        /// A choice: the frames one turn moves the track with SHIFT held, scrubbing: 30 s
        /// a turn. A first value, to tune by hand.
        pub const scrub_turn_frames = arena.rate * 30;
    };
};

/// The control surface as the controller reads it (src/deck/control/).
pub const control = struct {
    /// The lift ramp until a hand sets one: a speed of one regained in a tenth of a second,
    /// lifting the hand off a playing deck (D118). A choice, set by ear at the sitting, until
    /// Colin sets his own (D112: "set once to preference"; spec/controls.md, the numbers).
    pub const lift_default_ms = 100;

    /// One TEMPO slider's readings: at its bottom stop, at rest in its centre, at its top
    /// stop. A slider's reading is larger towards the top (src/deck/links/control_map.zig).
    pub const Slider = struct { bottom: u16, centre: u16, top: u16 };

    /// Each deck's slider, the left then the right. xzii's (deck/board.zig:114), measured
    /// on one unit: the extremes seen in two sweeps of each that the owner confirmed, and
    /// the middle of the readings taken at rest in the centre (left 8,062 to 8,199; right
    /// 7,644 and 7,711). Another unit's will differ; the sitting's take of each slider
    /// (docs/components/deck/notes/controls-plan.md) reads this unit's again.
    pub const sliders = [_]Slider{
        .{ .bottom = 17, .centre = 8130, .top = 16354 },
        .{ .bottom = 15, .centre = 7678, .top = 16337 },
    };

    /// A choice: readings either side of a slider's centre that are all the track's own
    /// speed. The slider's detent, wide enough for the spread its readings have at rest
    /// (the left's ran over 137). xzii's (deck/config.zig:412, `tempo_hold`).
    pub const tempo_hold = 96;

    /// A choice: how far a slider moves a deck's speed each side, in parts a million: a
    /// tenth. xzii's (deck/config.zig:413, `tempo_range`), the stock unit's middle setting.
    pub const tempo_range_ppm = 100_000;

    /// How long after SHIFT is let go a knob or the jog still takes its shifted meaning, in
    /// milliseconds: a hand leaving SHIFT a moment before the knob does not set what the
    /// knob sets unshifted. Colin, 2026-11-23: "allow a 0.5 sec cool down on shift +
    /// pot/encoder controls".
    pub const shift_cool_down_ms = 500;

    /// VINYL SPEED ADJUST's reading at the far stop from 0: about 0x3ff, 10 bits, turned
    /// slowly to each stop and back at the sitting of 2026-11-23. A reading above it is
    /// taken as it.
    pub const vinyl_top = 1023;

    /// The longest brake or start VINYL SPEED ADJUST sets, at its top, in milliseconds; 0
    /// at its other stop is no time, a cut. Colin, 2026-11-23: "0-5".
    pub const vinyl_most_ms = 5_000;

    /// A choice: VINYL SPEED ADJUST's readings either side of its last change that are not a
    /// change, of its 1,023: a raw wobble at rest neither keeps the overlay up nor moves a
    /// value (spec/controls.md, "The overlay"; it replaces N16).
    pub const knob_dead_band = 8;

    /// A choice: the controls thread's tick, in milliseconds: how often it looks at the
    /// decks' reports, sends again what a ring had no room for, ends a SHIFT's cool-down,
    /// and tries a link whose node went. Nothing a player does waits on it but the jog's
    /// going back from a scrub when SHIFT's cool-down ends: a control's change wakes the
    /// thread.
    pub const tick_ms = 10;

    /// A choice: the events a deck's ring had no room for that the controls thread keeps,
    /// each deck, to send again in order. A full ring is a deck's thread that has not turned
    /// for at least four of its turns' worth (`deck.command_ring` over
    /// `deck.commands_a_turn`); a hand makes at most a few presses in that time. One past
    /// these is dropped and counted.
    pub const owed_events = 16;

    /// The overlay's time presets, each a brake and a start in milliseconds. Colin,
    /// 2026-11-24: "time should have some defaults like immediate, turnable, power of/slow
    /// on". Each sets both, and the values are the screen's session's proposal (its OQ6):
    /// TURNTABLE a direct-drive deck's start to 33 1/3; to tune by ear.
    pub const BrakePreset = struct { brake_ms: u16, start_ms: u16 };
    pub const brake_presets = struct {
        pub const immediate: BrakePreset = .{ .brake_ms = 0, .start_ms = 0 };
        pub const turntable: BrakePreset = .{ .brake_ms = 700, .start_ms = 700 };
        pub const power: BrakePreset = .{ .brake_ms = 4_000, .start_ms = 2_000 };
    };

    /// A choice: how often the controls thread looks for the touch screen's input device
    /// while it is not open, in milliseconds: finding it reads the names of the kernel's
    /// input devices, too much to do at every tick.
    pub const touch_seek_ms = 1_000;

    /// A choice: the held reports a touch's press takes its place from, their median: three,
    /// so that one report of a half-read place is outvoted. The tsc2007 driver reports a held
    /// finger every few milliseconds, so the press waits about that long (control/step.zig,
    /// `Press`).
    pub const touch_settle = 3;

    /// A choice: how long after a touch's first report its press is made when its reports have
    /// not made it, in milliseconds: a finger held still gives one report. Under the time a
    /// hand notices, about three of the driver's reports.
    pub const touch_settle_ms = 30;

    /// A choice: records taken from one link at one wake, so that a link that will not
    /// stop talking does not keep the others from being read. A polled link gives one a
    /// change at most every 2 ms.
    pub const records_a_wake = 16;

    /// A choice: how long the controls thread waits at its stop for the ring to give back the
    /// polls it holds on the links' nodes and the touch screen's device, in milliseconds. Each
    /// is given back at once when nothing holds it; a poll not given back is said and left.
    pub const let_go_within_ms = 200;

    /// How long the brake and start overlay stays up after its last adjustment, a knob's
    /// turn or a touch on it, in milliseconds (Colin, 2026-11-24: "1.5 seconds should be
    /// enough, and maybe a setting"); and, a choice, how long it takes to pop out of its
    /// deck or back in (docs/components/deck/spec/screen.md, "The brake, start and lift panel").
    pub const overlay_hide_ms = 1_500;
    pub const overlay_pop_ms = 150;

    /// Frames written to each jog's display a tick, at most, each when the jog's node says
    /// the last has gone out: four in 10 ms, the stock program's pace, a record of its
    /// round every 2.5 ms (xzii's load capture, docs/components/deck/notes/jog-display-plan.md).
    pub const jog_frames_a_tick = 4;

    /// The jog's PLAY, CUE and LOOP IN lights' blinks, each the time a light stays on and
    /// then off: the stock program's, read from a jog's byte 6 against its display's
    /// transport in two captures (docs/components/deck/spec/links.md, "The patterns";
    /// candidate, each state seen once or twice, the lights themselves never looked at).
    pub const lights = struct {
        /// PLAY on a deck stopped at its cue: 0.5 s on, 0.5 s off.
        pub const play_at_cue_ms = 500;
        /// PLAY on a deck stopped elsewhere: 1 Hz.
        pub const play_stopped_ms = 500;
        /// CUE on a deck stopped elsewhere: 2 Hz.
        pub const cue_stopped_ms = 250;
        /// LOOP IN while a track loads, and after a cue is set or returned to: about 0.3 s.
        pub const loop_in_ms = 300;
        /// How long LOOP IN blinks after a cue is set or returned to: about 1.5 s.
        pub const marked_for_ms = 1500;
    };

    /// The controls thread's stack: its ring's completions and a link's reply at a time.
    /// A choice, with room to spare over what it uses.
    pub const stack_bytes = 64 * 1024;

    /// A choice: the entries of the controls thread's io_uring, a power of two: room for every
    /// poll and its taking back at once, with the wake, the tick and the stop's limit (checked
    /// where the thread counts its polls).
    pub const ring_entries = 32;
};

/// The deck's audio out.
pub const audio = struct {
    /// A choice: the frames of a block, which is what a deck makes and writes at a time:
    /// 2.9 ms. xzii's (deck/config.zig:15, `release_block_frames`), which the unit took on
    /// both links with no underrun (xzii docs/components/deck/spec/audio.md, Gaps); the
    /// kernel's card takes any period from 8 frames.
    pub const block_frames = 128;

    /// The id of the sound card the decks play through, as the kernel names it
    /// (/sys/class/sound/card<n>/id): the card is found by it and never by its number
    /// (xz-linux xz/docs/audio/spec/README.md, "The card").
    pub const card = "ALPHATHETAD810";

    /// The blocks a deck's device holds, its periods a buffer: 256 frames, 5.8 ms between
    /// a block written and heard at the most. Colin, 2026-11-23: "2 was was thought to be
    /// adequate, I agree. Let make sure this works, and we can adjust." The card takes two
    /// or more, and the stock software runs two. Not yet shown to hold on the unit under
    /// this program: xzii's two held for minutes with four lanes and underran with eight
    /// (docs/components/deck/notes/deck-thread-plan.md, DQ3 and DM3).
    pub const periods = 2;

    /// A choice: the blocks a deck fades over when the program is told to stop, 100 ms:
    /// the one fade there is. xzii's (deck/runtime/DeckThread.zig:235 there).
    pub const fade_blocks = 35;

    /// A choice: how long a deck's thread waits, with a stream the card's driver has
    /// suspended, before it prepares the device again, in milliseconds. The driver
    /// suspends a stream that ended no period for eight of them, 23 ms: a link whose
    /// clock is away, and on the emulator a machine that stood still as long, which is
    /// over by the time the thread runs again. So the wait is short: about the driver's
    /// own. xzii waited a second, and played again within half a second of a clock's
    /// return on the unit (its audio spec); a first value.
    pub const retry_ms = 20;

    /// A choice: what a deck's turn may take, from its thread's wake to its report
    /// published, in microseconds: a turn over it is counted. Both decks' turns fall in
    /// one period of 2,902 us on one core, so two at this are 2,000 us and leave 900 for
    /// their wakes. A first value: nothing of this program's is timed on the unit yet
    /// (docs/components/deck/notes/deck-thread-plan.md, The budget and DM1).
    pub const turn_budget_us = 1000;

    /// A deck thread's stack: xzii's (deck/config.zig:348 there). A block's working
    /// memory is 28 KiB of it (src/deck/engine/block.zig); the rest is to be held against
    /// the high-water mark measured on the unit.
    pub const stack_bytes = 256 * 1024;
};

/// The audio arena, the deck's cache of audio (src/deck/arena/).
pub const arena = struct {
    /// The rate of every frame it holds, in hertz: the output's. The links to the mixer
    /// carry 44,100 Hz and nothing else (xz-linux xz/docs/audio/spec/README.md, "The
    /// card"), and a file at another rate is converted to it once, as it is loaded (Colin,
    /// 2026-11-22; docs/components/deck/notes/sinc-plan.md, S7).
    pub const rate = 44_100;

    /// The rates of the files it takes, in hertz: the sinc plan's four (its C1), and MPEG's
    /// lower ones, 32,000 and those of MPEG-2 and 2.5, which an MP3 may be at. Each is
    /// converted to `rate` by the same arithmetic, under the kernel's narrowing; a file at
    /// any other rate is refused at its load, by name.
    pub const file_rates = [_]u32{ 44_100, 48_000, 88_200, 96_000, 32_000, 24_000, 22_050, 16_000, 12_000, 11_025, 8_000 };

    /// Its memory, in bytes: xzii's (deck/config.zig:353, `stream.arena_bytes`), half the
    /// unit's 1 GB (xzii docs/components/deck/spec/board.md:75,79). A first value: xzii's
    /// storage spec names it a guess, measured against one stick.
    pub const bytes = 512 * 1024 * 1024;

    /// A choice: frames in a page. A power of two, so a frame's page is a shift; 93 ms of
    /// audio; at the page's 6 bytes a frame 24,576 bytes, which is xzii's page
    /// (deck/config.zig:354, `stream.page_bytes`).
    pub const page_frames = 4096;

    /// The longest track, in frames at the arena's 44,100 Hz: an hour (xzii
    /// deck/config.zig:355, `stream.max_track_frames`). A longer one is refused at its load.
    pub const max_track_frames = 60 * 60 * rate;

    /// A choice, the loader's: the most pages being filled at once
    /// (docs/components/deck/notes/files-plan.md: one fill a volume for two drives and a
    /// peer, and one whose bytes have landed). A first value.
    pub const filling = 4;
};

/// The disk thread's helper, which makes the calls the kernel gives a ring no request for:
/// a drive mounted and unmounted (src/deck/disk/Mounter.zig).
pub const disk = struct {
    /// A choice: how long an unmount is asked again while the kernel answers that the drive
    /// is busy. The kernel lets go of a file closed through a ring a moment after the
    /// close's completion: on the emulator's machine an unmount straight after was refused
    /// once in about 25, and twelve measured after it were each made at the first try, in
    /// 7 to 52 ms a call (docs/components/deck/notes/files-plan.md, V9); thirteen more, in
    /// the drive area's runs on a loaded host, were each made at the first try. Rare, and not
    /// gone: the retry stays, and says when it was needed. How long the kernel can take is
    /// not known: a first value, well over anything seen.
    pub const unmount_within_ms = 1000;

    /// A choice: how often it is asked again in that time.
    pub const unmount_again_ms = 5;

    /// A choice: the helper's stack. It holds a path or two and the kernel's list of mounts.
    pub const helper_stack_bytes = 64 * 1024;

    /// The disk thread's stack (xzii deck/config.zig, `stream.disk_stack_bytes`).
    pub const stack_bytes = 256 * 1024;

    /// A choice: how often the thread looks again at what is owed while something is: a
    /// request the helper had no room for, a drive waiting for its files to be closed,
    /// its stop. xzii's look at the playheads was as often (`stream.observe_ms`).
    pub const tick_ms = 20;

    /// How long the thread's stop may take to let its drives go: xzii gave a stick four
    /// seconds, an estimate (its docs/components/deck/notes/stick-plan.md).
    pub const stop_within_ms = 4000;

    /// A choice: requests that may wait for the thread on its ring (disk/request.zig). A
    /// deck asks one thing at a time, and the thread takes every one that waits at each turn.
    pub const requests = 8;

    /// The thread's ring: what is queued on it at once, the ops in flight and their givings
    /// up and the thread's own requests (threads/Disk.zig holds it to that). A ring's size
    /// is a power of two.
    pub const ring_entries = 32;
};

/// The files the disk thread has in hand (src/deck/files/, src/deck/threads/Disk.zig).
pub const files = struct {
    /// A choice: ops in flight at once, of every volume. A first value
    /// (docs/components/deck/notes/files-plan.md, Its numbers).
    pub const in_flight = 8;

    /// A drive's ops in flight at once. A stick takes one request at a time (measured on
    /// the unit, one stick: xzii docs/components/deck/spec/storage.md, Limits and budgets).
    pub const drive_in_flight = 1;

    /// A choice: a peer's requests in flight at once, and its files held open: one load
    /// at a time reads one file, a read and a listing at most (the files plan's first value
    /// for a peer was one; a round trip is its cost, so a few more are allowed).
    pub const peer_in_flight = 4;
    pub const peer_files = 4;

    /// A choice: files held open at once: a lane's each, a directory, a first sector's
    /// node a socket.
    pub const open = 8;
};

/// What is drawn of a track's audio (src/deck/waveform/).
pub const waveform = struct {
    /// Rows of a lane's detail window, each a hundredth of a second: the screen's lane shows
    /// about 120 rows behind the playhead and 304 ahead of it, and the window moves when
    /// the playhead leaves its middle half, so a quarter of it, 256 rows, is the least
    /// either side; with room for a frame and a jump (the screen's session, 2026-11-23).
    /// About ten seconds; 4 KiB of columns a lane.
    pub const detail_rows = 1024;
};

/// The loader: a track read from a drive into the arena (src/deck/disk/Loader.zig).
pub const load = struct {
    /// The most of a file's frames one page needs: a page at the highest rate taken, with
    /// the conversion's reach either side (a test of the loader's holds it to that).
    pub const source_frames = 9 * 1024;

    /// The load region: a window of a file's bytes, read ahead of the decoder, one load at
    /// a time (Colin, 2026-11-23: "I would rather a window if that's feasible", and one
    /// load at a time). A choice: room for sixteen reads, and for a header whose chunks
    /// before the audio (a picture in its metadata) are a few MiB.
    pub const window_bytes = 4 * 1024 * 1024;

    /// A choice: bytes of a file asked for in one read. Two of the kernel's 128 KiB
    /// read-aheads, so a read is a few of a stick's requests of at most 120 kB (measured
    /// on the unit, one stick: xzii's storage spec), and the first pages are made from the
    /// first read, about 27 ms of a stick read at 9.6 MB a second (measured on the unit,
    /// 2026-11-23: docs/components/deck/notes/files-plan.md, The numbers).
    pub const read_bytes = 256 * 1024;

    /// A choice: the most bytes still to be used that the window moves to its start to make
    /// room for reads. It moves only once what is left to use is this little, so a byte is
    /// moved once at most and a move is short, while what is read ahead stays between this
    /// and the whole window. More than the most a page or a frame needs whole (a 96,000 Hz
    /// 24-bit page's frames are 53 KiB), so a page that waits for bytes never holds the move
    /// up; and less than the window by a read. Before, the window moved whenever a read did not
    /// fit: a file made slower than it is read kept the window full and moved about 4 MB for
    /// each page's 50 KB, 52 s of a 240 s 96,000 Hz track's 89 s load (measured on the unit,
    /// 2026-11-24, main 13a48c3).
    pub const window_move_most = 2 * read_bytes;

    /// A choice: how long a turn of the disk thread may spend making pages and the rows a
    /// moved window gained before it looks at its ring again. It is looked at between a
    /// page's blocks of 128 frames, its decoded frames and the rows' pages, so a turn runs
    /// past it by one of those at most: a 96,000 Hz page took about 10 ms on the unit, a
    /// thirty-second of that a block.
    pub const turn_budget_us = 5_000;

    /// A choice: pages resident from a track's start before it is said to be ready: two
    /// seconds, which was xzii's window at a point (its `stream.point_frames`).
    pub const ready_pages = 22;

    /// A choice: a streamed track's pages kept from the deck's cue point, so CUE finds them
    /// resident wherever the playhead has gone: half a minute.
    pub const stream_cue_pages = 323;

    /// A choice: a streamed track's pages kept behind the deck's playhead, for a scratch or a
    /// jump back: a minute. The rest of the lane's share, less the head, is ahead of it.
    pub const stream_behind_pages = 646;

    /// A choice: how far the playhead's window moves before a refill makes the pages it
    /// gained: two minutes, so a track playing through is refilled every two minutes, each
    /// refill reading two minutes of the file.
    pub const stream_refill_pages = 1_292;

    /// A choice: reads of a file that may fail one after another before nothing more of it
    /// is read.
    pub const read_tries = 3;

    /// A read's deadline on a drive: over the longest a stick was seen to stall after a
    /// write (5.9 s; xzii's storage spec). A first value.
    pub const read_within_ms = 10_000;

    /// A choice: a directory's entries listed at once, to find a file in or to browse: a
    /// buffer's worth, about a hundred and fifty entries of a short name each, and the
    /// rest in as many more lists as it takes.
    pub const listing_bytes = 16 * 1024;

    /// The most bytes of a picture embedded in a file that are passed to the jog: a lane's
    /// slot. xzii's figure; the largest a stock unit was seen to send was 17,958 bytes (the
    /// jog display plan's JD6).
    pub const artwork_most = 32 * 1024;
};

/// The server's file navigator (src/deck/disk/browser.zig).
pub const browser = struct {
    /// Choices for the first file navigator: one bounded page, scanned a message at a
    /// time. More entries are reached through NEXT and PREVIOUS, never discarded.
    pub const entries = 32;
    /// A volume-relative path, including nested directories. Names retain Files' limit.
    pub const path_bytes = 4096;
};

/// A DJ's settings kept on a drive's `deck.conf` (src/deck/disk/preferences.zig).
pub const preferences = struct {
    /// How long after the last change a hand made the settings are written (Colin, OQ3:
    /// "synced to user preferences on drive. after ~5 seconds").
    pub const write_after_ms = 5000;

    /// An op's deadline in a write: a drive read's, which is over the longest a stick was
    /// seen to stall after a write.
    pub const op_within_ms = load.read_within_ms;

    /// How long the stop waits for a write of what is owed before its drives are let go
    /// without it: the thread's stop less what an unmount may take, so the drives are still
    /// let go within the stop. A write cut short leaves the file as it was.
    pub const at_stop_within_ms = disk.stop_within_ms - disk.unmount_within_ms;

    comptime {
        if (at_stop_within_ms <= 0) @compileError("the stop leaves no time for the settings' write");
    }
};

/// The deck's own 9P server (src/deck/net/, src/deck/threads/Net.zig;
/// docs/components/deck/notes/peer-plan.md).
pub const net = struct {
    /// 9P's registered port, which a controller serves on (zlktr-core's tree.md). The deck
    /// program runs as root under the supervisor, so it may bind it (the coordinator,
    /// 2026-11-24).
    pub const port = 564;

    /// Where the supervisor records the unit's identity at the start, which the deck's uid
    /// is made from (src/supervisor/plan.zig, its `identity.record`).
    pub const identity_record = "/run/deck.identity";

    /// A choice: connections served at once: a desktop and another deck (the peer plan's
    /// PQ4; xzii's streaming plan had 4).
    pub const connections = 2;

    /// A choice: session keys kept, by the client's uid, in memory only (Colin,
    /// 2026-11-23); a new one gives up the oldest (PQ4).
    pub const keys = 4;

    /// The message size the deck offers: a page of the arena and its header with room to
    /// spare (xzii's streaming plan). Core asks 1 MiB and takes no less than 32 KiB.
    pub const msize = 64 * 1024;

    /// A choice: fids one connection may hold, the auth fid included.
    pub const fids = 16;

    /// The name the deck gives of itself, the same on every unit until there is a way to
    /// set one (the peer plan's PQ2, the coordinator's word, 2026-11-24).
    pub const name = "DECK";

    /// A choice: how often the thread looks at a code shown, to say when its minute is out.
    pub const tick_ms = 100;

    /// A choice: how often the thread looks at the address it sends to the mDNS group from:
    /// a lease that arrives, or changes, is announced within it.
    pub const address_every_ms = 2000;

    /// A choice: the IPv4 interface-address rows inspected when finding the multicast
    /// source. A full buffer is refused, since it may hide an ambiguous second match.
    pub const interfaces_most = 16;

    /// A choice: how often the deck asks the link for the service, after its first two
    /// questions, in seconds. RFC 6762 doubles the gap to an hour; a minute keeps a desktop
    /// that missed an announcement from waiting long.
    pub const browse_every_s = 60;

    /// A choice: devices kept from their announcements.
    pub const peers = 8;

    /// A choice: connections waiting to be accepted.
    pub const backlog = 4;

    /// A choice: how long after a peer could not be reached, or went, it is tried again.
    pub const reconnect_ms = 5000;

    /// A choice: how long a peer's connect and its session's opening may take together
    /// before the peer is given up and tried again later. On the unit over Wi-Fi the two
    /// took 14 ms and 65 ms (zlktr-core's docs/ninep-plan.md, Readings); without it a peer
    /// that takes the connection and says nothing is being reached for ever.
    pub const open_within_ms = 5000;

    /// A choice: how long the stop waits for what is in flight on its sockets to end, once
    /// each is shut down. A shutdown ends a queued accept or receive at once.
    pub const stop_within_ms = 500;

    /// A choice: the thread's stack. Core's machine answers on it, pairing's arithmetic
    /// included. The old by-value mDNS decode overran 64 KiB here. MC4 places the
    /// message table in Discovery; the established thread budget is retained.
    pub const stack_bytes = 256 * 1024;
};

/// The owner of the machine's state (src/deck/machine/; docs/components/deck/spec/machine.md).
/// Every decision there follows a state a part says, never a time: the owner's rule, the
/// program unmutes as soon as its audio is running and silent.
pub const machine = struct {
    /// A choice: how long after the start, or the stop, a part not yet ready is said once in
    /// the log, in milliseconds. It is a report: the part is still waited for.
    pub const say_waiting_after_ms = 1_000;

    /// A choice: how often the utility plan's program reads `/run/deck.machine`, in
    /// milliseconds: a hold written there takes effect within this.
    pub const selection_read_ms = 500;

    /// The file the utility plan's program reads its hold from (machine.md, its file in the utility plan).
    pub const selection_path = "/run/deck.machine";
};
