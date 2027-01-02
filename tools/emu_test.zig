//! Starts the emulator's machine on an initramfs (zig build test-deck) and says whether what
//! ran there did what was expected. The one way anything built for the deck is run. It is
//! given one start or several, each its own group of arguments with `--then` between them,
//! and runs them one after another: a start that fails does not keep the next from running,
//! and the status at the end is a failure if any start failed. Two kinds of start, by what
//! it is given:
//!
//!   --lock kernel.lock --variant NAME --xzk DIR EMULATOR --runs DIR --initramfs FILE
//!   --limit SECONDS --covers TEXT (--area AREA NAME...)...
//!   [--stick IMAGE --stick-tools APK --stick-container NAME] [--sound yes] [--picture yes]
//!
//!   --lock kernel.lock --variant NAME --xzk DIR EMULATOR --runs DIR --initramfs FILE
//!   --limit SECONDS --covers TEXT --area AREA --says TEXT... [--off-says TEXT...]
//!   [--also TEXT...] [--ends restart (--on-again-at TEXT | --switch stays-on) | --ends standby] [--never TEXT...]
//!   [--line-words TEXT] [--stays SECONDS] [--sound yes]
//!   [--picture yes] [--ssh-key FILE ((--ssh | --ssh-tty) COMMAND --ssh-says TEXT)... [--restarted-says TEXT...]]
//!
//! EMULATOR is `--emulator-lock emulator.lock --emulators DIR`: the emulator's command is the
//! build of the tag the lock names, in the store DIR (one directory a tag, each a checkout's
//! layout with its `.venv/bin/zlktr-emu`), and the run fails unless that build was made from the
//! lock's commit. Or `--zlktr-emu FILE`, the command itself: another build, which the lock does
//! not name.
//! `--variant` is which of the kernel build's variants the start boots (`utility`,
//! `recovery`): its kernel, and the emulator's device tree of that variant, whose
//! `/chosen/bootargs` is the command line.
//! `--limit` is how long the machine may take from its start to the last thing it is to say:
//! for the tests, the boot and every binary's budget (zbuild/tests.zig).
//! `--line-words` starts the kernel with TEXT at the end of its command line and the word `dev`
//! left out of it, in a copy of the tree made in the run directory (tools/tree_line.zig): what
//! a loader that reads the restart words gives a release without that word.
//! `--covers` is what the start is of all there is to run, said in its pass line: a run
//! narrowed to some areas or some cases never reads as the whole set. `--area` is the area
//! (zbuild/tests.zig) of the names after it, or of the start: a failure names the command
//! that runs that area again alone. A group that is only `--say TEXT` starts nothing and
//! says TEXT: what was asked for had nothing to run in it.
//!
//! It boots the kernel kernel.lock names, with the emulator's device tree from the same
//! build. The machine is started at once by the emulator project's command, whatever other
//! machines the host runs.
//!
//! Each start has a run directory of its own, made in `--runs`: the machine's sockets, its
//! console's log, and what this program told the machine's monitor with each answer, and
//! each question of it that was refused or had no answer that could be read (`monitor.log`).
//! A pass removes it, and so does a start with no emulator to run; any other failure keeps
//! it. A machine given no NAND image has a blank chip in the emulator's memory,
//! forgotten when the machine stops: what it writes there, as the recovery's start does, is
//! that start's alone. Starts that share a chip (`--nand`) share a file this run makes for
//! itself and removes at its end, so two runs at once never write one chip. A run ended by
//! SIGINT, SIGTERM or SIGHUP stops its machine and removes that file first.
//!
//! Every start has this program at the far end of each of the deck's microcontroller links
//! (the run directory's sockets `erp`, `mixer`, `jog-l`, `jog-r`), standing in for the
//! microcontrollers. The panel's update port has a socket too, which nothing here speaks on:
//! the deck has no link to it. The erp controller's reply says the power switch is on from
//! the start, and off once what the start is for has been said. The machine's first program
//! then turns the machine off, and the machine itself is asked whether its power is off (over
//! its monitor, the run directory's `qmp` socket).
//!
//! What else the far ends do is what a test asks for, by a line on the console beginning
//! `zlktr-far: ` (`Mark`, below): a microcontroller's reply, a touch on the panel, a pointing
//! device plugged, moved, pressed and pulled, a keyboard plugged, pressed and pulled, that a
//! link must have been sent a frame by the run's end, or a step to wait at until this program
//! has done what was asked before it. This program holds no script of its own. A marked line
//! it cannot read whole fails the run.
//!
//! The pointing device is QEMU's own `usb-mouse`, plugged and pulled over the machine's
//! monitor as the emulator project's interface gives it (`Pointer`): a device on `usb-bus.1`
//! in whichever of the two USB-A sockets is free, and its motion, buttons and wheel by the
//! monitor's `input-send-event`. Any start may be asked for it. The keyboard is QEMU's own
//! `usb-kbd`, plugged, pressed and pulled the same way (`Keyboard`).
//!
//! With `--stick`, a test may also ask for a USB stick in one of the machine's two USB-A
//! sockets: plugged, pulled, slowed, and checked at the run's end. The stick is IMAGE (an
//! exFAT volume behind a partition table, empty: zbuild/stick.zig), never IMAGE itself but a
//! copy of it for each socket, made in the run directory before the machine starts, so that
//! what a run writes to its stick, or leaves half written at a pull, stays in that run, and
//! the host's disk is not waited for while a test counts the machine's time to a plug. It is
//! plugged and pulled over the machine's monitor as the emulator project's README gives it,
//! and nothing else: a throttle group, the image as a block device under it, a `usb-storage`
//! device on `usb-bus.1` at port `1.1` or `1.2`; and the device, the block device and the
//! group taken away in that order. A stick a test says must be clean is checked once the run
//! is over, by the exFAT tools' own checker (the package APK, run in the container NAME): the
//! run fails unless that stick was pulled and its volume is clean.
//!
//! With `--sound yes`, this program is also at the far end of the machine's sound path, the
//! two links a deck's audio goes out on: it is connected to the run directory's `sound`
//! socket from the start, for the machine's life, and a test may ask that a link's clock be
//! held or let run, and that what a link is sent from one line to another (a take) be
//! silence, or a tone of a pitch and a level. The far end is told to send what it sees at
//! the first take and not before. What a take was to be is judged once the run is over,
//! from the frames the far end numbered: in stretches of frames that follow one another
//! with no word missing, so that an underrun, which the emulator's machine has whenever it
//! stands still, breaks a take into stretches and fails nothing by itself. A start without
//! `--sound` opens no socket and asks the far end for nothing; a test that asks for sound
//! in one fails the run. A first program's start may be given it too: what asks is then a
//! program of its root that is a test's (the quiet restart's hand).
//!
//! In any start a test may have what the deck program lights watched across a restart of
//! the program, and the display with it (`Quiet`). What moved is said at the run's end.
//!
//! With `--picture yes`, a test may ask for the machine's picture, what its display scans
//! out, and say what colour a pixel of it is to be: the picture is taken over the monitor
//! into the run's directory (`picture-N.ppm`), and what was wrong is said at the run's end.
//! Such a start is made with the emulator's `--gpu-logs`, and once a picture has been taken
//! the run fails unless the 3D core's stand-in refused nothing of what it was asked: a
//! refused operation is not done, and each is a line of the run directory's `gpu3d.log`. A
//! start without `--picture` is made without `--gpu-logs`; a test that asks for a picture in one
//! fails the run. In a first program's start what asks is a program of its root that is a
//! test's, as for the sound.
//!
//! With NAMEs, the initramfs is the tests' (tools/initramfs.zig), whose init
//! (tests/emulator/init.zig) runs each binary and writes how it ended to the console. It
//! passes only when the console says every NAME ended with status 0 and that all were run,
//! having started once, and the power is then off. The switch goes off at the init's last
//! line.
//!
//! A start declares how it ends. Unless told otherwise it ends with the power off: the
//! machine's monitor says `shutdown`. With `--ends restart` it ends with the machine starting
//! again, after everything it was to say: the power switch goes off as in any start, comes
//! back on when the console holds the `--on-again-at` TEXT, and the kernel, asked to power
//! off with the switch on, restarts the machine. With `--switch stays-on` instead, the power
//! switch is never moved: the first program itself asks for the restart (the supervisor sent
//! SIGTERM, or its program given up), every TEXT is a `--says` TEXT said before it, and
//! there is no `--off-says`.
//! With `--ends standby` the power switch is never moved either: once every `--says` TEXT is
//! said, the far end holds a deck's SHIFT and presses the second key, the console is to hold
//! every `--off-says` TEXT, and the erp controller is to take the supply with its switch
//! on (the monitor's `shutdown`): the machine's standby. Every key is then let go and the
//! second key pressed alone, and the start ends with the machine starting again. A
//! second start of the machine that was not declared, or that comes before what was to be
//! said, is a machine that reset, and fails.
//!
//! With `--says`, the initramfs's first program is the one under test (the supervisor). The
//! console is to hold every `--says` TEXT, each after the one before; then the switch goes
//! off, and the console is to hold every `--off-says` TEXT after those, in order; and every
//! `--also` TEXT anywhere (what another process says in its own time). It passes when it
//! holds them all, having started once, and the power is then off. A `--never` TEXT is one
//! the console may not hold at all: the run ends at it. With `--stays`, the switch goes off
//! only once the machine has stayed up that many seconds of its own clock after the last
//! `--says` TEXT: one that starts again in that time, or has said all of `--off-says` by
//! itself, fails.
//!
//! With `--ssh-key`, the machine is also asked over SSH, as root with that private key, once
//! every `--says` TEXT has been said and before the switch goes off: each COMMAND is run
//! there (`--ssh-tty`: with a terminal asked for) and what it writes, less the space around
//! it, is to be its `--ssh-says` TEXT exactly. The machine's SSH port is the one the
//! emulator forwards to this host's loopback (its `machine.json`). The server is waited for;
//! a command it runs is not tried twice.
//!
//! With `--restarted-says`, the last of those commands asks the machine for a restart (a
//! tool of the image's that has the kernel restart it), and the start is to see it through:
//! the machine starts again, once, and the console is to hold every `--restarted-says` TEXT
//! after the `--says` ones, in order; only then does the switch go off. The erp
//! controller's reply is given again at the second start, the switch on. A second start
//! before the questions were asked, or a third, is a machine that reset.
//!
//! Everything else is a failure, never a pass and never a skip, and of one of two kinds. A
//! machine that was not there to test: the emulator did not start it, or before its first
//! program was started a far end or the monitor could not be reached or it ended. Nothing of ours
//! ran, so the start is made once more; each such start is said, its run directory kept, and
//! a line added to `fell-over.log` beside the run directories (when, why, who ran it), so
//! that a machine or a host that falls over is seen and counted and never hidden by the
//! second try. Twice running, the status is 69. Everything else is a finding and is never
//! tried again: a kernel panic, a machine that reset and started again, a
//! monitor that stopped answering once our program had run, a step never acknowledged, a run directory whose path is too long for the machine's sockets,
//! the time limit, a binary with no result or another status, a
//! TEXT the console never held, a machine left on, a marked line that is malformed, a frame a
//! link was to be sent and was not, a light that moved under a watch. The machine is stopped
//! on every way out.
//!
//! Every start is on the emulator's counted clock: the machine's clock moves by the
//! instructions it runs, and the times this program guards are counted on it (`Guard`,
//! `Clock`), so the host's load runs none out.
//!
//! Everything read of the console is read of it put back together (`Mended`): the console
//! is one wire the kernel and the programs both write, and a kernel line that falls inside
//! one of a program's lines is taken out and given a line of its own before anything is
//! looked for. The log on disk is as the port sent it. How many lines were put back together
//! is said in the start's line, each time it is not none.
//!
//! A pass is one line: what ran, how long the machine took, on which kernel and which
//! emulator. A failure says what failed with what the console held, keeps the run directory
//! and names its console log.
const std = @import("std");
const board = @import("board");
const tree_line = @import("tree_line.zig");
const Io = std.Io;

const links = board.links;

/// A variant's files in the kernel store: the kernel, and the device tree of the
/// emulator's machine.
const kernel_file = "zImage";
const tree_file = "imx6q-xdj-xz-emu.dtb";

/// What tests/emulator/init.zig begins each of its lines with.
const mark = "zlktr-test: ";

/// What a test begins a line with to ask something of the far ends (`Mark`).
const far_mark = "zlktr-far: ";

/// How often the console is looked at: a test that asked something of a far end waits for it.
const look_ms = 10;

/// What no start's console may hold: a kernel that panicked, by its own word or by the first
/// program ending (which is a panic too, and is how a power-off that falls through ends).
const never_says = [_][]const u8{ "Kernel panic", "ttempted to kill init" };

/// The kernel's first line at every start of the machine: more than one is a machine that
/// reset.
const kernel_starts = "Booting Linux on physical CPU";

/// The kernel's line as it hands the machine to its first program: before it nothing of ours
/// has run, and a machine that ends before it was not there to test.
/// The kernel's line as it starts the machine's first program from a RAM root: a start's
/// first program unless it names another (`--first-program`, as a root on the NAND's does).
const first_program = "Run /init as init process";
/// How long the emulator's command may take to start the machine: it reads and hashes its
/// QEMU, the kernel and the root first, on a host that may be running other machines.
const start_seconds = 180;
/// How many of ssh's probes, 2 s of the host's time apart, a machine may leave unanswered
/// before its connection is given up: 2 minutes.
const ssh_alive = 60;

/// How long the machine may take from the init's last line to its power going: the guest's
/// own way from one to the other can be seconds on a busy host.
const off_seconds = 30;

/// How many times a guarded time a machine may take of the host's time before it is
/// called stopped. Its clock stands while the machine is in standby or
/// halted, and is not read while its monitor does not answer; the starts read took at most
/// 3.5 s of the host's time for each of the machine's (docs/unit.md, "The emulator"). A host
/// bound on it means stopped, never slow.
const stopped_factor = 20;

/// A time this program guards (the start's limit, the wait for the power-off, the wait for
/// the SSH server), on the machine's own clock as read over the monitor (`Clock`), and on
/// the host's only at `stopped_factor` times the limit, for a machine whose clock no longer
/// moves or is no longer read.
const Guard = struct {
    /// The clock a guarded time ran out on.
    const By = enum {
        machine,
        /// The host's bound: the machine's clock did not get there.
        stopped,

        /// What follows the seconds in a line that says a time ran out.
        fn words(by: By) []const u8 {
            return switch (by) {
                .machine => " of the machine's clock",
                .stopped => " of the machine's clock, which did not get there in " ++ std.fmt.comptimePrint("{d}", .{stopped_factor}) ++ " times that of the host's",
            };
        }
    };

    /// The clock `limit_s` has run out on, or null while it has not: `host_ns` of the
    /// host's time and `machine_ns` of the machine's (null when its clock has no reading)
    /// since the guarded time began.
    fn out(limit_s: u64, host_ns: u64, machine_ns: ?u64) ?By {
        const limit_ns = limit_s * std.time.ns_per_s;
        if (machine_ns) |ns| if (ns > limit_ns) return .machine;
        return if (host_ns > limit_ns * stopped_factor) .stopped else null;
    }
};

/// The machine's clock (`/machine`, `clock-ns`), asked of the monitor by the one
/// thread that asks it anything: the monitor takes one client and refuses a second, so the
/// clock is read between this program's other questions and never beside them. A question
/// is given `answer_s` of the host's time, so a monitor that takes the connection and never
/// answers costs that and not the run: the guard's host bound then ends the start. A step's
/// questions (`Step`) have the same limit. A reading is never ahead of the machine, and is
/// behind it by up to the emulator's turn while the guest runs and to its next timer while
/// it idles (docs/unit.md, "The emulator").
const Clock = struct {
    /// How many readings there have been, the last, and when the last was asked for.
    count: u32 = 0,
    ns: u64 = 0,
    asked: ?Io.Timestamp = null,
    /// Seconds of the host's time a question has from its connection to its answer.
    answer_s: u31 = 5,

    /// Milliseconds of the host's time between one question and the next.
    const every_ms = 500;

    /// Ask again if the last question is `every_ms` old.
    fn look(self: *Clock, arena: std.mem.Allocator, io: Io, monitor: []const u8) void {
        if (self.asked) |at| if (at.untilNow(io, .awake).nanoseconds < every_ms * std.time.ns_per_ms) return;
        self.asked = Io.Timestamp.now(io, .awake);
        self.ns = Qmp.ask(arena, io, monitor, u64, "{\"execute\":\"qom-get\",\"arguments\":{\"path\":\"/machine\",\"property\":\"clock-ns\"}}", self.answer_s) catch return;
        self.count += 1;
    }

    fn reading(self: *const Clock) ?u64 {
        return if (self.count == 0) null else self.ns;
    }

    /// The machine's clock at the first reading asked after a moment: the moment is marked
    /// with the readings counted by then, and the first counted after it is kept. Such a
    /// reading is no earlier than the moment by more than a reading is behind the machine.
    const Since = struct {
        before: ?u32 = null,
        ns: ?u64 = null,

        /// A moment at which `readings` had been counted.
        fn mark(readings: u32) Since {
            return .{ .before = readings };
        }

        /// Mark the moment if none is marked: a moment seen on every later turn is the first.
        fn markOnce(self: *Since, readings: u32) void {
            if (self.before == null) self.* = .mark(readings);
        }

        /// Keep the clock's last reading if it is the first after the moment.
        fn take(self: *Since, clock: *const Clock) void {
            const before = self.before orelse return;
            if (self.ns == null and clock.count > before) self.ns = clock.ns;
        }

        /// The machine's time from the kept reading to the clock's last, 0 for a clock read
        /// below it; null until one is kept.
        fn elapsed(self: Since, clock: *const Clock) ?u64 {
            return clock.ns -| (self.ns orelse return null);
        }
    };
};

test "the reading kept for a moment is the first counted after it, and time is counted from that one" {
    var clock: Clock = .{};
    var since: Clock.Since = .{};
    // no moment marked: nothing is kept
    clock.count = 3;
    clock.ns = 50;
    since.take(&clock);
    try testing.expectEqual(null, since.ns);
    try testing.expectEqual(null, since.elapsed(&clock));
    // the reading already counted at the moment was asked before it
    since = .mark(clock.count);
    since.take(&clock);
    try testing.expectEqual(null, since.ns);
    clock.count = 4;
    clock.ns = 100;
    since.take(&clock);
    try testing.expectEqual(100, since.ns);
    try testing.expectEqual(0, since.elapsed(&clock));
    // a later reading does not replace it
    clock.count = 5;
    clock.ns = 250;
    since.take(&clock);
    try testing.expectEqual(100, since.ns);
    try testing.expectEqual(150, since.elapsed(&clock));
    // a clock read below the kept reading counts nothing
    clock.count = 6;
    clock.ns = 40;
    try testing.expectEqual(0, since.elapsed(&clock));
    // a moment already marked is not marked again by a later sight of it
    since.markOnce(clock.count);
    try testing.expectEqual(100, since.ns);
    // a moment marked again starts again, and one marked once is marked when none is
    since = .mark(clock.count);
    try testing.expectEqual(null, since.elapsed(&clock));
    since = .{};
    since.markOnce(clock.count);
    try testing.expectEqual(6, since.before);
}

test "a guarded time is the machine's own, and the host's is only a bound for a machine that has stopped" {
    const s = std.time.ns_per_s;
    // slow in the host's time, inside its own: not out
    try testing.expectEqual(null, Guard.out(30, 200 * s, 29 * s));
    try testing.expectEqual(Guard.By.machine, Guard.out(30, 200 * s, 30 * s + 1));
    // its clock unread or standing: the host's bound alone
    try testing.expectEqual(null, Guard.out(30, 30 * s * stopped_factor, null));
    try testing.expectEqual(Guard.By.stopped, Guard.out(30, 30 * s * stopped_factor + 1, null));
    try testing.expectEqual(Guard.By.stopped, Guard.out(30, 30 * s * stopped_factor + 1, 5 * s));
}

/// What a run directory's path must be shorter than, in bytes: the emulator names the
/// machine's sockets inside it, and a socket's path is at most 104. The emulator's own rule.
const run_dir_limit = 80;

/// A machine that was not there to test, twice running (sysexits' EX_UNAVAILABLE).
const fell_over_status = 69;

/// How a binary the console says nothing of is said to have ended.
const no_result = "no result on the console";

/// Beside the run directories: a line a start that fell over.
const fell_over_log = "fell-over.log";

/// What this run must not leave behind when a signal ends it: the chip its starts share and
/// the machine it has running. SIGKILL alone leaves them.
const Leavings = struct {
    chip: std.atomic.Value(?[*:0]const u8) = .init(null),
    machine: std.atomic.Value(std.posix.pid_t) = .init(0),

    /// Both gone. Only calls a signal's handler may make.
    fn clear(l: *Leavings) void {
        const machine = l.machine.swap(0, .acq_rel);
        if (machine != 0) std.posix.kill(machine, .TERM) catch {};
        if (l.chip.swap(null, .acq_rel)) |path| _ = std.posix.system.unlink(path);
    }

    /// The handler: then the signal's own end, so the status is the signal's.
    fn ended(signal: std.posix.SIG) callconv(.c) void {
        leavings.clear();
        std.posix.sigaction(signal, &.{ .handler = .{ .handler = std.posix.SIG.DFL }, .mask = std.posix.sigemptyset(), .flags = 0 }, null);
        std.posix.raise(signal) catch {};
    }

    /// A signal the run was started to ignore (nohup's) stays ignored.
    fn watch() void {
        for ([_]std.posix.SIG{ .INT, .TERM, .HUP }) |signal| {
            var was: std.posix.Sigaction = undefined;
            std.posix.sigaction(signal, null, &was);
            if (was.handler.handler == std.posix.SIG.IGN) continue;
            std.posix.sigaction(signal, &.{ .handler = .{ .handler = ended }, .mask = std.posix.sigemptyset(), .flags = 0 }, null);
        }
    }
};
var leavings: Leavings = .{};

/// The run's own record of what it told the machine's monitor and what the monitor answered
/// (`Qmp.tell`), and each question that was refused or had no answer that could be read
/// (`Qmp.ask`): `monitor.log` in the run's directory, kept with it when a start fails. A
/// stick's plug or pull the machine refuses is read there, command by command. Set when a
/// start has its directory.
var monitor_log: ?[]const u8 = null;

/// What `ssh` ends with when it could not reach or log in to the server: its own failure,
/// never a command's status.
const ssh_failed_status = 255;

const Args = struct {
    lock: []const u8 = "",
    /// The variant of the kernel build the start boots.
    variant: []const u8 = "",
    xzk: []const u8 = "",
    zlktr_emu: []const u8 = "",
    /// With no `zlktr_emu`: the lock that names the emulator's build, and the store its builds
    /// are kept in, one directory a tag.
    emulator_lock: []const u8 = "",
    /// How long the emulator holds the mixer's and the jogs' ready lines after each frame,
    /// in microseconds ("0": not held, the links at the unit's rate). The build says.
    link_hold_us: []const u8 = "0",
    emulators: []const u8 = "",
    /// The directory the run directories are made in.
    runs: []const u8 = "",
    /// The RAM root the kernel is given; none, and the kernel takes its root where its tree
    /// says, as a release kernel takes the NAND's.
    initramfs: []const u8 = "",
    /// The NAND chip's file, raw with its spare bytes, written as the machine runs: one file for
    /// the starts joined by `--then` that name it, so one lays the flash out and the next boots
    /// from it. The file is this run's own: the name given here with the time the run began,
    /// removed at the run's end.
    nand: []const u8 = "",
    /// The chip made blank (every byte 0xFF) at this start, this many bytes, before the machine
    /// is started: the first start of those that share it.
    nand_blank: u64 = 0,
    /// The kernel's line as it starts the first program, by which the runner knows its own
    /// part has begun.
    first_program: []const u8 = first_program,
    /// Words put at the end of the kernel's line, `dev` left out of it; none, and the line is
    /// the tree's.
    line_words: []const u8 = "",
    /// Seconds of the machine's clock it is to stay up after the last thing it is to say,
    /// before its switch goes off.
    stays: u32 = 0,
    /// Seconds the machine may take from its start to the last thing it is to say.
    limit: u32 = 0,
    /// What this start is of all there is to run, for its pass line.
    covers: []const u8 = "",
    /// The test binaries the tests' init is to run, and the area each is of.
    names: []const []const u8 = &.{},
    name_areas: []const []const u8 = &.{},
    /// The area of a start whose first program is the one under test.
    area: []const u8 = "",
    /// A group that starts nothing: only this is said.
    say: []const u8 = "",
    /// How the start is to end.
    ends: enum { shutdown, restart, standby } = .shutdown,
    /// When the start ends in a restart: the console's text at which the power switch, gone
    /// off, is moved back on.
    on_again_at: []const u8 = "",
    /// The power switch is never moved: the first program asks for its own end.
    switch_stays_on: bool = false,
    /// What the console is to hold, in order, when the first program is the one under test.
    says: []const []const u8 = &.{},
    /// What it is to hold after those, in order, once the machine has started again as the
    /// last question over SSH asked it to, and before the power switch goes off.
    restarted_says: []const []const u8 = &.{},
    /// What it is to hold after those, in order, once the power switch has gone off.
    off_says: []const []const u8 = &.{},
    /// What the console is to hold as well, wherever: another process's lines.
    also: []const []const u8 = &.{},
    /// What the console may not hold.
    never: []const []const u8 = &.{},
    /// The stick a test may ask for: its image, which each socket's stick is a copy of.
    stick: []const u8 = "",
    /// What checks a stick's volume once it is pulled: the exFAT tools' package, and the
    /// container it is run in.
    stick_tools: []const u8 = "",
    stick_container: []const u8 = "",
    /// Whether this program is at the far end of the machine's sound path, for a test to ask.
    sound: bool = false,
    /// Whether a test may ask for the machine's picture: the machine is then started with
    /// its graphics cores' logs, and what the 3D core's stand-in refused is read.
    picture: bool = false,
    /// The private key the machine is asked with over SSH, and what it is asked.
    ssh_key: []const u8 = "",
    ssh: []const Asked = &.{},

    /// A command run on the machine over SSH and what it is to write.
    const Asked = struct {
        command: []const u8,
        /// Whether a terminal is asked for, as a person's login does.
        terminal: bool,
        says: ?[]const u8 = null,
        /// A file given to the command as its standard input: a file put into the machine.
        input: ?[]const u8 = null,
    };
};

pub fn main(init: std.process.Init) !u8 {
    const arena = init.arena.allocator();
    const io = init.io;
    const starts = try parse(arena, try init.minimal.args.toSlice(arena));
    const holder = init.environ_map.get("ZLKTR_HOLDER") orelse "nobody named";
    // a start with a finding goes before one whose machine was not there twice
    var failed = false;
    var fell_over = false;
    const began: u64 = @intCast(Io.Timestamp.now(io, .real).nanoseconds);
    Leavings.watch();
    defer leavings.clear();
    for (starts) |asked| {
        if (asked.say.len != 0) {
            std.debug.print("test-deck: {s}\n", .{asked.say});
            continue;
        }
        var args = asked;
        if (args.nand.len != 0) {
            const chip = try ownChip(arena, args.nand, began);
            leavings.chip.store(chip, .release);
            args.nand = chip;
        }
        var report: std.Io.Writer.Allocating = .init(arena);
        var facts: Facts = .{};
        // why the first try's machine was not there, when a second try was made
        var first_fell: []const u8 = "";
        const status = while (true) {
            report = .init(arena);
            facts = .{};
            const say = &report.writer;
            const status = run(arena, io, args, &facts, say) catch |e| errored: {
                try say.print("test-deck: {t}\n", .{e});
                break :errored 1;
            };
            if (status != fell_over_status) break status;
            // seen and counted, whichever try it was
            fellOver(arena, io, args, &facts, holder) catch |e| std.debug.print("test-deck: {s} could not be added to ({t})\n", .{ fell_over_log, e });
            if (first_fell.len != 0) break status;
            first_fell = facts.fell_over;
            std.debug.print("{s}test-deck: that machine was not there to test ({s}); nothing of ours ran, its directory is kept ({s}), and the start is made once more\n", .{ report.written(), facts.fell_over, facts.run_dir });
        };
        if (status == 0) {
            var what: [320]u8 = undefined;
            const did = if (args.names.len != 0)
                try std.fmt.bufPrint(&what, "{d} test binaries passed on the emulator's machine", .{args.names.len})
            else if (args.ends == .restart and args.switch_stays_on)
                try std.fmt.bufPrint(&what, "{d} expected lines were said, the first program asked for a restart with the switch never moved, and the machine restarted", .{args.says.len + args.also.len})
            else if (args.ends == .standby)
                try std.fmt.bufPrint(&what, "{d} expected lines were said, SHIFT with the second key put the machine in standby with its switch on, and the second key alone started it again", .{args.says.len + args.off_says.len + args.also.len})
            else if (args.ends == .restart)
                try std.fmt.bufPrint(&what, "{d} expected lines were said, the switch came back on during the stop, and the erp controller started the machine again", .{args.says.len + args.off_says.len + args.also.len})
            else if (args.restarted_says.len != 0)
                try std.fmt.bufPrint(&what, "the machine's first program said all {d} expected lines, the machine answered all {d} questions over SSH, restarted when the last asked it to and came back, and it was turned off at its switch", .{ args.says.len + args.restarted_says.len + args.off_says.len + args.also.len, args.ssh.len })
            else if (args.ssh.len != 0)
                try std.fmt.bufPrint(&what, "the machine's first program said all {d} expected lines, the machine answered all {d} questions over SSH, and it was turned off at its switch", .{ args.says.len + args.off_says.len + args.also.len, args.ssh.len })
            else
                try std.fmt.bufPrint(&what, "the machine's first program said all {d} expected lines and turned the machine off at its switch", .{args.says.len + args.off_says.len + args.also.len});
            const fell = if (first_fell.len == 0) "" else try std.fmt.allocPrint(arena, "; after one start that fell over: {s}", .{first_fell});
            // said every time it happens, so that how often the console breaks a line is seen
            const after = if (facts.mended == 0) fell else try std.fmt.allocPrint(arena, "{s}; {d} of the console's lines had a kernel line inside and were put back together", .{ fell, facts.mended });
            const first = if (facts.first_ms) |ms| try std.fmt.allocPrint(arena, ", its first program by {d} ms", .{ms}) else "";
            const clock = if (facts.clock_ms) |ms| try std.fmt.allocPrint(arena, "; the machine's clock last read {d} ms{s}", .{ ms, first }) else "";
            std.debug.print("test-deck: {s} ({s}) in {d} ms (kernel {s} {s}; emulator {s}{s}){s}\n", .{ did, args.covers, facts.machine_ms, facts.kernel[0..@min(12, facts.kernel.len)], args.variant, facts.emulator, clock, after });
            continue;
        }
        std.debug.print("{s}", .{report.written()});
        switch (status) {
            fell_over_status => {
                fell_over = true;
                std.debug.print("test-deck: the machine was not there to test twice running; nothing of ours ran. Both directories are kept, and {s}/{s} has a line for each\n", .{ args.runs, fell_over_log });
            },
            else => failed = true,
        }
    }
    return if (failed) 1 else if (fell_over) fell_over_status else 0;
}

/// The chip's file of the run that began then, which every start of it that names the chip
/// shares and no other run has.
fn ownChip(arena: std.mem.Allocator, name: []const u8, began: u64) ![:0]const u8 {
    return std.fmt.allocPrintSentinel(arena, "{s}.{x}", .{ name, began }, 0);
}

/// One line for a start whose machine was not there to test, added to the file beside the
/// run directories: when, why, who ran it, what the start was of, and where
/// what it left is.
fn fellOver(arena: std.mem.Allocator, io: Io, args: Args, facts: *const Facts, holder: []const u8) !void {
    const line = try fellOverLine(arena, @intCast(@divTrunc(Io.Timestamp.now(io, .real).nanoseconds, std.time.ns_per_s)), facts.fell_over, holder, args.covers, facts.run_dir);
    const path = try std.fs.path.join(arena, &.{ args.runs, fell_over_log });
    try addLine(io, path, line);
}

/// Adds a line to a file other runs may be adding to: one at a time.
fn addLine(io: Io, path: []const u8, line: []const u8) !void {
    const file = try Io.Dir.cwd().createFile(io, path, .{ .truncate = false, .lock = .exclusive });
    defer file.close(io);
    try file.writePositionalAll(io, line, try file.length(io));
}

