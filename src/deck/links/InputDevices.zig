//! The kernel's input devices that one thread reads on its ring: the touch screen's device,
//! the pointing devices and the keyboards, found, opened, read and closed. Its owner has the
//! ring and what the reports do; everything between the kernel and a report is here.
//!
//! The devices are found by one look at the kernel's input nodes at the start, and after it by
//! the kernel's word of each node it adds: no timer looks for one. What a node is (`kindsOf`):
//! the touch screen's device by its name, a pointing device by its relative X and Y, a
//! keyboard by its keys. A node can be a pointing device and a keyboard both, and is then
//! opened as each: an input device takes any number of readers. Every node is opened by the
//! ring's worker and never in the owner's turn, since the kernel's open of a USB input device
//! sleeps 50 ms, and its descriptor is closed by it too (`event_node.zig` says why). The touch
//! screen has a slot of its own, and `config.control.input_devices` others are open at once.
//!
//! The owner gives it `words` words of its ring from a place of its own (`start`), asks it
//! to arm what is not out before each wait (`arm`), and hands it each completion of one of
//! those words (`completed`). What is found goes to the owner at once, in the order it was
//! read, through the calls of `to`, which has:
//!
//!   touched(reports)         a read's reports of the touch screen
//!   pointed(reports)         a read's reports of a pointing device
//!   keyed(reports)           a read's reports of a keyboard
//!   came(kind, others)       a device is open, with `others` of its kind open before it
//!   went(kind, others)       a device has gone, with `others` of its kind still open
//!
//! Bounds: nothing is allocated and nothing waits. A completion is at most
//! `config.control.records_a_wake` reads of one device or of the kernel's events; a look is
//! at most 32 nodes, three small files read of each.
const std = @import("std");
const os = @import("os");
const config = @import("config");
const event_node = @import("event_node.zig");
const keyboard = @import("keyboard.zig");
const pointer = @import("pointer.zig");
const touch = @import("touch.zig");

const linux = std.os.linux;
const log = std.log.scoped(.controls);

const InputDevices = @This();

/// What a device is.
pub const Kind = enum {
    touch,
    pointer,
    keyboard,

    /// As the log names one.
    fn text(kind: Kind) []const u8 {
        return switch (kind) {
            .touch => "the touch screen's device",
            .pointer => "a pointing device",
            .keyboard => "a keyboard",
        };
    }
};

/// A device by its kind, open or not.
const Device = union(Kind) {
    touch: event_node.Device(touch),
    pointer: event_node.Device(pointer),
    keyboard: event_node.Device(keyboard),

    fn of(kind: Kind) Device {
        return switch (kind) {
            inline else => |k| @unionInit(Device, @tagName(k), .{}),
        };
    }

    pub fn fd(device: *const Device) ?i32 {
        return switch (device.*) {
            inline else => |*d| d.fd,
        };
    }

    pub fn levelsOwed(device: *const Device) bool {
        return switch (device.*) {
            inline else => |*d| d.levels_owed,
        };
    }

    fn adopt(device: *Device, descriptor: i32) bool {
        return switch (device.*) {
            inline else => |*d| d.adopt(descriptor),
        };
    }

    fn close(device: *Device) void {
        switch (device.*) {
            inline else => |*d| d.close(),
        }
    }

    /// One read, its reports given the owner: whether the next may find more, nothing waits,
    /// or the device has gone, with the descriptor it gave up.
    fn read(device: *Device, to: anytype) union(enum) { more, nothing, gone: i32 } {
        switch (device.*) {
            inline else => |*d, kind| {
                var reports: [@TypeOf(d.*).reports_a_read]@TypeOf(d.*).Report = undefined;
                const got, const gone = switch (d.read(&reports)) {
                    .reports => |got| .{ got, null },
                    .nothing => return .nothing,
                    .gone => |gone| .{ gone.reports, gone.fd },
                };
                if (got.len != 0) switch (kind) {
                    .touch => to.touched(got),
                    .pointer => to.pointed(got),
                    .keyboard => to.keyed(got),
                };
                return if (gone) |descriptor| .{ .gone = descriptor } else .more;
            },
        }
    }
};

