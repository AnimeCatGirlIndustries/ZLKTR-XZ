//! The charting probe (src/probes/links-chart/) run whole on the machine, as it is run at a
//! sitting: its links opened, its marks typed, a control moved at a link's far end, and its
//! lines read. It runs after the links' own cases here, on links they have closed.
const std = @import("std");
const os = @import("os");
const board = @import("board");
const far = @import("far");
const probe = @import("links_chart").probe;

const linux = std.os.linux;
const testing = std.testing;
const links = board.links;
const lights = @import("links_chart").lights;

/// A reply of `id`: zeros but what `set` writes, with its check.
fn replyOf(comptime id: links.Id, set: []const struct { usize, u8 }) [links.of(id).read]u8 {
    var frame: [links.of(id).read]u8 = @splat(0);
    for (set) |s| frame[s[0]] = s[1];
    links.stamp(&frame);
    return frame;
}

/// A pipe: what is written to the second end is read from the first, neither end waiting:
/// the probe's lines are read as they come, never filling it.
fn pipe() ![2]i32 {
    var ends: [2]i32 = undefined;
    if (os.sys.failed(linux.pipe2(&ends, .{ .CLOEXEC = true, .NONBLOCK = true }))) return error.TestUnexpectedResult;
    return ends;
}

/// The probe's lines as far as they have come.
const Said = struct {
    fd: i32,
    text: [32 * 1024]u8 = undefined,
    len: usize = 0,

    fn take(self: *Said) void {
        while (self.len < self.text.len) switch (os.sys.read(self.fd, self.text[self.len..])) {
            .bytes => |got| if (got.len == 0) return else {
                self.len += got.len;
            },
            .err => return,
        };
    }

    fn sofar(self: *const Said) []const u8 {
        return self.text[0..self.len];
    }

    /// Until a line of the probe's after byte `from` is a reply of `label` that `says`: where
    /// it starts. Each step waits so for what it did to be said, never for a time.
    fn awaitReply(self: *Said, from: usize, label: []const u8, comptime says: fn ([]const u8) bool) !usize {
        const limit = os.sys.monotonicNs() + 15 * std.time.ns_per_s;
        var head: [24]u8 = undefined;
        const name = try std.fmt.bufPrint(&head, " {s} reply ", .{label});
        while (true) {
            self.take();
            var at = from;
            while (std.mem.indexOfPos(u8, self.sofar(), at, name)) |found| {
                const end = std.mem.indexOfScalarPos(u8, self.sofar(), found, '\n') orelse break;
                if (says(self.sofar()[found..end])) return found;
                at = end;
            }
            if (os.sys.monotonicNs() > limit) {
                std.debug.print("the probe never said the {s} reply awaited after byte {d}:\n{s}\n", .{ label, from, self.sofar() });
                return error.TestUnexpectedResult;
            }
            far.sleepMs(5);
        }
    }

    /// Until `needle` is said after byte `from`: where it is.
    fn await(self: *Said, from: usize, needle: []const u8) !usize {
        const limit = os.sys.monotonicNs() + 15 * std.time.ns_per_s;
        while (true) {
            self.take();
            if (std.mem.indexOfPos(u8, self.sofar(), from, needle)) |at| return at;
            if (os.sys.monotonicNs() > limit) return after(self.sofar(), from, needle);
            far.sleepMs(5);
        }
    }
};

/// The power controller's reply with the left slider at 0x1f 0xdc taken: whole as the link's
/// first, or those two bytes changed to it.
fn sliderAt1fdc(line: []const u8) bool {
    return std.mem.indexOf(u8, line, "00001fdc") != null or (std.mem.indexOf(u8, line, " 2:") != null and std.mem.indexOf(u8, line, ">1f") != null and std.mem.indexOf(u8, line, ">dc") != null);
}

/// The left jog's reply with its byte 10 at 0x01 taken: whole as the link's first, or that
/// byte changed to it.
fn jogAt01(line: []const u8) bool {
    if (std.mem.indexOf(u8, line, " whole ")) |w| {
        const hex = line[w + " whole ".len ..];
        return hex.len >= 22 and std.mem.eql(u8, hex[20..22], "01");
    }
    return std.mem.indexOf(u8, line, " 10:") != null and std.mem.indexOf(u8, line, ">01") != null;
}

