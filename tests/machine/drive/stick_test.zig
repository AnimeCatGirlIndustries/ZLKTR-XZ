//! A stick, from the socket to a file's bytes: the kernel's own USB, disk and exFAT
//! drivers on the emulator's machine, with the files asked through the thread's ring
//! (src/deck/files/). The stick is an empty exFAT volume behind a partition table; what is
//! on it a test wrote itself, through the driver the unit runs.
//!
//! What mounts a drive in the program is not built yet, so the mount here is the test's
//! own calls; everything asked of a file goes through `deck.files`.
const std = @import("std");
const os = @import("os");
const board = @import("board");
const deck = @import("deck");
const far = @import("far");

const linux = std.os.linux;
const testing = std.testing;
const files = deck.files;
const drive = deck.disk.drive;
const Socket = board.usb.Socket;
const Done = files.Done;

const Files = files.Files(u8, .{ .flights = 4, .volumes = 1, .open = 4 });
const volume = files.Volume.of(0);
const never = std.math.maxInt(u64);

/// How long the kernel may take to find a stick plugged in, or to see one gone. On the unit
/// a stick was readable 2.5 s after it was plugged (xzii's storage spec).
const found_within_ns = 15 * std.time.ns_per_s;

/// How long the kernel may go on refusing an unmount as busy after the last file on the
/// drive was closed. A file closed by a ring's request is let go of by the kernel a moment
/// after that request's completion, not with it: seen here once in about 25 unmounts as
/// BUSY at the first try, and in twelve more, every one at once (7 to 52 ms a call). So an
/// unmount is asked again while it is busy, for this long and no longer. xzii's disk thread
/// met the same refusal and closed its whole ring to be rid of it.
const let_go_within_ns = std.time.ns_per_s;

/// Unmount a drive whose files are all closed: asked again while the kernel still holds a
/// file it is letting go of. The kernel's last answer.
fn letGo(dir: [*:0]const u8) linux.E {
    const until = os.sys.monotonicNs() + let_go_within_ns;
    while (true) {
        const answer = os.mount.unmount(dir);
        if (answer != .BUSY or os.sys.monotonicNs() >= until) return answer;
        far.sleepMs(5);
    }
}

/// A block device's name, as the kernel gave it: `sda1`.
const Name = struct {
    bytes: [32]u8 = undefined,
    len: usize = 0,

    fn of(text: []const u8) Name {
        var name: Name = .{ .len = text.len };
        @memcpy(name.bytes[0..text.len], text);
        return name;
    }

    fn slice(name: *const Name) []const u8 {
        return name.bytes[0..name.len];
    }
};

/// The next block device the kernel adds to, or removes from, a socket: waited for.
fn awaitBlock(events: i32, action: os.uevent.Action, socket: Socket) !Name {
    const until = os.sys.monotonicNs() + found_within_ns;
    var buf: [os.uevent.max_message]u8 = undefined;
    while (os.sys.monotonicNs() < until) {
        const event = os.uevent.next(events, &buf) orelse {
            far.sleepMs(5);
            continue;
        };
        if (event.action != action or !std.mem.eql(u8, event.subsystem, "block")) continue;
        if (board.usb.socketOf(event.devpath) != socket) continue;
        return .of(event.devname);
    }
    std.debug.print("no block device was {s} in {s} within {d} s\n", .{ if (action == .add) "added" else "removed", socket.device(), found_within_ns / std.time.ns_per_s });
    return error.TestUnexpectedResult;
}

/// What a block device holds, by its first sector.
fn holdsOf(name: *const Name) !drive.Holds {
    var path_buf: [48]u8 = undefined;
    const path = try std.fmt.bufPrintSentinel(&path_buf, "/dev/{s}", .{name.slice()}, 0);
    const fd = os.sys.open(path, .{ .ACCMODE = .RDONLY }, 0) orelse return error.TestUnexpectedResult;
    defer os.sys.close(fd);
    var sector: [drive.sector_bytes]u8 = undefined;
    var have: usize = 0;
    while (have < sector.len) {
        const got = os.sys.read(fd, sector[have..]).bytes;
        if (got.len == 0) return error.TestUnexpectedResult;
        have += got.len;
    }
    return drive.holds(&sector);
}

/// Ask for a stick in a socket and wait for the kernel to find its volume: of the block
/// devices it adds there, a disk and its partition, the one that holds exFAT.
fn plugged(events: i32, socket: Socket) !Name {
    far.stickPlug(socket);
    while (true) {
        const name = try awaitBlock(events, .add, socket);
        if (try holdsOf(&name) == .exfat) return name;
    }
}

