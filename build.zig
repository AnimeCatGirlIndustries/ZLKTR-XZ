//! Every program for the XDJ-XZ: the deck program and the supervisor, each under
//! src/<program>/, and the recovery image's tools, which are the unit's tools' package's.
//! Targets and steps only; how each program is put together is zbuild/program.zig, the
//! machines are zbuild/target.zig, zlktr-core is found by zbuild/core.zig, and the tests are
//! the catalog in zbuild/tests.zig.
//!
//!   zig build                 everything and every test compiled, for the host and the
//!                             deck; the deck's programs installed under the prefix. Runs
//!                             nothing
//!   zig build check           the same, nothing installed
//!   zig build fmt             zig fmt --check over the sources
//!   zig build run -- ARGS     the deck program on this machine (Linux)
//!   zig build deck            the deck program's two builds, installed
//!   zig build tools           the supervisor and the recovery image's tools, installed
//!   zig build probes          the probes, built for the deck, installed: run by hand on the
//!                             unit, in no image but the probe image
//!   zig build measure         the measuring program, for the deck, installed: run by hand
//!   zig build net-deck        the deck's network and disk threads as a program for the
//!                             host, installed: what the umbrella runs the desktop against
//!   zig build jog-replay      a deck's trace replayed on this machine, the deck's own code:
//!                             pass -- TRACE and any THRESHOLD=VALUE (tools/jog-replay/)
//!                             on the unit, never part of a root image
//!
//! The test suites. `zig build check` builds them and runs nothing, `test-deck-compile` the
//! deck's alone, and `-Dtest-filter=TEXT` narrows any of them to the tests whose names hold
//! TEXT:
//!
//!   zig build test            pure and system, on the host's processor, and the pure tests
//!                             built for the deck's processor: the everyday check
//!   zig build test-pure       the tests that need nothing of the kernel
//!   zig build test-pure-deck  the same, built for the deck's processor (32-bit), in an ARMv7
//!                             container: a pure change needs no emulator
//!   zig build test-system     the tests that call the kernel
//!   zig build test-deck       every test, the machine tests with them, built for the deck
//!                             (32-bit), on the emulator's machine: only when asked for,
//!                             and run every time it is asked. It says what it did in
//!                             one line
//!
//! The utility root image, only when asked for (zbuild/root.zig; Docker, the SSH keys' file,
//! and the pinned Alpine packages, from their store or the network: zbuild/apk.zig):
//!
//!   zig build root            the image and its manifest, installed
//!   zig build root-publish    the same, copied to the root store under its SHA-256
//!
//! The system volume, the root on the unit's flash, made from that image and only when asked
//! for (zbuild/system.zig; what the root image needs, and the UBI tools' packages):
//!
//!   zig build system-volume           the UBIFS image and its manifest, installed
//!   zig build system-volume-publish   the same, copied to the root store under its SHA-256
//!
//! The recovery root image, what the unit boots into for a write to its flash, only when
//! asked for (zbuild/recovery.zig; what the utility root image needs):
//!
//!   zig build recovery-root           the image and its manifest, installed
//!   zig build recovery-root-publish   the same, copied to the root store under its SHA-256
//!
//! The probe image, what the unit boots into for the charting probe, only when asked for
//! (zbuild/probe.zig; what the utility root image needs):
//!
//!   zig build probe-root              the image and its manifest, installed
//!   zig build probe-root-publish      the same, copied to the root store under its SHA-256
//!
//! A host suite runs in the test container (zbuild/container.zig) and needs Docker. Neither
//! `zig build` nor `zig build test` starts the emulator.
//!
//! What is installed, under the prefix (zig-out/ unless --prefix says otherwise):
//!
//!   bin/deck                  the deck program's test build: safety checks, debug information
//!   release/bin/deck          its release build: safety checks, stripped
//!   sbin/<tool>               each tool, small and stripped
//!   probes/<probe>            by `zig build probes`: each probe, for the deck
//!   measure/measure           by `zig build measure`: the measuring program
//!   tests/net-deck            by `zig build net-deck`: the deck's network and disk threads, for the host
//!   root/utility/             by `zig build root`: initramfs.cpio.gz and manifest.json
//!   root/system/              by `zig build system-volume`: system.ubifs and manifest.json
//!   root/recovery/            by `zig build recovery-root`: initramfs.cpio.gz and manifest.json
//!   root/probe/               by `zig build probe-root`: initramfs.cpio.gz and manifest.json
const std = @import("std");
const target = @import("zbuild/target.zig");
const program = @import("zbuild/program.zig");
const core = @import("zbuild/core.zig");
const tests = @import("zbuild/tests.zig");
const container = @import("zbuild/container.zig");
const emulator = @import("zbuild/emulator.zig");
const root = @import("zbuild/root.zig");
const recovery = @import("zbuild/recovery.zig");
const probe = @import("zbuild/probe.zig");
const system = @import("zbuild/system.zig");
const stick = @import("zbuild/stick.zig");
const encoded = @import("zbuild/encoded.zig");
const apk = @import("zbuild/apk.zig");

