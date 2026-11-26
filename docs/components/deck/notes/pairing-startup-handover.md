# First PAIR startup, 2026-11-25

The physical trial of implementation `383b829` reached MENU and NETWORK, and
touching INFO/NETWORK switched tabs, but touching PAIR produced no request. The
network listener and multicast membership were running. The existing controls
and network tests had supplied a pairing view or pushed a request directly, so
they did not exercise the first user request from an unpublished state.

`Net.Shared.pairing` begins at generation zero. `Published.read` correctly returns
null until its writer publishes. Net previously published only after a request
changed pairing, while Controls required a non-null pairing view to issue that
first request. Draw used the publication pointer's presence, so it displayed an
enabled description while Controls refused the action.

Net now publishes its initial idle view after listener/socket setup succeeds and
before `inPlace`. Draw keeps an optional last-read view, initially null, and uses
that for both the menu and dialog. An interrupted read retains its last good
view; absent or failed startup shows NOT SERVING and cannot request PAIR. Core's
publication API and pairing protocol are unchanged. This restores the specified
PAIR behavior; it adds no product choice or configuration default.

## Physical evidence and restoration

Colin's readiness reply was read directly in the desktop thread. The reviewed
wrapper and release executable were hash-checked on upload and in the running
process. The trial began about 2026-11-26 04:20:15 UTC, ended early via its stop
marker at 04:30:51 UTC, and restored `/usr/bin/deck` with its pre-trial hash.
Path/hold/argument overrides, staging and trial directories were absent; cleanup
was normal, without forced termination. The detached log was captured and removed,
and the unit lease released. No installed executable or boot image was replaced.

Evidence is `<vault>/sittings/20261125-ninep-browser/trial-20261126T0419Z-*`,
especially `activation.log`, `dmesg-before-stop.log` and `restoration.log`.
The desktop's observations are
`<vault>/runs/zlktr-desktop/20261125-unit-pairing/trial-observations.json`.
The unit has a usable private address alongside the displayed link-local address;
that display confused the connection check. The connection-status row was also
mistaken for an action. Those UI findings remain follow-up work, not changes in
this fix. A local track loaded during the trial, with no paired/outgoing peer;
that is not evidence of a 9P LOAD. Physical pairing and subsequent browser/LOAD
checks remain unverified.

## Verification

The fresh-state system case uses the real Controls adapter and running Net thread,
with no fixture-published pairing view. Before the fix it fails at the first
post-start readiness assertion; after the fix, touch PAIR and CANCEL reach the
network thread and produce the corresponding published states. An occupied
listener case confirms failed startup keeps generation zero and PAIR inactive;
the intentionally failing service runs in a child so its expected error log is
separate from the runner. The display machine case checks the actual disabled
PAIR pixels before first publication and enabled pixels afterward.

Source `c42909a` passed all required checks, each with exit status 0:

- `zig build fmt`.
- `zig build --summary all`: 69/69 steps.
- `zig build test --summary all`: 33/33 steps.
- `XZII_HOLDER=ninep-browser zig build test-deck -Dtest-area=deck
  -Dtest-area=drive -Dtest-area=supervisor -Dtest-area=boot -Dtest-area=root
  -Dtest-area=display`: nine test binaries passed in 126752 ms; boot passed all
  11 expected lines in 3916 ms; root passed all 10 lines and 17 SSH questions in
  12508 ms. These are the affected areas, not the whole suite. Host load was
  3.74 at launch and 4.01 during the run. The runner rejoined three console lines
  interrupted by kernel output; there was no retry.

The emulator used kernel `bd03c76ec2b1`, emulator `ac32aff0c7907698e6f2256b80c1f84ac6003dc1`
and QEMU `8dee9dd5cebc`. Core checkout `452eab962722a3045983dff79b4f083fd72d935f`
has the same `src` tree as `7dc9718` (later changes are documentation).
The fresh-state case failed before the fix (exit 1) and passed after it (exit 0);
the occupied-listener case passed separately (exit 0).

