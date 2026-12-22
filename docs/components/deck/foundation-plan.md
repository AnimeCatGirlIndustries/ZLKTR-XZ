# Deck foundation plan

Core owns a deck from its inputs to its audio block, report and lights.
A target supplies an audio sink, a source of decoded audio, decoded input,
display sinks, threads and its device constants. This plan moves the deck
to that boundary, binds every deck control and light of the XDJ-XZ to it,
and removes what the move leaves unused. Cue, loop and further deck
functions are then built once, in Core.

Status: the direction is agreed. The [deck state audit](state-audit.md)
found the deck's state held in several places and its inputs applied out
of order; its remediation steps 1 to 5 come before stage 1 here. The
tempo range and master tempo of stage 3 are still to be walked through
with the owner. Work is verified on the emulator
first. A release candidate is then run on the unit. The state below moves
to [the board](../../board.md) and the specs as each stage lands.

## Where the deck stands

| Subject | State at XZ `3c883b8`, Core `548fe48` |
|---|---|
| Deck model | Core's: `next`, `stepOf`, `step`, `after`, pure. The block is left to the program |
| Block, report, points, counts, trace | This program's `engine/` and `threads/deck.zig`. About 1,900 portable lines here. The turn is composed four times: the deck thread, the jog replay, Core's test render and this program's test render |
| Transport | PLAY and CUE reach the model only inside a jog reply. A target without a jog has no transport |
| Tempo | Range fixed at ±10% in `config.zig`. No range selection or master tempo anywhere. The jog display's range field is a copied constant |
| Controls | Ten deck keys have no row in `control_map.zig`: TEMPO RANGE, REVERSE, MASTER, BEAT SYNC, MASTER TEMPO, SEARCH and TRACK SEARCH both ways, USB STOP |
| Lights | Only the jog's four key lights are driven. The power controller's light block is never written, so the pads, pad mode keys and deck keys show stock's last frame whatever the deck does |
| Desktop | No playback: no audio output, deck, decoder or tempo. It shares Core's network and listing modules only |
| Unit | Runs deck build `8a878cf`, before Core's deck model, cues, loops and slip |

## The controls and lights of a deck

Offsets are in the kernel's wire order, bit 0 lowest. Deck 2 is deck 1
plus 12 in the power controller's reply and plus 52 in its frame.

### Inputs

The key bits are read from the charting sitting of 2026-11-23 (the owner's
unit, each key pressed twice on each deck in a spoken order, the links
chart recording every changed byte). Re-read on 2026-12-21 by counting
rising edges per bit: every bit of the power reply's bytes 6 to 11 and 18
to 23 named below rose exactly twice, and bit 4 of bytes 10 and 22 never
rose. The order of presses matches the stock application 1.26's tables bit
for bit. The "never seen pressed" grades in `control_map.zig` and
[links.md](spec/links.md) predate that reading and are corrected. The
TEMPO slider reads larger at the top of its travel in the same sitting;
that the top is slower is the panel's legend and is confirmed by ear in
stage 7.

| Control | Source | Deck 1 |
|---|---|---|
| PLAY, CUE | Jog reply | Bytes 4, 5 |
| Jog touch, direction, count, period | Jog reply | 7 bit 0; 6; 8–9; 10–11 |
| TEMPO slider | Power reply | 2–3, 14 bits, larger at the top |
| VINYL SPEED ADJUST | Power reply | 0–1, 10 bits |
| HOT CUE, BEAT LOOP, SLIP LOOP, BEAT JUMP | Power reply | 6.0–6.3 |
| Pads 1–8, one bit each | Power reply | 7.0–7.7 |
| LOOP IN, LOOP OUT, 4 BEAT, TEMPO RANGE | Power reply | 8.0–8.3 |
| CALL next, CALL previous, MEMORY, DELETE | Power reply | 8.4–8.7 |
| RELOOP/EXIT, SLIP, REVERSE, JOG MODE | Power reply | 9.0–9.3 |
| MASTER, BEAT SYNC, MASTER TEMPO, TEMPO RESET | Power reply | 9.4–9.7 |
| SEARCH forward, back; TRACK SEARCH forward, back | Power reply | 10.0–10.3 |
| USB STOP | Power reply | 10.4, from the stock tables only; not pressed in the sitting |
| SHIFT | Power reply | 11.0 |
| LOAD 1, LOAD 2, QUANTIZE | Mixer reply | 17.4, 17.5, 17.7 |

