//! The supervisor's duties as data: for each plan, the list of steps the start performs, in
//! order, and the numbers the loop runs by. The paths and values are the XDJ-XZ's (four
//! cores, 1 GB, raw NAND); a change here is a change to what the supervisor does, and there
//! is no other configuration. Nothing here does anything: main performs a plan's steps one
//! after another, and a test reads the same list.
//!
//! Three plans. A root image is run by one; the probe image is run by `utility` too, with the
//! program held:
//!
//!   release    the deck as it ships: the network and the program
//!   utility    the same with SSH, a shell on the serial console, debugfs, and the files a
//!              test or a development host steers the program through
//!   recovery   no program and no audio policy: the network, SSH and the serial shell
//!
//! The memory and cgroup numbers are starting values chosen from the memory size and the
//! core count; none has been tried on a deck.
const std = @import("std");
const board = @import("board");
const os = @import("os");

pub const Kind = enum { release, utility, recovery };

/// What the kernel's command line asks for.
pub const Asked = struct {
    kind: Kind,
    /// An emulated machine: no clock frequency to set.
    emulator: bool,
};

/// The plan the command line asks for, by bare words anywhere on it: `recovery`, `dev` and
/// `emu`, each a whole word. They are read from the line and never from this program's
/// arguments: the kernel drops every bare word before an `rdinit=` from init's arguments.
/// `dev` is the kernel project's word for the utility image, spelt here and nowhere else.
pub fn asked(line: []const u8) Asked {
    return .{
        .kind = if (os.cmdline.has(line, "recovery")) .recovery else if (os.cmdline.has(line, "dev")) .utility else .release,
        .emulator = os.cmdline.has(line, "emu"),
    };
}

pub const Mount = struct {
    source: [:0]const u8,
    target: [:0]const u8,
    fstype: [:0]const u8,
    flags: os.mount.Flags = .{},
    /// The type's own options.
    data: ?[:0]const u8 = null,
};

/// A value written to a file of the kernel's.
pub const Write = struct { path: []const u8, value: []const u8 };

/// The interrupt that wakes the deck threads: its thread is put in a real-time class above
/// theirs, then the interrupt on their core.
pub const AudioInterrupt = struct {
    /// Its name, the last field of its /proc/interrupts line.
    name: []const u8,
    cpu: u8,
    /// Its thread's SCHED_FIFO priority.
    priority: i32,
};

/// The unit's Ethernet address and serial number: read from the loader's environment in its
/// MTD partition, the address given to the network interface, both published as a record.
pub const Identity = struct {
    /// The MTD partition's name, and how many environment sectors it has room for.
    partition: []const u8,
    sectors: u8,
    /// The interface's name, or `ethernet`.
    interface: [:0]const u8,
    /// Holds the identity, or the one line `missing <why>` when there is none.
    record: []const u8,
};

/// The most arguments a supervised process is given.
pub const max_args = 8;

/// A supervised process: started, and started again when it exits.
pub const Service = struct {
    name: []const u8,
    path: [:0]const u8,
    /// At most `max_args`.
    args: []const [:0]const u8 = &.{},
    /// A file read at each start: when it names an executable file by its absolute path, that
    /// is started in place of `path`, with the same arguments and group.
    path_file: ?[:0]const u8 = null,
    /// While this file exists the service is not started: it is held, stopped, with nothing
    /// counted, and started at the first turn after the file is gone.
    hold_file: ?[:0]const u8 = null,
    /// Where how each run ended is written, one line replaced at every exit; none: nowhere.
    exit_file: ?[:0]const u8 = null,
    /// The cgroup it runs in: `rt`, `io` or `system`.
    cgroup: []const u8,
    /// What asks it to stop. A shell takes no notice of SIGTERM and ends at SIGHUP.
    asked_by: Ask = .term,

    pub const Ask = enum { term, hup };
};

/// One thing the start does. The order of a plan's steps is the order they are done in.
pub const Step = union(enum) {
    /// A file system mounted. Its failure stops nothing.
    mount: Mount,
    /// Open the hardware watchdog, which arms it, and kick it.
    watchdog,
    /// A directory made where it is not there, with those above it: one on a volume, made
    /// once the volume is mounted.
    directory: [:0]const u8,
    /// Say what the kernel's command line lacks of the isolation this core's threads rely on.
    check_isolation: u8,
    write: Write,
    /// Open the kernel's log for this program's lines.
    open_log,
    audio_interrupt: AudioInterrupt,
    /// Find the Ethernet interface: the one run by the first of these kernel drivers that
    /// runs any. From here `ethernet`, wherever a later step has it, is that interface's
    /// name.
    find_ethernet: []const []const u8,
    identity: Identity,
    /// Bring the network interface of this name (or `ethernet`) up. Its address is
    /// another's to get: the DHCP client's and the link-local one's, which do not bring
    /// their interface up.
    link_up: [:0]const u8,
    /// A device node the program expects: waited for a few seconds, and said to be missing
    /// when it has not appeared.
    expect: [:0]const u8,
    /// Open what wakes the loop, before anything is started that can exit: the exits of
    /// children, and the key events of the input device of this name (the power switch).
    open_wakes: []const u8,
    service: Service,
    /// The deck program: the one whose heartbeat gates the watchdog.
    program: Service,
};

