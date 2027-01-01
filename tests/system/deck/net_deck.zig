//! The deck's network thread and its disk thread as a program of their own, wired as the deck's
//! start wires them (`src/deck/app/lifecycle.zig`): for a desktop that is a program too. The
//! umbrella's `tools/test desktop-deck` runs the two on a network. Never in an image and no part
//! of a suite here; `zig build net-deck` installs it, built for the host.
//!
//! It asks the threads what the screen and the keys ask, on the same rings, and says what they
//! publish: the desktop is found, paired with, reached, browsed and loaded from by the deck's own
//! code alone. Not here: a deck thread, so there is no playhead and nothing is played; the
//! settings kept; memory locked; the interface found by its driver, which is named instead. A
//! thread that ends by itself ends the program with an error, where the deck starts the network's
//! again. `net-deck INTERFACE` runs until its input ends. A line in, DECK being `left` or
//! `right`, and PATH the rest of the line, from the desktop's `lib`:
//!
//!     pair
//!     cancel
//!     list PATH                 the browser taken to a folder, page by page
//!     load DECK PATH            the browser taken to a file's folder, and LOAD on its row
//!     again DECK                the frames of the track it holds read from the first once more
//!     played DECK               the deck's load has been heard for as long as counts
//!
//! A line out says what was published, when it changes, and what came of a line in. The threads'
//! own log is among them, a line a write, each with its level first:
//!
//!     serving UID
//!     code DIGITS               said again when the tries left change
//!     ended HOW [UID]
//!     desktop none|reaching|present UID
//!     folder NAME, file NAME    each row, as the screen has it: cut to its 64 bytes; then
//!     listed COUNT PATH
//!     asked DECK REQUEST        a load asked, by this program's count, which the lines below give
//!                               it. A line of an earlier load's, published as this one is
//!                               asked, may be given the new count
//!     loading DECK REQUEST
//!     refused DECK REQUEST WHY
//!     ready DECK REQUEST FRAMES
//!     whole DECK REQUEST SHA256 every frame of it is in the arena: the hash of them, each
//!                               sample 24 bits, as the deck's engine reads them. Only of a
//!                               track that fits its lane: a longer one is streamed around the
//!                               playhead
//!     gone DECK REQUEST         nothing more of it is read
//!     empty DECK                it holds no track any more
//!     failed WORD LINE          the line in, and why it came to nothing: `no_such_line`,
//!                               `too_long`, `no_such_row`, `not_answered`, `not_held`, or a listing's fault
const std = @import("std");
const os = @import("os");
const deck = @import("deck");
const net_running = @import("net_running.zig");

const linux = std.os.linux;
const core = deck.core;
const browser = deck.disk.browser;
const Arena = deck.arena.Deck;
const Net = deck.threads.Net;
const Disk = deck.threads.Disk;
const Outgoing = deck.net.Outgoing;
const Pairing = net_running.Pairing;
const Which = @FieldType(@FieldType(deck.disk.Request, "load"), "deck");
const Sha256 = std.crypto.hash.sha2.Sha256;
const path_bytes = core.constants.files.path_bytes;

/// How long a page or the desktop is waited for: against a hang, and no measure of either.
const within_ns = 30 * std.time.ns_per_s;
const look_ns = 2 * std.time.ns_per_ms;
const look_ms = look_ns / std.time.ns_per_ms;

// each is large, or is pointed to: placed once
var net_shared: Net.Shared = undefined;
var net: Net = undefined;
var shared: Disk.Shared = undefined;
var disk: Disk = undefined;
var tracks: Arena = undefined;
var view: browser.View = undefined;
var lanes: [std.enums.values(Which).len]Lane = @splat(.{});
var requests: u32 = 0;

pub const std_options: std.Options = .{ .logFn = os.log.write };

