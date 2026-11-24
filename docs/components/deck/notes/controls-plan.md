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
| Since, in other plans | the wheel, brake and start, and the brake and start overlay: [jog-plan.md](jog-plan.md). The settings menu's state, which `control.step` holds (open, the tab, the scroll; MENU, a tab touched, the browse encoder): [ui-plan.md](ui-plan.md), "The menu's seam, agreed", the one place it is written |

## What it stands on

| Fact | So |
|---|---|
| The links are built and proven to their far ends on the emulator: a node read as records, the control map and its one decoder, the idle frame written at an open, the outputs call on the power controller's node (`src/deck/links/`) | the thread opens `links.Link`s and feeds `control_map.Decoder`; nothing of the links is written again |
| A link's node takes one reader, and is readable in a poll when a record waits (xz-linux's link spec) | one thread reads every link the controls need, in one ring |
| The map knows two TEMPO sliders (validated) and the browse encoder's turn (a candidate). PLAY, CUE, LOAD and a jog's touch have no charted bytes | KQ1; the charting program (K3) |
| xzii-services reads xzii's notes as saying PLAY, CUE and a jog's touch reach the two jog boards' links, not the panel's (the coordinator, 2026-11-23). Not measured | the thread reads the power controller's link for the sliders and each jog's link for its keys. Which link a control is on is a row of the map, never a case in code |
| A jog board may report its keys only after a set-up frame the stock software sends at its start (xzii-services' caution). The frame written to a jog's link at an open is from the middle of a stock session, not its start (the ledger, Audio/Deck) | the sitting's first check is that our program gets live replies on both jog links; if a key never changes, the stock capture of a start shows the frames that were missing |
| xzii's slider readings, measured on one unit: left 17 at the bottom, 8,130 at rest in the centre, 16,354 at the top; right 15, 7,678, 16,337. Its mapping: within 96 readings of the centre exactly as recorded, then a straight line to 10% at the stop, slower towards the top. Which way is faster was never confirmed (xzii `deck/board.zig:110-114`, `config.zig:412-413`, `ui/Controller.zig:183-197`) | carried as numbers of `config`, each with that source; the direction is one sign, checked at the sitting |
| The analogue outputs released early are loud: 0.7 s and 2.7 s after the kernel's start a clipping transient, about 10 s clean; cause unknown (the deck thread's plan, DI22). Who brings them up and when: Colin, 2026-11-23, asked by the kernel's session, "keep it as it is": the program, through the link driver's call; the driver sends nothing of its own, and xz-linux's link spec stands | this thread brings them up once both decks are in place and a time of `config` has passed since the kernel's start, and takes them down at a stop. The rule stays; the time is the stand-in, to be set from a sitting that records the line at releases 3, 5, 7 and 10 s after a cold power-on, with one warm start against one cold |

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
| `disk` | a `disk.Request` to send the disk thread: a load for a deck, numbered by this thread |
| `outputs` | bring the analogue outputs up, or take them down |

At most a fixed few effects come of one input, held in the result; nothing is queued inside
the function.

| When | Then |
|---|---|
| A TEMPO slider's change, or its level | `tempo` to that deck: the slider's reading as parts a million (below). A level is sent as a change is: a slider is where it stands |
| PLAY pressed, not as a level | `press: play` to that deck. Play or pause is the deck's own rule for a press; PLAY let go sends nothing, since a deck has no use for it until CUE is bound |
| LOAD pressed | a load asked of the disk thread for that deck, with the next of this thread's numbers. What it loads is the disk thread's rule: until there is a browser, the first file of the drive's root that the loader takes |
| A deck's lane says `ready` with the number of the load this thread asked | `load` to that deck, with the lane's `Loaded` and length as published. A deck keeps its tempo across loads, so nothing else is sent |
| A deck's lane says `refused`, or `gone` | nothing is sent to the deck: a refusal is the screen's to show, and a deck whose drive left plays on what is resident |
| A deck's lane is `empty` or `loading` while its deck holds a load | `unload` to that deck |
| Both decks in place (each has published a block) and the time passed, the outputs not yet up | the outputs up, once |
| A stop is asked | the outputs down, once both decks' reports say their phase is done |