pub const Plan = struct {
    steps: []const Step,
    /// The program's heartbeat may be this old before the watchdog is no longer kicked. It is
    /// not the hardware watchdog's own period, which this program never sets: that is the
    /// driver's (60 s as the emulator's machine reads it), and runs on after the kicks stop.
    heartbeat_limit_s: u64 = 10,
    /// The longest the loop sleeps: the watchdog is kicked, and the heartbeat's age and the
    /// power switch's level are read, at least this often. Well inside the watchdog's own
    /// period (the kernel driver's 60 s) and a fifth of the heartbeat's limit.
    kick_period_ms: u64 = 2000,
    /// The power switch's level, as the link driver shows it: `off` starts the stop.
    switch_level: [:0]const u8 = "/sys/class/misc/mcu-" ++ board.links.of(.power).label ++ "/switch",
    /// What is unmounted before the power-off: everything mounted under it.
    sticks_dir: []const u8 = board.usb.sticks_dir,
    /// The NAND's writable volumes, unmounted at the stop after the sticks, in the reverse
    /// of their mounting; one still held is made read-only. None in a plan with no program.
    volumes: []const Mount = &.{},
};

/// Mounted before anything else, and before the plan is chosen: the plan's words are read
/// from /proc/cmdline.
pub const proc: Mount = .{ .source = "proc", .target = "/proc", .fstype = "proc" };

/// The plan of one kind, for the unit or for an emulated machine.
pub fn of(kind: Kind, emulator: bool) Plan {
    return switch (kind) {
        inline else => |k| switch (emulator) {
            inline else => |e| .{ .steps = comptime steps(k, e), .volumes = if (k == .recovery) &.{} else &volumes },
        },
    };
}

/// Where a test or a development host names another binary for the program, in the utility
/// image only.
pub const program_binary_path = "/run/deck.path";
/// While this exists the program is not started, in the utility image only: a probe can
/// have the devices with the watchdog kicked.
pub const program_hold_path = "/run/deck.hold";
/// How the program's last run ended, one line, in every plan that has a program.
pub const program_exit_path = "/run/deck.exit";

/// The name of the input device the link driver reports the power switch on.
const switch_input = "xdj-xz power switch";

/// What every plan mounts after /proc.
const system = [_]Mount{
    .{ .source = "sysfs", .target = "/sys", .fstype = "sysfs" },
    .{ .source = "devtmpfs", .target = "/dev", .fstype = "devtmpfs" },
    .{ .source = "tmpfs", .target = "/run", .fstype = "tmpfs", .flags = .{ .nosuid = true, .nodev = true }, .data = "mode=0755" },
    .{ .source = "tmpfs", .target = "/tmp", .fstype = "tmpfs", .data = "size=32m" },
    .{ .source = "cgroup2", .target = "/sys/fs/cgroup", .fstype = "cgroup2" },
    // the kernel's persistent store (ramoops): the previous boot's console and any panic's
    // record, read after a restart nothing else explains
    .{ .source = "pstore", .target = "/sys/fs/pstore", .fstype = "pstore" },
};
/// Logs, in RAM, never written to the flash: the plans that have a program.
const logs: Mount = .{ .source = "tmpfs", .target = "/var/log", .fstype = "tmpfs", .flags = .{ .nosuid = true, .nodev = true }, .data = "size=8m,mode=0755" };
/// The NAND's writable volumes in the `ubi` partition the kernel attaches: the system's
/// configuration, and what the program keeps. The plans that have a program mount them, the
/// release on its flash root and the utility on its RAM root alike, since the program writes
/// the NAND in its use and development is to exercise that. They are mounted after the
/// watchdog, since a mount that replays a journal takes a while, and after the kernel's log
/// is open, since on a unit not laid out there is no such volume, and the mount is refused
/// and said there.
const volumes = [_]Mount{
    .{ .source = "ubi0:config", .target = "/var/lib/config", .fstype = "ubifs", .flags = .{ .nosuid = true, .nodev = true, .noexec = true } },
    .{ .source = "ubi0:data", .target = "/var/lib/data", .fstype = "ubifs", .flags = .{ .nosuid = true, .nodev = true, .noexec = true } },
};
/// The program's scratch space: the plans that have a program.
const cache: Mount = .{ .source = "tmpfs", .target = "/mnt/cache", .fstype = "tmpfs", .data = "size=64m,mode=0755" };
/// The pseudo-terminals an SSH login is given: the plans that have the SSH server. The
/// kernel mounts nothing for an initramfs, and without this a login that asks for a
/// terminal is refused one.
const terminals: Mount = .{ .source = "devpts", .target = "/dev/pts", .fstype = "devpts", .data = "mode=0600" };
/// The kernel's own debugging files; the link driver's counters are in sysfs, not here
/// (`/sys/class/misc/mcu-<label>/stats`).
const debugfs: Mount = .{ .source = "debugfs", .target = "/sys/kernel/debug", .fstype = "debugfs" };

