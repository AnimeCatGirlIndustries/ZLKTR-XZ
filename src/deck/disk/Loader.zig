//! A lane's load, from the request to a track the deck can play: which file, its header,
//! the lane committed in the arena, its pages read and made in order from the playhead,
//! its overview and its detail rows around the playhead, and what the lane says of itself. The disk thread's: every function here
//! is called on that thread, which hands it each request, each op's result and the
//! helper's answers, and calls `turn` once a turn of its own.
//!
//! Nothing here waits. A file is asked of through `files`; a name of the drive's root is
//! the helper's to find. One op a lane is in flight at a time.
//!
//! What it is for today is one goal: a WAV on a drive, loaded and played. So the order of
//! reading is the simplest that is honest: the whole track is wanted, the page at the
//! playhead first, then on to the track's end, then from its start on to the playhead, so
//! that a file is read the way it lies; within the lane's reservation, and spare beyond it. The windows at a track's points, the write rule and
//! the rest of the plan's residency are not here
//! (docs/components/deck/notes/files-plan.md).
const std = @import("std");
const os = @import("os");
const board = @import("board");
const core = @import("zlktr_core");
const rt = core.rt;
const config = @import("../config.zig");
const files = @import("../files/root.zig");
const arena_module = @import("../arena/root.zig");
const wav = @import("../codec/wav.zig");
const waveform = @import("../waveform/overview.zig");
const detail = @import("../waveform/detail.zig");
const engine = @import("../engine/root.zig");
const io = @import("io.zig");
const lane_module = @import("lane.zig");
const request_module = @import("request.zig");
const volume = @import("volume.zig");
const Mounter = @import("Mounter.zig");

const log = std.log.scoped(.disk);
const Socket = board.usb.Socket;
const sockets = board.usb.sockets;
const Arena = arena_module.Deck;
const convert = arena_module.convert;
const Said = lane_module.Said;

const Loader = @This();

pub const lanes = Arena.lanes;
const page_frames = arena_module.read.pageFrames(Arena);

const Window = files.Window(.{ .bytes = config.load.window_bytes, .stretches = config.load.window_reads });
const Overview = waveform.Builder(Arena.max_track_pages, page_frames);
const Rows = detail.Builder(config.waveform.detail_rows, detail.row_frames, page_frames);

/// The most of a file's frames one page needs: what a chunk holds of the shallowest file.
const source_frames = config.load.chunk_bytes / wav.Depth.s16.frameBytes();

const Lane = struct {
    state: enum {
        /// Nothing loaded, nothing asked.
        empty,
        /// The helper is to find the next file of the drive's root.
        finding,
        /// The file is being opened.
        opening,
        /// Its header is being read.
        header,
        /// Committed in the arena: its pages are being made; not yet ready.
        filling,
        /// Ready, and the rest of its pages are being made.
        ready,
        /// Its drive left: what is resident stays, nothing more is read.
        gone,
    } = .empty,
    /// Counts every load and unload: an op's result carries the count it was asked under.
    epoch: u16 = 0,
    /// The asker's number for the load.
    request: u32 = 0,
    socket: Socket = .port_1,
    /// The file tried: its name in the drive's root.
    path: [files.op.name_bytes:0]u8 = undefined,
    path_len: u16 = 0,
    /// How many files have been tried, and why the last was not taken.
    tried: u8 = 0,
    last: core.Refusal = .unknown_item,
    file: ?files.File = null,
    /// An op of this lane is in flight.
    flying: bool = false,
    window: Window = undefined,
    /// The bytes of the header to read next.
    header_read: ?struct { offset: u64, into: []u8 } = null,
    info: wav.Info = undefined,
    /// The track's length in the arena's frames, and in pages.
    frames: u32 = 0,
    pages: u32 = 0,
    loaded: arena_module.Loaded = undefined,
    /// The page being made: taken in the arena, its file's frames being read.
    fill: ?struct { ticket: arena_module.Ticket, needs: convert.Frames } = null,
    /// Reads of a page that failed one after another.
    failures: u8 = 0,
    /// The page the deck's playhead is in.
    playhead: u32 = 0,
    /// Samples a conversion made beyond full scale and held to it.
    clipped: u32 = 0,
    /// When the load was asked, the bytes of pages read for it, and whether the whole track
    /// has been said to be resident: what the log says of how fast a drive fills a lane.
    asked_ns: u64 = 0,
    read_bytes: u64 = 0,
    whole: bool = false,
    overview: Overview = .{},
    /// The detail rows around the playhead, and whether they changed since they were last
    /// published.
    rows: Rows = .{},
    rows_changed: bool = false,
    chunk: [config.load.chunk_bytes]u8 = undefined,
};

