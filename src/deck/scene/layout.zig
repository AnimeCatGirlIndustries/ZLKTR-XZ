//! A machine's numbers for its screen, as one compile-time value: the panel, the decks, every
//! size and place the scene lays out, the covers, the rate a deck's places are in, and its
//! times. The program gives it once (`Scene(layout)`), each value with its source there; the
//! scene reaches it through that namespace and keeps no copy.
pub const Layout = struct {
    /// The program's deck enum: two members, `left` and `right`, drawn on those sides, the
    /// right mirrored.
    Deck: type,
    /// The panel, in pixels.
    panel_width: comptime_int,
    panel_height: comptime_int,
    /// The column down each side, the band at the top of a deck's half.
    flank_width: comptime_int,
    header_height: comptime_int,
    /// The whole-track strip, its marks, the lane's margin, the playhead's row under the band.
    overview_width: comptime_int,
    marker_height: comptime_int,
    cue_tick_height: comptime_int,
    lane_margin: comptime_int,
    playhead_row: comptime_int,
    /// The loop's covers, of 255, on the strip and the lane; its out line's height looping.
    loop_strip_cover: comptime_int,
    loop_lane_cover: comptime_int,
    loop_out_looping: comptime_int,
    /// The brake, start and lift overlay and its flank block; the dark over a locked one.
    overlay_top: comptime_int,
    overlay_width: comptime_int,
    overlay_row: comptime_int,
    overlay_pad: comptime_int,
    overlay_block_pad: comptime_int,
    overlay_block_gap: comptime_int,
    overlay_dark: comptime_int,
    /// The settings menu: a tab's height, a row's, the space round its parts, a label's
    /// characters, its tabs.
    menu_tab: comptime_int,
    menu_row: comptime_int,
    menu_pad: comptime_int,
    menu_label_chars: comptime_int,
    menu_tabs: comptime_int,
    /// The browser's row's right end.
    browser_row_end: comptime_int,
    /// The pairing code's box and its figures.
    pairing_width: comptime_int,
    pairing_height: comptime_int,
    pairing_cancel_width: comptime_int,
    pairing_figure_width: comptime_int,
    pairing_figure_height: comptime_int,
    pairing_stroke: comptime_int,
    pairing_figure_gap: comptime_int,
    pairing_prompt_top: comptime_int,
    pairing_figures_top: comptime_int,
    pairing_left_gap: comptime_int,
    pairing_name_gap: comptime_int,
    /// The frames a second a deck's places are in.
    rate: comptime_int,
    /// The screen's one blink, counted in panel refreshes.
    blink_frames: comptime_int,
    /// Times, in nanoseconds: how long the overlay stays after its last change, how long it
    /// takes to pop out, how long the pairing box says why a code ended.
    overlay_hide_ns: comptime_int,
    overlay_pop_ns: comptime_int,
    pairing_said_ns: comptime_int,
};

/// The layout the scene's own tests are made at: the XDJ-XZ's, as zlktr-xz gives it.
pub const for_tests: Layout = .{
    .Deck = enum(u1) { left, right },
    .panel_width = 800,
    .panel_height = 480,
    .flank_width = 120,
    .header_height = 56,
    .overview_width = 20,
    .marker_height = 2,
    .cue_tick_height = 2,
    .lane_margin = 2,
    .playhead_row = 304,
    .loop_strip_cover = 64,
    .loop_lane_cover = 48,
    .loop_out_looping = 2,
    .overlay_top = 60,
    .overlay_width = 264,
    .overlay_row = 40,
    .overlay_pad = 8,
    .overlay_block_pad = 4,
    .overlay_block_gap = 8,
    .overlay_dark = 176,
    .menu_tab = 40,
    .menu_row = 24,
    .menu_pad = 8,
    .menu_label_chars = 12,
    .menu_tabs = 5,
    .browser_row_end = 108,
    .pairing_width = 480,
    .pairing_height = 224,
    .pairing_cancel_width = 160,
    .pairing_figure_width = 40,
    .pairing_figure_height = 64,
    .pairing_stroke = 8,
    .pairing_figure_gap = 16,
    .pairing_prompt_top = 12,
    .pairing_figures_top = 40,
    .pairing_left_gap = 16,
    .pairing_name_gap = 4,
    .rate = 44_100,
    .blink_frames = 15,
    .overlay_hide_ns = 1_500_000_000,
    .overlay_pop_ns = 150_000_000,
    .pairing_said_ns = 3_000_000_000,
};
