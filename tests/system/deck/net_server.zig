//! The deck's 9P server as a program, and the deck as a client of the desktop that paired
//! with it: for a desktop that is a program of its own. The umbrella's `tools/test
//! desktop-deck` runs the two against each other. Never in an image and no part of a suite
//! here; `zig build net-server` installs it, built for the host.
//!
//! It serves on the deck's port until its input ends. A line in asks what a person at the
//! deck asks, `pair` or `cancel`, or has the deck read from the desktop, by its own `Files`
//! in the disk thread's shape. PATH is the rest of the line, from the desktop's root:
//!
//!     desktop PORT              the desktop paired last reached at 127.0.0.1:PORT by its key,
//!                               a session before it let go. Asked after `ended paired`,
//!                               with no code shown
//!     list PATH
//!     open PATH                 the file held open, one held before it closed. At most
//!                               1 GiB, for which memory is taken
//!     read COUNT                its next COUNT bytes, or as many as are left
//!
//! A line out says what the screen would draw, when it changes; what came of a line in; and
//! first what a client is to read:
//!
//!     device FREE BYTES HASH    the `device` record with FREE connections left, one line
//!                               for each count a client can meet; HASH is XxHash64, seed 0
//!     serving UID PORT
//!     code DIGITS               said again when the tries left change
//!     ended HOW [UID]
//!     reached UID
//!     entry dir|BYTES NAME      each, in the order the desktop gives them, a name as it
//!                               is, a line's end in it too; then
//!     listed COUNT PATH
//!     opened BYTES VERSION PATH
//!     read AT SHA256            how far the file is read, and the hash of all of it to there
//!     form FRAMES SHA256        after the read that ends a file in the page form, by core's
//!                               check of one: its frames, and the hash of its audio alone
//!     failed WORD LINE          the line asked, and why not: the file layer's fault, how the
//!                               session's opening ended, or `not_paired`, `unreachable`,
//!                               `not_reached`, `not_open`, `too_large`, or `malformed`
//!                               for a listing that is none; for a line that is none of
//!                               these `no_such_line`, `not_a_number`, or `too_long` with
//!                               its beginning
//!
//! A line in is answered before the next is read, and nothing asked of the desktop has a
//! deadline: whoever runs this bounds it.
const std = @import("std");
const os = @import("os");
const deck = @import("deck");
const net_running = @import("net_running.zig");
const peer_session = @import("peer_session.zig");

const linux = std.os.linux;
const config = deck.config.net;
const core = deck.core;
const Pairing = net_running.Pairing;
const Sha256 = std.crypto.hash.sha2.Sha256;
const disk_io = deck.disk.io;
const path_bytes = core.constants.files.path_bytes;

const Asked = enum { none, pair, cancel, desktop, list, open, read };

var running: net_running.Running = .{};
/// The desktop that paired last.
var paired: ?core.ids.Uid = null;

pub fn main() !void {
    for (0..config.connections) |free| {
        var buffer: [config.device_bytes]u8 = undefined;
        const bytes = try record(@intCast(free)).encode(&buffer);
        say("device {d} {d} {x:0>16}\n", .{ free, bytes.len, std.hash.XxHash64.hash(0, bytes) });
    }
    try running.start(null);
    defer running.stop();
    try reading.session.init(&reading.link, disk_io.peer);
    defer reading.session.deinit();
    defer reading.letGo();
    say("serving {s} {d}\n", .{ &net_running.deck_uid.text(), config.port });

    var generation: ?u32 = null;
    var line: ["desktop ".len + path_bytes + 1]u8 = undefined;
    var len: usize = 0;
    // the rest of a line too long is passed over
    var passing = false;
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
            line[end] = 0;
            if (!passing) try take(line[0..end :0]);
            passing = false;
            std.mem.copyForwards(u8, &line, line[end + 1 .. len]);
            len -= end + 1;
        }
        if (len == line.len) {
            if (!passing) say("failed too_long {s}\n", .{&line});
            passing = true;
            len = 0;
        }
    }
}

