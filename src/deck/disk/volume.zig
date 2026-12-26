//! A drive's life in one socket, without a call: what it is, what happened to it, and what
//! is to be done about it. Pure: the thread that owns the drives feeds each socket's `Drive`
//! what happened (`Event`) and carries out what it says (`Effect`); the kernel's events, the
//! read of a first sector, the mount and the unmount are made elsewhere
//! (docs/components/deck/spec/files.md, "A drive's life in a socket").
//!
//!   absent     nothing in the socket that is known of
//!   checking   a block device appeared there: its first sector is being read
//!   refused    what is there is not a drive: not exFAT, or it could not be read or mounted
//!   mounting   it holds exFAT: it is being mounted
//!   present    mounted: its files may be asked for
//!   leaving    it is being let go: pulled, ejected, or the program is stopping. Nothing more
//!              is asked of it; when nothing of it is in flight and none of its files is
//!              open it is unmounted
//!   ejected    let go as asked, and still in its socket: it may be pulled
//!   stuck      it would not unmount: its mount point is still taken
//!
//! One path, whenever a stick comes: every block device that appears in the socket, a disk
//! and each of its partitions, at the program's start or later, is an `added` and is asked
//! what it holds; the first that holds exFAT is the socket's drive. A device that appears
//! while another is being dealt with waits its turn.
const std = @import("std");
const drive = @import("drive.zig");

/// A block device's name, as the kernel gives it: `sda1`.
pub const Name = struct {
    /// The kernel's own limit on a disk's name, less its end.
    pub const max = 31;

    bytes: [max]u8 = undefined,
    len: u8 = 0,

    /// Null when the text is no name the kernel gives: empty, or longer than it allows.
    pub fn of(text: []const u8) ?Name {
        if (text.len == 0 or text.len > max) return null;
        var name: Name = .{ .len = @intCast(text.len) };
        @memcpy(name.bytes[0..text.len], text);
        return name;
    }

    pub fn slice(name: *const Name) []const u8 {
        return name.bytes[0..name.len];
    }

    pub fn eql(a: Name, b: Name) bool {
        return std.mem.eql(u8, a.slice(), b.slice());
    }
};

/// Why a drive is let go.
pub const Why = enum {
    /// It was pulled: the kernel took its block device away.
    pulled,
    /// It was asked for at the unit.
    ejected,
    /// The program is stopping.
    stopping,
};

/// Why what is in a socket is not a drive.
pub const Refusal = enum {
    /// Its first sector is not exFAT's: another file system, an encrypted volume, nothing.
    not_exfat,
    /// Its first sector could not be read.
    unreadable,
    /// It holds exFAT and the kernel would not mount it.
    not_mounted,
};

pub const State = union(enum) {
    absent,
    checking: Name,
    refused: struct { name: Name, why: Refusal },
    mounting: struct {
        name: Name,
        /// Set when it is to be let go as soon as its mount is known: it was pulled, or
        /// the program is stopping, while the mount was being made.
        then_leave: ?Why = null,
    },
    present: Name,
    leaving: struct {
        name: Name,
        why: Why,
        /// The unmount has been asked for and not yet answered.
        unmounting: bool = false,
    },
    ejected: Name,
    stuck: Name,
};

pub const Event = union(enum) {
    /// The kernel added a block device in this socket.
    added: Name,
    /// The kernel removed one.
    removed: Name,
    /// What a block device's first sector holds, or that it could not be read. It names
    /// its device: an answer for one since gone is not another's.
    checked: struct { name: Name, holds: ?drive.Holds },
    /// The mount asked for was made, or was not.
    mounted: bool,
    /// Nothing of the drive is in flight and none of its files is open.
    quiet,
    /// The unmount asked for was made, or was refused to the end of its tries.
    unmounted: bool,
    /// Asked for at the unit: the drive is to be let go.
    eject,
    /// The program is stopping: the drive is to be let go.
    stop,
};

pub const Effect = union(enum) {
    /// Read this block device's first sector and say what it holds (`checked`).
    check: Name,
    /// Mount it (`mounted`).
    mount: Name,
    /// It is mounted: its files may be asked for from now.
    attach,
    /// It is leaving: nothing more is asked of it, and what was loaded from it is gone.
    /// `quiet` follows when what was in flight has come back and its files are closed.
    detach,
    /// Unmount it (`unmounted`). `gone`: its stick has been pulled, so it may be detached if
    /// it will not unmount.
    unmount: struct { gone: bool },
};

