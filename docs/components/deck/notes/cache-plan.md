# The audio arena (the caching engine): what it is rebuilt as, and the order of work

Working notes of the first pieces of stream C, by the session Colin gave them to on
2026-11-22. A proposal: nothing in it is built, and nothing in it is decided unless it says
who decided it. What is built is specified in `docs/components/deck/spec/arena.md`, which is
written with the code.

Colin, 2026-11-22: "do we have the caching engine ported over and 32u instead of 64? Have
we fixed the width and double read issues. Let's make sure this is rebuilt with an attention
to detail, and we build comprehensive tests, that also document it's behavior and the
lifetime of items in the cache from track load, converted and placed in the cache, rendered
for play back, and unloaded by the deck, freed to be allocated again."

Its ids are its own: `W` what was found, `B` a step, `A` a question asked of Colin. `R` is
zlktr-core's review, `C` and `S` the [sinc plan](sinc-plan.md)'s, `P` and `Q` the
[prototype plan](prototype-plan.md)'s.

## The answers, as things stand

| He asked | Answer |
|---|---|
| Is the caching engine ported | It was not: nothing of xzii's `deck/stream/` was in this repository. Its first piece is built since: the pool, a page's life and a deck's read of a page ([spec](../spec/arena.md); B1) |
| Frames as 32 bits, not 64 | Decided (zlktr-core's O33; R30), and done where code exists: the sinc engine's position holds a frame in 32 bits. The arena does not exist, so it is done there as it is built: every count of frames and of pages in it is 32 bits, and a track too long for that is refused at the load (B1) |
| The width and the double read | Every fault those words could mean is done in what is built: frames and pages as 32 bits (W8) and the read through core's fences where a torn copy could pass (W1), in the pool; a page's one format, 24 bits (W7); the read in one pass with no window (W6). Which two he means is still asked (A1), so that the tests name them |

## What this covers, and where it stops

| | |
|---|---|
| In | The arena: the pool of pages and its bookkeeping. What a deck reads of it. How a page is filled from a file's frames, converted where the file's rate is not 44,100 Hz. A page's whole life, as tests |
| Not in, stream C's later pieces | The decoders' headers, what a track reserves, the order of reading, the reader on its ring, the disk's machine and thread, the stick, the waveform table |
| Not in, the sinc session's with Colin | Which lanes a deck sums and at what level, the spans a block asks for, the call of `resample` in a deck's block, the deck's report. The seam is one call: the arena gives a run of one lane's frames as `f32` and says how many of them were not resident. Everything after that call is the engine's |
| Not in, the runtime's | When the arena's memory is reserved and locked, and when it is let go. The arena is handed its memory and its tables and takes none itself (the coordinator, 2026-11-22) |

## What was read

xzii at `bfd982e7`, by reading; nothing of it was built or run: `deck/stream/arena.zig`
(whole), `pcm.zig`, `reservation.zig`, the parts of `reader.zig` that call the arena,
`engine/deck.zig`, `config.zig`'s `stream`, and `docs/components/deck/spec/storage.md`
(the arena, Limits and budgets, Decisions, Gaps). zlktr-core's `src/rt/published.zig` and
`docs/spec/realtime.md`. This repository's `src/deck/sinc/` as merged.

## What was found in xzii's arena

| | Finding | Evidence | In the rebuild |
|---|---|---|---|
| W1 | The deck's read of a page rechecks by a plain load. It copies the bytes and then loads the page's count and the table's entry with `load(.acquire)`, which orders nothing before it: on the deck's processor the copy's reads may complete after the check, and a torn copy passes as a page's finished contents. This is R1's fault, in a fourth place the review did not list | `arena.zig:194-203` (`fetch`) | the read is made of zlktr-core's fences and no recheck is written here (B0, B2) |
| W2 | A page that leaves a lane keeps an even count. What stops a reader taking another track's page for its own is only its second look at the table's entry, and nothing states that both looks are needed or why | `arena.zig:219-229` (`release`), `:277-287` (`evict`) | a page that leaves a lane is made unreadable as it leaves, so an even count means exactly one thing: mapped by one entry, holding that entry's finished contents. Both looks stay, with the proof written and each interleaving a test ([the read](#the-read)) |
| W3 | Giving up a page and unloading a track both scan every page of the arena: 21,845 entries of 12 bytes, 262 KiB, on the core the audio core shares its second-level cache with. Giving up a page happens once for every page read while the arena is full | `arena.zig:219,277`; R27 | no table of pages at all: a lane's own table says what it holds, walked from its ends; an unload walks that lane's table and nothing else (B1) |
| W4 | The page table's entry is 12 bytes with a sentinel for "nobody's" | `arena.zig:62-66` | gone with the table. A lane's entry is one 32-bit word with a bit for present; a page's class is a bit in a table the disk thread alone reads (R27) |
| W5 | The arena allocates its largest table itself, after start, and holds 437 KiB of the others inside its own value | `arena.zig:100-108`; `storage.md`, Limits | it is handed its memory and its tables, placed once by the program |
| W6 | The read is two passes and too wide. `fetch` copies bytes into the lane's window, the lane then reads the window again to make floats, and the window is refilled every block with up to 256 frames where 129 are used (R24) | `arena.zig:194`; xzii `engine/lane.zig:156,227-246` | one call makes a run of frames as `f32` straight from the page, sized by the caller to what the block reads (C4) |
| W7 | A page's frames depend on the file. A page is 24,576 bytes of the file's own samples, 16 or 24 bits: 6,144 frames or 4,096. So every place a frame becomes a page divides by a number of the lane's, the longest track's table is sized for the deeper format, and the read switches on the depth for every frame | `pcm.zig`; `engine/deck.zig:13-19`; R24 | decided (A2): 24 bits for every file. A page is 4,096 frames whatever the file, a frame's page is a shift, and the read has one format |
| W8 | Frames are 64 bits throughout the bookkeeping | `reservation.zig:17-22,64`; `reader.zig:109` | 32 bits (O33); the file's own byte offsets stay 64, and are the decoders' |
| W9 | `take` returns the same thing for a page the lane already holds and for one newly had. The caller is told to fill and publish what it is given; publishing a page that was already finished trips an assertion | `arena.zig:149-176,184-187` | the result is a union: already held, newly had, or none to be had |
| W10 | A page taken and then not filled has no way back: xzii's reader publishes it as silence when a read fails, so a failed read becomes a silent page that looks resident and is never read again | `reader.zig:216-222` | the arena has the way back (a page handed back unfilled is free again). Whether a failed read is silence for good or is asked again is the reader's rule, written when the reader is |
| W11 | A page's class is called `cache`, and so is the whole arena in Colin's words and the sinc plan's | `arena.zig:38` | the class a lane holds only while there is room is `spare`; the other stays `guaranteed` |
| W12 | xzii decided against `f32` in the arena for its size: with sixteen lanes, every point set and none near another, a track's guaranteed pages at `f32` are 114% of the arena, at 24 bits 90%, at 16 bits 60% | `storage.md`, Limits and budgets, Decisions | the numbers A2 is asked with |
| W13 | The windows a track keeps (2 s at a point, 4 s behind, 8 s ahead), the arena's size and the page's size are first guesses, measured against one stick | `storage.md`, Gaps (`deck.arena-sizes`) | carried as numbers of `config`, each said to be a first value |

## The design

### What it is

One pool of pages for every lane of both decks, in memory the program reserves and locks at
its start. The disk thread is its one writer. Each deck thread reads it and never waits.

| Term | Is |
|---|---|
| Lane | one stream of audio a deck plays: a stem of its set. `board.decks` times `config.deck.stems` of them; one a deck today |
| Page | a fixed number of frames of one lane's track, at 44,100 Hz, a power of two |
| Guaranteed | a page a lane must hold. A lane reserves a count of them when its track is loaded; the reservations never add up to more than the arena, so a guaranteed page can always be had |
| Spare | a page held because there is room: the first given up |
| Share | the arena over its lanes: what a lane may hold in spare pages before it takes from nobody |

### A page's life

What the tests are written to show, each row a state and what moves a page out of it.

| State | The page | Its count | Leaves by |
|---|---|---|---|
| Free | nobody's; on the free stack | odd: not readable | `take`: a lane is given it for a page of its track |
| Being filled | a lane's and counted against it, not yet named by that lane's table; the disk thread holds a ticket for it and writes its frames: the file's own, or converted. Several may be, at once | odd | `publish`: its contents are finished. Or handed back unfilled: free again. Or its lane is unloaded: free, and its ticket stale |
| Resident, guaranteed or spare | readable: a deck's read of it gives its frames | even | `demote` and `take` move it between the two classes and change nothing a reader sees. It is given up (spare only: another page is needed) or its lane is unloaded: unreadable from that moment, then free |

A track's life over those: loaded (its guaranteed count reserved, or the load refused with
nothing changed); its pages taken, filled and published in the order the reader chooses;
read by its deck for every block; its pages behind the playhead demoted and given up as
others are needed; unloaded (every page it held free, its reservation gone); and the same
pages taken again for another track, whose reader can never be given the first track's
frames.

