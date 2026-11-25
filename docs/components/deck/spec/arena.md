# deck: the audio arena

## Purpose

The deck's cache of audio: one pool of pages shared by every lane of both decks. The disk
thread fills it; each deck thread reads it without waiting. This file specifies what is
built, under `src/deck/arena/`: the pool, a page's life in it and a deck's read of one page
(`arena.zig`); the format of a page (`sample.zig`); a deck's read of a run of frames
(`read.zig`); and how a page is made from a file's frames, converted where the file's rate
is not the arena's (`convert.zig`). Nothing in the program calls it yet: the loader and the
thread that fill the arena are stream C's other half
([the plan](../notes/cache-plan.md), the seam with the loader).

## Interfaces

### Terms

| Term | Is |
|---|---|
| Lane | one stream of audio a deck plays: an index below the arena's count of lanes |
| Page | a fixed number of bytes of one lane's track; a page of the arena is named by its place in it |
| Guaranteed | a page a lane must hold. A lane reserves a count of them; the reservations never add up to more than the arena |
| Spare | a page held because there is room: the first given up |
| Share | the arena's pages over its lanes |
| Shape | the arena's sizes, a compile-time parameter: pages, bytes a page, lanes, the longest track in pages, the most pages being filled at once. Its tests make an arena of sixteen pages |
| A load | `Loaded`, 32 bits: a lane, and how many times it had been unloaded when its track was loaded. What the disk thread gives a deck with a track, and what the deck reads by: once the lane is unloaded no read by it is given anything, whatever the lane holds next. The count is 24 bits and wraps: a handle kept across 16.7 million unloads of its one lane would name a present load again. Nothing keeps a handle past its track |
| Ticket | a page being filled, as the disk thread holds it from `take` to `publish` or `abandon`: the page, the lane and the page of its track, and which load of that lane. Unloading a lane makes every ticket for it stale |

### The disk thread's calls

The one writer's. None may be made from another thread.

| Call | Does |
|---|---|
| `init(memory)` | makes the arena in place over the pages' memory, every page free. The arena and its tables are one value, placed once by the program and not moved; it allocates nothing |
| `reserve(lane, count)` | the lane's guaranteed pages, in place of what it had reserved. `out_of_memory` when the reservations would be more than the arena, `below_use` when fewer than the lane already has; nothing changes then |
| `take(lane, track_page, class)` | a page for that page of the lane's track: `fresh` (a ticket for a page to fill), `held` (resident already), `filling` (being filled already), `none` (spare, and none to be had), `later` (as many are being filled as may be, or the only pages that could give way are being filled), `over_reservation` (guaranteed, and the lane has all it reserved). Asked as guaranteed, a page held or being filled is guaranteed from then |
| `bytes(ticket)` | the memory of a page being filled; null when the ticket is stale |
| `publish(ticket)` | the page is finished: resident, and readable. `stale`, with nothing changed, when its lane was unloaded since |
| `abandon(ticket)` | the page is not going to be filled: free again. `stale` likewise |
| `demote(lane, track_page)` | a guaranteed page becomes spare |
| `setPlayhead(lane, track_page)` | where the lane is playing: its spare furthest from there goes first |
| `release(lane)` | the lane's track is unloaded: its load is over from that moment; every page it held is free, those being filled for it too, whose tickets are stale; its reservation is gone |
| `loaded(lane)` | the lane's present load: the handle given to a deck with the track loaded there. The disk thread's like the rest, so it is never taken while a `release` of the lane is under way: between the load's end and the pages' taking back it would name the new load while the old track's pages could still be read |
| `lookup`, `classOf`, `held`, `freePages` | what the tables say |
| `residentFrom(lane, track_page, way, most)` | how many pages of the lane's track are resident in unbroken order from that page, it counted, forwards or backwards, up to `most`: where the first missing page is, and how much is resident beyond a playhead |

### A deck thread's read

Safe from any number of threads at once. Never waits and takes no lock.

