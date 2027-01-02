//! How each program is put together, for one target and one optimisation mode. Every step
//! in build.zig asks here, so each program has one description of how it is built.
//!
//! The programs are data: the deck program, which is a library module and a `main` over it,
//! the system tools, each a single root file, and the recovery image's tools, which are
//! the unit's tools' package's. A probe or the measurement program goes in
//! as an entry made from the deck's library (`src/probes/<name>/`, `src/measure/`).
const std = @import("std");
const core = @import("core.zig");
const recovery = @import("recovery.zig");

/// The kernel as the programs call it (src/os/), for one target and mode.
pub fn os(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) *std.Build.Module {
    return b.createModule(.{
        .root_source_file = b.path("src/os/root.zig"),
        .target = target,
        .optimize = optimize,
    });
}

/// The deck program's numbers (src/deck/config.zig), for one target and mode: a module of
/// its own. It imports zlktr-core alone.
pub fn config(b: *std.Build, core_module: *std.Build.Module) *std.Build.Module {
    return b.createModule(.{
        .root_source_file = b.path("src/deck/config.zig"),
        .target = core_module.resolved_target,
        .optimize = core_module.optimize,
        .imports = &.{.{ .name = "zlktr_core", .module = core_module }},
    });
}

/// The build's version as a Zig file: the commit the tree was built from, to twelve places,
/// the commit of zlktr-core it was built with, to twelve places, and whether tracked files
/// had changes. Core's commit is the one build.zig.zon names; of a fork (zbuild/core.zig) it
/// is the fork's commit, and the fork's changes count. Which it is is found from the
/// directory the build compiles, at every build. Read from git at every build, not at
/// configuration, which Zig keeps while build.zig and the options are unchanged: the step
/// runs each time and its file is the same, and nothing is compiled again, until the commit
/// or the changes move. Outside a git tree the build stops.
pub fn version(b: *std.Build) std.Build.LazyPath {
    const script =
        \\core=$0
        \\commit=$(git -C "$root" rev-parse --short=12 HEAD) || exit 1
        \\changed=false
        \\git -C "$root" diff --quiet HEAD -- || changed=true
        \\if $forked; then
        \\    prefix=$(git -C "$core_dir" rev-parse --show-prefix) || exit 1
        \\    [ -z "$prefix" ] || { echo "the forked core at $core_dir is not a git checkout of its own" >&2; exit 1; }
        \\    core=$(git -C "$core_dir" rev-parse --short=12 HEAD) || exit 1
        \\    git -C "$core_dir" diff --quiet HEAD -- || changed=true
        \\fi
        \\printf '//! The build'"'"'s version, written by the build (zbuild/program.zig, `version`).\n'
        \\printf 'pub const commit = "%s";\npub const changed = %s;\npub const core = "%s";\n' "$commit" "$changed" "$core"
    ;
    const run = b.addSystemCommand(&.{ "sh", "-euc", core.located ++ script, core.commit[0..12] });
    core.locate(b, run);
    run.has_side_effects = true;
    return run.captureStdOut(.{ .basename = "build_version.zig" });
}

/// The unit's devices as its programs reach them (src/devices/), for one target and mode: over
/// zlktr-core, the kernel's calls, the board's numbers and the configuration, with nothing of
/// the deck program in it.
pub fn devices(b: *std.Build, core_module: *std.Build.Module, os_module: *std.Build.Module, board_module: *std.Build.Module, config_module: *std.Build.Module) *std.Build.Module {
    return b.createModule(.{
        .root_source_file = b.path("src/devices/root.zig"),
        .target = core_module.resolved_target,
        .optimize = core_module.optimize,
        .imports = &.{
            .{ .name = "zlktr_core", .module = core_module },
            .{ .name = "os", .module = os_module },
            .{ .name = "board", .module = board_module },
            .{ .name = "config", .module = config_module },
        },
    });
}

/// The deck program's library for one target and mode: every subsystem, importable by the
/// program, its tests, the probes and the measurement program. It is made over the kernel's
/// calls and the board's numbers, the two modules the supervisor is made of too, and the
/// unit's devices.
///
/// It is made once per target and shared by every build made from it. What differs between
/// the deck's two builds (stripped or not) belongs to the executable, never to the library,
/// so that one library serves both. Zig compiles a program's Zig source once per executable
/// whatever is shared; what sharing saves is the C the library links. When SQLite and the
/// Link SDK arrive, each is compiled once per target and not once per build.
pub fn deckLibrary(b: *std.Build, core_module: *std.Build.Module, os_module: *std.Build.Module, board_module: *std.Build.Module, config_module: *std.Build.Module, devices_module: *std.Build.Module, build_version: std.Build.LazyPath) *std.Build.Module {
    const version_module = b.createModule(.{ .root_source_file = build_version, .target = core_module.resolved_target, .optimize = core_module.optimize });
    const library = b.createModule(.{
        .root_source_file = b.path("src/deck/root.zig"),
        .target = core_module.resolved_target,
        .optimize = core_module.optimize,
        .imports = &.{
            .{ .name = "zlktr_core", .module = core_module },
            .{ .name = "zlktr_mp3", .module = core.mp3(b, core_module) },
            .{ .name = "os", .module = os_module },
            .{ .name = "board", .module = board_module },
            .{ .name = "config", .module = config_module },
            .{ .name = "devices", .module = devices_module },
            .{ .name = "build_version", .module = version_module },
        },
    });
    return library;
}

