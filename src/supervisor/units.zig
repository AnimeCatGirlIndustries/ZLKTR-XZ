//! The supervisor's unit of time: nanoseconds of the monotonic clock, as `u64`. A length is
//! written as a count of these, `500 * ms`.
const std = @import("std");

pub const ms: u64 = std.time.ns_per_ms;
pub const s: u64 = std.time.ns_per_s;
