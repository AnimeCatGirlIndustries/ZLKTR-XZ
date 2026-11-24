//! A file written whole on a drive, by zlktr-core's rule (its docs/spec/drive.md, "A file is
//! written whole"). Pure: a machine that names the next op for `files` and is told its
//! result; the disk thread asks the ops on its ring. A pull at any moment leaves the file as
//! it was or as it is to be, never half of either.
//!
//! The rule: the bytes written into a part file beside the file's place (`.part`), synced and
//! closed; the part file renamed to a staged name (`.new`) and the directory synced; the
//! staged file renamed over the file and the directory synced. A file under the staged name
//! is always whole. exFAT's rename over a file is two changes, so a pull between them can
//! leave the staged name and no file: what reads the file back first removes a part file and
//! gives a staged file the file's name (core's rule; not yet built here).
const std = @import("std");
const files = @import("../files/root.zig");

const Op = files.Op;
const Done = files.Done;
const Fault = files.Fault;
const File = files.File;
const Volume = files.Volume;

/// The longest name of a file written whole, its suffix apart.
pub const name_most = 64;

/// A file's name with a suffix, for an op's path.
const Name = struct {
    buf: [name_most + 8:0]u8 = undefined,
    len: usize = 0,

    fn of(name: []const u8, suffix: []const u8) Name {
        std.debug.assert(name.len <= name_most and suffix.len <= 8);
        var n: Name = .{ .len = name.len + suffix.len };
        @memcpy(n.buf[0..name.len], name);
        @memcpy(n.buf[name.len..][0..suffix.len], suffix);
        n.buf[n.len] = 0;
        return n;
    }

    fn path(n: *const Name) files.Path {
        return n.buf[0..n.len :0];
    }
};

/// How a machine ended.
pub const Outcome = union(enum) {
    /// Ops are still to be asked.
    going,
    /// Done: the file is in place.
    done,
    /// An op failed: why. Its files are let go first.
    failed: Fault,
};

/// A file written whole: `bytes` under `name` in the volume's root directory. The bytes are
/// borrowed until it ends.
pub const Write = struct {
    volume: Volume,
    name: Name,
    part: Name,
    staged: Name,
    bytes: []const u8,
    step: Step = .open_part,
    file: ?File = null,
    root: ?File = null,
    outcome: Outcome = .going,

    const Step = enum { open_part, write, sync_part, close_part, rename_staged, open_root, sync_staged, rename_over, sync_over, close_root, let_go, ended };

    pub fn init(volume: Volume, name: []const u8, bytes: []const u8) Write {
        return .{ .volume = volume, .name = .of(name, ""), .part = .of(name, ".part"), .staged = .of(name, ".new"), .bytes = bytes };
    }

    /// The op to ask now; null when it has ended.
    pub fn next(self: *const Write) ?Op {
        return switch (self.step) {
            .open_part => .{ .open = .{ .volume = self.volume, .path = self.part.path(), .access = .write_new } },
            .write => .{ .write = .{ .file = self.file.?, .offset = 0, .bytes = self.bytes } },
            .sync_part => .{ .sync = self.file.? },
            .close_part => .{ .close = self.file.? },
            .rename_staged => .{ .rename = .{ .volume = self.volume, .from = self.part.path(), .to = self.staged.path() } },
            .open_root => .{ .open = .{ .volume = self.volume, .path = files.op.root, .access = .directory } },
            .sync_staged, .sync_over => .{ .sync = self.root.? },
            .rename_over => .{ .rename = .{ .volume = self.volume, .from = self.staged.path(), .to = self.name.path() } },
            .close_root => .{ .close = self.root.? },
            // after a failure: what is open let go, the part file first
            .let_go => .{ .close = self.file orelse self.root.? },
            .ended => null,
        };
    }

    /// The result of the op `next` named.
    pub fn done(self: *Write, result: Done) void {
        const step = self.step;
        // a close lets the file go whatever its result
        switch (step) {
            .close_part => self.file = null,
            .close_root => self.root = null,
            .let_go => if (self.file != null) {
                self.file = null;
            } else {
                self.root = null;
            },
            else => {},
        }
        if (result == .failed and step != .close_part and step != .close_root and step != .let_go) {
            self.outcome = .{ .failed = result.failed };
            self.step = if (self.file != null or self.root != null) .let_go else .ended;
            return;
        }
        self.step = switch (step) {
            .open_part => open: {
                self.file = result.opened.file;
                break :open .write;
            },
            .write => .sync_part,
            .sync_part => .close_part,
            .close_part => .rename_staged,
            .rename_staged => .open_root,
            .open_root => open: {
                self.root = result.opened.file;
                break :open .sync_staged;
            },
            .sync_staged => .rename_over,
            .rename_over => .sync_over,
            .sync_over => .close_root,
            .close_root => closed: {
                self.outcome = .done;
                break :closed .ended;
            },
            .let_go => if (self.file != null or self.root != null) .let_go else .ended,
            .ended => .ended,
        };
    }
};

