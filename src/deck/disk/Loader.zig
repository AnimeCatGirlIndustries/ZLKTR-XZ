//! A lane's load, from the request to a track the deck can play: which file, its bytes read
//! through the load region's window, its header, the lane committed in the arena, its pages
//! made from the track's start, its overview and its detail rows, and what the lane says of
//! itself. The disk thread's: every function here is called on that thread, which hands it
//! each request, each op's result and the helper's answers, and calls `turn` once a turn
//! of its own.
//!
//! One load at a time holds the region (the owner's): a second deck's load waits its
//! turn, saying `loading`. The region is a window of the file's bytes read ahead of the
//! decoder (his words: "I would rather a window if that's feasible"): read front to back in
//! large reads, the bytes a page still needs moved to the window's start when there is no room.
//! As they arrive the header is parsed and the pages are made in order, so a track is ready
//! after its first pages. When the track is whole the region's pages go back to the kernel
//! and the next load begins. A track longer than its lane's share is streamed: its first
//! pass keeps the share and notes every page's resume point, and refills, each a turn of
//! the region, keep a window of it about the deck's playhead (files.md, "A track longer
//! than its lane's share").
//!
//! Nothing here waits. A file is asked of through `files`; a name of the drive's root is
//! the helper's to find; a page is made within a turn's budget.
const std = @import("std");
const os = @import("os");
const board = @import("board");
const core = @import("zlktr_core");
const rt = core.rt;
const form = core.audio.form;
const config = @import("config");
const files = @import("../files/root.zig");
const arena_module = @import("../arena/root.zig");
const waveform = @import("../waveform/overview.zig");
const detail = @import("../waveform/detail.zig");
const engine = @import("../engine/root.zig");
const Convert = @import("root.zig").Convert;
const Decoding = @import("root.zig").Decoding;
const io = @import("io.zig");
const lane_module = @import("lane.zig");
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

/// A lane's overview and its detail window as they are made, a page at a time: zlktr-core's.
const Overview = core.audio.waveform.Overview(waveform.columns, Arena.max_track_pages, page_frames);
const Rows = core.audio.waveform.Detail(config.waveform.detail_rows, page_frames);

/// Where a lane's track is read from: a socket's drive, or the peer.
pub const Source = io.Source;

const Lane = struct {
    /// The load asked and not yet committed in the arena: none; waiting for the region,
    /// another lane's load holding it; its file being opened; its bytes arriving and its
    /// header not yet known. The track held stays as it is meanwhile.
    asked: enum { none, waiting, opening, reading } = .none,
    /// The track committed in the arena: none; its pages being made and not yet ready;
    /// ready, its first pages made and the rest being made or made; gone, nothing more of it
    /// read, what is resident staying.
    holds: enum { none, filling, ready, gone } = .none,
    /// The last load refused, until another is asked or the lane is let go.
    refused: ?struct { request: u32, why: core.Refusal } = null,
    /// Counts every load and unload: an op's result carries the count it was asked under.
    epoch: u16 = 0,
    /// The asker's number for the load asked, and its source.
    request: u32 = 0,
    source: Source = .{ .drive = .usb_1 },
    /// The device the file asked was opened on, when it is another device's, and the
    /// file's version and length as that open gave them.
    holder: ?core.ids.Uid = null,
    version: u32 = 0,
    file_bytes: u64 = 0,
    /// The track held: the number it answered, its source, its name; the device and the
    /// version its file was opened with, which a play of it is reported with (spec/net.md,
    /// a play reported to the device that holds the file). The version and the file's length
    /// are what a refill's open is held to.
    held_request: u32 = 0,
    held_source: Source = .{ .drive = .usb_1 },
    held_name: lane_module.Name = .{},
    held_holder: ?core.ids.Uid = null,
    held_version: u32 = 0,
    held_file_bytes: u64 = 0,
    /// The file asked: its path on its source, from its turn for the region.
    path: [config.browser.path_bytes:0]u8 = undefined,
    path_len: u16 = 0,
    /// The browser's choice, held apart until the old load lets go of the path it borrows;
    /// and the peer's count of comings and goings when it was chosen.
    chosen: ?struct { chosen: browser.Chosen, peer_epoch: u32 } = null,
    /// The track's length in the arena's frames, and in pages.
    frames: u32 = 0,
    pages: u32 = 0,
    loaded: arena_module.Loaded = undefined,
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
    /// The track held is longer than the share: streamed. Its first pass has ended, every
    /// page's resume point noted, once `indexed`.
    streamed: bool = false,
    indexed: bool = false,
    /// What a streamed track's refills read again: its header, its mark when its file is in
    /// the page form, its path on its source, and the peer's count of comings and goings
    /// when it was chosen.
    held_info: core.audio.Header = undefined,
    held_mark: ?form.Mark = null,
    held_path: [config.browser.path_bytes:0]u8 = undefined,
    held_path_len: u16 = 0,
    held_peer_epoch: u32 = 0,
    /// The deck's playhead and its cue point, by their pages, as last published; and the
    /// first page of the playhead's window the refills last aimed at.
    playhead_page: u32 = 0,
    cue_page: u32 = 0,
    aimed: u32 = 0,
    /// The deck's hot cues and its stored loops' starts, by their pages, as the deck last
    /// said them of this load; and the generation of what it publishes they were read at.
    marked: [marked_most]?u32 = @splat(null),
    marked_seen: u32 = 0,
    /// A streamed track's refill: none; waiting for the region; under way, holding it.
    refill: enum { none, waiting, running } = .none,
};

/// A streamed lane's pages kept from its deck's cue point.
const cue_pages = config.load.stream_cue_pages;
/// A streamed lane's pages kept round each of its deck's points, and the most points a
/// deck says: its hot cues and its stored loops' starts.
const point_pages = config.load.stream_point_pages;
const marked_most = core.model.points.hot_cues + core.model.points.loops;
/// A streamed lane's playhead's window: its share less the cue's pages and every point's.
pub const window_pages = Arena.share - cue_pages - marked_most * point_pages;

comptime {
    std.debug.assert(config.load.stream_behind_pages < window_pages);
    std.debug.assert(config.load.stream_point_lead_pages < point_pages);
    std.debug.assert(config.load.stream_refill_pages < window_pages);
}

/// Pages of a streamed track a refill makes: from `first`, up to and not including `end`.
const Run = struct { first: u32, end: u32 };

/// Whether a file at `file_rate` is one the arena takes (`config.arena.file_rates`). Any
/// other is refused at its load.
fn takes(file_rate: u32) bool {
    for (config.arena.file_rates) |r| {
        if (r == file_rate) return true;
    }
    return false;
}

comptime {
    // every rate taken is one the conversion makes without folding
    for (config.arena.file_rates) |r| std.debug.assert(Convert.fits(r, 0));
}

/// A resume point of none: the page's frames are had from the file's start.
const from_start: core.audio.decoding.Point = .{ .byte = std.math.maxInt(u32), .frame = 0 };

