//! Supervised processes: the deck program and the handful of helpers. Each is started, and
//! started again when it exits, by a restart policy. This is the machine alone: what state
//! a process is in, and what is to be done when it is due or has exited. Nothing here
//! starts, reads or writes anything: whoever performs a turn of the loop finds out what a
//! decision needs (`Found`), asks, and does what the answer says.
const std = @import("std");
const backoff = @import("backoff.zig");
const Service = @import("plan.zig").Service;

/// The most arguments a started process is given.
pub const max_args = 16;
/// The longest arguments file taken, in bytes.
pub const args_file_max = 1023;
/// The longest path a path file may name.
pub const path_max = 255;

/// Arguments from a file: one per line, empty lines passed over.
pub const FileArgs = struct {
    text: [args_file_max + 1]u8 = undefined,
    words: [max_args][:0]const u8 = undefined,
    n: usize = 0,

    pub const Parsed = enum {
        /// no file, or no argument in it
        none,
        taken,
        /// longer than `args_file_max` or more than `max_args` arguments
        refused,
    };

    pub fn parse(f: *FileArgs, file: []const u8) Parsed {
        f.n = 0;
        if (file.len > args_file_max) return .refused;
        @memcpy(f.text[0..file.len], file);
        var start: usize = 0;
        for (0..file.len + 1) |i| {
            if (i < file.len and f.text[i] != '\n') continue;
            if (i > start) {
                if (f.n == f.words.len) return .refused;
                f.text[i] = 0;
                f.words[f.n] = f.text[start..i :0];
                f.n += 1;
            }
            start = i + 1;
        }
        return if (f.n == 0) .none else .taken;
    }
};

/// The absolute path a path file names: its one line without the line's end, into `out`.
/// Null for an empty file, or one that is not one absolute path that fits.
pub fn namedBinary(file: []const u8, out: *[path_max + 1]u8) ?[:0]const u8 {
    const text = std.mem.trim(u8, file, " \t\n");
    if (text.len == 0 or text.len > path_max or text[0] != '/' or std.mem.indexOfAny(u8, text, " \t\n") != null) return null;
    @memcpy(out[0..text.len], text);
    out[text.len] = 0;
    return out[0..text.len :0];
}

/// What a supervised process is sent when the machine switches off: asked, then ended.
pub const Signal = enum { term, kill };

/// A child the supervisor reaped, and how it ended.
pub const Exit = struct {
    pid: u32,
    how: How,

    pub const How = union(enum) {
        /// It exited with this status.
        exited: u8,
        /// A signal ended it.
        killed: u8,
    };

    /// Status 0: a stop that was asked for.
    pub fn clean(e: Exit) bool {
        return e.how == .exited and e.how.exited == 0;
    }

    /// `exited with status <n>` or `killed by signal <n> (<NAME>)`.
    fn describe(e: Exit, buf: []u8) []const u8 {
        return switch (e.how) {
            .exited => |n| std.fmt.bufPrint(buf, "exited with status {d}", .{n}),
            .killed => |n| std.fmt.bufPrint(buf, "killed by signal {d} ({s})", .{ n, signalName(n) }),
        } catch buf[0..0];
    }
};

/// A signal's name, without SIG; `?` for one this list does not name.
fn signalName(n: u8) []const u8 {
    const names = [_][]const u8{ "?", "HUP", "INT", "QUIT", "ILL", "TRAP", "ABRT", "BUS", "FPE", "KILL", "USR1", "SEGV", "USR2", "PIPE", "ALRM", "TERM" };
    return if (n < names.len) names[n] else "?";
}

