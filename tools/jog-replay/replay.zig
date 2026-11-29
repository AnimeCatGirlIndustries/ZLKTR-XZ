//! Audit scratch: real jog replies from the unit replayed through the program's own tracker,
//! platter state machine and deck render, at the deck thread's block cadence.
const std = @import("std");
const deck_lib = @import("deck");
const data = @import("data");
const engine = deck_lib.engine;
const arena_mod = deck_lib.arena;
const sample = arena_mod.sample;
const Tracker = deck_lib.jog.tracker.Tracker;
const tracker = deck_lib.jog.tracker;
const platter = engine.platter;
const block = engine.block;
const config = deck_lib.config;

const page_frames = 4096;
const A = arena_mod.Arena(.{ .pages = 64, .page_bytes = page_frames * sample.frame_bytes, .lanes = 2, .max_track_pages = 64, .filling = 2 });
var memory: [A.memory_bytes]u8 = undefined;
const block_ns: u64 = block.block_frames * std.time.ns_per_s / config.arena.rate;

pub fn main() !void {
    const playing = @import("mode").playing;
    var a: A = undefined;
    a.init(&memory);
    const quiet: [page_frames][2]i32 = @splat(.{ 1000, 1000 });
    var page: u32 = 0;
    while (page < 64) : (page += 1) {
        const ticket = a.take(0, page, .spare).fresh;
        sample.store(a.bytes(ticket).?, &quiet);
        std.debug.assert(a.publish(ticket) == .done);
    }
    var jog: Tracker = .{};
    var deck: engine.Deck = engine.deck.next(.{}, &jog, .{ .command = .{ .load = .{ .of = a.loaded(0), .frames = 64 * page_frames } } }, 0).deck;
    deck.track.loaded.at = .{ .frame = 32 * page_frames };
    const start_frame: f64 = 32 * page_frames;
    const first = data.replies[0];
    var wake: u64 = first.ns + 1_000_000;
    if (playing) {
        deck = engine.deck.next(deck, &jog, .{
            .reply = .{ .edges = .{ .play = true }, .ns = wake },
        }, wake).deck;
    }
    var i: usize = 0;
    var out: [block.block_frames][2]f32 = undefined;
    const end = data.replies[data.replies.len - 1].ns + 400_000_000;
    const base_count: f64 = @floatFromInt(first.count);
    var last_tag: platter.Tag = .free;
    std.debug.print("ms,state,platter_counts,platter_speed,deck_frames_moved,expected_frames,err_frames,step,correction,past_newest\n", .{});
    var deck_played_free: f64 = 0;
    while (wake < end) : (wake += block_ns) {
        while (i < data.replies.len and data.replies[i].ns <= wake) : (i += 1) {
            const r = data.replies[i];
            const reply: deck_lib.jog.reply.Reply = .{ .play = r.play, .cue = false, .down = r.down, .touch = r.touch, .count = r.count, .period = if (r.period == 0 or r.period == 0xffff) null else r.period };
            const edges = jog.feed(reply, r.ns, r.seq);
            const n = engine.deck.next(deck, &jog, .{ .reply = .{ .edges = edges, .ns = r.ns } }, wake);
            deck = n.deck;
        }
        const before: f64 = @as(f64, @floatFromInt(deck.track.loaded.at.fixed())) / 4294967296.0;
        const rendered = engine.deck.render(A, &a, &out, deck, &jog, wake);
        deck = rendered.deck;
        const tag: platter.Tag = deck.platter;
        const at: f64 = @as(f64, @floatFromInt(deck.track.loaded.at.fixed())) / 4294967296.0;
        if (tag == .free or tag == .nudge or tag == .spin) deck_played_free += at - before;
        const counts: f64 = @as(f64, @floatFromInt(rendered.platter_at.place)) / 65536.0 - base_count;
        const expected = counts * 12.25;
        const moved = at - start_frame;
        const ms: f64 = @as(f64, @floatFromInt(wake - first.ns)) / 1e6;
        std.debug.print("{d:.2},{t}{s},{d:.2},{d:.4},{d:.1},{d:.1},{d:.1},{d:.4},{d:.4},{d}\n", .{
            ms,                                 tag,      if (tag != last_tag) "*" else "", counts,                                                                                        @as(f64, @floatFromInt(rendered.platter_at.speed)) / @as(f64, @floatFromInt(deck_lib.sinc.position.unit)),
            moved,                              expected, moved - expected,                 @as(f64, @floatFromInt(rendered.step)) / @as(f64, @floatFromInt(deck_lib.sinc.position.unit)), @as(f64, @floatFromInt(rendered.correction)) / @as(f64, @floatFromInt(deck_lib.sinc.position.unit)),
            @intFromBool(rendered.past_newest),
        });
        last_tag = tag;
    }
}