/// The load that holds the region.
const Load = struct {
    lane: u8,
    /// Where its file is: the source of the load asked, or of the streamed track refilled.
    source: Source,
    /// A streamed track's refill, not a load: its file opened again and read from the
    /// resume point of its first page; nothing of it can refuse or commit the lane.
    refill: bool = false,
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
    /// Let go of: its lane is no longer its. It holds the region and its file until the op
    /// in flight comes back, as the op borrows them (files/op.zig).
    over: bool = false,
    /// Reads that failed one after another.
    failures: u8 = 0,
    /// Its header, once parsed: the lane is committed from then.
    info: ?core.audio.Header = null,
    /// Its mark, when its file is in the arena's page form already: its pages are its bytes.
    mark: ?form.Mark = null,
    /// No page can be made until more of the file arrives.
    stalled: bool = false,
    /// The next page of the track to make, and the page it stops before: the track's end for
    /// a load, its run's end for a refill.
    next_page: u32 = 0,
    end_page: u32 = 0,
    /// Samples a conversion made beyond full scale and held to it.
    clipped: u32 = 0,
    /// The picture embedded in the file, while it is still looked for.
    find: ?core.audio.picture.Find = null,
    /// The file's tags, while the track's marks are still looked for in them.
    marks: ?Tags = null,
    /// The page being made: where it is made from and its page of the arena. A converted one
    /// is made a block at a time across turns.
    making: ?Making = null,
    /// What the load's work on the disk thread took, for the log.
    spent: Spent = .{},
};

/// A load's tags looked for: the walk to where they are, and their place once it is found,
/// read when its bytes have arrived.
const Tags = struct {
    where: core.tags.Where = .{},
    place: ?core.tags.Place = null,
};

/// A page of the load being made: what it is made from, and its page of the arena.
const Making = struct {
    page: u32,
    from: From,
    /// Null for a page a streamed track's first pass makes past the share: made in the
    /// loader's own page, for the overview and the rows, and not kept.
    ticket: ?arena_module.Ticket,

    const From = union(enum) {
        /// A page-form file's: the window's bytes of its frames, the page's own words. It is
        /// made in the turn it is begun.
        stored: []const u8,
        /// Any other's: what `Convert.needs` gave for the page, the frames it named (held by
        /// the decoding, untouched until the page is made), and its next block to make.
        converted: struct { named: core.audio.convert.Frames, source: []const [2]i32, block: u32 = 0 },
    };
};