const sysctls = [_]Write{
    .{ .path = "/proc/sys/vm/min_free_kbytes", .value = "16384" },
    .{ .path = "/proc/sys/vm/dirty_background_bytes", .value = "4194304" },
    .{ .path = "/proc/sys/vm/dirty_bytes", .value = "16777216" },
    .{ .path = "/proc/sys/vm/dirty_writeback_centisecs", .value = "100" },
    .{ .path = "/proc/sys/vm/swappiness", .value = "0" },
    .{ .path = "/proc/sys/vm/vfs_cache_pressure", .value = "50" },
    // user lines to the kernel's log unlimited: the supervisor's and the program's go there,
    // and are read with dmesg over SSH. The kernel takes the word only with its line's end
    .{ .path = "/proc/sys/kernel/printk_devkmsg", .value = "on\n" },
};

/// A group of the cgroup v2 tree the deck runs in.
const Group = struct {
    name: []const u8,
    cpus: []const u8,
    memory_min: ?[]const u8 = null,
    memory_high: ?[]const u8 = null,
    memory_max: ?[]const u8 = null,
};

const cgroup_root = "/sys/fs/cgroup";

/// The program's cores, as a cgroup's list writes them, and every core below them.
const program_cpus = std.fmt.comptimePrint("{d}-{d}", .{ board.cores.program, board.cores.audio });
const other_cpus = std.fmt.comptimePrint("0-{d}", .{board.cores.program - 1});

comptime {
    // the program's two cores side by side, as the range above writes them
    std.debug.assert(board.cores.audio == board.cores.program + 1);
}

/// Three groups, fixed: `rt` for the program, whose real-time threads have its cores; `io`
/// for the network's services and `system` for everything else, on the other cores.
const groups = [_]Group{
    .{ .name = "rt", .cpus = program_cpus, .memory_min = "256M" },
    .{ .name = "io", .cpus = other_cpus, .memory_high = "256M" },
    .{ .name = "system", .cpus = other_cpus, .memory_max = "96M" },
};

/// One frequency policy covers all four cores. An emulated machine has none to set.
const governor: Write = .{ .path = "/sys/devices/system/cpu/cpufreq/policy0/scaling_governor", .value = "performance" };

/// The Ethernet interface, where a step or a service's argument names it. The kernel names
/// interfaces in the order their drivers come up, so the name is not the plan's to know. So
/// a plan says which interface by what runs it (`find_ethernet`), the start finds its name
/// once, and this word stands for it in the steps after and in every service's arguments.
/// It is no interface's name: where none was found it is passed on as it is, and what is
/// given it says so.
pub const ethernet = "@ethernet";

/// The name the deck asks its address by, sent to the DHCP server: how a unit is found on
/// a network (the packaging project's tools look for it).
pub const hostname = "xdj-xz";

const identity: Identity = .{ .partition = "env", .sectors = 8, .interface = ethernet, .record = os.identity.record_path };

/// The interfaces brought up, in this order: the loopback, which the kernel creates down,
/// and the Ethernet, which BusyBox's DHCP client does not bring up itself. The supervisor
/// does it by its own call: standing the network up is its job, and no `ip` need be in the
/// image for it.
const interfaces = [_][:0]const u8{ "lo", identity.interface };

/// The nodes of the microcontroller links the program opens, in the links' order. The
/// panel's update port (`/dev/mcu-panel-update`) is not one: the program has no link to it.
const power_node = board.links.of(.power).node;
const program_nodes = blk: {
    var nodes: [board.links.count][:0]const u8 = undefined;
    for (board.links.table, &nodes) |link, *node| node.* = link.node;
    break :blk nodes;
};

