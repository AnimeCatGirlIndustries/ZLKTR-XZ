//! A picture embedded in a file the loader takes, found as the file is read: a JPEG, its
//! bytes copied as they lie (Colin, the jog display plan's JD6: embedded art only, passed
//! through as is; nothing shown otherwise). Nothing here reads a JPEG: what the jog takes is
//! the jog display's to check.
//!
//! Where a picture is:
//!   FLAC  a PICTURE block, among the blocks before the audio
//!   MP3   an ID3v2 tag at the file's start: an `APIC` frame (v2.3, v2.4) or `PIC` (v2.2)
//!   WAV   an `id3 ` or `ID3 ` chunk holding an ID3v2 tag, anywhere among the chunks
//!   AIFF  an `ID3 ` chunk, the same
//! A front cover (picture type 3) is taken over any other; else the first. Only a JPEG
//! (`image/jpeg`, `image/jpg`, v2.2's `JPG`) whose bytes fit whole is taken.
//!
//! Pure. The source gives bytes at an offset, as a header's parser reads them, and
//! `error.ReadFailed` for bytes it does not hold (not yet arrived, or let go): a find then
//! waits where it stands and is stepped again.
const std = @import("std");
const root = @import("root.zig");

pub const Result = union(enum) {
    /// A JPEG's bytes were copied: how many.
    jpeg: usize,
    /// The file holds none that is taken.
    none,
    /// Bytes not held: step again when more have arrived.
    wait,
};

/// A picture found and not yet copied: where its bytes are, and whether it is a front cover.
const Found = struct { offset: u64, len: u32, front: bool };

pub const Find = struct {
    where: union(enum) {
        /// The next FLAC block.
        flac: u64,
        /// An ID3v2 tag at the file's start.
        mp3,
        /// The next chunk of a WAV (little endian) or an AIFF (big endian).
        chunks: struct { at: u64, order: std.builtin.Endian },
        done,
    },
    /// A FLAC's first picture that is not a front cover, kept while the blocks are walked.
    first: ?Found = null,

    /// Where to look in a file of this header.
    pub fn of(header: root.Header) Find {
        return .{ .where = switch (header) {
            .flac => .{ .flac = 4 },
            .mp3 => .mp3,
            .pcm => |info| .{ .chunks = .{ .at = 12, .order = info.order } },
        } };
    }

    /// Look on: a JPEG copied into `out`, none, or wait.
    pub fn step(self: *Find, source: anytype, file_bytes: u64, out: []u8) Result {
        while (true) switch (self.where) {
            .done => return .none,
            .mp3 => {
                const found = tag(source, 0, out.len) catch return .wait;
                self.where = .done;
                return copy(source, found, out);
            },
            .flac => |at| {
                var head: [4]u8 = undefined;
                if ((source.readAt(at, &head) catch return .wait) != head.len) return self.end();
                const last = head[0] & 0x80 != 0;
                const len: u64 = std.mem.readInt(u24, head[1..4], .big);
                if (head[0] & 0x7F == 6) {
                    const found = flacPicture(source, at + 4, out.len) catch return .wait;
                    if (found) |f| {
                        if (f.front) {
                            self.where = .done;
                            return copy(source, f, out);
                        }
                        if (self.first == null) self.first = f;
                    }
                }
                if (last) {
                    self.where = .done;
                    return copy(source, self.first, out);
                }
                self.where = .{ .flac = at + 4 + len };
            },
            .chunks => |c| {
                if (c.at + 8 > file_bytes) return self.end();
                var head: [8]u8 = undefined;
                if ((source.readAt(c.at, &head) catch return .wait) != head.len) return self.end();
                const size = std.mem.readInt(u32, head[4..8], c.order);
                const id = head[0..4];
                if (std.mem.eql(u8, id, "ID3 ") or (c.order == .little and std.mem.eql(u8, id, "id3 "))) {
                    const found = tag(source, c.at + 8, out.len) catch return .wait;
                    if (found) |f| {
                        self.where = .done;
                        return copy(source, f, out);
                    }
                }
                // a chunk's body is padded to an even length
                self.where = .{ .chunks = .{ .at = c.at + 8 + size + (size & 1), .order = c.order } };
            },
        };
    }

    fn end(self: *Find) Result {
        self.where = .done;
        return .none;
    }
};