| Call | Does |
|---|---|
| `begin(lane, track_page)` | begins a read of that page of the lane's track: the lane's entry, then the page's generation. Null when the lane holds none or the page is not readable |
| `beginOn(page)` | the second of those alone, on a page an entry named |
| `contents(reading)` | the page's memory, to copy from, as volatile bytes: it may change beneath the reader, and every load of it is made once, where it is written. What is copied is only known to be the page's contents when `end` says so |
| `end(lane, track_page, reading)` | the entry again, then the generation: true when what was copied since `begin` is the finished contents of that page of the lane's track |
| `isLoaded(load)` | whether a load is still its lane's present one |

### The format of a page

`sample.zig`. 24 bits for every file (Colin, 2026-11-22: "24 bit for one format").

| | |
|---|---|
| A frame | two samples, left then right; a sample is three bytes, low byte first, a signed whole number with full scale at 2^23. 6 bytes a frame |
| `store(page, frames)` | fills a page with frames handed over as `[2]i32`, each sample within 24 bits (a 16-bit file's sample times 256, a 24-bit file's as it is), and silence after them |
| `put(page, first, frames)` | the same frames at a place in a page, the rest of it left as it is |
| `load(out, page, first)` | frames of a page from its frame `first`, as `f32`: a sample over 2^23, exact. The page is read as volatile bytes, each loaded once |

### A run of frames

`read.zig`: what a deck reads.

| Call | Does |
|---|---|
| `run(A, arena, load, first, out)` | fills `out` with the frames of a loaded track from frame `first`, as `f32`, across however many pages they lie in. Returns how many were not resident: those are silence in `out`. All of them when the load is over |
| `pageFrames(A)` | the frames a page of arena `A` holds: a power of two |
| `pagesOf(A, frames)` | the most pages a run of that many frames lies in |

### A page from a file

`convert.zig`: the loader's two calls on the way from a file to a page, and all the
arithmetic of rates there is.

| Call | Does |
|---|---|
| `takes(file_rate)` | whether a file at that rate is one the arena takes: the rates of `config.arena.file_rates`. Any other is refused at its load |
| `needs(A, track_page, file_rate, file_frames)` | which of the file's frames that page of its track needs, in the file's own frames: for a file at the arena's rate the page's own; for another the frames under the page and the kernel's reach either side. Cut to the file; a page past its end needs none |
| `make(A, page, source, track_page, file_rate, file_frames)` | the page made in `page` from `source`, which is exactly the frames `needs` named. Returns how many samples a conversion made beyond full scale and held to it |

### The deck's arena

`arena/root.zig`, `Deck`: the arena the program places, made from `config.arena` and
`config.deck`.