pub fn build(b: *std.Build) void {
    const host = target.host(b);
    const host_optimize = b.standardOptimizeOption(.{});
    const deck = target.deck(b);
    const filters = b.option([]const []const u8, "test-filter", "Run only the tests whose names hold this text") orelse &.{};

    const check = b.step("check", "Compile every program and every test for the host and the deck");

    // ---- core and the unit's tools are the commits build.zig.zon names, or with --fork a
    // checkout: an image for a unit is refused of a fork (zbuild/core.zig)
    const core_unpinned = b.option(bool, "core-unpinned", "Make an image for a unit of a forked core or forked tools (a trial)") orelse false;
    const core_refused = core.refused(b, core_unpinned);
    const core_pinned = if (core_unpinned) null else core.pinned(b);

    // ---- what the programs are made of: one module per target, shared by every build
    const host_os = program.os(b, host, host_optimize);
    const deck_os = program.os(b, deck, target.deck_optimize);
    const host_board = program.board(b, host, host_optimize);
    const deck_board = program.board(b, deck, target.deck_optimize);
    // zlktr-core, once a target: the screen and the deck's library both import it, its
    // drawing library (`zlktr_core.draw`) among it
    const host_core = core.module(b, host, host_optimize);
    const deck_core = core.module(b, deck, target.deck_optimize);
    // the build's version, read from git once a build and compiled into both
    const build_version = program.version(b);
    // the deck's numbers
    const host_config = program.config(b, host_core);
    const deck_config = program.config(b, deck_core);
    // the unit's devices
    const host_devices = program.devices(b, host_core, host_os, host_board, host_config);
    const deck_devices = program.devices(b, deck_core, deck_os, deck_board, deck_config);
    const host_library = program.deckLibrary(b, host_core, host_os, host_board, host_config, host_devices, build_version);
    const deck_library = program.deckLibrary(b, deck_core, deck_os, deck_board, deck_config, deck_devices, build_version);

    // ---- the deck program
    const host_deck = program.deck(b, host_library, host_os, false);
    const deck_test_build = program.deck(b, deck_library, deck_os, false);
    const deck_release = program.deck(b, deck_library, deck_os, true);
    check.dependOn(&host_deck.step);
    check.dependOn(&deck_test_build.step);
    check.dependOn(&deck_release.step);

    const install_deck = b.step("deck", "Install the deck program's test and release builds");
    install_deck.dependOn(&b.addInstallArtifact(deck_test_build, .{}).step);
    install_deck.dependOn(&b.addInstallArtifact(deck_release, .{
        .dest_dir = .{ .override = .{ .custom = "release/bin" } },
    }).step);

    const run = b.addRunArtifact(host_deck);
    run.addPassthruArgs();
    b.step("run", "Run the deck program on this machine (pass -- its arguments)").dependOn(&run.step);

    // ---- the probes (src/probes/): programs run by hand on the unit, in the probe
    // image alone. Compiled with everything else, so that one cannot rot; installed only when asked
    const host_chart = program.linksChartModule(b, host_library, host_devices, host_os, host_board);
    const deck_chart = program.linksChartModule(b, deck_library, deck_devices, deck_os, deck_board);
    const deck_chart_program = program.linksChart(b, deck_chart);
    check.dependOn(&program.linksChart(b, host_chart).step);
    check.dependOn(&deck_chart_program.step);
    const install_probes = b.step("probes", "Install the probes, built for the deck, under probes/");
    install_probes.dependOn(&b.addInstallArtifact(deck_chart_program, .{
        .dest_dir = .{ .override = .{ .custom = "probes" } },
    }).step);

    // ---- the jog's replay (tools/jog-replay/): a deck's trace through the deck's own code on
    // the machine the build runs on, whatever its system. Compiled with everything so that it
    // cannot rot; `zig build jog-replay -- TRACE [THRESHOLD=VALUE ...]` runs it, its trace on
    // standard output
    const native = b.graph.host;
    const native_core = core.module(b, native, .ReleaseSafe);
    // The jog's pure modules on the native host: core's tracker, platter, deck model and
    // control, this program's jog view, lights and deck (src/deck/jog_tests.zig), and a jog's
    // reply, its display's records and the lights' carriers (src/devices/jog_tests.zig). The same
    // cases remain reachable in the complete Linux suites.
    // Core's cases are chosen by its namespaces' names, about 150 of them: a summary with far
    // fewer means core renamed one.
    const jog_tests = b.step("test-jog", "Run native jog tests: core's tracker, platter and deck model, the reply, display and deck");
    const native_board = program.board(b, native, .ReleaseSafe);
    const native_config = program.config(b, native_core);
    const native_os = program.os(b, native, .ReleaseSafe);
    const core_jog_filters: []const []const u8 = if (filters.len != 0) filters else &.{ "jog.", "deck.", "control." };
    jog_tests.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = native_core, .filters = core_jog_filters })).step);
    const native_devices = program.devices(b, native_core, native_os, native_board, native_config);
    const jog_parts = [_]struct { root: []const u8, devices: ?*std.Build.Module }{
        .{ .root = "src/devices/jog_tests.zig", .devices = null },
        .{ .root = "src/deck/jog_tests.zig", .devices = native_devices },
    };
    for (jog_parts) |part| {
        const module = b.createModule(.{
            .root_source_file = b.path(part.root),
            .target = native,
            .optimize = .ReleaseSafe,
        });
        module.addImport("board", native_board);
        module.addImport("zlktr_core", native_core);
        module.addImport("config", native_config);
        module.addImport("os", native_os);
        if (part.devices) |module_devices| module.addImport("devices", module_devices);
        jog_tests.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = module, .filters = filters })).step);
    }

    const native_library = program.deckLibrary(b, native_core, native_os, native_board, native_config, native_devices, build_version);
    const jog_replay = program.jogReplay(b, native_library, native_devices);
    check.dependOn(&jog_replay.step);
    // the replay's own cases, run here and with the pure tests
    const replay_tests = b.addTest(.{ .root_module = jog_replay.root_module, .filters = filters });
    jog_tests.dependOn(&b.addRunArtifact(replay_tests).step);
    const run_replay = b.addRunArtifact(jog_replay);
    run_replay.addPassthruArgs();
    b.step("jog-replay", "Replay a deck's trace on this machine (pass -- the trace and any thresholds)").dependOn(&run_replay.step);

    // ---- the measuring program (src/measure/): compiled with everything so that it cannot
    // rot, installed only when asked for, and in no root image
    const deck_measure = program.measure(b, deck_library, deck_devices, deck_os, deck_board);
    check.dependOn(&deck_measure.step);
    b.step("measure", "Install the measuring program, built for the deck").dependOn(&b.addInstallArtifact(deck_measure, .{
        .dest_dir = .{ .override = .{ .custom = "measure" } },
    }).step);

    // ---- the supervisor
    const install_tools = b.step("tools", "Install the supervisor and the recovery image's tools");
    const host_supervisor = program.supervisorModule(b, host_os, host_board, false);
    const deck_supervisor = program.supervisorModule(b, deck_os, deck_board, false);
    const deck_supervisor_installed = program.supervisor(b, program.supervisorModule(b, deck_os, deck_board, true));
    check.dependOn(&program.supervisor(b, host_supervisor).step);
    install_tools.dependOn(&b.addInstallArtifact(deck_supervisor_installed, .{
        .dest_dir = .{ .override = .{ .custom = "sbin" } },
    }).step);

    // ---- the recovery image's own tools, the unit's tools' package's: installed with the
    // supervisor, and in no root but the recovery image
    const recovery_tools = program.recoveryTools(b);
    for (recovery_tools) |tool| {
        check.dependOn(&tool.step);
        install_tools.dependOn(&b.addInstallArtifact(tool, .{ .dest_dir = .{ .override = .{ .custom = "sbin" } } }).step);
    }
    // ---- the maintenance program, in the recovery image alone
    const host_maintenance = program.maintenanceLibrary(b, host_core, host_os, host_board, host_config, host_devices);
    const deck_maintenance = program.maintenanceLibrary(b, deck_core, deck_os, deck_board, deck_config, deck_devices);
    const deck_maintenance_program = program.maintenance(b, deck_maintenance, deck_os, true);
    check.dependOn(&program.maintenance(b, host_maintenance, host_os, false).step);
    check.dependOn(&deck_maintenance_program.step);
    b.step("maintenance", "Install the maintenance program, built for the deck").dependOn(&b.addInstallArtifact(deck_maintenance_program, .{
        .dest_dir = .{ .override = .{ .custom = "release/bin" } },
    }).step);

    // what the recovery root image is made from, with the owner's keys and with the
    // emulator's start's
    const recovery_parts: recovery.Parts = .{ .supervisor = deck_supervisor_installed, .maintenance = deck_maintenance_program, .unit_tools = recovery_tools };
    const probe_parts: probe.Parts = .{ .supervisor = deck_supervisor_installed, .chart = deck_chart_program };

    // ---- the test suites on the host's processor (zbuild/tests.zig, zbuild/container.zig)
    const host_far = program.far(b, host_os, host_board, host_library, host_devices);
    const host_tests = tests.compile(b, .{ .os = host_os, .board = host_board, .zlktr_core = host_core, .devices = host_devices, .deck = host_library, .supervisor = host_supervisor, .maintenance = host_maintenance, .far = host_far, .links_chart = host_chart }, filters, .host);
    const all = b.step("test", "Run the pure and the system tests on the host's processor");
    for (std.enums.values(tests.Kind)) |kind| {
        if (!kind.onHost()) continue;
        const of_kind = ofKind(b, kind, host_tests);
        const suite = b.step(b.fmt("test-{t}", .{kind}), b.fmt("Run the {t} tests on the host's processor", .{kind}));
        suite.dependOn(&container.run(b, host, of_kind).step);
        for (of_kind) |t| check.dependOn(&t.step);
        if (kind == .pure) {
            // and the build's own tools', which run where they do: on this machine
            for ([_]*std.Build.Step.Compile{ emulator.runnerTests(b), root.toolTests(b), system.layoutTests(b), stick.toolTests(b), encoded.toolTests(b), apk.toolTests(b), replay_tests }) |tool_tests| {
                suite.dependOn(&b.addRunArtifact(tool_tests).step);
                check.dependOn(&tool_tests.step);
            }
            // and the decoders against the reference encoders' files, which only running
            // makes (zbuild/encoded.zig: Docker, and the network for a pinned package not in the store)
            const checker = encoded.check(b, host, host_core, host_library);
            check.dependOn(&checker.step);
            suite.dependOn(&encoded.run(b, host, checker).step);
        }
        all.dependOn(suite);
    }

    // ---- the deck's network and disk threads as a program (tests/system/deck/net_deck.zig), for a desktop
    // that is a program of its own. In no suite and no image; compiled with everything so that
    // it cannot rot, installed only when asked for
    const net_deck = b.addExecutable(.{ .name = "net-deck", .root_module = b.createModule(.{
        .root_source_file = b.path("tests/system/deck/net_deck.zig"),
        .target = host,
        .optimize = host_optimize,
        .imports = &.{ .{ .name = "os", .module = host_os }, .{ .name = "deck", .module = host_library }, .{ .name = "far", .module = host_far } },
    }) });
    check.dependOn(&net_deck.step);
    b.step("net-deck", "Install the deck's network and disk threads as a program for the host (Linux), under tests/").dependOn(&b.addInstallArtifact(net_deck, .{
        .dest_dir = .{ .override = .{ .custom = "tests" } },
    }).step);

    // ---- the same tests built for the deck, on the emulator's machine (zbuild/emulator.zig)
    const area_names = b.option([]const []const u8, "test-area", "Run on the emulator only the binaries of this area (" ++ tests.Area.all_names ++ "); as many as wanted") orelse &.{};
    const deck_far = program.far(b, deck_os, deck_board, deck_library, deck_devices);
    const deck_tests = tests.compile(b, .{ .os = deck_os, .board = deck_board, .zlktr_core = deck_core, .devices = deck_devices, .deck = deck_library, .supervisor = deck_supervisor, .maintenance = deck_maintenance, .far = deck_far, .links_chart = deck_chart }, filters, .deck);
    // the pure tests built for the deck's processor, in an ARMv7 container: what a 32-bit
    // build changes of a pure test is seen without the emulator
    const pure_on_deck = b.step("test-pure-deck", "Run the pure tests built for the deck's processor (32-bit), in an ARMv7 container");
    pure_on_deck.dependOn(&container.run(b, deck, ofKind(b, .pure, deck_tests)).step);
    all.dependOn(pure_on_deck);
    const on_deck = b.step("test-deck", "Run the system and machine tests, built for the deck, on the emulator's machine");
    const on_deck_compile = b.step("test-deck-compile", "Compile every test for the deck, and the emulator's test initramfs");
    if (tests.Area.chosen(area_names)) |areas| {
        emulator.suite(b, .{ .os = deck_os, .board = deck_board, .far = deck_far, .tests = deck_tests, .supervisor = deck_supervisor_installed, .deck = deck_release, .maintenance = deck_maintenance, .recovery = recovery_parts, .areas = areas, .filters = filters }, on_deck, on_deck_compile);
    } else {
        // an area there is none of: nothing is run for it, and nothing is built as if it were asked for
        const no_area = b.addFail("-Dtest-area names no area; the areas are " ++ tests.Area.all_names);
        on_deck.dependOn(&no_area.step);
        on_deck_compile.dependOn(&no_area.step);
    }
    check.dependOn(on_deck_compile);

    // ---- the root images with the owner's keys (zbuild/root.zig): only when asked for.
    // The utility root, and the system volume made from it (zbuild/system.zig)
    const roots = root.owner(b);
    system.steps(b, root.steps(b, roots, root.utility(b, deck_supervisor_installed, deck_release), core_refused, core_pinned), core_refused, core_pinned);

    // ---- the recovery root (zbuild/recovery.zig): only when asked for
    _ = root.steps(b, roots, recovery.description(b, recovery_parts), core_refused, core_pinned);

    // ---- the probe root (zbuild/probe.zig): only when asked for
    _ = root.steps(b, roots, probe.description(b, probe_parts), core_refused, core_pinned);

    // ---- the emulator's stick image (zbuild/stick.zig): only when asked for
    stick.steps(b);

    // ---- format
    const fmt = b.addFmt(.{ .paths = &.{ b.path("build.zig"), b.path("build.zig.zon"), b.path("zbuild"), b.path("src"), b.path("tests"), b.path("tools") }, .check = true });
    b.step("fmt", "Check the sources' format (zig fmt --check)").dependOn(&fmt.step);

    // ---- the default: everything compiles, and what a root image takes is installed
    b.getInstallStep().dependOn(install_deck);
    b.getInstallStep().dependOn(install_tools);
    b.default_step.dependOn(check);
}

/// The test binaries of one kind, from one target's.
fn ofKind(b: *std.Build, kind: tests.Kind, compiled: []const tests.Compiled) []const *std.Build.Step.Compile {
    var chosen: std.ArrayList(*std.Build.Step.Compile) = .empty;
    for (compiled) |c| {
        if (c.spec.kind == kind) chosen.append(b.allocator, c.binary) catch @panic("OOM");
    }
    return chosen.items;
}