/// What a decision has to say and wants written: the lines for the log, how a process ended
/// for its exit file, and the diagnostic. Filled by the machine, carried out by whoever
/// performs the turn. Fixed room: what does not fit is left out and counted, and whoever
/// carries the report out says the count when it is not zero.
pub const Report = struct {
    pub const max_lines = 20;
    pub const line_max = path_max + 64;
    pub const max_files = 8;

    lines: [max_lines][line_max]u8 = undefined,
    line_len: [max_lines]u16 = undefined,
    n_lines: usize = 0,
    files: [max_files]File = undefined,
    n_files: usize = 0,
    diagnostic_text: [96]u8 = undefined,
    diagnostic_len: usize = 0,
    /// Lines, file writes and diagnostics that did not fit, or were too long to hold.
    left_out: usize = 0,

    pub const File = struct {
        path: [:0]const u8,
        text: [96]u8 = undefined,
        len: usize = 0,

        pub fn value(f: *const File) []const u8 {
            return f.text[0..f.len];
        }
    };

    pub fn line(r: *const Report, i: usize) []const u8 {
        return r.lines[i][0..r.line_len[i]];
    }

    /// What the screen is to show in place of the program, or null.
    pub fn diagnostic(r: *const Report) ?[]const u8 {
        return if (r.diagnostic_len == 0) null else r.diagnostic_text[0..r.diagnostic_len];
    }

    pub fn say(r: *Report, comptime fmt: []const u8, args: anytype) void {
        if (r.n_lines == max_lines) return r.leaveOut();
        const text = std.fmt.bufPrint(&r.lines[r.n_lines], fmt, args) catch return r.leaveOut();
        r.line_len[r.n_lines] = @intCast(text.len);
        r.n_lines += 1;
    }

    fn write(r: *Report, path: [:0]const u8, comptime fmt: []const u8, args: anytype) void {
        if (r.n_files == max_files) return r.leaveOut();
        const f = &r.files[r.n_files];
        f.path = path;
        f.len = (std.fmt.bufPrint(&f.text, fmt, args) catch return r.leaveOut()).len;
        r.n_files += 1;
    }

    fn show(r: *Report, comptime fmt: []const u8, args: anytype) void {
        r.diagnostic_len = (std.fmt.bufPrint(&r.diagnostic_text, fmt, args) catch return r.leaveOut()).len;
    }

    fn leaveOut(r: *Report) void {
        r.left_out += 1;
    }
};

pub const State = union(enum) {
    /// Not yet started, or down because the machine is switching off.
    stopped,
    running: u32,
    /// Waiting to restart at this time.
    pending: u64,
    /// Given up: left stopped, reported.
    failed,
    /// Due, but its hold file exists: started once the file is gone.
    held,
};

/// What was found for a process that is due, by whoever is about to start it.
pub const Found = struct {
    /// Its hold file exists.
    held: bool = false,
    /// Its arguments file's contents; empty with no file.
    args_text: []const u8 = "",
    /// The file its path file names (`namedBinary`), and whether that is an executable file;
    /// null when the path file names none.
    binary: ?Binary = null,

    pub const Binary = struct { path: [:0]const u8, executable: bool };
};

/// What to do with a process that is due.
pub const Launch = union(enum) {
    /// Nothing: it is held.
    held,
    /// Start this, with these arguments, in its service's group; then tell `ran`.
    start: struct { path: [:0]const u8, args: []const [:0]const u8 },
};