pub fn main(init: std.process.Init.Minimal) !void {
    var arguments = init.args.iterate();
    _ = arguments.skip();
    const interface = arguments.next() orelse return error.NoInterfaceGiven;

    tracks.init(os.sys.mapAnonymous(Arena.memory_bytes) orelse return error.OutOfMemory);
    const region = os.sys.mapAnonymous(deck.disk.Loader.region_bytes) orelse return error.OutOfMemory;
    try net_shared.init();
    defer net_shared.deinit();
    try shared.init();
    defer shared.deinit();
    shared.peers = &net_shared.peers;
    shared.ours = net_running.deck_uid;
    net_shared.peer_wake = shared.wake;
    disk.init(&shared, &tracks, region);
    try disk.start();
    defer disk.stop();
    try inPlace(&disk.thread);
    net.init(&net_shared, net_running.deck_uid, net_running.program);
    net.network = .{ .name = interface };
    try net.start();
    defer net.stop();
    try inPlace(&net.thread);
    say("serving {s}\n", .{&net_running.deck_uid.text()});

    var line: ["load right ".len + path_bytes + 1]u8 = undefined;
    var len: usize = 0;
    while (true) {
        observe();
        if (disk.thread.current() != .in_place) return error.DiskThreadEnded;
        if (net.thread.current() != .in_place) return error.NetworkThreadEnded;
        if (!os.sys.poll(0, linux.POLL.IN | linux.POLL.HUP, look_ms)) continue;
        const got = switch (os.sys.read(0, line[len..])) {
            .bytes => |bytes| bytes.len,
            .err => |e| std.debug.panic("the input cannot be read: {t}", .{e}),
        };
        if (got == 0) return;
        len += got;
        while (std.mem.indexOfScalar(u8, line[0..len], '\n')) |end| {
            take(line[0..end]) catch |e| say("failed {s} {s}\n", .{ switch (e) {
                error.NoSuchLine => "no_such_line",
                error.NoSuchRow => "no_such_row",
                error.NotAnswered => "not_answered",
                error.NotHeld => "not_held",
                error.NotListed => @tagName(view.state.failed),
            }, line[0..end] });
            std.mem.copyForwards(u8, &line, line[end + 1 .. len]);
            len -= end + 1;
        }
        if (len == line.len) return say("failed too_long {s}\n", .{&line});
    }
}

fn inPlace(thread: *deck.Thread) !void {
    if (thread.awaitInPlace(5 * std.time.ns_per_s) != .in_place) return error.NotInPlace;
}

// ---- a line in

const Error = error{ NoSuchLine, NoSuchRow, NotAnswered, NotHeld, NotListed };
const Asked = enum { pair, cancel, list, load, again, played };

fn take(line: []const u8) Error!void {
    const word, const rest = cut(line, ' ');
    switch (std.meta.stringToEnum(Asked, word) orelse return error.NoSuchLine) {
        .pair => askNet(.pair),
        .cancel => askNet(.cancel),
        .list => try list(rest),
        .load => {
            const which, const path = cut(rest, ' ');
            try load(std.meta.stringToEnum(Which, which) orelse return error.NoSuchLine, path);
        },
        .again => {
            const lane = &lanes[deck.disk.lane.of(std.meta.stringToEnum(Which, rest) orelse return error.NoSuchLine)];
            if (lane.said.held != .ready) return error.NotHeld;
            lane.fromFirst();
        },
        .played => {
            const which = std.meta.stringToEnum(Which, rest) orelse return error.NoSuchLine;
            const lane = &lanes[deck.disk.lane.of(which)];
            if (lane.said.held != .ready) return error.NotHeld;
            ask(.{ .played = .{ .deck = which, .loaded = lane.said.held.ready.loaded } });
        },
    }
}

fn cut(text: []const u8, at: u8) struct { []const u8, []const u8 } {
    const end = std.mem.indexOfScalar(u8, text, at) orelse text.len;
    return .{ text[0..end], text[@min(end + 1, text.len)..] };
}

fn askNet(request: deck.net.Request) void {
    if (!net_shared.requests.push(&request)) @panic("the network thread takes no request");
    os.sys.signal(net_shared.wake);
}

