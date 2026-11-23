//! Windows: each a function of a place, with no table of its own. Pure, and every function
//! here can run at compile time, which is where the kernel's table calls them.
const std = @import("std");

/// The most terms of the series below. A window's shapes (an argument up to about 10)
/// need under thirty for a double's precision.
const series_terms = 64;

/// The modified Bessel function of the first kind, order 0, by its series: what the Kaiser
/// window is made of. It stops at the term that no longer moves the sum.
pub fn besselI0(x: f64) f64 {
    const half = x / 2;
    var term: f64 = 1;
    var sum: f64 = 1;
    var k: f64 = 1;
    while (k <= series_terms) : (k += 1) {
        term *= (half / k) * (half / k);
        sum += term;
        if (term < sum * 1e-17) break;
    }
    return sum;
}

/// The Kaiser window's shape for a stop band `db` decibels down: Kaiser's own fit, which
/// holds above 50 dB.
pub fn kaiserBeta(db: f64) f64 {
    std.debug.assert(db > 50);
    return 0.1102 * (db - 8.7);
}

/// The Kaiser window of shape `beta` at `u`: 1 at its centre (`u` 0), falling to its edge
/// (`u` 1 or -1).
pub fn kaiser(u: f64, beta: f64) f64 {
    std.debug.assert(u >= -1 and u <= 1);
    return besselI0(beta * @sqrt(1 - u * u)) / besselI0(beta);
}

const testing = std.testing;

test "the Bessel function at values a table gives" {
    // Abramowitz and Stegun, table 9.8: I0(1), I0(2), I0(5)
    try testing.expectEqual(@as(f64, 1), besselI0(0));
    try testing.expectApproxEqRel(@as(f64, 1.2660658777520084), besselI0(1), 1e-14);
    try testing.expectApproxEqRel(@as(f64, 2.279585302336067), besselI0(2), 1e-14);
    try testing.expectApproxEqRel(@as(f64, 27.239871823604442), besselI0(5), 1e-14);
}

test "a Kaiser window is 1 at its centre, falls to its edge, and is the same both ways" {
    const beta = kaiserBeta(80);
    try testing.expectApproxEqAbs(@as(f64, 7.857), beta, 1e-3);
    try testing.expectEqual(@as(f64, 1), kaiser(0, beta));
    try testing.expectApproxEqRel(1 / besselI0(beta), kaiser(1, beta), 1e-14);
    var last: f64 = 1;
    for (1..17) |i| {
        const u = @as(f64, @floatFromInt(i)) / 16;
        const w = kaiser(u, beta);
        try testing.expect(w < last);
        try testing.expectEqual(w, kaiser(-u, beta));
        last = w;
    }
}