### The read

The order is zlktr-core's (`docs/spec/realtime.md` there, "A table that names what a
generation guards") and the fences are its `rt.Generation`. The writer closes a page,
writes it, opens it, then sets the lane's entry; taking it back, it clears the entry, then
closes the page. A deck reads a run of a lane's frames with one call. For each page the run
touches, at most two:

| | Step | Fails when |
|---|---|---|
| 1 | the lane's entry for the track's page | no page is there |
| 2 | that page's count, through core's fence | it is odd: being filled, or free |
| 3 | the frames, made `f32` into the caller's run | |
| 4 | the count again, through core's fence: a read-modify-write, so the copy's reads cannot complete after it | it moved: the page was given new contents during the copy |
| 5 | the entry again | it names another page, or none: the page was another track's by the time its count was read |

One attempt. A page that fails is silence in the run and its frames are counted as not
resident; nothing of a failed copy is used.

Why both 4 and 5. A page is unreadable from the moment it leaves a lane until it is
published again, and every publish moves the count. If 4 passes, nothing was written to the
page between 2 and 4. If the page had left the lane before 2, then for 5 to pass it would
have to be the lane's page again, which takes a publish after 2, and 4 would have failed.
So when both pass the frames are the finished contents of the page the entry named at 1.
Step 5 alone is not enough (the page's contents may have been replaced and restored to the
entry during the copy); step 4 alone is not enough (a page given whole to another track
before 2 reads as finished).

