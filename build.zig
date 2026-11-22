//! Every program for the XDJ-XZ: the deck program, the supervisor and the recovery tools,
//! each under src/<program>/. Targets and steps only; how each program is put together is
//! zbuild/program.zig, the machines are zbuild/target.zig, zlktr-core is found by
//! zbuild/core.zig, and the tests are the catalog in zbuild/tests.zig.
//!
//!   zig build                 everything and every test compiled, for the host and the
//!                             deck; the deck's programs installed under the prefix. Runs
//!                             nothing
//!   zig build check           the same, nothing installed
//!   zig build fmt             zig fmt --check over the sources
//!   zig build run -- ARGS     the deck program on this machine (Linux)
//!   zig build deck            the deck program's two builds, installed
//!   zig build tools           the supervisor and the recovery tools, installed
//!
//! The test suites. Each has a `-compile` twin that builds it and runs nothing, and
//! `-Dtest-filter=TEXT` narrows any of them to the tests whose names hold TEXT:
//!
//!   zig build test            pure and system, on the host's processor: the everyday check
//!   zig build test-pure       the tests that need nothing of the kernel
//!   zig build test-system     the tests that call the kernel
//!
//! A host suite runs in the test container (zbuild/container.zig) and needs Docker.
//!
//! What is installed, under the prefix (zig-out/ unless --prefix says otherwise):
//!
//!   bin/deck                  the deck program's test build: safety checks, debug information
//!   release/bin/deck          its release build: safety checks, stripped
//!   sbin/<tool>               each tool, small and stripped
const std = @import("std");
const target = @import("zbuild/target.zig");
const program = @import("zbuild/program.zig");
const tests = @import("zbuild/tests.zig");
const container = @import("zbuild/container.zig");

pub fn build(b: *std.Build) void {
    const host = target.host(b);
    const host_optimize = b.standardOptimizeOption(.{});
    const deck = target.deck(b);
    const filters = b.option([]const []const u8, "test-filter", "Run only the tests whose names hold this text") orelse &.{};

    const check = b.step("check", "Compile every program and every test for the host and the deck");

    // ---- what the programs are made of: one module per target, shared by every build
    const host_os = program.os(b, host, host_optimize);
    const deck_os = program.os(b, deck, target.deck_optimize);
    const host_library = program.deckLibrary(b, host, host_optimize, host_os);
    const deck_library = program.deckLibrary(b, deck, target.deck_optimize, deck_os);

    // ---- the deck program
    const host_deck = program.deck(b, host_library, false);
    const deck_test_build = program.deck(b, deck_library, false);
    const deck_release = program.deck(b, deck_library, true);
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

    // ---- the system tools
    const install_tools = b.step("tools", "Install the supervisor and the recovery tools");
    for (program.tools) |t| {
        const on_deck = program.tool(b, t, deck, program.tool_deck_optimize, true);
        check.dependOn(&program.tool(b, t, host, host_optimize, false).step);
        check.dependOn(&on_deck.step);
        install_tools.dependOn(&b.addInstallArtifact(on_deck, .{
            .dest_dir = .{ .override = .{ .custom = "sbin" } },
        }).step);
    }

    // ---- the test suites on the host's processor (zbuild/tests.zig, zbuild/container.zig)
    const host_tests = tests.compile(b, .{ .os = host_os, .deck = host_library }, filters);
    const all = b.step("test", "Run the pure and the system tests on the host's processor");
    const all_compile = b.step("test-compile", "Compile the pure and the system tests for the host's processor");
    for (std.enums.values(tests.Kind)) |kind| {
        const of_kind = ofKind(b, kind, &host_tests);
        const suite = b.step(b.fmt("test-{t}", .{kind}), b.fmt("Run the {t} tests on the host's processor", .{kind}));
        const suite_compile = b.step(b.fmt("test-{t}-compile", .{kind}), b.fmt("Compile the {t} tests for the host's processor", .{kind}));
        suite.dependOn(&container.run(b, host, of_kind).step);
        for (of_kind) |t| suite_compile.dependOn(&t.step);
        all.dependOn(suite);
        all_compile.dependOn(suite_compile);
    }
    check.dependOn(all_compile);

    // ---- format
    const fmt = b.addFmt(.{ .paths = &.{ b.path("build.zig"), b.path("build.zig.zon"), b.path("zbuild"), b.path("src"), b.path("tests") }, .check = true });
    b.step("fmt", "Check the sources' format (zig fmt --check)").dependOn(&fmt.step);

    // ---- the default: everything compiles, and what a root image takes is installed
    b.getInstallStep().dependOn(install_deck);
    b.getInstallStep().dependOn(install_tools);
    b.default_step.dependOn(check);
}

/// The test binaries of one kind, from one target's.
fn ofKind(b: *std.Build, kind: tests.Kind, compiled: []const *std.Build.Step.Compile) []const *std.Build.Step.Compile {
    var chosen: std.ArrayList(*std.Build.Step.Compile) = .empty;
    for (tests.specs, compiled) |spec, t| {
        if (spec.kind == kind) chosen.append(b.allocator, t) catch @panic("OOM");
    }
    return chosen.items;
}
