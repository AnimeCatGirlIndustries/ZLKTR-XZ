//! When a deck's brake, start and lift panel is out, from two times the controller holds:
//! when it last began to grow, and when it was last adjusted. The controller moves them, and
//! takes a touch on the panel only while it is whole; the scene draws the box as far as it has
//! grown (docs/components/deck/spec/screen.md, "The brake, start and lift panel").
const std = @import("std");

pub fn Of(comptime N: type) type {
    return struct {
        const layout = N.layout;

        /// How long the panel stays after its last adjustment, and how long a pop takes.
        pub const hide_ns: u64 = layout.overlay_hide_ns;
        pub const pop_ns: u64 = layout.overlay_pop_ns;

        /// A deck's overlay in time: when it last began to grow, and when it was last adjusted (a
        /// knob's turn, or a touch on the whole panel). Monotonic nanoseconds. The controller holds
        /// it and moves it (`adjust`); the scene reads how far it has grown. That it hides is not
        /// held: it shrinks from `adjusted_ns + hide_ns`.
        pub const Times = struct {
            shown_ns: u64 = 0,
            /// 0 is never adjusted: the panel is gone, whatever the clock says.
            adjusted_ns: u64 = 0,

            /// How far the panel has grown at `t_ns`: 0 is gone, `pop_ns` whole. It grows from
            /// `shown_ns` and shrinks from `adjusted_ns + hide_ns`, a pop's time each way, and is
            /// the less of the two.
            pub fn grown(self: Times, t_ns: u64) u64 {
                if (self.adjusted_ns == 0) return 0;
                const in = @min(t_ns -| self.shown_ns, pop_ns);
                const gone = self.adjusted_ns + hide_ns + pop_ns;
                const out = @min(gone -| t_ns, pop_ns);
                return @min(in, out);
            }

            /// Whether the panel is whole at `t_ns`: its targets are live then and only then.
            pub fn whole(self: Times, t_ns: u64) bool {
                return self.grown(t_ns) == pop_ns;
            }

            /// The times after an adjustment at `t_ns`. One that comes once the shrink has begun
            /// starts a grow from where the panel is: from nothing if it had gone.
            pub fn adjust(self: Times, t_ns: u64) Times {
                const shrinking = self.adjusted_ns == 0 or t_ns >= self.adjusted_ns + hide_ns;
                return .{
                    .shown_ns = if (shrinking) t_ns - self.grown(t_ns) else self.shown_ns,
                    .adjusted_ns = @max(t_ns, self.adjusted_ns),
                };
            }
        };

        const testing = std.testing;

        const ms = std.time.ns_per_ms;
        /// A time well past the clock's start.
        const t0: u64 = 100 * std.time.ns_per_s;

        test "never adjusted, the panel is gone whatever the clock" {
            const never: Times = .{};
            try testing.expectEqual(@as(u64, 0), never.grown(0));
            try testing.expectEqual(@as(u64, 0), never.grown(1 * std.time.ns_per_s));
            try testing.expectEqual(@as(u64, 0), never.grown(t0));
        }

        test "adjusted once: it grows over a pop, stays whole until the hide, then shrinks over a pop and is gone" {
            const once = (Times{}).adjust(t0);
            try testing.expectEqual(Times{ .shown_ns = t0, .adjusted_ns = t0 }, once);
            try testing.expectEqual(@as(u64, 0), once.grown(t0));
            try testing.expectEqual(@as(u64, 50 * ms), once.grown(t0 + 50 * ms));
            try testing.expect(!once.whole(t0 + 149 * ms));
            try testing.expect(once.whole(t0 + 150 * ms));
            try testing.expect(once.whole(t0 + 1_500 * ms));
            try testing.expectEqual(@as(u64, 100 * ms), once.grown(t0 + 1_550 * ms));
            try testing.expectEqual(@as(u64, 0), once.grown(t0 + 1_650 * ms));
            try testing.expectEqual(@as(u64, 0), once.grown(t0 + 60_000 * ms));
        }

        test "adjusted while up, it stays: still growing, or whole, it keeps when it was shown" {
            const once = (Times{}).adjust(t0);
            const growing = once.adjust(t0 + 100 * ms);
            try testing.expectEqual(Times{ .shown_ns = t0, .adjusted_ns = t0 + 100 * ms }, growing);
            try testing.expect(growing.whole(t0 + 150 * ms));
            const later = growing.adjust(t0 + 1_000 * ms);
            try testing.expectEqual(t0, later.shown_ns);
            try testing.expect(later.whole(t0 + 2_500 * ms));
            try testing.expect(!later.whole(t0 + 2_501 * ms));
        }

        test "adjusted on its way in, it grows back from where it is; adjusted once gone, from nothing" {
            const once = (Times{}).adjust(t0);
            // 100 ms into the shrink it is 50 ms grown; it goes on from there, whole 100 ms later
            const caught = once.adjust(t0 + 1_600 * ms);
            try testing.expectEqual(@as(u64, 50 * ms), caught.grown(t0 + 1_600 * ms));
            try testing.expectEqual(@as(u64, 90 * ms), caught.grown(t0 + 1_640 * ms));
            try testing.expect(caught.whole(t0 + 1_700 * ms));
            // at the hide itself the shrink has begun, and it is still whole: no jump
            const at_hide = once.adjust(t0 + 1_500 * ms);
            try testing.expect(at_hide.whole(t0 + 1_500 * ms));
            // gone, it starts from nothing
            const again = once.adjust(t0 + 10_000 * ms);
            try testing.expectEqual(Times{ .shown_ns = t0 + 10_000 * ms, .adjusted_ns = t0 + 10_000 * ms }, again);
            try testing.expectEqual(@as(u64, 0), again.grown(t0 + 10_000 * ms));
        }
    };
}