fn fellOverLine(arena: std.mem.Allocator, epoch_seconds: u64, why: []const u8, holder: []const u8, covers: []const u8, run_dir: []const u8) ![]const u8 {
    const seconds: std.time.epoch.EpochSeconds = .{ .secs = epoch_seconds };
    const day = seconds.getEpochDay().calculateYearDay();
    const month = day.calculateMonthDay();
    const time = seconds.getDaySeconds();
    return std.fmt.allocPrint(arena, "{d:0>4}-{d:0>2}-{d:0>2}T{d:0>2}:{d:0>2}:{d:0>2}Z {s}; run by {s}; {s}; {s}\n", .{
        day.year,               month.month.numeric(),     @as(u32, month.day_index) + 1,
        time.getHoursIntoDay(), time.getMinutesIntoHour(), time.getSecondsIntoMinute(),
        why,                    holder,                    covers,
        run_dir,
    });
}

/// The command that runs these areas again alone, and when `case` is given only that case.
fn again(arena: std.mem.Allocator, areas: []const []const u8, case: ?[]const u8) ![]const u8 {
    var text: std.ArrayList(u8) = .empty;
    try text.appendSlice(arena, "zig build test-deck");
    each: for (areas, 0..) |area, i| {
        // each area once, where it is first named
        for (areas[0..i]) |before| if (std.mem.eql(u8, area, before)) continue :each;
        try text.print(arena, " -Dtest-area={s}", .{area});
    }
    if (case) |name| try text.print(arena, " -Dtest-filter=\"{s}\"", .{name});
    return text.items;
}

/// The first case a binary's output says failed, as `-Dtest-filter` takes it, or null when
/// it names none or its name cannot go between double quotes on a command line as it is.
/// Zig's test runner begins a case's line `N/M file.test.NAME...` and ends it `OK` when it
/// passed.
fn failedCase(output: []const u8) ?[]const u8 {
    var lines = std.mem.splitScalar(u8, output, '\n');
    while (lines.next()) |line| {
        const slash = std.mem.indexOfScalar(u8, line, '/') orelse continue;
        const space = std.mem.indexOfScalarPos(u8, line, slash, ' ') orelse continue;
        if (slash == 0 or space == slash + 1) continue;
        if (!allDigits(line[0..slash]) or !allDigits(line[slash + 1 .. space])) continue;
        const dots = std.mem.indexOfPos(u8, line, space, "...") orelse continue;
        if (std.mem.eql(u8, line[dots + 3 ..], "OK")) continue;
        const qualified = line[space + 1 .. dots];
        const at = std.mem.indexOf(u8, qualified, ".test.") orelse continue;
        const name = qualified[at + ".test.".len ..];
        if (name.len == 0 or std.mem.indexOfAny(u8, name, "\"$`\\!") != null) return null;
        return name;
    }
    return null;
}

fn allDigits(text: []const u8) bool {
    if (text.len == 0) return false;
    for (text) |c| if (!std.ascii.isDigit(c)) return false;
    return true;
}

/// What a run found out of itself on the way, for the line a pass is.
const Facts = struct {
    kernel: []const u8 = "",
    emulator: []const u8 = "",
    machine_ms: i96 = 0,
    /// The machine's own clock at its last reading and at the first reading asked after its
    /// first program was seen started, in milliseconds; null where there was none.
    clock_ms: ?u64 = null,
    first_ms: ?u64 = null,
    run_dir: []const u8 = "",
    /// How many of the programs' lines on the console had a kernel line taken out of them
    /// (`Mended`).
    mended: u32 = 0,
    /// Why the machine was not there to test, when it was not.
    fell_over: []const u8 = "",
};

fn run(arena: std.mem.Allocator, io: Io, args: Args, facts: *Facts, say: *std.Io.Writer) !u8 {
    const cwd = Io.Dir.cwd();

    // the kernel: the build kernel.lock names, found and checked by the kernel project's command
    const key = try lockValue(arena, io, args.lock, "key");
    if (key.len != 64) return error.KernelLockKey;
    const found = try std.process.run(arena, io, .{ .argv = &.{ "uv", "run", "--quiet", "--project", args.xzk, "xzk", "path", key, args.variant } });
    if (!found.term.success()) {
        try say.print("test-deck: the kernel store has no checked build {s} ({s}):\n{s}", .{ key, args.variant, found.stderr });
        return 1;
    }
    const kernel_dir = std.mem.trim(u8, found.stdout, " \n");
    // `xzk path` checks the build against its own manifest, here and now, which is why it is
    // asked at every run and its answer never kept. It does not know what kernel.lock says
    // the build was made from: that is checked here, so the lock's `commit` is true or the
    // run fails
    const lock_commit = try lockValue(arena, io, args.lock, "commit");
    const built_from = try manifestCommit(arena, io, kernel_dir);
    if (!std.mem.eql(u8, lock_commit, built_from)) {
        try say.print("test-deck: kernel.lock says commit {s}; the build {s} was made from {s}\n", .{ lock_commit, key, built_from });
        return 1;
    }
    facts.kernel = key;
    try say.print("kernel {s} ({s})\n", .{ key, args.variant });

    // the run directory, named by the time: refused before anything is made when its path is
    // too long for the sockets the machine is to have inside it
    const run_dir = try std.fmt.allocPrint(arena, "{s}/{x:0>16}", .{ args.runs, @as(u64, @truncate(@as(u96, @bitCast(Io.Timestamp.now(io, .real).nanoseconds)))) });
    facts.run_dir = run_dir;
    if (run_dir.len >= run_dir_limit) {
        try say.print("test-deck: the run directory's path is {d} bytes, and the machine's sockets inside it need it under {d}: {s}\n", .{ run_dir.len, run_dir_limit, run_dir });
        return 1;
    }
    try cwd.createDirPath(io, run_dir);
    monitor_log = try std.fs.path.join(arena, &.{ run_dir, "monitor.log" });
    const console_path = try std.fs.path.join(arena, &.{ run_dir, "console.log" });
    const machine_log = try std.fs.path.join(arena, &.{ run_dir, "machine.log" });
    // what is left behind, once the machine is stopped (the deferred steps below run before
    // these): a run that passed leaves nothing, and neither does one with no emulator to run;
    // one that failed keeps its directory for its console's log
    var passed = false;
    var no_emulator = false;
    defer if (passed or no_emulator) cwd.deleteTree(io, run_dir) catch {};

    // the emulator's command: the one named, or the store's build of the tag emulator.lock
    // names, which must be the build of the commit the lock gives
    const locked: ?struct { tag: []const u8, commit: []const u8 } = if (args.zlktr_emu.len != 0) null else .{
        .tag = try lockValue(arena, io, args.emulator_lock, "tag"),
        .commit = try lockValue(arena, io, args.emulator_lock, "commit"),
    };
    const zlktr_emu = if (locked) |l| try std.fs.path.join(arena, &.{ args.emulators, l.tag, ".venv", "bin", "zlktr-emu" }) else args.zlktr_emu;
    if (locked) |l| cwd.access(io, zlktr_emu, .{}) catch {
        no_emulator = true;
        try say.print("test-deck: the emulators' store has no build {s} ({s}): emulator.lock names it, and the emulator's project keeps each tagged build there\n", .{ l.tag, zlktr_emu });
        return 1;
    };

    // the machine: what it says goes to a file, read if it fails
    const log = try cwd.createFile(io, machine_log, .{});
    defer log.close(io);
    if (args.nand_blank != 0) try blankChip(io, args.nand, args.nand_blank);
    // the stick of each of the two sockets, its image made now: once the machine runs its
    // clock goes on while this program is busy
    var sticks: [2]Stick = .{ .{ .port = 1 }, .{ .port = 2 } };
    if (args.stick.len != 0) for (&sticks) |*stick| {
        stick.image = try std.fmt.allocPrint(arena, "{s}/stick-{d}.img", .{ run_dir, stick.port });
        cwd.copyFile(args.stick, cwd, stick.image, io, .{}) catch |e| {
            try say.print("test-deck: the stick's image {s} could not be copied to {s} ({t})\n", .{ args.stick, stick.image, e });
            return 1;
        };
    };
    // the tree the machine is given: the variant's, or a copy of it with its line changed
    var tree = try std.fs.path.join(arena, &.{ kernel_dir, tree_file });
    if (args.line_words.len != 0) {
        const whole = try cwd.readFileAlloc(io, tree, arena, .unlimited);
        const its_own = tree_line.changed(arena, whole, "dev", args.line_words) catch |e| {
            try say.print("test-deck: the kernel's line in {s} cannot be changed ({t})\n", .{ tree, e });
            return 1;
        };
        tree = try std.fs.path.join(arena, &.{ run_dir, tree_file });
        try cwd.writeFile(io, .{ .sub_path = tree, .data = its_own });
    }
    const asked = Io.Timestamp.now(io, .awake);
    var direct: std.ArrayList([]const u8) = .empty;
    try direct.appendSlice(arena, &.{
        zlktr_emu,        "direct",
        "--run",          run_dir,
        "--kernel",       try std.fs.path.join(arena, &.{ kernel_dir, kernel_file }),
        "--dtb",          tree,
        // the mixer's and the jogs' ready lines held after each frame
        "--link-hold-us", args.link_hold_us,
    });
    if (args.initramfs.len != 0) try direct.appendSlice(arena, &.{ "--initrd", args.initramfs });
    if (args.nand.len != 0) try direct.appendSlice(arena, &.{ "--nand", args.nand });
    // a start a test may ask a picture of keeps the graphics cores' logs, so that what the
    // 3D core's stand-in refused is there to be read by whoever reads the failure
    if (args.picture) try direct.append(arena, "--gpu-logs");
    try direct.append(arena, "--counted");
    var machine = try std.process.spawn(io, .{
        .argv = direct.items,
        .stdin = .ignore,
        .stdout = .{ .file = log },
        .stderr = .{ .file = log },
    });
    const machine_pid = machine.id.?;
    leavings.machine.store(machine_pid, .release);
    var waiter: Waiter = .{ .machine = &machine, .io = io };
    const waiting = try std.Thread.spawn(.{}, Waiter.wait, .{&waiter});
    // on every way out the machine is stopped and seen to be gone: by the emulator's own
    // command, and by a signal to the machine itself if that command could not do it
    defer {
        if (!waiter.gone.load(.acquire)) {
            const stopped = std.process.run(arena, io, .{ .argv = &.{ zlktr_emu, "stop", "--run", run_dir } }) catch null;
            if (stopped == null or !stopped.?.term.success()) std.posix.kill(machine_pid, .TERM) catch {};
        }
        waiting.join();
        leavings.machine.store(0, .release);
    }

    // until the machine starts
    while (true) {
        if (cwd.access(io, console_path, .{})) |_| break else |_| {}
        if (waiter.gone.load(.acquire)) {
            const said = cwd.readFileAlloc(io, machine_log, arena, .unlimited) catch "";
            try say.print("test-deck: the machine did not start (status {d}):\n{s}", .{ waiter.status, said });
            facts.fell_over = try std.fmt.allocPrint(arena, "the emulator did not start the machine (status {d})", .{waiter.status});
            return fell_over_status;
        }
        if (asked.untilNow(io, .awake).nanoseconds > start_seconds * std.time.ns_per_s) {
            try say.print("test-deck: no machine after {d} s (log: {s})\n", .{ start_seconds, machine_log });
            facts.fell_over = try std.fmt.allocPrint(arena, "no machine {d} s after it was asked for", .{start_seconds});
            return fell_over_status;
        }
        try io.sleep(.fromMilliseconds(100), .awake);
    }
    const started = Io.Timestamp.now(io, .awake);
    facts.emulator = try qemuBuild(arena, io, run_dir);
    // the store's build is the lock's by its tag; that it was made from the lock's commit is
    // checked, so the lock's `commit` is true or the run fails
    if (locked) |l| if (!std.mem.startsWith(u8, facts.emulator, l.commit)) {
        try say.print("test-deck: emulator.lock says commit {s}; the build {s} in the store says {s}\n", .{ l.commit, l.tag, facts.emulator });
        return 1;
    };
    try say.print("emulator build {s}\n", .{facts.emulator});

    // the far end of each link; the erp controller's with the switch on from the start
    var far: [links.count]FarEnd = undefined;
    var connected: usize = 0;
    defer for (far[0..connected]) |*f| f.close();
    for (links.table, &far) |link, *f| {
        f.connect(io, link, try std.fs.path.join(arena, &.{ run_dir, link.label })) catch |e| {
            try say.print("test-deck: the machine's {s} microcontroller could not be reached ({t})\n", .{ link.label, e });
            facts.fell_over = try std.fmt.allocPrint(arena, "its {s} microcontroller could not be reached ({t})", .{ link.label, e });
            return fell_over_status;
        };
        connected += 1;
    }
    const erp = &far[@backingInt(links.Id.erp)];
    try erp.reply(&erpReply(.{}));

    // until what the start is for has been said; then the switch off, and until the power goes
    var console_log = Console.open(io, console_path) catch |e| {
        try say.print("test-deck: the machine's console log could not be opened ({t})\n", .{e});
        facts.fell_over = try std.fmt.allocPrint(arena, "its console log could not be opened ({t})", .{e});
        return fell_over_status;
    };
    defer console_log.close(io);
    var console: []const u8 = "";
    var done_at: ?Io.Timestamp = null;
    // the clock that ran a guarded time out
    var out_by: Guard.By = .machine;
    // the machine's being done, which the wait for the power-off is counted from
    var done: Clock.Since = .{};
    // its first program's being seen started: what the boot costs of the machine's time
    var first: Clock.Since = .{};
    // the machine's own clock, what the guarded times are counted on (`Guard`)
    var clock: Clock = .{};
    var machine_ns: ?u64 = null;
    // how far the console has been looked through for what a test asks of the far ends,
    // the frames a test said a link must have been sent, and a marked line that could not be
    // read
    var marks_at: usize = 0;
    var to_be_sent: std.ArrayList(Mark.Frame) = .empty;
    var bad_mark: []const u8 = "";
    // the step a test waits at now, and whether one was given up
    var step: ?Step = null;
    var step_lost = false;
    const monitor = try std.fs.path.join(arena, &.{ run_dir, "qmp" });
    // the far end of the sound path, in a start that was given one: connected now, for the
    // machine's life, and told to send nothing until a test's first take
    var sound_end: Sound = undefined;
    var sound: ?*Sound = null;
    defer if (sound) |s| s.close();
    if (args.sound) {
        sound_end.connect(io, try std.fs.path.join(arena, &.{ run_dir, "sound" })) catch |e| {
            try say.print("test-deck: the far end of the machine's sound path could not be reached ({t})\n", .{e});
            facts.fell_over = try std.fmt.allocPrint(arena, "the far end of its sound path could not be reached ({t})", .{e});
            return fell_over_status;
        };
        sound = &sound_end;
    }
    // the pointing device a test may ask for
    var pointer: Pointer = .{};
    var keyboard: Keyboard = .{};
    // the machine's picture, as a test asked for it
    var picture: Picture = .{};
    // what a test watches of the lights across a restart of the program
    var quiet: Quiet = .{};
    var on_again = false;
    // a start that ends in standby: how far its far end's keys have come
    var keys: enum { rest, shift, both, stood_by, let_go, woken } = .rest;
    // what the machine was asked over SSH and did not answer as it was to
    var asked_over_ssh = false;
    var ssh_wrong: std.Io.Writer.Allocating = .init(arena);
    const in_order = try std.mem.concat(arena, []const u8, &.{ args.says, args.restarted_says, args.off_says });
    // what is to be said before the switch goes off: with a restart on the way, the lines
    // of the second start too
    const before_off = in_order[0 .. args.says.len + args.restarted_says.len];
    // the time a machine that is to stay up has done so
    var staying: Clock.Since = .{};
    // the machine's starts seen so far
    var starts_seen: usize = 1;
    const outcome: enum { off, restarted, no_end, no_monitor, panic, reset, did_not_stay, limit, gone, bad_mark, no_stick, no_pointer, no_keyboard, no_sound, no_picture, no_quiet, never_said } = watch: while (true) {
        try console_log.more(arena, io);
        console = console_log.mended.text.items;
        // a reading counted after this point was asked after what the console holds was said
        const readings_before = clock.count;
        clock.look(arena, io, monitor);
        machine_ns = clock.reading();
        while (true) {
            if (step) |*s| {
                // a monitor that does not answer is a step still waited for: a machine that has
                // ended is seen as that below, and one that stands still by the step's limit
                const says: ?Step.Says = s.look(arena, io, monitor, clock.answer_s) catch null;
                s.since.take(&clock);
                var stands: Step.Stands = if (says) |told| s.stands(told) else .waits;
                // not taken: asked again at the next look, which sees a reset if that is why
                if (stands == .done) s.acknowledge(arena, io, monitor, clock.answer_s) catch {
                    stands = .waits;
                };
                if (stands == .waits) {
                    if (Guard.out(Step.limit_seconds, @intCast(s.began.untilNow(io, .awake).nanoseconds), s.since.elapsed(&clock)) == null) break;
                    stands = .lost;
                }
                if (stands == .lost) {
                    step_lost = true;
                    try say.print("test-deck: step {d} was not acknowledged: the machine says {any}, of {d} replies sent\n", .{ s.number, says, if (s.replies) |r| r.sent else 0 });
                }
                step = null;
            }
            const text = nextMark(console, &marks_at) orelse break;
            const asked_for = Mark.parse(arena, text) catch |e| switch (e) {
                error.OutOfMemory => return e,
                error.Malformed => {
                    bad_mark = text;
                    break :watch .bad_mark;
                },
            };
            switch (asked_for) {
                .reply => |r| try far[@backingInt(r.link)].reply(r.bytes),
                .sent => |frame| try to_be_sent.append(arena, frame),
                .touch => |touch| {
                    const value = switch (touch) {
                        .at => |at| try std.fmt.allocPrint(arena, "{d} {d} {d}", .{ at.x, at.y, at.ohms }),
                        .up => "up",
                    };
                    const command = try std.fmt.allocPrint(arena, "{{\"execute\":\"qom-set\",\"arguments\":{{\"path\":\"/machine/tsc2007\",\"property\":\"touch\",\"value\":\"{s}\"}}}}", .{value});
                    const did = Qmp.tell(arena, io, monitor, command) catch |e| {
                        try say.print("test-deck: the machine's monitor did not take the touch a test asked for ({t})\n", .{e});
                        break :watch .no_monitor;
                    };
                    if (did) |why| {
                        try say.print("test-deck: a test asked for \"{s}{s}\": {s}\n", .{ far_mark, text, why });
                        break :watch .no_monitor;
                    }
                },
                .pointer => |act| {
                    const did = pointer.do(arena, io, monitor, act) catch |e| {
                        try say.print("test-deck: the machine's monitor did not take what a test asked of the pointing device ({t})\n", .{e});
                        break :watch .no_monitor;
                    };
                    if (did) |why| {
                        try say.print("test-deck: a test asked for \"{s}{s}\": {s}\n", .{ far_mark, text, why });
                        break :watch .no_pointer;
                    }
                },
                .keyboard => |act| {
                    const did = keyboard.do(arena, io, monitor, act) catch |e| {
                        try say.print("test-deck: the machine's monitor did not take what a test asked of the keyboard ({t})\n", .{e});
                        break :watch .no_monitor;
                    };
                    if (did) |why| {
                        try say.print("test-deck: a test asked for \"{s}{s}\": {s}\n", .{ far_mark, text, why });
                        break :watch .no_keyboard;
                    }
                },
                .step => |asked_of| step = .{
                    .number = asked_of.number,
                    .replies = if (asked_of.link) |id| .{ .link = links.of(id), .sent = far[@backingInt(id)].replies } else null,
                    .since = .mark(clock.count),
                    .began = Io.Timestamp.now(io, .awake),
                },
                .stick => |asked_of| {
                    const stick = &sticks[asked_of.port - 1];
                    const did = stick.do(arena, io, monitor, asked_of.act) catch |e| {
                        try say.print("test-deck: the machine's monitor did not take what a test asked of the stick in port {d} ({t})\n", .{ asked_of.port, e });
                        break :watch .no_monitor;
                    };
                    // what the test asked for could not be done as asked: its own fault, or
                    // this start was given no stick
                    if (did) |why| {
                        try say.print("test-deck: a test asked for \"{s}{s}\": {s}\n", .{ far_mark, text, why });
                        break :watch .no_stick;
                    }
                },
                .sound => |asked_of| {
                    const did = if (sound) |s|
                        s.do(arena, io, monitor, asked_of.link, asked_of.act) catch |e| {
                            try say.print("test-deck: the machine's monitor did not take what a test asked of the sound path's link {d} ({t})\n", .{ @as(u8, asked_of.link) + 1, e });
                            break :watch .no_monitor;
                        }
                    else
                        "this start was given no sound far end (--sound)";
                    if (did) |why| {
                        try say.print("test-deck: a test asked for \"{s}{s}\": {s}\n", .{ far_mark, text, why });
                        break :watch .no_sound;
                    }
                },
                .picture => |act| {
                    const did = if (args.picture)
                        picture.do(arena, io, run_dir, monitor, act) catch |e| {
                            try say.print("test-deck: the machine's monitor did not give what a test asked of its picture ({t})\n", .{e});
                            break :watch .no_monitor;
                        }
                    else
                        "this start may not be asked for a picture (--picture)";
                    if (did) |why| {
                        try say.print("test-deck: a test asked for \"{s}{s}\": {s}\n", .{ far_mark, text, why });
                        break :watch .no_picture;
                    }
                },
                .quiet => |asked_of| {
                    const did = quiet.do(arena, io, monitor, &far, asked_of.name, asked_of.act) catch |e| {
                        try say.print("test-deck: the machine's monitor did not say how the lines, the backlight and the display stand ({t})\n", .{e});
                        break :watch .no_monitor;
                    };
                    if (did) |why| {
                        try say.print("test-deck: a test asked for \"{s}{s}\": {s}\n", .{ far_mark, text, why });
                        break :watch .no_quiet;
                    }
                },
            }
        }
        // while a watch is open, the lines and the backlight are read whenever a far end
        // has received more: a monitor that does not answer is seen as that below
        quiet.look(arena, io, monitor, &far) catch {};
        for (never_says) |text| if (std.mem.indexOf(u8, console, text) != null) break :watch .panic;
        // what the console may not hold fails the start, once its line is whole: nothing
        // after it is waited for
        for (args.never) |text| if (std.mem.indexOf(u8, console, text)) |at| {
            if (std.mem.indexOfScalarPos(u8, console, at, '\n') != null) break :watch .never_said;
        };
        // the kernel says so once a start of the machine. A second start: how a start that is
        // to end in a restart ends, once everything it was to say has been said; or, in a
        // start whose last question over SSH asks for a restart, the machine on its way
        // back, once, after it was asked; otherwise a machine that reset
        const starts = std.mem.count(u8, console, kernel_starts);
        if (starts > 1) {
            const asked_for = args.restarted_says.len != 0 and asked_over_ssh and starts == 2;
            const declared = switch (args.ends) {
                .shutdown => false,
                .restart => true,
                .standby => keys == .woken,
            };
            if (!asked_for) break if (declared and missingOf(console, in_order, &.{}) == null) .restarted else .reset;
            // the unit's switch is on when it starts again
            if (starts_seen == 1) try erp.reply(&erpReply(.{}));
        }
        starts_seen = starts;
        const said = if (args.names.len != 0)
            std.mem.indexOf(u8, console, "\n" ++ mark ++ "done\n") != null
        else
            missingOf(console, args.says, &.{}) == null;
        if (said) {
            // first, while the machine is up: what the 3D core's stand-in refused, in a
            // start whose picture was taken. A refused operation is not done, and the
            // pixels a test looked at might not show it
            if (picture.taken != 0 and picture.refusals == null) {
                picture.refusals = Qmp.ask(arena, io, monitor, u64, "{\"execute\":\"qom-get\",\"arguments\":{\"path\":\"/machine/gpu3d\",\"property\":\"errors\"}}", Qmp.answer_s) catch |e| {
                    try say.print("test-deck: the machine's monitor did not say what its 3D core refused ({t})\n", .{e});
                    break :watch .no_monitor;
                };
            }
            // then, with the switch still on, what it is asked over SSH
            if (args.ssh.len != 0 and !asked_over_ssh) {
                asked_over_ssh = true;
                try askOverSsh(arena, io, args, run_dir, started, &clock, monitor, &ssh_wrong.writer);
            }
            // where the last question asked for a restart, the switch stays on until the
            // machine is back and has said what it is to say then
            const all_said = args.restarted_says.len == 0 or missingOf(console, before_off, &.{}) == null;
            // a machine that is to stay up is given its time first, and may not have ended by then
            if (args.stays != 0 and done_at == null) {
                if (missingOf(console, in_order, &.{}) == null) break .did_not_stay;
                staying.markOnce(clock.count);
                staying.take(&clock);
            }
            const stayed = args.stays == 0 or (staying.elapsed(&clock) orelse 0) >= @as(u64, args.stays) * std.time.ns_per_s;
            const to_go_off = all_said and stayed;
            // The switch goes off, and stays off: the kernel sends the controller its last
            // frame until the supply goes, and the controller lets it go only while its
            // reply has the switch off. Then the machine is asked whether its erp
            // controller has taken the supply, which is the one thing its `shutdown` means.
            if (to_go_off and done_at == null and !args.switch_stays_on and args.ends != .standby) try erp.reply(&erpReply(.{ .on = false }));
            // or, for the standby, the switch on throughout: a deck's SHIFT held, then the
            // second key with it, a look apart, as a hand presses them
            if (args.ends == .standby) switch (keys) {
                .rest => {
                    try erp.reply(&erpReply(.{ .shift = true }));
                    keys = .shift;
                },
                .shift => {
                    try erp.reply(&erpReply(.{ .shift = true, .second = true }));
                    keys = .both;
                },
                else => {},
            };
            // and, where the start is to end in a restart, back on at the console's word: the
            // stop goes on to its end, and the supervisor, finding the switch on again, asks a restart
            if (args.on_again_at.len != 0 and !on_again and std.mem.indexOf(u8, console, args.on_again_at) != null) {
                try erp.reply(&erpReply(.{}));
                on_again = true;
            }
            if (to_go_off) {
                const status = Qmp.ask(arena, io, monitor, Qmp.Status, "{\"execute\":\"query-status\"}", Qmp.answer_s) catch |e| {
                    try say.print("test-deck: the machine's monitor could not be asked whether the power is off ({t})\n", .{e});
                    break .no_monitor;
                };
                if (std.mem.eql(u8, status.status, "shutdown")) switch (keys) {
                    // in standby: every key let go, then the second key alone, which is all
                    // the controller reads there; the wait for the machine's start begins
                    .both => {
                        keys = .stood_by;
                        done_at = null;
                        done = .{};
                    },
                    .stood_by => {
                        try erp.reply(&erpReply(.{}));
                        keys = .let_go;
                    },
                    .let_go => {
                        try erp.reply(&erpReply(.{ .second = true }));
                        keys = .woken;
                    },
                    .woken => {},
                    .rest, .shift => break .off,
                };
                if (done_at == null) {
                    done_at = Io.Timestamp.now(io, .awake);
                    done = .mark(clock.count);
                }
                done.take(&clock);
                const since_done = done.elapsed(&clock);
                if (Guard.out(off_seconds, @intCast(done_at.?.untilNow(io, .awake).nanoseconds), since_done)) |by| {
                    out_by = by;
                    break .no_end;
                }
            }
        }
        if (waiter.gone.load(.acquire)) break .gone;
        if (std.mem.indexOf(u8, console, args.first_program) != null) first.markOnce(readings_before);
        first.take(&clock);
        if (Guard.out(args.limit, @intCast(started.untilNow(io, .awake).nanoseconds), machine_ns)) |by| {
            out_by = by;
            break .limit;
        }
        try io.sleep(.fromMilliseconds(look_ms), .awake);
    };
    // the machine is done: what the console held back of a last line is taken in
    try console_log.more(arena, io);
    try console_log.mended.finish(arena);
    console = console_log.mended.text.items;
    facts.mended = console_log.mended.count;
    if (facts.mended != 0) try say.print("{d} of the console's lines had a kernel line inside and were put back together\n", .{facts.mended});
    facts.machine_ms = @divTrunc(started.untilNow(io, .awake).nanoseconds, std.time.ns_per_ms);
    try say.print("machine ran {d} ms\n", .{facts.machine_ms});
    if (machine_ns) |ns| {
        facts.clock_ms = ns / std.time.ns_per_ms;
        try say.print("machine's clock {d} ms at its last reading\n", .{facts.clock_ms.?});
    }
    if (first.ns) |ns| {
        facts.first_ms = ns / std.time.ns_per_ms;
        try say.print("first program by {d} ms of the machine's clock\n", .{facts.first_ms.?});
    }

    passed = switch (args.ends) {
        .shutdown => outcome == .off,
        .restart, .standby => outcome == .restarted,
    };
    switch (outcome) {
        .off => if (!passed) try say.print("test-deck: the machine powered off where it was to restart: its erp controller took the supply\n", .{}),
        .restarted => {},
        .no_end => if (args.ends == .standby)
            try say.print("test-deck: the standby stopped with the far end's keys at \"{t}\": {d} s{s} without its next step\n", .{ keys, off_seconds, out_by.words() })
        else
            try say.print("test-deck: the machine neither powered off nor started again within {d} s{s} of what it was to say\n", .{ off_seconds, out_by.words() }),
        .no_monitor => {},
        .panic => try say.print("test-deck: the kernel panicked\n", .{}),
        .reset => try say.print("test-deck: the machine reset and started again\n", .{}),
        .did_not_stay => try say.print("test-deck: the machine ended by itself, its switch on, within the {d} s it was to stay up\n", .{args.stays}),
        .limit => try say.print("test-deck: not done after {d} s{s}\n", .{ args.limit, out_by.words() }),
        .gone => try say.print("test-deck: the machine stopped before the tests were done\n", .{}),
        .bad_mark => try say.print("test-deck: a test asked the far ends for something that cannot be read: {s}{s}\n", .{ far_mark, bad_mark }),
        .no_stick, .no_pointer, .no_keyboard, .no_sound, .no_picture, .no_quiet => {},
        // said with the console's text, below
        .never_said => {},
    }
    // a machine that was not there to test: its monitor did not answer, or it ended, or stood
    // still, before the kernel had started its first program
    const ours_ran = std.mem.indexOf(u8, console, args.first_program) != null;
    if (!ours_ran) switch (outcome) {
        .no_monitor, .gone, .limit, .no_end => {
            facts.fell_over = switch (outcome) {
                .no_monitor => "its monitor could not be asked",
                .gone => "it ended before its first program was started",
                else => "its first program was not started in time",
            };
            return fell_over_status;
        },
        else => {},
    };
    // a test cannot go on past a step but by its acknowledgement: one given up, or still
    // waited for, is a test that did not end as it was to
    if (step) |s| {
        step_lost = true;
        try say.print("test-deck: step {d} was still waited for at the run's end\n", .{s.number});
    }
    if (step_lost) passed = false;
    // what a test said a link must have been sent: judged now, against everything that link's
    // far end received. The test said so after it saw the exchange's effect, so what the SoC
    // sent in it reached this program long before the machine was done
    for (to_be_sent.items) |frame| {
        const f = &far[@backingInt(frame.link)];
        const received = try f.receivedSoFar(arena);
        if (wasSent(links.of(frame.link), received, frame.bytes)) continue;
        passed = false;
        if (received.len == 0) {
            try say.print("test-deck: {s} was to be sent {x} and was sent nothing at all\n", .{ f.link.label, frame.bytes });
        } else {
            try say.print("test-deck: {s} was to be sent {x} and was not; of {d} bytes sent it, the last frame was {x}\n", .{ f.link.label, frame.bytes, received.len, lastSent(received, frame.bytes.len) });
        }
    }
    // a stick a test said must be clean: pulled by now, and its volume clean by the exFAT
    // tools' own checker. Judged only when the machine got as far as running ours
    if (ours_ran) for (&sticks) |*stick| {
        if (!stick.to_be_clean) continue;
        if (try stick.unclean(arena, io, args, run_dir)) |why| {
            passed = false;
            try say.print("test-deck: the stick in port {d} was to be clean at the run's end: {s}\n", .{ stick.port, why });
        }
    };
    // what a test said a take of a sound link was to be: judged now, once what the far end
    // was still sending has arrived. Only when the machine got as far as running ours
    if (ours_ran) if (sound) |s| {
        try s.settle();
        for (try s.wrong(arena)) |why| {
            passed = false;
            try say.print("test-deck: {s}\n", .{why});
        }
    };
    // what a test said a pixel of a picture was to be, and what the 3D core's stand-in
    // refused while pictures were being taken. Only when the machine got as far as running ours
    if (ours_ran) {
        for (picture.wrong.items) |why| {
            passed = false;
            try say.print("test-deck: {s}\n", .{why});
        }
        if (picture.refusals) |count| if (count != 0) {
            passed = false;
            try say.print("test-deck: the 3D core's stand-in refused {d} of what it was asked in a start whose picture was looked at: each is a line \"error ... refused\" in {s}/gpu3d.log\n", .{ count, run_dir });
        };
    }
    // what a watch of the lights and the display found moved
    if (ours_ran) {
        for (quiet.wrong.items) |why| {
            passed = false;
            try say.print("test-deck: {s}\n", .{why});
        }
    }
    // by this program's own list of what was packed, never by what the machine says it ran:
    // an init that found no tests, or fewer, says `done` and still fails here
    var binary_failed = false;
    for (args.names, args.name_areas) |name, area| {
        const result = resultOf(console, name);
        if (result.passed) {
            try say.print("{s}: passed\n", .{name});
        } else {
            passed = false;
            binary_failed = true;
            try say.print("{s}: FAILED ({s})\n{s}\n", .{ name, result.how, result.output });
            try say.print("test-deck: to run {s} again alone: {s}\n", .{ name, try again(arena, &.{area}, failedCase(result.output)) });
        }
    }
    if (ssh_wrong.written().len != 0) {
        passed = false;
        try say.print("{s}", .{ssh_wrong.written()});
    }
    if (args.ssh.len != 0 and !asked_over_ssh) {
        passed = false;
        try say.print("test-deck: the machine was never asked over SSH: it did not say what comes before\n", .{});
    }
    for (args.never) |text| if (std.mem.indexOf(u8, console, text) != null) {
        passed = false;
        const from = std.mem.indexOf(u8, console, args.first_program) orelse 0;
        try say.print("test-deck: the console said what it may not: {s}\n{s}\n", .{ text, console[from..] });
    };
    if (missingOf(console, in_order, args.also)) |text| {
        passed = false;
        // from the first program's first line on: what it did say
        const from = std.mem.indexOf(u8, console, args.first_program) orelse 0;
        try say.print("test-deck: the console never said, after what came before it: {s}\n{s}\n", .{ text, console[from..] });
    }
    if (passed) return 0;
    try say.print("test-deck: the console's log is {s}\n", .{console_path});
    // a failure of the start itself, not of a binary that was named above with its own line
    if (!binary_failed) try say.print("test-deck: to run this start again alone: {s}\n", .{try again(arena, if (args.names.len != 0) args.name_areas else &.{args.area}, null)});
    return 1;
}

