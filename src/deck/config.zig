//! The deck program's own numbers: what the machine is where only this program and the unit's
//! devices it is made with (src/devices/) read it, and the choices this program makes. A number the supervisor reads too is the board's
//! (src/board/) and is read from there, never written again here. Each value says where it
//! is from; a choice says that it is one.

const core = @import("zlktr_core");

/// The program's beat to the supervisor (src/deck/app/lifecycle.zig).
pub const heartbeat = struct {
    /// A choice: the time between two beats, a second, counted on the clock. The supervisor
    /// stops kicking the watchdog when the beat is 10 s old (src/supervisor/plan.zig,
    /// `heartbeat_limit_s`): ten beats may be missed before it does.
    pub const period_ms = 1000;
    /// A choice: how many of the draw thread's reads that met a write are said in one line
    /// of the log. A read meets a write now and then by design (a deck's report is written
    /// every turn and read every frame; the last frame's value is drawn): measured on the
    /// unit, one every 10 to 90 s, which alone is no line. A fault that misses every frame
    /// is said within about two seconds: 64 frames, then the beat.
    pub const draw_missed_said = 64;
    /// A choice, in microseconds: how far the mean time of a part of a frame is from the one
    /// the log last said when it is said again (`Display.Times`). A period is 16.24 ms: a
    /// sixteenth of it or more is a frame that changed, and less is no line.
    pub const draw_mean_moved_us = 1000;
    /// A choice: how many frames after the last line a moved mean is said at the soonest, ten
    /// seconds of them at 60 a second: one that swings, as a track comes in, is not a line a
    /// beat.
    pub const draw_mean_apart_frames = 600;
    /// Where the outputs' and the screen's counts are written at each beat
    /// (src/deck/app/counts.zig), for `tools/health`.
    pub const counts_path = "/run/deck.counts";
};

/// Where things are on the screen, in the panel's pixels.
pub const screen = struct {
    /// A choice: the width of the column down each side of the screen.
    pub const flank_width = 120;
    /// A choice: the height of the band at the top of each deck's half that names its
    /// track: three lines of text.
    pub const header_height = 56;
    /// A choice: the width of the strip along a deck's outer edge that shows the whole
    /// track.
    pub const overview_width = 20;
    /// A choice: the height of the mark at the playhead's place on that strip.
    pub const marker_height = 2;
    /// A choice: the height of the tick at the cue point's place on that strip.
    pub const cue_tick_height = 2;
    /// A choice: how much of the loop's ink lies over its span on that strip, and on the
    /// lane, of 255; and its out line's height across the lane while the deck loops (1
    /// otherwise, as its in line).
    pub const loop_strip_cover = 64;
    pub const loop_lane_cover = 48;
    pub const loop_out_looping = 2;
    /// A choice: pixels between a deck's lanes' area and what is beside it.
    pub const lane_margin = 2;
    /// A choice: the playhead's row, in pixels from the top of the lanes' area: three
    /// quarters down, so more of what is coming shows than of what has played, with time
    /// running up.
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
    pub const overlay_block_gap = 4;

    /// The settings menu, between the side columns under the decks' bands
    /// (docs/components/deck/spec/screen.md, "The settings menu"). Each a choice: a tab's
    /// height, a touch target's as the overlay's cells are; a row's, a line of text and
    /// the space between; the space round its parts.
    pub const menu_tab = 40;
    pub const menu_row = 24;
    pub const menu_pad = 8;
    /// A choice: the characters a row's label has, its value the rest of the row but for a
    /// character at each of its ends: the longest label (TEMPERATURE, BOOT LOADER) and a
    /// space, which leaves a value 54 characters, more than the longest the program says of
    /// itself (`screen_model.zig`, its test of them).
    pub const menu_label_chars = 12;
    /// A choice: the menu's tabs, side by side along its top, each a touch target's width at
    /// the least; the program's menu has as many.
    pub const menu_tabs = 5;
    /// A choice: the width of a browser's row's right end, where what the row is is drawn
    /// and a present stick's EJECT is touched: a fingertip's width and more; the longest it
    /// says, NO SERVER, is 72 of it in the face's 8 pixels a character.
    pub const browser_row_end = 108;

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

    /// The question box, at the pairing box's place and size
    /// (docs/components/deck/spec/screen.md, "The question box and a progress"): the space
    /// between its two buttons. A choice.
    pub const question_button_gap = 40;

    /// A tool's progress, over the menu (the same section). Each a choice: how far under the
    /// menu's top its lines and its bar are, and the bar's height.
    pub const progress_heading_top = 16;
    pub const progress_keep_top = 48;
    pub const progress_step_top = 96;
    pub const progress_bar_top = 120;
    pub const progress_figures_top = 144;
    pub const progress_said_top = 192;
    pub const progress_bar_height = 16;

    /// A choice: how dark the overlay is drawn while locked, but for the lock's toggle: the
    /// background's ink over it at this cover of 255.
    pub const overlay_dark = 176;

    /// A choice: the screen's one blink, on for this many of the panel's refreshes and off
    /// for as many: 244 ms each way at the panel's 16.24 ms a refresh (`board.panel`). Counted in refreshes, so
    /// every edge falls on one and everything that blinks does so together.
    pub const blink_frames = 15;
};