/// Ask for a socket's stick to be pulled and wait for the kernel to take its volume away.
fn pulled(events: i32, socket: Socket, name: *const Name) !void {
    far.stickPull(socket);
    while (true) {
        const gone = try awaitBlock(events, .remove, socket);
        if (std.mem.eql(u8, gone.slice(), name.slice())) return;
    }
}

/// A drive mounted for the test, and the files asked of it through a ring.
const Mounted = struct {
    io: linux.IoUring,
    all: Files,
    dir: [32:0]u8,
    root: i32,

    fn begin(self: *Mounted, socket: Socket, name: *const Name) !void {
        _ = linux.mkdir("/run/stick", 0o755);
        _ = try std.fmt.bufPrintSentinel(&self.dir, "/run/stick/{s}", .{socket.device()}, 0);
        const dir: [*:0]const u8 = &self.dir;
        _ = linux.mkdir(dir, 0o755);
        var device_buf: [48]u8 = undefined;
        const device = try std.fmt.bufPrintSentinel(&device_buf, "/dev/{s}", .{name.slice()}, 0);
        try testing.expectEqual(linux.E.SUCCESS, os.mount.mount(device, dir, drive.file_system, .{ .nosuid = true, .nodev = true, .noexec = true, .noatime = true }, null));
        self.io = try linux.IoUring.init(8, 0);
        self.all = .init(&self.io);
        self.root = os.sys.open(dir, .{ .ACCMODE = .RDONLY, .DIRECTORY = true }, 0).?;
        // a stick takes one request at a time
        self.all.attach(volume, self.root, 1);
    }

    /// Let go of the drive: its root closed, and unmounted with the ring that read its
    /// files still open. The kernel's answer to the unmount.
    fn end(self: *Mounted) !linux.E {
        _ = try self.all.detach(volume);
        os.sys.close(self.root);
        const unmounted = letGo(&self.dir);
        self.io.deinit();
        return unmounted;
    }

    fn do(self: *Mounted, op: files.Op) !Done {
        try testing.expectEqual(Files.Submit.flying, try self.all.submit(op, 0, never));
        while (true) {
            var cqes: [8]linux.io_uring_cqe = undefined;
            const n = try os.uring.wait(&self.io, cqes[0..1]);
            for (cqes[0..n]) |cqe| switch (try self.all.completed(cqe)) {
                .other => return error.TestUnexpectedResult,
                .nothing => {},
                .done => |d| return d.done,
            };
        }
    }

    fn open(self: *Mounted, path: files.Path, access: files.op.Access) !Done {
        return self.do(.{ .open = .{ .volume = volume, .path = path, .access = access } });
    }

    /// A file written whole, as a drive's files are to be: into a part file, synced,
    /// given its name, the directory synced.
    fn put(self: *Mounted, comptime path: files.Path, bytes: []const u8) !void {
        const part = (try self.open(path ++ ".part", .write_new)).opened;
        var at: usize = 0;
        while (at < bytes.len) {
            const n = @min(bytes.len - at, 64 * 1024);
            try testing.expectEqual(Done.wrote, try self.do(.{ .write = .{ .file = part.file, .offset = at, .bytes = bytes[at..][0..n] } }));
            at += n;
        }
        try testing.expectEqual(Done.ok, try self.do(.{ .sync = part.file }));
        try testing.expectEqual(Done.ok, try self.do(.{ .close = part.file }));
        try testing.expectEqual(Done.ok, try self.do(.{ .rename = .{ .volume = volume, .from = path ++ ".part", .to = path } }));
        const root = (try self.open(files.op.root, .directory)).opened;
        try testing.expectEqual(Done.ok, try self.do(.{ .sync = root.file }));
        try testing.expectEqual(Done.ok, try self.do(.{ .close = root.file }));
    }
};

/// Bytes that say where they are, so that a page read from the wrong place is seen.
fn pattern(bytes: []u8) void {
    for (bytes, 0..) |*b, i| b.* = @truncate(i *% 31 +% (i >> 8) +% (i >> 16));
}

var written: [300_000]u8 = undefined;
var read_back: [300_000]u8 = undefined;

