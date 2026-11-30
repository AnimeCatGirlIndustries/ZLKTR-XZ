# deck: the engine

What a deck plays, under `src/deck/engine/`. This file specifies a deck's block
(`block.zig`): a set's stems read from [the arena](arena.md), summed, and made a block of
output frames by the windowed-sinc resampler, `zlktr_core.sinc` (zlktr-core's `docs/spec/sinc.md`); and how a
deck's state calls it. Every file
is pure and runs on a deck's thread ([deck-thread.md](deck-thread.md)).

| File | Holds | Specified in |
|---|---|---|
| `block.zig` | `Stem`, `Made`, `make`: a deck's block | here |
| `deck.zig` | `Deck`, `next`, `stepOf`, `render`: a deck's state, an event applied, a block made of the deck | [deck.md](deck.md); `render`'s call of the block [below](#how-a-deck-calls-it) |
| `platter.zig` | the platter's state machine | [controls.md](controls.md) |
| `command.zig` | `Command`, `Ring`, `Surface`: what a deck is sent | [deck.md](deck.md) |
| `report.zig` | `Report`, `Counts`, `Episode`, `Watch`, `Trace`: what a deck says and counts | [deck.md](deck.md), [deck-thread.md](deck-thread.md#what-it-says) |

## Interfaces

| Term | Is |
|---|---|
| Set | what a deck plays: one or more stems of one track, with one position, one step and one loop for all of them. `config.deck.stems` (1) of them: a stereo file. A set longer than `block.stems_max` (8), the bits of the mutes and of `starved`, is cut to it |
| Stem | one of a set's streams of audio (`block.Stem`): its level, and the load of a lane of the arena its audio is in (`arena.Loaded`). 8 bytes, asserted |
| Mutes | a bit a stem, by its place in the set: a muted stem adds nothing and is not read |
| Block | `config.audio.block_frames` (128) output frames, stereo, as `f32`: 2.9 ms |
| Still | a block both of whose steps are smaller than `block.still`: one frame in `config.deck.still_below` (1,024) output frames |

The block resamples through `zlktr_core.sinc.Resampler(zlktr_core.sinc.shape.shared)`: the
resampler at the shape both programs play with, so the desktop's preview sounds as the deck
plays.

`block.make(A, arena, out, stems, muted, at, from, to, loop, frames) Made` makes `out`
from `stems`, whose audio is in `arena` (an arena of type `A`), less those `muted`: a set
`frames` long, walked from `at` (a `sinc.Position`), round `loop` if one is given, at a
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
| `missing` | frames asked of the arena that were not resident, over every stem; read as silence |
| `starved` | a bit a stem, by its place in the set: that stem had frames that were not resident |

## Behaviour

| | A block, in order |
|---|---|
| 1 | A given loop is asserted to be of the set (`in < out`, `out <= frames`): a deck that hands another is a named stop. `frames` is cut to the arena's longest track (`A.max_track_pages` pages) |
| 2 | Each step is held to the greatest (`sinc.resample.held`); `held` says whether either was |
| 3 | Where the block begins: `at`, or the nearest whole frame (a speed of 1, below); `moved` says which |
| 4 | The walk, made once (`sinc.resample.walk`): where each frame is read, the one or two spans of the track that takes, and where the deck is after it. `at`, `made` and `ended` are the walk's |
| 5 | A still block, or a set with no stem sounding: `out` is silence and the arena is not read. The position has moved by the walk |
| 6 | For each sounding stem, in the set's order, for each span: a run of its lane's frames (`arena.read.run`) added into the span's sum at the stem's level. What was not resident is silence in the sum, and counted |
| 7 | The block filled from the sums at the walk's places (`sinc.resample.fill`): the filter runs once on the sum, whatever the count of stems |

| Rule | |
|---|---|
| A speed of 1 | at a step of one frame either way from a whole frame the sinc engine reads each frame alone (zlktr-core's `docs/spec/sinc.md`, "The kernel"): the block asks the arena for its own 128 frames and the output is the track's frames at the stems' levels. There is no second path for it |
| Back at a speed of 1 | a block whose two steps are both exactly one frame forwards, with its position between two frames, begins on the nearest whole frame, half a frame going up: 11 us at most, and the one place a position is moved that nothing asked to move. It is moved whether or not the block sounds. In reverse, at any other step, and while the step moves, the position is left |
| Still | silence, and the position moves by the walk all the same; at a step of 0 it stays. A block one of whose steps is at or above `still` is made whole, so a deck coming to rest is heard to the end of its line. Going still and leaving it are cuts on the block's edge |
| What is not resident | a page of the arena that is not there, is being filled, or changes hands under the read is silence for its part of a run; a stem whose load of its lane is over is silence for the whole run, every frame counted ([arena.md](arena.md#a-readers-calls)). The block never waits. A muted stem is not read, so it is never counted missing |

### How a deck calls it

`engine.deck.render` is the block's one caller in the deck program.

| Argument | What `render` passes |
|---|---|
| `stems` | the deck's `Playing.stems`, each the load its `load` command carried, at a level of 1. An empty deck passes none |
| `muted`, `loop` | 0; none |
| `at`, `frames` | the deck's position, which a held platter at rest and a scrub's jump set first; the track's length, 0 for an empty deck |
| `to` | the step asked ([deck.md](deck.md#a-blocks-step)): the motor's, bent by a nudge; a held platter's speed and correction; a spin's ramp |
| `from` | the step the last block ended at, when this block or the last slid (the platter, the motor's brake or start, or a spin moving the speed) and the block is neither the first of a hold nor a held platter at rest; else the same step as `to`, so a change of step is a cut on the block's first frame |

| `Made` | What `render` does with it |
|---|---|
| `at` | the deck's position. `Position.before_start` becomes frame 0: a deck run back off its start rests on its first frame, its transport kept |
| `ended` | `Rendered.ended`, when the walk ran off the track's last frame and the deck was playing or its step was not 0: the deck is stopped there, its motor and step 0 |
| `held` | with the platter held: the frames between the platter's place and where the deck got to are given up, the hold's anchor moved by them (`Rendered.given_up`) |
| `moved`, `held`, `missing`, `starved` | counted (`Counts.rendered`); `starved` is in the report |
| `still`, `made` | `still` is counted only in a platter episode ([deck-thread.md](deck-thread.md#what-it-says)); `made` is not read |

## Limits and budgets

A hot path: no allocation, no lock, no system call, nothing shared written.

| Work | Bound |
|---|---|
| Stems read | the set's sounding stems, `stems_max` at most |
| Runs of the arena | two a sounding stem, the second of no frames when the walk goes round no seam; one attempt a page |
| Frames a run | `block.span_frames` (1,144) at most: 128 at a step of exactly 1 from a whole frame, 159 between frames at a step up to 1, 1,144 at the greatest step. Two pages of the arena at most |
| The resample | zlktr-core's `docs/spec/sinc.md`, "Limits and budgets" |
| Its stack | the two spans' sums and one stem's run, three times 1,144 frames of `f32`, and the block's 128 places: 28 KiB, whatever the step |

### What a block costs on the unit

`measure BLOCKS` (`src/measure/block.zig`) calls `block.make` directly with no loop, as
`render` does, and goes back to the far end of its resident frames by a cut between two
blocks before one could leave them; with one stem, and with eight, which the deck program
never plays. The readings below were taken before that, with every reading walking round
a held loop: the same work a block, its seams aside. Read on the unit by `measure 20000`: Noise in an arena of 512 of the deck's pages, on the audio core at the deck
threads' priority, memory locked, the deck program stopped and no device open. 20,000
blocks a case, each timed alone, the clock's two reads (2.3 us mean) included. A block is
2,902 us.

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
| The stack one call uses, at 8 with 8 stems | 28,471 bytes, to within 512 | | | |

The filter is the difference between the first two rows: 113 us for 8,192 multiply-adds,
about 14 ns each. A stem more is about 8 us at a speed of 1 and about 60 us at 8.

## How it is checked

Pure tests in `src/deck/engine/block.zig`, in the `deck` test binary, on an arena of 64
pages of 256 frames for two lanes, every track noise made in the test. `render`'s use of
the block is checked in `src/deck/engine/deck.zig` ([deck.md](deck.md#how-it-is-checked)).

| Checks | |
|---|---|
| One stem at a level of 1 | the block is the sinc engine's block of the whole track held as floats, value for value: any step, either way, with no loop and round one; and the same for a step that moves: a spin down to rest and up from it, a turn of the hand |
| A speed of 1 | from a whole frame the block is the track's frames and reads none beside them; between two frames at exactly 1 forwards it begins on the nearest whole frame |
| A set of two | the stems summed each at its level before the one filter; a muted stem adds nothing and is not read |
| What is not resident | silence in the sum and counted, by stem; the position moves all the same |
| Still, and the ends | under the still step: silence, the position moved; at a step of 0 it stays; a step past the greatest held and said; an end of the track ends the block; a set longer than the arena's longest track cut to it |

## Proposed: cues and loops

Not built. What a deck will do with CUE and with a loop, and what the engine needs for it.
The controls' half (which keys, what they send) is [controls.md](controls.md), "CUE and the
loop keys: the controls' half (Proposed)"; the deck's state is
[deck.md](deck.md#proposed-cues-and-loops). The held loop the block takes is built and tested
(zlktr-core's `docs/spec/sinc.md`, "A block's walk"); nothing makes one yet.

### What is felt, to be read by the owner before it is built

**CUE**, read from the jog's reply by the deck's own thread, so a press reaches the sound
within a turn. In the platter's Free and Nudge states; what it does under a hand, a spin or
a scrub is the platter's machine's ([controls.md](controls.md)).

| The deck | CUE pressed | CUE let go |
|---|---|---|
| stopped on its cue point | sounds from the cue at the tempo's speed, at once, for as long as CUE is held | stops and goes back to the cue point, at once |
| stopped anywhere else | the cue point moves to where the deck stands; nothing sounds (a second press then sounds from it) | nothing |
| playing | goes back to the cue point and stops there, at once | nothing |
| sounding from the cue, PLAY pressed | plays on when CUE is let go | |
| empty | nothing | |

- The cue point at a load is the track's stored cue, from its file or its library; with none,
  its first frame. Setting it on the deck does not yet write it back.
- A cue is a cut on its frame: the block begins exactly there, at the speed it is to play, with
  no fade and no line up to it. Off a whole frame nothing is moved; a cue point is always a
  whole frame.
- The brake's and the start's times are PLAY's: CUE starts and stops at once.

**A loop**, from the loop keys once a sitting has charted them (IN, OUT, RELOOP/EXIT, 4 BEAT
and 8 BEAT, as printed on the unit).

| Key | Does |
|---|---|
| IN | the loop's start is the frame heard when IN was pressed; the deck plays on |
| OUT | with a start set and the deck past it: the loop's end is the frame heard, and the deck loops at once: from the end it goes on from the start. Refused with no start set, or at or before the start |
| RELOOP/EXIT, looping | the deck leaves the loop and plays on past its end; the loop stays set |
| RELOOP/EXIT, a loop set and not looping | the deck goes to the loop's start and loops (a cut) |
| 4 BEAT, 8 BEAT | a loop from the frame heard, four or eight beats long by the track's beat grid, looping at once. Refused with no grid |
| IN or OUT held, the jog turned | that end of the loop moves with the turn, at the platter's own rate; the other end stays, and the start stays at least one frame before the end, the shortest loop the engine walks. The loop goes on playing round while it is moved ([deck.md](deck.md#proposed-cues-and-loops)) |

- At the seam, at exactly its own speed, the frame after the loop's last is its first: a cut on
  the frame, with nothing between. At any other speed the kernel reads the track's own frames
  on either side of the seam, as it does round any place. A loop whose ends are not at zero
  crossings may click there; that is counted, and left, as a cue's cut is: snapping a point to
  a zero crossing is a feature for later.
- A hand on the record, a spin and reverse play go round the loop either way. A deck taken
  outside a loop by a turn of the hand goes on outside it to the block's edge, and the next
  block begins inside the loop.
- A loop ends no later than the track. A load lets go of any loop.

### What the engine half needs

| | |
|---|---|
| A deck's cue and loop | `Playing` gains the cue point and the loop's state, in the arena's whole frames ([deck.md](deck.md#proposed-cues-and-loops)). `next` makes them from CUE's edges and the loop events; `render` passes the loop to `block.make` while looping, and nothing else changes in the call |
| A loop made only in `next` | `in < out <= frames`, both whole frames; the block's assertion stands (`Behaviour`, step 1) |
| The frame heard at a press | from the event's `at_ns` and the deck's report's clock, as the report reckons a frame heard, rounded to the nearest whole frame |
| A cue's exact cut | `at` set to the cue point and the block handed one step at both ends. At exactly its own speed the block is then the track's frames from the cue |
| What is counted | each cue's cut, as a kind of `deck.Cut`; each block that went round the loop's seam, from `Made.seams`, a count the block will add (the walk already knows); each refused press, by its kind. Colin, of what a cut leaves: count them and decide by ear |
| What the report says | the cue point and the loop's state, so the screen and the jog display can show them and the keys' lights follow them |
| Points from the track | the disk line publishes, with a lane's `ready`, the track's stored cue and loops in the arena's frames: read from its file's tags (`zlktr_core.serato`), held as `zlktr_core.model.points`, converted from the file's frames with `units.framesAt` |
| Audio at the points | a cue or a reloop to a place not yet made is silence until it is, counted, and the block does not wait. So the loader makes the pages round the stored cue and each stored loop's start next after the first two seconds |
| A beat's length | a beat loop's end from `zlktr_core.model.grid` (`frameAt`, `beatAt`), in the file's frames, converted; with no grid, refused |

### From the other lines

| Line | Needs |
|---|---|
| Jog | builds the deck's half: `next`, `render`, `Cut`, `Counts` and `Report`, with their cases ([deck.md](deck.md#proposed-cues-and-loops), which also says what CUE does under a hand, a spin and a scrub, and the rate of IN and OUT ADJUST). This line builds the block's half: `Made.seams` |
| Controls | the loop keys charted, and their events and held levels as its section says. CUE needs nothing from it |
| Links | the lights of CUE, IN, OUT and RELOOP from the report; the jog display's cue and loop fields (`links/jog_display.zig`, written today only by tests) from the report |
| Screen | the cue point, a set start, the loop and whether it is looping, on the track's waveform |
| Disk and library | the track's stored cue and loops with its `ready`, in the arena's frames; their pages made early |
| zlktr-core | a beat loop's end from the grid; the stored points' edits the desktop and the deck share (set a cue, set a loop, clear one) over `model.points`. The live behaviour above stays the deck's |

### What becomes of the code only tests reach

| Code | |
|---|---|
| The held loop: `sinc.position.Loop`, the walk round a seam, the second span, `block.make`'s `loop` | gets its caller in `render` while a deck loops. Its first press is a loop key, which a sitting must chart first; until then the row stays open with this line's name |
| Mutes, a stem's level, a set of more than one stem | proposed to go, and waiting on the owner (the board's "Waiting on the owner"): it reverses his direction that the deck scale out to stems. Nothing of it is deleted until he answers. If it goes, the block takes one stem, its `arena.Loaded`, and the sum before the one filter stays, so a set of stems comes back as a loop over them |
| `src/measure/block.zig` timing the loop path | changed: it times the program's path, with no loop, going back by a cut before a block could leave its resident frames. Its eight-stem rows stay while the stems wait on the owner; a loop's rows come back with loops |

## Open

| | |
|---|---|
| No loop is ever made | `render` always passes no loop. The held-loop path, mutes, a stem's level and a set of more than one stem are reached only by tests (and, for the stems, `src/measure/block.zig`'s eight-stem rows); what becomes of each is [above](#what-becomes-of-the-code-only-tests-reach) |
| Every stem is the same lane | `deck.next`'s load gives each of `config.deck.stems` stems the one load its command carries: at more than 1 the set would be the same audio summed |
| `still_below` is a proposal | 1,024 was never settled |
| Still is a cut, uncounted | a step under `still` is silence with no fade, and `Made.still` is in no count of `Counts` |
| A step past the greatest | held at `zlktr_core.constants.sinc.greatest_step` (8); a held platter's place the deck could not reach is given up. `Counts.held` is counted and never said in the log |
| The whole-frame move is forwards only | a deck at exactly its own speed in reverse from between two frames filters every frame |
| `ended` every block | while a hand turns a held platter forwards at the track's end, `render` says `ended` in every block, and `Counts.ended` counts each |
| The cost on a deck's thread | the readings above are of `block.make` alone round a loop: not of a block inside a turn, not from the deck's 512 MiB arena, and not with eight stems a deck sharing the audio core, where two decks at the greatest step would take 2,160 us of a 2,902 us period at worst |
