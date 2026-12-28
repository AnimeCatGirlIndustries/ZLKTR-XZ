//! A frame's path over the kernel's real drivers, on the emulator's machine: the graphics
//! cores' card and its 3D core, a buffer of the display's card taken by the graphics
//! cores', a command stream submitted for a fence, a flip that carries the fence, and the
//! flip's event.
//!
//! What is shown is that the path holds together: each call is taken, the fence is one the
//! display's driver waits on, a flip is not shown before its drawing is done, and one whose
//! drawing is done is shown at the next refresh, by the kernel's own count of them. Nothing
//! is drawn: the stream is the resolve of a target nothing drew into. What the picture holds, and that
//! every refresh shows a new frame, are not shown here: the first needs a drawing and the
//! runner to look at it, the second is the unit's to show, since the graphics cores of the
//! emulator's machine work on the host's clock.
const std = @import("std");
const os = @import("os");
const deck = @import("deck");

const linux = std.os.linux;
const testing = std.testing;
const xz = deck.display.xdj_xz;
const Card = xz.kms.Card;
const Gpu = xz.etnaviv.Gpu;
const Stream = xz.vivante.Stream;

/// The card's next flip shown, waited for; false when none came in `ms`.
fn shown(card: *Card, ms: i32) !bool {
    var fds = [1]linux.pollfd{.{ .fd = card.fd, .events = linux.POLL.IN, .revents = 0 }};
    const until = os.sys.monotonicNs() + @as(u64, @intCast(ms)) * std.time.ns_per_ms;
    while (os.sys.monotonicNs() < until) {
        if (os.sys.failed(linux.poll(&fds, 1, ms))) continue;
        if (fds[0].revents & linux.POLL.IN != 0 and try card.events()) return true;
    }
    return false;
}

/// SYNC_IOC_FILE_INFO's argument, and what it gives of each fence (linux/sync_file.h).
const FileInfo = extern struct { name: [32]u8, status: i32, flags: u32, num_fences: u32, pad: u32, fences: u64 };
const FenceInfo = extern struct { obj_name: [32]u8, driver_name: [32]u8, status: i32, flags: u32, timestamp_ns: u64 };
const ioc_file_info = os.ioctl.number(.read_write, '>', 4, @sizeOf(FileInfo));

/// When the drawing of the one fence behind `fence` was done, on the monotonic clock.
fn doneNs(fence: i32) !u64 {
    var one = std.mem.zeroes(FenceInfo);
    var info = std.mem.zeroes(FileInfo);
    info.num_fences = 1;
    info.fences = @intFromPtr(&one);
    try testing.expectEqual(linux.E.SUCCESS, os.sys.ioctl(fence, ioc_file_info, @intFromPtr(&info)));
    try testing.expectEqual(@as(u32, 1), info.num_fences);
    try testing.expectEqual(@as(i32, 1), one.status);
    return one.timestamp_ns;
}

/// DRM_IOCTL_CRTC_GET_SEQUENCE's argument (drm/drm.h): the count of refreshes, which a flip's
/// event carries too, and when the last was.
const Sequence = extern struct { crtc_id: u32, active: u32, sequence: u64, sequence_ns: i64 };

/// The display's count of refreshes now.
fn refreshes(card: *const Card) !u32 {
    var now = std.mem.zeroes(Sequence);
    now.crtc_id = card.crtc_id;
    try testing.expectEqual(linux.E.SUCCESS, os.sys.ioctl(card.fd, os.ioctl.number(.read_write, 'd', 0x3b, @sizeOf(Sequence)), @intFromPtr(&now)));
    try testing.expect(now.active != 0);
    return @truncate(now.sequence);
}

test "the graphics cores' card is found by its driver's name, with a core that has the 3D pipe" {
    var gpu = try Gpu.open();
    defer gpu.close();
}

test "a frame's path: a stream submitted gives a fence, a flip carrying it is shown once the drawing is done, and one asked for with the drawing done at the next refresh" {
    var card = try Card.open();
    defer card.close();
    var gpu = try Gpu.open();
    defer gpu.close();

    const w = card.mode.hdisplay;
    const h = card.mode.vdisplay;
    // the drawn target is the graphics cores' own buffer; the three the panel scans out
    // are the display's, taken by the graphics cores' card
    const target: Stream.Target = .{ .index = 0, .width = w, .height = h };
    var handles: [1 + Card.buffer_count]u32 = undefined;
    handles[0] = try gpu.newBuffer(target.bytes());
    for (card.buffers, handles[1..]) |b, *handle| {
        const exported = xz.drm.exportBuffer(card.fd, b.handle) orelse return error.ExportRefused;
        defer os.sys.close(exported);
        handle.* = try gpu.import(exported);
    }
    try card.modeSet();

    var last: ?u32 = null;
    // of the flips asked for with their drawing done, those shown at the next refresh
    var next_taken: u32 = 0;
    const undone = 4;
    const done = 8;
    for (0..undone + done) |n| {
        const index = card.drawIndex();
        var words: [128]u32 = undefined;
        var relocs: [4]Stream.Reloc = undefined;
        var s = Stream.init(&words, &relocs);
        s.resolveTarget(target, .{ .index = 1 + @as(u32, index), .stride_bytes = card.buffers[index].pitch, .width = w, .height = h, .format = .xrgb8888 });
        var bos: [handles.len]xz.etnaviv.uapi.SubmitBo = undefined;
        var submit_relocs: [4]xz.etnaviv.uapi.SubmitReloc = undefined;
        const tables = try Gpu.prepare(&s, &handles, &bos, &submit_relocs);

        const fence = try gpu.submit(s.items(), tables);
        defer os.sys.close(fence);
        // the first few are asked for at once, as the program does, whether the drawing is done
        // or not; the rest once it is, whenever that is: the graphics cores work on the
        // host's clock
        const drawn = n >= undone;
        if (drawn) try testing.expect(os.sys.poll(fence, linux.POLL.IN, 5000));
        const before_flip = try refreshes(&card);
        try card.flip(index, fence);
        try testing.expectEqual(@as(?u8, index), card.queued);

        // the flip is shown: well inside a second, where a refresh is 16 ms
        try testing.expect(try shown(&card, 1000));
        try testing.expectEqual(index, card.on_screen);
        try testing.expectEqual(@as(?u8, null), card.queued);
        // at a refresh after the last flip's, and the event says when
        const sequence = card.last_sequence.?;
        if (last) |before| try testing.expect(sequence -% before >= 1 and sequence -% before < 1000);
        last = sequence;
        // never before the drawing was done (the event's time is in whole microseconds)
        try testing.expect(card.last_flip_ns.? + std.time.ns_per_us > try doneNs(fence));
        const after = sequence -% before_flip;
        std.debug.print("flip {d}, its drawing {s}: shown {d} refreshes after it was asked for\n", .{ n, if (drawn) "done" else "given", after });
        if (drawn and after == 1) next_taken += 1;
    }
    // a refresh due as a flip is asked for may pass before the kernel has it, so one may be
    // the second's; a flip or its event held back a refresh would make every one so
    try testing.expect(next_taken >= done / 2);
}
