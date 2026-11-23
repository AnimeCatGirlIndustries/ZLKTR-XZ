//! The start's steps on the machine. What a step says in the log is on the console; here
//! what it did is read back from the kernel.
const std = @import("std");
const os = @import("os");
const supervisor = @import("supervisor");
const start = supervisor.start;
const plan = supervisor.plan;

const linux = std.os.linux;
const testing = std.testing;

fn mounted(target: []const u8, fstype: []const u8) bool {
    const Text = struct {
        var mounts: [8192]u8 = undefined;
    };
    var lines = std.mem.splitScalar(u8, start.readText("/proc/mounts", &Text.mounts), '\n');
    while (lines.next()) |line| {
        var words = std.mem.splitScalar(u8, line, ' ');
        _ = words.next();
        if (!std.mem.eql(u8, words.next() orelse continue, target)) continue;
        if (std.mem.eql(u8, words.next() orelse continue, fstype)) return true;
    }
    return false;
}

test "a mount of a plan is made, its directory with it; one that cannot be made is its error and the start goes on" {
    const m: plan.Mount = .{ .source = "tmpfs", .target = "/tmp/start/a/b", .fstype = "tmpfs", .flags = .{ .nosuid = true, .nodev = true }, .data = "size=64k,mode=0755" };
    try testing.expectEqual(linux.E.SUCCESS, start.mount(m));
    try testing.expect(mounted("/tmp/start/a/b", "tmpfs"));
    try testing.expectEqual(linux.E.NODEV, start.mount(.{ .source = "none", .target = "/tmp/start/c", .fstype = "no-such-filesystem" }));
    try testing.expect(!mounted("/tmp/start/c", "no-such-filesystem"));
}

test "a value is written to a file, made with its directories when it is not there; a place that takes none is its error" {
    try testing.expectEqual(linux.E.SUCCESS, start.write("/tmp/start/w/x/value", "16384"));
    var buf: [16]u8 = undefined;
    try testing.expectEqualStrings("16384", start.readText("/tmp/start/w/x/value", &buf));
    // written again: replaced, not added to
    try testing.expectEqual(linux.E.SUCCESS, start.write("/tmp/start/w/x/value", "0"));
    try testing.expectEqualStrings("0", start.readText("/tmp/start/w/x/value", &buf));
    // a setting of the kernel's, as a plan writes it, is the kernel's afterwards
    try testing.expectEqual(linux.E.SUCCESS, start.write("/proc/sys/vm/swappiness", "0"));
    try testing.expectEqualStrings("0\n", start.readText("/proc/sys/vm/swappiness", &buf));
    try testing.expect(start.write("/proc/sys/no-such-setting", "1") != .SUCCESS);
}

test "a node that is there is found at once; one that is not is waited for to the limit and no longer" {
    const before = os.sys.monotonicNs();
    try testing.expect(start.expect("/dev/null", 3 * std.time.ns_per_s));
    try testing.expect(os.sys.monotonicNs() - before < std.time.ns_per_s);
    const waited = os.sys.monotonicNs();
    try testing.expect(!start.expect("/dev/no-such-node", 200 * std.time.ns_per_ms));
    const took = os.sys.monotonicNs() - waited;
    try testing.expect(took >= 200 * std.time.ns_per_ms and took < 2 * std.time.ns_per_s);
    // the power controller's link, which every plan waits for, is on this machine
    try testing.expect(start.expect("/dev/mcu-power", 3 * std.time.ns_per_s));
}

test "this machine's command line isolates the audio core, and not another" {
    const nothing: supervisor.cmdline.Missing = .{ .isolcpus = false, .nohz_full = false, .irqaffinity = false };
    try testing.expectEqual(nothing, start.checkIsolation(3));
    try testing.expectEqual(supervisor.cmdline.Missing{ .isolcpus = true, .nohz_full = false, .irqaffinity = false }, start.checkIsolation(2));
}

test "a task is found by its name, the kernel's threads among them" {
    try testing.expectEqual(@as(?u32, 2), start.findTask("kthreadd"));
    try testing.expectEqual(@as(?u32, null), start.findTask("no-such-task"));
}