/// The slots: the touch screen's, then the others'.
const slots_count = 1 + config.control.input_devices;
/// The words, from the first: the kernel's device events, then each slot's node: the polls.
/// Then the open of a node and the close of a descriptor, one of each at a time: they are no
/// polls, so the stop waits for them (`asidesOut`) and takes nothing back.
const events_word = 0;
const slots_word = 1;
/// How many of the words are polls: the first of them.
pub const polls = slots_word + slots_count;
const open_word = polls;
const close_word = polls + 1;
/// How many words of the ring these are.
pub const words = polls + 2;

/// A device's slot: the device while one is open in it, the number of its node (`eventN`), by
/// which the kernel's word of a node is known to be of it and which a slot of another kind can
/// have too, where the node's open stands while the device is not open, and a descriptor of
/// the slot's still to be closed.
///
/// A slot is free when its device is not open, no open of its node is wanted or asked and
/// nothing of it is being closed. One that is not free is given to no other node. So the
/// completion of the open that is out finds the one slot that is `asked` as the asking
/// left it: the node's number is the one the open was asked with, and a descriptor is never
/// taken into a slot that was freed or given to another device meanwhile. The close's
/// completion finds its slot the same way.
pub const Slot = struct {
    device: Device = .{ .pointer = .{} },
    node: u32 = 0,
    opening: Opening = .none,
    closing: Closing = .none,
    /// The kernel named the node again while the slot held it and had no open device: its
    /// open was out (`asked`), or the descriptor of the device that went was still to be
    /// closed. The kernel gives a node's number to the next device as soon as the one that
    /// had it has gone, whoever still holds its node open (drivers/input/evdev.c,
    /// `evdev_disconnect`, `input_free_minor`), so that word is the next device's, which may
    /// be of another kind, and no other word of it comes: the node is looked at again, once,
    /// when the open has given no device or the close is done (`left`).
    said_again: bool = false,
    /// The node's path as its open is asked with it, which the kernel reads when the request
    /// is handed over: written at the asking, and as it is until then.
    path: [os.input.node_path_max]u8 = undefined,

    const Opening = enum {
        /// No open is wanted: the device is open, or the slot is free.
        none,
        /// The node is to be opened: its open is asked of the ring when no other is out.
        wanted,
        /// Its open is on the ring: the completion is this slot's.
        asked,
    };

    const Closing = union(enum) {
        /// Nothing of the slot's is to be closed.
        none,
        /// A descriptor that a device that went gave up, or that would not be taken as a
        /// device: its close is asked of the ring once the slot's poll has answered and no
        /// other close is out.
        wanted: i32,
        /// Its close is on the ring: the completion is this slot's.
        asked,
    };

    fn free(slot: *const Slot) bool {
        return slot.device.fd() == null and slot.opening == .none and slot.closing == .none;
    }

    /// What the slot's device is, as the log names it.
    fn text(slot: *const Slot) []const u8 {
        return std.meta.activeTag(slot.device).text();
    }

    /// At the owner's end, its polls taken back: the device closed, and a descriptor whose
    /// close was never asked. Here the close may wait.
    fn end(slot: *Slot) void {
        slot.device.close();
        switch (slot.closing) {
            .wanted => |fd| os.sys.close(fd),
            .none, .asked => {},
        }
        slot.closing = .none;
    }
};

/// The kernel's device events' socket, while the owner runs.
events: i32 = -1,
/// The first of the ring's words that are these.
first: usize = 0,
/// Which of the words are out.
out: [words]bool = @splat(false),
/// The devices open, being opened or being closed, a slot each: the touch screen's first, and
/// as many others at once as there are slots.
slots: [slots_count]Slot = @splat(.{}),
/// A device was refused for want of a slot, and it was said: once until a slot is free again.
/// The nodes are then looked at again, since the kernel says nothing more of the one refused.
refused: bool = false,
/// The nodes whose open gave no device, passed over by a look until the kernel's word of the
/// node comes again: without it a look that a failed open's slot asks for would ask for the
/// same open, for ever.
failed: std.bit_set.Static(os.input.looked_through) = .empty,

/// Begin: the kernel's device events heard first, so that no input device that comes from
/// here on is missed, then one look at those that are there. `first` is the first of `words`
/// words of the owner's ring that are this value's.
pub fn start(self: *InputDevices, first: usize) !void {
    self.events = try os.uevent.open(null);
    self.first = first;
    self.seek();
    if (slotsOf(self, .touch)[0].free()) log.warn("no input device is named \"{s}\": touches are not read until the kernel says it has come", .{config.touch.name});
}

