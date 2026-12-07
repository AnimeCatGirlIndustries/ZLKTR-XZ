//! The loader's reading: how fast a drive fills a deck's lane, read through the deck
//! program's own disk thread, started as the program starts it (its arena of the deck's
//! size mapped and not locked, as the program has it), and asked for a load as LOAD asks:
//! the first file of the lower socket's drive's root, chosen in the browser. The kernel is
//! told to forget what it holds of files first, so the drive is read and not memory.
//!
//! It says the file, the time to the track being ready and to every page of it resident,
//! the seconds of audio loaded a second, and the memory the machine had before and after
//! with what this process holds. The loader's own lines say the bytes read and their rate.
const std = @import("std");
const os = @import("os");
const board = @import("board");
const deck = @import("deck");

const Disk = deck.threads.Disk;
const lane = deck.disk.lane;
const waveform = deck.waveform;
const rate = deck.config.arena.rate;

const log = std.log.scoped(.measure);

/// How long a drive may take to be present after the thread starts: a stick already in is
/// found by the events the thread has the kernel say again.
const drive_within_ns = 10 * std.time.ns_per_s;
/// How long a load may take to be whole: an hour's track at a slow stick's 1 MB a second.
const whole_within_ns = 15 * 60 * std.time.ns_per_s;
const look_ns = 5 * std.time.ns_per_ms;

/// The thread and what it shares, placed once, as the program places them.
var shared: Disk.Shared = undefined;
var disk: Disk = undefined;
var tracks: deck.arena.Deck = undefined;

/// The reading, on the starting thread. False, with the line that says why, when it could
/// not be made.
pub fn run() bool {
    const before = memAvailable();
    const pages = os.sys.mapAnonymous(deck.arena.Deck.memory_bytes) orelse {
        log.err("the arena's {d} MiB could not be mapped", .{deck.arena.Deck.memory_bytes / (1024 * 1024)});
        return false;
    };
    tracks.init(pages);
    const region = os.sys.mapAnonymous(deck.config.load.window_bytes) orelse {
        log.err("the load region's {d} MiB could not be mapped", .{deck.config.load.window_bytes / (1024 * 1024)});
        return false;
    };
    shared.init() catch {
        log.err("the disk thread's wake could not be made", .{});
        return false;
    };
    defer shared.deinit();
    disk.init(&shared, &tracks, region);
    disk.start() catch {
        log.err("the disk thread could not be started", .{});
        return false;
    };
    defer disk.stop();
    switch (disk.thread.awaitInPlace(5 * std.time.ns_per_s)) {
        .in_place => {},
        // on the unit, a shell whose group does not give it the program's core: the
        // reading is run where the deck program runs
        .ended => |fault| {
            log.err("the disk thread was not placed on core {d} in the default class: {t}; run it in the group the deck program runs in", .{ board.cores.program, fault });
            return false;
        },
        .late => {
            log.err("the disk thread did not come into place within 5 s", .{});
            return false;
        },
    }

    const socket = present() orelse {
        log.err("no drive was present in either socket within {d} s: plug a stick whose root holds a WAV", .{drive_within_ns / std.time.ns_per_s});
        return false;
    };
    // a load timed from memory is not a reading of the drive
    if (!forget()) return false;
    log.info("load: made by the deck program's disk thread, on core {d} in the default class as the program starts it; memory not locked, as the program's arena is not; the page cache dropped; the drive in USB {d}", .{ board.cores.program, socket.label() });

    const choice = chosen(socket) orelse return false;
    const l = lane.of(.left, 0);
    const asked = os.sys.monotonicNs();
    if (!shared.requests.push(&.{ .load = .{ .deck = .left, .request = 1, .choice = choice } })) {
        log.err("the load could not be asked", .{});
        return false;
    }
    os.sys.signal(shared.wake);
    const track = ready(l, asked) orelse return false;
    const ready_ms = (os.sys.monotonicNs() - asked) / std.time.ns_per_ms;
    log.info("{s}: {d} frames, {d}.{d:0>2} s; ready {d} ms after it was asked", .{ track.name.slice(), track.frames, track.frames / rate, track.frames % rate * 100 / rate, ready_ms });
    const whole_ns = (whole(l) orelse return false) - asked;
    const whole_ms = @max(whole_ns / std.time.ns_per_ms, 1);
    // hundredths of a second of audio a second of loading
    const pace = @as(u64, track.frames) * 100_000 / rate / whole_ms;
    log.info("the whole track resident {d} ms after it was asked: {d}.{d:0>2} s of audio loaded a second", .{ whole_ms, pace / 100, pace % 100 });
    log.info("memory: {d} kB available before, {d} kB with the track loaded; this process holds {d} kB", .{ before, memAvailable(), held() });

    if (shared.requests.push(&.{ .unload = .{ .deck = .left } })) os.sys.signal(shared.wake);
    return true;
}

/// The socket whose drive is present first, within the wait.
fn present() ?board.usb.Socket {
    const until = os.sys.monotonicNs() + drive_within_ns;
    while (os.sys.monotonicNs() < until) : (os.sys.sleepNs(look_ns)) {
        for (std.enums.values(board.usb.Socket)) |socket| {
            var state: deck.disk.volume.State = undefined;
            if (shared.drive[@backingInt(socket)].read(&state) == null) continue;
            if (state == .present) return socket;
        }
    }
    return null;
}

