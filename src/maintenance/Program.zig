//! The maintenance program as it runs: one ring, one loop. What happens is given to the
//! operation's step (zlktr-tools) as its inputs, and each effect the step gives is carried out
//! here. Nothing here decides; nothing here waits but the loop's one wait, and the start of the
//! display's thread, which is short. The spec:
//! docs/components/maintenance/spec/README.md, "The processes".
const std = @import("std");
const os = @import("os");
const board = @import("board");
const devices = @import("devices");
const tools = @import("zlktr_tools");
const core = @import("zlktr_core");
const Attempt = @import("Attempt.zig");
const Follow = @import("Follow.zig");
const Hands = @import("Hands.zig");
const Interface = @import("Interface.zig");
const Started = @import("started.zig").Started;
const screen = @import("screen.zig");

const Backlight = devices.lights.Backlight;
const linux = std.os.linux;
const log = std.log.scoped(.maintenance);
const operation = tools.operation;

const Program = @This();

/// Where a run's files are, in the kernel's RAM: they last as long as the kernel that runs.
const files: Follow.Files = .{ .note = "/run/maintenance.tool", .progress = "/run/maintenance.progress", .output = "/run/maintenance.output" };
/// There while an attempt at the display has not ended well.
const mark_path = "/run/maintenance.display";
/// Held by the one copy that runs.
const lock_path = "/run/maintenance.lock";

/// What the program beats, and the longest it sleeps.
const beat_ns = std.time.ns_per_s;
/// How often the light's level is raised while it comes up: a refresh of the panel's.
const rise_every_ns = 16 * std.time.ns_per_ms;

/// The tools as they are started.
fn commandOf(tool: operation.Tool) Follow.Command {
    return switch (tool) {
        .read => .{ .path = "/sbin/zlktr-state" },
        .load_release => .{ .path = "/sbin/zlktr-load", .args = &.{ "--slot", "a" } },
        .unload => .{ .path = "/sbin/zlktr-load", .args = &.{"--unload"} },
    };
}

/// The ring's words: the hands', then these.
const Word = enum {
    signals,
    watch,
    tool,
    display,
    timer,
    light,

    fn of(word: Word) u64 {
        return Hands.words + @as(u64, @backingInt(word));
    }
};

const ring_entries = 64;

comptime {
    // every word out at once, and the closes and opens the input devices ask beside their polls
    std.debug.assert(ring_entries >= Hands.words + std.enums.values(Word).len);
}

/// The copy that the supervisor started, which is this one's parent: it beats, and may ask.
supervised: bool,
started: Started,
state: operation.State = .{},
interface: Interface = .{},
follow: Follow = .{ .files = files },
hands: ?Hands = null,
attempt: Attempt,
/// What the panel shows, once it shows this run's.
display: ?Attempt.Shown = null,
/// The picture being painted, and the one that is in the panel's memory.
next: Interface.Picture = undefined,
shown: Interface.Picture = undefined,
/// Something happened that the picture may say.
dirty: bool = true,
/// When the picture changes with nothing but the time.
repaint_at: ?u64 = null,
/// What the flash holds, by the last read, and its text, which it points into.
flash: ?tools.said.State = null,
flash_text: [16 * 1024]u8 = undefined,
flash_memory: [16 * 1024]u8 = undefined,
/// When another's tool was first seen at work.
busy_at: u64 = 0,
/// The light on its way up, and when its next level is due.
light: ?Backlight = null,
light_at: u64 = 0,
/// The light's file, open once it was to be put out, and whether that was asked of the kernel.
light_fd: ?i32 = null,
put_out: bool = false,
next_beat: u64 = 0,
signals: i32,
watch: i32,
timer: i32,
out: std.EnumArray(Word, bool) = .initFill(false),
over: bool = false,

/// One copy of the program, from its start to its end: the process's status.
pub fn run(program: *Program) u8 {
    const supervised = os.process.parent() == os.power.supervisor_pid;
    if (!alone(supervised)) return 1;
    program.open(supervised) catch |e| {
        log.err("the program cannot run: {t}", .{e});
        return 1;
    };
    program.loop() catch |e| {
        log.err("the program cannot go on: {t}", .{e});
        return 1;
    };
    log.info("ends", .{});
    return 0;
}

