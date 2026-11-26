# deck: files

## Purpose

The one way the deck program reaches a file, whatever holds it: a drive in one of the
unit's sockets, or another device. An act on a file is a value handed over (`Op`) and a
result taken later (`Done`); nothing here waits. This file specifies what is built, under
`src/deck/files/`: the vocabulary (`op.zig`), the table of what is in flight
(`Flights.zig`), and the ring side for files under a directory the caller gives
(`Files.zig`). The disk thread uses it for drives, settings, the navigator and a lane's
load. Another device's files, over 9P, are reached through the same interface.

## Interfaces

### Terms

| Term | Is |
|---|---|
| Volume | where files are: an index into the volumes' table, including drives and the peer |
| File | a file held open: an entry of the files' table and the count it was opened under. A file since closed, and its entry given to another, is known for one |
| Path | names separated by `/`, from the volume's root. The empty path is the root itself |
| Op | what is asked. Its memory (a path, the bytes written, the buffer read into) is the asker's and stays as it is from the op handed over to its result |
| Done | what comes back: one result an op |
| Fault | why an op was not done, whatever held the file |
| Flight | an op handed over and not yet answered: who asked, its volume, its deadline |
| Who | the asker, a type the user of `Files` gives: a result is routed by it |
| Shape | the sizes, compile-time: ops in flight, volumes, files held open |

### The vocabulary

| Op | Asks | Done |
|---|---|---|
| `open { volume, path, access }` | a file held open: `read` (a file that is there), `write_new` (made if not there, emptied if it is), `directory` (to sync its names), `device` (a block device's node, read as the device's bytes) | `opened { file, bytes, version }`: its length, and a number that is another when its contents are |
| `read { file, offset, into }` | bytes of the file from an offset | `read: n`, fewer than asked only at the file's end |
| `write { file, offset, bytes }` | the bytes at an offset | `wrote`: every byte |
| `sync file` | a file's bytes, or a directory's names, on the volume | `ok` |
| `close file` | the file let go, whatever the result | `ok` |
| `rename { volume, from, to }` | `from` takes the name `to`, over whatever has it | `ok` |
| `remove { volume, path }` | the name gone | `ok` |

Any op may come back `failed`:

| Fault | Is |
|---|---|
| `gone` | the volume left: a drive pulled, a device no longer reached |
| `late` | not done by its deadline, and given up |
| `not_found` | no file or directory of that path |
| `not_a_file` | a directory where a file was asked, or a file where a directory |
| `no_space` | the volume is full |
| `read_only` | the volume takes no writes |
| `refused` | the volume would not: a path that is not one it gives, an act it does not allow |
| `failing` | the volume is there and the act failed on it |

A path is well formed when it is the root, or names of which none is empty, none is `.` or
`..`, and none is longer than exFAT holds (255 UTF-16 units: 765 bytes). So no path is
absolute and none climbs out of its volume. zlktr-core's 9P client holds a path to the same
rule, so a drive and another device refuse the same paths.

### The ring side

`Files(Who, shape)`, one a thread, on that thread's `std.os.linux.IoUring`. Every call is
that thread's.

| Call | Does |
|---|---|
| `attach(volume, root_fd, most)` | a drive is there: its root directory, opened by whoever mounted it and theirs to close; and the most ops it may have in flight |
| `detach(volume)` | the volume left, or is to: every op on it in flight is given up; from now an op on it is refused `gone`, a close apart. Gives back the root |
| `submit(op, who, deadline_ns)` | hands an op over: `flying`; or `full` (no room in the table, the volume's count or the files' table: nothing is kept, the asker asks again); or `refused` with a fault, when the op never reaches the volume |
| `completed(cqe)` | a completion the thread took from its ring: `other` (not a file's: the thread's own), `nothing` (the op goes on), or `done { who, done }` |
| `overdue(now_ns)` | gives up every op past its deadline |
| `soonest()` | the soonest deadline in flight, for the thread's wait |

A ring request of a file's op carries `mark` in the top byte of its word; the thread's own
requests carry another, and `completed` says `other` for them.

`os.uring.openBeneath` (new in `src/os/uring.zig`, with `How` and `beneath`) is the ring's
`OPENAT2`, which the standard library lacks.

## Behaviour

### An op on a drive

| Op | The kernel's requests |
|---|---|
| `open` | an open beneath the volume's root (`RESOLVE_BENEATH`, no link followed, the root's own file system only), then the descriptor's facts (`STATX`). A file that is not what was asked for (a directory for `read`) is closed again, and the op fails when the close has come back. `O_LARGEFILE` is set here: through a ring the kernel does not add it on a 32-bit machine |
| `read`, `write` | one request, and another for what is left when it comes back short. A read that gives nothing is the file's end; a write that takes nothing is `no_space` |
| `sync` | `FSYNC` |
| `close` | `CLOSE`. The file's entry is free when it comes back, whatever it said |
| `rename`, `remove` | `RENAMEAT`, `UNLINKAT` under the root |

| Rule | |
|---|---|
| One result an op | however many requests it took |
| Nothing is kept waiting | `full` is said at once and nothing is queued behind it |
| A volume's count | `attach`'s `most`: a stick takes one request at a time |
| A file being closed | is asked nothing more: an op on it is refused `gone`, and a read or write that would be asked on ends `gone` |
| A volume that left | whatever the kernel said of an op on it, the fault is `gone` |
| An op given up | a cancel is queued for it; its result still comes, as `late` unless the kernel had finished it, and its buffer is the kernel's until then |
| A stale id | a completion that names an op since answered reaches nothing |
| A ring that fails | is the error returned by `submit`, `completed`, `overdue` or `detach`: the thread's to end on |

### The kernel's errors

| Error | Fault |
|---|---|
| `ENOENT` | `not_found` |
| `EISDIR`, `ENOTDIR` | `not_a_file` |
| `ENOSPC`, `EDQUOT` | `no_space` |
| `EROFS` | `read_only` |
| `EXDEV`, `ELOOP`, `ENAMETOOLONG`, `EACCES`, `EPERM`, `EINVAL` | `refused` |
| `ECANCELED`; `EINTR` on an op given up | `late` |
| `ENODEV`, `ENXIO`, `ENOMEDIUM` | `gone` |
| any other | `failing` |

### A drive's life in a socket

