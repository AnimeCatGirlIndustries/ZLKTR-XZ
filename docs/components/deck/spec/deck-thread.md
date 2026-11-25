# deck: a deck's thread

## Purpose

The one thread that makes a deck's sound. This file specifies what is built, under
`src/deck/threads/`: the thread's turn (`deck.zig`) and what it is at with its device
(`deck_phase.zig`); and its place in the program's start and stop (`app/lifecycle.zig`),
[below](#in-the-program). Its machine tests also start it alone, as the program does.

What it joins is specified elsewhere: [a deck's state](deck.md), [its block](engine.md),
[its device](audio.md), [the arena](arena.md).

## Interfaces

| | Is |
|---|---|
| `deck.Shared` | what every other thread reaches of a deck, placed once and never moved: its command ring (one producer), its published report, its published counts, and the controls' published surface it reads |
| `deck.Of(A)` | a deck's thread over an arena of type `A`: `init(which, shared, arena)`, `start()`, `stop()` |
| `deck.name(which)` | `deck-1`, `deck-2`: the thread's name in the kernel |
| `deck_phase.State`, `turn`, `after`, `waits` | the phase, [below](#the-phase) |

It runs on the audio core at the deck threads' priority (`board.cores.audio`,
`board.fifo.deck_thread`), in the frame every thread is started in (`app/Thread.zig`). It
is in place when its device is prepared and its ring made.

## Behaviour

### A turn

| | Step | Bound | Calls the kernel |
|---|---|---|---|
| 1 | The one wait, in the thread's ring: the device ready for a block; or, with the stream suspended, `config.audio.retry_ms` | [below](#the-waits-bound) | one |
| 2 | The clock; whether a stop is asked; the turn the phase names | | one clock read |
| 3 | What the deck learns, each applied (`engine.deck.next`), its cut and what its platter did counted: its own jog's records read, never waiting, each into its tracker (`jog/tracker.zig`) and its edges applied; the controls' surface read once, applied when it changed; commands taken from the ring | `config.deck.jog.records_a_turn`, 16, then one surface, then `config.deck.commands_a_turn`, 16; the rest wait a block | one read a record, and while the jog's node is not open, one open a `config.deck.jog.reopen_ms` |
| 4 | The deck's block made (`engine.deck.render`), its step from the platter's state and the tracker at the turn's wake less `config.deck.jog.look_back_ms`, and turned into the device's words at the phase's level (`words.make`), clips counted | the block's own | |
| 5 | The write. After an underrun: one prepare, and the same block written once more | one write, or two and a prepare | one to three |
| 6 | The device's status: its stream, its last period's end | | one |
| 7 | The report published; the counts, when one has moved | one copy of 72 bytes | |
| 8 | The clock: the turn's cost counted when over `config.audio.turn_budget_us`, and the longest kept | | one clock read |

The jog's node is the deck's own (D44, D55): opened for reading at the thread's start, the
node's one reader, while the controls thread writes the jog's display to it write-only. When
it is not there, or goes, it is tried again every `config.deck.jog.reopen_ms`, and meanwhile
the platter is as a link not answering: the deck plays on under its motor. Its replies read,
its gaps, its losses and its opens are counted.

An empty deck and a stopped one make their block of silence by the same turn. The deck
moves only by a block the device took: a block refused (no room, a stream suspended) is
made again from the same place.

### The phase

One union, `deck_phase.State`, whose tag is the report's `phase`; `turn(state, stop asked)`
names what a turn does and `after(state, what the device said, an edge seen)` gives the
next. Both pure.

| Phase | The turn | Leaves by |
|---|---|---|
| `running` | the deck's block, at a level of 1 | the device says the stream is suspended: `suspended`. A stop asked: `fading`. What it cannot go on from: `failed` |
| `suspended` | after the wait, the device prepared; nothing written, the deck held | prepared: `trying`. A stop asked: `done` |
| `trying` | silence written, the deck held | a period of the new stream has ended: `running`. Suspended again: `suspended`. A stop asked: `done` |
| `fading` | the deck's block at a level that falls in a straight line over `config.audio.fade_blocks` blocks, then `config.audio.periods` blocks of silence | the last written: `done`. Suspended: `done` |
| `done`, `failed` | the thread returns: as asked, or as failed | |

A stream is suspended by the card's driver when no period ended for eight of them: a link
whose clock is away, and, on the emulator's machine, a machine that stood still as long
with the clock running. The thread cannot tell them apart and need not: it prepares after
`config.audio.retry_ms`, 20 ms, and plays on when a period ends; while a clock is truly
away it is suspended again and again, about every forty milliseconds, the deck's place
held throughout.

The blocks of silence after a fade are there because of
[what lies beside a stream's edge](audio.md#what-lies-beside-a-streams-edge): what the card
plays once the stream is written no more is its buffer, which is then silence.

### The wait's bound

| Phase | Waits on | Woken within |
|---|---|---|
| `running`, `trying`, `fading` | the device, in the ring | a period, 2.9 ms; or, the link's clock gone, the driver's 8 to 12 periods. No timer of the thread's own |
| `suspended` | a timer in the ring | `config.audio.retry_ms` |

So a stop is taken within the driver's 35 ms in any phase. A driver that neither wakes the
thread nor suspends the stream is the kernel's fault, and the program's beat is to be tied
to the decks' reports so that it is the watchdog's (the plan, the start and stop).

### What it counts

`engine.report.Counts`, published when one has moved: each cut by its kind, blocks moved
onto a whole frame, held steps, blocks and frames not resident, clipped samples,
underruns, suspensions, blocks with no room, turns over budget, the longest turn, and the
turns made with their time all told (a mean). The counts move every turn; the program's line
for a deck, with every count by name, is said at the beat when a cut, a count of trouble or
the longest turn has moved: so a cut is in the log to the second it was made in (Colin,
2026-11-23: cuts stay exact, "count them and log where they happen").

### In the program

`lifecycle.run` starts both decks' threads after the disk thread and before the controls
thread, each waited for until its device is prepared, and before any thread exists it
locks the memory the process has: its code, its data and what the threads share, a deck's
`Shared` among them. The arena is mapped after the lock and is not locked: its pages are
had as the disk thread fills them, and a deck reads only what was filled. A thread with a
deadline has every page of its stack written by the frame before it is put in its class
(`app/Thread.zig`); the kernel is built without swap (`CONFIG_SWAP` unset), so an
anonymous page once present stays: a thread's stack is never paged out, locked or not.

The disk thread is told where each deck publishes its report, and reads its playhead
there. The controls thread is handed each deck's ring and report.

The program beats to the supervisor while both decks go on: at each beat each deck's
report must have moved since the last, or there is no beat, and a deck's thread that has
ended by itself ends the program with status 4 (audio). What a deck has counted is said
in the log by the program's own thread, when a count moves.

The stop: both decks asked to stop, so that they fade together; the controls thread,
which waits for both to say `done` and takes the outputs down; the decks waited for; the
disk thread last.

## Limits and budgets

| Rule | How it is met |
|---|---|
| A constant bound | every step of a turn is a count: the table above |
| No allocation | none: its memory is its stack and what was placed for it before it started |
| One wait | the ring's; the device never waits, and nothing is locked |
| No log in a turn | what it has to say is its report and counts; it logs when it cannot start and when it ends as failed |
| Nothing shared but `Shared` | the deck's state, the phase and the device are the thread's alone |

What a turn costs on the unit, read by the measuring program (`measure 20000`, src/measure/
turn.zig) on 2026-11-23: both decks' threads on the card at two periods of 128 frames, the
deck program held, a tone played, 20,000 turns a reading (58 s), image
zlktr-utility-7bc21632125d, by xzii-services:

| The deck at | Mean turn, deck 1 / deck 2 | Longest turn | Over 1,000 us | Underruns, suspensions |
|---|---|---|---|---|
| its own speed (the track's frames copied) | 89 / 90 us | 160 / 164 us | 0 | 0 |
| +8% (the sinc engine between frames) | 219 / 222 us | 300 / 368 us | 0 | 0 |
| -8% | 210 / 211 us | 297 / 264 us | 0 | 0 |
| twice its speed (the tempo's limit) | 319 / 320 us | 396 / 451 us | 0 | 0 |

So both decks' turns at the tempo's limit take about 640 us of a period's 2,902 us on their
one core, 850 us at the worst seen, and the budget of 1,000 us a turn was never met. The
wheel's faster steps (to 8) and stems are not in these readings. Started by the program
itself on the unit, both decks writing silence, the means were 47 and 63 us. On the
emulator a cost means nothing.

## How it is checked

| Kind | Checks |
|---|---|
| Pure, in the `deck` binary | the phase: running, a block lost for want of room, a suspension through its wait, its prepare and its silence to running, the fade's blocks each beginning where the last ended and ending at nothing, then the buffer's silence, then done; a stop asked of a deck not heard; what ends the thread as failed |
| Machine, `deck-machine`, the runner at the far end of the links, an arena of a few pages filled by the test | an empty deck's thread writes its link silence, says where its device is, and stopped is done; a track of a 1 kHz tone loaded and played is heard at 1 kHz at its level, at 1,080 Hz with the tempo 8% up and 920 Hz with it 8% down, each to within half a hertz; PLAY again is silence with the playhead where it was, and PLAY once more goes on from there; each cut counted by its kind and nothing starved or clipped; a link whose clock is held is a deck that says suspended and holds its place, and plays on when the clock is back; both decks' threads at once, one silent and one playing, each on its own link |

A machine case waits for what the deck says of itself, never for a time, and judges a take
over a run of blocks the deck's own counts say no stall fell in.

What a take near a track's end holds. At a step of exactly one frame from a whole frame the
block is the track's frames, and its last frame is followed by silence. At any other step
the sinc engine filters across that cut, reading silence past the end, and the blocks
around it ring: a 1 kHz tone at half of full scale cut off at +8% peaked 11% over its
level in its last blocks (seen on the emulator, 2026-11-23). It is the kernel's answer to a
cut with no band limit, not a fault, and a real track ends in silence. So a case's track
is longer than the case plays it for (forty seconds), and a track that runs out fails the
case by name rather than being judged as the tone.

## Decisions

| Decision | Because |
|---|---|
| The thread decides nothing | every decision is a pure function tested without a device: `engine.deck`, `deck_phase`, `words` |
| The deck moves only by a block the device took | a suspended stream holds the deck's place with no rule of its own, and a block lost for want of room is not skipped |
| One prepare and one more write after an underrun, in the turn | the stream is back a block later; more than that would be a loop in a turn |
| A short wait before a suspended stream is prepared, not xzii's second | on the emulator a suspension is usually a stall that is already over; on the unit a clock that is away is found away again at the cost of a prepare and two blocks every forty milliseconds |
| A stop is the thread's frame's word, read once a turn | the command ring has one producer, the thread that sends a deck its controls |
| The arena's type is a parameter | the thread's tests fill an arena of a few pages; the program's decks read the deck's |

## Gaps

| Gap | |
|---|---|
| A hung deck is seen by the beat a period late at the most, and the watchdog does the rest; how long that is on the unit is the inventory's decision 15 | |
| A turn's cost at the wheel's faster steps and with stems, on the unit | with the wheel; with stems |
| Two periods held for ten minutes with the whole program running (the draw thread, the controls, a stick read) and both decks playing: the readings above held them for four minutes a deck with the program held | the plan's DM3, which waits for LOAD and PLAY in a root |
| Not heard on the unit | |