/// Take the program's lock, kept to its end. The supervised copy beats and waits for one started
/// by hand to end, since it would only be started again; the one started by hand says so and ends.
fn alone(supervised: bool) bool {
    const fd = os.sys.open(lock_path, .{ .ACCMODE = .RDWR, .CREAT = true }, 0o600) orelse {
        log.err("{s} cannot be opened", .{lock_path});
        return false;
    };
    var said = false;
    while (!os.flock.take(fd)) {
        if (!said) log.warn("another copy runs already", .{});
        said = true;
        if (!supervised) return false;
        os.heartbeat.touch();
        os.sys.sleepNs(beat_ns);
    }
    return true;
}

fn open(program: *Program, supervised: bool) !void {
    if (supervised) os.heartbeat.touch();
    var line: [os.cmdline.line_max]u8 = undefined;
    program.* = .{
        .supervised = supervised,
        .started = .of(os.cmdline.read(&line) orelse ""),
        .attempt = Attempt.of(&program.shown) orelse return error.NoCounter,
        .signals = try os.signals.open(&.{ .TERM, .INT }),
        .watch = os.watch.open("/run") orelse return error.NoWatch,
        .timer = os.timer.open() orelse return error.NoTimer,
    };
}

fn loop(program: *Program) !void {
    var io = try linux.IoUring.init(ring_entries, 0);
    defer io.deinit();

    var noted: [96]u8 = undefined;
    const tool: ?operation.Tool = if (program.follow.find(&noted)) |name| std.meta.stringToEnum(operation.Tool, name) orelse unknown: {
        // another build's: it is then as any tool started elsewhere, by the lock if it takes it
        log.warn("a tool that this program does not know is still at work, started by an earlier run", .{});
        program.follow.forget();
        break :unknown null;
    } else null;
    if (tool) |t| log.info("{t} is still at work, started by an earlier run", .{t});
    program.busy_at = os.sys.monotonicNs();
    program.give(.{ .begin = .{ .marked = os.sys.exists(mark_path), .noted = tool, .busy = program.another() == true } });

    while (!program.over) {
        program.turn();
        if (program.over) break;
        try program.arm(&io);
        var cqes: [ring_entries]linux.io_uring_cqe = undefined;
        for (cqes[0..try os.uring.wait(&io, &cqes)]) |cqe| program.completed(cqe);
    }
}

/// What the time leaves, and the picture.
fn turn(program: *Program) void {
    const now = os.sys.monotonicNs();
    if (now >= program.next_beat) {
        program.next_beat = now + beat_ns;
        if (program.supervised) os.heartbeat.touch();
        program.look();
        if (program.hands) |*hands| hands.beat(program);
    }
    if (program.hands) |*hands| hands.late(now, program);
    if (program.state.due()) |due| if (now >= due) {
        program.look();
        program.give(.time);
    };
    // a level asked while the light is still being put out could be overtaken by that
    if (program.light) |*light| if (now >= program.light_at and !program.out.get(.light)) {
        light.rise(Backlight.Files{}, now);
        program.light_at = now + rise_every_ns;
        if (light.state == .up) program.light = null;
    };
    program.show(now);
}

/// The next time something is to be done with nothing but the time.
fn wakesAt(program: *const Program) u64 {
    var at = program.next_beat;
    if (program.state.due()) |due| at = @min(at, due);
    if (program.hands) |*hands| if (hands.due()) |due| {
        at = @min(at, due);
    };
    if (program.light != null and !program.out.get(.light)) at = @min(at, program.light_at);
    if (program.display != null) if (program.repaint_at) |due| {
        at = @min(at, due);
    };
    return at;
}

