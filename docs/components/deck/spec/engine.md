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
| `command.zig` | `Command` and `Surface`, core's (`zlktr_core.deck.sent`) at the arena's load, and the `Ring`: what a deck is sent | [deck.md](deck.md) |
| `report.zig` | `Report`, `Counts`, `Episode`, `Watch`, `Trace`: what a deck says and counts | [deck.md](deck.md), [deck-thread.md](deck-thread.md#what-it-says) |

## Interfaces

| Term | Is |
|---|---|
| Track | what a deck plays: one stereo file, its audio a lane of the arena by the load the disk thread gave the deck (`arena.Loaded`). Stems, several streams of one track played as one, are the second alpha's (the owner) |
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
| `at` | the deck's position. `Position.before_start` becomes frame 0: a deck run back off its start rests on its first frame, its transport kept |
| `ended` | `Rendered.ended`, when the walk ran off the track's last frame and the deck was playing or its step was not 0: the deck is stopped there, its motor and step 0 |
| `held` | with the platter held: the frames between the platter's place and where the deck got to are given up, the hold's anchor moved by them (`Rendered.given_up`) |
| `moved`, `held`, `seam`, `missing` | counted (`Counts.rendered`); the report's `starved` is 1 when `missing` is not 0 |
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
| A speed of 1 | from a whole frame the block is the track's frames and reads none beside them; between two frames at exactly 1 forwards it begins on the nearest whole frame |
| What is not resident | silence and counted; the position moves all the same; a load that is over is silence |
| Still, and the ends | under the still step: silence, the position moved; at a step of 0 it stays; a step past the greatest held and said; an end of the track ends the block; a track longer than the arena's longest cut to it |

## Cues and loops

Built: CUE, the manual loop (IN, OUT, RELOOP/EXIT, and SHIFT with IN while looping), IN and
OUT ADJUST, hot cues, loops of beats, QUANTIZE, the stored loops and the jump of beats, in
the deck's state as [deck.md](deck.md#cues-and-loops) and core's `docs/spec/deck.md`
specify, the keys bound by the controls; the block plays the loop; the report carries the
cue and the loop. A track's stored points and its grid are those in its file's tags
([files.md](files.md), "A track's marks at a load"); a track with none has the points set on
the deck and no beat's length, so every key that needs one is refused and counted. Not
built: what the plan's table below says of each step; reverse.

### The plan from here

One plan across the projects (the owner, 2026-12-16: "We should probably have most of the
work in core, and then it is simply just wired in"), made and built by the session on this
line. What a deck does with each key, and the model it is built on, is zlktr-core's
`docs/spec/deck.md`: its steps 37 to 43. This program's part of each step:

| Core's step | Here | Its spec | Its check |
|---|---|---|---|
| 37, the model moved | done: `engine/deck.zig` gives core's `deck.Of` this deck's numbers and keeps `make`; `engine/command.zig` names core's commands at the arena's load and keeps the ring; `engine/block.zig` walks its block by the resampler's `block`; the model's tests are core's, the tests that read a block's audio are here; `tools/jog-replay` and `app/trace.zig` read core's types by the engine's names | [deck.md](deck.md) | `fmt`, `build`, `test`; the first sitting's turns replayed to the same trace byte for byte; `-Dtest-area=deck -Dtest-area=far` |
| 38, a track's marks | done: the loader reads the file's tags and publishes the lane's marks in the arena's frames; the deck's thread holds them beside its deck, gives them to every event and applies the edits the deck asks. The deck publishes its hot cues, its stored loops and its loop's beats ([deck-thread.md](deck-thread.md#the-points)), and the screen draws them with the file's grid's beats ([screen.md](screen.md), "Cues and loops"). A streamed track keeps the pages round each point the deck says ([files.md](files.md), "A track longer than its lane's share") | [files.md](files.md), "A track's marks at a load"; [deck.md](deck.md), "The track's marks"; [deck-thread.md](deck-thread.md) | `-Dtest-area=drive`: a tagged file's marks published; the file loaded under a deck's thread, its hot cue's pad, a point set and cleared, a loop of four beats |
| 39, hot cues | done: the pads and the pad mode keys read, their events on the deck's ring; machine tests that press a pad and each cue and loop key; the hot cues on the screen's strip and lane, and in the list each jog's display is written | [controls.md](controls.md), "The pads and the rest of the cue and loop keys"; [screen.md](screen.md); [jog-display.md](jog-display.md), "The hot cues (`3f`)" | `-Dtest-area=far`, `-Dtest-area=links`, `-Dtest-area=display` |
| 40, beat loops | done: 4 BEAT, the BEAT LOOP pads, LOOP IN held; `LOOP 4 BEATS` on the band; the grid's beats on the lane and the tempo in beats a minute on the band; the same tempo written to the jog's display ([jog-display.md](jog-display.md), "Where the bytes come from") | the same | the same |
| 41, quantize | done: the QUANTIZE key, its level on the surface, kept in `deck.conf`; `Q` on each deck's band. Not built: its light | [controls.md](controls.md); [links.md](links.md), "Proposed: the pads' and the keys' lights" | `-Dtest-area=far`, `-Dtest-area=links` |
| 42, stored loops and the beat jump | done: MEMORY, CALL and DELETE, the BEAT JUMP pads; the stored loops on the strip and the lane, and what the pads send on the band | [controls.md](controls.md) | `-Dtest-area=far` |
| 43, slip | done: the SLIP key, its level a deck on that deck's surface; the SLIP LOOP pad mode, its pads sending `slip_loop` and `slip_loop_up`; the report's `slip`, the place the deck's motor has gone on to; `S` and `SLIP LOOP` on the band; SLIP and the slip time in the jog's frame; `Counts.slips`; the trace's surface line and the replay. Not built: SLIP's light; reverse | [controls.md](controls.md); [deck.md](deck.md); [jog-display.md](jog-display.md); [screen.md](screen.md) | `-Dtest-area=far`, `-Dtest-area=links`, `-Dtest-area=drive`, `-Dtest-area=deck`, `-Dtest-area=display` |

The emulator needs no change for any of them: its far ends pass every bit of a reply a test
sets ([links.md](links.md), "Tests"). The pads' and the loop keys' own lights are in the
power controller's frame, which the kernel's driver makes: they wait on that driver's
interface and on a sitting that charts them (links.md), and are the one part of this plan
that the kernel's project carries.

What follows was written before that plan and stands where the plan does not say otherwise.

What follows is what a deck will do with CUE and with a loop, and what the engine needs for it.
The controls' half (which keys, what they send) is [controls.md](controls.md), "CUE and the
loop keys: the controls' half"; the deck's state is
[deck.md](deck.md#cues-and-loops). The held loop the block takes is built and tested
(zlktr-core's `docs/spec/sinc.md`, "A block's walk"); the manual loop makes one.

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
| IN or OUT held, the jog turned | that end of the loop moves with the turn, at the platter's own rate; the other end stays, and the start stays at least one frame before the end, the shortest loop the engine walks. The loop goes on playing round while it is moved ([deck.md](deck.md#cues-and-loops)) |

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
| A deck's cue and loop | `Playing` gains the cue point and the loop's state, in the arena's whole frames ([deck.md](deck.md#cues-and-loops)). `next` makes them from CUE's edges and the loop events; `make` passes the loop to `block.make` while looping, and nothing else changes in the call |
| A loop made only in `next` | `in < out <= frames`, both whole frames; the block's assertion stands (`Behaviour`, step 1) |
| The frame heard at a press | from the event's `at_ns` and the deck's report's clock, as the report reckons a frame heard, rounded to the nearest whole frame |
| A cue's exact cut | `at` set to the cue point and the block handed one step at both ends. At exactly its own speed the block is then the track's frames from the cue |
| What is counted | each cue's cut, as a kind of `deck.Cut`; each block that read the track on both sides of a loop's seam (`Made.seam`, counted in `Counts.seams`, said in the counts line); each refused press, by its kind. The owner, of what a cut leaves: "count them, decide by ear" |
| What the report says | the cue point and the loop's state, so the screen and the jog display can show them and the keys' lights follow them |
| Points from the track | the disk line publishes, with a lane's `ready`, the track's stored cue and loops in the arena's frames: read from its file's tags (`zlktr_core.serato`), held as `zlktr_core.model.points`, converted from the file's frames with `units.framesAt` |
| Audio at the points | a cue or a reloop to a place not yet made is silence until it is, counted, and the block does not wait. So the loader makes the pages round the stored cue and each stored loop's start next after the first two seconds |
| A beat's length | a beat loop's end from `zlktr_core.model.grid` (`frameAt`, `beatAt`), in the file's frames, converted; with no grid, refused |

### From the other lines

The lines are one session's now; the table says which component each part is in.

| Line | Needs |
|---|---|
| Jog | builds the deck's half: `next`, `make`, `Cut`, `Counts` and `Report`, with their cases ([deck.md](deck.md#cues-and-loops), which also says what CUE does under a hand, a spin and a scrub, and the rate of IN and OUT ADJUST). This line builds the block's half: `Made.seams` |
| Controls | the loop keys charted, and their events and held levels as its section says. CUE needs nothing from it |
| Links | the lights of CUE, IN, OUT and RELOOP from the report; the jog display's cue and loop fields (`links/jog_display.zig`, written today only by tests) from the report |
| Screen | the cue point, a set start, the loop and whether it is looping, on the track's waveform |
| Disk and library | the track's stored cue and loops with its `ready`, in the arena's frames; their pages made early |
| zlktr-core | a beat loop's end from the grid; the stored points' edits the desktop and the deck share (set a cue, set a loop, clear one) over `model.points`. The live behaviour above stays the deck's |

### What becomes of the code only tests reach

| Code | |
|---|---|
| The held loop: `sinc.position.Loop`, the walk round a seam, the second span, `block.make`'s `loop` | called by the deck's `make` while it loops, its keys bound by the controls |
| Mutes, a stem's level, a set of more than one stem | not built (the owner: "stems is going to be alpha 2"). The block takes one track's load; its runs go straight to the filter. Stems come back in the second alpha as a sum of their runs before the one filter |
| `src/measure/block.zig` timing the loop path | changed: it times the program's path, one track, no loop, going back by a cut before a block could leave its resident frames. A loop's rows come back with loops |

## Open

| | |
|---|---|
| The loop keys' bits are candidates | the controls send `loop_in`, `loop_out` and `reloop` from LOOP IN, LOOP OUT and RELOOP/EXIT (controls.md), at bits read from the stock host, not yet seen pressed at the unit |
| A press is taken at the turn | a loop's end is where the deck's next block starts when it reads the event: up to a turn, 3 to 10 ms, after the press. A first value |
| The cue point at a load is the track's first frame | stored cues are not read yet: the disk line's |
| `still_below` is a proposal | 1,024 is not settled |
| Still is a cut, uncounted | a step under `still` is silence with no fade, and `Made.still` is in no count of `Counts` |
| A step past the greatest | held at `zlktr_core.constants.sinc.greatest_step` (8); a held platter's place the deck could not reach is given up. Counted in `Counts.at_greatest` and said in the counts line |
| The whole-frame move is forwards only | a deck at exactly its own speed in reverse from between two frames filters every frame |
| The cost on a deck's thread | the readings above are of `block.make` alone round a loop: not of a block inside a turn, not from the deck's 512 MiB arena, and not with eight stems a deck sharing the audio core, where two decks at the greatest step would take 2,160 us of a 2,902 us period at worst |
