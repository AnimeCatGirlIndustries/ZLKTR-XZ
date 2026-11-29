#!/bin/bash
# Real jog replies replayed through the program's own tracker, platter and deck code, at the
# deck thread's block cadence, on this machine.
#
#   tools/jog-replay/run.sh LOG LINK FROM_S TO_S [stopped|playing]
#
# LOG is a links-chart log (docs/unit.md names the one on record); LINK is jog-l or jog-r;
# the times are the log's seconds. Writes .tmp/jog-replay/<name>.csv, a line a block, and
# prints its summary. Run from the worktree's root.
set -euo pipefail
log=$1 link=$2 from=$3 to=$4 mode=${5:-stopped}
here=tools/jog-replay
out=.tmp/jog-replay
name="$link-$from-$to-$mode"
mkdir -p "$out"
uv run --no-project python "$here/replies.py" "$log" "$link" "$from" "$to" "$out/data.zig"
if [ "$mode" = playing ]; then echo 'pub const playing = true;' > "$out/mode.zig"; else echo 'pub const playing = false;' > "$out/mode.zig"; fi
core=$(cd "$(git rev-parse --path-format=absolute --git-common-dir)/../.." && pwd)/zlktr-core
zig build-exe --dep deck --dep data --dep mode -Mroot="$here/replay.zig" \
    --dep zlktr_core --dep board -Mdeck=src/deck/root.zig \
    -Mdata="$out/data.zig" -Mmode="$out/mode.zig" \
    -Mzlktr_core="$core/src/root.zig" -Mboard=src/board/root.zig \
    -femit-bin="$out/replay" --cache-dir "$out/zig-cache"
"$out/replay" 2> "$out/$name.csv"
echo "$out/$name.csv"
uv run --no-project python "$here/summary.py" "$out/$name.csv"
