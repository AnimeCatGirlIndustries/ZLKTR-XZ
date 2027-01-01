//! The reading of one link's node: each read a record, with what is counted of them. It
//! holds no descriptor. The thread that owns the node reads through its `Link`; a thread
//! that is lent the node's descriptor holds a reader of its own and nothing else, so who
//! closes the node is never a question the reader answers.
//!
//! The descriptor is non-blocking: `next` returns when nothing waits.
const std = @import("std");
const os = @import("os");
const board = @import("board");
const record = @import("record.zig");

const Reader = @This();

link: board.links.Id,
/// The number the next reply should carry, once one has been read.
expect: ?u32 = null,
/// Whether nothing is known of the reply before the one last read: it is the first since
/// `begin`, or replies were lost before it. What it holds is then taken as it stands.
fresh: bool = true,
/// The device's state as the driver last said; null until it has said since `begin`.
state: ?record.State = null,
/// Replies read. This and the three counts after it are running totals from the program's
/// start, kept through `begin`, and wrap.
frames: u32 = 0,
/// Replies the driver dropped because they were not read in time: gaps in `seq`.
lost: u32 = 0,
/// Reads that were not a record of this link.
malformed: u32 = 0,
/// Records of a kind this program does not know, passed over.
unknown: u32 = 0,
buf: [record.max_len]u8 = undefined,

pub const Next = union(enum) {
    /// Its bytes are this reader's and last until its next read.
    record: record.Record,
    /// Nothing waits.
    nothing,
    /// A record malformed or of a kind this program does not know, counted here and passed
    /// over: the caller counts it against its own bound and reads on.
    skipped,
    /// The node has ended: its driver was unbound. The descriptor is to be closed by
    /// whoever owns it, and nothing more comes of it.
    gone,
};

/// A descriptor newly opened or newly lent: the driver starts over with the present reply
/// and the state, and counts its replies from where it will, so nothing is compared with
/// what was read before.
pub fn begin(self: *Reader) void {
    self.expect = null;
    self.state = null;
}

/// The next record of the node open at `fd`.
pub fn next(self: *Reader, fd: i32) Next {
    const most = record.header_len + board.links.of(self.link).read;
    while (true) {
        switch (os.sys.read(fd, self.buf[0..most])) {
            .bytes => |got| {
                // a read that gives nothing is the node ended: taken for a record it would
                // be read again for ever
                if (got.len == 0) return .gone;
                switch (record.parse(self.link, got)) {
                    .record => |r| {
                        switch (r) {
                            .frame => |frame| {
                                self.fresh = if (self.expect) |expected| frame.seq != expected else true;
                                if (self.expect) |expected| self.lost +%= frame.seq -% expected;
                                self.expect = frame.seq +% 1;
                                self.frames +%= 1;
                            },
                            .state => |said| self.state = said.now,
                        }
                        return .{ .record = r };
                    },
                    .malformed => {
                        self.malformed +%= 1;
                        return .skipped;
                    },
                    .unknown => {
                        self.unknown +%= 1;
                        return .skipped;
                    },
                }
            },
            .err => |e| switch (e) {
                .INTR => {},
                .AGAIN => return .nothing,
                else => return .gone,
            },
        }
    }
}
