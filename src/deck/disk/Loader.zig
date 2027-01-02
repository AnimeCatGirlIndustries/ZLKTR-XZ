//! A lane's load, from the request to a track the deck can play: which file, its bytes read
//! through the load region's window, its header, the lane committed in the arena, its pages
//! made from the track's start, its overview and its detail rows, and what the lane says of
//! itself. The disk thread's: every function here is called on that thread, which hands it
//! each request, each op's result and the helper's answers, and calls `turn` once a turn
//! of its own.
//!
//! Loads go on side by side, each in a place of its own (`Work`): a region, a decoder and a
//! picture. A lane has two, so the track it holds goes on being made while the file asked
//! after it is opened and its header read. What the loads share is the requests a source
//! may have in flight, one of a drive's and a few of a peer's, and the thread's turn;
//! `order.zig` says whose each is.
//!
//! A region is a window of a file's bytes read ahead of the decoder: read front to back in
//! large reads, the bytes a page still needs moved to the window's start when there is no room.
//! As they arrive the header is parsed and the pages are made in order, so a track is ready
//! after its first pages. When the track is whole the region's pages go back to the kernel.
//! A track longer than its lane's share is streamed: its first pass keeps the share and notes
//! every page's resume point, and refills, each a load of its own, keep a window of it about
//! the deck's playhead (files.md, "A track longer than its lane's share").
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
const order = @import("order.zig");
const Reads = @import("Reads.zig");

const log = std.log.scoped(.disk);
const Socket = board.usb.Socket;
const sockets = board.usb.sockets;
const Arena = arena_module.Deck;
const Said = lane_module.Said;

const Loader = @This();

pub const lanes = Arena.lanes;
const page_frames = arena_module.read.pageFrames(Arena);

/// A lane's overview and its detail window as they are made, a page at a time: zlktr-core's.
const Overview = core.audio.waveform.Overview(core.constants.waveform.overview_columns, Arena.max_track_pages, page_frames);
const Rows = core.audio.waveform.Detail(config.waveform.detail_rows, page_frames);
const Op = core.files.op.Op;
const Done = core.files.op.Done;

/// Where a lane's track is read from: a socket's drive, or the peer.
pub const Source = io.Source;

/// A track's file: where the browser chose it, and the peer's count of comings and goings
/// then; and, once it is open, the device it was opened on when it is another device's, its
/// version, which a play of it is reported with (spec/net.md, a play reported to the device
/// that holds the file), and its length. A refill's open is held to the version and length.
const File = struct {
    chosen: browser.Chosen,
    peer_epoch: u32,
    holder: ?core.ids.Uid = null,
    version: u32 = 0,
    bytes: u64 = 0,

    /// Its last name: a peer's as a drive's in its root.
    fn name(file: *const File) lane_module.Name {
        const path = file.chosen.path.slice();
        return .cut(if (std.mem.lastIndexOfScalar(u8, path, '/')) |slash| path[slash + 1 ..] else path);
    }
};

