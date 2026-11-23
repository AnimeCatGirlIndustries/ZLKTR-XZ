//! The one way a test binary built for the deck is run: on the emulator's machine, a whole
//! 32-bit ARM system on our own kernel. Run only when asked for (zig build test-deck): it
//! takes a place of the emulator's lease and tens of seconds.
//!
//! Two starts of the machine, each on the kernel kernel.lock names and an initramfs made
//! here, with no root image and no network. tools/emu_test.zig starts each, reads its
//! console and stops it.
//!
//! Each start's run directory is made beside the projects, in `.run/zlktr-xz/`: on the
//! projects' own disk, and under a path short enough for the machine's sockets from the main
//! checkout and from a worktree alike, which a path inside a worktree is not.
//!
//!   the tests   the test binaries and one init that runs them (tests/emulator/init.zig)
//!   the boot    the supervisor as the machine's first program, with a stand-in for the
//!               deck program (tests/emulator/standin_deck.zig): what it says as it carries
//!               out its plan and supervises, and then, the power switch moved off, as it
//!               stops its program and turns the machine off
//!
//! Only the kernel's `utility` variant is booted here; the `release` kernel of the same build
//! is not exercised by this suite.
//!
//! It runs every time it is asked for, and says what it did in a line a start: a pass is
//! always of this checkout on the emulator and the kernel as they are now, never one kept
//! from before.
const std = @import("std");
const sibling = @import("sibling.zig");
const program_parts = @import("program.zig");

/// What the supervisor says on the console, in this order, when it is the first program of
/// the emulator's machine with the stand-in as its program and nothing else in the root,
/// while the power switch is on: its plan carried out (the link's command is not there to
/// run), what wakes its loop opened, and a service that cannot be run started again after
/// its policy's first delay and then its second.
const boot_says = [_][]const u8{
    "supervisor: cannot run ip",
    "supervisor: the loop wakes on child exits and the power switch's key",
    "supervisor: udhcpc exited with status 127",
    "supervisor: udhcpc failed; restart in 500 ms",
    "supervisor: udhcpc failed; restart in 1000 ms",
};

/// What it says once the power switch has gone off: the program told to stop, its end as
/// a stop that was asked for, and the kernel asked to power off.
const boot_off_says = [_][]const u8{
    "supervisor: the power switch is off: the program is told to stop",
    "supervisor: deck exited with status 0",
    "supervisor: stopped: the kernel is asked to power off",
};

/// And what others say, each in its own time: the program that it runs, and that it was
/// told to stop; the kernel's link driver that it saw the switch on and then off.
const boot_also = [_][]const u8{
    "standin: started",
    "standin: told to stop",
    "the power switch is on",
    "the power switch is off",
};