/// What one event leaves to be done: at most two things, in order.
pub const Effects = struct {
    items: [2]Effect = undefined,
    len: u8 = 0,

    pub fn slice(self: *const Effects) []const Effect {
        return self.items[0..self.len];
    }

    fn add(self: *Effects, effect: Effect) void {
        self.items[self.len] = effect;
        self.len += 1;
    }
};

/// One socket's drive.
pub const Drive = struct {
    /// Block devices that appeared while another was being dealt with, oldest first: a
    /// disk and its partitions are a handful.
    pub const waiting_most = 4;

    state: State = .absent,
    waiting: [waiting_most]Name = undefined,
    waiting_len: u8 = 0,
    /// Devices that appeared with no room to wait: never looked at. A defect if not 0.
    overlooked: u32 = 0,

    pub fn on(self: *Drive, event: Event) Effects {
        var effects: Effects = .{};
        switch (event) {
            .added => |name| self.added(name, &effects),
            .removed => |name| self.removed(name, &effects),
            .checked => |answer| self.checked(answer.name, answer.holds, &effects),
            .mounted => |made| self.mounted(made, &effects),
            .quiet => self.quiet(&effects),
            .unmounted => |made| self.unmounted(made),
            .eject => self.letGo(.ejected, &effects),
            .stop => self.letGo(.stopping, &effects),
        }
        // a socket with nothing in hand takes the next device that was waiting
        if (self.state == .absent or self.state == .refused) {
            if (self.next()) |name| {
                self.state = .{ .checking = name };
                effects.add(.{ .check = name });
            }
        }
        return effects;
    }

    fn added(self: *Drive, name: Name, effects: *Effects) void {
        switch (self.state) {
            // a stick that would not unmount is tried again before its socket is used
            .stuck => |held| {
                self.wait(name);
                self.state = .{ .leaving = .{ .name = held, .why = .pulled, .unmounting = true } };
                effects.add(.{ .unmount = .{ .gone = true } });
            },
            // the first that holds exFAT is the drive: what appears beside it is not looked at
            .mounting, .present, .ejected => {},
            .absent, .refused, .checking, .leaving => self.wait(name),
        }
    }

    fn removed(self: *Drive, name: Name, effects: *Effects) void {
        self.forget(name);
        switch (self.state) {
            .absent, .stuck => {},
            .checking => |held| if (held.eql(name)) {
                self.state = .absent;
            },
            .refused => |held| if (held.name.eql(name)) {
                self.state = .absent;
            },
            .ejected => |held| if (held.eql(name)) {
                self.state = .absent;
            },
            .mounting => |*held| if (held.name.eql(name)) {
                held.then_leave = .pulled;
            },
            .present => |held| if (held.eql(name)) {
                self.state = .{ .leaving = .{ .name = held, .why = .pulled } };
                effects.add(.detach);
            },
            // let go for another reason, and pulled meanwhile: there is nothing to say it
            // may be pulled
            .leaving => |*held| if (held.name.eql(name)) {
                held.why = .pulled;
            },
        }
    }

    fn checked(self: *Drive, name: Name, holds: ?drive.Holds, effects: *Effects) void {
        const held = switch (self.state) {
            .checking => |held| held,
            else => return,
        };
        // an answer for a device since gone
        if (!held.eql(name)) return;
        switch (holds orelse {
            self.state = .{ .refused = .{ .name = held, .why = .unreadable } };
            return;
        }) {
            .exfat => {
                // the drive is found: nothing else in the socket is looked at
                self.waiting_len = 0;
                self.state = .{ .mounting = .{ .name = held } };
                effects.add(.{ .mount = held });
            },
            .other => self.state = .{ .refused = .{ .name = held, .why = .not_exfat } },
        }
    }

    fn mounted(self: *Drive, made: bool, effects: *Effects) void {
        const held = switch (self.state) {
            .mounting => |held| held,
            else => return,
        };
        if (!made) {
            // nothing is mounted: a stick pulled meanwhile is simply gone
            self.state = if (held.then_leave == .pulled) .absent else .{ .refused = .{ .name = held.name, .why = .not_mounted } };
            return;
        }
        if (held.then_leave) |why| {
            // never attached, so nothing of it is in flight: unmounted at once
            self.state = .{ .leaving = .{ .name = held.name, .why = why, .unmounting = true } };
            effects.add(.{ .unmount = .{ .gone = why == .pulled } });
            return;
        }
        self.state = .{ .present = held.name };
        effects.add(.attach);
    }

    fn letGo(self: *Drive, why: Why, effects: *Effects) void {
        switch (self.state) {
            .present => |held| {
                self.state = .{ .leaving = .{ .name = held, .why = why } };
                effects.add(.detach);
            },
            .mounting => |*held| if (held.then_leave == null) {
                held.then_leave = why;
            },
            // nothing is mounted, or it is being let go already
            .absent, .checking, .refused, .leaving, .ejected, .stuck => {},
        }
    }

    fn quiet(self: *Drive, effects: *Effects) void {
        switch (self.state) {
            .leaving => |*held| if (!held.unmounting) {
                held.unmounting = true;
                effects.add(.{ .unmount = .{ .gone = held.why == .pulled } });
            },
            else => {},
        }
    }

    fn unmounted(self: *Drive, made: bool) void {
        const held = switch (self.state) {
            .leaving => |held| held,
            else => return,
        };
        if (!held.unmounting) return;
        self.state = if (!made)
            .{ .stuck = held.name }
        else switch (held.why) {
            .pulled => .absent,
            // let go and still in its socket
            .ejected, .stopping => .{ .ejected = held.name },
        };
    }

    /// The most block devices one socket is asked about after events were lost: a disk and
    /// its partitions, twice over.
    pub const afresh_most = 8;

    /// What `afresh` tells: a removal for each device known of, an addition for each there.
    pub const Afresh = [1 + waiting_most + afresh_most]Event;

    /// After device events were lost: what this socket's drive is to be told so that it
    /// stands as if it had heard them, given the block devices now in its socket, in the
    /// kernel's order. A device it knows of (in hand, or waiting) that is not there was
    /// removed; one there that it does not know of was added, where an addition means
    /// something to the state. A drive that is mounted, being mounted or let go looks at
    /// nothing beside it, and a stick that would not unmount and is still in has its own
    /// disk and partitions beside it: told as added they would be taken for a new stick,
    /// and the old one detached under its files. Of `there`, the first `afresh_most` are
    /// looked at. Feed each to `on`, in order.
    pub fn afresh(self: *const Drive, there: []const Name, out: *Afresh) []const Event {
        const now = there[0..@min(there.len, afresh_most)];
        var len: usize = 0;
        if (self.inHand()) |name| {
            if (!among(now, name)) {
                out[len] = .{ .removed = name };
                len += 1;
            }
        }
        for (self.waiting[0..self.waiting_len]) |name| {
            if (among(now, name)) continue;
            out[len] = .{ .removed = name };
            len += 1;
        }
        const takes = switch (self.state) {
            .absent, .refused, .checking, .leaving => true,
            .mounting, .present, .ejected => false,
            // pulled unseen, what is there now is another stick's: the unmount is tried again
            .stuck => |name| !among(now, name),
        };
        if (takes) for (now) |name| {
            if (self.knows(name)) continue;
            out[len] = .{ .added = name };
            len += 1;
        };
        return out[0..len];
    }

    /// The device the state names, if it names one.
    fn inHand(self: *const Drive) ?Name {
        return switch (self.state) {
            .absent => null,
            .checking, .present, .ejected, .stuck => |name| name,
            .refused => |refused| refused.name,
            .mounting => |mounting| mounting.name,
            .leaving => |leaving| leaving.name,
        };
    }

    fn knows(self: *const Drive, name: Name) bool {
        if (self.inHand()) |have| if (have.eql(name)) return true;
        return among(self.waiting[0..self.waiting_len], name);
    }

    fn among(names: []const Name, name: Name) bool {
        for (names) |have| if (have.eql(name)) return true;
        return false;
    }

    fn wait(self: *Drive, name: Name) void {
        for (self.waiting[0..self.waiting_len]) |have| if (have.eql(name)) return;
        if (self.waiting_len == waiting_most) {
            self.overlooked += 1;
            return;
        }
        self.waiting[self.waiting_len] = name;
        self.waiting_len += 1;
    }

    fn forget(self: *Drive, name: Name) void {
        var kept: u8 = 0;
        for (self.waiting[0..self.waiting_len]) |have| {
            if (have.eql(name)) continue;
            self.waiting[kept] = have;
            kept += 1;
        }
        self.waiting_len = kept;
    }

    fn next(self: *Drive) ?Name {
        if (self.waiting_len == 0) return null;
        const first = self.waiting[0];
        std.mem.copyForwards(Name, self.waiting[0 .. self.waiting_len - 1], self.waiting[1..self.waiting_len]);
        self.waiting_len -= 1;
        return first;
    }
};

