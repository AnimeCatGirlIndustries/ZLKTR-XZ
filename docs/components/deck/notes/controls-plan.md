# The controls: the smallest thread and controller the first goal needs

A short plan, by the session the coordinator gave the controls side on 2026-11-23, to stand
unless Colin says otherwise. A proposal: nothing in it is built. It is the deck thread
plan's DS7 ([deck-thread-plan.md](deck-thread-plan.md)), which leaves that plan's list, and
the first part of the prototype plan's P13 and P14.

The goal, Colin to the coordinator, 2026-11-23: "I want to load file from a drive, load into
a deck, press play sound comes out with temp adj changing the pitch. UI can be extremely
limited. Track, and stretch goal of wave form, scroll. Play again pauses. If we get this, we
have this basics."

Its ids are its own: `K` a step, `KQ` a question for Colin.

## What it covers, and where it stops

| | |
|---|---|
| In | A TEMPO slider made a tempo. PLAY made play or pause. LOAD made a load of the lane the disk thread has published as ready. The analogue outputs brought up and taken down. One pure function that decides all of it, and the thread that feeds it and carries out what it says. The smallest program that charts the controls not yet charted |
| Not in | A bindings table, MIDI, the browse encoder, a second view, a touch (the screen's plan, U8, adds its half to the same function), the wheel (the deck thread's, after P0), CUE, anything a second deck needs beyond what falls out of two decks through one path |
| Not in, others' | `engine.Command` and its ring (the deck thread's DS2); a lane's published state (the files plan's T7); the start that makes the rings and starts the threads (the deck thread's DS5) |

## What it stands on

| Fact | So |
|---|---|
| The links are built and proven to their far ends on the emulator: a node read as records, the control map and its one decoder, the idle frame written at an open, the outputs call on the power controller's node (`src/deck/links/`) | the thread opens `links.Link`s and feeds `control_map.Decoder`; nothing of the links is written again |
| A link's node takes one reader, and is readable in a poll when a record waits (xz-linux's link spec) | one thread reads every link the controls need, in one ring |
| The map knows two TEMPO sliders (validated) and the browse encoder's turn (a candidate). PLAY, CUE, LOAD and a jog's touch have no charted bytes | KQ1; the charting program (K3) |
| xzii-services reads xzii's notes as saying PLAY, CUE and a jog's touch reach the two jog boards' links, not the panel's (the coordinator, 2026-11-23). Not measured | the thread reads the power controller's link for the sliders and each jog's link for its keys. Which link a control is on is a row of the map, never a case in code |
| A jog board may report its keys only after a set-up frame the stock software sends at its start (xzii-services' caution). The frame written to a jog's link at an open is from the middle of a stock session, not its start (the ledger, Audio/Deck) | the sitting's first check is that our program gets live replies on both jog links; if a key never changes, the stock capture of a start shows the frames that were missing |
| xzii's slider readings, measured on one unit: left 17 at the bottom, 8,130 at rest in the centre, 16,354 at the top; right 15, 7,678, 16,337. Its mapping: within 96 readings of the centre exactly as recorded, then a straight line to 10% at the stop, slower towards the top. Which way is faster was never confirmed (xzii `deck/board.zig:110-114`, `config.zig:412-413`, `ui/Controller.zig:183-197`) | carried as numbers of `config`, each with that source; the direction is one sign, checked at the sitting |
| The analogue outputs released early are loud: 0.7 s and 2.7 s after the kernel's start a clipping transient, about 10 s clean; cause unknown (the deck thread's plan, DI22, DQ5) | brought up by this thread, once both decks are in place and a time of `config` has passed since the kernel's start |

## The design

### One function

`control.step(state, input) Effects`: the only writer of the controller's state (zlktr-core's
review, R21), as the screen's session and the deck thread's agreed its shape. Pure: the
thread's body is the only place a link is read, a ring pushed or a call made.

| Input | Is |
|---|---|
| `control` | one change of the control map's decoder: which control, its value, when, and whether it is the control as it stands (a link's first reply, or the first after replies were lost) |
| `lane` | a deck's lane as the disk thread last published it: not ready, or ready with its load and its length |
| `decks` | whether both deck threads are in place, from their reports, and the time since the kernel's start: what the outputs wait for |

| Effect | Is |
|---|---|
| `deck` | a deck and the `engine.Command` to send it |
| `outputs` | bring the analogue outputs up, or take them down |

At most a fixed few effects come of one input, held in the result; nothing is queued inside
the function.