### Lights

| Light | Route | Field | Evidence |
|---|---|---|---|
| PLAY, CUE, LOOP IN, LOOP OUT | Jog frame header | 6.0–6.3; brightness 4 low nibble | Firmware and wire traces |
| Jog ring, display backlight, display mode | Jog frame header | 7.0 and 5 low nibble; 5 high nibble; 4 bits 5–4 | Firmware and wire traces |
| Pad mode keys ×4 | Power frame | Groups at 0, 4, 8, 12 | Stock tables |
| Pads 1–8 | Power frame | Groups at 16 + 4n | Stock tables |
| RELOOP, SLIP, REVERSE, VINYL | Power frame | 49.0–49.3 | Stock tables |
| MASTER, SYNC, MASTER TEMPO | Power frame | 49.4–49.6 | Stock tables |
| TEMPO RESET | Power frame | 49.7 | Inferred from the schematic net |
| Deck USB | Power frame | 51.0 | Inferred |
| QUANTIZE, LOAD 1, LOAD 2 | GPIO | `xz:quantize`, `xz:load1`, `xz:load2` | QUANTIZE seen; LOAD from the schematic |

A group is four bytes: red 0–30, green 0–30, blue 0–90, and a flag whose
bit 0 is 0 only when the light is fully lit. Stock's settled frame decodes
as HOT CUE white and selected, BEAT LOOP orange, SLIP LOOP blue, BEAT JUMP
red, each unselected key at one fifth, and every pad dim white. Byte 105
carries the shared brightness. All blinking is the host's. 4 BEAT, TEMPO
RANGE, SHIFT, SEARCH, TRACK SEARCH, CALL, MEMORY and DELETE have no light.
Nothing of the power frame's light block has been seen lit by this program.

## Stages

Each stage is proved on the emulator or natively before the next begins.
`tools/test jog`, Core's tests and one machine area at a time are the
routine checks. The whole suite runs once, at the release candidate.

Stages 1 to 5 change Core's public surface. For each, Core lands first;
then this program's and Desktop's `core.lock` move to it and both are
tested (`tools/test xz` areas as above and `tools/test desktop`) before
the umbrella pin moves. Core's development index links to this plan.

### 1. The deck engine in Core

One function in Core makes a deck's turn: drain events, apply edits to the
track's marks, step, read the source, fill the block, and produce the
report, points, counts, trace and light state.

1. Move `engine/block.zig` and the turn's composition to Core behind a
   source interface: given spans of frames, the target fills them.
2. Move the report, points, counts, trace, episodes, the track's marks and
   their edits to Core. This program keeps the device's part of a report.
3. Make PLAY and CUE transport inputs of their own, so a target without a
   jog can play. Make the jog optional in a deck's description. Move
   `fade` and `start`, which are this program's thread lifecycle, out of
   Core's commands.
4. Delete this program's aliases of Core types, Core's test render and
   this program's test render. The jog replay calls the same turn.

The turn runs on the audio path of every target, so Core states its
contract and step 1 is accepted against it:

| Rule | Contract |
|---|---|
| Budget | `turn_budget_us`, 1,000 µs a deck on the XDJ-XZ against a period of 2,902 µs (128 frames at 44.1 kHz). The budget is a target's number in its `config.zig`; the period follows from Core's block and rate constants |
| Work | Bounded by the block's frames and the events drained, with a stated most events a turn. No allocation, lock, blocking call, logging or I/O |
| Storage | The target owns the deck's state, block and source storage and passes them in. Core keeps no global |
| Source | The fill never blocks. It returns the frames it had. Missing frames are played as silence and counted as a starved block, as now |
| Overrun | A turn over budget is counted and its block is still delivered. The target decides what a repeat means |
| Events | A full ring owes the event to the next turn; none is dropped silently |

Check: the jog replay writes the same trace byte for byte before and
after steps 1 and 2. Step 3 changes the trace's text; the replay's parser
changes with it and the replayed blocks stay equal. `tools/test jog` and
the `deck` and `far` machine areas pass. A test fills short and late and
reads the starved count; a build check refuses an allocator in the turn.