/// Time a load's work took on the disk thread, by its part: what the log says of where a
/// load's time goes, for the measuring program's readings on the unit.
const Spent = struct {
    /// Its pages' frames had: unpacked, or decoded.
    decode_ns: u64 = 0,
    /// The longest one frame of a compressed file took to decode, the least that cannot be
    /// divided.
    decode_frame_most_ns: u64 = 0,
    /// Its pages made: of them, or stored as they came.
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
/// Each lane's marks, read from its file's tags: published once a load.
marks: *[lanes]rt.Published(lane_module.Marks),
/// A read of marks: core's working room, the marks at the file's rate, and what is
/// published of them, at the arena's. Used within one call.
marks_room: core.model.marks.Room = .{},
marks_read: core.model.marks.Marks = .{},
marks_out: lane_module.Marks = .{},
/// The load region, mapped by the program: a window of a file's bytes, one load at a time.
region: []u8,
lane: [lanes]Lane = @splat(.{}),
/// The load that holds the region, and the lanes waiting for it, first asked first.
active: ?Load = null,
queue: [lanes]u8 = undefined,
queued: u8 = 0,
/// Whether the peer's files may be read: the disk thread says, and which device it is.
peer_present: bool = false,
peer_uid: ?core.ids.Uid = null,
peer_epoch: u32 = 0,
/// Files to be let go of when the files' table has room for the op.
closes: [2 * lanes]?files.File = @splat(null),
/// The load's file decoded, or unpacked, into the frames its pages are made of: used by one
/// load at a time.
decoding: Decoding = .{},
/// A page's own frames, for its overview and rows. Used within one call.
pcm: [page_frames][2]f32 = undefined,
/// The page being made, as the conversion makes it a block at a time across turns, before
/// its frames go to the arena's 24 bits.
made: [page_frames][2]f32 = undefined,
/// A lane's overview and its window as they are published, with the load they are of: made
/// here from the lane's builders when they change. Used within one call.
overview_out: waveform.Overview = .{},
rows_out: detail.Detail = .{},
/// A page a streamed track's first pass makes past the share, not kept.
scratch: [Arena.page_bytes]u8 = undefined,
/// Each lane's pages' resume points, noted as its track's first pass makes them.
points: [lanes][Arena.max_track_pages]core.audio.decoding.Point = undefined,

/// Make the loader's value, in place. Every lane says it is empty.
pub fn init(self: *Loader, arena: *Arena, all: *io.Files, drives: *const [sockets]volume.Drive, said: *[lanes]rt.Published(Said), overviews: *[lanes]rt.Published(waveform.Overview), details: *[lanes]rt.Published(detail.Detail), artworks: *[lanes]rt.Published(lane_module.Artwork), marks: *[lanes]rt.Published(lane_module.Marks), region: []u8) void {
    self.* = .{ .arena = arena, .all = all, .drives = drives, .said = said, .overviews = overviews, .details = details, .artworks = artworks, .marks = marks, .region = region };
    for (0..lanes) |l| {
        self.tell(@intCast(l));
        self.showOverview(@intCast(l));
        self.showRows(@intCast(l));
    }
}

/// Whether any lane holds or is loading a track: the thread then looks again on its tick,
/// for a deck's playhead and what is owed.
pub fn holding(self: *const Loader) bool {
    for (&self.lane) |*l| if (l.asked != .none or l.holds != .none) return true;
    for (self.closes) |c| if (c != null) return true;
    return false;
}

/// Whether a load is reading a socket's drive now: a write to it waits.
pub fn reading(self: *const Loader, socket: Socket) bool {
    const load = self.active orelse return false;
    return std.meta.eql(load.source, Source{ .drive = socket }) and (!load.read_end or load.flying);
}

/// Whether there is work to do now: a moved window's rows, a page being made, or one that
/// could be. The thread then turns again at once, not on a tick.
pub fn busy(self: *const Loader) bool {
    for (&self.lane) |*l| if (l.remake_from != null) return true;
    const load = self.active orelse return false;
    if (load.over or load.info == null) return false;
    if (load.making != null) return true;
    return !load.stalled and load.next_page < load.end_page;
}

/// A file chosen in the browser, for this deck: copied before the browser can change. The
/// file is loaded, or refused with why; no other file is tried. The track the lane holds
/// stays until the file is known to load. One still being made stops being made: kept,
/// `gone`, if it was ready, else let go.
pub fn loadFile(self: *Loader, deck: board.Deck, request_id: u32, chosen: *const browser.Chosen) void {
    const l = lane_module.of(deck);
    self.dropAsked(l);
    self.dropRefill(l);
    self.stopMaking(l);
    const lane = &self.lane[l];
    lane.request = request_id;
    lane.refused = null;
    lane.chosen = .{ .chosen = chosen.*, .peer_epoch = self.peer_epoch };
    lane.asked_ns = os.sys.monotonicNs();
    lane.asked = .waiting;
    self.queue[self.queued] = l;
    self.queued += 1;
    self.tell(l);
}

/// A load asked of this deck refused before it is begun: a choice of a page the browser no
/// longer shows. The track held stays; a load asked before it is let go.
pub fn refuseAsked(self: *Loader, deck: board.Deck, request_id: u32, why: core.Refusal) void {
    const l = lane_module.of(deck);
    self.dropAsked(l);
    self.lane[l].request = request_id;
    self.refuse(l, why);
}

/// The load asked of the lane and not committed is let go: out of the queue, its load ended
/// if it holds the region, and a result still to come for it reaching nothing.
fn dropAsked(self: *Loader, l: u8) void {
    const lane = &self.lane[l];
    if (lane.asked == .none) return;
    lane.epoch +%= 1;
    if (self.active) |load| if (load.lane == l and !load.refill and !load.over and load.info == null) self.endLoad();
    self.unqueue(l);
    lane.asked = .none;
}

/// The lane out of the queue for the region, the rest keeping their order.
fn unqueue(self: *Loader, l: u8) void {
    var kept: u8 = 0;
    for (self.queue[0..self.queued]) |q| if (q != l) {
        self.queue[kept] = q;
        kept += 1;
    };
    self.queued = kept;
}

/// A streamed lane's refill, waiting or under way, let go: out of the queue, or its turn of
/// the region ended. What it made stays; the track plays on what the lane holds.
fn dropRefill(self: *Loader, l: u8) void {
    const lane = &self.lane[l];
    switch (lane.refill) {
        .none => return,
        .waiting => self.unqueue(l),
        .running => {
            lane.epoch +%= 1;
            if (self.active) |load| if (load.lane == l and load.refill and !load.over) self.endLoad();
        },
    }
    lane.refill = .none;
}

/// The lane's track still being made, when it holds the region, made no more: a track
/// ready plays on from what is resident (`gone`); one not yet ready is let go.
fn stopMaking(self: *Loader, l: u8) void {
    const load = self.active orelse return;
    if (load.lane != l or load.refill or load.over or load.info == null) return;
    self.endLoad();
    const lane = &self.lane[l];
    switch (lane.holds) {
        .ready => lane.holds = .gone,
        .filling => self.release(l),
        .none, .gone => {},
    }
}

/// The track the lane holds is let go: its pages are free, its overview and rows cleared.
/// Its load ended first, if it holds the region.
fn release(self: *Loader, l: u8) void {
    const lane = &self.lane[l];
    self.dropRefill(l);
    lane.streamed = false;
    lane.indexed = false;
    if (self.active) |load| if (load.lane == l and !load.over and load.info != null) {
        lane.epoch +%= 1;
        self.endLoad();
    };
    if (lane.holds != .none) self.arena.release(l);
    lane.holds = .none;
    lane.overview.begin(0);
    self.showOverview(l);
    lane.rows.begin(0, detail.row_frames, 0);
    lane.rows_changed = false;
    lane.remake_from = null;
    self.showRows(l);
}

/// The lane's overview published, with the load it is of; of none while it holds nothing.
fn showOverview(self: *Loader, l: u8) void {
    const lane = &self.lane[l];
    self.overview_out = if (lane.overview.frames == 0) .{} else .{ .of = lane.loaded, .filled = lane.overview.filled, .columns = lane.overview.columns };
    self.overviews[l].publish(&self.overview_out);
}

/// The lane's detail window published, with the load it is of; of none while it holds
/// nothing.
fn showRows(self: *Loader, l: u8) void {
    const lane = &self.lane[l];
    self.rows_out = if (lane.rows.frames == 0) .{} else .{ .of = lane.loaded, .first = lane.rows.first, .made = lane.rows.made, .columns = lane.rows.columns };
    self.details[l].publish(&self.rows_out);
}

/// The load that holds the region is over. An op of it still in flight borrows the region
/// or the path until its result, which ends the load (`finish`); a new load
/// waits for that, and nothing of it is touched before.
fn endLoad(self: *Loader) void {
    const load = if (self.active) |*a| a else return;
    load.over = true;
    load.find = null;
    load.marks = null;
    // a page half made is not going to be: its page of the arena is free again
    if (load.making) |m| if (m.ticket) |ticket| {
        _ = self.arena.abandon(ticket);
    };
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
    if (self.active) |*load| if (!load.over and std.meta.eql(load.source, source)) {
        // a load not committed is refused, the track held staying; a committed one, or a
        // refill, gets nothing more: what has arrived is made into pages, and the lane is
        // gone at the first page it does not hold. A read in flight still comes back, given
        // up by `Files` as the volume leaves. A refill not yet opened is gone at once.
        if (load.refill and load.info == null) {
            self.lost(load.lane);
        } else if (load.info == null) self.refuse(load.lane, .no_stick) else self.readEnded(load);
    };
    for (&self.lane, 0..) |*lane, i| {
        if (!std.meta.eql(lane.held_source, source)) continue;
        const holds_region = if (self.active) |load| load.lane == i and !load.over and load.info != null else false;
        if (holds_region) continue;
        if (lane.holds == .ready) {
            lane.holds = .gone;
            self.tell(@intCast(i));
        }
    }
}

/// What a play of a deck's track is reported with, when its file is another device's: the
/// device, the library as its directory names it, the file's version and its path under
/// the library's `audio/`. A view of the lane, valid until its next load.
pub const Played = struct { holder: core.ids.Uid, library: *const [core.ids.Uid.text_bytes]u8, version: u32, path: []const u8 };

/// The play of the track `deck` holds, while it is the one `request_id` named and its file
/// was opened on another device, in a library's audio. Null for a stick's file: the deck
/// writes no library to a drive.
pub fn played(self: *const Loader, deck: board.Deck, request_id: u32) ?Played {
    const lane = &self.lane[lane_module.of(deck)];
    if (lane.holds == .none or lane.held_request != request_id) return null;
    const holder = lane.held_holder orelse return null;
    // lib/<library>/audio/<path>, read from the path the file was opened by
    var names = std.mem.splitScalar(u8, lane.held_path[0..lane.held_path_len], '/');
    if (!std.mem.eql(u8, names.next() orelse return null, "lib")) return null;
    const library = names.next() orelse return null;
    if (!std.mem.eql(u8, names.next() orelse return null, "audio")) return null;
    const under = names.rest();
    // a library is named by its uid's sixteen digits; one named otherwise has no line
    if (library.len != core.ids.Uid.text_bytes or under.len == 0) return null;
    return .{ .holder = holder, .library = library[0..core.ids.Uid.text_bytes], .version = lane.held_version, .path = under };
}

/// The peer's files may be read now, or may not: the disk thread says. Going, what was
/// loaded from it is gone as a pulled drive's is.
pub fn peerPresent(self: *Loader, present: bool) void {
    if (self.peer_present != present) self.peer_epoch +%= 1;
    self.peer_present = present;
    if (!present) self.left(.peer);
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
                if (load.refill) {
                    if (opened.version == lane.held_version and opened.bytes == lane.held_file_bytes) return self.refillOpened(l);
                    // the points and the header are the file's that was loaded: another
                    // file's bytes at them are other audio under this track's waveform
                    log.warn("lane {d}: its file has changed since it was loaded, and is not read for a refill: what is held plays on", .{l});
                    return self.lost(l);
                }
                lane.holder = if (lane.source == .peer) self.peer_uid else null;
                lane.version = opened.version;
                lane.file_bytes = opened.bytes;
                // an empty file has nothing to read and nothing to wait for
                if (opened.bytes == 0) return self.refuse(l, .empty);
                load.file_bytes = opened.bytes;
                load.base = 0;
                load.arrived = 0;
                load.read_end = false;
                load.failures = 0;
                load.info = null;
                lane.asked = .reading;
            },
            else => if (load.refill) {
                log.warn("lane {d}: its file did not open again for a refill: what is held plays on", .{l});
                self.lost(l);
            } else self.refuse(l, .open_failed),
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
                if (self.active != null and self.active.?.info != null) {
                    self.look(l);
                    self.readMarks(l);
                }
            },
            .failed => |fault| self.readFailed(l, fault),
            .opened, .listed, .wrote, .ok => self.readFailed(l, .refused),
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
    if (load.info == null) return self.refuse(l, .read_failed);
    self.readEnded(load);
}

