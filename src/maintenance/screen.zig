//! What the maintenance program shows, as words: its menu's tabs and rows, and the progress of
//! a tool. Core's scene draws them and Core's `ui` says what an input does; here is what a row
//! is and what it says. Pure. The design: the umbrella's docs/design/screens/progress.md.
const std = @import("std");
const core = @import("zlktr_core");
const tools = @import("zlktr_tools");
const Started = @import("started.zig").Started;

const ui = core.ui;
const operation = tools.operation;
const Line = tools.progress.Line;

pub const Tab = enum { status, restart };

/// The one scene this program draws and hit-tests against.
pub const scene = @import("devices").screen.Of(std.enums.values(Tab).len);

const MenuRow = scene.menu.Row;
/// The most of a line that is a tool's words: no row of them is refused by the scene.
const words_most = @min(scene.progress.line_chars, core.draw.text.run_most);

/// The most rows a tab has: the status with the flash read.
const rows_most = 16;

/// What the screen is made from.
pub const Seen = struct {
    started: Started,
    /// What the last read of the flash said.
    flash: ?tools.said.State = null,
    state: *const operation.State,
    /// The last line of this program's tool, the running one or the last: never of another's.
    line: ?Line = null,
    /// When another's tool was first seen at work.
    busy_at: u64 = 0,
};

/// How the progress stands for Core's model.
pub fn progressOf(seen: *const Seen) ui.Progress {
    if (seen.state.asked != null or seen.state.atWork()) return .runs;
    return if (seen.state.last != null) .ended else .none;
}

/// How many rows each tab has, as Core's model is told.
pub fn tabRows(seen: *const Seen) [std.enums.values(Tab).len]u8 {
    var page: Page = .{};
    var rows: [std.enums.values(Tab).len]u8 = undefined;
    for (std.enums.values(Tab), &rows) |tab, *n| n.* = @intCast(page.menu(seen, tab, 0).rows.len);
    return rows;
}

/// What a press on a row asks for; null for a row that only says.
pub fn pressed(tab: Tab, row: usize) ?operation.Row {
    return switch (tab) {
        .status => if (row == 0) .read else null,
        .restart => if (row < ways.len) ways[row].row else null,
    };
}

/// The keys of either deck that do what a touch does (`Hands`), for a unit whose touch fails.
const keys = "SEARCH MOVES, MEMORY PRESSES, DELETE GOES BACK";

const ways = [_]struct { row: operation.Row, label: []const u8, value: []const u8 }{
    .{ .row = .to_player, .label = "PLAYER", .value = "RESTART INTO IT" },
    .{ .row = .to_maintenance, .label = "THIS MENU", .value = "RESTART INTO IT" },
    .{ .row = .power_off, .label = "POWER", .value = "SWITCH THE UNIT OFF" },
};

/// What is asked before a row is taken; null for one that is taken at once, as it changes
/// nothing and keeps the display.
pub fn asks(row: operation.Row) ?*const scene.question.Words {
    return switch (row) {
        .read => null,
        .to_player => &to_player,
        .to_maintenance => &to_maintenance,
        .power_off => &power_off,
    };
}

const Words = scene.question.Words;
const comes_back = "THE DISPLAY GOES DARK AND COMES BACK BY ITSELF";
const to_player: Words = .{ .what = headingOf(.to_player), .means = &.{comes_back}, .act = "RESTART" };
const to_maintenance: Words = .{ .what = headingOf(.to_maintenance), .means = &.{comes_back}, .act = "RESTART" };
const power_off: Words = .{
    .what = headingOf(.power_off),
    .means = &.{ "THE DISPLAY GOES DARK AND STAYS DARK", "PRESS REC/WAKE TO START THE UNIT AGAIN" },
    .act = "SWITCH OFF",
};

/// What a row does, above its question and its progress.
fn headingOf(row: operation.Row) []const u8 {
    return switch (row) {
        .read => "CHECK THE FLASH",
        .to_player => "RESTART INTO THE PLAYER",
        .to_maintenance => "RESTART INTO THIS MENU",
        .power_off => "SWITCH THE UNIT OFF",
    };
}