The read is cut into its steps so that a test can do the writer's part between any two of
them, on one thread, and say what the read must then give.

### The tables

All of it is handed to the arena, placed once, never allocated or moved after.

| Table | Entry | Read by | At the deck's sizes |
|---|---|---|---|
| The pages' memory | a page's frames | the disk thread writes; decks read | `config.arena.bytes`: 512 MiB, xzii's, half the unit's memory |
| A lane's table: which page holds each page of its track | 32 bits: present, and the page | both | the longest track's pages a lane: an hour is 38,760 pages of 4,096 frames, 152 KiB a lane |
| A page's count | 32 bits | both | 4 bytes a page |
| The free stack | a page | the disk thread | 4 bytes a page |
| A lane's classes | a bit a page of its track | the disk thread | 4.7 KiB a lane |
| A lane's counts and the ends of what it holds | a few words | the disk thread | |

What a deck touches a block is one or two entries of its lane's table, one or two counts,
and the frames it reads: nothing else of the arena is on the audio core's path. A count's
recheck writes its cache line, which eight counts share; the disk thread writes a count
only as a page is taken or published, a few times a second. What that costs with two decks
reading is to be measured on the unit (R29).

### How a page is filled

Decided by Colin, 2026-11-23, replacing the page-by-page conversion built first (`arena/convert.zig`):
"Ok, so the convertor using the area I don't love. We are going to need a buffer and cache
for this. It's going to need to handle a number of formats which ultimately end up 44100
24bit, but the intermediary buffer can be an mp3, wav, etc. The lifetime for this is
strict, it's not in the hot path, and only isolated to one thread, if we allocate space
needed for the file and then whatever scratch is need to process to the target format."
And, of the options put to him the same evening: one file at a time; a track converted
whole into the arena from its start, one longer than its lane's share refused ("Whole
track in cache for now"; streaming the arena is decided later from the unit's
measurements); WAV, AIFF, FLAC and MP3 now, MP3 by a small public-domain C decoder
vendored in. The file's bytes are not held whole but stream through a window read ahead
of the decoder, for every format, so no file is refused for its size: "I would rather a
window if that's feasible. We can then expand total memory. I have a feeling our numbers
will tell use we can largely stream." (He had first chosen a whole-file region of
256 MiB.)