| When | Then |
|---|---|
| A TEMPO slider's change, or its level | `tempo` to that deck: the slider's reading as parts a million (below). A level is sent as a change is: a slider is where it stands |
| PLAY pressed, not as a level | `press: play` to that deck; let go, `release: play`. Play or pause is the deck's own rule for a press (the prototype plan's press table) |
| LOAD pressed while the deck's lane is ready | `load` to that deck, with the lane's `Loaded` and length as published |
| A lane's state changes to not ready while its deck holds a load of it | `unload` to that deck |
| Both decks in place and the time passed, the outputs not yet up | the outputs up, once |
| A stop is asked | the outputs down, after the decks have faded (the deck thread's phase) |

A control the function has no rule for changes nothing and is counted. A control as a level
never presses: after a gap in a link's replies a key held is not a key pressed.

### A slider as a tempo

`control/tempo.zig`, pure, in whole numbers: a slider's 14-bit reading to parts a million of
the track's own speed, 0 as recorded.

| Rule | |
|---|---|
| The hold | within `config.control.tempo_hold` readings of the slider's centre: exactly 0, so the deck's step is exactly the track's and its block copies frames |
| Either side | a straight line from the hold's edge to `config.control.tempo_range_ppm` at the slider's stop, and held there past it |
| Each slider its own | bottom, centre and top are a slider's, of `config`, as measured |
| The direction | towards the top slower, as xzii had it; one sign, to check at the sitting |

### The thread

`threads/controls.zig`, on the thread frame, in the default class, on the core the disk
thread and the screen share. One wait, in one ring:

| Woken by | Does |
|---|---|
| A link's node readable | reads its records to a fixed count a wake, feeds each to the decoder, each change to `step` |
| A tick, `config.control.tick_ms` | reads each lane's published state and each deck's report, once each, and feeds `step`; opens again a link whose node has gone |
| The frame's stop | feeds `step` the stop, carries out what it says, closes its links, ends |

It is the one producer on each deck's command ring. A command the ring has no room for is
dropped and counted; a deck owed a tempo is sent the slider's level again at the next tick,
so a dropped tempo heals and a dropped press is a count. What it says of itself is one
published value: for now its counts (changes, commands sent and dropped, controls with no
rule) and each deck's tempo as last sent.

Every turn is bounded by counts of `config`: records a wake, effects an input. Nothing in it
waits but the ring.

### The charting program

`links-chart`: the smallest program that shows which bytes a control moves, for the sitting
and after it for any control the map lacks. A probe (the inventory's `probes/`), not part of
the deck program, run from a shell on the utility image with the deck program held.

| | |
|---|---|
| Opens | all five links, as the deck program opens them (`links.Link`: the idle frame written at each open, the power controller's none) |
| Logs, a line a record | the link's name, the record's time and number; for a reply, each byte that differs from that link's reply before it, as its place, what it was and what it is; for a state, the device answering or not and why. A link's first reply is logged whole |
| Counts, printed at its end | replies and losses a link, and failed checks |
| The sitting's first check | both jog links giving live replies: a byte that moves when a platter turns |
| Then | each control alone, named, from rest and back, twice: the takes of the prototype plan's "The sitting" |

It decodes nothing and knows no control: what it logs is what a row of the map is written
from, with one captured reply kept as the witness.

## Steps

Each is a branch handed to the coordinator with what ran.

| | Step | Shows it works | Needs |
|---|---|---|---|
| K1 | This note | the coordinator's review; the deck thread's and the screen's sessions' word on the function's shape | |
| K2 | `control/tempo.zig`; `config.control` | pure tests: the hold, the first step past it, each side to its stop and past it, a slider moved up never speeding its deck over every reading, each slider's own numbers | **built**. The assertion that its range is inside the deck's bound joins it with K4, when `config.deck.tempo_limit_ppm` is on `main` |
| K3 | `links-chart` | a machine case: the runner changes a byte at a link's far end and the line says which | the coordinator's word on a probe's place in the build and the image |
| K4 | `control/step.zig` | pure tests: every row of the table above, a level never a press, a control with no rule counted | `engine.Command` on `main` (the deck thread's DS2); the name and place of a lane's published state (the files session) |
| K5 | `threads/controls.zig` | a machine case in the area `far`: the runner moves a slider and a deck's ring holds the tempo | K4; the frame's default class (the files plan's T1); the start that makes the rings (the deck thread's DS5) |
| K6 | The rows for PLAY and LOAD, on whichever links they are; the outputs | pure tests on the map; the `far` case pressing them | the sitting (K3), or KQ1's stand-ins |

K2 and K3 need nothing that does not exist. With K5 the controls join the deck thread's DS8,
the goal on the emulator.

What is left of the runtime after this and the deck thread's DS5 (the arena's memory reserved
and locked, the threads' start and stop in one order, the counts published as stats) is
ordered once DS5 is on `main`: most of it is in DS5 as that plan writes it.

## Questions for Colin

| | Question | What is known | Proposed |
|---|---|---|---|
| KQ1 | What PLAY and LOAD are until the sitting charts them (the deck thread plan's DQ2) | no byte is known for either; the coordinator is proposing a sitting under our own program, which K3 makes ready | the sitting first. If the goal is wanted on the emulator before it, two stand-ins said to be such and removed with the rows: a ready lane loads to its deck at once, and a touch anywhere on the screen is PLAY. A stand-in is a workaround, so it is asked |
| KQ2 | Which way a TEMPO slider is faster | xzii took the top for slower and never confirmed it | as xzii, corrected by the sitting's take of a slider with a track playing |
