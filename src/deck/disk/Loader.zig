//! A lane's load, from the request to a track the deck can play: which file, its bytes read
//! through the load region's window, its header, the lane committed in the arena, its pages
//! made from the track's start, its overview and its detail rows, and what the lane says of
//! itself. The disk thread's: every function here is called on that thread, which hands it
//! each request, each op's result and the helper's answers, and calls `turn` once a turn
//! of its own.
//!
//! One load at a time holds the region (Colin, 2026-11-23): a second deck's load waits its
//! turn, saying `loading`. The region is a window of the file's bytes read ahead of the
//! decoder ("I would rather a window if that's feasible"): read front to back in large
//! reads, the bytes a page still needs moved to the window's start when there is no room.
//! As they arrive the header is parsed and the pages are made in order, so a track is ready
//! after its first pages. A track longer than its lane's share is refused: a track is
//! converted whole ("Yes for now"). When the track is whole the region's pages go back to
//! the kernel and the next load begins.
//!
//! Nothing here waits. A file is asked of through `files`; a name of the drive's root is
//! the helper's to find; a page is made within a turn's budget.
const std = @import("std");
const os = @import("os");
const board = @import("board");
const core = @import("zlktr_core");
const rt = core.rt;
const config = @import("../config.zig");
const files = @import("../files/root.zig");
const arena_module = @import("../arena/root.zig");
const codec = @import("../codec/root.zig");
const waveform = @import("../waveform/overview.zig");
const detail = @import("../waveform/detail.zig");
const engine = @import("../engine/root.zig");
const convert = @import("convert.zig");
const io = @import("io.zig");
const lane_module = @import("lane.zig");
const request_module = @import("request.zig");
const volume = @import("volume.zig");
const browser = @import("browser.zig");

const log = std.log.scoped(.disk);
const Socket = board.usb.Socket;
const sockets = board.usb.sockets;
const Arena = arena_module.Deck;
const Said = lane_module.Said;

const Loader = @This();

pub const lanes = Arena.lanes;
const page_frames = arena_module.read.pageFrames(Arena);

const Overview = waveform.Builder(Arena.max_track_pages, page_frames);
const Rows = detail.Builder(config.waveform.detail_rows, detail.row_frames, page_frames);

/// The most of a file's frames one page needs: a page at the highest rate taken, with the
/// conversion's reach either side (a test below holds it to that).
const source_most = 9 * 1024;

/// A compressed file's decoded frames held at once: what a page needs and one frame more,
/// so the frames a page needs are there with what the last frame decoded held past them.
const decoded_most = source_most + core.constants.audio.flac_max_block;

/// Where a lane's track is read from: a socket's drive, or the peer (Colin, 2026-11-23: LOAD
/// takes a peer's first loadable file).
pub const Source = union(enum) {
    drive: Socket,
    peer,

    pub fn volume(self: Source) files.Volume {
        return switch (self) {
            .drive => |socket| io.volumeOf(socket),
            .peer => io.peer,
        };
    }

    pub fn eql(a: Source, b: Source) bool {
        return switch (a) {
            .drive => |s| b == .drive and b.drive == s,
            .peer => b == .peer,
        };
    }
};

const Lane = struct {
    state: enum {
        /// Nothing loaded, nothing asked.
        empty,
        /// Asked, waiting for the region: another lane's load holds it.
        waiting,
        /// The next file is being found: its directory is listed.
        finding,
        /// The file is being opened.
        opening,
        /// Its bytes are arriving and its header is not yet known.
        reading,
        /// Committed in the arena: its pages are being made; not yet ready.
        filling,
        /// Ready: its first pages are made, and the rest are being made or are.
        ready,
        /// Its drive left before every page was made, or after: what is resident stays.
        gone,
    } = .empty,
    /// Counts every load and unload: an op's result carries the count it was asked under.
    epoch: u16 = 0,
    /// The asker's number for the load.
    request: u32 = 0,
    source: Source = .{ .drive = .usb_1 },
    /// A peer's library the file is found in: its uid as its directory names it.
    library: [16]u8 = undefined,
    library_len: u8 = 0,
    /// The file tried: its name in the drive's root.
    path: [config.browser.path_bytes:0]u8 = undefined,
    path_len: u16 = 0,
    /// A browser choice, held separately until the old load releases its borrowed path.
    chosen: ?struct { path: browser.Path, peer_epoch: u32 } = null,
    /// How many files have been tried, and why the last was not taken.
    tried: u8 = 0,
    last: core.Refusal = .unknown_item,
    /// The track's length in the arena's frames, and in pages.
    frames: u32 = 0,
    pages: u32 = 0,
    loaded: arena_module.Loaded = undefined,
    /// The page the deck's playhead is in.
    playhead: u32 = 0,
    /// When the load was asked: what the log says of how fast a drive fills a lane.
    asked_ns: u64 = 0,
    overview: Overview = .{},
    /// The detail rows around the playhead, and whether they changed since they were last
    /// published.
    rows: Rows = .{},
    rows_changed: bool = false,
    /// The next page of a moved window to make its rows from: the rows the window gained are
    /// made from what is resident a page at a time, within the turns' budget. Null when
    /// none is owed. Moved again, the window starts over from its own first page.
    remake_from: ?u32 = null,
};

/// The load that holds the region.
const Load = struct {
    lane: u8,
    file: ?files.File = null,
    /// The file's length as it was opened; the file's bytes the region holds, from `base`
    /// (at the region's start) to `arrived`, the next to be read.
    file_bytes: u64 = 0,
    base: u64 = 0,
    arrived: u64 = 0,
    /// No more of the file will arrive: all of it has, or its drive left, or its reads
    /// failed to the end of their tries.
    read_end: bool = false,
    /// An op of it is in flight: one at a time, and only its result clears this. `who` is
    /// who asked it, as `files` knows it.
    flying: bool = false,
    who: io.Who = .closed,
    /// Let go of with its op in flight: the op is to be given up (`Files.abandon`).
    abandon: bool = false,
    /// Let go of: its lane is no longer its. It holds the region, the listing and their
    /// files until the op in flight comes back, as the op borrows them (files/op.zig).
    over: bool = false,
    /// Reads that failed one after another.
    failures: u8 = 0,
    /// Its header, once parsed: the lane is committed from then.
    info: ?core.audio.Header = null,
    /// No page can be made until more of the file arrives.
    stalled: bool = false,
    /// A compressed file's decoding: the byte its next frame begins at, and the frames
    /// decoded and still held, `decoded_count` of them from the file's frame `decoded_from`.
    cursor: u64 = 0,
    decoded_from: u64 = 0,
    decoded_count: usize = 0,
    /// Every frame of it has been decoded.
    decoded_end: bool = false,
    /// An MP3's decoded samples still to pass over at its start: the encoder's delay and
    /// the decoder's.
    skip: u32 = 0,
    /// The next page of the track to make.
    next_page: u32 = 0,
    /// Samples a conversion made beyond full scale and held to it.
    clipped: u32 = 0,
    /// A peer's directory open while it is listed.
    listing: ?files.File = null,
    /// The picture embedded in the file, while it is still looked for.
    find: ?core.audio.picture.Find = null,
    /// The page being made, a block at a time across turns: its plan, its frames and its
    /// page of the arena.
    making: ?Making = null,
    /// What the load's work on the disk thread took, for the log.
    spent: Spent = .{},
};

