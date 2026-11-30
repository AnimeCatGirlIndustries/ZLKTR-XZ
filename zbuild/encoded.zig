//! The reference encoders' output the decoders are checked against: each named tone
//! (tools/tones.zig) written as a WAV by a tool of ours (tools/tone_wav.zig), then encoded by
//! the pinned reference FLAC encoder, in the container the stick's image is made in, as this
//! processor. No encoded file is checked in; the encoders are pinned by version and by their
//! packages' SHA-256, as zbuild/stick.zig pins its tools.
//!
//! Made only by `zig build test`, which runs the check of them (tests/encoded/main.zig, the
//! binary `codec-encoded`) in the tests' container: it needs Docker and, the first time, the
//! network. `zig build` compiles the check and makes none of this.
const std = @import("std");
const root = @import("root.zig");
const stick = @import("stick.zig");
const container = @import("container.zig");
const program = @import("program.zig");
const tones = @import("../tools/tones.zig");

/// The reference FLAC and MP3 encoders and what they need beyond the container's own C
/// library, from Alpine v3.21's main repository, for 64-bit ARM.
pub const packages = [_]stick.Apk{
    .{ .name = "flac", .version = "1.4.3-r1", .repository = "main", .sha256 = "395a2d5da6ca98d6ce6fcd18863e581f94db9f2a92761bea6a5a2862a980e0a4", .pinned_in = "zbuild/encoded.zig" },
    .{ .name = "libflac", .version = "1.4.3-r1", .repository = "main", .sha256 = "cbecc67d937b26329425a9e7ef2c9a7e25e402425f0bdfbc0009493f1dc51c07", .pinned_in = "zbuild/encoded.zig" },
    .{ .name = "libogg", .version = "1.3.5-r5", .repository = "main", .sha256 = "7fe6ace2309310aaccdeb0a21d654cc370bdb212980916b9be17c49bcd8a45ca", .pinned_in = "zbuild/encoded.zig" },
    .{ .name = "lame", .version = "3.100-r5", .repository = "main", .sha256 = "1b37c031e86abae918b9e0e542f7c8f059a3702b9eeca28af962cb0678119203", .pinned_in = "zbuild/encoded.zig" },
    .{ .name = "libncursesw", .version = "6.5_p20241006-r3", .repository = "main", .sha256 = "c1a5a3a552ad4d44c94454555f38de71b151dc2d608ea2246d92b3bd845b7f3a", .pinned_in = "zbuild/encoded.zig" },
    .{ .name = "ncurses-terminfo-base", .version = "6.5_p20241006-r3", .repository = "main", .sha256 = "a86fb76ba2ac494ed3a550a5c42d032c486d942966bceae38f6ce95eaa384550", .pinned_in = "zbuild/encoded.zig" },
};

/// The directory of every tone's encoded files: `<name><setting>.flac` for each of its FLAC
/// settings, `<name>-<tag>.mp3` for each of its MP3 ones.
pub fn files(b: *std.Build) std.Build.LazyPath {
    const writer = b.addRunArtifact(b.addExecutable(.{
        .name = "tone_wav",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tools/tone_wav.zig"),
            .target = b.graph.host,
            .optimize = .ReleaseSafe,
            .imports = &.{.{ .name = "tones", .module = tonesModule(b, b.graph.host) }},
        }),
    }));
    const wavs = writer.addOutputDirectoryArg("wavs");

    var script: std.ArrayList(u8) = .empty;
    script.appendSlice(b.allocator, "apk add -q --no-network --allow-untrusted /apk/*.apk\n") catch @panic("OOM");
    for (tones.all) |tone| {
        for (tone.flac) |setting| script.print(b.allocator, "flac -s -f {s} -o /out/{s}{s}.flac /in/{s}.wav\n", .{ setting, tone.name, setting, tone.name }) catch @panic("OOM");
        for (tone.mp3) |m| script.print(b.allocator, "lame --quiet --nohist {s} /in/{s}.wav /out/{s}-{s}.mp3\n", .{ m.args, tone.name, tone.name, m.tag }) catch @panic("OOM");
    }
    const encode = b.addSystemCommand(&.{ "docker", "run", "--rm", "--platform", stick.tools.platform });
    encode.setName("encode the named tones with the pinned reference encoders (Docker)");
    encode.addPrefixedDirectoryArg("--mount=type=bind,readonly,target=/in,source=", wavs);
    const out = encode.addPrefixedOutputDirectoryArg("--mount=type=bind,target=/out,source=", "encoded");
    for (packages) |apk| encode.addPrefixedFileArg(b.fmt("--mount=type=bind,readonly,target=/apk/{s}.apk,source=", .{apk.name}), stick.fetch(b, apk));
    encode.addArgs(&.{ root.alpine.container, "sh", "-euc", script.items });
    return out;
}

/// The check of the decoders against `files`, built for the host's processor: compiled by
/// `zig build`, run (in the tests' container) only by `zig build test`.
pub fn check(b: *std.Build, target: std.Build.ResolvedTarget, core_module: *std.Build.Module) *std.Build.Step.Compile {
    const codec = b.createModule(.{
        .root_source_file = b.path("src/deck/codec/root.zig"),
        .target = target,
        .optimize = .Debug,
        .imports = &.{.{ .name = "zlktr_core", .module = core_module }},
    });
    program.minimp3(b, codec);
    return b.addExecutable(.{
        .name = "codec-encoded",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tests/encoded/main.zig"),
            .target = target,
            .optimize = .Debug,
            .imports = &.{
                .{ .name = "codec", .module = codec },
                .{ .name = "zlktr_core", .module = core_module },
                .{ .name = "tones", .module = tonesModule(b, target) },
            },
        }),
    });
}

/// The check run on the encoders' files, in the tests' container.
pub fn run(b: *std.Build, target: std.Build.ResolvedTarget, checker: *std.Build.Step.Compile) *std.Build.Step.Run {
    return container.runProgram(b, target, checker, files(b));
}

/// The catalog's own tests, on this machine, beside the build's other tools'.
pub fn toolTests(b: *std.Build) *std.Build.Step.Compile {
    return b.addTest(.{ .name = "tones", .root_module = tonesModule(b, b.graph.host) });
}

fn tonesModule(b: *std.Build, target: std.Build.ResolvedTarget) *std.Build.Module {
    return b.createModule(.{ .root_source_file = b.path("tools/tones.zig"), .target = target, .optimize = .Debug });
}
