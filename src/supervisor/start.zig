//! The start's steps, carried out: each function here does one kind of step of a plan
//! (plan.zig) against the kernel and says in the log what went wrong. No step stops the
//! start, and none answers: the supervisor goes on with what it has, and what is missing is
//! a line in the log.
const std = @import("std");
const os = @import("os");
const cmdline = @import("cmdline.zig");
const identity = @import("identity.zig");
const irq = @import("irq.zig");
const kernel = @import("kernel.zig");
const plan = @import("plan.zig");

const log = std.log.scoped(.supervisor);

/// A file system mounted, its directory made first.
pub fn mount(m: plan.Mount) void {
    os.mount.makeDirs(m.target);
    const e = os.mount.mount(m.source, m.target, m.fstype, m.flags, if (m.data) |d| d.ptr else null);
    if (e != .SUCCESS) log.warn("mount {s} on {s}: {t}", .{ m.source, m.target, e });
}

/// A directory made where it is not there, with those above it; said when it is not there
/// after (a volume that did not mount leaves its directory on the read-only root).
pub fn directory(path: [:0]const u8) void {
    os.mount.makeDirs(path);
    if (!os.sys.exists(path)) log.warn("the directory {s} cannot be made", .{path});
}

/// What the kernel's command line, `line`, lacks of the isolation the threads on `cpu` rely
/// on, said in the log: warnings, the start goes on.
pub fn checkIsolation(line: []const u8, cpu: u8) void {
    const missing = cmdline.check(line, cpu);
    if (missing.isolcpus) log.warn("isolcpus does not isolate cpu{d}: the audio core shares the scheduler", .{cpu});
    if (missing.nohz_full) log.warn("nohz_full not set: the audio core takes the scheduler tick", .{});
    if (missing.irqaffinity) log.warn("irqaffinity not set: interrupts may land on the audio core", .{});
}

/// The most of /proc/interrupts read: a line an interrupt, a column a core.
const interrupts_max = 16384;

/// The audio interrupt's thread above the deck threads, then the interrupt on the audio
/// core. The class first: on the audio core below the deck threads it is slower than where
/// the kernel put it, so if the class cannot be set the interrupt is left there.
pub fn audioInterrupt(a: plan.AudioInterrupt) void {
    const Text = struct {
        var interrupts: [interrupts_max]u8 = undefined;
    };
    const n = irq.number(kernel.readText("/proc/interrupts", &Text.interrupts), a.name) orelse {
        log.warn("the audio interrupt {s} is not in /proc/interrupts: left where the kernel put it", .{a.name});
        return;
    };
    var name: [irq.thread_name_max]u8 = undefined;
    const thread = irq.threadName(&name, n, a.name) orelse {
        log.warn("the audio interrupt {s}'s thread has a name too long to look for: left where the kernel put it", .{a.name});
        return;
    };
    const tid = kernel.findTask(thread) orelse {
        log.warn("the audio interrupt's thread {s} was not found: left where the kernel put it", .{thread});
        return;
    };
    os.sched.setFifo(tid, a.priority) catch {
        log.warn("the audio interrupt's thread could not be made FIFO {d}: left where the kernel put it", .{a.priority});
        return;
    };
    var path: [kernel.path_max]u8 = undefined;
    var value: [4]u8 = undefined;
    kernel.write(std.fmt.bufPrint(&path, "/proc/irq/{d}/smp_affinity_list", .{n}) catch unreachable, std.fmt.bufPrint(&value, "{d}", .{a.cpu}) catch unreachable);
    log.info("the audio interrupt {d}'s thread is FIFO {d}, the interrupt on cpu{d}", .{ n, a.priority, a.cpu });
}

/// Find the Ethernet interface: the one run by the first of `drivers` that runs any
/// (`/sys/class/net/<name>/device/driver`). Its name is `kernel.interface`'s from here
/// wherever the plan has `plan.ethernet`; said either way.
pub fn findEthernet(drivers: []const []const u8) void {
    kernel.ethernet = null;
    for (drivers) |driver| {
        kernel.ethernet = os.net.runBy(driver, &kernel.ethernet_name);
        if (kernel.ethernet) |name| {
            log.info("the Ethernet interface is {s}: the one the driver {s} runs", .{ name, driver });
            return;
        }
    }
    log.warn("no network interface is run by any of the plan's drivers: the network has no interface", .{});
}

