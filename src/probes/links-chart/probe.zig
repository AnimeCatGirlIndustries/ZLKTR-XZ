//! The charting probe's run: every link opened as the deck program opens it, every record
//! of each said as a line (chart.zig), until it is told to stop. A line read from its
//! input is a mark: what the operator is about to do at the controls, said into the log
//! with its time, so that a log says of itself which lines are which control.
//! A line that begins with a colon (lights.zig) also sets the erp controller's lights or
//! the jogs' and the mixer's, as the firmware analysis states them, so that one sitting
//! confirms each light and the key under it. While the confirmation is on the replies are
//! taken and not said, so that the step's line stays in sight. The lights and levels are at
//! rest again when it ends.
//!
//! It ends when its input ends or it is sent TERM, INT or HUP, or its output goes, and then says what it counted.
//! One wait, in a ring: the links' nodes, its input, its signals. It is run with the deck
//! program not running: a link's node takes one reader.
const std = @import("std");
const os = @import("os");
const board = @import("board");
const deck = @import("deck");
const chart = @import("chart.zig");
const lights = @import("lights.zig");

const linux = std.os.linux;
const links = board.links;
const Link = deck.links.Link;

/// Records taken from one link at one wake: the rest wait for the next, so that one busy
/// link does not keep the others from being read.
const records_a_wake = 32;

/// What is polled: each link by its place, then the input, then the signals.
const input_tag = links.count;
const signal_tag = links.count + 1;
const ring_entries = 16;

/// PIPE among them, which a write to an output that has gone sends: the levels are put back
/// before the end.
const stops = [_]linux.SIG{ .TERM, .INT, .HUP, .PIPE };

const Out = struct {
    fd: i32,

    fn say(self: Out, line: []const u8) void {
        var left = line;
        while (left.len != 0) {
            switch (os.sys.write(self.fd, left)) {
                .wrote => |n| left = left[n..],
                .err => return,
            }
        }
    }

    fn print(self: Out, comptime format: []const u8, args: anytype) void {
        var buf: [256]u8 = undefined;
        self.say(std.fmt.bufPrint(&buf, format, args) catch return);
    }
};

/// Run until the input at `in` ends or a signal says stop, saying every line to `out`.
pub fn run(in: i32, out_fd: i32) void {
    const out: Out = .{ .fd = out_fd };
    const told = os.signals.open(&stops) catch |e| return out.print("links-chart: the signals cannot be read from a descriptor ({t})\n", .{e});
    defer os.sys.close(told);
    var io = linux.IoUring.init(ring_entries, 0) catch |e| return out.print("links-chart: io_uring cannot be set up ({t})\n", .{e});
    defer io.deinit();

    var said: chart.Chart = .{ .origin_ns = os.sys.monotonicNs() };
    var buf: [chart.line_max]u8 = undefined;
    var all: [links.count]Link = undefined;
    for (&all, links.table) |*link, of| {
        link.* = .init(of.id, .read_write);
        const opened = openWithin(link);
        // the mixer is sent its frame from the open, so that a reply is asked for, and the
        // jogs theirs, so that nothing a program left on them is taken for a step's
        if (opened) switch (of.id) {
            .mixer => _ = link.write(&lights.mixerFrame(lights.mixer_rest)),
            .jog_l => _ = link.write(&(lights.Jog{}).frame(.left)),
            .jog_r => _ = link.write(&(lights.Jog{}).frame(.right)),
            .erp => {},
        };
        out.say(said.note(&buf, of.id, os.sys.monotonicNs(), if (opened) "open" else "not open"));
        if (opened) poll(&io, link.node.?, @backingInt(of.id)) catch return out.print("links-chart: the ring is full\n", .{});
    }
    defer for (&all) |*link| link.close();
    poll(&io, in, input_tag) catch return;
    poll(&io, told, signal_tag) catch return;

    // the lights and levels as the input's lines set them: at rest until one does
    var held: lights.Held = .{};

    // a line of the input, as far as it has come
    var typed: [200]u8 = undefined;
    var typed_len: usize = 0;

    running: while (true) {
        var cqes: [ring_entries]linux.io_uring_cqe = undefined;
        const n = os.uring.wait(&io, &cqes) catch |e| {
            out.print("links-chart: the wait failed ({t})\n", .{e});
            break :running;
        };
        for (cqes[0..n]) |cqe| {
            if (cqe.user_data == signal_tag) {
                if (os.signals.next(told) != null) break :running;
                poll(&io, told, signal_tag) catch break :running;
            } else if (cqe.user_data == input_tag) {
                var got: [128]u8 = undefined;
                const bytes = switch (os.sys.read(in, &got)) {
                    // a read that gives nothing is the input's end: the operator is done
                    .bytes => |b| if (b.len == 0) break :running else b,
                    .err => |e| if (e == .AGAIN or e == .INTR) got[0..0] else break :running,
                };
                for (bytes) |c| {
                    if (c == '\n') {
                        out.say(said.mark(&buf, os.sys.monotonicNs(), typed[0..typed_len]));
                        const before = held;
                        switch (held.apply(typed[0..typed_len])) {
                            .mark => {},
                            .bad => out.print("links-chart: that is no command of the lights; nothing set\n", .{}),
                            .set => {
                                light(out, &all, &before, &held);
                                var step: [lights.say_max]u8 = undefined;
                                if (held.walk) |walk| out.say(walk.say(&step)) else if (before.walk != null) out.print("links-chart: the confirmation has ended\n", .{});
                            },
                        }
                        typed_len = 0;
                    } else if (typed_len < typed.len) {
                        typed[typed_len] = c;
                        typed_len += 1;
                    }
                }
                poll(&io, in, input_tag) catch break :running;
            } else {
                const link = &all[@intCast(cqe.user_data)];
                const id = link.reader.link;
                var taken: u32 = 0;
                while (taken < records_a_wake) : (taken += 1) {
                    switch (link.next()) {
                        .record => |r| switch (r) {
                            .frame => |frame| {
                                const line = said.reply(&buf, id, frame);
                                if (held.walk == null) out.say(line);
                            },
                            .state => |s| out.say(said.state(&buf, id, s.t_ns, s.now)),
                        },
                        .skipped => {},
                        .nothing => break,
                        .gone => {
                            out.say(said.note(&buf, id, os.sys.monotonicNs(), "gone"));
                            break;
                        },
                    }
                }
                // a node that has gone is closed by its link, and is not waited on again
                if (link.node) |node| poll(&io, node, cqe.user_data) catch break :running;
            }
        }
    }

    if (!std.meta.eql(held, .{})) light(out, &all, &held, &.{});
    for (&all, links.table) |*link, of| {
        const l = @backingInt(of.id);
        out.print("links-chart: {s}: {d} replies, {d} of them changed, {d} lost, {d} failed their check, {d} reads not a record\n", .{ of.label, link.reader.frames, said.changed[l], link.reader.lost, said.bad_check[l], link.reader.malformed });
    }
}