/// The picture embedded in the file looked for in what has arrived: found, copied into the
/// load's slot; a chunk after the audio waited for until its bytes arrive, or the file ends.
fn look(self: *Loader, l: u8) void {
    const load = &self.active.?;
    const find = if (load.find) |*f| f else return;
    switch (find.step(self.window(load), load.file_bytes, &self.art.bytes)) {
        .jpeg => |n| {
            self.art.len = @intCast(n);
            load.find = null;
            // ready already: what is found late is published now
            if (self.lane[l].holds == .ready) self.showArt(l);
        },
        .none => load.find = null,
        // no more will arrive: what was not held is not there
        .wait => if (load.read_end) {
            load.find = null;
        },
    }
}

/// The track's marks looked for in what has arrived of its file: its tags found, then read
/// (core's `model.marks.read`: Serato's markers its points, Serato's beat grid or the tag's
/// tempo its grid), made the arena's frames and published. Bytes not arrived are waited
/// for, a WAV's or an AIFF's tag lying after its audio; when no more will come, or the file
/// holds no tags, the lane's marks are none.
fn readMarks(self: *Loader, l: u8) void {
    const load = &self.active.?;
    const tags = if (load.marks) |*t| t else return;
    const lane = &self.lane[l];
    const info = load.info.?;
    const arrived = self.window(load);
    self.marks_out.marks = .{};
    if (tags.place == null) switch (tags.where.step(arrived, load.file_bytes)) {
        .at => |place| tags.place = place,
        .none => return self.showMarks(l),
        .wait => return if (load.read_end) self.showMarks(l),
    };
    // the tags are the source's, so a converted file's are read at its source's rate, as
    // they are from the source itself
    const file_rate = if (load.mark) |form_mark| form_mark.source_rate else info.rate();
    const file_frames = if (load.mark) |form_mark| form_mark.source_frames else info.frames();
    const said = core.model.marks.read(arrived, tags.place.?, file_rate, file_frames, &self.marks_room, &self.marks_read) catch {
        // the tags' bytes have not all arrived: read again when more have
        return if (load.read_end) self.showMarks(l);
    };
    const left_out = said.left_out + self.marks_read.at(file_rate, config.arena.rate, lane.frames, &self.marks_out.marks);
    const points = &self.marks_out.marks.points;
    var hot: u8 = 0;
    var loops: u8 = 0;
    for (0..core.model.points.hot_cues) |i| hot += @intFromBool(points.hotCue(i) != null);
    for (0..core.model.points.loops) |i| loops += @intFromBool(points.loopAt(i) != null);
    log.info("lane {d}: its marks: {d} hot cues, {d} loops, {d} left out{s}; its grid {t}", .{ l, hot, loops, left_out, if (said.unread) ", tags that do not hold together" else "", std.meta.activeTag(self.marks_out.marks.grid) });
    self.showMarks(l);
}

/// The lane's marks published, as `marks_out` holds them, of the lane's load: the tags are
/// looked for no more.
fn showMarks(self: *Loader, l: u8) void {
    self.active.?.marks = null;
    self.marks_out.of = self.lane[l].loaded;
    self.marks[l].publish(&self.marks_out);
}

/// The lane's picture published, as far as it is found: none until one is.
fn showArt(self: *Loader, l: u8) void {
    self.art.of = self.lane[l].loaded;
    self.artworks[l].publish(&self.art);
}

/// What has arrived of the load's file: the window's bytes.
fn window(self: *const Loader, load: *const Load) core.audio.decoding.Window {
    return .{ .bytes = self.region[0..@intCast(load.arrived - load.base)], .base = load.base, .file_bytes = load.file_bytes, .read_end = load.read_end };
}

/// The mark of the load's file when it is in the arena's page form and as long as the mark
/// says; null for any other file. `later` when the bytes that say have not arrived. What the
/// mark says of the audio is held to the header's word (`audioOf`).
fn formOf(self: *const Loader, load: *const Load) union(enum) { is: ?form.Mark, later, refused: core.Refusal } {
    comptime {
        // the words of the form are the arena's
        std.debug.assert(core.constants.audio_form.rate_hz == config.arena.rate);
        std.debug.assert(form.frame_bytes == arena_module.sample.frame_bytes);
        // what lies before its audio is in the window whole
        std.debug.assert(form.head_bytes + core.constants.audio_form.tags_bytes_max + 32 <= config.load.window_bytes);
    }
    const arrived = self.window(load).bytes;
    if (arrived.len < form.head_bytes) return if (load.read_end) .{ .is = null } else .later;
    const form_mark = (form.markOf(arrived[0..form.head_bytes]) catch |e| return .{ .refused = switch (e) {
        error.UnknownLayout => .unsupported_encoding,
        error.BadMark => .incomplete,
    } }) orelse return .{ .is = null };
    // a file cut short, or still being written, is not what its mark says
    if (form_mark.fileBytes() != load.file_bytes) return .{ .refused = .incomplete };
    return .{ .is = form_mark };
}

/// The audio a page-form file's header is to give: the mark's, as the arena's own words. The
/// chunks after the mark can say otherwise, another `fmt ` among them.
fn audioOf(form_mark: form.Mark) core.audio.Header {
    return .{ .pcm = .{
        .audio_offset = form_mark.audio_offset,
        .audio_bytes = form_mark.audioBytes(),
        .frames = form_mark.frames,
        .rate = config.arena.rate,
        .depth = .s24,
        .order = .little,
    } };
}

