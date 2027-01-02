# deck: the engine

What a deck plays, under `src/deck/engine/`. This file specifies a deck's block
(`block.zig`): a track's frames read from [the arena](arena.md), and made a block of
output frames by the windowed-sinc resampler, `zlktr_core.sinc` (zlktr-core's `docs/spec/sinc.md`); and how a
deck's state calls it. Every file
is pure and runs on a deck's thread ([deck-thread.md](deck-thread.md)).

| File | Holds | Specified in |
|---|---|---|
| `block.zig` | `Made`, `make`: a deck's block | here |
| `deck.zig` | `Deck`, `next`, `stepOf`, `step`: a deck's state, an event applied, a block's step, core's model of a deck (`zlktr_core.deck`) at this deck's numbers; `make`: a block made of the deck | [deck.md](deck.md); `make`'s call of the block [below](#how-a-deck-calls-it) |
| `platter` | the platter's state machine: core's `jog.platter`, the deck's `Platter` in `jog/root.zig` | [controls.md](controls.md) |
| `command.zig` | `Command`, core's (`zlktr_core.deck.sent`) at the arena's load, and the `Ring`: what a deck is sent | [deck.md](deck.md) |
| `report.zig` | `Report`, `Counts`, `Episode`, `Watch`, `Trace`: what a deck says and counts | [deck.md](deck.md), [deck-thread.md](deck-thread.md#what-it-says) |

## Interfaces

| Term | Is |
|---|---|
| Track | what a deck plays: one stereo file, its audio a lane of the arena by the load the disk thread gave the deck (`arena.Loaded`). Stems, several streams of one track played as one, are the second alpha's |
| Block | `config.audio.block_frames` (128) output frames, stereo, as `f32`: 2.9 ms |
| Still | a block both of whose steps are smaller than `block.still`: one frame in `config.deck.still_below` (1,024) output frames |

The block resamples through `zlktr_core.sinc.Resampler(zlktr_core.sinc.shape.shared)`: the
resampler at the shape both programs play with, so the desktop's preview sounds as the deck
plays.

`block.make(A, arena, out, of, at, from, to, loop, frames) Made` makes `out` from the
track whose audio is the load `of` in `arena` (an arena of type `A`), none for a deck with
nothing to play: a track `frames` long, walked from `at` (a `sinc.Position`), round `loop` if one is given, at a
step that moves in a straight line from `from` to `to` (each a `sinc.Step`;
zlktr-core's `docs/spec/sinc.md`, "A step that moves"). It holds nothing between calls and writes nothing
but `out`.

| `Made` | |
|---|---|
| `at` | where the next block starts; where the position rests, when `ended` |
| `made` | output frames the walk made: fewer than a block when an end of the track was reached, and the rest is silence |
| `ended` | the position ran off an end of the track |
| `held` | a step given was past the greatest and was held at it |
| `still` | both steps were below `still`: the block is silence by rule |
| `moved` | the block moved the position onto a whole frame before it began |
| `seam` | the block read the track on both sides of its loop's seam: the walk's second span holds frames |
| `missing` | frames asked of the arena that were not resident; read as silence |

## Behaviour

| | A block, in order |
|---|---|
| 1 | A given loop is asserted to be of the track (`in < out`, `out <= frames`): a deck that hands another is a named stop. `frames` is cut to the arena's longest track (`A.max_track_pages` pages) |
| 2 | Each step is held to the greatest; `held` says whether either was |
| 3 | Where the block begins: `at`, or the nearest whole frame (a speed of 1, below); `moved` says which |
| 4 | The walk, made once: where each frame is read, the one or two spans of the track that takes, and where the deck is after it. `at`, `made` and `ended` are the walk's. Steps 2 to 4 are one call of the resampler, `block` (zlktr-core's `docs/spec/sinc.md`, "A deck's block"), the same a deck on any program makes |
| 5 | A still block, or no track: `out` is silence and the arena is not read. The position has moved by the walk |
| 6 | For each span, a run of the track's frames (`arena.read.run`), read straight into the frames `fill` reads. What was not resident is silence, and counted |
| 7 | The block filled from those frames at the walk's places (`sinc.resample.fill`) |

| Rule | |
|---|---|
| A speed of 1 | at a step of one frame either way from a whole frame the sinc engine reads each frame alone (zlktr-core's `docs/spec/sinc.md`, "The kernel"): the block asks the arena for its own 128 frames and the output is the track's frames at the stems' levels. There is no second path for it |
| Back at a speed of 1 | a block whose two steps are both exactly one frame forwards, with its position between two frames, begins on the nearest whole frame, half a frame going up: 11 us at most, and the one place a position is moved that nothing asked to move. It is moved whether or not the block sounds. In reverse, at any other step, and while the step moves, the position is left |
| Still | silence, and the position moves by the walk all the same; at a step of 0 it stays. A block one of whose steps is at or above `still` is made whole, so a deck coming to rest is heard to the end of its line. Going still and leaving it are cuts on the block's edge |
| What is not resident | a page of the arena that is not there, is being filled, or changes hands under the read is silence for its part of a run; a track whose load of its lane is over is silence for the whole run, every frame counted ([arena.md](arena.md#a-readers-calls)). The block never waits. |

### How a deck calls it

`engine.deck.make` is the block's one caller in the deck program.

| Argument | What `make` passes |
|---|---|
| `of` | the deck's `Playing.of`, the load its `load` command carried. An empty deck passes none |
| `loop` | the deck's loop while it loops (`Loop.played`); none otherwise |
| `at`, `frames` | the deck's position, which a held platter at rest and a scrub's jump set first; the track's length, 0 for an empty deck |
| `to` | the step asked ([deck.md](deck.md#a-blocks-step)): the motor's, bent by a nudge; a held platter's speed and correction; a spin's ramp |
| `from` | the step the last block ended at, when this block or the last slid (the platter, the motor's brake or start, or a spin moving the speed) and the block is neither the first of a hold nor a held platter at rest; else the same step as `to`, so a change of step is a cut on the block's first frame |

| `Made` | What the model's `after`, which `make` hands it, does with it |
|---|---|
| `at` | the deck's position. `Position.before_start` becomes frame 0: a deck run back off its start rests on its first frame ([deck.md](deck.md) has whether it is stopped and when it is heard again) |
| `ended` | `Rendered.ended`, when the walk ran off the track's last frame and the deck was playing or its step was not 0, or off its first, the block going back, and the deck was playing with its motor going back: the deck is stopped there, its motor and step 0. In a rev slip neither stops it |
| `held` | with the platter held: the frames between the platter's place and where the deck got to are given up, the hold's anchor moved by them (`Rendered.given_up`) |
| `moved`, `held`, `seam`, `missing` | counted (`Counts.rendered`) |
| `still`, `made` | `still` is counted only in a platter episode ([deck-thread.md](deck-thread.md#what-it-says)); `made` is not read |

## Limits and budgets

A hot path: no allocation, no lock, no system call, nothing shared written.

| Work | Bound |
|---|---|
| Runs of the arena | two, the second of no frames when the walk goes round no seam; one attempt a page |
| Frames a run | `block.span_frames` (1,144) at most: 128 at a step of exactly 1 from a whole frame, 159 between frames at a step up to 1, 1,144 at the greatest step. Two pages of the arena at most |
| The resample | zlktr-core's `docs/spec/sinc.md`, "Limits and budgets" |
| Its stack | the two spans' runs, twice 1,144 frames of `f32`, and the block's 128 places: 19 KiB, whatever the step |

### What a block costs on the unit

`measure BLOCKS` (`src/measure/block.zig`) calls `block.make` directly with no loop, one
track, and goes back to the far end of its resident frames by a cut
between two blocks before one could leave them. The readings below are of a block round a
held loop (the same work a block, its seams aside), with one stem and with eight, its stems
summed through a third run on the stack: a shape the block does not have now; the block as
it is has no reading on the unit. Read on the unit by `measure 20000`: noise in an arena
of 512 of the deck's pages, on the audio core at the deck threads' priority, memory locked,
the deck program stopped and no device open. 20,000 blocks a case, each timed alone, the
clock's two reads (2.3 us mean) included. A block is 2,902 us.

| A block at | 1 stem, mean | worst | 8 stems, mean | worst |
|---|---|---|---|---|
| exactly 1 from a whole frame: the frames copied | 38.1 us | 80.3 us | 91.6 us | 130.0 us |
| one part in 2^32 over 1: the kernel, unstretched | 151.5 us | 233.3 us | 218.9 us | 312.0 us |
| 1.0595, a semitone up | 168.3 us | 247.6 us | 239.2 us | 333.6 us |
| 1.0595 in reverse | 169.4 us | 250.0 us | 243.2 us | 324.6 us |
| a spin down, 1 to rest in the block | 156.8 us | 238.6 us | 198.2 us | 292.6 us |
| 2 | 271.8 us | 355.3 us | 395.3 us | 479.0 us |
| 4 | 518.8 us | 602.0 us | 757.9 us | 851.0 us |
| 8, the greatest | 550.0 us | 627.3 us | 984.8 us | 1,080.0 us |
| The stack one call used, at 8 with 8 stems | 28,471 bytes, to within 512: the block then kept three runs; it keeps two now, 19 KiB | | | |

The filter is the difference between the first two rows: 113 us for 8,192 multiply-adds,
about 14 ns each. The block now reads each span straight into the run the filter reads, so
the one-stem rows are its cost or a little over; they are to be read again.

## How it is checked

Pure tests in `src/deck/engine/block.zig`, in the `deck` test binary, on an arena of 64
pages of 256 frames for two lanes, every track noise made in the test. `make`'s use of
the block is checked in `src/deck/engine/deck.zig` ([deck.md](deck.md#how-it-is-checked)).

| Checks | |
|---|---|
| A track | the block is the sinc engine's block of the whole track held as floats, value for value: any step, either way, with no loop and round one; and the same for a step that moves: a spin down to rest and up from it, a turn of the hand |
| What is not resident | silence and counted; the position moves all the same; a load that is over is silence |
| Still, and the ends | under the still step: silence, the position moved; at a step of 0 it stays; a track longer than the arena's longest cut to it. A speed of 1, the greatest step and a track's end are the resampler's, in core's tests |

## Cues and loops

What a deck does with CUE, its loops and its points is the model's: [deck.md](deck.md#cues-and-loops)
and core's `docs/spec/deck.md`. The block's part of it:

- A cue, a hot cue and a reloop are cuts on a whole frame: the block begins exactly there, at
  the speed it is to play, with no fade and no line up to it. At exactly its own speed the
  block is then the track's frames from that point.
- While the deck loops, `make` passes `block.make` the loop, two whole frames with
  `in < out <= frames`. The walk round it is core's (`docs/spec/sinc.md`, "A block's walk").
- At the seam, at exactly its own speed, the frame after the loop's last is its first, with
  nothing between. At any other speed the kernel reads the track's own frames on either side
  of the seam, as it does round any place. A loop whose ends are not at zero crossings may
  click there; each block that read the track on both sides is counted (`Made.seam`,
  `Counts.seams`), and nothing is moved for it.
- A hand on the record, a spin and reverse play go round the loop either way. A deck taken
  outside a loop by a turn of the hand goes on outside it to the block's edge, and the next
  block begins inside the loop.
- A point whose pages are not made yet is silence until they are, counted; the block does not
  wait. A first pass makes the pages in the file's own order, whatever points the track has
  ([files.md](files.md)).

To confirm by ear at the unit: that a cue sounds at the press, and what a seam off a zero
crossing sounds like beside its count.

## Open

| | |
|---|---|
| The loop keys' bits | the controls send `loop_in`, `loop_out` and `reloop` from LOOP IN, LOOP OUT and RELOOP/EXIT (controls.md), at the bits the firmware analysis states, each seen pressed at the unit in one sitting (links.md) |
| A press is taken at the turn | a loop's end is where the deck's next block starts when it reads the event: up to a turn, 3 to 10 ms, after the press. A first value |
| `still_below` is a proposal | 1,024 is not settled |
| Still is a cut, uncounted | a step under `still` is silence with no fade, and `Made.still` is in no count of `Counts` |
| A step past the greatest | held at `zlktr_core.constants.sinc.greatest_step` (8); a held platter's place the deck could not reach is given up. Counted in `Counts.at_greatest` and said in the counts line |
| The whole-frame move is forwards only | a deck at exactly its own speed in reverse from between two frames filters every frame |
| The cost on a deck's thread | the readings above are of `block.make` alone round a loop: not of a block inside a turn, not from the deck's 512 MiB arena, and not with eight stems a deck sharing the audio core, where two decks at the greatest step would take 2,160 us of a 2,902 us period at worst |
