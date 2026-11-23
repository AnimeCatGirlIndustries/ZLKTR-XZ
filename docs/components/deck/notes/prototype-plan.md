# The prototype: what it is, what is missing, and the order of work

A plan, asked for by Colin on 2026-11-22. A proposal: nothing in it is built, and nothing in
it is decided unless it says who decided it. It was compiled by reading, at zlktr-xz `main`
`5866994` (brought up to `923e790` for the sinc engine's part A and the conversion at the
load), xzii `bfd982e7` and zlktr-core `25d9c5d`, and from the coordinator's account of each
stream on the same day. Nothing was built or run for it. Its surveys of xzii's graphics,
of xzii's path from a load to the outputs, and of the library across zlktr-core, the desktop
and xzii were made by reading agents, and the files and lines they give have not each been
opened again: a session that builds on one checks it first.

Its ids are its own: `F` a finding, `P` a step, `M` a milestone, `Q` a question for Colin.
`R1` to `R30` are zlktr-core's review (`docs/review.md` there), `S` and `C` the sinc plan's
([sinc-plan.md](sinc-plan.md)), and the streams `A` to `K` the takeover's
([inventory.md](../../../takeover/inventory.md), section 11).

## What the prototype is

One flow, end to end, on which everything later is built:

| | The flow | Shown by |
|---|---|---|
| 1 | The program starts under the supervisor with its threads in place, and stops when asked | M1 |
| 2 | A library is seen: on a USB stick, or served by the desktop app | M3, M8 |
| 3 | A track chosen from it is streamed into memory and a deck is loaded | M4 |
| 4 | PLAY and CUE work | M5 |
| 5 | The deck's sound is made by the sinc engine, at the speed the TEMPO slider and the jog wheel give | M5, M6 |

And under it, the shape he asked for: one API and one code path through the program; hot
paths that are constant in time and memory, never block, never allocate and work on the
stack; state routed by tagged unions; data laid out for the first and second level caches;
and the application apart from the graphics, so that another device with another GPU and
another pipeline draws the same primitives.

## Where each part stands

