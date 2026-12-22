//! The shared library, zlktr-core, for every build that makes a program which needs it.
//!
//! Core is a package (build.zig.zon: the checkout beside this one) and its own build.zig
//! makes its modules, so the way a module is put together is written once, there. One
//! instance of the package serves each target and optimisation mode: asked for twice with
//! the same pair, the build gives the same modules.
const std = @import("std");

fn package(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) *std.Build.Dependency {
    return b.dependency("zlktr_core", .{ .target = target, .optimize = optimize });
}

/// `zlktr_core` for one target and optimisation mode: the same as the program importing it.
pub fn module(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) *std.Build.Module {
    return package(b, target, optimize).module("zlktr_core");
}

/// `zlktr_mp3`, core's MP3 decoder, over the core module of the same target and mode.
pub fn mp3(b: *std.Build, core_module: *std.Build.Module) *std.Build.Module {
    return package(b, core_module.resolved_target.?, core_module.optimize.?).module("zlktr_mp3");
}
