//! The one way a test binary built for the deck is run: on the emulator's machine, a whole
//! 32-bit ARM system on our own kernel. Run only when asked for (zig build test-deck): it
//! takes a place of the emulator's lease and tens of seconds.
//!
//! Five starts of the machine, each on the kernel kernel.lock names and an initramfs made
//! here. The tests' start is also given a stick's image when the area `drive` is run
//! (zbuild/stick.zig), which the runner plugs and pulls as a test asks. tools/emu_test.zig starts each, one after the other, reads its console and stops
//! it; a start that fails does not keep the next from running, so one round says everything
//! that is wrong.
//!
//! The whole set is every test binary, the boot, the restart and the root. With -Dtest-area
//! the run is narrowed to the areas named (zbuild/tests.zig, `Area`): the tests' start packs
//! only those areas' binaries, and the boot, the restart and the root each run only when
//! named. It is the same step, runner and init either way, and a narrowed run says in its
//! pass line that it is one.
//!
//! Each start's run directory is made beside the projects, in `.run/zlktr-xz/`: on the
//! projects' own disk, and under a path short enough for the machine's sockets from the main
//! checkout and from a worktree alike, which a path inside a worktree is not.
//!
//!   the tests   the test binaries and one init that runs them (tests/emulator/init.zig)
//!   the boot    the supervisor as the machine's first program, with the deck program where
//!               its plan has it: what each says as the supervisor carries out its plan and
//!               supervises, and then, the power switch moved off, as it stops the program
//!               and turns the machine off
//!   the restart the same, with the power switch moved back on while the program is being
//!               stopped: the stop completes, the kernel is asked to power off with the
//!               switch on, the supply stays, and the kernel restarts the machine. Its
//!               program is a stand-in (tests/emulator/standin_deck.zig) that takes a second
//!               to stop, which the deck program must not: the switch has to be back on
//!               before the kernel is asked to power off, and the far end moves it when it
//!               reads the console, which it looks at every 10 ms; and a second start, the
//!               restart asked by a signal: a stand-in (tests/emulator/standin_restart.zig)
//!               mounts a file system under the sticks' directory and sends the supervisor
//!               SIGTERM, which stops it, unmounts it and restarts the machine, the power
//!               switch never moved
//!
//!   the root    the utility root image (zbuild/root.zig) as the machine's initramfs, as the
//!               unit boots it: the supervisor from /init with everything its plan starts
//!               there to be started, an address by DHCP on the emulator's network, and the
//!               machine asked over SSH for what the packaging project's tools rely on;
//!               then the switch-off, as in the boot. This start alone needs what the image
//!               does: Docker, and the network the first time. Its image lets in a key made
//!               for it by this build (kept in the build's cache, of no use anywhere else),
//!               never the owner's: the runner must hold the private half
//!
//! Only the kernel's `utility` variant is booted here; the `release` kernel of the same build
//! is not exercised by this suite.
//!
//! It runs every time it is asked for, and says what it did in a line a start: a pass is
//! always of this checkout on the emulator and the kernel as they are now, never one kept
//! from before.
const std = @import("std");
const sibling = @import("sibling.zig");
const catalog = @import("tests.zig");
const program_parts = @import("program.zig");
const root = @import("root.zig");
const stick = @import("stick.zig");

/// What the supervisor says on the console, in this order, when it is the first program of
/// the emulator's machine with the deck program and nothing else in the root,
/// while the power switch is on: its plan carried out, what wakes its loop opened, and a
/// service that cannot be run started again after its policy's first delay and then its
/// second.
const boot_says = [_][]const u8{
    "supervisor: the loop wakes on child exits and the power switch's key",
    "supervisor: udhcpc exited with status 127",
    "supervisor: udhcpc failed; restart in 500 ms",
    "supervisor: udhcpc failed; restart in 1000 ms",
};

/// What it says once the power switch has gone off: the program told to stop, its end as
/// a stop that was asked for, and the kernel asked to power off.
const boot_off_says = [_][]const u8{
    "supervisor: the power switch is off: the program is told to stop",
    "supervisor: deck exited with status 0",
    "supervisor: stopped: the kernel is asked to power off",
};

