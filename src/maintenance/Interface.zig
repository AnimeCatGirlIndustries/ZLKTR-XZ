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
/// The row that the model's question is about, read only while it has one.
about: operation.Row = .power_off,

/// What the operation has come to, for the model: to be said before an input is taken and
/// before a frame is made. A question whose row can no longer be taken ends.
pub fn told(it: *Interface, seen: *const screen.Seen, now: u64) void {
    const rows = screen.tabRows(seen);
    @memcpy(it.model.tab_rows[0..rows.len], &rows);
    ui.progressed(&it.model, screen.progressOf(seen), .from(now));
    const question = &it.model.question;
    if (question.state == .stands and !seen.state.takes(it.about))
        ui.questioned(&it.model, .{ .number = question.number, .ended = true, .ended_at = .from(now) });
}

/// One input taken: what it asks of the operation, if anything. A row that asks first puts its
/// question up, and is asked for by the yes.
pub fn take(it: *Interface, state: *const operation.State, input: *const ui.Input) ?operation.Input {
    var effects: ui.Effects = .{};
    ui.step(scene, &it.model, input, &effects);
    for (effects.slice()) |effect| switch (effect.what) {
        .row => {
            const row = screen.pressed(@fromBackingInt(@intCast(effect.of.tab)), effect.of.row) orelse continue;
            if (!state.takes(row)) continue;
            if (screen.asks(row) == null) return .{ .row = row };
            it.about = row;
            ui.questioned(&it.model, .{ .number = it.model.question.number + 1, .came_at = input.at, .can = true });
        },
        // the model answers the question that stands, and `about` is that one's
        .answered => if (effect.of.row == 1) return .{ .row = it.about },
        .read => return .read,
        // no tool here can be stopped by a person, and there is no browser
        .stop, .up, .previous, .next, .refresh, .enter, .eject, .load, .part, .cancel => {},
    };
    return null;
}