/// Ask the machine each of the start's questions over SSH, and write what was wrong with
/// an answer to `wrong`: nothing when every command wrote what it was to.
///
/// SSH is on the host's clock, not the machine's. The server is waited for while the start's
/// limit has not run out on the machine's clock (`Guard`), each connection given the limit in
/// the host's seconds inside what is left of the host's bound. A connection that is made is
/// kept through `ssh_alive` unanswered probes: a machine busy on its own clock answers the
/// host late.
fn askOverSsh(arena: std.mem.Allocator, io: Io, args: Args, run_dir: []const u8, started: Io.Timestamp, clock: *Clock, monitor: []const u8, wrong: *std.Io.Writer) !void {
    const port = sshPort(arena, io, run_dir) catch |e| {
        try wrong.print("test-deck: the machine's SSH port is not in its machine.json ({t})\n", .{e});
        return;
    };
    for (args.ssh, 0..) |asked, i| {
        const answer = while (true) {
            // the server is waited for as long as the start has left, its greeting too: a
            // machine slow to answer is waited for, and only the start's own limit ends it
            // (the server is given the limit in the host's seconds at each
            // try, inside what is left of the host's bound: whether there is another try
            // is the guard's, on the machine's clock)
            const bound_s: i96 = @as(i96, args.limit) * stopped_factor;
            const left_s = @min(@as(i96, args.limit), @max(1, bound_s - @divTrunc(started.untilNow(io, .awake).nanoseconds, std.time.ns_per_s)));
            const alive = std.fmt.comptimePrint("ServerAliveCountMax={d}", .{ssh_alive});
            const connect = try std.fmt.allocPrint(arena, "ConnectTimeout={d}", .{left_s});
            const got = try ranWithInput(arena, io, &.{
                "ssh",                          "-F",
                "/dev/null",                    "-i",
                args.ssh_key,                   "-p",
                port,                           "-o",
                "BatchMode=yes",                "-o",
                "IdentitiesOnly=yes",           "-o",
                "IdentityAgent=none",           "-o",
                "StrictHostKeyChecking=no",     "-o",
                "UserKnownHostsFile=/dev/null", "-o",
                "LogLevel=ERROR",               "-o",
                connect,                        "-o",
                "ServerAliveInterval=2",        "-o",
                alive,                          if (asked.terminal) "-tt" else "-T",
                "root@localhost",               asked.command,
            }, if (asked.input) |path| try Io.Dir.cwd().readFileAlloc(io, path, arena, .unlimited) else null);
            // only the first is asked again: once the server has answered, it is there
            const unreachable_yet = got.term == .exited and got.term.exited == ssh_failed_status;
            clock.look(arena, io, monitor);
            const machine_ns = clock.reading();
            if (i == 0 and unreachable_yet and Guard.out(args.limit, @intCast(started.untilNow(io, .awake).nanoseconds), machine_ns) == null) {
                try io.sleep(.fromMilliseconds(250), .awake);
                continue;
            }
            break got;
        };
        const wrote = std.mem.trim(u8, answer.stdout, " \r\n\t");
        if (answer.term == .exited and answer.term.exited == 0 and std.mem.eql(u8, wrote, asked.says.?)) continue;
        // ssh's status is the command's, or its own 255; a signal's end has none
        const status: i32 = if (answer.term == .exited) answer.term.exited else -1;
        try wrong.print("test-deck: over SSH, `{s}` was to write `{s}` and wrote `{s}` (status {d}){s}{s}\n", .{
            asked.command,                            asked.says.?,                               wrote, status,
            if (answer.stderr.len != 0) ": " else "", std.mem.trim(u8, answer.stderr, " \r\n\t"),
        });
        // a server that cannot be reached answers nothing else either
        if (answer.term == .exited and answer.term.exited == ssh_failed_status) return;
    }
}

/// A command run to its end with its standard input left open and empty, and what it wrote.
/// `ssh` with a terminal asked for passes the end of its own input on, and the far side
/// then ends the command before it has written anything: so its input is a pipe nothing is
/// written to, closed when the command has ended.
fn ranWithInput(arena: std.mem.Allocator, io: Io, argv: []const []const u8, input: ?[]const u8) !std.process.RunResult {
    var child = try std.process.spawn(io, .{ .argv = argv, .stdin = .pipe, .stdout = .pipe, .stderr = .pipe });
    defer child.kill(io);
    // a file put into the machine: written whole and its end given, before anything is read,
    // as the command that takes it writes a line or two at most. An ssh that ended before it
    // read it (the machine not reachable yet) leaves a broken pipe: its own status then says
    // why, and the first question is asked again as any is
    if (input) |bytes| {
        child.stdin.?.writeStreamingAll(io, bytes) catch |e| switch (e) {
            error.BrokenPipe => {},
            else => return e,
        };
        child.stdin.?.close(io);
        child.stdin = null;
    }
    // one after the other: what ssh says of itself is a line or two, far less than a pipe holds
    var buffer: [4096]u8 = undefined;
    var out = child.stdout.?.readerStreaming(io, &buffer);
    const stdout = try out.interface.allocRemaining(arena, .unlimited);
    var err = child.stderr.?.readerStreaming(io, &buffer);
    const stderr = try err.interface.allocRemaining(arena, .unlimited);
    return .{ .term = try child.wait(io), .stdout = stdout, .stderr = stderr };
}

/// The NAND chip's file made blank, as a chip comes from its maker: every byte 0xFF, `bytes`
/// of them, the cells and their spare bytes.
fn blankChip(io: Io, path: []const u8, bytes: u64) !void {
    const file = try Io.Dir.cwd().createFile(io, path, .{});
    defer file.close(io);
    var ones: [64 * 1024]u8 = @splat(0xff);
    var at: u64 = 0;
    while (at < bytes) {
        const n: usize = @intCast(@min(ones.len, bytes - at));
        try file.writePositionalAll(io, ones[0..n], at);
        at += n;
    }
}

/// The port on this host's loopback that the emulator forwards to the machine's SSH server,
/// as its machine.json names it.
fn sshPort(arena: std.mem.Allocator, io: Io, run_dir: []const u8) ![]const u8 {
    const path = try std.fs.path.join(arena, &.{ run_dir, "machine.json" });
    const text = try Io.Dir.cwd().readFileAlloc(io, path, arena, .unlimited);
    const note = try std.json.parseFromSliceLeaky(struct { ssh_port: u16 }, arena, text, .{ .ignore_unknown_fields = true });
    return std.fmt.allocPrint(arena, "{d}", .{note.ssh_port});
}

/// This program at the far end of one link: the run directory's socket of that link's name,
/// where the emulator's model of the microcontroller is (the emulator project's
/// docs/spec/README.md, the table of models and "A ready-gated microcontroller's bus
/// device, exactly"). What is written here is what the microcontroller answers; what the
/// SoC sends the microcontroller arrives here and is kept, to be asked about at the end.
const FarEnd = struct {
    io: Io,
    link: links.Link,
    stream: Io.net.Stream,
    receiving: std.Thread,
    lock: Io.Mutex = .init,
    /// Everything the SoC has sent this microcontroller, in order. Under `lock`.
    received: std.ArrayList(u8) = .empty,
    /// The socket has ended: nothing more comes. Under `lock`.
    ended: bool = false,
    /// The replies written to its socket since the machine's start.
    replies: u32 = 0,

    /// Each of the SoC's transfers is this many bytes: the driver clocks the longer of a
    /// link's two lengths every time (the kernel's link spec, the table of kinds).
    fn transfer(link: links.Link) usize {
        return @max(link.read, link.write);
    }

    const transfer_max = @max(links.max_read, links.max_write);

    fn connect(f: *FarEnd, io: Io, link: links.Link, socket: []const u8) !void {
        const address = try Io.net.UnixAddress.init(socket);
        f.* = .{ .io = io, .link = link, .stream = try address.connect(io), .receiving = undefined };
        // read as it comes, so that the socket never fills and holds the machine up
        f.receiving = try std.Thread.spawn(.{}, receive, .{f});
    }

    /// A reply of the microcontroller's, whole, in one write.
    ///
    /// A polled model (the erp controller) takes a whole reply written here as
    /// what it answers from now on.
    ///
    /// A gated model (the mixer, the jogs) is a byte pipe: what is written here is queued,
    /// goes out one byte for each the SoC clocks, and the ready line is asserted while any
    /// is queued. The SoC clocks a whole transfer, which is longer than a reply. So the
    /// reply is written followed by zeros up to the transfer's length: one write is then
    /// exactly one exchange, the queue empties as the transfer ends and the line drops. A
    /// bare reply would also be one exchange (an empty queue reads as zeros), but a second
    /// reply queued behind it would be clocked out as the first transfer's tail and lost.
    fn reply(f: *FarEnd, bytes: []const u8) !void {
        var frame: [transfer_max]u8 = @splat(0);
        @memcpy(frame[0..bytes.len], bytes);
        const len = switch (f.link.pacing) {
            .polled => bytes.len,
            .gated => transfer(f.link),
        };
        var none: [0]u8 = undefined;
        var writer = f.stream.writer(f.io, &none);
        try writer.interface.writeAll(frame[0..len]);
        try writer.interface.flush();
        f.replies += 1;
    }

    fn close(f: *FarEnd) void {
        f.stream.shutdown(f.io, .both) catch {};
        f.receiving.join();
        f.stream.close(f.io);
    }

    /// The socket is read only under `lock`, once it says it holds something: so whoever
    /// holds the lock and finds the socket empty has in `received` everything the machine
    /// has handed over (`whole`).
    fn receive(f: *FarEnd) void {
        const fd = f.stream.socket.handle;
        var buf: [1024]u8 = undefined;
        // to the socket's end: when the machine goes, or this end is shut
        while (true) {
            var fds = [_]std.posix.pollfd{.{ .fd = fd, .events = std.posix.POLL.IN, .revents = 0 }};
            const waited = std.posix.poll(&fds, -1) catch 0;
            f.lock.lockUncancelable(f.io);
            defer f.lock.unlock(f.io);
            const got = if (waited == 0) 0 else std.posix.read(fd, &buf) catch |e| switch (e) {
                error.WouldBlock => continue,
                else => 0,
            };
            if (got == 0) {
                f.ended = true;
                return;
            }
            f.received.appendSlice(std.heap.smp_allocator, buf[0..got]) catch {};
        }
    }

    /// What was received so far, copied.
    fn receivedSoFar(f: *FarEnd, arena: std.mem.Allocator) ![]const u8 {
        f.lock.lockUncancelable(f.io);
        defer f.lock.unlock(f.io);
        return arena.dupe(u8, f.received.items);
    }

    /// Everything the machine has handed this socket: taken at a moment the socket holds
    /// nothing more, so that nothing sent before the call is missing. Null when the socket
    /// was not once empty in `whole_tries` looks.
    fn whole(f: *FarEnd, arena: std.mem.Allocator) !?[]const u8 {
        for (0..whole_tries) |_| {
            {
                f.lock.lockUncancelable(f.io);
                defer f.lock.unlock(f.io);
                var fds = [_]std.posix.pollfd{.{ .fd = f.stream.socket.handle, .events = std.posix.POLL.IN, .revents = 0 }};
                if (f.ended or try std.posix.poll(&fds, 0) == 0) return try arena.dupe(u8, f.received.items);
            }
            try f.io.sleep(.fromMilliseconds(1), .awake);
        }
        return null;
    }

    const whole_tries = 5_000;

    /// How much has been received so far.
    fn count(f: *FarEnd) usize {
        f.lock.lockUncancelable(f.io);
        defer f.lock.unlock(f.io);
        return f.received.items.len;
    }
};

/// What a restart of the program alone may not move, watched from a test's `quiet NAME from`
/// to its `quiet NAME end` (tests/emulator/quiet_restart.zig). Each is read where the machine
/// ends:
///
///   the erp controller's frame   every frame its far end received: bytes 0 to 105, the two
///                                decks' light blocks, the standby light and the key lights'
///                                level. What follows, the mute's release and the check, may
///                                move
///   each jog's frame             every frame its far end received: bytes 4 to 7, its lights
///                                and their levels
///   the twelve key lights        the SoC's lines, as the emulator's GPIO blocks hold them
///   the panel's backlight        the PWM and the enable line, as the emulator holds them,
///                                and the level the kernel's backlight class holds, which the
///                                test reads in the machine and says
///   the display                  the image processing unit, as the emulator holds it: not
///                                reset, its configuration and channels as they stood,
///                                scanning out, and more frames ended at each of the test's
///                                lines than at the one before
///
/// `from` keeps what stands, and lights are to stand. At a `still` every one is to be as it
/// stood, in every frame and reading since the line before. The test says `still` only where
/// nothing may move while this program looks: with no program running, or with the next one
/// held before its streams. Each thing that moved is a failure of its own. No time is looked
/// at.
///
/// A far end keeps every frame, so nothing sent over a link is missed. The lines, the
/// backlight and the image processing unit are the emulator's state when asked: read at each
/// of the test's lines, and the first two whenever a far end has received more. One that
/// moved and moved back between two readings is not seen; the image processing unit's
/// resets are counted by the emulator, and are.
const Quiet = struct {
    /// The watch open now.
    watch: ?Watch = null,
    /// What was wrong, a line each, said at the run's end.
    wrong: std.ArrayList([]const u8) = .empty,
    /// How much the far ends had received at the last reading of the SoC's lights.
    read_at: usize = 0,

    /// What a test asks. The number is the backlight's level in the kernel's class.
    const Act = union(enum) {
        from: u32,
        still: struct { where: []const u8, level: u32 },
        end,
    };

    /// The bytes of a link's frame that are lights, and those of them of which one at least is
    /// not 0 while the lights stand.
    const Held = struct { id: links.Id, from: usize, to: usize, lit_from: usize, lit_to: usize };

    /// docs/components/deck/spec/links.md, "Who drives which light", and jog-display.md, "The
    /// header". The erp frame's byte 105 is a level, not 0 in the dark either, and so are a
    /// jog's bytes 4 and 5.
    const held = [_]Held{
        .{ .id = .erp, .from = 0, .to = 106, .lit_from = 0, .lit_to = 105 },
        .{ .id = .jog_l, .from = 4, .to = 8, .lit_from = 6, .lit_to = 8 },
        .{ .id = .jog_r, .from = 4, .to = 8, .lit_from = 6, .lit_to = 8 },
    };

    /// A line's place among the SoC's GPIO blocks: its block, 4 to 6, and its bit.
    const Pin = struct { block: u3, bit: u5 };

    /// The twelve key lights' lines in `board.lights.Line`'s order: lines 158 to 165, then
    /// 112, 114, 115 and 116, a block's lines numbered from 32 times its number less one
    /// (docs/components/deck/spec/links.md, "Who drives which light"; the kernel tree's
    /// `gpio-leds`).
    const line_pins = [board.lights.Line.count]Pin{
        .{ .block = 5, .bit = 30 }, .{ .block = 5, .bit = 31 }, .{ .block = 6, .bit = 0 },  .{ .block = 6, .bit = 1 },
        .{ .block = 6, .bit = 2 },  .{ .block = 6, .bit = 3 },  .{ .block = 6, .bit = 4 },  .{ .block = 6, .bit = 5 },
        .{ .block = 4, .bit = 16 }, .{ .block = 4, .bit = 18 }, .{ .block = 4, .bit = 19 }, .{ .block = 4, .bit = 20 },
    };
    /// The backlight's enable line: GPIO5's line 19 (the emulator's docs/interface.md).
    const backlight_enable: Pin = .{ .block = 5, .bit = 19 };

    /// The data register of GPIO block `block`: the i.MX6's blocks are 0x4000 apart from
    /// GPIO1's at 0x0209c000. A line driven out reads as it is driven.
    fn blockAt(block: u3) u32 {
        return 0x0209c000 + (@as(u32, block) - 1) * 0x4000;
    }

    /// A property of one of the machine's devices, asked of its monitor.
    fn property(arena: std.mem.Allocator, io: Io, monitor: []const u8, comptime T: type, comptime path: []const u8, comptime name: []const u8) !T {
        return Qmp.ask(arena, io, monitor, T, "{\"execute\":\"qom-get\",\"arguments\":{\"path\":\"" ++ path ++ "\",\"property\":\"" ++ name ++ "\"}}", Qmp.answer_s);
    }

    /// The lights the SoC drives itself, as the emulator holds them at one asking.
    const Soc = struct {
        /// The lines lit, a bit each in `board.lights.Line`'s order.
        lines: u12,
        backlight: Backlight,

        const Backlight = struct { on: bool, sample: u32, period: u32, enable: bool };

        fn read(arena: std.mem.Allocator, io: Io, monitor: []const u8) !Soc {
            var blocks: [7]u32 = @splat(0);
            for ([_]u3{ 4, 5, 6 }) |block| {
                const said = try Qmp.ask(arena, io, monitor, []const u8, try std.fmt.allocPrint(arena, "{{\"execute\":\"human-monitor-command\",\"arguments\":{{\"command-line\":\"xp /1wx 0x{x:0>8}\"}}}}", .{blockAt(block)}), Qmp.answer_s);
                blocks[block] = try wordOf(said);
            }
            var lines: u12 = 0;
            for (line_pins, 0..) |pin, i| {
                if (blocks[pin.block] >> pin.bit & 1 != 0) lines |= @as(u12, 1) << @intCast(i);
            }
            const pwm = "/machine/pwm1";
            return .{ .lines = lines, .backlight = .{
                .on = try property(arena, io, monitor, bool, pwm, "enabled"),
                .sample = try property(arena, io, monitor, u32, pwm, "sample"),
                .period = try property(arena, io, monitor, u32, pwm, "period"),
                .enable = blocks[backlight_enable.block] >> backlight_enable.bit & 1 != 0,
            } };
        }

        /// The word in the monitor's answer to `xp /1wx`: `ADDRESS: 0xWORD`.
        fn wordOf(said: []const u8) !u32 {
            const at = std.mem.lastIndexOf(u8, said, "0x") orelse return error.NoWord;
            return std.fmt.parseInt(u32, std.mem.trim(u8, said[at + 2 ..], " \r\n"), 16) catch error.NoWord;
        }

        /// The lines lit, by name.
        fn linesText(s: Soc, arena: std.mem.Allocator) ![]const u8 {
            var text: std.ArrayList(u8) = .empty;
            for (std.enums.values(board.lights.Line), 0..) |line, i| {
                if (s.lines >> @intCast(i) & 1 == 0) continue;
                if (text.items.len != 0) try text.appendSlice(arena, ", ");
                try text.appendSlice(arena, @tagName(line));
            }
            return if (text.items.len == 0) "none lit" else text.items;
        }

        fn backlightText(s: Soc, arena: std.mem.Allocator) ![]const u8 {
            const b = s.backlight;
            return std.fmt.allocPrint(arena, "the PWM {s}, sample {d} of period {d}, the enable line {s}", .{ if (b.on) "on" else "off", b.sample, b.period, if (b.enable) "high" else "low" });
        }
    };

    /// The first image processing unit as the emulator holds it at one asking (its
    /// docs/interface.md, "Over the monitor").
    const Display = struct {
        resets: u32,
        mem_resets: u32,
        conf: u32,
        cha_en: u32,
        scanning: bool,
        frames: u32,

        fn read(arena: std.mem.Allocator, io: Io, monitor: []const u8) !Display {
            const ipu = "/machine/ipu1";
            return .{
                .resets = try property(arena, io, monitor, u32, ipu, "count-resets"),
                .mem_resets = try property(arena, io, monitor, u32, ipu, "count-mem-resets"),
                .conf = try property(arena, io, monitor, u32, ipu, "conf"),
                .cha_en = try property(arena, io, monitor, u32, ipu, "cha-en"),
                .scanning = try property(arena, io, monitor, bool, ipu, "scanning"),
                .frames = try property(arena, io, monitor, u32, ipu, "count-frames"),
            };
        }
    };

    const Watch = struct {
        name: []const u8,
        /// Each link's held bytes as they stood, and how many of its frames have been looked
        /// at.
        stood: [held.len][]const u8 = undefined,
        seen: [held.len]usize = undefined,
        soc: Soc,
        /// The readings of the SoC's lights since the line before.
        readings: std.ArrayList(Soc) = .empty,
        level: u32,
        display: Display,
        /// The frames the image processing unit had ended at the line before.
        frames: u32,
    };

    /// Do what a test asked. Null when it was done; otherwise why it could not be.
    fn do(q: *Quiet, arena: std.mem.Allocator, io: Io, monitor: []const u8, far: []FarEnd, name: []const u8, act: Act) !?[]const u8 {
        if (q.watch) |w| {
            if (act == .from or !std.mem.eql(u8, w.name, name)) return try std.fmt.allocPrint(arena, "the watch \"{s}\" is open", .{w.name});
        } else if (act != .from) return "no watch is open";
        if (act == .end) {
            q.watch = null;
            return null;
        }
        var received: [held.len][]const u8 = undefined;
        for (held, &received) |h, *bytes| {
            const f = &far[@backingInt(h.id)];
            bytes.* = try f.whole(arena) orelse return try std.fmt.allocPrint(arena, "{s}'s far end was never done receiving", .{f.link.label});
            if (bytes.len < FarEnd.transfer(f.link)) return try std.fmt.allocPrint(arena, "{s}'s far end has received no frame", .{f.link.label});
        }
        const soc = try Soc.read(arena, io, monitor);
        const display = try Display.read(arena, io, monitor);
        switch (act) {
            .from => |level| {
                var w: Watch = .{ .name = name, .soc = soc, .level = level, .display = display, .frames = display.frames };
                for (held, received, &w.stood, &w.seen) |h, bytes, *stood, *seen| {
                    const len = FarEnd.transfer(links.of(h.id));
                    seen.* = bytes.len / len;
                    const last = bytes[(seen.* - 1) * len ..][0..len];
                    stood.* = last[h.from..h.to];
                    // a watch of lights that are out would see nothing move at a stop
                    if (std.mem.allEqual(u8, last[h.lit_from..h.lit_to], 0)) try q.fault(arena, "quiet {s}: {s}'s lights were out when the watch began", .{ name, links.of(h.id).label });
                }
                if (soc.lines == 0) try q.fault(arena, "quiet {s}: no key light was lit when the watch began", .{name});
                if (!soc.backlight.on or soc.backlight.sample == 0 or !soc.backlight.enable) try q.fault(arena, "quiet {s}: the backlight was out when the watch began: {s}", .{ name, try soc.backlightText(arena) });
                if (!display.scanning) try q.fault(arena, "quiet {s}: the display did not scan out when the watch began", .{name});
                q.watch = w;
            },
            .still => |still| {
                const w = &q.watch.?;
                for (held, received, w.stood, &w.seen) |h, bytes, stood, *seen| {
                    const link = links.of(h.id);
                    const count = bytes.len / FarEnd.transfer(link);
                    if (movedAt(h, bytes, seen.*, stood)) |i| {
                        const now = bytes[i * FarEnd.transfer(link) ..][h.from..h.to];
                        try q.fault(arena, "quiet {s}, still {s}: {s}'s lights moved: {s}, in frame {d} of the {d} since the line before", .{ w.name, still.where, link.label, try differs(arena, h.from, stood, now), i - seen.* + 1, count - seen.* });
                    }
                    seen.* = count;
                }
                try w.readings.append(arena, soc);
                for (w.readings.items) |now| if (now.lines != w.soc.lines) {
                    try q.fault(arena, "quiet {s}, still {s}: the key lights moved: {s} stood, then {s}", .{ w.name, still.where, try w.soc.linesText(arena), try now.linesText(arena) });
                    break;
                };
                for (w.readings.items) |now| if (!std.meta.eql(now.backlight, w.soc.backlight)) {
                    try q.fault(arena, "quiet {s}, still {s}: the backlight moved: {s}; then {s}", .{ w.name, still.where, try w.soc.backlightText(arena), try now.backlightText(arena) });
                    break;
                };
                w.readings.clearRetainingCapacity();
                if (still.level != w.level) try q.fault(arena, "quiet {s}, still {s}: the backlight's level in the kernel's class was {d} and is {d}", .{ w.name, still.where, w.level, still.level });
                try q.judgeDisplay(arena, w.name, still.where, w.display, w.frames, display);
                w.frames = display.frames;
            },
            .end => unreachable,
        }
        return null;
    }

    fn fault(q: *Quiet, arena: std.mem.Allocator, comptime format: []const u8, args: anytype) !void {
        try q.wrong.append(arena, try std.fmt.allocPrint(arena, format, args));
    }

    /// What is wrong with the display at a `still`, each thing a line of its own.
    fn judgeDisplay(q: *Quiet, arena: std.mem.Allocator, name: []const u8, where: []const u8, stood: Display, frames: u32, now: Display) !void {
        for ([_]struct { []const u8, u32, u32 }{
            .{ "count-resets", stood.resets, now.resets },
            .{ "count-mem-resets", stood.mem_resets, now.mem_resets },
            .{ "conf", stood.conf, now.conf },
            .{ "cha-en", stood.cha_en, now.cha_en },
        }) |c| {
            if (c[1] != c[2]) try q.fault(arena, "quiet {s}, still {s}: the image processing unit's {s} was 0x{x} and is 0x{x}", .{ name, where, c[0], c[1], c[2] });
        }
        if (!now.scanning) try q.fault(arena, "quiet {s}, still {s}: the image processing unit does not scan out", .{ name, where });
        if (now.frames <= frames) try q.fault(arena, "quiet {s}, still {s}: the image processing unit ended no frame since the line before", .{ name, where });
    }

    /// A reading of the SoC's lights when a far end has received more since the last: taken at
    /// what the machine sends, not at a beat of this program's.
    fn look(q: *Quiet, arena: std.mem.Allocator, io: Io, monitor: []const u8, far: []FarEnd) !void {
        const w = if (q.watch) |*open| open else return;
        var received: usize = 0;
        for (far) |*f| received += f.count();
        if (received == q.read_at) return;
        q.read_at = received;
        try w.readings.append(arena, try Soc.read(arena, io, monitor));
    }

    /// The first frame from `first` on whose held bytes are not as they stood.
    fn movedAt(h: Held, bytes: []const u8, first: usize, stood: []const u8) ?usize {
        const len = FarEnd.transfer(links.of(h.id));
        for (first..bytes.len / len) |i| if (!std.mem.eql(u8, bytes[i * len ..][h.from..h.to], stood)) return i;
        return null;
    }

    /// The bytes of `now` that are not as in `was`, each with both values, the first `most`
    /// of them written out. `from` is the number of the first.
    fn differs(arena: std.mem.Allocator, from: usize, was: []const u8, now: []const u8) ![]const u8 {
        const most = 12;
        var text: std.ArrayList(u8) = .empty;
        var n: usize = 0;
        for (was, now, from..) |a, b, i| {
            if (a == b) continue;
            n += 1;
            if (n <= most) try text.appendSlice(arena, try std.fmt.allocPrint(arena, "{s}byte {d} {x:0>2} to {x:0>2}", .{ if (n == 1) "" else ", ", i, a, b }));
        }
        if (n > most) try text.appendSlice(arena, try std.fmt.allocPrint(arena, " and {d} more", .{n - most}));
        return text.items;
    }
};

/// The erp controller's reply: its switch on or off, and the keys down, a deck's SHIFT (the
/// left's) and the second key, labelled REC; all else zeros, with its check. The kernel's
/// driver drops a reply whose check fails, which is why a machine with nobody at this far end
/// reads its switch as unknown.
fn erpReply(says: struct { on: bool = true, shift: bool = false, second: bool = false }) [links.of(.erp).read]u8 {
    var bytes: [links.of(.erp).read]u8 = @splat(0);
    bytes[links.power_switch_byte] = @intFromBool(says.on);
    bytes[links.erp_shift_bytes[0]] = @intFromBool(says.shift);
    bytes[links.erp_second_key_byte] = @intFromBool(says.second);
    links.stamp(&bytes);
    return bytes;
}