/// The end, its polls taken back: everything open is closed, here, where a close may wait.
pub fn end(self: *InputDevices) void {
    for (&self.slots) |*slot| slot.end();
    os.sys.close(self.events);
}

/// How many devices of a kind are open.
pub fn open(self: *const InputDevices, kind: Kind) u8 {
    var n: u8 = 0;
    for (&self.slots) |*slot| n += @intFromBool(slot.device == kind and slot.device.fd() != null);
    return n;
}

/// The slots a device of this kind may have: the touch screen's own, or the others'.
fn slotsOf(self: *InputDevices, kind: Kind) []Slot {
    return if (kind == .touch) self.slots[0..1] else self.slots[1..];
}

/// Whether a word of the ring is one of these.
pub fn has(self: *const InputDevices, word: u64) bool {
    return word >= self.first and word < self.first + words;
}

/// What is not out and has something to wait for, queued on the owner's ring: before each
/// wait.
pub fn arm(self: *InputDevices, io: *linux.IoUring) !void {
    try self.poll(io, events_word, self.events);
    // one open is out at a time, so its completion is of the one slot asked
    if (!self.out[open_word]) for (&self.slots) |*slot| {
        if (slot.opening != .wanted) continue;
        try os.uring.openAside(io, self.first + open_word, os.input.nodePath(&slot.path, slot.node), os.input.open_flags);
        slot.opening = .asked;
        self.out[open_word] = true;
        break;
    };
    // a descriptor is closed once the slot's poll has answered, so that the close and not
    // the poll's answer is the last to let the node go. One at a time
    if (!self.out[close_word]) for (&self.slots, slots_word..) |*slot, word| {
        if (self.out[word]) continue;
        const fd = switch (slot.closing) {
            .wanted => |fd| fd,
            .none, .asked => continue,
        };
        try os.uring.closeAside(io, self.first + close_word, fd);
        slot.closing = .asked;
        self.out[close_word] = true;
        break;
    };
    for (&self.slots, slots_word..) |*slot, word| {
        if (slot.device.fd()) |fd| try self.poll(io, word, fd);
    }
}

fn poll(self: *InputDevices, io: *linux.IoUring, word: usize, fd: i32) !void {
    if (self.out[word]) return;
    _ = try io.poll_add(self.first + word, fd, linux.POLL.IN);
    self.out[word] = true;
}

/// The completion of one of these words: what it says is read, and given the owner.
pub fn completed(self: *InputDevices, cqe: linux.io_uring_cqe, to: anytype) void {
    const word: usize = @intCast(cqe.user_data - self.first);
    self.out[word] = false;
    switch (word) {
        events_word => self.readEvents(to),
        open_word => self.opened(cqe, to),
        close_word => self.closed(cqe),
        else => self.readSlot(&self.slots[word - slots_word], to),
    }
}

/// Each device whose levels are owed is read, with no word from the ring
/// that its node is readable. The levels are asked for by a read that leaves nothing queued
/// (`event_node.Device.read`), and a wake that spent its reads with the last of them emptying
/// the queue has no such read to come before the device's next event: a button let go in
/// the loss would stay held until then. At the owner's tick.
pub fn readOwed(self: *InputDevices, to: anytype) void {
    for (&self.slots) |*slot| {
        if (slot.device.levelsOwed()) self.readSlot(slot, to);
    }
}

/// The polls that are out, written to `to` as the ring's words: for the owner to take back
/// at its stop.
pub fn pollsOut(self: *const InputDevices, to: *[polls]u64) []u64 {
    var n: usize = 0;
    for (self.out[0..polls], self.first..) |is, word| if (is) {
        to[n] = word;
        n += 1;
    };
    return to[0..n];
}

/// What one of the polls waits on, for the log.
pub fn pollName(self: *const InputDevices, word: u64) []const u8 {
    const at = word - self.first;
    if (at == events_word) return "the kernel's device events";
    return self.slots[@intCast(at - slots_word)].text();
}