/// The frame at `now`, painted into `picture`.
pub fn paint(it: *Interface, seen: *const screen.Seen, now: u64, picture: *Picture) void {
    const at: Mono = .from(now);
    const up = screen.progressOf(seen) != .none;
    const question = it.model.question.showing(at);
    scene.screen.build(&it.list, .{
        .menu = if (up) null else it.page.menu(seen, @fromBackingInt(@intCast(it.model.tab)), it.model.scroll),
        .progress = if (up) it.page.progress(seen, now, ui.progressTakes(it.model.progress_at, at)) else null,
        .question = if (question == .none) null else .{
            .words = screen.asks(it.about).?,
            .ended = question == .ended,
            .takes = it.questionTakes(at),
        },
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

/// When the picture changes with nothing but the time: each second while a tool runs, when a
/// button comes to take a press, and when a question that ended has said why.
pub fn changes(it: *const Interface, now: u64) ?u64 {
    const question = &it.model.question;
    return switch (it.model.progress) {
        .none => switch (question.showing(.from(now))) {
            .none => null,
            .stands => if (it.questionTakes(.from(now))) null else question.came_at.value() + guard_ns,
            .ended => question.ended_at.value() + said_ns,
        },
        .ended => if (ui.progressTakes(it.model.progress_at, .from(now))) null else it.model.progress_at.value() + guard_ns,
        .runs, .stoppable, .stopping => now + std.time.ns_per_s,
    };
}

/// Whether the question's act takes a press: no deck has a panel here to lie over it.
fn questionTakes(it: *const Interface, at: Mono) bool {
    return ui.questionTakes(scene, it.model.question, &@splat(.{}), at);
}

const said_ns = @as(u64, core.constants.ui.question_said_ms) * std.time.ns_per_ms;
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
        return h.it.take(&h.state, &.happened(.from(h.now), .action, .{ .action = action }));
    }

    fn touches(h: *Hand, on: ui.Target) ?operation.Input {
        h.it.told(&h.seen(), h.now);
        const box = scene.targets.boxOf(on);
        return h.it.take(&h.state, &.happened(.from(h.now), .touch, .{ .phase = .press, .place = .{ .x = @intCast(box.x + 2), .y = @intCast(box.y + 2) } }));
    }
};

test "a finger on a row and the encoder's push ask the same; a row that only says asks nothing" {
    var h: Hand = .{};
    try testing.expectEqual(operation.Input{ .row = .read }, h.touches(.{ .kind = .menu_row, .index = 0 }).?);
    for ([_]u8{ 1, 2 }) |says| try testing.expect(h.touches(.{ .kind = .menu_row, .index = says }) == null);
    // the next tab, down to its last row, and the push
    try testing.expect(h.touches(.{ .kind = .menu_tab, .index = 1 }) == null);
    for (0..3) |_| try testing.expect(h.does(.go_down) == null);
    // which asks first: two pushes are a CANCEL, and a turn and a push the yes
    try testing.expect(h.does(.activate) == null);
    h.now += guard_ns;
    for (0..2) |_| try testing.expect(h.does(.activate) == null);
    try testing.expectEqual(.none, h.it.model.question.showing(.from(h.now)));
    // the mark again, and then the row
    for (0..2) |_| try testing.expect(h.does(.activate) == null);
    h.now += guard_ns;
    for (0..2) |_| try testing.expect(h.does(.go_right) == null);
    try testing.expectEqual(operation.Input{ .row = .power_off }, h.does(.activate).?);
}

test "the first push shows the mark and does nothing else, and the next takes the row that the menu opens on" {
    var h: Hand = .{};
    try testing.expect(h.does(.activate) == null);
    try testing.expectEqual(operation.Input{ .row = .read }, h.does(.activate).?);
}

test "a question's act waits for the guard, and one whose row can no longer be taken ends, says why for its time and is never a yes" {
    const act: ui.Target = .{ .kind = .question, .index = @backingInt(scene.targets.QuestionPart.act) };
    var h: Hand = .{};
    _ = h.touches(.{ .kind = .menu_tab, .index = 1 });
    // a dim row asks nothing
    h.state.inputs = false;
    try testing.expect(h.touches(.{ .kind = .menu_row, .index = 0 }) == null);
    try testing.expect(h.it.changes(h.now) == null);
    h.state.inputs = true;
    try testing.expect(h.touches(.{ .kind = .menu_row, .index = 0 }) == null);
    try testing.expect(h.touches(act) == null);
    try testing.expectEqual(@as(?u64, h.now + guard_ns), h.it.changes(h.now));
    h.now += guard_ns;
    try testing.expect(h.it.changes(h.now) == null);
    h.state.inputs = false;
    try testing.expect(h.touches(act) == null);
    try testing.expectEqual(@as(?u64, h.now + said_ns), h.it.changes(h.now));
    h.state.inputs = true;
    try testing.expect(h.touches(act) == null);
    h.now += said_ns;
    try testing.expect(h.it.changes(h.now) == null);
    // the next is another question, and its yes is its own row's
    try testing.expect(h.touches(.{ .kind = .menu_row, .index = 1 }) == null);
    h.now += guard_ns;
    try testing.expectEqual(operation.Input{ .row = .to_maintenance }, h.touches(act).?);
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

test "the picture is the menu's, its question's over it or the progress's, whole each time: what was painted before leaves nothing" {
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
    _ = h.touches(.{ .kind = .menu_tab, .index = 1 });
    h.it.paint(&h.seen(), h.now, picture);
    _ = h.touches(.{ .kind = .menu_row, .index = 2 });
    h.it.paint(&h.seen(), h.now, again);
    try testing.expect(!std.mem.eql(u32, picture, again));
    _ = h.does(.back);
    h.it.paint(&h.seen(), h.now, again);
    try testing.expectEqualSlices(u32, picture, again);
}