/// What a test asks of the far ends: one line of the console, written in one write,
/// beginning with `far_mark`. Each is acted on once, in the console's order.
///
///   zlktr-far: reply LABEL HEX       the microcontroller LABEL answers HEX, which is
///                                    exactly its reply's length: from now on (a polled
///                                    one), or once (a gated one: one exchange)
///   zlktr-far: sent LABEL HEX        the run fails unless, by its end, LABEL was sent the
///                                    frame HEX, which is exactly its written length
///   zlktr-far: touch X Y OHMS        a touch on the panel at the controller's raw X and Y
///                                    (0 to 4095) with this resistance
///   zlktr-far: touch up              and its release
///   zlktr-far: pointer plug          a USB pointing device is plugged into a free one of
///                                    the two USB-A sockets
///   zlktr-far: pointer pull          and pulled, with no word to the machine first
///   zlktr-far: pointer move DX DY    it is moved DX counts across and DY down, each from
///                                    -32767 to 32767
///   zlktr-far: pointer button WHICH down
///                                    its button WHICH (`primary`, `secondary`, `middle`)
///                                    goes down
///   zlktr-far: pointer button WHICH up
///                                    and comes up
///   zlktr-far: pointer press WHICH DX DY
///                                    it is moved DX counts across and DY down and its
///                                    button WHICH goes down, as one report of the device:
///                                    each from -127 to 127, what a report carries, and
///                                    not both 0
///   zlktr-far: pointer wheel away    its wheel is turned one notch away from the hand
///   zlktr-far: pointer wheel towards and one towards it
///   zlktr-far: keyboard plug         a USB keyboard is plugged into a free one of the two
///                                    USB-A sockets
///   zlktr-far: keyboard pull         and pulled, with no word to the machine first
///   zlktr-far: keyboard key KEY down its key KEY (`f1`, `ctrl`, `pgdn`) goes down
///   zlktr-far: keyboard key KEY up   and comes up
///   zlktr-far: step N                everything asked before this has been done: the
///                                    machine's `done` is set to N, which the test waits for
///                                    (`Step`; tests/emulator/ack.zig)
///   zlktr-far: step N LABEL          the same, once every reply sent the microcontroller
///                                    LABEL has gone over its link
///   zlktr-far: stick plug PORT       the start's stick is plugged into the USB-A socket
///                                    on the hub's port PORT, 1 or 2
///   zlktr-far: stick plug PORT protected
///                                    and says that it is write-protected, as one with its
///                                    switch set does: every write of it is refused
///   zlktr-far: stick pull PORT       and pulled, with no word to the machine first
///   zlktr-far: stick slow PORT R W   that stick reads at most R and writes at most W
///                                    bytes a second from now, 0 for no limit. It holds
///                                    for requests issued after it: one already waiting
///                                    keeps the delay it was given, so a stall is made by
///                                    the rate set before the write it is to fall on, with
///                                    the write sized for the stall wanted, well under the
///                                    30 s at which the kernel resets a disk that has not
///                                    answered (the emulator project's measurements)
///   zlktr-far: stick fail PORT S N   the next N reads of that stick's disk that hold its
///                                    sector S (of 512 bytes, from the disk's start, its
///                                    partition table's included) answer an I/O error;
///                                    other reads, and those after, are answered. N counts
///                                    the disk's reads: the machine's kernel asks a failed
///                                    read again, and reads ahead
///   zlktr-far: stick clean PORT      the run fails unless, at its end, that stick has
///                                    been pulled and its volume is clean
///   zlktr-far: sound clock LINK stop the clock of the sound path's link LINK, 1 or 2 (deck
///                                    1's, deck 2's), is held: nothing more is taken from it
///   zlktr-far: sound clock LINK run  and let run again
///   zlktr-far: sound take LINK       what LINK is sent from here on is a take
///   zlktr-far: sound silence LINK FRAMES
///                                    the take ends here, and the run fails unless it holds
///                                    at least FRAMES frames and every word of it is 0
///   zlktr-far: sound tone LINK FRAMES MILLIHERTZ WITHIN LOW HIGH
///                                    the take ends here, and the run fails unless it holds
///                                    at least FRAMES frames in stretches long enough to
///                                    judge, each of them on both channels a tone within
///                                    WITHIN of MILLIHERTZ (at 44,100 frames a second) whose
///                                    greatest sample, of 24 bits, is from LOW to HIGH, the
///                                    tone there from the first frame of a stretch the take
///                                    begins with
///   zlktr-far: picture               the machine's picture is taken now: what its display
///                                    scans out. A test says it only once the frame it
///                                    wants was shown; before the first there is none
///   zlktr-far: pixel X Y RRGGBB      the run fails unless the pixel at X, Y of the last
///                                    picture taken is that colour
///   zlktr-far: quiet NAME from LEVEL a watch of what the program lights, and of the
///                                    display, begins (`Quiet`). LEVEL, here and below, is
///                                    the backlight's level as the kernel's backlight class
///                                    holds it, which the test reads in the machine
///   zlktr-far: quiet NAME still WORD LEVEL
///                                    the run fails unless all of it is as it stood, and was
///                                    since the line before. Said only where nothing may
///                                    move while it is looked at
///   zlktr-far: quiet NAME end        the watch ends
///
/// A line that begins with the mark and is anything else fails the run: a test that asked
/// for something this program did not do has shown nothing.
const Mark = union(enum) {
    reply: Frame,
    sent: Frame,
    touch: Touch,
    pointer: Pointer.Act,
    keyboard: Keyboard.Act,
    step: struct { number: u32, link: ?links.Id },
    stick: struct { port: u8, act: Stick.Act },
    sound: struct { link: u1, act: Sound.Act },
    picture: Picture.Act,
    quiet: struct { name: []const u8, act: Quiet.Act },

    const Frame = struct { link: links.Id, bytes: []const u8 };
    const Touch = union(enum) { at: struct { x: u16, y: u16, ohms: u32 }, up };

    /// A key's or a button's `down` or `up`.
    fn downOrUp(word: ?[]const u8) error{Malformed}!bool {
        const to = word orelse return error.Malformed;
        return if (std.mem.eql(u8, to, "down")) true else if (std.mem.eql(u8, to, "up")) false else error.Malformed;
    }

    fn parse(arena: std.mem.Allocator, text: []const u8) error{ Malformed, OutOfMemory }!Mark {
        var words = std.mem.splitScalar(u8, text, ' ');
        const verb = words.next() orelse return error.Malformed;
        const is_reply = std.mem.eql(u8, verb, "reply");
        if (is_reply or std.mem.eql(u8, verb, "sent")) {
            const label = words.next() orelse return error.Malformed;
            const hex = words.next() orelse return error.Malformed;
            if (words.next() != null) return error.Malformed;
            const link = try labelled(label);
            const len: usize = if (is_reply) link.read else link.write;
            if (hex.len != 2 * len) return error.Malformed;
            const bytes = try arena.alloc(u8, len);
            _ = std.fmt.hexToBytes(bytes, hex) catch return error.Malformed;
            const frame: Frame = .{ .link = link.id, .bytes = bytes };
            return if (is_reply) .{ .reply = frame } else .{ .sent = frame };
        }
        if (std.mem.eql(u8, verb, "touch")) {
            const first = words.next() orelse return error.Malformed;
            if (std.mem.eql(u8, first, "up")) {
                if (words.next() != null) return error.Malformed;
                return .{ .touch = .up };
            }
            const x = try number(u16, first, 4095);
            const y = try number(u16, words.next() orelse return error.Malformed, 4095);
            const ohms = try number(u32, words.next() orelse return error.Malformed, std.math.maxInt(u32));
            if (words.next() != null) return error.Malformed;
            return .{ .touch = .{ .at = .{ .x = x, .y = y, .ohms = ohms } } };
        }
        if (std.mem.eql(u8, verb, "pointer")) {
            const what = words.next() orelse return error.Malformed;
            const act: Pointer.Act = if (std.mem.eql(u8, what, "plug"))
                .plug
            else if (std.mem.eql(u8, what, "pull"))
                .pull
            else if (std.mem.eql(u8, what, "move")) move: {
                const dx = try signed(words.next() orelse return error.Malformed, Pointer.move_most);
                const dy = try signed(words.next() orelse return error.Malformed, Pointer.move_most);
                break :move .{ .move = .{ .dx = dx, .dy = dy } };
            } else if (std.mem.eql(u8, what, "button")) button: {
                const which = std.meta.stringToEnum(Pointer.Button, words.next() orelse return error.Malformed) orelse return error.Malformed;
                break :button .{ .button = .{ .which = which, .down = try downOrUp(words.next()) } };
            } else if (std.mem.eql(u8, what, "press")) press: {
                const which = std.meta.stringToEnum(Pointer.Button, words.next() orelse return error.Malformed) orelse return error.Malformed;
                const dx = try signed(words.next() orelse return error.Malformed, Pointer.report_most);
                const dy = try signed(words.next() orelse return error.Malformed, Pointer.report_most);
                if (dx == 0 and dy == 0) return error.Malformed;
                break :press .{ .press = .{ .which = which, .dx = dx, .dy = dy } };
            } else if (std.mem.eql(u8, what, "wheel"))
                .{ .wheel = std.meta.stringToEnum(Pointer.Turn, words.next() orelse return error.Malformed) orelse return error.Malformed }
            else
                return error.Malformed;
            if (words.next() != null) return error.Malformed;
            return .{ .pointer = act };
        }
        if (std.mem.eql(u8, verb, "keyboard")) {
            const what = words.next() orelse return error.Malformed;
            const act: Keyboard.Act = if (std.mem.eql(u8, what, "plug"))
                .plug
            else if (std.mem.eql(u8, what, "pull"))
                .pull
            else if (std.mem.eql(u8, what, "key")) key: {
                const which = std.meta.stringToEnum(Keyboard.Key, words.next() orelse return error.Malformed) orelse return error.Malformed;
                break :key .{ .key = .{ .which = which, .down = try downOrUp(words.next()) } };
            } else return error.Malformed;
            if (words.next() != null) return error.Malformed;
            return .{ .keyboard = act };
        }
        if (std.mem.eql(u8, verb, "step")) {
            const n = try number(u32, words.next() orelse return error.Malformed, std.math.maxInt(u32));
            const link = if (words.next()) |label| (try labelled(label)).id else null;
            if (n == 0 or words.next() != null) return error.Malformed;
            return .{ .step = .{ .number = n, .link = link } };
        }
        if (std.mem.eql(u8, verb, "picture")) {
            if (words.next() != null) return error.Malformed;
            return .{ .picture = .take };
        }
        if (std.mem.eql(u8, verb, "quiet")) {
            const name = words.next() orelse return error.Malformed;
            const what = words.next() orelse return error.Malformed;
            const act: Quiet.Act = if (std.mem.eql(u8, what, "from"))
                .{ .from = try number(u32, words.next() orelse return error.Malformed, std.math.maxInt(u32)) }
            else if (std.mem.eql(u8, what, "still")) still: {
                const where = words.next() orelse return error.Malformed;
                break :still .{ .still = .{ .where = try arena.dupe(u8, where), .level = try number(u32, words.next() orelse return error.Malformed, std.math.maxInt(u32)) } };
            } else if (std.mem.eql(u8, what, "end"))
                .end
            else
                return error.Malformed;
            if (name.len == 0 or words.next() != null) return error.Malformed;
            return .{ .quiet = .{ .name = try arena.dupe(u8, name), .act = act } };
        }
        if (std.mem.eql(u8, verb, "pixel")) {
            const x = try number(u16, words.next() orelse return error.Malformed, std.math.maxInt(u16));
            const y = try number(u16, words.next() orelse return error.Malformed, std.math.maxInt(u16));
            const hex = words.next() orelse return error.Malformed;
            if (hex.len != 6 or words.next() != null) return error.Malformed;
            const colour = std.fmt.parseInt(u24, hex, 16) catch return error.Malformed;
            return .{ .picture = .{ .pixel = .{ .x = x, .y = y, .colour = colour } } };
        }
        if (std.mem.eql(u8, verb, "stick")) {
            const what = words.next() orelse return error.Malformed;
            const port = try number(u8, words.next() orelse return error.Malformed, 2);
            if (port == 0) return error.Malformed;
            const act: Stick.Act = if (std.mem.eql(u8, what, "plug")) plug: {
                const how = words.next() orelse break :plug .{ .plug = .writable };
                break :plug if (std.mem.eql(u8, how, "protected")) .{ .plug = .protected } else return error.Malformed;
            } else if (std.mem.eql(u8, what, "pull"))
                .pull
            else if (std.mem.eql(u8, what, "clean"))
                .clean
            else if (std.mem.eql(u8, what, "slow")) slow: {
                const read = try number(u64, words.next() orelse return error.Malformed, std.math.maxInt(i64));
                const write = try number(u64, words.next() orelse return error.Malformed, std.math.maxInt(i64));
                break :slow .{ .slow = .{ .read = read, .write = write } };
            } else if (std.mem.eql(u8, what, "fail")) fail: {
                const sector = try number(u64, words.next() orelse return error.Malformed, std.math.maxInt(i64));
                const reads = try number(u16, words.next() orelse return error.Malformed, Stick.fail_most);
                if (reads == 0) return error.Malformed;
                break :fail .{ .fail = .{ .sector = sector, .reads = reads } };
            } else return error.Malformed;
            if (words.next() != null) return error.Malformed;
            return .{ .stick = .{ .port = port, .act = act } };
        }
        if (std.mem.eql(u8, verb, "sound")) {
            const what = words.next() orelse return error.Malformed;
            const n = try number(u8, words.next() orelse return error.Malformed, 2);
            if (n == 0) return error.Malformed;
            const act: Sound.Act = if (std.mem.eql(u8, what, "clock")) clock: {
                const to = words.next() orelse return error.Malformed;
                break :clock .{ .clock = if (std.mem.eql(u8, to, "run")) .run else if (std.mem.eql(u8, to, "stop")) .stop else return error.Malformed };
            } else if (std.mem.eql(u8, what, "take"))
                .take
            else if (std.mem.eql(u8, what, "silence"))
                .{ .is = .{ .silence = .{ .frames = try number(u32, words.next() orelse return error.Malformed, std.math.maxInt(u32)) } } }
            else if (std.mem.eql(u8, what, "tone")) tone: {
                const frames = try number(u32, words.next() orelse return error.Malformed, std.math.maxInt(u32));
                const millihertz = try number(u32, words.next() orelse return error.Malformed, std.math.maxInt(u32));
                const within = try number(u32, words.next() orelse return error.Malformed, std.math.maxInt(u32));
                const low = try number(u32, words.next() orelse return error.Malformed, 1 << 23);
                const high = try number(u32, words.next() orelse return error.Malformed, 1 << 23);
                if (millihertz == 0 or low > high) return error.Malformed;
                break :tone .{ .is = .{ .tone = .{ .frames = frames, .millihertz = millihertz, .within = within, .low = low, .high = high } } };
            } else return error.Malformed;
            if (words.next() != null) return error.Malformed;
            return .{ .sound = .{ .link = @intCast(n - 1), .act = act } };
        }
        return error.Malformed;
    }

    fn labelled(label: []const u8) error{Malformed}!links.Link {
        for (links.table) |l| if (std.mem.eql(u8, l.label, label)) return l;
        return error.Malformed;
    }

    /// Digits alone, and no more than `most`.
    fn number(comptime T: type, word: []const u8, most: T) error{Malformed}!T {
        if (word.len == 0) return error.Malformed;
        for (word) |c| if (!std.ascii.isDigit(c)) return error.Malformed;
        const n = std.fmt.parseInt(T, word, 10) catch return error.Malformed;
        return if (n > most) error.Malformed else n;
    }

    /// Digits alone, or a `-` and digits, and no further from 0 than `most`.
    fn signed(word: []const u8, most: u31) error{Malformed}!i32 {
        const negative = std.mem.startsWith(u8, word, "-");
        const size: i32 = try number(u31, word[@intFromBool(negative)..], most);
        return if (negative) -size else size;
    }
};

/// A step a test waits at: what was asked before it has been done, nothing after it is looked
/// at until it is acknowledged, and a step that never is fails the run.
const Step = struct {
    number: u32,
    /// The microcontroller whose replies are to have gone over its link, and how many were
    /// sent it before this step.
    replies: ?struct { link: links.Link, sent: u32 },
    since: Clock.Since,
    began: Io.Timestamp,

    /// How long a step is waited for, as long as the test itself waits (tests/emulator/ack.zig):
    /// its program may have ended before it wrote its number.
    const limit_seconds = 60;

    /// What the machine says of itself, each read over the monitor in this order.
    const Says = struct { carried: u32, asked: u32, resets: u32 };

    const Stands = enum { waits, done, lost };

    fn look(s: *const Step, arena: std.mem.Allocator, io: Io, monitor: []const u8, answer_s: u31) !Says {
        const carried = if (s.replies) |r|
            try get(arena, io, answer_s, monitor, try std.fmt.allocPrint(arena, "/machine/mcu-{s}", .{r.link.label}), "carried")
        else
            0;
        return .{
            .carried = carried,
            .asked = try get(arena, io, answer_s, monitor, "/machine", "asked"),
            .resets = try get(arena, io, answer_s, monitor, "/machine", "resets"),
        };
    }

    fn get(arena: std.mem.Allocator, io: Io, answer_s: u31, monitor: []const u8, path: []const u8, property: []const u8) !u32 {
        return Qmp.ask(arena, io, monitor, u32, try std.fmt.allocPrint(arena, "{{\"execute\":\"qom-get\",\"arguments\":{{\"path\":\"{s}\",\"property\":\"{s}\"}}}}", .{ path, property }), answer_s);
    }

    fn acknowledge(s: *const Step, arena: std.mem.Allocator, io: Io, monitor: []const u8, answer_s: u31) !void {
        _ = try Qmp.ask(arena, io, monitor, struct {}, try std.fmt.allocPrint(arena, "{{\"execute\":\"qom-set\",\"arguments\":{{\"path\":\"/machine\",\"property\":\"done\",\"value\":{d}}}}}", .{s.number}), answer_s);
    }

    /// The tests all run in the machine's first start (its `resets` 1): what was asked before
    /// a reset is asked by nobody after it.
    fn stands(s: *const Step, says: Says) Stands {
        if (says.resets != 1) return .lost;
        if (says.asked < s.number) return .waits;
        if (s.replies) |r| if (says.carried < r.sent) return .waits;
        return .done;
    }
};

/// The stick in one of the machine's two USB-A sockets: the copy of the start's image this
/// run made for that socket, and whether it is in.
const Stick = struct {
    /// The hub's port: 1 or 2.
    port: u8,
    /// The run's own copy of the image, made before the machine starts. None in a start given
    /// no stick.
    image: []const u8 = "",
    plugged: bool = false,
    /// It was plugged write-protected.
    protected: bool = false,
    /// A test said it must be clean at the run's end.
    to_be_clean: bool = false,
    /// Reads go through a node that answers some of them with an error: one a test asked
    /// for since the stick was plugged.
    failing: bool = false,
    /// How many times a stick has been plugged in this port.
    plugs: u32 = 0,

    /// The number in this plug's names in the machine: its nodes, its device, its throttle
    /// group. A new one each plug: the machine can answer that it took a pulled stick's node
    /// away and still hold it, for more than five seconds, and a node of the same name is
    /// refused as a duplicate. With names of its own a plug meets nothing of the last one;
    /// and the image's file is opened without the machine's lock on it, which a node still
    /// on its way out would hold.
    fn plugId(stick: *const Stick) u32 {
        return @as(u32, stick.port) * 1000 + stick.plugs;
    }

    const Act = union(enum) {
        plug: enum { writable, protected },
        pull,
        /// Bytes a second, 0 for no limit.
        slow: struct { read: u64, write: u64 },
        /// Reads of the disk that hold a sector, to answer with an error from now.
        fail: struct { sector: u64, reads: u16 },
        clean,
    };

    /// The most reads a test may ask to fail at once: a rule each, and each looked at on
    /// every read of the stick while it is there.
    const fail_most = 64;

    /// How long the machine may take to let go of a pulled stick's block device.
    const let_go_ms = 5000;

    /// Do what a test asked. Null when it was done; otherwise why it could not be, in
    /// words for the report: the test's fault or the start's, never tried again.
    fn do(stick: *Stick, arena: std.mem.Allocator, io: Io, monitor: []const u8, act: Act) !?[]const u8 {
        if (stick.image.len == 0) return "this start was given no stick (--stick)";
        const n = stick.port;
        // each plug's nodes have names of their own (`plugId`)
        if (act == .plug and !stick.plugged) stick.plugs += 1;
        const id = stick.plugId();
        switch (act) {
            .plug => |as| {
                const read_only = as == .protected;
                if (stick.plugged) return "a stick is in that port already";
                if (try Qmp.tell(arena, io, monitor, try std.fmt.allocPrint(arena, "{{\"execute\":\"object-add\",\"arguments\":{{\"qom-type\":\"throttle-group\",\"id\":\"stick{d}-throttle\"}}}}", .{id}))) |why| return why;
                // three nodes, each named, so that a failing one can be put between the
                // format and the file: the image's file, its format, the throttle the
                // device reads through
                if (try Qmp.tell(arena, io, monitor, try std.fmt.allocPrint(arena, "{{\"execute\":\"blockdev-add\",\"arguments\":{{\"driver\":\"file\",\"locking\":\"off\",\"node-name\":\"stick{d}-file\",\"filename\":\"{s}\",\"read-only\":{}}}}}", .{ id, stick.image, read_only }))) |why| return why;
                if (try Qmp.tell(arena, io, monitor, try std.fmt.allocPrint(arena, "{{\"execute\":\"blockdev-add\",\"arguments\":{{\"driver\":\"raw\",\"node-name\":\"stick{d}-fmt\",\"file\":\"stick{d}-file\",\"read-only\":{}}}}}", .{ id, id, read_only }))) |why| return why;
                if (try Qmp.tell(arena, io, monitor, try std.fmt.allocPrint(arena, "{{\"execute\":\"blockdev-add\",\"arguments\":{{\"driver\":\"throttle\",\"node-name\":\"stick{d}\",\"throttle-group\":\"stick{d}-throttle\",\"file\":\"stick{d}-fmt\",\"read-only\":{}}}}}", .{ id, id, id, read_only }))) |why| return why;
                if (try Qmp.tell(arena, io, monitor, try std.fmt.allocPrint(arena, "{{\"execute\":\"device_add\",\"arguments\":{{\"driver\":\"usb-storage\",\"bus\":\"usb-bus.1\",\"port\":\"1.{d}\",\"drive\":\"stick{d}\",\"id\":\"stick{d}-device\",\"removable\":true}}}}", .{ n, id, id }))) |why| return why;
                stick.plugged = true;
                stick.protected = read_only;
            },
            .pull => {
                if (!stick.plugged) return "no stick is in that port";
                if (try Qmp.tell(arena, io, monitor, try std.fmt.allocPrint(arena, "{{\"execute\":\"device_del\",\"arguments\":{{\"id\":\"stick{d}-device\"}}}}", .{id}))) |why| return why;
                // the block device goes once the device has let go of it, which the machine
                // does in its own time: asked until it does
                const asked = Io.Timestamp.now(io, .awake);
                const gone = try std.fmt.allocPrint(arena, "{{\"execute\":\"blockdev-del\",\"arguments\":{{\"node-name\":\"stick{d}\"}}}}", .{id});
                while (try Qmp.tell(arena, io, monitor, gone)) |why| {
                    if (asked.untilNow(io, .awake).nanoseconds > let_go_ms * std.time.ns_per_ms) return try std.fmt.allocPrint(arena, "the machine did not let go of the pulled stick within {d} ms: {s}", .{ let_go_ms, why });
                    try io.sleep(.fromMilliseconds(look_ms), .awake);
                }
                // then the nodes under it, each added on its own, from the top down
                if (try stick.del(arena, io, monitor, "-fmt")) |why| return why;
                if (stick.failing) {
                    if (try stick.del(arena, io, monitor, "-failing")) |why| return why;
                    stick.failing = false;
                }
                if (try stick.del(arena, io, monitor, "-file")) |why| return why;
                if (try stick.away(arena, io, monitor, try std.fmt.allocPrint(arena, "{{\"execute\":\"object-del\",\"arguments\":{{\"id\":\"stick{d}-throttle\"}}}}", .{id}), "-throttle")) |why| return why;
                stick.plugged = false;
            },
            .slow => |rate| {
                if (!stick.plugged) return "no stick is in that port";
                if (try Qmp.tell(arena, io, monitor, try std.fmt.allocPrint(arena, "{{\"execute\":\"qom-set\",\"arguments\":{{\"path\":\"/objects/stick{d}-throttle\",\"property\":\"limits\",\"value\":{{\"bps-total\":0,\"bps-read\":{d},\"bps-write\":{d},\"iops-total\":0,\"iops-read\":0,\"iops-write\":0}}}}}}", .{ id, rate.read, rate.write }))) |why| return why;
            },
            .fail => |fail| {
                if (!stick.plugged) return "no stick is in that port";
                if (stick.protected) return "a write-protected stick is not made to fail: its nodes would be made writable";
                // a failing node asked for before, spent or not, is taken out first: the
                // format reads the file again, and the old node goes. A blkdebug node's
                // rules are its own from its making: a new count is a new node
                if (stick.failing) {
                    if (try stick.reopen(arena, io, monitor, "file")) |why| return why;
                    if (try stick.del(arena, io, monitor, "-failing")) |why| return why;
                    stick.failing = false;
                }
                // blkdebug between the format and the file, where the format's reads reach
                // it as events: a rule a read that holds the sector, each spent on the read
                // it answers, after which reads pass through to the file unchanged. EIO,
                // which the emulator's disk gives the machine as an aborted command (the
                // emulator project's word)
                var rules: std.ArrayList(u8) = .empty;
                for (0..fail.reads) |i| try rules.print(arena, "{s}{{\"event\":\"read_aio\",\"errno\":5,\"sector\":{d},\"once\":true}}", .{ if (i == 0) "" else ",", fail.sector });
                if (try Qmp.tell(arena, io, monitor, try std.fmt.allocPrint(arena, "{{\"execute\":\"blockdev-add\",\"arguments\":{{\"driver\":\"blkdebug\",\"node-name\":\"stick{d}-failing\",\"image\":\"stick{d}-file\",\"inject-error\":[{s}]}}}}", .{ id, id, rules.items }))) |why| return why;
                stick.failing = true;
                if (try stick.reopen(arena, io, monitor, "failing")) |why| return why;
            },
            .clean => {
                if (stick.plugs == 0) return "no stick has been in that port";
                stick.to_be_clean = true;
            },
        }
        return null;
    }

    /// The format's node reading through another of the stick's nodes, `file` (the image)
    /// or `failing`, while the machine has the stick: it only drains what is in flight.
    fn reopen(stick: *const Stick, arena: std.mem.Allocator, io: Io, monitor: []const u8, child: []const u8) !?[]const u8 {
        return Qmp.tell(arena, io, monitor, try std.fmt.allocPrint(arena, "{{\"execute\":\"blockdev-reopen\",\"arguments\":{{\"options\":[{{\"driver\":\"raw\",\"node-name\":\"stick{d}-fmt\",\"file\":\"stick{d}-{s}\"}}]}}}}", .{ stick.plugId(), stick.plugId(), child }));
    }

    /// How long a pull asks for one of the stick's lower nodes, or its throttle group, before
    /// it leaves it in the machine.
    const left_after_ms = 500;

    /// One of the stick's nodes taken away: the one named by its suffix. The machine lets
    /// go of a node a moment after the node above it has gone, not with it, and at times not
    /// for seconds (a request of the guest's still in flight is thought to hold it): asked at
    /// once it answers that the node is in use. So it is asked for a while, and then left
    /// where it is and said: the stick's device and its top node are gone by then, which is
    /// the pull; a node left behind has this plug's own name and no lock on the file, and
    /// meets nothing later.
    fn del(stick: *const Stick, arena: std.mem.Allocator, io: Io, monitor: []const u8, suffix: []const u8) !?[]const u8 {
        const command = try std.fmt.allocPrint(arena, "{{\"execute\":\"blockdev-del\",\"arguments\":{{\"node-name\":\"stick{d}{s}\"}}}}", .{ stick.plugId(), suffix });
        return stick.away(arena, io, monitor, command, suffix);
    }

    /// A command that takes something of a pulled stick away, asked until the machine does it
    /// or `left_after_ms` have passed.
    fn away(stick: *const Stick, arena: std.mem.Allocator, io: Io, monitor: []const u8, command: []const u8, what: []const u8) !?[]const u8 {
        const asked = Io.Timestamp.now(io, .awake);
        while (try Qmp.tell(arena, io, monitor, command)) |why| {
            if (std.mem.indexOf(u8, why, "in use") == null) return why;
            const waited_ms = @divTrunc(asked.untilNow(io, .awake).nanoseconds, std.time.ns_per_ms);
            if (waited_ms > left_after_ms) {
                std.debug.print("test-deck: the stick in port {d}: the machine still held stick{d}{s} {d} ms after its pull; left there\n", .{ stick.port, stick.plugId(), what, waited_ms });
                return null;
            }
            try io.sleep(.fromMilliseconds(look_ms), .awake);
        }
        return null;
    }

    /// Why the stick is not clean at the run's end, or null when it is: pulled, and its
    /// volume clean by the exFAT tools' checker, which is run on a copy of the volume in a
    /// container and changes nothing.
    fn unclean(stick: *const Stick, arena: std.mem.Allocator, io: Io, args: Args, run_dir: []const u8) !?[]const u8 {
        if (stick.plugged) return "it was still plugged in";
        const script = try std.fmt.allocPrint(arena, "apk add --quiet --no-network --allow-untrusted /stick-tools.apk && dd if=/run-dir/stick-{d}.img of=/volume bs=1M skip={d} 2>/dev/null && fsck.exfat -n /volume", .{ stick.port, volume_at_mib });
        // the container is given both by their whole paths
        const tools = try Io.Dir.cwd().realPathFileAlloc(io, args.stick_tools, arena);
        const checked = try std.process.run(arena, io, .{ .argv = &.{
            "docker",                                                           "run",
            "--rm",                                                             "--platform",
            stick_platform,                                                     "--volume",
            try std.fmt.allocPrint(arena, "{s}:/run-dir:ro", .{run_dir}),       "--volume",
            try std.fmt.allocPrint(arena, "{s}:/stick-tools.apk:ro", .{tools}), args.stick_container,
            "sh",                                                               "-euc",
            script,
        } });
        if (checked.term.success()) return null;
        return try std.fmt.allocPrint(arena, "the checker did not find its volume clean:\n{s}{s}", .{ checked.stdout, checked.stderr });
    }
};

/// A frame a sound link was sent, as the far end numbered it on its one clock: its two
/// samples, and whether both its words were there (a word the SoC's FIFO did not have is
/// sent as 0 and said to be missing: an underrun).
const Heard = struct { frame: u64, left: i32, right: i32, whole: bool };

/// What a take was to be.
const Expect = union(enum) {
    silence: struct { frames: u32 },
    tone: Tone,

    const Tone = struct {
        /// The least frames, in stretches long enough to judge.
        frames: u32,
        /// The pitch, at 44,100 frames a second, and how far from it a stretch's may be.
        millihertz: u32,
        within: u32,
        /// The greatest sample of a stretch, as its size: from `low` to `high`.
        low: u32,
        high: u32,
    };
};

/// A word of 24 bits as the sample it is.
fn signed24(word: u32) i32 {
    const low: i32 = @intCast(word & 0xff_ffff);
    return if (low & 0x80_0000 != 0) low - (1 << 24) else low;
}

/// The frames a second a pitch in a take is stated at: the links' rate.
const sound_rate = 44_100;

/// The shortest stretch of a take a tone is judged in: 23 ms, twenty-three cycles of a
/// tone of 1 kHz. A shorter one, between two underruns, is passed over.
const judged_stretch = 1024;

/// The next stretch of a take at or after `from`, as where it begins and ends: frames
/// that follow one another on the far end's clock, each with both its words. Null when
/// there is none.
fn nextStretch(heard: []const Heard, from: usize) ?[2]usize {
    var first = from;
    while (first < heard.len and !heard[first].whole) first += 1;
    if (first >= heard.len) return null;
    var end = first + 1;
    while (end < heard.len and heard[end].whole and heard[end].frame == heard[end - 1].frame + 1) end += 1;
    return .{ first, end };
}

/// The tone a stretch holds on one channel, as far as it is one tone going on.
const Toned = struct {
    /// Cycles a frame: one over the middle one of its cycles' lengths, each from one
    /// crossing of zero going up to the next, a crossing placed between the two frames it
    /// lies between.
    cycles: f64,
    /// The frames from the stretch's first that are judged: up to the first cycle whose
    /// length is more than a hundredth off the middle one's, or all of them. A stretch
    /// ends at an underrun or at a stream's end, and from the moment the machine stood
    /// still to that end the card plays its buffer round: whole frames, in order, of no
    /// tone. So what follows a stretch's first broken cycle is not judged, and is not
    /// counted towards what a take was to hold either.
    frames: usize,
    /// Frames before the first crossing beyond the one cycle a tone going on can take to it:
    /// 0, or how late the tone came.
    late: usize,
};

/// Null when the stretch crosses zero going up fewer than three times: no tone.
fn toneOf(arena: std.mem.Allocator, stretch: []const Heard, channel: u1) !?Toned {
    var crossings: std.ArrayList(f64) = .empty;
    for (stretch[0 .. stretch.len - 1], stretch[1..], 0..) |a, b, at| {
        const before: f64 = @floatFromInt(if (channel == 0) a.left else a.right);
        const after: f64 = @floatFromInt(if (channel == 0) b.left else b.right);
        if (before >= 0 or after < 0) continue;
        try crossings.append(arena, @as(f64, @floatFromInt(at)) - before / (after - before));
    }
    if (crossings.items.len < 3) return null;
    const lengths = try arena.alloc(f64, crossings.items.len - 1);
    for (lengths, crossings.items[0 .. crossings.items.len - 1], crossings.items[1..]) |*length, from, to| length.* = to - from;
    const sorted = try arena.dupe(f64, lengths);
    std.mem.sort(f64, sorted, {}, std.sort.asc(f64));
    const middle = sorted[sorted.len / 2];
    // a frame more than a cycle, for where the crossing lies between two frames
    const late: usize = @intFromFloat(@max(0, crossings.items[0] - middle - 1));
    for (lengths, 0..) |length, i| {
        if (@abs(length - middle) <= middle / 100) continue;
        // the tone is one tone up to the crossing this cycle begins at
        return .{ .cycles = 1 / middle, .frames = @intFromFloat(crossings.items[i]), .late = late };
    }
    return .{ .cycles = 1 / middle, .frames = stretch.len, .late = late };
}

