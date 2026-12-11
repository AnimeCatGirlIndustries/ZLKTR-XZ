//! The pairing code's box: centred across both decks under the bands while a code stands,
//! the code large, the seconds it still stands and the tries left, and CANCEL; and for a few
//! seconds after it ends, why (docs/components/deck/spec/screen.md, "The pairing box").
//! What it shows is a `Pairing`, the screen's own, which the deck-net thread makes from
//! zlktr-core's table and publishes; where it is, and when it is up, are `targets`'.
//!
//! The digits are fills, seven to a figure in the way of a seven-segment display: the face's
//! 8 by 16 cannot be read across a booth, and fills need no page of their own.
const std = @import("std");
const draw = @import("zlktr_core").draw;
const core = @import("zlktr_core");

pub fn Of(comptime N: type) type {
    return struct {
        const layout = N.layout;
        const palette = N.palette;
        const face = N.face;
        const targets = N.targets;
        const cell = N.cell;
        const screen = N.screen;

        const Rect = draw.Rect;
        const List = screen.List;
        const whole = draw.cmd.whole;

        const pairs = core.ninep.pairs;

        /// What the screen draws of pairing: zlktr-core's view of its table, its times on the
        /// monotonic clock a frame's time is on, and the last desktop paired by its name.
        pub const Pairing = struct {
            /// The code's six digits, as values 0 to 9, while it is shown.
            code: ?[6]u8 = null,
            /// When the code stops standing.
            until_ns: u64 = 0,
            /// Wrong responses still allowed.
            tries: u8 = 0,
            /// Why the last code went away, and when.
            ended: ?Ended = null,
            ended_ns: u64 = 0,
            /// The last peer that paired.
            paired: ?core.ids.Uid = null,
            /// Its name, as its announcement gives it, once the deck has heard one: the network
            /// thread fills it where it publishes this.
            paired_name: [name_most]u8 = undefined,
            paired_name_len: u8 = 0,

            /// The longest name kept: discovery's.
            pub const name_most = core.discovery.name_most;

            pub fn pairedName(self: *const Pairing) []const u8 {
                return self.paired_name[0..self.paired_name_len];
            }

            /// Paired by it; its minute out; its tries spent; ended by a person at the deck
            /// (CANCEL).
            pub const Ended = pairs.Ended;

            /// What core's table says is to be drawn, with no name yet.
            pub fn of(view: pairs.View) Pairing {
                return .{ .code = view.code, .until_ns = view.until.value(), .tries = view.tries, .ended = view.ended, .ended_ns = view.ended_at.value(), .paired = view.paired };
            }
        };

        const prompt = "TYPE THIS CODE ON THE DESKTOP";
        const cancel = "CANCEL";
        /// Characters of the line under the code at its longest: "999 S LEFT  9 TRIES LEFT".
        const left_chars = 24;

        /// A figure's size, its strokes' width and the space between two.
        const figure_w = layout.pairing_figure_width;
        const figure_h = layout.pairing_figure_height;
        const stroke = layout.pairing_stroke;
        const figure_gap = layout.pairing_figure_gap;
        const digits = 6;

        /// The commands and glyphs of the box at its largest: its ground, the prompt, every
        /// segment of six eights, the line under them, CANCEL's cell and its word.
        pub const worst = struct {
            pub const commands = 1 + 1 + digits * 7 + 1 + 1 + 1;
            pub const glyphs = prompt.len + left_chars + cancel.len;
        };

        /// The box, if it is up at the frame's lit time, written into `list` over the menu.
        pub fn build(list: *List, pairing: *const Pairing, lit_ns: u64) void {
            const standing = pairing.code != null;
            const ended_ns: ?u64 = if (pairing.ended != null) pairing.ended_ns else null;
            if (!targets.pairingUp(standing, ended_ns, lit_ns)) return;
            const b = cell.rect(targets.pairing);
            list.fill(b, palette.panel, whole);
            const code = pairing.code orelse {
                // ended a moment ago: why, across the box's middle
                const why = switch (pairing.ended.?) {
                    .paired => "PAIRED",
                    .expired => "TIMED OUT",
                    .refused => "TOO MANY TRIES",
                    .cancelled => "CANCELLED",
                };
                const middle = b.y + @as(i16, @intCast((b.h - face.line) / 2));
                // paired, and the peer's name known: the name under it, as the face can draw it
                const name = pairing.pairedName();
                if (pairing.ended.? == .paired and name.len != 0) {
                    cell.centredAt(list, b, middle - face.line / 2 - layout.pairing_name_gap / 2, why, palette.label);
                    cell.centredAt(list, b, middle + face.line / 2 + layout.pairing_name_gap / 2, name, palette.label);
                } else cell.centredAt(list, b, middle, why, palette.label);
                return;
            };
            cell.centredAt(list, b, b.y + layout.pairing_prompt_top, prompt, palette.label);
            const row_w = digits * figure_w + (digits - 1) * figure_gap;
            var x: i16 = b.x + @as(i16, @intCast((b.w - row_w) / 2));
            for (code) |d| {
                figure(list, x, b.y + layout.pairing_figures_top, d);
                x += figure_w + figure_gap;
            }
            // the whole seconds still to run, rounded up, so it reads 0 only at the end
            const left_ns = pairing.until_ns -| lit_ns;
            const seconds = @min((left_ns + std.time.ns_per_s - 1) / std.time.ns_per_s, 999);
            var buf: [left_chars]u8 = undefined;
            const tries = @min(pairing.tries, 9);
            const line = std.fmt.bufPrint(&buf, "{d} S LEFT  {d} {s} LEFT", .{ seconds, tries, if (tries == 1) "TRY" else "TRIES" }) catch unreachable;
            cell.centredAt(list, b, b.y + layout.pairing_figures_top + figure_h + layout.pairing_left_gap, line, palette.label);
            const c = cell.rect(targets.pairingBox(.cancel));
            list.fill(c, palette.cell, whole);
            cell.centred(list, c, cancel, palette.label);
        }

        /// The segments of a figure, top, upper right, lower right, foot, lower left, upper left,
        /// middle; and which each digit lights.
        const segments = [7]Rect{
            .{ .x = 0, .y = 0, .w = figure_w, .h = stroke },
            .{ .x = figure_w - stroke, .y = 0, .w = stroke, .h = figure_h / 2 + stroke / 2 },
            .{ .x = figure_w - stroke, .y = figure_h / 2 - stroke / 2, .w = stroke, .h = figure_h / 2 + stroke / 2 },
            .{ .x = 0, .y = figure_h - stroke, .w = figure_w, .h = stroke },
            .{ .x = 0, .y = figure_h / 2 - stroke / 2, .w = stroke, .h = figure_h / 2 + stroke / 2 },
            .{ .x = 0, .y = 0, .w = stroke, .h = figure_h / 2 + stroke / 2 },
            .{ .x = 0, .y = figure_h / 2 - stroke / 2, .w = figure_w, .h = stroke },
        };

        /// A bit a segment, in `segments`' order from the lowest.
        const lit = [10]u7{
            0b0111111, 0b0000110, 0b1011011, 0b1001111, 0b1100110,
            0b1101101, 0b1111101, 0b0000111, 0b1111111, 0b1101111,
        };

        /// The digit `d` (0 to 9) as a figure, its top left at x, y.
        fn figure(list: *List, x: i16, y: i16, d: u8) void {
            const on = lit[@min(d, 9)];
            for (segments, 0..) |s, i| {
                if (on >> @intCast(i) & 1 == 0) continue;
                list.fill(.{ .x = x + s.x, .y = y + s.y, .w = s.w, .h = s.h }, palette.label, whole);
            }
        }

        const testing = std.testing;
        const t0: u64 = 100 * std.time.ns_per_s;

        /// The fills that are segments: those of the label's ink inside the box's digits' row.
        fn segmentCount(list: *const List) usize {
            var n: usize = 0;
            for (list.items()) |c| {
                if (c.op == .fill and c.ink == palette.label) n += 1;
            }
            return n;
        }

        test "no code and none ended a moment ago: no box" {
            var list: List = .empty;
            build(&list, &.{}, t0);
            try testing.expectEqual(@as(usize, 0), list.items().len);
            build(&list, &.{ .ended = .expired, .ended_ns = t0 - 10 * std.time.ns_per_s }, t0);
            try testing.expectEqual(@as(usize, 0), list.items().len);
        }

        test "a code standing: its box, the prompt, its six figures lit by segment, the seconds and tries left, CANCEL" {
            var list: List = .empty;
            const p: Pairing = .{ .code = .{ 1, 2, 3, 4, 5, 8 }, .until_ns = t0 + 42 * std.time.ns_per_s + 1, .tries = 3 };
            build(&list, &p, t0);
            const got = list.items();
            try testing.expectEqual(Rect{ .x = 160, .y = 156, .w = 480, .h = 224 }, got[0].rect);
            // 1, 2, 3, 4, 5, 8: two, five, five, four, five and seven segments
            try testing.expectEqual(@as(usize, 2 + 5 + 5 + 4 + 5 + 7), segmentCount(&list));
            // the first figure, a one, its two strokes down its right side
            try testing.expectEqual(Rect{ .x = 240 + 32, .y = 196, .w = 8, .h = 36 }, got[2].rect);
            // the line under the code: 42 s and a part, so 43 to come; three tries
            var buf: [left_chars]u8 = undefined;
            var found = false;
            for (got) |c| {
                if (c.op != .glyphs) continue;
                const run = c.run();
                for (list.placed()[run.first..][0..run.count], buf[0..run.count]) |g, *o| o.* = @intCast(g.glyph);
                if (std.mem.eql(u8, buf[0..run.count], "43SLEFT3TRIESLEFT")) found = true;
            }
            try testing.expect(found);
            // CANCEL's cell at the box's foot, its word last
            try testing.expectEqual(Rect{ .x = 320, .y = 332, .w = 160, .h = 40 }, got[got.len - 2].rect);
            // the box, the prompt, 28 segments, the line, CANCEL's cell and word
            try testing.expectEqual(@as(usize, 1 + 1 + 28 + 1 + 1 + 1), got.len);
        }

        test "the seconds count down to the frame's lit time, and read 0 only at the end" {
            var list: List = .empty;
            const p: Pairing = .{ .code = .{ 8, 8, 8, 8, 8, 8 }, .until_ns = t0, .tries = 1 };
            build(&list, &p, t0 - 1);
            try testing.expectEqual(@as(usize, worst.commands), list.items().len);
            try testing.expect(list.placed().len <= worst.glyphs);
        }

        test "paired, the peer's name known: PAIRED, and the name under it as it is" {
            var list: List = .empty;
            var p: Pairing = .{ .ended = .paired, .ended_ns = t0 };
            const name = "lee's laptop";
            @memcpy(p.paired_name[0..name.len], name);
            p.paired_name_len = name.len;
            build(&list, &p, t0);
            try testing.expectEqual(@as(usize, 3), list.items().len);
            const run = list.items()[2].run();
            var buf: [32]u8 = undefined;
            for (list.placed()[run.first..][0..run.count], buf[0..run.count]) |g, *o| o.* = @intCast(g.glyph);
            try testing.expectEqualStrings("lee'slaptop", buf[0..run.count]);
        }

        test "ended a moment ago: the box says why, and nothing else" {
            var list: List = .empty;
            build(&list, &.{ .ended = .refused, .ended_ns = t0 }, t0 + std.time.ns_per_s);
            try testing.expectEqual(@as(usize, 2), list.items().len);
            try testing.expectEqual(@as(u16, "TOOMANYTRIES".len), list.items()[1].run().count);
            list.reset();
            build(&list, &.{ .ended = .cancelled, .ended_ns = t0 }, t0);
            try testing.expectEqual(@as(u16, "CANCELLED".len), list.items()[1].run().count);
        }
    };
}
