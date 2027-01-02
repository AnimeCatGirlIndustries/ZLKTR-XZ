//! The kernel's input devices that one thread reads on its ring: the touch screen's device
//! and the pointing devices, found, opened, read and closed. Its owner has the ring and
//! what the reports do; everything between the kernel and a report is here.
//!
//! The devices are found by one look at the kernel's input nodes at the start, and after it
//! by the kernel's word of each node it adds: no timer looks for one. A pointing device is a
//! node with relative X and Y, and as many as `config.control.input_devices` are open at
//! once. Its node is opened by the ring's worker and never in the owner's turn, since the
//! kernel's open of a USB input device sleeps 50 ms, and its descriptor is closed by it too
//! (`PointerDevice` says why).
//!
//! The owner gives it `words` words of its ring from a place of its own (`start`), asks it
//! to arm what is not out before each wait (`arm`), and hands it each completion of one of
//! those words (`completed`). What is found goes to the owner at once, in the order it was
//! read, through the calls of `to`, which has:
//!
//!   touched(report)            a report of the touch screen
//!   pointed(reports)           a read's reports of a pointing device
//!   came(device, others)       a device is open, with `others` of its kind open before it
//!   went(device, others)       a device has gone, with `others` of its kind still open
//!
//! Bounds: nothing is allocated and nothing waits. A completion is at most
//! `config.control.records_a_wake` reads of one device or of the kernel's events; a look is
//! at most 32 nodes, two small files read of each.
const std = @import("std");
const os = @import("os");
const config = @import("config");
const pointer_input = @import("pointer.zig");
const PointerDevice = @import("PointerDevice.zig");
const TouchDevice = @import("TouchDevice.zig");
const touch_input = @import("touch.zig");

const linux = std.os.linux;
const log = std.log.scoped(.controls);

const InputDevices = @This();

/// What a device is.
pub const Kind = enum { touch, pointer };

/// The words, from the first: the kernel's device events, the touch screen's device, each
/// pointing device's node by its slot: the polls. Then the open of a node and the close of a
/// descriptor, one of each at a time: they are no polls, so the stop waits for them
/// (`asidesOut`) and takes nothing back.
const events_word = 0;
const touch_word = 1;
const pointer_word = 2;
/// How many of the words are polls: the first of them.
pub const polls = pointer_word + config.control.input_devices;
const open_word = polls;
const close_word = polls + 1;
/// How many words of the ring these are.
pub const words = polls + 2;

