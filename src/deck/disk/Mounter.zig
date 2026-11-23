//! The disk thread's helper: the thread that makes the calls the kernel gives a ring no
//! request for. A drive mounted, a drive unmounted, what a program before this one left
//! mounted taken away, and a name read from a drive's root directory. Each waits in the caller, and on a failing stick for as long as the
//! kernel's own error handling takes; made here, they hold up nothing but the next of
//! their kind: never a read, a request or the stop (docs/components/deck/notes/
//! files-plan.md, What the kernel gives no completion for).
//!
//! It is asked through a ring and answers through another; whoever asks is woken by a
//! counter its own ring waits on (`answered`), and never waits here. One asker.
//!
//! A drive is mounted under the sticks' directory (`board.usb.sticks_dir`), in a directory
//! named for its socket, where the supervisor and the packaging project's tools expect it.
const std = @import("std");
const os = @import("os");
const board = @import("board");
const rt = @import("zlktr_core").rt;
const config = @import("../config.zig");
const Thread = @import("../app/Thread.zig");
const files = @import("../files/root.zig");
const drive = @import("drive.zig");
const volume = @import("volume.zig");

const linux = std.os.linux;
const log = std.log.scoped(.disk);
const Socket = board.usb.Socket;

const Mounter = @This();

pub const Request = union(enum) {
    /// Unmount whatever is mounted under the sticks' directory: a program that ended
    /// without its stop left it. Asked once, before anything is mounted.
    sweep,
    /// Mount this block device, which holds exFAT, as the socket's drive.
    mount: struct { socket: Socket, name: volume.Name },
    /// Unmount the socket's drive: every file on it is closed, and so is its root.
    unmount: Socket,
    /// The first file of the drive's root directory after a name, in the order of the
    /// names' bytes: the name is the one in the socket's `Names.after`, empty for the
    /// first of all. Which track LOAD means before there is a browser.
    first: Socket,
};

pub const Answer = union(enum) {
    /// How many were unmounted, and how many would not be.
    swept: struct { unmounted: u8, refused: u8 },
    /// The drive's root directory, open: the asker's to give to `files` and to close before
    /// the unmount. Null when it was not mounted.
    mounted: struct { socket: Socket, root: ?i32 },
    /// Whether it is unmounted: false when the kernel refused to the end of the tries.
    unmounted: struct { socket: Socket, made: bool },
    /// The name found is in the socket's `Names.found`, this long; 0 when no file's name
    /// is after the one given.
    found: struct { socket: Socket, len: u16 },
};

/// A socket's names, for `first`: too long to ride in a ring. The asker writes `after`
/// and asks; from then until the answer both are the helper's; from the answer until the
/// next asking `found` is the asker's to read. One `first` a socket at a time.
pub const Names = struct {
    after: [files.op.name_bytes]u8 = undefined,
    after_len: u16 = 0,
    found: [files.op.name_bytes:0]u8 = undefined,

    pub fn setAfter(names: *Names, text: []const u8) void {
        @memcpy(names.after[0..text.len], text);
        names.after_len = @intCast(text.len);
    }
};

/// One request a socket and the sweep can wait at once: more are not asked.
const waiting = 4;

/// The thread's name, as the kernel shows it.
pub const name = "deck-mount";

requests: rt.Ring(Request, .{ .capacity = waiting, .element_bytes = @sizeOf(Request) }) = .{},
answers: rt.Ring(Answer, .{ .capacity = waiting, .element_bytes = @sizeOf(Answer) }) = .{},
/// How many requests have been asked: the helper sleeps while it has seen them all.
asked: std.atomic.Value(u32) = .init(0),
/// The counter the asker's ring wakes on when an answer waits.
answered: i32,
names: [board.usb.sockets]Names = @splat(.{}),
thread: Thread = .init(.{ .name = name, .cpu = board.cores.program, .class = .default, .stack_bytes = config.disk.helper_stack_bytes }),