/// A page of the load being made: what `convert.needs` gave for it, the frames it named (in
/// `staging` or `decoded`, untouched until the page is made), its page of the arena, and its
/// next block to make.
const Making = struct {
    page: u32,
    named: convert.Frames,
    source: []const [2]i32,
    ticket: arena_module.Ticket,
    block: u32 = 0,
};

/// Time a load's work took on the disk thread, by its part: what the log says of where a
/// load's time goes, for the measuring program's readings on the unit.
const Spent = struct {
    /// Its pages' frames had: unpacked, or decoded; and the longest one frame took to decode,
    /// the least that cannot be divided.
    decode_ns: u64 = 0,
    frame_most_ns: u64 = 0,
    /// Its pages made of them: stored, or converted.
    convert_ns: u64 = 0,
    /// Its pages read back and taken into the overview and the rows.
    waveform_ns: u64 = 0,
    /// The load window's bytes still to be used moved to its start: the time, how many
    /// times, and the bytes moved.
    window_ns: u64 = 0,
    window_moves: u32 = 0,
    window_moved: u64 = 0,
    /// The longest turn of the loader's work while it loaded: what a turn's budget comes to.
    turn_most_ns: u64 = 0,
};

arena: *Arena,
all: *io.Files,
/// Each socket's drive, as the thread holds it: read here, never changed.
drives: *const [sockets]volume.Drive,
/// What each lane says, its overview and its rows: published here.
said: *[lanes]rt.Published(Said),
overviews: *[lanes]rt.Published(waveform.Overview),
details: *[lanes]rt.Published(detail.Detail),
/// Each lane's picture, found in its file: published at its ready, and again when found later.
artworks: *[lanes]rt.Published(lane_module.Artwork),
/// The load in hand's picture as it is found: copied here, published at its ready.
art: lane_module.Artwork = .{},
/// The load region, mapped by the program: a window of a file's bytes, one load at a time.
region: []u8,
lane: [lanes]Lane = @splat(.{}),
/// The load that holds the region, and the lanes waiting for it, first asked first.
active: ?Load = null,
queue: [lanes]u8 = undefined,
queued: u8 = 0,
/// Whether the peer's files may be read: the disk thread says.
peer_present: bool = false,
peer_epoch: u32 = 0,
/// A directory's entries as listed, to find a file in: a buffer's worth at a time.
listing: [config.load.listing_bytes]u8 = undefined,
/// The directory being listed, while its open is in flight.
listing_path: [32:0]u8 = undefined,
/// The name found so far in the directory being listed: the first, in the order of the
/// names' bytes, after the one last tried. None while `best_len` is 0.
best: [files.op.name_bytes]u8 = undefined,
best_len: u16 = 0,
/// Files to be let go of when the files' table has room for the op.
closes: [2 * lanes]?files.File = @splat(null),
/// A page's file frames, between the region's bytes and the page made; and the page's own
/// frames, for its overview. Used within one call.
staging: [source_most][2]i32 = undefined,
pcm: [page_frames][2]f32 = undefined,
/// A compressed file's decoded frames, at 24-bit scale, and the block one frame is decoded
/// into: the load's, used by one load at a time.
decoded: [decoded_most][2]i32 = undefined,
block: codec.flac.Block = undefined,
mp3: codec.mp3.Decoder = .{},

/// Make the loader's value, in place. Every lane says it is empty.
pub fn init(self: *Loader, arena: *Arena, all: *io.Files, drives: *const [sockets]volume.Drive, said: *[lanes]rt.Published(Said), overviews: *[lanes]rt.Published(waveform.Overview), details: *[lanes]rt.Published(detail.Detail), artworks: *[lanes]rt.Published(lane_module.Artwork), region: []u8) void {
    self.* = .{ .arena = arena, .all = all, .drives = drives, .said = said, .overviews = overviews, .details = details, .artworks = artworks, .region = region };
    for (0..lanes) |l| {
        self.say(@intCast(l), .empty);
        self.overviews[l].publish(&self.lane[l].overview.view);
        self.details[l].publish(&self.lane[l].rows.view);
    }
}

/// Whether any lane holds or is loading a track: the thread then looks again on its tick,
/// for a deck's playhead and what is owed.
pub fn holding(self: *const Loader) bool {
    for (&self.lane) |*l| if (l.state != .empty) return true;
    for (self.closes) |c| if (c != null) return true;
    return false;
}

/// Whether a load is reading a socket's drive now: a write to it waits.
pub fn reading(self: *const Loader, socket: Socket) bool {
    const load = self.active orelse return false;
    return self.lane[load.lane].source.eql(.{ .drive = socket }) and (!load.read_end or load.flying);
}

/// Whether there is work to do now: a moved window's rows, a page being made, or one that
/// could be. The thread then turns again at once, not on a tick.
pub fn busy(self: *const Loader) bool {
    for (&self.lane) |*l| if (l.remake_from != null) return true;
    const load = self.active orelse return false;
    if (load.over or load.info == null) return false;
    if (load.making != null) return true;
    return !load.stalled and load.next_page < self.lane[load.lane].pages;
}

/// A request of the controls thread.
pub fn request(self: *Loader, asked: request_module.Request) void {
    switch (asked) {
        .load => |r| {
            std.debug.assert(r.choice == null); // the disk thread resolves browser rows
            const l = lane_module.of(r.deck, 0);
            // a lane that holds a track lets it go first
            self.unload(l);
            const lane = &self.lane[l];
            lane.request = r.request;
            lane.tried = 0;
            // why, should the root hold no file at all: what LOAD names is not there
            lane.last = .unknown_item;
            lane.path_len = 0;
            lane.chosen = null;
            lane.asked_ns = os.sys.monotonicNs();
            lane.state = .waiting;
            self.queue[self.queued] = l;
            self.queued += 1;
            self.say(l, .{ .loading = .{ .request = r.request } });
        },
        .unload => |r| self.unload(lane_module.of(r.deck, 0)),
        .browse => unreachable, // the disk thread owns the navigator
    }
}