/// The display's card, as the program asks the kernel for it.
pub const display = struct {
    /// The name of the kernel's driver of the card with the panel: a card is found by it,
    /// never by its number, since the graphics cores' card and the panel's register in no
    /// fixed order (the kernel `kernel.lock` names).
    pub const driver = "imx-drm";
    /// The name of the kernel's driver of the graphics cores' card (the same source).
    pub const gpu_driver = "etnaviv";
    /// A choice: cards looked at for it, /dev/dri/card0 up.
    pub const max_cards = 8;
    /// A choice: what a card may list and still be read whole. The deck's has one connector,
    /// one CRTC and a handful of planes and modes.
    pub const max_connectors = 16;
    pub const max_modes = 32;
    pub const max_planes = 32;
    pub const max_properties = 64;
    /// A choice: bytes read from the card at once, room for several flips' events.
    pub const event_bytes = 256;
    /// A choice: frames' periods a frame is given to be shown before the draw thread's wait
    /// is counted as late, and how many such waits in a row are a display that has stopped:
    /// about two seconds.
    pub const watch_frames = 2;
    pub const late_limit = 64;
    /// A choice: how long the first frame's drawing may take before the display is taken to
    /// have failed (`FirstFrameNotDrawn`): the 3D core wakes for it.
    pub const first_frame_ms = 1000;
    /// A choice: the draw thread's stack. It holds a frame's list (about 14 KiB at the
    /// screen's worst) and what it read; the display's own storage, some 40 KiB with its
    /// frame's stream, is the thread's value and is made there (`Display.open`), never on
    /// the stack. Its two largest frames, read from the built program, are its entry's, about
    /// 20 KiB, and the frame's making, about 5.
    pub const stack_bytes = 64 * 1024;
};

/// The touch controller as the program reads it.
pub const touch = struct {
    /// The name of the kernel's input device for it, as /sys/class/input/<node>/device/name
    /// gives it: the kernel's tsc2007 driver's.
    pub const name = "TSC2007 Touchscreen";

    /// The line from the controller's raw 12-bit X and Y to the panel's pixels, on each
    /// axis `pixel = at_zero + per_raw * raw`. Raw X runs from high at the left to low at
    /// the right, raw Y from low at the top to high at the bottom.
    ///
    /// Calibration on one unit used the centre of five
    /// places on the screen whose pixels were known, and the raw values read for each were
    /// fitted; a fingertip on a place some tens of pixels wide, so good to about 8 pixels
    /// (the line misses the five by 4.0, 4.8, 7.8, 3.4 and 3.6 pixels across and by 0.5,
    /// 0.7, 3.2, 3.6 and 1.6 down).
    /// A fit with both raw axes in each pixel axis moves nothing by more than a pixel: no
    /// rotation or shear. Under our kernel the raw values for the same places are the same.
    pub const x_at_zero: f32 = 799.3;
    pub const x_per_raw: f32 = -0.20062;
    pub const y_at_zero: f32 = -12.7;
    pub const y_per_raw: f32 = 0.12107;

    /// The greatest pressure the driver reports: the device tree's limit on the touch's
    /// resistance (`ti,max-rt` of the touch controller's node in xz-linux's tree), which
    /// the driver reports less the resistance it read. A report at it is taken for a reading
    /// with the plates already apart, not a press (`devices.links.touch` says how that is known,
    /// and that the unit has not shown it).
    pub const pressure_max: u16 = 3300;
};

