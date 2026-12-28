//! The probe image: what the unit boots into, from RAM, to run the charting probe
//! (src/probes/links-chart/) with no deck program running, which would hold the links. It is
//! every root's parts (zbuild/root.zig) and the probe, on the kernel's `utility` variant: the
//! `recovery` variant's tree has the power controller's link alone. The utility plan starts
//! /usr/bin/deck, which here is a script that has the supervisor hold it
//! (image/probe/deck). None of the recovery image's writers is in it.
//!
//!   zig build probe-root           the image and its manifest: root/probe/ under the prefix
//!   zig build probe-root-publish   the same, copied to the root store under its SHA-256
//!
//! `links-chart` is on root's path. The emulator's `probe` start (zbuild/emulator.zig) boots
//! the image and walks the lights with it.
const std = @import("std");
const root = @import("root.zig");

/// The kernel store's variant this root is the root of.
pub const kernel_variant = "utility";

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
            .{ .path = "usr/bin/deck", .from = .{ .file = b.path("image/probe/deck") } },
            .{ .path = "usr/bin/links-chart", .from = .{ .program = parts.chart } },
        })) catch @panic("OOM"),
    };
}
