"""Record the unit's jog traces continuously, for as long as asked.

usage: capture.py SECONDS OUT_DIR

The deck program keeps each deck's last lines (about four seconds of a turning jog) and
writes them to /run/deck-N.trace when /run/deck-trace.ask appears. This asks again as soon
as each answer is read, over SSH sessions of a minute and a half, and joins the answers: of each new answer only
the lines after the last line already kept are added. Writes OUT_DIR/deck-1.trace and
deck-2.trace, in the program's own text (src/deck/app/trace.zig), and says if a join found no
overlap (lines were lost between two answers).
"""
import os
import subprocess
import sys
import time

seconds, out = float(sys.argv[1]), sys.argv[2]
# the controller's command, zlktr-services' `xs`, from the PATH or as XS names it
xs = os.environ.get("XS", "xs")
remote = (
    "while :; do touch /run/deck-trace.ask; "
    "while [ -e /run/deck-trace.ask ]; do sleep 0.05; done; "
    "echo @@1; cat /run/deck-1.trace; echo @@2; cat /run/deck-2.trace; echo @@end; done"
)
os.makedirs(out, exist_ok=True)
kept = {1: [], 2: []}
gaps = {1: 0, 2: 0}
answers = 0


def join(deck, lines):
    have = kept[deck]
    if not have:
        have.extend(lines)
        return
    last = have[-1]
    for i in range(len(lines) - 1, -1, -1):
        if lines[i] == last:
            have.extend(lines[i + 1:])
            return
    gaps[deck] += 1
    have.append("# lines lost here")
    have.extend(lines)


# the controller ends an SSH session after about two minutes: a new one is begun before
# that, and its first answer overlaps the last one's
session_s = 90
start = time.time()
while time.time() - start < seconds:
    proc = subprocess.Popen([xs, "unit", "ssh", "--", remote], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True)
    began = time.time()
    deck, lines = None, []
    try:
        for line in proc.stdout:
            line = line.rstrip("\n")
            if line in ("@@1", "@@2", "@@end"):
                if deck:
                    join(deck, lines)
                if line == "@@end":
                    answers += 1
                    deck = None
                    if time.time() - start >= seconds or time.time() - began >= session_s:
                        break
                else:
                    deck = int(line[2])
                lines = []
            elif deck and line:
                lines.append(line)
    finally:
        proc.kill()
        proc.wait()
for deck in (1, 2):
    with open(os.path.join(out, f"deck-{deck}.trace"), "w") as f:
        f.write("\n".join(kept[deck]) + "\n")
    replies = sum(1 for l in kept[deck] if l.startswith("r "))
    blocks = sum(1 for l in kept[deck] if l.startswith("b "))
    print(f"deck {deck}: {replies} replies, {blocks} blocks, {gaps[deck]} joins with lines lost")
print(f"{answers} answers in {time.time() - start:.0f} s")