/// A found picture's bytes copied into `out`.
fn copy(source: anytype, found: ?Found, out: []u8) Result {
    const f = found orelse return .none;
    const got = source.readAt(f.offset, out[0..f.len]) catch return .wait;
    return if (got == f.len) .{ .jpeg = f.len } else .none;
}

fn jpeg(mime: []const u8) bool {
    return std.ascii.eqlIgnoreCase(mime, "image/jpeg") or std.ascii.eqlIgnoreCase(mime, "image/jpg");
}

/// A FLAC PICTURE block's body at `at`: a JPEG of at most `most` bytes, or none.
fn flacPicture(source: anytype, at: u64, most: usize) error{ReadFailed}!?Found {
    var word: [4]u8 = undefined;
    if (try source.readAt(at, &word) != 4) return null;
    const kind = std.mem.readInt(u32, &word, .big);
    if (try source.readAt(at + 4, &word) != 4) return null;
    const mime_len = std.mem.readInt(u32, &word, .big);
    var mime: [32]u8 = undefined;
    if (mime_len > mime.len or try source.readAt(at + 8, mime[0..mime_len]) != mime_len) return null;
    var p = at + 8 + mime_len;
    if (try source.readAt(p, &word) != 4) return null;
    // the description, then width, height, depth and colours
    p += 4 + @as(u64, std.mem.readInt(u32, &word, .big)) + 16;
    if (try source.readAt(p, &word) != 4) return null;
    const len = std.mem.readInt(u32, &word, .big);
    if (!jpeg(mime[0..mime_len]) or len == 0 or len > most) return null;
    return .{ .offset = p + 4, .len = len, .front = kind == 3 };
}

/// An ID3v2 tag at `at`: its JPEG of at most `most` bytes, a front cover over the first, or
/// none. A tag made with unsynchronisation is passed over.
fn tag(source: anytype, at: u64, most: usize) error{ReadFailed}!?Found {
    var head: [10]u8 = undefined;
    if (try source.readAt(at, &head) != head.len or !std.mem.eql(u8, head[0..3], "ID3")) return null;
    const major = head[3];
    if (major < 2 or major > 4 or head[5] & 0x80 != 0) return null;
    const end = at + 10 + syncsafe(head[6..10]);
    var p = at + 10;
    // an extended header, passed over by its length
    if (major >= 3 and head[5] & 0x40 != 0) {
        var ext: [4]u8 = undefined;
        if (try source.readAt(p, &ext) != 4) return null;
        p += if (major == 4) syncsafe(&ext) else 4 + @as(u64, std.mem.readInt(u32, &ext, .big));
    }
    const head_len: usize = if (major == 2) 6 else 10;
    var first: ?Found = null;
    while (p + head_len <= end) {
        var fh: [10]u8 = undefined;
        if (try source.readAt(p, fh[0..head_len]) != head_len) return null;
        // padding: no frame after
        if (fh[0] == 0) break;
        const size: u64 = switch (major) {
            2 => std.mem.readInt(u24, fh[3..6], .big),
            3 => std.mem.readInt(u32, fh[4..8], .big),
            else => syncsafe(fh[4..8]),
        };
        const body = p + head_len;
        const picture_frame = if (major == 2) std.mem.eql(u8, fh[0..3], "PIC") else std.mem.eql(u8, fh[0..4], "APIC");
        if (picture_frame) if (try apic(source, major, body, size, most)) |f| {
            if (f.front) return f;
            if (first == null) first = f;
        };
        p = body + size;
    }
    return first;
}

