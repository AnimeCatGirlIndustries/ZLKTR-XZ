//! The deck's 9P server as a program, for a client that is a program of its own: the
//! umbrella's `tools/test desktop-deck` runs the desktop against it. Never in an image and
//! no part of a suite here; `zig build net-server` installs it, built for the host.
//!
//! It serves on the deck's port until its input ends. A line in asks what a person at the
//! deck asks: `pair` or `cancel`. A line out says what the screen would draw, when it
//! changes, and first what a client is to read:
//!
//!     device FREE BYTES HASH    the `device` record with FREE connections left, one line
//!                               for each count a client can meet; HASH is XxHash64, seed 0
//!     serving UID PORT
//!     code DIGITS               said again when the tries left change
//!     ended HOW [UID]
const std = @import("std");
const os = @import("os");
const deck = @import("deck");
const net_running = @import("net_running.zig");

const linux = std.os.linux;
const config = deck.config.net;
const Pairing = net_running.Pairing;

var running: net_running.Running = .{};

pub fn main() !void {
    for (0..config.connections) |free| {
        var buffer: [config.device_bytes]u8 = undefined;
        const bytes = try record(@intCast(free)).encode(&buffer);
        say("device {d} {d} {x:0>16}\n", .{ free, bytes.len, std.hash.XxHash64.hash(0, bytes) });
    }
    try running.start(null);
    defer running.stop();
    say("serving {s} {d}\n", .{ &net_running.deck_uid.text(), config.port });

    var generation: ?u32 = null;
    var line: [16]u8 = undefined;
    var len: usize = 0;
    while (true) {
        var view: Pairing = undefined;
        if (running.shared.pairing.read(&view)) |now| if (now != generation) {
            generation = now;
            tell(view);
        };
        if (!os.sys.poll(0, linux.POLL.IN | linux.POLL.HUP, 10)) continue;
        const got = switch (os.sys.read(0, line[len..])) {
            .bytes => |bytes| bytes.len,
            .err => |e| std.debug.panic("the input cannot be read: {t}", .{e}),
        };
        if (got == 0) return;
        len += got;
        while (std.mem.indexOfScalar(u8, line[0..len], '\n')) |end| {
            const asked = std.meta.stringToEnum(std.meta.Tag(deck.net.Request), line[0..end]) orelse return error.NoSuchLine;
            try running.ask(switch (asked) {
                .pair => .pair,
                .cancel => .cancel,
            });
            std.mem.copyForwards(u8, &line, line[end + 1 .. len]);
            len -= end + 1;
        }
        if (len == line.len) return error.NoSuchLine;
    }
}

/// The record a client is to read, written here from net.md and not asked of the server.
fn record(free: u8) deck.core.model.device.Device {
    return .{
        .uid = net_running.deck_uid,
        .kind = .xdj_xz,
        .name = config.name,
        .program = net_running.program,
        .tree_version = 0,
        .schema_version = 0,
        .batch_rows = 0,
        .changes_rows = 0,
        .write_ahead_ms = 0,
        .connections_free = free,
    };
}

fn tell(view: Pairing) void {
    if (view.code) |code| return say("code {s}\n", .{&net_running.typed(code)});
    const ended = view.ended orelse return;
    if (view.paired) |uid| say("ended {t} {s}\n", .{ ended, &uid.text() }) else say("ended {t}\n", .{ended});
}

fn say(comptime form: []const u8, values: anytype) void {
    var buffer: [128]u8 = undefined;
    const text = std.fmt.bufPrint(&buffer, form, values) catch unreachable;
    // a pipe takes a line this short whole; with nobody left to read, SIGPIPE ends the program
    _ = os.sys.write(1, text);
}
