//! The maintenance program's interface: Core's model with no decks, what an input leaves for
//! the operation to do, and the picture of it. Pure: memory of its own and no call.
const std = @import("std");
const core = @import("zlktr_core");
const board = @import("board");
const operation = @import("zlktr_tools").operation;
const screen = @import("screen.zig");

const ui = core.ui;
const scene = screen.scene;
const Mono = core.units.MonoNs;

const Interface = @This();

pub const width = board.panel.width;
pub const height = board.panel.height;
pub const Picture = [@as(usize, width) * height]u32;

model: ui.Model = .alone,
list: scene.screen.List = .empty,
page: screen.Page = .{},

/// What the operation has come to, for the model: to be said before an input is taken and
/// before a frame is made.
pub fn told(it: *Interface, seen: *const screen.Seen, now: u64) void {
    const rows = screen.tabRows(seen);
    @memcpy(it.model.tab_rows[0..rows.len], &rows);
    ui.progressed(&it.model, screen.progressOf(seen), .from(now));
}

/// One input taken: what it asks of the operation, if anything.
pub fn take(it: *Interface, input: *const ui.Input) ?operation.Input {
    var effects: ui.Effects = .{};
    ui.step(scene, &it.model, input, &effects);
    for (effects.slice()) |effect| switch (effect.what) {
        .row => if (screen.pressed(@fromBackingInt(@intCast(effect.of.tab)), effect.of.row)) |row| return .{ .row = row },
        .read => return .read,
        // no tool here can be stopped by a person, no question is asked, and there is no browser
        .stop, .answered, .up, .previous, .next, .refresh, .enter, .eject, .load, .part, .cancel => {},
    };
    return null;
}

/// The frame at `now`, painted into `picture`.
pub fn paint(it: *Interface, seen: *const screen.Seen, now: u64, picture: *Picture) void {
    const at: Mono = .from(now);
    const up = screen.progressOf(seen) != .none;
    scene.screen.build(&it.list, .{
        .menu = if (up) null else it.page.menu(seen, @fromBackingInt(@intCast(it.model.tab)), it.model.scroll),
        .progress = if (up) it.page.progress(seen, now, ui.progressTakes(it.model.progress_at, at)) else null,
        .selection = ui.focused(scene, &it.model, at),
    }, .{ .lit_ns = now, .refresh = 0 });
    core.draw.reference.paint(
        .{ .w = width, .h = height, .pixels = picture },
        .{ .face = &scene.face.face, .page = scene.face.page, .palette = &scene.palette.built_in },
        it.list.items(),
        it.list.placed(),
        &.{},
    );
}

/// When the picture changes with nothing but the time, while a progress stands: each second,
/// and when its button comes to take a press.
pub fn changes(it: *const Interface, now: u64) ?u64 {
    return switch (it.model.progress) {
        .none => null,
        .ended => if (ui.progressTakes(it.model.progress_at, .from(now))) null else it.model.progress_at.value() + guard_ns,
        .runs, .stoppable, .stopping => now + std.time.ns_per_s,
    };
}

const guard_ns = @as(u64, core.constants.ui.question_guard_ms) * std.time.ns_per_ms;

const testing = std.testing;
const s = std.time.ns_per_s;

/// The interface over a state, an input at a time.
const Hand = struct {
    it: Interface = .{},
    state: operation.State = .{ .inputs = true, .display = .used },
    now: u64 = 1000 * s,

    fn seen(h: *const Hand) screen.Seen {
        return .{ .started = .{}, .state = &h.state };
    }

    fn does(h: *Hand, action: ui.Action) ?operation.Input {
        h.it.told(&h.seen(), h.now);
        return h.it.take(&.happened(.from(h.now), .action, .{ .action = action }));
    }

    fn touches(h: *Hand, on: ui.Target) ?operation.Input {
        h.it.told(&h.seen(), h.now);
        const box = scene.targets.boxOf(on);
        return h.it.take(&.happened(.from(h.now), .touch, .{ .phase = .press, .place = .{ .x = @intCast(box.x + 2), .y = @intCast(box.y + 2) } }));
    }
};

test "a finger on a row and the encoder's push ask the same; a row that only says asks nothing" {
    var h: Hand = .{};
    try testing.expectEqual(operation.Input{ .row = .read }, h.touches(.{ .kind = .menu_row, .index = 0 }).?);
    try testing.expect(h.touches(.{ .kind = .menu_row, .index = 1 }) == null);
    // the next tab, down to its last row, and the push
    try testing.expect(h.touches(.{ .kind = .menu_tab, .index = 1 }) == null);
    for (0..3) |_| try testing.expect(h.does(.go_down) == null);
    try testing.expectEqual(operation.Input{ .row = .power_off }, h.does(.activate).?);
}

test "while a tool runs nothing is asked; once it has ended BACK and its button give the end as read, after the guard" {
    var h: Hand = .{};
    h.state.run = .{ .tool = .read, .line_at = h.now };
    for ([_]ui.Action{ .activate, .back, .menu, .home }) |action| try testing.expect(h.does(action) == null);
    try testing.expectEqual(@as(?u64, h.now + s), h.it.changes(h.now));
    h.state.run = null;
    h.state.last = .{ .row = .read, .how = .done };
    try testing.expect(h.does(.back) == null);
    try testing.expectEqual(@as(?u64, h.now + guard_ns), h.it.changes(h.now));
    h.now += guard_ns;
    try testing.expectEqual(operation.Input.read, h.does(.back).?);
    try testing.expect(h.it.changes(h.now) == null);
    h.state.last = null;
    try testing.expectEqual(operation.Input{ .row = .read }, h.touches(.{ .kind = .menu_row, .index = 0 }).?);
}

test "the picture is the menu's or the progress's, whole each time: what was painted before leaves nothing" {
    const picture = try testing.allocator.create(Picture);
    defer testing.allocator.destroy(picture);
    const again = try testing.allocator.create(Picture);
    defer testing.allocator.destroy(again);
    var h: Hand = .{};
    h.it.told(&h.seen(), h.now);
    @memset(picture, 0);
    h.it.paint(&h.seen(), h.now, picture);
    h.state.run = .{ .tool = .read, .line_at = h.now };
    h.it.told(&h.seen(), h.now);
    @memset(again, 0xffffff);
    h.it.paint(&h.seen(), h.now, again);
    try testing.expect(!std.mem.eql(u32, picture, again));
    h.state.run = null;
    h.it.told(&h.seen(), h.now);
    h.it.paint(&h.seen(), h.now, again);
    try testing.expectEqualSlices(u32, picture, again);
}