/// Run the header's parser over what has arrived of the file.
fn parse(self: *Loader, l: u8) void {
    const lane = &self.lane[l];
    const load = &self.active.?;
    // the window still starts at the file's start: nothing is moved before the header is
    // known
    std.debug.assert(load.base == 0);
    const form_mark = switch (self.formOf(load)) {
        .is => |is| is,
        .later => return,
        .refused => |why| return self.refuse(l, why),
    };
    const info = core.audio.parse(self.window(load)) catch |e| {
        // the parser wanted bytes that have not arrived: it is run again when more have,
        // unless the window is full of what is before the audio
        if (e == error.ReadFailed) {
            if (load.arrived < self.region.len) return;
            log.warn("lane {d}: {s} has more than the load window's {d} bytes before its audio: not loaded", .{ l, lane.path[0..lane.path_len], self.region.len });
            return self.refuse(l, .incomplete);
        }
        return self.refuse(l, core.audio.refusal(e));
    };
    // the lane's length, the picture and the marks go by the header, the pages' bytes by the
    // mark: a file whose two differ in anything of the audio is refused
    if (form_mark) |m| if (!std.meta.eql(info, audioOf(m))) return self.refuse(l, .incomplete);
    if (!takes(info.rate())) return self.refuse(l, .unsupported_rate);
    // a file longer than the conversion counts is refused by name
    if (!Convert.fits(info.rate(), info.frames())) return self.refuse(l, .too_long);
    // where its audio begins, which need not have arrived: a parser passes over the last
    // block before the audio by its length, unread
    const audio_offset = info.audioOffset();
    if (audio_offset > load.file_bytes) return self.refuse(l, .incomplete);
    // its length in the arena's frames, by the one conversion every program shares
    const converted = core.units.framesAt(info.frames(), info.rate(), config.arena.rate);
    if (converted == 0) return self.refuse(l, .empty);
    if (converted > config.arena.max_track_frames) return self.refuse(l, .too_long);
    const frames: u32 = @intCast(converted);
    const pages = std.math.divCeil(u32, frames, page_frames) catch unreachable;
    // the one point the lane is committed: everything that could refuse it has been asked.
    // The track held is let go now, for its pages are the lane's share. A track longer than
    // the share is streamed, and reserves the share
    self.release(l);
    switch (self.arena.reserve(l, @min(pages, Arena.share))) {
        .reserved => {},
        .out_of_memory, .below_use => return self.refuse(l, .out_of_memory),
    }
    load.info = info;
    load.mark = form_mark;
    load.next_page = 0;
    load.end_page = pages;
    load.find = .of(info);
    load.marks = .{};
    self.art.len = 0;
    load.clipped = 0;
    load.stalled = false;
    self.decoding.begin(info);
    lane.frames = frames;
    lane.pages = pages;
    lane.loaded = self.arena.loaded(l);
    lane.overview.begin(frames);
    self.showOverview(l);
    lane.rows.begin(frames, detail.row_frames, 0);
    lane.rows_changed = false;
    lane.remake_from = null;
    self.showRows(l);
    lane.asked = .none;
    lane.holds = .filling;
    lane.held_request = lane.request;
    lane.held_source = lane.source;
    lane.held_holder = lane.holder;
    lane.held_version = lane.version;
    lane.held_file_bytes = lane.file_bytes;
    lane.held_info = info;
    lane.held_mark = form_mark;
    @memcpy(lane.held_path[0 .. lane.path_len + 1], lane.path[0 .. lane.path_len + 1]);
    lane.held_path_len = lane.path_len;
    lane.held_peer_epoch = if (lane.chosen) |c| c.peer_epoch else self.peer_epoch;
    lane.streamed = pages > Arena.share;
    lane.indexed = false;
    lane.playhead_page = 0;
    // the share made by the first pass: the cue's pages from a load's cue, the track's
    // first frame, and the playhead's window after them
    lane.cue_page = 0;
    lane.aimed = cue_pages;
    // another track's points are not this one's: none until its deck says them
    lane.marked = @splat(null);
    const path = lane.path[0..lane.path_len];
    // a peer's file is named by its last name, as a drive's in its root
    lane.held_name = .of(if (std.mem.lastIndexOfScalar(u8, path, '/')) |slash| path[slash + 1 ..] else path);
    self.tell(l);
    log.info("lane {d}: {s}: {t}, {d} frames at {d} Hz, {?d} bits: {d} pages{s}", .{ l, lane.path[0..lane.path_len], std.meta.activeTag(info), info.frames(), info.rate(), info.bits(), pages, if (lane.streamed) ", streamed" else "" });
}

