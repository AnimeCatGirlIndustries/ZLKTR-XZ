# Idle peer connection, 2026-11-26

Physical PAIR and CANCEL succeeded with `c42909a`; the outgoing connection did
not start during that bounded window. Evidence and the
limits of that observation are in the [startup hand-over](pairing-startup-handover.md#physical-pair-and-cancel-confirmed).
The follow-up below proves automatic reciprocal connection and selected-file
cache completion on the unit with the correction described here.

Net published new peers and pairing eligibility without waking Disk. Disk checked
that publication only on a turn, and a completely idle thread had nothing to wake
it. A failed first connection similarly set a retry time but never scheduled a
timeout for it. Existing machine tests published an eligible peer before startup,
so they did not cover these transitions.

Net now signals the disk thread's existing event counter after successful peer
publication. The program wires it before Net starts. Controls remains the sole
producer of Disk's request ring. Disk schedules a separate timeout for the peer
retry deadline, leaving the ordinary tick available to new work or stopping;
with no other work it sleeps until the deadline. Socket-creation failure also
backs off. Consuming a retry with
no eligible peer clears the deadline and waits for new work; stopping schedules
no retry. This restores the existing automatic connection/retry specification,
without a new product behavior or timing default. Core's publication API and
runtime are unchanged.

Two machine cases run the real Disk thread. One supplies a keyed peer through
Net's publication path after startup settles, without a UI request or track. The
other binds a server endpoint without listening, observes the failed connection,
then listens without another publication or wake. Both fail with the old
notification/retry behavior (the new counter plumbing is present): the narrowed
emulator run exits 1 with both cases failing. With notification and a separate
retry timer, the same two cases pass, exit 0, in 8218 ms including machine startup.
The ordinary disk tick remains independent so a pending retry cannot postpone
new work or stopping.

## Verification

Clean source `9d0bf27f40847a41eb78e0d38c94189c5d0ae61b` passed every required check,
each with exit status 0:

- `zig build fmt`.
- `zig build --summary all`: 69/69 steps.
- `zig build test --summary all`: 33/33 steps.
- `XZII_HOLDER=ninep-browser zig build test-deck -Dtest-area=deck
  -Dtest-area=drive -Dtest-area=supervisor -Dtest-area=boot -Dtest-area=root`:
  eight test binaries passed in 138278 ms; boot passed all 11 expected lines in
  3950 ms; root passed all 10 lines and 17 SSH questions in 13627 ms. These are
  the affected areas, not the whole suite. There was no retry. The runner rejoined
  two console lines interrupted by kernel output.

The build briefly raised host load above 12. The emulator waited for a quieter
host: 11.18 at launch, 11.83 during the run and 11.09 near completion. It used
kernel `bd03c76ec2b1`, emulator `ac32aff0c7907698e6f2256b80c1f84ac6003dc1`
and QEMU `8dee9dd5cebc`. Core was clean at
`563c7f6bcaa4b74db879f6d21a01b8f2a032fe47` before the build; its `src` tree
`dfeaa95d6e6f52fce3f29f2fc53465e92f94fc46` is unchanged from `7dc9718` and was
checked again during validation.

The stripped ReleaseSafe executable is pinned locally at
`.tmp/run/ninep-9d0bf27/deck`, 1,681,456 bytes, SHA-256
`89d02712c90f23f61442973fad5305576b6b45065824b52043f284013dee6a5a`.
It was built from clean source before the documentation-only validation update.
The unchanged reviewed wrapper is beside it, SHA-256
`185568e33f055535c80a3be3cc8fb7290e27441e1186f9eb4d09e6df7b48a0fc`.
`verification.json` pins the candidate and checks. The desktop owner prepared a
fresh startup code prompt before the bounded RAM activation below and owns the
operator guidance.

Evidence: `<vault>/sittings/20261125-ninep-browser/idle-peer-before.log` records
the deliberate failure; `idle-peer-focused.log` the final focused pass;
`idle-peer-fmt.log`, `idle-peer-build.log`, `idle-peer-test.log` and
`idle-peer-test-deck.log` the full checks; `idle-peer-verification.json` the pins.
The physical follow-up is recorded below.

Specification changes: `spec/net.md`, Purpose and Interfaces/`peer_wake`;
`spec/files.md`, disk wait sources and peer retry behavior. Decision D125 records
Colin's original no-tunnel words, found in the desktop transcript after its relay.
Runtime and diagnostics follow core's shared direct-LAN profile; no tunnel or
network reconfiguration is introduced.

## Physical follow-up

On 2026-11-26 the same pinned executable started under the reviewed 15-minute
RAM wrapper at 05:53:48 UTC, with a 06:08:48 UTC restoration deadline and a fresh
20-minute unit lease. The desktop retained its tested `2d1e8fe` executable. Fresh
pairing succeeded, followed automatically by an authenticated outgoing 9P
connection 96.287 ms later, while the unit was otherwise idle. The desktop owner
independently observed exactly one accepted return connection. This establishes
the complete-bundle discovery, retained-key association and reciprocal connection
path over the direct LAN for this sitting.

The first two loaded files have distinct `lib/` paths, on lanes 0 and 1. Both
reached the explicit whole-track-resident milestone, beyond initial readiness.
Colin's original desktop-thread reply at
05:56:10 UTC says "Yes, the selected track plays"; this session checked the
original transcript after the relay. At 06:05:09 UTC he also confirmed loading
another deck while one was playing without issue. That establishes concurrent
loading and continued first-deck playback, without separately confirming audible
playback on the second deck. His 06:05:53 UTC answer confirms that encoder rotation
and touching another file row both select correctly; the original answer was
checked against the question. At 06:06:46 UTC he confirmed reaching all three
pages with NEXT twice and returning with PREV twice. This verifies navigation;
individual page-boundary entries were not compared with the library inventory.

The complete window records eight library loads across five distinct files on
both lanes; every load reached full residency. The desktop owner's independent
check matched all eight decoded frame counts and sample rates to the served WAV
headers. Replacements occurred after the preceding load was
resident and therefore do not prove cancellation of an in-flight request. No
warning, error or panic marker was recorded during the window. The controller
deadline ended the trial normally. By 06:09:10 UTC the running installed
`/usr/bin/deck` and installed file matched their pre-trial hash; all three runtime
overrides, the owned staging directory and RAM trial directory were absent.
Cleanup used no forced kill. The detached wrapper log was collected and removed,
and the unit lease was released at 06:09:45 UTC and independently checked free.
The installed executable and selected boot image were not changed.

Physical in-flight replacement, cached playback during link loss and reconnection
remain unverified. This sitting does not close the shared record-cache, responder
scheduling or XZ ingress-metadata work in the [multicast hand-over](multicast-handover.md).

Evidence is under `<vault>/sittings/20261125-ninep-browser/` with prefix
`trial-20261126T0553Z-`: `preflight.log`, `launch.log` and `activation.log` pin the
baseline and running executable; `dmesg-*.log` hold private runtime records;
`load-summary.json` and `operator-summary.json` record checked milestones without
identities or filenames; `result.json` records the final trial outcome;
`restoration.log`, `lease-release.log` and `lease-status.log` verify cleanup.
The desktop's independent file check is
`<vault>/runs/zlktr-desktop/20261125-unit-pairing/all-load-check.json`;
its final physical hand-over is documentation commit `48ee512`.
No specification, decision, source code or runtime binary changed for this
physical follow-up.
