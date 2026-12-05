# The board

Every open feature, defect and branch, who has it, and its state. The only status document.
A row is changed in the commit that changes its state and removed when it is closed
([AGENTS.md](../AGENTS.md), "The board"). "—" is nobody: take it by writing your session's
name.

States: **asked** (not specified), **specified**, **built** (in `main`, not shown working),
**shown** (seen working at the level of the request; then the row goes).

## Checks

| | |
|---|---|
| `fmt`, `build`, `test` on `main` | pass |
| `fmt`, `build`, `test` and the whole `test-deck` on `origin`, by GitHub Actions on every pushed branch and on `main` once a day | pass on `main` at `8642583`, at the second try: the first failed on one picture ("Process and build"). The checks take about five minutes, the machine tests seven to ten. Of about ten runs of the machine tests there, one has failed by a test |
| Whole `test-deck` on `main` | passes (all six starts) on kernel `c011bf6b` (the display at the panel's full rate; the power controller's driver as its firmware is) and the emulator's release `v20261205-3` (the power controller from its firmware; the panel, the mixer and the jogs still the old byte pipes) |
| On the unit | Its NAND's `ubi` partition is laid out (the owner's word; the kernel's session ran it, the unit's lease held): `system`, `config` and `data`, the system volume `5e3c5789` written by the controller's install from recovery (kernel `b430ae71`, recovery root `4585c392`, in RAM) and read back as the image; the partition as it was before is saved (`../xzii-services/store/flashroot/20261205-014201`, the controller's record, read here). One bad block, inside that partition. Then the utility image `zlktr-utility-0fe938d-3dd6ca09` by `xs load`: UBI attached, `config` and `data` made at the first boot and mounted clean at the second, the identity's record with both lines, the five link nodes, the deck program running (the kernel's session's reading, relayed). The image the loader takes at a power-on is still `zlktr-utility-22d7a79-eb8fb1ac` (kernel `8088cc78`, which attaches nothing and predates the sealed 9P). Not done on the unit: the supervisor's own stop at the switch with the volumes mounted; the release image and the recovery in the kernel's slots; the owner's look at the backlight and the picture |
| Made from `main` for the unit | at `776058a`, with the owner of the machine's state in the program and for kernel `c011bf6b`: the utility root `ad4971a3` and the image `zlktr-utility-776058a-ad4971a3` in the controller's catalog (not selected; its line holds `ubi.mtd=ubi`); the system volume `e472c9f9`; the recovery root `03a36127`. None of the three is booted as that file: the same tree with the emulator's key passes the `root` and `recovery` starts on that kernel. What is on the unit's flash is older (the row above): the system volume `5e3c5789` (the program at `8642583`, before the owner), written from the recovery root `4585c392`, which is the one the controller's writers were shown on |
| `zlktr-core` | the commit in `core.lock` |

## Work lines

One session a line. A line owns its components' specs and board rows, writes the spec of a
feature before building it ([AGENTS.md](../AGENTS.md), "Specs"), and keeps what is portable
out of the deck program (below, "What moves to core").

| Line | Session | Components | Next |
|---|---|---|---|
| Integration | remediation | `main`, this board, `AGENTS.md`, the build, the unit's images | the remote pipeline: the root images and a release on `origin`; failed LOAD; pure tests in a 32-bit container |
| Jog | Deck thread architecture and performance | `jog/`, `engine/platter.zig`, `engine/deck.zig`, `threads/deck.zig`; [controls.md](components/deck/spec/controls.md), [deck.md](components/deck/spec/deck.md), [deck-thread.md](components/deck/spec/deck-thread.md) | a recording of the wheel under a hand, then the thresholds and the hold band from it; the replay reading a recorded trace |
| Cues and loops, the engine | Sinc engine build and design | `engine/block.zig`, and the resampler in zlktr-core (`src/sinc/`, its `docs/spec/sinc.md`); [engine.md](components/deck/spec/engine.md) | the owner's read of engine.md's "Proposed: cues and loops", then CUE built (it needs no charting); core's plan for a beat loop and the points' edits |
| Controls and power | Prototype refactoring and architecture plan | `control/`, `threads/Controls.zig`, the supervisor's stop; [controls.md](components/deck/spec/controls.md), [supervisor](components/supervisor/spec/README.md) | the owner's choices on standby; the standby key's bytes and the loop keys' at a charting run; the Controls rows |
| Links: LEDs, mixer, jog display | Jog wheel interface development | `links/`, `control/jog_view.zig`; [links.md](components/deck/spec/links.md), [jog-display.md](components/deck/spec/jog-display.md) | the owner reads links.md's "Proposed: the lights and the mixer's settings"; the sitting it lists; the mixer's settings to core's `settings.zig`; jog-display.md's Open |
| Screen | UI port development plan | `src/draw/`, `scene/`, `display/`, `threads/Draw.zig`; [screen.md](components/deck/spec/screen.md) | a loading or refused track on screen; the Screen rows; what cues, loops and the mixer settings show |
| Disk and library | Filesystem and cache abstraction layer | `files/`, `disk/`, `arena/`, `codec/`, `waveform/`; [files.md](components/deck/spec/files.md), [arena.md](components/deck/spec/arena.md), [library.md](components/deck/spec/library.md) | the owner's answers on LOAD and eject; the container format's plan from core, for review; core's plan for `src/audio/` (the formats' reading side first, then the files' vocabulary) |
| Network | 9p and network code audit | `net/`, `threads/Net.zig`, the peer side of `files/`; [net.md](components/deck/spec/net.md) | the unit against the desktop's new server; the Network rows; what of the deck's 9P and discovery is still here and belongs in core |

A new session takes a line by putting its name in the table in its first commit; the
session it replaces is archived. A line that needs splitting gets a new row.

Sessions with no line are archived: `zlktr-xz` (the former coordinator), `Architecture
memory review issues`, `Data streaming with 9p controller sync`. `9p protocol development
plan` is not: it holds the handshake, keying and the seal, in zlktr-core. Their work is merged and their findings are rows here.

## What moves to core

The desktop shares the deck's sound, files and library, so what has no machine in it lives
in `zlktr-core` and both programs import it. A piece moves with its tests, through core's
session, and the deck then imports it; nothing is kept in two places. What needs the unit
stays here: the threads, `os`, `board`, the sound device, the panel's card, the links'
device nodes, the supervisor.

How a piece arrives is core's rule (`../zlktr-core/docs/design.md`, "How a piece arrives"):
a plan first, as `docs/spec/<piece>.md` on a branch of core, reviewed before code; then the
code on a branch of core, verified and merged by core's session; then the deck deletes its
copy in the change that adopts core's. Core takes only what a second program needs; std
only, no I/O, no allocation, a machine's numbers as comptime parameters. Audio samples and
DSP state may be `f32`; a position, a time, a tempo or a count never is. A board's bytes
(LED maps, frame layouts, the control map) stay here: core takes the patterns and the
settings' meaning as data a board fills in.