const testing = std.testing;

const sda = Name.of("sda").?;
const sda1 = Name.of("sda1").?;
const sda2 = Name.of("sda2").?;
const sdb1 = Name.of("sdb1").?;

fn expectEffects(expected: []const Effect, got: Effects) !void {
    try testing.expectEqual(expected.len, got.slice().len);
    for (expected, got.slice()) |want, have| {
        try testing.expectEqual(std.meta.activeTag(want), std.meta.activeTag(have));
        switch (want) {
            .check => |name| try testing.expectEqualStrings(name.slice(), have.check.slice()),
            .mount => |name| try testing.expectEqualStrings(name.slice(), have.mount.slice()),
            .attach, .detach, .unmount => {},
        }
    }
}

/// A stick in the socket, mounted: its table looked at and passed over, its partition taken.
fn presentDrive() !Drive {
    var d: Drive = .{};
    try expectEffects(&.{.{ .check = sda }}, d.on(.{ .added = sda }));
    try expectEffects(&.{}, d.on(.{ .added = sda1 }));
    try expectEffects(&.{.{ .check = sda1 }}, d.on(.{ .checked = .{ .name = sda, .holds = .other } }));
    try expectEffects(&.{.{ .mount = sda1 }}, d.on(.{ .checked = .{ .name = sda1, .holds = .exfat } }));
    try expectEffects(&.{.attach}, d.on(.{ .mounted = true }));
    return d;
}

