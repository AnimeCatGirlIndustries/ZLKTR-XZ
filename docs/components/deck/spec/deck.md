# deck: a deck's state, what it is sent and what it says

## Purpose

What a deck is between its thread and everything else. This file specifies what is built,
under `src/deck/engine/`: the one union a deck is sent and its ring (`command.zig`), a
deck's state and the three things done to it (`deck.zig`), and what a deck says of itself
and counts (`report.zig`). All of it is pure; [the deck's thread](deck-thread.md) holds
the state, takes the commands and publishes the report. The block a deck is made into is
[the engine](engine.md)'s.

The sections marked REBUILD (approved by Colin, 2026-11-25, being built) are the deck's half of the jog and controls' remediation (D115,
D116), not yet built. The jog tracker, the platter's state machine and the gating table are
in [controls.md](controls.md); this file gives what the deck holds, what it is sent and
reads, and how each block's step is made.

## Interfaces

### What a deck is sent, and what it reads

**REBUILD: approved 2026-11-25, being built.**

A deck learns of the world three ways. Its ring carries events from the controls thread;
a published surface carries the controls' levels; and the deck reads its own jog's link
(D44, D55). The ring is not how the deck learns of the wheel.

**The ring.** One tagged union on one ring, from one thread (`command.Command`;
`command.Ring`, `config.deck.command_ring` of them). Events only: each happened once.

| Command | Carries | |
|---|---|---|
| `load` | the load of a lane (`arena.Loaded`) and the track's length in the arena's frames | a handle and a number, never the track. Sent when the disk thread has published the lane `ready` |
| `unload` | | |
| `tempo_reset` | whether SHIFT was down (not cooling) when it was pressed | TEMPO RESET pressed: the deck's rule is D51, gated as [controls.md](controls.md) says |

**The surface.** One `rt.Published(Surface)` a deck, written by the controls thread, read by
the deck once a turn, one attempt. Levels: the latest is the truth, so none is owed again
when something is missed.

| Field | Is |
|---|---|
| `shift` | whether SHIFT is held: the jog scrubs only while it is, with no cool-down (D120). No mode is sent: CDJ is paused (D111) |
| `brake_ms`, `start_ms`, `lift_ms` | the brake's and the start's times, and the lift ramp, the let-go's own ramp back to the tempo on a playing deck: each a speed of one in that time (D41, D117, D118). A let-go onto a stopped deck runs no ramp: the platter is followed until it is still (D115) |
| `slider` | the tempo the TEMPO slider asks where it stands, in parts a million, and a count of its readings; null before it is read |

**The jog's link.** The deck's thread opens its jog's node for reading and reads up to
`config.deck.jog.records_a_turn` records each turn, never waiting. Each reply goes to the
deck's jog tracker, and its edges (the touch, PLAY, CUE) to the platter's state machine.
The jog's reply, the tracker and the machine are [controls.md](controls.md)'s.

### A deck's state

**REBUILD: approved 2026-11-25, being built.**

`deck.Deck`: the deck's tempo, its settings, the platter's state, and a track: `empty`, or
`loaded` with the set's stems, its length, where the next block starts, its transport
(`stopped` or `playing`), the motor's step, the step the last block ended at and whether
it slid. Held by the deck's thread alone. Its size bound (128 bytes, N37) is measured again
when it is built. The jog tracker is held beside it in the thread, not in it.

| Part | Is |
|---|---|
| `tempo` | the deck's one tempo (D51), in parts a million; whether it is locked (D51; a touch never locks it); and whether the slider has caught it since a reset or an unlock left it elsewhere (D53). Written by the slider once caught and unlocked, and by TEMPO RESET |
| `settings` | the brake's and start's times and the lift ramp, from the surface |
| `platter` | the platter's state: a union whose tag is Free, Nudge, Held, Spin or Scrub, and whose payload is what that state keeps ([controls.md](controls.md), "The states"). A field cannot be read in a state it does not belong to |
| the motor | the deck's own speed: going to the tempo's step while playing and to nothing while stopped, over the start or brake time. It goes on under every state; what is heard is the platter state's |

| Call | Does |
|---|---|
| `next(deck, tracker, event)` | one event applied: a command, the surface read, or an edge of the jog's reply. The deck after it, and the cut it made in what is heard, if it made one. The gating table is this function |
| `stepOf(tempo)` | the step of a tempo, in whole numbers. The one place a deck's speed is made from its tempo |
| `render(A, arena, out, deck, tracker, t)` | the deck's block made into `out` through `block.make`, its step from the platter's state and the tracker at `t`, and the deck after it: its position the block's, and stopped where its track ended |

### What a deck says

`report.Report`, 72 bytes, made once a turn by `report.of` from the deck as it stands, what its last block was
and what the thread knows of its device. The REBUILD adds the tempo's lock, the slider's
catch-up and the platter's state, so its size is measured again (N37); the screen and the
jog display read the tempo and the lock here, not from the controls.

| Field | Is |
|---|---|
| `clock` | `timing.Report`: the device's stream, and its last period's end in frames and in time |
| `written` | frames written to the device in this stream, the last block included |
| `at`, `step` | where the next block starts; the signed step the last was made at, 0 for a deck that is not playing |
| `of`, `frames` | the load the playhead is of, absent when the deck is empty; the track's length |
| `tempo` | the deck's tempo; REBUILD: with whether it is locked and whether the slider has caught it |
| `platter` | REBUILD: the platter's state, by its tag |
| `transport` | `stopped` or `playing` |
| `starved` | a bit a stem that missed frames in the last block |
| `phase` | what the thread is at with its device: `running`, `suspended`, `trying`, `fading`, `done`, `failed` |

`report.Counts`: a deck's cuts by kind (a start, a stop, a jump, a track taken from under a
playing deck, a track's end), blocks that moved the position onto a whole frame, blocks
whose step was held, blocks and frames that were not resident; and what its thread counts
of the device and of itself: clipped samples, underruns, suspensions, blocks with no room,
turns over budget and the longest turn. REBUILD, of the jog: replies read, gaps in their
numbers, times the link was not answering, blocks whose time fell past the newest reply
while the platter moved, holds begun by motion and those no touch confirmed, provisional
let-gos taken back by a touch within the release time, and place given up past the greatest
step.

## Behaviour

### An event applied

**REBUILD: approved 2026-11-25, being built.**

What every input does in every platter state is the gating table of
[controls.md](controls.md). What the deck itself does with each:

| Event | With the deck | Does | A cut |
|---|---|---|---|
| `load` | any | holds the track from its first frame, stopped, at the deck's tempo; a held platter's place is the new track's first frame; a spin ends (Held if touched, else Free), any other platter state goes on | if the deck was playing |
| `unload` | any | holds nothing; a spin ends, any other platter state goes on | if the deck was playing |
| PLAY pressed, from the jog's reply | stopped | plays from the playhead: the motor rises to the tempo's step over the start's time | a start, when the time is 0 and the motor is what is heard |
| PLAY pressed | playing | stops, the playhead kept: the motor falls to nothing over the brake's time | a stop, when the time is 0 and the motor is what is heard |
| PLAY pressed | empty | nothing | |
| `tempo_reset` | any | D51 | |
| the surface's slider | any | the tempo, if unlocked and caught (D50, D53) | |
| the tempo changed, by any writer | any | at once (D52): a playing motor at the tempo's speed is at the new one from the next block, an exact step; a start or a brake goes on to the new speed at its own rate | |
| the surface's times | any | from the next block | |
| the jog's touch and turn | any | the platter's state machine | a jump, for each block a scrub moved the playhead |

A key found down at the link's first reply, or the first after a gap, is not a press.

### Cuts

Every edge of the transport is a cut on the frame: a start begins at its speed and its
level, a stop ends there. Decided by Colin: in xzii (its audio spec, Decisions: "Nothing
but a switch-off fades"), and on 2026-11-23, of a cue, "no ramp, if something is a cue, it
starts playing from there", and of the click a cut can leave, that cuts stay exact, are
counted, and a filter is added only where one is heard on the unit. So a block is made at
one step, the same at its start and its end, and each cut is counted by its kind. A start
and a stop with a time of the vinyl's are not cuts: the speed comes and goes in a line
([below](#a-blocks-step)). A scrub is a cut, a jump.

### A tempo as a step

`unit + unit * tempo / 1,000,000`, in whole numbers, the tempo held to
`config.deck.tempo_limit_ppm` either way first. A tempo of 0 is exactly the track's own
step, at which the block is the track's frames with no filter; at the limit a deck is
stopped, or at twice its speed. The tempo is the deck's one value (D51): the slider's once
caught, or TEMPO RESET's.

### A block of a deck

One call for every deck. An empty deck has no stem and a stopped one a step of 0: each is a
block of silence by the block's own rules, the stopped deck's position held. A playing deck
is made at its tempo's step. Its position after the block is the block's answer, always.
A playing deck that runs off an end of its track is stopped there, said once. A deck whose
lane was unloaded under it plays silence, counted, and its position moves.

A playing deck run back off its track's start by a hand rests on its first frame, its
transport kept: a record's lead-in holds the needle.

A deck does not wait for audio and asks the arena nothing: a load reaches it when its lane
is `ready`.

### A block's step

**REBUILD: approved 2026-11-25, being built.**

Each block's step comes from the platter's state and the jog tracker. No count is divided by
a block's time: the platter's speed is the jog's own period, measured by its timer to
1.92 µs, and its place is its absolute count.

**The block's time on the platter** is `T`, the turn's wake time less the look-back
(`config.deck.jog.look_back_ms`, 2 ms; [controls.md](controls.md), "The look-back"), but
never before a reply that has shown the platter stopped (no period, the count where it
was): the first block that knows of a stop is made at it, and none slides on at the speed
before it. The
tracker gives the platter's place `p(T)`, in counts with a fraction, and its speed `v(T)`,
as a step.

| State | The step at the block's end |
|---|---|
| Free | the motor's |
| Nudge | the motor's, bent by `nudge_ppm_a_turn_a_second` times the platter's turns a second, held to `nudge_most_ppm` (N4). A still motor is not bent |
| Held | the platter's: `v(T)` and the correction below. At rest (still, and a reply has shown it stopped or its count has stood `rest_after_ms`), 0, with no line from the last block's step, and the deck put on the platter's place: the record stops where the platter stopped (D38: "keep its position and not drift"; D115), heard as a still record, at step 0, never as a crawl back to it |
| Spin | goes a block from the last block's step towards the motor's by at most `unit * 128 / (44,100 * ramp)`: a speed of one in `ramp`, so a spin at `v0` takes `abs(v0 - motor) * ramp` to reach the motor. `ramp` is the lift ramp (D118: its own ramp back to the tempo). `v0` is the platter's speed at the let-go, held to the greatest; it begins at the switch-off ([controls.md](controls.md), "The release time"). At the motor's step it is Free. A ramp of 0 is the motor's at the next block. A spin is a playing deck's alone: on a stopped deck the let-go is the platter followed, as Held, until it is still, then Free and stopped (D115; a spin found on a deck PLAY has stopped becomes that) |
| Scrub | the motor's; and the playhead jumped, at the block's start, by the counts the platter moved since the last block, at `scrub_turn_frames` a turn (N5), held to the track: a cut, a jump |

| Term | Is |
|---|---|
| The motor | goes a block towards what it wants: the tempo's step when playing, nothing when stopped. At most `unit * 128 / (44,100 * time)` a block, `time` the start's going up and the brake's going down, so a change of a speed of one takes that time; at once when the time is 0. It goes on under every platter state |

#### The platter held

The held platter's place in the track is

`place(T) = anchor.frame + (f(T) - anchor.count) * turn_frames / counts_a_turn`,

12.25 frames a count, held to the track, where `f(T)` is the follow point
([controls.md](controls.md), "Still, and the band"): `p(T)` exactly while the platter moves;
once it has come to rest, the rest point, while `p(T)` stays within `hold_band` counts of it;
`p(T)` exactly again once it leaves the band, with no lag carried.
The anchor is set once, when the hold begins, and never taken again (but for the place given
up past 8, step 4):

- by the switch, `p(T)` and where the deck is then;
- by motion, the count at the reply where the motion began, and where the deck was then. On
  a motor at rest that is where it is now, since it has not moved. On a running motor (a
  hand's movement, D119) it is where it is now less what it has played since that reply,
  its motor's steps bent by any nudge. In a spin it is where it is now less the spin's
  travel since that reply. The deck knows each: its steps are its own.

The follow point starts at the anchor's count, at rest there when the hold begins by the
switch on a still platter.

The step is the platter's speed and a correction that keeps the deck locked to the place:

1. `e = place(T) - at`, `at` where the next block starts.
2. While the platter moves, within one count's frames `c` is 0: a platter at a count's edge
   does not make the deck hunt. Past it `c` is `e`, less one count towards 0, over
   `correction_ms` of frames (50 ms), so that it rises from 0 at the dead band's edge.
3. With the platter at rest (still, and a reply has shown it stopped or its count has stood
   `rest_after_ms`) there is no correction: the deck is put on its place at the block's
   start and the block is made at step 0, silent, whatever the error was. A deck that ran on
   past a platter stopped under the hand and crawled back at the floor, 0.75 s from a stop at
   5.6, drifted (the coordinator, 2026-11-25; D38, D115: a turntable's record stops where the
   hand stops). An untouched hold ends only with the deck within a frame of its place, so
   that a hold the next counts begin anchors where the last one left the track. With the
   platter still but not at rest, a slow deliberate move under the still speed, `c` is the
   whole `e` over `correction_ms`, with no dead band. Either is held either way to the greater of `correction_floor` (3% of the
   record's speed) and `correction_share` of the platter's speed (15% of `abs(v(T))`).
4. While the platter moves, the step is `v(T) + c`; while it rests, `c` alone. Either is
   held to the greatest, 8. When it is held, the anchor moves so that `e` is 0 at the
   block's end: the place the deck cannot reach is given up, and counted.

The correction is bounded so that it is never heard as more than a nudge while the platter
moves: under a slow move it is at most 3% of the record's speed. At rest there is none to
hear: the deck is on its place at step 0, and a resting hand is silent, the band holding
its follow point still. With the platter moving it may reach 15% of the platter's speed, which inside a
stroke is heard as the stroke and not as a correction: it lets a hold by motion caught in a
spin repay the spin's travel past the braking reply (at a spin of 3, 20 ms past it is about
2,600 frames) while the hand still moves, instead of crawling back under a still hand for
seconds. At the floor an error of a hundred frames is taken up in about 80 ms. Otherwise the
error is small and never adds up: it comes from the period's grain (a tick in about 555 µs
at the record's speed, under 0.4%), the decay's estimate, and the look-back's line between
replies. The place itself is the absolute count
through a band of bounded width, so nothing drifts (D38).

#### The line across a block

A block slides, its step in a line from the last block's end to its own, while the speed
is being moved by the platter, the motor's brake or start, or a spin's ramp (D26; N10), and
for the one block after. A hold's first block does not: a hand on the record is the platter's speed
from its first block, never a line from the spin or the motor it caught. Otherwise its step is the same at both ends: a cut is exact. Any
step past the greatest (8) is held to it, and the block says so.

### The deck's thread's turn

**REBUILD: approved 2026-11-25, being built.** Step 3 of the turn
([deck-thread.md](deck-thread.md)) becomes three, each with a bound that is a count:

1. up to `config.deck.jog.records_a_turn` records read from the jog's node, never waiting,
   each into the tracker and its edges into `next`;
2. the surface read once, and a level that changed into `next`;
3. up to `config.deck.commands_a_turn` commands from the ring into `next`.

Then the block is made at `T`. The jog's node is opened at the thread's start; when it is
not there, or goes, it is tried again every second (a choice), and meanwhile the platter is
as a link not answering: the deck plays on under its motor ([deck-thread.md](deck-thread.md)).

### Where a deck is heard

`at` is where the next block starts and `written` frames of the stream have been handed to
the device, which had taken `clock.edge_frames` of them at `clock.edge_ns` and takes one
every 1/44,100 s. At a time t the frame leaving the device is
`written - (clock.edge_frames + frames from clock.edge_ns to t)` output frames behind `at`,
at `step` a frame. The count is signed: for a t ahead of what is queued it is negative and
the place is past `at`. Exact while the step and the transport hold.

## Limits and budgets

`next` and `stepOf` are a constant amount of work. `render` is `block.make` and a copy of
the deck's state; `report.of` one copy of 72 bytes. Nothing allocates, waits or is shared.

## How it is checked

Pure tests beside the code, in the `deck` test binary; the tracks are made in the tests, in
an arena of 256-frame pages.

| Checks | |
|---|---|
| A tempo as a step | 0 is exactly the track's own; a tenth either way; one part in a million; the limit; anything an `i32` holds is held to it |
| Commands | a load from the first frame, stopped, keeping the tempo; an unload; PLAY plays, PLAY again pauses with the playhead kept, and plays on from there; PLAY on an empty deck; a tempo changes nothing else; each cut by its kind. REBUILD: PLAY as an edge of the jog's reply, and a key found down after a gap is no press; TEMPO RESET by D51, with SHIFT down and in its cool-down; the slider ignored while locked and until it has caught the tempo |
| Brake and start | with a brake's time PLAY again is no cut: the step falls in a line, a brake's share a block, to nothing in that time, and the deck is then still with its place kept; with a start's time it rises to the tempo's step and holds; with a start time, a tempo moved while playing is the new step at the next block, at both its ends, and one moved during a start is where the start goes |
| The platter (REBUILD, replaces "The wheel") | replies made in the test, with the field under test named. A steady drag, its replies 1 ms ± 0.5 ms apart with 1 to 4 counts each: the step from block to block moves less than 0.5% (a choice of bound), where counts a block would swing it by tens of percent. Ten held turns forwards through the 16-bit wrap: the place is ten turns of the track (793,800 frames) on, to within one count's frames, and back to the frame it began on. A resting hand rocking the count within the band: the deck still and silent, its place kept. A slow move past the band, under the still speed: followed, behind by at most the band. A creep slow one way and quick back, a hundred times: the place where it began, to within the band. A let-go on a playing deck: the step begins at the platter's and returns to the tempo's at the lift ramp, from −3 in four times the lift. A let-go onto a stopped deck: the coasting platter followed exactly until it is still, then Free and stopped where every count, the coast's included, put the track. A hand's movement on a playing deck, past the hand's speed or turned round: held from the reply where it left rest, the deck's travel since repaid within the stroke. On a running motor the wind begins at the switch-off, and a switch on again within the release time holds afresh where the deck is. A press in a spin: the step is the platter's at once, with no backward run. A hold by motion caught in a spin at 3: the travel past the braking reply repaid within the stroke, the correction never past 15% of the platter's speed, nor past 3% of the record's once it is still. A load in a spin: the spin ends, the new track still. A flick past 8: held at 8, the place given up and counted. A nudge from the period's speed, steady from the first reply, held to its most, gone when the platter is still. A scrub's jump, held to the track at both ends, a cut, and none when no count moved. The platter on an empty deck: tracked, nothing heard |
| A block | an empty and a stopped deck silent by the same call, the stopped deck's place kept; a playing deck at a tempo of 0 gives its track's frames as they are, block after block, from its first frame; paused and played again it goes on from where it was; a tempo moves the playhead by its step; a track's end stops the deck once; PLAY at the end stays at the end; a lane unloaded under a deck is silence, counted |
| The report | an empty deck's; a playing deck's load, length, playhead and step; a stopped deck's step of 0 with its tempo; the stem that missed; the counts after a run of cuts and blocks |

The tracker's and the state machine's own tests, the emulator's case and the sitting are in
[controls.md](controls.md), "How it is checked".

## Decisions

| Decision | Because |
|---|---|
| A state is a union, and a position is a fact | zlktr-core's review, R4 and R15: no flag beside an optional |
| No `stop` among the commands | a ring has one producer, the thread that sends a deck its controls; the program's stop is asked by the main thread, through the thread's frame |
| The tempo is the deck's, not the track's | a slider is where it is whatever is loaded; a load asks for no tempo to be sent again |
| The deck keeps no position of its own | the block moves it in ways only it knows: a loop's wrap, the rest past an end, the whole frame at exactly its own speed |
| One call for a deck that plays and one that does not | one loop in the thread; a stopped deck costs a block's walk and no read |
| One published value | R26: one copy, read in place; `timing.Report` is a field of it, not a second value |
| The report is 72 bytes, not the prototype plan's 64 | the tempo, asked for by the screen, and the device's clock do not fit; the loop in force will be added to it |
| REBUILD: the deck reads its jog, and its PLAY with it | D44, D55; PLAY is byte 4 of the jog's reply, and a node has one reader |
| REBUILD: events on the ring, levels on a published surface | a level that finds a ring full needs sending again; a published level does not |
| REBUILD: the speed from the jog's period, the place from its count | a reply's time is known to about 1 ms, 3.6 counts at the record's speed; the period is measured by the jog to 1.92 µs. Stock does the same |
| REBUILD: the tempo's lock on the deck | D51 puts the lock on the deck's one tempo; TEMPO RESET's event and the slider's level reach the deck, which decides. A touch locks nothing while CDJ is paused (D111) |

## Gaps

| Gap | |
|---|---|
| CUE, a held button, loops | each with what sends it |
| The wheel's numbers on the unit: the counts a turn is stock's 6,480, to be confirmed by ten turns; the nudge's and the scrub's rates, the look-back, the correction and the braking hand's threshold are first values | at the next sitting, as [controls.md](controls.md) lists |
| The brake's and start's beat fractions and their lock to the tempo (D42; C7) | with the grid: no deck knows its track's tempo yet |
| The platter's speed a setting (D40) | with settings |
| A set of more than one stem: `load` names one lane | with stems |
| Not heard | |
