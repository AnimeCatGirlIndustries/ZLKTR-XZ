//! The brake and start overlay, a deck each: its block on the deck's flank, always there,
//! and its panel, popped out of the deck's outer edge while it is being adjusted and back in
//! after (docs/components/deck/spec/screen.md, "The brake, start and lift panel"). Where each
//! part is, and how far the panel has grown at a time, are `targets`', which the controller
//! hit-tests against; what each part shows is a deck's vinyl as the controller publishes it
//! (zlktr-core's `control.Vinyl`), with the overlay's times beside it.
//!
//! The box grows with an ease-out and is drawn alone until whole: the primitives have no
//! clipping, so the text comes once it can no longer fall outside the box. Locked, all but
//! the lock's toggle is drawn dark: the background's ink over it at a cover. BEAT and the
//! fractions are drawn dim, since no deck has the beat grid they need yet.
const std = @import("std");
const draw = @import("zlktr_core").draw;
const vinyl = @import("zlktr_core").control.vinyl;

pub fn Of(comptime N: type) type {
    return struct {
        const layout = N.layout;
        const palette = N.palette;
        const face = N.face;
        const targets = N.targets;
        const overlay_times = N.overlay_times;
        const cell = N.cell;
        const screen = N.screen;

        const Frame = screen.Frame;
        const List = screen.List;

        const Rect = draw.Rect;
        const whole = draw.cmd.whole;

        /// What the overlay shows of a deck: what the controls thread publishes of it.
        pub const PanelView = struct {
            /// Its brake, start and lift, the lock, and the knob's place and whether it is caught.
            vinyl: vinyl.Vinyl = .{},
            /// When the overlay last began to show and was last adjusted.
            overlay: overlay_times.Times = .{},
            /// What the knob sets as this was published.
            knob: vinyl.Knob = .brake,
        };

        /// Characters of a value at most: "INSTANT".
        const value_chars = 7;
        const instant = "INSTANT";

        /// The commands and glyphs of a deck's overlay at its largest: the flank's block (its cell,
        /// six texts, the dark over it) and the whole panel locked (its box; twelve cells; sixteen
        /// texts; the marks on what the knob sets, on the preset in force and on the lock; the dark
        /// in four pieces round the lock).
        pub const worst = struct {
            const block_commands = 1 + 6 + 1;
            const panel_commands = 1 + 12 + 16 + 3 + 4;
            pub const commands = N.deck_count * (block_commands + panel_commands);
            const knob_glyphs = blk: {
                var n: usize = 0;
                for (knob_labels.values) |label| n += glyphsOf(label) + value_chars;
                break :blk n;
            };
            const panel_glyphs = blk: {
                var n: usize = knob_glyphs + glyphsOf(lock_label);
                for (presets) |p| n += glyphsOf(p.top) + if (p.bottom) |b| glyphsOf(b) else 0;
                for (dimmed) |d| n += glyphsOf(d.text);
                break :blk n;
            };
            pub const glyphs = N.deck_count * (knob_glyphs + panel_glyphs);
        };

        /// The glyphs a label places: a space places none.
        fn glyphsOf(comptime label: []const u8) usize {
            var n: usize = 0;
            for (label) |c| n += @intFromBool(c != ' ');
            return n;
        }

        /// What the panel and the flank block say, by part: the times the knob sets, the presets, the
        /// parts drawn dim, the lock.
        const knob_labels = std.enums.EnumArray(vinyl.Knob, []const u8).init(.{ .brake = "BRAKE", .start = "START", .lift = "LIFT" });
        const Preset = struct { part: targets.Part, preset: vinyl.Preset, top: []const u8, bottom: ?[]const u8 };
        const presets = [_]Preset{
            .{ .part = .immediate, .preset = .immediate, .top = "IMMEDIATE", .bottom = null },
            .{ .part = .turntable, .preset = .turntable, .top = "TURNTABLE", .bottom = null },
            .{ .part = .power, .preset = .power, .top = "POWER OFF", .bottom = "SLOW ON" },
        };
        const Dimmed = struct { part: targets.Part, text: []const u8 };
        const dimmed = [_]Dimmed{
            .{ .part = .eighth, .text = "1/8" },
            .{ .part = .quarter, .text = "1/4" },
            .{ .part = .half, .text = "1/2" },
            .{ .part = .one, .text = "1" },
            .{ .part = .beat, .text = "BEAT" },
        };
        const lock_label = "LOCK";

        /// Each deck's overlay, written into `list` after the decks' view, over it.
        pub fn build(list: *List, decks: *const [N.deck_count]PanelView, frame: Frame) void {
            for (decks, std.enums.values(layout.Deck)) |*deck, which| {
                block(list, which, &deck.vinyl);
                const grown = deck.overlay.grown(frame.lit_ns);
                if (grown == 0) continue;
                const p = cell.rect(targets.panel(which));
                if (grown < overlay_times.pop_ns) {
                    // popping: the box alone, out of the deck's outer edge
                    const w = eased(p.w, grown);
                    const box: Rect = .{ .x = switch (which) {
                        .left => p.x,
                        .right => p.x + @as(i16, @intCast(p.w - w)),
                    }, .y = p.y, .w = w, .h = p.h };
                    list.fill(box, palette.panel, whole);
                    if (deck.vinyl.locked) list.fill(box, palette.background, layout.overlay_dark);
                    continue;
                }
                list.fill(p, palette.panel, whole);
                panel(list, which, deck, frame);
            }
        }

        /// The width of a box `grown` of the way through its pop: an ease-out, fast at first and
        /// settling, 1 - (1 - f)^2 of the whole.
        fn eased(w: u16, grown: u64) u16 {
            const left: u128 = overlay_times.pop_ns - grown;
            const pop: u128 = overlay_times.pop_ns;
            return @intCast(w - @as(u128, w) * left * left / (pop * pop));
        }

        /// The flank's block: brake, start and lift as in force, dark while locked.
        fn block(list: *List, which: layout.Deck, b: *const vinyl.Vinyl) void {
            const r = cell.rect(targets.opener(which));
            list.fill(r, palette.cell, whole);
            var buf: [value_chars]u8 = undefined;
            const pad = layout.overlay_block_pad;
            const x = r.x + pad;
            // each time its label over its value, the pairs the block's gap apart
            for (std.enums.values(vinyl.Knob), 0..) |knob, i| {
                const y = r.y + pad + @as(i16, @intCast(i * (2 * face.line + layout.overlay_block_gap)));
                list.text(&face.face, x, y, knob_labels.get(knob), r.w, palette.label, whole);
                list.text(&face.face, x, y + face.line, valueText(b.of(knob), &buf), r.w, palette.label, whole);
            }
            if (b.locked) list.fill(r, palette.background, layout.overlay_dark);
        }

        /// The whole panel's parts.
        fn panel(list: *List, which: layout.Deck, deck: *const PanelView, frame: Frame) void {
            const b = &deck.vinyl;
            var buf: [value_chars]u8 = undefined;
            for (std.enums.values(vinyl.Knob)) |knob| {
                const r = cell.rect(targets.box(which, switch (knob) {
                    .brake => .brake,
                    .start => .start,
                    .lift => .lift,
                }));
                list.fill(r, palette.cell, whole);
                cell.lines(list, r, knob_labels.get(knob), null, palette.label);
                if (knob != deck.knob) {
                    cell.lines(list, r, null, valueText(b.of(knob), &buf), palette.label);
                    continue;
                }
                cell.mark(list, r);
                // until the knob catches the value it sets, its own place, blinking
                if (!b.knob.caught) {
                    if (b.knob.place) |at| {
                        if (frame.blinkOn()) cell.lines(list, r, null, valueText(at, &buf), palette.label);
                        continue;
                    }
                }
                cell.lines(list, r, null, valueText(b.of(knob), &buf), palette.label);
            }
            for (presets) |p| {
                const r = cell.rect(targets.box(which, p.part));
                list.fill(r, palette.cell, whole);
                if (p.bottom) |bottom| cell.lines(list, r, p.top, bottom, palette.label) else cell.centred(list, r, p.top, palette.label);
                if (p.preset.holds(b.*)) cell.mark(list, r);
            }
            for (dimmed) |d| {
                const r = cell.rect(targets.box(which, d.part));
                list.fill(r, palette.cell, whole);
                cell.centred(list, r, d.text, palette.dim);
            }
            const lock = cell.rect(targets.box(which, .lock));
            list.fill(lock, palette.cell, whole);
            cell.centred(list, lock, lock_label, palette.label);
            if (b.locked) {
                cell.mark(list, lock);
                darkAround(list, cell.rect(targets.panel(which)), lock);
            }
        }

        /// The background's ink at the overlay's dark over `p`, but for `keep`, in four pieces.
        fn darkAround(list: *List, p: Rect, keep: Rect) void {
            const dark = layout.overlay_dark;
            const p_right = @as(i32, p.x) + p.w;
            const p_bottom = @as(i32, p.y) + p.h;
            const k_right = @as(i32, keep.x) + keep.w;
            const k_bottom = @as(i32, keep.y) + keep.h;
            list.fill(.{ .x = p.x, .y = p.y, .w = p.w, .h = @intCast(keep.y - p.y) }, palette.background, dark);
            list.fill(.{ .x = p.x, .y = @intCast(k_bottom), .w = p.w, .h = @intCast(p_bottom - k_bottom) }, palette.background, dark);
            list.fill(.{ .x = p.x, .y = keep.y, .w = @intCast(keep.x - p.x), .h = keep.h }, palette.background, dark);
            list.fill(.{ .x = @intCast(k_right), .y = keep.y, .w = @intCast(p_right - k_right), .h = keep.h }, palette.background, dark);
        }

        /// A brake's or start's time: seconds to two places, "INSTANT" at none. The longest a time can
        /// be is its row's in core's settings table, which fits the characters.
        pub fn valueText(ms: u32, out: *[value_chars]u8) []const u8 {
            if (ms == 0) return instant;
            const hundredths = (@as(u32, ms) + 5) / 10;
            return std.fmt.bufPrint(out, "{d}.{d:0>2} S", .{ hundredths / 100, hundredths % 100 }) catch unreachable;
        }

        const testing = std.testing;
        const Cmd = draw.Cmd;
        const Times = overlay_times.Times;

        const milli = std.time.ns_per_ms;
        /// A time well past the clock's start, and a panel adjusted then.
        const t0: u64 = 100 * std.time.ns_per_s;
        const up: Times = (Times{}).adjust(t0);
        /// A frame with the panel whole, the blink on; and the same with the blink off.
        const whole_on: Frame = .{ .lit_ns = t0 + 500 * milli, .refresh = 0 };
        const whole_off: Frame = .{ .lit_ns = t0 + 500 * milli, .refresh = layout.blink_frames };

        /// What a run of glyphs says, spaces left out.
        fn said(list: *const List, c: Cmd, out: []u8) []const u8 {
            const run = c.run();
            for (list.placed()[run.first..][0..run.count], out[0..run.count]) |p, *o| o.* = @intCast(p.glyph);
            return out[0..run.count];
        }

        /// Whether the list has a text inside `r` that says `text`.
        fn hasText(list: *const List, r: targets.Box, text: []const u8) bool {
            var buf: [draw.text.run_most]u8 = undefined;
            for (list.items()) |c| {
                if (c.op != .glyphs or !r.holds(c.rect.x, c.rect.y)) continue;
                if (std.mem.eql(u8, said(list, c, &buf), text)) return true;
            }
            return false;
        }

        /// Whether the list has a fill of `ink` at `cover` exactly `r`.
        fn hasFill(list: *const List, r: Rect, ink: draw.Ink, cover: u8) bool {
            for (list.items()) |c| {
                if (c.op == .fill and c.ink == ink and c.cover == cover and std.meta.eql(c.rect, r)) return true;
            }
            return false;
        }

        /// The mark along a part's foot.
        fn markOf(deck: layout.Deck, part: targets.Part) Rect {
            const r = targets.box(deck, part);
            return .{ .x = r.x, .y = r.y + 38, .w = r.w, .h = 2 };
        }

        test "never adjusted: each deck's flank block alone, brake, start and lift as in force" {
            var list: List = .empty;
            build(&list, &.{ .{}, .{ .vinyl = .{ .times = .{ .brake_ms = 1_200, .start_ms = 5_000 } } } }, whole_on);
            // a cell and six texts a deck
            try testing.expectEqual(@as(usize, 2 * 7), list.items().len);
            try testing.expect(hasFill(&list, .{ .x = 8, .y = 60, .w = 104, .h = 112 }, palette.cell, whole));
            try testing.expect(hasText(&list, targets.opener(.right), "LIFT"));
            try testing.expect(hasText(&list, targets.opener(.left), "INSTANT"));
            try testing.expect(hasText(&list, targets.opener(.right), "BRAKE"));
            try testing.expect(hasText(&list, targets.opener(.right), "1.20S"));
            try testing.expect(hasText(&list, targets.opener(.right), "5.00S"));
        }

        test "popping: the box alone, out of the deck's outer edge, eased; no text until it is whole" {
            var list: List = .empty;
            const deck: PanelView = .{ .overlay = up };
            // half the pop's time: 1 - (1/2)^2 = 3/4 of 264
            build(&list, &.{ deck, deck }, .{ .lit_ns = t0 + 75 * milli, .refresh = 0 });
            const got = list.items();
            try testing.expectEqual(@as(usize, 2 * 8), got.len);
            try testing.expect(hasFill(&list, .{ .x = 120, .y = 60, .w = 198, .h = 296 }, palette.panel, whole));
            // the right deck's from its right edge
            try testing.expect(hasFill(&list, .{ .x = 416 + 66, .y = 60, .w = 198, .h = 296 }, palette.panel, whole));
            // a moment in, a sliver; a moment from whole, all of it to the pixel
            list.reset();
            build(&list, &.{ deck, .{} }, .{ .lit_ns = t0 + 1 * milli, .refresh = 0 });
            try testing.expectEqual(@as(u16, 4), list.items()[7].rect.w);
            list.reset();
            build(&list, &.{ deck, .{} }, .{ .lit_ns = t0 + 149 * milli, .refresh = 0 });
            try testing.expectEqual(@as(u16, 264), list.items()[7].rect.w);
            // shrinking back the same way
            list.reset();
            build(&list, &.{ deck, .{} }, .{ .lit_ns = t0 + 1_575 * milli, .refresh = 0 });
            try testing.expectEqual(@as(u16, 198), list.items()[7].rect.w);
        }

        test "whole, JOG MODE held: LIFT, under BRAKE, the knob's mark on it and its value" {
            var list: List = .empty;
            const deck: PanelView = .{ .vinyl = .{ .times = .{ .lift_ms = 250 } }, .overlay = up, .knob = .lift };
            build(&list, &.{ deck, .{} }, whole_on);
            try testing.expect(hasText(&list, targets.box(.left, .lift), "LIFT"));
            try testing.expect(hasText(&list, targets.box(.left, .lift), "0.25S"));
            try testing.expect(hasFill(&list, markOf(.left, .lift), palette.chosen, whole));
            try testing.expect(!hasFill(&list, markOf(.left, .brake), palette.chosen, whole));
            try testing.expect(hasText(&list, targets.opener(.left), "0.25S"));
        }

        test "whole: brake and start, the knob's marked; the preset in force marked; the fractions and BEAT dim; the lock" {
            var list: List = .empty;
            const deck: PanelView = .{ .vinyl = .{ .times = .{ .brake_ms = 700, .start_ms = 700 } }, .overlay = up, .knob = .start };
            build(&list, &.{ deck, .{} }, whole_on);
            try testing.expect(hasText(&list, targets.box(.left, .brake), "BRAKE"));
            try testing.expect(hasText(&list, targets.box(.left, .brake), "0.70S"));
            try testing.expect(hasText(&list, targets.box(.left, .start), "0.70S"));
            try testing.expect(hasFill(&list, markOf(.left, .start), palette.chosen, whole));
            try testing.expect(!hasFill(&list, markOf(.left, .brake), palette.chosen, whole));
            // TURNTABLE is 0.70 s each: marked, and no other preset
            try testing.expect(hasFill(&list, markOf(.left, .turntable), palette.chosen, whole));
            try testing.expect(!hasFill(&list, markOf(.left, .immediate), palette.chosen, whole));
            try testing.expect(hasText(&list, targets.box(.left, .power), "POWEROFF"));
            try testing.expect(hasText(&list, targets.box(.left, .power), "SLOWON"));
            // the fractions, in the dim ink
            var buf: [draw.text.run_most]u8 = undefined;
            var fractions: usize = 0;
            for (list.items()) |c| {
                if (c.op != .glyphs or c.ink != palette.dim) continue;
                const text = said(&list, c, &buf);
                if (text.len == 3 and text[1] == '/') fractions += 1;
            }
            try testing.expectEqual(@as(usize, 3), fractions);
            try testing.expect(hasText(&list, targets.box(.left, .one), "1"));
            try testing.expect(hasText(&list, targets.box(.left, .beat), "BEAT"));
            try testing.expect(hasText(&list, targets.box(.left, .lock), "LOCK"));
            try testing.expect(!hasFill(&list, markOf(.left, .lock), palette.chosen, whole));
            // nothing dark
            for (list.items()) |c| try testing.expect(c.cover == whole);
        }

        test "until the knob catches its value, its row shows the knob's own place, on the blink" {
            var list: List = .empty;
            const deck: PanelView = .{ .vinyl = .{ .times = .{ .brake_ms = 700, .start_ms = 2_000 }, .knob = .{ .place = 3_100, .caught = false } }, .overlay = up };
            build(&list, &.{ deck, .{} }, whole_on);
            try testing.expect(hasText(&list, targets.box(.left, .brake), "3.10S"));
            try testing.expect(!hasText(&list, targets.box(.left, .brake), "0.70S"));
            try testing.expect(hasText(&list, targets.box(.left, .start), "2.00S"));
            // the blink off: nothing on the brake's value line, its label still there
            list.reset();
            build(&list, &.{ deck, .{} }, whole_off);
            try testing.expect(!hasText(&list, targets.box(.left, .brake), "3.10S"));
            try testing.expect(!hasText(&list, targets.box(.left, .brake), "0.70S"));
            try testing.expect(hasText(&list, targets.box(.left, .brake), "BRAKE"));
            // caught: the value, steady, on or off
            var caught = deck;
            caught.vinyl.knob.caught = true;
            list.reset();
            build(&list, &.{ caught, .{} }, whole_off);
            try testing.expect(hasText(&list, targets.box(.left, .brake), "0.70S"));
        }

        test "locked: the whole panel dark but the lock's toggle, which is marked; the flank block dark; popping, the box dark" {
            var list: List = .empty;
            const deck: PanelView = .{ .vinyl = .{ .locked = true }, .overlay = up };
            build(&list, &.{ deck, .{} }, whole_on);
            const dark = layout.overlay_dark;
            try testing.expect(hasFill(&list, markOf(.left, .lock), palette.chosen, whole));
            // the panel 120..384 by 60..356, the lock 256..376 by 116..156
            try testing.expect(hasFill(&list, .{ .x = 120, .y = 60, .w = 264, .h = 56 }, palette.background, dark));
            try testing.expect(hasFill(&list, .{ .x = 120, .y = 156, .w = 264, .h = 200 }, palette.background, dark));
            try testing.expect(hasFill(&list, .{ .x = 120, .y = 116, .w = 136, .h = 40 }, palette.background, dark));
            try testing.expect(hasFill(&list, .{ .x = 376, .y = 116, .w = 8, .h = 40 }, palette.background, dark));
            try testing.expect(hasFill(&list, .{ .x = 8, .y = 60, .w = 104, .h = 112 }, palette.background, dark));
            // the dark comes after everything of the panel, so it is over it: the last of the left
            // panel's commands is dark
            var last: ?Cmd = null;
            for (list.items()) |c| {
                if (cell.rect(targets.panel(.left)).x <= c.rect.x and c.rect.x < 400) last = c;
            }
            try testing.expectEqual(dark, last.?.cover);
            // popping, locked: the box and the dark over it
            list.reset();
            build(&list, &.{ deck, .{} }, .{ .lit_ns = t0 + 75 * milli, .refresh = 0 });
            try testing.expect(hasFill(&list, .{ .x = 120, .y = 60, .w = 198, .h = 296 }, palette.background, dark));
        }

        test "a brake's or start's time is in seconds to two places, INSTANT at none" {
            var buf: [value_chars]u8 = undefined;
            try testing.expectEqualStrings("INSTANT", valueText(0, &buf));
            try testing.expectEqualStrings("0.70 S", valueText(700, &buf));
            try testing.expectEqualStrings("5.00 S", valueText(5_000, &buf));
            // to the nearest hundredth
            try testing.expectEqualStrings("0.01 S", valueText(5, &buf));
            try testing.expectEqualStrings("1.00 S", valueText(999, &buf));
            try testing.expectEqualStrings("65.54 S", valueText(std.math.maxInt(u16), &buf));
            // the longest a row keeps fits
            for (std.enums.values(vinyl.Knob)) |knob| _ = valueText(vinyl.most(knob), &buf);
        }
    };
}