arena: *Arena,
all: *io.Files,
mounter: *Mounter,
/// Each socket's drive, as the thread holds it: read here, never changed.
drives: *const [sockets]volume.Drive,
/// What each lane says, and its overview: published here.
said: *[lanes]rt.Published(Said),
overviews: *[lanes]rt.Published(waveform.Overview),
details: *[lanes]rt.Published(detail.Detail),
lane: [lanes]Lane = @splat(.{}),
/// Which lane's finding of a name each socket's helper call is for, and under which
/// count of that lane's: an answer for a load since let go is not the next load's.
finding: [sockets]?struct { lane: u8, epoch: u16 } = @splat(null),
/// Files to be let go of when the files' table has room for the op.
closes: [2 * lanes]?files.File = @splat(null),
/// A page's file frames, between the bytes read and the page made; and the page's own
/// frames, for its overview. Used within one call.
staging: [source_frames][2]i32 = undefined,
pcm: [page_frames][2]f32 = undefined,

/// Make the loader's value, in place. Every lane says it is empty.
pub fn init(self: *Loader, arena: *Arena, all: *io.Files, mounter: *Mounter, drives: *const [sockets]volume.Drive, said: *[lanes]rt.Published(Said), overviews: *[lanes]rt.Published(waveform.Overview), details: *[lanes]rt.Published(detail.Detail)) void {
    self.* = .{ .arena = arena, .all = all, .mounter = mounter, .drives = drives, .said = said, .overviews = overviews, .details = details };
    for (0..lanes) |l| {
        self.say(@intCast(l), .empty);
        self.overviews[l].publish(&self.lane[l].overview.view);
        self.details[l].publish(&self.lane[l].rows.view);
    }
}

/// Whether any lane holds or is loading a track: the thread then looks again on its tick.
pub fn active(self: *const Loader) bool {
    for (&self.lane) |*l| if (l.state != .empty) return true;
    for (self.closes) |c| if (c != null) return true;
    return false;
}

/// A request of the controls thread.
pub fn request(self: *Loader, asked: request_module.Request) void {
    switch (asked) {
        .load => |r| {
            const l = lane_module.of(r.deck, 0);
            // a lane that holds a track lets it go first
            self.unload(l);
            const lane = &self.lane[l];
            lane.request = r.request;
            lane.tried = 0;
            // why, should the root hold no file at all: what LOAD names is not there
            lane.last = .unknown_item;
            lane.path_len = 0;
            // with a drive in each socket, the lower socket's
            lane.socket = for (std.enums.values(Socket)) |socket| {
                if (self.drives[@backingInt(socket)].state == .present) break socket;
            } else {
                self.say(l, .{ .refused = .{ .request = r.request, .why = .no_stick } });
                return;
            };
            lane.state = .finding;
            lane.asked_ns = os.sys.monotonicNs();
            self.say(l, .{ .loading = .{ .request = r.request } });
        },
        .unload => |r| self.unload(lane_module.of(r.deck, 0)),
    }
}

/// The lane lets go of whatever it has: its pages are free, its file is closed, and a
/// result still to come for it reaches nothing.
fn unload(self: *Loader, l: u8) void {
    const lane = &self.lane[l];
    if (lane.state == .empty) return;
    lane.epoch +%= 1;
    lane.flying = false;
    switch (lane.state) {
        // the arena takes back the lane's pages, a page being made among them: its ticket
        // is stale from here
        .filling, .ready, .gone => self.arena.release(l),
        .empty, .finding, .opening, .header => {},
    }
    lane.fill = null;
    lane.header_read = null;
    if (lane.file) |file| self.close(file);
    lane.file = null;
    lane.overview.clear();
    self.overviews[l].publish(&lane.overview.view);
    lane.rows.clear();
    lane.rows_changed = false;
    self.details[l].publish(&lane.rows.view);
    lane.state = .empty;
    self.say(l, .empty);
}

