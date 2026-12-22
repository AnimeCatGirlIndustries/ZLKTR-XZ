//! Whether the core this build compiles is the one `core.lock` names. The build compiles
//! core's checkout beside this one as it stands (zbuild/core.zig), so that a change in core
//! is tried here before it is locked; `core.lock` is the commit this tree was tested with.
//! A step that makes something for a unit must not be made of another core unnoticed.
const std = @import("std");

pub const Mode = enum {
    /// Says so in one line and goes on: the tests and the programs built to try.
    note,
    /// Stops: what is made for a unit.
    require,
};

const script =
    \\mode=$0
    \\lock=$(cat core.lock)
    \\head=$(git -C ../zlktr-core rev-parse HEAD) || exit 1
    \\changes=
    \\git -C ../zlktr-core diff --quiet HEAD -- || changes=", with changes"
    \\if [ "$head" = "$lock" ] && [ -z "$changes" ]; then exit 0; fi
    \\echo "zlktr-core is at $head$changes; core.lock names $lock" >&2
    \\if [ "$mode" = require ]; then
    \\    echo "refused: this step makes an image for a unit. Check out the locked core, or pass -Dcore-unpinned for a trial; the build's version names the core it was made of" >&2
    \\    exit 1
    \\fi
;

/// The check as a step, run every time it is asked for.
pub fn check(b: *std.Build, mode: Mode) *std.Build.Step {
    const run = b.addSystemCommand(&.{ "sh", "-euc", script, @tagName(mode) });
    run.setName(b.fmt("core is the locked one ({t})", .{mode}));
    run.setCwd(b.path("."));
    run.has_side_effects = true;
    run.stdio = .inherit;
    return &run.step;
}
