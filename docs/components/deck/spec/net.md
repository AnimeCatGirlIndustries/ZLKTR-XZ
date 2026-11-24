# deck: the network

## Purpose

The deck's own 9P server, so that a desktop can pair with the deck by a code the deck shows
and come back by the key the pairing gave ([the plan](../notes/peer-plan.md), steps P1 and
P2). The tree it serves is `device` alone. What is not built is the plan's other steps:
the control that asks for a code (P3), discovery (P4), and the deck connecting out (P5).

## Interfaces

| Piece | Is |
|---|---|
| `src/deck/net/identity.zig` | the deck's uid from the supervisor's identity record (`config.net.identity_record`: a `mac` and a `serial` line, or `missing <why>`), by zlktr-core's `ids.controllerUid`. No uid for a record that is not that form |
| `src/deck/net/pairing.zig` | `Pairs`: the code shown (core's `pairing.Shown`), the session keys kept by the client's uid (`config.net.keys`, the oldest given up), and `Pairing`, what the screen draws |
| `src/deck/net/tree.zig` | `Host`, the tree core's server machine serves, and `Server`, one connection's machine over it |
| `src/deck/net/request.zig` | `Request` (`pair`) and its ring |
| `src/deck/threads/Net.zig` | `deck-net`, the thread, and `Net.Shared` |

What another thread reaches is `Net.Shared`, placed once by the program:

| Field | Is | Whose |
|---|---|---|
| `pairing` | an `rt.Published(Pairing)`: `code` (the six digits as values 0 to 9 while shown), `until_ns` (when it stops standing, monotonic), `tries`, `ended` (`paired`, `expired`, `refused`) with `ended_ns`, `paired` (the last client's uid) | the thread publishes when it changes; the screen reads |
| `requests` | the ring of `Request` | the controls thread alone pushes, then adds to `wake` |
| `wake` | the counter the thread's ring wakes on | anyone adds |

## Behaviour

| When | The thread |
|---|---|
| The program starts | after the disk thread: the identity record read and the uid made; with none, said in the log and not started. Started, it binds `config.net.port` (564) on every address and listens. A thread that cannot be had is said and the program plays on: nothing of it ends the program |
| A client connects | accepted while fewer than `config.net.connections` are held; each its own core `Server` (`config.net.fids` fids, one pending slot, which the tree never uses: every answer is given at once) |
| A message arrives | taken whole (its size word first: under 7 or over `config.net.msize` ends the connection), answered with the time, 48 fresh random bytes and the connections still free handed to the host, and its reply sent before the next message is taken |
| It is asked `pair` | a code from 8 random bytes, shown for core's minute with core's three tries, and published |
| A code is shown | looked at every `config.net.tick_ms`: its minute out is `expired`, its tries spent `refused`, a try spent its count |
| A pairing is accepted | core's machine hands over the key: kept for the client, the code gone, `paired` published with the client's uid |
| A client resumes | core's machine checks the response against the key kept for the client's uid; one never given is refused `not_paired` |
| The connection ends | at the client's close, a receive or send that fails, or a message that is not 9P: the machine reset, the socket closed |
| It is asked to stop | its ring and sockets closed |

| Node | Is |
|---|---|
| `/` | a directory holding `device`; a read gives `device`'s stat entry whole |
| `device` | core's `Device` record of the deck: its uid, kind, `config.net.name`, the build's commit, the connections still free; versions, rows and write-ahead 0, since the tree is `device` alone and the deck reads no library |

An attach names the device's tree (empty); a library's uid is refused `no_such_library`.
Every write, create, remove and wstat is refused `read_only`.

## Limits and budgets

A connection holds a receive buffer of `config.net.msize` and a reply buffer of the
machine's `outBytes(msize)`: about 128 KiB, so two are about 256 KiB, in the thread's value,
placed by the program. Nothing is allocated.

## How it is checked

Pure, beside the code. `identity.zig`: a record's address and serial give core's uid; a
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
the deck's 32-bit build on the emulator as well.

## Gaps

| Gap |
|---|
| Nothing asks for a code yet: the controls' binding waits for Colin's choice of control (the plan's PQ5) |
| The emulator's machine has no identity record, so the program serves nothing there; the system test starts the thread with its own uid |
| A connection held by a client that never sends holds its place until the client goes: no deadline |
| The pairing's arithmetic on the unit's processor is unmeasured (core's M3); on the emulator the whole system test takes a few seconds |
| Nothing is sealed: unsealed sessions are allowed for now (Colin, 2026-11-23) |
| The paired client's name: with discovery (P4) |