Two tracks run side by side.

**Built in core, not moved** (the desktop's library cannot start without it):
the library's database: the SQLite module, the schema in code, open and migrate, writer and
reader. A module of its own in core, built by core's session (its requirements are core's
`docs/spec/schema.md`). Begun: the SQLite build, a library's create and open, the version
check, the write batch's shape, and a schema in code. The library's shape is settled: one
database file a library, assets a table that points to files, a container format for the
analysis files and the beat grid, all under `.zlktr`. **The tables, the columns and the
container's layout are sessions' proposals** (core's `schema.md`, `tables.md`,
`container.md`, marked so there). Nothing further is built on them (statements, the batch,
the container's code, the deck's reader) until the owner has read them.

**Moved from the deck**, in core's order:

1. `sinc/` and `dsp/`: moved; the deck imports `zlktr_core.sinc`.
2. The audio formats (as `src/audio/` in core), the reading side first (header, info, where
   the audio lies: with core's tags that is the desktop's scanner), then the decoders, the
   conversion and the waveforms.
3. The files' vocabulary, beside core's `listing`.
4. What of `net/` is not machine.
5. Cues and loops over `model.points` and `model.grid`, as pure functions, designed with
   the engine's line.

| Piece | Now | To core | Why the desktop wants it | State |
|---|---|---|---|---|
| Resampler | moved: `zlktr_core.sinc` (core `07465df`), its spec core's `docs/spec/sinc.md`; the deck imports it and its own `dsp/` and `sinc/` are gone | done | the same sound when it previews or renders | done |
| File formats, conversion, waveforms | `src/deck/codec/`, `disk/convert.zig`, `src/deck/waveform/`, `vendor/minimp3/` | yes | it prepares a library: the same decode, the same overview and detail | specified, the order and each piece's interface ([files.md](components/deck/spec/files.md), "Portability"); agreed with core's session. The reading side (the headers, the audio key's region, the embedded picture) is **moved**: core's `audio` (`3222182`, `b41ce04`; its `docs/spec/audio.md`), the deck's copy deleted. The waveforms, the decoders and the conversion are next, each its own plan |
| 9P, pairing, discovery, listing | core already (`ninep`, `mdns`, `listing`, `discovery`); here `net/tree.zig`, the peer half of `files/Files.zig`, the reach in `threads/Disk.zig` | read, file by file ([net.md](components/deck/spec/net.md), "What of this belongs in zlktr-core"). In order: discovery whole, **moved** (core's `discovery`, `c300b00`, with both address families; the deck's `net/discovery.zig` deleted and `core.lock` moved to it); `Pairs` of `net/pairing.zig`, **moved** (core's `ninep.pairs`, `833c3ea`; the keys' capacity a parameter; a response by the code judged on a copy and applied by the host, core `6adcffb`, where `core.lock` now is; a full table now gives up the key kept longest ago); **the root and `device`** of `net/tree.zig` as a piece of a host; the peer half of `Files` with the op vocabulary, when the disk line moves that; the reach once it is one value. Staying: `identity.zig`, `multicast.zig`, `request.zig`, `connection.zig`, `found.zig`, `threads/Net.zig`, `files/dir.zig` | the desktop runs core's discovery (its `a080274`) and core's `Pairs` (`7fbdabf`) and serves core's `Device` record (`4a89359`): what is left for it in this row is the root and `device` laid out once | discovery and `Pairs` moved; the root and `device` next |
| Files and the library | `src/deck/files/` (the ops), `disk/browser.zig`, `disk/preferences.zig`; the library's schema is core's spec with no code | first: the database (schema, open, migrate, writer, reader); then the op vocabulary and the navigator's paging | both ends read and write the same library | specified on the deck's side: [library.md](components/deck/spec/library.md) (the database, as core builds it) and [files.md](components/deck/spec/files.md), "Portability" (the vocabulary, the paging) |
| A deck's model | `engine/deck.zig`, `engine/platter.zig`, `jog/tracker.zig`, `engine/block.zig`, `engine/command.zig` | decided per file ([deck.md](components/deck/spec/deck.md), "Open"): the tracker, the platter's state machine, the deck's step, state and commands to core, after the tracker takes a neutral sample, the thresholds become one parameter and `render` splits into the step and the making; `jog/reply.zig`, `engine/report.zig`, `threads/deck.zig` and the making of the block stay; `engine/block.zig` is the engine line's | another controller, and a deck on the desktop: the model developed and replayed there, the emulator and the unit the last check | decided; the refactors here first, the move after the recording's round |
| Cues, loops, points | core holds `model.points` and `model.grid`; the deck has no cue or loop yet | in core: a beat loop's end from the grid, and the stored points' edits (set a cue, set a loop, clear one); the live behaviour stays the deck's ([engine.md](components/deck/spec/engine.md#proposed-cues-and-loops)) | the desktop edits what the deck plays | split agreed with core's session; its plan branch next |
| Controls: what a control means | `control/step.zig`, `settings.zig`, `surface.zig`, `tempo.zig` | read per file ([controls.md](components/deck/spec/controls.md), Open): the knob's catch-up control and the vinyl times, `Hold`, the slider's line given a calibration, and the deck's controls' rules once the step takes a controller's vocabulary in place of the XDJ-XZ's `Control`; the touch routing and the thread stay | another controller | specified |
| LED patterns, mixer settings | not built | the patterns and the settings' meaning in core; the bytes on the wire stay in `links/` | another controller; the desktop sets them | proposed, with where the line falls ([links.md](components/deck/spec/links.md), "Where the line falls with zlktr-core"); not yet asked of core |
| Drawing | `src/draw/`, `scene/` | `src/draw/` yes, as it is (it imports only core); `scene/` once a screen model replaces the program's types; `display/` no, it is the unit's | the owner wants the screen developed on the desktop and checked on the emulator: the desktop builds the same list and draws it with its own display (screen.md, "Portability") | proposed |

## Waiting on the owner

| Question | Holds back |
|---|---|
| The machine's state ([machine.md](components/deck/spec/machine.md), "Proposed"): the table of states by part; a restart of the program taking the whole start, its settle with it; what the screen shows while the outputs are not yet open; the lights in each state | building the owner of the machine's state; standby stands on it |
| Ten minutes at the unit with the trace on: scratches, fast moves, spins and let-gos, on a playing and a stopped deck | every jog threshold; the hold band |
| Kernel `b430ae71` at the unit, a look: the backlight's levels now rise with the light (read from the service manual's schematic; were the reading wrong, the top level would be dim), wanted at levels 10 to 248, at a step while lit, and at a start with the backlight off; and the screen's flips on the real display controller (were its premise wrong, a flip would time out, visibly, for 10 s) | the kernel's two changes shown on the unit; standby's restored brightness ([controls.md](components/deck/spec/controls.md)) |
| With a preset chosen, does the knob take the time over from its first turn (the value jumps to the knob's place), or keep the catch-up? | the preset row below |
| A deck program that keeps failing: retried for ever at a capped interval, with the failure on the screen? | the supervisor's give-up row |
| Standby ([controls.md](components/deck/spec/controls.md), "Standby and wake (Proposed)"): the shape is settled (below, Supervisor). Still to answer: refused while a deck plays, or the decks stopped? Woken by any key, or the standby key alone? An idle time, and its default? | building standby |
| LOAD with the navigator closed: open the navigator on the last source and load nothing (proposed), in place of the first loadable file? ([library.md](components/deck/spec/library.md)) | the USB browser's LOAD; deleting the first-file rule |
| Which control ejects a stick, and what the screen shows for a full, read-only or unchecked drive | eject; the drive's states on the screen |
| Does a deck ever create a library on a stick with none, or only the desktop? | the deck creating a library |
| The library's tables and columns and the container's layout, as proposed in core (`../zlktr-core/docs/spec/schema.md`, `tables.md`, `container.md`): to be read and settled by the owner. The shape (one file a library, assets a table, a container under `.zlktr`) is settled | everything built on the library: core's statements and batch, the deck's reader, the desktop's scanner |

## The jog

| Item | State | Who |
|---|---|---|
| The record follows the platter exactly and keeps its place | built; never tried on the unit since the rebuild. On the unit's real replies a slow turn tracks within 3 to 7 counts and ends on its count | Deck thread architecture and performance |
| Real replies for a scratch, a fast move, a spin, a coast | none exist; needs the sitting above | Deck thread architecture and performance |
| Lifting the hand off a playing deck returned to the tempo, stopped again for 65 to 75 ms, then returned | fixed in `engine/platter.zig`: only a platter above a hand's speed is caught by its braking. Shown on the unit's three real let-gos by replay; not yet at the unit | remediation |
| Under a resting touch the first 24 counts of a slow move are silent, then caught up at 3% (`hold_band`) | open; with no band the worst lag is 7 counts but a resting hand is heard. Tune against a trace | Deck thread architecture and performance |
| The thresholds are first guesses: `look_back_ms`, `release_ms`, `rest_after_ms`, `hand_speed_ppm`, `grab_*`, `correction_*`, `hold_band`, `counts_a_turn` | open; set from a trace | Deck thread architecture and performance |
| The unit's jog is recorded continuously and summarized (`tools/jog-replay/capture.py`, `trace_summary.py`); the replay still reads the sitting's log only | make the replay read a recorded trace | Deck thread architecture and performance |
| CDJ mode | not built | — |
| CUE | not built; ignored. Proposed: [engine.md](components/deck/spec/engine.md#proposed-cues-and-loops), for the owner to read | Sinc engine build and design |
| After the jog's link stops answering and returns, the count restarts from the raw 16-bit value while a hold keeps its old anchor: the track's place can jump | open (`jog/tracker.zig` `feed`, `engine/platter.zig`) | Deck thread architecture and performance |
| A load during a touched spin judges the platter's stillness at time 0; a nudge keeps the old track's place across a load | open (`engine/platter.zig` `loaded`) | Deck thread architecture and performance |

## Controls

| Item | State | Who |
|---|---|---|
| The owner's start waits its limit twice at a restart of the program: the mixer's and the panel's steps are done only at a reply after their frame, and the driver gives a reply only when it changes. A frame the device already holds changes neither: the panel echoes the same frame; the mixer's reply follows its inputs (on the unit it changed twice in 16,384 transfers). The emulator's models from the firmware show it: a second on each | open (`src/deck/machine/root.zig`, the mixer's and the panel's steps; found by the links line): done at the frame taken, or at the frame gone out once the kernel's key gives that | Prototype refactoring and architecture plan |
| Three noises on the unit, one class, the outputs not muted when they must be ([machine.md](components/deck/spec/machine.md), "What is heard on the unit"): a click before the main screen at a start of the machine; a pop when the program starts with the kernel long up; a pop as the screen goes dark at a restart of the machine | the first, and a power-off, heard clean by the owner at a start and a stop by the power switch, on the kernel's trial key `d818480b` (frames the power controller accepts from the driver's binding, no release until the program asks; the mixer prepared for standby by the kernel at the power-off) with our root `3dd6ca09`: `../xz-vault/sittings/20261205-power-switch-test/`. The second ended on `main` (the settle counted from the decks' readiness). The third stays: a warm restart has no mute in the hardware, the mute once released staying open until a power-down; its quiet is the audio lines' and the streams' order. The kernel's key with that driver is to be handed over; `kernel.lock` moves to it, and the owner of the machine's state to its seam | Prototype refactoring and architecture plan (the owner); remediation (the lock, the images, the runner's invariant) |
| How the outputs are quieted at a stop, a restart and standby. Readings, untested on the unit (the kernel's sessions' of the power controller, the controls line's of the mixer; the unit's test is the kernel's session's with the owner): the power controller's mute opens once, some seconds after power-up, and nothing the host sends closes it again, so asking the outputs down mutes nothing, and every restart of the program, kexec and restart of the machine after the first goes through open outputs. The mixer has no mute either: its standby request makes it hold its DSP in reset with nothing found that releases it short of a power cycle, so it fits a power-down alone; its startup flag is harmless left set; bytes 32 to 35 of its frame are a deck's slider tempo, not a start flag | open. On a warm path nothing the program can ask closes and opens the outputs: the quiet there is the audio lines' and the order of the streams (the kernel's audio drivers' session, and the owner of the machine's state). The mixer's standby is a step of the stop only on the way to a power-down. The mixer's frame is made by field, those named first (the links line) | Prototype refactoring and architecture plan; Jog wheel interface development |
| Nothing owns the machine's state: the order of the start and the stop is the order threads and links are opened in, with one timer; nothing is said at the start's steps; a part cannot be held or a state selected (the owner's ask: a review, and remediation before the boot loader) | built against today's driver ([machine.md](components/deck/spec/machine.md), "What is built"): `src/deck/machine/`, run by the controls thread: "To running" in order, each step said under `machine:`; the stop through it; links' opens write nothing; `/run/deck.machine` in the utility plan. Not built: standby, and a stop that waits on a real mute (none exists on a warm path, by the power controller's firmware). The runner's invariant, remediation's. Never run on the unit | remediation (the review and the spec); Prototype refactoring and architecture plan (the build) |
| Standby and wake | specified (Proposed, rewritten to the owner's shape, relayed: [controls.md](components/deck/spec/controls.md)); waits on the owner's three answers, the kernel's `mculink.standby` (the power controller's lights, the standby light, the key's bit, a lower clock) and the links line's readings (the deck blocks' lights, the jog's dark field, the mixer's standby bit) | Prototype refactoring and architecture plan |
| CUE and the loop keys: the controls' half | specified (Proposed, agreed with the cues and loops line); the loop keys are not charted | Prototype refactoring and architecture plan |
| A click from master and headphones at a restart, about when the first screen comes up (heard by the owner, 2026-12-05; `../xz-vault/sittings/20261205-rollout-click/`), before any unmute. In that window the program writes the mixer its frame (1.58 s; byte 33 not the stock start's `0x10`) and the decks start their streams (1.58 to 1.80 s); the power controller's mute is assumed, not set, while the driver clocks zeros. The owner asks for a review of the power section: named states selected by the program, fields composed by the driver, no replayed frames | three causes found with the owner listening: (1) at a restart of the program the outputs came up tens of milliseconds after the streams and the links' frames, the guard counted on the kernel's clock: fixed here, the settle counted from the decks' readiness (`machine.settle_ms`, 5 s, heard clean; the least being stepped down) and every outputs call said; (2) at a boot the mute is not closed: the driver clocks zeros, not a valid muted frame, from binding: the kernel's session's; (3) at a reset after the stop the mute has not had its time: the outputs call's "down" to return once the muted frame has stood its guard, and the driver's own hold for every other path: the kernel's session's | Prototype refactoring and architecture plan, with the kernel's session |
| The play meter: a load heard 30 s counted on the device holding the file | specified (Proposed: [controls.md](components/deck/spec/controls.md), "The play meter", agreed with the network line); waits on `net-played` on `main`, the channels' on-air flags as controls (mixer reply bytes 24 and 25, the mixer's own rule: kernel mixer.md), and the owner's answer on what counts as heard: the channel on air, and whether a scratch counts | Prototype refactoring and architecture plan |
| With a preset chosen, turning the brake knob updates that time | built otherwise: nothing moves until the knob reaches the preset's value (`control/settings.zig` `choose`). Waits on the owner | Prototype refactoring and architecture plan |
| The lift is settable only in steps of about 45 ms (it shares the 0 to 5 s line) | open | Prototype refactoring and architecture plan |
| Which stop of the knob reads 0, its real lowest and highest readings | unrecorded; a logging run on the unit | Prototype refactoring and architecture plan |
| After lost replies a caught knob's level counts as a hand's change and stops a drive's settings being applied | open (`control/settings.zig` `turned`) | Prototype refactoring and architecture plan |
| A deck event that finds its ring full is dropped, not retried: a ready track or a TEMPO RESET can be lost | open (`threads/Controls.zig`) | Prototype refactoring and architecture plan |
| At a stop with the power controller's node closed, the outputs stay up | open | Prototype refactoring and architecture plan |
| Touches are sent raw; a held finger spreads over tens of pixels and rows are 40 px | open | Prototype refactoring and architecture plan |
| BEAT and the beat fractions | drawn, no effect: no beat grid | Prototype refactoring and architecture plan |
| No machine test presses SHIFT, JOG MODE or TEMPO RESET, or follows a knob value to a deck | open | Prototype refactoring and architecture plan |

## Links, lights and the mixer

| Item | State | Who |
|---|---|---|
| The microcontrollers' fields named and the program's frames made by field, from one description: the kernel's project's reading of their firmware, in its link spec (the owner: "incorporating the firmware finding, name our parameters correctly, and update tests ... the jogwheels, leds, panel, power, everything"). Here: `links/control_map.zig`, `idle_frames.zig` (whole copied frames today), `jog_display.zig`, `record.zig`, [links.md](components/deck/spec/links.md), [jog-display.md](components/deck/spec/jog-display.md), and the tests' and the runner's far ends | asked of the links line; the power controller's side is the kernel's and the controls line's ([machine.md](components/deck/spec/machine.md)). The mixer's start first. What is written here is facts in our own words; the reading stays in the vault | Jog wheel interface development |
| Map the lights, with patterns like play/pause and cue (the owner's request) | proposed ([links.md](components/deck/spec/links.md), "Proposed: the lights and the mixer's settings"): the routes, PLAY and CUE in a jog's byte 6 and their patterns as candidates; the power controller's light blocks, the mixer section's lights and the USB access lights not charted; a sitting needed, its steps listed | Jog wheel interface development |
| Adjust the mixer's settings (the owner's request) | proposed (links.md, "The mixer's settings"): seven validated, the rest read from the stock software; the program writes the recorded frame and sets none | Jog wheel interface development |
| Lights on the power controller: the driver composes its frame from fields and takes no written frame (xz-linux `xz/docs/mculink/spec/power-controller.md`); the program asks the lights and the standby light through the driver's interface | waits on the kernel's next key and its interface; which light each level and flag is, uncharted | Jog wheel interface development |
| The panel's reply is not charted | open | — |
| Each channel's on-air flag as a control (mixer reply bytes 24, 25: the mixer's own rule over trim, master level, fader, isolator kill and crossfader; xz-linux mixer.md), named `on_air`, asked by the network line for "heard" (net.md, "Proposed: the meter", branch `net-played`) | waits on its caller: the rule is the owner's question, and a control comes in the change that reads it. CH2's row is a candidate: a reading under the charting probe is listed (links.md, "What only a sitting at the unit can chart") | Jog wheel interface development |

## Screen

| Item | State | Who |
|---|---|---|
| No machine test holds the draw thread to the panel's rate: the whole `test-deck` passed on the kernel that halves it, on an emulator that gives the unit's timing (`v20261205-1`), where the kernel's own display cases fail | open. The emulator's session gives the cheapest check: its display controller's counters over the monitor (`/machine/ipu1`, `count-frames` and `count-flips`): flips over frames near 1 at 61.6 frames a second is the unit's rate, about a half is the halving. In a start that runs the deck program, by the runner (`tools/emu_test.zig`) | UI port development plan, with remediation for the runner |
| A loading or refused track shows an empty deck with no word | proposed in [screen.md](components/deck/spec/screen.md), "Proposed"; needs the disk line: a loading lane names the file asked and keeps saying the track it holds | UI port development plan |
| Fonts: the face is a 5x7 stand-in; characters outside A-Z, 0-9 and `. + - % /` draw as boxes | open | UI port development plan |
| The overlay's layout, greys, pop time, blink and the three presets' values; the flank block, the menu, the pairing box | built; never shown to the owner; listed in screen.md, "Proposed" | UI port development plan |
| MIXER tab | empty; its shape proposed in screen.md; the list of settings waits on the links line and the owner | UI port development plan |
| INFO: values over 32 characters are cut; a torn read shows a wrong value for a second, and a link's next rate doubled | open (`scene/menu.zig`, `app/lifecycle.zig` `gather`): keep the last good copy of each source | UI port development plan |
| No test runs a touch through the controls and draw threads to a picture | open | UI port development plan |
| Unverified on the unit: the overlay on the knob, INFO's values, the pairing box, the blink | open: a picture of the whole program at the unit closes it | UI port development plan |
| Code no part of the program reaches: `List.line`, `Op.wave_down` and `Way.down` (the painter draws them, nothing makes them), `Limits.width`, `height`, `inks`, `page_width`, `page_height`, `wave_width`, `wave_height` | to delete with their tests; `wave_down`'s number retired | UI port development plan |
| The scene takes the program's types (`engine.Report`, `lane.Said`, `Controls.Said`, `settings.Settings`, `net.pairing.Pairing`, `info.Status`), so it cannot be built apart from the deck | proposed: a screen model of plain fields, filled by the draw thread (screen.md, "Portability") | UI port development plan |
| The cell helpers (a line across a cell, two lines, the mark, a box to a rectangle) are written four times, in `overlay.zig`, `menu.zig`, `pairing.zig`, `browser.zig` | to make one, `scene/cell.zig` | UI port development plan |
| `targets.zig` holds the overlay's timing (`Times`) beside the places | to move to a file of its own | UI port development plan |
| CUE and loop drawing; standby; a stick in the browser | proposed in screen.md; each waits on its line's spec (engine, controls and power, disk) | UI port development plan |
| The jog display's playhead is the next block's place, not where the deck is heard | open (`control/jog_view.zig`) | — |
| The jog display: fields named against an older reading, unnamed literals, the second record copied whole; whether the unit's jog draws our frames is unknown | open ([jog-display.md](components/deck/spec/jog-display.md), Open) | — |

## Files and loading

| Item | State | Who |
|---|---|---|
| A LOAD that is refused drops the track that was playing: the lane is unloaded before the new file is known to load | open (`disk/Loader.zig` `request`) | remediation |
| A LOAD on a stale browser row blanks that deck's screen while it plays | open (`threads/Disk.zig` `dispatchRequest`) | remediation |
| LOAD from a stick takes the first loadable file of its root: a stand-in. A USB file browser | specified ([library.md](components/deck/spec/library.md), "A file browser for a stick"); LOAD with the navigator closed waits on the owner | Filesystem and cache abstraction layer |
| A track over about 17 minutes is refused | open | Filesystem and cache abstraction layer |
| `too_long` and `out_of_memory` end the search instead of trying the next file | open (`disk/Loader.zig`) | Filesystem and cache abstraction layer |
| Cover art is dropped when the last page is made before the file's tail arrives. (The other half, a picture whose bytes straddle a read, is fixed in core's `audio.picture`: it waits) | open (`disk/Loader.zig` `endLoad`) | Filesystem and cache abstraction layer |
| A listing read refused for want of room is never asked again: the load hangs | fixed: asked again at the loader's next turn (`disk/Loader.zig`, `advance`). No test fills the table at that moment | 9p and network code audit |
| A stick prepared on macOS (`._name` files first) can refuse LOAD | open | Filesystem and cache abstraction layer |
| The decoder tests reimplement the loader's decode loop; the only MP3 through the loader is silence | open (`tests/encoded/`) | Filesystem and cache abstraction layer |
| MPEG-2, MPEG-2.5 and 32 kHz MP3 are refused by the rate check | open | Filesystem and cache abstraction layer |
| Waveforms are peak only; one stem | not built further | Filesystem and cache abstraction layer |
| A picture in an AIFF-C `sowt` file is never found (chunk sizes read in the samples' byte order) | built: core's `audio.picture` walks chunks in the container's order (its vector `aifc_sowt_tag`); not seen on the unit | Filesystem and cache abstraction layer |
| A stop during a peer connect runs the full stop time and logs that the drives were not let go | open (`threads/Disk.zig`) | Filesystem and cache abstraction layer |
| `tests/machine/drive/peer_test.zig` asserts the stale-row `refused` over a loaded lane | goes with the stale-row fix | remediation |

## Network and the peer

| Item | State | Who |
|---|---|---|
| IPv6: the release and utility kernels have it built in, the recovery kernel does not, and it is wanted in core as well. The deck is IPv4 only today: its sockets, discovery, the address scripts, the address it shows | proposed ([net.md](components/deck/spec/net.md), "Proposed: IPv6"): link-local always and SLAAC, no DHCPv6, no temporary addresses; a listener a family; discovery on `ff02::fb` beside IPv4's, with the AAAA records in the announcement; a peer connected to over IPv4 first while IPv6 with a scope is unshown on the unit (both agreed with the desktop); core has the AAAA record and discovery with both families (`c300b00`), which the deck runs with its IPv4 address alone; the kernel needs IPv6 built in and nothing optional, and its session's first reading on the emulator gave a link-local address and one from a router's prefix, no temporary one. The addresses are RFC 7217's, not made from the Ethernet address (the owner, 2026-11-30, relayed by the kernel's session): the secret is written before the interface comes up, by the supervisor, and where it comes from is not designed (net.md, Open). **For the owner: what the address row shows with no IPv4 address.** The deck's sockets are not built: they wait on the kernel's readings of the tentative address and of `ff02::fb` across a wire | 9p and network code audit |
| `main` does not build against zlktr-core's `main`: `net/identity.zig` passes the serial to `ids.controllerUid`, which now takes the MAC alone (the owner's decision; core e4237d1) | fixed: the uid is made from the record's `mac` line alone and its serial is not read (`net/identity.zig`, its test). The supervisor still writes the serial, and still says `missing no-serial` for a unit without one, which then has no uid: the supervisor's to change (`src/supervisor/identity.zig`) | 9p and network code audit |
| The desktop pairs by the deck's code; the deck finds it, resumes, browses and loads a file | shown on the unit once, before the 9P change; not since | 9p and network code audit |
| A peer that accepts and says nothing leaves the deck connecting for good; a late flush can end the next session | fixed: the connect and the opening share `config.net.open_within_ms` (`threads/Disk.zig`), and a session's end clears its flushes (`files/Files.zig`, with a system test). No test gives a peer that says nothing, so the deadline itself is not run | 9p and network code audit |
| The 9P rework (`net-async`): the deck's and the desktop's connections on zlktr-core's link; one `list` op for a drive and a peer; a load let go gives its op up at once | on all three mains (core `c934a13`, the desktop `1c79b15`, here). Never run deck against desktop: **open until the unit has run against the desktop's application** (its `4825b88`, which has run on loopback only; how it is started is [unit.md](unit.md), "The desktop"); the emulator cannot show it (it forwards only SSH inward) | 9p and network code audit |
| Everything after attach was in the clear | fixed here: `core.lock` is at core's sealed link (`eff3ba9`), so every message from the attach on is a sealed record, with no unsealed mode. **A deck built from here on cannot talk to a desktop built with a core before the seal**: it needs `zlktr-desktop` at `0188689` or later, built against zlktr-core at `eff3ba9` or later (the desktop takes whatever core is checked out beside it). Shown on the emulator against core's own far end (the area `drive`); not on the unit, and not against the desktop | 9p and network code audit |
| Server slots are taken before authentication with no deadline; mDNS sources are not checked | open (`threads/Net.zig`, `net/multicast.zig`: the source is the socket's to check, before core's discovery is given a datagram) | 9p and network code audit |
| Keys are kept in memory only: any restart of either end means pairing again | by design so far | 9p and network code audit |
| Several peers, deck to deck, the tree beyond `device` | not built | 9p and network code audit |
| No test runs the net and disk threads together, or meets the real desktop server | open | 9p and network code audit |
| A deck binary cannot name the core it was built with | open: `core.lock`'s commit into the program's version (`zbuild/program.zig`) | remediation |
| The network thread ending by itself is not noticed by the beat and never restarted; PAIR still looks live | open (`app/lifecycle.zig`) | 9p and network code audit |
| The program panics if an interface's carrier file cannot be read | open (`net/multicast.zig`) | 9p and network code audit |
| `device` was core's record on the deck and lines of text on the desktop | fixed by the desktop (its `4a89359`): both serve core's `Device` record | 9p and network code audit |

## Supervisor

| Item | State | Who |
|---|---|---|
| The utility plan mounts `ubi0:config` and `ubi0:data` as the release plan does, and goes on when they are not there: development is to exercise the NAND writes the program makes in normal use, not avoid them. The kernel's next key attaches UBI in the utility image for it | built (`plan.zig`, `turn.letGoVolumes`; both plans mount them after the log, and the stop unmounts them, makes one held by a reader read-only, or leaves one held by a writer to the sync); never run against real volumes: no kernel of ours attaches the partition yet | Prototype refactoring and architecture plan |
| Standby is the program's: the lights, the screen, the jogs' displays and the mixer off, the outputs muted, perhaps a lower processor clock; the system keeps running, with no suspend to RAM or disk. Only the standby light stays, which is shared with REC and behaves differently in standby | settled; to be specified from the stock unit's behaviour and built here. The links' part needs the kernel's session (`mculink.standby`) | Prototype refactoring and architecture plan |
| The root on the unit's NAND in place of a RAM root: the kernel's session proposes UBIFS on UBI (`../xz-linux/xz/docs/kernel/notes/flash-root.md`): volumes `system` (read-only root), `config`, `data`; the release kernel mounts `system` and runs the supervisor as init, no initramfs; the utility image keeps the TFTP RAM root. This project's side: the supervisor as init on a mounted root and what it mounts, its stop unmounting the writable volumes, the root as a volume image in the build, what the kernel keeps | specified (Proposed: [supervisor](components/supervisor/spec/README.md), "The root on the unit's flash"); goes ahead, on the emulator first (the owner, relayed by the kernel's session); `config` holds the system's configuration only, a DJ's settings stay on the stick. Built: the system volume's image, by `zig build system-volume` (`zbuild/system.zig`, from the flash layout's numbers in `zbuild/flash.zig`): the utility image's tree without `/init`, with the mount points and `/dev/console`, as UBIFS. Not built: a release userland (the volume holds what the utility image holds, its SSH server and keys with it); a release start in the emulator's runner, so nothing here boots the volume. The supervisor's mounts of `config` and `data` and its stop's let-go are built, the utility plan mounting them as the release does (the row above) | Prototype refactoring and architecture plan, with the kernel's session; the image's build, remediation |
| Before a kexec the controller lets the flash root's volumes go itself (`xs load --stop-deck`: `data` then `config` unmounted, or made read-only when busy, then a sync), with the supervisor running and not told. Harmless today: nothing here opens a file under `/var/lib/config` or `/var/lib/data`. Either let-go's read-only fall-back is refused by the kernel while a file is open for writing (found at the supervisor's stop, `turn.letGoVolumes`): then only the sync before keeps what was written. On a release line there is no hold file, so the program is started again 500 ms after its group is killed | open: two pieces of code let the volumes go. When something writes there, a kexec asks the supervisor, which has the let-go (`turn.letGoVolumes`); the controller's session offers the request | Prototype refactoring and architecture plan |
| The power switch flicked off and on again while the machine runs: the power controller itself powers the machine down and starts it again, whatever the host is doing: the supply off 0.3 s after the switch comes on, back a second later (the kernel's project's reading, run in its firmware harness; not tried on the unit). A hard reset: nothing stopped, the volumes not unmounted, their journals replayed at the next start. The `restart` start expects it (the program told to stop, then the machine starting again) on the emulator's release with that controller | open, two things. The supervisor's restart at a stop's end when the switch reads on again (`supervisor/stop.zig`) is reached by no flick, since the controller's restart comes first: to be kept with its reason or taken out. And the supervisor's spec is to say what a flick costs | Prototype refactoring and architecture plan |
| How long the power controller gives the machine after the switch goes off, by the kernel's project's reading: 100 s from the switch to the supply, inside which the supervisor's 12 s for the program falls. Any whole transfer counts as a frame for that rule (the kernel's session's ruling), so the zeros the locked kernel sends before the program's first frame do not shorten it | settled as a reading; not measured on the unit. A stop during the program's start is read at once (`app/lifecycle.zig`, built) | — |
| A deck program that fails five times in a minute is given up for good, with one log line; a service likewise | open (`supervisor/services.zig`). Waits on the owner | — |
| A hung deck is never killed: the hardware watchdog resets the machine after about 70 s | open | — |
| A stop: one unforced unmount; services not waited for; `reboot(2)` returning leaves the machine up and fed | open (`supervisor/turn.zig`) | — |
| A stop once hung in the controls thread on the emulator | seen once, not reproduced | — |
| No machine test runs KILL at the deadline, power-off by SIGUSR2, the give-up, or a stalled beat | open | — |
| The release plan exists as data; no userland of its own, and no test boots it. (The recovery plan has its image, its tools and its start on the emulator: "Process and build", the alpha row) | not built | — |
| The heartbeat's age is judged by the wall clock: a clock set back hides a hung deck | open (`supervisor/turn.zig` `lastBeat`) | — |
| A child is moved into its cgroup after it has started | open (`supervisor/turn.zig`) | — |

## The deck thread

| Item | State | Who |
|---|---|---|
| The ring wait's count is discarded: a wait that returns nothing is taken for a wake | open (`threads/deck.zig`) | Deck thread architecture and performance |
| A log line and an `open()` can happen in a turn when the jog's node goes; `links/Reader.zig` loops without a count on malformed records | open | Deck thread architecture and performance |
| `ended` is counted every block while a hand turns a held platter forwards at the track's end; clips are counted twice on a block made again | open (`engine/deck.zig`, `threads/deck.zig`) | Deck thread architecture and performance |
| Counts `held`, `missing`, `jog_lost`, `trace_dropped` are never said in the log; the report's `tempo_locked`, `slider_caught`, `platter`, `touch` have no reader: nothing shows the lock | open | Deck thread architecture and performance |
| The turn's cost on the unit was read before the turn read its jog, ran the platter and pushed a trace | measure again | Deck thread architecture and performance |
| The measuring program wrote no jog its display, so on the jog's firmware (and the emulator's model of it) no press of PLAY reached a deck and a reading never began | fixed: `src/measure/turn.zig` writes each jog its display's first frame before asking for PLAY; not yet run on the unit | Deck thread architecture and performance |

## Code only tests reach

Each is deleted with the tests that exist only for it, or given its caller.

| Code | Who |
|---|---|
| The sinc engine's held loop (`engine/block.zig`'s `loop`, core's walk round a seam) | the held loop gets its caller with the loop keys; mutes, stem levels and more than one stem are gone (stems are the second alpha's, the owner, 2026-11-29), and `measure/block.zig` times the program's path | Sinc engine build and design |
| The arena's spare class and eviction: `giveUp`, `demote`, `classOf`, `freePages`, `residentFrom`, `setPlayhead`'s effect (`arena/arena.zig`) | — |
| The jog display's cue, loop and BPM path (`links/jog_display.zig`) | — |
| `Link.Use.read` and `outputsState` (`links/Link.zig`; the latter until the owner reads it); `State.unruled`; `Settings.beat`; seven `Said` counters nobody reads | — |
| `Request.unload`, `volume.Event.eject`, `browser.Action.root`, `Op.volume`, `Peer.forget`; the `Shape.peer = null` branch of `files/Files.zig` | — |
| `List.line`, `Op.wave_down`, the unused `Limits` fields (`src/draw/`) | — |
| The args file `/run/deck.args`; unreachable back-off branches; `Thread.start`'s `setup` parameter | — |
| `os.sched.lockRange`; `board.usb.hubPort`, `hub`, `high_speed`; `board.links.Pacing` | — |
| Source comments: about 200 lines carry a date, a name or a decision id, and about 60 point at documents that are gone | — |