/// What the restart's start says once the power switch has gone off and come back on: the
/// stop as in the boot, to its end; then the kernel's link driver, which sends the power
/// controller its last frame, finds the supply still on after its wait because the switch is
/// on, and restarts the machine (xz-linux 25b8cfe5, by Colin's word: a restart, not a panic
/// at the end of the first program).
const restart_off_says = boot_off_says ++ [_][]const u8{
    "power-off: the last frame is going to the power controller",
    "power-off: the supply is still on after 3000 ms: restarting",
};

/// What the restart asked by a signal says, in this order, with the power switch never moved:
/// the supervisor's loop open, the stand-in (tests/emulator/standin_restart.zig) mounting a
/// file system under the sticks' directory and sending PID 1 SIGTERM, the supervisor's stop
/// to restart, the stand-in told to stop and its end, the restart asked and the file system
/// unmounted before it (docs/components/supervisor/spec/README.md, "How a run ends"). The
/// machine then starts again.
const asked_restart_says = [_][]const u8{
    "supervisor: the loop wakes on child exits and the power switch's key",
    "standin: mounted /run/stick/standin",
    "standin: sent the supervisor TERM",
    "supervisor: TERM: the program is told to stop, then the machine restarts",
    "standin: told to stop",
    "supervisor: deck exited with status 0",
    "supervisor: stopped: the kernel is asked to restart",
    "supervisor: unmounted /run/stick/standin",
};

/// When the restart's far end moves the switch back on: as soon as the supervisor has told
/// the program to stop. The stand-in then takes a second to end, so the
/// switch reads on well before the kernel is asked to power off.
const restart_on_again_at = boot_off_says[0];

/// And what others say, each in its own time: the kernel's link driver that it saw the
/// switch on and then off.
const switch_says = [_][]const u8{
    "the power switch is on",
    "the power switch is off",
};

/// The deck program (src/deck/app/lifecycle.zig): that it runs, and that it was told to
/// stop and ends as one that was asked to.
const boot_also = switch_says ++ [_][]const u8{
    "deck: started: a beat every 1000 ms",
    "deck: told to stop (TERM): ending with status 0",
};

/// The restart's stand-in: the same two.
const restart_also = switch_says ++ [_][]const u8{
    "standin: started",
    "standin: told to stop",
};

/// What the root's start says, in this order, while the switch is on: the supervisor finds
/// the interface its network is on, opens what wakes its loop, and the DHCP client it
/// started is given an address.
const root_says = [_][]const u8{
    "supervisor: the Ethernet interface is ",
    "supervisor: the loop wakes on child exits and the power switch's key",
    "udhcpc: lease of ",
};

/// What its console may not hold: something the plan starts that is not in the image (a
/// program that cannot be run ends with status 127), a link's node or an interface missing.
const root_never = [_][]const u8{
    "exited with status 127",
    "did not appear within",
    "was not brought up",
    "no network interface is run by",
};