/// A deck's audio: what one deck plays at once.
pub const deck = struct {
    /// A choice: a deck moving slower than one frame in this many output frames makes
    /// silence, its position still moving: a record held still, or all but, has nothing
    /// to say. A first
    /// value, to tune by ear: at a thousandth of its
    /// speed even the top of the band, 20 kHz, comes out at 20 Hz, so nothing that could
    /// be heard is below it.
    pub const still_below = 1024;

    /// A choice: the commands a deck's ring holds (src/deck/engine/command.zig). A power of
    /// two. What sends a deck
    /// its commands sends a few a block at the most: the erp controller answers every
    /// 2 ms, so a slider gives two tempos a block.
    pub const command_ring = 64;

    /// A choice: the commands a deck's thread takes in a turn; the rest wait a block.
    /// A turn's work has a bound, and four turns empty the ring.
    pub const commands_a_turn = 16;

    /// A choice: the wait of a turn while a deck is `opened`, its stream not begun, in
    /// milliseconds: it reads its jog then, and a jog unheld sends 1,550 to 1,700 replies a second,
    /// under `jog.records_a_turn` (16) in this time, so its node's queue does not back up.
    pub const opened_wait_ms = 5;

    /// A deck's trace (src/deck/app/trace.zig): every jog reply and every block, pushed by
    /// the deck's thread and kept by the main thread, written to /run when asked.
    pub const trace = struct {
        /// A choice: the lines a deck's ring holds between two beats. While the jog
        /// turns a reply comes every 0.6 to 1 ms and a block every 2.9 ms: 1,350 to 2,050 in
        /// a second's beat. At a jog's 1,700 a second that is the ring itself, with three
        /// lines to spare: a beat that comes late then drops the lines past it. A power of two.
        pub const ring = 2048;
        /// A choice: the lines of a deck's history the main thread keeps, the oldest replaced:
        /// four to six seconds of a turning jog.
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
    /// bound whatever was sent; at it a deck is stopped, or at twice its speed.
    pub const tempo_limit_ppm = 1_000_000;

    /// A choice: what the jog's display says for each of a deck's tempo ranges (core's
    /// `control.tempo.ranges_ppm`: 6, 10, 16 and 50 parts a hundred), of the four it can say
    /// (`devices.links.jog_display`'s `Range`: 6, 10, 16 parts a hundred and WIDE). It has no 50,
    /// which is said as WIDE. Not seen at the unit.
    pub const tempo_ranges_jog = .{ .six, .ten, .sixteen, .wide };

    /// How long 4 BEAT or LOOP IN is held before it is its held meaning, in milliseconds
    /// (4 BEAT held on a deck that was not looping, eight beats; LOOP IN held, a loop of four
    /// beats from the start it set): past a press's own length, short of a wait. The deck
    /// times it from its turn's wake (zlktr-core's deck spec, "Beat loops"). A first value,
    /// for physical validation.
    pub const loop_hold_ms = 700;

    /// The jog wheel as a record: how its count becomes frames (zlktr-core's model of a deck
    /// and its jog, given these numbers in src/deck/jog/root.zig and src/deck/engine/deck.zig).
    pub const jog = struct {
        /// The count's steps in one turn of the platter: the stock application's engine
        /// constant (spec/controls.md, "The jog's reply"), to be checked by ten turns of a
        /// marked platter at the sitting.
        pub const counts_a_turn = 6_480;

        /// The counts the jog's period spans: stock's, and the first sitting's log at the unit,
        /// 2026-11-23 (2.006 and 1.999 counts a period; spec/controls.md, "The readings").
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
        /// so that the time nearly always falls between two replies, 0.6 to 1 ms apart
        /// while it moves (spec/controls.md, "The look-back"). Set at the sitting from the deck's
        /// count of times it fell past the newest reply.
        pub const look_back_ms = 2;

        /// A choice: how long the touch must be off before a hold lets go, in milliseconds:
        /// the least that outlasts the switch's flicker under a scratching hand, set at the
        /// sitting (spec/controls.md, "The release time").
        pub const release_ms = 25;

        /// A choice: the hand's speed, in parts a million of the record's speed: on a
        /// running motor an untouched movement faster than it, or turned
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
        /// to 45 counts back and forth in a second; set at the sitting to the
        /// least that keeps a minute's resting hand silent.
        pub const hold_band = 24;

        /// A choice: a held platter has come to rest when its speed is still and its count
        /// has stood this long, in milliseconds. A slow
        /// deliberate move, a count every few milliseconds one way, never rests, and is
        /// followed exactly (spec/controls.md, "Still, and the band").
        pub const rest_after_ms = 10;

        /// The frames one turn of a held platter moves the track, as a record at 33 1/3
        /// turns a minute, or 1.8 s of audio a turn at the arena's rate.
        pub const turn_frames = arena.rate * 9 / 5;

        /// A choice: how much the rim, turned, nudges the deck's speed: a turn a second
        /// bends it by this many parts a million of its speed. A first value, to tune by ear.
        pub const nudge_ppm_a_turn_a_second = 250_000;

        /// A nudge is capped at 4% in either direction.
        pub const nudge_most_ppm = 40_000;

        /// A choice: the frames one turn moves the track with SHIFT held, scrubbing: 30 s
        /// a turn. A first value, to tune by hand.
        pub const scrub_turn_frames = arena.rate * 30;
    };
};

/// The control surface as the controller reads it (src/deck/control/), each number given to
/// zlktr-core's `control` as a parameter.
pub const control = struct {
    /// Each deck's TEMPO slider, the left then the right, measured on one unit: its readings
    /// at its bottom stop, at rest in its centre, at its top stop, a reading larger towards
    /// the top (`devices.links.control_map`). Two sweeps per slider gave the extrema.
    /// The centres are midpoints of readings at rest (left
    /// 8,062 to 8,199; right 7,644 and 7,711). Another unit's will differ.
    pub const sliders = [_]core.control.tempo.Calibration{
        .{ .bottom = 17, .centre = 8130, .top = 16354 },
        .{ .bottom = 15, .centre = 7678, .top = 16337 },
    };

    /// A choice: readings either side of a slider's centre that are all the track's own
    /// speed. The slider's detent, wide enough for the spread its readings have at rest
    /// (the left's ran over 137).
    pub const tempo_hold = 96;

    /// How long after SHIFT is let go a knob or the jog still takes its shifted meaning, in
    /// milliseconds: a hand leaving SHIFT a moment before the knob does not set what the
    /// knob sets unshifted.
    pub const shift_cool_down_ms = 500;

    /// VINYL SPEED ADJUST's reading at the far stop from 0: about 0x3ff, 10 bits, turned
    /// slowly to each stop and back at a sitting at the unit. A reading above it is taken
    /// as it.
    pub const vinyl_top = 1023;

    /// The longest brake or start VINYL SPEED ADJUST sets, at its top, in milliseconds; 0
    /// at its other stop is no time, a cut.
    pub const vinyl_most_ms = 5_000;

    /// A choice: VINYL SPEED ADJUST's readings either side of its last change that are not a
    /// change, of its 1,023: a raw wobble at rest neither keeps the overlay up nor moves a
    /// value.
    pub const knob_dead_band = 8;

    /// A choice: the controls thread's tick, in milliseconds: how often it looks at the
    /// decks' reports, sends again what a ring had no room for, ends a SHIFT's cool-down,
    /// and tries a link whose node
    /// went. Nothing else a player does waits on it but the jog's going back from a scrub
    /// when SHIFT's cool-down ends: a control's change wakes the thread.
    pub const tick_ms = 10;

    /// A choice: the input devices the controls thread has open, being opened or being closed
    /// at once beside the touch screen's, which has a slot of its own: pointing devices,
    /// each a node of the kernel's with relative X and Y, and keyboards, each a node with one
    /// of the keys read. It bounds the thread's slots for them and its ring's polls. One more
    /// is refused, and that is said. One USB device can make several nodes, of which a
    /// keyboard with a pointer has two that are read, and three where the node of its player
    /// keys has one of the keys too (docs/components/deck/spec/surface.md, "Keyboards and
    /// pointers"): room for that on each of the unit's two sockets.
    pub const input_devices = 6;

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
    /// change at most every 2 ms. And the reads of an input device's node and of the kernel's
    /// device events at one wake, each.
    pub const records_a_wake = 16;

    /// A choice: how long a thread waits at its end for its ring to give back the polls it
    /// holds, in milliseconds: the controls thread's on the links' nodes, the input devices'
    /// and the kernel's device events, the draw thread's on the display's card. Each is given
    /// back at once when nothing holds it; a poll not given back is said and left.
    /// And how long the controls thread waits, before that, for the open of an input device's
    /// node and the close of one's descriptor that are still out: the kernel's open of a USB
    /// input device sleeps 50 ms.
    pub const let_go_within_ms = 200;

    /// How long the brake and start overlay stays up after its last adjustment, a knob's
    /// turn or a touch on it, in milliseconds, and how long it takes to pop out of its
    /// deck or back in (docs/components/deck/spec/screen.md, "The brake, start and lift panel").
    pub const overlay_hide_ms = 1_500;
    pub const overlay_pop_ms = 150;

    /// Frames written to each jog's display a tick, at most, each when the jog's node says
    /// the last has gone out: four in 10 ms, the stock program's pace, a record of its
    /// round every 2.5 ms (a capture of a stock load; spec/jog-display.md, "Which record goes
    /// next").
    pub const jog_frames_a_tick = 4;

    /// The controls thread's stack: its ring's completions and a link's reply at a time.
    /// A choice, with room to spare over what it uses: its largest frame, read from the built
    /// program, is its entry's, under 8 KiB. What it reads of a lane for a jog's display (the
    /// overview, the picture, the marks) is read into the thread's own value, never here.
    pub const stack_bytes = 64 * 1024;

    /// A choice: the entries of the controls thread's io_uring, a power of two: room for every
    /// poll and its taking back at once, with the open of an input device's node, the close of
    /// one's descriptor, the wake, the tick, the motion's time and the stop's two limits
    /// (checked where the thread counts its polls: 14 polls,
    /// 2 * 14 + 1 + 1 + 1 + 1 + 1 + 2 = 35 entries).
    pub const ring_entries = 64;
};

/// The lights: the blinks' times, the levels each controller is sent, and the panel's
/// backlight. `lights/` reads them.
pub const lights = struct {
    /// The lights' blinks, each the time a light stays on and then off. The jog's PLAY,
    /// CUE and LOOP IN lights' are the stock program's, read from a jog's byte 6 against
    /// its display's transport in two captures (docs/components/deck/spec/links.md, "The
    /// patterns"; each state seen once or twice, the lights themselves never looked at).
    /// The rest are choices, each said to be one.
    pub const blinks = struct {
        /// PLAY on a deck stopped at its cue: 0.5 s on, 0.5 s off.
        pub const play_at_cue_ms = 500;
        /// PLAY on a deck stopped elsewhere: 1 Hz.
        pub const play_stopped_ms = 500;
        /// CUE on a deck stopped elsewhere: 2 Hz.
        pub const cue_stopped_ms = 250;
        /// LOOP IN and LOAD while a track loads, and LOOP IN after a cue is set or returned to: about 0.3 s.
        pub const loop_in_ms = 300;
        /// How long LOOP IN blinks after a cue is set or returned to: about 1.5 s.
        pub const marked_for_ms = 1500;
        /// LOOP IN, LOOP OUT, RELOOP and the loop's pad together while a deck plays round its
        /// loop: a choice, no capture having a loop played. A started loop blinks at `loop_in_ms`.
        pub const looping_ms = 500;
        /// SLIP with instant start on: its pulse once a second, a tenth of a second long. A
        /// choice.
        pub const instant_every_ms = 1000;
        pub const instant_for_ms = 100;
        /// SLIP while something holds the deck away from its place underneath and no beat passes
        /// there: none is known, or the place has stood still for as long. A choice.
        pub const away_ms = 250;
        /// A jog's ring while its deck's track runs out. A choice.
        pub const ending_ms = 400;
    };

    /// A USB STOP light while its drive is let go: on and then off, each this long. A choice.
    pub const letting_go_ms = 250;

    /// A choice: how long each group of lights takes to come up at a start with the mute open, in
    /// milliseconds: slow enough that what they draw from the supply does not step. Read by the
    /// controls thread in its ticks, and by the draw thread for the panel's.
    pub const rise_ms = 500;

    /// The levels sent, each in its controller's own form and at the value the recorded
    /// frames carry. What each does is the kernel's spec's (xz-linux,
    /// xz/docs/mculink/spec/jog.md, "The header", and mixer.md for the mixer's).
    pub const levels = struct {
        /// A jog's pads' and buttons' brightness less one (its header byte 4, low half): 2 or
        /// 3 light the four key lights fully, any other value half.
        pub const jog_buttons_less_one = 2;
        /// A jog's display's brightness less one (header byte 5, high half): the backlight's
        /// level is this plus one, of five.
        pub const jog_display_less_one = 2;
        /// A jog's ring's brightness (header byte 5, low half): 0 off, 1 dim, 2 or more
        /// bright.
        pub const jog_ring = 2;
        /// The mixer section's buttons' brightness less one (its frame's byte 7, bits 4 and
        /// 5).
        pub const mixer_buttons_less_one = 2;
    };
};

/// The mixer: what its firmware and its sound processor's program take, by those programs as
/// read, not measured. Each is counted from the frame's going out.
pub const mixer = struct {
    /// The longest until a channel whose source was changed is silent and off the source it
    /// had, in milliseconds: the sound processor's fade of 440 samples and the hand-over.
    pub const source_silent_ms = 20;
    /// The longest until the new source is at its full level, in milliseconds: the mixer's own
    /// 50 ms between the two halves, and two more fades with 16 ms held between them.
    pub const source_change_ms = 120;
    /// A choice: how long a frame waits to go out before the mixer is taken as not taking it, in
    /// milliseconds: far over the time between two transfers. The driver says nothing of such a
    /// mixer, and neither a stop nor the lights may wait for one for ever.
    pub const unanswered_ms = 1_000;
};

/// The deck's audio out.
pub const audio = struct {
    /// A choice: the frames of a block, which is what a deck makes and writes at a time:
    /// 2.9 ms, which the unit took on both links with no underrun
    /// (the kernel card accepts periods from 8 frames).
    pub const block_frames = 128;

    /// The id of the sound card the decks play through, as the kernel names it
    /// (/sys/class/sound/card<n>/id): the card is found by it and never by its number
    /// (xz-linux xz/docs/audio/spec/README.md, "The card").
    pub const card = "ALPHATHETAD810";

    /// The blocks a deck's device holds, its periods a buffer: 256 frames, 5.8 ms between
    /// a block written and heard at the most. The card takes two
    /// or more, and the stock software runs two. Not yet shown to hold on the unit under
    /// this program; under another program two hold for minutes with four lanes and underrun
    /// with eight.
    pub const periods = 2;

    /// A choice: the blocks a deck fades over when the program is told to stop, 100 ms:
    /// the one fade there is.
    pub const fade_blocks = 35;

    /// A choice: how long a deck's thread waits, with a stream the card's driver has
    /// suspended, before it prepares the device again, in milliseconds. The driver
    /// suspends a stream that ended no period for eight of them, 23 ms: a link whose
    /// clock is away, and on the emulator a machine that stood still as long, which is
    /// over by the time the thread runs again. So the wait is short: about the driver's
    /// own; a first value.
    pub const retry_ms = 20;

    /// A choice: what a deck's turn may take, from its thread's wake to its report
    /// published, in microseconds: a turn over it is counted. Both decks' turns fall in
    /// one period of 2,902 us on one core, so two at this are 2,000 us and leave 900 for
    /// their wakes. A first value, to be held against the turns read on the unit
    /// (spec/deck-thread.md, "What a turn costs on the unit").
    pub const turn_budget_us = 1000;

    /// A choice: a deck thread's stack. A block's working
    /// memory is 28 KiB of it (src/deck/engine/block.zig); the rest is to be held against
    /// the high-water mark measured on the unit.
    pub const stack_bytes = 256 * 1024;
};

/// The audio arena, the deck's cache of audio (src/deck/arena/).
pub const arena = struct {
    /// The rate of every frame it holds, in hertz: the output's. The links to the mixer
    /// carry 44,100 Hz and nothing else (xz-linux xz/docs/audio/spec/README.md, "The
    /// card"). A file at another rate is converted once on load (spec/files.md).
    pub const rate = 44_100;

    /// A choice: its memory, in bytes, half the unit's 1 GB
    /// of RAM. A first value, measured against
    /// one stick.
    pub const bytes = 512 * 1024 * 1024;

    /// A choice: frames in a page. A power of two, so a frame's page is a shift; 93 ms of
    /// audio; at the page's 6 bytes a frame 24,576 bytes.
    pub const page_frames = 4096;

    /// A choice: the longest track, in frames at the arena's 44,100 Hz: an hour. A longer
    /// one is refused at its load.
    pub const max_track_frames = 60 * 60 * rate;

    /// A choice, the loader's: the most pages being filled at once: one fill a volume for
    /// two drives and a peer, and one whose bytes have landed. A first value.
    pub const filling = 4;
};

/// The disk thread's helper, which makes the calls the kernel gives a ring no request for:
/// a drive mounted and unmounted (src/deck/disk/Mounter.zig).
pub const disk = struct {
    /// A choice: how long an unmount is asked again while the kernel answers that the drive
    /// is busy. The kernel lets go of a file closed through a ring a moment after the
    /// close's completion: on the emulator's machine an unmount straight after was refused
    /// once in about 25, and twelve measured after it were each made at the first try, in
    /// 7 to 52 ms a call; thirteen more, in the drive area's runs on a loaded host, were each
    /// made at the first try. Rare, and not gone: the retry stays, and says when it was
    /// needed. How long the kernel can take is not known: a first value, well over anything
    /// seen.
    pub const unmount_within_ms = 1000;

    /// A choice: how often it is asked again in that time.
    pub const unmount_again_ms = 5;

    /// A choice: the helper's stack. It holds a path or two and the kernel's list of mounts.
    pub const helper_stack_bytes = 64 * 1024;

    /// A choice: the disk thread's stack.
    pub const stack_bytes = 256 * 1024;

    /// A choice: how often the thread looks again at what is owed while something is: a
    /// request the helper had no room for, a drive waiting for its files to be closed,
    /// its stop.
    pub const tick_ms = 20;

    /// A choice: how long the thread's stop may take to let its drives go, four seconds, an
    /// estimate for a stick.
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
    /// A choice: ops in flight at once, of every volume. A first value.
    pub const in_flight = 10;

    /// A drive's ops in flight at once. A stick takes one request at a time (measured on
    /// the unit with one stick).
    pub const drive_in_flight = 1;

    /// A choice: a peer's requests in flight at once, and its files held open: the loads'
    /// four (`load.peer_reads`), and two for a listing, a play's report or a close. The files are the loads' four, a
    /// directory, a play's and two being closed.
    pub const peer_in_flight = 6;
    pub const peer_files = 8;

    /// A choice: files held open at once: a peer's eight, a first sector's node a socket, and
    /// two for a drive's settings. With none of a peer's, the same loads and directory are a
    /// drive's.
    pub const open = 12;
};

/// What is drawn of a track's audio (src/deck/waveform/).
pub const waveform = struct {
    /// Rows of a lane's detail window, 200 a second: the screen's lane shows
    /// 238 rows behind the playhead and 610 ahead of it at the most, and the window moves
    /// when less than an eighth of the other 1,199 is left on a side. So a row is gained 149
    /// rows or more before the playhead's moving on brings it into sight, 0.74 s at normal
    /// speed for the disk thread to make it in; and a loop of up to 4.51 s finds the rows it
    /// jumps back to, once it has been round: its first jump back may move the window.
    /// About ten seconds; 8 KiB of columns a lane.
    pub const detail_rows = 2048;
};

/// The loader: a track read from a drive into the arena (src/deck/disk/Loader.zig).
pub const load = struct {
    /// The most of a file's frames one page needs: a page at the highest rate taken, with
    /// the conversion's reach either side (a test in `disk/root.zig` holds it to that).
    pub const source_frames = 9 * 1024;

    /// A load's region: a window of its file's bytes, read ahead of the decoder. Room for
    /// sixteen reads, and for a header whose chunks before the audio (a picture in its
    /// metadata) are a few MiB.
    pub const window_bytes = 4 * 1024 * 1024;

    /// A choice: bytes of a file asked for in one read. Two of the kernel's 128 KiB
    /// read-aheads, so a read is a few of a stick's requests of at most 120 kB (measured
    /// on the unit, one stick), and the first
    /// pages are made from the first read, about 27 ms of a stick read at 9.6 MB a second
    /// (measured on the unit).
    pub const read_bytes = 256 * 1024;

    /// A choice: the loads' requests of a peer in flight at once, whichever lanes they are for:
    /// 262,100 bytes, 22 ms of a 100 Mbit/s wire, which is over the disk thread's longest
    /// turn measured (8.6 ms) and a round trip together; a long tag's one move
    /// (`window_move_most`) may leave the wire idle once. A first value.
    pub const peer_reads = 4;

    /// The bytes of a peer's file asked for in one read: what one message of the session
    /// carries, so that a read is one request and one reply.
    pub const peer_read_bytes = core.ninep.header.maxRead(net.msize);

    /// A choice: the most bytes still to be used that the window moves to its start to make
    /// room for reads while pages are still to be made. It moves only once what is left to use
    /// is this little, so a byte is moved once at most and a move is short, while what is read
    /// ahead stays between this and the whole window. With every page made, a tag begun in a
    /// full window is moved whole, up to the window: about 20 ms. More than the most a page or
    /// a frame needs whole (a 96,000 Hz 24-bit page's frames are 53 KiB), so a page that waits
    /// for bytes never holds the move up; and less than the window by a read. A window moved whenever a read does not fit
    /// stays full for a file made slower than it is read, and moves about 4 MB for each
    /// page's 50 KB: 52 s of a 240 s 96,000 Hz track's 89 s load, measured on the unit.
    pub const window_move_most = 2 * read_bytes;

    /// A choice: how long a turn of the disk thread may spend making pages and the rows a
    /// moved window gained before it looks at its ring again. It is looked at between a
    /// page's blocks of 128 frames, its decoded frames and the rows' pages, so a turn runs
    /// past it by one of those at most, or by a long tag's move: a 96,000 Hz page took
    /// about 10 ms on the unit, a thirty-second of that a block.
    pub const turn_budget_us = 5_000;

    /// A choice: pages resident from a track's start before it is said to be ready: two
    /// seconds.
    pub const ready_pages = 22;

    /// A choice: a streamed track's pages kept from the deck's cue point, so CUE finds them
    /// resident wherever the playhead has gone: half a minute.
    pub const stream_cue_pages = 323;

    /// A choice: a streamed track's pages kept round each of the deck's hot cues and each of
    /// its stored loops' starts, so a pad or CALL finds them resident wherever the playhead
    /// has gone: fifteen seconds, the first of them before the point (`stream_point_lead_pages`)
    /// for a hand that takes the record back. Room for every one a track can hold is taken
    /// from the playhead's window, whether or not the track has them.
    pub const stream_point_pages = 162;
    pub const stream_point_lead_pages = 11;

    /// A choice: a streamed track's pages kept behind the deck's playhead, for a scratch or a
    /// jump back: a minute. The rest of the lane's share, less the head, is ahead of it.
    pub const stream_behind_pages = 646;

    /// A choice: how far the playhead's window moves before a refill makes the pages it
    /// gained: two minutes, so a track playing through is refilled every two minutes, each
    /// refill reading two minutes of the file.
    pub const stream_refill_pages = 1_292;

    /// A choice: how often a read of the same bytes of a file may fail before nothing past
    /// them is read.
    pub const read_tries = 3;

    /// A read's deadline on a drive: over the longest a stick was seen to stall after a
    /// write (5.9 s). A first value.
    pub const read_within_ms = 10_000;

    /// A choice: a directory's entries listed at once, to find a file in or to browse: a
    /// buffer's worth, about a hundred and fifty entries of a short name each, and the
    /// rest in as many more lists as it takes.
    pub const listing_bytes = 16 * 1024;

    /// A choice: the most bytes of a picture embedded in a file that are passed to the jog,
    /// a lane's slot. The largest a stock unit was seen to send was 17,958 bytes
    /// (spec/jog-display.md, "The artwork (`33`)").
    pub const artwork_most = 32 * 1024;
};

/// The file navigator (src/deck/disk/browser.zig). A page's rows and a path's length are
/// core's (`constants.browser.rows_most`, `constants.files.path_bytes`).
pub const browser = struct {
    /// Choices: what is kept of the folder shown (Core's `listing.Window`), 327 KiB. The
    /// names, and the bytes they share: 4,096 names of 64 bytes. A batch is more than the
    /// 327 entries of a one-byte name that fill `load.listing_bytes`, and the slack that
    /// buffer's bytes, so a buffer is merged once, at its end, and at most once more, where
    /// the text is full and closed up.
    pub const window: core.listing.Shape = .{
        .entries = 4096,
        .text = 256 * 1024,
        .batch = 336,
        .slack = load.listing_bytes,
        .name_bytes = core.files.op.name_bytes,
    };
};

/// A DJ's settings kept on a drive's `deck.conf` (src/deck/disk/preferences.zig).
pub const preferences = struct {
    /// Wait for this much idle time after the last settings change before writing.
    pub const write_after_ms = 5000;

    /// The wrong lines of a file named in the log; any more are counted.
    pub const wrong_named = 8;

    /// An op's deadline in a write: a drive read's, which is over the longest a stick was
    /// seen to stall after a write.
    pub const op_within_ms = load.read_within_ms;

    /// How long the stop waits for a write of what is owed before its drives are let go
    /// without it: the thread's stop less what an unmount may take, so the drives are still
    /// let go within the stop. A write cut short leaves the settings as they were or as they
    /// are to be. A write syncs nine times: slower than 330 ms each, it is cut short.
    pub const at_stop_within_ms = disk.stop_within_ms - disk.unmount_within_ms;

    comptime {
        if (at_stop_within_ms <= 0) @compileError("the stop leaves no time for the settings' write");
    }
};

/// The deck's own 9P server (src/deck/net/, src/deck/threads/Net.zig;
/// docs/components/deck/spec/net.md). The port it serves its tree on is core's
/// (`constants.ninep.port`); what a client connects to is the port announced.
pub const net = struct {
    /// Where the supervisor records the unit's identity at the start, which the deck's uid
    /// is made from (src/supervisor/plan.zig, its `identity.record`).
    pub const identity_record = "/run/deck.identity";

    /// A choice: connections served at once: a desktop and another deck.
    pub const connections = 2;

    /// Session keys are kept in memory only, by client uid. A new
    /// one gives up the oldest.
    pub const keys = 4;

    /// A choice: the message size the deck offers, a page of the arena and its header with
    /// room to spare. Core asks 1 MiB and takes no less than 32 KiB.
    pub const msize = 64 * 1024;

    /// A choice: fids one connection may hold, the auth fid included.
    pub const fids = 16;

    /// A choice: the name the deck gives of itself, the same on every unit until there is a
    /// way to set one.
    pub const name = "DECK";

    /// A choice: how often the thread looks at a code shown, to say when its minute is out.
    pub const tick_ms = 100;

    /// A choice: how long after a look at the interface, a join of the mDNS group or an
    /// mDNS send that failed it is tried again. The interface is otherwise looked at only
    /// when the kernel says an interface, an address or a route changed.
    pub const retry_ms = 2000;

    /// A choice, at least the thread's own requests (accept, wake, tick, mDNS's receive,
    /// the watch's) and a receive and a send a connection: the network thread's ring.
    pub const ring_entries = 16;

    /// A choice: what the controls thread may have asked of the network thread before it
    /// takes them (`net/request.zig`).
    pub const requests_waiting = 4;

    /// A choice: the bytes `device`'s record takes, the deck's name and its program's among
    /// them (`net/tree.zig`, asserted there).
    pub const device_bytes = 128;

    /// A choice: how often the deck asks the link for the service, after its first two
    /// questions, in seconds. RFC 6762 doubles the gap to an hour; a minute keeps a desktop
    /// that missed an announcement from waiting long.
    pub const browse_every_s = 60;

    /// A choice: devices kept from their announcements.
    pub const peers = 8;

    /// A choice: connections waiting to be accepted.
    pub const backlog = 4;

    /// A choice: how long after a peer could not be reached, or went, it is tried again;
    /// and how long after a peer said `busy` to a play it is asked again.
    pub const reconnect_ms = 5000;

    /// A choice: plays kept until the device that holds their files has answered. A set
    /// of an hour is some fifteen tracks: more than that waiting means the device is not
    /// there to ask, and the oldest gives way.
    pub const plays = 16;

    /// A choice: how long a peer's connect and its session's opening may take together
    /// before the peer is given up and tried again later. On the unit over Wi-Fi the two
    /// took 14 ms and 65 ms; without it a peer
    /// that takes the connection and says nothing is being reached for ever.
    pub const open_within_ms = 5000;

    /// A choice: how long a connection the deck serves may go without proving itself (a
    /// pairing by the code, or a resume by a key) before it is closed: as long as a code
    /// shown stands (zlktr-core's `constants.ninep.pairing.code_life_ns`, asserted in
    /// threads/Net.zig), since a person types the code while the connection waits. Without
    /// it two connections that say nothing hold both places for good.
    pub const prove_within_ms = 60_000;

    /// A choice: how long the stop waits for what is in flight on its sockets to end, once
    /// each is shut down. A shutdown ends a queued accept or receive at once.
    pub const stop_within_ms = 500;

    /// A choice: the thread's stack. Core's machine answers on it, pairing's arithmetic
    /// included.
    pub const stack_bytes = 256 * 1024;
};

/// The owner of the machine's state (src/deck/machine/; docs/components/deck/spec/machine.md).
/// Every decision follows a reported state. The
/// program unmutes as soon as its audio is running and silent.
pub const machine = struct {
    /// A choice: how long after the start, or the stop, a part not yet ready is said once in
    /// the log, in milliseconds. It is a report: the part is still waited for.
    pub const say_waiting_after_ms = 1_000;
};