The replay proves the move kept behavior only for the motions its
recording holds: two slow quarter turns, three touches and a let-go. Core's
model tests cover the rest by construction, not by a hand. The base itself
(Core's deck model, cues, loops, slip) has never run on the unit. One
delivery of current main with `xs deck` before step 1 shows whether the
base runs there at all; it needs no flash write.

### 2. Controls in Core

1. Move the per-deck control state, the pad modes, the key holds and the
   mapping from a control to a deck command into Core. `control/step.zig`
   keeps the menu, browser, touch screen, mixer and pairing.
2. Add the ten missing rows to `control_map.zig` and correct the grades.
   A key whose function is not built yet is decoded and named, not
   counted as uncharted.
3. Take stock's documented key rules as the defaults: LOOP IN held 700 ms
   makes a four-beat loop; 4 BEAT while looping doubles, with SHIFT halves,
   held 700 ms makes eight beats; LOOP OUT and RELOOP ignore SHIFT; SEARCH
   repeats after 330 ms; SYNC holds at 1,000 ms.

Check: the step's and the control map's tests move with the code and pass
in Core. A machine case presses a pad on a deck whose track has marks.

### 3. Tempo range and master tempo in Core

1. Core's constants name the ranges: ±6%, ±10%, ±16% and WIDE (±100%).
   The deck's tempo holds its range. The slider reaches the model as a
   position and Core scales it, so every target shares the mapping.
   TEMPO RANGE cycles the range. The range persists in settings.
2. The jog status record's range field (byte 16 bits 6–4, 1 to 4) and the
   screen's tempo text take the deck's range. The text's limit of 99.99%
   is raised for WIDE.
3. Master tempo is a deck state, a command, a light and the jog status
   bit, with a time-stretching resampler in Core's audio path that holds
   pitch while tempo moves. The key is bound when the stretcher renders.

Check: model tests for each range and the slider's ends; the jog display
record's field per range. For master tempo: a rendered 1 kHz tone stays
within 5 cents at every tempo of each range up to ±16%, and WIDE is
refused or stated separately. The turn with stretching on both decks is
measured in Core's 32-bit ARM test build and then on the unit against the
1,000 µs budget before the key is bound; the emulator's timing does not
count. A stretcher that cannot meet the budget does not land.

### 4. Lights from Core

1. Core gives each deck a light state: for every light above, off, dim or
   lit, a colour where it has one, and a blink period. The patterns for
   PLAY, CUE and the loop lights move from `control/jog_view.zig`. Pad
   modes take stock's colours.
2. This program routes the state: the jog header, the power frame's
   groups and flags through `MCULINK_IOC_POWER_SET`, and the GPIO lights.
   One encoder turns a colour into a group with stock's scaling.
3. The emulator's power model decodes the groups and flags so a machine
   case reads a deck's lights by name.

The power frame is shared with the standby work, which owns the standby
light and the machine's states. The deck's groups and flags are this
plan's; the write to the frame goes through one function both use.

Check: Core tests for each deck state's lights; a machine case per pad
mode and per deck state; at the unit, the release candidate's chart below.

### 5. One place for each number

| Home | Holds |
|---|---|
| Core `constants.zig` | Musical, audio and protocol values every target shares: tempo ranges, vinyl times and presets, hold times, blink periods, sample format |
| Core `units.zig` | Conversions. No literal 100, 1,000 or 10,000 for a unit in source |
| A target's `config.zig` | Device choices and calibration only |
| `src/board/` | Register, ioctl and wire layouts, including the jog display's record offsets and lengths |
| One Core test fixture | A target's numbers for Core's tests, in place of restating them |

Known duplicates removed: the vinyl maximum (four places), the block of
128 frames, full scale of 2^23, the mDNS TTL, the slider calibration in
Core's tests, the screen layout's `for_tests` copy, and the size limits
restated in tests. Wire, path and listing numbers are consolidated by the
library plan; this plan takes deck, jog, control, audio and tempo.

### 6. Remove what nothing uses

| Remove | Reason |
|---|---|
| `read.pagesOf`, `layout.for_tests`, and `pub` on `catchup.reaches`, `Resampler.begins`, `Arena.beginOn`, `deck_phase.stop_blocks` | No caller outside tests |
| Five deck tests here that repeat Core's model tests, with their duplicated hand helpers | Same behavior asserted twice |
| Three block tests here that repeat Core's resampler tests | Same behavior asserted twice |
| Tests of an internal struct's size or field order: the deck's 232 bytes, the report's 96, the command's 12 and its field order, the phase's block count | They restate a compile-time assert of the implementation |
| Core's `loop_halve`, or bind it | No consumer sends it |
| The spec statements listed below | They contradict the code |

A size or field order that is a wire, ioctl or file layout is a contract
and its test stays, beside the layout in `src/board/`: the jog frame's
header and records, the jog reply, the power frame, the link driver's
record header and the trace's text that the replay parses.

Tests kept are of three kinds: a unit test of one rule in Core, a fixture
test replaying a recorded hand, and a machine case that drives a deck
from a link frame to its audio and lights.

Spec corrections in this repository: CUE "ignored in every state", the
command size, outputs as a step effect, `control.stop_within_ms`, and
file line counts in [controls.md](spec/controls.md) and
[deck.md](spec/deck.md); the stop order, a full ring dropping events, the
platter in the report and a panel link read in
[architecture.md](../../architecture.md) and
[deck-thread.md](spec/deck-thread.md); `Link.Use.read`, the light routes
and the key grades in [links.md](spec/links.md); the section kept from
before the cue and loop plan in [engine.md](spec/engine.md). The partial
write replayed twice ([audio.md](spec/audio.md)) is fixed in stage 1.

### 7. Release candidate on the unit

The candidate is main after stages 1 to 6 with the whole suite passed.

| Delivery | State |
|---|---|
| `xs deck FILE` | Works on the unit's flash image now. Replaces the deck program; `xs deck --back` restores it. No flash write |
| `xs load IMAGE` by kexec | Needs a kernel with kexec on the unit. The flash kernel has none. One kernel-slot or loader write by the standby work enables it |
| Network boot | Needs the loader that finds the image server itself. The router names no boot server |

At the unit, in one sitting with the owner:

1. Lights chart: each power frame field set alone, about 20 steps. The
   owner names the lamp and colour. Settles the inferred fields, the
   colour order, the flag and deck 2's offset.
2. Each of the ten added keys pressed once; USB STOP's bit confirmed.
3. PLAY, CUE, each pad mode, a loop, slip and each tempo range on both
   decks, with the jog displays watched.
4. The jog recording, parts A to H of [controls.md](spec/controls.md).
   Part A settles counts a turn: ten marked turns read 64,800 at 6,480.
5. The deck turn measured with jogs and displays active. The limit is
   `turn_budget_us`, 1,000 µs a deck, with no underrun in ten minutes.

After the sitting the jog thresholds are set from the recording, each
with its statistic beside its value, and replayed before they land.

### 8. Desktop

Desktop gains a deck that calls Core's engine with an in-memory source and
the host's audio output. This is new work, recorded in Desktop's plan when
stage 1 lands. It builds Core through Core's own build definition, the
library plan's decision, not a third declaration of Core's modules.

## Boundaries with other work

| Work | Owns | This plan's contact |
|---|---|---|
| Standby | The power frame's standby light, the machine's states, the link driver, the loader and kernel on the unit | Stage 4 shares the frame's write; stage 7 uses its kexec |
| Library | `src/deck/disk/`, `src/deck/files/`, the peer side of the disk and network threads, wire and path constants, Core's build definition | Stage 5 splits constants by subject; stage 8 depends on the build definition |
| The surface proposal | Superseded by stages 1, 2 and 4, which move its seams into Core | Its equivalence cases are stage 1's replay check |

Stale statements in other repositories are reported, not edited here: the
Linux `mculink` status and mixer spec cite files that do not exist and the
power controller spec says "48 levels, one a light" for twelve groups of
four bytes (the next change in Linux); Core's specs cite open-item numbers
no longer in `open.md` (the library plan's first phase).

## Readings from the unit, 2026-12-21

Deck build `8a878cf`, kernel 7.3.4, in the program's standby. Deck thread
period 2,902 µs mean over 8,191 blocks a deck, none late. Turn cost 49 to
52 µs mean, 271 µs longest. No link error in 39.5 M jog and 56.3 M mixer
transfers. Each jog 1,586 transfers a second. The draw thread counted 599
missed reads; its cause is named in stage 7's measurement.