pub const Supervised = struct {
    service: Service,
    /// The deck program: the one the watchdog's gate and the diagnostic are about.
    is_program: bool,
    state: State = .stopped,
    /// When the present run was started; means something only while `running`.
    started: u64 = 0,
    policy: backoff.Policy = .{},

    /// Whether it is to be started now.
    pub fn due(it: *const Supervised, now: u64) bool {
        return switch (it.state) {
            .stopped, .held => true,
            .pending => |at| now >= at,
            .running, .failed => false,
        };
    }

    /// One that is due: held while its hold file exists, with one line on entering the hold
    /// and one on leaving it; else started with its file's arguments when it has a file and
    /// the file has any, and with the binary its path file names when that is usable. A file
    /// that is refused is said and the service's own stands. `args` holds the arguments
    /// taken from a file until the process is started.
    pub fn launch(it: *Supervised, found: Found, args: *FileArgs, report: *Report) Launch {
        const sv = it.service;
        if (sv.hold_file) |hold| {
            if (found.held) {
                if (it.state != .held) report.say("{s}: held while {s} exists", .{ sv.name, hold });
                it.state = .held;
                return .held;
            }
            if (it.state == .held) report.say("{s}: {s} is gone; starting", .{ sv.name, hold });
        }
        var start: @FieldType(Launch, "start") = .{ .path = sv.path, .args = sv.args };
        if (sv.args_file) |file| switch (args.parse(found.args_text)) {
            .none => {},
            .taken => start.args = args.words[0..args.n],
            .refused => report.say("{s}: {s} refused (over {d} bytes or {d} arguments)", .{ sv.name, file, args_file_max, max_args }),
        };
        if (sv.path_file) |file| if (found.binary) |binary| {
            // the process is named after its file, and the program is found by that name
            // (`pidof deck`, the checks): a file of another name is refused
            if (!std.mem.eql(u8, std.fs.path.basename(binary.path), sv.name)) {
                report.say("{s}: {s} refused ({s} is not named {s})", .{ sv.name, file, binary.path, sv.name });
            } else if (binary.executable) {
                start.path = binary.path;
                report.say("{s}: running {s}, named in {s}", .{ sv.name, binary.path, file });
            } else report.say("{s}: {s} refused ({s} is not an executable file)", .{ sv.name, file, binary.path });
        };
        return .{ .start = start };
    }

    /// It was started, as this process, at this time.
    pub fn ran(it: *Supervised, pid: u32, now: u64) void {
        it.state = .{ .running = pid };
        it.started = now;
    }

    /// A child exited. False when it is not this one. How it ended is said and, where the
    /// service has an exit file, written, every time. Then, unless the machine is switching
    /// off, what follows: only a failure counts toward giving it up; a clean exit (status 0)
    /// is a stop that was asked for, and it is started again after the shortest delay
    /// without being counted.
    pub fn exited(it: *Supervised, exit: Exit, now: u64, switching_off: bool, report: *Report) bool {
        if (it.state != .running or it.state.running != exit.pid) return false;
        const name = it.service.name;
        var how: [48]u8 = undefined;
        const said = exit.describe(&how);
        report.say("{s} {s}", .{ name, said });
        if (it.service.exit_file) |path| {
            const up = now / backoff.ms;
            report.write(path, "{s} at {d}.{d:0>3} s\n", .{ said, up / 1000, up % 1000 });
        }
        if (switching_off) {
            it.state = .stopped;
            return true;
        }
        const decision: backoff.Decision = if (exit.clean()) .{ .restart = it.policy.base } else it.policy.onExit(now);
        switch (decision) {
            .restart => |delay| {
                report.say("{s} {s}; restart in {d} ms", .{ name, if (exit.clean()) "exited cleanly" else "failed", delay / backoff.ms });
                it.state = .{ .pending = now + delay };
            },
            .escalate => {
                report.say("{s} keeps failing; escalating", .{name});
                it.state = .failed;
                if (it.is_program) report.show("{s} failed repeatedly", .{name});
            },
        }
        return true;
    }
};

const testing = std.testing;
const s = backoff.s;
const ms = backoff.ms;

/// What the performer of a turn does with one that is due, with a process number of the
/// test's own.
const Starter = struct {
    pids: u32 = 0,
    args: FileArgs = .{},
    report: Report = .{},
    /// What the last start was given.
    path: []const u8 = "",
    first_arg: []const u8 = "",

    fn start(st: *Starter, it: *Supervised, found: Found, now: u64) void {
        st.report = .{};
        switch (it.launch(found, &st.args, &st.report)) {
            .held => {},
            .start => |launch| {
                st.path = launch.path;
                st.first_arg = if (launch.args.len > 0) launch.args[0] else "";
                st.pids += 1;
                it.ran(st.pids, now);
            },
        }
    }

    fn said(st: *const Starter, text: []const u8) bool {
        return says(&st.report, text);
    }
};

fn says(report: *const Report, text: []const u8) bool {
    for (0..report.n_lines) |i| if (std.mem.eql(u8, report.line(i), text)) return true;
    return false;
}

fn failedAt(it: *Supervised, now: u64, report: *Report) void {
    report.* = .{};
    std.debug.assert(it.exited(.{ .pid = it.state.running, .how = .{ .exited = 1 } }, now, false, report));
}

const deck: Service = .{ .name = "deck", .path = "/usr/bin/deck", .cgroup = "rt" };