/// The unit's identity, before anything uses the network: read from the loader's
/// environment and published as the record. The interface's address is the kernel's, from
/// the tree's `local-mac-address`, which the loader writes at every start through it and the
/// controller writes for a kexec: one writer, so the permanent address the kernel's stable
/// IPv6 addresses are made from is the unit's. It is checked against the environment's and a
/// difference said; nothing is set here. Without an identity the record says why: nothing is
/// made up here.
pub fn applyIdentity(source: plan.Identity) void {
    switch (readIdentity(source)) {
        .found => |id| {
            var record: [identity.record_max]u8 = undefined;
            checkAddress(kernel.interface(source.interface), id.mac);
            kernel.write(source.record, identity.record(&id, &record));
        },
        .missing => |why| {
            var line: [identity.record_max]u8 = undefined;
            log.warn("identity: missing {t}", .{why});
            kernel.write(source.record, std.fmt.bufPrint(&line, "missing {t}\n", .{why}) catch unreachable);
        },
    }
}

/// The longest address line read from sysfs: six pairs, five colons and the line's end.
const address_max = 32;

/// Whether the interface's address is the environment's, said either way. The address
/// itself is never logged.
fn checkAddress(name: [:0]const u8, mac: [6]u8) void {
    var path: [kernel.path_max]u8 = undefined;
    var text: [address_max]u8 = undefined;
    const file = std.fmt.bufPrintSentinel(&path, "/sys/class/net/{s}/address", .{name}, 0) catch return;
    const got = os.identity.parseMac(std.mem.trimEnd(u8, kernel.readText(file, &text), "\n")) orelse {
        log.warn("identity: {s} has no address the kernel says", .{name});
        return;
    };
    if (std.mem.eql(u8, &got, &mac)) {
        log.info("identity: {s} has the unit's address, from the kernel's tree", .{name});
    } else log.warn("identity: {s} has not the address the loader's environment holds: the tree's local-mac-address was not the unit's", .{name});
}

/// Bring a network interface up; said when the kernel refuses: the services that get it an
/// address then find it down and say so themselves.
pub fn linkUp(named: [:0]const u8) void {
    const name = kernel.interface(named);
    const e = os.net.bringUp(name);
    if (e != .SUCCESS) log.warn("{s} was not brought up: {t}", .{ name, e });
}

/// How often a node `expect` waits for is looked for.
const look_again_ns = 50 * std.time.ns_per_ms;

/// A device node the program expects: waited for up to `limit_ns` (devices are found by
/// the kernel in their own time), and a line in the log when it has not appeared; the
/// program finds the node missing and says so itself.
pub fn expect(node: [:0]const u8, limit_ns: u64) void {
    const deadline = os.sys.monotonicNs() + limit_ns;
    while (!os.sys.exists(node) and os.sys.monotonicNs() < deadline) os.sys.sleepNs(look_again_ns);
    if (!os.sys.exists(node)) log.warn("{s} did not appear within {d} ms", .{ node, limit_ns / std.time.ns_per_ms });
}

/// The number of the MTD partition with this name, from /proc/mtd
/// (`mtd2: 00100000 00020000 "env"`).
fn mtdNumber(name: []const u8) ?u32 {
    var buf: [kernel.text_max]u8 = undefined;
    var lines = std.mem.tokenizeScalar(u8, kernel.readText("/proc/mtd", &buf), '\n');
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
    var path: [kernel.path_max]u8 = undefined;
    const device = std.fmt.bufPrintSentinel(&path, "/dev/mtd{d}", .{number}, 0) catch return first;
    const fd = os.sys.open(device, .{ .ACCMODE = .RDONLY }, 0) orelse {
        log.warn("identity: {s} cannot be opened", .{device});
        return first;
    };
    defer os.sys.close(fd);
    for (0..source.sectors) |i| {
        var got: usize = 0;
        while (got < Sector.bytes.len) {
            switch (os.sys.readAt(fd, Sector.bytes[got..], i * identity.sector_bytes + got)) {
                .bytes => |bytes| {
                    if (bytes.len == 0) break;
                    got += bytes.len;
                },
                .err => break,
            }
        }
        // a sector that cannot be read whole (an uncorrectable page, the partition's end)
        // is no environment
        const result = identity.fromSector(Sector.bytes[0..got]);
        if (result == .found) return result;
        if (i == 0) first = result;
    }
    return first;
}
