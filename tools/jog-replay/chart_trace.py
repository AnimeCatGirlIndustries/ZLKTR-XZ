"""A links-chart log's jog replies, between two times, as a trace the replay reads.

usage: chart_trace.py LOG LINK FROM_S TO_S [stopped|playing] > OUT.trace     (LINK is jog-l or jog-r)

The log gives each reply as the bytes that changed; the whole reply is rebuilt from the
link's first one. Replies stamped in the same millisecond are spread evenly across it, in
order. A reply at rest is put 100 ms before the first, as a link's first reply. The trace
(src/deck/app/trace.zig) begins with a deck holding a ten-minute track, stopped or playing,
and asks for a block (`b WAKE`, nothing to compare) at the deck thread's cadence from 1 ms
after that first reply to 400 ms after the last; each reply is taken at the first block's
wake at or after it, as the deck's thread would.
"""
import re
import sys

log, link, t0, t1 = sys.argv[1], sys.argv[2], float(sys.argv[3]), float(sys.argv[4])
mode = sys.argv[5] if len(sys.argv) > 5 else "stopped"
RATE = 44_100
BLOCK_FRAMES = 128  # src/deck/config.zig, audio.block_frames
BLOCK_NS = BLOCK_FRAMES * 1_000_000_000 // RATE
TRACK_FRAMES = 10 * 60 * RATE
BRAKE_MS, START_MS, LIFT_MS = 0, 0, 100  # what a deck begins at: Core's settings, vinyl.*
RANGE_PPM = 100_000  # what a deck begins at: Core's control.tempo.range_default

state = None
rows = []  # (seconds, the reply's 24 bytes)
for line in open(log):
    m = re.match(r"\s*([\d.]+) (jog-[lr]) reply (\d+) (.*)", line)
    if not m or m.group(2) != link:
        continue
    rest = m.group(4).strip()
    if rest.startswith("whole"):
        state = bytearray.fromhex(rest.split()[1])
    else:
        for change in rest.split():
            at, values = change.split(":")
            was, now = values.split(">")
            assert state[int(at)] == int(was, 16), line
            state[int(at)] = int(now, 16)
    rows.append((float(m.group(1)), bytes(state)))
chosen = [r for r in rows if t0 <= r[0] <= t1]
if not chosen:
    sys.exit(f"no reply of {link} between {t0} and {t1} s")

timed = []  # (ns, bytes, at rest)
before = next((r for r in reversed(rows) if r[0] < chosen[0][0]), chosen[0])
timed.append((round(chosen[0][0] * 1e9) - 100_000_000, before[1], True))
i = 0
while i < len(chosen):
    j = i
    while j < len(chosen) and abs(chosen[j][0] - chosen[i][0]) < 1e-9:
        j += 1
    for k in range(j - i):
        timed.append((round(chosen[i][0] * 1e9) + k * 1_000_000 // (j - i), chosen[i + k][1], False))
    i = j


def reply(ns, b, rest, wake):
    count = int.from_bytes(b[8:10], "big")
    period = 0 if rest else int.from_bytes(b[10:12], "big")
    if period == 0xFFFF:
        period = 0
    on = lambda v: int(bool(v) and not rest)
    return f"r {ns} {count} {period} {on(b[6])} {on(b[7])} {on(b[4])} 0 {wake}"


out = [f"s {timed[0][0]} {int(mode == 'playing')} 0 0 1 {TRACK_FRAMES} 0 none 0 0 0 {BRAKE_MS} {START_MS} {LIFT_MS} none 0 0 {RANGE_PPM} null"]
wake = timed[0][0] + 1_000_000
end = timed[-1][0] + 400_000_000
n = 0
while wake < end:
    while n < len(timed) and timed[n][0] <= wake:
        out.append(reply(timed[n][0], timed[n][1], timed[n][2], wake))
        n += 1
    out.append(f"b {wake}")
    wake += BLOCK_NS
print("\n".join(out))
print(f"{link}: {len(timed)} replies from {t0} to {t1} s", file=sys.stderr)