/// Why a take is not what it was to be, or null when it is.
fn judge(arena: std.mem.Allocator, heard: []const Heard, is: Expect) !?[]const u8 {
    var whole: u64 = 0;
    var stretches: u32 = 0;
    var judged: u64 = 0;
    var from: usize = 0;
    while (nextStretch(heard, from)) |found| {
        const stretch = heard[found[0]..found[1]];
        from = found[1];
        whole += stretch.len;
        stretches += 1;
        switch (is) {
            .silence => for (stretch) |h| {
                if (h.left != 0 or h.right != 0) return try std.fmt.allocPrint(arena, "frame {d} of the far end's clock was ({d}, {d})", .{ h.frame, h.left, h.right });
            },
            .tone => |tone| {
                if (stretch.len < judged_stretch) continue;
                // what is judged of the stretch: as far as both channels are one tone
                var frames = stretch.len;
                var toned: [2]?Toned = .{ null, null };
                for (&toned, [_]u1{ 0, 1 }) |*t, channel| {
                    t.* = try toneOf(arena, stretch, channel);
                    if (t.*) |tone_of| frames = @min(frames, tone_of.frames);
                }
                if (frames < judged_stretch) continue;
                judged += frames;
                for (toned, [_][]const u8{ "left", "right" }, 0..) |t, name, channel| {
                    var peak: u32 = 0;
                    for (stretch[0..frames]) |h| peak = @max(peak, @abs(if (channel == 0) h.left else h.right));
                    const tone_of = t orelse return try std.fmt.allocPrint(arena, "the {d} frames from frame {d} hold no tone on the {s} channel (greatest sample {d})", .{ frames, stretch[0].frame, name, peak });
                    // at the take's start alone: a stream begun again after its driver
                    // suspended it carries blocks of silence before the deck plays on, in a
                    // stretch of its own
                    if (found[0] == 0 and tone_of.late != 0) return try std.fmt.allocPrint(arena, "the tone on the {s} channel came {d} frames late in the {d} frames from frame {d}", .{ name, tone_of.late, stretch.len, stretch[0].frame });
                    const millihertz = tone_of.cycles * sound_rate * 1000;
                    if (@abs(millihertz - @as(f64, @floatFromInt(tone.millihertz))) > @as(f64, @floatFromInt(tone.within))) return try std.fmt.allocPrint(arena, "the {d} frames from frame {d} are a tone of {d:.1} Hz on the {s} channel", .{ frames, stretch[0].frame, millihertz / 1000, name });
                    if (peak < tone.low or peak > tone.high) return try std.fmt.allocPrint(arena, "the {d} frames from frame {d} have a greatest sample of {d} on the {s} channel", .{ frames, stretch[0].frame, peak, name });
                }
            },
        }
    }
    switch (is) {
        .silence => |silence| if (whole < silence.frames) return try std.fmt.allocPrint(arena, "it held {d} frames", .{whole}),
        .tone => |tone| if (judged < tone.frames) return try std.fmt.allocPrint(arena, "it held {d} frames of one tone going on, in stretches of at least {d} ({d} frames in {d} stretches in all)", .{ judged, judged_stretch, whole, stretches }),
    }
    return null;
}

/// The machine's picture, as a test asks for it: what its display scans out, taken by the
/// monitor's `screendump` of the display's device into the run's directory, a PPM (the
/// emulator project's README: the header `P6`, the size, `255`, then three bytes a pixel,
/// red, green, blue, rows from the top). A pixel is judged against the last picture taken,
/// and what was wrong is said at the run's end.
const Picture = struct {
    /// Pictures taken.
    taken: u32 = 0,
    last: ?Ppm = null,
    /// What a test said a pixel was to be and it was not.
    wrong: std.ArrayList([]const u8) = .empty,
    /// What the 3D core's stand-in refused, read once while the machine was up.
    refusals: ?u64 = null,
    const Act = union(enum) {
        take,
        pixel: Pixel,
    };

    const Pixel = struct { x: u16, y: u16, colour: u24 };

    const Ppm = struct {
        width: u32,
        height: u32,
        pixels: []const u8,

        fn parse(bytes: []const u8) error{Malformed}!Ppm {
            // three words after the magic, each ended by one white space; then the pixels
            var from: usize = 0;
            var header: [4][]const u8 = undefined;
            for (&header) |*word| {
                const end = std.mem.indexOfAnyPos(u8, bytes, from, " \n\t\r") orelse return error.Malformed;
                word.* = bytes[from..end];
                from = end + 1;
            }
            if (!std.mem.eql(u8, header[0], "P6") or !std.mem.eql(u8, header[3], "255")) return error.Malformed;
            const width = std.fmt.parseInt(u32, header[1], 10) catch return error.Malformed;
            const height = std.fmt.parseInt(u32, header[2], 10) catch return error.Malformed;
            if (width == 0 or height == 0 or width > 4096 or height > 4096) return error.Malformed;
            if (bytes.len - from != @as(usize, width) * height * 3) return error.Malformed;
            return .{ .width = width, .height = height, .pixels = bytes[from..] };
        }

        /// The colour at a pixel, red in the highest byte; null outside the picture.
        fn at(self: Ppm, x: u32, y: u32) ?u24 {
            if (x >= self.width or y >= self.height) return null;
            const p = self.pixels[(@as(usize, y) * self.width + x) * 3 ..][0..3];
            return @as(u24, p[0]) << 16 | @as(u24, p[1]) << 8 | p[2];
        }
    };

    /// What a test asked. Null when it was done; otherwise why it could not be, which is
    /// the test's own fault. An error is the monitor's.
    fn do(self: *Picture, arena: std.mem.Allocator, io: Io, run_dir: []const u8, monitor: []const u8, act: Act) !?[]const u8 {
        switch (act) {
            .take => {
                const path = try std.fmt.allocPrint(arena, "{s}/picture-{d}.ppm", .{ run_dir, self.taken + 1 });
                const command = try std.fmt.allocPrint(arena, "{{\"execute\":\"screendump\",\"arguments\":{{\"filename\":\"{s}\",\"device\":\"ipu1\"}}}}", .{path});
                if (try Qmp.tell(arena, io, monitor, command)) |why| {
                    return try std.fmt.allocPrint(arena, "the machine gave no picture ({s}): a picture is there only once a frame has been shown", .{why});
                }
                const bytes = Io.Dir.cwd().readFileAlloc(io, path, arena, .unlimited) catch |e| {
                    return try std.fmt.allocPrint(arena, "the picture's file {s} could not be read ({t})", .{ path, e });
                };
                self.last = Ppm.parse(bytes) catch return try std.fmt.allocPrint(arena, "the picture's file {s} is not a PPM as the emulator writes one", .{path});
                self.taken += 1;
                return null;
            },
            .pixel => |pixel| {
                const last = self.last orelse return "no picture has been taken";
                const is = last.at(pixel.x, pixel.y) orelse return try std.fmt.allocPrint(arena, "the picture is {d} by {d}", .{ last.width, last.height });
                if (is != pixel.colour) {
                    try self.wrong.append(arena, try std.fmt.allocPrint(arena, "picture {d}: the pixel at {d}, {d} was to be {x:0>6} and is {x:0>6}", .{ self.taken, pixel.x, pixel.y, pixel.colour, is }));
                }
                return null;
            },
        }
    }
};

/// The far end of the machine's sound path, the mixer's two links, as the emulator's
/// model tells what they saw: records of 20 bytes on the run directory's `sound` socket
/// once `capture` of `/machine/sound` is set (the emulator project's spec, the sound path:
/// the frame on the far end's one clock, 64 bits; a kind and a link, a byte each; flags,
/// 16 bits; two words; little endian). One connection, made at the machine's start, for
/// its life: the model keeps nothing for a listener that is not there.
const Sound = struct {
    io: Io,
    stream: Io.net.Stream,
    receiving: std.Thread,
    /// Whether the far end has been told to send what it sees: at the first take. The
    /// run's own thread's.
    capturing: bool = false,
    /// Whether a take of each link is begun and not yet said what it was to be. The run's
    /// own thread's.
    taking: [2]bool = .{ false, false },
    lock: Io.Mutex = .init,
    /// Every take, in the order they were begun. Under `lock`.
    takes: std.ArrayList(Take) = .empty,
    /// Each link's last take, which what it is sent goes into. Under `lock`.
    current: [2]?usize = .{ null, null },
    /// Records received, of every kind. Under `lock`.
    records: u64 = 0,
    /// Records the model could not hand over because this program fell behind. Under `lock`.
    dropped: u64 = 0,

    const Act = union(enum) {
        clock: enum { run, stop },
        take,
        /// The take ends, and this is what it was to be.
        is: Expect,
    };

    const Take = struct {
        link: u1,
        heard: std.ArrayList(Heard) = .empty,
        /// The far end's frame the take began at: what it numbered before, still on its way
        /// here when the take was asked for, is not the take's.
        from: u64,
        /// The far end's frame the take ended at, once it has.
        until: ?u64 = null,
        is: ?Expect = null,
    };

    /// The question that asks the far end where its one clock is.
    const frames_now = "{\"execute\":\"qom-get\",\"arguments\":{\"path\":\"/machine/sound\",\"property\":\"frames\"}}";

    const record_bytes = 20;
    /// The model's kinds this program reads: a frame the SoC sent, and records dropped
    /// (their count in the first word).
    const kind_sent = 1;
    const kind_dropped = 9;

    fn connect(s: *Sound, io: Io, socket: []const u8) !void {
        const address = try Io.net.UnixAddress.init(socket);
        s.* = .{ .io = io, .stream = try address.connect(io), .receiving = undefined };
        // read as it comes, so that the model's records are never held up
        s.receiving = try std.Thread.spawn(.{}, receive, .{s});
    }

    fn close(s: *Sound) void {
        s.stream.shutdown(s.io, .both) catch {};
        s.receiving.join();
        s.stream.close(s.io);
    }

    fn receive(s: *Sound) void {
        var buf: [256 * record_bytes]u8 = undefined;
        var reader = s.stream.reader(s.io, &buf);
        // to the socket's end: when the machine goes, or this end is shut
        while (true) {
            const r = reader.interface.takeArray(record_bytes) catch return;
            const frame = std.mem.readInt(u64, r[0..8], .little);
            const kind = r[8];
            const link = r[9];
            const flags = std.mem.readInt(u16, r[10..12], .little);
            const left = std.mem.readInt(u32, r[12..16], .little);
            const right = std.mem.readInt(u32, r[16..20], .little);
            s.lock.lockUncancelable(s.io);
            defer s.lock.unlock(s.io);
            s.records += 1;
            if (kind == kind_dropped) s.dropped += left;
            if (kind != kind_sent or link > 1) continue;
            const take = &s.takes.items[s.current[link] orelse continue];
            if (frame < take.from) continue;
            if (take.until) |until| if (frame > until) continue;
            take.heard.append(std.heap.smp_allocator, .{ .frame = frame, .left = signed24(left), .right = signed24(right), .whole = flags & 0b11 == 0 }) catch {};
        }
    }

    /// Do what a test asked of link `link`. Null when it was done; otherwise why it could
    /// not be, in words for the report.
    fn do(s: *Sound, arena: std.mem.Allocator, io: Io, monitor: []const u8, link: u1, act: Act) !?[]const u8 {
        const n = @as(u8, link) + 1;
        switch (act) {
            .clock => |to| return Qmp.tell(arena, io, monitor, try std.fmt.allocPrint(arena, "{{\"execute\":\"qom-set\",\"arguments\":{{\"path\":\"/machine/sound\",\"property\":\"clock-{d}\",\"value\":{s}}}}}", .{ n, if (to == .run) "true" else "false" })),
            .take => {
                if (!s.capturing) {
                    if (try Qmp.tell(arena, io, monitor, "{\"execute\":\"qom-set\",\"arguments\":{\"path\":\"/machine/sound\",\"property\":\"capture\",\"value\":true}}")) |why| return why;
                    s.capturing = true;
                }
                // where the far end's clock is now: the take is what it numbers from here
                const from = try Qmp.ask(arena, io, monitor, u64, frames_now, Qmp.answer_s);
                s.lock.lockUncancelable(s.io);
                defer s.lock.unlock(s.io);
                try s.takes.append(std.heap.smp_allocator, .{ .link = link, .from = from });
                s.current[link] = s.takes.items.len - 1;
                s.taking[link] = true;
            },
            .is => |expect| {
                if (!s.taking[link]) return "no take of that link is begun";
                // where the far end's clock is now: what it numbered after is not the take's
                const now = try Qmp.ask(arena, io, monitor, u64, frames_now, Qmp.answer_s);
                s.lock.lockUncancelable(s.io);
                defer s.lock.unlock(s.io);
                const take = &s.takes.items[s.current[link].?];
                take.until = now;
                take.is = expect;
                s.taking[link] = false;
            },
        }
        return null;
    }

    /// Wait until the far end has sent what it had: nothing new for three looks running,
    /// or five seconds.
    fn settle(s: *Sound) !void {
        var last: u64 = std.math.maxInt(u64);
        var quiet: u32 = 0;
        var looks: u32 = 0;
        while (quiet < 3 and looks < 50) : (looks += 1) {
            s.lock.lockUncancelable(s.io);
            const now = s.records;
            s.lock.unlock(s.io);
            quiet = if (now == last) quiet + 1 else 0;
            last = now;
            try s.io.sleep(.fromMilliseconds(100), .awake);
        }
    }

    /// What is wrong with the run's takes, a line each: one that is not what the test said
    /// it was to be, and one a test began and never said anything of.
    fn wrong(s: *Sound, arena: std.mem.Allocator) ![]const []const u8 {
        s.lock.lockUncancelable(s.io);
        defer s.lock.unlock(s.io);
        return unmet(arena, s.takes.items, s.dropped);
    }

    /// The same, of a list of takes: a line names a take by its number on its link.
    fn unmet(arena: std.mem.Allocator, takes: []const Take, dropped: u64) ![]const []const u8 {
        var lines: std.ArrayList([]const u8) = .empty;
        const fell_behind = if (dropped == 0) "" else try std.fmt.allocPrint(arena, "; this program fell behind the far end, which dropped {d} records", .{dropped});
        // each link's takes are told apart by their number, in the order the console has them
        var begun: [2]u32 = .{ 0, 0 };
        for (takes) |take| {
            const n = @as(u8, take.link) + 1;
            begun[take.link] += 1;
            const nth = begun[take.link];
            const is = take.is orelse {
                try lines.append(arena, try std.fmt.allocPrint(arena, "take {d} of the sound path's link {d} was begun and never said what it was to be", .{ nth, n }));
                continue;
            };
            const why = try judge(arena, take.heard.items, is) orelse continue;
            try lines.append(arena, switch (is) {
                .silence => |silence| try std.fmt.allocPrint(arena, "take {d} of the sound path's link {d} was to be at least {d} frames of silence: {s}{s}", .{ nth, n, silence.frames, why, fell_behind }),
                .tone => |tone| try std.fmt.allocPrint(arena, "take {d} of the sound path's link {d} was to be at least {d} frames of a tone within {d}.{d:0>3} Hz of {d}.{d:0>3} Hz, its greatest sample from {d} to {d}: {s}{s}", .{ nth, n, tone.frames, tone.within / 1000, tone.within % 1000, tone.millihertz / 1000, tone.millihertz % 1000, tone.low, tone.high, why, fell_behind }),
            });
        }
        return lines.items;
    }
};

/// The pointing device a test may ask for: QEMU's own `usb-mouse`, in whichever of the
/// machine's two USB-A sockets is free, plugged, pulled and moved over the monitor as the
/// emulator project's interface gives it (its docs/interface.md, "a USB keyboard and a USB
/// relative pointer"). One at a time: the monitor's `input-send-event` names no input device,
/// and with two pointers in, which of them it reaches is not stated.
///
/// What the device does with what it is sent (QEMU 10.2.1, hw/input/hid.c and
/// hw/usb/dev-hid.c): the events of one `input-send-event` are one change, which the device
/// reports as soon as the machine's kernel asks; a report carries three buttons and two
/// more, and X, Y and the wheel each as a byte from -127 to 127, so a longer motion is
/// several reports, 127 at a time, of which the first carries a button that changed with
/// it; `wheel-up` pressed counts the wheel's usage up by one and `wheel-down` down by one,
/// and their release is nothing.
const Pointer = struct {
    plugged: bool = false,
    /// How many times it has been plugged: the number in each plug's own name in the machine.
    plugs: u32 = 0,

    const Button = enum {
        primary,
        secondary,
        middle,

        /// The monitor's name for it (QEMU's `InputButton`).
        fn name(button: Button) []const u8 {
            return switch (button) {
                .primary => "left",
                .secondary => "right",
                .middle => "middle",
            };
        }
    };

    /// Which way the wheel is turned, by the hand on it.
    const Turn = enum {
        away,
        towards,

        /// The monitor's name for a notch that way: QEMU's `wheel-up` is the wheel turned
        /// away from the hand, as its own windows send it (ui/sdl2.c: a wheel event whose y
        /// is above 0, which SDL gives for a turn away from the user).
        fn name(turn: Turn) []const u8 {
            return switch (turn) {
                .away => "wheel-up",
                .towards => "wheel-down",
            };
        }
    };

    const Act = union(enum) {
        plug,
        pull,
        /// Counts across and down.
        move: struct { dx: i32, dy: i32 },
        button: struct { which: Button, down: bool },
        /// Counts across and down and a button going down, in one report of the device.
        press: struct { which: Button, dx: i32, dy: i32 },
        /// One notch.
        wheel: Turn,
    };

    /// The furthest a test may ask it moved at once, each way.
    const move_most = 32767;

    /// The furthest one report of the device carries, each way: a motion no longer than
    /// this is one report, with the button that went down with it.
    const report_most = 127;

    /// What the monitor is told for what a test asked, or why it is not asked at all: the
    /// test's own fault, never tried again.
    const Told = union(enum) { command: []const u8, refused: []const u8 };

    fn told(pointer: *const Pointer, arena: std.mem.Allocator, act: Act) !Told {
        switch (act) {
            .plug => if (pointer.plugged) return .{ .refused = "a pointing device is plugged in already" },
            .pull, .move, .button, .press, .wheel => if (!pointer.plugged) return .{ .refused = "no pointing device is plugged in" },
        }
        const print = std.fmt.allocPrint;
        // one change of the device: the events of one command (`qmp_input_send_event`)
        const events = "{{\"execute\":\"input-send-event\",\"arguments\":{{\"events\":[{s}]}}}}";
        const axis = "{{\"type\":\"rel\",\"data\":{{\"axis\":\"{s}\",\"value\":{d}}}}}";
        const button = "{{\"type\":\"btn\",\"data\":{{\"down\":{},\"button\":\"{s}\"}}}}";
        return .{
            .command = switch (act) {
                // a name of its own each plug, as a stick's has (`Stick.plugId`)
                .plug => try print(arena, "{{\"execute\":\"device_add\",\"arguments\":{{\"driver\":\"usb-mouse\",\"bus\":\"usb-bus.1\",\"id\":\"pointer{d}\"}}}}", .{pointer.plugs + 1}),
                .pull => try print(arena, "{{\"execute\":\"device_del\",\"arguments\":{{\"id\":\"pointer{d}\"}}}}", .{pointer.plugs}),
                .move => |by| try print(arena, events, .{try print(arena, axis ++ "," ++ axis, .{ "x", by.dx, "y", by.dy })}),
                .button => |is| try print(arena, events, .{try print(arena, button, .{ is.down, is.which.name() })}),
                .press => |by| try print(arena, events, .{try print(arena, axis ++ "," ++ axis ++ "," ++ button, .{ "x", by.dx, "y", by.dy, true, by.which.name() })}),
                // pressed is the notch; released, so that the next press is one
                .wheel => |turn| try print(arena, events, .{try print(arena, button ++ "," ++ button, .{ true, turn.name(), false, turn.name() })}),
            },
        };
    }

    /// Do what a test asked. Null when it was done; otherwise why it could not be, in words
    /// for the report: the test's fault, or the machine's own words for its refusal.
    fn do(pointer: *Pointer, arena: std.mem.Allocator, io: Io, monitor: []const u8, act: Act) !?[]const u8 {
        const command = switch (try pointer.told(arena, act)) {
            .command => |command| command,
            .refused => |why| return why,
        };
        if (try Qmp.tell(arena, io, monitor, command)) |why| return why;
        switch (act) {
            .plug => {
                pointer.plugs += 1;
                pointer.plugged = true;
            },
            .pull => pointer.plugged = false,
            .move, .button, .press, .wheel => {},
        }
        return null;
    }
};

/// The keyboard a test may ask for: QEMU's own `usb-kbd`, plugged, pulled and pressed as the
/// pointing device is. One at a time, for the same reason. Beside a pointing device a key goes
/// to the keyboard and a motion or a button to the pointer (the emulator project's
/// docs/interface.md).
const Keyboard = struct {
    plugged: bool = false,
    /// How many times it has been plugged: the number in each plug's own name in the machine.
    plugs: u32 = 0,

    /// The keys, by the monitor's names for them (QEMU's `QKeyCode`).
    const Key = enum { f1, ctrl, pgdn };

    const Act = union(enum) { plug, pull, key: struct { which: Key, down: bool } };

    /// What the monitor is told for what a test asked, or why it is not asked at all: the
    /// test's own fault, never tried again.
    fn told(keyboard: *const Keyboard, arena: std.mem.Allocator, act: Act) !union(enum) { command: []const u8, refused: []const u8 } {
        switch (act) {
            .plug => if (keyboard.plugged) return .{ .refused = "a keyboard is plugged in already" },
            .pull, .key => if (!keyboard.plugged) return .{ .refused = "no keyboard is plugged in" },
        }
        const print = std.fmt.allocPrint;
        return .{ .command = switch (act) {
            .plug => try print(arena, "{{\"execute\":\"device_add\",\"arguments\":{{\"driver\":\"usb-kbd\",\"bus\":\"usb-bus.1\",\"id\":\"keyboard{d}\"}}}}", .{keyboard.plugs + 1}),
            .pull => try print(arena, "{{\"execute\":\"device_del\",\"arguments\":{{\"id\":\"keyboard{d}\"}}}}", .{keyboard.plugs}),
            .key => |is| try print(arena, "{{\"execute\":\"input-send-event\",\"arguments\":{{\"events\":[{{\"type\":\"key\",\"data\":{{\"down\":{},\"key\":{{\"type\":\"qcode\",\"data\":\"{t}\"}}}}}}]}}}}", .{ is.down, is.which }),
        } };
    }

    /// Do what a test asked. Null when it was done; otherwise why it could not be, in words
    /// for the report: the test's fault, or the machine's own words for its refusal.
    fn do(keyboard: *Keyboard, arena: std.mem.Allocator, io: Io, monitor: []const u8, act: Act) !?[]const u8 {
        const command = switch (try keyboard.told(arena, act)) {
            .command => |command| command,
            .refused => |why| return why,
        };
        if (try Qmp.tell(arena, io, monitor, command)) |why| return why;
        switch (act) {
            .plug => {
                keyboard.plugs += 1;
                keyboard.plugged = true;
            },
            .pull => keyboard.plugged = false,
            .key => {},
        }
        return null;
    }
};

/// Where a stick's image has its volume: a megabyte in, behind the partition table
/// (zbuild/stick.zig, which makes it so).
const volume_at_mib = 1;

/// The processor the exFAT tools' package is for: the container is run as that.
const stick_platform = "linux/arm64";

/// The next whole line of the console from `from` on that begins with the far ends' mark:
/// what follows the mark. `from` moves past every whole line looked at; a line still being
/// written is left for the next look.
fn nextMark(console: []const u8, from: *usize) ?[]const u8 {
    while (std.mem.indexOfScalarPos(u8, console, from.*, '\n')) |end| {
        const line = console[from.*..end];
        from.* = end + 1;
        if (std.mem.startsWith(u8, line, far_mark)) return line[far_mark.len..];
    }
    return null;
}

/// Whether `frame` is one of the whole frames in what a far end received: the SoC's
/// transfers are each a frame's length, from the first byte received. On a link where the
/// driver stamps its counter and the tail on every transfer, those bytes are the driver's and
/// are not compared: the rest is what the program wrote.
fn wasSent(link: links.Link, received: []const u8, frame: []const u8) bool {
    var at: usize = 0;
    while (at + frame.len <= received.len) : (at += frame.len) {
        if (sameContent(link, received[at..][0..frame.len], frame)) return true;
    }
    return false;
}

fn sameContent(link: links.Link, got: []const u8, frame: []const u8) bool {
    const counter = link.counter orelse return std.mem.eql(u8, got, frame);
    const tail = frame.len -| links.tail_len;
    for (got, frame, 0..) |a, b, i| {
        if (i >= tail or (i >= counter and i < counter + 2)) continue;
        if (a != b) return false;
    }
    return true;
}

/// The last whole frame of `len` bytes in what a far end received, or what there is when
/// that is less than one.
fn lastSent(received: []const u8, len: usize) []const u8 {
    if (received.len < len) return received;
    const whole = received.len - received.len % len;
    return received[whole - len .. whole];
}

/// The first of `says` the console does not hold after the ones before it, or the first of
/// `also` it does not hold at all; null when it holds them all.
fn missingOf(console: []const u8, says: []const []const u8, also: []const []const u8) ?[]const u8 {
    var from: usize = 0;
    for (says) |text| {
        const at = std.mem.indexOfPos(u8, console, from, text) orelse return text;
        from = at + text.len;
    }
    for (also) |text| if (std.mem.indexOf(u8, console, text) == null) return text;
    return null;
}

/// The machine's monitor: QEMU's own protocol on the run directory's `qmp` socket, the
/// emulator project's interface for what the machine says of itself. It takes one client at
/// a time, so each question is a connection of its own: the capabilities, the command, its
/// answer.
const Qmp = struct {
    /// `query-status`: `shutdown` once the erp controller has taken the supply. Nothing
    /// else on this machine raises a shutdown.
    const Status = struct { status: []const u8 };

    /// Seconds of the host's time a question has from its connection to its answer, where one
    /// not answered ends the start. The clock's question, asked again and again, has its own
    /// (`Clock.answer_s`).
    const answer_s: u31 = 30;

    /// What a command answers. One the machine refuses is `error.Refused`.
    fn ask(arena: std.mem.Allocator, io: Io, socket: []const u8, comptime Answer: type, command: []const u8, seconds: u31) !Answer {
        const said = try exchange(arena, io, socket, command, seconds);
        const answered = if (said.@"return") |is| std.json.parseFromValueLeaky(Answer, arena, is, .{ .ignore_unknown_fields = true }) else error.Refused;
        return answered catch |e| {
            told(arena, io, command, e, said.line);
            return e;
        };
    }

    /// A command that answers nothing: null when the machine did it, or the machine's own
    /// words for why it did not. Each is kept in the run's record with its answer.
    fn tell(arena: std.mem.Allocator, io: Io, socket: []const u8, command: []const u8) !?[]const u8 {
        const said = try exchange(arena, io, socket, command, answer_s);
        told(arena, io, command, null, said.line);
        return if (said.@"error") |why| why.desc else null;
    }

    /// One command and what answers it. The machine says its greeting and events of its own
    /// whenever they happen, so an answer is known by the `id` its command was given. All of
    /// it has `seconds` from here, whatever else is said meanwhile: then `error.NoAnswer`. A
    /// question that was connected and had no answer that can be read is kept in the run's
    /// record with what came.
    fn exchange(arena: std.mem.Allocator, io: Io, socket: []const u8, command: []const u8, seconds: u31) !Said {
        const posix = std.posix;
        var address: posix.sockaddr.un = .{ .family = posix.AF.UNIX, .path = @splat(0) };
        if (socket.len >= address.path.len) return error.NameTooLong;
        @memcpy(address.path[0..socket.len], socket);
        // the system's own calls: the connection has a limit only where it is set on the
        // socket before it is made
        const sys = posix.system;
        const made = sys.socket(posix.AF.UNIX, posix.SOCK.STREAM, 0);
        if (posix.errno(made) != .SUCCESS) return error.NoSocket;
        const fd: posix.fd_t = @intCast(made);
        defer _ = sys.close(fd);
        var lines: Lines = .{ .fd = fd, .io = io, .began = .now(io, .awake), .within_ms = @as(i64, seconds) * std.time.ms_per_s };
        // a monitor whose queue of connections is full holds a connect as one that says
        // nothing holds a read
        try lines.limitWrites();
        if (posix.errno(sys.connect(fd, @ptrCast(&address), @sizeOf(posix.sockaddr.un))) != .SUCCESS) return error.NoConnection;
        return lines.converse(arena, command) catch |e| {
            told(arena, io, command, e, lines.held[0..lines.len]);
            return e;
        };
    }

    /// An answer: one of `return` and `error`, and the line it was read from.
    const Said = struct {
        @"return": ?std.json.Value = null,
        @"error": ?struct { desc: []const u8 } = null,
        id: ?std.json.Value = null,
        line: []const u8 = "",

        /// Whether it answers the command given `id`. A command that could not be read is
        /// refused with no id.
        fn answers(self: Said, id: []const u8) bool {
            const of = self.id orelse return self.@"error" != null;
            return of == .string and std.mem.eql(u8, of.string, id);
        }
    };

    /// The monitor's lines read from its socket, all within one limit.
    const Lines = struct {
        fd: std.posix.fd_t,
        io: Io,
        began: Io.Timestamp,
        within_ms: i64,
        held: [4096]u8 = undefined,
        len: usize = 0,
        /// Where the line last given ended: dropped at the next call.
        taken: usize = 0,

        fn leftMs(self: *const Lines) error{NoAnswer}!i32 {
            const left = self.within_ms - self.began.untilNow(self.io, .awake).toMilliseconds();
            return if (left > 0) @intCast(left) else error.NoAnswer;
        }

        fn limitWrites(self: *const Lines) !void {
            const left = try self.leftMs();
            const within: std.posix.timeval = .{ .sec = @divTrunc(left, std.time.ms_per_s), .usec = @rem(left, std.time.ms_per_s) * std.time.us_per_ms };
            // the system's own call: macOS refuses it once the machine has closed its end, which
            // the library's takes for a defect
            const rc = std.posix.system.setsockopt(self.fd, std.posix.SOL.SOCKET, std.posix.SO.SNDTIMEO, std.mem.asBytes(&within), @sizeOf(std.posix.timeval));
            if (std.posix.errno(rc) != .SUCCESS) return error.NotSaid;
        }

        fn next(self: *Lines) ![]const u8 {
            std.mem.copyForwards(u8, &self.held, self.held[self.taken..self.len]);
            self.len -= self.taken;
            self.taken = 0;
            while (true) {
                const left = try self.leftMs();
                if (std.mem.indexOfScalar(u8, self.held[0..self.len], '\n')) |end| {
                    self.taken = end + 1;
                    return self.held[0..self.taken];
                }
                if (self.len == self.held.len) return error.LineTooLong;
                var fds = [_]std.posix.pollfd{.{ .fd = self.fd, .events = std.posix.POLL.IN, .revents = 0 }};
                if (try std.posix.poll(&fds, left) == 0) return error.NoAnswer;
                const got = try std.posix.read(self.fd, self.held[self.len..]);
                if (got == 0) return error.EndOfStream;
                self.len += got;
            }
        }

        fn say(self: *Lines, text: []const u8) !void {
            var sent: usize = 0;
            while (sent < text.len) {
                try self.limitWrites();
                const rc = std.posix.system.write(self.fd, text[sent..].ptr, text.len - sent);
                if (std.posix.errno(rc) != .SUCCESS) return error.NotSaid;
                sent += @intCast(rc);
            }
        }

        /// The capabilities, then the command. An earlier question given up while the machine
        /// carried it out is answered here, and always before these capabilities are: what
        /// comes after them is this question's own. They may be refused as already taken, by
        /// such a question, and the command is carried out all the same.
        fn converse(self: *Lines, arena: std.mem.Allocator, command: []const u8) !Said {
            _ = try self.answer(arena, "ready", "{\"execute\":\"qmp_capabilities\"}");
            return self.answer(arena, "asked", command);
        }

        /// The command, an object, sent with `id` in it, and its answer.
        fn answer(self: *Lines, arena: std.mem.Allocator, id: []const u8, command: []const u8) !Said {
            try self.say(try std.fmt.allocPrint(arena, "{{\"id\":\"{s}\",{s}\n", .{ id, command[1..] }));
            while (true) {
                const line = try self.next();
                // what is read points into its line, and the line's place is used again
                var said = try std.json.parseFromSliceLeaky(Said, arena, line, .{ .ignore_unknown_fields = true, .allocate = .alloc_always });
                if (!said.answers(id)) continue;
                if (said.@"return" == null and said.@"error" == null) return error.MissingField;
                said.line = try arena.dupe(u8, line);
                return said;
            }
        }
    };

    /// A command and what came of it added to the run's record: the answer's line, or the
    /// error's name and the bytes at hand. A record that cannot be written changes nothing of
    /// the run.
    fn told(arena: std.mem.Allocator, io: Io, command: []const u8, failed: ?anyerror, came: []const u8) void {
        const path = monitor_log orelse return;
        const text = std.fmt.allocPrint(arena, "{s}\n    {s}{s}{s}\n", .{
            command,
            if (failed) |e| @errorName(e) else "",
            if (failed != null) ": " else "",
            std.mem.trimEnd(u8, came, "\r\n"),
        }) catch return;
        const file = Io.Dir.cwd().createFile(io, path, .{ .truncate = false }) catch return;
        defer file.close(io);
        file.writePositionalAll(io, text, file.length(io) catch return) catch {};
    }
};

