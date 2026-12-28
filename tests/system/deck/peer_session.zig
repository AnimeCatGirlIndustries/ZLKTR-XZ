//! Another device's session over a connected socket, through the deck's `Files` on a ring of
//! its own: an op asked and its result waited for. What peer_test.zig's cases and the program
//! a desktop is run against (net_server.zig) share.
const std = @import("std");
const os = @import("os");
const deck = @import("deck");

const linux = std.os.linux;
const files = deck.files;

/// `who` is whoever asks, in the words of `Files`: every op of `do` is its.
pub fn Session(comptime Files: type, comptime who: anytype) type {
    return struct {
        const Self = @This();

        io: linux.IoUring,
        all: Files,
        /// The caller's, placed for as long as the session is.
        link: *Files.Link,
        volume: files.Volume,
        fd: i32 = -1,

        /// In place: `all` keeps the ring's address.
        pub fn init(self: *Self, link: *Files.Link, volume: files.Volume) !void {
            self.* = .{ .io = try .init(16, 0), .all = undefined, .link = link, .volume = volume };
            self.all = .init(&self.io);
        }

        pub fn deinit(self: *Self) void {
            self.io.deinit();
        }

        /// The session's opening begun on `fd`, a connected socket, by the key a pairing gave.
        pub fn attach(self: *Self, fd: i32, ours: deck.core.ids.Uid, key: *const deck.core.ninep.pairing.Key, random: deck.core.ninep.pairing.Random, msize: u32) void {
            self.fd = fd;
            self.all.attachPeer(self.volume, self.link, fd, ours, .{ .session = key }, random, msize);
        }

        /// The session let go, with what of its socket is in flight, and the socket closed.
        /// Every file of it has been closed (`do`), whether or not the session still stands:
        /// this waits for one that has not, and nothing ends that wait.
        pub fn detach(self: *Self) void {
            _ = self.all.detach(self.volume) catch {};
            while (!self.all.quiet(self.volume)) _ = self.turn() catch break;
            // its end is not the next session's news
            while (self.all.take()) |_| {}
            os.sys.close(self.fd);
        }

        /// One wait of the ring, its completions handed over; then what waits taken.
        pub fn turn(self: *Self) !?Files.Taken {
            if (self.all.take()) |t| return t;
            try self.all.pump();
            var cqes: [16]linux.io_uring_cqe = undefined;
            const n = try os.uring.wait(&self.io, cqes[0..1]);
            for (cqes[0..n]) |cqe| switch (try self.all.completed(cqe)) {
                .other => return error.NotAFilesCompletion,
                .nothing => {},
                // a peer's results are taken, never given here
                .done => return error.TestUnexpectedResult,
            };
            return self.all.take();
        }

        pub fn told(self: *Self) !Files.Told {
            while (true) if (try self.turn()) |t| switch (t) {
                .told => |news| return news,
                .done => return error.TestUnexpectedResult,
            };
        }

        pub fn result(self: *Self) !files.Done {
            while (true) if (try self.turn()) |t| switch (t) {
                .done => |d| return d.done,
                .told => |news| switch (news) {
                    .opened => {},
                    .ended => return error.SessionEnded,
                },
            };
        }

        /// An op with no deadline.
        pub fn do(self: *Self, op: files.Op) !files.Done {
            switch (try self.all.submit(op, who, std.math.maxInt(u64))) {
                .flying => {},
                .refused => |fault| return .{ .failed = fault },
                .full => return error.TestUnexpectedResult,
            }
            return self.result();
        }
    };
}
