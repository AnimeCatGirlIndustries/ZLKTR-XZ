//! The start's steps, carried out: each function here does one kind of step of a plan
//! (plan.zig) against the kernel, says in the log what went wrong, and answers with what it
//! did. No step stops the start: the supervisor goes on with what it has, and what is
//! missing is a line in the log.
//!
//! Every call into the kernel that src/os/ has is made through it. What is asked of the
//! kernel directly here is this program's own business and has no call there: a directory
//! made, a path looked for, a partition read at an offset, a link made.
const std = @import("std");
const os = @import("os");
const cmdline = @import("cmdline.zig");
const identity = @import("identity.zig");
const irq = @import("irq.zig");
const plan = @import("plan.zig");

const linux = std.os.linux;
const log = std.log.scoped(.supervisor);

/// The longest path this program makes up.
const path_max = 192;

/// What a started program is told of where programs are: the first program starts with no
/// environment of its own.
pub const environment = [_:null]?[*:0]const u8{"PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"};

/// A file system mounted, its directory made first. The kernel's error.
pub fn mount(m: plan.Mount) linux.E {
    makeDirs(m.target);
    const e = os.mount.mount(m.source, m.target, m.fstype, m.flags, if (m.data) |d| d.ptr else null);
    if (e != .SUCCESS) log.warn("mount {s} on {s}: {t}", .{ m.source, m.target, e });
    return e;
}

/// What the kernel's command line lacks of the isolation the threads on `cpu` rely on, said
/// in the log: warnings, the start goes on.
pub fn checkIsolation(cpu: u8) cmdline.Missing {
    var buf: [4096]u8 = undefined;
    const missing = cmdline.check(readText("/proc/cmdline", &buf), cpu);
    if (missing.isolcpus) log.warn("isolcpus does not isolate cpu{d}: the audio core shares the scheduler", .{cpu});
    if (missing.nohz_full) log.warn("nohz_full not set: the audio core takes the scheduler tick", .{});
    if (missing.irqaffinity) log.warn("irqaffinity not set: interrupts may land on the audio core", .{});
    return missing;
}

/// A value written to a file, the file made when it is not there and its directories with
/// it. The kernel's error.
pub fn write(path: []const u8, value: []const u8) linux.E {
    var buf: [path_max]u8 = undefined;
    const z = std.fmt.bufPrintSentinel(&buf, "{s}", .{path}, 0) catch return .NAMETOOLONG;
    if (std.mem.lastIndexOfScalar(u8, path, '/')) |slash| makeDirs(path[0..slash]);
    const e: linux.E = if (os.sys.open(z, .{ .ACCMODE = .WRONLY, .CREAT = true, .TRUNC = true }, 0o644)) |fd| written: {
        defer os.sys.close(fd);
        break :written switch (os.sys.write(fd, value)) {
            .wrote => .SUCCESS,
            .err => |err| err,
        };
    } else .NOENT;
    if (e != .SUCCESS) log.warn("write {s}: {t}", .{ path, e });
    return e;
}

pub const AudioInterrupt = enum {
    /// Its thread is in its class and the interrupt is on its core.
    placed,
    /// No interrupt of that name: nothing is moved.
    no_interrupt,
    /// The interrupt has no thread of the name the kernel would give it: nothing is moved.
    no_thread,
    /// Its thread could not be given the class: the interrupt stays where the kernel put it.
    class_refused,
};

/// The audio interrupt's thread above the deck threads, then the interrupt on the audio
/// core. The class first: on the audio core below the deck threads it is slower than where
/// the kernel put it, so if the class cannot be set the interrupt is left there.
pub fn audioInterrupt(a: plan.AudioInterrupt) AudioInterrupt {
    const Text = struct {
        var interrupts: [16384]u8 = undefined;
    };
    const n = irq.number(readText("/proc/interrupts", &Text.interrupts), a.name) orelse {
        log.warn("the audio interrupt {s} is not in /proc/interrupts: left where the kernel put it", .{a.name});
        return .no_interrupt;
    };
    var name: [irq.thread_name_max]u8 = undefined;
    const thread = irq.threadName(&name, n, a.name) orelse return .no_thread;
    const tid = findTask(thread) orelse {
        log.warn("the audio interrupt's thread {s} was not found: left where the kernel put it", .{thread});
        return .no_thread;
    };
    os.sched.setFifo(tid, a.priority) catch {
        log.warn("the audio interrupt's thread could not be made FIFO {d}: left where the kernel put it", .{a.priority});
        return .class_refused;
    };
    var path: [48]u8 = undefined;
    var value: [4]u8 = undefined;
    _ = write(std.fmt.bufPrint(&path, "/proc/irq/{d}/smp_affinity_list", .{n}) catch unreachable, std.fmt.bufPrint(&value, "{d}", .{a.cpu}) catch unreachable);
    return .placed;
}

/// The Ethernet interface's name, once it has been found.
var ethernet_name: [16:0]u8 = undefined;
var ethernet: ?[:0]const u8 = null;