/// A drive is leaving: what was loaded from it is gone, and what was being loaded is not.
pub fn left(self: *Loader, socket: Socket) void {
    for (&self.lane, 0..) |*lane, i| {
        if (lane.state != .empty and lane.socket == socket) self.lost(@intCast(i));
    }
}

/// A lane's drive is no longer read from.
fn lost(self: *Loader, l: u8) void {
    const lane = &self.lane[l];
    switch (lane.state) {
        .empty, .gone => {},
        .finding, .opening, .header => {
            const asked = lane.request;
            self.unload(l);
            self.say(l, .{ .refused = .{ .request = asked, .why = .no_stick } });
        },
        .filling, .ready => {
            lane.epoch +%= 1;
            lane.flying = false;
            // a page being made is given back: nothing of a read that will not come is kept
            if (lane.fill) |fill| _ = self.arena.abandon(fill.ticket);
            lane.fill = null;
            if (lane.file) |file| self.close(file);
            lane.file = null;
            lane.state = .gone;
            self.say(l, .{ .gone = self.track(lane) });
            log.info("lane {d}: its drive is not read from any more: what is resident plays on", .{l});
        },
    }
}

/// The helper found the next name of a socket's root, or that there is none.
pub fn found(self: *Loader, socket: Socket, len: u16) void {
    const s = @backingInt(socket);
    const asked = self.finding[s] orelse return;
    self.finding[s] = null;
    const l = asked.lane;
    const lane = &self.lane[l];
    // the lane moved on while the helper looked: a load since asked asks again on its turn
    if (lane.epoch != asked.epoch or lane.state != .finding or lane.socket != socket) return;
    if (len == 0) return self.refuse(l, lane.last);
    @memcpy(lane.path[0..len], self.mounter.names[s].found[0..len]);
    lane.path[len] = 0;
    lane.path_len = len;
    lane.tried += 1;
    lane.state = .opening;
}

/// The result of an op of a lane's.
pub fn done(self: *Loader, l: u8, epoch: u16, what: io.Who.What, result: files.Done) void {
    const lane = &self.lane[l];
    if (epoch != lane.epoch) {
        // for a lane since unloaded: a file it opened is let go of, and nothing else is done
        if (result == .opened) self.close(result.opened.file);
        return;
    }
    lane.flying = false;
    switch (what) {
        .open => switch (result) {
            .opened => |opened| {
                lane.file = opened.file;
                lane.window = .init(opened.bytes);
                lane.state = .header;
                self.parse(l);
            },
            else => self.reject(l, .open_failed),
        },
        .header => switch (result) {
            .read => |n| {
                const asked = lane.header_read.?;
                lane.header_read = null;
                lane.window.arrived(asked.offset, n);
                self.parse(l);
            },
            else => self.reject(l, .read_failed),
        },
        .page => switch (result) {
            // short only at the file's end: `Files` asks on after a short read
            .read => |n| self.make(l, n),
            .failed => |fault| self.pageFailed(l, fault),
            .opened, .wrote, .ok => self.pageFailed(l, .refused),
        },
    }
}

/// A page's read failed: nothing of it is kept, the page is given back and asked again;
/// after `config.load.read_tries` one after another, the lane's drive is not read from.
fn pageFailed(self: *Loader, l: u8, why: files.op.Fault) void {
    const lane = &self.lane[l];
    if (lane.fill) |fill| {
        log.warn("lane {d}: page {d} not read ({t}), try {d} of {d}", .{ l, fill.ticket.track_page, why, lane.failures + 1, config.load.read_tries });
        _ = self.arena.abandon(fill.ticket);
    }
    lane.fill = null;
    lane.failures += 1;
    // the drive's condition, not the program's: a warning
    if (lane.failures >= config.load.read_tries) {
        log.warn("lane {d}: {d} reads of a page failed one after another", .{ l, lane.failures });
        self.lost(l);
    }
}

