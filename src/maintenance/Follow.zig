//! The program's running tool: started, heard, told to stop and taken in at its end. It depends on
//! this program for nothing: it has a process group of its own, writes to files that were open
//! before the fork and never to a pipe, and is noted in a file, by which the program's next run
//! finds it. How it ended is its last line's word. The spec:
//! docs/components/maintenance/spec/README.md, "The processes".
const std = @import("std");
const os = @import("os");
const tools = @import("zlktr_tools");

const operation = tools.operation;
const Line = tools.progress.Line;

const Follow = @This();

/// Where the files of a run are: one tool runs at a time, so each is one file, written anew.
pub const Files = struct {
    /// The tool's name, its process's number and when that was started.
    note: [:0]const u8,
    /// Its standard error: its progress, a line each.
    progress: [:0]const u8,
    /// Its standard output.
    output: [:0]const u8,
};

/// A tool as it is started.
pub const Command = struct { path: [:0]const u8, args: []const [:0]const u8 = &.{} };

const args_most = 4;
/// The longest line taken: a tool's are at most 512 bytes but for a last one that says more.
const line_most = 2048;

files: Files,
/// The running tool's process, held: a number given to another process meanwhile is not it.
held: ?i32 = null,
/// That process's number, by which the tools' lock is known for its own.
pid: ?u32 = null,
/// Its progress, as far as it was read.
progress: ?i32 = null,
/// The line that is not whole yet.
part: [line_most]u8 = undefined,
part_len: usize = 0,
/// Its last whole line, and what of it stands in no place of the line itself.
text: [line_most]u8 = undefined,
text_len: usize = 0,
memory: [line_most]u8 = undefined,
line: ?Line = null,

/// Start a tool, by the name it is noted with. False when nothing was started.
pub fn start(follow: *Follow, name: []const u8, command: Command) bool {
    follow.forget();
    const progress = os.sys.open(follow.files.progress, .{ .ACCMODE = .WRONLY, .CREAT = true, .TRUNC = true, .APPEND = true }, 0o600) orelse return false;
    defer os.sys.close(progress);
    const said = os.sys.open(follow.files.output, .{ .ACCMODE = .WRONLY, .CREAT = true, .TRUNC = true }, 0o600) orelse return false;
    defer os.sys.close(said);
    follow.progress = os.sys.open(follow.files.progress, .{ .ACCMODE = .RDONLY }, 0) orelse return false;
    var argv: [args_most + 2:null]?[*:0]const u8 = @splat(null);
    argv[0] = command.path.ptr;
    for (command.args, 1..) |arg, i| argv[i] = arg.ptr;
    const environment = [_:null]?[*:0]const u8{};
    const pid = os.process.spawn(command.path.ptr, &argv, &environment, .{ .own_group = true, .output = said, .errors = progress }) orelse return false;
    // it is this program's child until it is taken in, so its number is its own here
    follow.held = os.process.hold(pid) orelse {
        _ = os.process.signal(pid, .KILL);
        return false;
    };
    follow.pid = pid;
    var buf: [96]u8 = undefined;
    follow.write(std.fmt.bufPrint(&buf, "{s} {d} {d}\n", .{ name, pid, os.process.startOf(pid) orelse 0 }) catch unreachable);
    return true;
}

fn write(follow: *const Follow, note: []const u8) void {
    const fd = os.sys.open(follow.files.note, .{ .ACCMODE = .WRONLY, .CREAT = true, .TRUNC = true }, 0o600) orelse return;
    defer os.sys.close(fd);
    _ = os.sys.write(fd, note);
}

/// The tool an earlier run of the program noted, held when it still runs: its name, in `buf`. A
/// note of one that has gone is removed.
pub fn find(follow: *Follow, buf: *[96]u8) ?[]const u8 {
    const note: Note = switch (os.sys.readFile(follow.files.note, buf)) {
        .whole => |text| Note.of(text) orelse return follow.gone(),
        .too_long => return follow.gone(),
        .err => return null,
    };
    // held first, then asked whose the number is: what is held is then the one that was asked
    const held = os.process.hold(note.pid) orelse return follow.gone();
    if (os.process.startOf(note.pid) != note.started) {
        os.sys.close(held);
        return follow.gone();
    }
    follow.held = held;
    follow.pid = note.pid;
    follow.progress = os.sys.open(follow.files.progress, .{ .ACCMODE = .RDONLY }, 0);
    _ = follow.heard();
    return note.name;
}

fn gone(follow: *const Follow) ?[]const u8 {
    _ = os.sys.unlink(follow.files.note);
    return null;
}

const Note = struct {
    name: []const u8,
    pid: u32,
    started: u64,

    fn of(text: []const u8) ?Note {
        var words = std.mem.tokenizeAny(u8, text, " \n");
        const note: Note = .{
            .name = words.next() orelse return null,
            .pid = std.fmt.parseInt(u32, words.next() orelse return null, 10) catch return null,
            .started = std.fmt.parseInt(u64, words.next() orelse return null, 10) catch return null,
        };
        return if (words.next() == null) note else null;
    }
};

/// What the tool has said since this was last asked; whether its last line is another now.
pub fn heard(follow: *Follow) bool {
    const fd = follow.progress orelse return false;
    var new = false;
    while (true) switch (os.sys.read(fd, follow.part[follow.part_len..])) {
        .err => return new,
        .bytes => |bytes| {
            if (bytes.len == 0) return new;
            follow.part_len += bytes.len;
            new = follow.taken() or new;
        },
    };
}