/// An `APIC` (or v2.2 `PIC`) frame's body: its JPEG, or none.
fn apic(source: anytype, major: u8, body: u64, size: u64, most: usize) error{ReadFailed}!?Found {
    // the frame's start: its encoding, its MIME (or v2.2's three-letter format), its kind,
    // its description; the picture after
    var start: [256]u8 = undefined;
    const n = try source.readAt(body, start[0..@intCast(@min(size, start.len))]);
    const b = start[0..n];
    if (b.len < 4) return null;
    const encoding = b[0];
    var i: usize = 1;
    var is_jpeg: bool = undefined;
    if (major == 2) {
        is_jpeg = std.ascii.eqlIgnoreCase(b[1..4], "JPG");
        i = 4;
    } else {
        const nul = std.mem.indexOfScalarPos(u8, b, 1, 0) orelse return null;
        is_jpeg = jpeg(b[1..nul]);
        i = nul + 1;
    }
    if (i >= b.len) return null;
    const front = b[i] == 3;
    i += 1;
    // the description, ended by one zero byte, or two in UTF-16 (encodings 1 and 2)
    if (encoding == 1 or encoding == 2) {
        while (i + 1 < b.len and !(b[i] == 0 and b[i + 1] == 0)) i += 2;
        i += 2;
    } else {
        while (i < b.len and b[i] != 0) i += 1;
        i += 1;
    }
    if (i > b.len) return null;
    const len = size - i;
    if (!is_jpeg or len == 0 or len > most) return null;
    return .{ .offset = body + i, .len = @intCast(len), .front = front };
}

fn syncsafe(b: *const [4]u8) u64 {
    return (@as(u64, b[0] & 0x7F) << 21) | (@as(u64, b[1] & 0x7F) << 14) | (@as(u64, b[2] & 0x7F) << 7) | (b[3] & 0x7F);
}

const testing = std.testing;

/// A file's bytes, every one held.
const Bytes = struct {
    bytes: []const u8,
    /// Bytes from here on are not held yet.
    held: usize = std.math.maxInt(usize),

    pub fn readAt(self: Bytes, offset: u64, buffer: []u8) error{ReadFailed}!usize {
        if (offset + buffer.len > self.held) return error.ReadFailed;
        if (offset >= self.bytes.len) return 0;
        const n = @min(buffer.len, self.bytes.len - @as(usize, @intCast(offset)));
        @memcpy(buffer[0..n], self.bytes[@intCast(offset)..][0..n]);
        return n;
    }
};

/// Bytes written in order, for a test's file.
const Made = struct {
    buf: [4096]u8 = undefined,
    len: usize = 0,

    fn put(m: *Made, given: []const u8) void {
        @memcpy(m.buf[m.len..][0..given.len], given);
        m.len += given.len;
    }

    fn word(m: *Made, comptime T: type, v: T, order: std.builtin.Endian) void {
        var b: [@divExact(@typeInfo(T).int.bits, 8)]u8 = undefined;
        std.mem.writeInt(T, &b, v, order);
        m.put(&b);
    }

    fn all(m: *const Made) []const u8 {
        return m.buf[0..m.len];
    }
};

/// A picture's bytes that say they are this one: never decoded, only compared.
const front_jpeg = "\xFF\xD8front cover\xFF\xD9";
const back_jpeg = "\xFF\xD8back cover\xFF\xD9";

fn flacBlock(m: *Made, kind: u8, last: bool, body: []const u8) void {
    m.put(&.{kind | if (last) @as(u8, 0x80) else 0});
    m.word(u24, @intCast(body.len), .big);
    m.put(body);
}

fn flacPictureBody(kind: u32, mime: []const u8, data: []const u8, out: *Made) []const u8 {
    out.word(u32, kind, .big);
    out.word(u32, @intCast(mime.len), .big);
    out.put(mime);
    out.word(u32, 4, .big);
    out.put("desc");
    out.put(&@as([16]u8, @splat(0)));
    out.word(u32, @intCast(data.len), .big);
    out.put(data);
    return out.all();
}

