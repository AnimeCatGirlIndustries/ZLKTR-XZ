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

Focused host checks have passed. Full `fmt`, `build`, `test` and affected emulator
areas (`deck`, `drive`, `supervisor`, `boot`, `root`, `display`) are pending for this
candidate. No next unit trial starts from this pending hand-over. The next candidate
and final pass lines will be recorded here after validation.

Specification changes: `spec/net.md`, Interfaces/Shared pairing publication and
NETWORK readiness. Decisions are unchanged. The [physical checklist](ninep-unit-checklist.md)
still supplies the subsequent operator sequence; after CANCEL, wait for its
result overlay to leave before asking PAIR again.