fn arm(program: *Program, io: *linux.IoUring) !void {
    if (program.hands) |*hands| try hands.arm(io);
    try program.poll(io, .signals, program.signals);
    try program.poll(io, .watch, program.watch);
    if (program.follow.held) |held| try program.poll(io, .tool, held);
    if (program.state.display == .tried) try program.poll(io, .display, program.attempt.told);
    os.timer.set(program.timer, program.wakesAt());
    try program.poll(io, .timer, program.timer);
    // the one call of the light's that can wait behind a commit on the card: a worker's
    if (program.light_fd) |fd| if (program.state.dark and !program.out.get(.light) and !program.put_out) {
        const sqe = try io.get_sqe();
        sqe.prep_write(fd, "0\n", 0);
        sqe.user_data = Word.light.of();
        sqe.flags |= linux.IOSQE_ASYNC;
        program.out.set(.light, true);
        program.put_out = true;
    };
}

fn poll(program: *Program, io: *linux.IoUring, word: Word, fd: i32) !void {
    if (program.out.get(word)) return;
    _ = try io.poll_add(word.of(), fd, linux.POLL.IN);
    program.out.set(word, true);
}

fn completed(program: *Program, cqe: linux.io_uring_cqe) void {
    if (program.hands) |*hands| if (hands.has(cqe.user_data)) return hands.completed(cqe, program);
    const word: Word = @fromBackingInt(@intCast(cqe.user_data - Hands.words));
    program.out.set(word, false);
    switch (word) {
        .signals => while (os.signals.next(program.signals)) |_| {
            log.info("told to end", .{});
            program.give(.stop);
        },
        .watch => program.seeFiles(),
        .tool => program.toolEnded(),
        .display => {
            _ = os.sys.taken(program.attempt.told);
            switch (program.attempt.became) {
                .used => |shown| {
                    program.display = shown;
                    program.give(.{ .display = .used });
                    log.info("the display is in use", .{});
                },
                .lost => {
                    log.warn("the display is lost: its first picture was not shown", .{});
                    program.give(.{ .display = .lost });
                },
                .failed => program.give(.{ .display = .failed }),
            }
        },
        .timer => _ = os.sys.taken(program.timer),
        .light => if (cqe.res < 0) log.warn("the light could not be put out", .{}),
    }
}

/// One input of a person's: the interface's step, and what it leaves for the operation.
pub fn given(program: *Program, input: *const core.ui.Input) void {
    program.interface.told(&program.seen(), os.sys.monotonicNs());
    program.dirty = true;
    if (program.interface.take(&program.state, input)) |asked| {
        if (asked == .row) program.look();
        program.give(asked);
    }
}

fn seen(program: *const Program) screen.Seen {
    return .{ .started = program.started, .flash = program.flash, .state = &program.state, .line = program.follow.line, .busy_at = program.busy_at };
}

/// The picture, when it may be another than the one that stands: painted in memory, and the rows
/// that changed copied to the panel's.
fn show(program: *Program, now: u64) void {
    const display = program.display orelse return;
    if (!program.dirty and now < program.repaint_at orelse return) return;
    program.dirty = false;
    program.paint(now, &program.next);
    for (0..Interface.height) |y| {
        const new = program.next[y * Interface.width ..][0..Interface.width];
        const old = program.shown[y * Interface.width ..][0..Interface.width];
        if (std.mem.eql(u32, new, old)) continue;
        old.* = new.*;
        display.put(y, new);
    }
    program.repaint_at = program.interface.changes(now);
}

fn paint(program: *Program, now: u64, picture: *Interface.Picture) void {
    const is = program.seen();
    program.interface.told(&is, now);
    program.interface.paint(&is, now, picture);
}

/// What happened to the files in RAM that are looked at: the tool's progress, and the tools' lock.
fn seeFiles(program: *Program) void {
    var buf: os.watch.Buffer align(4) = undefined;
    var events = os.watch.read(program.watch, &buf);
    while (events.next()) |event| {
        if (std.mem.eql(u8, event.name, std.fs.path.basename(files.progress))) {
            if (event.what != .written or !program.follow.heard()) continue;
            program.give(.line);
        } else if (std.mem.eql(u8, event.name, std.fs.path.basename(tools.lock.path))) program.look();
    }
}

/// Whether another's tool is at work, by the tools' lock: seen, and never tried. Looked at when the
/// watch says something of it, each second, as a lock taken on a file that is there is no event, and
/// before whatever may ask for a restart.
fn look(program: *Program) void {
    const busy = program.another() orelse return;
    if (busy == program.state.busy) return;
    log.info("{s}", .{if (busy) "a tool started elsewhere is at work" else "the tool started elsewhere has ended"});
    program.busy_at = os.sys.monotonicNs();
    program.give(.{ .busy = busy });
}