fn ask(request: deck.disk.Request) void {
    if (!shared.requests.push(&request)) @panic("the disk thread takes no request");
    os.sys.signal(shared.wake);
}

/// Every row of a folder said.
fn list(path: []const u8) Error!void {
    try enter(path);
    var count: usize = 0;
    while (true) {
        for (view.rows[0..view.count]) |*row| say("{t} {s}\n", .{ row.what, row.name.slice() });
        count += view.count;
        if (!view.after) break;
        try move(.{ .next = view.generation });
    }
    say("listed {d} {s}\n", .{ count, path });
}

fn load(which: Which, path: []const u8) Error!void {
    const slash = std.mem.lastIndexOfScalar(u8, path, '/');
    try enter(path[0 .. slash orelse 0]);
    const row = try rowOf(path[if (slash) |at| at + 1 else 0..], .file);
    requests += 1;
    // what is published by now is of the loads before it
    observe();
    lanes[deck.disk.lane.of(which)].ask(requests);
    say("asked {t} {d}\n", .{ which, requests });
    ask(.{ .load = .{ .deck = which, .choice = .{ .generation = view.generation, .row = row } } });
}

/// The browser taken from the sources into the desktop, and down to a folder below its `lib`.
fn enter(path: []const u8) Error!void {
    const until = os.sys.monotonicNs() + within_ns;
    while (!shown(null)) {
        if (os.sys.monotonicNs() >= until) return error.NotAnswered;
        pause();
    }
    // a folder passed on the way up may be there no more: its page fails, and up leads on from it
    while (view.place != null) move(.{ .up = view.generation }) catch |e| if (e != error.NotListed) return e;
    const desktop = browser.rowOf(.peer);
    while (!view.rows[desktop].opens()) : (_ = shown(null)) {
        if (os.sys.monotonicNs() >= until) return error.NotAnswered;
        pause();
    }
    try move(.{ .enter = .{ .generation = view.generation, .row = desktop } });
    var names = std.mem.tokenizeScalar(u8, path, '/');
    while (names.next()) |name| {
        const row = try rowOf(name, .folder);
        try move(.{ .enter = .{ .generation = view.generation, .row = row } });
    }
}

/// The row of the folder shown that has a name, its pages turned until one does.
fn rowOf(name: []const u8, what: std.meta.Tag(@FieldType(browser.Row, "what"))) Error!u8 {
    const as_shown: @FieldType(browser.Row, "name") = .cut(name);
    while (true) {
        for (view.rows[0..view.count], 0..) |*row, i| if (row.what == what and std.mem.eql(u8, row.name.slice(), as_shown.slice())) return @intCast(i);
        if (!view.after) return error.NoSuchRow;
        try move(.{ .next = view.generation });
    }
}

/// The browser moved as a key moves it, and the page that answers waited for.
fn move(action: browser.Action) Error!void {
    const before = view.generation;
    ask(.{ .browse = action });
    const until = os.sys.monotonicNs() + within_ns;
    while (!shown(before)) {
        if (os.sys.monotonicNs() >= until) return error.NotAnswered;
        pause();
    }
    if (view.state == .failed) return error.NotListed;
}

/// Whether a page is there, whole or failed, of another generation than `after`: it is then in
/// `view`.
fn shown(after: ?u32) bool {
    return shared.browser.read(&view) != null and view.state != .reading and (after == null or view.generation != after.?);
}

fn pause() void {
    observe();
    os.sys.sleepNs(look_ns);
}

// ---- what is published