| | |
|---|---|
| Where it is done | the loader's stage on the disk thread (the files session's): the file's bytes read through a window ahead of the decoder, decoded, resampled to 44,100 Hz by the sinc engine's resampler run straight through, and stored into the arena's pages |
| The arena's part | its door alone: `take`, `bytes`, `publish`, and `sample.store`, which takes 44,100 Hz frames at 24-bit scale. The arena knows no file, rate or format |
| What goes | `arena/convert.zig` (`needs`, `make`) and the seam "which of a file's frames a page needs", in the change that replaces their callers |

### The page's format

Decided by Colin, 2026-11-22: "24 bit for one format." Every file's frames are held as 24
bits, three bytes a sample, little endian, stereo: 6 bytes a frame, 4,096 frames and 24,576
bytes a page, 21,845 pages in 512 MiB.

| | |
|---|---|
| A 16-bit file | each sample times 256: exact, and half as large again in the arena as in the file |
| A 24-bit file | as it is |
| A file at another rate | the loader holds a page's frames as `f32` while it converts them, since the resampler works in `f32`, and stores them as 24 bits: rounded, held to full scale, the clipped samples counted |
| A deck's read | one format: three bytes to an `f32`, with no switch on a depth |

What it costs in pages, at xzii's windows (2 s at each point, 4 s behind and 8 s ahead: 114 s
at the worst, every point set and none near another, 1,228 pages a lane):

| | Guaranteed at the worst | A five-minute track whole (3,230 pages a lane) |
|---|---|---|
| Today: two decks, one stereo track each | 2,456 pages, 11% of the arena | 6,460 pages, 30%: both tracks are whole in memory, and each deck has room for about 17 minutes whole |
| Eight stems a deck: sixteen lanes | 19,648 pages, 90% | 51,680 pages, 237%: no set is whole; each lane holds its windows and what spare the remaining tenth gives |

So one format fits the stem case Colin asked the design to scale to, with a tenth of the
arena to spare at the worst, and `f32` would not (W12).

### Its numbers

`config.arena` in `src/deck/config.zig`, each with its source. The arena's type takes its
sizes as a compile-time shape, because its tests make an arena of sixteen pages; the
program's one arena is made from `config`.

| Number | Value | From |
|---|---|---|
| The arena | 512 MiB | xzii `config.stream.arena_bytes`: half the unit's 1 GB. A first value (W13) |
| Frames a page | 4,096: 93 ms | a choice: a power of two, and xzii's page at 24 bits |
| The longest track | an hour at 44,100 Hz | xzii `config.stream.max_track_frames` |
| Stems a deck | 1 | the prototype plan, a set of stems |

### Where it lives

```
src/deck/arena/
  arena.zig     the pool: its tables, a page's life, the disk thread's calls
  read.zig      what a deck reads: a run of a lane's frames, the steps of the read
  sample.zig    the page's format: a file's samples into it, its frames out as f32
  convert.zig   a page made from a file at another rate, with sinc
  root.zig      the map
```

Pure code, area `deck`. It imports `std`, zlktr-core's `rt` and `units`, `sinc/` and
`config.zig`, and nothing of `os`.

## How it is checked

Pure tests beside the code, each named for the behaviour it shows, every frame made in its
test. Together they are the arena's behaviour written down: the spec's table of a page's
life names the test that shows each row.