/// The kernel forgets the files' pages it holds, so the reading is the drive's. False, with
/// why, when it could not be told to.
fn forget() bool {
    const fd = os.sys.open("/proc/sys/vm/drop_caches", .{ .ACCMODE = .WRONLY }, 0) orelse {
        log.err("the kernel's page cache could not be dropped (/proc/sys/vm/drop_caches not opened): a load timed from memory is not a reading of the drive", .{});
        return false;
    };
    defer os.sys.close(fd);
    switch (os.sys.write(fd, "3")) {
        .wrote => |n| if (n == 1) return true,
        .err => {},
    }
    log.err("the kernel's page cache could not be dropped: a load timed from memory is not a reading of the drive", .{});
    return false;
}

/// The browser's next page that is ready and of another generation than `after`.
fn page(after: ?u32) ?deck.disk.browser.View {
    const until = os.sys.monotonicNs() + drive_within_ns;
    var view: deck.disk.browser.View = undefined;
    while (os.sys.monotonicNs() < until) : (os.sys.sleepNs(look_ns)) {
        if (shared.browser.read(&view) != null and view.state == .ready and (after == null or after.? != view.generation)) return view;
    }
    log.err("the browser gave no page within {d} s", .{drive_within_ns / std.time.ns_per_s});
    return null;
}

/// The first file of the drive's root, as a hand chooses it: the browser's first page, the
/// socket entered, the first row that is a file. Null, with why, when there is none.
fn chosen(socket: board.usb.Socket) ?deck.disk.browser.Selection {
    var first = page(null) orelse return null;
    const until = os.sys.monotonicNs() + drive_within_ns;
    while (first.place != null or !first.present.of(.{ .drive = socket })) {
        if (os.sys.monotonicNs() >= until) {
            log.err("the browser's first page did not offer USB {d}", .{socket.label()});
            return null;
        }
        os.sys.sleepNs(look_ns);
        first = page(null) orelse return null;
    }
    const enter: deck.disk.Request = .{ .browse = .{ .enter = .{ .generation = first.generation, .row = @backingInt(socket) } } };
    if (!shared.requests.push(&enter)) {
        log.err("the browser could not be asked", .{});
        return null;
    }
    os.sys.signal(shared.wake);
    const root = page(first.generation) orelse return null;
    for (root.rows[0..root.count], 0..) |row, i| if (!row.directory) {
        log.info("chosen: {s}", .{row.name.slice()});
        return .{ .generation = root.generation, .row = @intCast(i) };
    };
    log.err("USB {d}'s root holds no file", .{socket.label()});
    return null;
}

/// The lane's track once it says ready; null, with why, when it says anything else final.
fn ready(l: u8, asked: u64) ?lane.Track {
    while (os.sys.monotonicNs() - asked < whole_within_ns) : (os.sys.sleepNs(look_ns)) {
        var said: lane.Said = undefined;
        if (shared.lane[l].read(&said) == null) continue;
        switch (said.held) {
            .ready => |track| return track,
            .gone => {
                log.err("the drive was not read from before the track was ready", .{});
                return null;
            },
            .none => {},
        }
        if (said.asked == .refused) {
            log.err("nothing was loaded: {t}", .{said.asked.refused.why});
            return null;
        }
    }
    log.err("the track was not ready within {d} s", .{whole_within_ns / std.time.ns_per_s});
    return null;
}

/// When every column of the lane's overview is finished, which is when every page of the
/// track has been made: the page is published before its part of the overview.
fn whole(l: u8) ?u64 {
    const until = os.sys.monotonicNs() + whole_within_ns;
    var overview: waveform.Overview = undefined;
    while (os.sys.monotonicNs() < until) : (os.sys.sleepNs(look_ns)) {
        if (shared.overview[l].read(&overview) != null and overview.filled == waveform.overview.columns) return os.sys.monotonicNs();
        var said: lane.Said = undefined;
        if (shared.lane[l].read(&said) != null and said.held == .gone) {
            log.err("the drive was not read from before the track was whole", .{});
            return null;
        }
    }
    log.err("the track was not whole within {d} s", .{whole_within_ns / std.time.ns_per_s});
    return null;
}

/// The machine's memory available, in kB, as the kernel says it; 0 when it cannot be read.
fn memAvailable() u64 {
    return field("/proc/meminfo", "MemAvailable:");
}

/// What this process holds in memory, in kB.
fn held() u64 {
    return field("/proc/self/status", "VmRSS:");
}

/// A number of kB the kernel says on the line that starts with `name`; 0 when there is none.
fn field(path: [*:0]const u8, name: []const u8) u64 {
    var text: [4096]u8 = undefined;
    const all = switch (os.sys.readFile(path, &text)) {
        .whole => |whole_text| whole_text,
        .too_long, .err => return 0,
    };
    var lines = std.mem.splitScalar(u8, all, '\n');
    while (lines.next()) |line| {
        if (!std.mem.startsWith(u8, line, name)) continue;
        var words = std.mem.tokenizeAny(u8, line[name.len..], " \t");
        return std.fmt.parseInt(u64, words.next() orelse return 0, 10) catch 0;
    }
    return 0;
}
