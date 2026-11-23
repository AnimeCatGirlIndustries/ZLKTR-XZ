# deck: a deck's state, what it is sent and what it says

## Purpose

What a deck is between its thread and everything else. This file specifies what is built,
under `src/deck/engine/`: the one union a deck is sent and its ring (`command.zig`), a
deck's state and the three things done to it (`deck.zig`), and what a deck says of itself
and counts (`report.zig`). All of it is pure, and nothing in the program calls it yet: the
deck's thread, which holds the state, takes the commands and publishes the report, is
[the deck thread's plan](../notes/deck-thread-plan.md)'s DS5. The block a deck is made
into is [the engine](engine.md)'s.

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

A case is here when something sends it. CUE, and a button let go, arrive with the control
that is bound to them.

### A deck's state

`deck.Deck`: the tempo last sent, and a track: `empty`, or `loaded` with the set's stems,
its length, where the next block starts, and its transport (`stopped` or `playing`). Held
by the deck's thread alone; 64 bytes at most, asserted.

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

`report.Counts`: a deck's cuts by kind (a start, a stop, a track taken from under a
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
| `press` PLAY | stopped | plays from the playhead | a start |
| `press` PLAY | playing | stops, the playhead kept | a stop |
| `press` PLAY | empty | nothing | |
| `tempo` | any | the deck's tempo from the next block | |

### Cuts

Every edge of the transport is a cut on the frame: a start begins at its speed and its
level, a stop ends there. Decided by Colin: in xzii (its audio spec, Decisions: "Nothing
but a switch-off fades"), and on 2026-11-23, of a cue, "no ramp, if something is a cue, it
starts playing from there", and of the click a cut can leave, that cuts stay exact, are
counted, and a filter is added only where one is heard on the unit. So a block is made at
one step, the same at its start and its end, and each cut is counted by its kind. A step
that moves in a line inside a block is the wheel's and a brake's and arrives with them.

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

A deck does not wait for audio and asks the arena nothing: a load reaches it when its lane
is `ready`.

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
| The program does not start a deck's thread yet ([the thread](deck-thread.md)) | the plan's next step |
| CUE, a held button, loops, the wheel and a step that moves inside a block | each with what sends it |
| A set of more than one stem: `load` names one lane | with stems |
| Not heard | |
