//! Every program for the XDJ-XZ: the deck program, the supervisor and the recovery tools,
//! each under src/<program>/. Targets and steps only; how each program is put together is
//! zbuild/program.zig, the machines are zbuild/target.zig, and zlktr-core is found by
//! zbuild/core.zig.
//!
//!   zig build                 everything compiled for the host and the deck; the deck's
//!                             programs installed under the prefix (below)
//!   zig build test            the tests on this machine, which must be Linux (else run it
//!                             in a Linux container)
//!   zig build test-deck       the tests in the deck's 32-bit build (pass -fqemu off the deck)
//!   zig build check           everything and its tests compiled for the host and the deck,
//!                             nothing installed
//!   zig build fmt             zig fmt --check over the sources
//!   zig build run -- ARGS     the deck program on this machine (Linux)
//!   zig build deck            the deck program's two builds, installed
//!   zig build tools           the supervisor and the recovery tools, installed
//!
//! What is installed, under the prefix (zig-out/ unless --prefix says otherwise):
//!
//!   bin/deck                  the deck program's test build: safety checks, debug information
//!   release/bin/deck          its release build: safety checks, stripped
//!   sbin/<tool>               each tool, small and stripped
//!
//! The deck's tests are of the modules that are installed: what runs in a test is what ships.
const std = @import("std");
const target = @import("zbuild/target.zig");
const program = @import("zbuild/program.zig");

pub fn build(b: *std.Build) void {
    const host = target.host(b);
    const host_optimize = b.standardOptimizeOption(.{});
    const deck = target.deck(b);

    const tests = b.step("test", "Run the tests on this host");
    const deck_tests = b.step("test-deck", "Run the tests in the deck's 32-bit build (pass -fqemu off the deck)");
    const check = b.step("check", "Compile everything and its tests for the host and the deck");

    // ---- the kernel as the programs call it: one module per target
    const host_os = program.os(b, host, host_optimize);
    const deck_os = program.os(b, deck, target.deck_optimize);
    addTests(b, host_os, tests, check);
    addTests(b, deck_os, deck_tests, check);

    // ---- the deck program: one library per target, shared by every build made from it
    const host_library = program.deckLibrary(b, host, host_optimize, host_os);
    const deck_library = program.deckLibrary(b, deck, target.deck_optimize, deck_os);

    const host_deck = program.deck(b, host_library, false);
    const deck_test_build = program.deck(b, deck_library, false);
    const deck_release = program.deck(b, deck_library, true);

    addTests(b, host_library, tests, check);
    addTests(b, deck_library, deck_tests, check);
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
    b.step("run", "Run the deck program on this host (pass -- its arguments)").dependOn(&run.step);

    // ---- the system tools
    const install_tools = b.step("tools", "Install the supervisor and the recovery tools");
    for (program.tools) |t| {
        const on_host = program.tool(b, t, host, host_optimize, false);
        const on_deck = program.tool(b, t, deck, program.tool_deck_optimize, true);
        addTests(b, on_host.root_module, tests, check);
        addTests(b, on_deck.root_module, deck_tests, check);
        check.dependOn(&on_host.step);
        check.dependOn(&on_deck.step);
        install_tools.dependOn(&b.addInstallArtifact(on_deck, .{
            .dest_dir = .{ .override = .{ .custom = "sbin" } },
        }).step);
    }

    // ---- format
    const fmt = b.addFmt(.{ .paths = &.{ b.path("build.zig"), b.path("build.zig.zon"), b.path("zbuild"), b.path("src") }, .check = true });
    b.step("fmt", "Check the sources' format (zig fmt --check)").dependOn(&fmt.step);

    // ---- the default: everything compiles, and what a root image takes is installed
    b.getInstallStep().dependOn(install_deck);
    b.getInstallStep().dependOn(install_tools);
    b.default_step.dependOn(check);
}

/// A module's tests: run by `step`, and compiled by `check`.
fn addTests(b: *std.Build, module: *std.Build.Module, step: *std.Build.Step, check: *std.Build.Step) void {
    const compiled = b.addTest(.{ .root_module = module });
    step.dependOn(&b.addRunArtifact(compiled).step);
    check.dependOn(&compiled.step);
}