/// The machine's process, waited for on a thread of its own so that the run can watch the
/// console and the clock meanwhile.
const Waiter = struct {
    machine: *std.process.Child,
    io: Io,
    gone: std.atomic.Value(bool) = .init(false),
    /// Its exit status, or 255 when it did not end by itself. Read once `gone`.
    status: u8 = 255,

    fn wait(self: *Waiter) void {
        if (self.machine.wait(self.io)) |term| switch (term) {
            .exited => |code| self.status = code,
            else => {},
        } else |_| {}
        self.gone.store(true, .release);
    }
};

const Result = struct {
    passed: bool,
    /// The init's word for how the binary ended, or that it said none.
    how: []const u8,
    /// What the console held while the binary ran: its own output, for a failure.
    output: []const u8,
};

/// What the console says of one binary. The init's lines are each on a line of their own;
/// what lies between the line before a binary's and its own is what was written while it ran.
fn resultOf(console: []const u8, name: []const u8) Result {
    var before: usize = 0;
    var from: usize = 0;
    while (std.mem.indexOfPos(u8, console, from, "\n" ++ mark)) |at| {
        const line_start = at + 1 + mark.len;
        const line_end = std.mem.indexOfScalarPos(u8, console, line_start, '\n') orelse console.len;
        const line = console[line_start..line_end];
        if (std.mem.startsWith(u8, line, name) and line.len > name.len and line[name.len] == ' ') {
            // how it ended, then how long it took
            const said = line[name.len + 1 ..];
            const how = said[0 .. std.mem.indexOfScalar(u8, said, ' ') orelse said.len];
            return .{ .passed = std.mem.eql(u8, how, "exit=0"), .how = said, .output = console[before..at] };
        }
        before = line_end;
        from = line_end;
    }
    return .{ .passed = false, .how = no_result, .output = console[before..] };
}

/// The machine's console log, read as it grows and put back together (`Mended`): what is
/// looked for is looked for in `text`, never in the file's raw bytes.
const Console = struct {
    file: Io.File,
    /// Bytes of the file read so far.
    read: u64 = 0,
    mended: Mended = .{},

    fn open(io: Io, path: []const u8) !Console {
        return .{ .file = try Io.Dir.cwd().openFile(io, path, .{}) };
    }

    fn close(c: *Console, io: Io) void {
        c.file.close(io);
    }

    /// Take in what has been written since the last look.
    fn more(c: *Console, arena: std.mem.Allocator, io: Io) !void {
        var buf: [16 * 1024]u8 = undefined;
        while (true) {
            const n = c.file.readPositionalAll(io, &buf, c.read) catch return;
            c.read += n;
            try c.mended.feed(arena, buf[0..n]);
            if (n < buf.len) return;
        }
    }
};

/// The console as its writers wrote it: the kernel's lines each on a line of their own, and
/// the programs' lines whole. The console is one wire with two writers. A program's line
/// reaches the port in pieces (its text, then its line's end; a long one in more), and the
/// kernel writes a line of its own whole, under the port's lock, wherever it falls: between
/// two pieces of a program's line when it falls there. Seen on run
/// .run/zlktr-xz/18ea98f318638470, whose console held
///
///   zlktr-far: stick plug 1[   19.470020] sd 0:0:0:0: [sda] Synchronize Cache(10) failed: ...
///
/// with the mark's own line end after it: a mark that could not be read, and a run failed
/// for it, about once in fifteen runs of the drive's cases, which make the kernel talk (a
/// stick pulled) as they write their next mark.
///
/// What it rests on: a kernel line always begins with its time stamp, in exactly this
/// shape: `[`, spaces, digits, a point, six digits, `]` (the kernel's CONFIG_PRINTK_TIME,
/// which the consoles here have), and is always whole. So where that shape begins inside a
/// line, what is before it is a piece of a program's line, the rest of the line is the
/// kernel's, and the program's line goes on in the line after. The kernel's line is given
/// a line of its own, before the program's; the program's pieces are joined. A line with
/// no such shape inside it comes out as it went in.
///
/// Lines are ended by a line feed alone: a serial console's carriage returns are dropped.
/// A last line with no end yet is held back until its end arrives, or `finish`.
const Mended = struct {
    /// The console as put back together: whole lines only.
    text: std.ArrayList(u8) = .empty,
    /// The raw line being read, to its line feed.
    line: std.ArrayList(u8) = .empty,
    /// The pieces of a program's line before a kernel line that fell inside it, waiting
    /// for the line's rest.
    held: std.ArrayList(u8) = .empty,
    /// How many of the programs' lines had a kernel line taken out of them.
    count: u32 = 0,

    fn feed(m: *Mended, arena: std.mem.Allocator, bytes: []const u8) !void {
        for (bytes) |byte| switch (byte) {
            '\r' => {},
            '\n' => {
                try m.take(arena, m.line.items);
                m.line.clearRetainingCapacity();
            },
            else => try m.line.append(arena, byte),
        };
    }

    /// The machine has stopped: what was held back is its last line, as far as it got.
    fn finish(m: *Mended, arena: std.mem.Allocator) !void {
        if (m.held.items.len == 0 and m.line.items.len == 0) return;
        try m.take(arena, m.line.items);
        m.line.clearRetainingCapacity();
        if (m.held.items.len != 0) {
            try m.text.appendSlice(arena, m.held.items);
            try m.text.append(arena, '\n');
            m.held.clearRetainingCapacity();
        }
    }

    /// One raw line, without its end.
    fn take(m: *Mended, arena: std.mem.Allocator, raw: []const u8) !void {
        if (stampIn(raw)) |at| {
            // the kernel's line, on a line of its own; what is before it is a program's
            if (at != 0) {
                if (m.held.items.len == 0) m.count += 1;
                try m.held.appendSlice(arena, raw[0..at]);
            }
            try m.text.appendSlice(arena, raw[at..]);
            try m.text.append(arena, '\n');
            return;
        }
        // a program's line, or the rest of one: joined to what was held of it
        try m.text.appendSlice(arena, m.held.items);
        m.held.clearRetainingCapacity();
        try m.text.appendSlice(arena, raw);
        try m.text.append(arena, '\n');
    }

    /// Where a kernel line begins in a raw line: the first place its time stamp's exact
    /// shape is, or null when it is nowhere in the line.
    fn stampIn(raw: []const u8) ?usize {
        var from: usize = 0;
        while (std.mem.indexOfScalarPos(u8, raw, from, '[')) |open| : (from = open + 1) {
            var i = open + 1;
            while (i < raw.len and raw[i] == ' ') i += 1;
            const whole = i;
            while (i < raw.len and std.ascii.isDigit(raw[i])) i += 1;
            if (i == whole or i >= raw.len or raw[i] != '.') continue;
            i += 1;
            const part = i;
            while (i < raw.len and std.ascii.isDigit(raw[i])) i += 1;
            if (i - part != 6 or i >= raw.len or raw[i] != ']') continue;
            return open;
        }
        return null;
    }
};

/// A value of kernel.lock: its line `<name> = "<value>"`.
fn lockValue(arena: std.mem.Allocator, io: Io, path: []const u8, comptime name: []const u8) ![]const u8 {
    const text = try Io.Dir.cwd().readFileAlloc(io, path, arena, .unlimited);
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        const value = std.mem.cutPrefix(u8, line, name ++ " = \"") orelse continue;
        return std.mem.trimEnd(u8, value, "\"");
    }
    return error.KernelLockValue;
}

/// The commit a build in the kernel store was made from: `source.commit` of the manifest in
/// the build's directory, which is the variant's parent.
fn manifestCommit(arena: std.mem.Allocator, io: Io, variant_dir: []const u8) ![]const u8 {
    const path = try std.fs.path.join(arena, &.{ std.fs.path.dirname(variant_dir) orelse return error.KernelManifest, "manifest.json" });
    const text = try Io.Dir.cwd().readFileAlloc(io, path, arena, .unlimited);
    const Manifest = struct { source: struct { commit: []const u8 } };
    const manifest = std.json.parseFromSliceLeaky(Manifest, arena, text, .{ .ignore_unknown_fields = true }) catch return error.KernelManifest;
    return manifest.source.commit;
}

/// The emulator build the machine ran on, as its machine.json names it: the emulator
/// project's commit, and the QEMU program made from it by the start of its SHA-256.
fn qemuBuild(arena: std.mem.Allocator, io: Io, run_dir: []const u8) ![]const u8 {
    const path = try std.fs.path.join(arena, &.{ run_dir, "machine.json" });
    const text = Io.Dir.cwd().readFileAlloc(io, path, arena, .unlimited) catch return "unknown";
    const Note = struct { qemu_sha256: []const u8 = "", qemu_build: ?struct { commit: []const u8 } = null };
    const note = std.json.parseFromSliceLeaky(Note, arena, text, .{ .ignore_unknown_fields = true }) catch return "unknown";
    const commit = if (note.qemu_build) |build| build.commit else "unknown";
    return std.fmt.allocPrint(arena, "{s} (QEMU {s})", .{ commit, note.qemu_sha256[0..@min(12, note.qemu_sha256.len)] });
}

/// The starts the command line asks for, one a group of arguments, with `--then` between.
fn parse(arena: std.mem.Allocator, argv: []const []const u8) ![]const Args {
    var starts: std.ArrayList(Args) = .empty;
    var from: usize = 1;
    while (from <= argv.len) {
        var to = from;
        while (to < argv.len and !std.mem.eql(u8, argv[to], "--then")) to += 1;
        try starts.append(arena, try parseStart(arena, argv[from..to]));
        from = to + 1;
    }
    return starts.items;
}

fn parseStart(arena: std.mem.Allocator, argv: []const []const u8) !Args {
    var args: Args = .{};
    var names: std.ArrayList([]const u8) = .empty;
    var name_areas: std.ArrayList([]const u8) = .empty;
    var says: std.ArrayList([]const u8) = .empty;
    var also: std.ArrayList([]const u8) = .empty;
    var off_says: std.ArrayList([]const u8) = .empty;
    var restarted_says: std.ArrayList([]const u8) = .empty;
    var never: std.ArrayList([]const u8) = .empty;
    var ssh: std.ArrayList(Args.Asked) = .empty;
    var i: usize = 0;
    while (i < argv.len) : (i += 1) {
        const arg = argv[i];
        if (!std.mem.startsWith(u8, arg, "--")) {
            // a binary is of the area named before it
            if (args.area.len == 0) return error.Usage;
            try names.append(arena, arg);
            try name_areas.append(arena, args.area);
            continue;
        }
        i += 1;
        if (i == argv.len) return error.Usage;
        const value = argv[i];
        if (std.mem.eql(u8, arg, "--lock")) {
            args.lock = value;
        } else if (std.mem.eql(u8, arg, "--variant")) {
            args.variant = value;
        } else if (std.mem.eql(u8, arg, "--restarted-says")) {
            try restarted_says.append(arena, value);
        } else if (std.mem.eql(u8, arg, "--xzk")) {
            args.xzk = value;
        } else if (std.mem.eql(u8, arg, "--zlktr-emu")) {
            args.zlktr_emu = value;
        } else if (std.mem.eql(u8, arg, "--link-hold-us")) {
            args.link_hold_us = value;
        } else if (std.mem.eql(u8, arg, "--emulator-lock")) {
            args.emulator_lock = value;
        } else if (std.mem.eql(u8, arg, "--emulators")) {
            args.emulators = value;
        } else if (std.mem.eql(u8, arg, "--runs")) {
            args.runs = value;
        } else if (std.mem.eql(u8, arg, "--initramfs")) {
            args.initramfs = value;
        } else if (std.mem.eql(u8, arg, "--nand")) {
            args.nand = value;
        } else if (std.mem.eql(u8, arg, "--nand-blank")) {
            args.nand_blank = try std.fmt.parseInt(u64, value, 10);
        } else if (std.mem.eql(u8, arg, "--line-words")) {
            args.line_words = value;
        } else if (std.mem.eql(u8, arg, "--stays")) {
            args.stays = try std.fmt.parseInt(u32, value, 10);
        } else if (std.mem.eql(u8, arg, "--first-program")) {
            args.first_program = value;
        } else if (std.mem.eql(u8, arg, "--covers")) {
            args.covers = value;
        } else if (std.mem.eql(u8, arg, "--area")) {
            args.area = value;
        } else if (std.mem.eql(u8, arg, "--say")) {
            args.say = value;
        } else if (std.mem.eql(u8, arg, "--ends")) {
            args.ends = if (std.mem.eql(u8, value, "restart")) .restart else if (std.mem.eql(u8, value, "shutdown")) .shutdown else if (std.mem.eql(u8, value, "standby")) .standby else return error.Usage;
        } else if (std.mem.eql(u8, arg, "--on-again-at")) {
            args.on_again_at = value;
        } else if (std.mem.eql(u8, arg, "--switch")) {
            if (!std.mem.eql(u8, value, "stays-on")) return error.Usage;
            args.switch_stays_on = true;
        } else if (std.mem.eql(u8, arg, "--says")) {
            try says.append(arena, value);
        } else if (std.mem.eql(u8, arg, "--off-says")) {
            try off_says.append(arena, value);
        } else if (std.mem.eql(u8, arg, "--also")) {
            try also.append(arena, value);
        } else if (std.mem.eql(u8, arg, "--never")) {
            try never.append(arena, value);
        } else if (std.mem.eql(u8, arg, "--stick")) {
            args.stick = value;
        } else if (std.mem.eql(u8, arg, "--stick-tools")) {
            args.stick_tools = value;
        } else if (std.mem.eql(u8, arg, "--stick-container")) {
            args.stick_container = value;
        } else if (std.mem.eql(u8, arg, "--sound")) {
            if (!std.mem.eql(u8, value, "yes")) return error.Usage;
            args.sound = true;
        } else if (std.mem.eql(u8, arg, "--picture")) {
            if (!std.mem.eql(u8, value, "yes")) return error.Usage;
            args.picture = true;
        } else if (std.mem.eql(u8, arg, "--ssh-key")) {
            args.ssh_key = value;
        } else if (std.mem.eql(u8, arg, "--ssh") or std.mem.eql(u8, arg, "--ssh-tty")) {
            try ssh.append(arena, .{ .command = value, .terminal = std.mem.eql(u8, arg, "--ssh-tty") });
        } else if (std.mem.eql(u8, arg, "--ssh-input")) {
            // the file the command named just before it is given as its input
            if (ssh.items.len == 0 or ssh.items[ssh.items.len - 1].input != null or ssh.items[ssh.items.len - 1].terminal) return error.Usage;
            ssh.items[ssh.items.len - 1].input = value;
        } else if (std.mem.eql(u8, arg, "--ssh-says")) {
            // what the command named just before it is to write
            if (ssh.items.len == 0 or ssh.items[ssh.items.len - 1].says != null) return error.Usage;
            ssh.items[ssh.items.len - 1].says = value;
        } else if (std.mem.eql(u8, arg, "--limit")) {
            args.limit = try std.fmt.parseInt(u32, value, 10);
        } else return error.Usage;
    }
    args.names = names.items;
    args.name_areas = name_areas.items;
    args.says = says.items;
    args.also = also.items;
    args.off_says = off_says.items;
    args.restarted_says = restarted_says.items;
    args.never = never.items;
    args.ssh = ssh.items;
    // a group that only says something has nothing else in it
    if (args.say.len != 0) return if (argv.len == 2) args else error.Usage;
    if (args.lock.len == 0 or args.variant.len == 0 or args.xzk.len == 0 or args.runs.len == 0) return error.Usage;
    // a root from somewhere: a RAM root, or the NAND's; a chip made blank is a chip named
    if (args.initramfs.len == 0 and args.nand.len == 0) return error.Usage;
    if (args.nand_blank != 0 and args.nand.len == 0) return error.Usage;
    // the emulator: a command named outright, or the lock and the store its build is taken from
    if ((args.zlktr_emu.len != 0) == (args.emulator_lock.len != 0) or (args.emulator_lock.len != 0) != (args.emulators.len != 0)) return error.Usage;
    if (args.covers.len == 0 or args.area.len == 0 or args.limit == 0) return error.Usage;
    // one kind of start or the other
    if ((args.names.len == 0) == (args.says.len == 0)) return error.Usage;
    // a machine is asked over SSH with a key, each command with what it is to write, and
    // only in a start whose first program is the one under test
    if ((args.ssh_key.len != 0) != (args.ssh.len != 0)) return error.Usage;
    for (args.ssh) |asked| if (asked.says == null) return error.Usage;
    if (args.names.len != 0 and (args.ssh.len != 0 or args.never.len != 0)) return error.Usage;
    // a restart on the way is asked for by the last question over SSH, in a start that then
    // ends at its switch
    if (args.restarted_says.len != 0 and (args.ssh.len == 0 or args.ends != .shutdown)) return error.Usage;
    // a stick is its image, and what checks it, together; and only in a start of tests
    if ((args.stick.len != 0) != (args.stick_tools.len != 0) or (args.stick.len != 0) != (args.stick_container.len != 0)) return error.Usage;
    if (args.stick.len != 0 and args.names.len == 0) return error.Usage;
    // a restart is a first program's start: told when the switch comes back on, or asked by
    // the first program with the switch never moved, everything said before it
    if (args.ends != .shutdown and args.names.len != 0) return error.Usage;
    if (args.on_again_at.len != 0 and (args.ends != .restart or args.switch_stays_on)) return error.Usage;
    if (args.ends == .restart and args.on_again_at.len == 0 and !args.switch_stays_on) return error.Usage;
    if (args.switch_stays_on and (args.ends != .restart or args.off_says.len != 0)) return error.Usage;
    // staying up is a first program's, and what it says at its switch tells the two apart
    if (args.stays != 0 and (args.ends != .shutdown or args.off_says.len == 0)) return error.Usage;
    return args;
}

const testing = std.testing;

const sample =
    \\[    1.9] Run /init as init process
    \\
    \\zlktr-test: start
    \\1/2 a...OK
    \\All 2 tests passed.
    \\
    \\zlktr-test: os exit=0
    \\1/3 b...FAIL
    \\
    \\zlktr-test: os-system exit=1
    \\
    \\zlktr-test: deck killed=11
    \\
    \\zlktr-test: done
    \\
;

const common = [_][]const u8{ "--lock", "l", "--variant", "utility", "--xzk", "x", "--zlktr-emu", "e", "--runs", "r", "--initramfs", "i", "--limit", "60" };

test "the command line is one start or several: binaries each of the area named before them, then the boot" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const argv = [_][]const u8{"emu_test"} ++ common ++ [_][]const u8{ "--covers", "the whole set", "--area", "os", "os", "os-system", "--area", "links", "links-machine", "--then" } ++
        common ++ [_][]const u8{ "--covers", "the area boot", "--area", "boot", "--says", "a", "--off-says", "b" };
    const starts = try parse(arena, &argv);
    try testing.expectEqual(@as(usize, 2), starts.len);
    try testing.expectEqual(@as(usize, 3), starts[0].names.len);
    try testing.expectEqualStrings("os-system", starts[0].names[1]);
    try testing.expectEqualStrings("os", starts[0].name_areas[1]);
    try testing.expectEqualStrings("links", starts[0].name_areas[2]);
    try testing.expectEqualStrings("the whole set", starts[0].covers);
    try testing.expectEqual(@as(u32, 60), starts[0].limit);
    try testing.expectEqualStrings("boot", starts[1].area);
    try testing.expectEqualStrings("a", starts[1].says[0]);
    // a group that only says something, then a start
    const said = [_][]const u8{ "emu_test", "--say", "nothing to run", "--then" } ++ common ++ [_][]const u8{ "--covers", "c", "--area", "boot", "--says", "a" };
    const two = try parse(arena, &said);
    try testing.expectEqualStrings("nothing to run", two[0].say);
    try testing.expectEqualStrings("a", two[1].says[0]);
}

test {
    _ = tree_line;
}

test "a command line that does not say what it covers, or whose area a binary is of, or that is two kinds of start, is refused" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const head = [_][]const u8{"emu_test"} ++ common;
    try testing.expectError(error.Usage, parse(arena, &(head ++ [_][]const u8{ "--area", "os", "os" })));
    try testing.expectError(error.Usage, parse(arena, &(head ++ [_][]const u8{ "--covers", "c", "os" })));
    try testing.expectError(error.Usage, parse(arena, &(head ++ [_][]const u8{ "--covers", "c", "--area", "os" })));
    try testing.expectError(error.Usage, parse(arena, &(head ++ [_][]const u8{ "--covers", "c", "--area", "os", "os", "--says", "a" })));
    // nothing after a `--then`, and nothing at all
    try testing.expectError(error.Usage, parse(arena, &(head ++ [_][]const u8{ "--covers", "c", "--area", "os", "os", "--then" })));
    try testing.expectError(error.Usage, parse(arena, &.{"emu_test"}));
    try testing.expectError(error.Usage, parse(arena, &.{ "emu_test", "--say", "x", "--limit", "1" }));
    // a start that ends in a restart says when the switch comes back on, and is no tests' start
    const first = head ++ [_][]const u8{ "--covers", "c", "--area", "restart", "--says", "a" };
    try testing.expectError(error.Usage, parse(arena, &(first ++ [_][]const u8{ "--ends", "restart" })));
    try testing.expectError(error.Usage, parse(arena, &(first ++ [_][]const u8{ "--on-again-at", "a" })));
    try testing.expectError(error.Usage, parse(arena, &(first ++ [_][]const u8{ "--ends", "reboot", "--on-again-at", "a" })));
    try testing.expectError(error.Usage, parse(arena, &(head ++ [_][]const u8{ "--covers", "c", "--area", "os", "os", "--ends", "restart", "--on-again-at", "a" })));
    const restart = try parse(arena, &(first ++ [_][]const u8{ "--ends", "restart", "--on-again-at", "a" }));
    try testing.expect(restart[0].ends == .restart);
    try testing.expectEqualStrings("a", restart[0].on_again_at);
    // or asked by the first program, the switch never moved: then nothing is said after a
    // switch-off, and nothing moves it back on
    // a start that ends in standby moves no switch, and is no tests' start
    const standby = try parse(arena, &(first ++ [_][]const u8{ "--ends", "standby", "--off-says", "b" }));
    try testing.expect(standby[0].ends == .standby and !standby[0].switch_stays_on);
    try testing.expectError(error.Usage, parse(arena, &(first ++ [_][]const u8{ "--ends", "standby", "--on-again-at", "a" })));
    try testing.expectError(error.Usage, parse(arena, &(first ++ [_][]const u8{ "--ends", "standby", "--switch", "stays-on" })));
    try testing.expectError(error.Usage, parse(arena, &(head ++ [_][]const u8{ "--covers", "c", "--area", "os", "os", "--ends", "standby" })));
    const asked = try parse(arena, &(first ++ [_][]const u8{ "--ends", "restart", "--switch", "stays-on" }));
    try testing.expect(asked[0].switch_stays_on);
    try testing.expectError(error.Usage, parse(arena, &(first ++ [_][]const u8{ "--switch", "stays-on" })));
    try testing.expectError(error.Usage, parse(arena, &(first ++ [_][]const u8{ "--ends", "restart", "--switch", "stays-on", "--on-again-at", "a" })));
    try testing.expectError(error.Usage, parse(arena, &(first ++ [_][]const u8{ "--ends", "restart", "--switch", "stays-on", "--off-says", "b" })));
    try testing.expectError(error.Usage, parse(arena, &(first ++ [_][]const u8{ "--ends", "restart", "--switch", "off" })));
    // one that is to stay up ends at its switch, with something to say there
    const stays = try parse(arena, &(first ++ [_][]const u8{ "--stays", "10", "--off-says", "b", "--line-words", "x=1" }));
    try testing.expectEqual(@as(u32, 10), stays[0].stays);
    try testing.expectEqualStrings("x=1", stays[0].line_words);
    try testing.expectError(error.Usage, parse(arena, &(first ++ [_][]const u8{ "--stays", "10" })));
    try testing.expectError(error.Usage, parse(arena, &(first ++ [_][]const u8{ "--stays", "10", "--ends", "restart", "--switch", "stays-on" })));
}

test "what a machine is asked over SSH: a key, and each command with what it is to write; never without both" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const first = [_][]const u8{"emu_test"} ++ common ++ [_][]const u8{ "--covers", "c", "--area", "root", "--says", "a" };
    const starts = try parse(arena, &(first ++ [_][]const u8{ "--never", "n", "--ssh-key", "k", "--ssh", "readlink /proc/1/exe", "--ssh-says", "/sbin/supervisor", "--ssh-tty", "tty", "--ssh-says", "/dev/pts/0" }));
    try testing.expectEqualStrings("n", starts[0].never[0]);
    try testing.expectEqualStrings("k", starts[0].ssh_key);
    try testing.expectEqual(@as(usize, 2), starts[0].ssh.len);
    try testing.expectEqualStrings("readlink /proc/1/exe", starts[0].ssh[0].command);
    try testing.expectEqualStrings("/sbin/supervisor", starts[0].ssh[0].says.?);
    try testing.expect(!starts[0].ssh[0].terminal and starts[0].ssh[1].terminal);
    // a command with nothing it is to write, two things it is to write, something to write
    // and no command; a key with no command and a command with no key; and the tests' start
    try testing.expectError(error.Usage, parse(arena, &(first ++ [_][]const u8{ "--ssh-key", "k", "--ssh", "x" })));
    try testing.expectError(error.Usage, parse(arena, &(first ++ [_][]const u8{ "--ssh-key", "k", "--ssh", "x", "--ssh-says", "y", "--ssh-says", "z" })));
    try testing.expectError(error.Usage, parse(arena, &(first ++ [_][]const u8{ "--ssh-key", "k", "--ssh-says", "y" })));
    try testing.expectError(error.Usage, parse(arena, &(first ++ [_][]const u8{ "--ssh-key", "k" })));
    try testing.expectError(error.Usage, parse(arena, &(first ++ [_][]const u8{ "--ssh", "x", "--ssh-says", "y" })));
    const tests = [_][]const u8{"emu_test"} ++ common ++ [_][]const u8{ "--covers", "c", "--area", "os", "os" };
    try testing.expectError(error.Usage, parse(arena, &(tests ++ [_][]const u8{ "--never", "n" })));
}

test "a start names the kernel's variant it boots; a restart on the way is asked for over SSH, in a start that ends at its switch" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const head = [_][]const u8{ "emu_test", "--lock", "l", "--variant", "recovery", "--xzk", "x", "--zlktr-emu", "e", "--runs", "r", "--initramfs", "i", "--limit", "60", "--covers", "c", "--area", "recovery", "--says", "a" };
    const asked = [_][]const u8{ "--ssh-key", "k", "--ssh", "tool restart", "--ssh-says", "asked" };
    const starts = try parse(arena, &(head ++ asked ++ [_][]const u8{ "--restarted-says", "b", "--restarted-says", "c", "--off-says", "d" }));
    try testing.expectEqualStrings("recovery", starts[0].variant);
    try testing.expectEqual(@as(usize, 2), starts[0].restarted_says.len);
    try testing.expectEqualStrings("c", starts[0].restarted_says[1]);
    try testing.expect(starts[0].ends == .shutdown);
    // with nothing asked over SSH there is nothing to ask for the restart, and a start that
    // ends in a restart has none on its way
    try testing.expectError(error.Usage, parse(arena, &(head ++ [_][]const u8{ "--restarted-says", "b" })));
    try testing.expectError(error.Usage, parse(arena, &(head ++ asked ++ [_][]const u8{ "--restarted-says", "b", "--ends", "restart", "--switch", "stays-on" })));
    // a start with no variant named boots nothing
    try testing.expectError(error.Usage, parse(arena, &.{ "emu_test", "--lock", "l", "--xzk", "x", "--zlktr-emu", "e", "--runs", "r", "--initramfs", "i", "--limit", "60", "--covers", "c", "--area", "boot", "--says", "a" }));
    // the emulator is a command named outright, or the lock and the store together: never
    // both ways, never neither, never the lock without the store
    const rest = [_][]const u8{ "--runs", "r", "--initramfs", "i", "--limit", "60", "--covers", "c", "--area", "boot", "--says", "a" };
    const before = [_][]const u8{ "emu_test", "--lock", "l", "--variant", "utility", "--xzk", "x" };
    const by_lock = try parse(arena, &(before ++ [_][]const u8{ "--emulator-lock", "e.lock", "--emulators", "store" } ++ rest));
    try testing.expectEqualStrings("e.lock", by_lock[0].emulator_lock);
    try testing.expectEqualStrings("store", by_lock[0].emulators);
    try testing.expectError(error.Usage, parse(arena, &(before ++ rest)));
    try testing.expectError(error.Usage, parse(arena, &(before ++ [_][]const u8{ "--emulator-lock", "e.lock" } ++ rest)));
    try testing.expectError(error.Usage, parse(arena, &(before ++ [_][]const u8{ "--zlktr-emu", "e", "--emulator-lock", "e.lock", "--emulators", "store" } ++ rest)));
}

test "two runs at once have a chip each, which the starts of one share" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    try testing.expectEqualStrings("/runs/release.nand.1f", try ownChip(arena, "/runs/release.nand", 0x1f));
    try testing.expectEqualStrings("/runs/release.nand.20", try ownChip(arena, "/runs/release.nand", 0x20));
}

test "a run that a signal ends leaves no machine running and no chip" {
    const io = testing.io;
    var dir = testing.tmpDir(.{});
    defer dir.cleanup();
    try dir.dir.writeFile(io, .{ .sub_path = "chip", .data = "flash" });
    var path: [std.fs.max_path_bytes:0]u8 = undefined;
    const len = try dir.dir.realPathFile(io, "chip", &path);
    path[len] = 0;
    var machine = try std.process.spawn(io, .{ .argv = &.{ "sleep", "600" } });
    var l: Leavings = .{ .chip = .init(path[0..len :0]), .machine = .init(machine.id.?) };
    l.clear();
    try testing.expectEqual(std.process.Child.Term{ .signal = .TERM }, try machine.wait(io));
    try testing.expectError(error.FileNotFound, dir.dir.access(io, "chip", .{}));
    // nothing is left to be cleared twice
    l.clear();
}

test "lines added by several runs at once are all there" {
    const io = testing.io;
    var dir = testing.tmpDir(.{});
    defer dir.cleanup();
    var path: [std.fs.max_path_bytes]u8 = undefined;
    const root = path[0..try dir.dir.realPath(io, &path)];
    const log = try std.fs.path.join(testing.allocator, &.{ root, "log" });
    defer testing.allocator.free(log);
    const Adds = struct {
        fn run(at: []const u8, failed: *std.atomic.Value(bool)) void {
            for (0..50) |_| addLine(testing.io, at, "a line\n") catch failed.store(true, .release);
        }
    };
    var failed: std.atomic.Value(bool) = .init(false);
    var runs: [8]std.Thread = undefined;
    for (&runs) |*run_| run_.* = try std.Thread.spawn(.{}, Adds.run, .{ log, &failed });
    for (runs) |run_| run_.join();
    try testing.expect(!failed.load(.acquire));
    const text = try dir.dir.readFileAlloc(io, "log", testing.allocator, .unlimited);
    defer testing.allocator.free(text);
    try testing.expectEqual(@as(usize, 400), std.mem.count(u8, text, "a line\n"));
    try testing.expectEqual(400 * "a line\n".len, text.len);
}

test "a start on the NAND: a chip made blank and kept across starts, no RAM root, the first program named, a file put into the machine over SSH" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const base = [_][]const u8{ "--lock", "l", "--xzk", "x", "--zlktr-emu", "e", "--runs", "r", "--limit", "60", "--covers", "c" };
    const layout = [_][]const u8{ "emu_test", "--variant", "recovery", "--initramfs", "i", "--nand", "chip", "--nand-blank", "276824064" } ++ base ++ [_][]const u8{
        "--area", "release", "--says", "a", "--ssh-key", "k", "--ssh", "ubiupdatevol /dev/ubi0_0 -", "--ssh-input", "system.ubifs", "--ssh-says", "",
    };
    const release = [_][]const u8{ "--then", "--variant", "release", "--nand", "chip", "--first-program", "Run /sbin/supervisor as init process" } ++ base ++ [_][]const u8{ "--area", "release", "--says", "b" };
    const starts = try parse(arena, &(layout ++ release));
    try testing.expectEqual(@as(usize, 2), starts.len);
    try testing.expectEqualStrings("chip", starts[0].nand);
    try testing.expectEqual(@as(u64, 276_824_064), starts[0].nand_blank);
    try testing.expectEqualStrings("system.ubifs", starts[0].ssh[0].input.?);
    try testing.expectEqualStrings(first_program, starts[0].first_program);
    // the second takes the chip as the first left it, with no RAM root
    try testing.expectEqual(@as(u64, 0), starts[1].nand_blank);
    try testing.expectEqualStrings("", starts[1].initramfs);
    try testing.expectEqualStrings("Run /sbin/supervisor as init process", starts[1].first_program);
    // no root at all, a blank chip with none named, and a file given to a terminal's command
    try testing.expectError(error.Usage, parse(arena, &([_][]const u8{ "emu_test", "--variant", "release" } ++ base ++ [_][]const u8{ "--area", "release", "--says", "b" })));
    try testing.expectError(error.Usage, parse(arena, &([_][]const u8{ "emu_test", "--variant", "release", "--initramfs", "i", "--nand-blank", "8" } ++ base ++ [_][]const u8{ "--area", "release", "--says", "b" })));
    try testing.expectError(error.Usage, parse(arena, &([_][]const u8{ "emu_test", "--variant", "release", "--initramfs", "i" } ++ base ++ [_][]const u8{ "--area", "release", "--says", "b", "--ssh-key", "k", "--ssh-tty", "cat", "--ssh-input", "f", "--ssh-says", "" })));
}