test "restarts after the delay, and the program given up shows the diagnostic" {
    var st: Starter = .{};
    var report: Report = .{};
    var it: Supervised = .{ .service = deck, .is_program = true };
    try testing.expect(it.due(0)); // not yet started
    st.start(&it, .{}, 0);
    const t0: u64 = 1000 * s;
    failedAt(&it, t0, &report);
    try testing.expect(says(&report, "deck exited with status 1"));
    try testing.expect(says(&report, "deck failed; restart in 500 ms"));
    try testing.expect(!it.due(t0 + 100 * ms)); // not yet
    try testing.expect(it.due(t0 + 600 * ms));
    st.start(&it, .{}, t0 + 600 * ms);
    try testing.expect(it.state == .running);
    // four more exits inside the minute, each restart delay honoured, and it is given up
    var at = t0 + 1 * s;
    for (0..4) |_| {
        failedAt(&it, at, &report);
        at += 9 * s; // past any delay, still inside the window
        if (it.due(at)) st.start(&it, .{}, at);
    }
    try testing.expect(it.state == .failed);
    try testing.expect(!it.due(at + 3600 * s));
    try testing.expect(says(&report, "deck keeps failing; escalating"));
    try testing.expectEqualStrings("deck failed repeatedly", report.diagnostic().?);
}

test "a service given up is said, with no diagnostic: the screen is the program's" {
    var st: Starter = .{};
    var report: Report = .{};
    var it: Supervised = .{ .service = .{ .name = "udhcpc", .path = "/sbin/udhcpc", .cgroup = "io" }, .is_program = false };
    var at: u64 = 1000 * s;
    st.start(&it, .{}, at);
    for (0..5) |_| {
        failedAt(&it, at, &report);
        at += 9 * s;
        if (it.due(at)) st.start(&it, .{}, at);
    }
    try testing.expect(it.state == .failed);
    try testing.expect(report.diagnostic() == null);
}

test "clean exits are restarted at the shortest delay and never give the program up" {
    var st: Starter = .{};
    var report: Report = .{};
    var it: Supervised = .{ .service = deck, .is_program = true };
    var at: u64 = 1000 * s;
    st.start(&it, .{}, at);
    // ten stops asked for inside a minute: each restarts after 500 ms
    for (0..10) |_| {
        report = .{};
        try testing.expect(it.exited(.{ .pid = it.state.running, .how = .{ .exited = 0 } }, at, false, &report));
        try testing.expectEqual(State{ .pending = at + 500 * ms }, it.state);
        try testing.expect(says(&report, "deck exited cleanly; restart in 500 ms"));
        try testing.expect(report.diagnostic() == null);
        at += 1 * s;
        st.start(&it, .{}, at);
    }
    // and none of them counted: the first failure after them waits the shortest delay
    failedAt(&it, at, &report);
    try testing.expectEqual(State{ .pending = at + 500 * ms }, it.state);
}

test "a hold file keeps the program stopped, uncounted, until it is gone, with one line each way" {
    var st: Starter = .{};
    var report: Report = .{};
    var it: Supervised = .{ .service = .{ .name = "deck", .path = "/usr/bin/deck", .hold_file = "/run/deck.hold", .cgroup = "rt" }, .is_program = true };
    var at: u64 = 1000 * s;
    st.start(&it, .{}, at);
    try testing.expect(it.state == .running);
    // the file appears and the program is stopped: at its restart it is held, and stays so
    try testing.expect(it.exited(.{ .pid = it.state.running, .how = .{ .exited = 0 } }, at, false, &report));
    at += 1 * s;
    st.start(&it, .{ .held = true }, at);
    try testing.expect(it.state == .held);
    try testing.expect(st.said("deck: held while /run/deck.hold exists"));
    for (0..30) |_| {
        at += 1 * s;
        try testing.expect(it.due(at)); // looked at every turn
        st.start(&it, .{ .held = true }, at);
        try testing.expect(it.state == .held);
        try testing.expectEqual(@as(usize, 0), st.report.n_lines); // said once
    }
    // gone: started at the next turn
    st.start(&it, .{}, at + 1 * s);
    try testing.expect(it.state == .running);
    try testing.expect(st.said("deck: /run/deck.hold is gone; starting"));
    try testing.expectEqualStrings("/usr/bin/deck", st.path);
}