/// The load asked is not made: let go, and said with why. The track held is as it was.
fn refuse(self: *Loader, l: u8, why: core.Refusal) void {
    const lane = &self.lane[l];
    log.info("lane {d}: nothing loaded ({t})", .{ l, why });
    self.dropAsked(l);
    lane.refused = .{ .request = lane.request, .why = why };
    self.tell(l);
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
    const blocks = Convert.blocksOf(info.rate());
    while (true) {
        if (load.making == null) {
            // every page made: a refill's turn ends; a load ends once the picture and the
            // marks are found, or no more of the file will come (a WAV's or an AIFF's tag
            // lies after the audio)
            if (load.next_page >= load.end_page) {
                if (load.refill) return self.refilled(l);
                if ((load.find == null and load.marks == null) or load.read_end) self.endLoad();
                return;
            }
            const p = load.next_page;
            const from = (if (load.mark) |form_mark| self.storedPage(load, form_mark, p) else self.convertedPage(load, info, p, until)) orelse return;
            // a streamed track's first pass keeps the share; a page past it is made for the
            // overview and the rows alone
            const kept = load.refill or p < Arena.share;
            const ticket: ?arena_module.Ticket = if (!kept) null else switch (self.arena.take(l, p)) {
                .fresh => |ticket| ticket,
                // a refill's page held already: the next
                .held => if (load.refill) {
                    load.next_page += 1;
                    continue;
                } else return,
                // being made already, or as many are being made as may be: asked again later
                .filling, .later => return,
                .over_reservation => {
                    if (load.refill) {
                        log.warn("lane {d}: a refill found the lane's share held: it ends", .{l});
                        return self.refilled(l);
                    }
                    return;
                },
            };
            load.making = .{ .page = p, .from = from, .ticket = ticket };
        }
        const making = &load.making.?;
        const kept_page: ?[]u8 = if (making.ticket) |ticket| self.arena.bytes(ticket) else &self.scratch;
        const page = kept_page orelse {
            load.making = null;
            return;
        };
        var began = os.sys.monotonicNs();
        switch (making.from) {
            .stored => |bytes| {
                @memcpy(page[0..bytes.len], bytes);
                @memset(page[bytes.len..], 0);
            },
            .converted => |*from| while (from.block < blocks) {
                Convert.make(making.page, from.block, from.source, from.named, info.rate(), info.frames(), &self.made);
                // the block's frames to the page's 24 bits; what is beyond full scale held, counted
                const first = if (blocks == 1) 0 else from.block * core.audio.convert.block;
                const end = if (blocks == 1) page_frames else first + core.audio.convert.block;
                load.clipped +|= arena_module.sample.putFloats(page, first, self.made[first..end]);
                from.block += 1;
                if (from.block == blocks) break;
                const now = os.sys.monotonicNs();
                if (now >= until) {
                    load.spent.convert_ns += now - began;
                    return;
                }
            },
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
        if (ticket) |t| _ = self.arena.publish(t);
        if (lane.overview.chunk(p, self.pcm[0..here])) self.showOverview(l);
        if (lane.rows.chunk(p, self.pcm[0..here])) lane.rows_changed = true;
        now = os.sys.monotonicNs();
        load.spent.waveform_ns += now - began;
        load.next_page += 1;
        if (lane.holds == .filling and load.next_page >= @min(lane.pages, config.load.ready_pages)) {
            lane.holds = .ready;
            self.tell(l);
            self.showArt(l);
            log.info("lane {d}: ready {d} ms after it was asked, {d} of the file's bytes read", .{ l, (now - lane.asked_ns) / std.time.ns_per_ms, load.arrived });
        }
        if (load.refill) {
            if (now >= until) return;
            continue;
        }
        if (load.next_page == lane.pages) {
            // a streamed track's resume points are all noted: its refills may begin
            if (lane.streamed) lane.indexed = true;
            const ms = @max((now - lane.asked_ns) / std.time.ns_per_ms, 1);
            log.info("lane {d}: the whole track, {s}, {s} {d} ms after it was asked: {d} bytes read, {d} kB/s", .{ l, if (load.mark != null) "stored as it came" else "converted", if (lane.streamed) "passed, its share resident," else "resident", ms, load.arrived, load.arrived / ms });
            const spent = load.spent;
            log.info("lane {d}: on the disk thread: decoding {d} ms (its longest frame {d} us), making the pages {d} ms, the waveforms {d} ms, moving the load window {d} ms ({d} times, {d} kB); its longest turn {d} us", .{ l, spent.decode_ns / std.time.ns_per_ms, spent.decode_frame_most_ns / std.time.ns_per_us, spent.convert_ns / std.time.ns_per_ms, spent.waveform_ns / std.time.ns_per_ms, spent.window_ns / std.time.ns_per_ms, spent.window_moves, spent.window_moved / 1000, spent.turn_most_ns / std.time.ns_per_us });
            const clipped = load.clipped +| self.decoding.clipped;
            if (clipped != 0) log.info("lane {d}: {d} samples held to full scale", .{ l, clipped });
            if ((load.find == null and load.marks == null) or load.read_end) return self.endLoad();
            return;
        }
        if (now >= until) return;
    }
}

/// Where a page's first frame is in a page-form file.
fn storedAt(form_mark: form.Mark, page: u32) u64 {
    return form_mark.audio_offset + @as(u64, page) * Arena.page_bytes;
}

/// A page of a page-form file: its frames' bytes, from the window, the track's frames alone
/// for its last. Null when they have not all arrived; when no more will, the lane is `lost`,
/// and what arrived of the page is not made into a page with silence after it.
fn storedPage(self: *Loader, load: *Load, form_mark: form.Mark, page: u32) ?Making.From {
    const at = storedAt(form_mark, page);
    const end = @min(at + Arena.page_bytes, form_mark.audio_offset + form_mark.audioBytes());
    if (load.arrived >= end) return .{ .stored = self.region[@intCast(at - load.base)..@intCast(end - load.base)] };
    if (load.read_end) self.lost(load.lane) else load.stalled = true;
    return null;
}

/// A page of any other file: the frames the conversion names for it, unpacked or decoded.
/// Null when they are not to be had now: their bytes have not arrived, the turn ended first,
/// or the file does not give them, and the lane is `lost`.
fn convertedPage(self: *Loader, load: *Load, info: core.audio.Header, page: u32, until: u64) ?Making.From {
    const named = Convert.needs(page, info.rate(), info.frames());
    const began = os.sys.monotonicNs();
    // a compressed file's frames are decoded one a call, the clock looked at between: the
    // turn ends at `until` with the page's frames still wanted, to go on at the next
    var frame_began = began;
    const supplied = while (true) {
        const decoded = self.decoding.frames_decoded;
        const supply = self.decoding.frames(info, self.window(load), named, 1);
        const now = os.sys.monotonicNs();
        if (self.decoding.frames_decoded != decoded) load.spent.decode_frame_most_ns = @max(load.spent.decode_frame_most_ns, now - frame_began);
        if (supply != .later or now >= until) break supply;
        frame_began = now;
    };
    load.spent.decode_ns += os.sys.monotonicNs() - began;
    const source = switch (supplied) {
        .ready => |frames| frames,
        .wait => {
            load.stalled = true;
            return null;
        },
        .later => return null,
        .lost => {
            if (self.decoding.failed) |failed| log.warn("lane {d}: the frame at byte {d} does not decode ({t}): nothing more of the file is read", .{ load.lane, failed.at, failed.why });
            self.lost(load.lane);
            return null;
        },
    };
    // the first pass notes where each page's frames can be had again
    if (!load.refill) self.points[load.lane][page] = self.decoding.noted orelse from_start;
    return .{ .converted = .{ .named = named, .source = source } };
}

/// A lane's file is no longer read from, its track not whole: what is resident plays on.
fn lost(self: *Loader, l: u8) void {
    const lane = &self.lane[l];
    self.endLoad();
    lane.refill = .none;
    switch (lane.holds) {
        .filling, .ready => {
            lane.holds = .gone;
            self.tell(l);
            log.info("lane {d}: its file is not read from any more: what is resident plays on", .{l});
        },
        .none, .gone => {},
    }
}

/// Where each deck's playhead is, from what the decks publish: a lane's detail rows are
/// those around it. A window that moves owes the rows it gained, made in the turns' budget
/// (`remakeRows`). And where its points are, `points`, read when the deck has published
/// them anew: a streamed lane keeps the pages round each.
pub fn playheads(self: *Loader, reports: *const [board.decks]?*rt.Published(engine.Report), points: *const [board.decks]?*rt.Published(engine.report.Points)) void {
    for (std.enums.values(board.Deck)) |deck| {
        const published = reports[@backingInt(deck)] orelse continue;
        var report: engine.Report = undefined;
        // a report that cannot be read whole is no report this tick
        if (published.read(&report) == null) continue;
        const l = lane_module.of(deck);
        const lane = &self.lane[l];
        if (lane.holds == .none) continue;
        // a playhead of another load is not this lane's
        const of = report.view.of orelse continue;
        if (@as(u32, @bitCast(of)) != @as(u32, @bitCast(lane.loaded))) continue;
        if (lane.rows.follow(report.view.at.frame / detail.row_frames)) {
            // what the window it left still owed is no row of this one's
            const window_first = lane.rows.first * detail.row_frames;
            lane.remake_from = if (window_first < lane.frames) window_first / page_frames else null;
            lane.rows_changed = true;
        }
        lane.playhead_page = report.view.at.frame / page_frames;
        lane.cue_page = report.view.cue / page_frames;
        if (points[@backingInt(deck)]) |says| self.mark(lane, says);
        self.follow(l);
    }
}

/// A lane's deck's points, by their pages, taken when the deck has published them anew: its
/// hot cues, then its stored loops' starts. Those of another load are none of this lane's.
fn mark(_: *const Loader, lane: *Lane, says: *rt.Published(engine.report.Points)) void {
    if (says.generation() == lane.marked_seen) return;
    var said: engine.report.Points = undefined;
    // a read that meets the write is made again at the next look
    lane.marked_seen = says.read(&said) orelse return;
    lane.marked = @splat(null);
    const of = said.of orelse return;
    if (@as(u32, @bitCast(of)) != @as(u32, @bitCast(lane.loaded))) return;
    const hot_cues = core.model.points.hot_cues;
    for (lane.marked[0..hot_cues], said.hot) |*page, hot| page.* = if (hot) |frame| frame / page_frames else null;
    for (lane.marked[hot_cues..], said.loops) |*page, kept| page.* = if (kept) |loop| loop.in / page_frames else null;
}

/// A streamed lane's window, kept about its playhead, its cue's pages and its points': a
/// refill asked when the window by the playhead has moved far enough from the one last
/// aimed at, the playhead stands on a page the lane does not hold, or a page of the cue's
/// or of a point's is not held.
/// Once its first pass has ended, while it plays on its source, with no load of its own
/// asked and no refill already asked.
fn follow(self: *Loader, l: u8) void {
    const lane = &self.lane[l];
    if (!lane.streamed or !lane.indexed or lane.holds != .ready or lane.asked != .none or lane.refill != .none) return;
    const at = windowAt(lane);
    const moved = @max(at, lane.aimed) - @min(at, lane.aimed) >= config.load.stream_refill_pages;
    const missing = lane.playhead_page < lane.pages and self.arena.lookup(l, lane.playhead_page) == null;
    if (!moved and !missing and self.owed(l) == null) return;
    lane.aimed = at;
    self.askRefill(l);
}

/// The first page of a streamed lane's window by its playhead: a minute behind it, the
/// window held inside the track.
fn windowAt(lane: *const Lane) u32 {
    const behind = lane.playhead_page -| config.load.stream_behind_pages;
    return @min(behind, lane.pages - window_pages);
}

/// A streamed lane's cue's pages: from its cue point's page, inside the track.
fn cueOf(lane: *const Lane) Run {
    const first = @min(lane.cue_page, lane.pages);
    return .{ .first = first, .end = @min(first + cue_pages, lane.pages) };
}

/// The runs a streamed lane keeps beside its playhead's window: its cue's pages, then each
/// point's.
const kept_runs = 1 + marked_most;

/// A streamed lane's kept run `i`: null for a point the deck has not. A point's pages begin
/// `config.load.stream_point_lead_pages` before its own, inside the track.
fn keptRun(lane: *const Lane, i: usize) ?Run {
    if (i == 0) return cueOf(lane);
    const page = lane.marked[i - 1] orelse return null;
    const first = @min(page -| config.load.stream_point_lead_pages, lane.pages);
    return .{ .first = first, .end = @min(first + point_pages, lane.pages) };
}

/// The first page of a streamed lane's kept runs that it does not hold, and the run it is of.
fn owed(self: *const Loader, l: u8) ?struct { Run, u32 } {
    const lane = &self.lane[l];
    for (0..kept_runs) |i| {
        const run = keptRun(lane, i) orelse continue;
        if (self.firstMissing(l, run.first, run.end)) |p| return .{ run, p };
    }
    return null;
}

/// Whether a page is in one of a streamed lane's kept runs.
fn isKept(lane: *const Lane, p: u32) bool {
    for (0..kept_runs) |i| {
        const run = keptRun(lane, i) orelse continue;
        if (p >= run.first and p < run.end) return true;
    }
    return false;
}

/// A refill asked: in the queue for the region, after what was asked before it.
fn askRefill(self: *Loader, l: u8) void {
    self.lane[l].refill = .waiting;
    self.queue[self.queued] = l;
    self.queued += 1;
}

/// The next run a refill makes of a streamed lane's window, its cue's pages and its points':
/// the pages it does not hold, from the first after the playhead in the window, then the
/// first of the cue's, then of each point's, then the first in the window behind the
/// playhead; up to the next page it holds or the end of what it was found in. Null when all
/// are whole.
fn nextRun(self: *const Loader, l: u8) ?Run {
    const lane = &self.lane[l];
    const end = lane.aimed + window_pages;
    const from = std.math.clamp(lane.playhead_page, lane.aimed, end);
    const in: Run, const first = if (self.firstMissing(l, from, end)) |p|
        .{ .{ .first = from, .end = end }, p }
    else if (self.owed(l)) |found|
        found
    else if (self.firstMissing(l, lane.aimed, from)) |p|
        .{ .{ .first = lane.aimed, .end = from }, p }
    else
        return null;
    var stop = first;
    while (stop < in.end and self.arena.lookup(l, stop) == null) stop += 1;
    return .{ .first = first, .end = stop };
}

fn firstMissing(self: *const Loader, l: u8, from: u32, end: u32) ?u32 {
    var p = from;
    while (p < end) : (p += 1) if (self.arena.lookup(l, p) == null) return p;
    return null;
}

/// A refill's turn of the region, when its lane still plays a streamed track from a source
/// that is there and its window is not whole: its file is opened again. False when there is
/// nothing for it to do.
fn beginRefill(self: *Loader, l: u8) bool {
    const lane = &self.lane[l];
    lane.refill = .none;
    if (!lane.streamed or lane.holds != .ready) return false;
    const there = switch (lane.held_source) {
        .drive => |socket| self.drives[@backingInt(socket)].state == .present,
        .peer => self.peer_present and lane.held_peer_epoch == self.peer_epoch,
    };
    if (!there) return false;
    if (self.nextRun(l) == null) return false;
    self.active = .{ .lane = l, .source = lane.held_source, .refill = true };
    lane.refill = .running;
    return true;
}

/// A refill's file is open again, and is the one loaded: the pages held outside the window,
/// the cue's pages and the points' are given up, which they are not for a file that did not
/// open or has changed; the next run is read from where its first page's frames can be had,
/// the decoding resumed there: a page-form file's at the page's own bytes.
fn refillOpened(self: *Loader, l: u8) void {
    const lane = &self.lane[l];
    const load = &self.active.?;
    // the deck may have said other points while the file was opened
    const run = self.nextRun(l) orelse return self.refilled(l);
    var p: u32 = 0;
    var given: u32 = 0;
    while (p < lane.pages) : (p += 1) {
        if (p >= lane.aimed and p < lane.aimed + window_pages) continue;
        if (isKept(lane, p)) continue;
        given += @intFromBool(self.arena.giveUp(l, p));
    }
    log.info("lane {d}: refill: pages {d} to {d} of the window from {d}, the playhead at {d}; {d} given up", .{ l, run.first, run.end - 1, lane.aimed, lane.playhead_page, given });
    load.next_page = run.first;
    load.end_page = run.end;
    const file_bytes = lane.held_file_bytes;
    const info = lane.held_info;
    const from = @min(file_bytes, if (lane.held_mark) |form_mark| storedAt(form_mark, run.first) else from: {
        const point = self.points[l][run.first];
        self.decoding.resumeAt(info, if (point.byte == from_start.byte) null else point);
        break :from self.decoding.keepFrom(info, Convert.needs(run.first, info.rate(), info.frames()));
    });
    load.file_bytes = file_bytes;
    load.base = from;
    load.arrived = from;
    load.read_end = from >= file_bytes;
    load.failures = 0;
    load.stalled = false;
    load.find = null;
    load.info = info;
    load.mark = lane.held_mark;
}

/// A refill's run made, or given up: its turn of the region ends, and the next run of the
/// window, if there is one, is asked for.
fn refilled(self: *Loader, l: u8) void {
    const lane = &self.lane[l];
    self.endLoad();
    lane.refill = .none;
    if (lane.holds == .ready and self.nextRun(l) != null) self.askRefill(l);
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
        self.showRows(@intCast(l));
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
    if (load.refill and load.info == null) {
        if (!load.flying) try self.ask(l, .open, .{ .open = .{ .volume = load.source.volume(), .path = lane.held_path[0..lane.held_path_len :0], .access = .read } });
    } else if (load.info == null and lane.asked == .opening) {
        if (!load.flying) try self.ask(l, .open, .{ .open = .{ .volume = lane.source.volume(), .path = lane.path[0..lane.path_len :0], .access = .read } });
    } else {
        if (!load.flying and !load.read_end) if (load.file) |file| {
            const free = self.room(load);
            if (free == 0 and load.stalled) {
                // the window full of bytes a page needs, and no page made of them: no
                // read could change that
                log.warn("lane {d}: the load window's {d} bytes from byte {d} make no page", .{ l, self.region.len, load.base });
                return self.lost(l);
            }
            if (free == 0 and load.next_page >= load.end_page) {
                // every page made and the window full of what follows the audio: the tag
                // is not in reach, and the load ends without its picture and its marks
                log.warn("lane {d}: the tag lies past the load window's {d} bytes after the audio: not looked for further", .{ l, self.region.len });
                load.find = null;
                if (load.marks != null) {
                    self.marks_out.marks = .{};
                    self.showMarks(l);
                }
                return self.endLoad();
            }
            if (free != 0) {
                const at: usize = @intCast(load.arrived - load.base);
                const want: usize = @intCast(@min(config.load.read_bytes, free, load.file_bytes - load.arrived));
                if (want != 0) try self.ask(l, .read, .{ .read = .{ .file = file, .offset = load.arrived, .into = self.region[at..][0..want] } });
            }
        };
        self.makePages(until);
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
        std.debug.assert(config.load.source_frames * core.audio.pcm.Depth.s24.frameBytes() <= config.load.window_move_most);
        std.debug.assert(core.constants.audio.flac_max_block * core.audio.pcm.Depth.s24.frameBytes() + 1024 <= config.load.window_move_most);
        // nor does a page stored as it came
        std.debug.assert(Arena.page_bytes <= config.load.window_move_most);
    }
    const free = self.region.len - @as(usize, @intCast(load.arrived - load.base));
    if (free >= config.load.read_bytes or load.info == null) return free;
    // the first byte any page from the next on needs: the next's first source frame, or a
    // compressed file's next frame to decode
    // with every page made, what is still read is for the picture and the marks: a WAV's or
    // an AIFF's tag after its audio, which their finds walk to from the audio's end
    const keep_from = if (load.next_page >= load.end_page) switch (load.info.?) {
        .pcm => |info| @min(load.arrived, info.audio_offset + info.audio_bytes),
        .flac, .mp3 => load.arrived,
    } else if (load.mark) |form_mark| @min(load.arrived, storedAt(form_mark, load.next_page)) else @min(load.arrived, self.decoding.keepFrom(load.info.?, Convert.needs(load.next_page, load.info.?.rate(), load.info.?.frames())));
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

/// The first waiting lane takes the region, when the source of the file chosen for it is
/// still there: a socket's drive present, or the peer reached since it was chosen.
fn begin(self: *Loader) void {
    while (self.queued != 0) {
        const l = self.queue[0];
        std.mem.copyForwards(u8, self.queue[0 .. self.queued - 1], self.queue[1..self.queued]);
        self.queued -= 1;
        const lane = &self.lane[l];
        if (lane.refill == .waiting) {
            if (self.beginRefill(l)) return;
            continue;
        }
        const chosen = lane.chosen.?;
        const there = switch (chosen.chosen.source) {
            .drive => |socket| self.drives[@backingInt(socket)].state == .present,
            .peer => self.peer_present and chosen.peer_epoch == self.peer_epoch,
        };
        if (!there) {
            lane.asked = .none;
            lane.refused = .{ .request = lane.request, .why = .no_stick };
            self.tell(l);
            continue;
        }
        lane.source = chosen.chosen.source;
        const path = chosen.chosen.path.slice();
        @memcpy(lane.path[0..path.len], path);
        lane.path_len = @intCast(path.len);
        lane.path[lane.path_len] = 0;
        self.active = .{ .lane = l, .source = lane.source };
        lane.asked = .opening;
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
        const window_end = @min(@as(u64, lane.rows.first + config.waveform.detail_rows) * detail.row_frames, lane.frames);
        while (@as(u64, p) * page_frames < window_end) : (p += 1) {
            if (!lane.rows.wants(p)) continue;
            const n = @min(page_frames, lane.frames - p * page_frames);
            if (arena_module.read.run(Arena, self.arena, lane.loaded, p * page_frames, self.pcm[0..n]) != 0) continue;
            if (lane.rows.chunk(p, self.pcm[0..n])) lane.rows_changed = true;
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

/// What a lane says, published: the track it holds while ready or gone; the load asked,
/// or the track committed and not yet ready, as loading; else the last refused.
fn tell(self: *Loader, l: u8) void {
    const lane = &self.lane[l];
    const track: lane_module.Track = .{ .request = lane.held_request, .loaded = lane.loaded, .frames = lane.frames, .name = lane.held_name };
    // the file asked by its last name, from the choice: the lane's path is the old load's
    // until the asked one begins
    const path = if (lane.chosen) |*c| c.chosen.path.slice() else "";
    const asked_name: lane_module.Name = .of(if (std.mem.lastIndexOfScalar(u8, path, '/')) |slash| path[slash + 1 ..] else path);
    const said: Said = .{
        .held = switch (lane.holds) {
            .none, .filling => .none,
            .ready => .{ .ready = track },
            .gone => .{ .gone = track },
        },
        .asked = if (lane.asked != .none)
            .{ .loading = .{ .request = lane.request, .name = asked_name } }
        else if (lane.holds == .filling)
            .{ .loading = .{ .request = lane.held_request, .name = lane.held_name } }
        else if (lane.refused) |r|
            .{ .refused = .{ .request = r.request, .why = r.why } }
        else
            .none,
    };
    self.said[l].publish(&said);
}