/// The network interfaces looked through for the Ethernet one's.
const interfaces_dir = "/sys/class/net";

/// Find the Ethernet interface: the one run by the first of `drivers` that runs any
/// (`/sys/class/net/<name>/device/driver`). Its name, which `interface` gives from here
/// wherever the plan has `plan.ethernet`; null, and said, when no interface is any of
/// those drivers'.
pub fn findEthernet(drivers: []const []const u8) ?[:0]const u8 {
    ethernet = null;
    for (drivers) |driver| {
        if (runBy(driver)) |name| {
            log.info("the Ethernet interface is {s}: the one the driver {s} runs", .{ name, driver });
            return name;
        }
    }
    log.warn("no network interface is run by any of the plan's drivers: the network has no interface", .{});
    return null;
}

/// The interface the kernel's driver named `driver` runs, kept as the Ethernet interface;
/// null when it runs none.
fn runBy(driver: []const u8) ?[:0]const u8 {
    const dir = os.sys.open(interfaces_dir, .{ .ACCMODE = .RDONLY, .DIRECTORY = true }, 0) orelse {
        log.warn("{s} cannot be read: no network interface is found", .{interfaces_dir});
        return null;
    };
    defer os.sys.close(dir);
    var entries: [2048]u8 align(@alignOf(linux.dirent64)) = undefined;
    while (ethernet == null) {
        const got = linux.getdents64(dir, &entries, entries.len);
        if (os.sys.failed(got) or got == 0) break;
        var at: usize = 0;
        while (at < got) {
            const entry: *align(1) linux.dirent64 = @ptrCast(&entries[at]);
            at += entry.reclen;
            const name = std.mem.sliceTo(@as([*:0]const u8, @ptrCast(&entry.name)), 0);
            if (name.len == 0 or name[0] == '.' or name.len >= ethernet_name.len) continue;
            var path: [path_max]u8 = undefined;
            const link = std.fmt.bufPrintSentinel(&path, interfaces_dir ++ "/{s}/device/driver", .{name}, 0) catch continue;
            var target: [path_max]u8 = undefined;
            // an interface that is no device's (the loopback) has no such link
            const len = linux.readlinkat(linux.AT.FDCWD, link, &target, target.len);
            if (os.sys.failed(len)) continue;
            if (!std.mem.eql(u8, std.fs.path.basename(target[0..len]), driver)) continue;
            @memcpy(ethernet_name[0..name.len], name);
            ethernet_name[name.len] = 0;
            ethernet = ethernet_name[0..name.len :0];
            break;
        }
    }
    return ethernet;
}

/// The interface a plan's word means: the Ethernet interface's name for `plan.ethernet`
/// once it has been found, and every other word as it is.
pub fn interface(name: [:0]const u8) [:0]const u8 {
    if (!std.mem.eql(u8, name, plan.ethernet)) return name;
    return ethernet orelse name;
}

/// The unit's identity, before anything uses the network: read from the loader's
/// environment, its address given to the interface, both published as the record. Without
/// one the interface keeps the address the kernel gave it and the record says why: nothing
/// is made up here.
pub fn applyIdentity(source: plan.Identity) identity.Result {
    const result = readIdentity(source);
    const name = interface(source.interface);
    switch (result) {
        .found => |id| {
            var record: [identity.record_max]u8 = undefined;
            const e = os.net.setAddress(name, id.mac);
            if (e == .SUCCESS) {
                log.info("identity: {s} has the unit's address", .{name});
            } else log.warn("identity: set {s} address: {t}", .{ name, e });
            _ = write(source.record, identity.record(&id, &record));
        },
        .missing => |why| {
            var line: [64]u8 = undefined;
            _ = write(source.record, std.fmt.bufPrint(&line, "missing {t}\n", .{why}) catch unreachable);
        },
    }
    return result;
}

/// Bring a network interface up. False, and said, when the kernel refuses: the services
/// that get it an address then find it down and say so themselves.
pub fn linkUp(named: [:0]const u8) bool {
    const name = interface(named);
    const e = os.net.bringUp(name);
    if (e == .SUCCESS) return true;
    log.warn("{s} was not brought up: {t}", .{ name, e });
    return false;
}

/// A device node the program expects: waited for up to `limit_ns` (devices are found by
/// the kernel in their own time). False, and a line in the log, when it has not appeared;
/// the program finds the node missing and says so itself.
pub fn expect(node: [:0]const u8, limit_ns: u64) bool {
    const deadline = os.sys.monotonicNs() + limit_ns;
    while (!exists(node) and os.sys.monotonicNs() < deadline) {
        const nap: linux.timespec = .{ .sec = 0, .nsec = 50 * std.time.ns_per_ms };
        _ = linux.nanosleep(&nap, null);
    }
    if (exists(node)) return true;
    log.warn("{s} did not appear within {d} ms", .{ node, limit_ns / std.time.ns_per_ms });
    return false;
}

