# deck: the audio arena

The deck's cache of audio: one pool of pages shared by every lane of both decks. The disk
thread is its one writer; each deck thread reads it without waiting or locking. It does no
I/O and allocates nothing. How a file becomes a page (the loader, `disk/convert.zig`) is
in [files.md](files.md).

## Map

| Path | Holds |
|---|---|
| `src/deck/arena/arena.zig` | the pool: its tables, a page's life, the writer's calls, a reader's read of one page |
| `src/deck/arena/sample.zig` | the format of a page: 24-bit frames in, `f32` out |
| `src/deck/arena/read.zig` | what a deck reads: a run of a lane's frames across pages |
| `src/deck/arena/root.zig` | `Deck`, the arena at the program's sizes |
| `src/deck/arena/life.zig` | a track's whole life in the arena, as one test |

## Terms

| Term | Is |
|---|---|
| Lane | one stream of audio a deck plays: an index below the arena's count of lanes (`disk/lane.zig`, `lane.of(deck, stem)`) |
| Page | a fixed number of bytes of one lane's track; a page of the arena is named by its place in it |
| Shape | the arena's sizes, a compile-time parameter: pages, bytes a page, lanes, the longest track in pages, the most pages being filled at once. Tests make arenas of a few pages |
| Share | the arena's pages over its lanes |
| Guaranteed | the class of a page a lane must hold. A lane reserves a count of them; the reservations never add up to more than the arena |
| Spare | the class of a page held because there is room: the first given up |
| `Loaded` | one load of a lane, 32 bits: the lane, and how many times it had been unloaded when its track was loaded (24 bits, wrapping). What a deck is given with a track and reads by: once the lane is unloaded no read by it is given anything, whatever the lane holds next |
| `Ticket` | a page being filled, held by the writer from `take` to `publish` or `abandon`: the page, the lane and the page of its track, and the load. Unloading the lane makes it stale: `bytes` gives nothing, and `publish` and `abandon` change nothing and count it in `stale` |

## The deck's arena

`arena.Deck`, made from `config.arena` and `config.deck`.

| Number | Value | From |
|---|---|---|
| Memory | 512 MiB | `config.arena.bytes` |
| A page | 4,096 frames, 24,576 bytes, 93 ms | `config.arena.page_frames`, and a frame's 6 bytes |
| Pages | 21,845 | the memory over a page |
| Lanes | 2 | `board.decks` times `config.deck.stems` (1) |
| The longest track | an hour: 38,760 pages | `config.arena.max_track_frames` |
| Pages being filled at once | 4 | `config.arena.filling` |
| Its rate | 44,100 Hz | `config.arena.rate` |
| A lane's share | 10,922 pages: about 17 minutes | pages over lanes |
| Its tables | under 512 KiB | a lane's table of 4 bytes a page of the longest track, a class bit beside each, and 8 bytes a page for the generations and the free stack |

## The format of a page

`sample.zig`: 24 bits for every file.