/// Where `needle` is in `text` at or after `from`, or the test fails saying what was sought.
fn after(text: []const u8, from: usize, needle: []const u8) !usize {
    return std.mem.indexOfPos(u8, text, from, needle) orelse {
        std.debug.print("the probe's lines do not hold \"{s}\" after byte {d}:\n{s}\n", .{ needle, from, text });
        return error.TestUnexpectedResult;
    };
}

test "the charting probe: a slider moved at the power controller's far end and a reply of the left jog's are each a line naming the bytes that changed, after the mark typed before it" {
    const input = try pipe();
    const output = try pipe();
    const run = try std.Thread.spawn(.{}, probe.run, .{ input[0], output[1] });
    var probe_said: Said = .{ .fd = output[0] };

    // the probe opens the links. The power controller is made to stand at a reply with its
    // left TEMPO slider's two bytes at 0x1f 0xdc, the switch on; the left jog is sent a reply
    // with its byte 10 at 0x01; each taken before anything is moved
    const opened = @max(try probe_said.await(0, " erp open\n"), try probe_said.await(0, " jog-l open\n"));
    far.reply(.erp, &replyOf(.erp, &.{ .{ 2, 0x1f }, .{ 3, 0xdc }, .{ links.power_switch_byte, 1 }, .{ 28, 0x01 } }));
    far.reply(.jog_l, &replyOf(.jog_l, &.{.{ 10, 0x01 }}));
    _ = try probe_said.awaitReply(opened, "erp", sliderAt1fdc);
    _ = try probe_said.awaitReply(opened, "jog-l", jogAt01);

    // the operator says what is about to be moved, and moves it, once the mark is said: the
    // slider to 0x20 0x00
    _ = os.sys.write(input[1], "the left TEMPO slider, up\n");
    const slider_marked = try probe_said.await(0, " mark the left TEMPO slider, up\n");
    far.reply(.erp, &replyOf(.erp, &.{ .{ 2, 0x20 }, .{ 3, 0x00 }, .{ links.power_switch_byte, 1 }, .{ 28, 0x01 } }));
    const slider_moved = try probe_said.await(slider_marked, " 2:1f>20 3:dc>00\n");
    // then the left jog: its byte 10 to 0x40
    _ = os.sys.write(input[1], "the left jog, turned\n");
    const jog_marked = try probe_said.await(slider_moved, " mark the left jog, turned\n");
    far.reply(.jog_l, &replyOf(.jog_l, &.{.{ 10, 0x40 }}));
    _ = try probe_said.await(jog_marked, " 10:01>40\n");

    // the input ends: the probe says what it counted and returns
    os.sys.close(input[1]);
    run.join();
    os.sys.close(output[1]);
    os.sys.close(input[0]);
    defer os.sys.close(output[0]);
    probe_said.take();
    const said = probe_said.sofar();

    // every link was opened, the two asked of among them
    _ = try after(said, 0, " erp open\n");
    _ = try after(said, 0, " jog-l open\n");
    // the slider's mark, then the power controller's reply with exactly its two bytes changed
    const slider = try after(said, 0, " mark the left TEMPO slider, up\n");
    const moved = try after(said, slider, " 2:1f>20 3:dc>00\n");
    try testing.expect(std.mem.lastIndexOf(u8, said[0..moved], " erp reply ").? > slider);
    // the jog's mark, then the left jog's reply with its one byte changed
    const jog = try after(said, moved, " mark the left jog, turned\n");
    const turned = try after(said, jog, " 10:01>40\n");
    try testing.expect(std.mem.lastIndexOf(u8, said[0..turned], " jog-l reply ").? > jog);
    // and the counts at its end, a line a link
    for (links.table) |link| {
        var want: [48]u8 = undefined;
        _ = try after(said, turned, try std.fmt.bufPrint(&want, "links-chart: {s}: ", .{link.label}));
    }
}