/// Whether there is anything at `path`.
pub fn exists(path: [*:0]const u8) bool {
    return !os.sys.failed(linux.faccessat(linux.AT.FDCWD, path, linux.F_OK, 0));
}

/// Whether `path` is a regular file this process may run.
pub fn isExecutable(path: [*:0]const u8) bool {
    if (os.sys.failed(linux.faccessat(linux.AT.FDCWD, path, linux.X_OK, 0))) return false;
    var sx: linux.Statx = undefined;
    if (os.sys.failed(linux.statx(linux.AT.FDCWD, path, 0, .{ .TYPE = true }, &sx))) return false;
    return sx.mode & linux.S.IFMT == linux.S.IFREG;
}

/// The file's text; empty when it cannot be read or does not fit: for the kernel's own
/// files, each read into a buffer made for it.
pub fn readText(path: [*:0]const u8, buf: []u8) []const u8 {
    return switch (os.sys.readFile(path, buf)) {
        .whole => |text| text,
        .too_long, .err => "",
    };
}

/// The number of the task whose name is `name`, the kernel's threads among them; null when
/// none is. Read from each /proc/<number>/comm in turn.
pub fn findTask(name: []const u8) ?u32 {
    const dir = os.sys.open("/proc", .{ .ACCMODE = .RDONLY, .DIRECTORY = true }, 0) orelse return null;
    defer os.sys.close(dir);
    var entries: [4096]u8 align(@alignOf(linux.dirent64)) = undefined;
    var path: [32]u8 = undefined;
    var comm: [80]u8 = undefined;
    while (true) {
        const got = linux.getdents64(dir, &entries, entries.len);
        if (os.sys.failed(got) or got == 0) return null;
        var at: usize = 0;
        while (at < got) {
            const entry: *align(1) linux.dirent64 = @ptrCast(&entries[at]);
            at += entry.reclen;
            const number = std.fmt.parseInt(u32, std.mem.sliceTo(@as([*:0]const u8, @ptrCast(&entry.name)), 0), 10) catch continue;
            const file = std.fmt.bufPrintSentinel(&path, "/proc/{d}/comm", .{number}, 0) catch continue;
            if (std.mem.eql(u8, std.mem.trimEnd(u8, readText(file, &comm), "\n"), name)) return number;
        }
    }
}

/// `mkdir -p`.
fn makeDirs(path: []const u8) void {
    var buf: [path_max]u8 = undefined;
    var i: usize = 1;
    while (i <= path.len) : (i += 1) {
        if (i == path.len or path[i] == '/') {
            const dir = std.fmt.bufPrintSentinel(&buf, "{s}", .{path[0..i]}, 0) catch return;
            _ = linux.mkdirat(linux.AT.FDCWD, dir, 0o755);
        }
    }
}

/// The number of the MTD partition with this name, from /proc/mtd
/// (`mtd2: 00100000 00020000 "env"`).
fn mtdNumber(name: []const u8) ?u32 {
    var buf: [4096]u8 = undefined;
    var lines = std.mem.tokenizeScalar(u8, readText("/proc/mtd", &buf), '\n');
    while (lines.next()) |line| {
        if (!std.mem.startsWith(u8, line, "mtd")) continue;
        const colon = std.mem.indexOfScalar(u8, line, ':') orelse continue;
        const quote = std.mem.indexOfScalar(u8, line, '"') orelse continue;
        if (line.len < quote + 2 or !std.mem.eql(u8, line[quote + 1 .. line.len - 1], name)) continue;
        return std.fmt.parseInt(u32, line[3..colon], 10) catch continue;
    }
    return null;
}

/// The unit's identity from its environment partition: the first sector that holds one.
/// With none, why the first sector does not. Nothing is written.
fn readIdentity(source: plan.Identity) identity.Result {
    const Sector = struct {
        var bytes: [identity.sector_bytes]u8 = undefined;
    };
    var first: identity.Result = .{ .missing = .@"no-environment" };
    const number = mtdNumber(source.partition) orelse {
        log.warn("identity: no mtd partition named {s}", .{source.partition});
        return first;
    };
    var path: [32]u8 = undefined;
    const device = std.fmt.bufPrintSentinel(&path, "/dev/mtd{d}", .{number}, 0) catch return first;
    const fd = os.sys.open(device, .{ .ACCMODE = .RDONLY }, 0) orelse {
        log.warn("identity: {s} cannot be opened", .{device});
        return first;
    };
    defer os.sys.close(fd);
    for (0..source.sectors) |i| {
        var got: usize = 0;
        while (got < Sector.bytes.len) {
            const n = linux.pread(fd, Sector.bytes[got..].ptr, Sector.bytes.len - got, @intCast(i * identity.sector_bytes + got));
            if (os.sys.failed(n) or n == 0) break;
            got += n;
        }
        // a sector that cannot be read whole (an uncorrectable page, the partition's end)
        // is no environment
        const result = identity.fromSector(Sector.bytes[0..got]);
        if (result == .found) return result;
        if (i == 0) first = result;
    }
    return first;
}