test "a start that fell over is one line: when, why, who ran it, what it was of, where it is" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    // 2026-11-22 19:12:24 UTC
    try testing.expectEqualStrings(
        "2026-11-22T19:12:24Z no machine 180 s after it was asked for; run by a session; the area boot; /runs/18ea\n",
        try fellOverLine(arena_state.allocator(), 1795374744, "no machine 180 s after it was asked for", "a session", "the area boot", "/runs/18ea"),
    );
}

test "the command that runs a failure again: its area, each once, and the case that failed when its name can be given" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    try testing.expectEqualStrings("zig build test-deck -Dtest-area=os -Dtest-area=links", try again(arena, &.{ "os", "links", "os" }, null));
    try testing.expectEqualStrings("zig build test-deck -Dtest-area=far -Dtest-filter=\"a touch at the far end\"", try again(arena, &.{"far"}, "a touch at the far end"));

    const output =
        \\1/3 link_test.test.the first case...OK
        \\2/3 link_test.test.the erp controller's first open: the state...expected 1, found 2
        \\FAIL (TestExpectedEqual)
        \\3/3 link_test.test.another...FAIL (TestUnexpectedResult)
        \\1 passed; 0 skipped; 2 failed.
    ;
    try testing.expectEqualStrings("the erp controller's first open: the state", failedCase(output).?);
    // nothing that says a case failed, and a name that cannot go between double quotes as it is
    try testing.expect(failedCase("All 3 tests passed.\n") == null);
    try testing.expect(failedCase("some output 1/2 of the way\n") == null);
    try testing.expect(failedCase("1/1 a.test.the \"quoted\" one...FAIL (x)\n") == null);
}

test "a binary's result is its own line: status 0 passes, another status or a signal does not" {
    try testing.expect(resultOf(sample, "os").passed);
    const system = resultOf(sample, "os-system");
    try testing.expect(!system.passed);
    try testing.expectEqualStrings("exit=1", system.how);
    try testing.expect(std.mem.indexOf(u8, system.output, "1/3 b...FAIL") != null);
    try testing.expect(std.mem.indexOf(u8, system.output, "All 2 tests passed") == null);
    // the first binary's output begins after the init's first line, not with the kernel's start
    try testing.expect(std.mem.indexOf(u8, resultOf(sample, "os").output, "Run /init") == null);
    try testing.expectEqualStrings("killed=11", resultOf(sample, "deck").how);
}

test "a binary the console says nothing of has not passed, and a name is not matched by a longer one" {
    try testing.expect(!resultOf(sample, "missing").passed);
    try testing.expect(!resultOf("\n" ++ mark ++ "os-system exit=0\n", "os").passed);
}

test "what a first program is to say is found in order, each after the one before; the first that is missing is named" {
    const console = "a\nsupervisor: cannot run ip\nstandin: started\nsupervisor: udhcpc failed; restart in 500 ms\n";
    try testing.expect(missingOf(console, &.{ "cannot run ip", "standin: started", "restart in 500 ms" }, &.{}) == null);
    // there, but before what should come before it
    try testing.expectEqualStrings("cannot run ip", missingOf(console, &.{ "standin: started", "cannot run ip" }, &.{}).?);
    try testing.expectEqualStrings("restart in 1000 ms", missingOf(console, &.{ "standin: started", "restart in 1000 ms" }, &.{}).?);
    // said once is not said twice
    try testing.expectEqualStrings("standin: started", missingOf(console, &.{ "standin: started", "standin: started" }, &.{}).?);
    try testing.expect(missingOf(console, &.{}, &.{}) == null);
    // what is only to be there is found wherever it is, before what is in order or after
    try testing.expect(missingOf(console, &.{ "standin: started", "restart in 500 ms" }, &.{"cannot run ip"}) == null);
    try testing.expectEqualStrings("no such line", missingOf(console, &.{"cannot run ip"}, &.{"no such line"}).?);
}

/// A monitor for the tests of `Qmp`: one client a turn, answered as QEMU answers, with an
/// event said before the greeting and before each answer, and an answer to a command nobody
/// here sent.
const SaidMonitor = struct {
    listener: Io.net.Server,
    io: Io,
    socket: []const u8,
    /// Its whole answer to the command, `ID` standing for the command's id.
    answer: []const u8 = "",
    /// Events said every 100 ms in place of the answer, until the client is gone.
    only_events: bool = false,
    /// The client let go of as soon as it is greeted, as a machine that ends lets go of one.
    closes: bool = false,

    const event = "{\"timestamp\": {\"seconds\": 1, \"microseconds\": 2}, \"event\": \"RTC_CHANGE\", \"data\": {\"offset\": 0}}\r\n";

    fn run(self: *SaidMonitor) void {
        // a client that stopped reading is a case's own doing
        self.serve() catch {};
    }

    fn serve(self: *SaidMonitor) !void {
        const stream = try self.listener.accept(self.io);
        defer stream.close(self.io);
        var in: [4096]u8 = undefined;
        var out: [1024]u8 = undefined;
        var reader = stream.reader(self.io, &in);
        var writer = stream.writer(self.io, &out);
        const w = &writer.interface;
        try w.writeAll(event ++ "{\"QMP\": {\"version\": {\"qemu\": {\"micro\": 0, \"minor\": 1, \"major\": 10}, \"package\": \"\"}, \"capabilities\": [\"oob\"]}}\r\n");
        try w.flush();
        if (self.closes) return;
        for ([_][]const u8{ "{\"return\": {}, \"id\": \"ID\"}", self.answer }, 0..) |answer, turn| {
            const line = try reader.interface.takeDelimiterInclusive('\n');
            var held: [1024]u8 = undefined;
            var fixed: std.heap.FixedBufferAllocator = .init(&held);
            const asked = try std.json.parseFromSliceLeaky(struct { execute: []const u8, id: []const u8 }, fixed.allocator(), line, .{ .ignore_unknown_fields = true });
            if (turn == 1 and self.only_events) while (true) {
                w.writeAll(event) catch return;
                w.flush() catch return;
                try self.io.sleep(.fromMilliseconds(100), .awake);
            };
            try w.writeAll(event ++ "{\"return\": 99, \"id\": \"another's\"}\r\n");
            // in two writes: a line is whole at its end and not at a read's
            var at = std.mem.indexOf(u8, answer, "ID") orelse answer.len;
            try w.writeAll(answer[0..at]);
            try w.flush();
            if (at < answer.len) {
                try w.writeAll(asked.id);
                at += 2;
            }
            try w.print("{s}\r\n", .{answer[at..]});
            try w.flush();
        }
    }

    /// One question put to it, and the run's record of that question.
    fn asks(self: *SaidMonitor, arena: std.mem.Allocator, answer: []const u8, comptime question: anytype) !struct { @TypeOf(question(arena, self.io, self.socket)), []const u8 } {
        const record = try std.fmt.allocPrint(arena, "{s}.log", .{self.socket});
        monitor_log = record;
        defer monitor_log = null;
        defer Io.Dir.cwd().deleteFile(self.io, record) catch {};
        self.answer = answer;
        const thread = try std.Thread.spawn(.{}, SaidMonitor.run, .{self});
        const came = question(arena, self.io, self.socket);
        thread.join();
        return .{ came, Io.Dir.cwd().readFileAlloc(self.io, record, arena, .limited(1 << 16)) catch "" };
    }

    const status_command = "{\"execute\":\"query-status\"}";

    fn status(arena: std.mem.Allocator, io: Io, socket: []const u8) anyerror!Qmp.Status {
        return Qmp.ask(arena, io, socket, Qmp.Status, status_command, 1);
    }

    fn told(arena: std.mem.Allocator, io: Io, socket: []const u8) anyerror!?[]const u8 {
        return Qmp.tell(arena, io, socket, status_command);
    }
};

test "the monitor's answer is the command's own, whatever is said before it; what was refused or could not be read is in the run's record" {
    var area: std.heap.ArenaAllocator = .init(testing.allocator);
    defer area.deinit();
    const arena = area.allocator();
    const io = testing.io;
    var path: [64]u8 = undefined;
    const socket = try std.fmt.bufPrint(&path, "/tmp/emu-test-said-{x}", .{testing.random_seed});
    Io.Dir.cwd().deleteFile(io, socket) catch {};
    defer Io.Dir.cwd().deleteFile(io, socket) catch {};
    const address = try Io.net.UnixAddress.init(socket);
    var monitor: SaidMonitor = .{ .listener = try address.listen(io, .{}), .io = io, .socket = socket };
    defer monitor.listener.deinit(io);
    const command = SaidMonitor.status_command ++ "\n    ";

    {
        const answer = "{\"return\": {\"status\": \"shutdown\", \"running\": false}, \"id\": \"ID\"}";
        const status, const unsaid = try monitor.asks(arena, answer, SaidMonitor.status);
        try testing.expectEqualStrings("shutdown", (try status).status);
        try testing.expectEqualStrings("", unsaid);
        const why, const record = try monitor.asks(arena, answer, SaidMonitor.told);
        try testing.expectEqual(null, try why);
        try testing.expectEqualStrings(command ++ "{\"return\": {\"status\": \"shutdown\", \"running\": false}, \"id\": \"asked\"}\n", record);
    }
    // refused, with its id and, as a command that could not be read is, with none
    for ([_][]const u8{
        "{\"error\": {\"class\": \"GenericError\", \"desc\": \"no such device\"}, \"id\": \"ID\"}",
        "{\"error\": {\"class\": \"GenericError\", \"desc\": \"no such device\"}}",
    }) |answer| {
        const status, const asked = try monitor.asks(arena, answer, SaidMonitor.status);
        try testing.expectError(error.Refused, status);
        try testing.expect(std.mem.startsWith(u8, asked, command ++ "Refused: {\"error\""));
        const why, const record = try monitor.asks(arena, answer, SaidMonitor.told);
        try testing.expectEqualStrings("no such device", (try why) orelse return error.TakenAsDone);
        try testing.expect(std.mem.startsWith(u8, record, command ++ "{\"error\""));
    }
    // not of the form asked for, which only the one that wants an answer can tell
    {
        const status, const record = try monitor.asks(arena, "{\"return\": 7, \"id\": \"ID\"}", SaidMonitor.status);
        try testing.expect(std.meta.isError(status));
        try testing.expect(std.mem.endsWith(u8, record, ": {\"return\": 7, \"id\": \"asked\"}\n"));
    }
    // no answer at all in it, no JSON, and a line longer than any answer
    for ([_][]const u8{ "{\"id\": \"ID\"}", "{\"return\": 12x, \"id\": \"ID\"}", "{\"return\": \"" ++ @as([5000]u8, @splat('x')) }, [_][]const u8{ "MissingField: ", "SyntaxError: ", "LineTooLong: " }) |answer, name| {
        const status, const asked = try monitor.asks(arena, answer, SaidMonitor.status);
        try testing.expect(std.meta.isError(status));
        try testing.expect(std.mem.startsWith(u8, asked, try std.mem.concat(arena, u8, &.{ command, name, "{" })));
        const why, const record = try monitor.asks(arena, answer, SaidMonitor.told);
        try testing.expect(std.meta.isError(why));
        try testing.expectEqualStrings(asked, record);
    }
    // events without end do not make the question's time any longer
    monitor.only_events = true;
    const began = Io.Timestamp.now(io, .awake);
    const status, const record = try monitor.asks(arena, "", SaidMonitor.status);
    try testing.expectError(error.NoAnswer, status);
    try testing.expect(began.untilNow(io, .awake).toMilliseconds() < 5 * std.time.ms_per_s);
    try testing.expect(std.mem.startsWith(u8, record, command ++ "NoAnswer: "));
    monitor.only_events = false;
    // a machine that ends during a question, wherever in it: an error each time, and the run
    // goes on
    monitor.closes = true;
    for (0..300) |_| {
        const none, _ = try monitor.asks(arena, "", SaidMonitor.status);
        try testing.expect(std.meta.isError(none));
    }
}

test "a monitor that takes the connection and never answers costs the clock's question its answer time, and leaves no reading" {
    var area: std.heap.ArenaAllocator = .init(testing.allocator);
    defer area.deinit();
    const arena = area.allocator();
    const io = testing.io;
    var path: [64]u8 = undefined;
    const socket = try std.fmt.bufPrint(&path, "/tmp/emu-test-qmp-{x}", .{testing.random_seed});
    Io.Dir.cwd().deleteFile(io, socket) catch {};
    defer Io.Dir.cwd().deleteFile(io, socket) catch {};
    // listened on and never accepted: the connection is made and nothing is ever said
    const address = try Io.net.UnixAddress.init(socket);
    var silent = try address.listen(io, .{});
    defer silent.deinit(io);
    const began = Io.Timestamp.now(io, .awake);
    try testing.expectError(error.NoAnswer, Qmp.ask(arena, io, socket, u64, "{}", 1));
    try testing.expect(began.untilNow(io, .awake).nanoseconds >= std.time.ns_per_s);
    // asked until the listener's queue of connections is full and past it: every question
    // comes back, none with a reading
    var asked: u32 = 0;
    while (asked < 8) : (asked += 1) try testing.expect(std.meta.isError(Qmp.ask(arena, io, socket, u64, "{}", 1)));
    var clock: Clock = .{ .answer_s = 1 };
    clock.look(arena, io, socket);
    try testing.expectEqual(null, clock.reading());
}

test "the erp controller's two replies: the switch in its byte and the check, as the emulator's project has them" {
    // as the emulator's and the kernel's projects each worked them out from the link's spec
    var on: [36]u8 = undefined;
    var off: [36]u8 = undefined;
    _ = try std.fmt.hexToBytes(&on, "0000000000000000000000000000000000000000000000000000000100000000c6340000");
    _ = try std.fmt.hexToBytes(&off, "0000000000000000000000000000000000000000000000000000000000000000cd700000");
    try testing.expectEqualSlices(u8, &on, &erpReply(.{}));
    try testing.expectEqualSlices(u8, &off, &erpReply(.{ .on = false }));
}

/// `n` bytes, each `pair`, as hex: a frame for a test's mark.
fn hexRun(comptime pair: *const [2]u8, comptime n: usize) *const [2 * n]u8 {
    return comptime whole: {
        var out: [2 * n]u8 = undefined;
        for (0..n) |i| out[2 * i ..][0..2].* = pair.*;
        const made = out;
        break :whole &made;
    };
}

test "a step: its number, and the link whose replies are to have gone; no other form" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const plain = (try Mark.parse(arena, "step 7")).step;
    try testing.expectEqual(@as(u32, 7), plain.number);
    try testing.expectEqual(@as(?links.Id, null), plain.link);
    try testing.expectEqual(@as(?links.Id, .jog_r), (try Mark.parse(arena, "step 8 jog-r")).step.link);
    for ([_][]const u8{ "step", "step 0", "step x", "step 1 jog", "step 1 jog-l 2", "step 4294967296" }) |text|
        try testing.expectError(error.Malformed, Mark.parse(arena, text));
}

test "a step is acknowledged once its number was asked and every reply sent has gone, and not after a reset" {
    var step: Step = .{ .number = 3, .replies = null, .since = .{}, .began = .zero };
    try testing.expectEqual(.waits, step.stands(.{ .carried = 0, .asked = 2, .resets = 1 }));
    try testing.expectEqual(.done, step.stands(.{ .carried = 0, .asked = 3, .resets = 1 }));
    try testing.expectEqual(.lost, step.stands(.{ .carried = 0, .asked = 3, .resets = 2 }));
    step.replies = .{ .link = links.of(.jog_l), .sent = 5 };
    try testing.expectEqual(.waits, step.stands(.{ .carried = 4, .asked = 3, .resets = 1 }));
    try testing.expectEqual(.waits, step.stands(.{ .carried = 5, .asked = 2, .resets = 1 }));
    try testing.expectEqual(.done, step.stands(.{ .carried = 5, .asked = 3, .resets = 1 }));
}

test "what a test asks of the far ends: a reply, a frame to have been sent, a touch and its release" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const jog_reply = hexRun("00", 23) ++ "7f";
    const reply = (try Mark.parse(arena, "reply jog-r " ++ jog_reply)).reply;
    try testing.expectEqual(links.Id.jog_r, reply.link);
    try testing.expectEqual(@as(usize, 24), reply.bytes.len);
    try testing.expectEqual(@as(u8, 0x7f), reply.bytes[23]);
    // a frame sent a jog is its written length, not its reply's
    const sent = (try Mark.parse(arena, "sent jog-l " ++ hexRun("ab", 148))).sent;
    try testing.expectEqual(links.Id.jog_l, sent.link);
    try testing.expectEqual(@as(usize, 148), sent.bytes.len);
    try testing.expectEqual(Mark.Touch{ .at = .{ .x = 4095, .y = 0, .ohms = 300 } }, (try Mark.parse(arena, "touch 4095 0 300")).touch);
    try testing.expectEqual(Mark.Touch.up, (try Mark.parse(arena, "touch up")).touch);
}

test "what a test asks of a pointing device: plugged, pulled, moved either way on each axis, a button down and up, a motion with a button down of no more than a report carries, a notch each way" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    try testing.expectEqual(Pointer.Act.plug, (try Mark.parse(arena, "pointer plug")).pointer);
    try testing.expectEqual(Pointer.Act.pull, (try Mark.parse(arena, "pointer pull")).pointer);
    try testing.expectEqual(Pointer.Act{ .move = .{ .dx = 7, .dy = -3 } }, (try Mark.parse(arena, "pointer move 7 -3")).pointer);
    try testing.expectEqual(Pointer.Act{ .move = .{ .dx = -32767, .dy = 32767 } }, (try Mark.parse(arena, "pointer move -32767 32767")).pointer);
    try testing.expectEqual(Pointer.Act{ .move = .{ .dx = 0, .dy = 0 } }, (try Mark.parse(arena, "pointer move 0 -0")).pointer);
    try testing.expectEqual(Pointer.Act{ .button = .{ .which = .primary, .down = true } }, (try Mark.parse(arena, "pointer button primary down")).pointer);
    try testing.expectEqual(Pointer.Act{ .button = .{ .which = .secondary, .down = false } }, (try Mark.parse(arena, "pointer button secondary up")).pointer);
    try testing.expectEqual(Pointer.Act{ .button = .{ .which = .middle, .down = true } }, (try Mark.parse(arena, "pointer button middle down")).pointer);
    try testing.expectEqual(Pointer.Act{ .press = .{ .which = .primary, .dx = 7, .dy = -3 } }, (try Mark.parse(arena, "pointer press primary 7 -3")).pointer);
    try testing.expectEqual(Pointer.Act{ .press = .{ .which = .secondary, .dx = -127, .dy = 127 } }, (try Mark.parse(arena, "pointer press secondary -127 127")).pointer);
    try testing.expectEqual(Pointer.Act{ .press = .{ .which = .middle, .dx = 0, .dy = 1 } }, (try Mark.parse(arena, "pointer press middle 0 1")).pointer);
    try testing.expectEqual(Pointer.Act{ .wheel = .away }, (try Mark.parse(arena, "pointer wheel away")).pointer);
    try testing.expectEqual(Pointer.Act{ .wheel = .towards }, (try Mark.parse(arena, "pointer wheel towards")).pointer);
    for ([_][]const u8{
        "pointer",
        "pointer push",
        "pointer plug 1",
        "pointer pull now",
        "pointer move",
        "pointer move 7",
        "pointer move 7 -3 1",
        "pointer move +7 3",
        "pointer move 7 --3",
        "pointer move 7 -",
        "pointer move 7 3.5",
        "pointer move 32768 0",
        "pointer move 0 -32768",
        "pointer button",
        "pointer button primary",
        "pointer button left down",
        "pointer button primary pressed",
        "pointer button primary down up",
        "pointer press",
        "pointer press primary",
        "pointer press primary 7",
        "pointer press left 7 -3",
        "pointer press primary 7 -3 down",
        "pointer press primary 0 0",
        "pointer press primary 128 0",
        "pointer press primary 0 -128",
        "pointer wheel",
        "pointer wheel up",
        "pointer wheel away 2",
    }) |text| try testing.expectError(error.Malformed, Mark.parse(arena, text));
}

test "a pointing device is told the monitor as the emulator's interface gives it: a name of its own each plug, a motion's two axes in one change, a motion and a button's press in one change, a notch pressed and released" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var pointer: Pointer = .{};
    try testing.expectEqualStrings(
        "{\"execute\":\"device_add\",\"arguments\":{\"driver\":\"usb-mouse\",\"bus\":\"usb-bus.1\",\"id\":\"pointer1\"}}",
        (try pointer.told(arena, .plug)).command,
    );
    // as `do` leaves it once the machine took the plug
    pointer = .{ .plugged = true, .plugs = 1 };
    try testing.expectEqualStrings(
        "{\"execute\":\"input-send-event\",\"arguments\":{\"events\":[{\"type\":\"rel\",\"data\":{\"axis\":\"x\",\"value\":300}},{\"type\":\"rel\",\"data\":{\"axis\":\"y\",\"value\":-200}}]}}",
        (try pointer.told(arena, .{ .move = .{ .dx = 300, .dy = -200 } })).command,
    );
    try testing.expectEqualStrings(
        "{\"execute\":\"input-send-event\",\"arguments\":{\"events\":[{\"type\":\"btn\",\"data\":{\"down\":true,\"button\":\"left\"}}]}}",
        (try pointer.told(arena, .{ .button = .{ .which = .primary, .down = true } })).command,
    );
    try testing.expectEqualStrings(
        "{\"execute\":\"input-send-event\",\"arguments\":{\"events\":[{\"type\":\"btn\",\"data\":{\"down\":false,\"button\":\"right\"}}]}}",
        (try pointer.told(arena, .{ .button = .{ .which = .secondary, .down = false } })).command,
    );
    try testing.expectEqualStrings(
        "{\"execute\":\"input-send-event\",\"arguments\":{\"events\":[{\"type\":\"btn\",\"data\":{\"down\":true,\"button\":\"middle\"}}]}}",
        (try pointer.told(arena, .{ .button = .{ .which = .middle, .down = true } })).command,
    );
    // a motion and a press as one change: the two axes and the button in one command
    try testing.expectEqualStrings(
        "{\"execute\":\"input-send-event\",\"arguments\":{\"events\":[{\"type\":\"rel\",\"data\":{\"axis\":\"x\",\"value\":1}},{\"type\":\"rel\",\"data\":{\"axis\":\"y\",\"value\":-2}},{\"type\":\"btn\",\"data\":{\"down\":true,\"button\":\"left\"}}]}}",
        (try pointer.told(arena, .{ .press = .{ .which = .primary, .dx = 1, .dy = -2 } })).command,
    );
    try testing.expectEqualStrings(
        "{\"execute\":\"input-send-event\",\"arguments\":{\"events\":[{\"type\":\"btn\",\"data\":{\"down\":true,\"button\":\"wheel-up\"}},{\"type\":\"btn\",\"data\":{\"down\":false,\"button\":\"wheel-up\"}}]}}",
        (try pointer.told(arena, .{ .wheel = .away })).command,
    );
    try testing.expectEqualStrings(
        "{\"execute\":\"input-send-event\",\"arguments\":{\"events\":[{\"type\":\"btn\",\"data\":{\"down\":true,\"button\":\"wheel-down\"}},{\"type\":\"btn\",\"data\":{\"down\":false,\"button\":\"wheel-down\"}}]}}",
        (try pointer.told(arena, .{ .wheel = .towards })).command,
    );
    try testing.expectEqualStrings("{\"execute\":\"device_del\",\"arguments\":{\"id\":\"pointer1\"}}", (try pointer.told(arena, .pull)).command);
    // the second plug's name is its own
    pointer.plugged = false;
    try testing.expectEqualStrings(
        "{\"execute\":\"device_add\",\"arguments\":{\"driver\":\"usb-mouse\",\"bus\":\"usb-bus.1\",\"id\":\"pointer2\"}}",
        (try pointer.told(arena, .plug)).command,
    );
}

test "what a test asks of a keyboard, and what the monitor is told of it; one that is not in is not pressed or pulled, and one that is in is not plugged again" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    try testing.expectEqual(Keyboard.Act.plug, (try Mark.parse(arena, "keyboard plug")).keyboard);
    try testing.expectEqual(Keyboard.Act.pull, (try Mark.parse(arena, "keyboard pull")).keyboard);
    try testing.expectEqual(Keyboard.Act{ .key = .{ .which = .pgdn, .down = true } }, (try Mark.parse(arena, "keyboard key pgdn down")).keyboard);
    try testing.expectEqual(Keyboard.Act{ .key = .{ .which = .f1, .down = false } }, (try Mark.parse(arena, "keyboard key f1 up")).keyboard);
    for ([_][]const u8{ "keyboard", "keyboard push", "keyboard plug 1", "keyboard key", "keyboard key f1", "keyboard key f13 down", "keyboard key f1 held", "keyboard key f1 down up" }) |text| {
        try testing.expectError(error.Malformed, Mark.parse(arena, text));
    }
    var keyboard: Keyboard = .{};
    for ([_]Keyboard.Act{ .pull, .{ .key = .{ .which = .f1, .down = true } } }) |act| {
        try testing.expectEqualStrings("no keyboard is plugged in", (try keyboard.told(arena, act)).refused);
    }
    try testing.expectEqualStrings(
        "{\"execute\":\"device_add\",\"arguments\":{\"driver\":\"usb-kbd\",\"bus\":\"usb-bus.1\",\"id\":\"keyboard1\"}}",
        (try keyboard.told(arena, .plug)).command,
    );
    // as `do` leaves it once the machine took the plug
    keyboard = .{ .plugged = true, .plugs = 1 };
    try testing.expectEqualStrings("a keyboard is plugged in already", (try keyboard.told(arena, .plug)).refused);
    try testing.expectEqualStrings(
        "{\"execute\":\"input-send-event\",\"arguments\":{\"events\":[{\"type\":\"key\",\"data\":{\"down\":true,\"key\":{\"type\":\"qcode\",\"data\":\"ctrl\"}}}]}}",
        (try keyboard.told(arena, .{ .key = .{ .which = .ctrl, .down = true } })).command,
    );
    try testing.expectEqualStrings("{\"execute\":\"device_del\",\"arguments\":{\"id\":\"keyboard1\"}}", (try keyboard.told(arena, .pull)).command);
}

test "a pointing device that is not in is not pulled, moved, pressed or turned, and one that is in is not plugged again: refused before the machine is asked" {
    // there is no monitor here
    var pointer: Pointer = .{};
    for ([_]Pointer.Act{ .pull, .{ .move = .{ .dx = 1, .dy = 1 } }, .{ .button = .{ .which = .primary, .down = true } }, .{ .press = .{ .which = .primary, .dx = 1, .dy = 0 } }, .{ .wheel = .away } }) |act| {
        try testing.expectEqualStrings("no pointing device is plugged in", (try pointer.do(testing.allocator, testing.io, "", act)).?);
    }
    pointer.plugged = true;
    try testing.expectEqualStrings("a pointing device is plugged in already", (try pointer.do(testing.allocator, testing.io, "", .plug)).?);
    try testing.expectEqual(@as(u32, 0), pointer.plugs);
}

test "what a test asks of a stick: plugged, pulled, slowed, made to fail reads and to be clean, in port 1 or 2" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const plug = (try Mark.parse(arena, "stick plug 1")).stick;
    try testing.expectEqual(@as(u8, 1), plug.port);
    try testing.expectEqual(Stick.Act{ .plug = .writable }, plug.act);
    try testing.expectEqual(Stick.Act{ .plug = .protected }, (try Mark.parse(arena, "stick plug 1 protected")).stick.act);
    const pull = (try Mark.parse(arena, "stick pull 2")).stick;
    try testing.expectEqual(@as(u8, 2), pull.port);
    try testing.expectEqual(Stick.Act.pull, pull.act);
    try testing.expectEqual(Stick.Act.clean, (try Mark.parse(arena, "stick clean 1")).stick.act);
    // a write held to 16 KiB a second, reads left alone
    const slow = (try Mark.parse(arena, "stick slow 1 0 16384")).stick;
    try testing.expectEqual(Stick.Act{ .slow = .{ .read = 0, .write = 16384 } }, slow.act);
    // the next three reads of the stick in port 2 that hold its sector 4096 fail
    const fail = (try Mark.parse(arena, "stick fail 2 4096 3")).stick;
    try testing.expectEqual(@as(u8, 2), fail.port);
    try testing.expectEqual(Stick.Act{ .fail = .{ .sector = 4096, .reads = 3 } }, fail.act);
    try testing.expectEqual(Stick.Act{ .fail = .{ .sector = 0, .reads = Stick.fail_most } }, (try Mark.parse(arena, "stick fail 1 0 64")).stick.act);
    for ([_][]const u8{
        "stick",
        "stick plug",
        // a port there is none of
        "stick plug 0",
        "stick plug 3",
        "stick plug 1.1",
        "stick push 1",
        "stick plug 1 2",
        "stick plug 1 protected 2",
        // a rate each way, and nothing else
        "stick slow 1",
        "stick slow 1 100",
        "stick slow 1 100 200 300",
        "stick slow 1 -1 0",
        // a count of reads, at least one and no more than may be asked
        "stick fail 1",
        "stick fail 1 4096",
        "stick fail 1 4096 0",
        "stick fail 1 4096 65",
        "stick fail 1 -1 3",
        "stick fail 1 4096 2 3",
        "stick clean",
    }) |text| try testing.expectError(error.Malformed, Mark.parse(arena, text));
}

test "a start given no stick refuses whatever a test asks of one; a stick never plugged is not judged clean" {
    // refused before the machine is asked: there is no monitor here
    var none: Stick = .{ .port = 1 };
    for ([_]Stick.Act{ .{ .plug = .writable }, .pull, .clean }) |act| {
        try testing.expectEqualStrings("this start was given no stick (--stick)", (try none.do(testing.allocator, testing.io, "", act)).?);
    }
    var never: Stick = .{ .port = 2, .image = "stick-2.img" };
    try testing.expectEqualStrings("no stick has been in that port", (try never.do(testing.allocator, testing.io, "", .clean)).?);
    try testing.expect(!never.to_be_clean);
}

test "a stick is its image and what checks it, together, and only in a start of tests" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const first = [_][]const u8{"emu_test"} ++ common ++ [_][]const u8{ "--covers", "the whole set" };
    const with = (try parse(arena, &(first ++ [_][]const u8{ "--stick", "s.img", "--stick-tools", "t.apk", "--stick-container", "c", "--area", "drive", "drive-machine" })))[0];
    try testing.expectEqualStrings("s.img", with.stick);
    try testing.expectEqualStrings("t.apk", with.stick_tools);
    try testing.expectEqualStrings("c", with.stick_container);
    try testing.expectError(error.Usage, parse(arena, &(first ++ [_][]const u8{ "--stick", "s.img", "--area", "drive", "drive-machine" })));
    try testing.expectError(error.Usage, parse(arena, &(first ++ [_][]const u8{ "--stick-tools", "t.apk", "--stick-container", "c", "--area", "drive", "drive-machine" })));
    try testing.expectError(error.Usage, parse(arena, &(first ++ [_][]const u8{ "--stick", "s.img", "--stick-tools", "t.apk", "--stick-container", "c", "--area", "boot", "--says", "x" })));
}

