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
//!   stuck      it would not unmount: its mount point is still taken. Tried again once it is
//!              pulled, and before the next stick is looked at
//!
//! One path, whenever a stick comes: every block device that appears in the socket, a disk
//! and each of its partitions, at the program's start or later, is an `added` and is asked
//! what it holds; the first that holds exFAT is the socket's drive. A device that appears
//! while another is being dealt with waits its turn.
const std = @import("std");
const core = @import("zlktr_core");
const Refusal = core.Refusal;
const drive = @import("drive.zig");

/// A block device's name, as the kernel gives it: `sda1`.
pub const Name = struct {
    /// The kernel's own limit on a disk's name, less its end.
    pub const max = 31;

    text: core.text.Text(max) = .{},
    /// Which plugging of its socket the device came with: the number the kernel gave the
    /// USB device there when it was plugged (its `devnum`), another at every plug, the same
    /// for a disk and its partitions and whatever card is in a reader. 0 when it is not
    /// known. It is no part of the name: `eql` passes over it.
    plug: u32 = 0,

    /// Null when the text is no name the kernel gives: empty, or longer than it allows.
    pub fn of(text: []const u8) ?Name {
        if (text.len == 0) return null;
        return .{ .text = core.text.Text(max).of(text) orelse return null };
    }

    pub fn slice(name: *const Name) []const u8 {
        return name.text.slice();
    }

    pub fn eql(a: Name, b: Name) bool {
        return std.mem.eql(u8, a.slice(), b.slice());
    }

    /// The same name of the same plugging, as far as is known: a name borne again by what
    /// was plugged after is not the same.
    pub fn same(a: Name, b: Name) bool {
        return a.eql(b) and (a.plug == b.plug or a.plug == 0 or b.plug == 0);
    }

    pub fn at(name: Name, plug: u32) Name {
        var plugged = name;
        plugged.plug = plug;
        return plugged;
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

pub const State = union(core.browser.Standing) {
    absent,
    checking: Name,
    /// `not_exfat`, `unreadable` or `not_mounted`.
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
    /// In place of `mounted`: its mount cannot be used and was not undone either, so it is
    /// mounted still.
    left_mounted,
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
    /// It came with no room to wait: it is not looked at unless it is said again. The first
    /// such of a plugging alone.
    overlook: Name,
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
    /// The plugging (`Name.plug`) of the last device said to be overlooked: it is said once of
    /// each, however the next stick's devices fall among this one's leaving.
    overlooked: ?u32 = null,

    pub fn on(self: *Drive, event: Event) Effects {
        var effects: Effects = .{};
        switch (event) {
            .added => |name| self.added(name, &effects),
            .removed => |name| self.removed(name, &effects),
            .checked => |answer| self.checked(answer.name, answer.holds, &effects),
            .mounted => |made| self.mounted(made, &effects),
            .left_mounted => self.leftMounted(&effects),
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
            // a stick that would not unmount is tried again before its socket is used by
            // another. A device of its own plugging is it, or beside it: it is in its socket
            // still, and its mount may be in use
            .stuck => |held| if (name.plug == 0 or name.plug != held.plug) {
                self.wait(name, effects);
                self.unmountGone(held, effects);
            },
            // pulled while its mount was being made: what appears now is the next stick's,
            // and waits until the mount is known and undone
            .mounting => |held| if (held.then_leave == .pulled) self.wait(name, effects),
            // the first that holds exFAT is the drive: what appears beside it is not looked at
            .present, .ejected => {},
            .absent, .refused, .checking, .leaving => self.wait(name, effects),
        }
    }

    fn removed(self: *Drive, name: Name, effects: *Effects) void {
        self.forget(name);
        switch (self.state) {
            .absent => {},
            // pulled: what holds it busy keeps nothing of a stick that is gone
            .stuck => |held| if (held.eql(name)) self.unmountGone(held, effects),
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
        // an answer for a device since gone, or for one of the same name plugged before
        if (!held.same(name)) return;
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

    fn leftMounted(self: *Drive, effects: *Effects) void {
        const held = switch (self.state) {
            .mounting => |held| held,
            else => return,
        };
        if (held.then_leave == .pulled) self.unmountGone(held.name, effects) else self.state = .{ .stuck = held.name };
    }

    /// The unmount of a stick that is gone: nothing of it is left to wait for.
    fn unmountGone(self: *Drive, name: Name, effects: *Effects) void {
        self.state = .{ .leaving = .{ .name = name, .why = .pulled, .unmounting = true } };
        effects.add(.{ .unmount = .{ .gone = true } });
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

    /// The most devices a drive knows of at once: the one in hand and those waiting.
    pub const known_most = 1 + waiting_most;

    /// The most block devices beside those it knows of that one socket's drive is told of
    /// after events were lost: a disk and its partitions, twice over.
    pub const afresh_most = 8;

    /// The most devices `afresh` is given.
    pub const there_most = known_most + afresh_most;

    /// What `afresh` tells: a removal for each device known of, an addition for each there.
    pub const Afresh = [known_most + there_most + 1]Event;

    /// The devices the drive knows of: the one in hand, then those waiting.
    pub fn known(self: *const Drive, out: *[known_most]Name) []const Name {
        var len: usize = 0;
        if (self.inHand()) |name| {
            out[len] = name;
            len += 1;
        }
        for (self.waiting[0..self.waiting_len]) |name| {
            out[len] = name;
            len += 1;
        }
        return out[0..len];
    }

    /// After device events were lost: what this socket's drive is to be told so that it
    /// stands as if it had heard them. `there` is every device of `known` that is still in
    /// the socket, each with the plugging it is of now, and then the others in the socket,
    /// `there_most` at most. A device it knows of that is not there, or whose name is now
    /// of another plugging, was removed. Once it has been told that, a device there that it
    /// does not know of was added, where an addition means something to the state it is
    /// then in: a drive that is mounted, being mounted or let go and still in looks at
    /// nothing beside it, and a stick that would not unmount and is still in has its own
    /// disk and partitions beside it, which told as added would be taken for a new stick
    /// and the old one detached under its files. A device refused and still there is said
    /// again, as a reader says of itself when a card is put in: it is asked once more.
    /// Feed each to `on`, in order.
    pub fn afresh(self: *const Drive, there: []const Name, out: *Afresh) []const Event {
        std.debug.assert(there.len <= there_most);
        var after = self.*;
        var len: usize = 0;
        var names: [known_most]Name = undefined;
        for (self.known(&names)) |name| {
            if (among(there, name)) continue;
            out[len] = .{ .removed = name };
            len += 1;
            _ = after.on(out[len - 1]);
        }
        const takes = switch (after.state) {
            .absent, .refused, .checking, .leaving => true,
            // one that would not unmount and was pulled unseen is leaving by now
            .present, .ejected, .stuck => false,
            .mounting => |held| held.then_leave == .pulled,
        };
        if (takes) for (there) |name| {
            var have: [known_most]Name = undefined;
            if (among(after.known(&have), name)) continue;
            out[len] = .{ .added = name };
            len += 1;
        };
        switch (after.state) {
            .refused => |refused| {
                out[len] = .{ .added = refused.name };
                len += 1;
            },
            else => {},
        }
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

    /// The name is among them, borne by the same disk.
    fn among(names: []const Name, name: Name) bool {
        for (names) |have| if (have.same(name)) return true;
        return false;
    }

    fn wait(self: *Drive, name: Name, effects: *Effects) void {
        for (self.waiting[0..self.waiting_len]) |*have| if (have.eql(name)) {
            // said again: it is of the plugging last said
            have.* = name;
            return;
        };
        if (self.waiting_len == waiting_most) {
            if (self.overlooked != name.plug) effects.add(.{ .overlook = name });
            self.overlooked = name.plug;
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

/// The looks at every socket that lost events ask for: whether one is owed, and what of each
/// is worth a line. One that fails is made again at the next turn, so it is said once and not
/// again until one was whole.
pub const Look = struct {
    owed: bool = false,
    failed: bool = false,

    pub const Went = union(enum) {
        /// The kernel would not list the block devices.
        unlisted,
        /// It listed some of them.
        cut_short,
        /// It listed them all; so many had no room in the look.
        whole: u32,
    };

    pub const Said = union(enum) { nothing, unlisted, cut_short, left_out: u32 };

    pub fn did(self: *Look, went: Went) Said {
        const before = self.failed;
        self.failed = went != .whole;
        self.owed = self.failed;
        return switch (went) {
            .unlisted => if (before) .nothing else .unlisted,
            .cut_short => if (before) .nothing else .cut_short,
            // one cut short is made again, and tells then
            .whole => |left_out| if (left_out == 0) .nothing else .{ .left_out = left_out },
        };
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
            .overlook => |name| try testing.expectEqualStrings(name.slice(), have.overlook.slice()),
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

test "a mount that cannot be used and would not be undone is a stick that would not unmount, tried again once it is pulled, or at once where it was pulled meanwhile" {
    for ([_]bool{ false, true }) |pulled| {
        var d: Drive = .{};
        _ = d.on(.{ .added = sda1 });
        _ = d.on(.{ .checked = .{ .name = sda1, .holds = .exfat } });
        if (pulled) _ = d.on(.{ .removed = sda1 });
        const got = d.on(.left_mounted);
        if (!pulled) {
            try expectEffects(&.{}, got);
            try testing.expectEqualStrings("sda1", d.state.stuck.slice());
        }
        try expectEffects(&.{.{ .unmount = .{ .gone = true } }}, if (pulled) got else d.on(.{ .removed = sda1 }));
        try expectEffects(&.{}, d.on(.{ .unmounted = true }));
        try testing.expect(d.state == .absent);
    }
}

test "a stick ejected that would not unmount, then pulled: the unmount is made again, gone, and its socket is empty" {
    var d = try presentDrive();
    _ = d.on(.eject);
    _ = d.on(.quiet);
    _ = d.on(.{ .unmounted = false });
    try testing.expectEqualStrings("sda1", d.state.stuck.slice());
    // its disk, which was never the drive, going first is not it
    try expectEffects(&.{}, d.on(.{ .removed = sda }));
    try expectEffects(&.{.{ .unmount = .{ .gone = true } }}, d.on(.{ .removed = sda1 }));
    try expectEffects(&.{}, d.on(.{ .unmounted = true }));
    try testing.expect(d.state == .absent);
}

test "a device of a stuck stick's own plugging, said again or beside it, leaves it mounted; one of another plugging has the unmount tried again" {
    var d: Drive = .{};
    _ = d.on(.{ .added = sda1.at(7) });
    _ = d.on(.{ .checked = .{ .name = sda1.at(7), .holds = .exfat } });
    _ = d.on(.{ .mounted = true });
    _ = d.on(.eject);
    _ = d.on(.quiet);
    _ = d.on(.{ .unmounted = false });
    for ([_]Name{ sda.at(7), sda1.at(7), sda2.at(7) }) |own| {
        try expectEffects(&.{}, d.on(.{ .added = own }));
        try testing.expectEqualStrings("sda1", d.state.stuck.slice());
    }
    try expectEffects(&.{.{ .unmount = .{ .gone = true } }}, d.on(.{ .added = sdb1.at(8) }));
    try expectEffects(&.{.{ .check = sdb1.at(8) }}, d.on(.{ .unmounted = true }));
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

test "a device that comes with no room to wait is said to be overlooked, once however often it comes" {
    var d: Drive = .{};
    _ = d.on(.{ .added = sda });
    for ([_][]const u8{ "sda1", "sda2", "sda3", "sda4" }) |text| try expectEffects(&.{}, d.on(.{ .added = Name.of(text).? }));
    // the same name twice waits once
    try expectEffects(&.{}, d.on(.{ .added = sda1 }));
    const sda5 = Name.of("sda5").?;
    try expectEffects(&.{.{ .overlook = sda5 }}, d.on(.{ .added = sda5 }));
    try expectEffects(&.{}, d.on(.{ .added = sda5 }));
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
    // pulled unseen and another stick in: the removal tries the unmount again, and the other
    // stick's device waits for it, as where both were heard
    const sdb = Name.of("sdb").?;
    const told = d.afresh(&.{sdb}, &events);
    try expectEvents(&.{ .{ .removed = sda1 }, .{ .added = sdb } }, told);
    try expectEffects(&.{.{ .unmount = .{ .gone = true } }}, d.on(told[0]));
    try expectEffects(&.{}, d.on(told[1]));
    try expectEffects(&.{.{ .check = sdb }}, d.on(.{ .unmounted = true }));
}

test "a stick that would not unmount, four devices waiting: a fifth is overlooked and the unmount tried again, and the oldest that waits is next" {
    var d = try presentDrive();
    _ = d.on(.{ .removed = sda1 });
    const waits = [_]Name{ Name.of("sdb").?, sdb1, Name.of("sdb2").?, Name.of("sdb3").? };
    for (waits) |name| try expectEffects(&.{}, d.on(.{ .added = name }));
    _ = d.on(.quiet);
    try expectEffects(&.{}, d.on(.{ .unmounted = false }));
    try testing.expectEqualStrings("sda1", d.state.stuck.slice());
    const fifth = Name.of("sdb4").?;
    try expectEffects(&.{ .{ .overlook = fifth }, .{ .unmount = .{ .gone = true } } }, d.on(.{ .added = fifth }));
    try expectEffects(&.{.{ .check = waits[0] }}, d.on(.{ .unmounted = true }));
}

test "events lost: as many devices as a look is given are all told, and the first with no room to wait is said" {
    var d: Drive = .{};
    var there: [Drive.there_most]Name = undefined;
    var text: [8]u8 = undefined;
    for (&there, 0..) |*name, i| name.* = Name.of(std.fmt.bufPrint(&text, "sd{c}", .{@as(u8, @intCast('a' + i))}) catch unreachable).?;
    var events: Drive.Afresh = undefined;
    const told = d.afresh(&there, &events);
    try testing.expectEqual(@as(usize, Drive.there_most), told.len);
    // one in hand, four waiting
    try expectEffects(&.{.{ .check = there[0] }}, d.on(told[0]));
    for (told[1..Drive.known_most]) |event| try expectEffects(&.{}, d.on(event));
    // the first without room is said, and no other of the stick
    try expectEffects(&.{.{ .overlook = there[Drive.known_most] }}, d.on(told[Drive.known_most]));
    for (told[Drive.known_most + 1 ..]) |event| try expectEffects(&.{}, d.on(event));
}

test "a device overlooked is said once a plugging, wherever the next stick's devices fall among this one's leaving" {
    const first = [_][]const u8{ "sda1", "sda2", "sda3", "sda4", "sda5", "sda6" };
    const second = [_][]const u8{ "sdb", "sdb1", "sdb2", "sdb3", "sdb4", "sdb5", "sdb6" };
    // the next stick's devices heard before the one mounted is let go: all, some and one of them
    for ([_]usize{ second.len, 5, 4, 1 }) |before| {
        for ([_]bool{ true, false }) |first_said| {
            var d: Drive = .{};
            var said: [2]u32 = @splat(0);
            _ = d.on(.{ .added = sda.at(1) });
            for (first[0..if (first_said) first.len else 1]) |text| said[0] += overlooks(d.on(.{ .added = Name.of(text).?.at(1) }));
            _ = d.on(.{ .checked = .{ .name = sda.at(1), .holds = .exfat } });
            _ = d.on(.{ .mounted = true });
            _ = d.on(.{ .removed = sda });
            for (second[0..before]) |text| said[1] += overlooks(d.on(.{ .added = Name.of(text).?.at(2) }));
            _ = d.on(.quiet);
            _ = d.on(.{ .unmounted = true });
            for (second[before..]) |text| said[1] += overlooks(d.on(.{ .added = Name.of(text).?.at(2) }));
            // the place left by the one looked at is taken, and the next has none
            said[1] += overlooks(d.on(.{ .added = Name.of("sdb7").?.at(2) }));
            said[1] += overlooks(d.on(.{ .added = Name.of("sdb8").?.at(2) }));
            try testing.expectEqual([2]u32{ @intFromBool(first_said), 1 }, said);
        }
    }
}

fn overlooks(effects: Effects) u32 {
    var count: u32 = 0;
    for (effects.slice()) |effect| count += @intFromBool(effect == .overlook);
    return count;
}

test "a look that failed is said once and owed until one is whole; what a whole one left out is said then" {
    var look: Look = .{};
    try testing.expect(!look.owed);
    look.owed = true;
    try testing.expectEqual(Look.Said.unlisted, look.did(.unlisted));
    try testing.expectEqual(Look.Said.nothing, look.did(.unlisted));
    try testing.expectEqual(Look.Said.nothing, look.did(.cut_short));
    try testing.expect(look.owed);
    // the first whole one after a failure tells what it left out
    try testing.expectEqual(Look.Said{ .left_out = 3 }, look.did(.{ .whole = 3 }));
    try testing.expect(!look.owed);
    // and a failure after it is a new one
    try testing.expectEqual(Look.Said.cut_short, look.did(.cut_short));
    try testing.expect(look.owed);
    try testing.expectEqual(Look.Said.nothing, look.did(.{ .whole = 0 }));
    try testing.expect(!look.owed);
}

test "events lost: a mounted stick pulled unseen and another plugged is let go, and the other waits its turn" {
    const sdb = Name.of("sdb").?;
    var d = try presentDrive();
    var events: Drive.Afresh = undefined;
    const told = d.afresh(&.{ sdb, sdb1 }, &events);
    try expectEvents(&.{ .{ .removed = sda1 }, .{ .added = sdb }, .{ .added = sdb1 } }, told);
    try expectEffects(&.{.detach}, d.on(told[0]));
    try expectEffects(&.{}, d.on(told[1]));
    try expectEffects(&.{}, d.on(told[2]));
    try expectEffects(&.{.{ .unmount = .{ .gone = true } }}, d.on(.quiet));
    // unmounted: the socket takes the first that waited
    try expectEffects(&.{.{ .check = sdb }}, d.on(.{ .unmounted = true }));

    // let go and still in, then pulled unseen and another plugged
    var e = try presentDrive();
    _ = e.on(.eject);
    _ = e.on(.quiet);
    _ = e.on(.{ .unmounted = true });
    try testing.expectEqualStrings("sda1", e.state.ejected.slice());
    const next = e.afresh(&.{ sdb, sdb1 }, &events);
    try expectEvents(&.{ .{ .removed = sda1 }, .{ .added = sdb }, .{ .added = sdb1 } }, next);
    try expectEffects(&.{}, e.on(next[0]));
    try expectEffects(&.{.{ .check = sdb }}, e.on(next[1]));
}

test "events lost: a name of another plugging is a stick pulled and another plugged" {
    // mounted at plugging 7; the same names are there, of plugging 9
    var d: Drive = .{};
    _ = d.on(.{ .added = sda1.at(7) });
    _ = d.on(.{ .checked = .{ .name = sda1.at(7), .holds = .exfat } });
    _ = d.on(.{ .mounted = true });
    try testing.expectEqual(@as(u32, 7), d.state.present.plug);
    var events: Drive.Afresh = undefined;
    // still plugging 7, or one not known: nothing
    try expectEvents(&.{}, d.afresh(&.{ sda.at(7), sda1.at(7) }, &events));
    try expectEvents(&.{}, d.afresh(&.{sda1}, &events));
    const told = d.afresh(&.{ sda1.at(9), sda.at(9) }, &events);
    try expectEvents(&.{ .{ .removed = sda1 }, .{ .added = sda1 }, .{ .added = sda } }, told);
    try testing.expectEqual(@as(u32, 9), told[1].added.plug);
    try expectEffects(&.{.detach}, d.on(told[0]));
}

test "events lost: a device refused and still there is asked once more" {
    var r: Drive = .{};
    _ = r.on(.{ .added = sda.at(7) });
    _ = r.on(.{ .checked = .{ .name = sda.at(7), .holds = null } });
    try testing.expectEqual(Refusal.unreadable, r.state.refused.why);
    var events: Drive.Afresh = undefined;
    const again = r.afresh(&.{sda.at(7)}, &events);
    try expectEvents(&.{.{ .added = sda }}, again);
    try expectEffects(&.{.{ .check = sda }}, r.on(again[0]));
    // with a partition beside it that was never heard of: that first, as it would have been
    var q: Drive = .{};
    _ = q.on(.{ .added = sda });
    _ = q.on(.{ .checked = .{ .name = sda, .holds = .other } });
    const more = q.afresh(&.{ sda, sda1 }, &events);
    try expectEvents(&.{ .{ .added = sda1 }, .{ .added = sda } }, more);
    try expectEffects(&.{.{ .check = sda1 }}, q.on(more[0]));
}

test "a first sector's answer for a device of the same name plugged before is not this one's" {
    var d: Drive = .{};
    _ = d.on(.{ .added = sda1.at(7) });
    // pulled and another plugged before the answer: the read of the first is still out
    _ = d.on(.{ .removed = sda1 });
    try expectEffects(&.{.{ .check = sda1 }}, d.on(.{ .added = sda1.at(9) }));
    try expectEffects(&.{}, d.on(.{ .checked = .{ .name = sda1.at(7), .holds = null } }));
    try testing.expectEqual(@as(u32, 9), d.state.checking.plug);
    try expectEffects(&.{.{ .mount = sda1 }}, d.on(.{ .checked = .{ .name = sda1.at(9), .holds = .exfat } }));
}

test "a stick pulled while its mount is made and another plugged: the other waits, and is asked once the mount is undone" {
    const sdb = Name.of("sdb").?;
    var d: Drive = .{};
    _ = d.on(.{ .added = sda1 });
    _ = d.on(.{ .checked = .{ .name = sda1, .holds = .exfat } });
    // another device beside a mount being made is not looked at
    _ = d.on(.{ .added = sda2 });
    try testing.expectEqual(@as(u8, 0), d.waiting_len);
    _ = d.on(.{ .removed = sda1 });
    _ = d.on(.{ .added = sdb });
    try testing.expectEqual(@as(u8, 1), d.waiting_len);
    // lost instead of heard, the same is told
    var c: Drive = .{};
    _ = c.on(.{ .added = sda1 });
    _ = c.on(.{ .checked = .{ .name = sda1, .holds = .exfat } });
    var events: Drive.Afresh = undefined;
    try expectEvents(&.{ .{ .removed = sda1 }, .{ .added = sdb } }, c.afresh(&.{sdb}, &events));
    // the mount was made all the same: undone, and then the other is asked
    try expectEffects(&.{.{ .unmount = .{ .gone = true } }}, d.on(.{ .mounted = true }));
    try expectEffects(&.{.{ .check = sdb }}, d.on(.{ .unmounted = true }));
    // or was not made
    _ = c.on(.{ .removed = sda1 });
    _ = c.on(.{ .added = sdb });
    try expectEffects(&.{.{ .check = sdb }}, c.on(.{ .mounted = false }));
}