test "a FLAC's front cover is taken over a picture before it; a PNG is not taken" {
    var m: Made = .{};
    m.put("fLaC");
    flacBlock(&m, 0, false, &@as([34]u8, @splat(0)));
    var png: Made = .{};
    flacBlock(&m, 6, false, flacPictureBody(3, "image/png", "\x89PNG", &png));
    var back: Made = .{};
    flacBlock(&m, 6, false, flacPictureBody(4, "image/jpeg", back_jpeg, &back));
    var front: Made = .{};
    flacBlock(&m, 6, true, flacPictureBody(3, "image/jpeg", front_jpeg, &front));
    var find: Find = .{ .where = .{ .flac = 4 } };
    var out: [64]u8 = undefined;
    const got = find.step(Bytes{ .bytes = m.all() }, m.len, &out);
    try testing.expectEqualStrings(front_jpeg, out[0..got.jpeg]);
}

test "a FLAC with only a back cover gives it; one too big for the slot gives none" {
    var m: Made = .{};
    m.put("fLaC");
    flacBlock(&m, 0, false, &@as([34]u8, @splat(0)));
    var back: Made = .{};
    flacBlock(&m, 6, true, flacPictureBody(4, "image/jpeg", back_jpeg, &back));
    var find: Find = .{ .where = .{ .flac = 4 } };
    var out: [64]u8 = undefined;
    try testing.expectEqualStrings(back_jpeg, out[0..find.step(Bytes{ .bytes = m.all() }, m.len, &out).jpeg]);
    var small: Find = .{ .where = .{ .flac = 4 } };
    try testing.expectEqual(Result.none, small.step(Bytes{ .bytes = m.all() }, m.len, out[0..4]));
}

/// An ID3v2 tag of version `major` holding these frames.
fn id3(m: *Made, major: u8, frames: []const u8) void {
    m.put("ID3");
    m.put(&.{ major, 0, 0 });
    const n: u32 = @intCast(frames.len);
    m.put(&.{ @intCast(n >> 21 & 0x7F), @intCast(n >> 14 & 0x7F), @intCast(n >> 7 & 0x7F), @intCast(n & 0x7F) });
    m.put(frames);
}

/// An `APIC` frame of v2.3: Latin-1, the MIME, the kind, a description, the data.
fn apicFrame(m: *Made, kind: u8, mime: []const u8, data: []const u8) void {
    m.put("APIC");
    m.word(u32, @intCast(1 + mime.len + 1 + 1 + 5 + data.len), .big);
    m.put(&.{ 0, 0 });
    m.put(&.{0});
    m.put(mime);
    m.put(&.{ 0, kind });
    m.put("desc\x00");
    m.put(data);
}

test "an MP3's ID3v2.3 tag: its front cover over a picture before it, after another frame" {
    var frames: Made = .{};
    frames.put("TIT2");
    frames.word(u32, 6, .big);
    frames.put(&.{ 0, 0, 0 });
    frames.put("title");
    apicFrame(&frames, 0, "image/jpeg", back_jpeg);
    apicFrame(&frames, 3, "image/jpeg", front_jpeg);
    var m: Made = .{};
    id3(&m, 3, frames.all());
    m.put("\xFF\xFB audio");
    var find: Find = .{ .where = .mp3 };
    var out: [64]u8 = undefined;
    try testing.expectEqualStrings(front_jpeg, out[0..find.step(Bytes{ .bytes = m.all() }, m.len, &out).jpeg]);
}

