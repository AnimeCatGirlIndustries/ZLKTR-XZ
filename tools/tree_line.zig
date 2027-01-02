//! The kernel's command line in a flattened device tree (`/chosen`, `bootargs`) changed as a
//! boot loader changes it: a word left out, words put at its end, and everything else of the
//! tree as it was. For a start of the emulator's machine, which has no loader of ours
//! (tools/emu_test.zig, `--line-words`). Pure.
//!
//! The format is the Devicetree Specification's, version 17: a header of ten big-endian
//! words, a block of tokens and a block of the properties' names, which here follows it.
const std = @import("std");

const magic = 0xd00dfeed;
/// The header's words, by their place.
const Word = enum(u32) { magic, total_bytes, struct_at, strings_at, reserved_at, version, oldest_version, boot_cpu, strings_bytes, struct_bytes };
/// The tokens of the structure block.
const Token = enum(u32) { begin_node = 1, end_node = 2, property = 3, nop = 4, end = 9, _ };

pub const Error = error{ NotATree, NoLine, WordNotThere } || std.mem.Allocator.Error;

fn get(tree: []const u8, at: usize) Error!u32 {
    if (at + 4 > tree.len) return error.NotATree;
    return std.mem.readInt(u32, tree[at..][0..4], .big);
}

fn header(tree: []const u8, word: Word) Error!u32 {
    return get(tree, @as(usize, @backingInt(word)) * 4);
}

/// Where a tree's line is: the property's length word, and the bytes of its text with the 0
/// after it.
const Line = struct { length_at: usize, bytes: usize };

fn find(tree: []const u8) Error!Line {
    if (try header(tree, .magic) != magic) return error.NotATree;
    const strings_at = try header(tree, .strings_at);
    var at: usize = try header(tree, .struct_at);
    var depth: u32 = 0;
    // the depth `/chosen` is open at, 0 outside it
    var chosen: u32 = 0;
    while (true) {
        const token: Token = @fromBackingInt(try get(tree, at));
        at += 4;
        switch (token) {
            .begin_node => {
                depth += 1;
                const name = try text(tree, at);
                if (depth == 2 and std.mem.eql(u8, name, "chosen")) chosen = depth;
                at = std.mem.alignForward(usize, at + name.len + 1, 4);
            },
            .end_node => {
                if (depth == chosen) chosen = 0;
                depth = std.math.sub(u32, depth, 1) catch return error.NotATree;
            },
            .property => {
                const bytes = try get(tree, at);
                const name = try text(tree, strings_at + try get(tree, at + 4));
                if (at + 8 + bytes > tree.len) return error.NotATree;
                if (chosen != 0 and depth == chosen and std.mem.eql(u8, name, "bootargs")) return .{ .length_at = at, .bytes = bytes };
                at = std.mem.alignForward(usize, at + 8 + bytes, 4);
            },
            .nop => {},
            .end => return error.NoLine,
            _ => return error.NotATree,
        }
    }
}

fn text(tree: []const u8, at: usize) Error![]const u8 {
    if (at >= tree.len) return error.NotATree;
    return std.mem.sliceTo(tree[at..], 0);
}

/// The tree's line, with no 0 after it.
fn lineOf(tree: []const u8) Error![]const u8 {
    const line = try find(tree);
    return std.mem.sliceTo(tree[line.length_at + 8 ..][0..line.bytes], 0);
}

/// The tree with `words` at the end of its line and the word `without` left out of it, which
/// must be there.
pub fn changed(gpa: std.mem.Allocator, tree: []const u8, without: []const u8, words: []const u8) Error![]u8 {
    const line = try find(tree);
    var new: std.ArrayList(u8) = .empty;
    defer new.deinit(gpa);
    var was_there = false;
    var each = std.mem.tokenizeScalar(u8, try lineOf(tree), ' ');
    while (each.next()) |word| {
        if (std.mem.eql(u8, word, without)) {
            was_there = true;
            continue;
        }
        try new.appendSlice(gpa, word);
        try new.append(gpa, ' ');
    }
    if (!was_there) return error.WordNotThere;
    try new.appendSlice(gpa, words);
    try new.append(gpa, 0);
    const bytes = new.items.len;
    try new.appendNTimes(gpa, 0, std.mem.alignForward(usize, bytes, 4) - bytes);

    const text_at = line.length_at + 8;
    const rest_at = text_at + std.mem.alignForward(usize, line.bytes, 4);
    const total = try header(tree, .total_bytes);
    if (total > tree.len or rest_at > total) return error.NotATree;
    const out = try std.mem.concat(gpa, u8, &.{ tree[0..text_at], new.items, tree[rest_at..total] });
    const Put = struct {
        fn at(into: []u8, place: usize, value: usize) void {
            std.mem.writeInt(u32, into[place..][0..4], @intCast(value), .big);
        }
    };
    Put.at(out, line.length_at, bytes);
    Put.at(out, @as(usize, @backingInt(Word.total_bytes)) * 4, out.len);
    Put.at(out, @as(usize, @backingInt(Word.struct_bytes)) * 4, try header(tree, .struct_bytes) + new.items.len - (rest_at - text_at));
    // the blocks after the line are where they were, as much further on
    for ([_]Word{ .strings_at, .reserved_at }) |block| {
        const at = try header(tree, block);
        if (at >= rest_at) Put.at(out, @as(usize, @backingInt(block)) * 4, at + new.items.len - (rest_at - text_at));
    }
    return out;
}

