//! A file written whole on a drive, by zlktr-core's rule (its docs/spec/drive.md, "A file is
//! written whole"). Pure: a machine that names the next op for `files` and is told its
//! result; the disk thread asks the ops on its ring. A pull at any moment leaves the file as
//! it was or as it is to be, never half of either.
//!
//! The rule: the bytes written into a part file beside the file's place (`.part`), synced and
//! closed; the part file renamed to a staged name (`.new`) and the directory synced; the
//! staged file renamed over the file and the directory synced. A file under the staged name
//! is always whole. exFAT's rename over a file is two changes, so a pull between them can
//! leave the staged name and no file: what reads the file back (`Read`) first removes a part
//! file and gives a staged file the file's name (core's rule).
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

/// A file written whole, read back: first what a pull may have left repaired (a part file
/// removed; a staged file, which is always whole, given the file's name and the directory
/// synced), then the file read whole into `into`. A file longer than `into` reads as
/// `into`'s length, which the caller knows for one too long.
pub const Read = struct {
    volume: Volume,
    name: Name,
    part: Name,
    staged: Name,
    into: []u8,
    step: Step = .remove_part,
    root: ?File = null,
    file: ?File = null,
    got: usize = 0,
    outcome: Got = .going,

    const Step = enum { remove_part, rename_staged, open_root, sync_root, close_root, open, read, close, let_go, ended };

    pub const Got = union(enum) {
        going,
        /// Read whole: its bytes, `into[0..n]`.
        read: usize,
        /// There is no file of that name.
        absent,
        failed: Fault,
    };

    pub fn init(volume: Volume, name: []const u8, into: []u8) Read {
        return .{ .volume = volume, .name = .of(name, ""), .part = .of(name, ".part"), .staged = .of(name, ".new"), .into = into };
    }

    /// The op to ask now; null when it has ended.
    pub fn next(self: *const Read) ?Op {
        return switch (self.step) {
            .remove_part => .{ .remove = .{ .volume = self.volume, .path = self.part.path() } },
            .rename_staged => .{ .rename = .{ .volume = self.volume, .from = self.staged.path(), .to = self.name.path() } },
            .open_root => .{ .open = .{ .volume = self.volume, .path = files.op.root, .access = .directory } },
            .sync_root => .{ .sync = self.root.? },
            .close_root => .{ .close = self.root.? },
            .open => .{ .open = .{ .volume = self.volume, .path = self.name.path(), .access = .read } },
            .read => .{ .read = .{ .file = self.file.?, .offset = 0, .into = self.into } },
            .close => .{ .close = self.file.? },
            .let_go => .{ .close = self.file orelse self.root.? },
            .ended => null,
        };
    }

    /// The result of the op `next` named.
    pub fn done(self: *Read, result: Done) void {
        const step = self.step;
        // a close lets the file go whatever its result
        switch (step) {
            .close_root => self.root = null,
            .close => self.file = null,
            .let_go => if (self.file != null) {
                self.file = null;
            } else {
                self.root = null;
            },
            else => {},
        }
        const closing = step == .close_root or step == .close or step == .let_go;
        if (result == .failed and !closing) {
            const fault = result.failed;
            switch (step) {
                // nothing of that name: nothing to repair there
                .remove_part => {
                    if (fault == .not_found) return self.go(.rename_staged);
                },
                .rename_staged => {
                    if (fault == .not_found) return self.go(.open);
                },
                .open => {
                    if (fault == .not_found) {
                        self.outcome = .absent;
                        return self.go(.ended);
                    }
                },
                else => {},
            }
            self.outcome = .{ .failed = fault };
            return self.go(if (self.file != null or self.root != null) .let_go else .ended);
        }
        switch (step) {
            .remove_part => self.go(.rename_staged),
            // a staged file was given the file's name: the directory synced
            .rename_staged => self.go(.open_root),
            .open_root => {
                self.root = result.opened.file;
                self.go(.sync_root);
            },
            .sync_root => self.go(.close_root),
            .close_root => self.go(if (self.outcome == .going) .open else .ended),
            .open => {
                self.file = result.opened.file;
                self.go(.read);
            },
            .read => {
                self.got = result.read;
                self.go(.close);
            },
            .close => {
                if (self.outcome == .going) self.outcome = .{ .read = self.got };
                self.go(.ended);
            },
            .let_go => self.go(if (self.file != null or self.root != null) .let_go else .ended),
            .ended => {},
        }
    }

    fn go(self: *Read, step: Step) void {
        self.step = step;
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

/// A drive a pull left nothing on: only the file.
fn onlyTheFile(op: Op) Done {
    return switch (op) {
        .remove, .rename => .{ .failed = .not_found },
        .read => .{ .read = 21 },
        else => allWell(op),
    };
}

/// A drive pulled between exFAT's two changes of the rename over the file: the part file
/// gone, the staged file whole, the file's name not there.
fn stagedLeft(op: Op) Done {
    return switch (op) {
        .remove => .{ .failed = .not_found },
        .read => .{ .read = 21 },
        else => allWell(op),
    };
}

fn noFile(op: Op) Done {
    return switch (op) {
        .remove, .rename => .{ .failed = .not_found },
        .open => |o| if (o.access == .read) .{ .failed = .not_found } else allWell(op),
        else => allWell(op),
    };
}

fn readFails(op: Op) Done {
    return switch (op) {
        .read => .{ .failed = .failing },
        else => onlyTheFile(op),
    };
}

test "a file written whole read back: with nothing a pull left, the part and staged names tried, the file opened, read whole and closed" {
    var into: [64]u8 = undefined;
    var r: Read = .init(on_volume, "deck.conf", &into);
    var ops: [16]Op = undefined;
    const asked = run(&r, &onlyTheFile, &ops);
    try testing.expectEqual(Read.Got{ .read = 21 }, r.outcome);
    try testing.expectEqual(@as(usize, 5), asked.len);
    try testing.expectEqualStrings("deck.conf.part", asked[0].remove.path);
    try testing.expectEqualStrings("deck.conf.new", asked[1].rename.from);
    try testing.expectEqualStrings("deck.conf", asked[1].rename.to);
    try testing.expectEqualStrings("deck.conf", asked[2].open.path);
    try testing.expectEqual(files.op.Access.read, asked[2].open.access);
    try testing.expectEqual(@as(usize, 64), asked[3].read.into.len);
    try testing.expectEqual(part_file, asked[4].close);
}

test "a staged file a pull left is given the file's name and the directory synced before the file is read; no file reads as absent; a failing read lets the file go" {
    var into: [64]u8 = undefined;
    var r: Read = .init(on_volume, "deck.conf", &into);
    var ops: [16]Op = undefined;
    const asked = run(&r, &stagedLeft, &ops);
    try testing.expectEqual(Read.Got{ .read = 21 }, r.outcome);
    try testing.expectEqual(@as(usize, 8), asked.len);
    try testing.expectEqual(files.op.Access.directory, asked[2].open.access);
    try testing.expectEqual(root_file, asked[3].sync);
    try testing.expectEqual(root_file, asked[4].close);
    try testing.expectEqualStrings("deck.conf", asked[5].open.path);

    var none: Read = .init(on_volume, "deck.conf", &into);
    try testing.expectEqual(@as(usize, 3), run(&none, &noFile, &ops).len);
    try testing.expectEqual(Read.Got.absent, none.outcome);

    var failing: Read = .init(on_volume, "deck.conf", &into);
    const tried = run(&failing, &readFails, &ops);
    try testing.expectEqual(Read.Got{ .failed = .failing }, failing.outcome);
    try testing.expectEqual(part_file, tried[tried.len - 1].close);
    try testing.expect(failing.file == null and failing.root == null);
}
