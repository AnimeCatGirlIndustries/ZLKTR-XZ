#!/bin/bash
# A deck's trace replayed through the program's own tracker, platter and deck code, on this
# machine (tools/jog-replay/replay.zig says how).
#
#   tools/jog-replay/run.sh TRACE [THRESHOLD=VALUE ...] [--episodes]
#
# TRACE is a deck's trace as the program writes it (capture.py), or one chart_trace.py makes
# of a links-chart log. A THRESHOLD=VALUE replaces one of the platter's thresholds for the
# replay (engine.platter.Limits), with no rebuild. Writes .tmp/jog-replay/<name>.trace, the replay's own trace, says how
# it compares with TRACE, and prints trace_summary.py's summary of it. The exit status is the
# replay's: 1 when a block or a state differs. Run from the worktree's root.
set -euo pipefail
trace=$1
shift
limits=() summary=()
for arg in "$@"; do
    case $arg in
        *=*) limits+=("$arg") ;;
        *) summary+=("$arg") ;;
    esac
done
here=tools/jog-replay
out=.tmp/jog-replay
name=$(basename "$trace" .trace)
mkdir -p "$out"
core=$(cd "$(git rev-parse --path-format=absolute --git-common-dir)/../.." && pwd)/zlktr-core
zig build-exe --dep deck -Mroot="$here/replay.zig" \
    --dep zlktr_core --dep board --dep os -Mdeck=src/deck/root.zig \
    -Mzlktr_core="$core/src/root.zig" -Mboard=src/board/root.zig -Mos=src/os/root.zig \
    -femit-bin="$out/replay" --cache-dir "$out/zig-cache"
status=0
"$out/replay" "$trace" ${limits[@]+"${limits[@]}"} > "$out/$name.replayed.trace" || status=$?
echo "$out/$name.replayed.trace"
uv run --no-project python "$here/trace_summary.py" "$out/$name.replayed.trace" ${summary[@]+"${summary[@]}"}
exit $status