test "how a process ended is said and written to its exit file, every time, a stop at switch-off too" {
    var st: Starter = .{};
    var report: Report = .{};
    var it: Supervised = .{ .service = .{ .name = "deck", .path = "/usr/bin/deck", .exit_file = "/run/deck.exit", .cgroup = "rt" }, .is_program = true };
    const t0: u64 = 123_456 * ms;
    st.start(&it, .{}, t0);
    try testing.expect(it.exited(.{ .pid = it.state.running, .how = .{ .killed = 11 } }, t0, false, &report));
    try testing.expect(says(&report, "deck killed by signal 11 (SEGV)"));
    try testing.expectEqualStrings("/run/deck.exit", report.files[0].path);
    try testing.expectEqualStrings("killed by signal 11 (SEGV) at 123.456 s\n", report.files[0].value());
    st.start(&it, .{}, t0 + 1 * s);
    report = .{};
    try testing.expect(it.exited(.{ .pid = it.state.running, .how = .{ .exited = 4 } }, t0 + 2 * s, false, &report));
    try testing.expect(says(&report, "deck exited with status 4"));
    try testing.expectEqualStrings("exited with status 4 at 125.456 s\n", report.files[0].value());
    // the machine switching off: said and written, and it stays down
    st.start(&it, .{}, t0 + 10 * s);
    report = .{};
    try testing.expect(it.exited(.{ .pid = it.state.running, .how = .{ .exited = 0 } }, t0 + 11 * s, true, &report));
    try testing.expectEqualStrings("exited with status 0 at 134.456 s\n", report.files[0].value());
    try testing.expectEqual(State.stopped, it.state);
    try testing.expectEqual(@as(usize, 1), report.n_lines); // no restart is spoken of
    try testing.expectEqualStrings("?", signalName(40));
}

test "an exit that is another process's is not this one's" {
    var st: Starter = .{};
    var report: Report = .{};
    var it: Supervised = .{ .service = deck, .is_program = true };
    st.start(&it, .{}, 0);
    try testing.expect(!it.exited(.{ .pid = it.state.running + 1, .how = .{ .exited = 1 } }, 1 * s, false, &report));
    try testing.expect(it.state == .running);
    try testing.expectEqual(@as(usize, 0), report.n_lines);
}

/// One argument more than is taken, one to a line.
const lines: [2 * (max_args + 1)]u8 = blk: {
    var out: [2 * (max_args + 1)]u8 = undefined;
    for (0..max_args + 1) |i| {
        out[2 * i] = 'a';
        out[2 * i + 1] = '\n';
    }
    break :blk out;
};

test "a path file starts another binary with the same arguments, and an unusable one is refused" {
    var st: Starter = .{};
    var it: Supervised = .{ .service = .{ .name = "deck", .path = "/usr/bin/deck", .args = &.{"--tone"}, .path_file = "/run/deck.path", .cgroup = "rt" }, .is_program = true };
    var named: [path_max + 1]u8 = undefined;
    // none: its own
    st.start(&it, .{}, 0);
    try testing.expectEqualStrings("/usr/bin/deck", st.path);
    try testing.expectEqualStrings("--tone", st.first_arg);
    // a binary named: it runs, with the same arguments, and the log says which
    const dev = namedBinary("/tmp/dev/deck\n", &named).?;
    st.start(&it, .{ .binary = .{ .path = dev, .executable = true } }, 1 * s);
    try testing.expect(st.said("deck: running /tmp/dev/deck, named in /run/deck.path"));
    try testing.expectEqualStrings("/tmp/dev/deck", st.path);
    try testing.expectEqualStrings("--tone", st.first_arg);
    // one that is not executable: refused, its own runs
    st.start(&it, .{ .binary = .{ .path = dev, .executable = false } }, 2 * s);
    try testing.expect(st.said("deck: /run/deck.path refused (/tmp/dev/deck is not an executable file)"));
    try testing.expectEqualStrings("/usr/bin/deck", st.path);
    // one of another name: the process would not be called deck; refused
    const other = namedBinary("/tmp/deck.dev", &named).?;
    st.start(&it, .{ .binary = .{ .path = other, .executable = true } }, 3 * s);
    try testing.expect(st.said("deck: /run/deck.path refused (/tmp/deck.dev is not named deck)"));
    try testing.expectEqualStrings("/usr/bin/deck", st.path);
}