/// A displayed file chosen for this deck. It is copied before the browser can change;
/// failure of this file never falls through to another file in the directory.
pub fn loadPath(self: *Loader, deck: board.Deck, request_id: u32, path: *const browser.Path) void {
    self.request(.{ .load = .{ .deck = deck, .request = request_id } });
    self.lane[lane_module.of(deck, 0)].chosen = .{ .path = path.*, .peer_epoch = self.peer_epoch };
}

/// The lane lets go of whatever it has: its pages are free, its load is ended, and a
/// result still to come for it reaches nothing.
fn unload(self: *Loader, l: u8) void {
    const lane = &self.lane[l];
    if (lane.state == .empty) return;
    lane.epoch +%= 1;
    if (self.active) |load| if (load.lane == l and !load.over) self.endLoad();
    // out of the queue, the rest keeping their order
    var kept: u8 = 0;
    for (self.queue[0..self.queued]) |q| if (q != l) {
        self.queue[kept] = q;
        kept += 1;
    };
    self.queued = kept;
    switch (lane.state) {
        .filling, .ready, .gone => self.arena.release(l),
        .empty, .waiting, .finding, .opening, .reading => {},
    }
    lane.overview.clear();
    self.overviews[l].publish(&lane.overview.view);
    lane.rows.clear();
    lane.rows_changed = false;
    lane.remake_from = null;
    self.details[l].publish(&lane.rows.view);
    lane.state = .empty;
    self.say(l, .empty);
}

/// The load that holds the region is over. An op of it still in flight borrows the region,
/// the listing or a path until its result, which ends the load (`finish`); a new load
/// waits for that, and nothing of it is touched before.
fn endLoad(self: *Loader) void {
    const load = if (self.active) |*a| a else return;
    load.over = true;
    load.find = null;
    // a page half made is not going to be: its page of the arena is free again
    if (load.making) |m| _ = self.arena.abandon(m.ticket);
    load.making = null;
    if (!load.flying) return self.finish();
    // its op in flight is wanted no more: given up at the loader's next turn (`advance`),
    // so that the region is the next load's when the op's result comes, and not at a
    // read's deadline
    load.abandon = true;
}

/// The load over and nothing of it in flight: its files let go, the region's pages given
/// back to the kernel, and the next waiting lane's turn.
fn finish(self: *Loader) void {
    const load = self.active.?;
    std.debug.assert(load.over and !load.flying);
    if (load.file) |file| self.close(file);
    if (load.listing) |file| self.close(file);
    // the pages the window's bytes were had in, to their last whole page: never more than
    // the file's bytes read, however far the window was moved
    const used = std.mem.alignForward(usize, @intCast(@min(load.arrived, self.region.len)), std.heap.page_size_min);
    if (used != 0) os.sys.forgetPages(self.region[0..@min(used, self.region.len)]);
    self.active = null;
}

/// Nothing more of the load's file is to be read: it is let go of now, or when the read
/// in flight comes back.
fn readEnded(self: *Loader, load: *Load) void {
    load.read_end = true;
    if (load.flying) return;
    if (load.file) |file| self.close(file);
    load.file = null;
}

/// A drive is leaving: what was loaded from it is gone, and a load from it is refused or
/// goes on with the bytes that arrived.
pub fn left(self: *Loader, source: Source) void {
    if (self.active) |*load| if (!load.over) {
        const lane = &self.lane[load.lane];
        if (lane.source.eql(source)) switch (lane.state) {
            .finding, .opening, .reading => {
                const asked = lane.request;
                const l = load.lane;
                self.unload(l);
                self.say(l, .{ .refused = .{ .request = asked, .why = .no_stick } });
            },
            // nothing more arrives: what has is made into pages, and the lane is gone at
            // the first page it does not hold. A read in flight still comes back, given up
            // by `Files` as the volume leaves.
            .filling, .ready => self.readEnded(load),
            .empty, .waiting, .gone => {},
        };
    };
    for (&self.lane, 0..) |*lane, i| {
        if (!lane.source.eql(source)) continue;
        const holds_region = if (self.active) |load| load.lane == i and !load.over else false;
        if (holds_region) continue;
        if (lane.state == .ready) {
            lane.state = .gone;
            self.say(@intCast(i), .{ .gone = self.track(lane) });
        }
    }
}

/// The peer's files may be read now, or may not: the disk thread says. Going, what was
/// loaded from it is gone as a pulled drive's is.
pub fn peerPresent(self: *Loader, present: bool) void {
    if (self.peer_present != present) self.peer_epoch +%= 1;
    self.peer_present = present;
    if (!present) self.left(.peer);
}

/// Some of a directory's entries, listed: the best of them kept. In a peer's `lib/`, the
/// first library, by its directory's name; in a library's `audio/` and in a drive's root,
/// the first file after the one last tried, in the order of the names' bytes. A directory
/// has no order of its own, so every entry is looked at.
fn listed(self: *Loader, l: u8, entries: []const u8) void {
    const lane = &self.lane[l];
    const in_lib = lane.source == .peer and lane.library_len == 0;
    // the name last tried: what the next is after
    const after: []const u8 = if (in_lib) "" else after: {
        const tried = lane.path[0..lane.path_len];
        break :after if (std.mem.lastIndexOfScalar(u8, tried, '/')) |slash| tried[slash + 1 ..] else tried;
    };
    var at: usize = 0;
    while (core.listing.next(entries, &at) catch null) |entry| {
        if (in_lib != entry.directory or entry.name.len == 0 or entry.name.len > self.best.len) continue;
        if (!in_lib and std.mem.order(u8, entry.name, after) != .gt) continue;
        if (in_lib and entry.name.len > lane.library.len) continue;
        if (self.best_len != 0 and std.mem.order(u8, entry.name, self.best[0..self.best_len]) != .lt) continue;
        @memcpy(self.best[0..entry.name.len], entry.name);
        self.best_len = @intCast(entry.name.len);
    }
}