/// Makes `run_step` run `tests` on the emulator's machine and then boot `supervisor` there,
/// and `compile_step` build everything those need and start nothing. `tests`, `supervisor`
/// and `os` are built for the deck. `wait` is how long a start may queue for a place of the
/// emulator's lease, in seconds, the runner saying that it waits; 0 is refused at once when
/// none is free.
pub fn suite(
    b: *std.Build,
    os: *std.Build.Module,
    tests: []const *std.Build.Step.Compile,
    supervisor: *std.Build.Step.Compile,
    wait: u32,
    run_step: *std.Build.Step,
    compile_step: *std.Build.Step,
) void {
    const init = program(b, "init", "tests/emulator/init.zig", os);
    const standin = program(b, "deck", "tests/emulator/standin_deck.zig", os);
    const runner = runnerProgram(b);

    // the tests: the init, each test binary, their names in the catalog's order, and the
    // stand-in for the tests that start a program
    const pack = b.addRunArtifact(tool(b, "initramfs", "tools/initramfs.zig"));
    const tests_initramfs = pack.addOutputFileArg("tests.cpio");
    pack.addPrefixedArtifactArg("init=", init);
    var list: std.ArrayList(u8) = .empty;
    for (tests) |t| {
        pack.addPrefixedArtifactArg(b.fmt("tests/{s}=", .{t.name}), t);
        list.appendSlice(b.allocator, t.name) catch @panic("OOM");
        list.append(b.allocator, '\n') catch @panic("OOM");
    }
    pack.addArg(b.fmt("tests.list:={s}", .{list.items}));
    pack.addPrefixedArtifactArg("fixtures/deck=", standin);
    const run_tests = start(b, runner, tests_initramfs, wait);
    for (tests) |t| run_tests.addArg(t.name);

    // the boot: the supervisor as /init, the stand-in where the plan has the program
    const pack_boot = b.addRunArtifact(tool(b, "initramfs", "tools/initramfs.zig"));
    const boot_initramfs = pack_boot.addOutputFileArg("boot.cpio");
    pack_boot.addPrefixedArtifactArg("init=", supervisor);
    pack_boot.addPrefixedArtifactArg("usr/bin/deck=", standin);
    const run_boot = start(b, runner, boot_initramfs, wait);
    for (boot_says) |text| run_boot.addArgs(&.{ "--says", text });
    for (boot_off_says) |text| run_boot.addArgs(&.{ "--off-says", text });
    for (boot_also) |text| run_boot.addArgs(&.{ "--also", text });
    // one start at a time: each takes a place of the lease
    run_boot.step.dependOn(&run_tests.step);

    run_step.dependOn(&run_tests.step);
    run_step.dependOn(&run_boot.step);
    compile_step.dependOn(&pack.step);
    compile_step.dependOn(&pack_boot.step);
    compile_step.dependOn(&runner.step);
}

/// One start of the machine on an initramfs, by the runner.
fn start(b: *std.Build, runner: *std.Build.Step.Compile, initramfs: std.Build.LazyPath, wait: u32) *std.Build.Step.Run {
    const run = b.addRunArtifact(runner);
    run.addArg("--lock");
    run.addFileArg(b.path("kernel.lock"));
    run.addArgs(&.{ "--xzk", b.pathJoin(&.{ sibling.project(b, "xz-linux"), "xz" }) });
    run.addArgs(&.{ "--xz-emu", b.pathJoin(&.{ sibling.project(b, "xz-emu"), ".venv", "bin", "xz-emu" }) });
    run.addArgs(&.{ "--runs", b.pathJoin(&.{ sibling.directory(b), ".run", "zlktr-xz" }) });
    run.addArg("--initramfs");
    run.addFileArg(initramfs);
    run.addArgs(&.{ "--wait", b.fmt("{d}", .{wait}) });
    // its own output is the report, and it is never a pass kept from an earlier run
    run.stdio = .inherit;
    return run;
}

/// The runner's own tests, of how it reads a console: run on the machine the build runs on,
/// where the runner runs.
pub fn runnerTests(b: *std.Build) *std.Build.Step.Compile {
    return b.addTest(.{ .name = "emu_test", .root_module = runnerProgram(b).root_module });
}

/// The runner: a tool of the build, over the board's numbers, since it stands at the far end
/// of the machine's microcontroller links and must agree with the programs about them
/// without being made of one.
fn runnerProgram(b: *std.Build) *std.Build.Step.Compile {
    const runner = tool(b, "emu_test", "tools/emu_test.zig");
    runner.root_module.addImport("board", program_parts.board(b, b.graph.host, .Debug));
    return runner;
}

/// A program of the emulator's machine that is not shipped: built for the deck, over os.
fn program(b: *std.Build, name: []const u8, source: []const u8, os: *std.Build.Module) *std.Build.Step.Compile {
    return b.addExecutable(.{
        .name = name,
        .root_module = b.createModule(.{
            .root_source_file = b.path(source),
            .target = os.resolved_target,
            .optimize = os.optimize,
            .imports = &.{.{ .name = "os", .module = os }},
        }),
    });
}

/// A tool of the build: it runs on the machine the build runs on.
fn tool(b: *std.Build, name: []const u8, source: []const u8) *std.Build.Step.Compile {
    return b.addExecutable(.{
        .name = name,
        .root_module = b.createModule(.{
            .root_source_file = b.path(source),
            .target = b.graph.host,
            .optimize = .Debug,
        }),
    });
}