`src/deck/disk/volume.zig`, pure: one `Drive` a socket, fed what happened and saying what
is to be done. Nothing calls it yet; what feeds it (the kernel's events, the read of a
first sector, the helper thread's mount and unmount) is the plan's next piece (T4).

| State | Is | Leaves by |
|---|---|---|
| `absent` | nothing known of in the socket | a block device added: `checking` |
| `checking` | its first sector is being read | exFAT: `mounting`. Anything else, or unreadable: `refused`, unless another device is waiting, which is then asked. Removed: `absent` |
| `refused` | not a drive: `not_exfat`, `unreadable`, `not_mounted` | another device added: `checking`. Removed: `absent` |
| `mounting` | being mounted | mounted: `present`. Not mounted: `refused`. Pulled, or the program stopping, meanwhile: unmounted as soon as its mount is known |
| `present` | its files may be asked for | pulled, ejected, the program stopping: `leaving` |
| `leaving` | nothing more is asked of it; what was loaded from it is gone | when nothing of it is in flight and no file of it is open: unmounted, then `absent` (pulled) or `ejected`. An unmount refused to the end of its tries: `stuck` |
| `ejected` | let go as asked and still in its socket | removed: `absent` |
| `stuck` | it would not unmount: its mount point is taken | the next device added: the unmount again, before anything of the new one |

| Rule | |
|---|---|
| One path whenever a stick comes | every block device added in the socket, a disk and each of its partitions, is asked what it holds; the first that holds exFAT is the drive, and nothing beside it is looked at |
| A device that appears while another is in hand waits | four at the most, oldest first; one more is counted (`overlooked`), never taken for nothing |
| An answer names its device | what a first sector held is applied only to the device still in hand |
| The unmount is said once | at `quiet`, which whoever holds the files says when the drive's ops have come back and its files are closed |

### The helper thread

`src/deck/disk/Mounter.zig`: the thread that makes the calls the kernel gives a ring no
request for, so that the disk thread never waits in one. `deck-mount`, in the default
class (`Thread.Class.default`, which arrives with it) on the program's core
(`board.cores.program`). One asker; it is asked through a ring and answers through
another, and the asker's ring wakes on a counter (`answered`).

| Asked | Does | Answers |
|---|---|---|
| `sweep` | unmounts whatever is mounted under the sticks' directory (`board.usb.sticks_dir`): a program that ended without its stop left it | `swept`: how many were unmounted, how many would not be |
| `mount { socket, name }` | makes the socket's directory (`/run/stick/1` for the panel's USB 1, the hub's port 2; `/run/stick/2` for USB 2), mounts the block device there as exFAT with `nosuid`, `nodev`, `noexec`, `noatime`, and opens its root | `mounted`: the root's descriptor, the asker's to give to `files` and to close; none when it was not mounted |
| `unmount socket` | unmounts it, asked again every `config.disk.unmount_again_ms` while the kernel answers busy, for `config.disk.unmount_within_ms` at the most. Nothing mounted there is the same end | `unmounted`: made, or refused to the end of its tries |
| `first socket` | reads every entry of the drive's root directory and keeps the file whose name is the least, by the names' bytes, of those after the name the asker left in the socket's `Names.after` (empty: the first of all). A directory is not a file | `found`: the name's length, the name in the socket's `Names.found`; 0 when there is none, or the directory cannot be read |

A helper in a call that does not come back holds the next mount, unmount and name, and
nothing else. A name is too long to ride in a ring: the asker writes `after` and asks, both
names are the helper's until its answer, and one `first` a socket is asked at a time.

### The disk thread

`src/deck/threads/Disk.zig`: `deck-disk`, in the default class on the program's core,
started by the program before its first beat and stopped, its drives let go, before the
program ends (`src/deck/app/lifecycle.zig`). It carries out a drive's life, takes the
controls thread's requests, and loads a track into a lane (The loader, below).

| On its ring | |
|---|---|
| The kernel's device events | its own socket. A block device added to, changed in or removed from a socket is fed to that socket's `Drive` |
| Every op in flight on a file | through `Files` (`src/deck/disk/io.zig`: the thread's one `Files`, and who each op is for): the read of a first sector, an op at a time (open the node under `/dev` as a `device`, read 512 bytes, close), and a lane's open and reads |
| The helper's answers | the counter `Mounter.answered` |
| Its wake | `Shared.wake`, added to by whoever wants it: a request pushed to `Shared.requests`, a successful peer publication by Net, and its stop |
| A tick of `config.disk.tick_ms` | only while something is owed that no completion brings: a request the helper had no room for, a leaving drive's files, the stop; and while any lane holds or is loading a track, since a deck's playhead is read on it; and while a write of the settings is in hand or waits out its time after a change |
| A peer retry deadline | after socket creation or connection failure, or a peer's completed close; a separate timeout wakes the thread at that deadline. New work and stopping can still arm the ordinary tick; with no other work it sleeps until the retry, without periodic polling |

| When | The thread |
|---|---|
| It starts | opens the events' socket first; attaches `/dev` as a volume of its own; starts the helper and asks it to sweep; has the kernel say again that each block device was added (`os.uevent.replay`), so a stick already in is met as one plugged later; says it is in place |
| A drive says `check` | reads the device's first sector through `Files` and answers what it holds |
| A drive says `mount`, `unmount` | asks the helper; its answer is fed back. A mounted drive's root is attached to `Files` at `attach` and closed before the unmount |
| A drive says `detach` | tells the loader the drive left (a loaded track is `gone`, a load under way is refused), then detaches the volume from `Files`; when nothing of it is in hand (`Files.quiet`) its root is closed and the drive is told `quiet` |
| It is woken | takes every request there is and hands each to the loader |
| Each turn | reads each deck's playhead from what the deck publishes, and has the loader do what each lane does next; reads the settings the controls thread holds when their generation moved, and asks the next op of their write when one is owed ([The settings kept on a drive](#the-settings-kept-on-a-drive)) |
| A drive's state is another | publishes it in `Shared.drive[socket]`, and says so in the log |
| It is asked to stop | writes the settings that are owed at once (below), waiting for that write at most `config.preferences.at_stop_within_ms` (the stop less an unmount's time); then tells each drive `stop`, goes on turning until each has come to rest or `config.disk.stop_within_ms` has passed, stops the helper, and ends as one asked to |
| Its ring, its socket or the helper cannot be made, or its wait fails | logs why and ends by itself; the program's start then ends with status 7 |

What another thread reaches is `Disk.Shared`, placed once by the program:

| Field | Is | Whose |
|---|---|---|
| `drive[socket]` | each socket's drive, an `rt.Published(volume.State)` | the disk thread publishes; anyone reads, with one attempt |
| `lane[lane.of(deck, stem)]` | what each lane says, an `rt.Published(lane.Said)` | the same |
| `overview[lane.of(deck, stem)]` | each lane's overview, an `rt.Published(waveform.Overview)` | the same |
| `detail[lane.of(deck, stem)]` | each lane's detail rows around its deck's playhead, an `rt.Published(waveform.Detail)` | the same |
| `requests` | the ring of `Request` | the controls thread alone pushes, then adds to `wake` (`os.sys.signal`) |
| `report[deck]` | where each deck's `rt.Published(engine.Report)` is, or none | set by the program before the thread starts; the disk thread reads it, one attempt a tick |
| `preferences` | where the controls thread publishes the settings it holds, an `rt.Published(preferences.Preferences)`, or none | set by the program before the thread starts; the controls thread publishes once at its start and at each change a hand makes, then adds to `wake`; the disk thread reads it when its generation moved |
| `read` | the settings read from a drive's `deck.conf`, an `rt.Published(preferences.Preferences)`, published each time one is read: at the start and when a drive with the file comes | the disk thread publishes; the controls thread reads it on its tick |
| `wake` | the counter the thread's ring wakes on | anyone adds |

The arena (`arena.Deck`) is given to the thread at its `init`: the disk thread alone fills
it. The program maps its memory at its start (`os.sys.mapAnonymous`, 512 MiB, a page had
when it is first filled, not locked) and never unmaps it: the program's end gives it back.

### The settings kept on a drive

`src/deck/disk/preferences.zig`, pure, run by the disk thread (Colin, OQ3: "synced to user
preferences on drive. after ~5 seconds"). What the controls thread holds,
`Preferences` (each deck's `brake_ms`, `start_ms` and `locked`, and the jogs' `jog_display`, one for the machine; no rules), is written to
`deck.conf` in a drive's root in zlktr-core's form: its `settings` table
(`vinyl.brake_ms`, `vinyl.start_ms`, `vinyl.locked`, each a deck's; `jog.display`, a choice of `info`, `simple` (its default) and `artwork`, by its option's index) and its `config_file`
codec, which writes what is not the table's default, a value both decks share once and one
they do not a line a deck (`deck2.vinyl.brake_ms = 700`). A file of the defaults is empty.
And read back: the drive the settings are kept on is the first present with a file, and what it
says is published for the controls thread, whose step applies it only if no hand has changed
anything since the start (the controls' half). One job at a time, a read or a write.

| When | The keeper |
|---|---|
| A drive is present and none is kept on | its file is looked for (`whole.Read`): what a pull left repaired first (a part file removed; a staged file, always whole, given the file's name, the directory synced), then read whole and parsed by core's codec. Read: published in `Shared.read`, and the drive is the one kept on. Refused (a line that is wrong, or longer than 16 KiB): said with its line and why, not applied, the drive still kept on and written over at the next change. Absent: the next present drive is looked at. Not readable: not tried again while that drive is in. Nothing is looked for once the stop is asked |
| The controls thread's first value | is the start's: nothing is written for it |
| A hand changes something (the generation moves) | the whole held value is owed to the drive, `config.preferences.write_after_ms` (5 s) after the last change; a change in the wait starts it again; a value changed back to what the drive holds is not owed |
| The wait is out | the drive is the one kept on while it is present, else (no present drive has a file) the first present, USB 1 first; the write is begun unless a load is reading that drive (`Loader.reading`) |
| The write | `disk/whole.zig`, core's rule (a part file, synced and closed; renamed to its staged name, the directory synced; renamed over the file, the directory synced), an op at a time through `Files`, each with `config.preferences.op_within_ms`. Said in the log: kept, with its bytes, or why not |
| It fails | its files are let go; not tried again on that drive until the next change |
| The drive kept on is let go | what a drive holds is not known: owed settings go to the next present drive, at once |
| The program stops | what is owed is written at once, neither its wait nor a load waited for (Colin, 2026-11-24: "Yes, write at stop"); a write not done within `config.preferences.at_stop_within_ms` is cut short by the drives' letting go, which leaves the file as it was |

### What a lane says, and what the thread is asked

`src/deck/disk/lane.zig`. `Said` is what the disk thread publishes of the track a lane
holds, one `rt.Published` a lane, and all any other thread hears of a load:

| Case | Is | Carries |
|---|---|---|
| `empty` | nothing loaded, nothing asked | |
| `loading` | a load under way; nothing can be played | the request's number |
| `ready` | the track can be played and jumped in at once | the request's number; its `arena.Loaded`, the handle a deck reads by; its length in the arena's frames; its name |
| `gone` | as `ready`, its volume left: what is resident still reads | the same |
| `refused` | the load was not made; nothing changed | the request's number; why, as zlktr-core's `Refusal` |

A name is the file's, kept to 64 bytes and cut at the end of a character. `lane.of(deck,
stem)` is which lane is a deck's stem: the deck's number times the stems a deck, and the
stem; the one place the rule is written.

`src/deck/disk/request.zig`. `Request`, at most 32 bytes, on a ring of eight the controls
thread alone pushes to, the thread's wake after it:

| Request | Asks |
|---|---|
| `load { deck, request, choice? }` | a track loaded into the deck's lane; `request` is the asker's number and comes back in the lane's state. A choice names the navigator's page generation and row; exactly that peer file is loaded. Without a choice, the existing first-loadable-file rule applies, USB 1 before USB 2 before the peer. A valid replacement lets the lane's old track go first |
| `browse` | root, up, refresh, previous or next page, or enter the directory identified by page generation and row |
| `unload { deck }` | the lane lets its track go |

The disk thread loads nothing unasked.

### A peer

Another device's files, read through the same `Files` on the same ring (the peer plan's P5).
`Files` takes a peer volume (`attachPeer`): a connected socket and a `Link`, the caller's, holding
one 9P session (`files/peer.zig`: zlktr-core's opening and then its client machine). An open
of a file or a directory, a read and a close on it are the client's requests; a write, a
sync, a rename or a removal is refused `read_only`. The socket's sends and receives are on
the same ring (`pump`, every turn); a peer's results and its news (`opened`, `ended`) are
taken after the completions that brought them (`take`). A request borrows its path and
its `into` until its result: the client writes its message when it is sent. An op past its
deadline fails `late`, and its request is flushed while the session goes on (core's C8):
whoever asked may ask again, the loader under its three tries. A flush not answered within
the shape's `flush_within_ns` (the disk thread's: a drive read's deadline) means the far end
has stopped answering, and the session ends `late`. The session's end, for any reason, fails every op
of the volume `gone` and leaves it absent, as a pull does; its socket is the caller's to
close once nothing of it is in flight (`quiet`).

The disk thread reads the devices the network thread found (`Disk.Shared.peers`, each with
the key a pairing kept for it) and, with no peer, connects on its ring to the first
desktop it holds a key for, its socket non-blocking, then attaches it, resuming with the
key (`Disk.Shared.ours` is the deck's uid). The confirmed opening's server uid must
match the selected paired uid before its files or navigator become available. A
mismatch detaches the peer and follows the normal retry delay; it never changes
the selected identity or its key. Discovery expiry or withdrawal alone does not
end an authenticated connection. Its state is published (`Disk.Shared.peer`:
`none`, `reaching`, `present`, with the desktop's uid, name, address and port). One that could not be
reached, or went, is tried again after `config.net.reconnect_ms`. Net signals the
disk thread after publishing eligible-peer changes; the retry deadline itself
wakes an otherwise idle thread. Neither needs a UI request or a loaded track.
Once a retry is due its deadline is consumed; if discovery no longer supplies an
eligible peer, the thread sleeps until another publication or other work. At the
stop it is let go with the drives, and no retry is scheduled.

### The file navigator

Built for [D123–D125](../../../takeover/decisions.md#the-9p-browser-2026-11-25).
The interaction defaults are recorded as N52 there. The physical controls and
their evidence are in [browser-controls](../notes/browser-controls.md).

BROWSE opens or closes the navigator between the side columns, leaving the deck
bands visible. NETWORK's FILES row also opens it. A touch selects a visible row;
the rotary selector moves the highlight and scrolls it into view. Its push or
OPEN enters a directory. LOAD 1 or LOAD 2 asks for the highlighted file in that
deck's cache; a directory, an empty page, or a page still being read cannot load.
MENU returns from files to settings. CLOSE returns to the screen beneath.

The initial directory is the peer's `lib`: its libraries, their folders, and
their files are listed as the server names them. UP stops at that directory.
PREV and NEXT reach further pages, REFRESH reads the current directory again.
No connection, reading, empty and failed listings are displayed explicitly.
This navigator covers the peer; USB browsing is not built.

`disk/browser.zig` reads directory messages through zero-byte EOF on the disk
thread's existing `Files` and ring. A short nonzero message is not EOF. It keeps
one bounded sorted page of `config.browser.entries` (32); a page boundary is a
full filename, so another scan can find the next or previous page even if the
server's entries are unsorted. The screen shows eight rows at a time, sharing
their geometry with the controller. Display names may be shortened, but the
chosen path retains the full name, within `config.browser.path_bytes` (4096).
An overlong path fails visibly rather than silently choosing another entry.

The disk thread publishes a `browser.View`. A navigation or connection change
advances its generation. A load from a stale generation is refused without
discarding the current cache. A valid choice is resolved to a full path on the
disk thread and copied into the loader, together with the connection epoch. It
cannot silently migrate to a reconnected server or fall back to another file.
Both the navigator and loader keep any path or buffer borrowed by an in-flight
operation unchanged until its completion, including after cancellation.

The controls publish the highlight and scroll. Navigation pending on the disk
ring blocks another action on the old page; a full ring releases that wait so
the person can try again. The scene never highlights a row from a different
generation than the controller saw. Pairing and brake overlays keep their
existing drawing and touch priority above the navigator.

### The loader

A lane's source is a socket's drive or the peer (`Loader.Source`). A navigator choice
loads that peer file, even with a USB drive present; an unsupported file is refused
without trying another. Outside the navigator the existing default remains: USB 1 if
present, else USB 2, else the peer. That default finds the peer's first library under
`lib/`, then its first loadable file under `audio/`, by the names' byte order, passing
over files the loader does not take. The peer going leaves its tracks `gone` and refuses
a load under way `no_stick`, as a pulled drive does. A track is named by its last filename.

The picture embedded in the file (the jog display plan's JD6; Colin: embedded art only, passed through as is) is looked for as the file is read (`codec/picture.zig`): a FLAC's PICTURE block, an MP3's ID3v2 tag (`APIC`, v2.2's `PIC`), a WAV's `id3 ` or `ID3 ` chunk, an AIFF's `ID3 ` chunk, wherever among the chunks, a chunk after the audio waited for until its bytes arrive. A front cover is taken over any other, else the first; only a JPEG whose bytes fit `config.load.artwork_most` (32 KiB) whole. Its bytes are copied as they lie into the lane's slot, `Disk.Shared.artwork[lane]` (`lane.Artwork`: `of`, the load as `ready` names it; `len`, 0 for none; the bytes), published at the lane's ready and again when found later. Nothing here reads a JPEG: the jog display checks the form before it sends.

`src/deck/disk/Loader.zig`: a lane's load, from the request to a track a deck can play. The
disk thread's; nothing in it waits. A file is asked of through `Files`; a name of the
drive's root is the helper's to find. Only a deck's first lane is loaded: a deck's second
stem has no file yet.

One load at a time holds the load region, a window of the file's bytes read ahead of the
pages made from them (Colin, 2026-11-23: one load at a time; "I would rather a window if
that's feasible"; "Whole track in cache for now"). A second deck's load waits its turn,
saying `loading`. The region (`config.load.window_bytes`, 4 MiB) is mapped by the program
at its start beside the arena; its pages are had while a track loads and given back to the
kernel when it is whole (`os.sys.forgetPages`).

| A lane is | Until |
|---|---|
| `empty` | a load is asked: the lane says `loading` and waits |
| `waiting` | the region is free and its turn has come. With no drive present it is refused `no_stick` |
| `finding` | the helper answers with the next name of the root after the one last tried. None: the load is refused with why the last file tried was not taken, or `unknown_item` when the root held no file |
| `opening` | the file is open: its length is kept. Not opened, or empty (`empty`): the next name is tried |
| `reading` | the header's parser, run over what has arrived each time more has, gives the file's facts, or a refusal by name: the next name is tried. At most `config.load.candidates` files are tried. A header with more before its audio than the window holds is refused `incomplete`, and so is one whose audio would begin past the file's end. A parser passes over the last block before the audio by its length, unread, so the audio may begin past what has arrived: the bytes to it are read through (a picture may be among them), and decoding waits for them |
| `filling` | its first `config.load.ready_pages` pages are made, or all there are: the lane says `ready` |
| `ready` | an unload, another load, or its drive leaving. The rest of its pages go on being made until the track is whole |
| `gone` | an unload or another load. Nothing more is read; what is resident still reads |

The one point a lane is committed is the header's end: the rate is one taken
(`convert.takes`), the length in the arena's frames (zlktr-core's `units.framesAt`) is not
0, the track is no longer than its lane's share (`too_long`: it is converted whole), and
the lane's pages are reserved in the arena. Until then nothing of the lane has changed but
what it says.

The file is read front to back in reads of `config.load.read_bytes`, one in flight, into
the window after the bytes it holds, as much as there is room for. When a read would not fit,
the bytes still to be used (from the next page's first source frame, or a compressed file's
next frame) are moved to the window's start once they are `config.load.window_move_most` or
fewer: until then the pages use what is held and the reads fill the room there is. So a byte
is moved once at most and a move is short, and what is read ahead stays between that and the
whole window. Before the header is known nothing is moved. Pages are made in order from the track's start, each as soon as the
bytes it needs have arrived, and the thread turns again at once while there is work it could
do (it does not wait on its tick). A turn's work, the pages and a moved window's rows, has
`config.load.turn_budget_us`, looked at between a page's blocks of 128 frames, between the
frames a compressed file is decoded in, and between the pages a window's rows are made
from: a page goes on being made at the next turn and is published when it is whole, so a
turn runs past its budget by what is not divided: the frame being decoded, the block being
made or a page's rows, and when the frame or the block ends a page, its storing and its
waveforms (below, on the unit).

A page is made in these steps, from its plan (`convert.needs`), worked once: its source
frames had, where they then stay until the page is made: for a WAV or an AIFF
unpacked from the window where they lie (`pcm.Info.bytesOf`, `pcm.unpack`); for a FLAC
decoded in order from the window into a ring of frames (a page's and one FLAC frame more),
each format a step of its own (an MP3's samples placed where the last ended, its delay
passed over, its floats made 24-bit, held at full scale and counted),
what is before the page's first let go, each frame decoded from the byte the last ended at
(a frame not wholly arrived waits for more of the file; one that does not decode, or is not
where the last ended, leaves the lane `gone`), and the window keeping the bytes from the
next frame to decode; made into the page the arena gave (`convert.make`, the page
stored, or converted from another rate with the sinc engine's resampler); its frames read
back (`sample.load`); the page published; then its part of the overview and the detail rows
taken (`Builder.page`), the overview published when more columns are finished from the
start. The page goes first, so whoever sees a column or a row finished finds the page's
frames: the other way round, a reader of an overview just finished could find its last page
not yet resident (seen once on the emulator, 2026-11-23). A page whose frames the file does
not hold, having ended short of its header's word, is silence there, however far past the
window's bytes it lies. A window full of bytes the next page needs that make no page leaves
the lane `gone`: no read could change that.

The lane's detail rows (`waveform.detail`, below) follow its deck's playhead, which is where
the deck's report says it is when the report is of this load. When the report moves the
window, the rows it gains are made from the pages of the window already resident
(`arena.read`) in the turns' budget, before the load's pages, a page at a time from where
the last turn left off; moved again, the window starts over from its own first page. The
rest are made as their pages are. A gone track's window still follows its
playhead, made from what is resident. What changed is published once a turn. The pages are
made in the file's order whatever the playhead.

| When | The lane |
|---|---|
| A read fails | asked again from the same byte; after `config.load.read_tries` one after another nothing more is read: before the header is known the file is not taken (`read_failed`), after it what has arrived is made into pages and the lane is `gone` at the first page it does not hold |
| Its drive leaves while it holds the region and is committed | nothing more is read; the same as above |
| Its drive leaves before it is committed | says `refused`, `no_stick` |
| Its drive leaves when its track is whole | says `gone`: what is resident still reads |
| It is unloaded, or another load is asked | frees its pages in the arena (`release`), ends its load if it holds the region (below), leaves the queue if it waits, clears its overview and rows, and says `empty` |

Every op has `config.load.read_within_ms` to be answered: each turn the thread gives up
every op past its deadline (`Files.overdue`), and ticks while any op is in flight. A given-up
op's result still comes, `late` unless the kernel had finished it, and the load waits for it
before the window is read into again. A load that ends (whole, unloaded, refused, or its drive gone)
while an op of it is in flight keeps the region, the peer's listing and its path until that
op's result, as the op borrows them (`files/op.zig`): only then are its files closed, the
region's pages given back and the next waiting lane's turn begun. The result itself reaches
nothing else, and a file it opened is closed. A file is closed by an op of its own, kept until
`Files` has room for it.

What the log says of a load, for reading a drive's speed where the program runs: the file
taken, with its frames, rate, depth and pages; `ready` with the milliseconds since the
request and the file's bytes read by then; the whole track resident with the milliseconds,
the bytes and their rate in kB/s; with it, where the disk thread's time went (decoding, with
the longest one frame took; making the pages; the waveforms; moving the load window, with how
many times and the bytes moved) and its
longest turn while the track loaded; samples held to full scale, when any were; a read that
failed, with why and which try.

`src/deck/disk/convert.zig`: which of a file's frames a page needs, and the page made from
them: stored as it is for a file at the arena's rate, converted once with the sinc engine's
`resample` for one at another (Colin, 2026-11-22: "we'll use the same engine, but convert
once on load"). A page is made alone, each block from its own exact place by whole-number
division, so pages meet exactly at their edges and nothing drifts. It moved here from the
arena when the arena came to take only its own rate's frames (Colin, 2026-11-23); the
measuring program times it (`measure BLOCKS`, a page from 48,000 Hz).

### The loader's pure pieces

`src/deck/codec/`: the containers the loader takes, chosen by a file's first four bytes
(`codec.parse`: `RIFF` a WAV, `FORM` an AIFF, `fLaC` a FLAC, an ID3v2 tag or a frame's sync
an MP3, anything else `unknown_format`), each giving a `Header`: for a WAV or an AIFF
`pcm.Info` (where the audio is, its frames, its rate, its depth and its byte order), for a
FLAC `flac.Info`, for an MP3 `mp3.Info`. Every
fault is a refusal of zlktr-core's set (`codec.refusal`). Which rates load is the loader's
to say (`convert.takes`), not the header's.

- `wav.zig`: RIFF/WAVE, the format and the data chunks found among at most 32, the plain
  and the extensible forms; integer PCM, stereo, 16 or 24 bits, little endian.
- `aiff.zig`: FORM/AIFF and AIFF-C, the "COMM" and "SSND" chunks found among at most 32 in
  any order, the rate read from its 80-bit extended form (a rate that is no whole number is
  `unsupported_rate`), the sound chunk's offset passed over, the frames no more than the
  sound chunk holds; integer PCM, stereo, 16 or 24 bits, big endian, or AIFF-C `NONE` and
  `twos` (big endian) and `sowt` (little endian); any other compression refused.
- `flac.zig`: carried over from xzii's decoder, its frame decoding as it was (a frame's
  header and its check, constant, verbatim, fixed and coefficient subframes, Rice-coded
  residuals, wasted bits, the three ways of writing two channels together, the frame's
  check); its header gives the file's rate, depth, frames and block sizes, stereo 16 or 24
  bits, frames of at most 16,384 samples (`unsupported_block` past it), and a file that does
  not say its length is `incomplete`.
- `mp3.zig`: MPEG Layer III (MPEG-1, 2 and 2.5), its frames decoded one at a time by the
  vendored minimp3 (`vendor/minimp3/`, CC0, compiled freestanding into the deck's library),
  which this file alone calls. Its header: the first frame after an ID3v2 tag, and in it the
  encoder's Xing or Info tag (how many frames follow) and LAME tag (the encoder's delay and
  padding), so its length is exact and its first decoded samples, the encoder's delay and
  the decoder's 529, are passed over; a file without that tag is `incomplete`. Short of the
  file's end minimp3 is given a frame only when the whole of it has arrived, since it passes
  over a part of one as no audio. One channel is both channels.
- `pcm.zig`: the frames out of the bytes (`unpack`: `[2]i32` at 24-bit scale, a 16-bit
  sample times 256, in the file's byte order, silence for a frame the bytes do not hold),
  which is the form the arena takes.

`src/deck/waveform/overview.zig`: a track's overview, the shape agreed with the screen's
session. `Overview` is what is published of a lane: the load it is of, how many columns
from the start are finished (the unbroken run: a column past it may be finished and is not
said to be), and 1,024 columns of zlktr-core's `Column`, `peak` made here (the largest
absolute sample of either channel among the column's frames, 0 to 255) and the three bands
0. `Builder` is the disk thread's: given a page's frames as each page is made, in any
order, it says when more columns are finished from the start. A column that spans pages is
finished when each has been seen; a column that covers no frame (a track with fewer frames
than columns) is silence, and finished.

`src/deck/waveform/detail.zig`: a lane's detail rows around its deck's playhead, the
shape agreed with the screen's session. A row is zlktr-core's detail row, a hundredth of
a second (441 of the arena's frames, whatever the file's rate). `Detail` is what is
published: the load it is of, `first` (the track's row the window starts at), which of its
`config.waveform.detail_rows` (1,024) rows are made, and a `Column` a row, `peak` as the
overview's. `Builder` is the disk thread's: given a page's frames, it makes the rows of the
window in that page; a row across two pages is made when both are seen (`wants` says
whether a page still has a part to give). Given the playhead's row (`follow`), it moves the
window when the playhead has left its middle half, to have it at its middle, keeping the
rows in both windows; rows past the track's end are silence, and made.

## Limits and budgets

The table of flights, the files' table and a `Statx` an op in flight are inside the
`Files` value; the `Statx`, 256 bytes an op in flight, is most of it. Nothing
is allocated. The program's own sizes are `config.files`, `config.disk` and `config.load`
in `src/deck/config.zig`, each with its source.

The loader holds a page's source frames (at most a page at 96,000 Hz with the conversion's
reach, which a pure test holds it to) and a page's own frames; its lanes, their overviews
and rows. All of it is in the thread's own value, placed by the program. The load region,
`config.load.window_bytes`, is mapped by the program at its start, its pages had only while
a track loads.

Taking a mapping away is paid for by the page on the emulator's machine: 1.0 s for 512 MiB
never written, 0.25 s for 64 MiB written at both ends (2026-11-23, one run). Not measured
on the unit. The program does not do it.

On the unit, read by the coordinator on 2026-11-24 with `measure load` (main `0bcbebe`, kernel
`bd03c76e`, the deck program stopped, run in its cgroup): five 240 s tracks of pink noise made
for it, each alone in USB 1's root, the page cache dropped, one reading each. The records are
`../xz-vault/sittings/20261124-loader-ar5-ar6/measure-load-<file>-0bcbebe.log`.

| File | Whole | Audio a second | Unpacking or decoding | Making the pages | The waveforms | Moving the load window | Longest turn |
|---|---|---|---|---|---|---|---|
| WAV, 44,100 Hz, 16 bits | 2,991 ms | 80.1 s | 355 ms | 958 ms | 1,359 ms | 19 ms, 11 times, 3,488 kB | 7,069 us |
| WAV, 48,000 Hz, 16 bits | 20,625 ms | 11.6 s | 354 ms | 18,328 ms | 1,194 ms | 31 ms, 12 times, 6,248 kB | 6,713 us |
| WAV, 96,000 Hz, 24 bits | 35,675 ms | 6.72 s | 1,150 ms | 31,849 ms | 1,223 ms | 93 ms, 37 times, 18,606 kB | 7,156 us |
| FLAC (`flac -8`), 44,100 Hz | 6,374 ms | 37.7 s | 4,161 ms, the longest frame 3,963 us | 823 ms | 1,173 ms | 10 ms, 4 times, 2,059 kB | 9,395 us |
| MP3 (`lame -b 320`), 44,100 Hz | 7,632 ms | 31.4 s | 5,387 ms, the longest frame 2,358 us | 831 ms | 1,190 ms | 6 ms, 2 times, 1,044 kB | 9,394 us |

The disk thread's own work is nearly all of each load: its parts are 2.69 s of the 44,100 Hz
WAV's 2.99 s (14,154 kB of the file a second), and 6.2 s of the FLAC's
6.4 s. A file at another rate is as fast as it is converted. A turn's longest is the budget,
5 ms, and what is not divided: for a compressed file a decoded frame and then the page it ended.
The same files on main `13a48c3`, before the window moved only when little was left to use,
took 69,745 ms (48,000 Hz), 89,042 ms (96,000 Hz), 40,595 ms (FLAC) and 101,520 ms (MP3),
with turns of 26 to 28 ms.

## How it is checked

Pure, beside the code. `op.zig`: a path is names under the root and nothing that leaves
it; a name's longest; which ops name a volume. `Flights.zig`: a result routed to who asked;
a result for an op since answered reaching nothing though its entry is in use again; a
volume's count and the table's; an op past its deadline named once and still in flight; a
leaving volume's ops each named once. `Files.zig`: the kernel's errors as faults; a
request's word.

`disk/drive.zig`: an exFAT volume told by its name after the jump; a partition table, FAT32,
NTFS and an empty sector each not a drive. `disk/volume.zig`: a stick whose disk holds a
table and whose partition holds exFAT; a stick with no table; a second partition not looked
at; each refusal by why, and a partition that appears later asked; an answer for a device
since gone not applied to another; a pull (nothing more asked, unmounted once quiet, said
once); an eject (let go, still in its socket, not mounted again where it sits, then
pulled); an eject pulled before its unmount; the program stopping; a pull or a stop while
mounting, with the mount made and not made; a stick plugged before the last is let go; one
that waited and was pulled; a drive that will not unmount, tried again before the next
stick; more devices than can wait, counted.

Machine, `tests/machine/drive/mounter_test.zig`: the helper mounts the runner's stick for
its socket and hands over its root, under which a file is made; an unmount asked while
that file is held is refused after the whole of its tries and the drive is still mounted;
with the file and the root closed it is unmounted, and asked again answers the same; a
stick a program before left mounted is swept, and a second sweep finds nothing; a block
device the kernel will not mount is answered with no root.

Machine, `tests/machine/drive/disk_test.zig`, the disk thread started as the program
starts it: a stick plugged while it runs is found, mounted at its socket's directory and
said to be present, the other socket untouched; pulled, it is let go, nothing is left
mounted and its volume is clean; a stick already in when the thread starts is met the same
way, by its own name, and at the stop is let go with nothing left mounted and the thread
ended as one asked to; two sticks, one a socket, each its own drive, and pulling one
leaves the other present. And the settings: with the controls thread's first value published
and a stick present, a change (deck 2's brake 700 ms, deck 1 locked) leaves no `deck.conf` a
second before the wait ends, and then the file is `deck2.vinyl.brake_ms = 700` and
`deck1.vinyl.locked = on`, with no part or staged name left; the stick pulled, its volume clean. And
a change published just before the thread is stopped is on the stick when the thread is started
again, the stop having taken less than the wait, and read by the thread then and published in
`Shared.read`. And what a pull between the two changes of the rename over the file leaves (no
`deck.conf`, a whole `deck.conf.new`, a `deck.conf.part`), made on the stick mounted by the
test before the thread starts, is repaired when the thread meets the stick: the staged
file's settings are published, `deck.conf` holds them, and neither other name is left.

Machine, `tests/machine/drive/load_test.zig`, the disk thread started the same way with
the arena, and asked as the controls thread asks. With no stick a load is refused
`no_stick`. On the runner's stick the test makes a directory, a text file and a 16-bit
WAV of three seconds at 44,100 Hz whose every frame says its place, made in the other order
than their names': the load says `ready` with its request's number, its length and the
WAV's name, the other deck's lane untouched; the track's first page read from the arena as
a deck reads it (`arena.read.run`) is the file's frames, sample for sample; the overview
fills to its last column, of that load, with the tone's peaks at its first and middle
columns; the track's last frame is resident; unloaded, the lane is empty and its handle
reads nothing. On the other socket: a root that holds only a directory refuses with
`unknown_item`; a drive whose one file is no container taken (a text file) refuses with `unknown_format`; a second of the tone at 48,000 Hz loads as 44,100 frames, resident and at the
tone's level; the stick pulled with no word, the lane says `gone` and what is resident
still reads. And the order whatever the playhead: an eight-second WAV loaded from the
stick slowed to 200,000 bytes a second, read from the stick and not from the kernel's
cache; a report moving the playhead to page 70; when page 70 is resident every page before
it is; at the stick's own rate again, every column of the overview finishes and the last
page is resident. The detail rows of the same case: page 70's row (650) is inside the window from row 0, which stays; at the track's
end every row of it is made, each the largest sample of the file's frames in its hundredth
of a second, and those past row 800 silent; a report at row 790 moves the window to start
at row 278, and back at the start moves it back, each time every row made at once from the
resident pages (the move to all made within 17.3 ms of the report, a tick of 20 ms
included, the host's load at 22; one run). Broken on purpose (the rows not made again after
a move), the case failed with 746 of 1,024 rows made. And a read that
fails: the runner's stick made to fail the reads of the disk that hold the sector where
page 70's bytes begin (found by the kernel's FIBMAP and the partition's start). With
enough failed reads for one of the loader's reads to fail and not two (18, the middle of
the 14 to 24 that made one on the emulator: a read of 256 KiB that meets the sector comes
back short, is asked on by `Files`, and the kernel reads ahead and asks the page's read
again five times), the read is asked again, the lane stays ready and every page is the
file's; with more than its tries can outlast (64), what arrived is made into pages, the
lane says `gone` and what was resident still reads, the drive itself still present. A
file bigger than the load window (32 s, 5.6 MB) is read through it: every page's first and
last frame is the file's at its place. An AIFF made in the test (16 bits, big endian) is
loaded as a WAV is: its name, its length, and every page's first and last frame the file's;
broken on purpose (its samples read as little endian), the case failed. A FLAC written by
the test (verbatim frames of 4,000 samples, so a page lies across two of the file's frames,
with real checks), 32 s and bigger than the load window, is decoded as it is read: every
page's first and last frame the file's. Broken on purpose (the ring's copy out a frame
late; one frame too many let go before each page), the case failed: the second stopped the
load, the frame "not where the last ended".

`codec-encoded` (`tests/encoded/main.zig`, zbuild/encoded.zig), run by `zig build test` in
the tests' container: each named tone (`tools/tones.zig`: two sines at 44,100 Hz and 16
bits; noise at 96,000 Hz and 24 bits; one sine on both channels with its low four bits zero
at 48,000 Hz) written as a WAV by a tool of ours and encoded by the pinned reference FLAC
encoder (1.4.3) at `-0`, `-5` and `-8`, decoded from its first frame to its last, every
sample of both channels the tone's own, recomputed from the catalog. Broken on purpose
(the middle-and-difference form put back a sample off), it failed at the first file and
sample that differed. The same check takes the reference MP3 encoder's (LAME 3.100, 192
kbit/s, two of the tones): each decoded whole, its length the tone's exactly, every sample
within 0.02 of full scale of the tone's (a sample's misplacement by one at 1 kHz is about
0.07), each channel's pitch from its rising crossings of zero within 1 Hz; broken on
purpose (the decoder's delay taken as 528), it failed at the first sample judged. An MP3
written by the test (100 silent frames after an Info and LAME tag frame) is loaded from the
stick: its length its tags' less the delay and padding, every page made and silence;
broken on purpose (each sample made one step off silence), the case failed.
`codec/mp3.zig`'s own tests: the header past an ID3v2 tag and the encoder's frame, the
length its tags say; a file with no frame, with no tag, with nothing in it, each refused by
name; silence decoded to silence a frame at a time, and a frame not wholly given asked for.
`codec/flac.zig`'s own tests: the header at each depth with a block
before it passed over; each thing not taken by name; a frame's header checked against
itself, a byte changed failing its check and one cut short asking for more. Broken on purpose on the stage (one try a read; the
window's start set a frame off), each case failed.

Machine, `tests/machine/drive/play_test.zig`: the disk thread and a deck's thread joined as
the program's start joins them (the deck's report where the disk thread reads it, one
arena), the test where the controls thread is. A 16-bit WAV of a 1 kHz tone on the stick,
read at 400,000 bytes a second (a little over twice what it plays at): LOAD asked of the
disk thread; on the lane's `ready`, the deck sent its load and PLAY; past the pages the
track was ready on, the far end of the deck's link hears 1 kHz at the tone's level; at a
tempo 8% up, 1,080 Hz; PLAY again, silence; and the deck counts no frame it wanted that
was not resident, and none clipped. The `drive` area's start has the sound path's far end
for it. Broken on purpose (the loader reading nothing more once a lane is ready), the far
end heard no tone and the deck counted 547 starved blocks.

The loader's reading, `measure load` (`src/measure/load.zig`), run whole in the same
binary as the load's cases: with a stick whose root holds no WAV it says the refusal and
ends with status 1; with a WAV it says what it was made on, the file, the time to ready
and to the whole track and the audio loaded a second, the memory before and after, and
ends with status 0.

System, `tests/system/os/sys_test.zig`: memory of the program's own is zeros until
written, holds what is written, and a size no address space holds is refused.

`codec/wav.zig`: a plain file at each depth; chunks before the audio and
an odd one's padding; the extensible form, and its floating-point sub-format refused; each
thing not taken by name. `codec/aiff.zig`: a plain file, and one whose sound chunk has an
offset; chunks between and an odd one's padding; frames held to what the sound chunk has;
AIFF-C uncompressed in each byte order taken and a compressed one refused; each thing not
taken by name; each rate taken read from its 80-bit form, and one with a fraction refused.
`codec/pcm.zig`: frames out of bytes at each depth, in each byte order, and past what the
bytes hold. `codec/root.zig`: the container chosen by its first four bytes, one of none
refused, and each fault a shared refusal. `waveform/overview.zig`: pages in order; out of order; a column
spanning pages and a last page that is not whole; fewer frames than columns; nothing
loaded.

System, `tests/system/deck/files_test.zig`, on a real ring against files the test makes in
a directory of its own, which stands for a drive's root: a file opened with its length,
read whole, read short only at its end, closed, and not read after; a file's entry used
again; each refusal by name (not there, a directory for a file, a file for a directory, a
link, a way out of the root) with nothing left held; eight reads in flight each routed to
who asked, and a ninth not kept; a volume held to one at a time; a file written whole
(made, written, synced, renamed over the old one, its directory synced, removed); an op
past its deadline given up and answered `late` (the open of a named pipe nobody writes,
which waits as a failing drive's would); a volume that leaves (what was in flight is
`gone`, nothing more is asked, its files are still closed, and a volume put back is asked
again).

On the emulator's machine the same system tests run in the deck's own 32-bit build.

Machine, `tests/machine/drive/stick_test.zig`, on a stick the test runner plugs into the
emulator's machine (an empty exFAT volume behind a partition table, `zbuild/stick.zig`):
the stick found by its socket and its first sector, at high speed; mounted; a file written
whole through the ring by `disk/whole.zig` (a part file, synced, renamed to its staged name, the
directory synced, renamed over the file, the directory synced; neither name left after); the
drive let go with the ring still open; the stick pulled, plugged again, and the file read
back from it byte for byte; its volume clean by the exFAT tools' checker at the run's end.
And a stick pulled under a file held open: a read asked then fails within a second as
`failing`; told that the volume left, nothing more is asked of it; the file is still
closed, and with it closed the mount point is unmounted.

## Decisions

| Decision | Because |
|---|---|
| A read's end is a read that gives nothing, not the file's length at its open | a file may have grown since; the cost is one more request for a read that crosses the end |
| A file opened for reading that turns out to be a directory is closed and refused | so `read` never holds a directory, as it never will on another device |
| `full` is an answer, not a queue | the reader decides again each turn what is most wanted; a queue here would hold yesterday's order |
| The root is the empty path | as zlktr-core's 9P client has it; `.` is not a name |

## Gaps

| Gap |
|---|
| A WAV, an AIFF, a FLAC or an MP3 loads, including an exact choice from the peer navigator. USB still uses the first loadable root file; no USB browser, points or grid |
| An MP3 without the encoder's Xing or Info tag is refused `incomplete`: its length is not known until it is decoded whole. An MP3 that is not silence is decoded on the emulator by no test; the reference encoder's is decoded on the host by `codec-encoded`, and on the unit by `measure load` alone (Limits and budgets) |
| A FLAC is decoded on the emulator only as written by the test's own writer (verbatim frames); the reference encoder's output is decoded on the host by `codec-encoded`, and on the unit by `measure load` alone, by no test (Limits and budgets) |
| A track is made whole from its start, whatever the playhead: a jump far into a track still loading plays silence until the pages there are made. A track longer than its lane's share (about 17 minutes) is refused (Colin, 2026-11-23: "Whole track in cache for now"; streaming the arena is decided later from the unit's measurements) |
| A header with more before its audio than the load window holds (a large picture in its metadata) is refused `incomplete` |
| A deck's playhead is followed only once the program sets `Shared.report`; the machine case publishes the report itself |
| A cancel's effect on a read the stick holds up is the plan's V2, unknown: a read given up for its deadline may not come back until the stick answers |
| A read that fails on the emulator is an aborted command, which the kernel asks again five times; a stick's own failures may be another error, asked again or not, and are not shown |
| The helper's stale answer (a name found for a load since let go) is dropped by its lane's count: written, and not run by a test |
| The overview's and the detail rows' three bands are 0: only `peak` is made |
| The arena's memory is mapped and not locked |
| The numbers of `config.load` are choices: the loads they give are measured on the unit (Limits and budgets), the numbers themselves not tuned to it |
| A check that is in flight when the thread stops leaves its node's descriptor to the program's end |
| Shown on the emulator only, never on the unit: exFAT under the ring, a pull under an open file, an unmount with the ring still open |
| An unmount straight after the last file is closed through the ring can be refused as busy: once in about 25 here, where twelve measured after it all succeeded at once. The kernel lets go of a file closed by a ring's request a moment after the request's completion. The machine test asks again for a second at the most; whatever unmounts a drive in the program must do the same (the plan's V9, T4). xzii closed its whole ring instead |
| A read in flight when the stick is pulled, and a pull during a write that has reached the stick, are not shown: the case here asks after the pull, and what it had not synced had not reached the stick, whose volume the checker found clean |
| Whether a cancel frees a kernel worker held by a stick that neither answers nor leaves is not known (the plan's V2) |
| A directory's entries are not read here: the kernel's ring has no request for it, and it arrives with the helper thread and the listing |
| A peer's directory is read once, its first `config.load.listing_bytes`: a library with more entries than that has the rest unseen |
| One peer at a time, the first desktop found with a key; a deck is never connected to as a peer |
| A picture is found in tags written to the ID3v2 and FLAC specifications by the tests, not in real taggers' files: a tag made with unsynchronisation, and a picture whose MIME, kind and description run past its frame's first 256 bytes, are passed over and show nothing. A few of Colin's own files are to be tried on the next trip to the unit |
| A peer's deadline is a drive's (`config.load.read_within_ms`, 10 s), set from no wired reading: the 9P work is done by D127 and none is owed (the files plan's V7). A late read is flushed and the session goes on (core's C8), so a stall costs a retry, not the session |
| The program does not yet read `Shared.read`: what a drive says is applied when the controls thread's change reads it and its step applies it |
| The drive kept on is the first with a file to be looked at, which is the first to be present: with both sticks in at the start, USB 1 is looked at first only if it is mounted first. A drive that comes later is not looked at while another is kept on |
| The program does not yet set `Shared.preferences`: the controls thread's publishing comes with its change that takes `Preferences`. Until then nothing is written |
| A pull at each step of the write is not shown on the emulator: the pure tests show a failing op lets the write's files go, and the stick's case one write whole |