/// Run the header's parser over what has arrived of the file.
fn parse(self: *Loader, l: u8) void {
    const lane = &self.lane[l];
    const info = wav.parse(&lane.window) catch |e| {
        // the parser wanted bytes that have not arrived: read, and it is run again
        if (e == error.ReadFailed) if (lane.window.wanted(config.load.window_read)) |next| {
            lane.header_read = .{ .offset = next.offset, .into = next.into };
            return;
        };
        return self.reject(l, wav.refusal(e));
    };
    if (!convert.takes(info.rate)) return self.reject(l, .unsupported_rate);
    // its length in the arena's frames, by the one conversion every program shares
    const converted = core.units.framesAt(info.frames, info.rate, convert.rate);
    if (converted == 0) return self.reject(l, .empty);
    if (converted > config.arena.max_track_frames) return self.reject(l, .too_long);
    const frames: u32 = @intCast(converted);
    const pages = std.math.divCeil(u32, frames, page_frames) catch unreachable;
    // the one point the lane is committed: everything that could refuse it has been asked
    switch (self.arena.reserve(l, @min(pages, Arena.share))) {
        .reserved => {},
        .out_of_memory, .below_use => return self.refuse(l, .out_of_memory),
    }
    lane.info = info;
    lane.frames = frames;
    lane.pages = pages;
    lane.loaded = self.arena.loaded(l);
    lane.playhead = 0;
    lane.failures = 0;
    lane.clipped = 0;
    lane.read_bytes = 0;
    lane.whole = false;
    self.arena.setPlayhead(l, 0);
    lane.overview.begin(lane.loaded, frames);
    self.overviews[l].publish(&lane.overview.view);
    lane.rows.begin(lane.loaded, frames);
    lane.rows_changed = false;
    self.details[l].publish(&lane.rows.view);
    lane.state = .filling;
    log.info("lane {d}: {s}: {d} frames at {d} Hz, {d} bits: {d} pages", .{ l, lane.path[0..lane.path_len], info.frames, info.rate, @as(u32, if (info.depth == .s16) 16 else 24), pages });
}

/// The file tried is not one the loader takes: the next of the drive's root is tried.
fn reject(self: *Loader, l: u8, why: core.Refusal) void {
    const lane = &self.lane[l];
    lane.last = why;
    lane.header_read = null;
    if (lane.file) |file| self.close(file);
    lane.file = null;
    if (lane.tried >= config.load.candidates) return self.refuse(l, why);
    // the name tried is the one the next is after
    lane.state = .finding;
}

/// The load is not made: said, with why, and the lane is empty.
fn refuse(self: *Loader, l: u8, why: core.Refusal) void {
    const lane = &self.lane[l];
    const asked = lane.request;
    log.info("lane {d}: nothing loaded ({t})", .{ l, why });
    self.unload(l);
    self.say(l, .{ .refused = .{ .request = asked, .why = why } });
}

/// A page's bytes have been read: the file's frames out of them, the page made of those,
/// the page published, then its part of the overview and the rows taken.
fn make(self: *Loader, l: u8, got: u32) void {
    const lane = &self.lane[l];
    const fill = lane.fill orelse return;
    lane.fill = null;
    const page = self.arena.bytes(fill.ticket) orelse return;
    const source = self.staging[0..fill.needs.count];
    // a frame the file did not give, having ended short of what its header said, is silence
    wav.unpack(lane.info.depth, lane.chunk[0..got], source);
    const made = convert.make(Arena, page, source, fill.ticket.track_page, lane.info.rate, lane.info.frames);
    lane.clipped +|= made.clipped;
    const here = @min(page_frames, lane.frames - fill.ticket.track_page * page_frames);
    arena_module.sample.load(self.pcm[0..here], page, 0);
    // the page first: whoever reads the overview or the rows finished finds its frames
    _ = self.arena.publish(fill.ticket);
    if (lane.overview.page(fill.ticket.track_page, self.pcm[0..here])) self.overviews[l].publish(&lane.overview.view);
    if (lane.rows.page(fill.ticket.track_page, self.pcm[0..here])) lane.rows_changed = true;
    lane.failures = 0;
    lane.read_bytes += got;
    if (lane.state == .filling) {
        const need = @min(lane.pages - lane.playhead, config.load.ready_pages);
        if (self.arena.residentFrom(l, lane.playhead, .forwards, need) >= need) {
            lane.state = .ready;
            self.say(l, .{ .ready = self.track(lane) });
            log.info("lane {d}: ready {d} ms after it was asked, {d} pages made of {d} bytes", .{ l, (os.sys.monotonicNs() - lane.asked_ns) / std.time.ns_per_ms, need, lane.read_bytes });
        }
    }
}