const testing = std.testing;

const on_volume: Volume = .of(0);
const part_file: File = .{ .slot = 1, .generation = 1 };
const root_file: File = .{ .slot = 2, .generation = 1 };

fn opened(file: File) Done {
    return .{ .opened = .{ .file = file, .bytes = 0, .version = 0 } };
}

/// The ops a machine names, each answered by `answer`, to its end.
fn run(machine: anytype, answer: *const fn (Op) Done, out: []Op) []Op {
    var n: usize = 0;
    while (machine.next()) |op| {
        out[n] = op;
        n += 1;
        machine.done(answer(op));
    }
    return out[0..n];
}

fn allWell(op: Op) Done {
    return switch (op) {
        .open => |o| opened(if (o.access == .directory) root_file else part_file),
        .write => .wrote,
        else => .ok,
    };
}

test "a file written whole: into a part file, synced and closed; renamed to its staged name and the directory synced; renamed over the file and the directory synced" {
    var w: Write = .init(on_volume, "deck.conf", "vinyl.brake_ms = 700\n");
    var ops: [16]Op = undefined;
    const asked = run(&w, &allWell, &ops);
    try testing.expectEqual(Outcome.done, w.outcome);
    try testing.expectEqual(@as(usize, 10), asked.len);
    try testing.expectEqualStrings("deck.conf.part", asked[0].open.path);
    try testing.expectEqual(files.op.Access.write_new, asked[0].open.access);
    try testing.expectEqualStrings("vinyl.brake_ms = 700\n", asked[1].write.bytes);
    try testing.expectEqual(part_file, asked[2].sync);
    try testing.expectEqual(part_file, asked[3].close);
    try testing.expectEqualStrings("deck.conf.part", asked[4].rename.from);
    try testing.expectEqualStrings("deck.conf.new", asked[4].rename.to);
    try testing.expectEqual(files.op.Access.directory, asked[5].open.access);
    try testing.expectEqual(root_file, asked[6].sync);
    try testing.expectEqualStrings("deck.conf.new", asked[7].rename.from);
    try testing.expectEqualStrings("deck.conf", asked[7].rename.to);
    try testing.expectEqual(root_file, asked[8].sync);
    try testing.expectEqual(root_file, asked[9].close);
}

fn writeFails(op: Op) Done {
    return switch (op) {
        .write => .{ .failed = .no_space },
        else => allWell(op),
    };
}

fn overFails(op: Op) Done {
    return switch (op) {
        .rename => |r| if (std.mem.eql(u8, r.to, "deck.conf")) .{ .failed = .gone } else .ok,
        else => allWell(op),
    };
}

test "a write that fails lets its files go and says why; the file in place is untouched, the part file left behind, under its own name" {
    var w: Write = .init(on_volume, "deck.conf", "x");
    var ops: [16]Op = undefined;
    const asked = run(&w, &writeFails, &ops);
    try testing.expectEqual(Outcome{ .failed = .no_space }, w.outcome);
    // open, write (failed), and the part file closed: nothing renamed
    try testing.expectEqual(@as(usize, 3), asked.len);
    try testing.expectEqual(part_file, asked[2].close);
    // failing at the rename over the file: the directory it held open is let go
    var v: Write = .init(on_volume, "deck.conf", "x");
    const later = run(&v, &overFails, &ops);
    try testing.expectEqual(Outcome{ .failed = .gone }, v.outcome);
    try testing.expectEqual(root_file, later[later.len - 1].close);
    try testing.expect(v.file == null and v.root == null);
}