test "a block device's name is the kernel's, and nothing longer" {
    try testing.expectEqualStrings("sda1", Name.of("sda1").?.slice());
    try testing.expect(Name.of("") == null);
    const longest: [Name.max]u8 = @splat('n');
    try testing.expect(Name.of(&longest) != null);
    const longer: [Name.max + 1]u8 = @splat('n');
    try testing.expect(Name.of(&longer) == null);
    try testing.expect(sda1.eql(Name.of("sda1").?));
    try testing.expect(!sda1.eql(sda));
}

test "a stick plugged: its disk holds a table and is passed over, its partition holds exFAT and is mounted" {
    const d = try presentDrive();
    try testing.expectEqualStrings("sda1", d.state.present.slice());
    try testing.expectEqual(@as(u32, 0), d.overlooked);
}

test "a stick with no table: the disk itself holds exFAT and is the drive" {
    var d: Drive = .{};
    try expectEffects(&.{.{ .check = sda }}, d.on(.{ .added = sda }));
    try expectEffects(&.{.{ .mount = sda }}, d.on(.{ .checked = .{ .name = sda, .holds = .exfat } }));
    try expectEffects(&.{.attach}, d.on(.{ .mounted = true }));
    try testing.expectEqualStrings("sda", d.state.present.slice());
}

test "the first that holds exFAT is the drive: a second partition beside it is not looked at" {
    var d: Drive = .{};
    _ = d.on(.{ .added = sda });
    _ = d.on(.{ .added = sda1 });
    _ = d.on(.{ .added = sda2 });
    _ = d.on(.{ .checked = .{ .name = sda, .holds = .other } });
    try expectEffects(&.{.{ .mount = sda1 }}, d.on(.{ .checked = .{ .name = sda1, .holds = .exfat } }));
    try expectEffects(&.{.attach}, d.on(.{ .mounted = true }));
    // one that appears once the drive is mounted is not looked at either
    try expectEffects(&.{}, d.on(.{ .added = sda2 }));
    try testing.expect(d.state == .present);
}

