//! The whole screen: the decks' view, the settings menu over it while it is open, the pairing
//! code's box over that while it is up, and each deck's brake and start overlay over all.
//! The frame's list is made to hold all of them at their largest. And the frame's place in time: when
//! it is lit, and which of the panel's refreshes it is, which the screen's one blink counts.
const std = @import("std");
const draw = @import("zlktr_core").draw;

pub fn Of(comptime N: type) type {
    return struct {
        const layout = N.layout;
        const decks = N.decks;
        const overlay = N.overlay;
        const menu = N.menu;
        const browser = N.browser;
        const pairing = N.pairing;
        const palette = N.palette;

        pub const List = draw.List(.{
            .commands = decks.worst.commands + @max(menu.worst.commands, browser.worst.commands) + pairing.worst.commands + overlay.worst.commands,
            .glyphs = decks.worst.glyphs + @max(menu.worst.glyphs, browser.worst.glyphs) + pairing.worst.glyphs + overlay.worst.glyphs,
        });

        /// A frame's place in time.
        pub const Frame = struct {
            /// When the frame is lit, on the monotonic clock.
            lit_ns: u64,
            /// Which of the panel's refreshes it is lit on (`refreshOf`).
            refresh: u64,

            /// Whether the screen's blink is on in this frame: on for `layout.blink_frames`
            /// refreshes, off for as many. Everything that blinks asks this, so all of it turns on
            /// and off on the same refresh.
            pub fn blinkOn(self: Frame) bool {
                return self.refresh / layout.blink_frames % 2 == 0;
            }
        };

        /// The refresh a time falls on, counted as the display counts them: from the last one it
        /// said it showed a frame on, a period a refresh, to the nearest. Before it has said one,
        /// the first.
        pub fn refreshOf(shown: ?draw.display.Shown, period_ns: u64, t_ns: u64) u64 {
            const last = shown orelse return 0;
            const ahead = (t_ns -| last.at_ns + period_ns / 2) / period_ns;
            return @as(u64, last.count) + ahead;
        }

        /// The frame for these decks, the browser or else the menu if one is open, the pairing code's
        /// box if it is up, and the decks' panels, written into `list` from nothing: in that order,
        /// each over the last.
        pub fn build(list: *List, deck_views: *const [N.deck_count]decks.DeckView, open: ?menu.Shown, files: ?browser.Shown, code: ?*const pairing.Pairing, overlays: *const [N.deck_count]overlay.PanelView, frame: Frame) void {
            decks.build(list, deck_views, frame.blinkOn());
            if (files) |f| browser.build(list, f) else if (open) |m| menu.build(list, m);
            if (code) |p| pairing.build(list, p, frame.lit_ns);
            overlay.build(list, overlays, frame);
        }

        /// The frame in standby: the ground alone, behind the dark panel.
        pub fn ground(list: *List) void {
            list.reset();
            list.fill(.{ .x = 0, .y = 0, .w = layout.panel_width, .h = layout.panel_height }, palette.background, draw.cmd.whole);
        }

        const testing = std.testing;

        test "in standby the frame is the ground alone" {
            var list: List = .empty;
            const name: [8]u8 = @splat('W');
            build(&list, &.{ .{ .name = &name }, .{} }, null, null, null, &.{ .{}, .{} }, .{ .lit_ns = 0, .refresh = 0 });
            ground(&list);
            try testing.expectEqual(@as(usize, 1), list.items().len);
            try testing.expectEqual(draw.Rect{ .x = 0, .y = 0, .w = 800, .h = 480 }, list.items()[0].rect);
            try testing.expectEqual(palette.background, list.items()[0].ink);
            try testing.expectEqual(@as(usize, 0), list.placed().len);
        }

        test "the blink is on for its count of refreshes and off for as many, from the first" {
            const n = layout.blink_frames;
            try testing.expect((Frame{ .lit_ns = 0, .refresh = 0 }).blinkOn());
            try testing.expect((Frame{ .lit_ns = 0, .refresh = n - 1 }).blinkOn());
            try testing.expect(!(Frame{ .lit_ns = 0, .refresh = n }).blinkOn());
            try testing.expect(!(Frame{ .lit_ns = 0, .refresh = 2 * n - 1 }).blinkOn());
            try testing.expect((Frame{ .lit_ns = 0, .refresh = 2 * n }).blinkOn());
        }

        test "a time's refresh: the last shown, and a refresh a period on, to the nearest" {
            const period = 16_666_667;
            const last: draw.display.Shown = .{ .at_ns = 5_000_000_000, .count = 300 };
            try testing.expectEqual(@as(u64, 0), refreshOf(null, period, 5_000_000_000));
            try testing.expectEqual(@as(u64, 300), refreshOf(last, period, last.at_ns));
            try testing.expectEqual(@as(u64, 301), refreshOf(last, period, last.at_ns + period));
            // a little off the refresh either way is still it
            try testing.expectEqual(@as(u64, 302), refreshOf(last, period, last.at_ns + 2 * period - 1_000_000));
            try testing.expectEqual(@as(u64, 302), refreshOf(last, period, last.at_ns + 2 * period + 1_000_000));
            // a time before the last is the last
            try testing.expectEqual(@as(u64, 300), refreshOf(last, period, last.at_ns - period));
        }

        test "the frame at its largest, both decks, the menu open on INFO, a code standing and both overlays, fits the list: nothing is dropped" {
            var list: List = .empty;
            const name: [64]u8 = @splat('W');
            const full: decks.DeckView = .{ .name = &name, .playing = false, .tempo_ppm = -150_000, .overview = true, .detail = true, .at = 1, .frames = 2 };
            // locked, whole, at the IMMEDIATE preset (both values "INSTANT"), the knob not caught
            const t: u64 = 100 * std.time.ns_per_s;
            const up: overlay.PanelView = .{ .vinyl = .{ .locked = true, .knob = .{ .place = 0, .caught = false } }, .overlay = (N.overlay_times.Times{}).adjust(t) };
            // INFO with every row at its longest, a cell to touch
            const long: [80]u8 = @splat('W');
            var rows: [19]menu.Row = undefined;
            for (&rows) |*row| row.* = .{ .label = &long, .value = &long, .touch = true };
            const code: pairing.Pairing = .{ .code = .{ 8, 8, 8, 8, 8, 8 }, .until_ns = t + 30 * std.time.ns_per_s, .tries = 3 };
            build(&list, &.{ full, full }, .{ .tabs = &.{ "DECK", "MIXER", "SYSTEM", "INFO", "NETWORK" }, .tab = 3, .rows = &rows }, null, &code, &.{ up, up }, .{ .lit_ns = t + std.time.ns_per_s, .refresh = 0 });
            try testing.expectEqual(@as(u32, 0), list.dropped);
            // the decks and overlays at their largest exactly; the menu within its own
            try testing.expect(list.items().len <= decks.worst.commands + menu.worst.commands + pairing.worst.commands + overlay.worst.commands);
            try testing.expect(list.items().len > decks.worst.commands + overlay.worst.commands);
        }
    };
}