/// The directory is listed to its end: the name found is the file tried next, or, in a
/// peer's `lib/`, the library whose audio is listed next.
fn found(self: *Loader, l: u8) void {
    const lane = &self.lane[l];
    if (self.best_len == 0) return self.refuse(l, lane.last);
    const name = self.best[0..self.best_len];
    switch (lane.source) {
        .peer => {
            if (lane.library_len == 0) {
                @memcpy(lane.library[0..name.len], name);
                lane.library_len = @intCast(name.len);
                // the library's audio is listed next, at the lane's next turn
                return;
            }
            const path = std.fmt.bufPrint(&lane.path, "lib/{s}/audio/{s}", .{ lane.library[0..lane.library_len], name }) catch return self.refuse(l, lane.last);
            lane.path[path.len] = 0;
            lane.path_len = @intCast(path.len);
        },
        .drive => {
            @memcpy(lane.path[0..name.len], name);
            lane.path[name.len] = 0;
            lane.path_len = @intCast(name.len);
        },
    }
    lane.tried += 1;
    lane.state = .opening;
}

/// The result of an op of a lane's: of the load that holds the region, which has one op in
/// flight at a time and holds the region until it comes back.
pub fn done(self: *Loader, l: u8, epoch: u16, what: io.Who.What, result: files.Done) void {
    const lane = &self.lane[l];
    const load = &self.active.?;
    std.debug.assert(load.lane == l);
    load.flying = false;
    if (load.over) {
        // for a load let go of: a file its op opened is let go of too, and the region is
        // free for the next
        if (result == .opened) self.close(result.opened.file);
        return self.finish();
    }
    // a lane's load is let go of whenever its count moves
    std.debug.assert(epoch == lane.epoch);
    switch (what) {
        .open => switch (result) {
            .opened => |opened| {
                load.file = opened.file;
                // an empty file has nothing to read and nothing to wait for
                if (opened.bytes == 0) return self.reject(l, .empty);
                load.file_bytes = opened.bytes;
                load.base = 0;
                load.arrived = 0;
                load.read_end = false;
                load.failures = 0;
                load.info = null;
                lane.state = .reading;
            },
            else => self.reject(l, .open_failed),
        },
        .read => switch (result) {
            .read => |n| {
                load.arrived += n;
                load.failures = 0;
                load.stalled = false;
                // fewer than asked only at the file's end: `Files` asks on after a short read;
                // and nothing more is read once its drive has left
                if (n == 0 or load.arrived >= load.file_bytes or load.read_end) self.readEnded(load);
                if (load.info == null) self.parse(l);
                if (self.active != null and self.active.?.info != null) self.look(l);
            },
            .failed => |fault| self.readFailed(l, fault),
            .opened, .listed, .wrote, .ok => self.readFailed(l, .refused),
        },
        .list_open => switch (result) {
            .opened => |opened| {
                load.listing = opened.file;
                self.ask(l, .list_read, .{ .list = .{ .file = opened.file, .into = &self.listing } }) catch return self.refuse(l, .read_failed);
            },
            // no library, or none with audio: nothing of the volume is loaded
            else => self.refuse(l, lane.last),
        },
        .list_read => switch (result) {
            // some of its entries, and the ones after them asked for; none: its end
            .listed => |n| if (n != 0) {
                self.listed(l, self.listing[0..n]);
                self.ask(l, .list_read, .{ .list = .{ .file = load.listing.?, .into = &self.listing } }) catch return self.refuse(l, .read_failed);
            } else {
                self.close(load.listing.?);
                load.listing = null;
                self.found(l);
            },
            else => {
                if (load.listing) |file| self.close(file);
                load.listing = null;
                self.refuse(l, .read_failed);
            },
        },
    }
}

/// A read of the file failed: asked again; after `config.load.read_tries` one after
/// another, nothing more arrives.
fn readFailed(self: *Loader, l: u8, why: files.op.Fault) void {
    const load = &self.active.?;
    // its drive left while the read was in flight: nothing more was to be read
    if (load.read_end) return self.readEnded(load);
    load.failures += 1;
    log.warn("lane {d}: the file's bytes from {d} not read ({t}), try {d} of {d}", .{ l, load.arrived, why, load.failures, config.load.read_tries });
    if (load.failures < config.load.read_tries) return;
    // the drive's condition, not the program's: a warning
    log.warn("lane {d}: {d} reads failed one after another", .{ l, load.failures });
    if (load.info == null) return self.reject(l, .read_failed);
    self.readEnded(load);
}

/// The picture embedded in the file looked for in what has arrived: found, copied into the
/// load's slot; a chunk after the audio waited for until its bytes arrive, or the file ends.
fn look(self: *Loader, l: u8) void {
    const load = &self.active.?;
    const find = if (load.find) |*f| f else return;
    const source: Arrived = .{ .bytes = self.region[0..@intCast(load.arrived - load.base)], .base = load.base, .file_bytes = load.file_bytes, .read_end = load.read_end };
    switch (find.step(source, load.file_bytes, &self.art.bytes)) {
        .jpeg => |n| {
            self.art.len = @intCast(n);
            load.find = null;
            // ready already: what is found late is published now
            if (self.lane[l].state == .ready) self.showArt(l);
        },
        .none => load.find = null,
        // no more will arrive: what was not held is not there
        .wait => if (load.read_end) {
            load.find = null;
        },
    }
}

/// The lane's picture published, as far as it is found: none until one is.
fn showArt(self: *Loader, l: u8) void {
    self.art.of = self.lane[l].loaded;
    self.artworks[l].publish(&self.art);
}

/// What has arrived of the file, for its header's parser: a read past what has arrived
/// fails, to be tried again when more has, until no more will.
const Arrived = struct {
    bytes: []const u8,
    /// The file's offset `bytes` starts at: what is before it has been let go.
    base: u64 = 0,
    file_bytes: u64,
    read_end: bool,

    pub fn readAt(self: Arrived, offset: u64, buffer: []u8) error{ReadFailed}!usize {
        if (offset >= self.file_bytes) return 0;
        const want: usize = @intCast(@min(buffer.len, self.file_bytes - offset));
        if (offset < self.base) return error.ReadFailed;
        const at: usize = @intCast(offset - self.base);
        if (at + want > self.bytes.len) {
            if (!self.read_end) return error.ReadFailed;
            if (at >= self.bytes.len) return 0;
            const have = self.bytes.len - at;
            @memcpy(buffer[0..have], self.bytes[at..][0..have]);
            return have;
        }
        @memcpy(buffer[0..want], self.bytes[at..][0..want]);
        return want;
    }
};