/// Whether a process that is not this program's tool has the lock; null when the kernel does not
/// say.
fn another(program: *const Program) ?bool {
    return switch (os.flock.look(tools.lock.path)) {
        .held => |by| by != program.follow.pid,
        .free => false,
        .unknown => null,
    };
}

fn toolEnded(program: *Program) void {
    const tool = program.state.run.?.tool;
    var result = program.follow.ended();
    if (tool == .read and result == .done) {
        program.flash = if (program.follow.output(&program.flash_text)) |text| tools.said.read(text, &program.flash_memory) else null;
        if (program.flash == null) {
            log.warn("what the flash holds was said in no form that is known here", .{});
            result = .died;
        }
    }
    const reason = if (program.follow.line) |line| line.reason orelse "" else "";
    log.info("{t}: {t} {s}", .{ tool, result, reason });
    // first, whether another's tool is at work: this one may be refused for that
    program.look();
    program.give(.{ .ended = result });
}

/// One thing that happened, to the operation's step; what it says is carried out in its order, and
/// then what became of that is given in turn.
fn give(program: *Program, input: operation.Input) void {
    const effects = operation.step(&program.state, os.sys.monotonicNs(), input);
    program.dirty = true;
    for (effects.all()) |effect| if (program.carryOut(effect)) |became| program.give(became);
}

/// What became of it, when that is known at once.
fn carryOut(program: *Program, effect: operation.Effect) ?operation.Input {
    switch (effect) {
        .write_mark => {
            const fd = os.sys.open(mark_path, .{ .ACCMODE = .WRONLY, .CREAT = true }, 0o600) orelse {
                log.warn("{s} cannot be written: no display is tried", .{mark_path});
                return .{ .mark = false };
            };
            os.sys.close(fd);
            return .{ .mark = true };
        },
        .remove_mark => _ = os.sys.unlink(mark_path),
        .open_display => {
            program.paint(os.sys.monotonicNs(), &program.shown);
            if (!program.attempt.start()) return .{ .display = .failed };
        },
        .light => |on| if (on) {
            program.light = .{};
            program.put_out = false;
        } else {
            program.light_fd = program.light_fd orelse os.sys.open(board.panel.light.path, .{ .ACCMODE = .WRONLY }, 0);
            if (program.light_fd == null) {
                log.warn("no picture of this run's is shown, and the light stays: {s} does not open", .{board.panel.light.path});
            } else log.info("the light goes out: no picture of this run's is shown", .{});
        },
        .open_inputs => {
            program.hands = .{ .first = 0 };
            program.hands.?.start() catch |e| {
                log.err("no input can be read: {t}", .{e});
                program.hands = null;
            };
        },
        .start => |tool| {
            if (tool == .read) program.flash = null;
            if (!program.follow.start(@tagName(tool), commandOf(tool))) {
                log.err("{t} could not be started", .{tool});
                return .{ .ended = .died };
            }
            log.info("starts {t}", .{tool});
        },
        .tell => {
            log.info("tells its tool to stop", .{});
            program.follow.tell(.TERM);
        },
        .kill => {
            log.info("ends its tool, which only reads", .{});
            program.follow.tell(.KILL);
        },
        .ask => |what| if (!program.ask(what)) {
            log.warn("no restart: there is no supervisor to ask, or it was not asked", .{});
            return .not_restarted;
        },
        .end => program.over = true,
    }
    return null;
}

/// Ask the supervisor for the end that is wanted. False when it was not asked.
fn ask(program: *const Program, what: operation.Ask) bool {
    if (!program.supervised) return false;
    log.info("asks the supervisor: {t}", .{what});
    return switch (what) {
        .player => os.power.askRestart(os.power.supervisor_pid, "normal"),
        .maintenance => os.power.askRestart(os.power.supervisor_pid, "maintenance"),
        .power_off => os.power.askPowerOff(os.power.supervisor_pid) == .SUCCESS,
    };
}