The types are the neighbours', agreed 2026-11-23: `engine.Command` is `load`, `unload`,
`press` and `tempo`, with `Button` holding `play` alone until CUE is bound (the deck
thread's `deck-engine-state`); a lane says `empty`, `loading`, `ready`, `gone` or `refused`
of itself in one `rt.Published` a lane, each but the first with the number of the request it
answers, and a request is `load`, `unload` or later `eject` on one ring with this thread its
one sender (the files session's `disk.lane.Said`, `disk.Request`, `disk.Shared`, to come
with its disk thread). A lane is a deck's by `lane.of(deck, stem)`, the files session's.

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
| The direction | towards the top slower, as xzii had it; one sign. The sitting under our own program cannot check it (it shows bytes, not what the stock software makes of them); the stock capture's sitting can |
| Inside the deck's bound | the range is what a slider can ask; `config.deck.tempo_limit_ppm` is what a deck holds any tempo to, whoever sent it. The first is asserted inside the second |

### The thread

`threads/controls.zig`, on the thread frame, in the default class, on the core the disk
thread and the screen share. One wait, in one ring:

| Woken by | Does |
|---|---|
| A link's node readable | reads its records to a fixed count a wake, feeds each to the decoder, each change to `step`. It owns all five links, as xzii's program did: each is opened, and its idle frame written, once; the mixer's and the panel's among them, whose controls have no rule yet |
| A tick, `config.control.tick_ms` | reads each lane's published state and each deck's report, once each, and feeds `step`; opens again a link whose node has gone |
| The frame's stop | feeds `step` the stop, carries out what it says; takes back every poll its ring holds on a link and waits for each to answer; then closes its links and ends. A poll left waiting keeps a link's node open in the kernel past the thread's close of it, and the driver gives a node to one opener: without the taking back, a link opened again at once after the stop was refused about one time in three (found by the thread's own machine case, 2026-11-23) |

It is the one producer on each deck's command ring. A command the ring has no room for is
dropped and counted; a deck owed a tempo is sent the slider's level again at the next tick,
so a dropped tempo heals and a dropped press is a count. What it says of itself is one
published value: for now its counts (changes, commands sent and dropped, controls with no
rule) and each deck's tempo as last sent.

Every turn is bounded by counts of `config`: records a wake, effects an input. Nothing in it
waits but the ring.

### The charting program

`links-chart` (`src/probes/links-chart/`, built): the smallest program that shows which bytes
a control moves, for the sitting and after it for any control the map lacks. A probe, not
part of the deck program and never put in a root image: `zig build probes` builds it for the
deck under `zig-out/probes/`. It is made of the deck program's own links, so what it opens
and reads is what the program does. It is run with the deck program not running.