/// The power controller's frame as the driver makes it of these lights and the REC light:
/// with its own level for them, the mute's release not asked, and its check.
fn erpFrame(state: *const lights.State) [links.of(.erp).write]u8 {
    var frame: [links.of(.erp).write]u8 = @splat(0);
    frame[0..52].* = state.lights[0];
    frame[52..104].* = state.lights[1];
    frame[104] = state.standby_light;
    frame[105] = 0x80;
    links.stamp(&frame);
    return frame;
}

/// The transfers the link driver has made on a link.
fn transfers(id: links.Id) !u64 {
    var path: [64]u8 = undefined;
    var buf: [256]u8 = undefined;
    const text = switch (os.sys.readFile(try std.fmt.bufPrintSentinel(&path, "/sys/class/misc/mcu-{s}/stats", .{links.of(id).label}, 0), &buf)) {
        .whole => |whole| whole,
        .too_long, .err => return error.NoStats,
    };
    var words = std.mem.tokenizeScalar(u8, text, ' ');
    if (!std.mem.eql(u8, words.next() orelse "", "transfers")) return error.NoStats;
    return std.fmt.parseInt(u64, words.next() orelse "", 10);
}

/// A reply of `id` with this in its byte 2: the power controller's with its switch on.
fn heldReply(comptime id: links.Id, value: u8) [links.of(id).read]u8 {
    if (id != .erp) return replyOf(id, &.{.{ 2, value }});
    return replyOf(id, &.{ .{ 2, value }, .{ links.power_switch_byte, 1 }, .{ 28, 0x01 } });
}

test "the charting probe's confirmation: each step is what the link is sent, the erp controller's lights, a jog's and the mixer's" {
    const input = try pipe();
    const output = try pipe();
    const run = try std.Thread.spawn(.{}, probe.run, .{ input[0], output[1] });
    var said: Said = .{ .fd = output[0] };
    const opened = @max(try said.await(0, " erp open\n"), @max(try said.await(0, " jog-l open\n"), try said.await(0, " mixer open\n")));

    // each link has given a reply, and so been sent the frame it is written at the open
    var at = opened;
    inline for (.{ links.Id.erp, .jog_l, .mixer }) |id| {
        far.reply(id, &heldReply(id, 0x70));
        var name: [24]u8 = undefined;
        _ = try said.await(opened, try std.fmt.bufPrint(&name, " {s} reply ", .{links.of(id).label}));
    }

    // the same lines through the same confirmation here say what each link is to be sent:
    // a deck's colours and the step after it, the REC light, a jog's key light and the
    // next, the mixer's
    var held: lights.Held = .{};
    const typed = [_]struct { line: []const u8, link: links.Id }{
        .{ .line = ":confirm", .link = .erp },    .{ .line = "as stated", .link = .erp },
        .{ .line = ":step 13", .link = .erp },    .{ .line = ":step 14", .link = .jog_l },
        .{ .line = "as stated", .link = .jog_l }, .{ .line = ":step 26", .link = .mixer },
    };
    for (typed) |one| {
        _ = os.sys.write(input[1], one.line);
        _ = os.sys.write(input[1], "\n");
        _ = held.apply(one.line);
        var buf: [lights.say_max]u8 = undefined;
        at = try said.await(at, held.walk.?.say(&buf));
        switch (one.link) {
            inline .erp, .jog_l, .mixer => |id| {
                // the step is set by the time it is said: of two more transfers the second
                // began after that, and carried it. A gated link's are made by its replies
                const before = try transfers(id);
                for (0..2) |_| far.reply(id, &heldReply(id, 0x70));
                const limit = os.sys.monotonicNs() + 15 * std.time.ns_per_s;
                while (try transfers(id) < before + 2) {
                    if (os.sys.monotonicNs() > limit) return error.NoTransfer;
                    far.sleepMs(1);
                }
                switch (id) {
                    .erp => far.sent(id, &erpFrame(&held.erp)),
                    .jog_l => far.sent(id, &held.jogs[0].frame(.left)),
                    else => far.sent(id, &lights.mixerFrame(held.mixer)),
                }
            },
            else => unreachable,
        }
    }

    os.sys.close(input[1]);
    run.join();
    os.sys.close(output[1]);
    os.sys.close(input[0]);
    defer os.sys.close(output[0]);
    said.take();
    try testing.expectEqual(null, std.mem.indexOf(u8, said.sofar(), "not set"));
}