test "a stick that holds nothing of ours is refused, by why; a partition that appears later is asked" {
    var d: Drive = .{};
    _ = d.on(.{ .added = sda });
    try expectEffects(&.{}, d.on(.{ .checked = .{ .name = sda, .holds = .other } }));
    try testing.expectEqual(Refusal.not_exfat, d.state.refused.why);
    // its partition's event comes after the disk was answered
    try expectEffects(&.{.{ .check = sda1 }}, d.on(.{ .added = sda1 }));
    try expectEffects(&.{}, d.on(.{ .checked = .{ .name = sda1, .holds = null } }));
    try testing.expectEqual(Refusal.unreadable, d.state.refused.why);
    try testing.expectEqualStrings("sda1", d.state.refused.name.slice());
    // pulled, the socket is empty again
    _ = d.on(.{ .removed = sda1 });
    try testing.expect(d.state == .absent);
}

test "exFAT the kernel will not mount is refused, and nothing is asked for it" {
    var d: Drive = .{};
    _ = d.on(.{ .added = sda1 });
    _ = d.on(.{ .checked = .{ .name = sda1, .holds = .exfat } });
    try expectEffects(&.{}, d.on(.{ .mounted = false }));
    try testing.expectEqual(Refusal.not_mounted, d.state.refused.why);
}

test "an answer for a device since gone is not another's" {
    var d: Drive = .{};
    _ = d.on(.{ .added = sda1 });
    // pulled while its first sector was being read; another stick's partition appears
    _ = d.on(.{ .removed = sda1 });
    try testing.expect(d.state == .absent);
    try expectEffects(&.{.{ .check = sdb1 }}, d.on(.{ .added = sdb1 }));
    // the first read comes back now, saying exFAT: it is not the device in hand
    try expectEffects(&.{}, d.on(.{ .checked = .{ .name = sda1, .holds = .exfat } }));
    try testing.expectEqualStrings("sdb1", d.state.checking.slice());
    try expectEffects(&.{}, d.on(.{ .checked = .{ .name = sdb1, .holds = .other } }));
    try testing.expect(d.state == .refused);
}

test "a stick pulled: nothing more is asked of it, and it is unmounted once nothing of it is in flight, gone, so that it may be detached" {
    var d = try presentDrive();
    try expectEffects(&.{.detach}, d.on(.{ .removed = sda1 }));
    try testing.expectEqual(Why.pulled, d.state.leaving.why);
    // its disk's own removal is not a second pull
    try expectEffects(&.{}, d.on(.{ .removed = sda }));
    // not unmounted until what was in flight has come back and its files are closed
    try testing.expect(!d.state.leaving.unmounting);
    try expectEffects(&.{.{ .unmount = .{ .gone = true } }}, d.on(.quiet));
    // said once
    try expectEffects(&.{}, d.on(.quiet));
    try expectEffects(&.{}, d.on(.{ .unmounted = true }));
    try testing.expect(d.state == .absent);
}

test "a stick ejected is let go and stays in its socket until it is pulled" {
    var d = try presentDrive();
    try expectEffects(&.{.detach}, d.on(.eject));
    // asked twice: once
    try expectEffects(&.{}, d.on(.eject));
    try expectEffects(&.{.{ .unmount = .{ .gone = false } }}, d.on(.quiet));
    try expectEffects(&.{}, d.on(.{ .unmounted = true }));
    try testing.expectEqualStrings("sda1", d.state.ejected.slice());
    // it is not mounted again where it sits
    try expectEffects(&.{}, d.on(.{ .added = sda1 }));
    try testing.expect(d.state == .ejected);
    _ = d.on(.{ .removed = sda1 });
    try testing.expect(d.state == .absent);
}

test "a stick ejected and pulled before it was unmounted is simply gone, and its unmount may detach it" {
    var d = try presentDrive();
    _ = d.on(.eject);
    _ = d.on(.{ .removed = sda1 });
    try expectEffects(&.{.{ .unmount = .{ .gone = true } }}, d.on(.quiet));
    _ = d.on(.{ .unmounted = true });
    try testing.expect(d.state == .absent);
}