/// Whether an open or a close is still out, which the owner's stop waits for: no descriptor
/// is then left that nobody closes.
pub fn asidesOut(self: *const InputDevices) bool {
    return self.out[open_word] or self.out[close_word];
}

/// A completion that comes while the owner's stop waits for `asidesOut`: a descriptor an
/// open gives is closed, and nothing is read. A poll that answers is out no longer, and has
/// nothing to be taken back.
pub fn completedAtStop(self: *InputDevices, cqe: linux.io_uring_cqe) void {
    const word: usize = @intCast(cqe.user_data - self.first);
    self.out[word] = false;
    if (word == open_word and cqe.res >= 0) os.sys.close(cqe.res);
}

/// The stop's wait for the open and the close is over, `within_ms` at the most: one that has
/// not come is said. A descriptor such an open gives after, or such a close has not closed,
/// stays open until the process ends.
pub fn asidesOver(self: *InputDevices, within_ms: u64) void {
    for (&self.slots) |*slot| {
        if (slot.opening == .asked) {
            slot.opening = .none;
            if (self.out[open_word]) log.warn("the open of {s} (event{d}) did not end within {d} ms of the stop: a descriptor it gives is left open", .{ slot.text(), slot.node, within_ms });
        }
        if (slot.closing == .asked) {
            slot.closing = .none;
            if (self.out[close_word]) log.warn("the close of {s} (event{d}) did not end within {d} ms of the stop: its descriptor may be left open", .{ slot.text(), slot.node, within_ms });
        }
    }
}

/// One look at the kernel's input nodes: every node that is a device read here is wanted, but
/// for one whose open gave no device since the kernel's last word of it. At the start, and
/// when a slot is free again after a device was refused for want of one. It is no word of the
/// kernel's.
fn seek(self: *InputDevices) void {
    for (0..os.input.looked_through) |n| {
        if (!self.failed.isSet(n)) self.found(@intCast(n));
    }
}

const Kinds = std.EnumSet(Kind);

/// What node `n` (`eventN`) is, by the kernel's word of its device: nothing when it is no
/// device read here, or is not there.
fn kindsOf(n: u32) Kinds {
    return kindsBy(os.input.isNamed(n, config.touch.name), os.input.isPointer(os.input.relativeAxes(n)), keyboard.isKeyboard(&os.input.keysOf(n)));
}

/// What a device is by what was read of it. The one with the touch screen's name is that and
/// nothing else.
fn kindsBy(touches: bool, points: bool, types: bool) Kinds {
    return .init(.{ .touch = touches, .pointer = points and !touches, .keyboard = types and !touches });
}

fn found(self: *InputDevices, n: u32) void {
    var kinds = kindsOf(n).iterator();
    while (kinds.next()) |kind| self.want(kind, n);
}

/// The kernel's word that node `n` (`eventN`) was added, or may have been. The number can be
/// another device's now: the kernel gives one again once the device that had it has gone. So
/// what is left of a device open by that number is read, which finds it gone, and a slot that
/// has the number with its open out or a descriptor to be closed keeps the word
/// (`Slot.said_again`), whatever its kind. One whose open is still to be asked finds out as it
/// is open (`opened`).
fn named(self: *InputDevices, n: u32, to: anytype) void {
    if (n < self.failed.capacity()) self.failed.unset(n);
    for (&self.slots) |*slot| {
        if (slot.node != n or slot.free()) continue;
        self.readSlot(slot, to);
        if (slot.device.fd() == null and slot.opening != .wanted) slot.said_again = true;
    }
    self.found(n);
}

/// The kernel's device events, to a count a wake: a node added is wanted when it is a device
/// read here. An event of anything else is passed over. Events the kernel dropped may have
/// been any input node's: each is taken as named.
fn readEvents(self: *InputDevices, to: anytype) void {
    var buf: [os.uevent.max_message]u8 = undefined;
    var taken: u32 = 0;
    while (taken < config.control.records_a_wake) : (taken += 1) {
        switch (os.uevent.next(self.events, &buf)) {
            .event => |event| {
                if (event.action != .add or !std.mem.eql(u8, event.subsystem, "input")) continue;
                const n = os.input.nodeNumber(event.devname) orelse continue;
                self.named(n, to);
            },
            .none => break,
            .lost => for (0..os.input.looked_through) |n| self.named(@intCast(n), to),
        }
    }
}