| | |
|---|---|
| Opens | all five links, as the deck program opens them (`links.Link`: the idle frame written at each open, the power controller's none) |
| Says, a line a record | when (seconds since its start), the link's name, and: for a reply its number and each byte that differs from that link's reply before it, as `place:was>is` (the place as the control map counts it, the bytes in hexadecimal); a link's first reply `whole`; `same` when nothing but the check changed; `bad-check` when the reply fails its check; for a state, `answering` or `not-answering` and why |
| Takes | a line typed on its input as a mark, said with its time: what the operator is about to do |
| Ends | when its input ends or it is sent TERM or INT; then a line a link: replies, how many changed, lost, failed their check |

It decodes nothing and knows no control: a line is what a row of the map is written from,
with one captured reply kept as the witness.

```
     2.040 power reply 2 2:1f>20 3:dc>00
    75.012 mark PLAY, the left deck, three presses
    75.930 jog-l reply 418 6:00>01
```

### The sitting's script

With Colin at the unit, which is running our utility image; xzii-services drives, holding the
`unit` lease, and Colin presses and calls out each control. About twenty minutes.

| Before the first mark | |
|---|---|
| The probe on the unit | copied over SSH into `/tmp` (memory, gone at the next start) and its SHA-256 held against the host's; then run over SSH with no terminal asked for, so the host's typed lines are its marks and its lines are kept in a file on the host. The commands are xzii-services' (`xs unit ssh`), told to this session on 2026-11-23. Nothing is added to the root image for it: the probe is one static program of about 3.3 MB |
| The deck program out of the way | `/run/deck.hold` made, then the deck program sent TERM. It ends with status 0, which the supervisor counts as a stop asked for; while the file is there the supervisor does not start it again, and says so in one line (`src/supervisor/services.zig`; the utility plan alone has the file, `plan.zig`). Checked with `pidof deck` giving nothing. After the sitting the file is removed and the program starts |


| | Colin does | Read after it |
|---|---|---|
| 1 | nothing, for ten seconds | every link `open` and its first reply `whole`; which links are `answering`. What changes at rest (a counter that ticks) is known from here on |
| 2 | turns the left platter a quarter turn, then the right | **the first check**: a `jog-l` reply, then a `jog-r` one, with a byte that moves. If a jog's link gives nothing, stop: the board wants a set-up frame our idle frame does not hold, and the stock capture of a start is where it is read |
| 3 | PLAY on the left deck: three presses a second apart. Then the right | the link, the place and the bit that is set while it is down |
| 4 | LOAD 1, three presses; LOAD 2 | the same |
| 5 | CUE left, three presses each held a second; CUE right | the same, for when CUE is bound |
| 6 | a hand on the left jog's top and off, three times, not turned; the right | the touch, for the wheel |
| 7 | the browse encoder pressed three times, then turned five clicks each way | its press; its counter's step and sign (a candidate row today) |
| 8 | each TEMPO slider to its top, its centre, its bottom, its centre | each slider's bytes at its stops and at rest, against xzii's numbers, on this unit |
| 9 | everything in 3 to 7 once more, in another order | the held-out repeat a row needs before it is called validated |

Each step is typed as a mark before it is done. Afterwards the rows for PLAY and LOAD are
written from the log, each with its standing, and one reply is kept as the witness.

## Steps

Each is a branch handed to the coordinator with what ran.

| | Step | Shows it works | Needs |
|---|---|---|---|
| K1 | This note | the coordinator's review; the deck thread's and the screen's sessions' word on the function's shape | |
| K2 | `control/tempo.zig`; `config.control` | pure tests: the hold, the first step past it, each side to its stop and past it, a slider moved up never speeding its deck over every reading, each slider's own numbers | **built**. The assertion that its range is inside the deck's bound joins it with K4, when `config.deck.tempo_limit_ppm` is on `main` |
| K3 | `links-chart` | pure tests of its lines; a machine case: the runner moves a slider's bytes at the power controller's far end and sends the left jog a reply, and the probe's lines name the bytes that changed, each after the mark typed before it | **built** |
| K4 | `control/step.zig` | pure tests: every row of the table above, a level never a press, a control with no rule counted | **built**: a slider's tempo, PLAY, the outputs; LOAD as a numbered load asked of the disk thread, a deck sent its load on its lane's `ready` with that number and no other, an unload when the lane holds nothing to play. `Control.play` and `Control.load` have no row in the map until the sitting |
| K5 | `threads/Controls.zig` | a machine case in the area `far`: the runner moves a slider at the power controller's far end and that deck's ring holds the tempo, the other's nothing; the outputs up when the decks have published and the time has passed; down at the stop. A system test of what it carries out with no thread running: LOAD as a request on the disk thread's ring and its wake, a ready lane as a load on the deck's ring, a full ring's tempo sent again | **built**, started by its tests. It is handed each deck's ring and report and the disk thread's ring, wake and lanes' states, and joins the program's start when those are placed there (the deck thread's DS5; the loader's `Disk.Shared`). No machine case presses LOAD or PLAY until the map has their rows |
| K6 | The rows for PLAY and LOAD, on whichever links they are; the outputs | pure tests on the map; the `far` case pressing them | the sitting (K3), or KQ1's stand-ins |

K2 and K3 need nothing that does not exist. With K5 the controls join the deck thread's DS8,
the goal on the emulator.

What is left of the runtime after this and the deck thread's DS5 (the arena's memory reserved
and locked, the threads' start and stop in one order, the counts published as stats) is
ordered once DS5 is on `main`: most of it is in DS5 as that plan writes it.

## Questions for Colin

| | Question | What is known | Proposed |
|---|---|---|---|
| KQ1 | What PLAY and LOAD are until the sitting charts them (the deck thread plan's DQ2) | no byte is known for either. K3 makes the sitting under our own program ready | **Answered, Colin, 2026-11-23, to the deck thread's session: "In a test this can be a unit test. e2e should receive the input, but mocks are fine if they replicate the api.."** So nothing stands in inside the program. The step's rules for PLAY and LOAD are pure tests now; the end-to-end case presses them at the links' far ends, where the runner answers as the control surface does, once the sitting has given their bytes |
| KQ2 | Which way a TEMPO slider is faster | xzii took the top for slower and never confirmed it; our own sitting cannot show it | as xzii, corrected when the stock software is captured with a slider moved |