/// A frame's words, kept while it is built.
pub const Page = struct {
    rows: [rows_most]MenuRow = undefined,
    n: usize = 0,
    text: [2048]u8 = undefined,
    used: usize = 0,
    said: [scene.progress.said_most][]const u8 = undefined,
    n_said: usize = 0,

    const tab_names = names: {
        var names: [std.enums.values(Tab).len][]const u8 = undefined;
        for (std.enums.values(Tab), &names) |tab, *name| name.* = upper(@tagName(tab));
        const made = names;
        break :names made;
    };

    /// The menu at `tab`, scrolled by `scroll` rows.
    pub fn menu(page: *Page, seen: *const Seen, tab: Tab, scroll: u16) scene.menu.Shown {
        page.n = 0;
        page.used = 0;
        switch (tab) {
            .status => page.status(seen),
            .restart => for (ways) |way| page.add(.{ .label = way.label, .value = way.value, .touch = true, .dim = !seen.state.takes(way.row) }),
        }
        return .{ .tabs = &tab_names, .tab = @backingInt(tab), .scroll = scroll, .rows = page.rows[0..page.n] };
    }

    fn status(page: *Page, seen: *const Seen) void {
        // first, as it is where the mark comes up: the next push takes it
        page.add(.{ .label = "FLASH", .value = if (seen.flash == null) "CHECK IT" else "CHECK IT AGAIN", .touch = true, .dim = !seen.state.takes(.read) });
        // in sight at once, for whoever finds that a touch does nothing
        page.add(.{ .label = "KEYS", .value = keys });
        page.add(.{ .label = "STARTED", .value = if (seen.started.source) |source| switch (source) {
            .@"nand-a" => "BY THE LOADER, FROM KERNEL A",
            .@"nand-b" => "BY THE LOADER, FROM KERNEL B",
            .tftp => "BY THE LOADER, OVER THE NETWORK",
            .kexec => "BY THE KERNEL BEFORE IT",
        } else "--", .dim = seen.started.source == null });
        if (seen.started.why()) |why| page.add(.{ .label = "PLAYER", .value = switch (why) {
            .failed => "IT FAILED FIVE TIMES IN A MINUTE",
            .not_started => "IT DID NOT START",
        } });
        const flash = seen.flash orelse return;
        page.add(.{ .label = "WHAT THE FLASH HOLDS" });
        for (flash.regions) |*region| {
            if (page.n == rows_most - 1) break;
            page.add(.{ .label = page.upped(region.region), .value = page.holds(region) });
        }
        page.add(.{ .label = "VOLUMES", .value = if (!flash.volumes.laid_out) "NOT LAID OUT" else if (flash.volumes.cut.len != 0) "AN UPDATE OF ONE WAS CUT" else "LAID OUT" });
    }

    /// A region in a row: whether it is sound, then the name its content gives itself, where
    /// that is a build's. A volume's is a number that says nothing to a person.
    fn holds(page: *Page, region: *const tools.said.Entry) []const u8 {
        if (region.sha256 == null) return "NOT THERE";
        const sound: []const u8 = if (!region.whole or region.verified == false) "DAMAGED" else if (region.bytes == 0) "EMPTY" else if (region.verified == null) "READABLE" else "GOOD";
        const volume = tools.region.Region.of(region.region) orelse return sound;
        const name = region.name orelse return sound;
        if (volume.isVolume()) return sound;
        return page.print("{s}: {s}", .{ sound, name[0..@min(name.len, scene.menu.value_chars - sound.len - 2)] });
    }

    /// The progress at `now`, while there is one (`progressOf`).
    pub fn progress(page: *Page, seen: *const Seen, now: u64, takes: bool) scene.progress.Shown {
        page.used = 0;
        page.n_said = 0;
        const is = progressOf(seen);
        const state = seen.state;
        // a read that was killed is none of what is said here: another's tool may be at work
        const working = state.working();
        var shown: scene.progress.Shown = .{
            .heading = if (is == .ended) headingOf(state.last.?.row) else if (state.asked) |asked| headingOf(switch (asked) {
                .player => .to_player,
                .maintenance => .to_maintenance,
                .power_off => .power_off,
            }) else if (working) |run| headingOf(switch (run.tool) {
                .read => .read,
                .load_release, .unload => .to_player,
            }) else "STARTED ELSEWHERE",
            .is = is,
            .takes = takes,
        };
        if (is == .ended) {
            page.ending(state.last.?.row, state.last.?.how, seen.line);
            shown.said = page.said[0..page.n_said];
            return shown;
        }
        shown.keep = "KEEP THE UNIT ON";
        if (state.asked) |asked| {
            page.say(switch (asked) {
                .player, .maintenance => "THE UNIT RESTARTS. THE DISPLAY GOES DARK AND COMES BACK BY ITSELF",
                .power_off => "THE UNIT SWITCHES OFF",
            });
        } else {
            if (working != null) if (seen.line) |line| if (line.does == .reads) {
                if (line.region) |region| shown.step = cut(page.print("STEP {d} OF {d}: READS {s}", .{ line.step, line.steps, page.upped(region) }));
                if (line.of != 0) {
                    shown.bar = .{ .done = line.blocks, .of = line.of };
                    shown.figures = page.print("{d} OF {d} BLOCKS", .{ line.blocks, line.of });
                }
            };
            page.waited(state, working, now -| if (working) |run| run.line_at else seen.busy_at);
        }
        shown.said = page.said[0..page.n_said];
        return shown;
    }

    /// How long nothing new was said, once it is long: by this program's tool, or another's.
    fn waited(page: *Page, state: *const operation.State, working: ?operation.Run, ns: u64) void {
        // told at a stop of this program, or as it hung
        if (working) |run| if (run.told_at != null)
            return page.say(if (state.stop != .no) "IT IS BEING TOLD TO STOP" else "NOTHING NEW FOR 5 MIN. IT IS BEING TOLD TO STOP");
        const quiet_s = ns / std.time.ns_per_s;
        if (quiet_s <= 5) return;
        const alone = if (working == null) ". IT WAS STARTED ELSEWHERE AND IS LEFT ALONE" else "";
        // as many figures as the line has room for
        if (quiet_s < 600) return page.say(page.print("NOTHING NEW FOR {d} S{s}", .{ quiet_s, alone }));
        page.say(page.print("NOTHING NEW FOR {d} MIN{s}", .{ @min(quiet_s / 60, 999), alone }));
    }

    /// How what was begun has ended, the ends told apart by their first word; why, and what to
    /// do next. None of these tools changes the unit.
    fn ending(page: *Page, row: operation.Row, how: operation.How, line: ?Line) void {
        page.say(switch (how) {
            .done => "DONE",
            .refused, .not_made => "REFUSED. THIS RUN CHANGED NOTHING",
            .stopped, .hung => "STOPPED. NOTHING WAS CHANGED",
            .died => "IT ENDED WITH NO RESULT. NOTHING WAS CHANGED",
        });
        switch (how) {
            .done, .died => {},
            .refused, .stopped => if (line) |l| if (l.reason) |reason| page.say(page.upped(reason)),
            .hung => page.say("IT SAID NOTHING NEW FOR 5 MIN"),
            .not_made => page.say(if (row == .power_off) "THE UNIT CANNOT SWITCH OFF NOW" else "THE UNIT CANNOT RESTART NOW"),
        }
        if (row == .read) switch (how) {
            .stopped, .hung, .died => page.say("CHECK IT AGAIN"),
            .done, .refused, .not_made => {},
        };
    }

    fn add(page: *Page, row: MenuRow) void {
        page.rows[page.n] = row;
        page.n += 1;
    }

    fn say(page: *Page, text: []const u8) void {
        page.said[page.n_said] = text;
        page.n_said += 1;
    }

    fn print(page: *Page, comptime fmt: []const u8, args: anytype) []const u8 {
        const made = std.fmt.bufPrint(page.text[page.used..], fmt, args) catch return "--";
        page.used += made.len;
        return made;
    }

    /// A name or a reason as the face writes it here: capitals, and a dash or a line as a space.
    fn upped(page: *Page, text: []const u8) []const u8 {
        const made = page.print("{s}", .{cut(text)});
        for (@constCast(made)) |*c| c.* = switch (c.*) {
            '-', '_' => ' ',
            else => std.ascii.toUpper(c.*),
        };
        return made;
    }

    fn cut(text: []const u8) []const u8 {
        return text[0..@min(text.len, words_most)];
    }

    fn upper(comptime text: []const u8) []const u8 {
        const made = comptime made: {
            var buf: [text.len]u8 = undefined;
            _ = std.ascii.upperString(&buf, text);
            break :made buf;
        };
        return &made;
    }
};

