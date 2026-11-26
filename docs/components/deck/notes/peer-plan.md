# deck: the plan for serving 9P and finding peers

The deck serves 9P and finds desktops on the network, so that a desktop can pair with it
and the deck can then play the desktop's files. The deck shows a code and the person types
it on the desktop; the session key is kept in memory only; LOAD takes a peer's first
loadable file; unsealed sessions are allowed for now (Colin, 2026-11-23, recorded in
[files-plan.md](files-plan.md#asked-of-colin)). Colin gave this to the files session (through the
coordinator, 2026-11-24).

**Done (D127, Colin, 2026-11-26: "It pairs, displays pages of files correctly, loads songs and
plays. You need to treat it like it's done").** Every step below is built, P3 by the controls'
and the screen's sessions on this plan's seams, and shown on the unit (P6). What is built is
specified in [net.md](../spec/net.md) and [files.md](../spec/files.md#a-peer); the file navigator a
person browses a peer's files with, built since by the screen's and the files' work, is in
[files.md](../spec/files.md#the-file-navigator). The files plan's peer-read readings
([V7](files-plan.md#the-numbers)) were read over Wi-Fi and are closed by D127. This plan is kept
as the record of the order and the seams; it owes nothing.

## What exists

| Piece | Where | Gives |
|---|---|---|
| The server machine | zlktr-core `src/ninep/server.zig` ([its spec](../../../../../zlktr-core/docs/spec/ninep.md#the-server-machine)) | one connection: whole messages in, replies out, no I/O, no clock, no random. The tree is served through a `Host` type of ours, and any request may be answered later with a token. `Tauth`'s pairing runs inside it: the host gives it the code shown (`pairing.Shown`), the key held for a client, the time and 48 random bytes, and is told the key to keep (`keepSession`) |
| Pairing | core `src/ninep/pairing.zig` | CPace. A six-digit code shown for a minute, three tries (`constants.ninep.pairing`); the serving side judges, so a deck that shows the code is the server, as built. The key is 64 bytes, kept until the server stops |
| The client machine and the opening | core `src/ninep/client.zig`, `opening.zig` | the deck as a client. Resumes under a key the deck already holds (`Proof.session`): the key it kept as a server is the one it connects out with ([core's plan](../../../../../zlktr-core/docs/ninep-plan.md#how-a-deck-meets-a-desktop)) |
| The deck's session glue | `src/deck/files/peer.zig`, merged with P5, its caller; the `peer-read` probe stays on branch `peer-volume`, never merged | the client machine over a socket on the disk thread's ring, tested against core's server machine. The probe `peer-read` reads a desktop's files through it |
| The tree | core [tree.md](../../../../../zlktr-core/docs/spec/tree.md) | what a device serves. Its server is a thread of its own, not the disk thread |
| Discovery | core `constants.ninep.service = "_zlktr._tcp"`; tree.md: mDNS/DNS-SD with the device's `uid`, kind and name in TXT (proposed, core's O35). The deck serves on 564, a desktop above 1024, announcing its port | names only: no codec exists in any project |
| The deck's identity | the supervisor's `/run/deck.identity` (the Ethernet address and the serial, `src/supervisor/identity.zig`) | a uid as core's O32 recommends: a one-way hash of the two, only the uid leaving the unit |
| The network | the supervisor's plan: DHCP, an IPv4 link-local address beside it, and a route for IPv4 multicast on the Ethernet (`image/net/zcip.script`) | what mDNS needs. No daemon is wanted: the deck's own code answers and asks |

## The shape

| Decision | Proposed | Because |
|---|---|---|
| Threads | one thread, `deck-net`, on the program's core in the default class, with its own ring: the listening socket, each served connection, and mDNS's socket | tree.md puts the server on a thread of its own; discovery is the same thread's few packets. The deck as a client stays on the disk thread (the files plan's Y2), which reads the files it plays |
| What crosses | `deck-net` publishes the pairing's state (for the screen) and the peers found with their keys (for the disk thread); it takes requests on a ring (pair, from the controls thread) | as every thread here: published values and request rings, nothing shared that is written twice |
| The tree served first | `device` alone, and the auth file. The rest of tree.md (`state`, `events`, `ctl`, `lib/`) comes with what it serves | pairing needs no more than an attach. Nothing the deck holds yet is a library |
| Keys | held in `deck-net`'s value, a table of a few, by the client's uid; gone at the program's end | Colin: in memory only |
| mDNS | our own pure codec of the few records needed (PTR, SRV, TXT, A; a query and an answer; names compressed), and a responder and browser over it on `deck-net`'s ring | xzii's plan said the same; there is nothing to import |

## Steps

| | Step | Shown by | Needs |
|---|---|---|---|
| P1 | **Built.** The deck's identity: its uid (core's O32 hash of `/run/deck.identity`), its kind, its name; the `device` value as core's records write it | pure tests with a record made in the test | core's records for `Device` (asked if not there) |
| P2 | **Built**, the system test with core's opening as the client. `deck-net` serving: 564 bound, connections accepted up to a `config.net` count, each on core's `Server` with our `Host` (`device` and the auth file); pairing judged on the deck's `Shown`; the key kept | pure tests of the `Host` over core's machine; a system test on a real kernel in which core's client, through `files/peer.zig`, pairs over loopback with a code, reads `device`, and comes back resuming with the key | P1; `peer-volume` merged under this caller |
| P3 | **Built** by the controls' session (the step's `net` effect: SYSTEM's, now NETWORK's, PAIR row asks `pair`; the code box's CANCEL asks `cancel`) and the screen's (the code box, PQ6), on `Net.Shared`. Pairing asked at the deck: a control asks, the code is shown for its minute, three tries; what the screen shows published | pure tests of the state; on the emulator, the runner as the desktop pairing with the code the deck published | the controls' and the screen's sessions (the seam below) |
| P4 | **Built**, the machine case deck to deck on `--wire` left for when the runner starts two machines; the system test is on one machine's loopback. Discovery: the codec; the deck announced (`_zlktr._tcp`, its port, TXT `uid`, `kind`, `name`) and answering; desktops browsed and kept while their records live | pure tests of the codec, every record made in the test; a system test on loopback multicast; on the emulator, if its network carries multicast (asked of the emulator's session) | P1 |
| P5 | **Built**, as P5a to P5c below ([the files spec](../spec/files.md#a-peer)). Connecting out: a desktop found whose uid has a key is opened by the disk thread as a volume (`files/peer.zig`, resuming); LOAD takes its first loadable file when no stick has one; the session's end is a pull | on the emulator, the runner serving with core's machine and announcing itself; a load and a cut cable | P2, P4 |
| P5a | Part of P5: the peer's session on the disk thread's ring. `files/peer.zig` (from `peer-volume`, its first caller here) and a second case in `Files`: a peer volume, whose open, read and close are core's client requests and whose socket is sent and received on the same ring; the session's end detaches the volume as a pull does | a system test: `Files` over a socket to core's server machine in the test, serving bytes the test made; a far end that closes | P2 |
| P5b | Part of P5: the disk thread connects. `Net.Shared.peers` carries a found device's key when one is kept; the disk thread opens a session to the first desktop with one, resuming, and a peer volume stands beside the sockets' drives, its state published as theirs is | a system test with a peers list the test publishes | P5a, P4 |
| P5c | Part of P5: LOAD from a peer. With no stick holding a file the loader takes, the first file of the peer's `lib/<library>/audio/`, in the order of the names' bytes (Colin: LOAD takes a peer's first loadable file), read through the same window | the load's system or machine case with core's server in the test serving a WAV made in the test; a cut cable (the far end closing) leaves the track `gone` | P5b |
| P6 | **Done** by D127: shown on the unit by Colin, 2026-11-26. On the unit: Colin pairs his desktop with the code on the deck's screen, the deck finds it, LOAD plays from it; the server's and mDNS's cost a turn | readings in the files plan | P5; Colin's server, wired and on Wi-Fi |

## What the screen shows (the seam with the screen's session)

Agreed with the screen's session (2026-11-24): `Net.Shared.pairing: rt.Published(Pairing)`,
read by the drawing thread, published only when something changes.

| Field | Is |
|---|---|
| `code` | `?[6]u8`: the six digits as values 0 to 9 while shown, else none |
| `until_ns` | when the code stops standing, on the monotonic clock the frame's time is on: the screen counts down from it every frame |
| `tries` | wrong responses still allowed |
| `ended` | why the last code went away, `paired`, `expired` or `refused` (out of tries), with its `ended_ns`, so the screen can say it for a moment |
| `paired` | the last peer paired: its uid and its name as its announcement gives it. The screen folds the name to its face's characters |

Agreed with the controls' session (2026-11-24): the step has an effect `net: net.Request`
beside `disk`, `pair` its one case; the controls thread pushes it onto `deck-net`'s ring and
signals its wake, counting a request the ring has no room for, as for the disk thread. This
thread hands the ring and the wake to the controls thread in a small `Net` handle, as `Disk`
is. The step's part ends at asking: the code and its minute are this thread's state. A code is
never asked for from the network (core: "nothing on the network issues one").

## What the supervisor's network provides

Nothing more than it does: an address (DHCP, or link-local without a DHCP server) and the
multicast route. No mDNS daemon in the root image. Whether the deck program may bind 564,
a privileged port, as it is started: to check in P2. If it may not, a `config.net` port above
1024 is the change, announced as a desktop's is.

## Open

| | Question | Proposed |
|---|---|---|
| PQ1 | The codec's home: here, or core (the desktop announces through its own system's service, so only the deck needs it) | here, `src/deck/net/`, unless core wants it |
| PQ2 | The name a deck announces | the name `device` gives, from config, the same on every unit until there is a way to set it |
| PQ3 | Whether the emulator's network carries multicast between the machine and the runner | answered by the emulator's session (2026-11-24): not between the machine and the host (QEMU's user network). Two machines on one wire (`--wire`) carry it between them, so P4's machine case is deck to deck; a runner-side end on the wire is the emulator session's to add when a test asks |
| PQ4 | How many connections the deck serves and how many keys it keeps | 2 and 4, first values in `config.net`, each a page's message size of 64 KiB (xzii's plan) |
| PQ5 | Which control asks the deck to pair | **Answered, Colin, 2026-11-24: a PAIR row in the settings menu's SYSTEM tab**, with the menu's rules once MENU is charted. Was: Colin's. The controls' session proposes a PAIR row in the settings menu's SYSTEM tab, touched (seen, and the code is shown on the same screen); the other is SHIFT+MENU, hidden. Put to him at P3 |
| PQ6 | Where the code is drawn, and whether it has a CANCEL | **Answered, Colin, 2026-11-24: a box centred across both decks under the bands, over the decks and the settings menu, under the brake and start panels; and a CANCEL, which ends the code at once (the request `cancel`, the ending `cancelled`), the desktop then refused.** Was: Colin's, put to him by the screen's session: a box across both decks under the bands, over the decks and the settings menu, under the brake and start panels. A CANCEL would be a controls input and a second request case here |
