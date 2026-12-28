//! The disk thread's helper: the thread that makes the calls the kernel gives a ring no
//! request for. A drive mounted, a drive unmounted, what a program before this one left
//! mounted taken away, and a drive's directory listed (`files/dir.zig`). Each waits in the
//! caller, and on a failing stick for as long as the
//! kernel's own error handling takes; made here, they hold up nothing but the next of
//! their kind: never a read, a request or the stop (docs/components/deck/spec/files.md,
//! "The helper thread").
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
const config = @import("config");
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
    /// Unmount the socket's drive: every file on it is closed, and so is its root. `gone`:
    /// the stick has been pulled, so a drive the kernel still says is busy at the end of
    /// the tries is detached, not left mounted.
    unmount: struct { socket: Socket, gone: bool },
    /// The next entries of a drive's directory, for the list `id` names (`files.Files`,
    /// `listOwed`): into the op's own buffer, which is its asker's until the answer.
    list: struct { id: files.flights.Id, fd: i32, into: [*]u8, len: u32 },
};

pub const Answer = union(enum) {
    /// How many were unmounted, and how many would not be.
    swept: struct { unmounted: u8, refused: u8 },
    /// The drive's root directory, open: the asker's to give to `files` and to close before
    /// the unmount. Null when it was not mounted. `read_only`: its device takes no writes.
    mounted: struct { socket: Socket, root: ?i32, read_only: bool },
    /// Whether it is unmounted: false when the kernel refused to the end of the tries.
    unmounted: struct { socket: Socket, made: bool },
    /// What came of a list: the bytes of entries written, or the kernel's error, negated.
    listed: struct { id: files.flights.Id, result: i32 },
};

/// What can wait at once: a request a socket, the sweep, and a list or two. One more is
/// not taken, and whoever asked asks again.
const waiting = 4;

/// The thread's name, as the kernel shows it.
pub const name = "deck-mount";

requests: rt.Ring(Request, .{ .capacity = waiting, .element_bytes = @sizeOf(Request) }) = .{},
answers: rt.Ring(Answer, .{ .capacity = waiting, .element_bytes = @sizeOf(Answer) }) = .{},
/// How many requests have been asked, and the stop counted as one: the helper sleeps while
/// it has seen them all.
asked: std.atomic.Value(u32) = .init(0),
/// Requests asked and their answers not yet taken: the asker's alone. Never more than the
/// answers' ring holds, so the helper always has room for an answer.
outstanding: u32 = 0,
/// The counter the asker's ring wakes on when an answer waits.
answered: i32,
thread: Thread = .init(.{ .name = name, .cpu = board.cores.program, .class = .default, .stack_bytes = config.disk.helper_stack_bytes }),

comptime {
    // a request and an answer are small: a name, its plugging and a socket; a descriptor
    // and a socket
    std.debug.assert(@sizeOf(Request) <= 48);
    std.debug.assert(@sizeOf(Answer) <= 16);
}

/// Make the helper, in place: its thread is given this value's address. Nothing runs
/// until `start`.
pub fn init(self: *Mounter) error{NoCounter}!void {
    self.* = .{ .answered = os.sys.eventfd() orelse return error.NoCounter };
}

pub fn start(self: *Mounter) std.Thread.SpawnError!void {
    try self.thread.start(Mounter, self, body);
}

/// Ask. False, with nothing asked, when as many wait as may, asked or answered and not taken.
pub fn ask(self: *Mounter, request: Request) bool {
    if (self.outstanding == waiting or !self.requests.push(&request)) return false;
    self.outstanding += 1;
    _ = self.asked.fetchAdd(1, .release);
    os.futex.wake(&self.asked);
    return true;
}

/// The next answer, or null. Never waits. The asker takes the counter's count
/// (`os.sys.taken`) when its ring wakes on it, then every answer there is.
pub fn answer(self: *Mounter) ?Answer {
    var given: Answer = undefined;
    if (!self.answers.pop(&given)) return null;
    self.outstanding -= 1;
    return given;
}

