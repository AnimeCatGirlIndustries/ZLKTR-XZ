//! A frame's path over the kernel's real drivers, on the emulator's machine: the graphics
//! cores' card and its 3D core, a buffer of the display's card taken by the graphics
//! cores', a command stream submitted for a fence, a flip that carries the fence, and the
//! flip's event.
//!
//! What is shown is that the path holds together: each call is taken, the fence is one the
//! display's driver waits on, and each flip is shown at a refresh after the last. Nothing
//! is drawn: the stream is the resolve of a target nothing drew into. What the picture
//! holds, and that every refresh shows a new frame, are not shown here: the first needs a
//! drawing and the runner to look at it, the second is the unit's to show.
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
fn shown(card: *Card, ms: i32) bool {
    var fds = [1]linux.pollfd{.{ .fd = card.fd, .events = linux.POLL.IN, .revents = 0 }};
    const until = os.sys.monotonicNs() + @as(u64, @intCast(ms)) * std.time.ns_per_ms;
    while (os.sys.monotonicNs() < until) {
        if (os.sys.failed(linux.poll(&fds, 1, ms))) continue;
        if (fds[0].revents & linux.POLL.IN != 0 and card.events()) return true;
    }
    return false;
}

test "the graphics cores' card is found by its driver's name, and its 3D core is the one the stream's values are for" {
    var gpu = try Gpu.open();
    defer gpu.close();
    // a GC2000, as the core says of itself: the registers' values are that core's
    try testing.expectEqual(@as(u32, 0x2000), gpu.model);
}

test "a frame's path: a stream submitted gives a fence, a flip carrying it is shown, and each next flip at a later refresh" {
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
    for (0..8) |_| {
        const index = card.drawIndex();
        var words: [128]u32 = undefined;
        var relocs: [4]Stream.Reloc = undefined;
        var s = Stream.init(&words, &relocs);
        s.resolveTarget(target, .{ .index = 1 + @as(u32, index), .stride_bytes = card.buffers[index].pitch, .width = w, .height = h, .format = .xrgb8888 });
        var bos: [handles.len]xz.etnaviv.uapi.SubmitBo = undefined;
        var submit_relocs: [4]xz.etnaviv.uapi.SubmitReloc = undefined;
        const tables = try Gpu.prepare(&s, &handles, &bos, &submit_relocs);

        const fence = try gpu.submit(s.items(), tables);
        try card.flip(index, fence);
        os.sys.close(fence);
        try testing.expectEqual(@as(?u8, index), card.queued);

        // the flip is shown: well inside a second, where a refresh is 16 ms
        try testing.expect(shown(&card, 1000));
        try testing.expectEqual(index, card.on_screen);
        try testing.expectEqual(@as(?u8, null), card.queued);
        // at a refresh after the last flip's, and the event says when
        const sequence = card.last_sequence.?;
        if (last) |before| try testing.expect(sequence -% before >= 1 and sequence -% before < 1000);
        last = sequence;
        try testing.expect(card.last_flip_ns != null);
    }
}
