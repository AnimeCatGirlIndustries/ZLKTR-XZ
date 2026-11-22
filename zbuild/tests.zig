//! The tests, as a catalog: every test binary is a spec here, and a suite is the specs of a
//! kind. A test not reached from a spec's root is not built, so nothing is run by accident
//! and nothing is left out by accident.
//!
//! Two kinds, by where a test can run:
//!
//!   pure     needs nothing of the kernel but memory. It sits beside its code, reached from
//!            its module's root.zig; the spec's root is the module itself, so what is tested
//!            is what the program is made of.
//!   system   calls the kernel: a ring, a signal, a thread at a class, a device. It sits
//!            under tests/system/<area>/ and imports the module it tests.
//!
//! A spec states its kind; there is no default. The suites (build.zig):
//!
//!   test-pure, test-system   a kind, built for the host's processor, run in the container
//!   test                     both
//!   test-deck                both, built for the deck, run on the emulator's machine: only
//!                            when asked for
const std = @import("std");

pub const Kind = enum { pure, system };

/// The modules a test can be made of or import, by the name a test imports them by.
pub const Import = enum { os, deck, supervisor };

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
    .{ .name = "deck", .kind = .pure, .root = .{ .module = .deck } },
    .{ .name = "supervisor", .kind = .pure, .root = .{ .module = .supervisor } },
    .{ .name = "os-system", .kind = .system, .root = .{ .file = .{ .path = "tests/system/os/root.zig", .imports = &.{.os} } } },
    .{ .name = "deck-system", .kind = .system, .root = .{ .file = .{ .path = "tests/system/deck/root.zig", .imports = &.{.deck} } } },
};

/// The modules for one target and mode.
pub const Modules = struct {
    os: *std.Build.Module,
    deck: *std.Build.Module,
    supervisor: *std.Build.Module,

    fn of(self: Modules, import: Import) *std.Build.Module {
        return switch (import) {
            .os => self.os,
            .deck => self.deck,
            .supervisor => self.supervisor,
        };
    }
};

/// Every spec's test binary for one target, in the catalog's order.
pub fn compile(b: *std.Build, modules: Modules, filters: []const []const u8) [specs.len]*std.Build.Step.Compile {
    var compiled: [specs.len]*std.Build.Step.Compile = undefined;
    for (specs, &compiled) |spec, *out| {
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
        out.* = b.addTest(.{ .name = spec.name, .root_module = root, .filters = filters });
    }
    return compiled;
}