const testing = std.testing;
const s = std.time.ns_per_s;

const a_flash: tools.said.State = .{
    .regions = &.{
        .{ .region = "loader-1", .sha256 = "a", .bytes = 1, .whole = true, .name = "U-Boot 2026.10 (Dec 01 2026 - 10:00:00 +0000) for the XDJ-XZ, and more", .verified = true },
        .{ .region = "loader-2", .sha256 = "a", .bytes = 1, .whole = true },
        .{ .region = "kernel_a", .sha256 = "a", .bytes = 1, .whole = true, .name = "release-1", .verified = false },
        .{ .region = "kernel_b", .sha256 = "a", .bytes = 1, .whole = false, .name = "recovery-1", .verified = true },
        .{ .region = "system", .sha256 = "a", .bytes = 1, .whole = true, .name = "0f0e0d0c" },
        .{ .region = "config" },
        .{ .region = "data", .sha256 = "a", .whole = true },
        .{ .region = "env", .sha256 = "a", .bytes = 1, .whole = true, .verified = true },
    },
    .control = &.{ "loader-1", "loader-1", null, null },
    .volumes = .{ .laid_out = true, .attachable = true, .attached = false, .bad_blocks = 0, .unclear_blocks = 0, .cut = &.{} },
};

fn valueOf(shown: scene.menu.Shown, label: []const u8) ?[]const u8 {
    for (shown.rows) |row| if (std.mem.eql(u8, row.label, label)) return row.value;
    return null;
}

