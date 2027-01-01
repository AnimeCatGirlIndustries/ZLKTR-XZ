# deck: the network

The deck is three things on the network, all over IPv4 on the Ethernet interface the
supervisor brings up:

| Role | Thread | Does |
|---|---|---|
| 9P server | `deck-net` | serves the deck's own tree (`/` and `device`) on TCP port 5640 to a desktop that pairs by the code the deck shows, or comes back with the key that pairing gave |
| mDNS responder and browser | `deck-net` | announces the deck as a `_zlktr._tcp` service and keeps the devices that announce one |
| 9P client | `deck-disk` | connects to the first desktop found that has paired to the deck, resumes with the kept key, and reads its files for the file navigator and LOAD |

The 9P codec, the pairing (CPace) and the table of its code and keys, the server and client
machines, the mDNS codec and discovery's machine are zlktr-core's (`ninep`, `mdns`,
`discovery`; its `docs/spec/ninep.md`,
`mdns.md`, `discovery.md`, `tree.md`). The deck has no copy of any of them: it owns the
sockets, the threads and the tree.

## Where it is

| File | Holds |
|---|---|
| `src/deck/threads/Net.zig` | the thread `deck-net` and `Net.Shared`: the listening socket, the connections, the mDNS socket, one ring |
| `src/deck/net/identity.zig` | the deck's uid from the supervisor's identity record, by core's `ids.controllerUid` |
| `src/deck/net/pairing.zig` | `Pairs`: core's `ninep.pairs` (the code shown, the session keys kept) with `net.keys` keys; `Pairing`: what the screen draws, core's view with the paired peer's name |
| `src/deck/net/tree.zig` | `Host`, the tree core's server machine serves; `Link`, one connection over it: zlktr-core's server link (`ninep.link.Server`), the machine in it |
| `src/deck/net/request.zig` | `Request` (`pair`, `cancel`) and its ring of `net.requests_waiting` |
| `src/deck/net/found.zig` | `Found`: a device discovery heard (core's `discovery.Peer`) with the session key kept for it, as the thread publishes it. Discovery itself (the deck's records, what is due to be sent, the peers kept from what is heard) is core's `discovery.Discovery`, a field of the thread |
| `src/deck/net/multicast.zig` | the interface multicast leaves from, the mDNS socket and its group membership |
| `src/deck/net/outgoing.zig` | `Outgoing`: the outgoing connection as the disk thread publishes it |
| `src/os/net.zig` | every socket call: the listener, the stream out, the mDNS group's socket and membership, the interface found (`find`, the one way the info screen and discovery find it), and the kernel's word that the network changed (`watch`) |
| `src/deck/net/plays.zig` | `Plays`: plays not yet answered by the device that holds their files, and the ask of one on its `ctl`. Pure |
| `src/deck/threads/Disk.zig` (`reach`, `connect`, `connected`, `told`, `sayPeer`, `browse`) | the client: the connect, the resume, what core's `ninep.reach` asks done, the navigator's ops |
| `src/deck/files/Files.zig` (`attachPeer`, `pump`, `abandon`) | the peer's session on the disk thread's ring: its socket's bytes, the table of files, an op's deadline. The session as a volume is zlktr-core's `files.peer` |
| `src/deck/disk/browser.zig` | the file navigator: one directory read to its end, a window of its names kept, its pages read from there |
| `src/deck/disk/Loader.zig` (`listed`, `loadPath`) | LOAD from a peer |
| `src/deck/app/lifecycle.zig` | reads the identity record, starts and stops the thread, wires the threads together |

## The numbers

All in `src/deck/config.zig`; core's are in its `src/constants.zig`.

| Entry | Value | Is |
|---|---|---|
| `net.port` | 5640 | the TCP port served, on every address: zlktr-core's `constants.ninep.port` |
| `net.identity_record` | `/run/deck.identity` | the supervisor's record the uid is made from |
| `net.connections` | 2 | connections served at once |
| `net.backlog` | 4 | connections waiting to be accepted |
| `net.fids` | 16 | fids one connection may hold, the auth fid among them |
| `net.msize` | 65,536 | the message size the deck offers as a server and asks as a client; core takes no less than 32,768 (`ninep.msize_min`) |
| `net.keys` | 4 | session keys kept, by the client's uid |
| `net.name` | `DECK` | the name in `device` and in the announcement |
| `net.tick_ms` | 100 | how often a code shown is looked at |
| `net.retry_ms` | 2,000 | the wait before a look at the interface, a join of the group or an mDNS send that failed is tried again |
| `net.ring_entries` | 16 | the network thread's ring |
| `net.requests_waiting` | 4 | what the controls thread may have asked of the network thread before it takes them |
| `net.device_bytes` | 128 | the most `device`'s record takes |
| `net.browse_every_s` | 60 | the gap between questions for the service, after the first two |
| `net.peers` | 8 | devices kept from their announcements |
| `net.reconnect_ms` | 5,000 | the wait before the client tries a desktop again, and before a play is asked again of a holder that said `busy` |
| `net.plays` | 16 | plays kept until the device that holds their files has answered |
| `net.open_within_ms` | 5,000 | what the client's connect and its session's opening may take together |
| `net.prove_within_ms` | 60,000 | how long a connection served may go without proving itself: as long as a code shown stands |
| `net.stop_within_ms` | 500 | what the server's stop allows for work in flight (see Open) |
| `net.stack_bytes` | 262,144 | the thread's stack |
| `files.peer_files`, `files.peer_in_flight` | 8, 6 | files open and requests in flight on the outgoing session |
| `load.read_within_ms` | 10,000 | the deadline of a navigator's op, and of the flush of a request given up |
| `load.listing_bytes` | 16,384 | the buffer a directory is listed into, as many times as its entries take: the navigator's and plain LOAD's |
| `browser.entries`, `browser.path_bytes` | 32, 4,096 | rows a page, and the longest path from a volume's root, a peer's beginning `lib`: Core's `constants.files.path_bytes`, not the deck's own number |
| core `ninep.pairing.code_digits`, `code_life_ns`, `code_tries` | 6, 60 s, 3 | the code |
| core `mdns.group`, `mdns.port`, `mdns.datagram_bytes` | 224.0.0.251, 5353, 9,000 | the mDNS group and the datagram buffers |