/// A lane as it was last said, and how far its track is read.
const Lane = struct {
    generation: ?u32 = null,
    said: deck.disk.lane.Said = .{},
    /// The count of the load last asked of it, and of the one whose track it holds.
    asked: u32 = 0,
    held: u32 = 0,
    /// The frames read, in order, as they came to be in the arena; `hash` is of them.
    at: u32 = 0,
    hash: Sha256 = .init(.{}),

    /// A load asked: what the lane says next of a load asked is of this one, the same words or not.
    fn ask(self: *Lane, count: u32) void {
        self.asked = count;
        self.said.asked = .none;
    }

    fn look(self: *Lane, which: Which) void {
        var now: deck.disk.lane.Said = undefined;
        if (shared.lane[deck.disk.lane.of(which)].read(&now)) |generation| if (self.generation != generation) {
            self.generation = generation;
            self.tell(which, now);
            self.said = now;
        };
        if (self.said.held == .ready) self.readOn(which, &self.said.held.ready);
    }

    fn tell(self: *Lane, which: Which, now: deck.disk.lane.Said) void {
        // what it holds first: a load's refusal is then said after what it cost
        if (!std.meta.eql(now.held, self.said.held)) switch (now.held) {
            .none => say("empty {t}\n", .{which}),
            .ready => |track| {
                self.held = self.asked;
                self.fromFirst();
                say("ready {t} {d} {d}\n", .{ which, self.held, track.frames });
            },
            .gone => say("gone {t} {d}\n", .{ which, self.held }),
        };
        if (!std.meta.eql(now.asked, self.said.asked)) switch (now.asked) {
            .none => {},
            .loading => say("loading {t} {d}\n", .{ which, self.asked }),
            .refused => |r| say("refused {t} {d} {t}\n", .{ which, self.asked, r.why }),
        };
    }

    fn fromFirst(self: *Lane) void {
        self.at = 0;
        self.hash = .init(.{});
    }

    /// The track's next frames that are resident, and the hash of all once the last is.
    fn readOn(self: *Lane, which: Which, track: *const deck.disk.lane.Track) void {
        const run = deck.arena.read.pageFrames(Arena);
        var frames: [run][2]f32 = undefined;
        while (self.at < track.frames) {
            const next = frames[0..@min(run, track.frames - self.at)];
            if (deck.arena.read.run(Arena, &tracks, track.loaded, self.at, next) != 0) return;
            var bytes: [run * deck.arena.sample.frame_bytes]u8 = undefined;
            const words = bytes[0 .. next.len * deck.arena.sample.frame_bytes];
            if (deck.core.audio.form.pack(next, words) != 0) @panic("a word of the arena is past full scale");
            self.hash.update(words);
            self.at += @intCast(next.len);
            if (self.at == track.frames) {
                var digest: [Sha256.digest_length]u8 = undefined;
                self.hash.final(&digest);
                say("whole {t} {d} {x}\n", .{ which, self.held, &digest });
            }
        }
    }
};

var pairing_said: ?u32 = null;
var peer_said: ?struct { state: Outgoing.State, uid: core.ids.Uid } = null;

fn observe() void {
    var pairing: Pairing = undefined;
    if (net_shared.pairing.read(&pairing)) |generation| if (pairing_said != generation) {
        pairing_said = generation;
        if (pairing.code) |code| {
            say("code {s}\n", .{&net_running.typed(code)});
        } else if (pairing.ended) |ended| {
            if (pairing.paired) |uid| say("ended {t} {s}\n", .{ ended, &uid.text() }) else say("ended {t}\n", .{ended});
        }
    };
    var peer: Outgoing = undefined;
    if (shared.peer.read(&peer) != null) if (peer_said == null or peer_said.?.state != peer.state or peer_said.?.uid != peer.uid) {
        peer_said = .{ .state = peer.state, .uid = peer.uid };
        say("desktop {t} {s}\n", .{ peer.state, &peer.uid.text() });
    };
    for (&lanes, std.enums.values(Which)) |*lane, which| lane.look(which);
}

fn say(comptime form: []const u8, values: anytype) void {
    // the longest says a line asked again after a few words
    var buffer: [path_bytes + 128]u8 = undefined;
    var left: []const u8 = std.fmt.bufPrint(&buffer, form, values) catch unreachable;
    while (left.len != 0) switch (os.sys.write(1, left)) {
        .wrote => |n| left = left[n..],
        // reached with nobody left to read only as a container's first process, which SIGPIPE
        // does not end: the line is lost, and the input's end ends the program
        .err => return,
    };
}
