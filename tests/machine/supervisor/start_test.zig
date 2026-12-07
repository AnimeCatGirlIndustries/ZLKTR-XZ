//! The start's steps on the machine. What a step says in the log is on the console; here
//! what it did is read back from the kernel.
const std = @import("std");
const os = @import("os");
const supervisor = @import("supervisor");
const start = supervisor.start;
const kernel = supervisor.kernel;
const plan = supervisor.plan;

const linux = std.os.linux;
const testing = std.testing;

fn mounted(target: []const u8, fstype: []const u8) bool {
    const Text = struct {
        var mounts: [8192]u8 = undefined;
    };
    var lines = std.mem.splitScalar(u8, kernel.readText("/proc/mounts", &Text.mounts), '\n');
    while (lines.next()) |line| {
        var words = std.mem.splitScalar(u8, line, ' ');
        _ = words.next();
        if (!std.mem.eql(u8, words.next() orelse continue, target)) continue;
        if (std.mem.eql(u8, words.next() orelse continue, fstype)) return true;
    }
    return false;
}

test "a mount of a plan is made, its directory with it; one that cannot be made is said and the start goes on" {
    const m: plan.Mount = .{ .source = "tmpfs", .target = "/tmp/start/a/b", .fstype = "tmpfs", .flags = .{ .nosuid = true, .nodev = true }, .data = "size=64k,mode=0755" };
    start.mount(m);
    try testing.expect(mounted("/tmp/start/a/b", "tmpfs"));
    start.mount(.{ .source = "none", .target = "/tmp/start/c", .fstype = "no-such-filesystem" });
    try testing.expect(!mounted("/tmp/start/c", "no-such-filesystem"));
    // its directory is made all the same
    try testing.expect(os.sys.exists("/tmp/start/c"));
}

test "a directory is made with those above it; one that is there is left as it is" {
    start.directory("/tmp/start/d/e/f");
    try testing.expect(os.sys.exists("/tmp/start/d/e/f"));
    start.directory("/tmp/start/d/e/f");
    try testing.expect(os.sys.exists("/tmp/start/d/e/f"));
}

test "a value is written to a file, made with its directories when it is not there; a place that takes none is said" {
    kernel.write("/tmp/start/w/x/value", "16384");
    var buf: [16]u8 = undefined;
    try testing.expectEqualStrings("16384", kernel.readText("/tmp/start/w/x/value", &buf));
    // written again: replaced, not added to
    kernel.write("/tmp/start/w/x/value", "0");
    try testing.expectEqualStrings("0", kernel.readText("/tmp/start/w/x/value", &buf));
    // a setting of the kernel's, as a plan writes it, is the kernel's afterwards
    kernel.write("/proc/sys/vm/swappiness", "0");
    try testing.expectEqualStrings("0\n", kernel.readText("/proc/sys/vm/swappiness", &buf));
    // the kernel makes no file of its own where it has none
    kernel.write("/proc/sys/no-such-setting", "1");
    try testing.expect(!os.sys.exists("/proc/sys/no-such-setting"));
}

test "a node that is there is found at once; one that is not is waited for to the limit and no longer" {
    const before = os.sys.monotonicNs();
    start.expect("/dev/null", 3 * std.time.ns_per_s);
    try testing.expect(os.sys.monotonicNs() - before < std.time.ns_per_s);
    const waited = os.sys.monotonicNs();
    start.expect("/dev/no-such-node", 200 * std.time.ns_per_ms);
    const took = os.sys.monotonicNs() - waited;
    try testing.expect(took >= 200 * std.time.ns_per_ms and took < 2 * std.time.ns_per_s);
    // the power controller's link, which every plan waits for, is on this machine
    start.expect("/dev/mcu-power", 3 * std.time.ns_per_s);
    try testing.expect(os.sys.exists("/dev/mcu-power"));
}

test "this machine's command line isolates the audio core, and not another" {
    var text: [os.cmdline.line_max]u8 = undefined;
    const line = os.cmdline.read(&text).?;
    const nothing: supervisor.cmdline.Missing = .{ .isolcpus = false, .nohz_full = false, .irqaffinity = false };
    try testing.expectEqual(nothing, supervisor.cmdline.check(line, 3));
    try testing.expectEqual(supervisor.cmdline.Missing{ .isolcpus = true, .nohz_full = false, .irqaffinity = false }, supervisor.cmdline.check(line, 2));
    // the step says it, and goes on
    start.checkIsolation(line, 2);
}

test "a task is found by its name, the kernel's threads among them" {
    try testing.expectEqual(@as(?u32, 2), kernel.findTask("kthreadd"));
    try testing.expectEqual(@as(?u32, null), kernel.findTask("no-such-task"));
}