comptime {
    // a request and an answer are small: a name and a socket; a descriptor and a socket
    std.debug.assert(@sizeOf(Request) <= 40);
    std.debug.assert(@sizeOf(Answer) <= 16);
    // a socket is one of two: an index into `names`
    std.debug.assert(board.usb.sockets == 2);
}

/// Make the helper, in place: its thread is given this value's address. Nothing runs
/// until `start`.
pub fn init(self: *Mounter) error{NoCounter}!void {
    self.* = .{ .answered = os.sys.eventfd() orelse return error.NoCounter };
}

pub fn start(self: *Mounter) std.Thread.SpawnError!void {
    try self.thread.start(Mounter, self, null, body);
}

/// Ask. False, with nothing asked, when as many wait as may.
pub fn ask(self: *Mounter, request: Request) bool {
    if (!self.requests.push(&request)) return false;
    _ = self.asked.fetchAdd(1, .release);
    os.futex.wake(&self.asked);
    return true;
}

/// The next answer, or null. Never waits. The asker takes the counter's count
/// (`os.sys.taken`) when its ring wakes on it, then every answer there is.
pub fn answer(self: *Mounter) ?Answer {
    var given: Answer = undefined;
    return if (self.answers.pop(&given)) given else null;
}

/// Stop the helper and wait for it: at most the call it is in. Then its counter is closed.
pub fn stop(self: *Mounter) void {
    self.thread.askToStop();
    os.futex.wake(&self.asked);
    self.thread.join();
    os.sys.close(self.answered);
}

fn body(self: *Mounter, thread: *Thread) Thread.Ended {
    thread.inPlace();
    var seen: u32 = 0;
    while (!thread.stopAsked()) {
        var request: Request = undefined;
        if (!self.requests.pop(&request)) {
            // nothing asked since it last looked: asleep until something is, or a while
            os.futex.wait(&self.asked, seen, idle_ns);
            seen = self.asked.load(.acquire);
            continue;
        }
        const given: Answer = switch (request) {
            .sweep => sweep(),
            .mount => |m| .{ .mounted = .{ .socket = m.socket, .root = mount(m.socket, &m.name) } },
            .unmount => |socket| .{ .unmounted = .{ .socket = socket, .made = unmount(dirOf(socket)) } },
            .first => |socket| .{ .found = .{ .socket = socket, .len = first(dirOf(socket), &self.names[@backingInt(socket)]) } },
        };
        // an answer for every request asked, and no more requests than answers have room
        // for: there is room unless the asker has not taken what was given
        while (!self.answers.push(&given)) {
            if (thread.stopAsked()) return .requested;
            os.sys.sleepNs(std.time.ns_per_ms);
        }
        os.sys.signal(self.answered);
    }
    return .requested;
}

/// How long the helper sleeps with nothing asked before it looks whether it is to stop.
const idle_ns = 200 * std.time.ns_per_ms;

/// Where a socket's drive is mounted.
pub fn dirOf(socket: Socket) [:0]const u8 {
    return switch (socket) {
        .port_1 => board.usb.sticks_dir ++ "1",
        .port_2 => board.usb.sticks_dir ++ "2",
    };
}

fn mount(socket: Socket, device_name: *const volume.Name) ?i32 {
    const dir = dirOf(socket);
    os.mount.makeDirs(dir);
    var device_buf: [5 + volume.Name.max + 1]u8 = undefined;
    const device = std.fmt.bufPrintSentinel(&device_buf, "/dev/{s}", .{device_name.slice()}, 0) catch unreachable;
    const mounted = os.mount.mount(device, dir, drive.file_system, .{ .nosuid = true, .nodev = true, .noexec = true, .noatime = true }, null);
    if (mounted != .SUCCESS) {
        log.warn("{s} is not mounted at {s}: {t}", .{ device, dir, mounted });
        return null;
    }
    const root = os.sys.open(dir, .{ .ACCMODE = .RDONLY, .DIRECTORY = true }, 0) orelse {
        log.warn("{s} is mounted at {s} and its root cannot be opened: unmounted again", .{ device, dir });
        _ = unmount(dir);
        return null;
    };
    log.info("{s} is mounted at {s}", .{ device, dir });
    return root;
}