| Number | Value | From |
|---|---|---|
| Memory | 512 MiB | `config.arena.bytes`: xzii's, half the unit's 1 GB. A first value |
| A page | 4,096 frames, 24,576 bytes, 93 ms | `config.arena.page_frames`, and the frame's 6 bytes |
| Pages | 21,845 | the memory over a page |
| Lanes | 2 | `board.decks` times `config.deck.stems`, which is 1 |
| The longest track | an hour: 38,760 pages | `config.arena.max_track_frames` |
| Pages being filled at once | 4 | `config.arena.filling`, the loader's first value |
| Its rate | 44,100 Hz | `config.arena.rate`: what the links to the mixer carry |
| The files it takes | 44,100, 48,000, 88,200 and 96,000 Hz | `config.arena.file_rates`: a proposal (the sinc plan's C1) |
| A lane's share | 10,922 pages: about 17 minutes | |
| Its tables | under half a megabyte | asserted |

## Behaviour

### A page's life

Every page of the arena is in one of three states. The test named in each row is in
`src/deck/arena/arena.zig`.

| State | The page | A reader is given | Leaves by | Shown by |
|---|---|---|---|---|
| Free | nobody's, on the free stack | nothing | `take` | "a new arena: every page free and unreadable ..." |
| Being filled | a lane's and counted against it; the lane's table does not name it. Several may be, up to the shape's count, for one lane or more, finishing in any order. It never gives way to another page | nothing | `publish`; or `abandon`, and it is free; or its lane is unloaded, and it is free and its ticket stale | "a page being filled is the lane's and counted ..."; "a page handed back unfilled is free again ..."; "several pages are filled at once ..."; "a fill that comes back after its lane was unloaded is stale ..." |
| Resident | named by its lane's table | its contents, as often as it asks | given up for another page, when it is spare; or `release` of its lane. Either way not readable from that moment | "a guaranteed page is always had ..."; "unloading a lane frees everything it held ..." |

The whole of it in order, one page through every state and two tracks, is "the life of a
page: free, being filled, resident, spare, given up to another track, that track unloaded,
free and taken again". At no point in it can one track's reader be given another track's
contents.

Between the two classes a resident page moves by `take` (to guaranteed, within the lane's
reservation) and `demote` (to spare). Its contents and its generation do not change, so a
read under way ends good.

### Which page is given up

| Rule | |
|---|---|
| A guaranteed page is always had | while the lane has reservation left: from a free page, or from somebody's spare. The reservations are no more than the arena, so with no page free one at least is spare. At once, unless that spare page is itself being filled: then `later`, until it is published or handed back |
| A guaranteed page is never given up | |
| From which lane | the one holding the most beyond its share, among those with a resident spare page |
| Which of its pages | the spare page furthest from its playhead; of two as far, the earlier in the track |
| Spare for a lane | is had from a free page, or from a lane that would still hold more beyond its share than the asker after giving one: lanes settle at even shares and do not trade pages back and forth |

### Making a page

| File | The page is |
|---|---|
| At the arena's rate | the file's frames for it, stored as they are, and silence past the file's end. No filter runs: it is the conversion made cheaply, and a test holds the two to the same page |
| At another rate | made with the sinc engine's `resample` at a step of the file's rate over the arena's, null loop, the file's length as the track's: 128 frames at a time, each block from its own place. The file's frames become `f32`, are resampled, and are stored as the nearest of 24 bits, held to full scale and counted where they were beyond it |

| Rule | |
|---|---|
| Where a block starts | at arena frame `n` times the file's rate over the arena's, in the file's frames, exact to 2^-32 of a frame: worked by whole-number division from `n` itself, never from the block or the page before. So a page is made alone, pages in any order are the same pages, they meet exactly at their edges, and nothing drifts along a track |
| What a page reads | exactly the frames `needs` names: the lowest any of its blocks reads to the highest, by the resampler's own `spans` |
| Past the file's end | the resampler reads silence where the file has no frames, so a page there is silence without a case of its own |
| The rates taken | each within what the kernel narrows for (asserted), so nothing above the arena's band folds as a file is converted |

### A run

For each page the run lies in, in order: one read of that page (below), the frames made
`f32` as they are copied into the caller's `out`. A page that is not there, is being
filled, or changes hands under the copy is silence for the whole of its part of the run,
and that part is counted. One pass over the pages' bytes; no window is kept and nothing is
copied twice (zlktr-core's review, R24). Where it ends: one lane's frames. Which lanes a
deck sums, the spans a block asks for and the resampler are the deck's.

| Rule | |
|---|---|
| Which track | a deck reads by the load it was given. The lane's load is looked at before the pages and again after the last page's read has ended. An unload begins by ending the load, before anything is taken back; so a load still present at the end means nothing of the lane was taken back under the run, and every page read was that track's. A load that is over, at either look, makes the whole run silence, every frame counted. A deck is never given frames of a track loaded into its lane after its own, and no order of messages between threads is relied on for it |
| Past the longest track | a frame whose page is beyond the lane's table is not resident: silence, counted. The run is bounded there in every build, not by an assertion |

### What a deck thread does with it

Agreed with the deck thread's session, 2026-11-23, and in its plan
([deck-thread-plan.md](../notes/deck-thread-plan.md), the seams) in its own words.

| A deck | |
|---|---|
| Only reads, and only through `read.run` | which the deck's block calls. Every other call of the arena is the disk thread's alone, its queries included: a deck never asks what is resident, it finds out by what a run returns as not resident |
| Reads by the `Loaded` it was sent with the track | and never makes one. After the lane is unloaded a run by that handle is silence, every frame counted |
| Makes one attempt a block | a page that misses is silence for its part of the run; the deck counts it and goes on. It does not retry or wait inside a block |
| Is handed the arena as `*Arena` | a read ends with a read-modify-write on a page's generation. `run` is safe from both deck threads at once |
| Holds nothing of the arena across blocks | no page, no slice of `contents`, no generation: everything it needs it reads again each block |
| Finds the arena in place | the arena's value and its pages are placed, made and locked by the runtime before any deck thread starts, and never moved: nothing a deck touches of it can fault. A block's spans are on the deck thread's own stack, 18 KiB at the greatest step |
| Publishes its playhead, and is never asked for it | the arena asks nothing of its form: `setPlayhead` and `demote` are the loader's calls, made from what a deck publishes once a block (the load it plays, where its next block starts, its signed step) and the disk thread reads on its own period. A playhead of a load that is not the lane's present one is not applied |

### The read

The order is zlktr-core's, `docs/spec/realtime.md`, "A table that names what a generation
guards", and the fences are its `rt.Generation`: none is written here.

| Side | In order |
|---|---|
| The writer, publishing | the page is closed since it was taken; it is written; it is opened; then the lane's entry is set to it |
| The writer, taking a page back | the lane's entry is cleared; then the page is closed |
| A reader | the lane's entry; `begin` on the page's generation; the copy; the entry again; `end` on the generation |

A read is one attempt. It is good only when the generation did not move across the copy
and the entry named the same page at its second look, which is taken inside that interval:
before the end, never after it. It is the argument of core's `endNamed`, so it cannot be
written after.

Why that is enough. The writer sets a lane's entry to a page only after opening the page
with that entry's contents, and clears the entry before closing the page. So the entry
naming the page at a moment says the page's last opening before that moment was for this
entry. The generation unchanged from `begin` to `end` says there was no opening or closing
between them. The second look lies between them: so the opening it speaks of is the one
the reader began on, and what was copied is this entry's contents, unchanged.

Why the look must be before the end (found by an independent review, 2026-11-22, in the
arena as first built and in core's rule as first written). Looked at after the end, the
entry can name the page again when the copy was another track's: the page was given to
another track before the reader began on its generation, and came back to the reader's own
entry after the generation's end and before the look. Both checks pass. Each check still
catches what the other cannot:

| The writer comes in | Caught by |
|---|---|
| The page is given up or its lane unloaded during the read | either |
| The page leaves the lane and comes back to the same page of its track with new contents, all during the read: the entry is as it was | the generation |
| The page is another track's, finished, by the time the reader begins on its generation, and still is at the second look | the entry |
| The same, and the page is back in the reader's own entry before the second look | the generation: it moved when the page came back |

## Limits and budgets

| Work | Bound |
|---|---|
| A run of `n` frames | `pagesOf` pages at most: two for a run no longer than a page, so two for each of a block's spans at the greatest step (1,144 frames; asserted). A read of each, `n` frames made `f32`, each sample three single loads, and the lane's load looked at twice |
| A read of one page | one entry loaded twice, both with acquire; one generation read and one read-modify-write; and the caller's copy. The read-modify-write writes the generation's cache line without changing it |
| `take`, `publish`, `abandon`, `demote`, `reserve` | a constant amount (the fills under way and the lanes are each looked through, both small counts of the shape), but for what follows |
| Giving up a page | each lane's counts looked at once; then the chosen lane's table walked inwards from the ends of its spare pages to the first spare page each way. The bounds stay where the walk left them, so in steady play it is one or two entries a page; at worst the pages of that lane's track |
| `release` | the lane's table between the first and the last page it has held, once each |
| What is never looked at | any other lane's table: there is no table of pages (zlktr-core's review, R27). `walked` counts the entries the walks look at; it and `stale` wrap at 2^32 |

| Rule | How it is met |
|---|---|
| No allocation | the tables are inside the arena's value and the pages' memory is handed in |
| No waiting | no lock and no system call anywhere in it |
| 32 bits | every count the arena keeps is 32 bits, and every atomic (zlktr-core's O33 and `rt`); a sum made in passing on the disk thread, of reservations or of what a lane holds beyond its share, is wider |

The tables, for a shape of `P` pages, `L` lanes and a longest track of `T` pages: a lane's
table `4T` bytes, its classes `T/8`, and `8P` for the generations and the free stack.

## How it is checked

Pure tests beside the code, in the `deck` test binary, and one system test
(`tests/system/deck/arena_test.zig`) in `deck-system`; both run in the container by
`zig build test` and, built for the deck, on the emulator's machine by
`zig build test-deck -Dtest-area=deck`. Every byte a test reads is written by the test.

| Checks | Tests |
|---|---|
| The pool | reservations that fit and do not; guaranteed up to the reservation; spare into what is free; a guaranteed page always had; which spare page goes, on either side of the playhead and at a tie; guaranteed never given up; spare shared until even; a page moving between classes under a read; a page already held said to be held |
| Fills | a page being filled counted and unreadable; one handed back; several at once and then `later`; a guaranteed page waiting for the one spare page that is being filled; a lane unloaded with fills under way; a fill that comes back stale, into the same page of the arena and the same page of the lane's next track, reaching nothing; a spare page that was being filled while another gave way, published and giving way in its turn; the furthest spare page going first though it was being filled at the last give-up; a guaranteed page demoted while being filled |
| A page's life | the three states above; the life of one page through all of them |
| The read against the writer | "a read that a writer overtakes ends as a miss, wherever the writer comes in": six places the writer can come in between a read's steps. "a page given to another track and back during one read is a miss, wherever its return falls; a look at the entry after the end would pass it": the review's five steps, with the wrong order shown by its steps to pass both checks on another lane's audio. With the generation's check taken out of the first it fails at the page that came back to its own slot; with the entry's taken out, at the page that was another track's (both tried, 2026-11-22) |
| The cost of the walks | "giving up a page and unloading a lane look only at that lane's own table": three entries a page given up in forward play, and the lane's own span at an unload |
| The bookkeeping, at length | 20,000 loads, fills left under way and finished later or stale, demotions, hand-backs, reservations and unloads at random, the arena's counts held after every one against a full count of its tables: each lane's pages by class, no page held twice, every page somebody's or free, a free page and one being filled unreadable and a resident one readable, every stale ticket counted |
| Two threads | one thread gives pages new contents as fast as it can while another reads: every read it is given whole is the page it asked for |
| The page's format | a sample's bytes and their order; full scale; a 16-bit file's sample at the same part of full scale; every 24-bit value back as it was; silence after the frames given; frames from any place in a page |
| A run | inside one page; across an edge; a page not resident as silence and counted with its neighbours read; a page being filled; each lane its own track; a track unloaded and its pages another's; a deck reading by a load that is over, with another track's pages at the same places; a run past the longest track and at the top of 32 bits of frames; a long run |
| The walk of residency | unbroken order each way, the count asked, a gap, a page being filled, the ends of the longest track |
| The deck's arena | its numbers above |
| A page from a file | the rates taken; what a page needs at the arena's rate and at 48,000 and 96,000 Hz, worked by hand; a stored page as the file's frames with silence past its end; storing as the conversion made cheaply; a 1 kHz tone at 48,000 Hz as a 1 kHz tone at its level across four pages made in another order, within 0.0001 of full scale; a page the same whenever it is made and a block at its exact place; overshoot held and counted; no page asking for a frame the file lacks |
| A track's life | `life.zig`, "the life of a track: loaded, converted and placed in the arena, rendered for playback, unloaded, and its pages given to another": a 48,000 Hz file reserved, converted page by page out of order, read by a deck's run and put through `resample` at a speed of 1, at 1.5 and backwards, each held to the tone it should be; unloaded, every page free and the deck given silence; and the same pages given to a second track, whose deck reads its own audio and nothing of the first's. With a page's place worked from a rate one hertz out it fails (tried, 2026-11-22) |

### Checked independently

The pool and the read were reviewed on 2026-11-22 by a reader given the code, this spec and
core's `rt.Generation`, and not the reasoning behind them, who wrote its own model checks
and stresses, twice: of the arena as first built, and of it as fixed.

What the first pass found, each fixed with its reproduction a test here: the read's second
look placed after the end (a page reused twice within one read passed as good; in its
model, 10 violations in 4,551,459 schedules at one depth and 450 in 62,196,797 at the
next); the spare bounds walked past a page being filled; and two counters that would trap
at 2^32.

What the second pass ran on the fixed arena (2026-11-23), the reader's steps taken from the
code as written:

| Check | Result |
|---|---|
| A read's five steps among the writer's: one page at depth 4, two pages at depth 4, one page at depth 5 | 6,844,118, 56,753,617 and 99,132,473 schedules: no violation. As a control, the old order on the same arena: 20 |
| A run's steps against unloads and reloads of its lane | 2,606,549, 17,106,989 and 55,794,083 schedules: no violation. As a control, without the second look at the load: 114 |
| Every call at random on two threads | 40.2 and 40.4 million good reads: none torn, another lane's or another track's. It aborted on the arena as first built |
| A reader paused between its steps | none another lane's in 102,400 good reads, where the arena as first built gave 73,832 |
| Runs by a load's handle against random unloads and reloads, on two sizes of arena | 20 million runs each: no wrong frame, none of another load, none miscounted |
| The counts and the bounds held to the tables after every call, on one thread, three shapes | 3 million steps each: passes; fails on the arena as first built |
| The read's generated code for the deck | three single loads a sample, all before the end's barrier |

Not checked by anyone: what the unit's processor reorders (nothing has run there, and
neither a host nor the emulator reorders as it does); a generation wrapping after 2^31
fills of one page; the two-page model at its deeper depth; what a read costs when decks
and the disk thread meet on one cache line. The second pass did not cover `convert.zig`,
`life.zig` or the deck's arena at its sizes.

What the two-thread test cannot show is that the fences are needed: neither the host nor
the emulator's machine reorders stores and loads as the unit's processor does. That rests
on the order above and on the unit.

### On the unit

Read on 2026-11-23 by the measuring program (`measure 20000`, run by xzii-services) on the
unit, on image `zlktr-utility-7bc21632125d` built from zlktr-xz `a55ce7d`: on the audio core
at a deck thread's class, memory locked, the deck program stopped, each reading over 20,000
blocks. Its arena is the program's own of 512 pages at the deck's page size, not the
deck's 512 MiB, and no disk thread writes beside it. The record is xzii-services'
`.tmp/measure-20000-20261123.log`.

| Reading | Mean | Worst | So |
|---|---|---|---|
| A page of 4,096 frames converted from 48,000 Hz | 5,695 us | 5,788 us | 61 ms of converting for a second of audio: about 6% of a core for a file played at its speed, a six-minute track converted whole in about 22 s. No sample was held to full scale |
| A deck's block, one stem, at exactly its own speed: a run of 128 frames read and copied | 38.1 us | 80.3 us | of the block's 2,902 us |
| The same with eight stems: eight runs | 91.6 us | 130.0 us | about 7.6 us a run beyond the first, the read and its conversion to `f32` with the sum. No frame was missing in any reading |
| A block at the greatest step, eight stems: eight runs of up to 1,144 frames and the resampler | 984.8 us | 1,080.0 us | a third of the block at the worst there is |

The page was read again on 2026-11-24 by the coordinator, with `measure 20000` on the unit:
the program from zlktr-xz main `13a48c3`, which works a page's plan once (`convert.needs`
from its first and last blocks), on kernel `bd03c76e`, the deck program stopped, run in its
cgroup. One reading; the record is `../xz-vault/sittings/20261124-loader-ar5-ar6/measure-20000-13a48c3.log`.
The 2026-11-23 row above is the earlier record. In the same sitting a block at the greatest
step with eight stems read 985.1 us mean and 1,071.0 us worst.

| Reading | Mean | Worst | So |
|---|---|---|---|
| A page of 4,096 frames converted from 48,000 Hz: its plan and its 32 blocks | 5,399 us | 5,473 us | 58 ms of converting for a second of audio. No sample was held to full scale |

## Decisions

| Decision | Because |
|---|---|
| A page being filled is not in its lane's table | the writer's order is core's: a reader that finds an entry finds finished contents |
| The lane's account of its spare pages holds resident ones only | a spare page being filled joins it when it is published. The bounds first took a page in as it was taken, and a walk then moved past it while it was being filled: once published it lay outside them, and the next walk ran off the lane's table (found by the independent review) |
| The arena tells one load of a lane from the next, and the read checks it | otherwise a deck reading across an unload and a reload of its lane is given the new track's pages as good, unless three threads keep an order nothing in a type holds. With the load in the handle a wrong sample is not possible, and a load's handle is what a deck is sent anyway (zlktr-core's review, R22) |
| A page's bytes are read as volatile | they may be written while they are read. Zig states no memory model; under LLVM a racing plain load is an undefined value and may be moved past an atomic on another address. Volatile makes each load happen once, where it is written, as core's `Published` copies. Today's generated code for the deck was sound either way (the review compared them: every byte loaded once, before the end's barrier); the type now holds it |
| Several pages may be being filled, and one being filled never gives way | the loader has several reads under way at once. A page with a read under way is not a candidate to give up, so `take` may answer `later`; it does so only until a fill finishes |
| A ticket names the load of its lane, and a stale one changes nothing | a lane may be unloaded while a read for it is still with the kernel. The page is free at once and may be another fill's by the time the read comes back: the ticket is how the arena tells, and the count `stale` says how often |
| A stale ticket is safe only because a read never lands in a page's memory | the file's bytes arrive in the loader's own buffers, and a page is written only by the disk thread, between `take` and `publish`, through the arena's calls. Were a read to land in a page directly, one that came back after its lane was unloaded would write into a page that is free or another fill's. The loader's plan holds that rule ([the seam](../notes/cache-plan.md#the-seam-with-the-loader)) |
| No table of pages | which lane holds a page is only ever asked of a lane's own table, which already says it; the 262 KiB table xzii scanned for every page given up is not needed |
| The class is the disk thread's alone, a bit a page of the track | a deck's read does not depend on it, so changing it cannot fail a read |
| A page that leaves a lane is closed at once, though the entry's check alone would catch its reader | a free page is then never readable, which the tests can hold the arena to |
| The arena's sizes are a compile-time shape | its tests make one of sixteen pages; the program's is made from `config` |
| `take` answers with a union the caller switches on in full | the caller fills only what is fresh; xzii's returned the same thing for a page already held. Asked as spare, it answers `none` both when nobody has a page to give and when the only pages that could give way are being filled: either way the reader asks again later |

## Gaps

| Gap | |
|---|---|
| Nothing calls it: there is no reader, no disk thread and no deck here yet | the plan; stream C's later pieces; the sinc plan's part B |
| What a conversion costs on the disk thread's own core and class, beside a playing deck | the kernel's cost alone is read ([On the unit](#on-the-unit)); where the disk thread runs it, sharing its core, is not |
| Which rates load is a proposal | the sinc plan's C1, the owner's |
| The program's arena has no memory: its type and its numbers exist | the runtime reserves and locks it |
| What a run costs apart from the block it is part of | the block's readings hold it ([On the unit](#on-the-unit)); a run's share is not read alone |
| What a read's read-modify-write costs with two decks reading and the disk thread writing | to measure on the unit (zlktr-core's review, R29): the readings so far had no disk thread writing beside them |