test "a stick in a socket: found at high speed, mounted, a file written whole; pulled and plugged again, the file read back from the stick" {
    const socket: Socket = .port_1;
    const events = try os.uevent.open();
    defer os.sys.close(events);
    pattern(&written);

    const first = try plugged(events, socket);
    // behind the hub, at the speed the windows are sized for
    var speed_buf: [16]u8 = undefined;
    const speed = os.sys.readFile("/sys/bus/usb/devices/" ++ comptime socket.device() ++ "/speed", &speed_buf).whole;
    try testing.expectEqualStrings(board.usb.high_speed, std.mem.trimEnd(u8, speed, "\n"));

    var stick: Mounted = undefined;
    try stick.begin(socket, &first);
    // empty as the formatter left it: nothing of that name yet
    try testing.expectEqual(Done{ .failed = .not_found }, try stick.open("tone.bin", .read));
    try stick.put("tone.bin", &written);
    // every file is closed: the drive is let go with the ring still open
    try testing.expectEqual(linux.E.SUCCESS, try stick.end());
    try pulled(events, socket, &first);

    // in again: what is read now comes off the stick, not from what was written to memory
    const second = try plugged(events, socket);
    try stick.begin(socket, &second);
    const tone = (try stick.open("tone.bin", .read)).opened;
    try testing.expectEqual(@as(u64, written.len), tone.bytes);
    // the part's name went with the rename
    try testing.expectEqual(Done{ .failed = .not_found }, try stick.open("tone.bin.part", .read));
    var at: usize = 0;
    while (at < read_back.len) {
        const n = @min(read_back.len - at, 64 * 1024);
        try testing.expectEqual(Done{ .read = @intCast(n) }, try stick.do(.{ .read = .{ .file = tone.file, .offset = at, .into = read_back[at..][0..n] } }));
        at += n;
    }
    try testing.expectEqualSlices(u8, &written, &read_back);
    // past its end: nothing
    try testing.expectEqual(Done{ .read = 0 }, try stick.do(.{ .read = .{ .file = tone.file, .offset = written.len, .into = read_back[0..512] } }));
    try testing.expectEqual(Done.ok, try stick.do(.{ .close = tone.file }));
    try testing.expectEqual(linux.E.SUCCESS, try stick.end());
    try pulled(events, socket, &second);
    // unmounted before each pull: the volume is to be clean
    far.stickClean(socket);
}

test "a stick pulled under a file held open: what is asked of the file then fails at once, the file is still closed, and the drive is let go" {
    // the other socket
    const socket: Socket = .port_2;
    const events = try os.uevent.open();
    defer os.sys.close(events);
    pattern(written[0..200_000]);

    const name = try plugged(events, socket);
    var stick: Mounted = undefined;
    try stick.begin(socket, &name);
    try stick.put("held.bin", written[0..200_000]);
    const held = (try stick.open("held.bin", .read)).opened;
    try testing.expectEqual(Done{ .read = 4096 }, try stick.do(.{ .read = .{ .file = held.file, .offset = 0, .into = read_back[0..4096] } }));

    // pulled, with no word first: the file is open and the drive mounted
    try pulled(events, socket, &name);
    const asked = os.sys.monotonicNs();
    const after = try stick.do(.{ .read = .{ .file = held.file, .offset = 100_000, .into = read_back[0..4096] } });
    const took_ms = (os.sys.monotonicNs() - asked) / std.time.ns_per_ms;
    // the kernel shut the file system down when its device went: the read fails, and at
    // once, though the bytes asked were in memory
    try testing.expectEqual(Done{ .failed = .failing }, after);
    try testing.expect(took_ms < 1000);
    // told that the volume left, nothing more is asked of it, and the fault is its going
    _ = try stick.all.detach(volume);
    try testing.expectEqual(Files.Submit{ .refused = .gone }, try stick.all.submit(.{ .read = .{ .file = held.file, .offset = 0, .into = read_back[0..512] } }, 0, never));
    // its file is still closed, and with it closed the mount point is let go
    try testing.expectEqual(Done.ok, try stick.do(.{ .close = held.file }));
    os.sys.close(stick.root);
    try testing.expectEqual(linux.E.SUCCESS, letGo(&stick.dir));
    stick.io.deinit();
}

test "the hub is not suspended while both sockets are empty: a stick plugged at any moment is seen" {
    // Both sockets are empty here: each case above pulled its stick. Linux suspends an
    // empty hub at once (every hub's autosuspend delay is 0), and a stick plugged while the
    // hub is being suspended was never seen on the emulator's machine: its hub does not wake
    // for a connect that is pending as it is suspended, and whether the unit's does is not
    // known. The kernel therefore never autosuspends this hub: from xz-linux ebd59b5e (key
    // 9f68b230) on, which is the first this case holds on. Read once, after the time in
    // which a hub that was going to be suspended has been: on the kernel before, 100 ms.
    far.sleepMs(300);
    var buf: [32]u8 = undefined;
    const status = os.sys.readFile("/sys/bus/usb/devices/" ++ board.usb.hub ++ "/power/runtime_status", &buf).whole;
    try testing.expectEqualStrings("active", std.mem.trimEnd(u8, status, "\n"));
}