fn take(line: [:0]const u8) !void {
    const space = std.mem.indexOfScalar(u8, line, ' ') orelse line.len;
    const rest = line[@min(space + 1, line.len)..];
    const why: ?[]const u8 = switch (std.meta.stringToEnum(Asked, line[0..space]) orelse .none) {
        .none => "no_such_line",
        .pair => return running.ask(.pair),
        .cancel => return running.ask(.cancel),
        .desktop => if (std.fmt.parseInt(u16, rest, 10)) |port| try reading.reach(port) else |_| "not_a_number",
        .list => try reading.list(rest),
        .open => try reading.open(rest),
        .read => if (std.fmt.parseInt(usize, rest, 10)) |count| try reading.read(count) else |_| "not_a_number",
    };
    if (why) |word| say("failed {s} {s}\n", .{ word, line });
}

/// The deck's side of a session with the desktop. Each call says what came of it, or gives
/// the word for why nothing did. Placed once: the session is large.
var reading: Reading = .{};

const Reading = struct {
    session: peer_session.Session(disk_io.Files, .browser) = undefined,
    link: disk_io.Files.Link = .{},
    reached: bool = false,
    held: ?Held = null,

    /// The file open, and what is read of it.
    const Held = struct {
        file: deck.files.File,
        version: u32,
        bytes: []u8,
        at: usize = 0,

        /// As core's reading of a file asks for its bytes.
        pub fn readAt(self: *const Held, offset: u64, into: []u8) error{ReadFailed}!usize {
            const from = self.bytes[@intCast(@min(offset, self.bytes.len))..];
            const n = @min(from.len, into.len);
            @memcpy(into[0..n], from[0..n]);
            return n;
        }
    };

    /// The longest file held: memory for all of it is taken at its open.
    const held_most = 1 << 30;

    var entries: [config.msize]u8 = undefined;
    var room: core.audio.form_file.Room = undefined;

    fn letGo(self: *Reading) void {
        self.closeHeld();
        if (self.reached) self.session.detach();
        self.reached = false;
    }

    fn reach(self: *Reading, port: u16) !?[]const u8 {
        self.letGo();
        const key = running.keyFor(paired orelse return "not_paired") orelse return "not_paired";
        const fd = switch (os.net.stream()) {
            .fd => |fd| fd,
            .failed => return error.NoSocket,
        };
        const address = os.net.endpoint(.{ 127, 0, 0, 1 }, port);
        _ = try self.session.io.connect(0, fd, @ptrCast(&address), @sizeOf(linux.sockaddr.in));
        var cqe: [1]linux.io_uring_cqe = undefined;
        while (try os.uring.wait(&self.session.io, &cqe) == 0) {}
        if (cqe[0].res < 0) {
            os.sys.close(fd);
            return "unreachable";
        }
        var random: core.ninep.pairing.Random = undefined;
        if (linux.getrandom(&random, random.len, 0) != random.len) return error.NoRandom;
        self.session.attach(fd, net_running.deck_uid, &key, random, config.msize);
        self.reached = true;
        switch (try self.session.told()) {
            .opened => |opened| say("reached {s}\n", .{&opened.server.text()}),
            .ended => |ended| {
                self.letGo();
                return switch (ended.why) {
                    .session => |end| @tagName(end),
                    .opening => |failed| switch (failed) {
                        .ended => |end| @tagName(end),
                        .refused => |refusal| if (refusal) |r| @tagName(r) else "refused",
                        else => @tagName(failed),
                    },
                };
            },
        }
        return null;
    }

    fn list(self: *Reading, path: [:0]const u8) !?[]const u8 {
        if (!self.reached) return "not_reached";
        const folder = switch (try self.session.do(.{ .open = .{ .volume = disk_io.peer, .path = path, .access = .directory } })) {
            .opened => |opened| opened.file,
            .failed => |fault| return @tagName(fault),
            else => unreachable,
        };
        defer self.close(folder);
        var count: usize = 0;
        while (true) switch (try self.session.do(.{ .list = .{ .file = folder, .into = &entries } })) {
            .listed => |n| {
                if (n == 0) break;
                var at: usize = 0;
                while (core.listing.next(entries[0..n], &at) catch return "malformed") |entry| : (count += 1) {
                    if (entry.name.len > core.constants.files.name_bytes) return "malformed";
                    if (entry.directory) say("entry dir {s}\n", .{entry.name}) else say("entry {d} {s}\n", .{ entry.bytes, entry.name });
                }
            },
            .failed => |fault| return @tagName(fault),
            else => unreachable,
        };
        say("listed {d} {s}\n", .{ count, path });
        return null;
    }

    fn open(self: *Reading, path: [:0]const u8) !?[]const u8 {
        if (!self.reached) return "not_reached";
        self.closeHeld();
        const opened = switch (try self.session.do(.{ .open = .{ .volume = disk_io.peer, .path = path, .access = .read } })) {
            .opened => |opened| opened,
            .failed => |fault| return @tagName(fault),
            else => unreachable,
        };
        // the length is the desktop's word: a bound first, since a safe build writes to all of
        // what it allocates
        const room_for = if (opened.bytes > held_most) null else std.heap.page_allocator.alloc(u8, @intCast(opened.bytes)) catch null;
        const bytes = room_for orelse {
            self.close(opened.file);
            return "too_large";
        };
        self.held = .{ .file = opened.file, .version = opened.version, .bytes = bytes };
        say("opened {d} {d} {s}\n", .{ opened.bytes, opened.version, path });
        return null;
    }

    /// The bytes asked a read at a time, each as long as the loader's.
    fn read(self: *Reading, count: usize) !?[]const u8 {
        const held = if (self.held) |*held| held else return "not_open";
        const end = held.at + @min(count, held.bytes.len - held.at);
        while (held.at < end) {
            const into = held.bytes[held.at..end];
            switch (try self.session.do(.{ .read = .{ .file = held.file, .offset = held.at, .into = into[0..@min(into.len, deck.config.load.read_bytes)] } })) {
                // the file ends before the length its open gave
                .read => |n| if (n == 0) break else {
                    held.at += n;
                },
                .failed => |fault| return @tagName(fault),
                else => unreachable,
            }
        }
        say("read {d} {x}\n", .{ held.at, &hash(held.bytes[0..held.at]) });
        if (held.at != held.bytes.len) return null;
        switch (try core.audio.form_file.planOf(held, held.bytes.len, held.version, &room)) {
            .in_form => |mark| say("form {d} {x}\n", .{ mark.frames, &hash(held.bytes[mark.audio_offset..][0..@intCast(mark.audioBytes())]) }),
            .convert, .as_it_is => {},
        }
        return null;
    }

    fn closeHeld(self: *Reading) void {
        const held = self.held orelse return;
        self.close(held.file);
        std.heap.page_allocator.free(held.bytes);
        self.held = null;
    }

    /// A file let go, whether or not its desktop is still there to be told.
    fn close(self: *Reading, file: deck.files.File) void {
        _ = self.session.do(.{ .close = file }) catch {};
    }
};

fn hash(bytes: []const u8) [Sha256.digest_length]u8 {
    var digest: [Sha256.digest_length]u8 = undefined;
    Sha256.hash(bytes, &digest, .{});
    return digest;
}

/// The record a client is to read, written here from net.md and not asked of the server.
fn record(free: u8) core.model.device.Device {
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
    if (view.paired) |uid| {
        paired = uid;
        say("ended {t} {s}\n", .{ ended, &uid.text() });
    } else say("ended {t}\n", .{ended});
}

fn say(comptime form: []const u8, values: anytype) void {
    // the longest says a line asked again, or a path, after a few words
    var buffer: [path_bytes + 128]u8 = undefined;
    var left: []const u8 = std.fmt.bufPrint(&buffer, form, values) catch unreachable;
    while (left.len != 0) switch (os.sys.write(1, left)) {
        .wrote => |n| left = left[n..],
        // reached with nobody left to read only as a container's first process, which SIGPIPE
        // does not end: the line is lost, and the input's end ends the program
        .err => return,
    };
}