/// Where each deck's playhead is, from what the decks publish: a lane's wanted pages are
/// those nearest it, and its detail rows are those around it.
pub fn playheads(self: *Loader, reports: *const [board.decks]?*rt.Published(engine.Report)) void {
    for (std.enums.values(board.Deck)) |deck| {
        const published = reports[@backingInt(deck)] orelse continue;
        var report: engine.Report = undefined;
        // a report that cannot be read whole is no report this tick
        if (published.read(&report) == null) continue;
        const l = lane_module.of(deck, 0);
        const lane = &self.lane[l];
        if (lane.state != .filling and lane.state != .ready and lane.state != .gone) continue;
        // a playhead of another load is not this lane's
        const of = report.of orelse continue;
        if (@as(u32, @bitCast(of)) != @as(u32, @bitCast(lane.loaded))) continue;
        // the rows follow it whatever is still read: a gone track's are made from what is
        // resident
        if (lane.rows.follow(report.at.frame / detail.row_frames)) {
            self.remake(l);
            lane.rows_changed = true;
        }
        if (lane.state == .gone) continue;
        const page = @min(report.at.frame / page_frames, lane.pages - 1);
        if (page == lane.playhead) continue;
        lane.playhead = page;
        self.arena.setPlayhead(l, page);
    }
}

/// What each lane does next, when nothing of it is in flight: the helper asked, an op
/// handed over, a page taken.
pub fn turn(self: *Loader) !void {
    // rows made since the last turn, published once
    for (&self.lane, 0..) |*lane, l| if (lane.rows_changed) {
        lane.rows_changed = false;
        self.details[l].publish(&lane.rows.view);
    };
    // files to let go of
    for (&self.closes) |*pending| {
        const file = pending.* orelse continue;
        switch (try self.all.submit(.{ .close = file }, .closed, deadline())) {
            .flying, .refused => pending.* = null,
            .full => {},
        }
    }
    for (&self.lane, 0..) |*lane, i| {
        const l: u8 = @intCast(i);
        if (lane.flying) continue;
        const next: struct { what: io.Who.What, op: files.Op } = switch (lane.state) {
            .empty, .gone => continue,
            .finding => {
                const s = @backingInt(lane.socket);
                // one finding a socket at a time: another lane's waits its turn
                if (self.finding[s] != null) continue;
                self.mounter.names[s].setAfter(lane.path[0..lane.path_len]);
                if (self.mounter.ask(.{ .first = lane.socket })) self.finding[s] = .{ .lane = l, .epoch = lane.epoch };
                continue;
            },
            .opening => .{ .what = .open, .op = .{ .open = .{ .volume = io.volumeOf(lane.socket), .path = lane.path[0..lane.path_len :0], .access = .read } } },
            .header => read: {
                const wanted = lane.header_read orelse continue;
                break :read .{ .what = .header, .op = .{ .read = .{ .file = lane.file.?, .offset = wanted.offset, .into = wanted.into } } };
            },
            .filling, .ready => read: {
                if (lane.fill == null) self.take(l);
                const fill = lane.fill orelse continue;
                const bytes = lane.info.bytesOf(fill.needs.first, fill.needs.count);
                // a page that needs none of the file (past its end) is made of nothing
                if (bytes.len == 0) {
                    self.make(l, 0);
                    continue;
                }
                break :read .{ .what = .page, .op = .{ .read = .{ .file = lane.file.?, .offset = bytes.offset, .into = lane.chunk[0..bytes.len] } } };
            },
        };
        switch (try self.all.submit(next.op, .{ .lane = .{ .lane = l, .epoch = lane.epoch, .what = next.what } }, deadline())) {
            .flying => lane.flying = true,
            // no room now: asked again next turn
            .full => {},
            .refused => |fault| self.done(l, lane.epoch, next.what, .{ .failed = fault }),
        }
    }
}

