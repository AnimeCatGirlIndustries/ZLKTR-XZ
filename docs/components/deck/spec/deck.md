# deck: a deck's state, what it is sent and what it says

## Purpose

What a deck is between its thread and everything else. This file specifies what is built,
under `src/deck/engine/`: the one union a deck is sent and its ring (`command.zig`), a
deck's state and the three things done to it (`deck.zig`), and what a deck says of itself
and counts (`report.zig`). All of it is pure; [the deck's thread](deck-thread.md) holds
the state, takes the commands and publishes the report. The block a deck is made into is
[the engine](engine.md)'s.

## Interfaces

### What a deck is sent

One tagged union on one ring, from one thread (`command.Command`, 12 bytes;
`command.Ring`, `config.deck.command_ring` of them).

| Command | Carries | |
|---|---|---|
| `load` | the load of a lane (`arena.Loaded`) and the track's length in the arena's frames | a handle and a number, never the track. Sent when the disk thread has published the lane `ready` |
| `unload` | | |
| `press` | a button: `play` | |
| `tempo` | parts a million of the track's own speed; 0 is as recorded | a level: the last one sent is the deck's, loaded or not |
| `jog` | the wheel's count, which wraps at 16 bits, and what its movement means (`command.Meaning`) | at each reply of the jog's link. The meaning is the controls' to decide, from the mode, the touch, SHIFT and whether the count moved |
| `vinyl` | the brake's and the start's times, in milliseconds | a level |

| Meaning | The wheel |
|---|---|
| `free` | nobody acts with it: its count is noted, and nothing else |
| `hold` | VINYL, the top touched: the platter is the position |
| `nudge` | the rim turned, in either mode: the speed bent by how fast it turns, within a few percent |
| `scrub` | SHIFT held and the wheel turned, in any mode: the position moved on in jumps |

Colin, 2026-11-23: "vinyl/cdj, nudge just the rim, but internally these are three distinct
states. cdj mode is cumulative, in that it gets progressively faster or slower. nudge is
within a few percent. Scrub over rides, but touch is preserved."

CDJ's top turned is not a meaning of the deck's: it moves the deck's tempo, at once. A deck
has one tempo, `Deck.tempo`, in its report, and the controls are its one writer, through
`tempo`: the slider, CDJ's turn (its counts summed, 5% a turn) and TEMPO RESET each move
that one value, and the tempo lock, which says whether the slider may, is the surface's
(the jog's modes). Colin, 2026-11-24: "it should cleanly fit into the current abstractions
and simply adjust the tempo"; of the bend, that it goes into the tempo at once and the
speed is held; "tempo lock should engage when a hand touches the top, the slider would be
inactive until disabled"; "the tempo reset is just the tempo lock toggle, normally tempo
reset sets to zero, shift + reset locks tempo, one click disables. this all should be
working on the deck's tempo value, not cdj mode value or something." To the deck CDJ's
wheel is `free`, its count noted for the next hold or scrub.

A case is here when something sends it. CUE, and a button let go, arrive with the control
that is bound to them.

### A deck's state

`deck.Deck`: the tempo and the brake's and start's times last sent; the wheel; and a
track: `empty`, or `loaded` with the set's stems, its length, where the next block
starts, its transport (`stopped` or `playing`), the motor's step, the step the last block
ended at and whether it slid. Held by the deck's thread alone; 128 bytes at most, two
lines, asserted.

The wheel is its last count; `hand`, a union whose tag is the meaning and whose payload is
what that meaning keeps (`hold`: the anchor, the counts since and those the last block
saw; `nudge`: the counts turned since the last block); and the nudge's window, which
outlives a meaning as it empties. A field cannot be read in a meaning it does not belong
to, and each meaning entered starts afresh.

| Call | Does |
|---|---|
| `next(deck, command)` | one command applied: the deck after it, and the cut it made in what is heard, if it made one |
| `stepOf(tempo)` | the step of a tempo, in whole numbers. The one place a deck's speed is made |
| `render(A, arena, out, deck)` | the deck's block made into `out` through `block.make`, and the deck after it: its position the block's, and stopped where its track ended |

### What a deck says

`report.Report`, 72 bytes, made once a turn by `report.of` from the deck as it stands, what its last block was
and what the thread knows of its device.

| Field | Is |
|---|---|
| `clock` | `timing.Report`: the device's stream, and its last period's end in frames and in time |
| `written` | frames written to the device in this stream, the last block included |
| `at`, `step` | where the next block starts; the signed step the last was made at, 0 for a deck that is not playing |
| `of`, `frames` | the load the playhead is of, absent when the deck is empty; the track's length |
| `tempo` | the tempo the deck was last sent |
| `transport` | `stopped` or `playing` |
| `starved` | a bit a stem that missed frames in the last block |
| `phase` | what the thread is at with its device: `running`, `suspended`, `trying`, `fading`, `done`, `failed` |

`report.Counts`: a deck's cuts by kind (a start, a stop, a jump, a track taken from under a
playing deck, a track's end), blocks that moved the position onto a whole frame, blocks
whose step was held, blocks and frames that were not resident; and what its thread counts
of the device and of itself: clipped samples, underruns, suspensions, blocks with no room,
turns over budget and the longest turn.

## Behaviour

### A command applied

| Command | With the deck | Does | A cut |
|---|---|---|---|
| `load` | any | holds the track from its first frame, stopped, at the deck's tempo | if the deck was playing |
| `unload` | any | holds nothing | if the deck was playing |
| `press` PLAY | stopped | plays from the playhead: the motor rises to the tempo's step over the start's time | a start, when the time is 0 |
| `press` PLAY | playing | stops, the playhead kept: the motor falls to nothing over the brake's time | a stop, when the time is 0 |
| `press` PLAY | empty | nothing | |
| `tempo` | any | the deck's tempo, at once (Colin, 2026-11-24: "Always at once"): a playing deck whose motor is at the tempo's speed is at the new one from the next block, an exact step; a start, a brake or a platter let go goes on to the new speed at its own rate | |
| `vinyl` | any | the brake's and start's times from the next block | |
| `jog` `hold` | loaded | taken hold of: the platter's place is where the deck is (its anchor). Then its counts are summed whole, and the place is the anchor and that sum at `config.deck.jog.turn_frames` a turn | |
| `jog` `nudge` | any | the counts are added to those the rim moved this block | |
| `jog` `scrub` | loaded | the position moves by the counts at `config.deck.jog.scrub_turn_frames` a turn, held to the track | a jump, when a count moved |
| `jog` | any | from `hold` to anything else: the motor takes the platter's step and goes on from it | |

A load also sets a held platter's anchor at the first frame.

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
stopped, or at twice its speed. It is a sum whose only term today is the slider's.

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

A block's step is the platter's while it is held, else the motor's bent by the wheel.

| Term | Is |
|---|---|
| The motor | goes a block towards what it wants: the tempo's step when playing, nothing when stopped. At most `unit * 128 / (44,100 * time)` a block, `time` the start's going up and the brake's going down, so a change of a speed of one takes that time; at once when the time is 0 |
| The nudge | parts a million of the motor's step, `config.deck.jog.nudge_ppm_a_turn_a_second` a turn a second, held to `nudge_most_ppm`. A still deck is not bent into moving |
| The nudge's speed | the rim's counts over the last `config.deck.jog.nudge_window_blocks` blocks (23 ms), not one block's: a jog's board replies only when its count moves, and a slow rim's counts come less often than a block (1.4 to 4 ms apart at the sitting of 2026-11-23), which read a block at a time would bend the speed on and off |
| The platter held | the platter's own speed, the counts it moved since the last block, and `config.deck.jog.follow` of the way still to its place. A block's step runs in a line from the last one's, so a block moves by half the two steps' sum; the share is the one that settles fastest with no overshoot (its derivation is in the configuration). Nothing is lost: what a block missed, the next takes up, since the place is absolute |

Any step past the greatest (8) is held to it, and the block says so.

A block slides, its step in a line from the last block's end to its own, only while the
speed is being moved by the wheel or a brake or start (Colin, 2026-11-23: the line "only
applies while speed is being moved by the wheel or a brake"), and the one block after.
Otherwise its step is the same at both ends: a cut is exact.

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
| Commands | a load from the first frame, stopped, keeping the tempo; an unload; PLAY plays, PLAY again pauses with the playhead kept, and plays on from there; PLAY on an empty deck; a tempo changes nothing else; each cut by its kind |
| Brake and start | with a brake's time PLAY again is no cut: the step falls in a line, a brake's share a block, to nothing in that time, and the deck is then still with its place kept; with a start's time it rises to the tempo's step and holds; with a start time, a tempo moved while playing is the new step at the next block, at both its ends, and one moved during a start is where the start goes |
| The wheel | held: the place is the anchor and the counts summed whole, through uneven counts and the wrap round 16 bits, to within a frame, silent at rest, and back to the frame it began on; spun past the greatest step, held to it and said, and let go, the motor goes on from the hand's step to the tempo's in a block; a slow rim's counts every other block a steady nudge once the window is full, the other way backwards, held to its most, gone once its last count has left the window; a scrub's jump, held to the track at both ends, a cut, and none when no count moved; the wheel on an empty deck notes its count |
| A block | an empty and a stopped deck silent by the same call, the stopped deck's place kept; a playing deck at a tempo of 0 gives its track's frames as they are, block after block, from its first frame; paused and played again it goes on from where it was; a tempo moves the playhead by its step; a track's end stops the deck once; PLAY at the end stays at the end; a lane unloaded under a deck is silence, counted |
| The report | an empty deck's; a playing deck's load, length, playhead and step; a stopped deck's step of 0 with its tempo; the stem that missed; the counts after a run of cuts and blocks |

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

## Gaps

| Gap | |
|---|---|
| CUE, a held button, loops | each with what sends it |
| The wheel's numbers on the unit: the counts a turn is the charting's estimate, the nudge's and the scrub's rates are first values | the counts a turn measured on the next trip; the rest by ear |
| The brake's and start's beat fractions and their lock to the tempo (Colin: "1/4 1/2 instant lock") | with the grid: no deck knows its track's tempo yet |
| The platter's speed a setting (Colin: 33 1/3 "for now") | with settings |
| A set of more than one stem: `load` names one lane | with stems |
| Not heard | |
