# Timing: what was left in xzii, and what brings each back

xzii's `deck/timing/` is 2,692 lines in ten files. What is here is the part of it that ran in
xzii's program. The rest was built ahead of its callers: it is real, tested work, and it was
not moved, because nothing here would call it (AGENTS.md, "How a piece moves from xzii").
This file is the map back to it. A timing branch that brings something over removes its row;
one that leaves something new behind adds one.

Paths are in `../xzii` at its last `main`, `bfd982e7`, unless a branch is named. Sizes are
lines of code with their comments, without tests. xzii's own host tests
were run at that commit on 2026-11-22, from outside its tree: 504 of 516 passed, 12 were
skipped (they need a device), none failed. Every test named below is among those that
passed.

## Not moved

| What | Where in xzii | Size | Its tests in xzii | What it is for | What must exist before it comes |
|---|---|---|---|---|---|
| A clock on a deck's own audio clock: `FrameTimeline`, `onStream` | `deck/timing/timeline.zig:117-158` | 42 | 1 ("a clock on a deck's stream says the same beat for a frame as the timeline for its time") | what a deck is handed so that it can follow a clock sample by sample | a deck that follows a clock (below); zlktr-core's `units.FrameNs`, `beatFramesFromBeatNs`, `beatNsFromBeatFrames` |
| `Timeline.timeAt`, `phaseAt`, `retempo`, `start_beat` | `deck/timing/timeline.zig:84-113` | 25 | 4 | the time of a beat; the beat within the bar; a tempo changed with the beat kept; the beat a count starts from | a caller: a tempo that changes (the `tempo` and `tap` commands, master), a screen that shows a bar or a count |
| `Source.master`, `Source.midi` | `deck/timing/timeline.zig:16-25` | 4 | | the decks' own clock; a MIDI clock coming in | master election; MIDI in |
| `Port` as `usb_b`/`usb_a`, `Choice` and its seven cases | `deck/timing/timeline.zig:10-66` | 60 | 1 ("a follower's choice as a setting spells it, and back") | which MIDI port; a follower's clock as a setting spells it | the settings table; here a port is an index below the ports' count, and its spelling in a settings row is the settings' |
| The f64 conversions `fromBpm`, `framesFromNs`, `nsFromFrames` | `deck/timing/units.zig:36-56` | 15 | 1 | a tempo between the host clock and an audio clock | replaced, not moved: zlktr-core's integer forms (above). The rest of that file is zlktr-core's `units` already |
| MIDI clock in: `Event`, `classify`, `Reader`, the `continue` byte | `deck/timing/midi.zig:37-155` | 119 | 2 ("a clock read back gives the tempo it was made from…", "ticks stamped late by turns still give the tempo") | a clock's tempo and beat from the ticks arriving on a port | the ports' device nodes lent to the timing thread. xzii's branch `timing-midi-in` (`65ef62ba`, 400 lines changed in 8 files) wires it to the USB-A ports; `timing-peers` (`142567d6`) adds two-machine cases on top |
| Of the clocks' relation: the line's slope out (`frameNs`), a frame's time on the host clock out (`timeOf`), `preparesOf`, `ppm` | `deck/timing/audio_clock.zig:118-161` | 20 | the place of a frame is still tested here, where an edge is held against it; `ppm` and `preparesOf` were each used in one test | what a deck's clocks and master are worked out from: how long a frame lasts, when a frame is heard, which stream a place is for | a deck that follows a clock, and master. The slope then goes out as zlktr-core's `units.FrameNs`. Here the fit says the rate in millihertz and whether a stream is locked, and keeps `frameNs` and `timeOf` to itself |
| A deck that follows a clock: `follow.zig` whole | `deck/timing/follow.zig` | 203 | 5 | the deck's tempo and a bounded bend of it that closes on a clock's beat, a block at a time | the grid (zlktr-core's plan, step 7); the engine, which calls it between its state machine and its render (waits on Colin); the deck thread feeding its report |

## Not moved from the coordinator, the records and the report

What the coordinator does here is what had a reader on xzii's `main`. These did not. xzii's
eleven tests of the coordinator are named where their code is: five were carried in whole or
part (the quantum, the lock after a prepare, Link, MIDI out, the settings applied whole), six
were not.

| What | Where in xzii | Size | Its tests in xzii | What it is for | What must exist before it comes |
|---|---|---|---|---|---|
| Master: the decks' own clock, held by one deck (`master`, `holder`, `asks`, `master_passes`, `drives`, `stepMaster`, `take`) | `deck/timing/coordinator.zig:120-124, 396-468` | 80 | 2 ("master: the first deck to play has it; it passes when its holder stops and not back; a hand on the platter passes nothing", "master takes its holder's tempo, and a deck that asks without a tempo is refused") | whichever deck holds master drives a clock the others can follow | the deck thread feeding its report (the grid, the deck's tempo, beat and transport: zlktr-core's grid, the engine); then as a union, not `holder` and `master` leaning on each other (zlktr-core's review, R18) |
| The clocks handed to each deck (`DeckClocks`, `published`, `edges`, `chosen`, the republish in `step`) | `deck/timing/coordinator.zig:133-135, 162-169, 372-391`, `records.zig:52-63` | 55 | 2 ("a deck is given every clock on its own stream once its stream is placed, and again in time"; the clocks' half of "a device prepared again…") | each deck is given every clock on its own audio clock, again whenever one changes or in time | a deck that follows a clock (above) |
| The commands with no sender: `tempo`, `tap`, `transport`, `quantum`, `link`, `levels`, `follow`, and `taps` | `deck/timing/coordinator.zig:186-205, 251-284`, `records.zig:79-103` | 110 | 2 ("the global clock: a tempo keeps the beat, a tap puts a beat on itself, the transport marks its start"; the levels' half of "levels after a dropped command put everything as it stands") | the machine's own tempo, tapped or set; its transport; each setting as a command of its own | a sender: the control surface. Until then the global clock never changes tempo and never plays |
| MIDI clock in, in the coordinator (`midi_in`, `MidiIn`, `midiIn`, `portGone`, `stepMidiIn`) | `deck/timing/coordinator.zig:130, 148-153, 319-329, 487-502` | 45 | 1 ("a MIDI clock coming in is a clock from its ticks; quiet, its tempo stands under a level; its port gone, it is gone") | a clock from the ticks arriving on a port | MIDI clock in (first table) |
| The tempo told to the mixer (`mixer_told`, `Outputs.mixer_beat_ns`) | `deck/timing/coordinator.zig:140, 352-355` | 8 | 1 (the first half of "the mixer is told the tempo of the clock it follows when it changes; a follower of a clock that is not there is a level") | **computed every turn, read by nothing**: the timing thread never looked at it. It belonged to xzii's task `deck.mixer-thread`, the written side, which waits on the kernel's tx-fields and tx-ring | that task: something that writes the mixer its tempo. What the mixer follows is kept here as the setting in force |
| The settings read from the table (`Settings.from`), and the places of ports and clocks (`portIndex`, `portAt`, `clockIndex`, `clockAt`, `midi_ports`, `clocks_max`) | `deck/timing/records.zig:13-50, 107-128` | 60 | 2 ("every clock and every port has one place", "the settings in force as the timing thread is told them") | the `timing.*` rows of the settings table as the timing thread's `Settings` | the settings table. Here the coordinator takes a plain `Settings` |
| What a deck's report held besides its edge: `grid`, `beat_frames`, `at_frame`, `beat`, `transport` (and `Transport`, five cases), `source`, `master_asks`; `max_bytes` | `deck/timing/report.zig:12-50` | 40 | 1 ("a report is plain data inside its bound, and starts as a stopped deck with no grid, no clock and no stream") | what the deck is doing in musical time | what fills each in: the grid (zlktr-core, the disk), the rest (the engine; the transport as the one union of zlktr-core's review, R4) |

### Raised, and read by nothing

A gap in xzii's design, not only unused code: the screen was to show these, and nothing did.
Whoever builds the screen's faults starts from this list.

| What | Where in xzii | Raised? | Its tests |
|---|---|---|---|
| `faults.clock_gone` for a MIDI port out, the Link session, the mixer: a follower of a clock that does not exist | `deck/timing/records.zig:143-148`, `coordinator.zig:508-511` | yes, every turn | the second half of "the mixer is told…"; the last line of "Link: the session is a clock…" |
| `faults.midi_in_silent`: something follows a MIDI clock that has gone quiet | `records.zig:141`, `coordinator.zig:505-507` | yes, with MIDI in | in "a MIDI clock coming in…" |
| `faults.link_no_address`: Link is on and the interface has no address | `records.zig:150`, `coordinator.zig:470` | **never**: its input, `link_has_address`, was never set by the timing thread, so it stood at its default | one line of "Link: the session is a clock…", which set the input by hand |
| `commands_refused`, `tempos_limited`, `master_passes`: counts of commands refused, tempos held to the limits, master passed | `coordinator.zig:142-144` | counted | one test of the timing thread read `commands_refused`; nothing else read any |

Kept, of the faults: whether each deck's stream is unlocked, which the stats count.

### A published number that is not here yet

`timing.mixer_follows` in /run/deck.stats prints what the mixer follows as `Choice`'s number
(xzii `runtime/counters.zig:190`, `deck/timing/timeline.zig:29-37`): 0 none, 1 global,
2 master, 3 link, 4 the USB-B port's MIDI clock, 5 and 6 the USB-A ports'. `Choice` did not
move (first table). When the stats move, those numbers are kept as they are.

## Comes later, with its caller

| What | Where in xzii | Size | Its tests | Comes with |
|---|---|---|---|---|
| The Link SDK's adapter | `deck/timing/link.zig`, `third_party/link/` | 234 | 4 | the timing thread, which is the runtime's |
