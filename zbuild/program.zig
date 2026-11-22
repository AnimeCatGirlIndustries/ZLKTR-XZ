//! How each program is put together, for one target and one optimisation mode. Every step
//! in build.zig asks here, so each program has one description of how it is built.
//!
//! The programs are data: the deck program, which is a library module and a `main` over it,
//! and the system tools, each a single root file. A probe or the measurement program goes in
//! as an entry made from the deck's library (`src/probes/<name>/`, `src/measure/`).
const std = @import("std");
const core = @import("core.zig");

/// The kernel as the programs call it (src/os/), for one target and mode.
pub fn os(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) *std.Build.Module {
    return b.createModule(.{
        .root_source_file = b.path("src/os/root.zig"),
        .target = target,
        .optimize = optimize,
    });
}

/// The deck program's library for one target and mode: every subsystem, importable by the
/// program, its tests, the probes and the measurement program.
///
/// It is made once per target and shared by every build made from it. What differs between
/// the deck's two builds (stripped or not) belongs to the executable, never to the library,
/// so that one library serves both. Zig compiles a program's Zig source once per executable
/// whatever is shared; what sharing saves is the C the library links. When SQLite and the
/// Link SDK arrive, each is compiled once per target and not once per build.
pub fn deckLibrary(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode, os_module: *std.Build.Module) *std.Build.Module {
    return b.createModule(.{
        .root_source_file = b.path("src/deck/root.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "zlktr_core", .module = core.module(b, target, optimize) },
            .{ .name = "os", .module = os_module },
        },
    });
}

/// The deck program over its library.
pub fn deck(b: *std.Build, library: *std.Build.Module, strip: bool) *std.Build.Step.Compile {
    return b.addExecutable(.{
        .name = "deck",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/deck/main.zig"),
            .target = library.resolved_target,
            .optimize = library.optimize,
            .strip = strip,
            .imports = &.{.{ .name = "deck", .module = library }},
        }),
    });
}

/// The supervisor, PID 1: over the kernel's calls and the board's numbers. On the deck all of
/// it, those two modules included, is stripped and has one thread, and keeps the safety
/// checks on as every build for the deck does: a fault in the first program is then a
/// named stop and a watchdog reset, not undefined behaviour. That costs size (xzii's
/// supervisor was 80 KB without the checks and 285 KB with them); the root image has about
/// 3 MB of room, and size is looked at as a whole when that runs short (Colin, 2026-11-22).
pub fn supervisor(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode, for_deck: bool) *std.Build.Step.Compile {
    const main = toolModule(b, "src/supervisor/main.zig", target, optimize, for_deck);
    main.addImport("os", toolModule(b, "src/os/root.zig", target, optimize, for_deck));
    main.addImport("board", toolModule(b, "src/board/root.zig", target, optimize, for_deck));
    return b.addExecutable(.{ .name = "supervisor", .root_module = main });
}

/// A system tool: one root file and no library of ours. On the deck it is small, stripped
/// and single-threaded, and lives in the root image's `/sbin`.
pub const Tool = struct {
    /// The installed program's name, which the root image's script installs by.
    name: []const u8,
    /// Its root source file.
    source: []const u8,
};

pub const tools = [_]Tool{
    // the recovery image's two tools
    .{ .name = "recovery-reboot", .source = "src/recovery/reboot.zig" },
    .{ .name = "mtd-block-write", .source = "src/recovery/mtd.zig" },
};

/// How a recovery tool is built for the deck: smallest, symbols stripped, one thread.
pub const tool_deck_optimize: std.builtin.OptimizeMode = .ReleaseSmall;

pub fn tool(b: *std.Build, t: Tool, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode, for_deck: bool) *std.Build.Step.Compile {
    return b.addExecutable(.{ .name = t.name, .root_module = toolModule(b, t.source, target, optimize, for_deck) });
}

fn toolModule(b: *std.Build, source: []const u8, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode, for_deck: bool) *std.Build.Module {
    return b.createModule(.{
        .root_source_file = b.path(source),
        .target = target,
        .optimize = optimize,
        .strip = if (for_deck) true else null,
        .single_threaded = if (for_deck) true else null,
    });
}