/// What the machine is asked over SSH once it has its address, as root with the start's own
/// key, and what each command is to write. The first three and the freshness of the beat
/// are what the packaging project's tools read of a running image; the rest is what they
/// and the kernel project said a utility root must have.
const Asked = struct { command: []const u8, says: []const u8, terminal: bool = false };
const root_asks = [_]Asked{
    // the first program is the supervisor's file, by the link at /init
    .{ .command = "readlink /proc/1/exe", .says = "/sbin/supervisor" },
    // one program named deck, in the application's group and nowhere else
    .{ .command = "pidof deck | awk '{ print NF }'", .says = "1" },
    .{ .command = "cat /proc/$(pidof deck)/cgroup", .says = "0::/rt" },
    // the supervisor and the SSH server (this session is its child) outside that group
    .{ .command = "cat /proc/1/cgroup /proc/self/cgroup", .says = "0::/\n0::/system" },
    // what freezes and ends the application as one
    .{ .command = "for f in freeze kill; do test -w /sys/fs/cgroup/rt/cgroup.$f || echo \"no $f\"; done; test -e /sys/fs/cgroup/rt/cgroup.events && echo there", .says = "there" },
    // the program's beat, no older than two of its periods
    .{ .command = "test $(( $(date +%s) - $(stat -c %Y /run/deck.heartbeat) )) -le 2 && echo fresh", .says = "fresh" },
    // the watchdog is the supervisor's and is open. How soon after the kernel's start is not
    // asked: the machine's clock when a question arrives is the host's load, and a watchdog
    // opened too late has already reset the machine, which fails the start
    .{ .command = "ls -l /proc/1/fd | grep -c ' /dev/watchdog$'", .says = "1" },
    // everything the plan starts is running
    .{ .command = "for p in udhcpc zcip dropbear deck; do pidof $p >/dev/null || echo \"no $p\"; done; echo all", .says = "all" },
    // the address is on the SoC's own Ethernet controller, as on the unit, asked for by the deck's name
    .{ .command = "readlink /sys/class/net/$(ip -4 -o addr show scope global | awk '{ print $2 }')/device/driver | awk -F/ '{ print $NF }'", .says = "fec" },
    .{ .command = "grep -c hostname:xdj-xz /proc/$(pidof udhcpc)/cmdline", .says = "1" },
    // IPv4 multicast leaves from the leased address, not the link-local one that stands
    // beside it: the address the deck announces and shows is the DHCP one while there is a
    // lease. Asked in the unit's order, where the lease comes after the link-local address:
    // once that address is there, the lease is released and taken again
    .{ .command = "w() { i=0; while eval \"$1\" && [ $i -lt 20 ]; do sleep 1; i=$((i + 1)); done; }; w '[ -z \"$(ip -4 -o addr show dev eth0 scope link)\" ]'; p=$(pidof udhcpc); kill -USR2 $p; w '[ -n \"$(ip -4 -o addr show dev eth0 scope global)\" ]'; kill -USR1 $p; w '[ -z \"$(ip -4 -o addr show dev eth0 scope global)\" ]'; sleep 1; ip -4 -o addr show dev eth0 | awk '{ printf \"%s \", $6 }'; leased=$(ip -4 -o addr show dev eth0 scope global | awk '{ split($4, a, \"/\"); print a[1] }'); from=$(ip -4 route get 224.0.0.251 | awk '{ for (i = 1; i < NF; i++) if ($i == \"src\") print $(i + 1) }'); test -n \"$leased\" && test \"$from\" = \"$leased\" && echo leased", .says = "link global leased" },
    // the tools the packaging project runs, each by its name
    .{ .command = "for c in sh cat uname readlink pidof awk df sha256sum mkdir rm mv chmod kill ls test umount nohup sleep kexec; do command -v $c >/dev/null || echo \"no $c\"; done; echo all", .says = "all" },
    // kexec runs, and the kernel has it
    .{ .command = "kexec --version | awk '{ print $1 }'", .says = "kexec-tools" },
    .{ .command = "cat /sys/kernel/kexec_loaded", .says = "0" },
    .{ .command = "test -s /proc/device-tree/model && echo there", .says = "there" },
    // what is mounted where, in the plan's order; and /tmp has room for an image
    .{ .command = "awk '$2 == \"/run\" || $2 == \"/tmp\" || $2 == \"/sys/fs/cgroup\" || $2 == \"/dev/pts\" { printf \"%s=%s \", $2, $3 }' /proc/mounts", .says = "/run=tmpfs /tmp=tmpfs /sys/fs/cgroup=cgroup2 /dev/pts=devpts" },
    .{ .command = "df -k /tmp | awk 'NR == 2 { print ($4 >= 16384) ? \"room\" : \"short\" }'", .says = "room" },
    // a login that asks for a terminal is given one
    .{ .command = "tty", .says = "/dev/pts/0", .terminal = true },
};

/// Seconds the root's start may take to the last line it is to say: the boot, the lease
/// (the client's first try is answered within a second or two), and the questions over
/// SSH, each a connection of its own to a server that makes its host key at the first.
const root_s = 120;

/// Seconds the machine may take to boot to its first program: about 4 on a quiet host, and
/// several times that when both of the lease's places are busy.
const boot_s = 30;

/// Seconds a start whose first program is the supervisor may take to the last line it is to
/// say: the boot, the supervisor's two restarts of a service (1.5 s) and, for the restart, the
/// stand-in's second to stop and the driver's three for the supply.
const first_program_s = 60;