| Part | Here today | Missing for the flow | Held by |
|---|---|---|---|
| Build, tests, the emulator's runner | done (A) | a stick and a picture in the runner's cases (F14) | the development session |
| `src/os/`, the thread frame | done (B) | a thread in the default class (the disk's) | the development session, with C |
| Supervisor | done as PID 1 on the emulator (H) | root images, packaging: nothing can be sent to the unit | the development session |
| Links and the control surface's input | done (F): records, the control map, touch, a node read and owned | the map's rows for PLAY, CUE, the jog (F2); the thread that reads them | rows: a sitting at the unit; the thread: nobody |
| Sinc resampler | built and merged (S, part A) | its two callers: a deck's block (part B) and the disk's loader, for a file at another rate | the sinc session, with Colin; the loader's with stream C |
| Timing | the pure part done (E) | nothing: the prototype follows no clock (Q7) | |
| The engine: a deck's state, play and cue | nothing | all of it | nobody; has waited on Colin's word (Q1) |
| Audio out | nothing | the kernel's PCM device written a block at a time | nobody |
| Disk and streaming | nothing | the arena, the decoders, the reader, the disk's machine, the stick (C) | the development session, plan first, after its queue |
| Library | nothing, in any project (F3) | a list of what a source holds | nobody |
| The desktop link | codec, pairing and the server's machine in zlktr-core | a client's machine in core; a thread here (F4) | nobody |
| Scene, display, GPU | nothing (G) | all of it | nobody |
| The runtime that joins them | nothing | start and stop, each thread's body, the controller and its bindings | nobody |

## Findings

| | Finding | Evidence | So |
|---|---|---|---|
| F1 | xzii's program never ran this flow. A track was loaded by a command line flag and by nothing else; no button reached a deck; the browser's view drew nothing | `runtime/Runtime.zig:350-357` (`--play=`); `ui/Controller.zig:66-70` (three bindings: browse, two tempos); `ui/view.zig:112` (`.browser, .settings => {}`); `spec/control.md` Gaps | "play and cue work" and "a library is seen" are new wiring, not a move. Under the rule that nothing unrun moves, xzii's cue, hot cue and loop code comes only as far as something here sends it |
| F2 | The control surface is charted for two TEMPO sliders and the browse encoder. PLAY, CUE, the jog's touch, the LOAD buttons and the browse press have no known bytes. The jog's counter is known from the vendor's published source only: its direction, its rest value, its scale and its wrap are unmeasured | `src/deck/links/control_map.zig` (`map`); xzii `docs/boards/xdj-xz/panel-protocol.md`, "Fields with evidence" and its closing notes ("PLAY/CUE and jog touch reach the JLCD boards") | a sitting at the unit, under the stock software with the capture harness, is on the path of M5 and M6. It needs no code of ours and is the one step only Colin can make (P0) |
| F3 | Nothing in any project can list a library. zlktr-core's schema module (its step 9) is not started and its schema is "draft 1, nothing in code"; the desktop has no SQLite in it; xzii's database layer was never called. What the desktop's `zlktr serve` exports today is a folder of audio files with directory listings | core `docs/plan.md:15`, `docs/spec/schema.sql:1`; desktop `src/app/net/Serve.zig`, `docs/streaming/poc.md` | the library's first form is a decision (Q2) |
| F4 | zlktr-core has the server's 9P machine and no client's. xzii's `ninep-poc` used a blocking stand-in client with no directory read, and read a remote page synchronously on the disk thread | core `src/ninep/server.zig`, `docs/spec/ninep.md:199`; xzii `ninep-poc:deck/remote/client.zig` | the desktop link needs a piece asked of core first (P18) |
| F5 | "Streamed into memory" in xzii is a window through a 512 MiB arena of 24,576-byte pages: 2 s at each point, 4 s behind and 8 s ahead of the playhead guaranteed, the rest cached while there is room. With one stereo file a deck and the arena halved between two, a track up to about 25 minutes at 16 bits and 44,100 Hz is whole in memory (176,400 bytes a second into 256 MiB). WAV, AIFF and FLAC only: there is no MP3 decoder and none is chosen. Decided since, by Colin, 2026-11-22: a file at another rate is converted to 44,100 Hz once, at the load, by the disk thread with the sinc engine, so the arena holds one rate | `config.zig:353-359`, `stream/reservation.zig:46-55`, `stream/file.zig:33-51`; the ledger, "Waiting on Colin"; [the sinc plan](sinc-plan.md#a-file-at-another-rate-converted-once-on-load) | the reader moves as it ran, restructured; a deck never sees a rate; the prototype plays no MP3 (Q4) |
| F6 | The engine and the runtime have no owner, and every other part meets in them: the sinc engine's caller, the disk's asker, the links' reader, the screen's source | the coordinator, 2026-11-22 | they are the first assignments this plan asks for |
| F7 | The draw list is already the primitive layer, and the live program emits five things through it: a filled rectangle, a run of text, a line at a part of a row, a whole-track waveform and a scrolling one. `symbol`, `outline` and `trail` are emitted by nothing | xzii `gfx/DrawList.zig:98-106`; `ui/view.zig:83-208`; `ui/place.zig:90,204,218` (no callers) | the seam is drawn at the list, with those five; the other three wait for their callers |
| F8 | Four things cross that layer the wrong way. The scene takes its glyph's size from the painter. The painter reads the disk's waveform tables by pointer. A lane's waveform is a fixed 32 texels stretched to whatever width the scene asked for (536 pixels at the widest). What the `line` command looks like is defined by the GPU's sampling | `ui/view.zig:68-69`; `display/Painter.zig:32,97`, `runtime/Ui.zig:121-123`; `Painter.zig:65-68` and the ledger (UI/Interaction); `Painter.zig:207-263` | each is turned round in [the seam](#the-scene-and-the-display) |
| F9 | The thread that draws is the thread that reads the controls, and the call that hands a frame to the GPU blocks it: 8.9 ms at the longest in the probe, 15.2 ms in the program, measured on the unit. A press that arrives then waits for it | xzii `spec/display.md:383-400`; `runtime/Ui.zig:129-193,246-260` | a control is not to wait behind a frame (Q5) |
| F10 | The hot data is laid out against the cache. A lane is 448 bytes with 336 bytes of points between the bytes a block touches; a block refills a 256-frame window where 129 are used; the deck's snapshot is 864 bytes copied three times a frame; a load's record carries a 376-byte track; the arena's page table is 262 KiB scanned whole | R23, R24, R26, R22, R27 | [The layout](#the-layout-of-what-is-hot) gives each a size to hold to |
| F11 | A block's position and rate are `f64`, worked a frame at a time; the build keeps the safety checks, so a position that is not a number is a panic on the deck thread | xzii `engine/lane.zig:24,150,227-246` | none of it moves: a position and a step are the sinc engine's whole numbers |
| F12 | What is on `main` here already follows the rules asked for: pure decoders, unions for state, one table a subject, no allocation. Three small things to do as their callers arrive: `links/Reader.next` loops until the node is empty, which a deck thread must bound to a count a block; `app/Thread.Spec` has no default class; `timing/relation.zig` works a fit in `f64` and 128-bit integers, once a turn, uncosted on the unit | `src/deck/links/Reader.zig:48`; `src/deck/app/Thread.zig:24`; `src/deck/timing/relation.zig:124-150` | the refactor's risk is in the 30,000 lines that have not moved, not in the 10,000 that have |
| F13 | Nothing of zlktr-xz has run on the unit, there is no root image and no packaging here, and the release kernel has never booted anywhere | the inventory, section 2; the coordinator | the prototype is proven on the emulator first; the unit is its own step (P16) with its own risks |
| F14 | The emulator can stand for every far end the flow has: the five links and the touch controller (the runner already speaks for them), the sound path's far end with a capture of what the links saw, the picture scanned out as an image, and a stick: a raw image file plugged into the USB-A port and pulled from it over the machine's monitor while it runs (the emulator's session, 2026-11-22, relayed by the coordinator; its README's monitor table is the authority for how). Today that port holds one device with no hub, at full speed; the unit's hub with its two ports, a stick at high speed behind it, is promised by the emulator's session and is what is planned for | xz-emu `README.md`, the monitor table and the files of a run; `tools/emu_test.zig` | the whole flow can be a machine case with the runner as the hands and the ears (P15). A case names a stick as the unit does, behind the hub; nothing is written for the one-port state |

## The design

### The rules of structure

| Rule | Is |
|---|---|
| Values in the middle, effects at the edge | A decision is a function of what it is given and returns what is to be done: `engine.next`, `control.step`, `scene.build`, the disk's machine, the reader's schedule. A system call is made by a thread's body and by nothing a thread's body calls into for a decision. This is the shape `supervisor/turn.zig` and `links/control_map.zig` already have |
| One ring, one union | What a thread is sent is one tagged union on one `rt.Ring`, defined in one file both ends import, switched in full with no `else`. What a thread says of itself is one value in one `rt.Published`. There is no third way between threads (core `docs/spec/realtime.md`) |
| A state is a union | Wherever a field means something only in some states, the state is a `union(enum)` and the field is in its case: the review's R4, R11, R15 to R19. An optional beside a flag is the sign of one |
| A render returns its report | Nothing in `engine/`, `sinc/` or `dsp/` stores an atomic, reads a clock or counts into shared memory. The deck thread publishes what they return (R20) |
| A size is stated where the type is | A hot type's size and a ring's element are asserted at compile time beside the type, as core's ring states `element_bytes` |
| A number has one home | `src/deck/config.zig`, with its source (AGENTS.md) |
| The portable application imports no device | `engine`, `sinc`, `dsp`, `control`, `scene`, `library`, `timing` import zlktr-core and each other, never `os`, a link's node, a PCM device or a GPU. What a device is to them is a value: a `Change`, a block of frames, a `DrawList` |

### The threads and what passes between them

| Thread | Class, core | Wakes on | Is sent (its ring) | Publishes | A turn's bound |
|---|---|---|---|---|---|
| A deck's, two of them | FIFO 80, the audio core | its PCM device ready for a block | `engine.Command` | `engine.Report`, once a block | a block: a fixed number of commands and jog replies taken, one resample, one write |
| Controls (xzii's I/O thread) | default, core 2 | a link's node, the touch device, a device event, an answer | nothing: it is where input enters | the controller's view: what is shown, which row is chosen | a fixed number of records a wake; no call that waits |
| Draw | default, core 2 | the frame shown | nothing | nothing: its counts go to the stats | one frame: one list built, one hand-over to the GPU, which may wait |
| Disk | default, core 2 | a read done, a request, a device event | `library.Request` | a page of rows; each deck's track facts; the waveform tables | not a hot path: it may wait on a stick. Nothing waits on it |
| Remote | none of its own for reading | | | | Decided, Colin, 2026-11-22 (the files plan's Y2): a library on another device is read by the disk thread, a drive and a 9P peer on its one ring, with a helper thread for the calls that wait (mount, unmount, a directory's entries). See [files-plan.md](files-plan.md). Where the deck as a server runs is decided when that is built |

Drawing is on a thread of its own (Q5, answered). The timing thread is left out of the
prototype and is planned work (Q7, answered): a deck's `timing.Report` is published from
the first block, since the deck thread fills it from the status call it makes anyway, and
[what is kept open](#what-is-kept-open) says what else is held for it.

### The engine

A first sketch. The plan that holds the deck thread, its state, its `Command` and its
`Report` now is [deck-thread-plan.md](deck-thread-plan.md), and where the two differ that
one stands: `Command` has no `stop` (the stop is the thread frame's), a load carries the
`Loaded` it reads by and the track's length, `plan` and `after` stand beside `next`, a deck
publishes one value with its clock inside it, and the jog's step waits for P0. The block is
built ([spec/engine.md](../spec/engine.md)). What is kept from here: the press table, the
layout of what is hot as targets, and what is kept open.

Proposed, for the track deck with one stereo file (a set of one stem; D3 as the sinc plan
proposes it). It is the review's R4, R15, R20 and R23 as written there, cut to what the
prototype sends.

```zig
/// What a deck's thread is sent. 16 bytes at most, asserted.
pub const Command = union(enum) {
    /// A track the disk has made ready: where its audio is and its length, in the
    /// arena's frames. A handle and a number, never the track (R22).
    load: Loaded,
    unload,
    press: Button,
    release: Button,
    /// The deck's speed against the file's own, in parts a million (core's `tempo_ppm`).
    tempo: i32,
    stop,
};

pub const Button = enum { play, cue };

pub const Deck = union(enum) {
    empty,
    loaded: Playing, // the hot part, below
};

pub const Transport = union(enum) {
    /// Still, the playhead kept.
    stopped,
    playing,
    /// Sounding while a button is down; let go, the deck stops and returns to the point.
    held: Held,
};

pub const Held = union(enum) { cue }; // `hot_cue: Slot` arrives with hot cues

pub const Wheel = union(enum) {
    /// Nobody on its top. Turned at the rim, it bends the speed.
    free: Bend,
    /// A hand on its top: the wheel is the speed, whatever the transport.
    touched: Hand,
};

/// One command applied. Pure: what it returns is the whole of what changed.
pub fn next(deck: Deck, command: Command) Deck

/// The step this block is made at, from all of it at once. It is the deck's speed and
/// nothing else: the arena holds the output's rate.
pub fn stepOf(playing: *const Playing, tempo_ppm: i32) sinc.Step
```

| Press | With the deck | Does |
|---|---|---|
| PLAY | stopped | plays from the playhead |
| PLAY | playing | stops, the playhead kept |
| PLAY | held by CUE | goes on playing when CUE is let go |
| CUE | stopped | sets the cue point at the frame that is heard, and sounds while held; let go, stops and returns to it |
| CUE | playing | returns to the cue point (the start, where none is set) and stops |

These are xzii's rules (`engine/machine.zig:185-222,368-379`), which nothing ever sent it;
they are written here as the union's cases, not carried.

A block on the deck thread, each step bounded by a number in `config`:

| | Step | Bound |
|---|---|---|
| 1 | Take commands from the ring; apply each with `next` | a fixed count a block; what is left waits a block |
| 2 | Read the deck's jog link (P5) | a fixed count of replies: the link gives one a millisecond at most, a block is 2.9 ms |
| 3 | `stepOf`, held to the greatest step, the held blocks counted | |
| 4 | `sinc.spans`: which frames this block reads | two spans |
| 5 | Fetch them from the arena as `f32`, onto the stack: one switch on the file's depth, outside the loop (R24); a page that is not resident is silence, counted (C4) | `sinc.spanFrames` frames a span |
| 6 | `sinc.resample` | 128 frames; 32 to 128 taps a frame |
| 7 | To the device's samples, clips counted (S5); one write; one status call | |
| 8 | Publish the report | one copy of a fixed size |

An empty or stopped deck makes a block of silence by the same steps 1, 2, 7 and 8: there is
no second loop for a deck with nothing in it.

### A set of stems

Colin, 2026-11-22: a stereo file for now, and the abstraction is to scale out to stems with
many lanes in a deck. So what a deck plays is a set from the first change, and the
prototype's set has one stem. Nothing below is a second path: it is the same loop at a
count of one.

| What | How many | Where |
|---|---|---|
| Position, step, the loop in force, transport, wheel | one a deck: a set has one playhead (C7; D3) | the hot part |
| A stem: its level and the load it reads by (`arena.Loaded`: the lane and which load of it) | one a stem, `config.deck.stems` of them: 1 now, 8 for a stem set | an array beside the hot part, 8 bytes a stem, read every block. A set's mutes are a `u8` beside the stems, a bit a stem. Built: [spec/engine.md](../spec/engine.md) |
| The fetch (step 5 of a block) | once a sounding stem, the same two spans each, added into the one run on the stack | `engine/block` |
| The resample (step 6) | once a deck, whatever the count: a sum of stems resampled is the stems resampled and summed, so the filter runs on the sum | `sinc/` |
| `Command.load` | one, carrying the set's handle. The disk publishes each set's stems in a table the handle names, so the command is the same 16 bytes for one stem or eight | `engine/command` |
| `Report` | one a deck, with a bit a stem for one whose audio at the playhead is not resident | |
| The arena's lanes | decks times stems; a reservation follows the deck's one playhead | stream C |

A stem's level and mute are cases of `Command` that arrive with what sends them. What eight
stems add to a block at a speed of 1 is seven more fetches of 159 frames; the resample's
8,192 multiply-adds do not change. The stack's two spans do not grow.

### What is kept open

What the prototype leaves out and must not make harder. Each is an added case or an added
published value, never a change to what is already sent.

| Later | What the prototype already keeps for it |
|---|---|
| The timing thread; a deck following a clock | `timing.Report` is published every block from P2. `stepOf` is the one place a speed is made, as a sum of its parts: the slider, the rim's bend and, later, a followed clock's bend, which is where xzii's `follow` sat, between the machine and the render. What timing gives a deck is a published value the deck reads once a block, beside its ring. `Report` carries the one `Transport` (R4), which the timing report and the screen are both made from |
| Hot cues, loops, slip, reverse | a case of `Button`, a case of `Held`, a field of the hot part; `sinc.resample` already takes a loop and a negative step |
| Stems | [above](#a-set-of-stems) |
| A library on the network | a case of `Source`; the request does not change. 9P and the stream protocol are a session of their own, after the basics (Q3) |
| The database | the source behind a page of rows (Q2, open) |
| The jog's own display | not a display in this plan's sense: a stream of images written to the jog's link as frames. It is a link's output, made from the same reports the scene reads |
| Another device | `display/<device>/` beside `xdj_xz/`; the scene and the list do not change |

### The wheel

Not on the proof of concept's line: it waits for P0, in the deck thread's plan as here.

Decided by Colin, 2026-11-22: the deck makes a speed of the wheel, by a multiplier that is a
number of its configuration. Proposed with it:

| | |
|---|---|
| Who reads it | each deck's thread reads its own jog link, as xzii's plan had it (`deck.jog-path`): the thread holds a `links.Reader` on a descriptor the controls thread opened and lent, and never a `Link`. A hand's movement then reaches the sound within a block, and no other thread is on that path |
| What it reads | the reply's time and its counter. From two replies, a speed; from the touch, `Wheel.touched` or `Wheel.free`. A pure decoder, `links/jog.zig`, beside the control map |
| Inside a block | a straight ramp from the last block's step to this one's: the sinc plan's S6, which `resample` takes in this change, its first caller |
| What P0 must show first | which bytes are the touch; which way the counter runs; what it reads at rest; what one turn is |
| If P0 shows PLAY and CUE in the jog link's reply | they are decoded by the same reader on the deck's own thread, and no press crosses a thread at all. The schematic suggests it; nothing measured says so |

### The layout of what is hot

Targets, each to be asserted at compile time where its type is, and held against the audio
core's first level cache: 32 KiB, which the two deck threads take turns in.

| Data | Today in xzii | Target | Touched |
|---|---|---|---|
| A deck's hot part: position, step, the loop in force, transport, wheel, the track's length, the handle of its audio | 448 bytes over four separated stretches (R23) | 64 bytes at most, together, with nothing another thread reads in it | every block |
| The cue point and what else is a point | 336 bytes inside the lane | apart, in core's points; read on a press | a press |
| `engine.Report` | a snapshot of 864 bytes, copied three times a frame (R26) | 96 bytes at most, asserted, read in place: the deck thread's plan's figure ([deck-thread-plan.md](deck-thread-plan.md), the data model), which stands. This plan first said 64; what its readers ask of it (the tempo, later the loop) does not fit | written a block, read a frame |
| `engine.Command` | 80 to 128 bytes; a load carried 376 more (R22, R26) | 16 bytes; a ring of 64 is 1 KiB | a press |
| The sinc kernel's table | | 8 KiB, one constant for both decks (built) | every frame |
| A block's source, on the stack | a 256-frame window refilled each block (R24) | two spans: 2.5 KiB at a step up to 1, 18 KiB at 8 (the sinc spec) | every block |
| A block's output | | 128 frames: 1 KiB as `f32`, 1 KiB as the device's | every block |
| The arena's page table | 12 bytes a page, 262 KiB, scanned whole to evict (R27) | a `packed struct(u32)` a page; a lane's own pages walked from its ends | the disk thread; a deck reads one entry a span |
| A grid's anchors | 16 bytes with 4 of padding | done in core: two arrays (R28) | not in the prototype |
| The draw list | 109 commands of unstated size | 16 bytes a command, about 6 KiB with its glyphs at 256 commands and 512 glyphs ([ui-plan.md](ui-plan.md)) | a frame |
| A page of the library | | a fixed row, twelve of them: about 1 KiB in a `rt.PublishedList` | a turn of the encoder |

So at a step up to 1 a deck's block stays inside about 14 KiB. At the greatest step it is at
the cache's edge, which is the sinc plan's worst case and counted. None of it is measured:
the measuring program (P17) is what turns these into readings.

### What the prototype asks of stream C

Stream C is the development session's, plan first. What the sinc engine asks of it (C1 to
C7: the conversion at the load, what is resident, the run of frames in one call, the
playhead's speed) is the sinc plan's to say and is not said again here:
[what it asks of stream C](sinc-plan.md#what-it-asks-of-stream-c). This is only the order
the flow needs C's pieces in, so that the first to be built are the ones the flow waits for.

| | Piece | With |
|---|---|---|
| 1 | The arena, reserved and locked at the start; a page as a `packed struct(u32)`; the run of a lane's frames the sinc plan asks for | R27; C3, C4 |
| 2 | The headers of WAV and AIFF; the loader, converting a file at another rate as it fills a page | C1 |
| 3 | The reservation and the schedule; the reader on its ring | C6 |
| 4 | The disk's machine: a lane as one union, a load that commits at one point, a job as one union | R11, R3, R17, R2 |
| 5 | The disk thread on the frame, in the default class | the inventory, stream C |
| 6 | The stick: found by its device event, checked, mounted under `/run/stick/`, pulled (the deck's audio becomes silence and the lane is gone), ejected at the stop | the inventory, section 7 (what xzii-services relies on) |
| 7 | The waveform table, built as pages arrive | |
| 8 | FLAC | after the flow runs on PCM |

### The library

Colin, 2026-11-22: network disks behave like local. So there is one thing asked, whatever
holds the library, and the thread that holds the source answers it:

```zig
/// Where a library is. What is asked of it does not depend on the case.
pub const Source = union(enum) { stick: Stick }; // `remote: Peer` arrives with its session (Q3)

pub const Request = union(enum) {
    /// One page of rows, from a place in the listing.
    list: struct { library: Library, from: Cursor },
    /// The row's audio made ready for a deck.
    load: struct { deck: board.Deck, row: RowId },
    unload: board.Deck,
    eject: Library,
};
```

A page is a fixed number of fixed rows in a `rt.PublishedList`; the controller holds the
cursor and the chosen row; the scene draws the page. `load(lane, path)`, the path table and
`--play=FILE` never come here (the inventory, section 8). What a row is made from is Q2.

### The scene and the display

A first sketch, from reading xzii. The plan that holds this seam now is
[ui-plan.md](ui-plan.md), the screen's own, and where the two differ that one stands: the
primitives are a library of their own, three of them with an ink and a cover on every
command, the list carries placed glyphs, and a driver's limits are facts of its type. What
is kept from here: the three layers, the list as the seam, plain commands with no pointer,
a colour as an index, a display checked at compile time, drawing on its own thread, and
the waveform table as a type below both.

The seam Colin asked for. Three layers, with one direction between them:

| Layer | Is | Knows |
|---|---|---|
| `scene/` | the application's picture: layout, palette, font, and `build`, a function from the decks' reports, the library's page and the controller's view to a `DrawList` | the model. No device, no thread |
| `scene/DrawList.zig` | the primitives. The whole of what a device is asked to draw in a frame | nothing |
| `display/` | the contract a device's display meets, and under `display/xdj_xz/` the one that meets it here: the painter, its atlas and waveform ring, the 3D core's command stream, the kernel's GPU and mode-setting calls | the device, and the primitives. Not the model, not the scene's layout |

The primitives, as plain data with no pointer, so that a list can be compared in a test,
kept, and sent:

| Primitive | Says | Change from xzii |
|---|---|---|
| `fill` | a rectangle of one colour | coordinates as 16 bits |
| `text` | a run of the scene's font at a place, in one colour | its bytes are in the list's own storage, by offset and length, not a borrowed slice |
| `line` | a line one pixel tall across a width, at a part of a row: lit over the two rows it lies between, in proportion | the look is stated here, not left to a GPU's sampling |
| `wave` | a waveform in a rectangle: which deck's, whole or scrolling from a row, which way | the rectangle is the truth: how many texels a device spends on it is the device's, from the width it is given |

A colour is an index into the scene's palette, which a display is given as values once: a
command is smaller, and a device chooses its own pixel format. `symbol`, `outline` and
`trail` come with what first emits them.

What a display is to the program, checked at compile time against the one type the build
chose for the board; no table of function pointers, no second path:

| Call | Does |
|---|---|
| `open` | takes the device; says its facts: the picture's size, its period, the most commands and glyphs a frame |
| `font`, `palette` | given the scene's glyphs as bitmaps and its colours as values, once and when they change. How they become textures is the device's |
| `draw(list, waves)` | makes the frame from the list and hands it over. `waves` is the deck's waveform table, a portable type the display reads rows from as it needs them |
| `wake`, `shown` | a descriptor that is readable when a frame has been shown, and when that was: what the next frame's time is worked from |

How each of F8's four is turned round:

| Was | Becomes |
|---|---|
| The scene asks the painter for a glyph's size | the font is the scene's; the display rasterises what it is given |
| The painter holds pointers into the disk's modules | the waveform table is a type below both (`waveform/`, its column zlktr-core's), handed to `draw` |
| 32 texels stretched over any width | the display sizes its texels from the rectangle |
| A line's look is the sampler's | the look is the primitive's definition |

What this buys beyond another device: `scene.build` is tested by the list it makes, with no
GPU in the test; and a display is tested by lists made in its test, with no application.

Of xzii's `gfx/`, the 2D core's encoder is not moved (decision 5 of the inventory); the two
types the 3D stream borrowed from it (`Buffer`, `Reloc`) move with the 3D stream.

### Where it lives

The inventory's section 9 with three changes: `render/`, `screen/` and `gpu/` become one
device's directory under `display/`; `library/` is the listing, not xzii's codecs; and the
thread bodies are the only place effects are joined.

```
src/deck/
  main.zig  config.zig
  app/        start, stop, options, the memory reserved and locked, Thread, stats
  threads/    deck, controls, draw, disk, remote: a body each, and nothing else
  engine/     command (Command, Report), deck (Deck, Transport, Wheel, next, stepOf), block
  dsp/  sinc/                       built
  audio/      output: the kernel's PCM device
  arena/  codec/  reader/  disk/  waveform/        stream C
  library/    request, row, page, source
  remote/     the 9P client's session, over core's machine
  links/      built; jog
  control/    Controller (step), bindings
  scene/      DrawList, font, palette, layout, build
  display/    the contract; xdj_xz/: painter, atlas, wave ring, vivante/, etnaviv/, kms/
  timing/     built; its thread after the prototype
```

Who imports whom: core, then `os`; `arena` and `codec` on those; `reader` on them; `disk` on
`reader`; `engine` on core, `sinc` and `arena`'s fetch; `control` on `links`' values and
`engine.Command`; `scene` on core, `engine.Report`, `library`'s row and `control`'s view;
`display` on `scene/DrawList` and `waveform`; `threads` on everything, and nothing on
`threads`.

## The sitting

How it is taken, and the one list for it: xzii-services `docs/stock-capture.md`, "The sitting" (its branch `sitting` at `5385eb44`, landing after its stock-A changes). This plan's takes are its part A, each taken twice, as A1 to A15; take 16, the tempo slider, is folded into its B3; the PLAY takes also serve the stock-image note's play-press window. Parts B and C are the other projects' windows. xzii-services schedules it with Colin once the capture-root image is rebuilt and has booted once on the emulator.

P0, with Colin at the unit. What is certain is what to take: the table below. How it is
taken is xzii-services' to say, to schedule with him and to drive in its own session: it
owns everything that reaches the unit, the stock image, the stock captures and the `unit`
lease, and no session of zlktr-xz takes that lease or runs anything there (the coordinator,
2026-11-22).

Where it stands, from the services session through the coordinator, 2026-11-22: not yet
possible, and at the earliest the day after.

| | |
|---|---|
| The route to the stock software | `xs load` of a stock image by kexec from a utility image: no loader on the unit takes the old image any more. No 3.0 stock kernel has yet started on the unit that way |
| The tool | xzii-services' `tools/stock_capture.py` (`take`, `stream`, `status`) and `tools/stock_screen.py`. It is built for a capture root that is not yet in a stock image that loads: that image is rebuilt after the loader project's campaign lands, and is booted once on the emulator before the unit |
| What did not move | xzii's `unit_capture/panel_buses` and `bus_trace`, its labelled-capture harness. What a labelled take is with the tool that exists is the services session's to say |
| What a sitting changes on the unit | a kexec into the stock image; nothing written to its NAND or its boot settings; a power cycle returns it to what the loader boots |

Each take is one control alone, named, from rest and back to rest, and is taken twice: the
second is the held-out repeat a row needs before it is called validated.

| | Take | Action | Settles |
|---|---|---|---|
| 1 | rest | nothing touched | what every link's reply is at rest |
| 2, 3 | PLAY, left then right | three presses a second apart | its link, byte and bit; pressed and let go |
| 4, 5 | CUE, left then right | three presses, each held a second | the same |
| 6, 7 | the jog's top, left then right | a hand laid on it and lifted, three times, not turned | the touch: its link, byte and bit |
| 8 | the left jog forwards | by the rim, one slow whole turn, clockwise, a mark on the platter back where it began | which way the counter runs; what one turn is |
| 9 | the left jog backwards | the same, the other way | the sign |
| 10 | the left jog fast | spun as fast as a hand spins it, each way, then left to stop | the fastest step (S2); the value at rest; the wrap |
| 11 | the right jog | one slow turn each way | that both decks read alike |
| 12, 13 | LOAD 1, LOAD 2 | three presses each | their link, byte and bit |
| 14 | the browse encoder pressed | three presses, not turned | the same |
| 15 | the browse encoder turned | five detents each way | the counter's step and sign (its row is a candidate today) |
| 16 | a TEMPO slider | with a track playing, moved to the top, read off the screen; then to the bottom | which way is faster, and the range the stock program gives it |

With a track loaded for 2 to 11, so that the stock program is in the state a press means
something in.

## The review's items, and where each is done

So that the work is described once. Items that are core's own, or closed, are not listed.

| Item | In step |
|---|---|
| R2, R3, R7, R11, R17, R27 | P6 (stream C) |
| R4 (one transport), R15 (the lane as a union), R20 (a render returns its report), R23 (the hot part) | P3 |
| R24 (the run sized to the block; one switch a block) | P4 |
| R16 (the deck thread's phase as a union; one stop reason) | P2 |
| R10 (a deck's index) | done in the links; `board.Deck` everywhere else as it arrives |
| R19 (a loan, a watch) | P5 for the jog's descriptor lent to a deck; P14 for the rest |
| R21 (`step` the controller's only writer; one route for effects), R22 (a load's effect carries a handle; a failure is an input) | P13 |
| R26 (one copy of a report, read in place; a small record) | P3, P11 |
| R18, R28 | not in the prototype: timing's remainder, and the grid |
| R29 (a published value's readers moving its line) | P17: measured on the unit with the deck's real readers |

## Steps

Each is a branch handed to the coordinator with what ran. Owners are proposals: the
coordinator assigns.

| | Step | Shows it works | Needs |
|---|---|---|---|
| P0 | The sitting at the unit, under the stock software: PLAY, CUE, the jog's touch, the jog's counter (direction, rest, one turn, wrap), LOAD 1 and 2, the browse press, which way a TEMPO slider is faster. Its rows go into the control map, each with its standing | the rows, and one captured reply as the witness | Colin at the unit ([the sitting](#the-sitting)); xzii-services, which drives it |
| P1 | `app/`: the options, the start as a list of steps, the stop, the memory reserved and locked, the stats; `Thread.Spec`'s class as a union | a machine case: started by the supervisor, in place, stopped by SIGTERM with status 0 |; held: the deck thread's share (its start and stop) is the deck thread's plan's ([deck-thread-plan.md](deck-thread-plan.md)) |
| P2 | `audio/output` and the deck thread's body with an empty deck: silence a block at a time, its phase a union, its report published | a machine case: frames counted at the emulator's sound path; an underrun counted and recovered | P1; held: the deck thread's plan's ([deck-thread-plan.md](deck-thread-plan.md)) |
| P3 | `engine/`: `Command`, `Report`, the unions, `next`, `stepOf` | pure tests: every row of the press table, every case of each union | Q1; held: the deck thread's plan's ([deck-thread-plan.md](deck-thread-plan.md)) |
| P4 | The block: the fetch, the resample, the conversion, the clips counted (the sinc plan's step 6) | pure tests; a system test with an arena | **built** by the sinc session over the arena's `read.run`: `src/deck/engine/block.zig`, [spec/engine.md](../spec/engine.md) |
| P5 | The wheel: `links/jog`, the deck thread reading its link to a bound, the ramp inside a block | pure tests; a machine case with the runner turning the wheel | P0, P4; S2, S6 |
| P6 | Stream C, pieces 1 to 5 above | its own plan's | the development session's queue |
| P7 | The stick (piece 6) | a machine case: a stick plugged, mounted, pulled and put back, the test asking the runner for each by a marked console line as it asks for the links' far ends. The image is made by the case's own build step: a partition table, one exFAT partition | P6; the runner's plug and pull, the development session's to design with stream C; the emulator's hub (F14) |
| P8 | The waveform table (piece 7) | pure tests | P6 |
| P9 | FLAC (piece 8): in the prototype (Q4) | pure tests | P6 |
| P10 | `library/`: the request, the row, the page; its first source; a load by row | pure tests; a machine case: a page of a stick's rows | P7; Q2 |
| P11 | `scene/`: the list with its four primitives, the font, the palette, the layout, `build` for the decks' view and the browser's | pure tests on the lists made | |
| P12 | `display/`: the contract and `xdj_xz/` | a machine case: a list made in the test, the emulator's picture read back | P11 |
| P13 | `control/`: the controller's `step` over one union of inputs, its effects routed in one place, the bindings (browse and tempo are charted; the rest from P0) | pure tests | P3, P10; P0 for its rows |
| P14 | The controls thread and the draw thread: the links, touch, device events and answers in; the frame out | machine cases: a touch reaches a target; a frame every period | P1, P12, P13; Q5 |
| P15 | The flow as machine cases, the runner as the hands and the ears: a stick in, the encoder turned, a row loaded, PLAY, the slider moved, CUE; a tone file's pitch read at the sound path at each speed; the picture read back | the cases | all above |
| P16 | The unit: root images and packaging (stream H's remainder), then the first load, with someone able to power-cycle it | Colin's ear and eye; the stats | P15; the development session |
| P17 | The measuring program: a block's cost at each step, a frame's cost, a report's readers (the sinc plan's step 5) | readings on the unit, mean and worst, written into the specs | P4; the unit |
| P18 | After the basics, in the session 9P and the stream protocol are given (Q3). In zlktr-core: the client's 9P machine | core's own tests | asked of core's session then |
| P19 | The same session's. `remote/` and its thread; `Source.remote`; the pairing code on the screen | a machine case against the desktop's `zlktr serve` | P10, P18; Q3 |

What can run at once: P0 (Colin), P1 then P2 (one session), P3 (the sinc session, or one
beside it), P6 (the development session), P11 then P12 (one session). Five lines of work,
of which only P6's has an owner today. Most of it is pure tests; the emulator's two places
are needed by the machine cases of P1, P2, P7, P12, P14 and P15 only.

## Milestones

| | Seen | After |
|---|---|---|
| M1 | The program in place on the emulator, both decks writing silence, a clean stop | P1, P2 |
| M2 | A screen: the two decks' view drawn, a touch reaching a target | P11, P12, P14 |
| M3 | A library: a stick's rows drawn, the encoder moving through them | P7, P10 |
| M4 | A loaded deck: a row chosen, streamed, ready, its waveform drawn | P6, P8 |
| M5 | PLAY and CUE; the TEMPO slider through the sinc engine; heard at the sound path | P3, P4, P13; P0 for the buttons |
| M6 | The wheel: a bend at the rim, a hand on the top | P5 |
| M7 | On the unit | P16, P17 |
| M8 | After the basics: the same library and the same load from the desktop app | P18, P19 |

## Questions for Colin

| | Question | What is known | Proposed |
|---|---|---|---|
| Q1 | Is the engine released for the track deck in this shape: the review's R4, R15, R20, R23 and R24 as written, one stereo file a deck for now (D3: a set's lanes are its stems), a deck's kinds left for when a second kind exists | the engine has waited on your word; the coordinator has not been told what you settled with the sinc session | yes. Without it P3, P4, P5 and P13 do not start. **Answered, Colin, 2026-11-22: "a stereo file for now the passes through the window sinc module works here. Let's make sure we can scale the abstraction out to stems with many lanes in a deck."** This plan's reading, not his words: the engine is released for the track deck in this shape, and the stem set is designed in from the start ([a set of stems](#a-set-of-stems)) |
| Q2 | The library's first form. (a) The database: a slice of core's schema module, read on the deck. The schema is a draft, the desktop cannot write one yet, and a stick would be made by a generator. (b) The folders: a row is a directory's entry, read a directory at a time on the stick and over 9P, which is what the desktop serves today; file names, no titles; and against xzii's rule that a deck never reads a drive's directories (65 ms a directory on the unit, though here it is one directory an act and off every hot path) | F3 | (b) behind the page of rows, so that (a) replaces the source and nothing above it. It is a stand-in for the database and is said to be one; which is why it is asked. **Colin, 2026-11-22: "this sounds like something we need to visit."** This plan's reading: not decided, and to be talked through with him. P10 waits on it |
| Q3 | The desktop link in the prototype: unsealed, paired by a code, development only, as `ninep-poc` was; or left until pairing and keying are rethought | the seal is not built and the venue features are parked | the stick first (M3 to M7); the desktop last (M8), unsealed, behind the flag the desktop already has for it. **Answered, Colin, 2026-11-22: "not critical, but we'll wire this in when doing file system stuff. 9p and the stream protocol needs to be split into a separate session, but not until the basics."** So M8, P18 and P19 are a session of their own, after the basics |
| Q4 | A prototype that plays WAV and AIFF, then FLAC, and no MP3 | no decoder exists or is chosen (the ledger) | yes; the decoder's choice is taken up beside it, since most libraries are not PCM. **Answered, Colin, 2026-11-22: "yes, Flac for now is fine."** This plan's reading: no MP3 in the prototype, and FLAC is in it (P9) |
| Q5 | Drawing on a thread of its own, so that the controls thread never waits for the GPU | F9: the hand-over to the GPU took 15.2 ms at the longest in xzii's program on the unit (xzii `docs/components/deck/spec/display.md:394-400`). xzii's ui-pipeline plan chose one thread | yes. The seam makes it cheap: the draw thread's only inputs are published values. **Answered, Colin, 2026-11-22: "yes, agreed."** |
| Q6 | When the sitting (P0) is | it gates M5's buttons and all of M6, and needs nothing built: the unit's lease, Colin present, and what still runs of xzii's capture harness, which the coordinator is asking of the services session | the first step of all. **Answered, Colin, 2026-11-22: "I'm at the unit now."** [The sitting](#the-sitting) is what to take |
| Q7 | The prototype without the timing thread: no Link, no MIDI clock, nothing followed | its pure part is built and waits for a deck's report | yes; its thread is the first thing after M7. **Answered, Colin, 2026-11-22: "Agreed, but this is planned work, make sure we don't paint ourselves into a corner."** [What is kept open](#what-is-kept-open) says how |
| Q8 | Whether a second display is wanted to prove the seam | one device proves that the layers are apart, not that the primitives suffice for another | not built for the prototype. If wanted, the cheapest real one is the desktop app drawing a deck's list sent to it, which is also a feature. **Answered, Colin, 2026-11-22: "there is no second display besides the jog wheels and that's more of a stream of images. No, let's make sure we have solid bones."** No second display is built |

The sinc plan's S1 to S6 stay with its session. An answer to a question here is written into
its row with Colin's words and the date.

## Suggestions

| | |
|---|---|
| Measure early | Every cost in this plan and the sinc plan is a count or an estimate. P17 is small and is what decides the taps, the vectors and whether the safety checks stay in the inner loops |
| Vectors after the reading | The sample conversions and the kernel's sum are four-wide `f32` work the A9's NEON does. One loop first; `@Vector` in the same loop when a reading asks for it, never a second loop beside it |
| Sizes as assertions | Each target in [the layout](#the-layout-of-what-is-hot) as a `comptime` assertion in the type's own file: a change that grows a hot type fails the build and is argued there |
| The logic in pure tests | Every decision in this design is a function, so its cases are pure tests that run in seconds. The emulator then carries a few cases that show the edges are joined, which is what Colin asked of the process when he declined a third lease place |
| Hot cues, loops, slip, reverse | xzii's machine has them, tested and never sent. Each comes back as a case of `Button` and `Held` with the binding that sends it, after M5 |

## Not in the prototype

Following a clock, Link and MIDI; hot cues, loops, slip and reverse; stems and deck
programs; resynthesis and key lock; the settings table and `deck.conf`; the jog's own
display; writing anything to a drive; the database, the analysis container and the
whole-library copy; the seal and the venue lock; the recovery tools.
