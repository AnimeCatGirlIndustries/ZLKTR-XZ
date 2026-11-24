# The deck thread: what it owns, what it is held to, and the order of work

Working notes of the deck thread's session, which Colin gave it to on 2026-11-23. A
proposal: nothing in it is built, and nothing in it is decided unless it says who decided
it. What is built will be specified in `docs/components/deck/spec/`, written with the code.

Colin, 2026-11-23, to this session: the deck thread "renders frames to the dac, and has very
tight timing and processing budgets. It reads off the jo[g] wheel and anything else
signaling changing the rendering parameters, sets, rerenders, and feeds frames. It needs to
have constant time and memory usage, no blocking or allocating on hot paths, side effects
are isolated and have an explicit api, and know the lifecycle of each object. We don't need
to copy the xzii implementation. [...] A well defined data model that is defined once. [...]
The main goal is a proof of concept of load track, preprocessed into cache[], press play
hear song and hear pitch change when adjusted the tempo slider."

Its ids are its own: `DI` an issue found, `DS` a step, `DM` a number to measure, `DQ` a
question for Colin. `P`, `F`, `Q` and `M` are the [prototype plan](prototype-plan.md)'s,
`S` and `C` the [sinc plan](sinc-plan.md)'s, `T` the [files plan](files-plan.md)'s, `U` the
[screen's](ui-plan.md), `R` zlktr-core's review of xzii (`docs/review.md` there).

## The answers, as things stand

| Asked | Answer |
|---|---|
| Is there a deck thread | No. `engine.block.make` (a set's stems read from the arena, summed, resampled to 128 frames) is built and nothing calls it. There is no audio out, no deck state, no command, no report, no thread body, and the program is one thread that beats and stops |
| Are "all the basic components there" | The two hard ones are: the sinc engine and the arena, both built, reviewed and pure. Four things the proof of concept needs do not exist: audio out with the deck thread's body (this plan), the deck's state and what crosses its boundary (this plan), the disk thread that fills the arena from a file (the files plan's T4 to T7, in work), and a thread that reads the TEMPO slider and sends a deck its tempo (nobody's; DS7) |
| What blocks the proof of concept that is not code | PLAY and LOAD have no charted bytes: the control map knows two TEMPO sliders and the browse encoder's turn. Until the sitting at the unit (P0) there is no physical control to press (DQ2) |
| How soon can a pitch be heard to move | On the emulator, at DS6, with no disk thread and no control surface: a machine test fills a lane of the arena with a tone through the arena's own calls, sends the deck its commands on its ring, and reads the pitch at the emulator's sound path. On the unit, at DS9 |

## What this covers, and where it stops

Settled with the coordinator and with the prototype plan's author on 2026-11-23: the
prototype plan's P2, P3 and the deck threads' share of P1 are this session's, and nobody
else has started them. Asked of Colin all the same (DQ1).

| | |
|---|---|
| In | The deck thread's body. Audio out: the kernel's PCM device. The deck's state, the one union it is sent and what it publishes (P3). The part of the program's start and stop that places the decks' memory and starts and ends their threads. The numbers it is held to and the program that measures them |
| In, because the proof of concept cannot run without it and nobody holds it | The smallest controls thread: the power controller's link read, a TEMPO slider made a tempo, a press made a command, a published `ready` lane made a load (DS7). To be handed to whoever takes P13 and P14 whole, if Colin gives them to another session (DQ1) |
| Not in: the sinc session's | `src/deck/dsp/`, `src/deck/sinc/`, `src/deck/engine/block.zig`. This plan calls `block.make` as it is and asks one thing of it, only if a measurement says so (DI10) |
| Not in: the arena's session | `src/deck/arena/`. A deck reads it through `block.make` and by no other call |
| Not in: the files session's | The disk thread, the loader, the stick, the containers. The seam is two values: what a deck publishes of its playhead, and how a load reaches a deck ([the seams](#the-seams-in-the-words-each-neighbour-is-asked-to-agree)) |
| Not in: the screen's session | The scene, the display, the draw thread. The seam is the report |
| Not in: later | The wheel (P5: it needs the sitting and the sinc plan's S6), CUE beyond its place in the union, hot cues, loops, slip, the timing thread, stems beyond a count of one. Each is an added case, and [what is kept open](#what-is-kept-open) says where |

## What was read

This repository at `3213c61`, read whole where it bears: `src/deck/app/`, `engine/`, `sinc/`
(interfaces), `arena/` (interfaces), `links/`, `timing/report.zig`, `config.zig`,
`src/board/`, `src/os/`, `zbuild/tests.zig`, and every plan and spec under
`docs/components/deck/`. zlktr-core's `src/rt/` and `docs/spec/realtime.md`, and its
review's R4, R15, R16, R20, R23, R24, R26, R29.

By two reading agents, whose files and lines have not each been opened again (a session
that builds on one checks it first): xzii at `bfd982e7` (`deck/runtime/DeckThread.zig`,
`deck/audio/`, `deck/engine/`, `runtime/Runtime.zig`, and its audio, runtime and timing
specs); xz-linux's `xz/docs/audio/spec/README.md` and `notes/`; xz-emu's `README.md` and
`docs/spec/`. Nothing was built or run for this plan.

## What it stands on

### The card, as the kernel's audio spec states it

| Fact | Value | Standing |
|---|---|---|
| The card | found by its id, `ALPHATHETAD810`, never by number. Device 0 is deck 1's playback, device 1 deck 2's | on the unit |
| What it takes | 44,100 Hz, `S24_LE` (a 32-bit word holding 24 bits), 2 channels, interleaved. Anything else is refused at `hw_params` | on the unit |
| Periods | any whole number of frames from 8; at least 2 a buffer; a buffer of 65,536 frames at most; nothing rounds the period | source and unit |
| The pointer | moves once a period, at the DMA's interrupt. A delay read between two interrupts is up to a period old | source and unit |
| Stamps | `CLOCK_MONOTONIC`, the time the last period ended; nothing before the first | source and unit |
| The two links | one clock: 51 us apart over 120 s. 44,100.4 Hz by the SoC's clock, 8 to 11 parts a million fast with warmth | measured on the unit |
| An underrun | `EPIPE`; `PREPARE` recovers | unchanged kernel behaviour |
| A link whose clock has stopped | the driver suspends the stream 8 to 12 periods after the last interrupt (23 to 35 ms at 128 frames): `POLLERR`, a write gives `ESTRPIPE`, `PREPARE` brings it back, and it is suspended again while the clock is away | shown on the unit under xzii's program |
| The status and control pages mapped | offered by the driver | read in source only, **never run on the unit** |
| A write through io_uring | refused by the kernel's PCM file (`EINVAL`), on the emulator and the unit | xzii's runtime spec |

### What xzii measured on the unit, for scale

Its deck thread, on core 3 at FIFO 80, a block of 128 frames (2,902 us):

| | Mean | Worst |
|---|---|---|
| The audio interrupt to the deck thread running, the interrupt on core 3 at FIFO 85 | 55 to 60 us | 100 to 150 us; about 250 us with a stick being read |
| A deck's whole turn, one lane read by a straight line | 80 us | 194 us |
| The same, eight lanes | 334 to 348 us | 530 us |
| The conversion to the device's words, a block | 24.7 us | 45 us |
| A read of the clock | 2.2 us | 23 us |

Runs of two minutes at 4 periods and at 2 had no underrun with one and four lanes; eight
lanes at 2 periods on the shared core underran twice in 100 s. The default stayed 4 (512
frames, 11.6 ms); the ten-minute run at 2 waited on Colin. The stock software ran 64
frames by 2. **None of it is a measurement of this program**: the sinc engine's block is
estimated at 80 to 160 us at a speed up to 1 and 330 to 660 us at 4 and above (the sinc
plan, from counts), and has never been timed.

### The emulator

The machine has the real card. Its far end counts frames in the guest's time, streams what
each link was sent as 20-byte records on a socket of the run's directory once QMP's
`capture` is set, and stops and restarts a link's clock by `clock-1` and `clock-2`. There
is no file of sound. It proves what is right and never how long it takes: the guest can
stand still for 35 to 57 ms, and xzii saw an underrun a deck in four minutes on a loaded
host.

## Issues and gaps found

In what is on `main` here:

| | Finding | Evidence | So |
|---|---|---|---|
| DI1 | The program locks no memory. `lifecycle.run` never calls `os.sched.lockAllMemory`, and a thread's stack is first touched by whatever first runs deep on it: for a deck thread that is the block at the greatest step, the first time a wheel is spun | `src/deck/app/lifecycle.zig`; `src/os/sched.zig:46` has the call and nothing calls it | the start locks all memory before a thread exists, and the frame touches a real-time thread's whole stack before it says it is in place. Checked by counting the thread's page faults over its turns: none (DS5) |
| DI2 | A stop has two ways and one of them cannot work. The prototype plan's `Command` has a `stop` case, and the frame has `askToStop`. The ring is one producer to one consumer, the controls thread is the producer, and the stop is asked by the main thread | `rt.Ring`'s contract; `app/Thread.zig:135` | one way: the frame's word, read once a turn. `Command` has no `stop` |
| DI3 | Nothing wakes a body that waits. The frame's `join` is unbounded and says a thread's own waits are bounded by its owner, so every wait of the deck thread needs a stated bound | `app/Thread.zig:164` | [the wait's bound](#the-wait-and-its-bound) in each phase; and the program's beat is tied to the decks' progress, so a deck thread that hangs all the same is a watchdog reset, not a silent machine (DS5) |
| DI4 | Two documents say differently how a deck learns of a load: the prototype plan sends it a `load` command carrying the handle; the files plan says a lane's published state "is all any other thread hears" | prototype plan, The engine; files plan, A lane's life | both hold, in one route: the disk thread publishes the lane; the controls thread reads `ready` and sends the deck `load` with the handle and the length. A deck reads nothing of the disk's ([the seams](#the-seams-in-the-words-each-neighbour-is-asked-to-agree)) |
| DI5 | The playhead a deck publishes for the loader has no form: the sinc plan's C6 asks for its speed, the files plan reads it every tick, the arena's session adds that it must name its load | sinc plan C6, C7; files plan, The thread, step 3 | three fields of the report: the load, the position, the signed step |
| DI6 | `timing/report.zig` is a second published value a deck would write every block beside its own report | `src/deck/timing/report.zig` | one published value a deck: the timing part stays the type it is, defined where it is, and is a field of the report |
| DI7 | `links.Reader.next` loops until the node is empty | `src/deck/links/Reader.zig:48`; F12 | bounded to a count a turn in the change that first reads a link on a deck thread (the wheel, not this plan's line) |
| DI8 | The supervisor's emulator plan starts the deck program with `--tone`, which the program does not read | `src/supervisor/plan.zig:320`; state.md, "Known and left" | it goes with DS5. There is no tone in the program: a tone is a test's, put in the arena by the test |
| DI9 | The block's working memory is 27 KiB on the caller's stack, on a core whose first-level cache is 32 KiB and is shared by both decks' threads in turn | engine spec, Gaps | first on the list to measure (DM2). If it is too much the three spans become each deck thread's own locked memory, handed in: asked of the sinc session then, with the call's result unchanged |
| DI10 | Both decks' threads share core 3 at one priority, and the two devices wake them 51 us apart: the second deck's block waits out the first's. With the sinc engine at a step of 4 and above the two blocks are estimated at 0.7 to 1.3 ms of a 2.9 ms period | xzii's layout; the sinc plan's estimate; xzii's two underruns in 100 s at two periods | a turn's cost is counted every block against a budget that is a number of `config` (DM1), and which core a deck's thread runs on is the board's to say for each deck, both 3 today (DQ4) |
| DI11 | There is no controls thread and no controller: nothing in the program reads the power controller's link, where both TEMPO sliders are, and the link takes one reader | `links/control_map.zig:67-68`; xz-linux's link spec ("One reader a node") | DS7 |
| DI12 | The runner hears nothing | `tools/emu_test.zig` | a sound far end, asked of the coordinator (DS3) |

In xzii's deck thread, none of which moves:

| | Finding | Here |
|---|---|---|
| DI13 | It blocked on the real-time thread in four places: the write (the descriptor's non-blocking flag was cleared after the open), `PREPARE` inside a write's recovery loop of up to 8 tries, `DRAIN` at the stop, and a wait with no limit | the descriptor stays non-blocking; the thread's one wait is its ring's; a write that would wait is a counted fault; there is no drain; one recovery a turn |
| DI14 | The wake's result was never read: `POLLERR` was found by the write that followed | the wake says what the device is, and the phase is moved by it |
| DI15 | A period the device settled above the block broke the buffer's arithmetic | the period asked is the block, exactly, and any other is the open refused by name |
| DI16 | Every error of a write but one was an underrun: a device gone was "recovered" eight times | one function from the kernel's error to what the device said, switched in full |
| DI17 | The thread's state was a link enum, an optional fade and a retry time; why it stopped was three enums (R16) | one `Phase` union with a pure `next`; one reason |
| DI18 | Three reads of the clock and three publishes a block, one of them a snapshot of up to 1 KiB (R26); positions and steps as `f64` (F11) | two reads; one publish of under 96 bytes; whole numbers |
| DI19 | A command a full ring refused was not counted by its sender; no block's cost was checked against a budget | the sender counts a refusal and sends a level again; a turn over its budget is counted |
| DI20 | The test build had its own period, 1,024 frames, because the emulator stalls | one configuration. A machine test asserts what a stall cannot change ([how it is checked](#how-it-is-checked)) |
| DI21 | A thread that failed before its first block published nothing, and the reader's default read as running | "never published" is generation 0 of `rt.Published`, and the frame's state says why a thread ended |
| DI22 | The analogue outputs released early are loud: 0.7 s and 2.7 s after the kernel's start a clipping transient, 4.9 s a mild click, about 10 s clean; cause unknown. Whether the trial's one-second wait stays was never said | whose call it is and when: DQ5 |

## The design

### The rules it is held to

| Rule | How it is met | How it is shown |
|---|---|---|
| Constant time | every step of a turn has a bound that is a count ([a turn](#a-turn)); a turn's cost is measured every block and counted when over its budget | pure tests of each bound; the count on the unit |
| Constant memory | the thread's memory is its stack, of a stated size, touched whole before it is in place; everything shared is placed before it starts. Nothing is taken or let go after | the thread's page faults over its turns: none. Its stack's high-water mark against the size |
| Never waits but once | one wait a turn, the ring's, with its bound stated a phase. The device is non-blocking; no lock; no retrying read | a system test: one voluntary switch a turn |
| Never allocates, never logs | no allocator is in reach of the body. What it has to say is in its report, and the main thread says it in the log when it changes | by reading; the build has no allocator to hand it |
| Effects at the edge | the engine, the phase and the conversion are functions. The body is the one file that calls the kernel, through `audio/Output` and the ring, and each call returns a union of what the kernel said | the pure tests need no kernel; the body has no decision in it |
| Each object's life is known | [the table](#what-the-thread-owns-and-each-objects-life) | |
| One data model | [the table](#the-data-model-each-type-once): each type in one file, with one writer | sizes asserted at compile time beside the type |

No filter on the path feeds its output back, so no value decays towards a subnormal; a
filter that does arrives with flush-to-zero set on the thread.

### The data model, each type once

| Type | Is | Lives in | Written by | Read by | Size |
|---|---|---|---|---|---|
| `board.Deck` | which deck | `src/board/` (built) | | everything | |
| `sinc.Position`, `Step`, `Loop` | a place, a signed step, a held loop, as whole numbers | `sinc/position.zig` (built) | | | 8, 8, 8 |
| `arena.Loaded` | a load of a lane: what a deck reads by | `arena/arena.zig` (built) | the disk thread | the deck | 4 |
| `engine.Stem` | a stem's level and its load | `engine/block.zig` (built) | | | 8 |
| `engine.Command` | the one union a deck is sent | `engine/command.zig` | the controls thread | the deck's thread | 16 at most |
| `engine.Transport` | stopped, playing, or held by a button: one union, with the position a fact and not a case (R4) | `engine/deck.zig` | `engine.next` | the report's readers | 2 |
| `engine.Deck` | a deck's state: `empty`, or `loaded` with its hot part | `engine/deck.zig` | the deck's thread alone, by `engine.next` and after each block | nobody else | 64 at most, the hot part |
| `engine.Report` | what a deck says of itself, once a block | `engine/report.zig` | the deck's thread | the screen, the disk thread, the controls thread, the main thread, later the timing thread | 96 at most |
| `timing.Report` | where the device's clock is: the stream, an edge's frames and its time | `timing/report.zig` (built) | a field of `engine.Report` | | 24 |
| `engine.Counts` | what went wrong, and each kind of cut, counted: published when one moves | `engine/report.zig` | the deck's thread | the main thread | |
| `audio.Said` | what the device said to a call: one union | `audio/Output.zig` | | the body | |
| `Phase` | what the thread is at with its device (R16) | `threads/deck_phase.zig` | `Phase.next` | the report | |

A deck's state as another device is told it (zlktr-core's `docs/spec/device-state.md`,
proposed there and waiting on deck kinds) is made from `engine.Report` when core has the
type; nothing here waits on it.

```zig
/// What a deck's thread is sent: one ring, one producer. 16 bytes at most, asserted.
pub const Command = union(enum) {
    /// A track the disk thread has made ready: the load of its lane, and its length in
    /// the arena's frames. A handle and a number, never the track (R22).
    load: struct { of: arena.Loaded, frames: u32 },
    unload,
    press: Button,
    release: Button,
    /// The deck's speed against the track's own, in parts a million: 0 is as recorded.
    tempo: i32,
};

pub const Button = enum { play, cue };

pub const Deck = union(enum) {
    empty,
    loaded: Loaded, // position, tempo, transport, the set's stems and length: the hot part
};

pub const Transport = union(enum) {
    stopped,
    playing,
    /// Sounding while a button is down.
    held: Button,
};

/// One command applied. Pure: what it returns is the whole of what changed.
pub fn next(deck: Deck, command: Command) Deck

/// What the next block is made with: the stems, the place, the step, the loop and the
/// length. Pure.
pub fn plan(deck: *const Deck) Plan

/// The deck after a block: its position the block's (`made.at`, always), and stopped
/// where the track ended. Pure.
pub fn after(deck: Deck, made: block.Made) Deck

/// The step of a tempo: the tempo held to `config.deck.tempo_limit_ppm` first, then
/// `unit + unit * ppm / 1_000_000` in whole numbers. Exactly `unit` at a tempo of 0.
pub fn stepOf(tempo_ppm: i32) sinc.Step
```

The press table is the prototype plan's ([The engine](prototype-plan.md#the-engine)) and is
kept as written. `stepOf` is the one place a speed is made, as a sum: the slider's part now,
the wheel's bend and a followed clock's later.

Every edge of the transport is a cut on the frame: a start, a stop, a cue, a jump and a
loop's seam play exactly as rendered, and nothing shapes the sound that was not asked for.
Decided by Colin in xzii and kept (xzii `docs/components/deck/spec/audio.md:385`: "Nothing
but a switch-off fades [...] the instrument does what a control says, when it says it: an
added fade delays a start and smears a cut, and the player did not ask for it"). The one
fade is the switch-off's, which is [the phase](#the-phase)'s.

```zig
/// What a deck says of itself, once a block. 96 bytes at most, asserted. Read in place.
pub const Report = struct {
    /// The device's clock: the stream, and the last period's end in frames and in time.
    clock: timing.Report,
    /// Frames written to the device in this stream, this block included. With `clock`,
    /// what is heard at a time t is `written - (edge_frames + frames from edge_ns to t)`
    /// frames behind `at`, at `step`: one formula for the screen, for CUE and for timing.
    /// The count is signed: for a t ahead of what is queued it is negative, and the
    /// place is then past `at`, at `step`.
    written: u64,
    /// The playhead: where the next block starts, and the step this one was made at.
    at: sinc.Position,
    step: sinc.Step,
    /// What is loaded: the load the playhead is of, and its length. Absent when empty.
    /// The same value the disk thread publishes with the lane's facts: equal means the
    /// same load.
    of: ?arena.Loaded,
    frames: u32,
    /// The tempo the deck was last sent: the slider's term of `stepOf`, whatever the
    /// transport and the wheel make of the step.
    tempo: i32,
    transport: Transport,
    /// A bit a stem: it missed frames in this block.
    starved: u8,
    phase: Phase.Tag,
};
```

The loop in force arrives in this report with loops, so that a place worked back from `at`
wraps in the loop its block was made in; and with a set of several stems, a bit a stem that
is held, beside `starved`.

### What a caller of the block holds to

From the sinc session, 2026-11-23, and kept by `plan` and `after`:

| | |
|---|---|
| The position is the block's | `Made.at` is the position, always: the block moves it by a held loop's wrap, to the rest places past either end, and onto a whole frame at exactly its own speed forwards. The deck keeps no position of its own across a block |
| A speed of exactly 1 | `stepOf` gives exactly `sinc.position.unit` when the slider rests, and every other term of the sum is exactly 0 when it is not acting: one part off and every frame is filtered where a copy was meant |
| The ends | when `ended`, `made` may still be a whole block, and `at` rests past that end. A further block the same way makes nothing; one the other way sounds at once. `after` is where `ended` becomes the transport's `stopped` |
| A step that moves in a line inside a block | Decided by Colin, 2026-11-23, to the sinc session, which relayed the option he chose (the sinc plan's S6): "Line across the block: Within each block the speed moves in a straight line from the last block's speed to the new one, so pitch under a hand or during a spin-down changes continuously. Only applies while speed is being moved by the wheel or a brake." The sinc session is building it (its branch `sinc-smooth`, not on `main`): the block takes the step the last block ended at and the step this one ends at. So the deck's hot part keeps the step it last asked for, and `plan` gives both. After a load, a cue, a jump or a play press there is no line: the same step twice, a cut. Nothing else of the block changes: the whole frame at exactly its own speed forwards, and a still deck silent below the configuration's step. `engine/deck.zig` (DS2) is cut after that branch is handed over, so it is written once to that call |
| Cuts are counted | Decided by Colin the same day, of the click a hard cut can leave, the option he chose as relayed: "Count them, decide by ear: No extra processing now. Cuts stay exact; we count and log where they happen, listen on the unit, and add a filter only where one is actually heard." On the deck's side `engine.Counts` counts each kind: a cue, a stop, a load and a jump (the deck's own edges); a block that moved the position onto a whole frame and a deck going still or leaving it (both said by `Made`); and clips. Heard on the unit, 2026-11-23, a 96 kHz tone at a quarter of full scale on both decks: "slight click on play, artifact more than anything"; asked whether a start should fade in, Colin: "leave cut as is, there should be a feature at some point to snap hot cue point at zero crossing." So a start stays an exact cut |
| A stopped deck | a block made at a step of 0: silence, and the position held, by the block's own rule for a still deck. One loop for a deck that plays and one that does not |
| What is not resident | the block never waits: missing frames are silence, counted, and the position moves. A deck does not wait for its audio either, and asks the arena nothing: a load reaches it only when the disk thread has published the lane `ready`, which is the playhead's page and its points' windows resident. Whether a deck holds still at a jump until its audio is there (xzii's lane did) is a case of its state that arrives with the first jump, CUE's, decided from what the disk thread publishes |

### What the thread owns, and each object's life

| Object | Made | Owned by | Others touch it | Ends |
|---|---|---|---|---|
| The arena: 512 MiB of pages and its tables | the main thread at the start: mapped, `init`, locked, before any thread | the program | the disk thread writes; a deck reads through `block.make` and holds nothing of it across blocks | after every thread is joined |
| A deck's `Runtime`: its frame, its command ring, its published report and counts | placed with the program's memory at the start, each on lines of its own, never moved | the program | the ring: pushed by the controls thread, popped by the deck's. The report: written by the deck's thread, read by any | after the join |
| The PCM device's descriptor | the body, before it is in place: found by the card's id, opened non-blocking, configured, prepared | the body | nobody | closed by the body as it returns |
| The thread's ring (io_uring, 4 entries) | the body | the body | nobody | the body |
| `engine.Deck`, the phase, the counts | the body's own, on its stack | the body | nobody: others see the report | with the body |
| A track's audio: the `Loaded` and the length | the disk thread; it arrives in `Command.load` | the deck's state, from the load to an unload | the disk thread may release the lane at any moment: a read by the handle is then silence, counted, with no order of messages relied on | `unload`, or the next `load` |
| A block: 128 frames of `f32`, and of the device's words | the body's stack, each turn | the turn | | the turn |
| The block's three spans | `block.make`'s stack (DI9) | the call | | the call |

### The threads' start and stop

| | Start, in order | |
|---|---|---|
| 1 | The signals blocked; the main ring | as today |
| 2 | Every page of the process locked, now and to come | DI1 |
| 3 | The arena's memory mapped and locked; its tables placed; `init` | handed to the disk thread and to both decks |
| 4 | Each deck's `Runtime` placed | |
| 5 | The disk thread, the controls thread | theirs |
| 6 | The decks' threads, each waited for on its frame's word, with a limit | a deck is in place when its device is prepared and its stack touched |
| 7 | "started" said; the beat | |

A requested stop: the frames are asked to stop, controls first, so nothing more is sent.
Each deck fades ([the phase](#the-phase)), writes nothing more and returns; the outputs go
down once both have (DQ5); the threads are joined; the arena is let go. A deck thread that
ends by itself ends the program with the published status for audio, 4, which comes back
with its cause (`lifecycle.Exit`).

The beat: the main thread beats while each deck's report has moved since the last beat or
its phase is one that writes nothing by rule. A deck thread that hangs stops the beat, and
the supervisor's limit and the watchdog do the rest (the inventory's decision 15).

### A turn

Each step bounded by a number of `config`. An empty or stopped deck makes its block of
silence by the same steps: there is no second loop.

| | Step | Bound | Calls the kernel |
|---|---|---|---|
| 1 | Wait: the device ready for a block, or what else it says | [below](#the-wait-and-its-bound) | one ring entry |
| 2 | The clock; whether a stop is asked; the phase moved by what the wake said | | one clock read |
| 3 | Commands taken from the ring, each applied by `engine.next` | `config.deck.commands_a_turn`; the rest wait a block | |
| 4 | `engine.plan` | | |
| 5 | `block.make` | the engine spec's: 2 runs a stem, 1,144 frames a run at most, one resample | |
| 6 | `engine.after`; the block to the device's words, at the fade's level while fading, clips counted (S5) | 128 frames | |
| 7 | The write | one call; it cannot wait | one write |
| 8 | The device's status: its pointer and stamp | | one ioctl |
| 9 | The clock; the turn's cost against its budget | | one clock read |
| 10 | The report published; the counts, if one moved | one copy of 96 bytes at most | |

After a prepare the device takes `config.audio.periods` blocks before it is full, so up to
that many turns run without a wait: a bound, not a loop. Three calls into the kernel and
two reads of the clock a turn; the mapped status page would take one away and has never
run on the unit (DM4).

### The phase

R16 as a union, in a file of its own, pure: `next(phase, event)` gives the phase and the
one thing to do. The body does it and makes no decision.

| Phase | The thread | Leaves by |
|---|---|---|
| `running` | writes a block a period | the write or the wake says the stream is suspended: `suspended`. An underrun: prepared, the same block written once more, counted; `running`. A stop asked: `fading`. Anything else of the device: `failed` |
| `suspended` | writes nothing; its position holds; wakes on a timer, takes its commands | every `config.audio.retry_ms` a prepare is tried: `trying`. A stop asked: `done` |
| `trying` | writes silence | the device's pointer moves: `running`. Suspended again: `suspended` |
| `fading` | the blocks that remain, each quieter | the last one written: `done` |
| `done`, `failed` | returns | |

### The wait and its bound

| Phase | Waits on | Woken within |
|---|---|---|
| `running`, `trying`, `fading` | the device, in the ring | a period, 2.9 ms; or, the link's clock gone, the driver's 8 to 12 periods, 35 ms, by `POLLERR`. No timer of the deck's own: the bound is the driver's, as the kernel's audio spec states it |
| `suspended` | a timer in the ring, `config.audio.idle_ms` | that |

So a stop is taken within 35 ms in any phase but `suspended`, and within the idle time
there. What is left unbounded is a driver that neither wakes nor suspends, which is a
fault of the kernel's and is the watchdog's through the beat.

### The budget

A period is 2,902 us and both decks' turns fall in it, one after the other, on one core.

| Part | Known | Standing |
|---|---|---|
| The wake | 60 us, 150 us at the worst, 250 us beside a stick's read | measured on the unit under xzii |
| The block at a speed up to 1 | 80 to 160 us | estimated from counts |
| The block at 4 and above | 330 to 660 us | estimated |
| The conversion | 25 us, 45 at the worst | measured on the unit, xzii's code |
| The calls and the clock | | not measured |

`config.audio.turn_budget_us`, a first value of 1,000: two decks at their worst inside
2,000 us, 900 left for the wakes. A turn over it is counted in `Counts`; on the unit the
count is the finding. At 2 periods a buffer a late turn of more than a period is an
underrun; at 4, of more than three.

### The numbers

Each in `src/deck/config.zig` with its source, read from there.

| Number | First value | From |
|---|---|---|
| `audio.block_frames` | 128 | there today |
| `audio.periods` | 2 | Colin, 2026-11-23 (DQ3); xzii's default was 4. To be shown to hold on the unit (DM3) |
| `audio.card` | `ALPHATHETAD810` | the kernel's audio spec |
| `audio.turn_budget_us` | 1,000 | a choice, above |
| `audio.fade_blocks` | 35: 100 ms | xzii's choice |
| `audio.idle_ms`, `audio.retry_ms` | 100, 1,000 | xzii's; a stopped clock was played through again within 0.5 s on the unit |
| `audio.stack_bytes` | 256 KiB | xzii's; held against the measured high-water mark (DM2) |
| `deck.command_ring` | 64 | xzii's |
| `deck.commands_a_turn` | 8 | a choice: the power controller answers every 2 ms, so a slider gives two a block at most |
| `deck.tempo_limit_ppm` | 1,000,000 | a choice: a tempo is held to it before it is made a step, so the arithmetic has a bound whatever is sent; the slider gives a tenth of it |
| `control.tempo_range_ppm` | 100,000 | xzii `config.zig:413`: the stock unit's range, a tenth either way |
| `control.tempo_hold`, each slider's centre | xzii's | its `board.zig`, measured on one unit; they move with their sources in DS7 |

### Where it lives

```
src/deck/
  audio/
    pcm.zig        the kernel's PCM interface as data: the requests' numbers, the parameter
                   and status records as this machine lays them out, sizes asserted. Pure
    words.zig      a block of f32 to the device's words, at a level; clips counted. Pure
    Output.zig     one playback device owned: found, opened, configured, prepared, written,
                   asked its status. Each call returns what the kernel said. No policy
  engine/
    command.zig    Command, Button
    deck.zig       Deck, Transport, next, plan, after, stepOf
    report.zig     Report, Counts, and the report made from a deck, a block and a status
    block.zig      built
  threads/
    deck_phase.zig Phase and its next. Pure
    deck.zig       Runtime (frame, ring, report, counts) and the body: the one file here
                   that calls the kernel
    controls.zig   DS7
  control/
    tempo.zig      a slider's reading to parts a million. Pure
    step.zig       `step(state, input) Effects`: the one writer of the controller's state (R21). Pure
  app/
    memory.zig     everything locked; the arena and the decks' Runtime placed
    lifecycle.zig  grows: the start's steps, the stop's order, the beat tied to the decks
```

Who imports whom: `engine` on core, `sinc` and `arena`; `audio` on `os` alone; `control` on
`links`' values and `engine.Command`; `threads` on everything, and nothing on `threads`.
`engine`, `control`, `audio/pcm` and `audio/sample` import no device.

## The seams, in the words each neighbour is asked to agree

Sent to each session with this plan; a row is settled when both plans carry it in the same
words. Each neighbour answered on 2026-11-23, and what it added is in its row.

| With | The seam | Standing |
|---|---|---|
| The files session: the playhead | A deck publishes, in its report, once a block: the load it plays (`of`), where its next block starts (`at`) and the signed step the last was made at (`step`). The disk thread reads the report on its own tick and makes no call into a deck; a playhead whose `of` is not the lane's present load is not applied; the disk thread treats a report it cannot read whole as no report this tick | agreed; the last clause is its addition |
| The files session: a load | The disk thread publishes each lane's state. When a lane is `ready` the controls thread sends that deck `Command.load` with the lane's `Loaded` and the track's length in the arena's frames, both read from what the disk thread published, which also says which request the lane answers. The deck reads nothing the disk thread publishes. An unload is asked of the disk thread and sent to the deck as `unload`; in either order the deck is safe, since a released lane reads as silence. A lane whose volume left is `gone`, not unloaded: the deck plays on what is resident, and nothing is freed until an unload is asked | agreed. The handle exists before `ready`; a deck is sent it at `ready`, so that it can play and jump at once, and "loading" is the controller's to show from the lane's state |
| The arena's session | A deck only reads, only through `block.make`, by the `Loaded` it was sent; one attempt a block; it holds no page, no slice and no generation across blocks; the arena is handed as `*Arena`. | agreed, and in the arena's spec |
| The sinc session | `block.make` is called as the sinc session hands it over, and [what its caller holds to](#what-a-caller-of-the-block-holds-to) is kept. The spans move to memory handed in only if DM2 says so. The step that moves in a line inside a block (S6) is the sinc session's, on its branch `sinc-smooth`, and the deck gives it the last step and this one | agreed |
| The screen's session | It reads `engine.Report` in place: the position and the step, whether a track is held and its transport, its length, the stems that missed, and `clock` and `written` to draw the deck where it is heard. No second snapshot exists | agreed. It asked for the tempo as a field (in the report), the count behind `at` signed (said there), the loop in force and a bit a held stem when each arrives, and `of` equal to the disk thread's for one load (it is) |
| The screen's session: the controller | What a control or a touch means is decided in one pure function, `control.step(state, input) Effects`, the only writer of the controller's state (R21); the thread's body routes its effects. Its input is one union (a control's change, a lane's state, later a touch); an effect is one union with `deck: { deck, engine.Command }` and a load asked of the disk thread among its cases; what the controller says of itself is one `rt.Published` | its shape for DS7, so that its half joins without a second path |
| The timing work, later | `Report.clock` is `timing.Report`, published from the first block. What timing gives a deck is one published value read once a turn in step 3, and its bend is a term of `stepOf` | |
| The coordinator: the runner | DS3 | this session's to write, once the runner is free; a start that asks for no sound behaves exactly as today |

## How it is checked

| Kind | What |
|---|---|
| Pure, beside the code | The press table, every row; every case of every union; `stepOf` at the range's ends; `plan` and `after` across an end of the track; the phase's every edge; the conversion: full scale, a clip counted, the fade's first and last block; the PCM records' sizes and the requests' numbers against the kernel's header; the tempo curve at its centre, its hold's edges and its stops |
| System | The ring and the published report between two real threads at their classes; the frame touching its stack |
| Machine, on the emulator: a new binary `deck-machine`, area `deck`, in `tests/machine/deck/` | The device: found, a format it does not take refused, a block written, the pointer moved. Silence: both decks' frames counted at the far end. A stopped clock: suspended, then played again. A stop: a fade, then status 0. A tone: put in the arena by the test, played, its pitch read at the far end at a tempo of 0, of +8% and of -8%, and after `press` play and `press` play again. The thread's page faults and switches over its turns |

A machine that stalls. One configuration, so a test never asserts that nothing underran.
It asserts what a stall cannot change: every underrun was counted and recovered; what the
far end was sent between two gaps is the tone, in phase with the report's position; a pitch
is read over frames the far end did not flag; a wait is for a count of frames at the far
end, bounded by the binary's budget. What a turn costs is asserted nowhere on the emulator.

What the area is worth on a busy host. The deck's machine cases ask for a tenth of a second
with no stall, within twenty seconds. With the host's load at about 20 and above (seen at
21 to 32, 2026-11-23) the emulator's machine stands still several times a second and cannot
hold even that for long, and a case can fail at its patience or the binary at its budget.
Such a failure says nothing of the program: the area is run again when the host is quieter,
and both runs are said. Under a load of about 15 the area has passed every run made.

A deliberate break of each new test, narrowed to its case, is run once before its
hand-over (AGENTS.md).

## Steps

Each is a branch handed to the coordinator with what ran. The proof of concept's line is
DS1 to DS9; DS10 and DS11 are beside it.

| | Step | Shows it works | Needs |
|---|---|---|---|
| DS0 | This plan read by Colin; the seams sent to each neighbour | their word | |
| DS1 | `audio/pcm.zig`, `audio/words.zig` (named so, not `sample.zig`: the arena has one). **Built** | pure tests | |
| DS2 | `engine/command.zig`, `deck.zig`, `report.zig`: the data model and its functions. **Built** | pure tests; sizes asserted | the sinc session's `sinc-smooth` on `main`, for the block's call |
| DS3 | **Built.** The runner's sound far end: capture begun and ended by a marked line; a link's frames between two marks as a count, a count of flagged gaps, and a tone's zero crossings and peak; a link's clock stopped and returned. A start that asks for no sound opens no socket and sets no capture | one machine case that uses it | the coordinator's word that the runner is free (the files session's `drive-whole-set` first). The whole `test-deck` |
| DS4 | `audio/Output.zig`, and `deck-machine` with the device's cases. **Built** | the machine cases | DS1, DS3 |
| DS5 | **Built**: the thread (`threads/deck_phase.zig`, `threads/deck.zig`, [its spec](../spec/deck-thread.md)), then the program's start and stop in `lifecycle.zig`: the memory the process has locked, the arena mapped and not locked, the disk thread told the decks' reports, both decks' threads, the controls' thread with its disk pieces, the beat tied to the decks, a deadline thread's stack touched by the frame, `--tone` gone from the supervisor's plan | pure tests of the phase; machine cases of the thread; the program's life on the machine (`tests/machine/deck/lifecycle_test.zig`); the areas `deck`, `supervisor`, `boot`, `restart`, `root`. **The prototype plan's M1** | DS2, DS4 |
| DS6 | **Built**, with the thread. The block in the turn: a loaded deck plays, at its tempo | the machine case of a tone and its pitch. **A pitch moves, on the emulator** | DS5 |
| DS7 | `control/tempo.zig`, `control/step.zig`, `threads/controls.zig`: the power controller's link read, the sliders to tempos, a `ready` lane to a load, the outputs brought up. Held until DQ1 and DQ2 are answered (the coordinator, 2026-11-23) | pure tests; a `far` case: the runner moves the slider and the pitch at the far end moves | DS6; DQ1, DQ2, DQ5 |
| DS8 | The flow joined: a WAV made by the test on the runner's stick, loaded by the disk thread, played, the slider moved | one machine case. **The proof of concept, on the emulator** | DS7; the files plan's T7 |
| DS9 | On the unit: the image packaged and loaded by xzii-services; a track heard; the slider heard | Colin's ear; the counts | DS8; someone able to power-cycle the unit |
| DS10 | The measuring program, shared with the sinc plan's step 5 and the files plan's T3: DM1 to DM5. **Built for the deck's part**: `src/measure/turn.zig`, both decks' threads on the card at each tempo, each deck's turns (mean, longest, over budget) and its device's trouble; beside the sinc session's `block.zig` | readings on the unit, mean and worst, written into the specs | DS6; the unit |
| DS11 | The spec, `spec/deck-thread.md` and `spec/audio.md`, written with DS4 to DS6 | the coordinator's review | |

Where it stands, 2026-11-23: DS1 to DS6 and DS10 are built, and DM1's turn readings are taken on the unit (no underrun at two periods, the longest turn 451 us), each with its spec (`spec/audio.md`, `spec/deck.md`, `spec/deck-thread.md`): on the emulator the program starts both decks' threads under the supervisor, and in the thread's cases a track in the arena is played and heard at its pitch, which the tempo moves. DS7 is the controls' session's and joined to the start. What the emulator showed on the way is in `spec/audio.md`: a machine that stands still looks to the card's driver like a link with no clock, and what a link is sent beside a stream's edge is not what was last written. The whole emulator set is the coordinator's
alone to run. DS8 waits on the files session and on the controls'.

The wheel, its brake and its start, 2026-11-23, the deck's half (branch `deck-wheel`):
`command.jog` (a count and a meaning: `free`, `hold`, `nudge`, `scrub`) and
`command.vinyl`; the deck's wheel, its motor and the slide only while the speed is moved,
in `spec/deck.md`. CDJ's top turned moves the deck's one tempo at once, which the controls
write, with the tempo lock and TEMPO RESET (Colin's answers to the jog's modes, 2026-11-24,
in `spec/deck.md` and `notes/jog-modes.md`): the deck holds nothing of CDJ, and every
change of the tempo is at once. Two first builds, a CDJ bend held in the deck and a tempo
the controls summed, were not what Colin meant and were taken out before they merged. The
controls' session reads the jog's link, holds its mode, SHIFT and the cool-down, and
sends the commands. The wheel was first kept for the deck's thread to read its link
itself; it is the controls thread's, as every other control is, so the ring stays the
deck's one way in.

After the line, each an added case: CUE with the heard position; hot cues and loops; the
timing thread's value.

## To measure

By DS10's program on the unit, unless it says otherwise.

| | What | Decides |
|---|---|---|
| DM1 | **Read for the turn, 2026-11-23** (`measure 20000` on the unit: a mean of 89 us at its own speed, 210 to 222 at ±8%, 320 at twice it, the longest 451 us, no underrun at two periods; [the thread's spec](../spec/deck-thread.md#limits-and-budgets)); the block's own readings are the sinc session's. A turn's cost, and the block's alone, at exactly 1 from a whole frame, at 1 between frames, a semitone up (1.0595), at 2, 4 and 8, each with one stem and with eight; one deck and both; mean and worst. With it, for the sinc session, the arena's conversion of one page from 48,000 Hz | the budget; `config.sinc`'s taps and narrowing with the sinc session; whether a deck has a core of its own (DQ4) |
| DM2 | The same with the spans on the stack and in memory handed in; the stack's high-water mark | DI9; `audio.stack_bytes` |
| DM3 | Ten minutes at 2 periods with both decks playing and the sliders moving, a stick being read: read from the program's own log, whose line a deck says its cuts by kind, its underruns, suspensions, turns over budget, mean and longest turn whenever a cut or one of those moves | `audio.periods` (DQ3) |
| DM4 | The three calls a turn, each; the status as a mapped page | whether the page replaces the call |
| DM5 | The report read by its real readers while a deck publishes; the arena's recheck with both decks reading and the disk thread writing | R29; whether the report stays one value |

## What is kept open

| Later | What is kept for it |
|---|---|
| The brake's and start's beat fractions and lock | `command.Vinyl` in milliseconds; the fractions of a beat and a lock to the tempo come with the grid, turned to times by the controls or the deck then |
| A followed clock | `Report.clock` from the first block; one published value read in step 3 |
| CUE, hot cues, loops, slip, reverse | cases of `Button` and `Transport.held`; fields of the hot part; `block.make` already takes a loop and a negative step; a hot cue point snapped to a zero crossing, so a start there does not click (Colin, 2026-11-23, of the click he heard at PLAY: "leave cut as is, there should be a feature at some point to snap hot cue point at zero crossing") |
| Stems | the hot part holds `config.deck.stems` stems; `Command.load` then names a set whose stems the disk thread published, read once at the load |
| A core a deck | `board` says each deck's core |
| Another output device | `audio/Output` is the one file that knows the kernel's PCM interface |

## Questions for Colin

| | Question | What is known | Proposed |
|---|---|---|---|
| DQ1 | Whether this session holds the deck's state with its command and report (P3), audio out (P2) and the decks' share of the start and stop (P1), and writes the smallest controls thread the proof of concept needs (DS7) | the coordinator and the prototype plan's author both read your brief so, and neither has started any of it. The controls thread and the controller (P13, P14) have no holder | yes to the first; the controls thread written here to its smallest and handed on when P13 and P14 have a session. **Answered, Colin, 2026-11-23: "yes, deck state is in the thread, messages are board case about it."** This plan's reading of the second half, not his words: what others hear of a deck is what it broadcasts, its report. The controls thread went to the prototype plan's session the same day (the coordinator), so DS7 is that session's (`controls-plan.md`) |
| DQ2 | What "load" and "press play" are before the sitting charts LOAD and PLAY | the map has the two TEMPO sliders (validated) and the browse encoder's turn (a candidate). The touch screen is read and proven on the emulator. The files plan's first loads name a directory's entry, as a stand-in | the engine and its tests are written to `press: play` and `load` now and wait on nothing. For the unit, either the sitting first, or two stand-ins said to be such and deleted with the rows: a stick's first file loads to deck 1 when it is ready, and a touch anywhere is PLAY. Yours to choose: a stand-in is a workaround, and the direct way is the sitting. **Answered, Colin, 2026-11-23: "In a test this can be a unit test. e2e should receive the input, but mocks are fine if they replicate the api.."** So no stand-in is built into the program: a pure test sends the command; a machine case sends the deck its commands on its ring, or, end to end, has the runner answer as the control surface does at the far end of the links, which is a mock of the same interface the unit's microcontrollers speak |
| DQ3 | Periods a buffer | 4 was xzii's default; 2 ran two minutes clean with four lanes and underran with eight; the ten-minute run waited on you. The stock software runs 64 by 2 | 4 until DM3, then 2 if it holds. **Answered, Colin, 2026-11-23: "2 was was thought to be adequate, I agree. Let make sure this works, and we can adjust."** `config.audio.periods` is 2 from DS4, and DM3 is what makes sure |
| DQ4 | Both decks' threads on core 3, or a core each | xzii's trial found a core a deck best for the wake; the sinc block costs more than the lane it replaced; core 2 is the controls', the drawing's and the disk's in the plans | shared until DM1; the board says each deck's core so the change is a number. **Answered, Colin, 2026-11-23: "we can always change this. Let's figure out where we stand on the unit."** Shared, and DM1 on the unit first |
| DQ5 | Who brings the analogue outputs up, and when | released at 0.7 s and 2.7 s after the kernel's start they are loud, at about 10 s clean; cause unknown, the kernel's task. The call is on the power controller's link, which the controls thread holds | the controls thread, once both decks are in place and `config`'s time since the kernel's start has passed (a first value of 10 s); down after both decks have faded at a stop. **Answered, Colin, 2026-11-23**, first to this session, "kernel ultimately does, driver specifically", which this plan read as the driver timing the outputs itself; then, asked by the kernel's session with that change spelled out, "keep it as it is" (relayed by the coordinator). So it stays as proposed: the program brings the outputs up and down by the link driver's call, from the controls thread, and the driver sends nothing of its own. How long after the kernel's start comes from a sitting with the lines recorded; until then `config.control.outputs_after_ms` is a stand-in |
| DQ6 | Withdrawn. It proposed one block's ramp of level at every edge of the transport, which reverses a decision of yours that xzii records and this session had not read: nothing but a switch-off fades, and a start, a stop, a cue and a jump are cuts on the frame (xzii `docs/components/deck/spec/audio.md:385`; the sinc session, 2026-11-23) | Colin, 2026-11-23, to the sinc session and relayed by it: "no ramp, if something is a cue, it starts playing from there, filter and catch artifacts." | the decision stands and the design follows it: cuts stay exact and are counted, and a filter is added only where one is heard on the unit ([what a caller of the block holds to](#what-a-caller-of-the-block-holds-to)) |
