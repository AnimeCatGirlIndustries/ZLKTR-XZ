# deck: files

## Purpose

The one way the deck program reaches a file, whatever holds it: a drive in one of the
unit's sockets, or another device. An act on a file is a value handed over (`Op`) and a
result taken later (`Done`); nothing here waits. This file specifies what is built, under
`src/deck/files/`: the vocabulary (`op.zig`), the table of what is in flight
(`Flights.zig`), and the ring side for files under a directory the caller gives
(`Files.zig`). Nothing in the program calls it yet: what mounts a drive, the containers'
headers, the reader, a lane's load and the disk thread are the steps after it
([the plan](../notes/files-plan.md), steps T2 to T7). Another device's files, over 9P, are
a second case beside the drive's and arrive with the session that reaches them (T9).

## Interfaces

### Terms

| Term | Is |
|---|---|
| Volume | where files are: an index into the volumes' table. A drive today |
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
| `mount { socket, name }` | makes the socket's directory (`/run/stick/1`, `/run/stick/2`), mounts the block device there as exFAT with `nosuid`, `nodev`, `noexec`, `noatime`, and opens its root | `mounted`: the root's descriptor, the asker's to give to `files` and to close; none when it was not mounted |
| `unmount socket` | unmounts it, asked again every `config.disk.unmount_again_ms` while the kernel answers busy, for `config.disk.unmount_within_ms` at the most. Nothing mounted there is the same end | `unmounted`: made, or refused to the end of its tries |

A helper in a call that does not come back holds the next mount and unmount, and nothing
else. Reading a directory's entries will be its third call, with the listing.

### The disk thread

`src/deck/threads/Disk.zig`: `deck-disk`, in the default class on the program's core,
started by the program before its first beat and stopped, its drives let go, before the
program ends (`src/deck/app/lifecycle.zig`). Today it carries out a drive's life and
nothing else; loading a track is the next piece.

| On its ring | |
|---|---|
| The kernel's device events | its own socket. A block device added to, changed in or removed from a socket is fed to that socket's `Drive` |
| Every op in flight on a file | through `Files`: today the read of a first sector, an op at a time (open the node under `/dev` as a `device`, read 512 bytes, close) |
| The helper's answers | the counter `Mounter.answered` |
| Its wake | `Shared.wake`, added to by whoever wants it: today its stop |
| A tick of `config.disk.tick_ms` | only while something is owed that no completion brings: a request the helper had no room for, a leaving drive's files, the stop |

| When | The thread |
|---|---|
| It starts | opens the events' socket first; attaches `/dev` as a volume of its own; starts the helper and asks it to sweep; has the kernel say again that each block device was added (`os.uevent.replay`), so a stick already in is met as one plugged later; says it is in place |
| A drive says `check` | reads the device's first sector through `Files` and answers what it holds |
| A drive says `mount`, `unmount` | asks the helper; its answer is fed back. A mounted drive's root is attached to `Files` at `attach` and closed before the unmount |
| A drive says `detach` | detaches the volume from `Files`; when nothing of it is in hand (`Files.quiet`) its root is closed and the drive is told `quiet` |
| A drive's state is another | publishes it in `Shared.drive[socket]`, and says so in the log |
| It is asked to stop | tells each drive `stop`, goes on turning until each has come to rest or `config.disk.stop_within_ms` has passed, stops the helper, and ends as one asked to |
| Its ring, its socket or the helper cannot be made, or its wait fails | logs why and ends by itself; the program's start then ends with status 7 |

What another thread reaches is `Disk.Shared`, placed once by the program: each socket's
drive as an `rt.Published(volume.State)`, read with one attempt, and the wake.

### What a lane says, and what the thread is asked

Types only, so far: the loader that brings a lane to each state, and the thread's taking of
requests, are the next piece.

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

`src/deck/disk/request.zig`. `Request`, at most 16 bytes, on a ring of eight the controls
thread alone pushes to, the thread's wake after it:

| Request | Asks |
|---|---|
| `load { deck, request }` | a track loaded into the deck's lane; `request` is the asker's number and comes back in the lane's state. Until there is a browser the track is the first file in the drive's root directory, in the order of the names' bytes, that the loader takes; with a drive in each socket, the lower socket's. A lane that holds a track lets it go first |
| `unload { deck }` | the lane lets its track go |

The disk thread loads nothing unasked.

### The loader's pure pieces

Built ahead of the loader that calls them, which is the next piece; nothing in the program
calls them yet.

`src/deck/files/Window.zig`: what has arrived of a file, for a header's parser to read
through. A parser is plain code over a source that gives bytes at an offset; the window is
that source over what the thread holds. A read of bytes it holds is answered; one it does
not hold fails, and the window says which bytes were wanted (`wanted`, widened so the next
few reads are answered too, and cut to the file's end). The thread reads those through
`Files` into the place the window gives (`arrived`) and runs the parser again from its
start. A window holds a fixed number of bytes in a fixed number of stretches; a header that
wants more is one this program does not take.

`src/deck/codec/wav.zig`: a WAV's header (`parse`: RIFF/WAVE, the format and the data
chunks found among at most 32, the plain and the extensible forms; integer PCM, stereo, 16
or 24 bits; anything else refused by name, each a refusal of zlktr-core's set) giving where
the audio is, its frames, its rate and its depth; and its frames out of its bytes
(`unpack`: `[2]i32` at 24-bit scale, a 16-bit sample times 256, silence for a frame the
bytes do not hold), which is the form the arena takes. Which rates load is the arena's to
say (`convert.takes`), not the header's.

`src/deck/waveform/overview.zig`: a track's overview, the shape agreed with the screen's
session. `Overview` is what is published of a lane: the load it is of, how many columns
from the start are finished (the unbroken run: a column past it may be finished and is not
said to be), and 1,024 columns of zlktr-core's `Column`, `peak` made here (the largest
absolute sample of either channel among the column's frames, 0 to 255) and the three bands
0. `Builder` is the disk thread's: given a page's frames as each page is made, in any
order, it says when more columns are finished from the start. A column that spans pages is
finished when each has been seen; a column that covers no frame (a track with fewer frames
than columns) is silence, and finished.

## Limits and budgets

The table of flights, the files' table and a `Statx` an op in flight are inside the
`Files` value; the `Statx`, 256 bytes an op in flight, is most of it. Nothing
is allocated. The program's own sizes arrive in `src/deck/config.zig` with the thread that
makes the program's `Files`.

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
leaves the other present.

`files/Window.zig`: a read answered from what is held, and one that is not, with which
bytes; a read at the file's end short and past it nothing; a header that wants more than
the window holds. `codec/wav.zig`: a plain file at each depth; chunks before the audio and
an odd one's padding; the extensible form, and its floating-point sub-format refused; each
thing not taken by name and as a shared refusal; frames out of bytes at each depth and
past what the bytes hold. `waveform/overview.zig`: pages in order; out of order; a column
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
whole through the ring (a part file, synced, given its name, the directory synced); the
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
| No track is loaded yet: the disk thread carries out a drive's life, and reads no file but a first sector |
| A check that is in flight when the thread stops leaves its node's descriptor to the program's end |
| Shown on the emulator only, never on the unit: exFAT under the ring, a pull under an open file, an unmount with the ring still open |
| An unmount straight after the last file is closed through the ring can be refused as busy: once in about 25 here, where twelve measured after it all succeeded at once. The kernel lets go of a file closed by a ring's request a moment after the request's completion. The machine test asks again for a second at the most; whatever unmounts a drive in the program must do the same (the plan's V9, T4). xzii closed its whole ring instead |
| A read in flight when the stick is pulled, and a pull during a write that has reached the stick, are not shown: the case here asks after the pull, and what it had not synced had not reached the stick, whose volume the checker found clean |
| Whether a cancel frees a kernel worker held by a stick that neither answers nor leaves is not known (the plan's V2) |
| A directory's entries are not read here: the kernel's ring has no request for it, and it arrives with the helper thread and the listing |
| Another device's files: the second case, with zlktr-core's 9P client (its branch `ninep-client`) |
| No number here is measured on the unit |
