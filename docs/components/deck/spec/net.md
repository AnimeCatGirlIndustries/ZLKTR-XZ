# deck: the network

## Purpose

The deck's own 9P server, so that a desktop can pair with the deck by a code the deck shows
and come back by the key the pairing gave ([the plan](../notes/peer-plan.md), steps P1 and
P2), and its discovery on the network: the deck announced as a `_zlktr._tcp` service and the
devices that announce one kept (P4). The tree it serves is `device` alone. The settings
menu asks for pairing; the disk thread connects out to a discovered desktop for its files,
as [files](files.md#the-file-navigator) specifies.

## Interfaces

| Piece | Is |
|---|---|
| `src/deck/net/identity.zig` | the deck's uid from the supervisor's identity record (`config.net.identity_record`: a `mac` and a `serial` line, or `missing <why>`), by zlktr-core's `ids.controllerUid`. No uid for a record that is not that form |
| `src/deck/net/pairing.zig` | `Pairs`: the code shown (core's `pairing.Shown`), the session keys kept by the client's uid (`config.net.keys`, the oldest given up), and `Pairing`, what the screen draws |
| `src/deck/net/tree.zig` | `Host`, the tree core's server machine serves, and `Server`, one connection's machine over it |
| `src/deck/net/request.zig` | `Request` (`pair`, `cancel`) and its ring |
| `src/deck/net/connection.zig` | The outgoing connection's state, server name, address and port, published by the disk thread; no session key is exposed |
| `src/deck/net/mdns.zig` | mDNS messages: `A`, `PTR`, `SRV` and `TXT` records decoded from a datagram (compression followed back only, a loop or a forward pointer refused) and written into one, names compressed as another implementation compresses them. Std only, no I/O, capacities at compile time, vectors as data (`testdata/mdns.txt`, made by python-zeroconf through `tools/mdns_vectors.py`): written to zlktr-core's rules to move there unchanged |
| `src/deck/net/discovery.zig` | `Discovery`: the deck's instance (`<name>-<uid>._zlktr._tcp.local`) and host (`deck-<uid>.local`), what is due to be sent, and the devices kept, from what is heard |
| `src/deck/threads/Net.zig` | `deck-net`, the thread, and `Net.Shared` |

What another thread reaches is `Net.Shared`, placed once by the program:

| Field | Is | Whose |
|---|---|---|
| `pairing` | an `rt.Published(Pairing)`: `code` (the six digits as values 0 to 9 while shown), `until_ns` (when it stops standing, monotonic), `tries`, `ended` (`paired`, `expired`, `refused` for tries spent, `cancelled` at the deck) with `ended_ns`, `paired` (the last client's uid) and `paired_name` (its name as its announcement gave it, filled in when discovery hears it, the pairing published again then) | the thread publishes when it changes; the screen reads |
| `peers` | an `rt.PublishedList(Peer, config.net.peers)`: each device found, its uid, kind (`desktop`, `deck`, `other`), name, address, port and when its records run out, and the session key kept for it at a pairing, when one is (published again when a pairing keeps one) | the thread publishes when they change; the disk thread (P5) and the screen read |
| `requests` | the ring of `Request` | the controls thread alone pushes, then adds to `wake` |
| `wake` | the counter the thread's ring wakes on | anyone adds |

## Behaviour

| When | The thread |
|---|---|
| The program starts | after the disk thread: the identity record read and the uid made; with none, said in the log and not started. Started, it binds `config.net.port` (564) on every address and listens. A thread that cannot be had is said and the program plays on: nothing of it ends the program |
| A client connects | accepted while fewer than `config.net.connections` are held; each its own core `Server` (`config.net.fids` fids, one pending slot, which the tree never uses: every answer is given at once) |
| A message arrives | taken whole (its size word first: under 7 or over `config.net.msize` ends the connection), answered with the time, 48 fresh random bytes and the connections still free handed to the host, and its reply sent before the next message is taken |
| It is asked `pair` | a code from 8 random bytes, shown for core's minute with core's three tries, and published |
| It is asked `cancel` | the code shown ends at once, `cancelled` published; a client that answers it then is refused, as with no code shown (Colin, 2026-11-24: CANCEL on the code's box) |
| A code is shown | looked at every `config.net.tick_ms`: its minute out is `expired`, its tries spent `refused`, a try spent its count |
| A pairing is accepted | core's machine hands over the key: kept for the client, the code gone, `paired` published with the client's uid |
| A client resumes | core's machine checks the response against the key kept for the client's uid; one never given is refused `not_paired` |
| The connection ends | at the client's close, a receive or send that fails, or a message that is not 9P: the machine reset, the socket closed |
| Its address is looked at (every `config.net.address_every_ms`, and at its start) | the address the kernel sends to the mDNS group from, by its route (the supervisor's network puts one over the Ethernet): the group joined on that interface and sent to from it, the one before left. No route, no address: nothing announced |
| It has an address, new | it announces itself twice, a second apart (RFC 6762, 8.3): PTR, SRV (port 564), TXT (`uid`, `kind=deck`, `name`) and A; and asks for the service at once, a second later, then every `config.net.browse_every_s` |
| A question is heard for its service, instance or host | it answers at once with the same records |
| An answer is heard | a device is kept from its instance's PTR, SRV and TXT and its host's address together, until the least of its records' TTLs runs out; a TTL of 0 lets it go; its own announcement, heard back, is not a device |
| It is asked to stop | each socket shut down, which ends a queued accept or receive at once, and what was in flight waited for, at most `config.net.stop_within_ms`; then its ring and sockets closed. Without the wait a queued accept held the port past the close, until the ring's teardown, which the kernel finishes later: a start straight after found 564 in use |

| Node | Is |
|---|---|
| `/` | a directory holding `device`; a read gives `device`'s stat entry whole |
| `device` | core's `Device` record of the deck: its uid, kind, `config.net.name`, the build's commit, the connections still free; versions, rows and write-ahead 0, since the tree is `device` alone and the deck reads no library |

An attach names the device's tree (empty); a library's uid is refused `no_such_library`.
Every write, create, remove and wstat is refused `read_only`.

## Limits and budgets

A connection holds a receive buffer of `config.net.msize` and a reply buffer of the
machine's `outBytes(msize)`: about 128 KiB, so two are about 256 KiB, in the thread's value,
placed by the program. Nothing is allocated. A datagram in and one out are 9000 bytes each (RFC 6762's most). Decoding a datagram holds sixteen records by value on the thread's stack, which is 256 KiB (`config.net.stack_bytes`): 64 KiB was overrun.

## How it is checked

Pure, beside the code. `mdns.zig`, over python-zeroconf's datagrams: a PTR query, and ours writes the same bytes; a desktop's compressed answer decoded to its instance, port, target, TXT and address; the deck's announcement as our writer writes it is zeroconf's bytes exactly; a cut message, a self-pointer and a forward pointer refused; labels too long or empty refused. `discovery.zig`: nothing is sent with no address; given one, two announcements a second apart (zeroconf's bytes) and two questions; a question for the service answered at once, one for another not; a desktop's answer kept until its records run out; the deck's own announcement not kept; a goodbye lets a device go. `identity.zig`: a record's address and serial give core's uid; a
record saying what is missing, or not the form, gives none. `pairing.zig`: a code asked for
is its digits for its minute with its tries; its minute out is `expired`; tries spent are
said, and the last is `refused`; an accepted key is kept by uid and the code gone,
`paired`; the same client's key replaced, a full table's oldest given up. `tree.zig`, over
core's machine with a client of core's codec and pairing: a client pairs by the code shown
and attaches, the key is kept and the code gone; `device` decodes as core's record of the
deck; the root lists `device`; a name not held is refused, a write refused; with no code
shown an attach without a pairing is refused.

System, `tests/system/deck/net_test.zig`, the thread started as the program starts it with
a uid of the test's, on the loopback (brought up first where it is down, as on the
emulator's test machine): a code asked through the ring is published; core's opening pairs
with it typed; `paired` is published with the client's uid; `device` reads as the deck's
record; a second connection resumes with the key alone; a key never given is refused. In
the deck's 32-bit build on the emulator as well. And discovery: where there is no route to the mDNS group (the emulator's test machine), one is asked over the loopback with the loopback's address as its source, as `ip route add 224.0.0.0/4 dev lo src 127.0.0.1` does, and taken away after; the deck's announcement is heard on the group, its kind `deck`, its port 564 and its address the one multicast leaves from; a desktop's answer, written in the test, is published as a device with its uid, kind, name, port and address; a question for the service is answered. And a code asked and then ended through the ring is published `cancelled`, and core's opening with it typed then fails; the thread started three times in one binary binds 564 each time.

## NETWORK

[D122–D124](../../../takeover/decisions.md#the-9p-browser-2026-11-25) are the
requirements. MENU opens the existing settings panel; NETWORK is its fifth tab,
following INFO so existing tab numbers keep their meaning. It shows Ethernet link
status and the local address, PAIR, the outgoing 9P connection state, server name,
server address and port, and FILES. The endpoint comes from discovery; it is read
only on this screen. Disconnected endpoint fields say "--".

PAIR uses the same network request as SYSTEM's existing PAIR row. The displayed
code and CANCEL keep their existing presentation; CANCEL goes to the network
thread. When the deck has no identity and cannot serve, PAIR is inactive. Touches
go to a whole brake overlay first, then the pairing dialog, then the menu beneath.

FILES opens the [file navigator](files.md#the-file-navigator). The disk thread
continues its existing rule of connecting to the first discovered desktop for
which it holds a key. This screen does not choose among multiple paired desktops
or add a manual endpoint editor.

## Gaps

| Gap |
|---|
| The emulator's machine has no identity record, so the program serves nothing there; the system test starts the thread with its own uid |
| A connection held by a client that never sends holds its place until the client goes: no deadline |
| The pairing's arithmetic on the unit's processor is unmeasured (core's M3); on the emulator the whole system test takes a few seconds |
| Nothing is sealed: unsealed sessions are allowed for now (Colin, 2026-11-23) |
| The deck does not probe for its names before it announces them (RFC 6762, 8.1): they hold its uid. It says no goodbye at its stop |
| Deck to deck on the emulator's wire (two machines on `--wire`) is not run: the runner starts one machine; the system test is on one machine's loopback |