/// Node `n` (`eventN`) is a device of this kind that is there: a free slot of its kind's is
/// given it and its open wanted, unless a slot has it as this kind already. Nothing is opened
/// here: the open is asked of the ring, one at a time (`arm`), and its completion is
/// `opened`. With every slot of the kind's taken the node is refused, which is said once until
/// a slot is free again.
fn want(self: *InputDevices, kind: Kind, n: u32) void {
    for (&self.slots) |*slot| {
        if (slot.node == n and !slot.free() and slot.device == kind) return;
    }
    const slot = for (self.slotsOf(kind)) |*slot| {
        if (slot.free()) break slot;
    } else {
        if (!self.refused) log.warn("{s} (event{d}) is not opened: {d} are open, being opened or being closed, the most at once", .{ kind.text(), n, self.slotsOf(kind).len });
        self.refused = true;
        return;
    };
    slot.device = .of(kind);
    slot.node = n;
    slot.opening = .wanted;
}

/// The completion of the open that was out, for the slot it was asked for: the one slot
/// that is `asked`. A descriptor is taken by the slot's device (`event_node.Device.adopt`):
/// the node is open, which is said and told the owner, and the next arming polls it. A
/// button or a finger held at the open is not told.
///
/// An open the kernel refuses is said with its error, and the slot is free. A descriptor
/// that will not be taken is said, and is closed as a device's that went is
/// (`Slot.Closing`): the slot is free when that is done. So is one whose node is no longer a
/// device of the slot's kind, looked at once it is open: the kernel makes a node before it
/// says so (drivers/base/core.c, `device_add`), so the open can be of a device that has the
/// number since and whose word has not been read yet. That word finds it its own slot.
///
/// Nothing tries a node again by a timer: it is wanted again only at the kernel's word that a
/// device has come (`named`). A word that came while the open was out is that word already,
/// and the node is looked at again, once, as soon as the slot has nothing left of the open
/// (`left`).
fn opened(self: *InputDevices, cqe: linux.io_uring_cqe, to: anytype) void {
    const slot = for (&self.slots) |*slot| {
        if (slot.opening == .asked) break slot;
    } else unreachable;
    slot.opening = .none;
    if (cqe.res < 0) {
        log.warn("{s} (event{d}) does not open ({t}): it is opened when the kernel says the device has come", .{ slot.text(), slot.node, cqe.err() });
        self.fail(slot);
        return self.left(slot);
    }
    const kind = std.meta.activeTag(slot.device);
    const others = self.open(kind);
    if (!kindsOf(slot.node).contains(kind)) {
        log.info("event{d} is {s} no longer: it is closed", .{ slot.node, slot.text() });
        slot.closing = .{ .wanted = cqe.res };
    } else if (slot.device.adopt(cqe.res)) {
        slot.said_again = false;
        log.info("{s} is open (event{d})", .{ slot.text(), slot.node });
        to.came(kind, others);
    } else {
        log.warn("{s} (event{d}) opens and will not take the clock or say its levels: it is opened when the kernel says the device has come", .{ slot.text(), slot.node });
        self.fail(slot);
        slot.closing = .{ .wanted = cqe.res };
    }
}

/// The open of a slot's node gave no device. A word of the node that came while the open was
/// out is a later one, which stands.
fn fail(self: *InputDevices, slot: *const Slot) void {
    if (slot.node < self.failed.capacity() and !slot.said_again) self.failed.set(slot.node);
}

/// The completion of the close that was out, for the slot it was asked for: the slot has
/// nothing left in it. A close the kernel refuses is said; its descriptor is the kernel's to
/// have closed or not, and is not tried again.
fn closed(self: *InputDevices, cqe: linux.io_uring_cqe) void {
    const slot = for (&self.slots) |*slot| {
        if (slot.closing == .asked) break slot;
    } else unreachable;
    slot.closing = .none;
    if (cqe.res < 0) log.warn("the descriptor of {s} (event{d}) does not close ({t})", .{ slot.text(), slot.node, cqe.err() });
    self.left(slot);
}

/// A slot has no device, no open and nothing to close: it is free. When the kernel named its
/// node again meanwhile (`Slot.said_again`) the node is looked at again, and when a device was
/// refused for want of a slot, every node.
fn left(self: *InputDevices, slot: *Slot) void {
    if (slot.said_again) {
        slot.said_again = false;
        self.found(slot.node);
    }
    if (self.refused) {
        self.refused = false;
        self.seek();
    }
}