test "what a test asks of the sound path: a link's clock held and let run, a take, and what the take was to be" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    // link 1 is deck 1's, the far end's link 0
    const stop = (try Mark.parse(arena, "sound clock 1 stop")).sound;
    try testing.expectEqual(@as(u1, 0), stop.link);
    try testing.expectEqual(Sound.Act{ .clock = .stop }, stop.act);
    const run_again = (try Mark.parse(arena, "sound clock 2 run")).sound;
    try testing.expectEqual(@as(u1, 1), run_again.link);
    try testing.expectEqual(Sound.Act{ .clock = .run }, run_again.act);
    try testing.expectEqual(Sound.Act.take, (try Mark.parse(arena, "sound take 2")).sound.act);
    try testing.expectEqual(Sound.Act{ .is = .{ .silence = .{ .frames = 4410 } } }, (try Mark.parse(arena, "sound silence 1 4410")).sound.act);
    // a second of a tone within half a hertz of 1 kHz, between a quarter and a half of full scale
    try testing.expectEqual(
        Sound.Act{ .is = .{ .tone = .{ .frames = 44_100, .millihertz = 1_000_000, .within = 500, .low = 2_097_152, .high = 4_194_304 } } },
        (try Mark.parse(arena, "sound tone 1 44100 1000000 500 2097152 4194304")).sound.act,
    );
    for ([_][]const u8{
        "sound",
        "sound take",
        // a link there is none of
        "sound take 0",
        "sound take 3",
        "sound take 1 2",
        "sound clock 1",
        "sound clock 1 hold",
        "sound silence 1",
        "sound silence 1 -5",
        // a tone is five numbers: no pitch of nothing, no level past full scale, low under high
        "sound tone 1 44100 1000000 500 2097152",
        "sound tone 1 44100 0 500 1 2",
        "sound tone 1 44100 1000000 500 1 8388609",
        "sound tone 1 44100 1000000 500 9 8",
        "sound hum 1",
    }) |text| try testing.expectError(error.Malformed, Mark.parse(arena, text));
}

test "the sound far end is asked for by its one word, in either kind of start" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const first = [_][]const u8{"emu_test"} ++ common ++ [_][]const u8{ "--covers", "the whole set" };
    try testing.expectEqual(true, (try parse(arena, &(first ++ [_][]const u8{ "--sound", "yes", "--area", "far", "far-machine" })))[0].sound);
    try testing.expectEqual(false, (try parse(arena, &(first ++ [_][]const u8{ "--area", "far", "far-machine" })))[0].sound);
    try testing.expectError(error.Usage, parse(arena, &(first ++ [_][]const u8{ "--sound", "no", "--area", "far", "far-machine" })));
    try testing.expectEqual(true, (try parse(arena, &(first ++ [_][]const u8{ "--sound", "yes", "--area", "restart", "--says", "x" })))[0].sound);
}

test "what a test asks of a watch of the lights: its name, where it begins and where nothing may have moved, each with the backlight's level, and its end" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const from = (try Mark.parse(arena, "quiet kill from 1184")).quiet;
    try testing.expectEqualStrings("kill", from.name);
    try testing.expectEqual(@as(u32, 1184), from.act.from);
    const still = (try Mark.parse(arena, "quiet kill still ended 0")).quiet.act.still;
    try testing.expectEqualStrings("ended", still.where);
    try testing.expectEqual(@as(u32, 0), still.level);
    try testing.expectEqual(Quiet.Act.end, (try Mark.parse(arena, "quiet stop end")).quiet.act);
    for ([_][]const u8{ "quiet", "quiet kill", "quiet kill from", "quiet kill still ended", "quiet kill still 7", "quiet kill from now 7", "quiet kill end 7", "quiet kill since 7", "quiet kill from -1", "quiet  from 7" }) |text| {
        try testing.expectError(error.Malformed, Mark.parse(arena, text));
    }
}

test "the twelve key lights' lines are the kernel tree's, and the monitor's word for a block is read" {
    // lines 158 to 165, then 112, 114, 115 and 116: a block's lines from 32 times its number less one
    const numbers = [board.lights.Line.count]u16{ 158, 159, 160, 161, 162, 163, 164, 165, 112, 114, 115, 116 };
    for (Quiet.line_pins, numbers) |pin, n| try testing.expectEqual(n, (@as(u16, pin.block) - 1) * 32 + pin.bit);
    try testing.expectEqual(@as(u32, 0x020a8000), Quiet.blockAt(4));
    try testing.expectEqual(@as(u32, 0x020ac000), Quiet.blockAt(5));
    try testing.expectEqual(@as(u32, 0x020b0000), Quiet.blockAt(6));
    try testing.expectEqual(@as(u32, 0x00080000), try Quiet.Soc.wordOf("00000000020ac000: 0x00080000\r\n"));
    try testing.expectError(error.NoWord, Quiet.Soc.wordOf("Cannot access memory\r\n"));
}

test "the display across a restart: each thing that moved is a failure of its own, and so is a line at which no frame was ended" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const stood: Quiet.Display = .{ .resets = 1, .mem_resets = 2, .conf = 0x660, .cha_en = 0x00800000, .scanning = true, .frames = 100 };
    var kept = stood;
    kept.frames = 140;
    var quiet: Quiet = .{};
    try quiet.judgeDisplay(arena, "kill", "idle", stood, 100, kept);
    try testing.expectEqual(@as(usize, 0), quiet.wrong.items.len);
    // no more frames than at the line before
    try quiet.judgeDisplay(arena, "kill", "idle", stood, 140, kept);
    try testing.expectEqual(@as(usize, 1), quiet.wrong.items.len);
    quiet.wrong.clearRetainingCapacity();
    // let go: everything of it moved, and it ended no frame
    try quiet.judgeDisplay(arena, "stop", "ended", stood, 141, .{ .resets = 2, .mem_resets = 4, .conf = 0, .cha_en = 0, .scanning = false, .frames = 141 });
    try testing.expectEqual(@as(usize, 6), quiet.wrong.items.len);
    try testing.expectEqualStrings("quiet stop, still ended: the image processing unit's cha-en was 0x800000 and is 0x0", quiet.wrong.items[3]);
}

test "a link's lights have moved when any frame since the line before differs in the bytes held, whatever stands at the end; the bytes around them are not looked at" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    for (Quiet.held) |h| {
        const len = FarEnd.transfer(links.of(h.id));
        const bytes = try arena.alloc(u8, 4 * len);
        @memset(bytes, 0x11);
        const stood = bytes[h.from..h.to];
        // every byte that is not a light's, in the second frame
        @memset(bytes[len..][0..h.from], 0x22);
        @memset(bytes[len..][h.to..len], 0x22);
        try testing.expectEqual(@as(?usize, null), Quiet.movedAt(h, bytes, 0, stood));
        // the first light's byte, and then the last's, in the third frame alone
        for ([_]usize{ h.from, h.to - 1 }) |i| {
            bytes[2 * len + i] = 0;
            try testing.expectEqual(@as(?usize, 2), Quiet.movedAt(h, bytes, 0, stood));
            try testing.expectEqual(@as(?usize, null), Quiet.movedAt(h, bytes, 3, stood));
            try testing.expectEqualStrings(try std.fmt.allocPrint(arena, "byte {d} 11 to 00", .{i}), try Quiet.differs(arena, h.from, stood, bytes[2 * len ..][h.from..h.to]));
            bytes[2 * len + i] = 0x11;
        }
    }
}

/// Frames as a link is sent them, numbered from `first`: a tone of `cycles` a frame at
/// `level` on the left, and the same turned over on the right.
fn toneHeard(arena: std.mem.Allocator, first: u64, count: usize, cycles: f64, level: f64) ![]Heard {
    const heard = try arena.alloc(Heard, count);
    for (heard, 0..) |*h, i| {
        const value: i32 = @intFromFloat(@round(level * @sin(2 * std.math.pi * cycles * @as(f64, @floatFromInt(first + i)))));
        h.* = .{ .frame = first + i, .left = value, .right = -value, .whole = true };
    }
    return heard;
}

test "a word of 24 bits is its sample: the sign is bit 23, and what is above it is not read" {
    try testing.expectEqual(@as(i32, 0), signed24(0));
    try testing.expectEqual(@as(i32, 8_388_607), signed24(0x7f_ffff));
    try testing.expectEqual(@as(i32, -8_388_608), signed24(0x80_0000));
    try testing.expectEqual(@as(i32, -1), signed24(0xff_ffff));
    try testing.expectEqual(@as(i32, -1), signed24(0xffff_ffff));
    try testing.expectEqual(@as(i32, 5), signed24(0xab00_0005));
}

test "a take that is a tone: its pitch on both channels and its level, read to a tenth of a hertz" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    // a second of 1 kHz at half of full scale
    const heard = try toneHeard(arena, 700_000, 44_100, 1000.0 / 44_100.0, 4_194_304);
    const is_1k: Expect = .{ .tone = .{ .frames = 44_100, .millihertz = 1_000_000, .within = 100, .low = 4_100_000, .high = 4_300_000 } };
    try testing.expectEqual(@as(?[]const u8, null), try judge(arena, heard, is_1k));
    // the same take is not a tone 8% up, nor one at another level
    var up = is_1k;
    up.tone.millihertz = 1_080_000;
    try testing.expectEqualStrings("the 44100 frames from frame 700000 are a tone of 1000.0 Hz on the left channel", (try judge(arena, heard, up)).?);
    var loud = is_1k;
    loud.tone.low = 6_000_000;
    loud.tone.high = 7_000_000;
    // (its greatest sample is the frame nearest a crest, a little under the level)
    try testing.expect(std.mem.startsWith(u8, (try judge(arena, heard, loud)).?, "the 44100 frames from frame 700000 have a greatest sample of 41942"));
    // and a deck playing 8% up is told from one at its own speed
    const faster = try toneHeard(arena, 0, 44_100, 1080.0 / 44_100.0, 4_194_304);
    try testing.expectEqual(@as(?[]const u8, null), try judge(arena, faster, up));
    try testing.expect(try judge(arena, faster, is_1k) != null);
    // a right channel that is silent is not the tone
    for (heard) |*h| h.right = 0;
    try testing.expectEqualStrings("the 44100 frames from frame 700000 hold no tone on the right channel (greatest sample 0)", (try judge(arena, heard, is_1k)).?);
}

test "an underrun breaks a take into stretches, each judged alone; a take with too little left to judge is said" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    // 4,000 frames of the tone; 300 frames where the machine stood still, the first of them
    // sent with a word missing and the far end's clock 299 on by the next; then the deck's
    // next 3,000 frames, which go on from where the deck was and so are out of step with the
    // far end's clock; then a stretch too short to judge
    const before = try toneHeard(arena, 10_000, 4000, 1000.0 / 44_100.0, 2_000_000);
    const after = try toneHeard(arena, 14_000, 3000, 1000.0 / 44_100.0, 2_000_000);
    for (after) |*h| h.frame += 300;
    const short = try toneHeard(arena, 17_000, 500, 1000.0 / 44_100.0, 2_000_000);
    for (short) |*h| h.frame += 900;
    const missing = [_]Heard{.{ .frame = 14_000, .left = 0, .right = 0, .whole = false }};
    const heard = try std.mem.concat(arena, Heard, &.{ before, &missing, after, short });
    try testing.expectEqual([2]usize{ 0, 4000 }, nextStretch(heard, 0).?);
    try testing.expectEqual([2]usize{ 4001, 7001 }, nextStretch(heard, 4000).?);
    try testing.expectEqual([2]usize{ 7001, 7501 }, nextStretch(heard, 7001).?);
    try testing.expectEqual(@as(?[2]usize, null), nextStretch(heard, 7501));
    // the two long stretches are the tone, and are 7,000 frames between them
    var is: Expect = .{ .tone = .{ .frames = 7000, .millihertz = 1_000_000, .within = 2000, .low = 1_900_000, .high = 2_100_000 } };
    try testing.expectEqual(@as(?[]const u8, null), try judge(arena, heard, is));
    is.tone.frames = 7001;
    try testing.expectEqualStrings("it held 7000 frames of one tone going on, in stretches of at least 1024 (7500 frames in 3 stretches in all)", (try judge(arena, heard, is)).?);
    // nothing sent at all
    try testing.expectEqualStrings("it held 0 frames of one tone going on, in stretches of at least 1024 (0 frames in 0 stretches in all)", (try judge(arena, &.{}, is)).?);
}

test "a take begun before the link carries what it is to be is no tone: the break of a jump at its start, silence before a tone that comes late, silence alone" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const is: Expect = .{ .tone = .{ .frames = 2205, .millihertz = 1_000_000, .within = 500, .low = 1_900_000, .high = 2_100_000 } };
    // 200 frames of the tone, then the same tone from another place, a fifth of a cycle on
    const before = try toneHeard(arena, 10_000, 200, 1000.0 / 44_100.0, 2_000_000);
    const from = try toneHeard(arena, 0, 17_500, 1000.0 / 44_100.0, 2_000_000);
    for (from[22..], 10_200..) |*h, frame| h.frame = frame;
    const jumped = try std.mem.concat(arena, Heard, &.{ before, from[22..] });
    try testing.expectEqualStrings("it held 0 frames of one tone going on, in stretches of at least 1024 (17678 frames in 1 stretches in all)", (try judge(arena, jumped, is)).?);
    // the same take begun after the jump is the tone
    try testing.expectEqual(@as(?[]const u8, null), try judge(arena, jumped[200..], is));
    // a tenth of a second of silence, then the tone; and silence alone
    const late = try toneHeard(arena, 10_000, 17_640, 1000.0 / 44_100.0, 2_000_000);
    for (late[0..4410]) |*h| {
        h.left = 0;
        h.right = 0;
    }
    try testing.expect(std.mem.startsWith(u8, (try judge(arena, late, is)).?, "the tone on the left channel came 43"));
    for (late) |*h| {
        h.left = 0;
        h.right = 0;
    }
    try testing.expectEqualStrings("the 17640 frames from frame 10000 hold no tone on the left channel (greatest sample 0)", (try judge(arena, late, is)).?);
}

test "a good tone is not late at any place in its cycle, and the silence of a stream begun again within a take is not a late tone" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const is: Expect = .{ .tone = .{ .frames = 2205, .millihertz = 1_000_000, .within = 500, .low = 1_900_000, .high = 2_100_000 } };
    // ten cycles are 441 frames: every place a take of this tone can begin at
    for (0..441) |first| try testing.expectEqual(@as(?[]const u8, null), try judge(arena, try toneHeard(arena, first, 2300, 1000.0 / 44_100.0, 2_000_000), is));
    // 1,500 frames of the tone; a gap, the driver having suspended the stream; three blocks of
    // silence, which a deck writes until its new stream runs; and the tone on from there
    const before = try toneHeard(arena, 10_000, 1500, 1000.0 / 44_100.0, 2_000_000);
    const after = try toneHeard(arena, 13_000, 2000, 1000.0 / 44_100.0, 2_000_000);
    for (after[0..384]) |*h| {
        h.left = 0;
        h.right = 0;
    }
    try testing.expectEqual(@as(?[]const u8, null), try judge(arena, try std.mem.concat(arena, Heard, &.{ before, after }), is));
}

test "a take that is not what it was to be is named by its number on its link, one never judged among them" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const silence: Expect = .{ .silence = .{ .frames = 1 } };
    var quiet: std.ArrayList(Heard) = .empty;
    try quiet.append(arena, .{ .frame = 0, .left = 0, .right = 0, .whole = true });
    const takes = [_]Sound.Take{
        .{ .link = 0, .from = 0, .heard = quiet, .is = silence },
        .{ .link = 1, .from = 0 },
        .{ .link = 0, .from = 0, .is = silence },
        .{ .link = 1, .from = 0, .is = silence },
    };
    const lines = try Sound.unmet(arena, &takes, 0);
    try testing.expectEqual(3, lines.len);
    try testing.expectEqualStrings("take 1 of the sound path's link 2 was begun and never said what it was to be", lines[0]);
    try testing.expectEqualStrings("take 2 of the sound path's link 1 was to be at least 1 frames of silence: it held 0 frames", lines[1]);
    try testing.expectEqualStrings("take 2 of the sound path's link 2 was to be at least 1 frames of silence: it held 0 frames", lines[2]);
}

test "what the card plays once the machine has stood still is not judged: a stretch is the tone as far as its first broken cycle" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var is: Expect = .{ .tone = .{ .frames = 7000, .millihertz = 1_000_000, .within = 100, .low = 1_900_000, .high = 2_100_000 } };
    // 8,000 frames in order with no word missing, as the emulator's card gave them when the
    // machine stood still: 7,100 of the tone, then its buffer of 256 frames played round
    // and round until the stream was stopped
    const heard = try toneHeard(arena, 300_000, 8000, 1000.0 / 44_100.0, 2_000_000);
    for (heard[7100..], 0..) |*h, i| {
        const old = heard[7100 - 256 + i % 256];
        h.left = old.left;
        h.right = old.right;
    }
    try testing.expectEqual(@as(?[]const u8, null), try judge(arena, heard, is));
    // the tone's pitch is read from the whole of it, and it is one tone to within a cycle
    // of where the buffer began to go round
    const toned = (try toneOf(arena, heard, 0)).?;
    try testing.expectApproxEqAbs(@as(f64, 1000.0 / 44_100.0), toned.cycles, 1e-7);
    try testing.expect(toned.frames > 7100 - 45 and toned.frames <= 7100 + 45);
    // what went round is not counted towards what the take was to hold
    is.tone.frames = 7200;
    try testing.expect(std.mem.startsWith(u8, (try judge(arena, heard, is)).?, "it held 7"));
    // a twentieth of a second of another tone from frame 3,000: only what came before it
    // is judged, and the take no longer holds what it was to
    is.tone.frames = 7000;
    const other = try toneHeard(arena, 0, 2205, 1200.0 / 44_100.0, 2_000_000);
    for (heard[3000..][0..2205], other) |*h, o| {
        h.left = o.left;
        h.right = o.right;
    }
    const why = (try judge(arena, heard, is)).?;
    try testing.expect(std.mem.startsWith(u8, why, "it held 29") or std.mem.startsWith(u8, why, "it held 30"));
    try testing.expect(std.mem.endsWith(u8, why, " frames of one tone going on, in stretches of at least 1024 (8000 frames in 1 stretches in all)"));
}

test "a take that is silence: every word 0 and enough of them; a take with nothing in it is silence of no frames" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const heard = try arena.alloc(Heard, 1000);
    for (heard, 0..) |*h, i| h.* = .{ .frame = 50 + i, .left = 0, .right = 0, .whole = true };
    try testing.expectEqual(@as(?[]const u8, null), try judge(arena, heard, .{ .silence = .{ .frames = 1000 } }));
    try testing.expectEqualStrings("it held 1000 frames", (try judge(arena, heard, .{ .silence = .{ .frames = 1001 } })).?);
    // a frame with a word missing is not counted, though it was sent as 0
    heard[10].whole = false;
    try testing.expectEqualStrings("it held 999 frames", (try judge(arena, heard, .{ .silence = .{ .frames = 1000 } })).?);
    // one sample that is not 0
    heard[700].right = -3;
    try testing.expectEqualStrings("frame 750 of the far end's clock was (0, -3)", (try judge(arena, heard, .{ .silence = .{ .frames = 10 } })).?);
    try testing.expectEqual(@as(?[]const u8, null), try judge(arena, &.{}, .{ .silence = .{ .frames = 0 } }));
    try testing.expectEqualStrings("it held 0 frames", (try judge(arena, &.{}, .{ .silence = .{ .frames = 1 } })).?);
}

test "a marked line that is anything else is malformed" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const good = hexRun("00", 24);
    for ([_][]const u8{
        "",
        "replies jog-r " ++ good,
        "reply",
        "reply jog-r",
        // a link there is none of, and the panel's, which the deck has no link to
        "reply jog " ++ good,
        "reply panel " ++ hexRun("00", 20),
        // not the link's length: one byte short, one over, the written length for a reply
        "reply jog-r " ++ hexRun("00", 23),
        "reply jog-r " ++ good ++ "00",
        "reply jog-l " ++ hexRun("00", 148),
        "sent jog-l " ++ hexRun("00", 24),
        // not hex
        "reply jog-r " ++ "0g" ++ hexRun("00", 23),
        // more than was asked for, and a second space
        "reply jog-r " ++ good ++ " 00",
        "reply  jog-r " ++ good,
        "reply jog-r " ++ good ++ " ",
        "touch",
        "touch down",
        "touch up now",
        "touch 100 200",
        "touch 100 200 300 400",
        "touch 4096 0 300",
        "touch -1 0 300",
        "touch +1 0 300",
        "touch 1_0 0 300",
    }) |text| try testing.expectError(error.Malformed, Mark.parse(arena, text));
}

/// The console put back together, from raw bytes fed in these pieces.
fn mendedOf(arena: std.mem.Allocator, pieces: []const []const u8) !Mended {
    var m: Mended = .{};
    for (pieces) |piece| try m.feed(arena, piece);
    return m;
}

test "a kernel line that fell between a mark's text and its line end is taken out, and the mark is whole: the run that showed it" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    // the console's bytes of run 18ea98f318638470 around its line 348, as the port sent them
    const raw = "\r\nzlktr-far: stick clean 2\r\n[   19.467875] sd 0:0:0:0: [sda] Synchronizing SCSI cache\r\n" ++
        "\r\nzlktr-far: stick plug 1[   19.470020] sd 0:0:0:0: [sda] Synchronize Cache(10) failed: Result: hostbyte=0x01 driverbyte=DRIVER_OK\r\n" ++
        "\r\n\r\nzlktr-far: stick plug 2\r\n";
    const m = try mendedOf(arena, &.{raw});
    try testing.expectEqualStrings(
        "\nzlktr-far: stick clean 2\n[   19.467875] sd 0:0:0:0: [sda] Synchronizing SCSI cache\n" ++
            "\n[   19.470020] sd 0:0:0:0: [sda] Synchronize Cache(10) failed: Result: hostbyte=0x01 driverbyte=DRIVER_OK\n" ++
            "zlktr-far: stick plug 1\n\nzlktr-far: stick plug 2\n",
        m.text.items,
    );
    try testing.expectEqual(@as(u32, 1), m.count);
    // and every mark is read from it, in the order they were written
    var at: usize = 0;
    try testing.expectEqualStrings("stick clean 2", nextMark(m.text.items, &at).?);
    try testing.expectEqualStrings("stick plug 1", nextMark(m.text.items, &at).?);
    try testing.expectEqualStrings("stick plug 2", nextMark(m.text.items, &at).?);
    try testing.expectEqual(@as(?[]const u8, null), nextMark(m.text.items, &at));
}

test "a line broken in its middle, and by two kernel lines, is joined; the kernel's lines each get a line of their own" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    // a long mark sent in three pieces, a kernel line after the first and another after the second
    const m = try mendedOf(arena, &.{"zlktr-far: reply mixer 0011[    7.000001] usb 1-1.1: USB disconnect\r\n2233[    7.000002] sd 0:0:0:0: gone\r\n4455\r\nafter\r\n"});
    try testing.expectEqualStrings("[    7.000001] usb 1-1.1: USB disconnect\n[    7.000002] sd 0:0:0:0: gone\nzlktr-far: reply mixer 001122334455\nafter\n", m.text.items);
    // one of our lines was broken, however many times
    try testing.expectEqual(@as(u32, 1), m.count);
}

test "a line that only looks broken comes out as it went in" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const lines =
        // a kernel line by itself, with brackets of its own after its stamp
        "[    1.234567] sd 0:0:0:0: [sda] 65536 512-byte logical blocks: (33.6 MB/32.0 MiB)\n" ++
        // the programs' own lines that carry brackets and numbers
        "[disk] (warn): /run/stick/1 is still busy after 1000 ms: not unmounted\n" ++
        "info: supervisor: the Ethernet interface is eth0 [fec]\n" ++
        "14/21 files_test.test.a file is opened with its length...OK\n" ++
        "slices differ. first difference occurs at index 123456 (0x1E240)\n" ++
        // a bracketed number that is not a time stamp: too few digits after the point, none
        // before it, no point, no closing bracket
        "took [   12.5] ms\n" ++ "at [.123456] here\n" ++ "row [   19470020] of it\n" ++ "open [   19.470020 and no end\n" ++
        "\n";
    const m = try mendedOf(arena, &.{lines});
    try testing.expectEqualStrings(lines, m.text.items);
    try testing.expectEqual(@as(u32, 0), m.count);
}

test "a last line with no end yet is held back; fed a byte at a time the console is the same; carriage returns are dropped" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var m = try mendedOf(arena, &.{ "one\r\ntw", "o\r\nthr" });
    try testing.expectEqualStrings("one\ntwo\n", m.text.items);
    // the machine stopped: what there was of the last line is its last line
    try m.finish(arena);
    try testing.expectEqualStrings("one\ntwo\nthr\n", m.text.items);
    // nothing more to give
    try m.finish(arena);
    try testing.expectEqualStrings("one\ntwo\nthr\n", m.text.items);

    // a broken line whose rest never came is still said, at the end
    var cut = try mendedOf(arena, &.{"zlktr-test: done[   30.000000] reboot: Power down\r\n"});
    try testing.expectEqualStrings("[   30.000000] reboot: Power down\n", cut.text.items);
    try cut.finish(arena);
    try testing.expectEqualStrings("[   30.000000] reboot: Power down\nzlktr-test: done\n", cut.text.items);

    const raw = "a[    2.000000] k\r\nb\r\n[    3.000000] alone\r\nc\r\n";
    const whole = try mendedOf(arena, &.{raw});
    var by_byte: Mended = .{};
    for (raw) |byte| try by_byte.feed(arena, &.{byte});
    try testing.expectEqualStrings(whole.text.items, by_byte.text.items);
    try testing.expectEqualStrings("[    2.000000] k\nab\n[    3.000000] alone\nc\n", whole.text.items);
}

test "the far ends' marks are found a whole line at a time, each once, among the console's other lines" {
    const console = "[    1.0] a kernel line\n" ++ far_mark ++ "touch up\nnot " ++ far_mark ++ "touch up\n" ++ far_mark ++ "reply x\n" ++ far_mark ++ "touch 1 2";
    var at: usize = 0;
    try testing.expectEqualStrings("touch up", nextMark(console, &at).?);
    try testing.expectEqualStrings("reply x", nextMark(console, &at).?);
    // the last is still being written
    try testing.expect(nextMark(console, &at) == null);
    try testing.expect(nextMark(console, &at) == null);
    const more = console ++ " 3\n";
    try testing.expectEqualStrings("touch 1 2 3", nextMark(more, &at).?);
    try testing.expect(nextMark(more, &at) == null);
}

test "on a link with the driver's counter, a frame was sent whatever the counter and the tail the driver stamped" {
    const mixer = links.of(.mixer);
    var written: [96]u8 = @splat(0x11);
    written[8] = 0;
    written[9] = 0;
    @memset(written[92..], 0);
    var sent = written;
    sent[8] = 0x01;
    sent[9] = 0x2c;
    sent[92] = 0xab;
    sent[93] = 0xcd;
    try testing.expect(wasSent(mixer, &sent, &written));
    // a byte of the program's own differs: not sent
    sent[7] = 0x12;
    try testing.expect(!wasSent(mixer, &sent, &written));
    // on the erp controller, which has no counter, every byte is compared
    var whole: [116]u8 = @splat(0);
    var other = whole;
    other[8] = 1;
    try testing.expect(!wasSent(links.of(.erp), &other, &whole));
    whole[8] = 1;
    try testing.expect(wasSent(links.of(.erp), &other, &whole));
}

test "a frame was sent when it is one of the whole frames received; the last is what is shown when it was not" {
    const erp = links.of(.erp);
    const received = [_]u8{ 0, 0, 0, 0, 1, 2, 3, 4, 9, 9 };
    try testing.expect(wasSent(erp, &received, &.{ 1, 2, 3, 4 }));
    try testing.expect(wasSent(erp, &received, &.{ 0, 0, 0, 0 }));
    // across two frames is not a frame
    try testing.expect(!wasSent(erp, &received, &.{ 0, 0, 1, 2 }));
    // nor is what is still arriving
    try testing.expect(!wasSent(erp, &received, &.{ 3, 4, 9, 9 }));
    try testing.expect(!wasSent(erp, &.{}, &.{ 1, 2, 3, 4 }));
    try testing.expectEqualSlices(u8, &.{ 1, 2, 3, 4 }, lastSent(&received, 4));
    try testing.expectEqualSlices(u8, &.{ 0, 0 }, lastSent(&.{ 0, 0 }, 4));
}

test "a picture's marks: take one, and a pixel's place and colour; anything else of them is not read" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    try testing.expectEqual(Picture.Act.take, (try Mark.parse(arena, "picture")).picture);
    try testing.expectEqual(Picture.Act{ .pixel = .{ .x = 799, .y = 0, .colour = 0xE0E0E0 } }, (try Mark.parse(arena, "pixel 799 0 e0e0e0")).picture);
    try testing.expectEqual(@as(u24, 0x00FF10), (try Mark.parse(arena, "pixel 1 2 00FF10")).picture.pixel.colour);
    for ([_][]const u8{
        "picture now",
        "pixel",
        "pixel 1 2",
        "pixel 1 2 fff",
        "pixel 1 2 0000000",
        "pixel 1 2 gggggg",
        "pixel -1 2 000000",
        "pixel 1 2 000000 3",
    }) |text| try testing.expectError(error.Malformed, Mark.parse(arena, text));
}

test "a picture as the emulator writes one: its size and each pixel's colour, and nothing outside it" {
    // two pixels across, two down: red, green; blue, a grey
    const bytes = "P6\n2 2\n255\n" ++ "\xff\x00\x00" ++ "\x00\xff\x00" ++ "\x00\x00\xff" ++ "\x80\x80\x80";
    const picture = try Picture.Ppm.parse(bytes);
    try testing.expectEqual(@as(u32, 2), picture.width);
    try testing.expectEqual(@as(u32, 2), picture.height);
    try testing.expectEqual(@as(?u24, 0xFF0000), picture.at(0, 0));
    try testing.expectEqual(@as(?u24, 0x00FF00), picture.at(1, 0));
    try testing.expectEqual(@as(?u24, 0x0000FF), picture.at(0, 1));
    try testing.expectEqual(@as(?u24, 0x808080), picture.at(1, 1));
    try testing.expectEqual(@as(?u24, null), picture.at(2, 0));
    try testing.expectEqual(@as(?u24, null), picture.at(0, 2));
}

test "a file that is not such a picture is refused: another kind, a depth that is not a byte, pixels missing or left over" {
    try testing.expectError(error.Malformed, Picture.Ppm.parse("P5\n1 1\n255\n\x00\x00\x00"));
    try testing.expectError(error.Malformed, Picture.Ppm.parse("P6\n1 1\n65535\n\x00\x00\x00"));
    try testing.expectError(error.Malformed, Picture.Ppm.parse("P6\n1 1\n255\n\x00\x00"));
    try testing.expectError(error.Malformed, Picture.Ppm.parse("P6\n1 1\n255\n\x00\x00\x00\x00"));
    try testing.expectError(error.Malformed, Picture.Ppm.parse("P6\n0 1\n255\n"));
    try testing.expectError(error.Malformed, Picture.Ppm.parse("P6\n1"));
}

test "a pixel is judged against the last picture: a wrong one is kept for the run's end, and one with no picture or outside it is the test's fault" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var picture: Picture = .{};
    // no picture yet: nothing is asked of a machine, so the monitor's name is never used
    try testing.expect((try picture.do(arena, testing.io, "", "", .{ .pixel = .{ .x = 0, .y = 0, .colour = 0 } })) != null);
    picture.last = try Picture.Ppm.parse("P6\n1 1\n255\n\x10\x20\x30");
    picture.taken = 1;
    try testing.expectEqual(@as(?[]const u8, null), try picture.do(arena, testing.io, "", "", .{ .pixel = .{ .x = 0, .y = 0, .colour = 0x102030 } }));
    try testing.expectEqual(@as(usize, 0), picture.wrong.items.len);
    try testing.expectEqual(@as(?[]const u8, null), try picture.do(arena, testing.io, "", "", .{ .pixel = .{ .x = 0, .y = 0, .colour = 0x102031 } }));
    try testing.expectEqualStrings("picture 1: the pixel at 0, 0 was to be 102031 and is 102030", picture.wrong.items[0]);
    try testing.expect((try picture.do(arena, testing.io, "", "", .{ .pixel = .{ .x = 1, .y = 0, .colour = 0 } })) != null);
}

test "a start of either kind may be asked for a picture, by the one word" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const first = [_][]const u8{ "emu_test", "--lock", "l", "--variant", "utility", "--xzk", "x", "--zlktr-emu", "e", "--runs", "r", "--initramfs", "i", "--limit", "9", "--covers", "c" };
    try testing.expectEqual(true, (try parse(arena, &(first ++ [_][]const u8{ "--picture", "yes", "--area", "display", "display-machine" })))[0].picture);
    try testing.expectEqual(false, (try parse(arena, &(first ++ [_][]const u8{ "--area", "display", "display-machine" })))[0].picture);
    try testing.expectError(error.Usage, parse(arena, &(first ++ [_][]const u8{ "--picture", "no", "--area", "display", "display-machine" })));
    try testing.expectEqual(true, (try parse(arena, &(first ++ [_][]const u8{ "--picture", "yes", "--area", "maintenance", "--says", "x" })))[0].picture);
}