## The thread

`deck-net` runs on `board.cores.program` in the default class. It waits in one ring and
nowhere else: the accept, each connection's receive and its send, its wake counter, the mDNS
receive, the kernel's word that the network changed, and one timer.

| When | What happens |
|---|---|
| The program starts | `lifecycle.run` reads `net.identity_record` and makes the uid. With no uid (the record unreadable, `missing <why>`, or with no `mac` line; its `serial` line is not read: the uid is from the address alone) the thread is not started and nothing is served, announced or connected to: `the unit has no uid (...): the deck serves nothing` |
| The thread starts | after the disk thread, before the decks. It binds `net.port`, opens the mDNS socket, publishes an idle `Pairing`, and only then says it is in place: `serving 9P on port 5640`. The program waits 5 s for that |
| The start fails | a port or a socket that cannot be had ends the thread; nothing is published, so the screen says PAIR NOT SERVING and the controls ask nothing. The program plays on |
| The thread ends by itself | the program's beat sees it ended, joins it and starts it again at once, keeping the session keys it kept (a desktop that paired comes back with its key; a code that was shown is gone). A PAIR asked meanwhile waits on the thread's ring for the thread that comes back. One that cannot be started again leaves the deck serving nothing, and PAIR looking live (Open). The log says the first three times and every sixtieth after |
| The program stops | after the draw thread, before the disk thread: one goodbye is sent, every socket is shut down, and what is in flight is waited for |

Nothing of the thread ends the program. It allocates nothing: two connections of core's
link each (what has arrived, one request and its reply, `net.msize` each), about 384 KiB
together, and two
datagram buffers of 9,000 bytes, all in the thread's value, which the program places.

## The 9P server

| Part | Behaviour |
|---|---|
| Connections | accepted while fewer than `net.connections` are held; a third waits in the backlog. One that has not proved itself (paired by the code, or resumed by a key) within `net.prove_within_ms` of its accept is closed, its place free again. Each is one of core's server links over the tree (`net.fids` fids, one request held at a time, and none ever is: the tree answers at once). `TCP_NODELAY` is set |
| A message | the link gathers the bytes received into whole messages and hands the machine one at a time. A size word under 7 or over `net.msize` ends the connection. Before each, the host is given the time, 48 fresh random bytes and the count of free connections; the machine answers, and the link holds the reply until it is sent. The next message is taken when the reply's buffer is free |
| The version | `9P2000`; the size agreed is the lesser of the client's and `net.msize`. Anything before it is refused `unsupported_version` |
| The connection's end | the client's close, a failed receive or send, bytes that are no 9P message, a reply sent by the client: the machine is reset and the socket closed |

The tree:

| Node | Is |
|---|---|
| `/` | a directory, mode 0555, holding `device`. Its qid, stat, walks and listing are core's, as every device's are (`ninep.tree`; core's `docs/spec/tree.md`, "The fixed places, defined once"): a read gives `device`'s stat entry, and is refused `malformed` with no room for it or from an offset that is neither its start nor the end |
| `device` | a file, mode 0444, opened for reading or executing alone, and nothing is walked from it, `..` neither: core's `Device` record of the deck: its uid, kind `xdj_xz`, `net.name`, the build's commit, the connections still free; the tree's and schema's versions, the row counts and the write-ahead all 0 |

Who may attach. A client names itself by its uid (16 hexadecimal digits as the `uname` of
`Tauth`), proves itself on the auth fid, and attaches with that fid:

| Proof | Accepted when |
|---|---|
| By code | a code is shown at the deck, the response checks against it, its minute is not out and a try is left. The deck keeps the session key the exchange made, by the client's uid, and the code is gone |
| By session (resume) | the deck holds a key for that uid and the response checks against it. No code is needed and none is shown |

What is refused:

| Asked | Answer |
|---|---|
| An attach with no auth fid, or one whose proof was not accepted | `not_paired` |
| A response by code with none shown, a wrong code (a try is spent), or a code spent | `not_paired` |
| A resume under a uid the deck holds no key for, or that does not check | `not_paired` |
| A `uname` that is the deck's own uid | `not_paired` |
| A `uname` that is no uid | `malformed` |
| A second `Tauth` on one connection | `busy` |
| An attach that names a library (`aname` not empty) | `no_such_library` |
| A walk to a name `/` does not hold; a walk from `device` | `no_such_file`; `not_a_directory` |
| An open for anything but reading or executing alone; a create, write, remove or wstat | `read_only` |

## Pairing

A code is shown only because a person at the deck asked, never because of anything on
the network.

| When | The thread |
|---|---|
| It is asked `pair` | makes a code from 8 random bytes in place of any shown: six digits, standing for 60 s with 3 tries |
| It is asked `cancel` | ends the code shown at once, `cancelled`; a client that answers it then is refused as with none shown |
| A code is shown | looks every `net.tick_ms`: its minute out is `expired`, its tries spent `refused`, a try spent a new count |
| A client answers by the code | core's server machine judges the response against a copy of the code, the one its offer was made on, and the thread's host applies what that came to (`Pairs.judged`): a wrong one costs the code a try, a right one is accepted. A code cancelled, replaced, spent or past its minute since the offer pairs nothing, however right the response |
| A pairing is accepted | the key (64 bytes) is kept in `Pairs`, replacing that client's own if it has one, or with every place held the key kept longest ago; `paired` with the client's uid; the peers are published again, now with the key |

Keys are in the thread's memory only and are gone when the program ends.

## Discovery

| Part | Behaviour |
|---|---|
| The socket | UDP on 0.0.0.0:5353, non-blocking, address and port shared, multicast TTL 255 |
| The interface | the board's Ethernet, the one its driver runs (`os.net.find`, as the info screen finds it), when it is up and running, with the address the kernel's route to the group leaves it from (`os.net.sourceTo`: the DHCP lease while there is one, else the link-local address; the image's scripts set the route) on a row of that interface. Its address and its index are what is joined; a change of either is a rejoin. Not running, or no route to the group by it: none, and the group is left. Looked at when the thread starts and when the kernel says an interface's link, an IPv4 address or an IPv4 route changed (`os.net.watch`, a netlink socket on the thread's ring; the message itself is not read, and its loss, `NOBUFS`, says the same). A look the kernel refuses keeps what is joined and is tried again after `net.retry_ms`, as a join it refuses is. Nothing polls. A watch whose receive fails other than by losing messages is said in the log and not received from again |
| A join | the old group is left, the sending interface set and the membership added. Only a join the kernel accepted is remembered; a failed one is logged, counted and tried again at the next look |
| A rejoin, or the interface lost | discovery is told the deck has no address, then the one joined: the peers kept are let go and published, the datagram pending is dropped, the timers start again. Keys and 9P connections are untouched |
| What is announced | one datagram of four records: PTR `_zlktr._tcp.local` to the instance `DECK-<uid>._zlktr._tcp.local` (TTL 4,500 s); SRV to port 5640 at the host `deck-<uid>.local` (120 s); TXT `uid=<16 hex digits>`, `kind=deck`, `name=DECK` (4,500 s); A, the host's address (120 s). The last three carry the cache-flush bit. Sent twice, a second apart, at each join |
| What is asked | a PTR question for the service: at each join, a second later, then every `net.browse_every_s` |
| A question heard | for the service (PTR), the instance (SRV, TXT) or the host (A, AAAA), or ANY of one: answered at once with the announcement, to the group |
| An answer heard | only one that arrived on the joined interface and was sent to the group or to the deck's address, as the kernel says with each datagram (`IP_PKTINFO`); anything else is not the link's and is not decoded. Its IP TTL is not looked at. Then decoded into storage core's `Discovery` holds; a malformed datagram gives nothing. Records of class IN in the answer and additional sections are used |
| What makes a peer known | one datagram holding a PTR for the service, and for the instance it names an SRV with a port that is not 0, a TXT with a `uid` of exactly sixteen hexadecimal digits and a `name` of 1 to 32 bytes of UTF-8 with no control character, and an A or an AAAA record for the SRV's target. A datagram short of any of these gives no peer. The peer is its uid, kind (`desktop`, `deck`, else `other`), name, an IPv4 address, an IPv6 address (the link-local one of several) or both, port, and an expiry of the lesser of the PTR's and the SRV's TTL. The deck's own uid is ignored. The deck connects only to a peer that gave an IPv4 address (Proposed: IPv6) |
| A goodbye | the PTR with TTL 0, with the instance's SRV and TXT in the same datagram: the peer is let go at once |
| The table | `net.peers` entries. A uid heard again replaces its entry, and is published again only when something of it but its expiry changed; full, the entry that runs out soonest gives way. Entries past their expiry are let go each turn, and the thread wakes at the earliest expiry |
| A send that fails | the datagram is kept and tried again after `net.retry_ms` |
| The stop | one goodbye, the four records with TTL 0, in one non-blocking send; a failure is logged and not waited on |

## The deck as a client

The deck never pairs outward: it holds no code to type. It reaches only a desktop that
has paired to it, with the key that pairing left in `Pairs`.

| When | The disk thread |
|---|---|
| It has no peer, and the list of peers holds a device of kind `desktop` with a key | connects a TCP socket to the first such, on its own ring, and publishes the connection `reaching` |
| The connect fails | closes the socket, publishes `none`, and tries again after `net.reconnect_ms` |
| The connection is still `reaching` after `net.open_within_ms` | the connect is cancelled, or the session being opened is let go; once its end is known the peer is `none`, and it is tried again `net.reconnect_ms` after its socket is closed. A connect that succeeds after it was given up is closed |
| The socket is connected | begins core's opening with the key as its proof (`Proof.session`), asking `net.msize`, attaching to the device's tree (the empty `aname`) |
| The session is opened | compares the uid the far end proved with the uid of the peer it chose. Another uid: the session is closed before any file is walked. The same: the connection is `present`, and the navigator and the loader may read |
| The session ends | every op on it fails `gone`, the flushes it awaited are forgotten, the connection is `none`; once nothing is in flight the socket is closed and a new connect waits `net.reconnect_ms` |
| A peer is withdrawn or announced at another address | nothing: a session that is open stays. The list is read only when there is no peer |
| The program stops | the connect or the session is given up at once, before the settings are written, and its socket is closed once nothing of it is in flight |

When a connection is given up, whose answer is taken and when the next may begin are core's
`ninep.reach.Reach` (its docs/spec/ninep.md, "Reaching a peer"); the thread does what it says.

What is read. The session is a volume beside the sticks' (`disk/io.zig`, `peer`): files
are opened, read and closed. One file is written: the holder's `ctl`, with a play's line
(below). Nothing is made or removed on another device.

| Reader | Reads |
|---|---|
| The file navigator (`disk/browser.zig`) | directories from `lib` down, never above it. One directory is listed to its end (`files.Op.list`), `load.listing_bytes` at a time; a window of its names in order is kept, and a page of `browser.entries` rows is read from it: NEXT and PREVIOUS read the directory again only past the window's edge ([files](files.md#the-navigator)). A row is named by the page's generation, so a stale row names nothing |
| LOAD with a row chosen | that file, by its full path under `lib`. A failure never falls through to another file |
| LOAD with no navigator open | nothing: it opens the navigator on the source last used ([library.md](library.md)) |

An op has a deadline (`load.read_within_ms` for the navigator's). Past it, or when its
asker wants it no more (a load let go with an op in flight: `Files.abandon`), the request
is flushed, the op fails `late` at once and the session goes on; a flush unanswered for
`load.read_within_ms` more ends the session.

## What the controls ask

The controls thread is the only sender of requests to either thread
(`src/deck/control/step.zig`; the link fields are in `src/deck/links/control_map.zig`).
What the screen draws of the navigator is [files](files.md)'s; NETWORK's rows (the link,
the address, PAIR, the outgoing connection's state, name, address and port, FILES) are
the scene's (core's `src/scene/menu.zig`, `targets.zig`).

| Control | Asks |
|---|---|
| The PAIR row of MENU's SYSTEM and NETWORK tabs (touch) | `pair` of the network thread, once it has published a `Pairing` |
| CANCEL on the code's box (touch) | `cancel` of the network thread |
| BROWSE, or NETWORK's FILES row | nothing: opens or closes the navigator over the page the disk thread last published |
| The rotary selector turned; a row touched | nothing: moves the selection within the page |
| The rotary selector pushed; OPEN | `browse.enter` with the selected row, when it is a directory |
| UP, PREV, NEXT, REFRESH (touch) | `browse.up`, `.previous`, `.next`, `.refresh` of the disk thread; one at a time, the next taken when a new page is published |
| LOAD 1, LOAD 2 | `load` for that deck, with the selected row as its choice when the navigator is open and the row is a file |

## What crosses threads

`Net.Shared`, placed once by the program:

| Field | Is | Written by, read by |
|---|---|---|
| `pairing` | `rt.Published(Pairing)`: `code` (six digits, while shown), `until_ns`, `tries`, `ended` (`paired`, `expired`, `refused`, `cancelled`) with `ended_ns`, `paired` (the last client's uid) and `paired_name` (from its announcement, once heard) | the network thread, when it changes; the controls and draw threads |
| `peers` | `rt.PublishedList(Found, net.peers)`: each device kept, with the session key held for its uid when one is; published when discovery's table changes and when a pairing keeps a key | the network thread, when it changes; the disk thread |
| `peer_wake` | the disk thread's wake counter | signalled by the network thread after `peers` changes |
| `requests`, `wake` | the ring of `Request` and the counter the thread wakes on | the controls thread pushes, then signals |

`Disk.Shared`: `peer` is an `rt.Published(Outgoing)` (`none`, `reaching`, `present`; the
far end's uid, name, address and port, which in `none` are the last desktop's or empty; no
key), and `browser` the navigator's page; the
draw and controls threads read them.

## What is protected on the wire

| Traffic | Protection |
|---|---|
| The pairing exchange | authenticated: both ends prove they know the code, and a guess spends one of 3 tries in 60 s |
| A resume | authenticated both ways by the session key, with a fresh exchange a connection, so a key learned later opens no connection recorded before. The client also refuses a far end that proves another uid than the one it chose |
| The version, the `Tauth`, the challenge, the response and the confirmation | in the clear, as an exchange that proves the code or the key must be |
| Every 9P message from the attach on, both ways | sealed by zlktr-core's link (its ninep spec, "The seal"): each message a record of its length, the message under ChaCha20-Poly1305 and a tag of 16 bytes, under keys the pairing or the resume made for this connection alone. A record that does not open, bytes in the clear after the confirmation, or a sealed `Tversion` ends the connection. There is no unsealed mode |
| mDNS | none. An announcement is believed for the address and port it gives; it cannot stand in for a paired peer, since the resume fails without the key |

## A play reported to the device that holds the file

Each device manages the library it holds, so a deck that plays a file
it reads over 9P asks the device holding it to count the play, and that device does the
write. How the ask crosses and what counts are zlktr-core's (its `docs/ninep-plan.md`, "A
play written back to the library it came from"; `docs/spec/ctl.md`): the client's `write`,
the line's grammar (`ctl.parsePlayed`), the rule (`model.library.Play.counts`: heard 30 s
in total, once a load) and the refusal `not_kept`.

**The disk thread's side is built; nothing asks it yet.** The disk thread takes `played`
for a deck's load, keeps the play and reports it. What says a load was heard, the meter,
is the controls thread's, proposed and not built, so the program reports no play today. The deck as a
holder, another deck playing its stick, is further off (Open).

| Part | The disk thread |
|---|---|
| It is asked `played` with a deck and its load's number | when the lane still holds that load and its file was opened on another device, under a library's `audio/`: makes the play (8 random bytes for its uid) and keeps it, with what the lane kept at the load: the device's uid, the library and the path under its `audio/` as core reads them (`ninep.tree.parseAudio`: a play from a library named otherwise than as a uid is written makes nothing, and the log says nothing of it), and the file's qid version as its open gave it. A stick's file makes nothing: the deck writes no library to a drive. A play whose line core's grammar would refuse (a name beginning with a dot) is not kept, and the log says so |
| The list (`net/plays.zig`) | `net.plays` entries, oldest first, in memory only. Full, the oldest gives way and the log counts it. A restart of the program loses them |
| The ask | when the device reached is a play's holder, its oldest play is asked, one at a time: `ctl` opened for writing, the line `played <library> <play> file <version> <path>`, made by Core's writer (`ctl.writePlayed`: uids in lower case, and no line for a play its reader would refuse, which is then not kept), written at offset 0 in one message, the file closed. Three ops on the peer's volume, each with the navigator's deadline (`load.read_within_ms`), asked after the loader's and the navigator's ops of the same turn |
| The holder took the whole line | the play is forgotten: it is counted there |
| The holder said no: `not_kept`, `no_such_library`, `unknown_item`, `read_only`, `malformed`, or it has no `ctl` | forgotten and logged: asking again changes nothing |
| The holder said `busy`, took part of the line, or the op was late | kept, and asked again after `net.reconnect_ms` |
| The session ended before the answer | kept, and asked again when that device is next reached, with the same uid, which the holder counts once |
| The program stops | no new ask begins; one in hand ends with the session, at once |

What the lane keeps for it, at a load from another device: the uid of the device its file
was opened on (the peer present then: a play is asked of that device, not of whichever
desktop is first in the list later) and the version its open gave.

### What asks it

Not built. The meter that says a load was heard is the controls thread's:
[controls.md](controls.md#the-play-meter-proposed), "The play meter (Proposed)". It asks
`played` once a load, when the ring has taken it, and only while the deck still holds that
load. Two things of this side bear on it: a `played` for a load the lane no longer holds
is dropped, and the disk thread does not look for a second `played` of one load: each it
takes for a held load is another play with another uid. What counts as heard on this unit
is controls.md's.

## Proposed: IPv6

**Of this, only discovery's machine is built**: core's `discovery` announces and keeps
addresses of both families, and the deck runs it. The deck itself speaks IPv4 alone:
its listener, its outgoing connection, its mDNS socket, the address it finds for itself
(`os.net.find`) and gives discovery, and the address the screen shows are each four
bytes. What follows is what it does with IPv6.

What it is for: two devices on one cable with no DHCP server. IPv4 gives them an address
only after `zcip` has probed for one, some seconds; an IPv6 link-local address is the
interface's own a moment after the link is up, with no server and no probing but the
kernel's check for a duplicate. Discovery and 9P over it need nothing else on the link.

### The deck's addresses

| Address | Where it comes from | Used for |
|---|---|---|
| Link-local (`fe80::/64`) | the kernel, when the interface comes up: the same at every start. Its interface identifier is not made from the Ethernet address but from a secret (RFC 7217; below) | discovery, and every connection to a peer found by discovery, which is on the link by definition |
| A global one, by SLAAC | the kernel, when a router on the link advertises a prefix, with the same kind of identifier | nothing of the deck's own: it is there for what reaches the deck from beyond the link (a person's `ssh`) |
| DHCPv6 | not used: no client is run | |
| Temporary (privacy) addresses | off: the deck is found by its announcement and must be where it said it was | |

The kernel makes both addresses. An address made from the Ethernet address would put it
in every AAAA the deck announces, and so in what a peer keeps, shows and logs, when the uid
is a hash of that address so as not to send it. So the identifier is the kernel's stable
one (RFC 7217), a hash
of a secret, the prefix and the interface's permanent hardware address (the kernel's
`perm_addr`, which an address the supervisor sets does not change), the same at every start
while the secret and that address are, for the link-local address and the SLAAC one alike. The kernel has it with IPv6 and
needs no change: the secret, sixteen bytes, is written to the interface's `stable_secret`
before the interface is brought up, which is the supervisor's (`start.zig`). It must be
the same at every start, so it is either made from the unit's identity, by a hash apart
from the uid's so that neither gives the other, or kept on the unit's storage; which is
not designed (Open). Once it is written it is measured on the emulator: no Ethernet address
in the identifier, the same address over two starts.
the same at every start and must not be computable from what the unit sends: anything
made from the Ethernet address by a public function can be searched back over that
address's 24 unknown bits (the maker's three bytes are known), as core's uid can
(zlktr-core `docs/spec/units.md`, Gaps), so a secret made from the identity hides
nothing. It is random bytes drawn once and kept on the unit, where and in what form not
designed (Open). The kernel's session measures it on the emulator once it is written:

What the image states beside, so that a kernel's default cannot change it under the deck:
router advertisements accepted and addresses made from them, temporary addresses off, no
forwarding. The DHCP and `zcip` scripts stay IPv4's.

### The server and the client

| Part | With IPv6 |
|---|---|
| The 9P listener | a second socket beside IPv4's: `[::]:5640`, IPv6 only (`IPV6_V6ONLY` set, not left to the system's default), and an accept on the ring for each. One socket a family is the rule here and on the desktop, for the listener and for discovery alike: a mapped address would blur which family and interface a connection came by |
| The outgoing connection | to the peer's IPv4 address when it announced one, then to its IPv6 address on a failed connect, before the wait of `net.reconnect_ms`; to its IPv6 address when that is all it announced, as on a cable before IPv4 has an address. A link-local address is connected to with the interface's index as its scope. IPv4 first is the desktop's order too, until IPv6 with a scope is shown on the unit |
| What is published of it (`Outgoing`) | the address connected to, of either family |
| The seal, pairing, the uid check | unchanged: none of them knows an address |

### Discovery over both families

| Part | With IPv6 |
|---|---|
| The sockets | a second one beside IPv4's: UDP on `[::]:5353`, IPv6 only, joined to `ff02::fb` on the interface, hop limit 255. Each family is a group of its own (RFC 6762): a device with no IPv4 address is still found |
| The interface | the one the supervisor brings up. Its link-local address is the kernel's source for the group on it; no route is set for it |
| A new address | the kernel checks a new address for a duplicate for about a second after the link comes up, and it cannot be sent from until then. The sockets bind to `::`, which does not wait; an address is given to discovery, and so announced, only once it is no longer tentative |
| One machine | `Discovery` is given datagrams from either socket and what it sends goes to each socket that is joined. A peer heard on both is one peer, by its uid |
| What is announced | the PTR, SRV and TXT, and the host's addresses: A when there is an IPv4 address, AAAA for the link-local address, and a second AAAA for the SLAAC address when there is one. Any one address is an announcement |
| What makes a peer known | as for IPv4, with an A or an AAAA for the SRV's target, or both: the peer keeps one address of each family, the link-local one of several AAAA |
| A datagram's source | checked from the first for IPv6: one whose hop limit is not 255 did not come from the link and is dropped (RFC 6762, 11). IPv4's is still unchecked (Open) |

### What the screen shows

Proposed: NETWORK's address row shows the IPv4
address when there is one, as it does, since that is what a person types at a desktop; with
none, it shows that the deck is reachable over IPv6 on the link, without the address, which
is long and cannot be typed without its scope. Once the desktop finds decks by discovery
nobody types either.

### What zlktr-core holds for it

| Piece | Change |
|---|---|
| The mDNS codec (`mdns`) | the AAAA record: its type (28) and sixteen bytes of data, read and written, with vectors |
| Discovery (`discovery`, its `docs/spec/discovery.md`, "The machine") | built, and the deck runs it: the device's own addresses, an IPv4 one, the link-local one and one other, each absent or present; the announcement with A, AAAA or both; a peer's record with an address of each family, at least one; the IPv6 group as a constant beside IPv4's |
| 9P, pairing, the seal, the `device` record | nothing: no address is in any of them |

### What the desktop does to match

It listens on both families, a socket each; announces its AAAA records and answers on
`ff02::fb`; keeps a deck's IPv6 address and connects in the same order as the deck; takes
an IPv6 address with its scope where it takes an address by hand. Its discovery is core's
since its `a080274`, over IPv4 alone.

### What it needs of the kernel and the image

| Of | Needs |
|---|---|
| The kernel | IPv6 built in, not a module: the address must be there when the program starts. Stateless autoconfiguration and multicast listener discovery, which are IPv6's own. Nothing more: no tunnels, no IPsec, no multicast routing, no policy routing, no netfilter for IPv6. By the kernel project's reading the Ethernet driver passes `ff02::fb` with no change. The release and utility kernels have IPv6 built in; the recovery kernel does not. Read on the emulator  (the kernel build it ran was not given with the reading): the interface had a link-local address made from its own identifier (EUI-64, from the Ethernet address) and an address made from the emulator's router advertisement's prefix, and no temporary address. Not yet read: when the link-local address stops being tentative, `ff02::fb` across a wire between two machines, the unit |
| The image | BusyBox's `ip` with IPv6, for a person looking; the three settings above written at the start |
| The emulator | its kernel with IPv6, before any of this can be shown there; its network gives the machine a link-local address and a router advertisement's prefix |

### Order

The codec's AAAA and discovery's two families are in core, and the deck runs that
discovery with its IPv4 address alone. Next the deck's sockets and `os.net`, once the
kernel project has read the tentative address and the group across a wire; then the
desktop. The second listener stands alone and can go first: it changes nothing for an IPv4
client.

## What of this belongs in zlktr-core

The desktop speaks the same protocol from the other side, so what here has no machine in
it is core's, beside `ninep`, `mdns` and `listing`, and both programs import it. What
touches a socket, a ring, a thread or the unit's files stays.

| File | To core | Why |
|---|---|---|
| discovery | **moved**: core's `discovery` (`c300b00`), the deck's `net/discovery.zig` deleted | It is given the time, the addresses and each datagram, and gives datagrams back. What is the deck's in it is what `Net.init` gives it: the kind announced (`deck`), the host label's prefix (`deck`), the name (`net.name`), the port, and the table's size and the browse period (`net.peers`, `net.browse_every_s`). The desktop runs the same machine since its `a080274` (its `Advertisement.zig` deleted), so it hears decks as a deck hears it. The session key is not discovery's: the network thread adds it where it publishes (`net/found.zig`) |
| `Pairs` of `net/pairing.zig` | **moved**: core's `ninep.pairs`, the deck's own deleted | A code shown, its minute and tries, the keys kept by uid, what core's server machine is given for a client: no socket and no clock of its own. The desktop kept the same table twice (its server and its fake deck) and uses core's since its `7fbdabf`. The capacity is `net.keys`. `Pairing`, what the screen draws, stays here: core's view with times as a frame's clock has them and `paired_name`, which the thread fills from discovery |
| `net/tree.zig` | **moved** in part: the root's and `device`'s names, qids, stats, walks and the root's listing are core's `ninep.tree` | They are the first part of the tree every device serves. What stays is the host: `device` read as core's `Device` record, the pairing, and the time, the random bytes and the count of free connections, which are the thread's to set |
| `files/Files.zig`, the peer half | **moved**: a session seen as a volume is core's `files.peer`, the deck's own deleted | An op becomes a client's request and a result an op's; a refusal becomes a fault; a list goes on from where the last ended; a flush has a deadline. None of it waits or sends. What stays is the ring's (`attachPeer`, `pump`, `linkCompleted`), the table of files and the flights |
| `threads/Disk.zig`, the reach | **moved** in part: when the connect and the opening are given up, who answered, and when the next try may begin are core's `ninep.reach.Reach`, which the desktop uses too | Pure, given times and events. What stays is what the thread does of it: which desktop is chosen, the socket and the ring's connect, the session's volume, what the other threads are told and the log |
| `net/identity.zig` | no | It reads the supervisor's record, a form of this unit's; the rule for a controller's uid is core's already (`ids.controllerUid`) |
| `net/multicast.zig` | no | the group's membership on this program's interface, through `os.net`; the desktop has its own for its systems |
| `net/request.zig`, `net/outgoing.zig`, `net/found.zig` | no | What the controls ask of the thread, what the disk thread publishes of its connection, and a device found with its key: this program's wiring between its threads |
| `threads/Net.zig`, `files/dir.zig` | no | A thread and its ring; the kernel's directory records |

Order: discovery first (done; it gives the desktop what it lacks, finding a deck), then
`Pairs` (done), then the tree's first piece (done). Each moves
with its tests, and the deck imports it when `build.zig.zon` names a Core commit that has it, deleting its own.

## Tests

| Kind | File | Checks |
|---|---|---|
| Pure | `src/deck/net/identity.zig` | a record's address gives core's uid, whatever its serial; a record that says what is missing, or has no address, gives none |
| Pure | `src/deck/net/pairing.zig` | the screen's `Pairing` made from core's view: a code's digits, its minute as the frame's clock has it, its tries; `paired` with the client's uid. The table's own tests are core's (`src/ninep/pairs.zig`), run in the deck's 32-bit build as well |
| Pure | `src/deck/net/tree.zig` | over core's machine with a client of core's codec: pairing by the code and attaching; `device` as core's record; its length the same in its stat, a read and the root's listing; a name not held, a walk past `device`, an open for writing, a listing read out of step and an attach to a library each refused by its word. An attach without a pairing is core's test |
| Pure, core's | zlktr-core's `src/discovery.zig` | discovery's machine, with both families, run by core's own build for the host and in the deck's 32-bit build: the announcements and questions at a join; a question answered; a peer kept until its records run out; a goodbye; the peers let go when every address is lost; a TXT read strictly; vectors made field by field |
| Pure | `src/deck/net/plays.zig` | a play's line read back by core's grammar; the ask's three ops, in order, of the play's holder alone; one play at a time, the oldest first; a no forgotten, a not now asked again after the wait, a session's end asked again with the same uid; a full list giving up its oldest; a line the grammar refuses not kept |
| Pure | `src/deck/disk/browser.zig` | a directory read to its end and sorted; paging both ways, and how many listings it takes; a folder that shrank; names that are no names; a stale result closed; a malformed listing; an overlong path |
| Against the desktop | the umbrella's `tools/test desktop-deck` | the same thread as a program (`tests/system/deck/net_server.zig`, `zig build net-server`), and the desktop's own program its client: paired by the code, the root listed and `device` read by the key, a wrong code and an ended one refused. Run when asked, not by GitHub |
| Against the desktop, the deck reading | the same `tools/test desktop-deck`, by the program's `desktop`, `list`, `open` and `read` lines | the deck's `Files` in the disk thread's shape, on a ring of the program's own, its session opened by the key the pairing gave: folders listed, a file read whole or in part and its hash said, a file in the page form checked by core and its audio's hash said, the word for each refusal and for a desktop that has gone. No disk thread, browser, loader or discovery, and no deadline on a read. Of the refusals the umbrella's cases have `not_found` alone, and none has the desktop end |
| System | `tests/system/deck/net_test.zig` | the thread started as the program starts it, on the loopback: the first code asked and cancelled; a failed start leaving PAIR inactive; core's opening pairing by the code, reading `device`, resuming with the key, a key never given refused; the announcement heard on the group, a question answered, a desktop's answer published; a membership refused, left and rejoined; a failed join and a failed send retried without spinning |
| System | `tests/system/deck/peer_test.zig`, over `peer_session.zig`, which the program above shares | a peer's file through `Files` on a ring; refusals; the far end going; a late read flushed; a flush unanswered ending the session; a session let go before it sent anything, and the next opening on the same files; one let go with an open, a read, a list and a close in flight, each `gone` once, every later op `gone` and no place left taken; a close `full` while a read of its file is in flight; an op abandoned by its asker, and by no other, failing late at once with the session kept; a line written to the far end's `ctl` whole and read back by core's grammar, a file opened to read refusing a write, and the far end's `busy`, `not_kept` and half a line each said as what it is |
| Machine (`files`) | `tests/machine/drive/peer_test.zig` | the disk thread with core's server machine in the test: a desktop with a key reached, the navigator's chosen file loaded, `played` asked for that load and the far end's `ctl` given one line with the library, the file's version and its path, and none for a load the lane does not hold, stale and unsupported choices loading nothing; a load let go while the far end holds its read, the next load beginning at once; a far end proving another uid closed before browsing; one that accepts and says nothing, and one whose connect is not answered, each given up at `net.open_within_ms` and reached at the next try; a desktop's announcement given to the network thread's discovery, published with its key and waking an idle disk thread; a failed first connect retried |
| Machine (`deck`) | `tests/machine/deck/address_test.zig` | the interface's address as discovery and INFO find it (`os.net.find`) through each state the image's scripts leave: none, link-local, a lease after it, the lease lost, a lease before the link-local address; a watch hears every change, each route's by itself |

The system tests run in the container (`zig build test`) and in the 32-bit build on the
emulator (the area `deck`). The areas a change here needs are in `AGENTS.md`.

## Open

| | |
|---|---|
| The seal's cost on the unit | A sealed session has crossed between the unit and the desktop's application: it paired and sent files (reported without a capture). Its cost a message on the unit's processor is not read |
| A deck and a desktop of different cores cannot talk | The seal has no unsealed mode and pairing's records changed with it: a far end built with a core before the seal is refused by name (`unsupported_version`, or the opening's `version`). Both ends are built with a core that has the seal: each names its core commit in `build.zig.zon` |
| The secret the IPv6 addresses are made from has no source yet | Use RFC 7217 addresses. The secret is written before the interface comes up and is the same at every start: where it comes from is not designed. Until it is written the kernel makes the addresses from the Ethernet address, so the deck gives discovery no IPv6 address before then |
| A pulled or moved cable is not seen | The Ethernet's carrier is always up: the FEC's link is fixed to the board's switch, so the kernel never says the link changed (the board, Network). A peer heard before stays until its records run out (120 s), and a network changed under the deck is seen only when its IPv4 address or its route changes. The switch's port 6 is the USB-B port's USB-to-LAN chip, so a computer on USB-B is on the deck's network and is found as one on the Ethernet is |
| An mDNS datagram's IP TTL is not checked | A datagram is heard only from the joined interface, sent to the group or the deck (`IP_PKTINFO`), but a host on the link can still announce what it likes. RFC 6762's TTL of 255 would tell a datagram routed from beyond the link; it is not required because the desktop is not known to send at 255 |
| The stop's bound is not a bound | `net.stop_within_ms` is compared only between completions; the wait itself has no timer, so work in flight that never completes holds the stop |
| Every unit is named `DECK` | `net.name`; there is no way to set one |
| Keys do not survive a restart | Of the deck program, or of the desktop: the code is typed again |
| One peer | The first desktop in the list with a key; nothing chooses among several, and no endpoint is entered by hand |
| No deck to deck | A deck is kept as a peer of kind `deck` and never connected to: nothing pairs outward |
| The deck as a holder of plays | For another deck playing this deck's stick to have its play counted here, three things are missing before `played`: the tree's `lib/` and `ctl` served from the disk thread's files (a request answered pending by the network thread and completed by the disk thread), a deck connecting to a deck, and a library's write on the deck. Core's plan has it as its own step (P3b) |
| No play is reported yet | The disk thread's side is built and nothing asks it: the meter is proposed (controls.md) and waits on each channel's on-air flag as a control. Channel 2's flag is charted and not validated on the unit, so the right deck's plays would be counted on a byte not yet shown to mean it |
| A play's ask is not shown against a real holder | The far ends in the tests are core's server machine with a `ctl` of the test's. No desktop serves `ctl` yet: against one that does not, the open is refused and the play forgotten |
| A holder that says `busy` for long holds the plays behind it | Plays of one device are asked in order, one at a time, and the wait after `busy` is the same every time |
| The tree is `device` alone | `state`, `events`, `ctl` and `lib/` of core's tree are not served |
| A unit with an address and no serial has no uid | The supervisor's record says `missing no-serial` for it, though the uid needs the address alone: the record's to change |
| The emulator's machine has no identity | Its record says `missing`, so the program serves nothing there; the tests start the thread with a uid of their own |
| No test runs both threads | The network thread and the disk thread are never started together, and nothing meets the real desktop server; one machine case calls `Net.discover` on a thread that is not started |
| The mDNS profile is partial | One whole datagram of four records is needed: no assembly across datagrams, no per-record expiry (TXT's and A's TTLs are unused), no cache-flush or goodbye grace, no known-answer or duplicate suppression, no truncation handling. The deck's names are not probed or defended |
| A network thread that cannot be started again leaves PAIR looking live | The screen's `Pairing` is core's scene's (`scene.pairing.Pairing`) and has no word for not serving, so while the beat fails to start the thread again the last pairing stays published and PAIR asks a thread that is not there. A field for it is core's to add |
| A Tauth costs the server a scalar multiplication | Before any proof, on the network thread: about 10 ms on the unit |
| Not shown on the unit | A load replaced while in flight, a cached track playing through a lost link, and the reconnect after one |