test "the status: how the unit started, and after a read what each region holds, every word within its row" {
    var state: operation.State = .{ .inputs = true };
    var seen: Seen = .{ .started = .{ .source = .@"nand-b", .word = .failed }, .state = &state };
    var page: Page = .{};
    try testing.expectEqualStrings("IT FAILED FIVE TIMES IN A MINUTE", valueOf(page.menu(&seen, .status, 0), "PLAYER").?);
    try testing.expectEqual([2]u8{ 4, 3 }, tabRows(&seen));
    seen.flash = a_flash;
    const shown = page.menu(&seen, .status, 0);
    for ([_][2][]const u8{
        .{ "FLASH", "CHECK IT AGAIN" },
        .{ "STARTED", "BY THE LOADER, FROM KERNEL B" },
        .{ "LOADER 1", "GOOD: U-Boot 2026.10 (Dec 01 2026 - 10:00:00 +0000) fo" },
        .{ "LOADER 2", "READABLE" },
        .{ "KERNEL A", "DAMAGED: release-1" },
        .{ "KERNEL B", "DAMAGED: recovery-1" },
        .{ "SYSTEM", "READABLE" },
        .{ "CONFIG", "NOT THERE" },
        .{ "DATA", "EMPTY" },
        .{ "ENV", "GOOD" },
        .{ "VOLUMES", "LAID OUT" },
    }) |row| try testing.expectEqualStrings(row[1], valueOf(shown, row[0]).?);
    for (shown.rows) |row| try testing.expect(row.label.len <= 20 and (if (row.value) |value| value.len else 0) <= scene.menu.value_chars);
}

test "a row that takes a press is one that can be taken, and is dim while it cannot" {
    var state: operation.State = .{ .inputs = true };
    const seen: Seen = .{ .started = .{}, .state = &state, .flash = a_flash };
    for ([_]bool{ true, false }) |free| {
        state.busy = !free;
        for (std.enums.values(Tab)) |tab| {
            var page: Page = .{};
            for (page.menu(&seen, tab, 0).rows, 0..) |row, i| {
                try testing.expectEqual(pressed(tab, i) != null, row.touch);
                if (row.touch) try testing.expectEqual(!free, row.dim);
            }
        }
    }
}

test "each row of the restart tab asks first, in words the box has room for; the flash's check does not" {
    try testing.expect(asks(.read) == null);
    for (ways) |way| {
        const words = asks(way.row).?;
        try testing.expect(words.fit());
        try testing.expectEqualStrings(headingOf(way.row), words.what);
    }
    try testing.expectEqualStrings("SWITCH OFF", asks(.power_off).?.act);
}