test "the program stopping lets a drive go as an eject does" {
    var d = try presentDrive();
    try expectEffects(&.{.detach}, d.on(.stop));
    try expectEffects(&.{.{ .unmount = .{ .gone = false } }}, d.on(.quiet));
    _ = d.on(.{ .unmounted = true });
    try testing.expect(d.state == .ejected);
    // and with nothing mounted there is nothing to do
    var empty: Drive = .{};
    try expectEffects(&.{}, empty.on(.stop));
    try testing.expect(empty.state == .absent);
}

test "a stick pulled, or the program stopping, while it is being mounted: unmounted as soon as its mount is known" {
    var d: Drive = .{};
    _ = d.on(.{ .added = sda1 });
    _ = d.on(.{ .checked = .{ .name = sda1, .holds = .exfat } });
    try expectEffects(&.{}, d.on(.{ .removed = sda1 }));
    // the mount was made all the same: never attached, so unmounted at once
    try expectEffects(&.{.{ .unmount = .{ .gone = true } }}, d.on(.{ .mounted = true }));
    _ = d.on(.{ .unmounted = true });
    try testing.expect(d.state == .absent);

    // pulled, and the mount was not made: nothing is mounted and nothing is refused
    var e: Drive = .{};
    _ = e.on(.{ .added = sda1 });
    _ = e.on(.{ .checked = .{ .name = sda1, .holds = .exfat } });
    _ = e.on(.{ .removed = sda1 });
    try expectEffects(&.{}, e.on(.{ .mounted = false }));
    try testing.expect(e.state == .absent);

    var f: Drive = .{};
    _ = f.on(.{ .added = sda1 });
    _ = f.on(.{ .checked = .{ .name = sda1, .holds = .exfat } });
    _ = f.on(.stop);
    try expectEffects(&.{.{ .unmount = .{ .gone = false } }}, f.on(.{ .mounted = true }));
    _ = f.on(.{ .unmounted = true });
    try testing.expect(f.state == .ejected);
}

test "a stick plugged before the last is let go waits its turn" {
    var d = try presentDrive();
    _ = d.on(.{ .removed = sda1 });
    // the next stick is in already, while the first's files are still being closed
    try expectEffects(&.{}, d.on(.{ .added = sdb1 }));
    try expectEffects(&.{.{ .unmount = .{ .gone = true } }}, d.on(.quiet));
    // the socket is free: the one that waited is asked what it holds
    try expectEffects(&.{.{ .check = sdb1 }}, d.on(.{ .unmounted = true }));
    try expectEffects(&.{.{ .mount = sdb1 }}, d.on(.{ .checked = .{ .name = sdb1, .holds = .exfat } }));
    try expectEffects(&.{.attach}, d.on(.{ .mounted = true }));
    try testing.expectEqualStrings("sdb1", d.state.present.slice());
}

test "one that waited and was pulled meanwhile is not asked" {
    var d = try presentDrive();
    _ = d.on(.{ .removed = sda1 });
    _ = d.on(.{ .added = sdb1 });
    _ = d.on(.{ .removed = sdb1 });
    _ = d.on(.quiet);
    try expectEffects(&.{}, d.on(.{ .unmounted = true }));
    try testing.expect(d.state == .absent);
}

test "a drive that will not unmount keeps its mount point; the next stick has it tried again first" {
    var d = try presentDrive();
    _ = d.on(.{ .removed = sda1 });
    _ = d.on(.quiet);
    try expectEffects(&.{}, d.on(.{ .unmounted = false }));
    try testing.expectEqualStrings("sda1", d.state.stuck.slice());
    // another stick: the unmount again, before anything of the new one
    try expectEffects(&.{.{ .unmount = .{ .gone = true } }}, d.on(.{ .added = sdb1 }));
    try expectEffects(&.{.{ .check = sdb1 }}, d.on(.{ .unmounted = true }));
    try testing.expectEqualStrings("sdb1", d.state.checking.slice());
}