/// The lights and levels set as `held` has them: the power controller's, and the jog's and
/// the mixer's that are not as `before`.
fn light(out: Out, all: *[links.count]Link, before: *const lights.Held, held: *const lights.Held) void {
    const e = all[@backingInt(links.Id.erp)].erpSet(&held.erp);
    if (e != .SUCCESS) out.print("links-chart: the lights were not set ({t})\n", .{e});
    for ([_]links.Id{ .jog_l, .jog_r }, [_]board.Deck{ .left, .right }, before.jogs, held.jogs) |id, side, was, now| {
        if (!std.meta.eql(was, now)) level(out, &all[@backingInt(id)], &now.frame(side));
    }
    if (before.mixer != held.mixer) level(out, &all[@backingInt(links.Id.mixer)], &lights.mixerFrame(held.mixer));
}

/// How long a link that does not open is tried again: a probe that has just ended holds its
/// nodes a moment longer, by the polls of its ring, which the kernel lets go after it.
const open_within_ms = 1000;

fn openWithin(link: *Link) bool {
    const limit = os.sys.monotonicNs() + open_within_ms * std.time.ns_per_ms;
    while (!link.open()) {
        if (os.sys.monotonicNs() > limit) return false;
        aMoment();
    }
    return true;
}

fn aMoment() void {
    const moment: linux.timespec = .{ .sec = 0, .nsec = std.time.ns_per_ms };
    _ = linux.nanosleep(&moment, null);
}

/// How long a frame may wait for the one written before it to go out: some transfers of the
/// slowest link.
const write_within_ms = 500;

/// One frame written, once the one before it has gone out; said when it was not taken.
fn level(out: Out, link: *Link, frame: []const u8) void {
    const limit = os.sys.monotonicNs() + write_within_ms * std.time.ns_per_ms;
    while (true) switch (link.write(frame)) {
        .wrote => return,
        .busy => {
            if (os.sys.monotonicNs() > limit) return out.print("links-chart: {s}: the level was not set (the frame before it never went out)\n", .{links.of(link.reader.link).label});
            aMoment();
        },
        .failed => |e| return out.print("links-chart: {s}: the level was not set ({t})\n", .{ links.of(link.reader.link).label, e }),
    };
}

fn poll(io: *linux.IoUring, fd: i32, tag: u64) !void {
    const sqe = try io.get_sqe();
    sqe.prep_poll_add(fd, linux.POLL.IN);
    sqe.user_data = tag;
}