/// Run the header's parser over what has arrived of the file.
fn parse(self: *Loader, l: u8) void {
    const lane = &self.lane[l];
    const load = &self.active.?;
    // the window still starts at the file's start: nothing is moved before the header is
    // known
    std.debug.assert(load.base == 0);
    const source: Arrived = .{ .bytes = self.region[0..@intCast(load.arrived)], .file_bytes = load.file_bytes, .read_end = load.read_end };
    const info = core.audio.parse(source) catch |e| {
        // the parser wanted bytes that have not arrived: it is run again when more have,
        // unless the window is full of what is before the audio
        if (e == error.ReadFailed) {
            if (load.arrived < self.region.len) return;
            log.warn("lane {d}: {s} has more than the load window's {d} bytes before its audio: not loaded", .{ l, lane.path[0..lane.path_len], self.region.len });
            return self.reject(l, .incomplete);
        }
        return self.reject(l, core.audio.refusal(e));
    };
    if (!convert.takes(info.rate())) return self.reject(l, .unsupported_rate);
    // where its audio begins, which need not have arrived: a parser passes over the last
    // block before the audio by its length, unread
    const audio_offset = info.audioOffset();
    if (audio_offset > load.file_bytes) return self.reject(l, .incomplete);
    // its length in the arena's frames, by the one conversion every program shares
    const converted = core.units.framesAt(info.frames(), info.rate(), convert.rate);
    if (converted == 0) return self.reject(l, .empty);
    if (converted > config.arena.max_track_frames) return self.reject(l, .too_long);
    const frames: u32 = @intCast(converted);
    const pages = std.math.divCeil(u32, frames, page_frames) catch unreachable;
    // converted whole: a track its lane cannot hold whole is not loaded
    if (pages > Arena.share) return self.refuse(l, .too_long);
    // the one point the lane is committed: everything that could refuse it has been asked
    switch (self.arena.reserve(l, pages)) {
        .reserved => {},
        .out_of_memory, .below_use => return self.refuse(l, .out_of_memory),
    }
    load.info = info;
    load.next_page = 0;
    load.find = .of(info);
    self.art.len = 0;
    load.clipped = 0;
    load.stalled = false;
    load.cursor = switch (info) {
        .flac, .mp3 => audio_offset,
        .pcm => 0,
    };
    load.skip = switch (info) {
        .mp3 => |m| m.skip,
        .flac, .pcm => 0,
    };
    if (info == .mp3) self.mp3.init();
    load.decoded_from = 0;
    load.decoded_count = 0;
    load.decoded_end = false;
    lane.frames = frames;
    lane.pages = pages;
    lane.loaded = self.arena.loaded(l);
    lane.playhead = 0;
    self.arena.setPlayhead(l, 0);
    lane.overview.begin(lane.loaded, frames);
    self.overviews[l].publish(&lane.overview.view);
    lane.rows.begin(lane.loaded, frames);
    lane.rows_changed = false;
    lane.remake_from = null;
    self.details[l].publish(&lane.rows.view);
    lane.state = .filling;
    log.info("lane {d}: {s}: {t}, {d} frames at {d} Hz, {?d} bits: {d} pages", .{ l, lane.path[0..lane.path_len], std.meta.activeTag(info), info.frames(), info.rate(), info.bits(), pages });
}

