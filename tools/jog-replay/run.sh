#!/bin/bash
# A deck's trace replayed through the program's own tracker, platter and deck code, on this
# machine (tools/jog-replay/replay.zig says how).
#
#   tools/jog-replay/run.sh TRACE [THRESHOLD=VALUE ...] [--episodes]
#
# TRACE is a deck's trace as the program writes it (capture.py), or one chart_trace.py makes
# of a links-chart log. A THRESHOLD=VALUE replaces one of the platter's thresholds for the
# replay (core.jog.platter.Limits), with no rebuild. Writes the replay's own trace
# in the system's temporary directory and says where, says how it compares with TRACE,
# and prints trace_summary.py's summary of it. The exit status is 1 when a block or a state
# differs. When the replay refuses TRACE or a threshold, or is not built, it is nonzero, with
# no trace left and nothing summarized. Run from anywhere in a checkout: the replay is the
# build's (`zig build jog-replay`), made with the core build.zig.zon names, as every program
# is.
set -euo pipefail
trace=$(cd "$(dirname "$1")" && pwd)/$(basename "$1")
shift
cd "$(git -C "$(dirname "$0")" rev-parse --show-toplevel)"
limits=() summary=()
for arg in "$@"; do
    case $arg in
        *=*) limits+=("$arg") ;;
        *) summary+=("$arg") ;;
    esac
done
here=tools/jog-replay
out=${TMPDIR:-/tmp}/jog-replay
name=$(basename "$trace" .trace)
mkdir -p "$out"
status=0
zig build jog-replay -- "$trace" ${limits[@]+"${limits[@]}"} > "$out/$name.replayed.trace" || status=$?
[ -s "$out/$name.replayed.trace" ] || { rm -f "$out/$name.replayed.trace"; exit "$status"; }
echo "$out/$name.replayed.trace"
uv run --no-project python "$here/trace_summary.py" "$out/$name.replayed.trace" ${summary[@]+"${summary[@]}"}
exit $status