test "more devices than can wait are counted, never taken for nothing" {
    var d: Drive = .{};
    _ = d.on(.{ .added = sda });
    for ([_][]const u8{ "sda1", "sda2", "sda3", "sda4" }) |text| _ = d.on(.{ .added = Name.of(text).? });
    try testing.expectEqual(@as(u32, 0), d.overlooked);
    // the same name twice waits once
    _ = d.on(.{ .added = sda1 });
    try testing.expectEqual(@as(u32, 0), d.overlooked);
    _ = d.on(.{ .added = Name.of("sda5").? });
    try testing.expectEqual(@as(u32, 1), d.overlooked);
}

fn expectEvents(want: []const Event, have: []const Event) !void {
    try testing.expectEqual(want.len, have.len);
    for (want, have) |w, h| {
        try testing.expectEqual(std.meta.activeTag(w), std.meta.activeTag(h));
        switch (w) {
            .added => |name| try testing.expectEqualStrings(name.slice(), h.added.slice()),
            .removed => |name| try testing.expectEqualStrings(name.slice(), h.removed.slice()),
            else => unreachable,
        }
    }
}

test "events lost: a drive pulled unseen is removed, and leaves as one seen pulled" {
    var d = try presentDrive();
    var events: Drive.Afresh = undefined;
    const told = d.afresh(&.{}, &events);
    try expectEvents(&.{.{ .removed = sda1 }}, told);
    try expectEffects(&.{.detach}, d.on(told[0]));
    try testing.expectEqual(Why.pulled, d.state.leaving.why);
}

test "events lost: a stick plugged unseen is added, its disk before its partition as listed" {
    var d: Drive = .{};
    var events: Drive.Afresh = undefined;
    const told = d.afresh(&.{ sda, sda1 }, &events);
    try expectEvents(&.{ .{ .added = sda }, .{ .added = sda1 } }, told);
    try expectEffects(&.{.{ .check = sda }}, d.on(told[0]));
    try expectEffects(&.{}, d.on(told[1]));
}

test "events lost: what the drive knows of and is still there is told nothing" {
    var d = try presentDrive();
    var events: Drive.Afresh = undefined;
    // a mounted drive and its disk beside it: nothing beside the drive is looked at
    try expectEvents(&.{}, d.afresh(&.{ sda, sda1 }, &events));

    // one in hand and one waiting, both still there
    var c: Drive = .{};
    _ = c.on(.{ .added = sda });
    _ = c.on(.{ .added = sda1 });
    try expectEvents(&.{}, c.afresh(&.{ sda, sda1 }, &events));
    // the waiting one gone: forgotten
    try expectEvents(&.{.{ .removed = sda1 }}, c.afresh(&.{sda}, &events));
}

test "events lost: a stick that would not unmount and is still in is not taken for a new one" {
    var d = try presentDrive();
    _ = d.on(.eject);
    _ = d.on(.quiet);
    _ = d.on(.{ .unmounted = false });
    try testing.expectEqualStrings("sda1", d.state.stuck.slice());
    var events: Drive.Afresh = undefined;
    // still in, its disk and another partition beside it: nothing is told, so the unmount
    // is not tried again as for a pulled stick
    try expectEvents(&.{}, d.afresh(&.{ sda, sda1, sda2 }, &events));
    // pulled unseen and another stick in: its devices are added, and the first tries the
    // unmount again before the socket is used, as at a plug that was heard
    const sdb = Name.of("sdb").?;
    const told = d.afresh(&.{sdb}, &events);
    try expectEvents(&.{ .{ .removed = sda1 }, .{ .added = sdb } }, told);
    try expectEffects(&.{}, d.on(told[0]));
    try expectEffects(&.{.{ .unmount = .{ .gone = true } }}, d.on(told[1]));
}

test "events lost: more devices than a socket's list holds are told as far as the list goes" {
    var d: Drive = .{};
    var there: [Drive.afresh_most + 3]Name = undefined;
    var text: [8]u8 = undefined;
    for (&there, 0..) |*name, i| name.* = Name.of(std.fmt.bufPrint(&text, "sd{c}", .{@as(u8, @intCast('a' + i))}) catch unreachable).?;
    var events: Drive.Afresh = undefined;
    try testing.expectEqual(@as(usize, Drive.afresh_most), d.afresh(&there, &events).len);
}
