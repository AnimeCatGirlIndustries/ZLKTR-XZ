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

## Not yet looked at file by file

These are moved, in their live part, by the branches that follow this one; each branch
itemises here what it leaves.

| File | Lines | Tests | Known to be inert on xzii's main |
|---|---|---|---|
| `deck/timing/coordinator.zig` | 997 | 11 | master election; the commands `tempo`, `tap`, `transport`, `quantum`, `link`, `levels`, `follow` (no sender: they need the control surface); MIDI in; the clocks republished to each deck |
| `deck/timing/records.zig` | 214 | 2 | `DeckClocks`; seven of ten `Command` cases; `Settings.from` (the settings table) |
| `deck/timing/report.zig` | 68 | 1 | the report's grid, beat, transport, source and `master_asks`, which the deck thread does not feed |

## Comes later, with its caller

| What | Where in xzii | Size | Its tests | Comes with |
|---|---|---|---|---|
| The Link SDK's adapter | `deck/timing/link.zig`, `third_party/link/` | 234 | 4 | the timing thread, which is the runtime's |