// The global address by DHCP (BusyBox's client, in the foreground), and beside it an IPv4
// link-local one, so a deck on a cable with no DHCP server still has an address (Link's
// discovery needs one); each script touches only its own addresses.
const dhcp: Service = .{ .name = "udhcpc", .path = "/sbin/udhcpc", .args = &.{ "-f", "-i", ethernet, "-x", "hostname:" ++ hostname, "-s", "/usr/share/deck/udhcpc.script" }, .cgroup = "io" };
const link_local: Service = .{ .name = "zcip", .path = "/sbin/zcip", .args = &.{ "-f", ethernet, "/usr/share/deck/zcip.script" }, .cgroup = "io" };
/// Where the SSH server's host keys are kept when the root is the flash's: on `config`, which
/// /etc/dropbear is a link to there (zbuild/system.zig); the server cannot make them on a
/// read-only root. A root in RAM keeps them in its own /etc/dropbear and this directory is
/// unused.
pub const host_keys = "/var/lib/config/dropbear";

/// Key-only SSH as root.
const dropbear: Service = .{ .name = "dropbear", .path = "/usr/sbin/dropbear", .args = &.{ "-F", "-E", "-s", "-g", "-R" }, .cgroup = "system" };
/// A root shell on the serial console, for a machine that is off the network. Whoever holds
/// the serial cable holds the machine anyway; the release image has none.
const serial_shell: Service = .{ .name = "getty", .path = "/sbin/getty", .args = &.{ "-n", "-l", "/bin/sh", "-L", "115200", "ttymxc0", "vt100" }, .cgroup = "system", .asked_by = .hup };

fn steps(comptime kind: Kind, comptime emulator: bool) []const Step {
    comptime {
        const has_program = kind != .recovery;
        const has_tools = kind != .release;
        var list: []const Step = &.{};

        // the pseudo file systems (devtmpfs gives /dev) and the RAM's; nothing from the NAND
        for (system) |m| list = list ++ [_]Step{.{ .mount = m }};
        if (has_program) list = list ++ [_]Step{ .{ .mount = cache }, .{ .mount = logs } };
        if (has_tools) list = list ++ [_]Step{ .{ .mount = terminals }, .{ .mount = debugfs } };
        // armed as soon as /dev exists: a loader that started the watchdog resets the machine
        // if nothing kicks it within its period, and the rest of the start can take seconds
        list = list ++ [_]Step{.watchdog};

        // system state
        if (has_program) list = list ++ [_]Step{.{ .check_isolation = board.cores.audio }};
        for (sysctls) |w| list = list ++ [_]Step{.{ .write = w }};
        // with the kernel's limit on user lines off (the last sysctl), every line from here
        list = list ++ [_]Step{.open_log};
        if (has_program) for (volumes) |v| {
            list = list ++ [_]Step{.{ .mount = v }};
        };
        if (has_program and has_tools) list = list ++ [_]Step{.{ .directory = host_keys }};
        list = list ++ [_]Step{.{ .write = .{ .path = cgroup_root ++ "/cgroup.subtree_control", .value = "+cpu +cpuset +memory +io +pids" } }};
        for (groups) |g| {
            const dir = cgroup_root ++ "/" ++ g.name;
            list = list ++ [_]Step{.{ .write = .{ .path = dir ++ "/cpuset.cpus", .value = g.cpus } }};
            if (g.memory_min) |v| list = list ++ [_]Step{.{ .write = .{ .path = dir ++ "/memory.min", .value = v } }};
            if (g.memory_high) |v| list = list ++ [_]Step{.{ .write = .{ .path = dir ++ "/memory.high", .value = v } }};
            if (g.memory_max) |v| list = list ++ [_]Step{.{ .write = .{ .path = dir ++ "/memory.max", .value = v } }};
        }
        if (!emulator) list = list ++ [_]Step{.{ .write = governor }};
        // the SDMA controller's interrupt: one a period, the deck threads' wake
        if (has_program) list = list ++ [_]Step{.{ .audio_interrupt = .{ .name = "20ec000.dma-controller", .cpu = board.cores.audio, .priority = board.fifo.audio_interrupt } }};

        // which interface the network is on; the unit's identity, before anything uses
        // the network; then the link
        list = list ++ [_]Step{.{ .find_ethernet = &board.ethernet_drivers }};
        list = list ++ [_]Step{.{ .identity = identity }};
        for (interfaces) |name| list = list ++ [_]Step{.{ .link_up = name }};
        if (has_program) {
            for (program_nodes) |node| list = list ++ [_]Step{.{ .expect = node }};
        } else {
            list = list ++ [_]Step{.{ .expect = power_node }};
        }

        // what wakes the loop, then what it supervises: the services, none of them needed
        // before the program, and the program
        list = list ++ [_]Step{.{ .open_wakes = switch_input }};
        list = list ++ [_]Step{ .{ .service = dhcp }, .{ .service = link_local } };
        if (has_tools) list = list ++ [_]Step{ .{ .service = dropbear }, .{ .service = serial_shell } };
        if (has_program) list = list ++ [_]Step{.{ .program = .{
            .name = "deck",
            .path = "/usr/bin/deck",
            .args = &.{},
            .path_file = if (kind == .utility) program_binary_path else null,
            .hold_file = if (kind == .utility) program_hold_path else null,
            .exit_file = program_exit_path,
            .cgroup = "rt",
        } }};

        for (list) |step| switch (step) {
            .service, .program => |sv| std.debug.assert(sv.args.len <= max_args),
            else => {},
        };
        const final = list[0..list.len].*;
        return &final;
    }
}

