//! The tests, as a catalog: every test binary is a spec here, and a suite is the specs of a
//! kind. A test not reached from a spec's root is not built, so nothing is run by accident
//! and nothing is left out by accident.
//!
//! Three kinds, by where a test can run:
//!
//!   pure     needs nothing of the kernel but memory. It sits beside its code, reached from
//!            its module's root.zig; the spec's root is the module itself, so what is tested
//!            is what the program is made of.
//!   system   calls the kernel: a ring, a signal, a thread at a class, a device. It sits
//!            under tests/system/<area>/ and imports the module it tests.
//!   machine  needs the whole machine: it mounts, arms a device, changes what every
//!            process sees. It sits under tests/machine/<area>/, is built for the deck
//!            alone and runs on the emulator alone.
//!
//! A spec states its kind; there is no default. The suites (build.zig):
//!
//!   test-pure, test-system   a kind, built for the host's processor, run in the container
//!   test                     both
//!   test-deck                all three, built for the deck, run on the emulator's machine:
//!                            only when asked for
const std = @import("std");

pub const Kind = enum {
    pure,
    system,
    machine,

    /// Whether a test of this kind runs on the host's processor, in the container.
    pub fn onHost(kind: Kind) bool {
        return kind != .machine;
    }
};

/// The modules a test can be made of or import, by the name a test imports them by.
pub const Import = enum { os, board, deck, supervisor };

pub const Root = union(enum) {
    /// A module's own tests: the module is the test's root.
    module: Import,
    /// A file under tests/ and what it imports.
    file: struct { path: []const u8, imports: []const Import },
};

pub const Spec = struct {
    /// The test binary's name, and its file's name on the emulator's machine.
    name: []const u8,
    kind: Kind,
    root: Root,
};

pub const specs = [_]Spec{
    .{ .name = "os", .kind = .pure, .root = .{ .module = .os } },
    .{ .name = "board", .kind = .pure, .root = .{ .module = .board } },
    .{ .name = "deck", .kind = .pure, .root = .{ .module = .deck } },
    .{ .name = "supervisor", .kind = .pure, .root = .{ .module = .supervisor } },
    .{ .name = "os-system", .kind = .system, .root = .{ .file = .{ .path = "tests/system/os/root.zig", .imports = &.{.os} } } },
    .{ .name = "deck-system", .kind = .system, .root = .{ .file = .{ .path = "tests/system/deck/root.zig", .imports = &.{.deck} } } },
    .{ .name = "os-machine", .kind = .machine, .root = .{ .file = .{ .path = "tests/machine/os/root.zig", .imports = &.{.os} } } },
    .{ .name = "supervisor-machine", .kind = .machine, .root = .{ .file = .{ .path = "tests/machine/supervisor/root.zig", .imports = &.{ .os, .supervisor } } } },
    .{ .name = "links-machine", .kind = .machine, .root = .{ .file = .{ .path = "tests/machine/links/root.zig", .imports = &.{ .os, .board, .deck } } } },
    // after links-machine, whose cases are of links nothing has yet answered on
    .{ .name = "far-machine", .kind = .machine, .root = .{ .file = .{ .path = "tests/machine/far/root.zig", .imports = &.{ .os, .board, .deck } } } },
    // last, and a binary of its own: it arms the watchdog. Were its hand-back to fail, the
    // machine would reset; nothing runs after it whose result that could take
    .{ .name = "os-watchdog", .kind = .machine, .root = .{ .file = .{ .path = "tests/machine/os/watchdog_test.zig", .imports = &.{.os} } } },
};

comptime {
    std.debug.assert(std.mem.eql(u8, specs[specs.len - 1].name, "os-watchdog"));
}

/// The modules for one target and mode.
pub const Modules = struct {
    os: *std.Build.Module,
    board: *std.Build.Module,
    deck: *std.Build.Module,
    supervisor: *std.Build.Module,

    fn of(self: Modules, import: Import) *std.Build.Module {
        return switch (import) {
            .os => self.os,
            .board => self.board,
            .deck => self.deck,
            .supervisor => self.supervisor,
        };
    }
};

/// Where a set of test binaries is to run.
pub const Where = enum { host, deck };

pub const Compiled = struct {
    spec: Spec,
    binary: *std.Build.Step.Compile,
};

/// The test binaries for one target, in the catalog's order: for the host, every spec whose
/// kind runs there; for the deck, every spec.
pub fn compile(b: *std.Build, modules: Modules, filters: []const []const u8, where: Where) []const Compiled {
    var compiled: std.ArrayList(Compiled) = .empty;
    for (specs) |spec| {
        if (where == .host and !spec.kind.onHost()) continue;
        const root = switch (spec.root) {
            .module => |import| modules.of(import),
            .file => |file| module: {
                const made = b.createModule(.{
                    .root_source_file = b.path(file.path),
                    .target = modules.os.resolved_target,
                    .optimize = modules.os.optimize,
                });
                for (file.imports) |import| made.addImport(@tagName(import), modules.of(import));
                break :module made;
            },
        };
        compiled.append(b.allocator, .{ .spec = spec, .binary = b.addTest(.{ .name = spec.name, .root_module = root, .filters = filters }) }) catch @panic("OOM");
    }
    return compiled.items;
}