/// A device's reports, to a count of reads a wake, each read's given the owner. One that has
/// gone is told after them. Only an open device is read, so only one the owner was told of
/// goes. Its descriptor is the slot's to have closed (`Slot.Closing`), and the slot is free
/// when that is done (`left`).
fn readSlot(self: *InputDevices, slot: *Slot, to: anytype) void {
    if (slot.device.fd() == null) return;
    for (0..config.control.records_a_wake) |_| switch (slot.device.read(to)) {
        .more => {},
        .nothing => return,
        .gone => |descriptor| {
            slot.closing = .{ .wanted = descriptor };
            log.info("{s} has gone (event{d})", .{ slot.text(), slot.node });
            const kind = std.meta.activeTag(slot.device);
            return to.went(kind, self.open(kind));
        },
    };
}

const testing = std.testing;

/// An owner that is told nothing: the devices here are never open.
const Nobody = struct {
    fn touched(_: Nobody, _: []const touch.Report) void {}
    fn pointed(_: Nobody, _: []const pointer.Report) void {}
    fn keyed(_: Nobody, _: []const keyboard.Report) void {}
    fn came(_: Nobody, _: Kind, _: u8) void {}
    fn went(_: Nobody, _: Kind, _: u8) void {}
};

test "the named device is the touch screen's alone; a node with a pointer's axes and a keyboard's keys is both, and one with neither none" {
    try testing.expectEqual(Kinds.initOne(.touch), kindsBy(true, true, true));
    try testing.expectEqual(Kinds.initMany(&.{ .pointer, .keyboard }), kindsBy(false, true, true));
    try testing.expectEqual(Kinds.initOne(.keyboard), kindsBy(false, false, true));
    try testing.expectEqual(Kinds.initOne(.pointer), kindsBy(false, true, false));
    try testing.expectEqual(Kinds.empty, kindsBy(false, false, false));
}

test "the touch screen has its own slot, the pointers' slots taken or not, and no pointer has it; one more of either is refused" {
    var devices: InputDevices = .{};
    for (1..slots_count + 1) |n| {
        try testing.expect(!devices.refused);
        devices.want(.pointer, @intCast(n));
    }
    try testing.expect(devices.refused);
    try testing.expect(devices.slots[0].free());
    for (devices.slots[1..], 1..) |*slot, n| try testing.expectEqual(@as(u32, @intCast(n)), slot.node);
    devices.refused = false;
    devices.want(.touch, 0);
    try testing.expect(!devices.refused and devices.slots[0].device == .touch and devices.slots[0].opening == .wanted);
    devices.want(.touch, 20);
    try testing.expect(devices.refused and devices.slots[0].node == 0);
    // nor is a second touch screen given a pointer's slot that is free
    devices = .{};
    for ([_]u32{ 0, 20 }) |n| devices.want(.touch, n);
    try testing.expect(devices.refused);
    for (devices.slots[1..]) |*slot| try testing.expect(slot.free());
}

test "a node found again has one slot of its kind, and as another kind a slot of that kind beside; named by the kernel with its open out or its descriptor to be closed, the word is kept, and its failed open is forgotten" {
    for ([_]Slot{ .{ .opening = .wanted }, .{ .opening = .asked }, .{ .closing = .asked }, .{ .closing = .{ .wanted = 9 } } }) |as| {
        var devices: InputDevices = .{};
        devices.slots[1] = as;
        devices.slots[1].node = 5;
        // found by a look, which is no word of the kernel's
        devices.want(.pointer, 5);
        try testing.expect(!devices.slots[1].said_again);
        for (devices.slots[2..]) |*slot| try testing.expect(slot.free());
        devices.want(.touch, 5);
        try testing.expect(!devices.slots[1].said_again);
        // and by its word
        devices.failed.set(5);
        devices.named(5, Nobody{});
        try testing.expect(!devices.failed.isSet(5));
        try testing.expectEqual(as.opening != .wanted, devices.slots[1].said_again);
        try testing.expect(devices.slots[0].opening == .wanted and devices.slots[0].node == 5);
    }
}