const testing = std.testing;

const kinds = std.enums.values(Kind);
const either = [_]bool{ false, true };

/// The place of the first step of `tag` in a plan's list, or null.
fn first(plan: Plan, tag: std.meta.Tag(Step)) ?usize {
    for (plan.steps, 0..) |step, i| if (step == tag) return i;
    return null;
}

fn last(plan: Plan, tag: std.meta.Tag(Step)) ?usize {
    var found: ?usize = null;
    for (plan.steps, 0..) |step, i| if (step == tag) {
        found = i;
    };
    return found;
}

/// The service or program of this name in a plan, or null.
fn started(plan: Plan, name: []const u8) ?Service {
    for (plan.steps) |step| switch (step) {
        .service, .program => |s| if (std.mem.eql(u8, s.name, name)) return s,
        else => {},
    };
    return null;
}

fn mounts(plan: Plan, fstype: []const u8) bool {
    for (plan.steps) |step| switch (step) {
        .mount => |m| if (std.mem.eql(u8, m.fstype, fstype)) return true,
        else => {},
    };
    return false;
}

fn writes(plan: Plan, path: []const u8, value: []const u8) bool {
    for (plan.steps) |step| switch (step) {
        .write => |w| if (std.mem.eql(u8, w.path, path) and std.mem.eql(u8, w.value, value)) return true,
        else => {},
    };
    return false;
}

test "the plan's words count wherever they are on the line, after an rdinit= as before it, and only as whole words" {
    // the network boot's shape: the tree's words, then the boot loader's, whose rdinit= makes
    // the kernel drop the bare words before it from init's arguments
    try testing.expectEqual(Asked{ .kind = .utility, .emulator = false }, asked("isolcpus=3 nohz_full=3 irqaffinity=0-1 ubi.mtd=settings dev zlktr.image=4abd console=ttymxc0,115200 rdinit=/init ip=none"));
    try testing.expectEqual(Asked{ .kind = .release, .emulator = true }, asked("console=ttymxc0,115200 rdinit=/init emu"));
    try testing.expectEqual(Asked{ .kind = .release, .emulator = false }, asked("console=ttymxc0,115200 device=x devfs emulator"));
    try testing.expectEqual(Asked{ .kind = .recovery, .emulator = true }, asked("recovery emu rdinit=/init"));
    // recovery is recovery whatever else the line says
    try testing.expectEqual(Asked{ .kind = .recovery, .emulator = false }, asked("dev recovery"));
}

test "every plan mounts the kernel's persistent store, so a restart's record can be read" {
    inline for (.{ Kind.release, Kind.utility, Kind.recovery }) |kind| {
        try testing.expect(mounts(of(kind, false), "pstore"));
    }
}

test "every plan opens the watchdog right after its first mounts, before anything that can take time" {
    for (kinds) |kind| for (either) |emulator| {
        const plan = of(kind, emulator);
        const watchdog = first(plan, .watchdog).?;
        try testing.expect(watchdog > 0);
        for (plan.steps[0..watchdog]) |step| try testing.expect(step == .mount);
        try testing.expectEqualStrings("devtmpfs", plan.steps[1].mount.fstype);
    };
}

