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

Required `fmt`, `build`, `test`, and affected emulator areas (`deck`, `drive`,
`supervisor`, `boot`, `root`) are pending. No candidate is handed over for another
unit trial until those pass. The previous pinned `c42909a` executable remains
unchanged locally and is not the corrected idle-peer candidate.

Specification changes: `spec/net.md`, Purpose and Interfaces/`peer_wake`;
`spec/files.md`, disk wait sources and peer retry behavior. Decision D125 records
Colin's original no-tunnel words, found in the desktop transcript after its relay.
Runtime and diagnostics follow core's shared direct-LAN profile; no tunnel or
network reconfiguration is introduced.