/// The file tried is not one the loader takes: the next of the drive's root is tried.
fn reject(self: *Loader, l: u8, why: core.Refusal) void {
    const lane = &self.lane[l];
    if (lane.chosen != null) return self.refuse(l, why);
    lane.last = why;
    const load = &self.active.?;
    if (load.file) |file| self.close(file);
    load.* = .{ .lane = l };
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

/// Whether a page's source frames could be had: had, here; not until more of the file
/// arrives; not within this turn's budget, to go on with at the next; or never, the file's
/// bytes ending before them.
const Supply = union(enum) { ready: []const [2]i32, wait, later, lost };

/// A page's source frames, `needs`: unpacked from the window into `staging` for samples
/// that lie as they are, decoded in order into `decoded` for a compressed file. They stay
/// where they are until the next page's are asked for.
fn supply(self: *Loader, load: *Load, header: core.audio.Header, needs: convert.Frames, until: u64) Supply {
    switch (header) {
        .pcm => |info| {
            const bytes = info.bytesOf(needs.first, needs.count);
            const end = bytes.offset + bytes.len;
            if (end > load.arrived) {
                if (!load.read_end) return .wait;
                // nothing more arrives, and the file had more than this: the drive left, or
                // its reads failed to the end
                if (load.arrived < load.file_bytes) return .lost;
            }
            // what the file ends short of its header's word is silence: of a page past its
            // end, every frame, and nothing of the window is read for it
            const have: usize = @intCast(@min(end, load.arrived) -| bytes.offset);
            const held: []const u8 = if (have == 0) &.{} else self.region[@intCast(bytes.offset - load.base)..][0..@intCast(@min(have, bytes.len))];
            const out = self.staging[0..needs.count];
            codec.pcm.unpack(info, held, out);
            return .{ .ready = out };
        },
        .flac, .mp3 => return self.decode(load, header, needs, until),
    }
}

/// A compressed file's frames for a page: what is held of frames before them let go, its
/// frames decoded from the window in order until they reach the page's last, a frame at a
/// time within the turn's budget, and the page's frames where they are held. A frame not
/// wholly arrived waits for more of the file.
fn decode(self: *Loader, load: *Load, header: core.audio.Header, needs: convert.Frames, until: u64) Supply {
    if (needs.count == 0) return .{ .ready = &.{} };
    // the frames before this page's first are no page's from here
    if (needs.first > load.decoded_from) {
        const drop: usize = @intCast(@min(needs.first - load.decoded_from, load.decoded_count));
        std.mem.copyForwards([2]i32, self.decoded[0 .. load.decoded_count - drop], self.decoded[drop..load.decoded_count]);
        load.decoded_from += drop;
        load.decoded_count -= drop;
    }
    const end = @as(u64, needs.first) + needs.count;
    while (load.decoded_from + load.decoded_count < end and !load.decoded_end) {
        const began = os.sys.monotonicNs();
        const one = self.decodeOne(load, header);
        const now = os.sys.monotonicNs();
        load.spent.frame_most_ns = @max(load.spent.frame_most_ns, now - began);
        switch (one) {
            .more => if (now >= until and load.decoded_from + load.decoded_count < end) return .later,
            .wait => return .wait,
            .lost => return .lost,
            // the file ends before its header's length: what it does not hold is silence
            .end => load.decoded_end = true,
        }
    }
    // past the frames the file holds, once no more will come: silence, held as the rest are
    if (load.decoded_from + load.decoded_count < end) {
        std.debug.assert(load.decoded_end);
        if (load.decoded_count == 0) load.decoded_from = needs.first;
        const short_by: usize = @intCast(end - (load.decoded_from + load.decoded_count));
        @memset(self.decoded[load.decoded_count..][0..short_by], .{ 0, 0 });
        load.decoded_count += short_by;
    }
    return .{ .ready = self.decoded[@intCast(needs.first - load.decoded_from)..][0..needs.count] };
}

/// What decoding one frame came to: its samples held, or more of the file wanted, or no more
/// to be had (its drive left, or a frame that does not decode), or the file's end.
const One = enum { more, wait, lost, end };

/// The next frame of a compressed file decoded from the window, its samples added to those
/// held, at 24-bit scale.
fn decodeOne(self: *Loader, load: *Load, header: core.audio.Header) One {
    // the audio's start not arrived yet: the bytes before it are read through, and kept
    // while the picture is looked for in them
    if (load.cursor > load.arrived) return self.short(load);
    std.debug.assert(load.base <= load.cursor);
    const at: usize = @intCast(load.cursor - load.base);
    const bytes = self.region[at..@intCast(load.arrived - load.base)];
    switch (header) {
        .pcm => unreachable,
        .flac => |info| {
            const frame = codec.flac.decode(&info, bytes, &self.block) catch |e| switch (e) {
                error.Truncated => return self.short(load),
                error.BadFrame, error.BadChecksum, error.Mismatch => {
                    log.warn("lane {d}: the frame at byte {d} does not decode ({t}): nothing more of the file is read", .{ load.lane, load.cursor, e });
                    return .lost;
                },
            };
            load.cursor += frame.bytes;
            if (load.decoded_count == 0) load.decoded_from = frame.first;
            // frames come in order, each where the last ended
            if (frame.first != load.decoded_from + load.decoded_count or load.decoded_count + frame.samples > self.decoded.len) {
                log.warn("lane {d}: the frame at byte {d} is not where the last ended: nothing more of the file is read", .{ load.lane, load.cursor });
                return .lost;
            }
            const scale: i32 = if (info.depth == .s16) 256 else 1;
            for (self.decoded[load.decoded_count..][0..frame.samples], self.block[0][0..frame.samples], self.block[1][0..frame.samples]) |*f, on_left, on_right| {
                f.* = .{ on_left * scale, on_right * scale };
            }
            load.decoded_count += frame.samples;
            if (frame.first + frame.samples >= info.frames) load.decoded_end = true;
            return .more;
        },
        .mp3 => |info| {
            const frame = self.mp3.frame(bytes, load.read_end) orelse return self.short(load);
            load.cursor += frame.bytes;
            // bytes passed over that held no frame
            if (frame.samples == 0) return .more;
            // the encoder's delay and the decoder's, at the start, are no part of the track
            const skipped = @min(load.skip, frame.samples);
            load.skip -= skipped;
            const n = frame.samples - skipped;
            if (load.decoded_count + n > self.decoded.len) {
                log.warn("lane {d}: the frame at byte {d} gives more than is held: nothing more of the file is read", .{ load.lane, load.cursor });
                return .lost;
            }
            for (self.decoded[load.decoded_count..][0..n], skipped..) |*f, i| {
                // one channel is both
                const first_channel = self.mp3.pcm[i * frame.channels];
                const last_channel = self.mp3.pcm[i * frame.channels + frame.channels - 1];
                f.* = .{ toSample(first_channel, &load.clipped), toSample(last_channel, &load.clipped) };
            }
            load.decoded_count += n;
            if (load.decoded_from + load.decoded_count >= info.frames) load.decoded_end = true;
            return .more;
        },
    }
}

/// The window ends inside a frame: more of the file is wanted, or there is no more of it,
/// or the file ends there.
fn short(self: *const Loader, load: *const Load) One {
    _ = self;
    if (!load.read_end) return .wait;
    if (load.arrived < load.file_bytes) return .lost;
    return .end;
}

/// A decoded sample, between -1 and 1, at 24-bit scale: one beyond full scale is held to it
/// and counted.
fn toSample(x: f32, clipped: *u32) i32 {
    const scaled = @round(x * 8_388_608.0);
    if (scaled > 8_388_607.0) {
        clipped.* +|= 1;
        return 8_388_607;
    }
    if (scaled < -8_388_608.0) {
        clipped.* +|= 1;
        return -8_388_608;
    }
    return @intFromFloat(scaled);
}

/// Pages of the load that holds the region, in order from its next, as many as have their
/// bytes and the turn's budget allows. A page is made a block at a time and its frames
/// decoded a frame at a time, the budget looked at between them: a page goes on being made
/// at the next turn, and is published when it is whole.
fn makePages(self: *Loader, until: u64) void {
    const load = if (self.active) |*a| a else return;
    const info = load.info orelse return;
    const l = load.lane;
    const lane = &self.lane[l];
    const blocks = convert.blocksOf(Arena, info.rate());
    while (true) {
        if (load.making == null) {
            if (load.next_page >= lane.pages) return;
            const p = load.next_page;
            // the page's plan, worked once
            const named = convert.needs(Arena, p, info.rate(), @intCast(info.frames()));
            const began = os.sys.monotonicNs();
            const supplied = self.supply(load, info, named, until);
            load.spent.decode_ns += os.sys.monotonicNs() - began;
            const source = switch (supplied) {
                .ready => |frames| frames,
                .wait => {
                    load.stalled = true;
                    return;
                },
                .later => return,
                .lost => return self.lost(l),
            };
            const ticket = switch (self.arena.take(l, p, .guaranteed)) {
                .fresh => |ticket| ticket,
                // being made already, or as many are being made as may be: asked again later
                .held, .filling, .later, .none, .over_reservation => return,
            };
            load.making = .{ .page = p, .named = named, .source = source, .ticket = ticket };
        }
        const making = &load.making.?;
        const page = self.arena.bytes(making.ticket) orelse {
            load.making = null;
            return;
        };
        var began = os.sys.monotonicNs();
        while (making.block < blocks) {
            load.clipped +|= convert.make(Arena, page, making.source, making.named, making.page, making.block, info.rate(), @intCast(info.frames())).clipped;
            making.block += 1;
            if (making.block == blocks) break;
            const now = os.sys.monotonicNs();
            if (now >= until) {
                load.spent.convert_ns += now - began;
                return;
            }
        }
        const p = making.page;
        const ticket = making.ticket;
        load.making = null;
        var now = os.sys.monotonicNs();
        load.spent.convert_ns += now - began;
        began = now;
        const here = @min(page_frames, lane.frames - p * page_frames);
        arena_module.sample.load(self.pcm[0..here], page, 0);
        // the page first: whoever reads the overview or the rows finished finds its frames
        _ = self.arena.publish(ticket);
        if (lane.overview.page(p, self.pcm[0..here])) self.overviews[l].publish(&lane.overview.view);
        if (lane.rows.page(p, self.pcm[0..here])) lane.rows_changed = true;
        now = os.sys.monotonicNs();
        load.spent.waveform_ns += now - began;
        load.next_page += 1;
        if (lane.state == .filling and load.next_page >= @min(lane.pages, config.load.ready_pages)) {
            lane.state = .ready;
            self.say(l, .{ .ready = self.track(lane) });
            self.showArt(l);
            log.info("lane {d}: ready {d} ms after it was asked, {d} of the file's bytes read", .{ l, (now - lane.asked_ns) / std.time.ns_per_ms, load.arrived });
        }
        if (load.next_page == lane.pages) {
            const ms = @max((now - lane.asked_ns) / std.time.ns_per_ms, 1);
            log.info("lane {d}: the whole track resident {d} ms after it was asked: {d} bytes read, {d} kB/s", .{ l, ms, load.arrived, load.arrived / ms });
            const spent = load.spent;
            log.info("lane {d}: on the disk thread: decoding {d} ms (its longest frame {d} us), making the pages {d} ms, the waveforms {d} ms, moving the load window {d} ms ({d} times, {d} kB); its longest turn {d} us", .{ l, spent.decode_ns / std.time.ns_per_ms, spent.frame_most_ns / std.time.ns_per_us, spent.convert_ns / std.time.ns_per_ms, spent.waveform_ns / std.time.ns_per_ms, spent.window_ns / std.time.ns_per_ms, spent.window_moves, spent.window_moved / 1000, spent.turn_most_ns / std.time.ns_per_us });
            if (load.clipped != 0) log.info("lane {d}: {d} samples held to full scale", .{ l, load.clipped });
            return self.endLoad();
        }
        if (now >= until) return;
    }
}

/// A lane's drive is no longer read from, its track not whole: what is resident plays on.
fn lost(self: *Loader, l: u8) void {
    const lane = &self.lane[l];
    self.endLoad();
    switch (lane.state) {
        .filling, .ready => {
            lane.state = .gone;
            self.say(l, .{ .gone = self.track(lane) });
            log.info("lane {d}: its drive is not read from any more: what is resident plays on", .{l});
        },
        else => {},
    }
}

/// Where each deck's playhead is, from what the decks publish: a lane's detail rows are
/// those around it, and the arena keeps what is nearest it. A window that moves owes the
/// rows it gained, made in the turns' budget (`remakeRows`).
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
        if (lane.rows.follow(report.at.frame / detail.row_frames)) {
            // what the window it left still owed is no row of this one's
            const window_first = lane.rows.view.first * detail.row_frames;
            lane.remake_from = if (window_first < lane.frames) window_first / page_frames else null;
            lane.rows_changed = true;
        }
        const page = @min(report.at.frame / page_frames, lane.pages - 1);
        if (page == lane.playhead) continue;
        lane.playhead = page;
        self.arena.setPlayhead(l, page);
    }
}