| Shows | Tests |
|---|---|
| The pool | a new arena is all free; a reservation that does not fit is refused and changes nothing; a lane takes guaranteed pages up to its reservation and no further; spare pages grow into what is free and past a share while nobody needs them; a guaranteed page is always had, spare giving way furthest from its lane's playhead first; guaranteed pages are never given up; spare for one lane takes only from a lane further over its share; a page moves between the classes within the reservation; a page handed back unfilled is free; giving up and unloading touch only the lane's own table (counted) |
| A page's life | one test that walks one page through every state of the table above and says what a reader is given in each: free, being filled, resident, demoted, given up, taken for another track, that track unloaded |
| A track's life | load, convert, place, render, unload, load another: a tone made in the test as a file's samples at 48,000 Hz, converted into pages, read back by a deck's run, put through `sinc.resample` at a speed of 1 and at another, its pitch and level held to the sinc spec's bounds; then unloaded, every page free, and the same pages given to a second track whose frames are the only ones read |
| The read, step by step | for each gap between two steps of the read, the writer gives the page away, refills it, or publishes it there, and the read ends as the table says: a miss whenever the frames could be anything but the page's finished contents |
| The read, on two threads | a writer gives pages new contents as fast as it can, each page filled with a value made from its lane, its track's page and its count; a reader's every successful run is one page's one contents. Run on the host and, built for the deck, on the emulator's machine. It cannot show the fence is needed: neither machine reorders as the unit's processor does. That rests on the reasoning above and on the unit |
| The bounds | a run touches two pages at most; every count is 32 bits and a track past the longest is refused; the sizes of the tables at the deck's numbers, asserted |
| The conversion | a page of a converted file is the same whether pages are made in order or not; a page's first frame is at its exact place; the frames the conversion asks of the file are all it reads |

## The seam with the loader

Agreed between the arena's session and the loader's on 2026-11-22, and written in both
plans in these words (there as "The seam with the arena", in
[files-plan.md](files-plan.md)). The arena is `src/deck/arena/`;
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

## Asked of Colin

| | Question | What is known | Proposed |
|---|---|---|---|
| A1 | Which faults "the width" and "the double read" are | Not written under those names anywhere. Width: frames as 32 bits and not 64 (R30, W8); or a sample's width, 16 or 24 bits by the file, with a page's frames and every read depending on it (R24, W7). Double read: the two passes and the window twice the size it needs (R24, W6); or the read that copies and then rechecks by a plain load (R1, W1) | all four are done in the rebuild whichever he means; his answer says which the tests must name and what "fixed" is for W7 |
| A2 | The format a page holds | xzii: the file's own, 16 or 24 bits. The choices, with what a track's guaranteed pages are of the arena in xzii's worst case at sixteen lanes (W12): the file's own depth, 60% or 90%, two formats and a page whose frames depend on the file; 24 bits for every file, 90%, one format, a 16-bit file half as large again; `f32` for every file, 114%, one format, no conversion as a deck reads and no clip at a conversion, and it does not fit sixteen lanes at today's windows | **Answered, Colin, 2026-11-22: "24 bit for one format."** What it gives is [below](#the-pages-format) |

## Steps

Each is a branch handed to the coordinator with what ran.

| | Step | Shows it works | Needs |
|---|---|---|---|
| B0 | Asked of zlktr-core: the two fences of `rt.Published` as a type of their own, so a part of a value can be read through them | core's tests | **done**: `rt.Generation`, on core's main at `063595d`, with the rule for a table that names what a generation guards |
| B1 | `arena.zig`: the tables and the pool, a page's life, a deck's read of one page | the pool's tests, the page's life, the read against the writer; two threads | **built**: [spec/arena.md](../spec/arena.md) |
| B2 | `read.zig`: a run of a lane's frames across pages as `f32`; the walk of residency; `config.arena` and the deck's arena at its sizes | the run's tests | **built** |
| B3 | `sample.zig`: the page's format, 24 bits: frames into a page, a page's frames out as `f32` | pure tests | **built** |
| B4 | `convert.zig`: which of a file's frames a page needs, and the page made from them, converted where the rate differs | the conversion's tests | built, and **superseded** by Colin's decision of 2026-11-23 ([How a page is filled](#how-a-page-is-filled)): it goes when the loader's stage replaces it |
| B5 | The track's life as one test; the spec, `spec/arena.md` | the test | **built**: `src/deck/arena/life.zig` |
| B6 | The independent review's findings: the read's second look at the entry before the generation's end (core's `endNamed`); the lane's account of spare pages holding resident ones only; counters that wrap; a page's bytes read as volatile; a run bounded past the longest track; and a lane's load in the handle a deck reads by, asked for by the sinc session, which builds the block over `run` | each finding's reproduction as a test | **built** |

What follows, not this plan's: what a track reserves, the order of reading and the reader
(they call the arena), then the disk's machine and thread, the stick, the decoders'
headers and the waveform table, in the prototype plan's order.