/// What a run on the emulator is made of.
pub const Suite = struct {
    os: *std.Build.Module,
    /// Every test binary built for the deck, in the catalog's order.
    tests: []const catalog.Compiled,
    supervisor: *std.Build.Step.Compile,
    /// The deck program as it is installed on the deck.
    deck: *std.Build.Step.Compile,
    /// The measuring program, which a machine test starts to see that it runs whole.
    measure: *std.Build.Step.Compile,
    /// The areas to run: every one, or those -Dtest-area named.
    areas: std.EnumSet(catalog.Area),
    /// What -Dtest-filter narrowed the binaries' cases to, for the pass line.
    filters: []const []const u8,
    /// How long a start may queue for a place of the emulator's lease, in seconds, the
    /// runner saying that it waits; 0 is refused at once when none is free.
    wait: u32,
};

/// Makes `run_step` run the suite's areas on the emulator's machine, and `compile_step` build
/// everything the whole set needs but the root's image (which needs Docker and the
/// network, and is made when its start is run) and start nothing. The tests, the supervisor and `os` are
/// built for the deck.
pub fn suite(b: *std.Build, s: Suite, run_step: *std.Build.Step, compile_step: *std.Build.Step) void {
    const init = program(b, "init", "tests/emulator/init.zig", s.os);
    const standin = program(b, "deck", "tests/emulator/standin_deck.zig", s.os);
    const standin_restart = program(b, "deck", "tests/emulator/standin_restart.zig", s.os);
    compile_step.dependOn(&s.deck.step);
    compile_step.dependOn(&s.measure.step);
    const runner = runnerProgram(b);
    const whole = s.areas.count() == std.enums.values(catalog.Area).len and s.filters.len == 0;

    // one run of the runner: each start a group of its arguments, one start after another
    const run = b.addRunArtifact(runner);
    // its own output is the report, and it is never a pass kept from an earlier run
    run.stdio = .inherit;
    var groups: usize = 0;

    // the tests: the init, each test binary of the areas asked for, their names in the
    // catalog's order, and the deck program for the tests that start one
    const pack = b.addRunArtifact(tool(b, "initramfs", "tools/initramfs.zig"));
    const tests_initramfs = pack.addOutputFileArg("tests.cpio");
    pack.addPrefixedArtifactArg("init=", init);
    var list: std.ArrayList(u8) = .empty;
    var packed_count: usize = 0;
    var budgets_s: u32 = 0;
    for (s.tests) |t| {
        // every binary is compiled whatever is run
        compile_step.dependOn(&t.binary.step);
        if (!s.areas.contains(t.spec.area)) continue;
        pack.addPrefixedArtifactArg(b.fmt("tests/{s}=", .{t.binary.name}), t.binary);
        list.appendSlice(b.allocator, b.fmt("{s} {d}\n", .{ t.binary.name, t.spec.budget_s })) catch @panic("OOM");
        packed_count += 1;
        budgets_s += t.spec.budget_s;
    }
    pack.addArg(b.fmt("tests.list:={s}", .{list.items}));
    pack.addPrefixedArtifactArg("fixtures/deck=", s.deck);
    pack.addPrefixedArtifactArg("fixtures/measure=", s.measure);
    if (packed_count != 0) {
        // the machine may take its boot and every binary's budget, and no more
        start(b, run, &groups, tests_initramfs, s.wait, boot_s + budgets_s, scope(b, s, whole, false));
        // the stick a drive's cases ask the runner for, and what checks it afterwards: made
        // only when those cases are run, since making it needs Docker and the network
        if (s.areas.contains(.drive)) {
            const tools_package = stick.package(b);
            run.addArg("--stick");
            run.addFileArg(stick.image(b, tools_package));
            run.addArg("--stick-tools");
            run.addFileArg(tools_package);
            run.addArgs(&.{ "--stick-container", root.alpine.container });
        }
        // the far end of the sound path, which the deck's device's cases ask the runner for,
        // and the drive's case of a track loaded from a stick and played; a start with it
        // and no take asked captures nothing
        if (s.areas.contains(.deck) or s.areas.contains(.drive)) {
            run.addArgs(&.{ "--sound", "yes" });
        }
        // the machine's picture, which the display's cases ask the runner for
        if (s.areas.contains(.display)) {
            run.addArgs(&.{ "--picture", "yes" });
        }
        var area: ?catalog.Area = null;
        for (s.tests) |t| {
            if (!s.areas.contains(t.spec.area)) continue;
            if (area != t.spec.area) run.addArgs(&.{ "--area", @tagName(t.spec.area) });
            area = t.spec.area;
            run.addArg(t.binary.name);
        }
        compile_step.dependOn(&pack.step);
    } else {
        // only an area with no binary was asked for: said, never passed over in silence
        separate(run, &groups);
        run.addArgs(&.{ "--say", b.fmt("no test binary is in what was asked for ({s}): the tests' start is not run", .{scope(b, s, whole, true)}) });
    }

    // the boot: the supervisor as /init, the deck program where the plan has it
    const pack_boot = b.addRunArtifact(tool(b, "initramfs", "tools/initramfs.zig"));
    const boot_initramfs = pack_boot.addOutputFileArg("boot.cpio");
    pack_boot.addPrefixedArtifactArg("init=", s.supervisor);
    pack_boot.addPrefixedArtifactArg("usr/bin/deck=", s.deck);
    if (s.areas.contains(.boot)) {
        start(b, run, &groups, boot_initramfs, s.wait, first_program_s, "the area boot");
        run.addArgs(&.{ "--area", "boot" });
        for (boot_says) |text| run.addArgs(&.{ "--says", text });
        for (boot_off_says) |text| run.addArgs(&.{ "--off-says", text });
        for (boot_also) |text| run.addArgs(&.{ "--also", text });
    }

    // the restart: as the boot with the stand-in, slow to stop, the switch back on meanwhile
    const pack_restart = b.addRunArtifact(tool(b, "initramfs", "tools/initramfs.zig"));
    const restart_initramfs = pack_restart.addOutputFileArg("restart.cpio");
    pack_restart.addPrefixedArtifactArg("init=", s.supervisor);
    pack_restart.addPrefixedArtifactArg("usr/bin/deck=", standin);
    if (s.areas.contains(.restart)) {
        start(b, run, &groups, restart_initramfs, s.wait, first_program_s, "the area restart");
        run.addArgs(&.{ "--area", "restart", "--ends", "restart", "--on-again-at", restart_on_again_at });
        for (boot_says) |text| run.addArgs(&.{ "--says", text });
        for (restart_off_says) |text| run.addArgs(&.{ "--off-says", text });
        for (restart_also) |text| run.addArgs(&.{ "--also", text });
    }

    // the restart asked by a signal: its stand-in mounts under the sticks' directory and sends
    // the supervisor SIGTERM, and the switch is never moved
    const pack_asked = b.addRunArtifact(tool(b, "initramfs", "tools/initramfs.zig"));
    const asked_initramfs = pack_asked.addOutputFileArg("restart-asked.cpio");
    pack_asked.addPrefixedArtifactArg("init=", s.supervisor);
    pack_asked.addPrefixedArtifactArg("usr/bin/deck=", standin_restart);
    if (s.areas.contains(.restart)) {
        start(b, run, &groups, asked_initramfs, s.wait, first_program_s, "the area restart, asked by SIGTERM");
        run.addArgs(&.{ "--area", "restart", "--ends", "restart", "--switch", "stays-on" });
        for (asked_restart_says) |text| run.addArgs(&.{ "--says", text });
    }

    // the root: the utility image, letting in a key made here for this start alone
    if (s.areas.contains(.root)) {
        const keygen = b.addSystemCommand(&.{ "ssh-keygen", "-q", "-t", "ed25519", "-N", "", "-C", "zlktr-xz test-deck", "-f" });
        keygen.setName("make the root start's SSH key");
        const private = keygen.addOutputFileArg("root_start_key");
        const public = private.dirname().path(b, "root_start_key.pub");
        const image = root.image(b, .{ .supervisor = s.supervisor, .deck = s.deck, .keys = public });
        start(b, run, &groups, image, s.wait, root_s, "the area root");
        run.addArgs(&.{ "--area", "root" });
        for (root_says) |text| run.addArgs(&.{ "--says", text });
        for (boot_off_says) |text| run.addArgs(&.{ "--off-says", text });
        for (boot_also) |text| run.addArgs(&.{ "--also", text });
        for (root_never) |text| run.addArgs(&.{ "--never", text });
        run.addArg("--ssh-key");
        run.addFileArg(private);
        for (root_asks) |asked| run.addArgs(&.{ if (asked.terminal) "--ssh-tty" else "--ssh", asked.command, "--ssh-says", asked.says });
    }

    run_step.dependOn(&run.step);
    compile_step.dependOn(&pack_boot.step);
    compile_step.dependOn(&pack_restart.step);
    compile_step.dependOn(&pack_asked.step);
    compile_step.dependOn(&runner.step);
}