## Process and build

| Item | State | Who |
|---|---|---|
| The recovery root: built and checked on the emulator on kernel `667da933`, whose recovery variant has UBI and attaches nothing. Its start lays the flash root out from recovery with mtd-utils' tools (format, attach, the three volumes at the layout's sizes, the first written and read back, detach), on a blank chip. The boot loader's whole campaign passed on the emulator with this root and kernel: the loader's copies and both kernel slots written by `mtd-block-write` through the controller's writer, every power-cut and write-failure case among them, and `recovery-reboot secondary` starting the loader's second copy from the boot ROM's reset. The controller's real writers, from recovery on the emulator over a copy of the stock software's flash: the install planned from the running tree, the partition saved, formatted and laid out, the system volume written and read back equal; the same again over the laid-out partition; and the stock software's partition restored from the save, reading back equal. Not shown: any of it on the unit; a bad block under `mtd-block-write` | built and published (store key `ad46b23d`; the image does not depend on the kernel key); its id and the two tools' hashes are with the controller's and the boot loader's sessions | remediation |
| An alpha image (loader, kernel, root) from one pinned lock, installed and restored by the controller's commands. This project's two parts: the system volume as a store artifact (`system-volume`, its `mkfs.ubifs` parameters derived from one layout); and the recovery root rebuilt here on a current recovery kernel, with `mtd-block-write` ported from the old project and `mtd-utils` pinned, published with a kind of its own (every write to the unit's flash runs from it; today it is a frozen build of the old project on a kernel older than the `ubi` table) | the system volume: built and published (`zig build system-volume`; store key `8d32ada5`), booted on the emulator by the kernel's session: laid out on a blank chip, then the release kernel `66e1116b` with no RAM root attached it, mounted `system` read-only, ran the supervisor as init, and the deck program started. A second volume (`f0ba99d5`), holding the supervisor's mounts, booted the same way: `config` and `data` mounted (UBIFS made each file system at its first mount), and at the switch-off the supervisor unmounted `data` then `config` and the machine powered off. The utility image mounted them too and let them go the same way. A power cut while a writer held `data`: at the next boot the file system recovered at its mount in under a second on the emulator, a file synced before the cut was whole, and the writer's file lost only its unsynced tail. Not shown: on the unit (the recovery's time there is not measured); by this project's own runner (it has no release start). Its contents were checked once by an independent reader; the build itself checks only the superblock. The recovery root: built (`zig build recovery-root`, `recovery-root-publish`; its one description `zbuild/recovery.zig`, made into an image as the utility root is; `kind` `recovery`, and every tool by path in its manifest), for the `recovery` variant of the locked kernel `66e1116b`: the supervisor's recovery plan, SSH by the same keys' file, mtd-utils 2.2.1 pinned by version and SHA-256, BusyBox's own `nanddump` beside mtd-utils', `kexec`, and `mtd-block-write` and `recovery-reboot` ported from the old project with their forms, words and statuses kept (`src/recovery/`; [recovery](components/recovery/spec/README.md)). Checked on the emulator by the runner's `recovery` start, part of the whole `test-deck`: that kernel variant boots the image; the recovery plan runs with no deck program, nothing of the flash mounted and no UBI; every tool the manifest names is there, the packaged ones saying their versions; `mtdinfo` shows the seven partitions by name; `mtd-block-write` writes one raw erase block of `bb1` on the emulator's blank chip, which reads back equal by the controller's own read (`busybox nanddump -n -o --bb=padbad`), and refuses a short file and an offset off a block's start with the chip as it was; `recovery-reboot secondary` restarts the machine, which comes back in recovery and powers off at its switch. Not shown: on the unit; with the controller's real writers (the start runs the commands the controller's code shows, not the controller); a failed erase or program, and a bad block; which loader copy a `secondary` restart starts (the emulator runs no boot ROM). Not published: nothing of it is in the root store. The recovery kernel has no UBI, so of the UBI tools in the image only `ubiformat` can do its work there | remediation |
| Names still saying `xzii` (`xzii.source=`, `xzii.image=`, `XZII_HOLDER`, the stick's directory) | to be renamed `zlktr` later, with the owner | — |
| The emulator's take of the sound path fails when the host is loaded (failed at a load of 11 to 14, passed twice at 6, on one commit). Seen once: `deck-system` met its 6 s budget at a load of 11 to 16, then passed in a full run at 4. Builds and emulator runs before a landing are not taken in turn, so several sessions at once make the load | open: the take's limit under load, or runs taken in turn | — |
| A binary's budget was set from its time on the development machine, and some of `origin`'s runners are three to four times slower for the short binaries (a whole start there takes 200 s against 145). `deck-system` (about 2 s here) was still running at its 6 s on one, with every other binary inside its budget; its budget is now 15 s. The next nearest on that runner: `drive-machine` at 122 s of 200, `deck-machine` at 30 s of 60 | open for those two: watched in `origin`'s runs. A passing binary's time is said on the console and kept only when a start fails | remediation |
| `far-jog-machine`'s case "a platter turned under a hand, through its count's wrap" failed on `origin` in six runs, always the same: the deck at 19355, the counts at 19600, 20 counts short | cause: the case's last reply, 20 counts, came after a pause that `origin`'s cadence made long enough to be a rest under the touch, so the hold's band (24) held it as a resting hand's jitter, as the spec says. The case's data was wrong, not the program. Fixed in `e8fe9b2`: every reply moves more than the band; `main`'s run on `4d12700` passed, `far-jog-machine` included | Deck thread architecture and performance |
| The runner's stick still fails a start on `origin` now and then, in ways waiting does not cure: a pull's lowest node `in use` after 5 s (once), and a plug finding the stick's throttle group still in the machine after a pull that had answered for it (once, just after a test had slowed the stick and let it go). The short wait it does cure is QEMU's own (the emulator's session) | open: every command the runner tells the monitor and each answer are now kept in the run's directory (`monitor.log`, in a failed start's artifact on `origin`); the next failure is read there. Until then a start that ends at a stick is run again | remediation |
| A picture a test asks for can be the frame before. At one run on `origin`, on a runner a third slower than the others, picture 19 (the NETWORK tab, asked after `awaitFrames(frames(), 3)`: `tests/machine/display/thread_test.zig`) was byte for byte picture 18, the DECK tab before it; every test binary passed on the machine, and the same commit passed when run again | the likely cause is the kernel's: on `667da933` a flip's event could come before the buffer was taken, so a frame counted was not yet the one scanned out. Kernel `b430ae71`, now locked, makes the event wait (the kernel's session: 0 of 20 forced flips early, against 20 of 20). Not shown to end it: it failed once in about ten runs, so only runs will say. `picture_test.zig` now draws a frame once before its picture. `thread_test.zig`'s `awaitFrames(frames(), 3)` stays, and not for the early event: the first frame after a publish may come from a read made before it, the second is made after it, and the third is given only once the second was shown | UI port development plan |
| Every session may push its branch and land ([AGENTS.md](../AGENTS.md), "Landing work"), and `tools/land` pushes `main`. The rule that lets a session do it unasked (`.claude/settings.json`: `git push origin`, `git fetch origin`, `tools/land` allowed; a force push asked about) is not in the tree: a session is refused writing its own permission rules, so the file is the owner's to add. Until then a push or a landing may be refused or asked about, session by session | open; waits on the owner | remediation |
| Pure tests run for the 32-bit target in a container, so no pure change needs the emulator | not built; `zig build` compiles them for the deck meanwhile | — |
| The whole `test-deck` once a day on `main` | scheduled on `origin` (09:17 UTC, `.github/workflows/ci.yml`); its first scheduled run has not happened yet. A failure is seen only by whoever looks (`gh run list --branch main`): nothing tells a session | remediation |
| The emulator's session asks that starts go through `boot`, so `direct` can go | open | — |
| A root image, the utility and the recovery alike, is not the same bytes at every making: BusyBox's cpio writes each entry's inode number and its file system's device number, which are the container's and move from one container to the next (three makings of one utility tree gave three SHA-256s; only those two fields differed). One tree so has several keys in the root store | open (`zbuild/root.zig`, the archive's line): an archiver that numbers the entries itself | — |
| The system volume is not the same bytes at every making: mkfs.ubifs draws the UUID at random and writes each inode's change time as the container has it, and has an option for neither (`zbuild/system.zig`'s header; the manifest says so) | open | — |
| A package the build pins is gone from Alpine's mirror the moment Alpine publishes its successor, and then no root image can be made, here or on `origin`, until the pin moves: BusyBox 1.37.0-r14 went so, and is now pinned at r15 (`zbuild/root.zig`; the areas `root` and `recovery` passed on it). The images in the root store were made with r14 and cannot be made again | open: the pinned files kept by us (a release of this repository, fetched by SHA-256), so a pin is ours to move | — |
| The kernel's session asks: the mute byte pinned at a sitting; names still saying `xzii` | open | — |

## The remote pipeline

`origin` is `AnimeCatGirlIndustries/ZLKTR-XZ` on GitHub, public. `main` there follows `main`
here: a landing pushes it.

| Item | State | Who |
|---|---|---|
| The checks on every pushed branch (`.github/workflows/ci.yml`): `fmt`, `build`, `test`, on an arm64 runner, with zlktr-core checked out beside at its whole history | built; passes | remediation |
| The deck's programs kept from each run (`zlktr-xz-programs-COMMIT`: `bin/deck`, `release/bin/deck`, `sbin/`; 30 days) | built; nothing picks it up yet, and a run's artifact is not a release: it needs a GitHub login to fetch and it expires | remediation |
| The machine tests on `origin` (the job `machine`): the kernel build `kernel.lock` names fetched from ZLKTR-Linux's release by `xzk fetch`, the emulator's release `emulator.lock` names (its SHA-256 and its QEMU's commit checked), ZLKTR-Services checked out for the lease, then `zig build test-deck` | built; all six starts pass on `main`. Three runs failed before any start, none by the tests: a container image's fetch timed out, the runner's package mirror was being synchronised (both now tried again), and the BusyBox pin ("Process and build"). A failed start's run directory is kept as the run's artifact | remediation |
| The emulator's releases with all five microcontrollers from their firmware (`v20261205-4` to `-6`) cannot be the lock: on `origin`'s runners the machine is starved on them. Two probes there: the new kernel on `-3` passes the whole set in the usual time (the tests' start 188 s); the old kernel on `-5`, the mixer's and the jogs' ready lines held 2 ms, takes 392 s, and six binaries meet their budgets, the pure deck tests among them (30 s where they take 4). The mixer and the jogs answer continuously, as on the unit, and the driver's work for them is slow under emulation | open, the emulator's session's: the machine's own speed on a 4-core arm64 host within about a fifth of `-3`'s. Until then the panel's, the mixer's and the jogs' cases run on the old byte pipes, and pass on both by the links line's runs here | remediation |
| The root images from `origin` (utility, recovery, system volume) | not built. Each holds the SSH keys' file, which is never in the tree. For the owner: images made there carry keys from a repository secret (and are then kept private), or carry none and are given their keys when the controller packages them | — |
| A release other projects pick up: a tag, with the programs and the images under their SHA-256s, in place of the root store on this machine | not built; follows the two rows above | — |
| `main` on `origin` protected: no force push, no deletion, the checks required | not set; the owner's setting | — |
| zlktr-core at the commit `core.lock` names must be on core's `origin` before a branch here that moves the lock is pushed, or the checks there fail | kept by core: its session pushes its `main` after each merge it verifies (core's `CLAUDE.md`), so a commit it reports as merged is there. Not checked here before a push | — |

## Not built

Timing thread, MIDI clock and Link; the library database; the mixer thread; loops and the
beat grid; hot cues; a release image.

## Branches

| Branch | State |
|---|---|
| `audio-shape`, `tdm-trial-t2`, `tdm-trial-t2-silent` | TDM trial, parked; never for `main` as they are. On `origin` |
| `review/architecture-memory-20261124` | a review's notes; its findings are on this board or in the specs. On `origin`. To archive |
| `review/firmware-inventory-20261124` (14 commits) | notes read out of the stock software's files. Not on `origin` and never to be: "Never in a commit or a message" ([AGENTS.md](../AGENTS.md)). Its findings are on this board or in the specs. For the owner: the notes to `../xz-vault`, and the branch deleted |
| `load-readings`, `ninep-browser`, `runner-no-nand`, `test-budgets` | wholly in `main`, nothing to push; each is checked out in another session's worktree, to be deleted with it by that session |
