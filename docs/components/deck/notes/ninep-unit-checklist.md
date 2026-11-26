# 9P unit check, prepared 2026-11-25

This is the physical verification sequence for `ninep-browser`. The first trial,
implementation `383b829`, stopped at a PAIR startup failure and restored the
installed app; its findings and correction are in
[pairing-startup-handover.md](pairing-startup-handover.md). The replacement candidate
`c42909a` passed its required checks and subsequently proved physical PAIR and
CANCEL. The [idle-peer correction](idle-peer-handover.md) addresses the missing
disk notification and retry scheduling found during that window. Source
`9d0bf27` passed the full required checks and the subsequent physical browser,
selection, reciprocal-connection and selected-file cache/audio checks. The exact
observations, limits and completed restoration are recorded once in its
[physical follow-up](idle-peer-handover.md#physical-follow-up). The installed app
is restored; no further trial is active.
The [browser hand-over](ninep-browser-handover.md) and
[multicast hand-over](multicast-handover.md) hold the implementation and existing
test evidence. This checklist changes no product specification or decision.

## Read-only checkpoint

The corrected trial restored `/usr/bin/deck` under `/sbin/supervisor` with its
pre-trial hash; all overrides, staging and trial paths were absent, and the unit
lease was released. Evidence:
`<vault>/sittings/20261125-ninep-browser/trial-20261126T0553Z-restoration.log`.
Refresh this baseline before another activation, including memory and `/tmp`
capacity. The earlier preflight had sufficient memory and 32 MiB in `/tmp`.
The unit lacks `cut`; read uptime with shell builtins.

The desktop owner retains the pinned server and evidence from the last window;
its runtime is `2d1e8fe`. Its old in-memory key cannot authenticate a fresh unit
process, so another trial requires coordinated startup pairing. The intended
executable is the versioned one in the multicast hand-over. Its native check
passes in Colin's terminal:
`<vault>/runs/zlktr-desktop/20261125-native-recheck/terminal.oxQXeh/result.json`
records two announcements, a PTR query reply, agreement between advertised and
9P identity, a complete TTL-zero goodbye and idle TCP shutdown. This session
inspected that result, confirmed all four packet captures exist, and checked the
announced log for the earlier error markers; the owner ran and decoded the check.
This check is host multicast evidence; the separate physical result is linked above.

The agent-context probe in `194947-policy/result.json` reported
`localNetworkDenied`; the earlier terminal check in `terminal.nY9H72` failed
with `HostUnreachable`, both under that native-recheck directory. The reason the
latest terminal check succeeds is not established. Physical PAIR, CANCEL and
return discovery/connection now have their separate unit evidence. The desktop
owner owns the server and prompts; any next activation follows the coordinated
startup below, with one code entry and no extra restart that would lose its
in-memory key.

The owner inspected 71 top-level WAV files in the served library, including two
short stereo, 16-bit, 44.1 kHz candidates of about 12 and 18 seconds. Choose these
locally as A and B; names and endpoint values stay in the private evidence. The
71-file directory can exercise all three 32-entry pages.

## Trial preparation and restoration

Use the pinned stripped ReleaseSafe candidate `.tmp/run/ninep-9d0bf27/deck`.
Its hash, clean source commit, core runtime and complete required-check evidence
are in the [idle-peer hand-over](idle-peer-handover.md#verification).
Recheck that hash before any upload. A different binary needs its own provenance.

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

The reviewed wrapper is pinned at `.tmp/run/ninep-9d0bf27/trial.sh`, unchanged
from `.tmp/ram-trial/trial.sh` used successfully for the first trial's early
restoration. Its two arguments are the expected binary
hash and duration, limited to 900 seconds. It expects a fresh, owned
`/tmp/ninep-browser-383b829` directory containing `deck` and an `owner` file with
`ninep-browser-383b829`. This is the wrapper's existing RAM slot name; the uploaded
hash and INFO source label identify the new candidate. Launch it with `nohup`,
stdin closed and output directed
to a log outside that directory, under a 20-minute unit lease. A local uptime
deadline ends the trial even without SSH; the directory's `stop` file ends it
early. The wrapper verifies the original process and installed-file hashes,
refuses existing path/hold/argument overrides and staging directories, writes the
complete override into an owned directory under `/run`, then installs it with
`ln -T` without force. The link is atomic on that filesystem and refuses a file,
symlink or directory already at the destination. Cleanup identifies its own
override by the shared inode, including interruption immediately after linking;
a failed or incomplete staging write removes only the owned staging directory
and leaves the installed process alone. It removes its own override before
stopping the trial, verifies restoration, then removes its owned directory. A
forced kill or failed verification is a failure, not a successful cleanup.
The prior `.tmp/unit-screen-check.sh` is historical and must not be used.

The replacement's shell syntax and 15/15 isolated Linux checks passed, runner
exit 0. Those checks use a fake supervisor and real processes, `/proc` paths,
hashes and signals in a disposable container with no network and an input-only
workspace mount. They cover requested stop, deadline, detached HUP, TERM, an
unexpected trial exit, refused startup, forced termination, bad candidate hash,
existing override and failed restoration verification. They do not run the real
deck/supervisor or establish unit behavior. The added cases inject real zero-byte
and eight-byte write limits, file/directory collisions at atomic install, and a
signal immediately after linking. The short-write case fails against the previous
wrapper: it leaves an incomplete override, confirming the new check detects the
review finding. BusyBox 1.37.0's `ln -T` and the shell's inode comparison were
exercised locally; `ln` is included by the utility-root plan.
Evidence is the sitting's `ram-wrapper-atomic-checks.log` and `.json`,
`ram-wrapper-atomic-before.log` and `ram-wrapper-link-tools.log`;
the checked wrapper SHA-256 is
`185568e33f055535c80a3be3cc8fb7290e27441e1186f9eb4d09e6df7b48a0fc`.

## Operator sequence and pass evidence

| Step | Action | Evidence required |
|---|---|---|
| 1. Controls and offline view | MENU, touch NETWORK, then BROWSE and MENU again. | Existing settings open; NETWORK is the fifth tab. Link/local-address fields match privately. Without an outgoing peer the browser explicitly reports no connection. BROWSE toggles files and MENU returns to settings. |
| 2. Pair cancellation | NETWORK > PAIR, then touch CANCEL. | Code dialog appears, cancellation is acknowledged and the dialog leaves. Do this before starting desktop pairing. |
| 3. One-code reciprocal pairing | The desktop owner coordinates its pinned launcher and private endpoint, stopping at the code prompt before serving. Then ask PAIR again and enter that code once within its 60-second lifetime. | Deck acknowledges pairing, desktop emits the complete PTR/SRV/TXT/A bundle, and outgoing 9P becomes present without another code. Name/address/port match the intended server privately. Keep both processes running afterward. |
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