/// What a start covers, as its pass line says it: the whole set, or what it was narrowed to.
/// `areas_only` leaves the cases out, for a line about the areas alone.
fn scope(b: *std.Build, s: Suite, whole: bool, areas_only: bool) []const u8 {
    if (whole) return "the whole set";
    var text: std.ArrayList(u8) = .empty;
    if (s.areas.count() != std.enums.values(catalog.Area).len) {
        text.appendSlice(b.allocator, if (s.areas.count() == 1) "only the area" else "only the areas") catch @panic("OOM");
        var first = true;
        var it = s.areas.iterator();
        while (it.next()) |area| {
            text.appendSlice(b.allocator, if (first) " " else ", ") catch @panic("OOM");
            text.appendSlice(b.allocator, @tagName(area)) catch @panic("OOM");
            first = false;
        }
    } else {
        text.appendSlice(b.allocator, "every area") catch @panic("OOM");
    }
    if (!areas_only) for (s.filters) |filter| {
        text.appendSlice(b.allocator, b.fmt(", only the cases whose names hold \"{s}\"", .{filter})) catch @panic("OOM");
    };
    return text.items;
}

/// The runner's word between one start's arguments and the next's.
fn separate(run: *std.Build.Step.Run, groups: *usize) void {
    if (groups.* != 0) run.addArg("--then");
    groups.* += 1;
}