/// What the loader does next: files let go of, the next load begun, the rows moved windows
/// owe, the load in hand asked of its drive and its pages made, the rows made published.
/// The rows and the pages share one budget, `config.load.turn_budget_us`, looked at between
/// a page's blocks, its decoded frames and the rows' pages.
pub fn turn(self: *Loader) !void {
    // files to let go of
    for (&self.closes) |*pending| {
        const file = pending.* orelse continue;
        switch (try self.all.submit(.{ .close = file }, .closed, deadline())) {
            .flying, .refused => pending.* = null,
            .full => {},
        }
    }
    if (self.active == null) self.begin();
    const began = os.sys.monotonicNs();
    const until = began + config.load.turn_budget_us * std.time.ns_per_us;
    // a moved window's rows first: they are on the screen now, where a hand moved the
    // playhead; the load's pages are behind what plays
    self.remakeRows(until);
    try self.advance(until);
    // rows made this turn, published once
    for (&self.lane, 0..) |*lane, l| if (lane.rows_changed) {
        lane.rows_changed = false;
        self.details[l].publish(&lane.rows.view);
    };
    if (self.active) |*load| load.spent.turn_most_ns = @max(load.spent.turn_most_ns, os.sys.monotonicNs() - began);
}

/// The load that holds the region moved on: asked of its drive, and its pages made.
fn advance(self: *Loader, until: u64) !void {
    const load = if (self.active) |*a| a else return;
    // let go of, and waiting for its op's result: nothing more is asked of it, and the op
    // is given up, once
    if (load.over) {
        if (load.abandon) {
            load.abandon = false;
            try self.all.abandon(load.who, os.sys.monotonicNs());
        }
        return;
    }
    const l = load.lane;
    const lane = &self.lane[l];
    switch (lane.state) {
        // the directory the next file is found in is listed through `files`, a drive's as a
        // peer's: a drive's root; a peer's libraries first, then its library's audio
        .finding => if (!load.flying) {
            if (load.listing) |file| {
                // its directory is open and no list of it is in flight: the last one asked
                // found no room (`ask`, on `.full`), and is asked again
                try self.ask(l, .list_read, .{ .list = .{ .file = file, .into = &self.listing } });
            } else {
                // the path is kept in the loader's value: a request borrows it until its result
                const path: files.Path = switch (lane.source) {
                    .drive => files.op.root,
                    .peer => if (lane.library_len == 0) "lib" else std.fmt.bufPrintSentinel(&self.listing_path, "lib/{s}/audio", .{lane.library[0..lane.library_len]}, 0) catch unreachable,
                };
                self.best_len = 0;
                try self.ask(l, .list_open, .{ .open = .{ .volume = lane.source.volume(), .path = path, .access = .directory } });
            }
        },
        .opening => if (!load.flying) {
            try self.ask(l, .open, .{ .open = .{ .volume = lane.source.volume(), .path = lane.path[0..lane.path_len :0], .access = .read } });
        },
        .reading, .filling, .ready => {
            if (!load.flying and !load.read_end) if (load.file) |file| {
                const free = self.room(load);
                if (free == 0 and load.stalled) {
                    // the window full of bytes a page needs, and no page made of them: no
                    // read could change that
                    log.warn("lane {d}: the load window's {d} bytes from byte {d} make no page", .{ l, self.region.len, load.base });
                    return self.lost(l);
                }
                if (free != 0) {
                    const at: usize = @intCast(load.arrived - load.base);
                    const want: usize = @intCast(@min(config.load.read_bytes, free, load.file_bytes - load.arrived));
                    if (want != 0) try self.ask(l, .read, .{ .read = .{ .file = file, .offset = load.arrived, .into = self.region[at..][0..want] } });
                }
            };
            self.makePages(until);
        },
        .empty, .waiting, .gone => {},
    }
}