/// The window of a lane's rows has moved: its rows not made are made from the pages of
/// the window that are resident. One that is not is made when it is.
fn remake(self: *Loader, l: u8) void {
    const lane = &self.lane[l];
    const window_first = lane.rows.view.first * detail.row_frames;
    if (window_first >= lane.frames) return;
    const window_end = @min(@as(u64, lane.rows.view.first + config.waveform.detail_rows) * detail.row_frames, lane.frames);
    var p = window_first / page_frames;
    while (@as(u64, p) * page_frames < window_end) : (p += 1) {
        if (!lane.rows.wants(p)) continue;
        const n = @min(page_frames, lane.frames - p * page_frames);
        if (arena_module.read.run(Arena, self.arena, lane.loaded, p * page_frames, self.pcm[0..n]) != 0) continue;
        _ = lane.rows.page(p, self.pcm[0..n]);
    }
}

fn deadline() u64 {
    return os.sys.monotonicNs() + config.load.read_within_ms * std.time.ns_per_ms;
}

/// Take the page a lane wants most, in the arena: the first that is not resident from its
/// playhead on, or failing one there, the first from the track's start.
fn take(self: *Loader, l: u8) void {
    const lane = &self.lane[l];
    const p = lane.playhead;
    const ahead = self.arena.residentFrom(l, p, .forwards, lane.pages - p);
    const want: u32 = if (p + ahead < lane.pages) p + ahead else behind: {
        const from_start = self.arena.residentFrom(l, 0, .forwards, p);
        if (from_start == p) {
            // the whole track is resident
            if (!lane.whole) said: {
                lane.whole = true;
                const ms = (os.sys.monotonicNs() - lane.asked_ns) / std.time.ns_per_ms;
                if (ms == 0) break :said;
                log.info("lane {d}: the whole track resident {d} ms after it was asked: {d} bytes read, {d} kB/s", .{ l, ms, lane.read_bytes, lane.read_bytes / ms });
            }
            return;
        }
        break :behind from_start;
    };
    const ticket = switch (self.arena.take(l, want, .guaranteed)) {
        .fresh => |ticket| ticket,
        // being made already, or as many are being made as may be: asked again later
        .held, .filling, .later, .none => return,
        // the lane has every page it reserved: one beyond is had while one is free or
        // another lane holds more beyond its share. When neither, a page far behind the
        // playhead is demoted; the next turn's guaranteed take then gives up the lane's own
        // spare page farthest from the playhead, that one or one further off (the arena's
        // `giveUp`: a spare take never gives up the asker's own page)
        .over_reservation => switch (self.arena.take(l, want, .spare)) {
            .fresh => |ticket| ticket,
            .held, .filling, .later, .over_reservation => return,
            .none => {
                self.letGoBehind(l);
                return;
            },
        },
    };
    const needs = convert.needs(Arena, want, lane.info.rate, lane.info.frames);
    // a page whose file frames do not fit a chunk is not one this loader's sizes allow
    std.debug.assert(needs.count <= source_frames and @as(usize, needs.count) * lane.info.depth.frameBytes() <= config.load.chunk_bytes);
    lane.fill = .{ .ticket = ticket, .needs = needs };
}

/// A track longer than its lane may hold: the guaranteed page farthest behind the
/// playhead, beyond what is kept behind it, is made spare, so that the lane's next
/// guaranteed take is within its reservation and may give up a spare page of its own.
fn letGoBehind(self: *Loader, l: u8) void {
    const lane = &self.lane[l];
    const keep_from = lane.playhead -| config.load.behind_pages;
    var page: u32 = 0;
    while (page < keep_from) : (page += 1) {
        if (self.arena.classOf(l, page) == .guaranteed) return self.arena.demote(l, page);
    }
}

fn close(self: *Loader, file: files.File) void {
    for (&self.closes) |*pending| if (pending.* == null) {
        pending.* = file;
        return;
    };
    // more files to close than lanes can have had: a defect, and the file is left open
    log.err("a file could not be queued to be closed", .{});
}

fn track(self: *const Loader, lane: *const Lane) lane_module.Track {
    _ = self;
    return .{ .request = lane.request, .loaded = lane.loaded, .frames = lane.frames, .name = .of(lane.path[0..lane.path_len]) };
}

fn say(self: *Loader, l: u8, what: Said) void {
    self.said[l].publish(&what);
}

test "a page of the deepest file at the highest rate that loads fits a chunk, and its frames the staging" {
    const needs = convert.needs(Arena, 1, 96_000, std.math.maxInt(u32));
    try std.testing.expect(@as(usize, needs.count) * wav.Depth.s24.frameBytes() <= config.load.chunk_bytes);
    try std.testing.expect(needs.count <= source_frames);
}