/// One start of the machine on an initramfs: the arguments every start has. What the start
/// is to do follows them.
fn start(b: *std.Build, run: *std.Build.Step.Run, groups: *usize, initramfs: std.Build.LazyPath, wait: u32, limit_s: u32, covers: []const u8) void {
    separate(run, groups);
    run.addArg("--lock");
    run.addFileArg(b.path("kernel.lock"));
    run.addArgs(&.{ "--xzk", b.pathJoin(&.{ sibling.project(b, "xz-linux"), "xz" }) });
    run.addArgs(&.{ "--xz-emu", b.pathJoin(&.{ sibling.project(b, "xz-emu"), ".venv", "bin", "xz-emu" }) });
    run.addArgs(&.{ "--runs", b.pathJoin(&.{ sibling.directory(b), ".run", "zlktr-xz" }) });
    run.addArg("--initramfs");
    run.addFileArg(initramfs);
    run.addArgs(&.{ "--wait", b.fmt("{d}", .{wait}) });
    run.addArgs(&.{ "--limit", b.fmt("{d}", .{limit_s}) });
    run.addArgs(&.{ "--covers", covers });
}

/// The runner's own tests, of how it reads a console: run on the machine the build runs on,
/// where the runner runs.
pub fn runnerTests(b: *std.Build) *std.Build.Step.Compile {
    return b.addTest(.{ .name = "emu_test", .root_module = runnerProgram(b).root_module });
}

/// The runner: a tool of the build, over the board's numbers, since it stands at the far end
/// of the machine's microcontroller links and must agree with the programs about them
/// without being made of one.
fn runnerProgram(b: *std.Build) *std.Build.Step.Compile {
    const runner = tool(b, "emu_test", "tools/emu_test.zig");
    runner.root_module.addImport("board", program_parts.board(b, b.graph.host, .Debug));
    return runner;
}

/// A program of the emulator's machine that is not shipped: built for the deck, over os.
fn program(b: *std.Build, name: []const u8, source: []const u8, os: *std.Build.Module) *std.Build.Step.Compile {
    return b.addExecutable(.{
        .name = name,
        .root_module = b.createModule(.{
            .root_source_file = b.path(source),
            .target = os.resolved_target,
            .optimize = os.optimize,
            .imports = &.{.{ .name = "os", .module = os }},
        }),
    });
}

/// A tool of the build: it runs on the machine the build runs on.
fn tool(b: *std.Build, name: []const u8, source: []const u8) *std.Build.Step.Compile {
    return b.addExecutable(.{
        .name = name,
        .root_module = b.createModule(.{
            .root_source_file = b.path(source),
            .target = b.graph.host,
            .optimize = .Debug,
        }),
    });
}