/// The deck program over its library, and over the kernel's calls for where its lines go.
pub fn deck(b: *std.Build, library: *std.Build.Module, os_module: *std.Build.Module, strip: bool) *std.Build.Step.Compile {
    return b.addExecutable(.{
        .name = "deck",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/deck/main.zig"),
            .target = library.resolved_target,
            .optimize = library.optimize,
            .strip = strip,
            .imports = &.{ .{ .name = "deck", .module = library }, .{ .name = "os", .module = os_module } },
        }),
    });
}

/// The charting probe's module (src/probes/links-chart/): made of the deck's library, the
/// unit's devices, the kernel's calls and the board's numbers, so that what it opens and reads is what the deck
/// program opens and reads. Its program and its tests are both made of it.
pub fn linksChartModule(b: *std.Build, library: *std.Build.Module, devices_module: *std.Build.Module, os_module: *std.Build.Module, board_module: *std.Build.Module) *std.Build.Module {
    return b.createModule(.{
        .root_source_file = b.path("src/probes/links-chart/root.zig"),
        .target = library.resolved_target,
        .optimize = library.optimize,
        .imports = &.{ .{ .name = "deck", .module = library }, .{ .name = "devices", .module = devices_module }, .{ .name = "os", .module = os_module }, .{ .name = "board", .module = board_module } },
    });
}

/// The charting probe, a program run by hand on the unit, in the probe image alone
/// (zbuild/probe.zig).
pub fn linksChart(b: *std.Build, module: *std.Build.Module) *std.Build.Step.Compile {
    return b.addExecutable(.{
        .name = "links-chart",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/probes/links-chart/main.zig"),
            .target = module.resolved_target,
            .optimize = module.optimize,
            .imports = &.{.{ .name = "links_chart", .module = module }},
        }),
    });
}

/// The measuring program (src/measure/), made from the deck's library and the unit's
/// devices as the deck program is: what the deck's hot paths cost, read by hand on the unit. For the deck alone, with
/// the deck's mode and its symbols: a reading is of the code the deck program runs.
pub fn measure(b: *std.Build, library: *std.Build.Module, devices_module: *std.Build.Module, os_module: *std.Build.Module, board_module: *std.Build.Module) *std.Build.Step.Compile {
    return b.addExecutable(.{
        .name = "measure",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/measure/main.zig"),
            .target = library.resolved_target,
            .optimize = library.optimize,
            .imports = &.{ .{ .name = "deck", .module = library }, .{ .name = "devices", .module = devices_module }, .{ .name = "os", .module = os_module }, .{ .name = "board", .module = board_module } },
        }),
    });
}

/// The jog's replay (tools/jog-replay/replay.zig): a deck's trace through the deck's own
/// tracker, platter and deck, made of the deck's library and the unit's devices as the
/// deck program is, for the machine the build runs on, whatever its system, so that a
/// change is tried against a recorded hand where it is made.
pub fn jogReplay(b: *std.Build, library: *std.Build.Module, devices_module: *std.Build.Module) *std.Build.Step.Compile {
    return b.addExecutable(.{
        .name = "jog-replay",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tools/jog-replay/replay.zig"),
            .target = library.resolved_target,
            .optimize = library.optimize,
            .imports = &.{ .{ .name = "deck", .module = library }, .{ .name = "devices", .module = devices_module } },
        }),
    });
}

/// What a machine test asks of the emulator's runner (tests/emulator/far.zig), over the
/// kernel's calls, the board's numbers, the unit's devices and the deck's library, by which a
/// case sees that the runner has done what was asked and seats a deck's threads, for the target the tests are built for.
pub fn far(b: *std.Build, os_module: *std.Build.Module, board_module: *std.Build.Module, library: *std.Build.Module, devices_module: *std.Build.Module) *std.Build.Module {
    return b.createModule(.{
        .root_source_file = b.path("tests/emulator/far.zig"),
        .target = os_module.resolved_target,
        .optimize = os_module.optimize,
        .imports = &.{ .{ .name = "os", .module = os_module }, .{ .name = "board", .module = board_module }, .{ .name = "deck", .module = library }, .{ .name = "devices", .module = devices_module } },
    });
}

