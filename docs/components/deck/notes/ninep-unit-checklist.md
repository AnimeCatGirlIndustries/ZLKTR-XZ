# 9P unit check, prepared 2026-11-25

This is the next physical verification sequence for `ninep-browser`, implementation
`383b829`. It has not run. The desktop owner is coordinating Colin's availability
and one server restart when the unit displays a fresh pairing code. Preparation
here is read-only on the unit; no executable was uploaded or program signalled.
The [browser hand-over](ninep-browser-handover.md) and
[multicast hand-over](multicast-handover.md) hold the implementation and existing
test evidence. This checklist changes no product specification or decision.

## Read-only checkpoint

The unit runs `/usr/bin/deck` under `/sbin/supervisor`, with Ethernet carrier up
and one 9P listener. `/run/deck.path`, `/run/deck.hold` and `/run/deck.args` are
absent. Its `/tmp` has 32 MiB available and memory is sufficient for the existing
program's trial. The unit lease was free when checked; check again before use.
Evidence: `<vault>/sittings/20261125-ninep-browser/readiness-20261125-corrected.log`.
An earlier capture in that sitting stopped at the missing `cut` utility; the
corrected capture completed using shell builtins for the same reading.

The desktop owner reports the old main-tree server still running without
advertisement or startup pairing. The intended executable is the versioned one
in the multicast hand-over. Its native LAN permission needs a successful check;
the earlier denial is not resolved by the restart report alone. Leave server
replacement with its owner. Actual advertisement and reciprocal connection are
observed after the coordinated startup below, avoiding a second server restart
that would lose its in-memory key.

The owner inspected 71 top-level WAV files in the served library, including two
short stereo, 16-bit, 44.1 kHz candidates of about 12 and 18 seconds. Choose these
locally as A and B; names and endpoint values stay in the private evidence. The
71-file directory can exercise all three 32-entry pages.

## Trial preparation and restoration

Use the existing stripped ReleaseSafe executable at the worktree's
`zig-out/release/bin/deck`, 1,679,696 bytes, SHA-256
`c6c6fcbaf2e84235daf0fcf3e8d8d989a65683591e3631f244392ea82275bf37`.
It is the final multicast build made before committing `383b829`, so INFO carries
the `2225801f69bb` changed-tree build label. Full XZ validation used core `895459b`;
desktop's newer core compatibility check is separately recorded in the hand-over.
Recheck the hash before any upload. A different binary needs its own provenance.

Once the operator and desktop owner are ready for the trial:

1. Acquire the unit lease as `ninep-browser` for the bounded trial and cleanup.
   Refresh the installed process path/hash and absence of all three override
   files. Existing overrides or another owner stop this procedure.
2. Upload only into the trial's owned RAM directory, keeping the executable's
   basename `deck`, and compare its hash. Do not overwrite an existing directory.
   The installed executable and selected boot image remain the restore target.
3. Arm a controller-local deadline and exit/signal cleanup before setting
   `/run/deck.path`. A 15-minute trial ceiling plus cleanup time is the proposed
   window; the lease must outlast it. Cleanup must not depend on SSH remaining
   connected during the later link test.
4. Point the override at the RAM executable, terminate only the current deck
   process, and verify the supervisor starts that exact path and hash. Do not
   signal PID 1: its SIGTERM requests a machine restart.
5. At completion, failure or deadline, remove the owned path override first,
   terminate the trial deck, and verify `/usr/bin/deck` actually returns with the
   pre-trial hash. Only then remove the owned RAM files and release the lease.
   A printed cleanup message alone is not restoration evidence. The unit lacks
   `rmdir`; use only confirmed tools and delete only the trial's owned files.

The prior `.tmp/unit-screen-check.sh` is historical, not ready to run unchanged:
its cleanup announcement did not verify the installed process. The next trial
wrapper must implement the checks above before activation.

## Operator sequence and pass evidence

| Step | Action | Evidence required |
|---|---|---|
| 1. Controls and offline view | MENU, touch NETWORK, then BROWSE and MENU again. | Existing settings open; NETWORK is the fifth tab. Link/local-address fields match privately. Without an outgoing peer the browser explicitly reports no connection. BROWSE toggles files and MENU returns to settings. |
| 2. Pair cancellation | NETWORK > PAIR, then touch CANCEL. | Code dialog appears, cancellation is acknowledged and the dialog leaves. Do this before starting desktop pairing. |
| 3. One-code reciprocal pairing | Prepare the desktop command and private endpoint first. Ask PAIR again; the desktop owner starts the pinned server with advertisement and this code within its 60-second lifetime. | Deck acknowledges pairing, desktop emits the complete PTR/SRV/TXT/A bundle, and outgoing 9P becomes present without another code. Name/address/port match the intended server privately. Keep both processes running afterward. |
| 4. Directories and selection | FILES or BROWSE; enter library/audio with rotary push and OPEN. Turn five detents each way, then touch another row. Exercise UP, REFRESH and CLOSE. | Correct row moves once per detent, scroll follows beyond eight visible rows, touch selects the touched row, folder entry is correct, and UP stops at `lib`. Closing files does not cancel a load. |
| 5. Pagination | In the 71-file directory, NEXT twice and PREV twice. | All three sorted pages can be reached without repeats or missing boundary entries; no stale highlight survives a page change. Compare the listing privately with the desktop inventory. |
| 6. Exact-file cache and audio | Select A, LOAD 1, then move the highlight to B without pressing LOAD. After A completes, LOAD 2 for B. Play each through its end. | Left contains A and right contains B: displayed names/durations, loader file records and heard audio agree. Highlight movement does not redirect an in-flight load. Record `whole track resident` for each lane; `ready` alone means only the first pages exist. |
| 7. Replacement during loading | Choose a sufficiently long existing file, LOAD it, then select A or B and LOAD the same deck while the earlier request is still in flight. | Latest choice becomes the loaded track and no late result from the old request replaces it. Confirm timing from the log; if the first load already finished, this is only a replacement test, not cancellation evidence. The current UI has no separate load-CANCEL or unload action. |
| 8. Recovery through the switch | With a fully cached track available and both processes alive, coordinate a brief unit-link interruption and restoration. Then, if needed to exercise actual TCP loss, repeat with REFRESH pending while the link is absent until the peer reports loss. | Cached audio remains available; stale directory choices cannot load another file. After restoring the link, discovery and browsing recover without another code, and a fresh selected LOAD works. Record whether TCP survived or a new session opened: a brief cable interruption can preserve TCP and does not prove reconnect by itself. |
| 9. Restore | End the RAM trial through its cleanup path. | Installed path/hash verified, path override absent, owned RAM files removed, lease released. |

Keep raw program/desktop/discovery logs and the operator's observations in the
vault sitting, correlated by time and step. Log file paths and successful/failed
checks in this note after the trial; do not copy identities, endpoints or pairing
secrets into messages or tracked documents.

If a larger existing file is unavailable or cannot be interrupted in time, leave
physical load cancellation unproven; the machine test already covers it. Test an
unsupported file only if one already exists in the chosen library. Do not alter
the library merely to make this first trial cover every error case. Server-process
restart is a separate check because pairing keys currently live only in memory.

This sitting can establish the current complete-bundle path through the physical
switch. It does not close the shared per-record cache, split-packet, responder
scheduling or XZ ingress-metadata gaps listed in the multicast hand-over.
