//! The charting probe's run: every link opened as the deck program opens it, every record
//! of each said as a line (chart.zig), until it is told to stop. A line read from its
//! input is a mark: what the operator is about to do at the controls, said into the log
//! with its time, so that a log says of itself which lines are which control.
//! A line that begins with a light's word (lights.zig) also sets the power controller's
//! lights, so that one sitting charts a light and the key under it.
//!
//! It ends when its input ends or it is sent TERM or INT, and then says what it counted.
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

const stops = [_]linux.SIG{ .TERM, .INT };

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
        const opened = link.open();
        // the charting run sends the mixer its frame from the open, as the program did
        // before its start was the machine's: a reply is asked for
        if (opened and of.id == .mixer) _ = link.write(&deck.links.mixer_frame.of(.{}));
        out.say(said.note(&buf, of.id, os.sys.monotonicNs(), if (opened) "open" else "not open"));
        if (opened) poll(&io, link.node.?, @backingInt(of.id)) catch return out.print("links-chart: the ring is full\n", .{});
    }
    defer for (&all) |*link| link.close();
    poll(&io, in, input_tag) catch return;
    poll(&io, told, signal_tag) catch return;

    // the power controller's lights as the input's lines set them: dark until one does
    var lit = lights.rest;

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
                        switch (lights.apply(&lit, typed[0..typed_len])) {
                            .mark => {},
                            .bad => out.print("links-chart: that light's numbers are not understood; nothing set\n", .{}),
                            .set => {
                                const e = all[@backingInt(links.Id.power)].powerSet(&lit);
                                if (e != .SUCCESS) out.print("links-chart: the lights were not set ({t})\n", .{e});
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
                            .frame => |frame| out.say(said.reply(&buf, id, frame)),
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

    for (&all, links.table) |*link, of| {
        const l = @backingInt(of.id);
        out.print("links-chart: {s}: {d} replies, {d} of them changed, {d} lost, {d} failed their check, {d} reads not a record\n", .{ of.label, link.reader.frames, said.changed[l], link.reader.lost, said.bad_check[l], link.reader.malformed });
    }
}

fn poll(io: *linux.IoUring, fd: i32, tag: u64) !void {
    const sqe = try io.get_sqe();
    sqe.prep_poll_add(fd, linux.POLL.IN);
    sqe.user_data = tag;
}
