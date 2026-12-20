# Shared file description held by this shell and its children. Never unlink the
# inode, even after a crash. The kernel releases flock at the last close.
lock="$shared/land.lock"
if [ -d "$lock" ]; then
    holder=$(cat "$lock/pid" 2>/dev/null || echo unknown)
    echo "land: legacy lock $lock (pid $holder). Inspect it and verify no landing is active before moving it aside." >&2
    exit 75
fi
exec 9<>"$lock"
python3 - "$lock" "$$" "${ZLKTR_LAND_TIMEOUT:-60}" <<'PYTHON'
import fcntl
import os
import sys
import time

path, pid, timeout = sys.argv[1:]
if not timeout.isdecimal() or len(timeout) > 6:
    sys.exit("land: ZLKTR_LAND_TIMEOUT must be whole seconds (0 to 999999)")
deadline = time.monotonic() + int(timeout)
while True:
    try:
        fcntl.flock(9, fcntl.LOCK_EX | fcntl.LOCK_NB)
        break
    except BlockingIOError:
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            holder = os.pread(9, 64, 0).decode(errors="replace").strip() or "unknown"
            print(f"land: busy after {timeout}s (last recorded pid {holder}). "
                  f"Check lsof '{path}' and retry. Leave the file in place.", file=sys.stderr)
            sys.exit(75)
        time.sleep(min(remaining, 0.25))
os.ftruncate(9, 0)
os.write(9, (pid + chr(10)).encode())
PYTHON
