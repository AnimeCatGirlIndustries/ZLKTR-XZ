//! The one way a test binary built for the deck is run: on the emulator's machine, a whole
//! 32-bit ARM system on our own kernel. Run only when asked for (zig build test-deck): it
//! takes a place of the emulator's lease and tens of seconds.
//!
//! The machine boots the kernel kernel.lock names on a test initramfs made here: the test
//! binaries and one init that runs them (tests/emulator/init.zig). No root image, no
//! network. tools/emu_test.zig starts it, reads its console and stops it.
//!
//! Only the kernel's `utility` variant is booted here; the `release` kernel of the same build
//! is not exercised by this suite.
//!
//! A suite that passed is not run again while what it was made of is unchanged: the test
//! binaries and the init, kernel.lock, the runner, and the emulator's QEMU build. A change to
//! the emulator's launcher or to the lease's project does not run it again, so a pass kept
//! from before is no proof against a new one of those.
const std = @import("std");
const sibling = @import("sibling.zig");

/// Makes `run_step` run `tests` on the emulator's machine, and `compile_step` build everything
/// that run needs and start nothing. `tests` are built for the deck, as is `os`. `wait` is how long the run may queue for a
/// place of the emulator's lease, in seconds; 0 is refused at once when none is free.
pub fn suite(b: *std.Build, os: *std.Build.Module, tests: []const *std.Build.Step.Compile, wait: u32, run_step: *std.Build.Step, compile_step: *std.Build.Step) void {
    const init = b.addExecutable(.{
        .name = "init",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tests/emulator/init.zig"),
            .target = os.resolved_target,
            .optimize = os.optimize,
            .single_threaded = true,
            .imports = &.{.{ .name = "os", .module = os }},
        }),
    });

    // the tools run on the machine the build runs on
    const pack = b.addRunArtifact(tool(b, "initramfs", "tools/initramfs.zig"));
    const initramfs = pack.addOutputFileArg("tests.cpio");
    pack.addArtifactArg(init);
    for (tests) |t| pack.addArtifactArg(t);

    const runner = tool(b, "emu_test", "tools/emu_test.zig");
    const emulator = sibling.project(b, "xz-emu");
    const run = b.addRunArtifact(runner);
    run.addArg("--lock");
    run.addFileArg(b.path("kernel.lock"));
    run.addArgs(&.{ "--xzk", b.pathJoin(&.{ sibling.project(b, "xz-linux"), "xz" }) });
    run.addArgs(&.{ "--xz-emu", b.pathJoin(&.{ emulator, ".venv", "bin", "xz-emu" }) });
    run.addArg("--initramfs");
    run.addFileArg(initramfs);
    run.addArgs(&.{ "--report", report });
    run.addArgs(&.{ "--wait", b.fmt("{d}", .{wait}) });
    for (tests) |t| run.addArg(t.name);
    // a new build of the emulator is a reason to run again
    run.addFileInput(.{ .cwd_relative = b.pathJoin(&.{ emulator, "build", "qemu", "build.json" }) });
    run.expectExitCode(0);

    run_step.dependOn(&run.step);
    compile_step.dependOn(&pack.step);
    compile_step.dependOn(&runner.step);
}

/// The runner's own tests, of how it reads a console: run on the machine the build runs on,
/// where the runner runs.
pub fn runnerTests(b: *std.Build) *std.Build.Step.Compile {
    return b.addTest(.{ .name = "emu_test", .root_module = tool(b, "emu_test", "tools/emu_test.zig").root_module });
}

/// What the last run said: each binary's result, the wait for the lease, the machine's time,
/// the kernel and the emulator build. Written at every run, in the checkout's cache.
pub const report = ".zig-cache/test-deck-report.txt";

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