const Lane = struct {
    /// The load asked and not yet committed in the arena: none; waiting for a place, one
    /// let go of still having an op in flight; its file being opened; its bytes arriving and
    /// its header not yet known. The track held goes on as it is meanwhile.
    asked: enum { none, waiting, opening, reading } = .none,
    /// The track committed in the arena: none; its pages being made and not yet ready;
    /// ready, its first pages made and the rest being made or made; gone, nothing more of it
    /// read, what is resident staying.
    holds: enum { none, filling, ready, gone } = .none,
    /// The last load refused, until another is asked or the lane is let go.
    refused: ?core.Refusal = null,
    /// The file asked last, and the file of the track held.
    wanted: ?File = null,
    held: ?File = null,
    /// The track's length in the arena's frames, and in pages.
    frames: u32 = 0,
    pages: u32 = 0,
    loaded: arena_module.Loaded = undefined,
    /// When the load was asked.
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
    /// The header of the track held, and its mark when its file is in the page form: what a
    /// streamed track's refills read again.
    held_info: core.audio.Header = undefined,
    held_mark: ?form.Mark = null,
    /// The deck's playhead and its cue point, by their pages, as last published; and the
    /// first page of the playhead's window the refills last aimed at.
    playhead_page: u32 = 0,
    /// Its deck plays it, as last published.
    playing: bool = false,
    cue_page: u32 = 0,
    aimed: u32 = 0,
    /// The deck's hot cues and its stored loops' starts, by their pages, as the deck last
    /// said them of this load; and the generation of what it publishes they were read at.
    marked: [marked_most]?u32 = @splat(null),
    marked_seen: u32 = 0,
    /// A streamed track's refill: none; waiting for a place; under way. And when its first
    /// run was asked, which it keeps through the runs that follow.
    refill: enum { none, waiting, running } = .none,
    refill_ns: u64 = 0,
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

comptime {
    // every rate taken is one the conversion makes without folding
    for (core.constants.audio.file_rates_hz) |r| std.debug.assert(Convert.fits(r, 0));
}

/// A resume point of none: the page's frames are had from the file's start.
const from_start: core.audio.decoding.Point = .{ .byte = std.math.maxInt(u32), .frame = 0 };

/// The places loads have: a lane's two, for the track it holds and the file asked after it.
const works_a_lane = 2;
const works = works_a_lane * lanes;
/// The load regions' memory, which the program maps.
pub const region_bytes = @as(usize, works) * config.load.window_bytes;

/// A place for a load: what one has of its own, kept from one load to the next.
const Work = struct {
    at: u8,
    load: ?Load = null,
    /// The path of the load's file on its source: an open in flight borrows it.
    path: browser.Path = .{},
    /// A window of the load's file.
    region: []u8,
    /// The load's file decoded, or unpacked, into the frames its pages are made of.
    decoding: Decoding = .{},
    /// The load's picture as it is found: copied here, published at its ready.
    art: lane_module.Artwork = .{},
    /// A page a streamed track's first pass makes past the share, not kept.
    scratch: [Arena.page_bytes]u8 = undefined,
};

/// A load under way: a file asked, the track held still being made, or its refill.
const Load = struct {
    lane: u8,
    /// When it was asked: its place in the order, and what the log says of its speed.
    asked_ns: u64,
    /// Where its file is: the source of the load asked, or of the streamed track refilled.
    source: Source,
    /// A streamed track's refill, not a load: its file opened again and read from the
    /// resume point of its first page; nothing of it can refuse or commit the lane.
    refill: bool = false,
    file: ?core.files.op.File = null,
    /// The file's length as it was opened; the file's byte at the region's start, and the
    /// reads that fill the region after it.
    file_bytes: u64 = 0,
    base: u64 = 0,
    reads: Reads = .{},
    /// Its file is being opened.
    opening: bool = false,
    /// Let go of with an op in flight: every one is to be given up (`Files.abandon`).
    abandon: bool = false,
    /// Let go of: its lane is no longer its. It keeps its place and its file until its ops
    /// in flight come back, as they borrow them (files/op.zig).
    over: bool = false,
    /// Its header, once it is whole: the lane is committed from then.
    info: ?core.audio.Header = null,
    /// An MP3 whose start does not say its length: its frames counted as the file arrives,
    /// those counted let go. The file is then read again from its start, when any was.
    counting: ?core.audio.mp3.Counting = null,
    /// The bytes read of a file that is being read again: the whole of it, more than the
    /// window holds. 0 for one read once.
    read_before: u64 = 0,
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

    /// The bytes read for it, those read twice counted twice.
    fn read(load: *const Load) u64 {
        return load.read_before + load.reads.arrived;
    }

    /// Its ops in flight.
    fn flying(load: *const Load) u8 {
        return @intFromBool(load.opening) + load.reads.flying();
    }

    /// The first byte the looks for a WAV's or an AIFF's picture and tags still need: where
    /// each stands among the file's chunks, or the picture or the tag's chunk it has found. Past
    /// what has arrived when a chunk both have stepped over ends there.
    fn soughtFrom(load: *const Load) u64 {
        var from: u64 = std.math.maxInt(u64);
        if (load.find) |find| from = switch (find.where) {
            .chunks => |walk| if (walk) |w| w.at else 0,
            .copy => |found| found.offset,
            // the other containers' places, and a look that has ended
            .flac, .mp3, .done => from,
        };
        if (load.marks) |tags| from = @min(from, if (tags.place) |place| switch (place) {
            // its chunk's header, where the picture's look stands in the same tag: one move
            // is then both's
            .id3 => |tag| tag.offset -| 8,
            .flac => from,
        } else if (tags.where.walk) |w| w.at else 0);
        return from;
    }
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
    /// load's own scratch page, for the overview and the rows, and not kept.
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
/// Each lane's marks, read from its file's tags: published once a load.
marks: *[lanes]rt.Published(lane_module.Marks),
/// A read of marks: core's working room, the marks at the file's rate, and what is
/// published of them, at the arena's. Used within one call.
marks_room: core.model.marks.Room = .{},
marks_read: core.model.marks.Marks = .{},
marks_out: lane_module.Marks = .{},
lane: [lanes]Lane = @splat(.{}),
/// The loads' places: a lane's `works_a_lane` beside each other, the lanes in their order.
work: [works]Work = undefined,
/// The peer whose files may be read, null for none: the disk thread says.
peer: ?core.ids.Uid = null,
peer_epoch: u32 = 0,
/// Files to be let go of when the files' table has room for the op.
closes: [2 * works]?core.files.op.File = @splat(null),
/// A page's own frames, for its overview and rows. Used within one call.
pcm: [page_frames][2]f32 = undefined,
/// A block as the conversion makes it, before its frames go to the arena's 24 bits. Used
/// within one call.
made: [page_frames][2]f32 = undefined,
/// A lane's overview and its window as they are published, with the load they are of: made
/// here from the lane's builders when they change. Used within one call.
overview_out: waveform.Overview = .{},
rows_out: detail.Detail = .{},
/// Each lane's pages' resume points, noted as its track's first pass makes them.
points: [lanes][Arena.max_track_pages]core.audio.decoding.Point = undefined,

/// Make the loader's value, in place. Every lane says it is empty.
pub fn init(self: *Loader, arena: *Arena, all: *io.Files, drives: *const [sockets]volume.Drive, said: *[lanes]rt.Published(Said), overviews: *[lanes]rt.Published(waveform.Overview), details: *[lanes]rt.Published(detail.Detail), artworks: *[lanes]rt.Published(lane_module.Artwork), marks: *[lanes]rt.Published(lane_module.Marks), region: []u8) void {
    self.* = .{ .arena = arena, .all = all, .drives = drives, .said = said, .overviews = overviews, .details = details, .artworks = artworks, .marks = marks };
    std.debug.assert(region.len == region_bytes);
    for (&self.work, 0..) |*w, i| {
        w.at = @intCast(i);
        w.load = null;
        w.region = region[i * config.load.window_bytes ..][0..config.load.window_bytes];
        w.decoding = .{};
        w.art = .{};
    }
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

/// Whether a load is reading a socket's drive now, or is about to, its file not yet open: a
/// write to it waits.
pub fn reading(self: *const Loader, socket: Socket) bool {
    for (&self.work) |*w| {
        const load = w.load orelse continue;
        if (!std.meta.eql(load.source, Source{ .drive = socket })) continue;
        // its file is let go of as its reading stops, with pages still to make
        const to_open = load.file == null and !load.over and !load.reads.stopped;
        if (to_open or !load.reads.ended() or load.flying() != 0) return true;
    }
    return false;
}

/// Whether there is work to do now: a moved window's rows, a page being made, or one that
/// could be. The thread then turns again at once, not on a tick.
pub fn busy(self: *const Loader) bool {
    for (&self.lane) |*l| if (l.remake_from != null) return true;
    for (&self.work) |*w| {
        const load = w.load orelse continue;
        if (load.over or load.info == null) continue;
        if (load.making != null or (!load.stalled and load.next_page < load.end_page)) return true;
    }
    return false;
}

fn worksOf(self: *Loader, l: u8) *[works_a_lane]Work {
    return self.work[@as(usize, l) * works_a_lane ..][0..works_a_lane];
}

/// The load of the file asked of a lane, its header not yet known.
fn askedWork(self: *Loader, l: u8) ?*Work {
    for (self.worksOf(l)) |*w| if (w.load) |load| if (!load.over and !load.refill and load.info == null) return w;
    return null;
}

/// The load of the track a lane holds: its pages still being made, or its refill.
fn heldWork(self: *Loader, l: u8) ?*Work {
    for (self.worksOf(l)) |*w| if (w.load) |load| if (!load.over and (load.refill or load.info != null)) return w;
    return null;
}

fn freeWork(self: *Loader, l: u8) ?*Work {
    for (self.worksOf(l)) |*w| if (w.load == null) return w;
    return null;
}

/// A file chosen in the browser, for this deck: copied before the browser can change. The
/// file is loaded, or refused with why; no other file is tried. A track the lane holds goes
/// on, its pages still to be made among it, until the file is known to load. One committed
/// and not yet ready is let go: nobody has it, and the file asked last is the one wanted.
pub fn loadFile(self: *Loader, deck: board.Deck, chosen: *const browser.Chosen) void {
    const l = lane_module.of(deck);
    self.dropAsked(l);
    const lane = &self.lane[l];
    if (lane.holds == .filling) self.release(l);
    lane.refused = null;
    lane.wanted = .{ .chosen = chosen.*, .peer_epoch = self.peer_epoch };
    lane.asked_ns = os.sys.monotonicNs();
    lane.asked = .waiting;
    self.tell(l);
}

/// A load asked of this deck refused before it is begun: a choice of a page the browser no
/// longer shows. The track held stays; a load asked before it is let go.
pub fn refuseAsked(self: *Loader, deck: board.Deck, why: core.Refusal) void {
    self.refuse(lane_module.of(deck), why);
}

/// The load asked of the lane and not committed is let go, its load ended if it has begun.
fn dropAsked(self: *Loader, l: u8) void {
    if (self.askedWork(l)) |w| self.endLoad(w);
    self.lane[l].asked = .none;
}

/// A streamed lane's refill, waiting or under way, let go. What it made stays; the track
/// plays on what the lane holds.
fn dropRefill(self: *Loader, l: u8) void {
    const lane = &self.lane[l];
    if (lane.refill == .running) if (self.heldWork(l)) |w| self.endLoad(w);
    lane.refill = .none;
}

/// The track the lane holds is let go: its pages are free, its overview and rows cleared.
/// Its load ended first, if it is still being made.
fn release(self: *Loader, l: u8) void {
    const lane = &self.lane[l];
    self.dropRefill(l);
    lane.streamed = false;
    lane.indexed = false;
    if (self.heldWork(l)) |w| self.endLoad(w);
    if (lane.holds != .none) self.arena.release(l);
    lane.holds = .none;
    lane.overview.begin(0);
    self.showOverview(l);
    lane.rows.begin(0, config.arena.rate, 0);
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

/// The load is over. Its ops still in flight borrow its region or the path until their
/// results, the last of which frees its place (`finish`); nothing of it is touched before.
fn endLoad(self: *Loader, w: *Work) void {
    const load = &w.load.?;
    load.over = true;
    load.find = null;
    load.marks = null;
    // a page half made is not going to be: its page of the arena is free again
    if (load.making) |m| if (m.ticket) |ticket| {
        _ = self.arena.abandon(ticket);
    };
    load.making = null;
    if (load.flying() == 0) return self.finish(w);
    // its ops in flight are wanted no more: given up at the loader's next turn, so that the
    // place is free when their results come, and not at a read's deadline
    load.abandon = true;
}

/// The load over and nothing of it in flight: its file let go, the region's pages given back
/// to the kernel, and its place free.
fn finish(self: *Loader, w: *Work) void {
    const load = w.load.?;
    std.debug.assert(load.over and load.flying() == 0);
    if (load.file) |file| self.close(file);
    // the pages the window's bytes were had in, to their last whole page: never more than
    // the file's bytes asked, however far the window was moved
    const asked = @max(load.read_before, load.reads.asked);
    const used = std.mem.alignForward(usize, @intCast(@min(asked, w.region.len)), std.heap.page_size_min);
    if (used != 0) os.sys.forgetPages(w.region[0..@min(used, w.region.len)]);
    w.load = null;
}

/// Nothing more of the load's file is to be read: it is let go of now, or when the last read
/// in flight comes back.
fn readEnded(self: *Loader, load: *Load) void {
    load.reads.stop();
    if (load.flying() != 0) return;
    if (load.file) |file| self.close(file);
    load.file = null;
}

/// A drive is leaving: what was loaded from it is gone, and a load from it is refused or
/// goes on with the bytes that arrived.
pub fn left(self: *Loader, source: Source) void {
    for (&self.work) |*w| {
        const load = if (w.load) |*of| of else continue;
        if (load.over or !std.meta.eql(load.source, source)) continue;
        // a load not committed is refused, the track held staying; a committed one, or a
        // refill, gets nothing more: what has arrived is made into pages, and the lane is
        // `lost` at the first page it does not hold. The reads in flight still come back, given
        // up by `Files` as the volume leaves. A refill not yet opened is gone at once.
        if (load.info != null) self.readEnded(load) else if (load.refill) self.lost(w) else self.refuse(load.lane, .no_stick);
    }
    for (&self.lane, 0..) |*lane, i| {
        const held = &(lane.held orelse continue);
        if (!std.meta.eql(held.chosen.source, source) or self.heldWork(@intCast(i)) != null) continue;
        if (lane.holds == .ready) {
            lane.holds = .gone;
            self.tell(@intCast(i));
        }
    }
}

/// A load over that has made all it was to make. Its source may have left with the bytes of
/// its last pages here: no more of the track is read then.
fn finished(self: *Loader, w: *Work) void {
    const l = w.load.?.lane;
    const lane = &self.lane[l];
    self.endLoad(w);
    if (lane.holds != .ready or self.there(&lane.held.?)) return;
    lane.refill = .none;
    lane.holds = .gone;
    self.tell(l);
}

/// What a play of a deck's track is reported with, when its file is another device's: the
/// device, the library and the path under its `audio/` as core reads them from the path the
/// file was opened by, and the file's version. A view of the lane, valid until its next load.
pub const Played = struct { holder: core.ids.Uid, audio: core.ninep.tree.Audio, version: u32 };

/// The play of the track `deck` holds, while it is the load `loaded` names and its file was
/// opened on another device, in a library's audio. Null for a stick's file: the deck
/// writes no library to a drive.
pub fn played(self: *const Loader, deck: board.Deck, loaded: arena_module.Loaded) ?Played {
    const lane = &self.lane[lane_module.of(deck)];
    if (lane.holds == .none or lane.loaded != loaded) return null;
    const held = &lane.held.?;
    const holder = held.holder orelse return null;
    const audio = core.ninep.tree.parseAudio(held.chosen.path.slice()) orelse return null;
    return .{ .holder = holder, .audio = audio, .version = held.version };
}

/// The peer whose files may be read now, or null, none's: the disk thread says. Going, what
/// was loaded from it is gone as a pulled drive's is.
pub fn peerIs(self: *Loader, peer: ?core.ids.Uid) void {
    if (!std.meta.eql(self.peer, peer)) self.peer_epoch +%= 1;
    self.peer = peer;
    if (peer == null) self.left(.peer);
}

/// The result of an op of the load at `at`, which keeps its place until every one it has in
/// flight is back.
pub fn done(self: *Loader, at: u8, what: io.Who.What, result: Done) void {
    const w = &self.work[at];
    const load = &w.load.?;
    const l = load.lane;
    const lane = &self.lane[l];
    if (what == .open) load.opening = false;
    if (load.over) {
        // for a load let go of: a file its op opened is let go of too, and with the last of
        // its ops the place is free
        if (result == .opened) self.close(result.opened.file);
        if (what == .read) load.reads.failed(what.read, false);
        return if (load.flying() == 0) self.finish(w);
    }
    switch (what) {
        .open => switch (result) {
            .opened => |opened| {
                load.file = opened.file;
                if (load.refill) {
                    if (opened.version == lane.held.?.version and opened.bytes == lane.held.?.bytes) return self.refillOpened(w);
                    // the points and the header are the file's that was loaded: another
                    // file's bytes at them are other audio under this track's waveform
                    log.warn("lane {d}: its file has changed since it was loaded, and is not read for a refill: what is held plays on", .{l});
                    return self.lost(w);
                }
                const wanted = &lane.wanted.?;
                wanted.holder = if (wanted.chosen.source == .peer) self.peer else null;
                wanted.version = opened.version;
                wanted.bytes = opened.bytes;
                // an empty file has nothing to read and nothing to wait for
                if (opened.bytes == 0) return self.refuse(l, .empty);
                load.file_bytes = opened.bytes;
                load.base = 0;
                load.reads = .begin(0, opened.bytes);
                load.info = null;
                lane.asked = .reading;
            },
            .failed => |fault| self.notOpened(w, fault),
            .read, .listed, .wrote, .ok => self.notOpened(w, .refused),
        },
        .read => |place| {
            switch (result) {
                .read => |n| {
                    const had = load.reads.arrived;
                    // fewer than asked only at the file's end: `Files` asks on after a short read
                    load.reads.landed(place, n);
                    // a read behind one still to come: nothing more to use yet
                    if (load.reads.ended()) self.cameToEnd(w) else if (load.reads.arrived != had) self.grown(w);
                },
                .failed => |fault| self.readFailed(w, place, fault),
                .opened, .listed, .wrote, .ok => self.readFailed(w, place, .refused),
            }
            // refused by its header, it is over
            if (w.load) |*still| if (!still.over and !still.reads.ended() and still.reads.lost()) {
                log.warn("lane {d}: {d} reads failed from {d}", .{ l, config.load.read_tries, still.reads.arrived });
                if (still.info == null) return self.refuse(l, .read_failed);
                self.readEnded(still);
            };
        },
    }
}

/// More of the load's file has arrived, or its end is known: its header parsed, and its
/// picture and its marks looked for.
fn grown(self: *Loader, w: *Work) void {
    w.load.?.stalled = false;
    if (w.load.?.info == null) self.parse(w);
    // refused by its header, it is over
    const load = w.load orelse return;
    if (load.over or load.info == null) return;
    self.look(w);
    self.readMarks(w);
}

/// Nothing more of the file will arrive: what has is used, and the file let go of, unless its
/// frames were being counted and it is now to be read again.
fn cameToEnd(self: *Loader, w: *Work) void {
    self.grown(w);
    if (w.load) |*load| if (!load.over and load.reads.ended()) self.readEnded(load);
}

/// The file did not open: a load is refused, and a refill leaves the track what it holds. The
/// drive's condition or the far end's, not the program's: a warning.
fn notOpened(self: *Loader, w: *Work, why: core.files.op.Fault) void {
    const l = w.load.?.lane;
    if (w.load.?.refill) {
        log.warn("lane {d}: its file did not open again for a refill ({t}): what is held plays on", .{ l, why });
        return self.lost(w);
    }
    log.warn("lane {d}: its file did not open ({t})", .{ l, why });
    self.refuse(l, .open_failed);
}

/// A read of the file failed: its bytes are asked again, until they have failed
/// `config.load.read_tries` times (`Reads.lost`). The drive's condition, not the program's: a
/// warning.
fn readFailed(self: *Loader, w: *Work, place: u8, why: core.files.op.Fault) void {
    const load = &w.load.?;
    // a peer that is gone is its session's end, told in the same turn, and what becomes of the
    // load is decided there: no try of these bytes
    const peer_gone = load.source == .peer and why == .gone;
    load.reads.failed(place, !peer_gone);
    // a load not committed is not to be by what its session's end gives back: `left` refuses
    // it, and the track held stays
    if (peer_gone and load.info == null) return;
    // nothing more was to be read: its source left while the read was in flight, or the file
    // ended before it. A count that waited for such a read is not begun again on a source
    // that does not answer
    if (load.reads.ended()) {
        if (load.info != null) return self.readEnded(load);
        log.warn("lane {d}: a read past its file's end failed ({t})", .{ load.lane, why });
        return self.refuse(load.lane, .read_failed);
    }
    log.warn("lane {d}: a read of its file failed ({t}), {d} of its bytes there", .{ load.lane, why, load.reads.arrived });
}

/// The picture embedded in the file looked for in what has arrived: found, copied into the
/// load's place; a chunk after the audio waited for until its bytes arrive, or the file ends.
fn look(self: *Loader, w: *Work) void {
    const load = &w.load.?;
    const find = if (load.find) |*f| f else return;
    switch (find.step(window(w), load.file_bytes, &w.art.bytes)) {
        .jpeg => |n| {
            w.art.len = @intCast(n);
            load.find = null;
            // ready already: what is found late is published now
            if (self.lane[load.lane].holds == .ready) self.showArt(w);
        },
        .none => load.find = null,
        // no more will arrive: what was not held is not there
        .wait => if (load.reads.ended()) {
            load.find = null;
        },
    }
}

/// The track's marks looked for in what has arrived of its file: its tags found, then read
/// (core's `model.marks.read`: Serato's markers its points, Serato's beat grid or the tag's
/// tempo its grid), made the arena's frames and published. Bytes not arrived are waited
/// for, a WAV's or an AIFF's tag lying after its audio; when no more will come, or the file
/// holds no tags, the lane's marks are none.
fn readMarks(self: *Loader, w: *Work) void {
    const load = &w.load.?;
    const tags = if (load.marks) |*t| t else return;
    const l = load.lane;
    const lane = &self.lane[l];
    const info = load.info.?;
    const arrived = window(w);
    self.marks_out.marks = .{};
    if (tags.place == null) switch (tags.where.step(arrived, load.file_bytes)) {
        .at => |place| tags.place = place,
        .none => return self.showMarks(w),
        .wait => return if (load.reads.ended()) self.showMarks(w),
    };
    // the tags are the source's, so a converted file's are read at its source's rate, as
    // they are from the source itself
    const file_rate = if (load.mark) |form_mark| form_mark.source_rate else info.rate();
    const file_frames = if (load.mark) |form_mark| form_mark.source_frames else info.frames();
    const said = core.model.marks.read(arrived, tags.place.?, file_rate, file_frames, &self.marks_room, &self.marks_read) catch {
        // the tags' bytes have not all arrived: read again when more have
        return if (load.reads.ended()) self.showMarks(w);
    };
    const left_out = said.left_out + self.marks_read.at(file_rate, config.arena.rate, lane.frames, &self.marks_out.marks);
    const points = &self.marks_out.marks.points;
    var hot: u8 = 0;
    var loops: u8 = 0;
    for (0..core.model.points.hot_cues) |i| hot += @intFromBool(points.hotCue(i) != null);
    for (0..core.model.points.loops) |i| loops += @intFromBool(points.loopAt(i) != null);
    log.info("lane {d}: its marks: {d} hot cues, {d} loops, {d} left out{s}; its grid {t}", .{ l, hot, loops, left_out, if (said.unread) ", tags that do not hold together" else "", std.meta.activeTag(self.marks_out.marks.grid) });
    self.showMarks(w);
}

/// The lane's marks published, as `marks_out` holds them, of the load's track: the tags are
/// looked for no more.
fn showMarks(self: *Loader, w: *Work) void {
    const load = &w.load.?;
    load.marks = null;
    self.marks_out.of = self.lane[load.lane].loaded;
    self.marks[load.lane].publish(&self.marks_out);
}

/// The track's picture published, as far as it is found: none until one is.
fn showArt(self: *Loader, w: *Work) void {
    const l = w.load.?.lane;
    w.art.of = self.lane[l].loaded;
    self.artworks[l].publish(&w.art);
}

/// What has arrived of the load's file: the window's bytes.
fn window(w: *const Work) core.audio.decoding.Window {
    const load = &w.load.?;
    return .{ .bytes = w.region[0..@intCast(load.reads.arrived - load.base)], .base = load.base, .file_bytes = load.file_bytes, .read_end = load.reads.ended() };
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

/// Read the header in what has arrived of the file, and count the frames of an MP3 whose
/// start does not say how many it has.
fn parse(self: *Loader, w: *Work) void {
    const load = &w.load.?;
    const l = load.lane;
    if (load.counting == null) {
        // the window still starts at the file's start: nothing is let go before the header or
        // what there is to count is known
        std.debug.assert(load.base == 0);
        const started = core.audio.start(window(w), load.file_bytes) catch |e| return self.unread(w, e);
        switch (started) {
            .said => |info| return self.commit(w, info),
            .count => |counting| load.counting = counting,
        }
    }
    const info = load.counting.?.run(window(w)) catch |e| switch (e) {
        // on to where what has arrived ends: the next bytes, once what is counted is let go
        error.ReadFailed => return,
        error.Empty => return self.refuse(l, .empty),
    };
    if (load.base != 0) {
        // the whole file has been read and its start let go: read again, its tags with it,
        // once no read past where a short file ended is still in flight into the window
        if (load.flying() != 0) return;
        load.read_before = load.reads.arrived;
        load.base = 0;
        load.reads = .begin(0, load.file_bytes);
    }
    load.counting = null;
    self.commit(w, .{ .mp3 = info });
}

/// The header not had of what has arrived: looked for again when more has, unless the window
/// is full of what is before the audio; or the file is refused.
fn unread(self: *Loader, w: *Work, e: core.audio.header.Error) void {
    const l = w.load.?.lane;
    if (e != error.ReadFailed) return self.refuse(l, core.audio.refusal(e));
    if (w.load.?.reads.arrived < w.region.len) return;
    log.warn("lane {d}: {s} has more than the load window's {d} bytes before its audio: not loaded", .{ l, w.path.slice(), w.region.len });
    self.refuse(l, .incomplete);
}

/// The load's header is whole: the lane is the file's, or the file is refused and the lane
/// keeps what it held.
fn commit(self: *Loader, w: *Work, info: core.audio.Header) void {
    const load = &w.load.?;
    const l = load.lane;
    const lane = &self.lane[l];
    comptime {
        // the words of the page form are the arena's
        std.debug.assert(core.constants.audio_form.rate_hz == config.arena.rate);
        std.debug.assert(form.frame_bytes == arena_module.sample.frame_bytes);
        // what its mark is held to, before its audio, is in the window whole
        std.debug.assert(form.head_bytes + core.constants.audio_form.tags_bytes_max + 32 <= config.load.window_bytes);
    }
    // the file's mark, when it is true of it: its length, where its data is and the audio the
    // header gives. With any other the file is the plain WAV it also is. What the mark is
    // held to lies before the audio, which the header was read past
    const said = if (info == .pcm) core.audio.form_file.markOf(window(w), load.file_bytes) catch |e| return self.unread(w, e) else null;
    const form_mark = if (said) |m| if (std.meta.eql(info, audioOf(m))) m else null else null;
    if (core.audio.form_file.refusalOf(info, load.file_bytes)) |why| return self.refuse(l, why);
    // its length in the arena's frames, by the one conversion every program shares
    const converted = core.audio.converting.framesOf(info).?;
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
    w.art.len = 0;
    load.clipped = 0;
    load.stalled = false;
    w.decoding.begin(info);
    lane.frames = frames;
    lane.pages = pages;
    lane.loaded = self.arena.loaded(l);
    lane.overview.begin(frames);
    self.showOverview(l);
    lane.rows.begin(frames, config.arena.rate, 0);
    lane.rows_changed = false;
    lane.remake_from = null;
    self.showRows(l);
    lane.asked = .none;
    lane.holds = .filling;
    lane.held = lane.wanted;
    lane.held_info = info;
    lane.held_mark = form_mark;
    lane.streamed = pages > Arena.share;
    lane.indexed = false;
    lane.playhead_page = 0;
    lane.playing = false;
    // the share made by the first pass: the cue's pages from a load's cue, the track's
    // first frame, and the playhead's window after them
    lane.cue_page = 0;
    lane.aimed = cue_pages;
    // another track's points are not this one's: none until its deck says them
    lane.marked = @splat(null);
    self.tell(l);
    log.info("lane {d}: {s}: {t}, {d} frames at {d} Hz, {?d} bits: {d} pages{s}", .{ l, w.path.slice(), std.meta.activeTag(info), info.frames(), info.rate(), info.bits(), pages, if (lane.streamed) ", streamed" else "" });
}

/// The load asked is not made: let go, and said with why. The track held is as it was.
fn refuse(self: *Loader, l: u8, why: core.Refusal) void {
    const lane = &self.lane[l];
    log.info("lane {d}: nothing loaded ({t})", .{ l, why });
    self.dropAsked(l);
    lane.refused = why;
    self.tell(l);
}

/// Pages of a load, in order from its next, as many as have their bytes and the turn's
/// budget allows. A page is made a block at a time and its frames
/// decoded a frame at a time, the budget looked at between them: a page goes on being made
/// at the next turn, and is published when it is whole.
fn makePages(self: *Loader, w: *Work, until: u64) void {
    const load = &w.load.?;
    const info = load.info orelse return;
    const l = load.lane;
    const lane = &self.lane[l];
    const blocks = Convert.blocksOf(info.rate());
    while (true) {
        if (load.making == null) {
            // every page made: a refill ends; a load ends once the picture and the
            // marks are found, or no more of the file will come (a WAV's or an AIFF's tag
            // lies after the audio)
            if (load.next_page >= load.end_page) {
                if (load.refill) return self.refilled(w);
                if ((load.find == null and load.marks == null) or load.reads.ended()) self.finished(w);
                return;
            }
            const p = load.next_page;
            const from = (if (load.mark) |form_mark| self.storedPage(w, form_mark, p) else self.convertedPage(w, info, p, until)) orelse return;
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
                        return self.refilled(w);
                    }
                    return;
                },
            };
            load.making = .{ .page = p, .from = from, .ticket = ticket };
        }
        const making = &load.making.?;
        const kept_page: ?[]u8 = if (making.ticket) |ticket| self.arena.bytes(ticket) else &w.scratch;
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
                load.clipped +|= core.audio.form.pack(self.made[first..end], page[first * core.audio.form.frame_bytes .. end * core.audio.form.frame_bytes]);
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
            // the picture first: whoever reads the lane ready finds this load's, or its none
            self.showArt(w);
            self.tell(l);
            log.info("lane {d}: ready {d} ms after it was asked, {d} bytes read", .{ l, (now - load.asked_ns) / std.time.ns_per_ms, load.read() });
        }
        if (load.refill) {
            if (now >= until) return;
            continue;
        }
        if (load.next_page == lane.pages) {
            // a streamed track's resume points are all noted: its refills may begin
            if (lane.streamed) lane.indexed = true;
            const ms = @max((now - load.asked_ns) / std.time.ns_per_ms, 1);
            log.info("lane {d}: the whole track, {s}, {s} {d} ms after it was asked: {d} bytes read, {d} kB/s", .{ l, if (load.mark != null) "stored as it came" else "converted", if (lane.streamed) "passed, its share resident," else "resident", ms, load.read(), load.read() / ms });
            const spent = load.spent;
            log.info("lane {d}: on the disk thread: decoding {d} ms (its longest frame {d} us), making the pages {d} ms, the waveforms {d} ms, moving the load window {d} ms ({d} times, {d} kB); its longest turn {d} us", .{ l, spent.decode_ns / std.time.ns_per_ms, spent.decode_frame_most_ns / std.time.ns_per_us, spent.convert_ns / std.time.ns_per_ms, spent.waveform_ns / std.time.ns_per_ms, spent.window_ns / std.time.ns_per_ms, spent.window_moves, spent.window_moved / 1000, spent.turn_most_ns / std.time.ns_per_us });
            const clipped = load.clipped +| w.decoding.clipped;
            if (clipped != 0) log.info("lane {d}: {d} samples held to full scale", .{ l, clipped });
            continue;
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
fn storedPage(self: *Loader, w: *Work, form_mark: form.Mark, page: u32) ?Making.From {
    const load = &w.load.?;
    const at = storedAt(form_mark, page);
    const end = @min(at + Arena.page_bytes, form_mark.audio_offset + form_mark.audioBytes());
    if (load.reads.arrived >= end) return .{ .stored = w.region[@intCast(at - load.base)..@intCast(end - load.base)] };
    if (load.reads.ended()) self.lost(w) else load.stalled = true;
    return null;
}

/// A page of any other file: the frames the conversion names for it, unpacked or decoded.
/// Null when they are not to be had now: their bytes have not arrived, the turn ended first,
/// or the file does not give them, and the lane is `lost`.
fn convertedPage(self: *Loader, w: *Work, info: core.audio.Header, page: u32, until: u64) ?Making.From {
    const load = &w.load.?;
    const named = Convert.needs(page, info.rate(), info.frames());
    const began = os.sys.monotonicNs();
    // a compressed file's frames are decoded one a call, the clock looked at between: the
    // turn ends at `until` with the page's frames still wanted, to go on at the next
    var frame_began = began;
    const supplied = while (true) {
        const decoded = w.decoding.frames_decoded;
        const supply = w.decoding.frames(info, window(w), named, 1);
        const now = os.sys.monotonicNs();
        if (w.decoding.frames_decoded != decoded) load.spent.decode_frame_most_ns = @max(load.spent.decode_frame_most_ns, now - frame_began);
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
            if (w.decoding.failed) |failed| log.warn("lane {d}: the frame at byte {d} does not decode ({t}): nothing more of the file is read", .{ load.lane, failed.at, failed.why });
            self.lost(w);
            return null;
        },
    };
    // the first pass notes where each page's frames can be had again
    if (!load.refill) self.points[load.lane][page] = w.decoding.noted orelse from_start;
    return .{ .converted = .{ .named = named, .source = source } };
}

/// Nothing more of the load's file makes a page. A track its deck may play is gone: what is
/// resident plays on. One that could not be played yet never will be: the lane lets it go and
/// says the load refused, so a deck is only ever given a track that was ready.
fn lost(self: *Loader, w: *Work) void {
    const load = &w.load.?;
    const l = load.lane;
    const lane = &self.lane[l];
    const why: core.Refusal = if (!self.there(&lane.held.?)) .no_stick else if (load.reads.lost()) .read_failed else .incomplete;
    self.endLoad(w);
    lane.refill = .none;
    switch (lane.holds) {
        .filling => {
            self.release(l);
            lane.refused = why;
            self.tell(l);
            log.warn("lane {d}: its file ended before it could be played ({t})", .{ l, why });
        },
        .ready => {
            lane.holds = .gone;
            self.tell(l);
            log.info("lane {d}: its file is not read from any more: what is resident plays on", .{l});
        },
        .none, .gone => {},
    }
}

/// Whether a file is to be had: its socket's drive present, or the peer reached since it
/// was chosen.
fn there(self: *const Loader, file: *const File) bool {
    return switch (file.chosen.source) {
        .drive => |socket| self.drives[@backingInt(socket)].state == .present,
        .peer => self.peer != null and file.peer_epoch == self.peer_epoch,
    };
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
        if (of != lane.loaded) continue;
        if (lane.rows.follow(detail.rowOf(report.view.at.frame), detail.sight)) {
            // what the window it left still owed is no row of this one's
            const window_first = detail.frameOf(lane.rows.first);
            lane.remake_from = if (window_first < lane.frames) @intCast(window_first / page_frames) else null;
            lane.rows_changed = true;
        }
        lane.playhead_page = report.view.at.frame / page_frames;
        lane.playing = report.view.transport == .playing;
        lane.cue_page = report.view.cue / page_frames;
        if (points[@backingInt(deck)]) |says| self.mark(lane, says);
        self.follow(l);
    }
}

/// A lane's deck's points, by their pages, taken when the deck has published them anew: its
/// hot cues, then its stored loops' starts. Those of another load are none of this lane's.
fn mark(_: *const Loader, lane: *Lane, says: *rt.Published(engine.report.Points)) void {
    var said: engine.report.Points = undefined;
    if (says.news(&lane.marked_seen, &said) != .read) return;
    lane.marked = @splat(null);
    const of = said.of orelse return;
    if (of != lane.loaded) return;
    const hot_cues = core.model.points.hot_cues;
    for (lane.marked[0..hot_cues], said.hot) |*page, hot| page.* = if (hot) |frame| frame / page_frames else null;
    for (lane.marked[hot_cues..], said.loops) |*page, kept| page.* = if (kept) |loop| loop.in / page_frames else null;
}

/// A streamed lane's window, kept about its playhead, its cue's pages and its points': a
/// refill asked when the window by the playhead has moved far enough from the one last
/// aimed at, the playhead stands on a page the lane does not hold, or a page of the cue's
/// or of a point's is not held.
/// Once its first pass has ended, while it plays on its source, with no refill already asked.
fn follow(self: *Loader, l: u8) void {
    const lane = &self.lane[l];
    if (!lane.streamed or !lane.indexed or lane.holds != .ready or lane.refill != .none) return;
    const at = windowAt(lane);
    const moved = @max(at, lane.aimed) - @min(at, lane.aimed) >= config.load.stream_refill_pages;
    const missing = lane.playhead_page < lane.pages and self.arena.lookup(l, lane.playhead_page) == null;
    if (!moved and !missing and self.owed(l) == null) return;
    lane.aimed = at;
    lane.refill = .waiting;
    lane.refill_ns = os.sys.monotonicNs();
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

/// A refill begun in a free place, when its lane still plays a streamed track from a source
/// that is there and its window is not whole: its file is opened again.
fn beginRefill(self: *Loader, l: u8, w: *Work) void {
    const lane = &self.lane[l];
    lane.refill = .none;
    if (!lane.streamed or lane.holds != .ready) return;
    if (!self.there(&lane.held.?)) return;
    const run = self.nextRun(l) orelse return;
    w.path = lane.held.?.chosen.path;
    // the run is found again once the file is open; until then it says where the load stands
    w.load = .{ .lane = l, .asked_ns = lane.refill_ns, .source = lane.held.?.chosen.source, .refill = true, .stalled = true, .next_page = run.first, .end_page = run.end };
    lane.refill = .running;
}

/// A refill's file is open again, and is the one loaded: the pages held outside the window,
/// the cue's pages and the points' are given up, which they are not for a file that did not
/// open or has changed; the next run is read from where its first page's frames can be had,
/// the decoding resumed there: a page-form file's at the page's own bytes.
fn refillOpened(self: *Loader, w: *Work) void {
    const load = &w.load.?;
    const l = load.lane;
    const lane = &self.lane[l];
    // the deck may have said other points while the file was opened
    const run = self.nextRun(l) orelse return self.refilled(w);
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
    const file_bytes = lane.held.?.bytes;
    const info = lane.held_info;
    const from = @min(file_bytes, if (lane.held_mark) |form_mark| storedAt(form_mark, run.first) else from: {
        const point = self.points[l][run.first];
        w.decoding.resumeAt(info, if (point.byte == from_start.byte) null else point);
        break :from w.decoding.keepFrom(info, Convert.needs(run.first, info.rate(), info.frames()));
    });
    load.file_bytes = file_bytes;
    load.base = from;
    load.reads = .begin(from, file_bytes);
    load.stalled = false;
    load.find = null;
    load.info = info;
    load.mark = lane.held_mark;
}

/// A refill's run made, or given up: its load ends, and the next run of the window, if there
/// is one, is asked for.
fn refilled(self: *Loader, w: *Work) void {
    const l = w.load.?.lane;
    const lane = &self.lane[l];
    self.finished(w);
    lane.refill = if (lane.holds == .ready and self.nextRun(l) != null) .waiting else .none;
}

/// What the loader does next: files let go of, loads begun, the rows moved windows owe, each
/// load's file asked of its source and its pages made, in their order, the rows published.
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
    for (0..lanes) |l| self.begin(@intCast(l));
    const began = os.sys.monotonicNs();
    const until = began + config.load.turn_budget_us * std.time.ns_per_us;
    // a moved window's rows first: they are on the screen now, where a hand moved the
    // playhead; the loads' pages are behind what plays
    self.remakeRows(until);
    try self.advance(until);
    // rows made this turn, published once
    for (&self.lane, 0..) |*lane, l| if (lane.rows_changed) {
        lane.rows_changed = false;
        self.showRows(@intCast(l));
    };
    const took = os.sys.monotonicNs() - began;
    for (&self.work) |*w| if (w.load) |*load| {
        load.spent.turn_most_ns = @max(load.spent.turn_most_ns, took);
    };
}

/// The loads moved on. A source has so many requests of theirs at a time (`requestsOf`), each
/// of which goes to the first load that has one to make; and the first that has a page's bytes makes it, the next with what
/// is left of the turn.
fn advance(self: *Loader, until: u64) !void {
    for (&self.work) |*w| if (w.load) |*load| if (load.abandon) {
        load.abandon = false;
        const now = os.sys.monotonicNs();
        if (load.opening) try self.all.abandon(whoOf(w, .open), now);
        for (0..Reads.most) |place| if (load.reads.isFlying(place)) try self.all.abandon(whoOf(w, .{ .read = @intCast(place) }), now);
    };
    var standing: [works]?order.Standing = @splat(null);
    for (&self.work, &standing) |*w, *at| at.* = self.standingOf(w);
    var places: [works]u8 = undefined;
    for (order.of(&standing, .request, &places)) |at| {
        const w = &self.work[at];
        while (w.load) |load| {
            if (load.over or self.asking(load.source) >= requestsOf(load.source) or !try self.request(w)) break;
        }
    }
    for (order.of(&standing, .page, &places), 0..) |at, n| {
        if (n != 0 and os.sys.monotonicNs() >= until) return;
        const w = &self.work[at];
        // it may have ended as its request was made
        if (w.load) |load| if (!load.over) self.makePages(w, until);
    }
}

/// The loads' requests a source has at a time: a drive answers one after another; a peer's
/// link is idle between two, unless the next is there already.
fn requestsOf(source: Source) u8 {
    return switch (source) {
        .drive => 1,
        .peer => config.load.peer_reads,
    };
}

/// The loads' requests in flight at a source, those given up among them.
fn asking(self: *const Loader, source: Source) u8 {
    var n: u8 = 0;
    for (&self.work) |*w| if (w.load) |load| if (std.meta.eql(load.source, source)) {
        n += load.flying();
    };
    return n;
}

/// What a load stands at; null for none, or one that is over.
fn standingOf(self: *const Loader, w: *const Work) ?order.Standing {
    const load = if (w.load) |*of| of else return null;
    if (load.over) return null;
    const lane = &self.lane[load.lane];
    return .of(.{
        .what = if (load.refill) .refill else if (load.info == null) .asked else .track,
        .playing = lane.playing,
        .ready = lane.holds == .ready,
        .playhead = lane.playhead_page,
        .playhead_held = lane.playhead_page >= lane.pages or self.arena.lookup(load.lane, lane.playhead_page) != null,
        .next = load.next_page,
        .end = if (load.refill) load.end_page else @min(load.end_page, Arena.share),
        .stalled = load.stalled,
        .asked_ns = load.asked_ns,
    });
}

/// Whether a deck that plays is about to run out of pages whose bytes have not arrived: what
/// is asked of its source meanwhile waits for it.
pub fn pressed(self: *const Loader) bool {
    for (&self.work) |*w| if (self.standingOf(w)) |at| if (at.short and at.stalled) return true;
    return false;
}

/// The load's next request of its source, when it has one to make: its file opened, or its
/// next bytes read into what room there is. Whether one is in flight by it.
fn request(self: *Loader, w: *Work) !bool {
    const load = &w.load.?;
    const l = load.lane;
    const lane = &self.lane[l];
    if (load.info == null and (load.refill or lane.asked == .opening)) {
        if (load.opening) return false;
        return self.ask(w, .open, .{ .open = .{ .volume = load.source.volume(), .path = w.path.slice(), .access = .read } }, null);
    }
    if (load.reads.ended()) return false;
    // a refill's pages are all it reads for
    if (load.refill and load.info != null and load.next_page >= load.end_page) {
        self.refilled(w);
        return false;
    }
    const file = load.file orelse return false;
    const step: u32 = switch (load.source) {
        .drive => config.load.read_bytes,
        .peer => config.load.peer_read_bytes,
    };
    const free = self.room(w, step);
    // the window full, and no read of its own still to fill it: only its pages make room
    if (free == 0 and load.reads.settled()) {
        if (load.next_page >= load.end_page) {
            // every page made and the window full of one tag, which goes on past it: the load
            // ends without what is still looked for
            log.warn("lane {d}: a tag after the audio is longer than the load window's {d} bytes: not looked for further", .{ l, w.region.len });
            load.find = null;
            if (load.marks != null) {
                self.marks_out.marks = .{};
                self.showMarks(w);
            }
            self.finished(w);
        } else if (load.stalled) {
            // the window full of bytes a page needs, and no page made of them: no read could
            // change that
            log.warn("lane {d}: the load window's {d} bytes from byte {d} make no page", .{ l, w.region.len, load.base });
            self.lost(w);
        }
        return false;
    }
    const next = load.reads.next(step, free) orelse return false;
    const at: usize = @intCast(next.at - load.base);
    return self.ask(w, .{ .read = next.place }, .{ .read = .{ .file = file, .offset = next.at, .into = w.region[at..][0..next.len] } }, next);
}

/// Room in the window for the next read, once what no page needs any more is let go: the
/// bytes from the next page's first are moved to the window's start when a read, or what is
/// left of the file, would not fit after them, and none is in flight into them. Of an MP3 being counted, the frames
/// counted are let go; before any other header is known, nothing is. `step` is what a read
/// asks at most.
fn room(_: *const Loader, w: *Work, step: u32) usize {
    const load = &w.load.?;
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
    const free = w.region.len - @as(usize, @intCast(load.reads.asked - load.base));
    if (free >= @min(step, load.reads.end -| load.reads.asked) or (load.info == null and load.counting == null) or !load.reads.settled()) return free;
    // the first byte any page from the next on needs: the next's first source frame, or a
    // compressed file's next frame to decode
    // with every page made, what is still read is for the picture and the marks: a WAV's or
    // an AIFF's tag after its audio. What their looks have passed is let go, the waveform a
    // desktop's file carries before its pictures with it
    const all_made = load.info != null and load.next_page >= load.end_page;
    const keep_from = if (load.counting) |counting| @min(load.reads.arrived, counting.walk.at) else if (all_made) switch (load.info.?) {
        .pcm => @min(load.reads.arrived, load.soughtFrom()),
        .flac, .mp3 => load.reads.arrived,
    } else if (load.mark) |form_mark| @min(load.reads.arrived, storedAt(form_mark, load.next_page)) else @min(load.reads.arrived, w.decoding.keepFrom(load.info.?, Convert.needs(load.next_page, load.info.?.rate(), load.info.?.frames())));
    // moved once what is still to be used is little: until then the reads fill the room
    // there is and the pages use what is held, so a byte is moved once at most. With every
    // page made no page makes it less: a tag begun in the window is moved to its start whole
    if (keep_from > load.base and (all_made or load.reads.arrived - keep_from <= config.load.window_move_most)) {
        const began = os.sys.monotonicNs();
        const from: usize = @intCast(keep_from - load.base);
        const to: usize = @intCast(load.reads.arrived - load.base);
        std.mem.copyForwards(u8, w.region[0 .. to - from], w.region[from..to]);
        load.base = keep_from;
        load.spent.window_ns += os.sys.monotonicNs() - began;
        load.spent.window_moves += 1;
        load.spent.window_moved += to - from;
    }
    return w.region.len - @as(usize, @intCast(load.reads.arrived - load.base));
}

/// What a lane waits to have begun, begun when it has a place: its refill, once its first pass
/// has ended; and the file asked, when its source is still there: a socket's drive present,
/// or the peer reached since it was chosen.
fn begin(self: *Loader, l: u8) void {
    const lane = &self.lane[l];
    if (lane.refill == .waiting and self.heldWork(l) == null) if (self.freeWork(l)) |w| self.beginRefill(l, w);
    if (lane.asked != .waiting) return;
    const w = self.freeWork(l) orelse return;
    const wanted = &lane.wanted.?;
    if (!self.there(wanted)) return self.refuse(l, .no_stick);
    w.path = wanted.chosen.path;
    w.load = .{ .lane = l, .asked_ns = lane.asked_ns, .source = wanted.chosen.source };
    lane.asked = .opening;
}

fn whoOf(w: *const Work, what: io.Who.What) io.Who {
    return .{ .load = .{ .at = w.at, .what = what } };
}

/// Hand an op of a load over; a refusal is its result now. Whether it is in flight.
fn ask(self: *Loader, w: *Work, what: io.Who.What, asked: Op, read: ?Reads.Ask) !bool {
    const answer = try self.all.submit(asked, whoOf(w, what), deadline());
    // no room now: asked again next turn
    if (answer == .full) return false;
    if (read) |place| w.load.?.reads.flew(place) else w.load.?.opening = true;
    if (answer == .refused) self.done(w.at, what, .{ .failed = answer.refused });
    return answer == .flying;
}

/// The rows moved windows owe, made from the pages of each window that are resident, a page
/// at a time from where the last turn left off, until the budget is spent. A page that is
/// not resident gives its rows when it is made.
fn remakeRows(self: *Loader, until: u64) void {
    for (&self.lane) |*lane| {
        var p = lane.remake_from orelse continue;
        const window_end = @min(detail.frameOf(lane.rows.first + config.waveform.detail_rows), lane.frames);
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

fn close(self: *Loader, file: core.files.op.File) void {
    for (&self.closes) |*pending| if (pending.* == null) {
        pending.* = file;
        return;
    };
    // more files to close than lanes can have had: a defect, and the file is left open
    log.err("a file could not be queued to be closed", .{});
}

/// What a lane says, published: the track it holds while ready or gone, and of one gone what
/// there is of it; the load asked,
/// or the track committed and not yet ready, as loading; else the last refused.
fn tell(self: *Loader, l: u8) void {
    const lane = &self.lane[l];
    const held: lane_module.Name = if (lane.held) |*file| file.name() else .{};
    const track: lane_module.Track = .{ .loaded = lane.loaded, .frames = lane.frames, .name = held };
    const said: Said = .{
        .held = switch (lane.holds) {
            .none, .filling => .none,
            .ready => .{ .ready = track },
            .gone => .{ .gone = track },
        },
        .asked = if (lane.asked != .none)
            .{ .loading = .{ .name = lane.wanted.?.name() } }
        else if (lane.holds == .filling)
            .{ .loading = .{ .name = held } }
        else if (lane.refused) |why|
            .{ .refused = .{ .why = why } }
        else
            .none,
        .there = if (lane.holds == .gone) arena_module.read.there(Arena, self.arena, l, lane.frames, lane.playhead_page) else null,
    };
    self.said[l].publish(&said);
}

const testing = std.testing;

/// Too large for a stack; what a case does not set is not looked at.
var loader_seen: Loader = undefined;
var arena_seen: Arena = undefined;
var said_seen: [lanes]rt.Published(Said) = undefined;
var drives_seen: [sockets]volume.Drive = undefined;
/// A load's window, of the least that is given back to the kernel.
var window_seen: [std.heap.page_size_min]u8 align(std.heap.page_size_min) = undefined;

/// A loader whose first lane plays a track of two pages from USB 1's drive, one of them
/// resident, with a load of it in the lane's first place. There is no memory under the arena's
/// pages: a case reads and writes none.
fn ofOnePage(load: Load) *Loader {
    const loader = &loader_seen;
    arena_seen.init(@as([*]u8, @ptrCast(&window_seen))[0..Arena.memory_bytes]);
    std.debug.assert(arena_seen.reserve(0, 2) == .reserved);
    std.debug.assert(arena_seen.publish(arena_seen.take(0, 0).fresh) == .done);
    said_seen = @splat(.{});
    drives_seen = @splat(.{});
    drives_seen[@backingInt(board.usb.Socket.usb_1)].state = .{ .present = volume.Name.of("sda1").? };
    loader.arena = &arena_seen;
    loader.said = &said_seen;
    loader.drives = &drives_seen;
    loader.closes = @splat(null);
    loader.lane = @splat(.{});
    loader.lane[0] = .{ .holds = .ready, .held = .{ .chosen = .{ .source = .{ .drive = .usb_1 }, .path = .{} }, .peer_epoch = 0 }, .frames = 2 * page_frames, .pages = 2, .loaded = arena_seen.loaded(0) };
    for (&loader.work) |*w| w.load = null;
    loader.work[0].region = &window_seen;
    loader.work[0].load = load;
    return loader;
}

fn saidOf(l: u8) !Said {
    var said: Said = undefined;
    try testing.expect(said_seen[l].read(&said) != null);
    return said;
}

test "a load whose last page is made once its drive has left ends with its track gone, and what there is of it said; with the drive there its track is as it was" {
    var load: Load = .{
        .lane = 0,
        .asked_ns = 0,
        .source = .{ .drive = .usb_1 },
        .next_page = 2,
        .end_page = 2,
        .info = .{ .pcm = .{ .audio_offset = 0, .audio_bytes = 0, .frames = 0, .rate = config.arena.rate, .depth = .s16, .order = .little } },
    };
    load.reads.stop();
    var loader = ofOnePage(load);
    loader.makePages(&loader.work[0], 0);
    try testing.expectEqual(null, loader.work[0].load);
    try testing.expectEqual(.ready, loader.lane[0].holds);
    try testing.expectEqual(0, said_seen[0].generation());

    loader = ofOnePage(load);
    drives_seen[@backingInt(board.usb.Socket.usb_1)].state = .absent;
    loader.makePages(&loader.work[0], 0);
    try testing.expectEqual(null, loader.work[0].load);
    const said = try saidOf(0);
    try testing.expectEqual(loader.lane[0].loaded, said.held.gone.loaded);
    try testing.expectEqual(@as(u8, 1), said.there.?.count);
    try testing.expectEqual(core.sinc.Loop{ .in = 0, .out = page_frames - arena_module.read.reach }, said.there.?.runs[0]);
}

var overviews_seen: [lanes]rt.Published(waveform.Overview) = undefined;
var artworks_seen: [lanes]rt.Published(lane_module.Artwork) = undefined;

test "a load's picture is published before its lane is told ready" {
    const last = config.load.ready_pages - 1;
    const loader = ofOnePage(.{
        .lane = 0,
        .asked_ns = 0,
        .source = .{ .drive = .usb_1 },
        .next_page = last,
        .end_page = last + 2,
        .info = .{ .pcm = .{ .audio_offset = 0, .audio_bytes = 0, .frames = 0, .rate = config.arena.rate, .depth = .s16, .order = .little } },
        .making = .{ .page = last, .from = .{ .stored = &.{} }, .ticket = null },
    });
    const lane = &loader.lane[0];
    lane.holds = .filling;
    lane.pages = last + 2;
    lane.frames = (last + 2) * page_frames;
    lane.overview.begin(lane.frames);
    lane.rows.begin(lane.frames, config.arena.rate, 0);
    overviews_seen = @splat(.{});
    loader.overviews = &overviews_seen;
    artworks_seen = @splat(.{});
    loader.artworks = &artworks_seen;
    // what the lane says is laid in the picture's own bytes, which are zeros: a picture
    // published after it would leave nothing said
    loader.work[0].art = .{ .bytes = @splat(0) };
    const Slots = [lanes]rt.Published(Said);
    comptime std.debug.assert(@sizeOf(Slots) + @alignOf(Slots) <= config.load.artwork_most);
    const slots: *Slots = @ptrFromInt(std.mem.alignForward(usize, @intFromPtr(&artworks_seen[0].value.bytes), @alignOf(Slots)));
    slots.* = @splat(.{});
    loader.said = slots;

    loader.makePages(&loader.work[0], 0);
    var said: Said = undefined;
    try testing.expect(slots[0].read(&said) != null);
    try testing.expectEqual(lane.loaded, said.held.ready.loaded);
    try testing.expect(artworks_seen[0].generation() != 0);
}

test "a refill whose pages are made asks for no more of its file and is over, its window full or not, and its lane may have another" {
    const full = window_seen.len;
    for ([_]usize{ full, full / 2 }) |held| {
        const loader = ofOnePage(.{
            .lane = 0,
            .asked_ns = 0,
            .source = .{ .drive = .usb_1 },
            .refill = true,
            .file = .{ .slot = 0, .generation = 0 },
            .file_bytes = 2 * full,
            .reads = .{ .arrived = held, .asked = held, .end = 2 * full },
            .info = .{ .pcm = .{ .audio_offset = 0, .audio_bytes = 0, .frames = 0, .rate = config.arena.rate, .depth = .s16, .order = .little } },
        });
        loader.lane[0].refill = .running;
        try testing.expect(!try loader.request(&loader.work[0]));
        try testing.expectEqual(null, loader.work[0].load);
        try testing.expectEqual(.waiting, loader.lane[0].refill);
        try testing.expectEqual(.ready, loader.lane[0].holds);
    }
}

test "a socket's drive is being read from when a load of it is begun, its file not yet open, until its reading stops or its last op is back, with pages still to make or not" {
    const loader = &loader_seen;
    for (&loader.work) |*w| w.load = null;
    try testing.expect(!loader.reading(.usb_1));
    loader.work[0].load = .{ .lane = 0, .asked_ns = 0, .source = .{ .drive = .usb_1 } };
    const load = &loader.work[0].load.?;
    try testing.expect(loader.reading(.usb_1) and !loader.reading(.usb_2));
    load.opening = true;
    try testing.expect(loader.reading(.usb_1));
    // let go of as it opens: its op is still the drive's
    load.over = true;
    try testing.expect(loader.reading(.usb_1));
    load.opening = false;
    try testing.expect(!loader.reading(.usb_1));
    // open, and read to its end: the file is let go of then, before its pages are made
    load.over = false;
    load.file = .{ .slot = 0, .generation = 0 };
    load.reads = .begin(0, 1000);
    try testing.expect(loader.reading(.usb_1));
    load.reads.stop();
    load.file = null;
    try testing.expect(!loader.reading(.usb_1));
}