test "the audio interrupt's thread is put in its class and the interrupt on the audio core; one that is not there moves nothing" {
    const audio = plan.of(.release, true).steps;
    const a = for (audio) |step| switch (step) {
        .audio_interrupt => |a| break a,
        else => {},
    } else unreachable;
    try testing.expectEqual(start.AudioInterrupt.placed, start.audioInterrupt(a));
    // read back: the interrupt's number by its name, then where the kernel will deliver it
    const Text = struct {
        var interrupts: [16384]u8 = undefined;
    };
    const n = supervisor.irq.number(start.readText("/proc/interrupts", &Text.interrupts), a.name).?;
    var path: [48]u8 = undefined;
    var value: [16]u8 = undefined;
    try testing.expectEqualStrings("3\n", start.readText(try std.fmt.bufPrintSentinel(&path, "/proc/irq/{d}/smp_affinity_list", .{n}, 0), &value));
    var name: [supervisor.irq.thread_name_max]u8 = undefined;
    const tid = start.findTask(supervisor.irq.threadName(&name, n, a.name).?).?;
    const policy = linux.syscall1(.sched_getscheduler, tid) & 0xff;
    try testing.expectEqual(@as(usize, 1), policy); // SCHED_FIFO

    try testing.expectEqual(start.AudioInterrupt.no_interrupt, start.audioInterrupt(.{ .name = "no-such-interrupt", .cpu = 3, .priority = 85 }));
}

test "a machine whose loader's environment holds no identity: the record says why, and the interface keeps its address" {
    var before: [32]u8 = undefined;
    const address = start.readText("/sys/class/net/eth0/address", &before);
    const source: plan.Identity = .{ .partition = "env", .sectors = 8, .interface = "eth0", .record = "/tmp/start/identity" };
    const result = start.applyIdentity(source);
    try testing.expectEqual(supervisor.identity.Missing.@"no-environment", result.missing);
    var record: [64]u8 = undefined;
    try testing.expectEqualStrings("missing no-environment\n", start.readText("/tmp/start/identity", &record));
    var after: [32]u8 = undefined;
    try testing.expectEqualStrings(address, start.readText("/sys/class/net/eth0/address", &after));
    // a partition this machine does not have: the same answer
    try testing.expectEqual(supervisor.identity.Missing.@"no-environment", start.applyIdentity(.{ .partition = "no-such-partition", .sectors = 8, .interface = "eth0", .record = "/tmp/start/identity" }).missing);
}

test "the Ethernet interface is the one run by the first driver that runs any: this machine's two are two names, a driver that runs none is passed over, and none of them finds none" {
    // the emulator's machine, started directly, has the SoC's own controller and the virtio
    // card its network is on
    var soc: [16]u8 = undefined;
    const fec = start.findEthernet(&.{"fec"}).?;
    @memcpy(soc[0..fec.len], fec);
    try testing.expectEqualStrings(fec, start.interface(plan.ethernet));
    const card = start.findEthernet(&.{"virtio_net"}).?;
    try testing.expect(!std.mem.eql(u8, soc[0..fec.len], card));
    try testing.expect(std.mem.startsWith(u8, card, "eth"));
    // from here the plan's word is the one found last; any other word is itself
    try testing.expectEqualStrings(card, start.interface(plan.ethernet));
    try testing.expectEqualStrings("lo", start.interface("lo"));
    // the first that runs one is it: the virtio card before the SoC's controller, as the
    // plan has them; and the SoC's controller where the first runs none, which is the unit
    // and the emulator started through the loader
    try testing.expectEqualStrings(card, start.findEthernet(&.{ "virtio_net", "fec" }).?);
    try testing.expectEqualStrings(soc[0..fec.len], start.findEthernet(&.{ "no-such-driver", "fec" }).?);
    // none found: the word is passed on as it is, which is no interface's name
    try testing.expectEqual(@as(?[:0]const u8, null), start.findEthernet(&.{"no-such-driver"}));
    try testing.expectEqualStrings(plan.ethernet, start.interface(plan.ethernet));
    try testing.expect(!start.linkUp(plan.ethernet));
}

/// Whether the kernel has the interface up: the first bit of its flags.
fn isUp(comptime interface: []const u8) !bool {
    var buf: [16]u8 = undefined;
    const text = std.mem.trimEnd(u8, start.readText("/sys/class/net/" ++ interface ++ "/flags", &buf), "\n");
    return try std.fmt.parseInt(u32, text[2..], 16) & 1 != 0;
}

test "the Ethernet interface is brought up, after its address is settled; one there is none of is said" {
    // down until now: the test before this gave it no address because the machine has none,
    // and the kernel refuses an address to an interface that is up
    try testing.expect(!try isUp("eth0"));
    try testing.expect(start.linkUp("eth0"));
    try testing.expect(try isUp("eth0"));
    // again changes nothing and is no failure
    try testing.expect(start.linkUp("eth0"));
    try testing.expect(!start.linkUp("nosuch0"));
}