test "every plan: the Ethernet interface found, the identity, then the interfaces brought up, then what wakes the loop, then the first service" {
    for (kinds) |kind| for (either) |emulator| {
        const plan = of(kind, emulator);
        const id = first(plan, .identity).?;
        // found by what runs it, just before the first step that names it
        try testing.expectEqual(id - 1, first(plan, .find_ethernet).?);
        // the same driver whatever the command line says: the SoC's own controller
        const drivers = plan.steps[id - 1].find_ethernet;
        try testing.expectEqual(@as(usize, 1), drivers.len);
        try testing.expectEqualStrings("fec", drivers[0]);
        const up = first(plan, .link_up).?;
        const wakes = first(plan, .open_wakes).?;
        const service = first(plan, .service).?;
        try testing.expect(id < up and up < wakes and wakes < service);
        // the loopback, then the interface the identity's address was given to, and no other
        try testing.expectEqual(last(plan, .link_up).?, up + 1);
        try testing.expectEqualStrings("lo", plan.steps[up].link_up);
        try testing.expectEqualStrings(ethernet, plan.steps[up + 1].link_up);
        try testing.expectEqualStrings(plan.steps[id].identity.interface, plan.steps[up + 1].link_up);
        // the kernel's log is opened after the write that lifts its limit on user lines
        try testing.expect(writes(plan, "/proc/sys/kernel/printk_devkmsg", "on\n"));
        try testing.expectEqualStrings("/proc/sys/kernel/printk_devkmsg", plan.steps[first(plan, .open_log).? - 1].write.path);
    };
}

test "every plan starts the network on the Ethernet interface: DHCP under the deck's name with the deck's script, and a link-local address beside it" {
    for (kinds) |kind| for (either) |emulator| {
        const plan = of(kind, emulator);
        const client = started(plan, "udhcpc").?;
        try testing.expectEqualStrings("/sbin/udhcpc", client.path);
        try testing.expectEqualStrings(ethernet, client.args[2]);
        try testing.expectEqualStrings("hostname:xdj-xz", client.args[4]);
        try testing.expectEqualStrings("/usr/share/deck/udhcpc.script", client.args[6]);
        try testing.expectEqualStrings("io", client.cgroup);
        const link_local_client = started(plan, "zcip").?;
        try testing.expectEqualStrings(ethernet, link_local_client.args[1]);
        try testing.expectEqualStrings("/usr/share/deck/zcip.script", link_local_client.args[2]);
        // no step and no argument names an interface the kernel numbered
        for (plan.steps) |step| switch (step) {
            .service, .program => |s| for (s.args) |arg| try testing.expect(!std.mem.startsWith(u8, arg, "eth")),
            .link_up => |name| try testing.expect(!std.mem.startsWith(u8, name, "eth")),
            .identity => |id| try testing.expect(!std.mem.startsWith(u8, id.interface, "eth")),
            else => {},
        };
    };
}

test "the release plan has no SSH, no terminals for it, no shell, no debugfs and none of the files that steer the program" {
    for (either) |emulator| {
        const plan = of(.release, emulator);
        try testing.expect(started(plan, "dropbear") == null);
        try testing.expect(started(plan, "getty") == null);
        try testing.expect(!mounts(plan, "debugfs"));
        try testing.expect(!mounts(plan, "devpts"));
        const program = started(plan, "deck").?;
        try testing.expect(program.path_file == null and program.hold_file == null);
        try testing.expectEqualStrings(program_exit_path, program.exit_file.?);
    }
}

test "the utility plan is the release plan with SSH and its terminals, the serial shell, debugfs and the program's two files" {
    for (either) |emulator| {
        const plan = of(.utility, emulator);
        try testing.expect(started(plan, "dropbear") != null);
        try testing.expectEqualStrings("system", started(plan, "getty").?.cgroup);
        try testing.expect(mounts(plan, "debugfs"));
        try testing.expect(mounts(plan, "devpts"));
        const program = started(plan, "deck").?;
        try testing.expectEqualStrings("/run/deck.path", program.path_file.?);
        try testing.expectEqualStrings("/run/deck.hold", program.hold_file.?);
        // what the two add, and nothing else: the two mounts, the host keys' directory, the
        // two services
        try testing.expectEqual(of(.release, emulator).steps.len + 5, plan.steps.len);
    }
}

test "recovery starts the network, SSH and the shell, and has no program, no audio policy and no scratch space" {
    for (either) |emulator| {
        const plan = of(.recovery, emulator);
        try testing.expect(started(plan, "udhcpc") != null and started(plan, "dropbear") != null and started(plan, "getty") != null);
        try testing.expect(first(plan, .program) == null);
        try testing.expect(first(plan, .audio_interrupt) == null);
        try testing.expect(first(plan, .check_isolation) == null);
        try testing.expect(mounts(plan, "debugfs") and mounts(plan, "devpts"));
        for (plan.steps) |step| switch (step) {
            .mount => |m| try testing.expect(!std.mem.eql(u8, m.target, "/mnt/cache")),
            else => {},
        };
        // the one node it waits for is the power controller's
        try testing.expectEqual(first(plan, .expect).?, last(plan, .expect).?);
        try testing.expectEqualStrings("/dev/mcu-power", plan.steps[first(plan, .expect).?].expect);
    }
}

