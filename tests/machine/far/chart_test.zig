//! The charting probe (src/probes/links-chart/) run whole on the machine, as it is run at a
//! sitting: its links opened, its marks typed, a control moved at a link's far end, and its
//! lines read. It runs after the links' own cases here, on links they have closed.
const std = @import("std");
const os = @import("os");
const board = @import("board");
const far = @import("far");
const probe = @import("links_chart").probe;

const linux = std.os.linux;
const testing = std.testing;
const links = board.links;

/// A reply of `id`: zeros but what `set` writes, with its check.
fn replyOf(comptime id: links.Id, set: []const struct { usize, u8 }) [links.of(id).read]u8 {
    var frame: [links.of(id).read]u8 = @splat(0);
    for (set) |s| frame[s[0]] = s[1];
    links.stamp(&frame);
    return frame;
}

/// A pipe: what is written to the second end is read from the first.
fn pipe() ![2]i32 {
    var ends: [2]i32 = undefined;
    if (os.sys.failed(linux.pipe2(&ends, .{ .CLOEXEC = true }))) return error.TestUnexpectedResult;
    return ends;
}

/// Where `needle` is in `text` at or after `from`, or the test fails saying what was sought.
fn after(text: []const u8, from: usize, needle: []const u8) !usize {
    return std.mem.indexOfPos(u8, text, from, needle) orelse {
        std.debug.print("the probe's lines do not hold \"{s}\" after byte {d}:\n{s}\n", .{ needle, from, text });
        return error.TestUnexpectedResult;
    };
}

test "the charting probe: a slider moved at the power controller's far end and a reply of the left jog's are each a line naming the bytes that changed, after the mark typed before it" {
    const input = try pipe();
    const output = try pipe();
    const run = try std.Thread.spawn(.{}, probe.run, .{ input[0], output[1] });

    // the probe has opened the links. The power controller is made to stand at a reply with
    // its left TEMPO slider's two bytes at 0x1f 0xdc, the switch on; the left jog is sent a
    // reply with its byte 10 at 0x01
    far.sleepMs(300);
    far.reply(.power, &replyOf(.power, &.{ .{ 2, 0x1f }, .{ 3, 0xdc }, .{ links.power_switch_byte, 1 }, .{ 28, 0x01 } }));
    far.reply(.jog_l, &replyOf(.jog_l, &.{.{ 10, 0x01 }}));
    far.sleepMs(300);

    // the operator says what is about to be moved, and moves it: the slider to 0x20 0x00
    _ = os.sys.write(input[1], "the left TEMPO slider, up\n");
    far.sleepMs(50);
    far.reply(.power, &replyOf(.power, &.{ .{ 2, 0x20 }, .{ 3, 0x00 }, .{ links.power_switch_byte, 1 }, .{ 28, 0x01 } }));
    far.sleepMs(300);
    // then the left jog: its byte 10 to 0x40
    _ = os.sys.write(input[1], "the left jog, turned\n");
    far.sleepMs(50);
    far.reply(.jog_l, &replyOf(.jog_l, &.{.{ 10, 0x40 }}));
    far.sleepMs(300);

    // the input ends: the probe says what it counted and returns
    os.sys.close(input[1]);
    run.join();
    os.sys.close(output[1]);
    os.sys.close(input[0]);
    defer os.sys.close(output[0]);

    var text: [32 * 1024]u8 = undefined;
    var len: usize = 0;
    while (len < text.len) {
        switch (os.sys.read(output[0], text[len..])) {
            .bytes => |got| if (got.len == 0) break else {
                len += got.len;
            },
            .err => break,
        }
    }
    const said = text[0..len];

    // every link was opened, the two asked of among them
    _ = try after(said, 0, " power open\n");
    _ = try after(said, 0, " jog-l open\n");
    // the slider's mark, then the power controller's reply with exactly its two bytes changed
    const slider = try after(said, 0, " mark the left TEMPO slider, up\n");
    const moved = try after(said, slider, " 2:1f>20 3:dc>00\n");
    try testing.expect(std.mem.lastIndexOf(u8, said[0..moved], " power reply ").? > slider);
    // the jog's mark, then the left jog's reply with its one byte changed
    const jog = try after(said, moved, " mark the left jog, turned\n");
    const turned = try after(said, jog, " 10:01>40\n");
    try testing.expect(std.mem.lastIndexOf(u8, said[0..turned], " jog-l reply ").? > jog);
    // and the counts at its end, a line a link
    for (links.table) |link| {
        var want: [48]u8 = undefined;
        _ = try after(said, turned, try std.fmt.bufPrint(&want, "links-chart: {s}: ", .{link.label}));
    }
}
