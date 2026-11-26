# Files, drives and the load: one interface that never waits, and the order of work

Working notes of the rest of stream C, by the session Colin gave it to on 2026-11-22: the
file interface, the drive, the disk thread, the load into the arena, and what a 9P source
needs. A proposal: nothing in it is built, and nothing in it is decided unless it says who
decided it. The arena itself is [the cache plan](cache-plan.md)'s; what is built is
specified under `docs/components/deck/spec/`, written with the code.

**Where it stands, 2026-11-26.** Most of it is built and specified in
[files.md](../spec/files.md) (and the network's half in [net.md](../spec/net.md)): the file
interface (`files/`), the drive's life and its helper, the disk thread, the loader
with WAV, AIFF, FLAC and MP3 (whole tracks into the arena, through a window), the runner's
stick, `measure load`, the peer as a volume on the same ring (the [peer plan](peer-plan.md),
done by D127), a file written whole and read back with its repair (the settings kept on a
drive, OQ3, and written at the stop), the picture embedded in a file (the jog display's
JD6), and a peer's file navigator (built since on this interface, `disk/browser.zig`). Not
built as designed: T6's streaming reader (Colin: "Whole track in cache for now"), and a
stick's listing beyond its root. The rows below say which. The text after this paragraph
is the plan as written, kept as the record of why; the specs say what is true now.

Colin, 2026-11-22: "we need to look at usb, and the disk/filesystem thread. this will also
include a 9p connection to desktop and other devices. We need to design a common abstraction
for interfacing with file and not block. Real time performance is not critical, it's can we
fill the buffer fast enough, and can we write fast enough. [...] We need to make sure we
have a single consistent api, there may be duplicated, hardcoded, bypasses and other aspects
we need to clean up. [...] We don't need to move everything over and can rethink the
architecture based on the runtime requirements, and the numbers we see."

Its ids are its own: `X` what was found, `V` a value to measure, `T` a step, `Y` a question
asked of Colin. `R` is zlktr-core's review, `D` its review of the shared specs, `W`, `B` and
`A` the cache plan's, `C` and `S` the [sinc plan](sinc-plan.md)'s, `P`, `F` and `Q` the
[prototype plan](prototype-plan.md)'s.

## The answers, as things stand

| Asked | Answer |
|---|---|
| Is there one way to reach a file | No. xzii had four: blocking calls for a header, a tag, a grid, a FLAC page and the configuration; its ring for a PCM page; its ring again, one call at a time, for a write; and on a parked branch a blocking 9P client behind a `9p:` prefix (X1 to X4). Nothing of it is here |
| Can the buffer be filled fast enough | From a stick, yes, with room: 20 MiB a second measured against 0.5 MB a second for two 24-bit lanes and 4.2 for sixteen ([the numbers](#the-numbers)). What limits a fill is not the stick's rate: it is a thread stuck in a call (a write's stall, a failing drive, a mount), and the processor for a compressed or converted file. Over the network nothing is measured |
| Can it be written fast enough | Unknown. What is measured is that a stick stalls 1 to 6 s every few dozen writes and reads wait behind the stall. No write rate is measured, and nothing of the write path was proven on the unit (V5, V6) |
| What the common interface is | An act on a file is a request queued and a result taken later, on the thread's one ring, whatever holds the file. A drive answers through the kernel's ring; another device through a 9P session on the same ring ([the design](#the-design)) |

## What this covers, and where it stops

| | |
|---|---|
| In | The file interface (`files/`). A drive: found, checked, mounted, pulled, ejected. A peer: what a 9P source is to the same interface. The containers' headers and decoding (`codec/`). What a track reserves, the order of reading, the reader (`reader/`). A lane's life from a load to its unload, and the thread (`disk/`, `threads/disk`). A file written whole. The runner's stick. A program that measures |
| Not in: the arena session's | `src/deck/arena/`: the pool, a page's life, the deck's read, the page's format, the conversion of a page. [The seam](#the-seam-with-the-arena) is agreed between the two sessions and written in both plans in the same words, as the coordinator asked |
| Not in: Colin's, in a session of its own | The library's first form (Q2): what a row is made from. A load here names a file; what puts the name there is behind one type ([requests](#what-it-is-asked-and-what-it-says)) |
| Not in: zlktr-core's | The 9P client's machine, the seal, pairing and keying (parked and being rethought, core's O42). Asked of core, not written here (T0) |
| Not in: later | The database, the scan, a pushed file, analysis, MP3 |

## What was read

xzii at `bfd982e7`, by reading; nothing of it was built or run: `deck/stream/` (`reader`,
`disk`, `file`, `stick`, `write`, `schedule`, `flac_pages`, the readers' `readAt`),
`deck/runtime/Disk.zig` and `Tracks.zig`, `config.zig`'s `stream`,
`docs/components/deck/spec/storage.md` and `notes/stick-plan.md` whole; its branch
`ninep-poc` and its streaming and remote plans, by a reading agent whose lines have not
each been opened again. zlktr-core at `063595d`: `docs/review.md` (R2, R3, R7, R11, R17,
R27), `docs/review-shared-specs.md`, `docs/spec/drive.md`, `src/rt/`, and `src/ninep/` and
`docs/spec/ninep.md` through the same agent. The kernel `kernel.lock` names (xz-linux
`d798e81d`): `include/uapi/linux/io_uring.h` here; its configuration fragments, its exFAT
and block code, its kernel and audio specs, and xz-emu's README and launcher, by a second
reading agent, held to the same caution. This repository at `f903e13`.

## The numbers

What "fast enough" is. A lane is one stereo stream at 44,100 Hz in the arena.

| What a fill must supply | Value | From |
|---|---|---|
| One lane at a speed of 1, a 16-bit file | 176 kB a second | arithmetic |
| One lane, a 24-bit file | 265 kB a second | arithmetic |
| One lane, a 24-bit file at 96,000 Hz | 576 kB a second read, the same 265 into the arena | arithmetic; C1 |
| Into the arena, a lane, whatever the file | 265 kB a second: a page is 24 bits for every file (Colin's answer to the cache plan's A2) | [the seam](#the-seam-with-the-arena) |
| Two lanes (the prototype) at 24 bits | 0.53 MB a second | |
| Sixteen lanes (two decks of eight stems) at 24 bits | 4.2 MB a second | |
| The same at the greatest step, 8 | 34 MB a second: more than any source gives. A deck at that step plays what is resident (8 s ahead is 1 s there) and is silent past it, counted | C6 |
| A load until it can play, no points set | the beginning's window, 2 s: 0.53 MB at 24 bits | xzii `config.stream`; a first guess there |
| A load, every point set and none near another | 114 s: 30 MB at 24 bits | xzii `storage.md`, Limits and budgets |
| A six-minute track whole | 64 MB at 16 bits, 95 MB at 24 | |

| What a source gives | Value | Standing |
|---|---|---|
| A stick behind the unit's hub, read in order | 20 MiB a second | measured on the unit, one stick, its raw partition (xzii `storage.md:285`) |
| Its queue | one request at a time, at most 120 kB | measured, the same stick (`:288`) |
| A jump | about 5 ms; about 570 ms once after the stick was idle; 2.6 ms inside one file through the file system | measured, the same (`:286-287`) |
| A read alone | never stalled; the worst cold read under 36 ms | measured (`:247`) |
| A read behind a write | waits out the stick's stall: 1 to 6 s every few dozen writes; worst 2.14 s behind a commit, 5.9 s after a large write | measured (xzii `config.zig`, `write_ahead_ms`; the database plan) |
| The same stick under the stock kernel | 9.3 MB a second, a cold copy of 64 MiB | measured, preliminary (xzii `stock-software.md:319-322`) |
| A track loaded through our loader, on the unit | 9,581 kB a second: a 180 s 16-bit WAV (31.75 MB) whole in 3.3 s, 54 s of audio a second; ready in 77 ms. The page cache dropped first; the stick a 62.9 GB one, in the hub's port 2 | measured, one run, one stick: `measure load` on the unit, our kernel (xzii-services, 2026-11-23) |
| A 24-bit 96,000 Hz track loaded through our loader, on the unit | 3,424 kB a second read: a 180 s WAV (103.7 MB) whole in 30.5 s, 5.89 s of audio a second; ready in 390 ms. 15.7 ms a page: about 10 of converting it (the arena's own reading, 5.7 ms a page from 48,000 Hz, `spec/arena.md`, On the unit) and about 5.7 of reading its 54 kB, one after the other | measured, one run: `measure load` on the unit (xzii-services, 2026-11-23) |
| What a loaded track holds in memory, on the unit | the process 48,860 kB with that track's 1,938 pages (46.5 MB) resident; the machine's available memory 934,632 kB before, 869,256 kB after | the same run |
| A stick plugged in, to its partition readable | 2.5 s; left in at the start, 3.6 s after the kernel's | measured (`:289`; `stick-plan.md:86`) |
| What reading a stick costs the audio core | the USB controller's interrupt is on core 0 beside the sound path's: with a stick read, the audio wake's worst was 767 to 945 us as shipped, about 250 us once the supervisor moves the sound interrupt to core 3, which it does | measured (xz-linux `xz/docs/audio/spec/README.md:175-197,268-279`, the second agent) |
| The kernel's read-ahead for a stick | 128 KiB, nothing of ours changing it; no I/O scheduler is built | read (xz-linux `pagemap.h`, the fragments) |
| A directory read cold | about 65 ms a directory | measured, one stick (xzii `stick-plan.md:98`) |
| A FLAC decoded | a second of 16-bit stereo in 30.6 ms, of 24-bit in 36.9 ms | measured on the unit, decoding alone (`storage.md:386`) |
| A FLAC page filled, with its reads; a page converted from another rate | | not measured (V3, V4) |
| The unit's network | 100 Mbit: about 11.9 MiB a second at the most | stated in xzii's plans; nothing of 9P is measured anywhere, a round trip included (V7) |
| A write's rate; a file written whole; a pull during a write | | not measured; the write path ran on a host only (V5, V6) |

What they say:

| | |
|---|---|
| A stick's rate is not the constraint | forty times two lanes, five times sixteen. A six-minute 24-bit track is whole in under 5 s; a load can play after 25 ms of reading |
| More reads in flight buy nothing from a stick | it takes one request at a time. They would from a peer, where a round trip is the cost. So how many are in flight is a number a kind of source, starting at one for both, and the interface is the same at any number |
| The processor is the constraint for a compressed file | decoding is 27 to 33 times real time on the unit: two FLAC lanes are a fifteenth of the core the disk thread shares with the controls and the drawing, but a six-minute FLAC filled whole is 11 to 13 s of that core. So what is filled is ordered by need and bounded a turn, as the reads are |
| What a lane must ride out is a stall, not a slow source | the 8 s kept ahead exists for the 1 to 6 s a stick takes after a write, and for nothing else measured. A thread that waits in a call for one source starves the lanes of every other source for as long: with two sockets and a network that is the case to design for |

To measure, each by the program of step T3 unless it says otherwise:

| | Value | Decides |
|---|---|---|
| V1 | A stick's read rate through the file system, in order and jumping, at 24 KiB, 64 KiB and 120 KiB a read, buffered and direct; several sticks. **First reading, 2026-11-23**: through the loader as built (buffered, 16 KiB a page of a 16-bit file, one read in flight), 9,581 kB a second from one stick, in order (the numbers above); the rest not measured | the read's size; whether reads stay buffered (the page cache holds a second copy of everything read: xzii's gap) |
| V2 | The time from a request queued to its result, a read alone and beside another source's reads | the deadline of a read |
| V3 | A FLAC page's fill on the unit: its reads and its decoding, in order and at a jump | whether a search may be several reads; the turn's bound |
| V4 | A page converted from 48,000 and 96,000 Hz, on the unit. **Read, 2026-11-23**: 5.7 ms a page from 48,000 Hz alone (the arena's reading); a 96,000 Hz page about 10 ms on the disk thread, inside a load of 15.7 ms a page (the numbers above). The disk thread then keeps its core, which the controls and the drawing share, about two thirds busy for the whole load. If a load is to be faster: the next page's read in flight while one is converted, toward 10 ms a page | the same; with the arena session, whose `convert` it is |
| V5 | A file written whole (4 KiB, 1 MiB, 16 MiB): each call's time, and the longest read's wait beside it | the write rule's 6 s and the window's 8 s, both first guesses of xzii's |
| V6 | A stick pulled at each call of a write: the file old or new, the file system clean | whether the write sequence holds on the unit (D28, unproven) |
| V7 | A 9P read's round trip and rate over the unit's network, one and several in flight (`peer-read`'s M1 and M2). The far end is a `zlktr serve` Colin starts himself, listening on the network; no tunnel carries it (Colin, 2026-11-24: "I hate that, completely hate it. If I need to run the server, let me know."). Every reading is written with the path it took: Wi-Fi (it measures the radio, not the deck's link) or wired (the far end on the unit's own wired network). Only a wired run answers this row. The opening's receive on the deck's processor (M3) and the time to notice a session has ended (M4) hold on any path. **Read over Wi-Fi, 2026-11-24** ([below](#the-peers-readings-over-wi-fi-2026-11-24)). **Closed, done by D127** (Colin, 2026-11-26: the 9P work shown on the unit, "It pairs, displays pages of files correctly, loads songs and plays. You need to treat it like it's done"): wired, M4 and both decks playing are not owed | reads in flight a peer; the deadline; the window a peer's lane keeps |
| V8 | Mount and unmount, a healthy stick and a failing one; a directory read | whether one helper thread is enough ([what has no completion](#what-the-kernel-gives-no-completion-for)) |
| V9 | An unmount straight after the last file is closed on a ring that read it | xzii closed its whole ring first: the unmount was refused as busy on the emulator (X14). With two drives a ring cannot be closed for one. On the emulator, 2026-11-23 (`tests/machine/drive/`, the lock's kernel): with each file closed by a ring request and that request's completion taken, the unmount was refused as busy once in about 25, and in twelve measured after it succeeded at the first try every time (7 to 52 ms a call), the ring still open, after a write and after a pull. So the refusal is a race: the kernel lets go of such a file a moment after the close's completion. The ring need not be closed: an unmount is asked again while busy, for a bounded time (a second, in the test), and that is the helper thread's rule in T4. Not known: how long the kernel can take, and the unit |

### The peer's readings over Wi-Fi, 2026-11-24

`peer-read` (b55f7b2f…, built from `peer-volume`) on the unit, run by this session with `xs`,
against Colin's `zlktr serve` on his Mac: a library of 71 WAVs, the first file read,
3,244,390 bytes. **The path is Wi-Fi**: the Mac's one interface with an address is its Wi-Fi,
two hops from the unit through the relay. The host was quiet (load 1.4 to 2.6). These say
what the client does on the deck's processor and what this radio gives; they do not answer
whether the deck's own link can stream (a wired run does).

| Reading | Run 1: message size 65,536, 60 s | Run 2: 131,072, 30 s |
|---|---|---|
| Connect | 13.8 ms | 6.9 ms |
| The opening, pairing by the code included | 54.5 ms | 64.9 ms |
| Its longest single receive, the pairing's arithmetic on the deck's Cortex-A9 (M3) | 9.4 ms | 10.7 ms |
| The file's open (the desktop reads the whole file into memory then) | 35.7 ms | 36.8 ms |
| Pages of 24,576 bytes through the file, 1 / 2 / 4 in flight (M2) | 1,209 / 2,073 / 2,514 kB/s | 1,329 / 1,940 / 2,111 kB/s |
| A page's read one at a time (M1): reads; least, mean, 99th in a hundred, most | 3,094; 8.7, 19.4, 44.2, 394 ms | 1,435; 9.0, 20.9, 55.6, 907 ms |
| Of them, under 5.8 ms (a page's time for sixteen lanes) / under 49 ms (for two) | 0 / 3,074 (99.4 %) | 0 / 1,414 (98.5 %) |

What they say, over this radio: the pairing's arithmetic is about 10 ms on the deck's
processor, once a session. The whole 3.2 MB file arrives in 1.3 s with four reads in flight,
about a quarter of what a stick gives the loader (9.6 MB a second, `config.load.read_bytes`'
note): over four times the 0.53 MB a second two lanes need at 24 bits (above), and short of
sixteen lanes' 4.2 MB a second. The larger message size buys nothing. A page
one at a time takes about 20 ms, so two lanes' pages mostly arrive in time and sixteen never do.
Run 2's slowest read, 0.9 s, is past the 500 ms deadline xzii's plan proposed, which by core's
rule ends the session; run 1's, 0.4 s, is not. The deck's deadline for a peer is a drive's
10 s today. The loader converts a track whole before it plays, so for a
load these say a wait of about a second for a 3 MB file over Wi-Fi.

## What was found in xzii

| | Finding | Evidence | In the rebuild |
|---|---|---|---|
| X1 | Two ways to read a file. A PCM page goes through the ring; a header, a track's points, its grid, the configuration file and every FLAC page are blocking `pread`s on the disk thread. A FLAC lane's search is up to 24 guesses and a walk, each a blocking read, with every other lane waiting | `runtime/Disk.zig:113-127` (`Files.readAt`), `:577-593`; `stream/disk.zig:219-233,320-331,347-360`; `stream/flac_pages.zig:32-33,60`; `storage.md` Gaps ("two ways to read a file") | one: every read is an op. A parser reads through a window that says what it lacks ([how a header is read](#how-a-header-is-read)) |
| X2 | Three ways to write. A save's calls go through the ring one at a time; the repair at mount is blocking `unlinkat`, `renameat`, `fsync`; and at the stop the save is run to its end in a loop of its own that waits | `Disk.zig:811-821`, `:849-861`, `:895-908` | one: the write is a sequence of ops, and so is its repair |
| X3 | A third reader of files beside those: `sys.open`, `llseek` to find a length, `readlink`, `access`, `mkdir`, `syncfs`, all blocking, on the thread that fills the arena | `Disk.zig:87-111`, `:646-750` | a length comes with the open. What the kernel gives no completion for goes to a helper |
| X4 | The 9P proof bolted a fourth: a blocking client inside `Files`, chosen by a `9p:` path prefix and a handle with a high bit set; a remote page read synchronously; its first open could wait 60 s for a pairing code in a file | `ninep-poc:deck/runtime/Disk.zig:90-135,619-626`; `deck/remote/client.zig:208-229` (the reading agent) | a peer is a volume like a drive: the same ops, on the same ring |
| X5 | One thing in flight, of any kind: a read or one call of a write. A request waits a page's read; a pulled stick, a stop and the other lanes wait whatever is in flight | `Disk.zig:504-505,517`; R17 | a table of what is in flight, each entry a union; a request is taken every turn |
| X6 | A read went straight into the arena's page. So a page was the kernel's until the read came back, an unload had to wait for it, and a failed read had to publish something: silence, for good, counted and never read again | `Disk.zig:594`; `stream/reader.zig:216-222`; W10 | a read never targets a page. Bytes arrive in the thread's own chunk; a page is written only by the thread, between `take` and `publish`. A failed read hands the page back |
| X7 | The stick is found by letter and by name: `sda` to `sdd` tried in turn, `/sys/block/sd%c`, partition 1 or else the whole disk, an event taken only if its name starts `sd`. One stick: a second is not mounted. A stick plugged in later was a second path beside the scan at the start | `Disk.zig:456-474,646-711`; `config.stream.stick_disks`; `storage.md` Gaps | by its socket: the hub's port in the device's path is the slot (D14), every block device on it is asked what it holds, and the start replays the kernel's events so that there is one path |
| X8 | The device events were read by the UI thread and passed to the disk thread through its request queue, which could be full: `events_lost` | `Disk.zig:456-474`; the ledger ("`disk.Request` carrying the runtime's requests") | the disk thread reads the kernel's events itself, on its ring |
| X9 | The thread stood outside the frame: spawned by itself, its own stop and failure atomics, its end waited for by a sleep in a loop; it looked at the playheads on a timer only when it had nothing to read | `Disk.zig:346-396,606-609`; the inventory, section 4 | on `app/Thread`, in the default class, which arrives as a case of `Spec` with it |
| X10 | A lane's state was three structures and four flags: `?Loaded` with `told`, `gone`, `told_gone`; the reader's `?pcm.Info`; the schedule's `track_pages == 0`. A load recorded the lane before a FLAC's length was known, and what followed a load ran whether or not it was accepted | R11, R3, R2; `stream/disk.zig:138-156,234-239` | one union a lane, committed at one point; what is said of a lane is its published state, so nothing is "told" ([a lane's life](#a-lanes-life)) |
| X11 | A path crossed threads in a table beside the request, written before the request was decided: a refused load overwrote the loaded lane's path | the ledger; `Disk.zig:423-427` | a request carries no path ([requests](#what-it-is-asked-and-what-it-says)) |
| X12 | Answers were an edge on a queue that could be full, taken once a frame: `answers_dropped`, a `ready` given again, a refusal lost | `Disk.zig:556-569,949-951` | a lane's state is a published value, read when wanted |
| X13 | Refusals were three sets, one packed into a byte for a counter; an open that failed for any reason was `open_failed` | R7; `Disk.zig:178,956` | core's `Refusal`, and one function from a kernel's error and one from a 9P error to it |
| X14 | The ring was closed before the unmount, because a ring that had read a file kept the mount busy | `Disk.zig:544-547`; `storage.md` Decisions | to find out why (V9) before two drives share a ring |
| X15 | Tag reading, the grid, the configuration file's staging, the waveform's peaks, SQLite's version line and every counter were in the thread's file | `Disk.zig:489-640`, `:752-792`, `:924-962`; the inventory, section 4 | the thread's body queues ops and routes results; each of those is a machine of its own, and most arrive with their first caller |
| X16 | What ran and is worth keeping as it was: the order of reading (a lane about to run dry, a loading track's windows, around the playheads nearest first across lanes, then spare); a load ready on its points' windows and its playhead's page; the write sequence as a pure machine that names the next call and takes its result; the rule that a stick is written only while every lane on it holds its write-ahead window | `stream/schedule.zig`, `reader.zig:230-240`, `write.zig`, `Disk.zig:799-806` | rewritten into the layout, not copied; `write.zig`'s shape (a machine that names the next call) is the shape of everything here |
| X17 | Never called by the program, so not moved until something calls it: the save of a configuration (`saveConfig` and all under it); a second stick; eject | the inventory, section 6; `storage.md` Gaps | the write machine moves with its first caller; the interface carries writes from the start, and the measuring program is their first user |

## The design

### The rule

An act on a file is a value: an `Op` queued, a `Done` taken later. The disk thread never
makes a call that waits on a drive or a network. What decides (the reader, a lane's load,
a write, a drive's life, a 9P session) is a function that is given results and names the
next ops; what performs them is the thread's body and the two backends under it. This is
xzii's `write.zig` made the rule, and the shape `supervisor/turn.zig` and
`links/control_map.zig` already have here.

### The vocabulary

One file, `files/op.zig`, pure: both backends, every machine and every test import it.

```zig
/// Where files are: a drive in one of the unit's sockets, or another device. An index
/// into the volumes' table, `config.files.volumes` long.
pub const Volume = enum(u8) { _ };

/// A file held open: an entry of the files' table and the count it was opened under, so
/// that a result for a file since closed is known for one.
pub const File = struct { index: u16, generation: u16 };

pub const Op = union(enum) {
    /// `path` is under the volume's root and can name nothing outside it.
    open: struct { volume: Volume, path: Path, for_: Access },
    read: struct { file: File, offset: u64, into: []u8 },
    write: struct { file: File, offset: u64, bytes: []const u8 },
    /// Its bytes, or a directory's names, are on the volume when this is done.
    sync: File,
    close: File,
    rename: struct { volume: Volume, from: Path, to: Path },
    remove: struct { volume: Volume, path: Path },
    /// Entries of a directory held open, from a place in it.
    list: struct { file: File, from: Cursor, into: []Entry },
};

pub const Done = union(enum) {
    /// The file, its length, and a number that changes when its contents do.
    opened: struct { file: File, bytes: u64, version: u64 },
    /// Fewer bytes than asked only at the file's end.
    read: u32,
    wrote: u32,
    listed: struct { entries: u32, next: ?Cursor },
    ok,
    failed: Fault,
};

/// Why an op was not done, whatever held the file.
pub const Fault = enum { gone, late, not_found, not_a_file, no_space, read_only, refused, failing };
```

| Rule | |
|---|---|
| One result an op | a backend makes it of as many of its own steps as it takes: an open on a drive is the open and the file's facts; on a peer a walk, an open and a stat. A read that comes back short before the end is asked on by the backend, so "short means the end" holds everywhere |
| Who asked rides with the op | `submit(op, who)`: `who` is a small union (a lane's header, a lane's page with its ticket, a write, a volume's check, a listing). A result is routed by one switch over it, with no `else` |
| A fixed table of what is in flight | `config.files.in_flight` entries; `submit` is refused when it is full, and nothing is queued behind it: the machine that asked asks again next turn. A count a volume bounds what one source may hold |
| A deadline an op | from `config`, by the op's kind and the volume's. An op past it is `late`: counted, cancelled as far as the kernel allows, and its chunk stays out of use until the kernel gives it back. What `late` does to a volume is the volume's rule ([a volume's life](#a-volumes-life)) |
| `gone` is one thing | the volume left while the op was in flight or before: a stick pulled, a connection dropped. Colin, 2026-11-22: "network disks should behave like local", "usb drives and networks can change at any point" |
| A path names a place under a volume's root | on a drive the open is made beneath the root's own descriptor, so the kernel refuses a path that leaves it; on a peer it is a walk from the root. No path is joined to a mount point as text, and "an absolute path" is not a case |
| No allocation | the tables, the chunks and the names are placed once, at the start |

### Two backends

| | A drive (`files/drive.zig`) | A peer (`files/peer.zig`) |
|---|---|---|
| An op becomes | a request on the thread's ring: `OPENAT2`, `STATX`, `READ`, `WRITE`, `FSYNC`, `CLOSE`, `RENAMEAT`, `UNLINKAT`, all in the kernel `kernel.lock` names (its `io_uring.h`) | a 9P message from zlktr-core's client machine, sent and received by `SEND` and `RECV` on the same ring |
| A result comes from | the ring's completion | a received message the client machine matches to its tag |
| A file is | a descriptor | a fid |
| `opened`'s version | the file's change time | the qid's version |
| A listing | the helper's, below | reads of the directory's fid, decoded by core's `decodeStat` |
| The volume is gone | the kernel's event for its block device | the socket's end, or an op `late` |

The two are cases of one union, `Backend = union(enum) { drive, peer }`, switched where an
op is submitted and where a completion is read: no table of function pointers.

Read, not run, in the kernel the lock names (the second agent): exFAT gives a ring no way
to try a buffered read without waiting, so every such read is handed to one of the ring's
kernel workers. The disk thread does not wait; a worker does, on the disk thread's cores,
and through a failing stick's time-outs. And when a block device is removed without warning
the kernel shuts its file system down: every op on it from then fails at once. That is what
makes `gone` prompt for what is in flight; it is shown on the emulator in T4, not assumed.

### What the kernel gives no completion for

The kernel the lock names has no ring request to mount, to unmount, to sync a whole file
system, or to read a directory's entries (`io_uring.h` at `d798e81d`: no `GETDENTS`). They
wait in the caller, and on a failing stick for as long as the kernel's own error handling
takes. xzii made them on the disk thread.

Proposed: one helper thread, `deck-mount`, in the default class on the disk thread's core.
It is sent one small union on an `rt.Ring` (`mount`, `unmount`, `list`), makes the call,
and writes the result where the disk thread reads it, waking it through its ring. To the
machines above nothing differs: a mount and a listing are ops with results like any other.
A helper stuck in the kernel holds the next mount and the next drive's listing, never a
read, a request or the stop. Whether that is enough, or each socket has its own, is V8.

`src/os/mount.zig` has the mount and lacks `noatime`; the unmount is the supervisor's own
today (`turn.unmountUnder`) and moves to `src/os/` to be shared.

Not proposed: the supervisor mounting for the program. It is the machine's first program
and kicks the watchdog; a mount that waits there is worse than one here.

### How a header is read

A container's header, a track's points and its grid are found by walking chunks: read
eight bytes, skip, read again. xzii's parsers, and zlktr-core's tag readers, take a
`source` with `readAt(offset, buffer)` and are plain code; they are right to be.

`files/Window.zig` gives them that `readAt` over what has already arrived: a few ranges of
the file held in one fixed buffer. A read of bytes it holds is answered; a read of bytes it
lacks records the range and fails. The lane's machine runs the parser; when it fails with a
range recorded, it submits one read for that range (rounded out to `config.files.window_read`)
and runs the parser again from the start when it lands. A parser is a pure function of the
window, run a few times, each time further.

| | |
|---|---|
| The first read | the file's first `window_read` bytes, with the open: enough for most headers in one op |
| Its bound | `config.files.window_reads` reads a load; past it the file is refused, by name |
| What it costs | a header parsed three or four times: microseconds |
| What it buys | core's tag readers and Serato's decoders are called as they are, with no second form of them; every parser is tested on bytes made in its test with no file and no thread |

### One way to fill a page

xzii filled a PCM page by a read into it and a FLAC page by decoding; a file at another
rate did not load. Here there is one path, whatever the container and the rate:

| | Step | Whose |
|---|---|---|
| 1 | The reader names the page most wanted and takes it in the arena. `later` is not a refusal: the page is asked for again after the next fill ends | `reader/`; the arena's `take` |
| 2 | The page's source frames are worked out: the page's own at 44,100 Hz, or for another rate the span the conversion says it needs, its reach either side included | the arena's `convert`, a pure function |
| 3 | The container says which bytes of the file hold those frames | `codec/`: for PCM arithmetic; for FLAC a search, itself a few reads through a window |
| 4 | Those bytes are read into a chunk of the thread's own | `files/` |
| 5 | The container makes frames of them, in the one form the arena takes: `[2]i32` at 24-bit scale | `codec/` |
| 6 | The arena puts them in the page, converted where the rate differs, and the page is published | the arena's `sample` and `convert`, then `publish` |

One copy more than xzii's read into the page, at under 5 MB a second. For it: a late,
failed or orphaned read has touched nothing of the arena's; an unload never waits for the
kernel; the chunk absorbs the alignment a direct read needs (V1); and FLAC, another rate
and a peer add no path. Steps 5 and 6 are the thread's processor time and are bounded a
turn (`config.disk.fills_a_turn`), so the ring is looked at between them.

### A volume's life

One union a volume, in `disk/volume.zig`, pure. A drive and a peer share every state a
lane can see.

| State | A drive | A peer | Leaves by |
|---|---|---|---|
| `absent` | nothing in the socket | no session | the kernel's event; a request to connect |
| `checking` | its first sector is read (an op) to say what it holds | connecting, the version agreed, paired, attached | exFAT: `mounting`. Anything else: `refused` |
| `mounting` | the helper mounts it under `/run/stick/` | | mounted: its strays repaired (ops), then `present` |
| `present` | files may be opened | the same | pulled or dropped: `leaving`. Eject, the stop |
| `leaving` | every lane on it is `gone`; what is in flight is cancelled and its results awaited; its files closed; then the helper unmounts | the same, and the socket closed | `absent` |
| `refused` | in the socket and not ours to read: why, for the screen | the peer refused us | pulled; a new try |

| Rule | |
|---|---|
| A slot is a socket | the hub's port in the device's path (`1-1.1`, `1-1.2`, the same on the emulator), a number of `src/board/`. A drive is named by its slot (D14, agreed) |
| One path for a stick at the start and one plugged later | at its start the thread asks the kernel to say its `add` events again for the block devices there are, and takes them as it takes any |
| Whatever is on the slot is asked what it holds | a disk and each of its partitions arrive as events; the first whose first sector says exFAT is the slot's drive. No "partition 1, or else the disk" |
| What was left mounted | at its start, before anything is mounted, the helper unmounts whatever is under `/run/stick/`: a program that ended without its stop left it. The supervisor unmounts the same directory at a power-off (`turn.powerOff`) |
| `/run/stick/` and what is mounted there | stay as xzii-services relies on them (the inventory, section 7); the directory under it is the slot's |
| A drive is exFAT | decided: the kernel carries exFAT and no other stick format (xz-linux `f3dd3ed0`, an ancestor of the lock's commit, took FAT, HFS+ and FUSE out; its kernel spec: "exFAT and no other file system for a stick"), as xzii's storage spec and core's `drive.md` have it. Anything else is `refused`, for the screen. It is mounted `noatime`, `nodev`, `nosuid`, `noexec`, as xzii's was |
| A drive the kernel turns read-only | exFAT's default on an error it detects. It plays; a write is `read_only`, which is the drive's state and not a fault |
| `late` on a peer | the session is dropped and the volume leaves: xzii's streaming plan's rule, since a reply after its deadline cannot be told from the next |
| `late` on a drive | counted; the op is asked again by whoever wanted it. A drive whose ops are late `config.disk.late_limit` times running leaves as if pulled. A first value (V2) |

### A lane's life

One union a lane, in `disk/lane.zig`, pure: R11, with R2 and R3 gone by construction.

| State | Holds | Leaves by |
|---|---|---|
| `empty` | | a load |
| `opening` | the op | opened: `reading`. Failed: `refused` |
| `reading` | the file, the window | the header, the points and the grid are all known, the reservation fits: **the one point the lane is committed**, then `filling`. Anything else: the file closed, `refused`, nothing changed |
| `filling` | the track's facts, the container's state | every window at a point and the playhead's page resident: `ready` |
| `ready` | the same | |
| `gone` | | its volume left, from `filling` or `ready`: nothing more is read; what is resident still plays |
| `refused` | why | a load; an unload |
| `closing` | what is still in flight | an unload from any state: its pages freed at once, its ops' results dropped as they land, its file closed; then `empty` |

What a lane is, with its load's number, is published (`rt.Published`), and that is all any
other thread hears: there is no answer, no queue of them, and no flag for "told".

### The thread

`deck-disk`, on `app/Thread`, in the default class (a case of `Spec` that arrives with it),
on the controls' core. One ring; one wait.

| On its ring | |
|---|---|
| Every op in flight, of every volume | |
| The requests' wake | an eventfd the asker writes |
| The kernel's device events | its own socket: no other thread passes them on |
| The helper's wake | |
| A peer's socket | sends and receives |
| The tick | `config.disk.tick_ms` while a lane is loaded or a deadline runs: the playheads are read (a deck makes no call to say it moved), deadlines checked |

A turn, each step bounded by a number of `config`:

| | Step |
|---|---|
| 1 | Completions are routed to the machines that asked |
| 2 | Requests are taken and applied |
| 3 | Each deck's published playhead is read, with its speed (C6); what it left behind is demoted |
| 4 | Pages whose bytes have landed are filled and published, up to the turn's bound |
| 5 | The reader names what is wanted next, most urgent first, and reads are submitted while the table and the volume's count have room |
| 6 | A write's next op is submitted if the write rule allows |
| 7 | What changed is published: lanes, volumes, counts |

### What it is asked, and what it says

One union on one `rt.Ring`, as [the prototype plan](prototype-plan.md#the-library) has it:
`list`, `load`, `unload`, `eject`. A request is 16 bytes and carries no path. A `load`
names a deck and an entry of a listing the thread itself published: the name stays in the
thread that read it. Whether that listing is a directory's entries (what a stick and the
desktop's `serve` both give today) or a row of the database is Q2, Colin's; the lane's
machine takes a `Path` either way and nothing below the request changes with the answer.
Until then the first loads are by a directory's entry, and are said to be a stand-in (the
coordinator, 2026-11-22: "your first loads are by path, and say so").

It publishes: each lane's state; each volume's state; a listing's page
(`rt.PublishedList`); its counts, one struct in one `rt.Published`.

### A file written whole

xzii's sequence, the shared rule of core's `drive.md` (D28): a part file, synced, renamed
to a staged name, the directory synced, renamed over the file, the directory synced; and at
a mount the strays repaired. As `write.zig` had it, a machine that names the next `Op` and
takes its `Done`, on any volume; the repair is the same machine's, not a second set of
calls. The write rule stays the thread's: a volume is written only while every lane on it
holds `config.disk.write_ahead` resident ahead.

It moves with its first caller (X17). Until then the interface carries `write`, `sync`,
`rename` and `remove` because the measuring program needs them (T3): "can we write fast
enough" is answered before anything depends on it.

### The stop

The thread is asked by its frame. It submits nothing new, cancels what is in flight, takes
the results, closes its files, and asks the helper to unmount each drive, within the stop's
limit a drive (xzii: four seconds, an estimate). A helper still in the kernel at the limit
is left there and the stop is said to be unclean: the process's end takes it.

### A 9P source

What exists (zlktr-core `063595d`, the reading agent): the 9P2000 codec for all thirteen
requests, checked against plan9port's messages; CPace pairing; the server's machine, which
owns no socket and is given whole messages. No client's machine, in any project: xzii's
proof and the desktop both block on one request at a time. The desktop's `serve` answers
version, auth, attach, walk, open, read (files and directories), stat and clunk, one
connection at a time, each file read whole into memory at its open.

| What a peer needs | |
|---|---|
| From core (T0) | a client's machine, the mirror of the server's: given an op it writes a message and holds its tag; given received bytes it gives results; fids and tags in fixed tables of a stated size; a deadline's miss told to it; no socket, no clock, no allocation. Asked on 2026-11-22 and taken by core's session as its plan's step 19, proposed: one machine for the deck and the desktop; a tag past its deadline drops the session in the first build (xzii's rule, kept: no Tflush to track); the session's opening a stage that can be replaced, since pairing and keying are being rethought (core's O42); replies read into the caller's own buffer, which reverses xzii's request that a reply's bytes land in a page. It is built when Colin says the deck's 9P source is (Y1), interface first as a branch of core's `docs/spec/ninep.md`. Its writer is a session of its own (Colin, 2026-11-22, below), which this session works with: it was given these needs the same day |
| Here | `files/peer.zig`: ops to the machine, its bytes to `SEND`, `RECV`'s bytes to it. The session's life as cases of the volume's union |
| One message a page | the agreed size is never under 32 KiB (xzii's plan), so a page's bytes are one read |
| A drop | the volume leaves, its lanes are `gone`, as a pull. A session resumed is a volume come back: a lane is loaded again, as after a stick is put back |
| Not designed on | today's pairing and the seal: parked, being rethought. The seal's cost a page on the unit is unmeasured |

Two things this changes from xzii's streaming plan. The first is decided (Y2); both were
given to the session that holds the 9P client's machine:

| xzii's plan | Here | Why |
|---|---|---|
| A thread of its own, `deck-remote`, owns every socket; the disk thread asks it for a page by message | the peer a deck reads from is on the disk thread's ring | one thread fills the arena whatever the source: one table in flight, one deadline, no message a page between two threads, and no second writer of a page. The deck as a server is another matter: it is another asker of the same ops, and where it runs is decided when it is built |
| The reply's bytes are read straight into the named page | into a chunk | X6 |

The kernel's own 9P file system was considered in xzii and refused, and stays refused: a
cable pulled under a kernel mount leaves the reader in a call with the kernel's deadline,
not ours; and the seal is ours.

### Where it lives

```
src/deck/
  files/     op.zig (Op, Done, Fault, Volume, File), Flights.zig (the table in flight),
             Window.zig, drive.zig, peer.zig, slow.zig (what the helper is sent)
  codec/     wav, aiff, flac, container (the union): each a function of a window
  reader/    reservation, schedule, reader
  disk/      lane (the union and its load), volume (the union and a drive's life),
             write (a file written whole), request
  threads/   disk.zig, mount.zig: the bodies, and nothing else
src/measure/ storage.zig: the measuring program
```

Who imports whom: `files/op`, `codec/`, `reader/` and `disk/` import zlktr-core, `arena/`
and each other, never `os`. `files/drive` and `files/peer` import `os` and core's `ninep`.
`threads/` imports everything. Area `deck`; the system and machine tests add their own.

### Its numbers

`config.files` and `config.disk` in `src/deck/config.zig`, each with its source. The
residency numbers (the windows, the low mark, the reach) are xzii's first guesses and are
carried as such.

| Number | First value | From |
|---|---|---|
| Volumes | 3: two sockets and one peer | the unit's two USB-A ports; a choice |
| Ops in flight, in all; a drive; a peer | 8; 1; 1 | a stick takes one at a time (measured); a peer's is V7 |
| Pages being filled at once (the arena's `filling`) | 4 | one a volume and one whose bytes have landed; a choice |
| Tries of a read before its volume is taken for lost | 3 | a choice |
| A chunk | 64 KiB | a page of a 24-bit file at 96,000 Hz with its reach is 54 kB; under a stick's 120 kB a request |
| A window's read; reads a load | 16 KiB; 8 | a choice |
| The tick | 20 ms | xzii `observe_ms` |
| Guaranteed at a point, behind, ahead | 2 s, 4 s, 8 s | xzii, first guesses; V5 |
| The write-ahead | 6 s | xzii, from the stick's stall; V5 |
| A read's deadline, a drive; a peer | 10 s; 500 ms | over the stall measured; xzii's plan, unmeasured (V2, V7) |
| The stop's limit a drive | 4 s | xzii, an estimate |

## The seam with the arena

Agreed between the arena's session and the loader's on 2026-11-22, and written in both
plans in these words (there as "The seam with the loader"). The arena is `src/deck/arena/`;
the loader is everything that fills it: the reader, a lane's load, the containers, the disk
thread. The pool's calls are as built on the branch `arena-pool` (`0c0185f`,
`src/deck/arena/arena.zig`); `sample` and `convert` are the arena's steps B3 and B4, not
built.

| | |
|---|---|
| Who calls | every call below is the disk thread's alone. The arena calls nothing of the loader's, asks it for nothing, and never sees a file, a container, an endianness, a depth or a read |
| A page's format | 24 bits for every file (Colin, 2026-11-22: "24 bit for one format"): stereo, 3 bytes a sample little endian, 6 bytes a frame, 4,096 frames and 24,576 bytes a page. Its packing is the arena's; the loader never writes a page's bytes itself |
| Reserving | the count is the loader's, from what the track's points and the playhead's spans need; `reserve(lane, count)` only checks that it fits, and gives `reserved`, `out_of_memory` or `below_use` with nothing changed on a refusal |
| Taking a page | `take(lane, track_page, class)` gives one of: `held` (resident already, nothing to fill); `fresh`, with a ticket (the page is the lane's and is being filled); `filling` (a fill is already under way for it); `none` (asked as spare, and none is to be had); `later` (as many fills are under way as may be, or the only pages that could give way are themselves being filled: ask again after the next `publish` or `abandon`); `over_reservation` (asked as guaranteed, and the lane has all it reserved, which is a defect of the loader's count). Asked as guaranteed, a page held or being filled is guaranteed from then |
| A ticket | the page, its lane, the page of the track, and the lane's load. `release(lane)` frees at once the pages being filled for the lane, and their tickets are stale from then: `bytes` of a stale ticket is null, and `publish` or `abandon` of one changes nothing and is counted. So an unload is legal at any moment, a fill under way included, and the loader holds no rule of its own for it |
| A load's handle | `loaded(lane)`, 32 bits: the lane and which load of it. The loader gives it to the deck with the track; the deck reads by it; `release(lane)` ends it before anything is taken back, so a deck is never given a track loaded into its lane after its own |
| What that rests on | a read never lands in a page's memory. The file's bytes arrive in the loader's own buffers, and a page is written only by the disk thread, between `take` and `publish`, through the arena's fill calls. The arena's spec states the dependence |
| Which frames a page needs | the arena's, a pure function: which of the file's frames page P of this track needs, from the page's first frame, the file's rate and 44,100, the resampler's reach either side included and cut to the file's ends. For a file at 44,100 it answers the page's own 4,096 frames. The loader fetches exactly those; no arithmetic of rates exists on the loader's side. The exact place of a page's first frame is settled by the arena's session with the sinc session before the signature is fixed |
| The frames handed over | one form whatever the container: stereo frames as `[2]i32`, each sample at 24-bit scale (a 16-bit sample times 256; a 24-bit one as it is). `sample` packs them into the page; `convert` takes the same frames, makes `f32`, resamples, rounds to 24 bits and counts what clipped. The containers give 16 or 24 bits and nothing deeper: a file of any other depth is refused at its load, so nothing is rounded on the way in |
| Past the file's end | the frames a file does not have are silence, written by the loader's fill through `sample`, and the page is published: that is the file, not a fault |
| A read that fails | the page is abandoned and counted; the reader asks again, up to a count of `config`, and then the lane's volume is treated as lost. No page is ever published holding what a failed read left |
| How many fills at once | `shape.filling`, a number of `config` the loader names and the arena takes. A page being filled never gives way to another page: with F fills under way, up to F pages are out of a guaranteed take's reach until one of them finishes (`later`) |
| What the loader reads of the arena | `lookup(lane, track_page)` (resident or not), `classOf`, `held(lane)` (reserved, guaranteed, spare, pages being filled counted), `freePages()`. And one walk, built with the arena's B2: from a page of a lane's track, one way, how many pages are resident in unbroken order, bounded by a count the caller passes. It answers both of the reader's questions: the first page missing near a playhead, and how much is resident ahead for the write rule |
| The playhead and the classes | `setPlayhead(lane, track_page)` and `demote(lane, track_page)`: the loader's, from what each deck publishes |
| Sizes | a page is 4,096 frames; the reach is the sinc kernel's (16 frames either side at a step up to 1, times the step above it: 18 for 48,000 Hz, 35 for 96,000). Whoever moves one tells the other |

## The seams with a deck's thread

Agreed with the deck thread's session on 2026-11-23, and written in its plan
(`deck-thread-plan.md`, "The seams") in these words.

| | |
|---|---|
| The playhead | A deck publishes, in its report, once a block: the load it plays (`of`), where its next block starts (`at`) and the signed step the last was made at (`step`). The disk thread reads the report on its own tick and makes no call into a deck; a playhead whose `of` is not the lane's present load is not applied; the disk thread treats a report it cannot read whole as no report this tick. |
| A load | The disk thread publishes each lane's state. When a lane is `ready` the controls thread sends that deck `Command.load` with the lane's `Loaded` and the track's length in the arena's frames, both read from what the disk thread published, which also says which request the lane answers. The deck reads nothing the disk thread publishes. An unload is asked of the disk thread and sent to the deck as `unload`; in either order the deck is safe, since a released lane reads as silence. A lane whose volume left is `gone`, not unloaded: the deck plays on what is resident, and nothing is freed until an unload is asked. |

What follows for this side: a `ready` lane's published state carries its `arena.Loaded`,
its length in the arena's frames (`core.units.framesAt` of the file's frames and rate, 32
bits) and the number of the request it answers. The report is one
`rt.Published(engine.Report)` a deck; `at` becomes a page of the lane's track, the sign of
`step` the way that is read first, its size how soon a page is needed.

## How it is checked

| Kind | Shows |
|---|---|
| Pure, beside the code | every machine, by the ops it names and the results it is given, every byte made in the test: a volume's life with each event at each state; a lane's with each failure at each state, and that a refusal changes nothing; the reader's order; a header in one read and in several; a write's every call failing in turn. A backend in memory is not written: the machines are given `Done`s directly |
| System, `tests/system/` | `files/drive` and the helper on a real kernel: each op against a file the test makes; a read's result routed to who asked with eight in flight; a deadline; a cancel |
| Machine, `tests/machine/` | a stick on the emulator: plugged, checked, mounted, a file read into an arena and its frames compared, pulled while read, put back; two sticks; a stick that is not exFAT; left mounted by a killed program. The coordinator's first runnable thing: a WAV on an emulated stick read into the arena, with no engine |
| The runner's stick | new verbs on the runner's marked line (`zlktr-far: `), beside `reply`, `sent` and `touch`: a stick plugged into port 1 or 2, pulled, and its reads slowed to a rate. The runner speaks them to the emulator's monitor as xz-emu's README gives them (a throttle group, the image as a block device behind it, `usb-storage` on `usb-bus.1` at port `1.1` or `1.2`; the pull in the reverse order). The image is made by the test's build step from bytes the build makes (a partition table, one exFAT partition, the files): an image maker in `tools/`, with no host tool, since nothing on the development machine or in the roots makes exFAT. xzii's `tests/e2e/emulator/stick.py` and `lib.py:494-565` are the pattern read, not copied |
| A stick that stalls | the emulator's throttle slows a stick's reads and writes while the machine runs (`limits` of the stick's throttle group, all six keys given: `bps-write`, `iops-write` among them; xz-emu's spec, "A USB stick"). Measured by the emulator's session, 2026-11-22, on the hub's stick (QEMU `e412e597c3ca`, the lock's kernel), 1 MiB as sixteen synced writes of 64 KiB: 1.1 s unthrottled; 4.1 s at 256 KiB a second, the rate as set; 8.0 s at one write a second; and 30.1 s with a very small rate set and lifted three seconds in. So a rate applies to the requests issued after it, a request already waiting keeps the delay it was given, and a stall cannot be cut short. The guest saw slow requests only, no error or reset; a single request held past the kernel's time-out for the disk (30 s) would be reset. The runner's verb `slow RATE` is therefore used one way: the case sets the rate, then causes the write, and sizes the write so that the stall is the length it wants and well under 30 s (a 64 KiB write at 16 KiB a second is about 4 s) |
| A peer's far end | the runner as the server, on core's own server machine, serving bytes the test made: nothing of the desktop is needed to test the deck's side. A machine the runner starts (`xz-emu direct`) reaches a server listening on the runner's host's loopback, as xz-emu's README now says ("The guest reaching the host"); one started by `boot --tftp` cannot. The machine's network is moving onto the unit's own Ethernet interface, so no test names an interface or a driver. Then once against the desktop's `serve`, and two machines on the emulator's wire for a cut cable |
| The unit | the measuring program, delivered by xzii-services: every `V` above. Nothing of this plan is called proven on the unit until it has run there |

## Gaps and risks

| | |
|---|---|
| Nothing is measured over the network | every number of a peer is xzii's plan's, unmeasured: the round trip, the rate, the deadline, the seal's cost |
| The write path is unproven | host tests only in xzii; no pull during a write was ever tried on the unit or the emulator. The 6 s and the 8 s rest on one stick |
| A stick's numbers are one stick's | its raw partition, not through the file system; a fragmented file, a long one and other sticks are unmeasured |
| The helper is new | xzii made those calls in line. It is one more thread and one more ring; V8 says whether one is right |
| The ring and the unmount | X14, V9: why a ring kept a mount busy is not known, and two drives on one ring cannot use xzii's cure |
| FLAC's search as ops | xzii's is blocking code of 24 guesses; rewritten over a window it is several reads a jump. Whether a seek table is read where a file has one is open |
| A card reader | a reader with no card, and a card put in later, arrive as a `change` event, which `os/uevent` does not name today; nor does it read a device's type, so a disk is not told from a partition |
| Never tried on the unit | the second USB-A port; a stick pulled and put back behind the hub; the ports' over-current lines, which no driver reads (xz-linux's kernel spec; `stick-plan.md:86`) |
| A ring's workers and a stuck stick | a read on a stick that neither answers nor leaves holds a kernel worker for the kernel's own time-out; what that is, and whether a cancel frees it, is V2 |
| What other projects say of a stick | xzii-services' quiesce still accepts `vfat` and `hfsplus` mounts under `/run/stick/` (harmless; its documents and the kernel disagree), and unmounts without force after killing the program: so nothing of ours may hold a mount past the process's end. Told to the coordinator |
| No checker runs | xzii's roots carried `fsck.exfat` and nothing ran it; the utility root built here has no exFAT tool. A stick the kernel refuses to mount is `refused` and no more |
| The page cache's second copy | of everything read, until the kernel takes it back; buffered against direct is V1 |
| `src/os/` changes | `uevent` (the device's type, a `change`), ring helpers: `src/os/` is both programs', so each needs the whole emulator set, and the coordinator's agent is working there now |
| The listing waits on Q2 | the first loads name a directory's entry as a stand-in |
| No client machine | core's plan step 19, with a session of its own since 2026-11-22 and not started; nothing of a peer runs until it exists |

## Asked of Colin

| | Question | What is known | Proposed |
|---|---|---|---|
| Y1 | Is the 9P source built in this session, or is the interface only shaped for it | the prototype plan's Q3 gave 9P a session of its own "after the basics"; he has since named it in this session's ground (the coordinator's reading: "when doing file system stuff" has arrived) | the interface, the volume's union and the tests' far end are built for both from the first step; the client's machine is asked of core now; `files/peer` is built here once a WAV loads from a stick (T9). **Colin, 2026-11-22: "There is another session that you will work with for 9p client api in core."** So the client's machine is that session's, in core, and this one works with it. This plan's reading, not his words: the deck's 9P source is to be built, `files/peer` here against that machine, in the order of the steps |
| Y2 | One thread for a drive and a peer, with a helper for the calls that wait; or xzii's plan, a thread a kind | [the design](#the-design); it changes two rows of xzii's streaming plan | one thread and the helper. **Answered, Colin, 2026-11-22: one disk thread**, for a drive and a peer on one ring, with the helper for the calls that wait |
| Y3 | The first loads by a directory's entry, as a stand-in until the library's form is decided | Q2 is open and his | yes, said to be a stand-in; replaced behind `Path`. **Answered, Colin, 2026-11-22: yes, as a stand-in** |
| Y4 | When the measuring program may run on the unit | every `V`; it needs xzii-services to deliver it and the unit's lease | as soon as T3 is merged: the numbers decide the rest. **Answered, Colin, 2026-11-22: yes, once merged**, through xzii-services |
| Y5 | The load path: where a file at another rate or in another format becomes the arena's frames | the arena converted a page at a time from the file's frames read for it | **Answered, Colin, 2026-11-23** (through the arena's session): "the convertor using the area I don't love. We are going to need a buffer and cache for this. It's going to need to handle a number of formats which ultimately end up 44100 24bit, but the intermediary buffer can be an mp3, wav, etc." One load at a time; "I would rather a window if that's feasible. We can then expand total memory. I have a feeling our numbers will tell use we can largely stream"; "Whole track in cache for now"; formats "All four now, vendored C MP3" (WAV, AIFF, FLAC, MP3). So: a window of the file's bytes read ahead of a stage on the disk thread that makes the arena's pages from the track's start, the arena taking only its own rate's frames (built: S1) |
| Y6 | The peer: how it is found, how it is paired, what LOAD means for it, and core's K1 | `files/peer.zig` (the session's glue), merged with its caller, the peer plan's P5; the peer is done (D127) | **Answered, Colin, 2026-11-23** (through the coordinator): found by discovery on the network, the deck finding desktops on the local network itself and offering them; paired by a code the deck shows and the person types on the desktop, the resume key kept in memory only, so a power cycle pairs again; LOAD before a browser takes the first loadable file of the peer's root, like the stick; unsealed sessions allowed for now, without restriction, until the seal exists |

## Steps

Each is a branch handed to the coordinator with what ran.

| | Step | Shows it works | Needs |
|---|---|---|---|
| T0 | Asked: of core, the client's machine; of the arena's session, the seam (agreed, 2026-11-22); of the coordinator, the changes in `src/os/` and the runner; of xz-emu's session through the coordinator, whether the throttle can hold a write and whether a guest may reach a server on the runner's host (both answered, a stall's shape measured) | their answers | |
| T1 | `files/op`, `Flights`, `Window`, `files/drive`, the helper; `Thread.Spec`'s default class | pure and system tests | the coordinator's word on `src/os/` |
| T2 | The runner's stick: the image maker, plug and pull by a marked line. **Built**: the image is the exFAT tools' own formatter's empty volume behind a partition table (`zbuild/stick.zig`), and a test writes its files through the kernel on the emulator; the runner's `stick plug`, `pull`, `slow` and `clean`, and `stick fail` (the reads of the disk that hold a sector answer EIO, by a blkdebug node the runner swaps in under the stick) | a machine test: a stick plugged is seen as a block device on its slot, pulled is gone | T1 |
| T3 | The measuring program. **The loader's reading is built**: `measure load` (`src/measure/load.zig`), the deck program's own disk thread loading what LOAD names, the page cache dropped first, its memory not locked: the time to ready and to the whole track, the audio loaded a second, the memory before and after. Its first 9P readings need no socket (the 9P session's M3, agreed 2026-11-23): in one process against zlktr-core's server machine, on the disk thread's class and core, the opening's `receive` of the challenge and the client's `receive` of a read's reply carrying one page of 24,576 bytes | its readings on the emulator, for what is right; on the unit, for what it costs (Y4) | T1 |
| T4 | A volume's life: events, the check, the mount, the pull, the stop. **The pure part is built** (`src/deck/disk/volume.zig`): a socket's drive as one union, fed events and naming effects. **The helper thread is built** (`src/deck/disk/Mounter.zig`: sweep, mount, unmount with its bounded retry; the thread frame's default class; `os/uevent`'s `change`). **The disk thread is built** (`src/deck/threads/Disk.zig`), started and stopped by the program: the kernel's events on its own socket and said again at its start, the first sector read through `files`, the helper asked, each socket's state published; machine cases with one stick, one already in, and two | pure tests; machine tests with one stick and two | T2 |
| T5 | `codec/`: WAV and AIFF over a window; the points and the grid through core's readers. **WAV and AIFF are built** (`src/deck/codec/`: one choice by a file's first bytes, one form of frames); the points and the grid are not | pure tests | T1 |
| T6 | `reader/`: what a track reserves, the order, the reader, against the arena. **Not built as designed**: the loader of T7 reserves the whole track and makes it from its start, through the load window (Y5), which is what one WAV loaded and played needs; the windows at a track's points and the write rule wait for a track that has points | pure tests | the arena's pool (built, on `arena-pool`) and the walk of its B2 |
| T7 | A lane's life and the thread: a WAV on a stick into the arena. **Built** (`src/deck/disk/Loader.zig`, in the disk thread; the program maps the arena; the helper's `first`; the overview and the detail rows made in the same pass; since Y5, the file read through the load window and the track made whole from its start, one load at a time; a failed read asked again; every op's deadline enforced; played by a deck's thread on the emulator, `tests/machine/drive/play_test.zig`): what is built, and how it differs from A lane's life above, is in the spec (`docs/components/deck/spec/files.md`, The loader) | the machine test with no engine | T4, T5, T6; the arena's `sample` (B3) |
| T8 | FLAC; a file at another rate. **A WAV at 48,000 Hz is loaded and converted** (the load's machine case); **FLAC and MP3 are built** (`src/deck/codec/flac.zig`; `src/deck/codec/mp3.zig` over the vendored minimp3; each decoded through the load window, the reference encoders' output checked by `codec-encoded`) | pure tests; the machine test with each | T7; the arena's B4 |
| T9 | A peer: `files/peer`, the session's life, the runner as the server. **Built**, as the [peer plan](peer-plan.md)'s P5 (a peer volume in `Files`, the disk thread connecting, LOAD from a peer; a late request flushed, core's C8), shown on the unit and done by D127 | pure tests; a machine test | T7; core's client machine; Y1 |
| T10 | A file written whole and its repair. **Built** (`src/deck/disk/whole.zig`: `Write` by core's rule, `Read` with the repair first), its caller the settings kept on a drive (`disk/preferences.zig`, OQ3): written 5 s after a change and at the stop, read back at a drive's coming. The pull at each call is shown by pure tests and a staged file left by a pull is repaired on the emulator; V6 on the unit is not read | pure tests; the pull at each call (V6) | its first caller |
| T11 | The listing's page; the waveform table as pages are published. **The waveform's overview and the detail rows around the playhead are built** (`src/deck/waveform/`, the shapes agreed with the screen's session). A peer's listing is built as the file navigator (`disk/browser.zig`, [files.md](../spec/files.md#the-file-navigator)); a stick's is not | pure and machine tests | Q2; T7 |

T1, T2 and T3 need nothing but the coordinator's word; T5 can run beside them. T6 waits on
the arena.

## Suggestions

| | |
|---|---|
| Measure before the windows are argued | every residency number here is a guess of xzii's from one stick. T3 is small and comes third so that the reader is written against readings |
| A drive that stalls is told apart from one that is slow | counts a volume: the longest op, ops late, reads behind a write. They are what the 8 s is tuned from on a DJ's own sticks |
| The stall belongs to writes | reads alone never stalled. If V5 shows a small synced write costs seconds of reads on most sticks, writes during a set are batched to moments nothing on that stick plays, not paced by a window |
| A track that fits is read whole, early | a stick gives a six-minute track in 5 s; once it is whole the stick can stall or leave without a sound lost until the track ends. The order of reading already does it; say so on the screen (a track "safe to pull") |
| A file's version is kept with a lane | so that a file changed under a load (a peer's, or a stick written by a push) is seen and not played as a mix of two |
| One helper, not a pool | until V8 says otherwise |