test "a tool's progress: what was begun, its step, its bar, and how long it has said nothing" {
    var state: operation.State = .{ .inputs = true, .run = .{ .tool = .read, .line_at = 0 } };
    var seen: Seen = .{ .started = .{}, .state = &state };
    var page: Page = .{};
    try testing.expectEqual(ui.Progress.runs, progressOf(&seen));
    const begun = page.progress(&seen, 0, false);
    try testing.expectEqualStrings("CHECK THE FLASH", begun.heading);
    try testing.expectEqualStrings("KEEP THE UNIT ON", begun.keep);
    try testing.expect(begun.step.len == 0 and begun.bar == null and begun.said.len == 0);
    seen.line = .{ .tool = "zlktr-state", .step = 3, .steps = 8, .region = "kernel_a", .does = .reads, .blocks = 5, .of = 80 };
    const runs = page.progress(&seen, 5 * s, false);
    try testing.expectEqualStrings("STEP 3 OF 8: READS KERNEL A", runs.step);
    try testing.expectEqualStrings("5 OF 80 BLOCKS", runs.figures);
    try testing.expectEqual(@as(usize, 0), runs.said.len);
    try testing.expectEqualStrings("NOTHING NEW FOR 6 S", page.progress(&seen, 6 * s, false).said[0]);
    // another's beside it changes nothing of what is said of this program's
    state.busy = true;
    try testing.expectEqualStrings("NOTHING NEW FOR 6 S", page.progress(&seen, 6 * s, false).said[0]);
    // and with none, or one that was killed, nothing of it is said of another's
    for ([_]operation.State{ .{ .busy = true }, .{ .busy = true, .run = .{ .tool = .read, .line_at = 0, .told_at = 1 } } }) |others| {
        state = others;
        seen.busy_at = 1 * s;
        const other = page.progress(&seen, 8 * s, false);
        try testing.expectEqualStrings("STARTED ELSEWHERE", other.heading);
        try testing.expect(other.step.len == 0 and other.bar == null and other.figures.len == 0);
        try testing.expectEqualStrings("NOTHING NEW FOR 7 S. IT WAS STARTED ELSEWHERE AND IS LEFT ALONE", other.said[0]);
    }
    state = .{ .run = .{ .tool = .load_release, .line_at = 0, .told_at = 1 } };
    try testing.expectEqualStrings("NOTHING NEW FOR 5 MIN. IT IS BEING TOLD TO STOP", page.progress(&seen, 1, false).said[0]);
    state.stop = .asked;
    try testing.expectEqualStrings("IT IS BEING TOLD TO STOP", page.progress(&seen, 1, false).said[0]);
}

test "every state's words have room, an end says that nothing was changed, and no end says to keep the unit on" {
    const long: [tools.progress.reason_max]u8 = @splat('w');
    const line: Line = .{ .tool = "zlktr-state", .step = 1 << 31, .steps = 1 << 31, .region = "loader-1", .does = .refused, .blocks = 1 << 40, .of = 1 << 40, .reason = &long };
    var page: Page = .{};
    for (std.enums.values(operation.Row)) |row| for (std.enums.values(operation.How)) |how| {
        const state: operation.State = .{ .last = .{ .row = row, .how = how } };
        const shown = page.progress(&.{ .started = .{}, .state = &state, .line = line }, 1 << 60, true);
        try testing.expect(shown.fit() and shown.is == .ended and shown.keep.len == 0);
        try testing.expect(how == .done or std.mem.indexOf(u8, shown.said[0], "CHANGED") != null);
        // a check of the flash that came to no end of its own is to be made again
        const again = row == .read and (how == .stopped or how == .hung or how == .died);
        try testing.expectEqual(again, std.mem.eql(u8, shown.said[shown.said.len - 1], "CHECK IT AGAIN"));
    };
    var reads = line;
    reads.does = .reads;
    for ([_]operation.State{
        .{ .busy = true },
        .{ .asked = .player },
        .{ .asked = .maintenance },
        .{ .asked = .power_off },
        .{ .run = .{ .tool = .read, .line_at = 0 } },
        .{ .run = .{ .tool = .load_release, .line_at = 0, .told_at = 1 } },
        .{ .run = .{ .tool = .unload, .line_at = 0 } },
    }) |state| {
        const shown = page.progress(&.{ .started = .{}, .state = &state, .line = reads }, 1 << 60, false);
        try testing.expect(shown.fit() and shown.is == .runs and shown.heading.len != 0);
        try testing.expectEqualStrings("KEEP THE UNIT ON", shown.keep);
    }
}
