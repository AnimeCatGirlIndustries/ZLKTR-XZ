//! The probe image: what the unit boots into, from RAM, to run the charting probe
//! (src/probes/links-chart/) with no deck program started, which would hold the links. It is
//! every root's parts (zbuild/root.zig) and the probe, on the kernel's `recovery` variant,
//! whose plan has no program and mounts nothing of the flash; it has none of the recovery
//! image's tools that write the flash.
//!
//!   zig build probe-root           the image and its manifest: root/probe/ under the prefix
//!   zig build probe-root-publish   the same, copied to the root store under its SHA-256
//!
//! `links-chart` is on root's path. The emulator's `probe` start (zbuild/emulator.zig) boots
//! the image and walks the lights with it.
const std = @import("std");
const root = @import("root.zig");
const recovery = @import("recovery.zig");

/// The kernel store's variant this root is the root of.
pub const kernel_variant = recovery.kernel_variant;

/// What the image is made from, built for the deck.
pub const Parts = struct {
    supervisor: *std.Build.Step.Compile,
    chart: *std.Build.Step.Compile,
};

/// The probe root's description.
pub fn description(b: *std.Build, parts: Parts) root.Root {
    return .{
        .kind = "probe",
        .step = "probe-root",
        .packages = &root.packages,
        .kept = &root.kept,
        .applets = &root.applets,
        .ours = b.allocator.dupe(root.Ours, &(root.supervised(b, parts.supervisor) ++ [_]root.Ours{
            .{ .path = "usr/bin/links-chart", .from = .{ .program = parts.chart } },
        })) catch @panic("OOM"),
        .kernel_variant = kernel_variant,
    };
}