| | |
|---|---|
| A frame | two samples, left then right; a sample is three bytes, low byte first, a signed whole number with full scale at 2^23. 6 bytes |
| `store(page, frames)` | fills a page with frames handed over as `[2]i32`, each sample within 24 bits (a 16-bit file's sample times 256), and silence after them |
| `put(page, first, frames)` | the same frames at a place in a page, the rest left as it is |
| `load(out, page, first)` | frames of a page as `f32`: a sample over 2^23, exact. The page is read as volatile bytes, each loaded once |

## The writer's calls

The disk thread's alone.

| Call | Does |
|---|---|
| `init(memory)` | makes the arena in place over the pages' memory, every page free. The arena is one value, placed once and not moved |
| `reserve(lane, count)` | the lane's guaranteed pages, in place of what it had reserved. `out_of_memory` when the reservations would exceed the arena, `below_use` when fewer than the lane already has; nothing changes then |
| `take(lane, track_page, class)` | a page for that page of the lane's track: `fresh` (a ticket for a page to fill), `held` (resident already), `filling` (being filled already), `none` (spare, and none to be had), `later` (as many are being filled as may be, or the only pages that could give way are being filled), `over_reservation` (guaranteed, and the lane has all it reserved). Asked as guaranteed, a page held or being filled is guaranteed from then |
| `bytes(ticket)` | the memory of a page being filled; null when the ticket is stale |
| `publish(ticket)` | the page is resident and readable |
| `abandon(ticket)` | the page is free again |
| `demote(lane, track_page)` | a guaranteed page becomes spare |
| `setPlayhead(lane, track_page)` | where the lane plays: its spare furthest from there goes first |
| `release(lane)` | the lane is unloaded: its load is over from that moment; then every page it held is free, those being filled too; its reservation is gone |
| `loaded(lane)` | the lane's present load, the handle a deck is given. Never taken while a `release` of the lane is under way |
| `lookup`, `classOf`, `held`, `freePages` | what the tables say |
| `residentFrom(lane, track_page, way, most)` | how many pages are resident in unbroken order from that page, forwards or backwards |

## A reader's calls

Safe from any number of threads at once. One attempt; never waits.

| Call | Does |
|---|---|
| `read.run(A, arena, load, first, out)` | fills `out` with the frames of a loaded track from frame `first`, as `f32`, across however many pages they lie in. Returns how many were not resident: those are silence. All of them when the load is over |
| `read.pageFrames(A)`, `read.pagesOf(A, frames)` | the frames a page holds, a power of two; the most pages a run lies in |
| `begin(lane, track_page)` | begins a read of one page: the lane's entry, then the page's generation. Null when the lane holds none or the page is not readable |
| `contents(reading)` | the page's memory as volatile bytes, to copy from. What is copied is the page's contents only when `end` says so |
| `end(lane, track_page, reading)` | the entry again, then the generation: true when what was copied is the finished contents of that page of the lane's track |
| `isLoaded(load)` | whether a load is still its lane's present one |

### A run

`run`, for each page it lies in: one read of the page, the frames made `f32` as they are
copied. A page that is not there, is being filled, changes hands under the copy, or lies
past the longest track is silence for its whole part of the run, and counted. The lane's
load is looked at before the first page and again after the last: a load that is over at
either look makes the whole run silence.

## A page's life

| State | The page | A reader is given | Leaves by |
|---|---|---|---|
| Free | nobody's, on the free stack | nothing | `take` |
| Being filled | a lane's and counted against it; the lane's table does not name it. Up to the shape's count at once, for one lane or more, finishing in any order. It never gives way to another page | nothing | `publish`; `abandon`, and it is free; its lane unloaded, and it is free and its ticket stale |
| Resident | named by its lane's table | its contents | given up for another page, when it is spare; `release` of its lane. Not readable from that moment |

A resident page moves between the classes by `take` (to guaranteed, within the
reservation) and `demote` (to spare). Its contents and generation do not change, so a read
under way ends good.

| Which page is given up | |
|---|---|
| A guaranteed page is always had | while the lane has reservation left: from a free page, or from somebody's spare. At once, unless the only spare is itself being filled: then `later` |
| A guaranteed page is never given up | |
| From which lane | the one holding the most beyond its share, among those with a resident spare page |
| Which of its pages | the spare page furthest from its playhead; of two as far, the earlier in the track |
| Spare for a lane | from a free page, or from a lane that would still hold more beyond its share than the asker after giving one: lanes settle at even shares |

## The reader and writer contract

The order is zlktr-core's (`rt.Generation`, `endNamed`; its `docs/spec/realtime.md`, "A
table that names what a generation guards"). No fence is written here.

| Side | In order |
|---|---|
| The writer, publishing | the page is closed when it is taken; it is written; it is opened; then the lane's entry is set to it |
| The writer, taking a page back | the lane's entry is cleared; then the page is closed |
| The writer, unloading a lane | the lane's count of loads moves; then each page is taken back |
| A reader of a page | the lane's entry; `begin` on the page's generation; the copy; the entry again; `end` on the generation |
| A run | the lane's load; each page's read; the lane's load again |

A read is good only when the generation did not move across the copy and the entry named
the same page at the second look. The second look is taken before the generation's end (it
is `endNamed`'s argument): looked at after, the entry can name the page again when the
copy was another track's. Neither check carries the other:

| The writer comes in | Caught by |
|---|---|
| The page is given up, or its lane unloaded, during the read | either |
| The page leaves the lane and comes back to the same page of its track with new contents, all during the read | the generation |
| The page is another track's, finished, by the time the reader begins on its generation, and still is at the second look | the entry |
| The same, and the page is back in the reader's own entry before the second look | the generation: it moved when the page came back |

| Rule | Because |
|---|---|
| A page's bytes are read as volatile | they may be written while they are read; each load is made once, where it is written, before the read's end |
| Nothing lands in a page's memory but the writer's own writes, between `take` and `publish` | a stale ticket is then harmless: a file's bytes arrive in the loader's buffers, never in a page |
| A page that leaves a lane is closed at once | a free page is never readable |
| A page being filled is not in its lane's table | a reader that finds an entry finds finished contents |
| The class is the writer's alone | changing it cannot fail a read |

## How the program uses it

| Who | Does |
|---|---|
| `app/lifecycle.zig` | places the arena's value among the program's locked memory; maps the pages' memory (`os.sys.mapAnonymous`) after the lock, so it is not locked and a page is had when the disk thread first fills it; never unmaps it |
| `disk/Loader.zig`, on the disk thread | at a track's commit `reserve`s the whole track, which must fit the lane's share; `take`s each page as guaranteed, in order, one at a time; `publish`es it; `abandon`s a page half made when a load ends; `release`s the lane at an unload; gives `loaded` in the lane's `ready`; calls `setPlayhead` from the deck's report |
| A deck's thread (`engine/block.zig`) | reads only through `read.run`, by the `Loaded` it was sent, one attempt a block: what misses is silence, counted, and never retried. It holds nothing of the arena across blocks and never asks what is resident |
| The disk thread again | `read.run` for the detail rows a moved window gained |

## Bounds

| Work | Bound |
|---|---|
| A run of `n` frames | `pagesOf` pages: two for a run no longer than a page, so two for each of a block's spans at the greatest step (1,144 frames) |
| A read of one page | the entry loaded twice; one generation read and one read-modify-write, which writes the generation's cache line without changing it; the copy, three single loads a sample |
| `take`, `publish`, `abandon`, `demote`, `reserve` | constant, but for a page given up |
| Giving up a page | each lane's counts once; then the chosen lane's table walked inwards from the ends of its spare pages. There is no table of pages to scan |
| `release` | the lane's table between the first and last page it has held |
| Counts | every count and atomic is 32 bits; `walked` and `stale` wrap |

## Measured on the unit

`measure BLOCKS` (`src/measure/`), on the audio core at a deck thread's class, the deck
program stopped, in an arena of 512 pages with no disk thread writing beside it:

| Reading | Mean | Worst |
|---|---|---|
| A deck's block, one stem, at its own speed: a run of 128 frames read | 38.1 us | 80.3 us |
| The same with eight stems | 91.6 us | 130.0 us |
| A block at the greatest step, eight stems: eight runs of up to 1,144 frames and the resampler | 984.8 us | 1,080.0 us |

## Tests

Pure tests beside the code run in the `deck` binary; the system test in `deck-system`.
`zig build test` runs both; `zig build test-deck -Dtest-area=deck` runs them at 32 bits on
the emulator. Every byte a test reads is written by the test.

| Checks | Tests |
|---|---|
| The pool: reservations, guaranteed and spare, which page is given up, pages moving between classes | `arena.zig` |
| Fills: counted and unreadable, handed back, several at once, `later`, a lane unloaded with fills under way, a stale ticket | `arena.zig` |
| A page's life through every state and two tracks | `arena.zig`, "the life of a page: …" |
| The read against the writer, the writer coming in at each step; a page given to another track and back during one read | `arena.zig`, "a read that a writer overtakes …", "a page given to another track and back …" |
| The walks look only at the lane's own table | `arena.zig`, "giving up a page and unloading a lane …" |
| The counts held against the tables through a long random run | `arena.zig`, "through a long run …" |
| Two threads: one gives pages new contents while another reads | `tests/system/deck/arena_test.zig` |
| The page's format | `sample.zig` |
| A run: inside a page, across an edge, a page missing or being filled, a load that is over, past the longest track | `read.zig` |
| The deck's arena at its numbers | `root.zig` |
| A track loaded, placed, rendered through `resample` at three speeds, unloaded, and its pages another's | `life.zig` |

## Open

- The spare class is not reached by the program: the loader reserves the whole track and takes only guaranteed pages, and two lanes' shares never fill the arena. So nothing gives a page up (`giveUp` inside `take`), `setPlayhead` changes nothing a page depends on, and `demote`, `classOf`, `freePages` and `residentFrom` have no caller outside the tests. `take(…, .spare)` is called only by the tests and the measuring program.
- A track longer than a lane's share, about 17 minutes, cannot be loaded: nothing streams a track through the arena.
- The loader fills one page at a time; `config.arena.filling` allows four.
- The pages' memory is mapped and not locked.
- A `Loaded` names a present load again after 2^24 unloads of its lane.
- Not shown by any test: that the order holds on the unit's processor. Neither a host nor the emulator reorders stores and loads as it does.
- Not measured on the unit: a deck's read while the disk thread writes the arena beside it.