const testing = std.testing;

/// A tree made for a test, the structure block's tokens put one after another.
const Made = struct {
    gpa: std.mem.Allocator,
    body: std.ArrayList(u8) = .empty,

    const names = "bootargs\x00other\x00";
    const bootargs = 0;
    const other = 9;

    fn token(self: *Made, of: Token) !void {
        try self.number(@backingInt(of));
    }

    fn number(self: *Made, value: usize) !void {
        try self.body.appendSlice(self.gpa, &std.mem.toBytes(std.mem.nativeToBig(u32, @intCast(value))));
    }

    /// A text with its 0, to a whole word.
    fn string(self: *Made, bytes: []const u8) !void {
        try self.body.appendSlice(self.gpa, bytes);
        try self.body.append(self.gpa, 0);
        while (self.body.items.len % 4 != 0) try self.body.append(self.gpa, 0);
    }

    fn node(self: *Made, name: []const u8) !void {
        try self.token(.begin_node);
        try self.string(name);
    }

    fn property(self: *Made, name: usize, value: []const u8) !void {
        try self.token(.property);
        try self.number(value.len + 1);
        try self.number(name);
        try self.string(value);
    }

    /// The header, an empty table of reserved memory, the structure and the names.
    fn tree(self: *Made) ![]const u8 {
        const reserved_at = 40;
        const struct_at = reserved_at + 16;
        const strings_at = struct_at + self.body.items.len;
        var whole: Made = .{ .gpa = self.gpa };
        for ([_]usize{ magic, strings_at + names.len, struct_at, strings_at, reserved_at, 17, 16, 0, names.len, self.body.items.len, 0, 0, 0, 0 }) |value| try whole.number(value);
        try whole.body.appendSlice(self.gpa, self.body.items);
        try whole.body.appendSlice(self.gpa, names);
        return whole.body.items;
    }
};

/// A tree with a line: a node before `/chosen` and one in it each have a `bootargs` of their
/// own, and `/chosen` a property either side of its line.
fn example(gpa: std.mem.Allocator, line: []const u8) ![]const u8 {
    var made: Made = .{ .gpa = gpa };
    try made.node("");
    try made.node("first");
    try made.property(Made.bootargs, "dev not this");
    try made.token(.end_node);
    try made.node("chosen");
    try made.property(Made.other, "a");
    try made.node("in");
    try made.property(Made.bootargs, "dev nor this");
    try made.token(.end_node);
    try made.token(.nop);
    try made.property(Made.bootargs, line);
    try made.property(Made.other, "b");
    try made.token(.end_node);
    try made.token(.end_node);
    try made.token(.end);
    return made.tree();
}

test "a word is left out of the tree's line and words are put at its end, longer or shorter than it was, and the tree is otherwise the one that has that line" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const gpa = arena.allocator();
    for ([_][3][]const u8{
        .{ "console=ttymxc0 dev emu", "zlktr.copy=1 zlktr.start=failed", "console=ttymxc0 emu zlktr.copy=1 zlktr.start=failed" },
        .{ "dev console=ttymxc0", "x", "console=ttymxc0 x" },
        .{ "a dev", "b", "a b" },
    }) |case| {
        const out = try changed(gpa, try example(gpa, case[0]), "dev", case[1]);
        try testing.expectEqualSlices(u8, try example(gpa, case[2]), out);
        try testing.expectEqualStrings(case[2], try lineOf(out));
    }
}

test "a line without the word that is to go, a tree without a line, and what is no whole tree are refused" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const gpa = arena.allocator();
    // a word that only begins as it does is another
    try testing.expectError(error.WordNotThere, changed(gpa, try example(gpa, "devfs=1 emu"), "dev", "x"));
    const tree = try example(gpa, "dev");
    try testing.expectError(error.NotATree, changed(gpa, tree[4..], "dev", "x"));
    try testing.expectError(error.NotATree, changed(gpa, tree[0 .. tree.len - 1], "dev", "x"));
    var empty: Made = .{ .gpa = gpa };
    try empty.node("");
    try empty.token(.end_node);
    try empty.token(.end);
    try testing.expectError(error.NoLine, changed(gpa, try empty.tree(), "dev", "x"));
}