/// Unmount what is mounted at `dir`, asked again while the kernel answers that it is busy:
/// it lets go of a file closed through a ring a moment after the close's completion.
/// True when nothing is mounted there at the end.
fn unmount(dir: [*:0]const u8) bool {
    const until = os.sys.monotonicNs() + config.disk.unmount_within_ms * std.time.ns_per_ms;
    while (true) {
        switch (os.mount.unmount(dir)) {
            // unmounted; or nothing was mounted there, which is the same end
            .SUCCESS, .INVAL => return true,
            .BUSY => if (os.sys.monotonicNs() >= until) {
                log.warn("{s} is still busy after {d} ms: not unmounted", .{ dir, config.disk.unmount_within_ms });
                return false;
            },
            else => |e| {
                log.warn("{s} is not unmounted: {t}", .{ dir, e });
                return false;
            },
        }
        os.sys.sleepNs(config.disk.unmount_again_ms * std.time.ns_per_ms);
    }
}

/// The kernel's mark for a directory's entry that is a file.
const entry_is_file = 8;

/// The name of the first file in a directory after `names.after`, in the order of the
/// names' bytes, written to `names.found`: its length, or 0 when there is none or the
/// directory cannot be read. Every entry is looked at: a directory has no order of its own.
fn first(dir_path: [*:0]const u8, names: *Names) u16 {
    const dir = os.sys.open(dir_path, .{ .ACCMODE = .RDONLY, .DIRECTORY = true }, 0) orelse return 0;
    defer os.sys.close(dir);
    const after = names.after[0..names.after_len];
    var best: u16 = 0;
    // the kernel's own records of a directory's entries: an inode and an offset of eight
    // bytes each, the record's length in two, its kind in one, then the name and its zero
    var buf: [4096]u8 align(8) = undefined;
    while (true) {
        const got = linux.getdents64(dir, &buf, buf.len);
        if (os.sys.failed(got) or got == 0) break;
        var at: usize = 0;
        while (at < got) {
            const len = std.mem.readInt(u16, buf[at + 16 ..][0..2], native_endian);
            const kind = buf[at + 18];
            const entry = std.mem.sliceTo(buf[at + 19 .. at + len], 0);
            at += len;
            if (kind != entry_is_file or entry.len > files.op.name_bytes) continue;
            if (std.mem.order(u8, entry, after) != .gt) continue;
            if (best != 0 and std.mem.order(u8, entry, names.found[0..best]) != .lt) continue;
            @memcpy(names.found[0..entry.len], entry);
            names.found[entry.len] = 0;
            best = @intCast(entry.len);
        }
    }
    return best;
}

const native_endian = @import("builtin").cpu.arch.endian();

fn sweep() Answer {
    var unmounted: u8 = 0;
    var refused: u8 = 0;
    var text: [4096]u8 = undefined;
    const mounts = switch (os.sys.readFile("/proc/mounts", &text)) {
        .whole => |whole| whole,
        .too_long, .err => {
            log.warn("the kernel's list of mounts cannot be read: nothing is swept", .{});
            return .{ .swept = .{ .unmounted = 0, .refused = 0 } };
        },
    };
    var left = os.mount.under(mounts, board.usb.sticks_dir);
    while (left.next()) |target| {
        var buf: [256]u8 = undefined;
        const dir = std.fmt.bufPrintSentinel(&buf, "{s}", .{target}, 0) catch continue;
        if (unmount(dir)) {
            log.warn("{s} was left mounted by a program that did not stop: unmounted", .{target});
            unmounted +|= 1;
        } else refused +|= 1;
    }
    return .{ .swept = .{ .unmounted = unmounted, .refused = refused } };
}

const testing = std.testing;

test "a socket's drive is mounted in a directory of its own under the sticks' directory" {
    try testing.expectEqualStrings("/run/stick/1", dirOf(.port_1));
    try testing.expectEqualStrings("/run/stick/2", dirOf(.port_2));
    try testing.expect(std.mem.startsWith(u8, dirOf(.port_2), board.usb.sticks_dir));
}
