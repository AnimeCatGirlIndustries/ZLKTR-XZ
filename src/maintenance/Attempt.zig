//! The run's one attempt at the display, on a thread of its own: a call on the card can wait ten
//! seconds or for ever, and the program beats and follows its tool meanwhile. It opens the card,
//! copies the first picture into a buffer of it and makes one commit, then says what became of
//! that and ends. Each call is made once. The spec: docs/components/maintenance/spec/README.md,
//! "The display".
const std = @import("std");
const os = @import("os");
const devices = @import("devices");
const Interface = @import("Interface.zig");

const Card = devices.display.kms.Card;
const log = std.log.scoped(.maintenance);

const Attempt = @This();

/// What became of it.
pub const Became = union(enum) {
    /// The panel shows the first picture: what is written here from now is what it shows.
    used: Shown,
    /// The commit is back and no flip came: the card may be stuck, and no call is made on it again.
    lost,
    /// A call was refused.
    failed,
};

/// The memory the panel scans out.
pub const Shown = struct {
    bytes: []u8,
    pitch: usize,

    /// Row `y` of a picture, put where the panel scans it out.
    pub fn put(shown: Shown, y: usize, pixels: *const [Interface.width]u32) void {
        @memcpy(shown.bytes[y * shown.pitch ..][0 .. Interface.width * 4], std.mem.asBytes(pixels));
    }
};

/// The first picture. Nobody writes it until the word has come.
picture: *const Interface.Picture,
/// Readable once the word is there.
told: i32,
became: Became = .failed,
thread: os.Thread = .init(.{ .name = "first-picture", .cpu = 0, .class = .default, .stack_bytes = 64 * 1024 }),

/// Null when the kernel gives no counter.
pub fn of(picture: *const Interface.Picture) ?Attempt {
    return .{ .picture = picture, .told = os.sys.eventfd() orelse return null };
}

/// Begin. False when there is no thread for it, or it could not be put in its place, which is
/// waited for: it is the thread's first calls, none of them on the card.
pub fn start(attempt: *Attempt) bool {
    attempt.thread.start(Attempt, attempt, body) catch |e| {
        log.warn("no display in this run: no thread for it: {t}", .{e});
        return false;
    };
    switch (attempt.thread.awaitInPlace(std.time.ns_per_s)) {
        .ended => |why| if (why != .requested) {
            log.warn("no display in this run: its thread has no place: {t}", .{why});
            return false;
        },
        .in_place, .late => {},
    }
    return true;
}

fn body(attempt: *Attempt, thread: *os.Thread) os.Thread.Ended {
    thread.inPlace();
    attempt.became = attempt.make() catch |e| made: {
        log.warn("no display in this run: {t}", .{e});
        break :made .failed;
    };
    os.sys.signal(attempt.told);
    return .requested;
}

/// The card stays open to the program's end: its buffers go with it.
fn make(attempt: *const Attempt) Card.Error!Became {
    var card = try Card.open();
    const shown: Shown = .{ .bytes = try card.map(0), .pitch = card.buffers[0].pitch };
    for (0..Interface.height) |y| shown.put(y, attempt.picture[y * Interface.width ..][0..Interface.width]);
    try card.modeSet(.flip);
    return if (card.events() catch false) .{ .used = shown } else .lost;
}
