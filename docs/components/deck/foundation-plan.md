# Deck foundation plan

Core owns a deck from its inputs to its audio block, report and lights. A
target supplies an audio sink, a source of decoded audio, decoded input,
display sinks, threads and its device constants. This page says what of that
is not built. What is built is in the specs: a deck's state and its one stream
of events ([deck.md](spec/deck.md) and Core's `docs/spec/deck.md`), its keys
([controls.md](spec/controls.md)), its links and lights
([links.md](spec/links.md)).

Each stage is proved natively or on the emulator before the next begins. Core
lands first; this program and Desktop each take that commit in
`build.zig.zon` and are tested before the umbrella pin moves.

## 1. The deck's turn in Core

The model is Core's. The turn around it is not: taking the events in order of
time, filling the block, and the report, points, counts and trace are in this
program's `engine/` and `threads/deck.zig`, and the turn is composed again by
the jog replay and by each side's test render.

1. Move `engine/block.zig` and the turn's composition to Core behind a source
   interface: given spans of frames, the target fills them.
2. Move the report, points, counts, trace and episodes to Core. This program
   keeps the device's part of a report.
3. Take PLAY and CUE as commands beside the jog's keys, and make the jog
   optional in a deck's description, so that a target without a jog can play.
4. Delete this program's aliases of Core types and both test renders. The jog
   replay calls the same turn.

| Rule | Contract |
|---|---|
| Budget | `turn_budget_us`, 1,000 µs a deck on the XDJ-XZ against a period of 2,902 µs (128 frames at 44.1 kHz). The budget is a target's number in its `config.zig`; the period follows from Core's block and rate constants |
| Work | Bounded by the block's frames and the events drained, with a stated most events a turn. No allocation, lock, blocking call, logging or I/O |
| Storage | The target owns the deck's state, block and source storage and passes them in. Core keeps no global |
| Source | The fill never blocks. It returns the frames it had. Missing frames are played as silence and counted as a starved block |
| Overrun | A turn over budget is counted and its block is still delivered. The target decides what a repeat means |

Check: the jog replay writes the same trace byte for byte before and after
steps 1 and 2. Step 3 changes the trace's text; the replay's parser changes
with it and the replayed blocks stay equal. `zig build test-jog` and the `deck` and `far`
machine areas pass. A test fills short and late and reads the starved count; a
build check refuses an allocator in the turn.

## 2. A deck's controls in Core

Move the map from a deck's control to its command, and a deck's vinyl knob and
slider, from `control/step.zig` to Core. The step keeps the menu, the browser,
the touch screen, the mixer and the pairing. MASTER, BEAT SYNC, MASTER TEMPO,
TRACK SEARCH both ways and USB STOP are known and bound to nothing
([links.md](spec/links.md)): each is bound with what it does.

## 3. Key lock

Core's `docs/spec/deck.md`, "Key lock". Check: a rendered 1 kHz tone stays
within 5 cents at every tempo of the ±6%, ±10% and ±16% ranges. The turn with
stretching on both decks is measured in Core's 32-bit ARM test build and then
on the unit against the 1,000 µs budget before the key is bound; the
emulator's times do not count. A stretcher that cannot meet the budget does
not land.

## 4. At the unit

On 2026-12-21 (deck build `8a878cf`, kernel 7.3.4, the program in standby) the
deck's period was 2,902 µs (mean) over 8,191 blocks a deck, none late, and a turn
took 49 to 52 µs (mean) and 271 µs (longest); the deck of that reading had no
cues, loops or slip. 39.5 M transfers on a jog's link and 56.3 M on the mixer's
had no error, each jog at 1,586 a second, and the draw thread missed 599 reads.
Not read since:

1. The lights: each field of the erp frame set alone, the lamp and its colour
   named. It settles the inferred fields, the colours' order, the flag and deck
   2's offset.
2. PLAY, CUE, LOOP IN and LOOP OUT as they light in each of a deck's states.
3. Each key bound since pressed once; USB STOP's bit confirmed.
4. PLAY, CUE, each pad mode, a loop, slip and each tempo range on both decks,
   with the jogs' displays watched.
5. The jog's recording, parts A to H of [controls.md](spec/controls.md). Part A
   settles the counts of a turn: ten marked turns read 64,800 at 6,480. The
   jog's thresholds are then set from it, each with its statistic beside its
   value, and replayed before they land.
6. The deck's turn, and how late its audio period ends, over ten minutes with a
   track playing, the jogs moved and the displays active: the limit is
   `turn_budget_us` with no underrun.
7. The jog's trace across the program's start and its stop.
8. What the jogs' displays show in standby.

## 5. Desktop

Desktop gains a deck that calls Core's turn with a source in memory and the
host's audio output. It follows stage 1 and is recorded in Desktop's plan.