The stripped ReleaseSafe candidate is locally pinned at
`.tmp/run/ninep-c42909a/deck`, 1,680,432 bytes, SHA-256
`a97bdab6ac870fdac40a7ecedfdcce473be3377253ef299520dc8e4fac09bffd`.
It was built from clean `c42909a`, before this documentation update. Its adjacent
`verification.json` records the source/core pins and checks. The unchanged trial
wrapper is pinned alongside it with SHA-256
`185568e33f055535c80a3be3cc8fb7290e27441e1186f9eb4d09e6df7b48a0fc`.
The corrected candidate's unit runs are recorded below. Physical PAIR and CANCEL
are verified here; the subsequent return connection and selected-file LOAD are
recorded in the [idle-peer follow-up](idle-peer-handover.md#physical-follow-up).

Evidence: `<vault>/sittings/20261125-ninep-browser/pairing-startup-*` contains the
before/after regression logs, failed-start check, final build/test/emulator logs
and candidate verification. The full pass lines are in `pairing-startup-test-deck.log`.

Specification changes: `spec/net.md`, Interfaces/Shared pairing publication and
NETWORK readiness. Decisions are unchanged. The [physical checklist](ninep-unit-checklist.md)
still supplies the subsequent operator sequence; after CANCEL, wait for its
result overlay to leave before asking PAIR again.

## Corrected candidate's bounded unit run

The desktop owner reconfirmed its existing code prompt and Colin's availability.
XZ acquired a fresh 20-minute unit lease, refreshed the installed baseline and
verified both upload hashes. At 2026-11-26 04:54:44 UTC the unchanged wrapper
started the corrected candidate with a 900-second deadline. The running RAM path
and candidate hash were verified. The network thread joined multicast normally;
the process remained running through the window with no recorded warnings or
failures.

No operator result, PAIR request, code, reciprocal connection or LOAD was recorded
in this window; the desktop stayed at its code prompt. The corrected physical
flow was **unexercised**, not another PAIR failure. The deadline was not extended.
At 05:09:47 UTC the installed `/usr/bin/deck` was verified with its original hash;
path/hold/argument overrides, owned staging and RAM directories were absent.
The wrapper completed normally without forced termination. The final log was
captured, the detached log removed and the unit lease released.

Evidence is `<vault>/sittings/20261125-ninep-browser/trial-20261126T0454Z-*`:
`preflight.log`, `launch.log`, `activation.log`, the `dmesg-*.log` observations,
`restoration.log` and `result.json`. The local candidate remains staged for the
next coordinated window. Wait for the operator's response before starting it;
the desktop owner retains the existing physical-result question and code prompt.

## Physical PAIR and CANCEL confirmed

A fresh operator response led to another coordinated window, 2026-11-26
05:14:44–05:29:44 UTC, using the same candidate and wrapper. The unit logged the
first code and successful pairing, then a second code and cancellation. Desktop
independently confirmed startup pairing and advertisement. Thus the original
PAIR startup fix is physically exercised. No outgoing connection or LOAD was
recorded. Advertisement receipt and matching peer identity on the unit remain
unverified; opening BROWSE changes UI state only and cannot diagnose a disk wake.

The deadline restored `/usr/bin/deck` with its original hash, verified at
05:29:51 UTC. All overrides and owned staging/RAM paths were absent; cleanup was
normal without forced termination. The detached log was captured and removed,
and the unit lease released. Evidence is the sitting's
`trial-20261126T0514Z-result.json`, `-restoration.log`, `-dmesg-*.log`,
`-network-discovery.log` and `-direct-lan.json`. The latter records the effective
management SSH configuration and route check; no forwarding, proxy, tunnel or
network-setting change was used.

Source review and fresh-idle regressions identified separate disk notification
and retry gaps. Their correction and validation are in the
[idle-peer hand-over](idle-peer-handover.md). Desktop retains the old process's
evidence; a new unit process needs fresh startup pairing coordinated by its owner.