/// The whole lines of what was read, the last of them kept; whether it is another than before.
fn taken(follow: *Follow) bool {
    const read = follow.part[0..follow.part_len];
    const end = std.mem.lastIndexOfScalar(u8, read, '\n') orelse {
        // longer than any line of a tool's: none of it is one
        if (read.len == follow.part.len) follow.part_len = 0;
        return false;
    };
    const start_at = if (std.mem.lastIndexOfScalar(u8, read[0..end], '\n')) |before| before + 1 else 0;
    const new = !std.mem.eql(u8, read[start_at..end], follow.text[0..follow.text_len]);
    if (new) {
        follow.text_len = end - start_at;
        @memcpy(follow.text[0..follow.text_len], read[start_at..end]);
        var fixed: std.heap.FixedBufferAllocator = .init(&follow.memory);
        // what is no line of a tool's says nothing of how far it is
        follow.line = std.json.parseFromSliceLeaky(Line, fixed.allocator(), follow.text[0..follow.text_len], .{ .ignore_unknown_fields = true }) catch null;
    }
    const left = read[end + 1 ..];
    std.mem.copyForwards(u8, &follow.part, left);
    follow.part_len = left.len;
    return new;
}

/// Send the running tool a signal.
pub fn tell(follow: *const Follow, sig: std.os.linux.SIG) void {
    if (follow.held) |held| _ = os.process.signalHeld(held, sig);
}

/// The running tool has ended: how, by its last line, which stays to be shown.
pub fn ended(follow: *Follow) operation.Result {
    _ = follow.heard();
    os.sys.close(follow.held.?);
    follow.held = null;
    follow.pid = null;
    // a child of this run is taken in; one of an earlier run was PID 1's
    while (os.process.reap()) |_| {}
    _ = os.sys.unlink(follow.files.note);
    return resultOf(follow.line);
}

fn resultOf(line: ?Line) operation.Result {
    return switch ((line orelse return .died).does) {
        .done => .done,
        .refused => .refused,
        .stopped => .stopped,
        .reads => .died,
    };
}

/// What the last one said, its output whole in `buf`; null when it is more or cannot be read.
pub fn output(follow: *const Follow, buf: []u8) ?[]const u8 {
    return switch (os.sys.readFile(follow.files.output, buf)) {
        .whole => |text| text,
        .too_long, .err => null,
    };
}

/// Nothing of the run before, nor of a tool that is not to be followed: it goes on.
pub fn forget(follow: *Follow) void {
    if (follow.held) |fd| os.sys.close(fd);
    if (follow.progress) |fd| os.sys.close(fd);
    follow.* = .{ .files = follow.files };
}

const testing = std.testing;

/// What a tool wrote, in pieces as a reader meets it.
fn given(follow: *Follow, piece: []const u8) bool {
    @memcpy(follow.part[follow.part_len..][0..piece.len], piece);
    follow.part_len += piece.len;
    return follow.taken();
}

test "a tool's last whole line is how far it is: a line in two pieces, one said twice, and its end with more in it than is read here" {
    var follow: Follow = .{ .files = undefined };
    try testing.expectEqual(operation.Result.died, resultOf(follow.line));
    try testing.expect(!given(&follow, "{\"tool\":\"t\",\"step\":1,\"steps\":2,\"region\":\"kernel_a\",\"does\":\"reads\",\"blocks\":5,"));
    try testing.expect(given(&follow, "\"of\":80}\n{\"tool\""));
    try testing.expectEqual(@as(u64, 5), follow.line.?.blocks);
    try testing.expectEqualStrings("kernel_a", follow.line.?.region.?);
    try testing.expectEqual(operation.Result.died, resultOf(follow.line));
    try testing.expect(!given(&follow, ":\"t\",\"step\":1,\"steps\":2,\"region\":\"kernel_a\",\"does\":\"reads\",\"blocks\":5,\"of\":80}\n"));
    try testing.expect(given(&follow, "{\"tool\":\"t\",\"step\":2,\"steps\":2,\"region\":null,\"does\":\"refused\",\"reason\":\"no \\\"flash\\\"\",\"more\":[1]}\n"));
    try testing.expectEqualStrings("no \"flash\"", follow.line.?.reason.?);
    try testing.expectEqual(operation.Result.refused, resultOf(follow.line));
    // what is no line, and what never ends
    try testing.expect(given(&follow, "a fault\n"));
    try testing.expectEqual(operation.Result.died, resultOf(follow.line));
    try testing.expect(!given(&follow, &@as([line_most]u8, @splat('x'))));
    // as a tool on no region writes it
    try testing.expect(given(&follow, "{\"tool\":\"t\",\"step\":2,\"steps\":2,\"does\":\"done\",\"blocks\":0,\"of\":0}\n"));
    try testing.expectEqual(operation.Result.done, resultOf(follow.line));
}

test "a note is a name, a number and a start, and nothing less or more" {
    const note = Note.of("read 812 4711\n").?;
    try testing.expectEqualStrings("read", note.name);
    try testing.expect(note.pid == 812 and note.started == 4711);
    for ([_][]const u8{ "", "read", "read 812", "read x 4711", "read 812 4711 9" }) |text| try testing.expect(Note.of(text) == null);
}