test "a plan with a program has it last, in the rt group, after the four links' nodes are waited for" {
    for ([_]Kind{ .release, .utility }) |kind| for (either) |emulator| {
        const plan = of(kind, emulator);
        try testing.expectEqual(plan.steps.len - 1, first(plan, .program).?);
        const program = plan.steps[plan.steps.len - 1].program;
        try testing.expectEqualStrings("/usr/bin/deck", program.path);
        try testing.expectEqualStrings("rt", program.cgroup);
        try testing.expectEqual(@as(usize, 4), last(plan, .expect).? - first(plan, .expect).? + 1);
        try testing.expectEqualStrings("/dev/mcu-jog-r", plan.steps[last(plan, .expect).?].expect);
    };
}

test "the audio interrupt goes on the audio core, its thread above the deck threads, and the line is checked for that core" {
    const plan = of(.release, false);
    const interrupt = plan.steps[first(plan, .audio_interrupt).?].audio_interrupt;
    try testing.expectEqualStrings("20ec000.dma-controller", interrupt.name);
    try testing.expectEqual(board.cores.audio, interrupt.cpu);
    try testing.expectEqual(@as(i32, 85), interrupt.priority);
    try testing.expect(interrupt.priority > board.fifo.deck_thread);
    try testing.expectEqual(board.cores.audio, plan.steps[first(plan, .check_isolation).?].check_isolation);
}

test "an emulated machine does what the unit does, and sets no clock frequency; the program is given no argument on either" {
    for ([_]Kind{ .release, .utility }) |kind| {
        const unit = of(kind, false);
        const emulated = of(kind, true);
        try testing.expectEqual(unit.steps.len - 1, emulated.steps.len);
        try testing.expect(writes(unit, "/sys/devices/system/cpu/cpufreq/policy0/scaling_governor", "performance"));
        try testing.expect(!writes(emulated, "/sys/devices/system/cpu/cpufreq/policy0/scaling_governor", "performance"));
        try testing.expectEqual(@as(usize, 0), started(unit, "deck").?.args.len);
        try testing.expectEqual(@as(usize, 0), started(emulated, "deck").?.args.len);
    }
}

test "the cgroup tree: its controllers first, then four cores split and one gigabyte fitted" {
    const plan = of(.release, false);
    var control: ?usize = null;
    var rt: ?usize = null;
    for (plan.steps, 0..) |step, i| switch (step) {
        .write => |w| {
            if (std.mem.eql(u8, w.path, "/sys/fs/cgroup/cgroup.subtree_control")) control = i;
            if (std.mem.eql(u8, w.path, "/sys/fs/cgroup/rt/cpuset.cpus")) rt = i;
        },
        else => {},
    };
    try testing.expect(control.? < rt.?);
    try testing.expect(writes(plan, "/sys/fs/cgroup/cgroup.subtree_control", "+cpu +cpuset +memory +io +pids"));
    try testing.expect(writes(plan, "/sys/fs/cgroup/rt/cpuset.cpus", "2-3"));
    try testing.expect(writes(plan, "/sys/fs/cgroup/rt/memory.min", "256M"));
    try testing.expect(writes(plan, "/sys/fs/cgroup/io/memory.high", "256M"));
    try testing.expect(writes(plan, "/sys/fs/cgroup/system/cpuset.cpus", "0-1"));
    try testing.expect(writes(plan, "/sys/fs/cgroup/system/memory.max", "96M"));
}

/// The place of the first mount of a NAND volume in a plan's list, or null.
fn firstVolume(plan: Plan) ?usize {
    for (plan.steps, 0..) |step, i| switch (step) {
        .mount => |m| if (std.mem.eql(u8, m.fstype, "ubifs")) return i,
        else => {},
    };
    return null;
}