/// A pointing device's slot: the device while one is open in it, the number of its node
/// (`eventN`), by which the kernel's word of a node is known to be of it, where the node's
/// open stands while the device is not open, and a descriptor of the slot's still to be
/// closed.
///
/// A slot is free when its device is not open, no open of its node is wanted or asked and
/// nothing of it is being closed. One that is not free is given to no other node. So the
/// completion of the open that is out finds the one slot that is `asked` as the asking
/// left it: the node's number is the one the open was asked with, and a descriptor is never
/// taken into a slot that was freed or given to another device meanwhile. The close's
/// completion finds its slot the same way.
pub const Slot = struct {
    device: PointerDevice = .{},
    node: u32 = 0,
    opening: Opening = .none,
    closing: Closing = .none,
    /// The kernel named the node again while the slot held it and had no open device: its
    /// open was out (`asked`), or the descriptor of the device that went was still to be
    /// closed. The kernel gives a node's number to the next device as soon as the one that
    /// had it has gone, whoever still holds its node open (drivers/input/evdev.c,
    /// `evdev_disconnect`, `input_free_minor`), so that word is the next device's, and no
    /// other word of it comes: the node is wanted again, once, when the open has given no
    /// device or the close is done.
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
        return slot.device.fd == null and slot.opening == .none and slot.closing == .none;
    }

    /// The slot has no device, no open and nothing to close: it is free, unless the kernel
    /// named its node again meanwhile, whose open is then wanted (`said_again`).
    fn left(slot: *Slot) void {
        if (!slot.said_again) return;
        slot.said_again = false;
        slot.opening = .wanted;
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
touch: TouchDevice = .{},
/// The pointing devices open, being opened or being closed, a slot each: as many at once as
/// there are slots.
slots: [config.control.input_devices]Slot = @splat(.{}),
/// A pointing device was refused for want of a slot, and it was said (`said`): said once
/// until a device that was open goes. Then, and when one is refused while a slot's
/// descriptor is still being closed, the nodes are to be looked at again (`look_owed`),
/// since the kernel says nothing more of the one refused: the next arming looks once no
/// descriptor is still to be closed.
refused: enum { none, said, look_owed } = .none,

/// Begin: the kernel's device events heard first, so that no input device that comes from
/// here on is missed, then one look at those that are there. `first` is the first of `words`
/// words of the owner's ring that are this value's.
pub fn start(self: *InputDevices, first: usize, to: anytype) !void {
    self.events = try os.uevent.open(null);
    self.first = first;
    self.seek(to);
    if (self.touch.fd == null) log.warn("no input device \"{s}\" opens: touches are not read until the kernel says it has come", .{config.touch.name});
}

/// The end, its polls taken back: everything open is closed, here, where a close may wait.
pub fn end(self: *InputDevices) void {
    for (&self.slots) |*slot| slot.end();
    self.touch.close();
    os.sys.close(self.events);
}

/// How many devices of a kind are open.
pub fn open(self: *const InputDevices, kind: Kind) u8 {
    if (kind == .touch) return @intFromBool(self.touch.fd != null);
    var n: u8 = 0;
    for (&self.slots) |*slot| n += @intFromBool(slot.device.fd != null);
    return n;
}

/// Whether a word of the ring is one of these.
pub fn has(self: *const InputDevices, word: u64) bool {
    return word >= self.first and word < self.first + words;
}

/// What is not out and has something to wait for, queued on the owner's ring: before each
/// wait.
pub fn arm(self: *InputDevices, io: *linux.IoUring, to: anytype) !void {
    // a device refused for want of a slot is looked for once the slot of one that went is
    // free, which is when its descriptor has been closed
    if (self.refused == .look_owed and !self.closing()) {
        self.refused = .none;
        self.seek(to);
    }
    try self.poll(io, events_word, self.events);
    if (self.touch.fd) |fd| try self.poll(io, touch_word, fd);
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
    if (!self.out[close_word]) for (&self.slots, pointer_word..) |*slot, word| {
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
    for (&self.slots, pointer_word..) |*slot, word| {
        if (slot.device.fd) |fd| try self.poll(io, word, fd);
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
        touch_word => self.readTouch(to),
        open_word => self.opened(cqe, to),
        close_word => self.closed(cqe),
        else => self.readPointer(&self.slots[word - pointer_word], to),
    }
}

/// Each pointing device whose buttons' levels are owed is read, with no word from the ring
/// that its node is readable. The levels are asked for by a read that leaves nothing queued
/// (`PointerDevice.read`), and a wake that spent its reads with the last of them emptying
/// the queue has no such read to come before the device's next event: a button let go in
/// the loss would stay held until then. At the owner's tick.
pub fn readOwed(self: *InputDevices, to: anytype) void {
    for (&self.slots) |*slot| {
        if (slot.device.levels_owed) self.readPointer(slot, to);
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
    return switch (word - self.first) {
        events_word => "the kernel's device events",
        touch_word => "the touch screen's device",
        else => "a pointing device's node",
    };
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
            if (self.out[open_word]) log.warn("the open of a pointing device (event{d}) did not end within {d} ms of the stop: a descriptor it gives is left open", .{ slot.node, within_ms });
        }
        if (slot.closing == .asked) {
            slot.closing = .none;
            if (self.out[close_word]) log.warn("the close of a pointing device (event{d}) did not end within {d} ms of the stop: its descriptor may be left open", .{ slot.node, within_ms });
        }
    }
}

/// One look at the kernel's input nodes: the touch screen's device, by its name, when it
/// is not open; and every node that is a pointing device, whose open is wanted. At the
/// start, after the kernel has said it lost a device's event, and after a pointing device
/// went while one was refused for want of its slot.
fn seek(self: *InputDevices, to: anytype) void {
    self.seekTouch(to);
    for (0..os.input.looked_through) |n| {
        if (os.input.isPointer(os.input.relativeAxes(@intCast(n)))) self.want(@intCast(n), to);
    }
}

/// The touch screen's device opened when it is not open and there is one of its name.
fn seekTouch(self: *InputDevices, to: anytype) void {
    if (self.touch.fd != null or !self.touch.open()) return;
    log.info("the touch screen's device is open", .{});
    to.came(.touch, 0);
}

/// The kernel's device events, to a count a wake: an input node added may be the touch
/// screen's, looked for by its name while it is not open, and its open is wanted when it is
/// a pointing device. An event of anything else is passed over. Events the kernel dropped
/// may have been an input node's: every node is looked at.
fn readEvents(self: *InputDevices, to: anytype) void {
    var buf: [os.uevent.max_message]u8 = undefined;
    var taken: u32 = 0;
    while (taken < config.control.records_a_wake) : (taken += 1) {
        switch (os.uevent.next(self.events, &buf)) {
            .event => |event| {
                if (event.action != .add or !std.mem.eql(u8, event.subsystem, "input")) continue;
                const n = os.input.nodeNumber(event.devname) orelse continue;
                self.seekTouch(to);
                if (os.input.isPointer(os.input.relativeAxes(n))) self.want(n, to);
            },
            .none => break,
            .lost => self.seek(to),
        }
    }
}

/// The touch screen's reports, to a count of reads a wake.
fn readTouch(self: *InputDevices, to: anytype) void {
    var taken: u32 = 0;
    while (taken < config.control.records_a_wake) : (taken += 1) {
        var reports: [TouchDevice.events_a_read]touch_input.Report = undefined;
        switch (self.touch.read(&reports)) {
            .reports => |got| for (got) |report| to.touched(report),
            .nothing => break,
            .gone => {
                log.warn("the touch screen's device has gone: it is opened again when the kernel says it has come", .{});
                to.went(.touch, 0);
                break;
            },
        }
    }
}

/// The kernel has said that node `n` (`eventN`) is a pointing device that is there: a free
/// slot is given it and its open wanted. Nothing is opened here: the open is asked of the
/// ring, one at a time (`arm`), and its completion is `opened`. A node that is open, or
/// whose open is wanted, is this node found twice and is left. A slot that holds the number
/// with its open out or a descriptor to be closed keeps the word (`Slot.said_again`). With
/// every slot taken the node is refused, which is said once until a device that was open
/// goes.
fn want(self: *InputDevices, n: u32, to: anytype) void {
    var free: ?*Slot = null;
    for (&self.slots) |*slot| {
        if (slot.node == n and !slot.free()) {
            // the kernel gives a number again once the device that had it has gone: what is
            // left of an open one is read, which finds it gone. One that stays open is this
            // node, found twice
            if (slot.device.fd != null) self.readPointer(slot, to);
            if (slot.device.fd == null and slot.opening != .wanted) slot.said_again = true;
            return;
        }
        if (free == null and slot.free()) free = slot;
    }
    const slot = free orelse {
        if (self.refused == .none) log.warn("a pointing device (event{d}) is not opened: {d} are open, being opened or being closed, the most at once", .{ n, self.slots.len });
        // refused with a slot's descriptor still being closed, a slot is about to be free:
        // the look for the one refused is owed already, and is not taken back
        self.refused = if (self.refused == .look_owed or self.closing()) .look_owed else .said;
        return;
    };
    slot.node = n;
    slot.opening = .wanted;
}

/// The completion of the open that was out, for the slot it was asked for: the one slot
/// that is `asked`. A descriptor is taken by the slot's device (`PointerDevice.adopt`): the
/// node is open, which is said and told the owner, and the next arming polls it. A button
/// held at the open is not told.
///
/// An open the kernel refuses is said with its error, and the slot is free. A descriptor
/// that will not be taken is said, and is closed as a device's that went is
/// (`Slot.Closing`): the slot is free when that is done. Nothing tries the node again by a
/// timer: it is wanted again only at the kernel's word that a device has come, which is an
/// event of the node added, or a look at the nodes (`seek`). A word that came while the open
/// was out is that word already, and the node is wanted again, once, as soon as the slot has
/// nothing left of the open (`Slot.left`).
fn opened(self: *InputDevices, cqe: linux.io_uring_cqe, to: anytype) void {
    const slot = for (&self.slots) |*slot| {
        if (slot.opening == .asked) break slot;
    } else unreachable;
    slot.opening = .none;
    if (cqe.res < 0) {
        log.warn("a pointing device (event{d}) does not open ({t}): it is opened when the kernel says the device has come", .{ slot.node, cqe.err() });
        slot.left();
        return;
    }
    const others = self.open(.pointer);
    if (slot.device.adopt(cqe.res)) {
        slot.said_again = false;
        log.info("a pointing device is open (event{d})", .{slot.node});
        to.came(.pointer, others);
        return;
    }
    log.warn("a pointing device (event{d}) opens and will not take the clock or say its buttons' levels: it is opened when the kernel says the device has come", .{slot.node});
    slot.closing = .{ .wanted = cqe.res };
}

/// The completion of the close that was out, for the slot it was asked for: the slot has
/// nothing left in it. A close the kernel refuses is said; its descriptor is the kernel's to
/// have closed or not, and is not tried again.
fn closed(self: *InputDevices, cqe: linux.io_uring_cqe) void {
    const slot = for (&self.slots) |*slot| {
        if (slot.closing == .asked) break slot;
    } else unreachable;
    slot.closing = .none;
    if (cqe.res < 0) log.warn("a pointing device's descriptor (event{d}) does not close ({t})", .{ slot.node, cqe.err() });
    slot.left();
}

/// Whether a slot has a descriptor still to be closed.
fn closing(self: *const InputDevices) bool {
    for (&self.slots) |*slot| {
        if (slot.closing != .none) return true;
    }
    return false;
}

/// A pointing device's reports, to a count of reads a wake, each read's given the owner. One
/// that has gone is told after them. Only an open device is read, so only one the owner was
/// told of goes. Its descriptor is the slot's to have closed (`Slot.Closing`), and the slot
/// is free when that is done: when a device was refused for want of a slot the nodes are
/// looked at again then.
fn readPointer(self: *InputDevices, slot: *Slot, to: anytype) void {
    if (slot.device.fd == null) return;
    var taken: u32 = 0;
    while (taken < config.control.records_a_wake) : (taken += 1) {
        var reports: [PointerDevice.reports_a_read]pointer_input.Report = undefined;
        switch (slot.device.read(&reports)) {
            .reports => |got| to.pointed(got),
            .nothing => break,
            .gone => |gone| {
                to.pointed(gone.reports);
                slot.closing = .{ .wanted = gone.fd };
                log.info("a pointing device has gone (event{d})", .{slot.node});
                if (self.refused == .said) self.refused = .look_owed;
                to.went(.pointer, self.open(.pointer));
                break;
            },
        }
    }
}
