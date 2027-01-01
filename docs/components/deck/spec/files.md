# deck: files

How the deck program reaches a file and loads a track: one file interface for a drive and
for a peer, the disk thread that owns it, a drive's life in a socket, the loader that turns
a file into pages of the [arena](arena.md), and the settings kept on a drive. Nothing here
waits: an act on a file is a value handed over (`Op`) and a result taken later (`Done`).

## Map

| Path | Holds |
|---|---|
| `src/deck/files/root.zig` | the map; the vocabulary (`Op`, `Done`, `Fault`, `Volume`, `File`, a path's rule), the table of ops in flight and a file written whole are zlktr-core's `files` (its docs/spec/files.md), named here |
| `src/deck/files/Files.zig` | the ring side: an op as the kernel's requests or a peer's, a completion as a `Done` |
| `src/deck/files/dir.zig` | a drive's directory listed: the call the helper makes |
| `src/deck/threads/Disk.zig` | the disk thread: its ring, the drives, the peer's connection, `Shared` |
| `src/deck/disk/io.zig` | the thread's one `Files`, who asks an op (`Who`), which volume is which |
| `src/deck/disk/drive.zig`, `volume.zig` | what a first sector holds; a drive's life in a socket, pure |
| `src/deck/disk/Mounter.zig` | the helper thread: mount, unmount, sweep, a drive's directory listed |
| `src/deck/disk/request.zig`, `lane.zig` | what the thread is asked; what it publishes of a lane |
| `src/deck/disk/Loader.zig` | a lane's load, from the request to a track a deck can play |
| `src/deck/disk/order.zig` | which of the loads under way goes first |
| zlktr-core's `audio.decoding`, as `disk.Decoding` (`src/deck/disk/root.zig`) | a file's frames for a page, from the bytes of it that have arrived: unpacked, or decoded in order. The same code a desktop converts a file with (core's `docs/spec/decoders.md`). The loader hands it one frame to decode a call and looks at its clock between calls, so a turn's budget and the longest a frame took are the loader's |
| `src/deck/disk/browser.zig` | the file navigator |
| `src/deck/disk/preferences.zig` | the settings kept in `deck.conf`, written whole and read back by core's `files.whole` |
| `src/deck/waveform/` | a track's overview and its detail rows as they are published, with the load each is of; made by zlktr-core's `audio.waveform` |
| `src/deck/config.zig` | every number named `config.…` below |

## The file interface

### Terms

| Term | Is |
|---|---|
| Volume | an index into the volumes' table. The disk thread's: 0 USB 1, 1 USB 2, 2 `/dev` (`io.nodes`), 3 the peer (`io.peer`) |
| File | a file held open: a slot of the files' table and the count it was opened under, so a handle to a file since closed reaches nothing |
| Path | names separated by `/`, from the volume's root; the empty path is the root. Well formed when no name is empty, `.` or `..`, holds a zero byte, or is longer than `op.name_bytes` (765: exFAT's 255 UTF-16 units), and the whole is at most `op.path_bytes` (4,096). The rule and both numbers are zlktr-core's (`files.op.wellFormed`, `constants.files`); its 9P client holds a path to the same rule and to UTF-8 |
| Op, Done | what is asked, and its one result. An op's memory (path, bytes written, buffer read into) is the asker's and stays untouched from `submit` to its result |
| Who | the asker, by which a result is routed. `io.Who`: `check` (a socket's first sector), `load` (a load's op, `open` or `read`, with the load's place), `preferences`, `browser`, `closed` |
| Source | where a track or a folder is read from: a socket's drive or the peer (`io.Source`); `Source.all` lists them, each socket's drive, then the peer |

### Ops and faults

| Op | Asks | Done |
|---|---|---|
| `open { volume, path, access }` | a file held open. `read`: a regular file. `write_new`: made, or emptied. `write`: a file that is there, to write, neither made nor emptied; another device's only, a drive refuses it. `directory`. `device`: a block device's node | `opened { file, bytes, version }`: its length, and its version: core's `versionOf` of a drive's file's time, in whole seconds, another device's its qid's. What a version does not show is in core's files.md |
| `read { file, offset, into }` | bytes from an offset. Of a directory: `not_a_file` | `read: n`, fewer than asked only at the file's end |
| `list { file, into }` | a directory's entries from where its last list ended, a directory opened anew from its first: whole entries, as many as fit, in zlktr-core's listing form (`core.listing`), the same from a drive and from a peer, in no order. `into` holds at least one entry of the longest name (`op.list_least`). Of a file: `not_a_file` | `listed: n` bytes of entries; none at the directory's end |
| `write { file, offset, bytes }` | the bytes at an offset | `wrote`: every byte |
| `sync file` | a file's bytes, or a directory's names, on the volume | `ok` |
| `close file` | the file let go, whatever the result | `ok` |
| `remove { volume, path }` | the name gone | `ok` |

| Fault | Is | From the kernel's |
|---|---|---|
| `gone` | the volume left | `ENODEV`, `ENXIO`, `ENOMEDIUM`; any error once the volume is detached |
| `late` | given up at its deadline | `ECANCELED`; `EINTR` on an op given up |
| `not_found` | no such path | `ENOENT` |
| `not_a_file` | a directory where a file was asked, or the reverse | `EISDIR`, `ENOTDIR`; a type that is not the access asked |
| `no_space` | the volume is full | `ENOSPC`, `EDQUOT`; a write that takes nothing |
| `read_only` | the volume takes no writes | `EROFS`; on a peer, a file made, synced or removed, and a write the far end refuses `read_only` |
| `refused` | a path or an act the volume does not allow | `EXDEV`, `ELOOP`, `ENAMETOOLONG`, `EACCES`, `EPERM`, `EINVAL`; a path not well formed |
| `failing` | the volume is there and the act failed | any other; a peer that took fewer bytes than a write gave |

### `Files(Who, shape)`

One a thread, on that thread's `std.os.linux.IoUring`; every call is that thread's. The
disk thread's shape: `config.files.in_flight` (10) ops in flight, 4 volumes,
`config.files.open` (12) files, a peer of `config.files.peer_files` (8) files and
`config.files.peer_in_flight` (6) requests at `config.net.msize` (64 KiB).

| Call | Does |
|---|---|
| `attach(volume, root_fd, most)` | a drive is there: its root directory, the caller's to close, and the most ops it may have in flight |
| `attachPeer(volume, link, fd, ours, proof, random, msize)` | a connected socket becomes a peer volume; its opening begins. Ops are taken once `take` says `opened` |
| `detach(volume)` | every op on it in flight is given up; from now an op on it is refused `gone`, a close apart. Returns the root, or the peer's socket |
| `submit(op, who, deadline_ns)` | `flying`; or `full` (the flights' table, the volume's count, the files' table, a peer not yet open, a close of a file with an op in flight on a peer or a list in flight on a drive: nothing is kept, the asker asks again); or `refused` with a fault |
| `completed(cqe)` | `other` (the thread's own request), `nothing`, or `done { who, done }` |
| `overdue(now_ns)` | gives up every op past its deadline |
| `abandon(who, now_ns)` | gives up every op of an asker now, as one past its deadline: its result still comes, `late` unless it had finished |
| `listOwed()`, `listUnasked(id)`, `listed(id, result)` | a drive's list to hand to the helper, taken as handed; handed back when the helper has no room; the helper's answer, whose result waits in `take` |
| `soonest()` | the soonest deadline in flight |
| `quiet(volume)` | no op of it in flight, no file of it open, nothing in flight on its socket |
| `pump()` | each turn: a peer's bytes to send and its receive, queued on the ring |
| `take()` | until null: the results no completion of the ring's own brought (a peer's, a drive's list, an op ended before it was begun) and a peer's news (`opened { volume, server }`, `ended { volume, why }`) |

A ring request of a file's op carries `mark` (0xF1) in the top byte of its word, then which
of the op's requests it is and the flight's id; the thread's own requests carry another.

### An op on a drive

| Op | The kernel's requests |
|---|---|
| `open` | `OPENAT2` beneath the volume's root (`os.uring.openBeneath`: `RESOLVE_BENEATH`, no link followed, no other mount, `O_LARGEFILE`), then `STATX` of the descriptor. A file that is not the type asked is closed, and the op fails when the close is back |
| `read`, `write` | one request, and another for the rest when it comes back short. A read that gives nothing is the file's end |
| `sync`, `close`, `remove` | `FSYNC`, `CLOSE`, `UNLINKAT` |
| `list` | none: the kernel gives a ring no request for a directory's entries. The thread hands it to its helper, which reads the directory's records (`getdents64`) and asks each name's facts without following a link (`files/dir.zig`). A file and a directory are entries; a link and a device are passed over. A name longer than a path may hold, or one 9P's text cannot carry (not UTF-8), is an entry of an empty name, which the navigator counts; a hidden one is passed over. The directory's place is left after the last entry written |

| Rule | |
|---|---|
| One result an op | however many requests it took |
| A volume's count | `config.files.drive_in_flight` (1) for a stick; 2 for `/dev` |
| A file being closed | an op on it is refused `gone`; its slot is free when the close is back, whatever it said |
| An op given up | a cancel is queued; its result still comes, `late` unless the kernel had finished it, and its buffer is the kernel's until then. A list is the helper's and no cancel reaches it: one not yet handed over ends at once, one the helper has ends when it answers |
| A directory with a list in flight | its close is answered `full`: it is closed once the list has ended |
| A stale id | a completion for an op since answered reaches nothing |
| A ring that fails | the error `submit`, `completed`, `overdue` or `detach` returns: the thread ends on it |

### An op on a peer

zlktr-core's `files.peer.Peer` is a session seen as a volume: an op becomes a request, a
result an op's, a refusal a fault, and a request given up is flushed under a deadline (its
docs/spec/ninep.md, "A session as a volume"). `Files` keeps what is the thread's: the
socket's bytes on the ring, the table of files, and the flight each op is.

| Case | |
|---|---|
| `open` (`read`, `write`, `directory`), `read`, `close` | the client's requests. A file that is not the type asked is closed and fails `not_a_file` |
| `write` | the client's write, of a file opened `write`: every byte taken, or it fails. A far end that takes fewer fails it `failing`. A file opened `read` is refused before anything is sent |
| `list` | the directory's read, from where the last ended: a read of a directory is its entries, whole |
| Any sync, removal, `write_new`, `device` | refused `read_only`: nothing is made or removed on another device |
| The far end refuses | `no_such_file` is `not_found`, `not_a_directory` is `not_a_file`, `read_only` is `read_only`, `busy` is `failing` (tried again by whoever asked), any other `refused` |
| An op past its deadline, or abandoned | fails `late` at once; its request is flushed and the session goes on. A flush not answered within `config.load.read_within_ms` ends the session |
| No room in the session, or its opening not done; a close while an op of its file is in flight | `full`: nothing is kept, the file stays open, and the asker asks again |
| The session ends | every op of the volume fails `gone`, the volume is absent, the flushes it awaited are forgotten, `ended` is told; a file still held is freed by its close, which is answered `gone`; the socket is the caller's to close once `quiet` |

## The disk thread

`threads/Disk.zig`: `deck-disk`, the scheduler's default class, on `board.cores.program`,
stack `config.disk.stack_bytes` (256 KiB), a ring of 32. `app/lifecycle.zig` starts it
after the arena and the loads' regions are mapped and waits for it to be in place; if it
cannot start or ends by itself the program ends with status 7. It is the arena's one writer.

| On its ring | Wakes it for |
|---|---|
| The kernel's device events | a block device added to, changed in or removed from a socket (`board.usb.socketOf`) |
| `Shared.wake` | a request pushed, a peer found by the network thread, the stop |
| `Mounter.answered` | the helper's answers |
| A tick of `config.disk.tick_ms` (20) | armed only while something is owed that no completion brings: the stop, a helper request or a list with no room, a check's next op, a leaving drive's files, an op in flight, a lane that holds or loads a track, a settings job, or a settings write its last look held back for the wait or for a load's read of its drive (`Keeper.waiting`: what that look decided, with no second reading of the clock), the navigator reading, a peer being reached or let go |
| A zero timeout | while the loader has a page or a row it could make now (`Loader.busy`) |
| The peer's retry deadline, its connect | the connection below |

| When | The thread |
|---|---|
| It starts | opens the events' socket; attaches `/dev` as a volume; starts the helper and asks it to sweep; has the kernel say again that each block device was added (`os.uevent.replay`), so a stick already in is met as one plugged later |
| Each turn | gives up overdue ops; reads each deck's playhead from its `engine.Report` (one attempt); turns the loader; moves each socket's check on; tells a leaving drive `quiet` once `Files.quiet` and its root is closed; asks the helper what is owed; then the settings, the peer, the navigator, each drive's list owed to the helper, `Files.pump`, and what `Files.take` holds |
| A drive says `check` | opens the device under `/dev` as a `device`, reads 512 bytes, closes, each op within 10 s (`check_within_ns`), and answers what the sector holds |
| A drive says `mount`, `unmount` | asks the helper and feeds its answer back |
| A drive says `attach`, `detach` | attaches its root to `Files`; or tells the loader the drive left, then detaches it |
| It is woken | pops every request: `browse` to the navigator, `load` with its choice resolved by the navigator, `eject` of a present drive marked owed, and the settings' keeper hurried (`Keeper.hurry`: what is owed that drive written now, with no wait and no load waited for) |
| An eject is owed | once the keeper holds nothing of that drive (`Keeper.holds`: its read or write in hand, or a write owed going to it; not a cut save, which its next mount finishes), the drive is told `eject`: let go as at a pull, its files closed, unmounted, and `ejected`. A load reading it is let go as at a pull: a track whole in the arena plays on, one still being made is `gone` once it was ready and its load `refused` before |
| It is asked to stop | gives the peer up at once; writes owed settings, for at most `config.preferences.at_stop_within_ms` (3,000); then tells each drive `stop`; ends when every drive is at rest or `config.disk.stop_within_ms` (4,000) has passed; stops the helper |

`Disk.Shared`, placed once by the program. Every `rt.Published` is written by the disk
thread and read by any thread with one attempt.

| Field | Is |
|---|---|
| `drive[socket]` | `Drive`: its `volume.State`; and of a drive that is present `saving`, of the settings' saves to it: `yes`, none has failed, which is said too of a drive the settings are not kept on; `failed`; `full`, failed for want of room; or `read_only`, it takes no writes. A failure is said until a save there is made or the drive goes, whatever is changed or tried meanwhile. A cut save that could not be finished is one only once a hand has changed something: its copy holds the settings whole. A stick pulled during a save may be said to have failed for the moment before it is said to be gone |
| `lane[l]`, `overview[l]`, `detail[l]`, `artwork[l]` | `lane.Said`, `waveform.Overview`, `waveform.Detail`, `lane.Artwork`; `l` is `lane.of(deck)` |
| `requests` | the ring of `Request`: the controls thread alone pushes, then signals `wake` |
| `report[deck]` | where each deck publishes its `engine.Report`; set by the program |
| `preferences` | where the controls thread publishes the settings it holds; set by the program |
| `read` | the settings read from a drive's `deck.conf` |
| `peers`, `ours` | the devices the network thread found, with their keys; this deck's uid |
| `peer` | the peer's connection: `none`, `reaching`, `present`, with its uid, name, address, port |
| `browser` | the navigator's `View` |
| `wake` | the counter the thread's ring wakes on |

### The helper thread

`disk/Mounter.zig`: `deck-mount`, default class, the program's core, stack
`config.disk.helper_stack_bytes` (64 KiB). It makes the calls a ring has no request for.
One asker, through a ring of 4 each way; `ask` returns false when four are asked and their
answers not yet taken, so the helper always has room to answer. With nothing asked it sleeps
on the count of requests until one is asked or the stop moves it (`os.futex.waitWoken`):
nothing wakes it on a timer.

| Asked | Does | Answers |
|---|---|---|
| `sweep` | unmounts whatever `/proc/mounts` lists under `board.usb.sticks_dir` (`/run/stick/`) | `swept { unmounted, refused }` |
| `mount { socket, name }` | makes `/run/stick/1` (USB 1) or `/run/stick/2`, mounts `/dev/<name>` there as `exfat` with `nosuid`, `nodev`, `noexec`, `noatime`, opens its root. Refused `EROFS`, which the kernel gives where the device says it takes no writes (a stick with its switch set), it is mounted again for reading alone | `mounted { socket, root, read_only }`: the root's descriptor, or none; and whether it is for reading alone |
| `unmount socket` | unmounts it, again every `config.disk.unmount_again_ms` (5) while the kernel says busy, for `config.disk.unmount_within_ms` (1,000) at most: the kernel lets go of a file closed through a ring a moment after the close completes, and gives no event when it has. An unmount made after its first try is logged with its count of tries, to show whether the retry is needed at all. Nothing mounted there is the same end. Its stick pulled (the unmount `gone`), a drive still busy at the end is detached (`os.mount.detach`, lazily): its mount point is free at once and the kernel lets the device go when a read still held on it fails, since nothing written can reach a stick that is gone. An eject or a stop is never detached: the drive is said to be let go only once it is truly unmounted | `unmounted { socket, made }` |
| `list { id, fd, into }` | the next entries of the directory `fd` into the op's own buffer (`files/dir.zig`) | `listed { id, result }`: the bytes of entries written, or the kernel's error |

## A drive's life in a socket

A drive is exFAT and nothing else: `drive.holds` takes a first sector whose bytes 3 to 10
are `EXFAT   `. The sockets are `board.usb.Socket`, named as the panel names them: USB 1
(the hub's port 2) and USB 2 (port 1). `volume.Drive`, one a socket, is fed events and
says effects (`check`, `mount`, `attach`, `detach`, `unmount`, `overlook`).

| State | Is | Leaves by |
|---|---|---|
| `absent` | nothing known of | a block device added: `checking` |
| `checking` | its first sector is being read | exFAT: `mounting`. Else `refused` (`not_exfat`, `unreadable`, the log saying what its read gave). Removed: `absent` |
| `refused` | not a drive | the next device waiting, or added: `checking`. Removed: `absent` |
| `mounting` | being mounted | mounted: `present`. Not mounted: `refused` (`not_mounted`). Pulled or stopping meanwhile: unmounted as soon as the mount is known |
| `present` | its files may be asked for | pulled, ejected, stopping: `leaving` |
| `leaving` | nothing more is asked of it | once `quiet`: unmounted (`gone` when it was pulled, so that a busy drive is detached), then `absent` (pulled) or `ejected`. An unmount refused to the end: `stuck`, which a pulled stick no longer comes to |
| `ejected` | let go, still in its socket | removed: `absent` |
| `stuck` | it would not unmount | the next device added: the unmount again, before the new one is looked at |

| Rule | |
|---|---|
| The first that holds exFAT is the drive | every block device added in the socket, a disk and each partition, is checked; once one is the drive nothing beside it is looked at |
| A device added while another is in hand waits | `Drive.waiting_most` (4), oldest first; one more is not looked at unless it is said again (`overlook`), and that is said once a plugging (`Name.plug`), so the log names the first such device of a stick |
| An answer names its device | a sector's answer applies only to the device still in hand |
| Events the kernel dropped are made up | the events' socket says so (`ENOBUFS`, `os.uevent.Next.lost`). The thread reads what still waits, then looks at the block devices there (`os.uevent.Present`, `/sys/class/block`) and tells each socket's drive what it missed (`Drive.afresh`). A device is a name and the plugging it came with (`Name.plug`): the number the kernel gave the USB device in the socket (`/sys/bus/usb/devices/<socket>/devnum`), another at every plug, read when a device is said to be added and once a socket at a look. A card put into a reader is the same plugging, and so is a stick changed behind a hub that stays in the socket: those are told by name alone. The kernel's numbers go round after 127, less those in use, counting every plug on the bus. Each device a drive knows of is asked for by name, so a list of any length cannot leave it out: gone, in another socket, or of another plugging, it was removed. Then the others in the socket, `Drive.afresh_most` (8) at most and how many more by a line of the first whole look, were added, where an addition means something to the state the drive is in once it has been told the removals: a drive mounted, being mounted or let go and still in is told of nothing beside it, and a stick that would not unmount and is still in is not told of its own devices, which would read as a new stick. A device refused and still there is said again and so asked once more, as after a card put into a reader. What is told goes the way a heard event goes. Losses are counted in `Shared.events_lost` and logged, what a look told in `Shared.events_made_up`. A list the kernel would not give whole is read again at the next turn until it is, and that is said once until then (`volume.Look`). What each such look finds is still told and logged, so while the kernel keeps cutting its list short those lines repeat. The room the kernel keeps for waiting events is its default; `Shared.events_room` is handed to the thread at its start like its other inputs, and a case hands a small one to have events dropped |
| An answer names its plugging too | a sector's answer for a device of the same name plugged before is not this one's |
| A stick pulled while its mount is made | a device added after the pull waits (`then_leave == .pulled`), and is asked once the mount is known and undone |

## What the thread is asked, and what a lane says

`Request` (`disk/request.zig`), at most 32 bytes, on a ring of 8 (`request.waiting`):

| Request | Asks |
|---|---|
| `load { deck, request, choice }` | the file a row of the navigator's page names, into the deck's lane. `request` is the asker's number and comes back in the lane's state. `choice` is the navigator's `{ generation, row }` |
| `browse action` | the navigator: `up`, `refresh`, `previous`, `next`, each with the generation of the page it was asked on, and `enter { generation, row }` |
| `eject { socket }` | the socket's drive let go and left in its socket: what is owed it written first |

`lane.Said` is all another thread hears of a load: two parts, `held` (the track the lane
holds, which a deck may play) and `asked` (the load asked that it does not hold as ready).
A load asked keeps the track held until the new file is known to load (committed); a load
refused before that leaves it as it was, and one that fails after it, before it is ready,
leaves the lane holding none. The thread loads nothing unasked, and only a deck's stem 0.

| `held` | Is | Carries |
|---|---|---|
| `none` | nothing a deck can play: nothing loaded, or a track committed and not yet ready | |
| `ready` | the track can be played and jumped in | `Track`: the request's number, its `arena.Loaded`, its length in the arena's frames, its name (the file's last name, cut to `lane.Name.max`, 64 bytes, at the end of a character) |
| `gone` | as `ready`; nothing more of it is read (its volume left, its reads failed to the end of their tries, or a refill's file did not open or was another one); what is resident still reads | the same |

| `asked` | Is | Carries |
|---|---|---|
| `none` | none since the last was held, or let go | |
| `loading` | under way: waiting for a place, opened, its header read, its first pages made | the request's number and the file's last name |
| `refused` | not made; what was held stays, unless the file had been committed: then `held` is `none` | the request's number and why, a zlktr-core `Refusal` |

## How LOAD chooses a file

LOAD uses the navigator selection ([library.md](library.md)).

| LOAD is pressed with | Does |
|---|---|
| the navigator closed | opens it, on the source last used (the first page when that source is gone), and loads nothing (the controls' step) |
| the navigator open on its first page, or on a folder | nothing |
| the navigator open on a file | exactly that file, from that source. Unloadable: `refused` with why, and no other is tried. A row of an older page: `refused` `unknown_item`. Its source gone when its load begins: `refused` `no_stick` |

## The loader

`disk/Loader.zig`. Loads go on side by side, each in a place of its own (`Work`): a region,
which is a window of `config.load.window_bytes` (4 MiB) of its file mapped by the program, a
decoder and its frames, a picture, a page of scratch and the file's path. A lane has two places: one for the
track it holds, still being made or refilled, and one for the file asked after it. A place's
region is given back to the kernel (`os.sys.forgetPages`) when its load ends.

A lane has a load asked, not yet committed (`asked`), and a track committed (`holds`):

| The load asked is | Says | Until |
|---|---|---|
| `none` | `asked` `none`, or the last `refused` | a load is asked |
| `waiting` | `loading` | a place of the lane's is free (one let go of keeps its own until its ops in flight are back), its file's source still there |
| `opening` | `loading` | the file is open. Not opened: `refused` `open_failed`, the log saying the fault; of no bytes: `refused` `empty` |
| `reading` | `loading` | the header's parser, run over what has arrived each time more has, gives the file's facts and the lane is committed: the track held is let go, the new one's pages reserved; or `refused` by name, the track held staying |

| The track held is | Says | Until |
|---|---|---|
| `none` | `held` `none` | a load is committed |
| `filling` | `held` `none`, `asked` `loading` | its first `config.load.ready_pages` (22, two seconds) pages are made, or all there are. If its file gives no more before then the track is let go: `held` `none`, `asked` `refused` with `no_stick`, `read_failed` or `incomplete` |
| `ready` | `ready` | another load committed, or one of `gone`'s causes. The rest of its pages go on being made |
| `gone` | `gone` | another load committed. Nothing more is read |

| Stage | Does |
|---|---|
| Commit (`parse`, `commit`) | in order, each failure a refusal: the container's header; the rate is one of `config.arena.file_rates` (`unsupported_rate`); the file holds the audio its header says, an MP3 as many seconds as its bytes can (`incomplete`; core's `form_file.refusalOf`); the length at 44,100 Hz (zlktr-core's `units.framesAt`) is not 0 (`empty`) and at most `config.arena.max_track_frames`, an hour (`too_long`); its pages are reserved, or the lane's share of the arena (10,922 pages, about 17 minutes) for a longer track, which is streamed (below) (`arena.reserve`, else `out_of_memory`). A header with more before its audio than the window holds is `incomplete`. From here the lane has its `arena.Loaded`, its overview and its rows |
| Reading | front to back, a drive's file in reads of `config.load.read_bytes` (256 KiB) with one in flight, a peer's as "Several reads in flight from a peer" says, into the window after the bytes it holds; every op has `config.load.read_within_ms` (10,000). The audio may begin past what has arrived (a parser passes over the last block before it unread): the bytes to it are read through |
| The window | when a read no longer fits, the bytes still to be used (from the next page's first source frame, or a compressed file's next frame) move to the window's start once they are `config.load.window_move_most` (512 KiB) or fewer. Before the header is known nothing moves, but for an MP3 whose frames are being counted: those counted are let go |
| A page's frames | the arena's conversion (`disk.Convert`, core's `audio.convert` at 44,100 Hz and pages of 4,096 frames) names the file's frames the page needs (`needs`); `disk.Decoding.frames` (core's `audio.decoding`, at `config.load.source_frames`) has them from the window. A WAV's or an AIFF's are unpacked (`pcm.unpack`); a FLAC's or an MP3's are decoded in order, a frame at a time, each from the byte the last ended at. Frames a file that came whole does not hold, a FLAC or an MP3 with fewer than its header or tag says, are silence; one whose bytes end short of the length it was opened with is lost there |
| A page made | `arena.take(lane, page, .guaranteed)` gives its memory; `Convert.make` makes its frames a block at a time, which go to the page's 24 bits (`sample.putFloats`, a sample beyond full scale held and counted); it is read back (`sample.load`), published (`arena.publish`), and then taken into the overview and the detail rows, so a reader of a finished column finds its page. Pages are made in the file's order whatever the playhead |
| A turn | pages and rows together have `config.load.turn_budget_us` (5,000), looked at between a converted page's blocks, a compressed file's frames and the rows' pages; a page goes on at the next turn. The thread turns again at once while there is work |

| When | The lane |
|---|---|
| A read fails | its bytes are asked again. After `config.load.read_tries` (3) of the same bytes, with all before them there: before commit `refused` `read_failed`; after it, what arrived is made into pages and at the first page whose bytes are missing the lane is `gone`, or, its track not yet ready, `refused` `read_failed` and holds none |
| Its drive or the peer leaves before commit | `refused` `no_stick`; the track held stays |
| It leaves after commit, the track not whole | nothing more is read; as a read failed to the end, a track not yet ready refused `no_stick` |
| It leaves once the track is whole | `gone` |
| A FLAC frame does not decode, or is not where the last ended; the window is full of bytes that make no page | `gone`; its track not yet ready, `refused` `incomplete` and holds none |
| Every page made, its picture not yet found | the load reads on, the window kept from the audio's end (a WAV's or an AIFF's tag lies after the audio), until the picture is found or no more of the file will come; the window full of what follows the audio ends it without the picture |
| Another load is asked | the load asked before is let go; the track held stays until the new one is committed, and one that is ready goes on being made meanwhile: a file refused takes nothing from it. One committed and not yet ready is let go at once |
| A row of a page the browser no longer shows is chosen | `refused` `unknown_item`, the track held staying |
| Its load ends with ops in flight | each is abandoned at the loader's next turn (`Files.abandon`). The region and the path stay theirs until the last one's result, which a peer gives at once and a drive when the kernel or the helper lets go; a file that result opened is closed; then the place is free |

### A track longer than its lane's share

A track of more pages than its lane's share (10,922 pages, about 17 minutes), up to the
longest (`config.arena.max_track_frames`, an hour), is loaded streamed: its lane reserves its
share, and the pages it keeps follow the deck's playhead.

| Part | Does |
|---|---|
| The first pass | the load as any other: the whole file read front to back, ready after its first pages. The pages of the share, `0` to `share - 1`, are made and kept. Every later page is made into the load's own page, taken into the overview and the detail rows, and not kept: the overview is the whole track's when the pass ends |
| Resume points | as the pass decodes, each page's point is noted (`disk.Decoding`): where its frames can be had again without the frames before. A WAV's or an AIFF's needs none (a frame's bytes are worked from its number). A FLAC's is the frame at or before the page's first frame needed. An MP3's is a frame eight of the largest frames before it (a frame's data begins at most 511 bytes back, six of the smallest frames), so minimp3's bit reservoir, its overlap and its synthesis are whole again by then, with that frame's first frame of the track. A point is two 32-bit numbers, a page each, in a table of the longest track's pages for each lane |
| The window | what a streamed lane keeps: the cue's pages, `config.load.stream_cue_pages` (323, half a minute) from the deck's cue point (its report's `cue`, the track's first frame at a load), so CUE finds them resident; the pages round each point the deck says (`engine.report.Points`: its hot cues and its stored loops' starts, the file's and those set on the deck), `config.load.stream_point_pages` (162, fifteen seconds) from `stream_point_lead_pages` (11, a second) before the point, so a pad or CALL finds them resident; and the playhead's window, its share less the cue's pages and sixteen points' (8,007 pages, about twelve minutes, whether or not the track has the points), from `config.load.stream_behind_pages` (646, a minute) behind the deck's playhead, held inside the track |
| A refill | once the first pass has ended (`Loader.follow`, at each look at the playheads): when the playhead's window has moved `config.load.stream_refill_pages` (1,292, two minutes) from the one last aimed at, the playhead stands on a page the lane does not hold, or a page of the cue's or of a point's is not held, a refill is asked for that window. It waits for the lane's place for the track it holds. The file is opened again; when it is the one loaded, the pages held outside the window, the cue's pages and the points' are given up (`arena.giveUp`), and the run of the window's missing pages from the playhead on (then the cue's first missing run, then each point's, then the window's behind the playhead) is read from its first page's resume point and made; the file is let go. Each run is a load of its own, until the window is whole |
| The points | read by the disk thread from what the deck's thread publishes (`Disk.Shared.points`), when its generation has moved and the deck's report is of the lane's load (`Loader.mark`); those of another load are none of the lane's, and a load committed has none until its deck says them. A point set, moved or cleared changes what is kept at the next refill: a point newly said whose pages are not held asks one |
| What a deck hears | the window, the cue's pages and the points' as any held track. A page not held (a jump beyond them, or played to before its refill comes) is silence until it is made, as a jump into a track still loading |
| The MP3 decoder | a frame found whose bit reservoir it cannot make (the frames before a resume point) is silence of the frame's length, so a resumed decoding counts its frames as one from the start does |

| When | The streamed lane |
|---|---|
| Another load is asked of the lane | the track held stays, its refills going on, until the new one is committed |
| Its source leaves | `gone`: nothing more is refilled, what is held plays on |
| A refill's file does not open | `gone`, the log saying the fault, and no page is given up: all that was held plays on |
| A refill's reads fail to the end | `gone`. The pages outside the window were given up when the file opened |
| A refill's file is not the one loaded: its version or its length, as `open` gives them, is not the load's | `gone`, none of it is read and no page is given up: another file's bytes would be other audio under this track's waveform. A file changed while a refill reads it is found at the next refill, not in that one. A file of the same length and the same version is taken for the one loaded: core's files.md lists what a version does not show |

### A file already in the page form

A desktop serves a track converted: a WAV whose samples are the words a page holds, with the
conversion's mark at a fixed place in its first 84 bytes (zlktr-core's audio-form.md, whose
`audio.form` reads it). Such a file is told by its bytes alone, from a desktop or a drive
alike, and its pages are stored as they came: nothing is decoded or converted. Any other
file, a plain 44,100 Hz 24-bit WAV among them, takes the way above.

| Stage | Differs in |
|---|---|
| Commit | the header is read as any file's; then core's `form_file.markOf` gives the mark when it is true of the file: of a layout known, as long as the mark's `fileBytes`, its `data` where the mark says. The header must give the audio the mark does (`Loader.audioOf`: its place, bytes, frames, rate, depth and order; a second `fmt ` chunk can say otherwise). With any other mark the file is the plain WAV it also is, and takes the way above. Every check of any file follows, and the track held stays through them all |
| A page's bytes | `data`'s, at the audio's offset and the page's number times a page's bytes (`Loader.storedPage`), copied into the arena's page in one step once they have all arrived; the track's last page is silence after its last frame. When no more will come and the page is not whole, the lane is `gone` there, or its load refused before it was ready: what arrived of it is not made. The arena's answers, the overview, the rows, the budget between pages and the pages past a streamed lane's share are as for any page |
| The window | the bytes still to be used begin at the next page's own |
| A refill | read from its first page's own bytes; no resume point is noted or used |
| Its marks | read at its source's rate and frames, which the mark gives, and then made the arena's: its tags are the source's, so each point is at the frame the source itself gives |
| Its log line | the whole track's says `stored as it came`; any other's says `converted` |

A page-form file on a drive that another program has since edited, a tag editor for one, no
longer has its mark's length. It is loaded as the plain WAV it also is: its 44,100 Hz 24-bit
samples are the same, its pages are made by the conversion and its tags are read as a WAV's.

The waveform the file carries after its audio is not read: the deck makes its own from the
pages. Its pictures lie after the audio too, so the jog has its picture once the file has been
read to its end, as with a WAV's. The waveform lies between the two and takes up to 1.44 MB of
the load window a picture is looked for in, so one behind several MB of others is missed sooner
than in a WAV without it.

### Loads side by side

What the loads share is a source's requests and the disk thread's turn. One order
(`disk/order.zig`) gives both:

| First | Which load |
|---|---|
| 1 | one whose deck plays with less than `ready_pages` (two seconds) resident from its playhead on, where the next page missing is ahead of what has been made, will be kept, and is the one it makes next. A refill counts from when it is begun, its file not yet open |
| 2 | one not yet ready, or a refill for a page its playing deck stands on |
| 3 | any other load or refill |

In one row, the one asked first. A refill keeps the time it was first asked through its runs.

- **Requests.** A drive has one request of the loads' in flight, an open or a read; a peer
  `config.load.peer_reads`, whichever lanes they are for. Each goes to
  the first load in the order that has one to make: the second asks when the first's window is
  full or its file is read to the end. A request already sent is not called back.
- **The navigator** goes before the loads, for a hand waits on it: its next op on a source is
  asked first, unless a load in row 1, from any source, lacks its page's bytes. A folder opened
  beside a load waits for the read in flight and not for the file.
- **Row 1 and requests.** A load in row 1 goes first for a request only while its window lacks the
  next page's bytes; with them there, the request is the next load's in the order. So a deck that
  plays from the moment it is ready, at the edge of `ready_pages` at every page, does not send a
  stick back and forth.
- **Pages.** The first load that has a page's bytes makes it, and the next has what is left of the
  turn. A page is begun and finished in its own load's place, whatever goes on between.
- **Ready.** A track that has just become ready goes to row 3, behind a load asked before it.
- **A jump** past what a first pass has made is not row 1: what is heard there is silence until
  the pass arrives, and it holds back no other deck.

The four places take 16 MiB of regions, had only as far as their files are read, and about
1.9 MiB of decoders, pictures, paths and scratch, locked in memory from the start. Not measured on the unit: how soon a second deck is
ready beside a first load, what turning between two files costs a stick, and whether a playing
deck ever starves (`blocks starved`) with a load asked of the other deck again and again.

### Several reads in flight from a peer

A link is idle between two requests: each waits for the round trip, the desktop's answer and the
disk thread's next turn. So a peer's file is asked for several messages at once, and a track is
whole sooner.

| Rule | |
|---|---|
| A read | of a peer's file, what one message of the session carries (`config.load.peer_read_bytes`, 65,525): one `Tread`, one reply; a session agreed at smaller messages takes more. Of a drive's, `read_bytes`, as now |
| How many | `config.load.peer_reads` a peer, 4, a first value, whichever lanes they are for: 262,100 bytes, 22 ms of a 100 Mbit/s wire, which is over the longest turn and a round trip together. A drive's one, as now |
| Where they land | each at its own place in the window, one after another from `arrived`. Replies come in any order; `arrived` moves over the first places that are whole, so the parser and the pages read one run of bytes (`disk/Reads.zig`) |
| The file's end | the length its open gave, or where an earlier reply came short of its place. The last place asked is cut to the length. `read_end` is said when `arrived` has reached the end: until then bytes are still coming, and a page that waits for them is not lost |
| A failed read | its place is asked again, and tries are counted a place: `read_tries` at one place is the load's failure, said once the places before it have landed. Nothing past it is asked from then; a place before it that fails is, until it lands or is out of tries itself. A peer's `gone` is no try: its session's end is told in the same turn, and decides. A drive's counts as any failure, as now: its leaving is told apart from the read, and may come late |
| A window that is full | counts the bytes asked as well as those arrived. It moves, and a load ends for want of room, only with no read of its own in flight |
| A load ended | every read in flight is abandoned, and the region stays theirs until each result is back. The region's pages are given back to the furthest place asked, not to `arrived` |

A result carries a count alone, so who asked it holds the read's place (`io.Who`).
`config.files.peer_in_flight` (6) is the four reads, and two for a listing, a report or a close;
`in_flight` (10) those, a stick's one each and two first sectors.

The desktop holds 8 requests before it answers `busy`. Reads given up count among the four no
more, and the region they were for is free, at once; the session's own table holds them until
their flush is answered. So a load asked just then has two requests and not four until it is,
and a listing may find the table full and is asked again at the next turn.

Not measured on the unit since. It can be no faster than the greater of two times. The wire's is about 6.2 s for
72.6 MB at 100 Mbit/s. The disk thread's was 5.05 s of counted work for that track, which a file
stored as it came lessens, with the seal's opening and the copies beside it, which are not
counted. The thread takes at most one message a turn from the socket.

#### What settles it

| Open | By |
|---|---|
| Where a load's time goes | the same two files with the page form stored as it came, and the desktop's times for each request and reply; on the deck, the seal's time counted, and turns, messages received and requests sent for each load |
| Whether 4 reads are enough, and whether the kernel's receive buffer holds them through a turn | the unit, with 2, 4 and 8 |

### Formats and conversion

zlktr-core's `audio.start` reads the header, through the load window as a source; it chooses by a file's first four bytes, and anything else is `unknown_format`. Its refusals are core's (`audio.refusal`), an MP3 that is no MP3 `not_mp3`. What each container takes is core's audio.md; in short:

| Container | Told by | Taken |
|---|---|---|
| WAV | `RIFF`, `WAVE` | integer PCM, plain or extensible, stereo, 16 or 24 bits, little endian; `fmt ` and `data` among the first 64 chunks (`core.constants.audio.max_chunks`) |
| AIFF, AIFF-C | `FORM`, `AIFF` or `AIFC` | stereo, 16 or 24 bits, big endian; AIFF-C `NONE`, `twos` and `sowt` (little endian); `COMM` and `SSND` among the first 64 chunks, in any order; a rate that is a whole number; the frames no more than `SSND` holds |
| FLAC | `fLaC`, at the file's start or behind an ID3v2 tag | stereo, 16 or 24 bits, frames of at most 16,384 samples (`core.constants.audio.flac_max_block`), a length said in its header; its frames decoded by core's `audio.flac.decode`. A frame out of place is refused whatever is held (`out_of_place`): a file whose first frame is not numbered 0 commits and then loses its lane by that name, where before the decoding moved to core it played from that frame |
| MP3 | `ID3`, or a frame's sync | MPEG Layer III, one or two channels (one is both). A Xing or Info tag in its first frame after an ID3v2 tag says how many frames it has; the LAME tag's delay and padding and the decoder's 529 samples are taken off, so the length is exact. A file with no such count has its frames counted ("An MP3 that does not say its length"); its frames decoded by minimp3 (core's `zlktr_mp3`), given whole frames by core's `audio.mp3.frameHeader` |

| | |
|---|---|
| Rates taken | `config.arena.file_rates`: 44,100, 48,000, 88,200 and 96,000 Hz, and MPEG's lower rates (32,000, and MPEG-2's and 2.5's 24,000, 22,050, 16,000, 12,000, 11,025 and 8,000), for an MP3 or any other file |
| What a page holds | 44,100 Hz (`config.arena.rate`), 24-bit, stereo (`arena/sample.zig`). A 16-bit sample is handed over times 256; an MP3's float is made a 24-bit word by zlktr-core's `audio.sample.wordOf`, as a converted chunk's is |
| At 44,100 Hz | the file's frames stored as they are |
| At another rate (core's `audio.convert`) | converted once: 32 blocks of 128 frames through the sinc engine's `resample`, each block from its own exact place in the file, worked by whole-number division from its frame number, so pages made in any order meet exactly at their edges |
| A sample beyond full scale | held to it and counted; the count is logged with the load |

### An MP3 that does not say its length

Core's `audio.start` gives either the whole header or, for an MP3 whose start does not say how
many frames it has, a count to run (`audio.mp3.Counting`). The loader runs it over what has
arrived (`Loader.parse`), decoding nothing: each frame's header gives where the next begins.
Until the count is done the lane is not committed: `asked` is `loading`, the track held stays,
and a file that gives no more is refused as any before its commit.

| The file | Is then |
|---|---|
| Whole in the window | committed: nothing was let go |
| Longer than the window | read again from its first byte, its tags with it, and committed. A read still in flight past where a short file ended is waited for first; the peer gone meanwhile, or that read failed, the load is refused |

### Artwork

zlktr-core's `audio.picture.Find`, stepped over what has arrived of the file as it is read.

| | |
|---|---|
| Where | a FLAC's `PICTURE` block; an ID3v2 tag at an MP3's start (`APIC`, v2.2's `PIC`); a WAV's `id3 ` or `ID3 ` chunk; an AIFF's `ID3 ` chunk |
| Which | a front cover over any other, else the first; only a JPEG of at most `config.load.artwork_most` (32 KiB) |
| Passed over | a tag made with unsynchronisation; a frame whose MIME and description run past its first 256 bytes |
| Published | the bytes as they lie, in `Shared.artwork[l]` (`of`, `len`, `bytes`): at the lane's `ready` (`len` 0 for none yet), and again when found later. The jog display checks the JPEG's form before it sends it (`links/jog_display.zig`) |

### Waveforms

| | Overview (core's `audio.waveform.Overview`, published as `waveform/overview.zig`'s) | Detail (core's `audio.waveform.Detail`, published as `waveform/detail.zig`'s) |
|---|---|---|
| Covers | the whole track in 1,024 columns | a window of `config.waveform.detail_rows` (1,024) rows of 441 frames, a hundredth of a second |
| Published | `of`, `filled` (the unbroken run of finished columns from the start), the columns | `of`, `first` (the track's row the window starts at), which rows are made, the columns |
| A column | zlktr-core's `Column`: `peak`, the largest absolute sample of either channel, 0 to 255; `low`, `mid`, `high` are 0 | the same |
| Made | as each page is; a column across pages when each is seen | as each page is; a row across two pages when both are seen; past the track's end silent and made |
| Follows | | the deck's playhead, from its report when the report is of this load: when it leaves the window's middle half the window moves to have it at its middle, keeping the rows both hold. The rows gained are made from the resident pages (`arena.read.run`) within the turn's budget, before the load's pages. Published once a turn when changed |

## The peer

The disk thread reads `Shared.peers` and, with no peer, connects on its ring to the first
desktop it holds a key for, then attaches the socket as the peer volume, resuming with the
key. The opening's server uid must be the uid selected: otherwise the peer is detached. The connect
and the opening are given up after `config.net.open_within_ms` (5,000), and at the stop.
While it is `present` its files load and the navigator reads it. When it could not be
reached or went, its socket is closed once quiet and it is tried again after
`config.net.reconnect_ms` (5,000). Its going leaves its tracks `gone`.

### The navigator

`disk/browser.zig`. Its first page is the sources, in `Source.all`'s order (USB 1, USB 2,
the desktop), each to be entered while it is there: a socket's drive `present`, the
peer reached. A source entered is listed from its root, a drive's own root or the peer's
`lib`; `up` at that root goes back to the first page. A source that leaves while it is
entered sends the navigator back to the first page. Its ops are a volume's as any other's.

| | |
|---|---|
| A listing | the directory is opened and listed (`list`) from its start, a buffer of `config.load.listing_bytes` at a time, to a list of nothing, into a window of its names in order (Core's `listing.Window`, `config.browser.window`: at most 4,096 names and 256 KiB of them, in the thread's own memory). Nothing is shown until its end |
| A page | `config.browser.entries` (32) names, read from the window: `previous` and `next` inside it ask no op, and the page after is there at the next turn. Where the window left names out and the page would run past its edge, the folder is listed again for the names after the page's last, or before its first. So a folder the window holds is listed once however it is paged. `refresh`, and a folder entered or left, list anew. A folder changed by another device meanwhile is shown as it was: a file gone by its LOAD is refused `open_failed`. When a listing at the window's edge finds nothing beyond it, the folder having shrunk, the folder is listed once more from its start |
| `View` | `generation`, `state` (`reading`, `ready`, or `failed` with its `files.Fault`), `place` (the source entered, none on the first page), `path` (the source's name and the folders below its root, as the screen shows it: `USB 1/…`, `DESKTOP/…`), `up`, `before`, `after`, `count`, rows, each Core's `browser.Row`: a name and what it is, a folder or a file, on the first page a drive with its state or the desktop with whether it is reached (`Sources`), `stands` (the first row's index and the folder's names, only where the window holds them all), `passed_over`. Names shown are cut to 64 bytes. `page` is what the screen draws |
| Hidden | a name beginning `.`: a Mac's `._name` files, `.Trashes`, `.zlktr` and the like are never rows and are not counted, whatever else is wrong with them |
| A generation | moves at every navigation asked for on the page of now, also one with nothing to do (no page that way, a row that is no folder), which gives the same page again, or lets the listing under way for it go on: the asker waits for a new generation before it asks more. It moves on the first page too whenever a source comes to be entered or ejected, or stops being either. Any other change of a drive's state (looked at, refused, mounting) is written in its row and published under the same generation, so a press on the page stands. In a folder no other source moves it. While the thread is stopping a present drive is given as `leaving`. Every navigation and a LOAD's choice name the generation they saw; one of an older page does nothing, since the newer page has answered it |
| A choice | resolved on the disk thread to its source and full path, at most `config.browser.path_bytes` (4,096: Core's `constants.files.path_bytes`, the one cap every device holds, with a name's 765 bytes), and copied into the loader with the peer's epoch: a peer reconnected since, or a drive no longer `present`, is `refused` `no_stick` |
| Another name that is no name (Core's `files.op.isName`: empty, with a `/` or a zero byte, or too long) | passed over and counted (`passed_over`), the folder's others shown |
| Bytes that are no entry (a peer's name that is not UTF-8 or has a zero byte makes its entry one), a path too long | the page is `failed` with `refused` |
| Its ops | through the same `Files`, one at a time, each within `config.load.read_within_ms`; a path and a buffer lent to an op stay unchanged until its result |

## The settings kept on a drive

`disk/preferences.zig`, run by the disk thread. `Preferences` is what the controls thread
holds; it is written to `deck.conf` in a drive's root with zlktr-core's `config_file`
codec, which writes only what is not the table's default, into the file the drive had when it
was read: a person's comments and the lines a change leaves alone stay where they were, without
blank lines and the space at a line's ends, and a wrong line becomes a comment (its `docs/spec/config-file.md`, "What a save writes"). With no
such text a file of the defaults is empty.

| Key | Value | Default |
|---|---|---|
| `vinyl.brake_ms`, `vinyl.start_ms` | a deck's, 0 to 5,000 | 0 |
| `vinyl.lift_ms` | a deck's, 0 to 5,000 | 100 |
| `vinyl.locked` | a deck's | off |
| `jog.display` | one for the machine: `info`, `simple`, `artwork` | `simple` |
| `mixer.channel_fader_curve`, `mixer.crossfader_curve` | one for the machine: `curve1`, `curve2`, `curve3` | `curve2` |
| `mixer.master_attenuator`, `mixer.booth_attenuator` | one for the machine: `0db`, `-6db`, `-12db` | `0db` |
| `mixer.eq_curve` | one for the machine: `equalizer`, `isolator` | `equalizer` |
| `mixer.master_eq` | one for the machine: `master_out`, `master_out_and_booth` | `master_out` |
| `mixer.peak_limiter` | one for the machine | on |
| `tempo.range` | a deck's: its tempo range, `6`, `10`, `16` or `50`, as TEMPO RANGE last left it ([deck.md](deck.md), "The tempo") | `10` |
| `quantize` | one for the machine: QUANTIZE, as its key last left it ([controls.md](controls.md), "The pads and the rest of the cue and loop keys") | on |

A value both decks share is one line; one they do not is a line a deck
(`deck2.vinyl.brake_ms = 700`).

| When | The keeper (`Keeper`), one job at a time |
|---|---|
| A drive is present and none is kept on | its file is read (`whole.Read`), USB 1 first. Read: published in `Shared.read`, and the drive is the one kept on; the controls thread applies it only if no hand has changed anything since the start. A wrong line sets nothing and the rest is applied: the log names the first `config.preferences.wrong_named` (8) by line and reason, and counts the others. Over 16 KiB: nothing is applied, the drive is still the one kept on, and the next change writes over it. Absent: the next present drive. Unreadable: not tried again while that drive is in, and written over, whatever a person wrote in it, if the next change goes to that drive |
| The controls thread's first value | the start's: nothing is written |
| A hand changes something | the whole held value is owed `config.preferences.write_after_ms` (5,000) after the last change; a value changed back to what the drive holds is not owed |
| The wait is out | written to the drive kept on, else the first present that takes writes, USB 1 first; not begun while a load reads that drive |
| The drive takes no writes | its settings are read as any drive's, and nothing is written to it: not at a change, the stop or an eject, nor a cut save. While it is the drive kept on, changes are kept on no drive |
| A write fails | its files are let go; not tried again on that drive until the next change. Where a sync failed, not until the drive is mounted anew, at the stop and at an eject too: the kernel lets go of what it could not write, and a later sync may answer well without it. Changes made meanwhile are not kept on that drive; the log says so once |
| A change while a write is under way | one more write, of the last value, the wait after it |
| The drive kept on leaves | what is owed goes to the next present drive |
| The program stops | what is owed is written at once, and a cut save finished, no wait and no load waited for; nothing more is read |

**Made whole** (zlktr-core's `files.whole`, its drive.md's rule), an op at a time through `Files`,
each within `config.preferences.op_within_ms` (10,000):

| | Steps |
|---|---|
| Write | the bytes into `deck.conf.copy`; an empty `deck.conf.ready`, which says that the copy is whole; `deck.conf` removed, made again and written; `.ready` removed, then the copy. The copy and `deck.conf` are synced, and the directory before the first of these and after each: nine syncs. Settings all at their defaults, with no text of a person's, are a file of no bytes. A failing op lets the files go |
| Read | the copy where it and `.ready` are there, else `deck.conf`. Reading writes nothing. A file read from the copy is a write a pull cut: the bytes read are written again at once, but not while a load reads that drive, which finishes it |

The stop gives a write `config.preferences.at_stop_within_ms` (3,000): syncs slower than about
330 ms each do not fit. A write cut there reads back whole, as it was or as it was to be, and the
last change may be lost. An eject waits for a write in hand to its end. How long a stick's syncs
take on the unit, alone and beside a load, is not measured. A drive takes one op at a time, so
a listing or a load's read may wait behind one of a save's syncs. A save the stop or an eject
waits for asks before the loads do. A save beside a track played as it is read has no test.

A drive that is not saved to is said in the log and in `Shared.drive`'s `saving`: nothing on
the screen shows it yet. A write-protected stick has been mounted on the
emulator's machine alone, not on the unit.

## Measured on the unit

`measure load` (`src/measure/load.zig`) runs the program's own disk thread on a stick and
says these figures; `measure BLOCKS` times one page's conversion. A 240 s track of pink
noise alone in USB 1's root, the page cache dropped, the deck program stopped:

| File | Whole track resident | Unpacking or decoding | Making the pages | The waveforms | Longest turn |
|---|---|---|---|---|---|
| WAV, 44,100 Hz, 16 bits | 2,991 ms | 355 ms | 958 ms | 1,359 ms | 7,069 us |
| WAV, 48,000 Hz, 16 bits | 20,625 ms | 354 ms | 18,328 ms | 1,194 ms | 6,713 us |
| WAV, 96,000 Hz, 24 bits | 35,675 ms | 1,150 ms | 31,849 ms | 1,223 ms | 7,156 us |
| FLAC (`flac -8`), 44,100 Hz | 6,374 ms | 4,161 ms, the longest frame 3,963 us | 823 ms | 1,173 ms | 9,395 us |
| MP3 (`lame -b 320`), 44,100 Hz | 7,632 ms | 5,387 ms, the longest frame 2,358 us | 831 ms | 1,190 ms | 9,394 us |

A page of 4,096 frames converted from 48,000 Hz on the audio core: 5,399 us mean, 5,473 us
worst.

The longest frame in the table (3,963 us, 2,358 us) is the measure as it was when read:
`decodeOne` alone. No reading of the present measure has been taken. The loader's log
line now times the whole call that decodes one frame (`disk.Decoding.frames` handed one
frame) and the making of its window: a page's first frame adds the finding of its point
and the move of the frames carried. Only a call that decoded a frame is in it: a FLAC
frame that ends truncated on each stalled turn, and the silence filled for a file that
ends short, are in the decoding's whole time alone.

Two loads from the desktop (2026-12-31, zlktr-xz da531f1 from flash, which converted the
page form like any WAV; the unit's port at 100 Mbit/s, a round trip of 1.0 to 1.5 ms, another
program on the unit and a load average of about 6), 24-bit FLACs at 44,100 Hz that the desktop
served in the page form, the second asked of the other deck while the first loaded:

| Bytes | Ready | Whole | The disk thread's counted work |
|---|---|---|---|
| 72,613,888 | 193 ms | 16,119 ms | 5,050 ms |
| 57,007,910 | 11,544 ms | 24,810 ms | 4,342 ms |

The second was ready about 0.2 s after the first was whole. The first's bytes need about 6.2 s
of the wire. So at least 4.9 s of its time were neither wire nor counted work, and up to 9.9 s
if the two ran together; how they divide is not measured. A page form stored as it came has not
been timed: the step is in unit.md, "A converted track's load, timed".

## Tests

Pure tests sit beside the code and run in the `deck` binary; system tests in
`deck-system`; machine tests in `drive-machine` (the loads, the disk thread, the helper)
and `files-machine` (a stick under the ring, the desktop's volume), and `stream-machine` (a track longer than the share), on a stick the runner plugs into the
emulator (`zbuild/stick.zig`: an empty 31 MiB exFAT volume made by the pinned
`mkfs.exfat`, behind a partition table; `zig build stick`). `stream-desktop-machine` (a desktop's converted track longer than the share) needs no stick. `zig build test` runs the
pure and system tests and `codec-encoded`; `zig build test-deck -Dtest-area=drive`, `files`, `stream` and `stream_desktop` the
machine tests, one binary each; `-Dtest-area=deck` the system tests at 32 bits.

| Part | Tests |
|---|---|
| Paths, ops, flights | zlktr-core's `src/files/` |
| The kernel's errors, the ring | `files/Files.zig` |
| The ring against real files: open, read, write whole, refusals, counts, a deadline, a volume leaving; a directory listed a buffer at a time to its end, a list ended by its drive leaving, a directory not closed under a list | `tests/system/deck/files_test.zig` |
| A peer's session through the ring: opened, read, refused, ended, late and flushed, an op abandoned by its asker alone, one let go before it sent anything | `tests/system/deck/peer_test.zig`; the session itself is zlktr-core's, tested there |
| A first sector; a drive's life | `disk/drive.zig`, `disk/volume.zig` |
| The helper: mount, unmount held and made, sweep | `tests/machine/drive/mounter_test.zig` |
| The thread: a stick plugged, pulled, already in, two sticks, ejected as asked; device events dropped while the thread is held, with nothing changed, a pull, a plug, and a pull and plug in one hold; `deck.conf` written after the wait and at the stop, turned back to the defaults, and a save a pull cut finished; a drive still present given as `leaving` while a slow save holds the stop; a save to a full stick said to have failed for that, and one made once there is room | `tests/machine/drive/disk_test.zig` |
| A write-protected stick: present, its settings read, a track loaded whole, ejected with a change owed and its file as it was; a change saved to the stick beside it that takes writes | `tests/machine/drive/load_test.zig` |
| exFAT under the ring, a file written whole and read back after a pull, a pull under an open file | `tests/machine/drive/stick_test.zig` |
| A file written whole, cut at every step and read back after each | zlktr-core's `src/files/whole.zig` |
| The keeper | `disk/preferences.zig` |
| The request ring | `disk/request.zig` |
| A name kept for the screen, cut at a character's end | zlktr-core's `src/text.zig` |
| Which load goes first, and where a load stands | `disk/order.zig` |
| Several reads in flight: their results in every order, what has arrived never past a gap and the end said only once reached; tries a place, one that is gone no try, and a place out of them no end to asking for those before it; a file that ends short; no more asked than there is room for | `disk/Reads.zig` |
| From a desktop: a file's four reads answered last first, and a folder listed meanwhile; a second deck's file then asked for first, the first's at most four more times until it is ready; a load let go of with its four replies already sent, none of them taken for the next load's; the desktop gone with four in flight before a header is whole, `no_stick`, the track held staying; gone with four in flight after the header, the track not yet ready, `no_stick` and the lane holding none | `tests/machine/drive/peer_reads_test.zig` |
| An MP3 that does not say its length: one the window holds, read once; one longer, read twice, its length and its tag's hot cue had; one ending short of its length with the reads past its end kept, still loading with the track held staying, then ready; the desktop gone at that point, `no_stick` and the track held staying | `tests/machine/drive/peer_reads_test.zig` |
| Two decks' loads side by side from one stick, one file compressed and the navigator used meanwhile; files asked one on another; a refusal beside a track still being made; the stick pulled with one load committed and one asked | `tests/machine/drive/load_test.zig` |
| The program itself, by its keys: two decks' loads at once from one stick, the second ready before the first is whole, each heard at its pitch while both still load with no block starved, and a third file loaded into one while the other plays on | `tests/machine/drive/program_test.zig` |
| The load: a chosen file by name through the navigator (the bench's `loadNamed`), a refusal by why, 48,000 Hz converted, a pull, the order whatever the playhead, the detail rows, failed reads (one asked again; the same one failing every time after the track is ready, and before), a file bigger than the window, AIFF, FLAC, MP3 (silent frames), short and odd files, a picture after the audio | `tests/machine/drive/load_test.zig` |
| A desktop's file in the page form, made by zlktr-core's own writer from an MP3, a FLAC, an AIFF and a 48,000 Hz WAV: every frame its `data`'s and what the deck makes of the source itself, silence after the last, the overviews equal; each way a mark is not true of its file, the file loaded as the plain WAV it also is, its samples its `data`'s; a track too long refused, the one held staying; one whose bytes end inside a page, that page not made and the lane `gone`, or the load refused `incomplete` and the lane holding none when that is before it is ready; the marks of a 22,050 Hz source at the source's frames | `tests/machine/drive/form_test.zig` |
| One longer than the share, from a desktop: its first pass, a refill from the file's middle that reads no more than its pages and what the window holds, and the file grown since, the lane `gone` | `tests/machine/drive/stream_desktop_test.zig` |
| A track loaded and heard through a deck's thread; a track with marks in its tag loaded under one, its hot cue's pad heard, a point set and cleared, a loop of four beats, that loop kept and deleted | `tests/machine/drive/play_test.zig` |
| A track longer than the share streamed: the first pass keeps the share and makes the whole overview; the playhead moved near the end and back, the window refilled from the resume points, the pages outside it given up; the cue marked at page 700 and its pages kept with the playhead near the end; a hot cue and a stored loop said past the window, each one's fifteen seconds made and kept, a cleared one's given up, another load's none of the track's, resident at CUE; each page its own; its file then replaced by another, and the lane `gone` at the next refill, with nothing of the other made and what is held still the track's | `tests/machine/drive/stream_test.zig` |
| Each page resumed from its point gives the first pass's frames exactly (FLAC, MP3); an MP3 frame whose reservoir is not whole is silence of its length | `tests/encoded/main.zig`; zlktr-core's `src/mp3.zig` |
| The peer: reached, a chosen file loaded, stale and unloadable choices, a load let go giving up its read so the next begins at once, a wrong server, retries, a desktop that never answers given up and reached later; and the network thread and the disk thread running together, a desktop found on the mDNS group and its file loaded | `tests/machine/drive/peer_test.zig` |
| The navigator's first page of sources, a drive's root and the peer's `lib`, `up` to the first page, a source leaving, hidden names (Core's `listing.hidden`), names that are no names, bytes that are no entry, a path at the cap and a byte past it, pages, the count of listings for a folder under and over the window, a folder that shrank, where a page stands, staleness, borrowed paths and volumes | `disk/browser.zig` |
| What a page needs and how it is made | zlktr-core's `src/audio/convert.zig`; a float to a 24-bit word, zlktr-core's `src/audio/sample.zig`; a page's bytes, `arena/sample.zig` |
| Each container's header and what it refuses; a picture found | zlktr-core's `src/audio/`, its vectors |
| A WAV's or an AIFF's frames unpacked; a FLAC frame's header checking itself; MP3 frames decoded | zlktr-core's `src/audio/pcm.zig`, `src/audio/flac.zig`, `src/mp3.zig` |
| The loader's decoding against the reference encoders' files, each page's frames had as the loader has them (FLAC 1.4.3 exact at 24-bit scale; LAME 3.100 within 0.02 of full scale), every frame of the file some page's | `tests/encoded/main.zig` |
| The overview and the detail rows | zlktr-core's `src/audio/waveform.zig`; the program's row, `waveform/detail.zig`; the drive area's loads (the overview finished, the rows following the playhead) |

## A track's marks at a load

A deck knows its track's stored points and its beat grid ([engine.md](engine.md#the-plan-from-here)):
the loader reads them from the file's tags, beside its header and its picture
(`disk/Loader.zig`, `readMarks`, `showMarks`; `disk/lane.zig`, `Marks`).

| | |
|---|---|
| What is read | Serato's two objects in the file's tags, its markers and its beat grid, by core's `tags` and `serato`, through the loader's own reads as the picture is found: in what is read before the audio for an MP3, a FLAC and a file in the page form, and in the chunk after the audio for any other WAV and an AIFF, where the picture is looked for already |
| What is made | core's `model.marks.Marks`: the points and the grid at the file's rate, then at the arena's (`Marks.at`), once, here. A file with neither has no points and `Grid.none` |
| How it is said | a published value a lane in `Disk.Shared` (`marks`) beside the lane's `Said`, carrying the load it is of (`arena.Loaded`), as the overview and the artwork are. Published once a load, when the tags are read or the file is known to hold none: with `ready` or after it, a WAV's and an AIFF's after their audio unless the file is in the page form |
| Who reads it | the deck's thread, once a load, when the value is newer and of the load it holds: it keeps the marks beside its deck ([deck.md](deck.md), "The track's marks"), a late arrival leaving what the deck has set or cleared since the load. And the draw thread, for the grid, which no deck changes: its beats on the lane and the tempo on the band, over the report of the same load ([screen.md](screen.md), "Cues and loops") |
| What is not | nothing is written back: a point set on a deck lasts until its track is unloaded. No grid is worked out of the audio |

Checked in the drive area (`tests/machine/drive/load_test.zig`): files made by the test with
a tag holding points and a grid, a WAV with its tag after the audio, an MP3 and a FLAC,
loaded; the marks published are the tag's in the arena's frames, and a file with no tag has
none.

## Portability: what moves to core

**Proposed.** What has no machine in it moves to zlktr-core, so the desktop reads, decodes and
analyses a file with the same code; each piece arrives by core's way (its `design.md`, "How a
piece arrives": a plan as a spec on a branch of core, then the code, then the deck deletes its
copy in the change that takes core's). The order follows the desktop's library. Core builds
the library's database itself; the deck's side of it is [library.md](library.md). This line drafts each piece's plan as a branch of core, in the order below; `whole` goes with the vocabulary; a decoder moves with small vectors as data made by a tool that names its encoder, while `tests/encoded/` (the reference encoders, in a container) stays a check here; the MP3 decoder with minimp3 is a module of its own, apart from core's root, as the database is.

| Order | Piece | Here | Its interface in core, with no deck in it | Stays here | Tests that move |
|---|---|---|---|---|---|
| 1 | The formats' reading side, to `src/audio/`: **moved** (core `3222182`, `b41ce04`), the deck's copy deleted; core's spec `docs/spec/audio.md` | `codec/root.zig` (`parse`, `Header`, `refusal`), `wav.zig`, `aiff.zig`, the header of `flac.zig` and `mp3.zig` (Xing/LAME, the encoder's delay), `pcm.zig`'s `Info` and `Depth`, `picture.zig` | `parse(source) Error!Header`, where a source is anything with `readAt(offset, buffer) error{ReadFailed}!usize`, short only at the file's end; `Header` and each `Info` (where the audio lies, frames, rate, depth, order); `refusal(e)` to core's `Refusal`; `picture.Find`, stepped over the same source. They import only `std` and core already | the window the loader reads through (core's `audio.decoding.Window`) and every call to them | the pure tests beside each file |
| 2 | The files' vocabulary, beside core's `listing`: **moved** (core `4fcb775`, its `docs/spec/files.md`: `files.op`, `files.flights`, `files.whole`), the deck's copies deleted | `files/op.zig` (`Op`, `Done`, `Fault`, `Volume`, `File`, a path's rule), `files/Flights.zig`, `disk/whole.zig` (a file written whole and read back, the rule every writer of a drive follows) | `Op` and `Done` as values, generic in nothing; `Flights(Who, shape)`; `whole.Write` and `whole.Read` as machines naming the next op and told its result | `files/Files.zig` (the ring), `files/dir.zig` and the helper, `disk/io.zig`, every thread | the pure tests of `op`, `Flights` and `whole` |
| 3 | The navigator's paging, beside `listing`: **moved** (`listing.Window`), the navigator's pages read from it | the page logic of `disk/browser.zig`: the folder's names in order, out of listing entries in any order | fed a listing's entries one at a time and merged at each buffer's end; keeps the names nearest a boundary, as many as its shape holds, and gives a row by its index and whether names lie beyond either edge; the shape is a compile-time parameter | the navigator's machine (its ops, generation, epoch, the choice handed to the loader) | the page tests |
| 4 | Waveforms, to `src/audio/`: **moved** (core `6c70934`, its `docs/spec/waveform.md`), the deck's builders deleted | `waveform/overview.zig`, `waveform/detail.zig` | builders fed a chunk's frames at a time, giving an overview's columns and a window of detail rows; the columns, the window's rows and a chunk's frames compile-time, a row's frames given at its start. The load a view belongs to (`arena.Loaded`) leaves the type: the deck publishes the load beside core's value | the detail window that follows a deck's playhead; publishing; the numbers in `config` | the builders' pure tests, with the load taken out |
| 5 | The decoders: **moved** (core `a21a6a9`, its `docs/spec/decoders.md`; `audio.pcm.unpack`, `audio.flac.decode`, the module `zlktr_mp3`), the deck's `codec/` and `vendor/minimp3/` deleted | the frame decoding of `flac.zig` (pure Zig), `mp3.zig` with `vendor/minimp3/` (C), `pcm.zig`'s unpacking | a decoder fed a frame's bytes, giving its samples into the caller's buffer. The MP3 decoder links C, so it is a module of its own, not reached from core's root | nothing of the decoding: the loader's (`disk/decode.zig`) **moved** too (core `2c1af4a`, `audio.decoding`, its `docs/spec/decoders.md`, "A file's decoding"), the deck's file deleted; `disk.Decoding` is core's at `config.load.source_frames` with the MP3 decoder | the decoders' pure tests, and vectors as data; `tests/encoded/` stays here |
| 6 | Conversion: **moved** (core `74ac963`, its `docs/spec/convert.md`), the deck's `disk/convert.zig` deleted; for the desktop's playback, which converts a file once at load to the engine's 44,100 Hz as the deck does | `disk/convert.zig` | which source frames a chunk needs, and the chunk made at the target rate as `[2]f32`, through core's resampler, exact at its edges in any order; the chunk's frames and the target rate compile-time, a file's rate and length each call; `fits` asked first | the arena's 24-bit page written from the chunk's frames (`sample.putFloats`), the rates taken (`config.arena.file_rates`) | `convert`'s pure tests |

What never moves: the disk thread and its helper, `files/Files.zig`, a drive's life
(`volume.zig`, `drive.zig`, `Mounter.zig`), the loader (`disk/Loader.zig`), and the settings'
keeper (`disk/preferences.zig`, which maps this controller's fields). The desktop
converts with core's own converter ("A file already in the page form").

## Open

Defects:

- A lane whose load has every byte read, its pages still being made, goes on saying `ready` after its drive leaves and never says `gone` (`Loader.left`).
- A first sector's read in flight when the thread stops leaves its descriptor open to the program's end.
- The drive the settings are kept on is the first with a file to be looked at: with both sticks in at the start that is whichever mounts first, and a drive that comes later is not looked at.

Unbuilt, or a stand-in:

- A track's first pass makes its pages in the file's own order, whatever points it has: a jump to a point the pass has not reached is silence until it does (a 240 s track at 96,000 Hz took 89 s to load on the unit). Making a point's pages first would need the file read out of order before its resume points are noted, which a FLAC or an MP3 has no way to do, and a WAV's or an AIFF's tag, with its points, often follows the audio. Not planned.
- A streamed track keeps fifteen seconds at each point (`stream_point_pages`), half a minute at the cue: a deck that jumps to a point and plays on hears silence after that if its refill has not come, as when the other deck's loads go first. The numbers are first values; a stored loop longer than fifteen seconds is held only so far.
- A streamed track's window gives up room for sixteen points whether or not the track has them.
- A jump in a streamed track beyond its window, its cue's pages and its points' (a jump of beats, a needle's search) is silence until its refill makes it.
- A streamed track's first pass plays as any load: played past the share before the pass ends, the pages past it are silence until the first refill, which waits for the pass.
- Not shown on the unit: a streamed track played through, and a refill's read beside the other deck's load.
- The peer's default rule takes only the first library; one peer at a time, a desktop.
- The navigator shows nothing of a folder until its listing ends. A listing buffer's merge is on the disk thread, one buffer a turn, and nothing holds it to a time: a load, a refill of a streamed track and the waveform after a jump wait while it runs. The audio does not: it is another thread's, from pages in memory. How long the merge takes on the unit is not measured. What settles it: a folder of about 4,000 files listed cold and again warm, the share of that in `statx`, and the longest turn of the disk thread while the other deck loads; the loader keeps one op in flight, so a read of `config.load.read_bytes` is several messages one after another.
- Waveform bands are 0; one stem.
- A header with more than the window before its audio is refused `incomplete`.
- An MP3 longer than the window that does not say its length is read twice, and is not ready until the whole of it has been read once. How long that takes on the unit is not measured. Nor is a count's own time: it runs as each read's bytes come, over those bytes alone, outside the pages' budget.
- A converted track's waveform is made on the deck though its file carries one, and its jog's picture is late: reading either early takes a read out of the file's order, which the loader does not have.
- On the emulator an MP3 and a FLAC are loaded only as a test's own frames, not an encoder's: the reference encoders' files go through the loader's decoding on the host (`tests/encoded/`), not on the emulator's stick.
- Not run by a test: a source that leaves, or a read that fails to the end of its tries, in the middle of an MP3's count, or a read past a short file's end that fails while the count waits for it; a pull at each step of the settings' write; a stick pulled with a listing's or a settings' read in flight; a file asked from one source while a track from another is still being made; a list asked again after it found no room.
- Not known: whether a cancel brings back a read a stick holds up before the stick answers.
