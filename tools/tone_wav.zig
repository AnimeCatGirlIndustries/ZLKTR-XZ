//! Writes each named tone (tools/tones.zig) as a WAV, `<name>.wav`, into the directory it is
//! given: what the reference encoders are given in zbuild/encoded.zig. A build tool, run on
//! the machine that builds.
//!
//!   tone_wav DIRECTORY
const std = @import("std");
const tones = @import("tones");

pub fn main(init: std.process.Init) !u8 {
    const arena = init.arena.allocator();
    const io = init.io;
    const args = try init.minimal.args.toSlice(arena);
    if (args.len != 2) {
        std.debug.print("run as: tone_wav DIRECTORY\n", .{});
        return 2;
    }
    var dir = try std.Io.Dir.cwd().openDir(io, args[1], .{});
    defer dir.close(io);
    for (tones.all) |tone| {
        var file = try dir.createFile(io, try std.fmt.allocPrint(arena, "{s}.wav", .{tone.name}), .{});
        defer file.close(io);
        var buffer: [64 * 1024]u8 = undefined;
        var writer = file.writer(io, &buffer);
        try write(&writer.interface, tone);
        try writer.interface.flush();
    }
    return 0;
}

/// A tone as a WAV: its header a field at a time, then its frames, little endian. More than
/// 16 bits a sample is written in the extensible form, as the format asks and the encoder
/// expects.
fn write(out: *std.Io.Writer, tone: tones.Tone) !void {
    const sample_bytes: u32 = tone.bits / 8;
    const data = tone.frames * 2 * sample_bytes;
    const extensible = tone.bits > 16;
    const format_bytes: u32 = if (extensible) 40 else 16;
    try out.writeAll("RIFF");
    try out.writeInt(u32, 20 + format_bytes + data, .little);
    try out.writeAll("WAVEfmt ");
    try out.writeInt(u32, format_bytes, .little);
    try out.writeInt(u16, if (extensible) 0xFFFE else 1, .little);
    try out.writeInt(u16, 2, .little);
    try out.writeInt(u32, tone.rate, .little);
    try out.writeInt(u32, tone.rate * 2 * sample_bytes, .little);
    try out.writeInt(u16, @intCast(2 * sample_bytes), .little);
    try out.writeInt(u16, tone.bits, .little);
    if (extensible) {
        // the extension's size, the valid bits, the speakers (front left and right), and
        // the sub-format: integer PCM's
        try out.writeInt(u16, 22, .little);
        try out.writeInt(u16, tone.bits, .little);
        try out.writeInt(u32, 3, .little);
        try out.writeAll(&.{ 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x10, 0x00, 0x80, 0x00, 0x00, 0xAA, 0x00, 0x38, 0x9B, 0x71 });
    }
    try out.writeAll("data");
    try out.writeInt(u32, data, .little);
    for (0..tone.frames) |i| {
        for (0..2) |ch| {
            const s = tones.sample(tone, @intCast(ch), @intCast(i));
            switch (tone.bits) {
                16 => try out.writeInt(i16, @intCast(s), .little),
                24 => try out.writeInt(i24, @intCast(s), .little),
                else => unreachable,
            }
        }
    }
}