test "a path file names one absolute path, or nothing" {
    var named: [path_max + 1]u8 = undefined;
    try testing.expectEqualStrings("/tmp/dev/deck", namedBinary("  /tmp/dev/deck\n", &named).?);
    // a relative path, more than one word, nothing, or a path that does not fit: not a path
    try testing.expect(namedBinary("deck.dev", &named) == null);
    try testing.expect(namedBinary("/tmp/a /tmp/b", &named) == null);
    try testing.expect(namedBinary("\n", &named) == null);
    const long: [path_max + 1]u8 = @splat('/');
    try testing.expect(namedBinary(&long, &named) == null);
    try testing.expect(namedBinary(long[0..path_max], &named) != null);
}

test "arguments from a file: one per line" {
    var f: FileArgs = .{};
    try testing.expectEqual(FileArgs.Parsed.none, f.parse(""));
    try testing.expectEqual(FileArgs.Parsed.none, f.parse("\n\n"));
    try testing.expectEqual(FileArgs.Parsed.taken, f.parse("--play=/tmp/stick/a b.wav\n\n--tone"));
    try testing.expectEqual(@as(usize, 2), f.n);
    try testing.expectEqualStrings("--play=/tmp/stick/a b.wav", f.words[0]);
    try testing.expectEqualStrings("--tone", f.words[1]);
    try testing.expectEqual(FileArgs.Parsed.taken, f.parse(lines[0 .. 2 * max_args]));
    try testing.expectEqual(FileArgs.Parsed.refused, f.parse(&lines));
    const long: [args_file_max + 1]u8 = @splat('a');
    try testing.expectEqual(FileArgs.Parsed.taken, f.parse(long[0..args_file_max]));
    try testing.expectEqual(FileArgs.Parsed.refused, f.parse(&long));
}

test "a service with an arguments file is started with the file's arguments, each time" {
    var st: Starter = .{};
    var it: Supervised = .{ .service = .{ .name = "deck", .path = "/usr/bin/deck", .args = &.{"--tone"}, .args_file = "/run/deck.args", .cgroup = "rt" }, .is_program = true };
    // no file: its own arguments
    st.start(&it, .{}, 0);
    try testing.expectEqualStrings("--tone", st.first_arg);
    // the file appears; the next start takes its arguments
    st.start(&it, .{ .args_text = "--play=/tmp/stick/position.wav\n" }, 1 * s);
    try testing.expectEqualStrings("--play=/tmp/stick/position.wav", st.first_arg);
    // the file goes; its own arguments again
    st.start(&it, .{}, 2 * s);
    try testing.expectEqualStrings("--tone", st.first_arg);
    // a file that is refused: one line, and its own arguments
    st.start(&it, .{ .args_text = &lines }, 3 * s);
    try testing.expect(st.said("deck: /run/deck.args refused (over 1023 bytes or 16 arguments)"));
    try testing.expectEqualStrings("--tone", st.first_arg);
}

test "a service with no arguments file is never given a file's arguments" {
    var st: Starter = .{};
    var it: Supervised = .{ .service = .{ .name = "deck", .path = "/usr/bin/deck", .args = &.{"--tone"}, .cgroup = "rt" }, .is_program = true };
    st.start(&it, .{ .args_text = "--play=x\n", .held = true }, 0);
    try testing.expectEqualStrings("--tone", st.first_arg);
    try testing.expect(it.state == .running); // nor held by a file it does not have
}

test "a report that is full counts what it leaves out, a line too long for it included" {
    var report: Report = .{};
    for (0..Report.max_lines) |i| report.say("line {d}", .{i});
    try testing.expectEqual(@as(usize, 0), report.left_out);
    report.say("one more", .{});
    report.say("and another", .{});
    try testing.expectEqual(Report.max_lines, report.n_lines);
    try testing.expectEqual(@as(usize, 2), report.left_out);
    try testing.expectEqualStrings("line 19", report.line(Report.max_lines - 1));

    var other: Report = .{};
    const long: [Report.line_max + 1]u8 = @splat('x');
    other.say("{s}", .{&long});
    try testing.expectEqual(@as(usize, 0), other.n_lines);
    try testing.expectEqual(@as(usize, 1), other.left_out);
    for (0..Report.max_files + 1) |_| other.write("/run/deck.exit", "exited", .{});
    try testing.expectEqual(Report.max_files, other.n_files);
    try testing.expectEqual(@as(usize, 2), other.left_out);
}
