"""What a deck did with its jog, from the unit's own trace (tools/jog-replay/capture.py).

usage: trace_summary.py TRACE [--episodes]

Of a trace's lines (src/deck/app/trace.zig) it reads the jog's replies (`r NS COUNT PERIOD
DOWN TOUCH PLAY ...`) and the blocks the deck made (`b WAKE STATE PAST PLACE SPEED AT STEP
CORRECTION`), and passes over the rest. An episode is
a run of blocks in which the platter is not free. For each: its states in order, how far
the deck's place strayed from the platter's (in counts, against where it stood when the
episode began), the blocks made silent while the platter moved, and where it ended.
"""
import sys

UNIT = float(1 << 32)
COUNT_FRAMES = 12.25
K = 289.35

path = sys.argv[1]
show = "--episodes" in sys.argv
replies, blocks = [], []
lost = 0
for line in open(path):
    w = line.split()
    if not w:
        continue
    if w[0] == "#":
        lost += 1
    elif w[0] == "r":
        replies.append((int(w[1]), int(w[2]), int(w[3]), int(w[4]), int(w[5]), int(w[6])))
    elif w[0] == "b":
        blocks.append((int(w[1]), w[2], int(w[3]), int(w[4]) / 65536.0, int(w[5]) / UNIT, int(w[6]) / UNIT, int(w[7]) / UNIT, int(w[8]) / UNIT))
if not blocks:
    sys.exit("no block in the trace")
t0 = blocks[0][0]
print(f"{(blocks[-1][0] - t0) / 1e9:.1f} s, {len(replies)} replies, {len(blocks)} blocks, {lost} places where lines were lost")

# the replies: how they come while the platter moves
moved = []
prev = None
for r in replies:
    if prev is not None:
        d = ((r[1] - prev[1] + 32768) % 65536) - 32768
        if d:
            moved.append((r[0] - prev[0], abs(d), r[2], d, r[3]))
    prev = r
if moved:
    gaps = sorted(m[0] / 1e6 for m in moved if m[0] < 50e6)
    per = sorted(m[1] for m in moved)
    fastest = max((K / m[2] for m in moved if m[2] not in (0, 65535)), default=0)
    wrong = sum(1 for m in moved if (m[3] < 0) != bool(m[4]))
    pick = lambda v, q: v[min(len(v) - 1, int(len(v) * q))]
    print(f"replies that moved the count: {len(moved)}; gap p50 {pick(gaps, .5):.2f} ms p90 {pick(gaps, .9):.2f} ms p99 {pick(gaps, .99):.2f} ms; "
          f"counts a reply p50 {pick(per, .5)} p99 {pick(per, .99)} most {per[-1]}; fastest {fastest:.2f}x; direction byte against the count {wrong}")
touches = sum(1 for a, b in zip(replies, replies[1:]) if a[4] != b[4])
print(f"touch changes: {touches}; PLAY presses: {sum(1 for a, b in zip(replies, replies[1:]) if b[5] and not a[5])}")

# episodes
episodes, cur = [], None
for b in blocks:
    if b[1] != "free":
        if cur is None:
            cur = []
        cur.append(b)
    elif cur is not None:
        episodes.append(cur)
        cur = None
if cur:
    episodes.append(cur)
print(f"episodes (the platter not free): {len(episodes)}")
kinds = {}
flags = {"a catch within 150 ms of a let-go (spin, then held)": 0, "silent blocks while a held platter moved": 0,
         "strayed more than 10 counts while held and moving": 0, "ended more than 1 count from the platter": 0,
         "blocks past the newest reply while moving": 0}
for e in episodes:
    states = []
    for b in e:
        if not states or states[-1][0] != b[1]:
            states.append([b[1], b[0], 1])
        else:
            states[-1][2] += 1
    key = ">".join(s[0] for s in states)
    kinds[key] = kinds.get(key, 0) + 1
    base = e[0][5] - e[0][3] * COUNT_FRAMES
    stray = 0.0
    silent = 0
    past = 0
    fastest = 0.0
    for b in e:
        fastest = max(fastest, abs(b[4]))
        if b[1] == "held":
            err = ((b[5] - b[3] * COUNT_FRAMES) - base) / COUNT_FRAMES
            if b[4] != 0:
                stray = max(stray, abs(err))
                silent += b[6] == 0
        past += b[2] and b[4] != 0
    held = [b for b in e if b[1] == "held"]
    end = abs(((held[-1][5] - held[-1][3] * COUNT_FRAMES) - base) / COUNT_FRAMES) if held else 0.0
    catch = any(a[0] == "spin" and b[0] == "held" and (b[1] - a[1]) < 150e6 for a, b in zip(states, states[1:]))
    flags["a catch within 150 ms of a let-go (spin, then held)"] += catch
    flags["silent blocks while a held platter moved"] += silent
    flags["strayed more than 10 counts while held and moving"] += stray > 10
    flags["ended more than 1 count from the platter"] += end > 1
    flags["blocks past the newest reply while moving"] += past
    if show:
        print(f"  {(e[0][0] - t0) / 1e9:8.3f} s  {(e[-1][0] - e[0][0]) / 1e6:7.0f} ms  {key:28s} fastest {fastest:5.2f}x  "
              f"strayed {stray:6.1f} counts  silent while moving {silent:3d}  ended {end:5.1f} counts off{'  CATCH AFTER LET-GO' if catch else ''}")
print("episodes by their states:", ", ".join(f"{k} x{v}" for k, v in sorted(kinds.items(), key=lambda kv: -kv[1])))
for k, v in flags.items():
    print(f"{k}: {v}")
