//! The one way a test binary built for the host's processor is run: in a Linux container,
//! on a machine that is Linux and on one that is not alike, so the tests meet the same
//! system everywhere. It allows what the deck allows its program: io_uring (which Docker's
//! default seccomp profile refuses) and a real-time class (CAP_SYS_NICE). Each run has a
//! network of its own, the loopback alone (`--network none`), so that runs side by side do
//! not hear each other's multicast; a test routes the group over it (CAP_NET_ADMIN), as the
//! emulator's machine does.
const std = @import("std");

/// The image the tests run in, by its digest, so a run meets the same bytes on every machine
/// and day: Alpine 3.21 for one processor. The tests are static binaries: it gives them a
/// kernel's view and a shell, nothing they link. Each processor's image is named by its own
/// digest and not by the digest of the index that holds them all (which is what
/// zbuild/root.zig's `alpine.container` is): Docker 29's own image store keeps one processor
/// under a digest and refuses a second ("cannot overwrite digest"), so a host that runs the
/// 64-bit tests and then the deck's could not use the index for both. The checks on GitHub
/// read these lines (.github/workflows/ci.yml): a line each, in this form.
pub fn image(platform: []const u8) []const u8 {
    const digests = [_]struct { platform: []const u8, image: []const u8 }{
        .{ .platform = "linux/arm64", .image = "alpine@sha256:e77b401c86e6d0651b12ca45dea812bdf6ffca3b6e16662b7c116180e56ec9f7" },
        .{ .platform = "linux/amd64", .image = "alpine@sha256:2d8a11041a92082ba21e364dec73559ce44f1de69b60fa68315f6d3774e59117" },
        .{ .platform = "linux/arm/v7", .image = "alpine@sha256:b85f3f905a8354927a036d3d08a3dfd2f88719431290c88d5ab15f14b299451a" },
    };
    for (digests) |d| if (std.mem.eql(u8, d.platform, platform)) return d.image;
    @panic("the test container has no image for that processor");
}

/// The longest one test binary may run, in seconds: a test that hangs fails.
pub const limit_seconds = 120;

/// One run of `tests`, each in turn, failing if any fails. The checkout is mounted read-only
/// at its own path, so a test binary's path is the same inside as outside.
pub fn run(b: *std.Build, target: std.Build.ResolvedTarget, tests: []const *std.Build.Step.Compile) *std.Build.Step.Run {
    const platform = switch (target.result.cpu.arch) {
        .aarch64 => "linux/arm64",
        .x86_64 => "linux/amd64",
        // the deck's processor, 32-bit: Docker runs it by the host's own support or by QEMU
        // in user mode, which the system registers for it
        .arm => "linux/arm/v7",
        else => @panic("the test container is built for arm64, amd64 and the deck's arm"),
    };
    const checkout = std.mem.trimEnd(u8, b.run(&.{ "git", "-C", b.root.root_dir.path orelse ".", "rev-parse", "--path-format=absolute", "--show-toplevel" }), "\n");
    const each = b.fmt("for t in \"$@\"; do out=$(timeout {d} \"$t\" 2>&1) || {{ echo \"== ${{t##*/}}\" >&2; echo \"$out\" >&2; failed=1; }}; done; exit ${{failed:-0}}", .{limit_seconds});
    const container = b.addSystemCommand(&.{
        "docker",             "run",       "--rm",
        "--platform",         platform,    "--cap-add",
        "SYS_NICE",           "--cap-add", "NET_ADMIN",
        "--network",          "none",      "--security-opt",
        "seccomp=unconfined", "--volume",  b.fmt("{s}:{s}:ro", .{ checkout, checkout }),
        "--workdir",          checkout,    image(platform),
        "sh",                 "-c",        each,
        "sh",
    });
    for (tests) |t| container.addArtifactArg(t);
    container.expectExitCode(0);
    return container;
}

/// One program built for the host's processor run in the container on a directory it is
/// given, which must lie inside the checkout (the build's own cache does): its path is the
/// same inside as outside.
pub fn runProgram(b: *std.Build, target: std.Build.ResolvedTarget, program: *std.Build.Step.Compile, dir: std.Build.LazyPath) *std.Build.Step.Run {
    const platform = switch (target.result.cpu.arch) {
        .aarch64 => "linux/arm64",
        .x86_64 => "linux/amd64",
        else => @panic("the test container is built for arm64 and amd64"),
    };
    const checkout = std.mem.trimEnd(u8, b.run(&.{ "git", "-C", b.root.root_dir.path orelse ".", "rev-parse", "--path-format=absolute", "--show-toplevel" }), "\n");
    const container = b.addSystemCommand(&.{
        "docker",                                     "run",       "--rm",
        "--platform",                                 platform,    "--volume",
        b.fmt("{s}:{s}:ro", .{ checkout, checkout }), "--workdir", checkout,
        image(platform),                              "timeout",   b.fmt("{d}", .{limit_seconds}),
    });
    container.addArtifactArg(program);
    container.addDirectoryArg(dir);
    container.expectExitCode(0);
    return container;
}