/// Room in the window for the next read, once what no page needs any more is let go: the
/// bytes from the next page's first are moved to the window's start when a read would not
/// fit after them. Before the header is known nothing is let go.
fn room(self: *Loader, load: *Load) usize {
    comptime {
        // a move leaves room for a whole read
        std.debug.assert(config.load.window_move_most + config.load.read_bytes <= config.load.window_bytes);
        // a page's frames, or a FLAC frame of the largest block at 24 bits, waiting for its
        // last bytes is less than a move takes, so it never holds a move up
        std.debug.assert(source_most * core.audio.pcm.Depth.s24.frameBytes() <= config.load.window_move_most);
        std.debug.assert(core.constants.audio.flac_max_block * core.audio.pcm.Depth.s24.frameBytes() + 1024 <= config.load.window_move_most);
    }
    const free = self.region.len - @as(usize, @intCast(load.arrived - load.base));
    if (free >= config.load.read_bytes or load.info == null) return free;
    const lane = &self.lane[load.lane];
    // the first byte any page from the next on needs: the next's first source frame, or a
    // compressed file's next frame to decode
    const keep_from = if (load.next_page >= lane.pages) load.arrived else switch (load.info.?) {
        .pcm => |info| @min(load.arrived, info.bytesOf(convert.needs(Arena, load.next_page, info.rate, @intCast(info.frames)).first, 0).offset),
        .flac, .mp3 => @min(load.arrived, load.cursor),
    };
    // moved once what is still to be used is little: until then the reads fill the room
    // there is and the pages use what is held, so a byte is moved once at most
    if (keep_from > load.base and load.arrived - keep_from <= config.load.window_move_most) {
        const began = os.sys.monotonicNs();
        const from: usize = @intCast(keep_from - load.base);
        const to: usize = @intCast(load.arrived - load.base);
        std.mem.copyForwards(u8, self.region[0 .. to - from], self.region[from..to]);
        load.base = keep_from;
        load.spent.window_ns += os.sys.monotonicNs() - began;
        load.spent.window_moves += 1;
        load.spent.window_moved += to - from;
    }
    return self.region.len - @as(usize, @intCast(load.arrived - load.base));
}

/// The first waiting lane takes the region, on USB 1's drive if it is present, else USB 2's,
/// else the peer's files when they may be read.
fn begin(self: *Loader) void {
    while (self.queued != 0) {
        const l = self.queue[0];
        std.mem.copyForwards(u8, self.queue[0 .. self.queued - 1], self.queue[1..self.queued]);
        self.queued -= 1;
        const lane = &self.lane[l];
        if (lane.chosen) |*chosen| {
            if (!self.peer_present or chosen.peer_epoch != self.peer_epoch) {
                lane.state = .empty;
                self.say(l, .{ .refused = .{ .request = lane.request, .why = .no_stick } });
                continue;
            }
            lane.source = .peer;
            @memcpy(lane.path[0..chosen.path.len], chosen.path.slice());
            lane.path_len = chosen.path.len;
            lane.path[lane.path_len] = 0;
            self.active = .{ .lane = l };
            lane.state = .opening;
            return;
        }
        lane.source = for (std.enums.values(Socket)) |socket| {
            if (self.drives[@backingInt(socket)].state == .present) break .{ .drive = socket };
        } else if (self.peer_present) .peer else {
            const asked = lane.request;
            lane.state = .empty;
            self.say(l, .{ .refused = .{ .request = asked, .why = .no_stick } });
            continue;
        };
        lane.library_len = 0;
        self.active = .{ .lane = l };
        lane.state = .finding;
        return;
    }
}

/// Hand an op of the load in hand over; a refusal is its result now.
fn ask(self: *Loader, l: u8, what: io.Who.What, asked: files.Op) !void {
    const lane = &self.lane[l];
    const who: io.Who = .{ .lane = .{ .lane = l, .epoch = lane.epoch, .what = what } };
    switch (try self.all.submit(asked, who, deadline())) {
        .flying => {
            self.active.?.flying = true;
            self.active.?.who = who;
        },
        // no room now: asked again next turn
        .full => {},
        .refused => |fault| self.done(l, lane.epoch, what, .{ .failed = fault }),
    }
}

/// The rows moved windows owe, made from the pages of each window that are resident, a page
/// at a time from where the last turn left off, until the budget is spent. A page that is
/// not resident gives its rows when it is made.
fn remakeRows(self: *Loader, until: u64) void {
    for (&self.lane) |*lane| {
        var p = lane.remake_from orelse continue;
        const window_end = @min(@as(u64, lane.rows.view.first + config.waveform.detail_rows) * detail.row_frames, lane.frames);
        while (@as(u64, p) * page_frames < window_end) : (p += 1) {
            if (!lane.rows.wants(p)) continue;
            const n = @min(page_frames, lane.frames - p * page_frames);
            if (arena_module.read.run(Arena, self.arena, lane.loaded, p * page_frames, self.pcm[0..n]) != 0) continue;
            if (lane.rows.page(p, self.pcm[0..n])) lane.rows_changed = true;
            if (os.sys.monotonicNs() >= until) {
                lane.remake_from = p + 1;
                return;
            }
        }
        lane.remake_from = null;
    }
}

fn deadline() u64 {
    return os.sys.monotonicNs() + config.load.read_within_ms * std.time.ns_per_ms;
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
    // a peer's file is named by its last name, as a drive's, which is in its root
    const path = lane.path[0..lane.path_len];
    const name = if (std.mem.lastIndexOfScalar(u8, path, '/')) |slash| path[slash + 1 ..] else path;
    return .{ .request = lane.request, .loaded = lane.loaded, .frames = lane.frames, .name = .of(name) };
}

fn say(self: *Loader, l: u8, what: Said) void {
    self.said[l].publish(&what);
}

test "a page of the deepest file at the highest rate that loads needs no more of its frames than the staging holds" {
    for (config.arena.file_rates) |r| {
        const needs = convert.needs(Arena, 1, r, std.math.maxInt(u32));
        try std.testing.expect(needs.count <= source_most);
    }
}