/// The board's numbers that more than one program reads (src/board/), for one target and mode.
pub fn board(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) *std.Build.Module {
    return b.createModule(.{
        .root_source_file = b.path("src/board/root.zig"),
        .target = target,
        .optimize = optimize,
    });
}

/// The supervisor's module, PID 1: over the kernel's calls and the board's numbers, the same
/// two modules the deck program is made of. `strip` is for the build that is installed on
/// the deck; the tests are made of an instance with its symbols. That second instance is a
/// workaround: Zig 0.17.1's LLVM backend stops (SEGV, and nothing said) when a function of a
/// stripped module inlines an `inline fn` of a module that is not stripped. The standard
/// library takes the root module's setting, a test's root has its symbols, and the supervisor
/// calls inline functions of the standard library (`std.mem.readInt`, in reading the
/// identity): so a stripped supervisor under a test cannot be compiled.
///
/// Whether a Zig still has the fault is one command. With a.zig holding
///     pub inline fn g(x: u32) u32 {
///         return x;
///     }
/// and b.zig holding
///     const a = @import("a");
///     test {
///         _ = a.g(1);
///     }
/// this exits 139 with nothing said on 0.17.1, and 0 where it is fixed:
///     zig test --test-no-exec -fstrip --dep a -Mroot=b.zig -fno-strip -Ma=a.zig
/// The workaround goes with the first Zig in which that compiles: whoever raises the version
/// runs it, and when it passes has the tests made of the instance that is installed.
///
/// On the deck
/// it keeps the safety checks on as every build for the deck does: a fault in the first program is then a
/// named stop and a watchdog reset, not undefined behaviour. That costs size (a
/// supervisor of this kind measured 80 KB without the checks and 285 KB with them); the root
/// image has about 3 MB of room, and size is looked at as a whole when that runs short.
pub fn supervisorModule(b: *std.Build, os_module: *std.Build.Module, board_module: *std.Build.Module, strip: bool) *std.Build.Module {
    return b.createModule(.{
        .root_source_file = b.path("src/supervisor/main.zig"),
        .target = os_module.resolved_target,
        .optimize = os_module.optimize,
        .strip = if (strip) true else null,
        .imports = &.{
            .{ .name = "os", .module = os_module },
            .{ .name = "board", .module = board_module },
        },
    });
}

pub fn supervisor(b: *std.Build, module: *std.Build.Module) *std.Build.Step.Compile {
    return b.addExecutable(.{ .name = "supervisor", .root_module = module });
}

/// The unit's tools' library, for one target and mode: what the maintenance program is made of
/// beside the unit's devices. Its package makes it for the unit alone.
pub fn tools(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) *std.Build.Module {
    return b.createModule(.{
        .root_source_file = b.dependency("zlktr_tools", .{}).path("src/root.zig"),
        .target = target,
        .optimize = optimize,
    });
}

/// The maintenance program's library (src/maintenance/), the recovery system's menu, over the same
/// modules the deck's is made of and the unit's tools' library.
pub fn maintenanceLibrary(b: *std.Build, core_module: *std.Build.Module, os_module: *std.Build.Module, board_module: *std.Build.Module, config_module: *std.Build.Module, devices_module: *std.Build.Module) *std.Build.Module {
    return b.createModule(.{
        .root_source_file = b.path("src/maintenance/root.zig"),
        .target = core_module.resolved_target,
        .optimize = core_module.optimize,
        .imports = &.{
            .{ .name = "zlktr_core", .module = core_module },
            .{ .name = "zlktr_tools", .module = tools(b, core_module.resolved_target.?, core_module.optimize.?) },
            .{ .name = "os", .module = os_module },
            .{ .name = "board", .module = board_module },
            .{ .name = "config", .module = config_module },
            .{ .name = "devices", .module = devices_module },
        },
    });
}

/// The maintenance program over its library.
pub fn maintenance(b: *std.Build, library: *std.Build.Module, os_module: *std.Build.Module, strip: bool) *std.Build.Step.Compile {
    return b.addExecutable(.{
        .name = "maintenance",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/maintenance/main.zig"),
            .target = library.resolved_target,
            .optimize = library.optimize,
            .strip = strip,
            .imports = &.{ .{ .name = "maintenance", .module = library }, .{ .name = "os", .module = os_module } },
        }),
    });
}

/// The recovery image's own tools (`recovery.unit_tools`): programs of the unit's tools'
/// package, which builds them for the deck with their safety checks on, stripped.
pub fn recoveryTools(b: *std.Build) [recovery.unit_tools.len]*std.Build.Step.Compile {
    const package = b.dependency("zlktr_tools", .{});
    var made: [recovery.unit_tools.len]*std.Build.Step.Compile = undefined;
    for (recovery.unit_tools, &made) |name, *tool| tool.* = package.artifact(name);
    return made;
}
