# Idle peer connection, 2026-11-26

Physical PAIR and CANCEL succeeded with `c42909a`; the outgoing connection did
not start during the bounded window. The unit is restored. Evidence and the
limits of that observation are in the [startup hand-over](pairing-startup-handover.md#physical-pair-and-cancel-confirmed).
Actual advertisement receipt/identity association remains unverified; the code
findings below are independent of that physical-path question.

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
`verification.json` pins the candidate and checks. It has not been uploaded to the
unit. The desktop owner first prepares a fresh startup code prompt, then confirms
readiness for the next bounded RAM activation and one-action operator guidance.

Evidence: `<vault>/sittings/20261125-ninep-browser/idle-peer-before.log` records
the deliberate failure; `idle-peer-focused.log` the final focused pass;
`idle-peer-fmt.log`, `idle-peer-build.log`, `idle-peer-test.log` and
`idle-peer-test-deck.log` the full checks; `idle-peer-verification.json` the pins.
Automatic connection and selected-file LOAD on the physical unit remain open.

Specification changes: `spec/net.md`, Purpose and Interfaces/`peer_wake`;
`spec/files.md`, disk wait sources and peer retry behavior. Decision D125 records
Colin's original no-tunnel words, found in the desktop transcript after its relay.
Runtime and diagnostics follow core's shared direct-LAN profile; no tunnel or
network reconfiguration is introduced.
