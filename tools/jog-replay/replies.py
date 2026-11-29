"""A links-chart log's jog replies, between two times, as the Zig data the replay is built with.

usage: replies.py LOG LINK FROM_S TO_S OUT.zig     (LINK is jog-l or jog-r)

The log gives each reply as the bytes that changed; the whole reply is rebuilt from the
link's first one. Replies stamped in the same millisecond are spread evenly across it, in
order. A reply at rest is put 100 ms before the first, as a link's first reply.
"""
import re
import sys

log, link, t0, t1, out = sys.argv[1], sys.argv[2], float(sys.argv[3]), float(sys.argv[4]), sys.argv[5]
state = None
rows = []  # (seconds, number, the reply's 24 bytes)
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
    rows.append((float(m.group(1)), int(m.group(3)), bytes(state)))
chosen = [r for r in rows if t0 <= r[0] <= t1]
if not chosen:
    sys.exit(f"no reply of {link} between {t0} and {t1} s")

timed = []
i = 0
while i < len(chosen):
    j = i
    while j < len(chosen) and abs(chosen[j][0] - chosen[i][0]) < 1e-9:
        j += 1
    for k in range(j - i):
        timed.append((round(chosen[i][0] * 1e9) + k * 1_000_000 // (j - i), chosen[i + k]))
    i = j

def field(ns, number, b, rest=False):
    count = int.from_bytes(b[8:10], "big")
    period = 0xFFFF if rest else int.from_bytes(b[10:12], "big")
    yes = lambda v: "true" if v else "false"
    return (f"    .{{ .ns = {ns}, .seq = {number}, .count = {count}, .period = {period}, "
            f".down = {yes(b[6] and not rest)}, .touch = {yes(b[7] and not rest)}, .play = {yes(b[4] and not rest)} }},\n")

with open(out, "w") as f:
    f.write("pub const R = struct { ns: u64, seq: u32, count: u16, period: u16, down: bool, touch: bool, play: bool };\n")
    f.write("pub const replies = [_]R{\n")
    first_ns, (_, first_number, first_bytes) = timed[0]
    before = next((r for r in reversed(rows) if r[0] < chosen[0][0]), chosen[0])
    f.write(field(first_ns - 100_000_000, first_number - 1, before[2], rest=True))
    for ns, (_, number, b) in timed:
        f.write(field(ns, number, b))
    f.write("};\n")
print(f"{link}: {len(timed)} replies from {t0} to {t1} s")
