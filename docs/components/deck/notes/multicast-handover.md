# Shared mDNS and connection recovery, 2026-11-25

Follow-up on `ninep-browser`, after `2225801`. The original screen/navigation
work and its unit evidence remain in [ninep-browser-handover.md](ninep-browser-handover.md).
This slice adopts core MC4 and implements the independent MC5/MC6 recovery and
identity checks. It does not complete the shared multicast profile.

Requires `zlktr-core` commit `895459b` or later. Discovery now imports `core.mdns`
directly and owns its decode table; the copied codec, vectors and generator are
removed. Core owns the wire implementation and independent vectors. The consumer
checks Internet classes, answer/additional sections and decoded data tags, and a
malformed message cannot partially populate the peer list. An unrelated oversized
TXT no longer hides a usable complete service bundle.

The network thread remembers only successful membership, retries joins and sends
on its existing two-second poll, preserves a failed packet for retry, and publishes
diagnostics separately from an empty peer list. Interface index/address/carrier
changes clear old candidates and restart browsing and announcements. Orderly stop
sends a best-effort goodbye before socket shutdown. The disk thread rejects a
confirmed server UID different from the selected paired UID before browsing;
discovery withdrawal or a conflicting endpoint leaves a live authenticated socket
and its key intact.

## Verification

| Check | Exit | Result |
|---|---|---|
| `zig build fmt` | 0 | Formatting checked |
| `zig build --summary all` | 0 | 69/69 steps; all programs and suites compiled for Linux and the deck |
| `zig build test --summary all` | 0 | 33/33 steps; pure, system and encoded suites passed |
| `test-deck`, deck/drive/supervisor/boot/root | 0 | Eight test binaries, boot and root passed on the first run; no whole coordinator-only set requested |

Host logs are the worktree's `.tmp/multicast-build-final.log` and
`.tmp/multicast-test-final.log`. The earlier focused real-kernel membership check
and adopted pure/system suites also exited 0. Initial development compile/format
errors were corrected before these final checks.

Emulator command:

```sh
XZII_HOLDER=ninep-browser zig build test-deck -Dtest-area=deck -Dtest-area=drive -Dtest-area=supervisor -Dtest-area=boot -Dtest-area=root
```

Pass lines from `.tmp/multicast-test-deck-final.log`:

```text
test-deck: 8 test binaries passed on the emulator's machine (only the areas deck, supervisor, drive, boot, root) in 126456 ms (lease wait 1165 ms; kernel bd03c76ec2b1 utility; emulator ac32aff0c7907698e6f2256b80c1f84ac6003dc1 (QEMU 8dee9dd5cebc)); 5 of the console's lines had a kernel line inside and were put back together
test-deck: the machine's first program said all 11 expected lines and turned the machine off at its switch (the area boot) in 4013 ms (lease wait 292 ms; kernel bd03c76ec2b1 utility; emulator ac32aff0c7907698e6f2256b80c1f84ac6003dc1 (QEMU 8dee9dd5cebc))
test-deck: the machine's first program said all 10 expected lines, the machine answered all 17 questions over SSH, and it was turned off at its switch (the area root) in 13514 ms (lease wait 200 ms; kernel bd03c76ec2b1 utility; emulator ac32aff0c7907698e6f2256b80c1f84ac6003dc1 (QEMU 8dee9dd5cebc))
```

Host load was 4.57 at the start and 3.64 during the test-binary run. The runner
removed its successful temporary machines; no failed run was retried. The lease
was released. `kernel.lock` did not move. Areas os, board, links, far, display and
restart were not requested for this slice.

## Remaining work and desktop

The shared plan is `<projects>/zlktr-core/docs/plan.md`, MC2–MC8. Per-record
cache lifetimes, split-packet resolution, goodbye/flush grace, complete responder
scheduling and ingress interface/source/truncation checks remain. Senders still
need complete four-record bundles. The new interface lookup is bounded to 16
IPv4 address rows; it refuses a full or ambiguous list. No stack budget was raised
or lowered. Polling is not a replacement for complete ingress metadata handling.

The desktop worktree `<projects>/zlktr-desktop/.tmp/ninep-resume` was checked
clean at `2d1e8fe`. It tracks interface name/index/address and carrier changes,
rebuilds advertisements while preserving TCP identity/keys, and filters received
metadata. Its owner reports 20/20 tests and native/Linux builds with core
`7dc9718`; the peer contract passes 1/1 against XZ `61ec87c` (implementation
`383b829`). Evidence is in `<vault>/runs/zlktr-desktop/20261125-discovery-interfaces/`.
This session inspected `peer-check.log` and `verification.json`.

The versioned native executable for Colin's manual restart is
`<projects>/zlktr-desktop/.tmp/run/9p-2d1e8fe/zlktr`, under the desktop repository,
not inside its worktree. Its SHA-256 was independently checked against that
verification record:
`d22053c72f88b9fc1152b2d48196499a047c52fe68241ca4710fa651161c0705`.
The desktop hand-over owns the restart command; this session did not run it.

The earlier pinned matrix, XZ `383b829` / desktop `7b323f2` / core `895459b`,
also passed 1/1: `<vault>/runs/zlktr-desktop/20261125-discovery-lifecycle/peer-383b829.log`
and `.json` record exit 0, matching commit hashes and stable inputs. This session
inspected those artifacts too. These are the desktop owner's executed checks,
not repeats here. XZ's full build/suite/emulator evidence above remains on core
`895459b`; the newer core revision has the peer-contract check, not a new full
XZ validation in this session.
Its native TCP probe explicitly reports `localNetworkDenied`; its latest raw
multicast send remains `HostUnreachable` and must be rechecked after permission
is enabled. The owner asked Colin about the responsible application's Local
Network setting. Live discovery-to-pair-to-browse-to-LOAD remains unverified.

This slice performs no unit trial, changes no running desktop server and publishes
no boot image. Emulator loopback results do not prove the external switch path.

The next physical sequence, read-only unit checkpoint and bounded RAM restoration
plan are in [ninep-unit-checklist.md](ninep-unit-checklist.md). Its checks are pending;
preparing the checklist did not activate another trial.

## Specification and decisions

`spec/net.md` describes the imported codec, placed decode table, membership/retry
and withdrawal behavior, diagnostic publication and the remaining profile gaps.
`spec/files.md`, A peer, adds the authenticated-UID gate and distinguishes discovery
expiry from socket failure. Decisions D93 and D124 still supply the product scope;
N31 points to the vectors' new core owner and N49 records this session's recovery
defaults. Core's message relayed development authorization, not separately confirmed
here against Colin's own words in that thread; no new product choice is attributed
to him. The obsolete local generator row is removed from AGENTS.md.

Every changed spec/decision hunk, compared with `2225801` (line numbers in this
hand-over's tree):

| File | Before | Now |
|---|---|---|
| `spec/files.md` | 275 | 275–279 |
| `spec/net.md` | 21; insertion after 22; insertion after 30 | 21; 23; 32 |
| `spec/net.md` | 47–48; 50–51 | 49–52; 54–55 |
| `spec/net.md` | 65; 69; insertion after 85 | 69–74; 78–83; 100–105 |
| `spec/net.md` | 113 | 133–134 |
| `takeover/decisions.md` | 234; insertion after 251 | 234; 252 |