test "a v2.2 tag's PIC frame, its format JPG; a v2.4 tag's frame sized as a syncsafe number" {
    var frames: Made = .{};
    frames.put("PIC");
    frames.word(u24, @intCast(1 + 3 + 1 + 1 + front_jpeg.len), .big);
    frames.put(&.{0});
    frames.put("JPG");
    frames.put(&.{ 3, 0 });
    frames.put(front_jpeg);
    var m: Made = .{};
    id3(&m, 2, frames.all());
    var find: Find = .{ .where = .mp3 };
    var out: [64]u8 = undefined;
    try testing.expectEqualStrings(front_jpeg, out[0..find.step(Bytes{ .bytes = m.all() }, m.len, &out).jpeg]);

    var four: Made = .{};
    four.put("APIC");
    const size: u32 = @intCast(1 + "image/jpeg".len + 1 + 1 + 1 + back_jpeg.len);
    four.put(&.{ 0, 0, @intCast(size >> 7 & 0x7F), @intCast(size & 0x7F) });
    four.put(&.{ 0, 0, 0 });
    four.put("image/jpeg");
    four.put(&.{ 0, 4, 0 });
    four.put(back_jpeg);
    var v4: Made = .{};
    id3(&v4, 4, four.all());
    var find4: Find = .{ .where = .mp3 };
    try testing.expectEqualStrings(back_jpeg, out[0..find4.step(Bytes{ .bytes = v4.all() }, v4.len, &out).jpeg]);
}

test "a WAV's id3 chunk after its audio: the find waits while those bytes are not held, and takes it when they are; a WAV with none gives none" {
    var tag_bytes: Made = .{};
    var frames: Made = .{};
    apicFrame(&frames, 3, "image/jpeg", front_jpeg);
    id3(&tag_bytes, 3, frames.all());
    var m: Made = .{};
    m.put("RIFF");
    m.word(u32, 0, .little);
    m.put("WAVE");
    m.put("fmt ");
    m.word(u32, 16, .little);
    m.put(&@as([16]u8, @splat(0)));
    m.put("data");
    m.word(u32, 5, .little);
    m.put("audio\x00"); // five bytes, padded
    const chunk_at = m.len;
    m.put("id3 ");
    m.word(u32, @intCast(tag_bytes.len), .little);
    m.put(tag_bytes.all());
    var find: Find = .{ .where = .{ .chunks = .{ .at = 12, .order = .little } } };
    var out: [64]u8 = undefined;
    try testing.expectEqual(Result.wait, find.step(Bytes{ .bytes = m.all(), .held = chunk_at + 4 }, m.len, &out));
    try testing.expectEqualStrings(front_jpeg, out[0..find.step(Bytes{ .bytes = m.all() }, m.len, &out).jpeg]);

    var plain: Find = .{ .where = .{ .chunks = .{ .at = 12, .order = .little } } };
    try testing.expectEqual(Result.none, plain.step(Bytes{ .bytes = m.all()[0..chunk_at] }, chunk_at, &out));
}

test "an AIFF's ID3 chunk, its length big endian; a tag made with unsynchronisation is passed over" {
    var tag_bytes: Made = .{};
    var frames: Made = .{};
    apicFrame(&frames, 3, "image/jpeg", front_jpeg);
    id3(&tag_bytes, 3, frames.all());
    var m: Made = .{};
    m.put("FORM");
    m.word(u32, 0, .big);
    m.put("AIFF");
    m.put("ID3 ");
    m.word(u32, @intCast(tag_bytes.len), .big);
    m.put(tag_bytes.all());
    var find: Find = .{ .where = .{ .chunks = .{ .at = 12, .order = .big } } };
    var out: [64]u8 = undefined;
    try testing.expectEqualStrings(front_jpeg, out[0..find.step(Bytes{ .bytes = m.all() }, m.len, &out).jpeg]);

    // the same tag said to be unsynchronised
    m.buf[12 + 8 + 5] = 0x80;
    var unsync: Find = .{ .where = .{ .chunks = .{ .at = 12, .order = .big } } };
    try testing.expectEqual(Result.none, unsync.step(Bytes{ .bytes = m.all() }, m.len, &out));
}