/// Stop the helper and wait for it: at most the call it is in. Then its counter is closed.
pub fn stop(self: *Mounter) void {
    self.thread.askToStop();
    // the word moves, so a helper about to sleep on it does not
    _ = self.asked.fetchAdd(1, .release);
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
            // nothing asked since it last looked: asleep until something is, or the stop
            os.futex.waitWoken(&self.asked, seen);
            seen = self.asked.load(.acquire);
            continue;
        }
        const given: Answer = switch (request) {
            .sweep => sweep(),
            .mount => |m| mounted: {
                var read_only = false;
                const root = mount(m.socket, &m.name, &read_only);
                break :mounted .{ .mounted = .{ .socket = m.socket, .root = root, .read_only = read_only } };
            },
            .unmount => |asked| .{ .unmounted = .{ .socket = asked.socket, .made = unmount(dirOf(asked.socket), asked.gone) } },
            .list => |l| .{ .listed = .{ .id = l.id, .result = switch (files.dir.list(l.fd, l.into[0..l.len])) {
                .listed => |n| @intCast(n),
                .failed => |e| -@as(i32, @backingInt(e)),
            } } },
        };
        // an answer for every request asked, and never more asked than answers have room
        // for (`ask`): there is room
        std.debug.assert(self.answers.push(&given));
        os.sys.signal(self.answered);
    }
    return .requested;
}

/// Where a socket's drive is mounted.
pub fn dirOf(socket: Socket) [:0]const u8 {
    return switch (socket) {
        .usb_1 => board.usb.sticks_dir ++ "1",
        .usb_2 => board.usb.sticks_dir ++ "2",
    };
}

/// Mount a socket's drive to be read and written, and for reading alone where its device takes
/// no writes, a stick with its switch set: the kernel refuses the first mount for that alone.
fn mount(socket: Socket, device_name: *const volume.Name, read_only: *bool) ?i32 {
    const dir = dirOf(socket);
    os.mount.makeDirs(dir);
    var device_buf: [5 + volume.Name.max + 1]u8 = undefined;
    const device = std.fmt.bufPrintSentinel(&device_buf, "/dev/{s}", .{device_name.slice()}, 0) catch unreachable;
    var flags: os.mount.Flags = .{ .nosuid = true, .nodev = true, .noexec = true, .noatime = true };
    var mounted = os.mount.mount(device, dir, drive.file_system, flags, null);
    if (mounted == .ROFS) {
        flags.read_only = true;
        mounted = os.mount.mount(device, dir, drive.file_system, flags, null);
    }
    if (mounted != .SUCCESS) {
        log.warn("{s} is not mounted at {s}: {t}", .{ device, dir, mounted });
        return null;
    }
    const root = os.sys.open(dir, .{ .ACCMODE = .RDONLY, .DIRECTORY = true }, 0) orelse {
        log.warn("{s} is mounted at {s} and its root cannot be opened: unmounted again", .{ device, dir });
        _ = unmount(dir, false);
        return null;
    };
    read_only.* = flags.read_only;
    log.info("{s} is mounted at {s}{s}", .{ device, dir, if (flags.read_only) ", for reading alone: it is write-protected" else "" });
    return root;
}

/// Unmount what is mounted at `dir`, asked again while the kernel answers that it is busy:
/// it lets go of a file closed through a ring a moment after the close's completion. A drive
/// whose stick is `gone` and is still busy at the end is detached: its mount point is free
/// at once, and the kernel lets the device go when a read still held on it fails. True when
/// nothing is mounted there at the end.
fn unmount(dir: [*:0]const u8, gone: bool) bool {
    const until = os.sys.monotonicNs() + config.disk.unmount_within_ms * std.time.ns_per_ms;
    var tries: u32 = 1;
    while (true) : (tries += 1) {
        switch (os.mount.unmount(dir)) {
            // unmounted; or nothing was mounted there, which is the same end. How often the
            // kernel said busy first is said: whether the retry is needed at all
            .SUCCESS, .INVAL => {
                if (tries > 1) log.info("{s} unmounted at its try {d}", .{ dir, tries });
                return true;
            },
            .BUSY => if (os.sys.monotonicNs() >= until) {
                if (gone) {
                    const detached = os.mount.detach(dir);
                    log.warn("{s} is still busy after {d} ms and its stick is gone: detached ({t})", .{ dir, config.disk.unmount_within_ms, detached });
                    return detached == .SUCCESS;
                }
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
        if (unmount(dir, false)) {
            log.warn("{s} was left mounted by a program that did not stop: unmounted", .{target});
            unmounted +|= 1;
        } else refused +|= 1;
    }
    return .{ .swept = .{ .unmounted = unmounted, .refused = refused } };
}

const testing = std.testing;

test "a socket's drive is mounted in a directory of its own under the sticks' directory" {
    try testing.expectEqualStrings("/run/stick/1", dirOf(.usb_1));
    try testing.expectEqualStrings("/run/stick/2", dirOf(.usb_2));
    try testing.expect(std.mem.startsWith(u8, dirOf(.usb_2), board.usb.sticks_dir));
}