test "the plans with a program mount the NAND's config and data volumes after the kernel's log, and let go of data then config at the stop; recovery mounts nothing of the NAND; no plan mounts the root's volume" {
    for (kinds) |kind| for (either) |emulator| {
        const plan = of(kind, emulator);
        // nothing of the NAND among the mounts made before the watchdog, and the volumes
        // writable but guarded
        for (plan.steps, 0..) |step, i| switch (step) {
            .mount => |m| if (i < first(plan, .watchdog).?) {
                try testing.expect(!std.mem.startsWith(u8, m.source, "ubi"));
                try testing.expect(!std.mem.eql(u8, m.fstype, "ubifs"));
            } else if (std.mem.eql(u8, m.fstype, "ubifs")) {
                try testing.expect(!std.mem.eql(u8, m.source, "ubi0:system"));
                try testing.expect(!m.flags.read_only and m.flags.nosuid and m.flags.nodev and m.flags.noexec);
            },
            else => {},
        };
        if (kind == .recovery) {
            try testing.expectEqual(@as(?usize, null), firstVolume(plan));
            try testing.expectEqual(@as(usize, 0), plan.volumes.len);
            continue;
        }
        const at = firstVolume(plan).?;
        try testing.expect(first(plan, .open_log).? < at and first(plan, .watchdog).? < at);
        try testing.expectEqualStrings("ubi0:config", plan.steps[at].mount.source);
        try testing.expectEqualStrings("/var/lib/config", plan.steps[at].mount.target);
        try testing.expectEqualStrings("ubi0:data", plan.steps[at + 1].mount.source);
        try testing.expectEqualStrings("/var/lib/data", plan.steps[at + 1].mount.target);
        // before anything is started that could write there
        try testing.expect(at + 1 < first(plan, .service).?);
        // let go of in the reverse of their mounting
        try testing.expectEqual(@as(usize, 2), plan.volumes.len);
        try testing.expectEqualStrings(plan.steps[at].mount.target, plan.volumes[0].target);
        try testing.expectEqualStrings(plan.steps[at + 1].mount.target, plan.volumes[1].target);
    };
}

test "the plans with a program keep their logs in RAM" {
    for ([_]Kind{ .release, .utility }) |kind| {
        var found = false;
        for (of(kind, false).steps) |step| switch (step) {
            .mount => |m| if (std.mem.eql(u8, m.target, "/var/log")) {
                try testing.expectEqualStrings("tmpfs", m.fstype);
                found = true;
            },
            else => {},
        };
        try testing.expect(found);
    }
}

test "the plan with SSH and the volumes makes the host keys' directory on config, after config is mounted and before the server starts" {
    for (either) |emulator| {
        const plan = of(.utility, emulator);
        var config_at: ?usize = null;
        var directory_at: ?usize = null;
        var server_at: ?usize = null;
        for (plan.steps, 0..) |step, i| switch (step) {
            .mount => |m| if (std.mem.eql(u8, m.target, "/var/lib/config")) {
                config_at = i;
            },
            .directory => |path| {
                try testing.expectEqualStrings(host_keys, path);
                try testing.expect(std.mem.startsWith(u8, path, "/var/lib/config/"));
                directory_at = i;
            },
            .service => |sv| if (std.mem.eql(u8, sv.name, "dropbear")) {
                server_at = i;
            },
            else => {},
        };
        try testing.expect(config_at.? < directory_at.?);
        try testing.expect(directory_at.? < server_at.?);
    }
    // the plans without the server or without the volumes make nothing on them
    for ([_]Kind{ .release, .recovery }) |kind| for (either) |emulator| {
        for (of(kind, emulator).steps) |step| try testing.expect(step != .directory);
    };
}

test "the numbers the loop runs by are every plan's" {
    for (kinds) |kind| {
        const plan = of(kind, false);
        try testing.expectEqual(@as(u64, 10), plan.heartbeat_limit_s);
        try testing.expectEqual(@as(u64, 2000), plan.kick_period_ms);
        try testing.expectEqualStrings("/sys/class/misc/mcu-power/switch", plan.switch_level);
        try testing.expectEqualStrings("/run/stick/", plan.sticks_dir);
        try testing.expectEqualStrings("xdj-xz power switch", plan.steps[first(plan, .open_wakes).?].open_wakes);
    }
}

test "/run and /var/log take no device and no program with its owner's rights; the sizes are the plan's" {
    for (kinds) |kind| for (either) |emulator| {
        for (of(kind, emulator).steps) |step| switch (step) {
            // the NAND's volumes have their own flags, held by their own test
            .mount => |m| if (!std.mem.eql(u8, m.fstype, "ubifs")) {
                const is_run = std.mem.eql(u8, m.target, "/run");
                const guarded = is_run or std.mem.eql(u8, m.target, "/var/log");
                try testing.expectEqual(os.mount.Flags{ .nosuid = guarded, .nodev = guarded }, m.flags);
                if (is_run) try testing.expectEqualStrings("mode=0755", m.data.?);
                if (std.mem.eql(u8, m.target, "/var/log")) try testing.expectEqualStrings("size=8m,mode=0755", m.data.?);
                if (std.mem.eql(u8, m.target, "/tmp")) try testing.expectEqualStrings("size=32m", m.data.?);
                if (std.mem.eql(u8, m.target, "/mnt/cache")) try testing.expectEqualStrings("size=64m,mode=0755", m.data.?);
                if (std.mem.eql(u8, m.target, "/dev/pts")) try testing.expectEqualStrings("mode=0600", m.data.?);
            },
            else => {},
        };
    };
}