test "the audio interrupt's thread is put in its class and the interrupt on the audio core; one that is not there moves nothing" {
    const audio = plan.of(.release, true).steps;
    const a = for (audio) |step| switch (step) {
        .audio_interrupt => |a| break a,
        else => {},
    } else unreachable;
    start.audioInterrupt(a);
    // read back: the interrupt's number by its name, then where the kernel will deliver it
    const Text = struct {
        var interrupts: [16384]u8 = undefined;
    };
    const n = supervisor.irq.number(kernel.readText("/proc/interrupts", &Text.interrupts), a.name).?;
    var path: [48]u8 = undefined;
    var value: [16]u8 = undefined;
    try testing.expectEqualStrings("3\n", kernel.readText(try std.fmt.bufPrintSentinel(&path, "/proc/irq/{d}/smp_affinity_list", .{n}, 0), &value));
    var name: [supervisor.irq.thread_name_max]u8 = undefined;
    const tid = kernel.findTask(supervisor.irq.threadName(&name, n, a.name).?).?;
    const policy = linux.syscall1(.sched_getscheduler, tid) & 0xff;
    try testing.expectEqual(@as(usize, 1), policy); // SCHED_FIFO

    // one of no such name moves nothing: the interrupt placed stays where it is
    start.audioInterrupt(.{ .name = "no-such-interrupt", .cpu = 2, .priority = 85 });
    try testing.expectEqualStrings("3\n", kernel.readText(try std.fmt.bufPrintSentinel(&path, "/proc/irq/{d}/smp_affinity_list", .{n}, 0), &value));
}

test "a machine whose loader's environment holds no identity: the record says why, and the interface keeps its address" {
    var before: [32]u8 = undefined;
    const address = kernel.readText("/sys/class/net/eth0/address", &before);
    const source: plan.Identity = .{ .partition = "env", .sectors = 8, .interface = "eth0", .record = "/tmp/start/identity" };
    start.applyIdentity(source);
    var record: [64]u8 = undefined;
    try testing.expectEqualStrings("missing no-environment\n", kernel.readText("/tmp/start/identity", &record));
    var after: [32]u8 = undefined;
    try testing.expectEqualStrings(address, kernel.readText("/sys/class/net/eth0/address", &after));
    // a partition this machine does not have: the same answer
    start.applyIdentity(.{ .partition = "no-such-partition", .sectors = 8, .interface = "eth0", .record = "/tmp/start/identity-none" });
    try testing.expectEqualStrings("missing no-environment\n", kernel.readText("/tmp/start/identity-none", &record));
}

test "the Ethernet interface is the one run by the first driver that runs any: a driver that runs none is passed over, and none of them finds none" {
    // the emulator's machine has the SoC's own controller, as the unit does; from here the
    // plan's word is the one found last, and any other word is itself
    start.findEthernet(&.{"fec"});
    var found: [16]u8 = undefined;
    const fec = found[0..kernel.interface(plan.ethernet).len];
    @memcpy(fec, kernel.interface(plan.ethernet));
    try testing.expect(std.mem.startsWith(u8, fec, "eth"));
    try testing.expectEqualStrings("lo", kernel.interface("lo"));
    // the first that runs one is it: a driver that runs none is passed over
    start.findEthernet(&.{ "no-such-driver", "fec" });
    try testing.expectEqualStrings(fec, kernel.interface(plan.ethernet));
    // none found: the word is passed on as it is, which is no interface's name, and the
    // link it names is not brought up, said
    start.findEthernet(&.{"no-such-driver"});
    try testing.expectEqualStrings(plan.ethernet, kernel.interface(plan.ethernet));
    start.linkUp(plan.ethernet);
}

/// Whether the kernel has the interface up: the first bit of its flags.
fn isUp(comptime interface: []const u8) !bool {
    var buf: [16]u8 = undefined;
    const text = std.mem.trimEnd(u8, kernel.readText("/sys/class/net/" ++ interface ++ "/flags", &buf), "\n");
    return try std.fmt.parseInt(u32, text[2..], 16) & 1 != 0;
}

test "the Ethernet interface is brought up, after its address is settled; one there is none of is said" {
    // down until now: the test before this gave it no address because the machine has none,
    // and the kernel refuses an address to an interface that is up
    try testing.expect(!try isUp("eth0"));
    start.linkUp("eth0");
    try testing.expect(try isUp("eth0"));
    // again changes nothing
    start.linkUp("eth0");
    try testing.expect(try isUp("eth0"));
    // one there is none of is said, and the start goes on
    start.linkUp("nosuch0");
}
