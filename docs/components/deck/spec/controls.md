# controls: the jog wheel, the platter's state and the controls

A deck's jog wheel, the tracker that models it, the state machine that says what the platter
is doing and gates every input of the deck, and the controls thread's own state (SHIFT, the
brake, start and lift settings, the knob, the overlay). The deck's half (its state, its
tempo, its step, its report) is [deck.md](deck.md).

There is one jog mode, VINYL. JOG MODE is only the button held for the knob to set the lift.

## Where it is

| File | Holds |
|---|---|
| `src/devices/links/jog_reply.zig` | the jog reply's byte table: `read`; the reply as the tracker's `Sample` (`sample`); PLAY's and CUE's edges (`Keys`) |
| core's `jog.tracker` | `Tracker(jog)`, a jog's tracker given its numbers as a `Jog`: `feed`, `lost`, `at`, `readAt`, `rested`, `pastNewest`; `speedOf`, `still`. Fed a `Sample`. No controller's bytes, keys or numbers are in it |
| `src/deck/jog/root.zig` | the deck's `Tracker` and `Platter` (`jog.platter.Of` at its jog and the arena's rate) and the platter's `limits`, all from `config.deck.jog` |
| core's `jog.platter` | the platter's state machine: `State`, and `Of(jog, rate)`'s `touched`, `turned`, `unshifted`, `loaded`, `tick`, the hold's `follow` and `correction` and a nudge's `nudgePpm`; its thresholds one value given at run time (`Limits`, carried in `Seen` by value; the deck's are `jog/root.zig`'s `limits`) |
| core's `deck`, named at the deck's numbers in `src/deck/engine/deck.zig` | `next` and a block's `step`, which call the machine ([deck.md](deck.md)) |
| `src/deck/engine/command.zig` | core's `Command` at the arena's load, and the `Ring` |
| `src/deck/threads/deck.zig` | the deck's thread: its jog's node read (`Jog`), and the ring taken each turn |
| `src/deck/control/step.zig` | `step`, the one writer of the controls' state: `State`, `Input`, `Effect`. The interface's part of the state is core's `ui.Model`, which core's `ui.step` changes |
| `src/deck/control/deck_controls.zig` | one deck's controls, `Deck`: SHIFT and JOG MODE, its vinyl, the slider; the XDJ-XZ's numbers as core's `control` takes them (`knob_line`, `cool_down_ns`) |
| zlktr-core's `control` (its `docs/spec/control.md`) | what the controls mean, with no XDJ-XZ number in it: `catchup` (an absolute control's reading as a value, its dead band and stop zones, its catch-up), `hold` (`Hold`, up, down or cooling), `tempo` (`place`: a slider's reading as where it stands, given its calibration and hold; `over`: the tempo a slider there asks over a range; `ranges_ppm`, a deck's ranges), `vinyl` (`Vinyl`: the brake, start and lift, the lock, the presets, the knob; `Kept`, what the settings table keeps of them) |
| `src/deck/control/jog_view.zig` | what a jog's display shows of a deck, from its report |
| `src/deck/threads/Controls.zig` | the controls thread: feeds `step`, carries out its effects, writes the jogs' displays |
| `src/devices/links/Link.zig`, `Reader.zig`, `record.zig` | a link's node opened by its use; its records |
| `src/devices/links/control_map.zig` | the erp controller's and the mixer's bytes as controls; no row for a jog |
| core's `src/scene/targets.zig`, core's `src/scene/overlay.zig` | the overlay's boxes and its `Times`; how it is drawn |
| `src/deck/disk/preferences.zig` | `deck.conf`: read, and written by the disk thread |
| `src/deck/config.zig` | every number: `deck.jog`, `control` |

## Who owns what

| Piece | Thread |
|---|---|
| The jog's link, read; the jog tracker; the platter's state machine and all gating of a deck; the transport (PLAY is byte 4 of the jog's reply); the tempo, its lock and the slider's catch-up | the deck's: `deck-1`, `deck-2`, FIFO `board.fifo.deck_thread` (80), core `board.cores.audio` (3) |
| The jog's link, written (the jog's display); SHIFT, JOG MODE and their cool-down; the TEMPO slider's reading and TEMPO RESET's press; VINYL SPEED ADJUST, the brake, start and lift settings, the overlay; LOAD; the analogue outputs; the menu, the file browser, the pairing dialog | the controls': `deck-controls`, default class, core `board.cores.program` (2) |
| `deck.conf`, read and written | the disk thread, from what the controls publish |

### What crosses between threads

| From | To | What | How |
|---|---|---|---|
| the jog's link | the deck | every reply, with its time and its number | the deck's own read of its node, up to `deck.jog.records_a_turn` (16) a turn, never waiting |
| the controls | the deck | events, each with the time what it says happened (`engine.command.Sent`), and nothing else: `tempo_reset`, a loop key's and a pad's ("The pads and the rest of the cue and loop keys"), and each change of SHIFT, where the slider stands, TEMPO RANGE's press, `brake_ms`, `start_ms`, `lift_ms`, SLIP, QUANTIZE, REV going down and coming up and each SEARCH key's ([deck.md](deck.md), "What a deck is sent, and what it reads") | the deck's ring (`Shared.commands`, `deck.command_ring`, 64). The controls thread is its one producer. An event the ring has no room for is dropped and counted (`events_dropped`, said at the beat, logged once), and every event after it until the ring has room for `released` and every level as it stands (`step.levels`), which the deck is then sent, at an event or a tick (`Controls.recover`). Nothing is kept beside the ring ([deck.md](deck.md), "A full ring") |
| the deck | every thread | its report, its SLIP and QUANTIZE in it | `Shared.report`, published once a turn |
| the controls | the screen | each deck's core's `src/scene/overlay.zig` `PanelView` (its `Vinyl`, the overlay's times, which value the knob sets), the menu, the browser, the target the selection's mark is on while it shows, the jog display's mode, counts | `Controls.Shared.said`, published after each wake that read an input and at each tick |
| the controls | the disk thread | what is kept in `deck.conf` | `Controls.Shared.preferences`, published at the start and after each change a hand makes, with the disk thread's wake |
| the disk thread | the controls | each lane's state, a drive's settings, the file list; for the jogs' displays each lane's overview, its picture and its track's marks (the grid, for the tempo and for SLIP's light) | published values, read on the controls' tick (`control.tick_ms`, 10); the three large ones only when their generation has moved, into values the thread keeps, never onto its stack |
| the controls | the jog's link | the display's frames | a write-only open of the node; up to `control.jog_frames_a_tick` (4) a tick, each when the node is writable |

### The node's two opens

The kernel's link driver allows a node one reader and counts no writer. The deck's thread
opens its jog's node read-only (`threads/deck.zig`, `Jog.open`: `os.sys.open` and a
`links.Reader`); the controls thread opens the same node write-only (`Link.Use.write`) for
the display. The controls thread opens the erp controller's and the mixer's links
read-write. A node that is not there, or goes, is tried again: the jog's by its deck
every `deck.jog.reopen_ms` (1,000), the others by the controls on its tick.

## The jog's reply

24 bytes, in the order the kernel's link driver hands them over (`src/devices/links/jog_reply.zig`). What each
byte means follows from the stock application's own
reading of the reply in its version 1.26, from the unit's service schematics, and from the
first sitting's log ([The readings](#the-readings)): no other field, no wider counter and no
timestamp is in the reply.

| Bytes | Meaning |
|---|---|
| 4 | PLAY: nonzero while down |
| 5 | CUE: nonzero while down |
| 6 | the direction of the last step: nonzero is counting down, the sign of the speed |
| 7 | the touch: a pressure switch under the jog's top, on or off |
| 8-9 | the platter's absolute count, high byte first, wrapping at 16 bits; `deck.jog.counts_a_turn` (6,480) a turn |
| 10-11 | the period: ticks of 1.92 µs (`deck.jog.period_tick_ps`, 1,920,000) that the last `deck.jog.counts_a_period` (2) counts took; 0 and ffff mean none |
| 20-21 | the check, tested by the kernel |

What the hardware gives, and what the code takes from it:

| Fact | Consequence |
|---|---|
| The period is measured by the jog's own timer | The speed is `K / period`, signed by byte 6, where 1.0 is the record's own speed (one turn in `deck.jog.turn_frames`, 79,380 frames, 1.8 s). `K = turn time × 2 counts / (6,480 counts × 1.92 µs) = 289.35` (`tracker.speedOf`) |
| A record's time is the monotonic clock's, known to about 1 ms: 3.6 counts at the record's speed | The speed is never counts divided by time |
| The driver delivers a reply only when it differs from the last; the count is absolute. On the unit a jog is exchanged about 1,550 times a second ([links.md](links.md), "The driver, as the program meets it"); the stock host exchanged 1,000 | A merged or lost reply loses no movement. At rest no reply comes. What a jog's period may be is bounded by the deck's constants; these bounds are reasoned from them and none is measured at any rate but the unit's. Past the newest reply the tracker holds that reply's speed until the next count is due and then lets it fall, so a block (2.9 ms) with no new reply of a fast platter in it is made at a speed that is not the platter's: the period is tried no longer than 2 ms, which leaves 0.9 ms for a transfer that comes late. The look-back (2 ms, [The look-back](#the-look-back)) is the time nearly all of a moving platter's replies come within; at a period past about 1.25 ms it is expected to need raising, to 3 ms at 1.5 ms and 3 or 4 ms at 2 ms, and it is a constant of the build, so a period that needs another is another build. A hand's move reaches the audio after the reply's age, the look-back and a block. The age is between one period and two (the reply is built when the jog arms it and is read a period later; whether its count is older is not measured on the unit), so at the most about 6.2 ms with no period, 6.4 at 0.75 ms, 6.9 at 1 ms, 8.9 at 1.5 ms and 9.9 to 10.9 at 2 ms, with the output device's buffer (up to 5.8 ms) on top at every period. The period is not chosen and the driver does not yet take one. The run that chooses it, what it reads and what passes are xz-linux's (`xz/docs/mculink/spec/README.md`, "The jogs' rate is ours to choose"). The deck's part of that rule: the count of look-backs past the newest reply (`jog_past_newest`) counts every block read past the newest reply while the speed is not zero, so it is expected above 0 at the turn-rounds of a scratch whatever the period, where a slow platter's counts come several milliseconds apart, and 0 only over a steady fast turn (not measured). That section's rule for it is accordingly 0 over the steady fast turn; over a scratch the count is reported beside the run with no period and decides nothing alone, two hands' strokes not being the same strokes. Where a scratch begins to feel late is not known: the hand, not told the period, is the only reading of it |
| Based on analysis of the stock firmware: the jog samples its encoder and scans its keys in one 190 µs interrupt, whatever the host's rate, and debounces the touch itself; the period is its timer's capture at each edge of one phase, and reads none for a period of 27.8 ms or more or after 55.6 ms with no edge; PLAY is said down after 1.7 ms and up after 19.8 ms, the touch on after 7.6 ms and off after 2.3 ms; every reply carries the newest count and period | A reply is a reading of the jog's present state, not a queue of events: an exchange a millisecond apart misses no key and no touch (each stands longer than that), and loses only how finely a count is placed in time, which the speed never uses |
| The stock host (the same analysis) read the jog once a millisecond, took the speed from the period, and after 10 ms with nothing new let the speed fall by the time gone, every 3 ms | The tracker's cadence rule ([What it answers](#what-it-answers)) is that rule with the wait held to the replies' own interval |
| The jog takes the platter's inputs only while it is written frames that pass its check, and its link sends zeros until a frame is written; a reply then comes two transfers after the frame it answers (xz-linux, `jog.md`, "The transfer", "No frames at all") | A jog's replies move only once the controls thread has written its display, which it does at its start, after the decks are in place: before that a deck reads only the reply the jog held, taken as a link's first reply (its keys levels, a touch found down a hold). The two transfers' delay is the link's: the platter's count and period are the jog's own readings, not answers to frames |
| The touch is a pressure switch: at every touch of the first sitting it closed 15 to 135 ms after the hand began to move the platter, and the count went on moving 5 to 272 ms after it opened | Motion a hand alone can make is a hold before the touch ([Motion before the touch](#motion-before-the-touch)); a let-go's coast is not a turn ([A let-go's coast](#a-let-gos-coast)) |
| Under a hand resting on the top the count crept 20 to 45 counts back and forth in a second (the first sitting) | The hold's band ([Still, and the band](#still-and-the-band)) |

### The readings

A charting probe logged all link replies while each control was operated. The
jog measurements cover a slow turn by hand on a
stopped deck on each, the left jog's at 44 to 48 s of the log (950 replies) and the right's
at 107 to 111 s (1,046 replies), three touches, and the left jog's let-go at 1,388.4 s. Read
the following measurements from those samples.

| Reading | Value |
|---|---|
| The counts a period spans | 2.006 and 1.999 (`deck.jog.counts_a_period`, 2) |
| The touch closing after the hand began to move the platter | 15 to 135 ms, at every touch |
| The count moving on after the touch opened | 5 to 272 ms |
| A resting hand's creep | 20 to 45 counts back and forth in a second |
| The left jog's drift after its let-go at 1,388.4 s | a count every 5 ms, at 0.073, 0.060, 0.044, 0.042 and 0.036 of the record's speed: a third of its speed lost in 20 ms (a case of core's `src/deck/model.zig` makes the same drift) |

**The two slow turns replayed** through the program's own tracker, platter and deck
(`tools/jog-replay/`, the log's replies made a trace by `chart_trace.py`), on a stopped deck,
with build `2d65c83`.

| Turn | Held | Fastest | Strayed at most, band 24 / no band | Silent blocks while moving, band 24 / no band | Ended |
|---|---|---|---|---|---|
| Left, 44 to 48 s | 2.3 s | 0.63 of the record's speed | 23.5 / 6.7 counts | 31 / 0 | on its count (0.0 counts off) |
| Right, 107 to 111 s | 2.0 s | 0.55 | 24.5 / 5.8 counts | 14 / 0 | on its count (0.0 counts off) |

On a playing deck the same turns are held and then let go to the tempo (`held` then `spin`),
with the same strays.

## The jog tracker

One a deck, on the deck's thread, held beside the deck's state, pure (core's `jog.tracker`). It
is fed each reply as a sample (the count, the period in ticks, the direction, the touch) with
its time and number (`feed`), told when the link stops answering (`lost`), and answers where
the platter is and how fast it turns at any time (`at`). The jog's numbers are its parameter
(`Jog`: the counts a turn, a turn's time, the tick, the counts a period, the still speed,
`cadence_most_ms`, `look_back_ms`, `rest_after_ms`, the replies kept); the deck's are
`config.deck.jog`'s (`jog/root.zig`). PLAY and CUE are not the tracker's: `jog_reply.zig`'s `Keys`
gives their edges, levels at a link's first reply or the first after it was not answering,
and CUE let go when the link stops answering while it is down.

### What it keeps

| Field | Is |
|---|---|
| `answering` | the link has answered since it was opened, or since it last did not |
| `count`, `raw` | the platter's place unwrapped to 64 bits: the first reply's count plus every movement since, each the nearer way round 16 bits; and the latest count as it came |
| `period`, `speed` | the latest reply's period, and its speed: `K / period` signed by byte 6 when believed, else 0 |
| `believed`, `way` | whether the period is believed, and the way the count last moved |
| `moved`, `cadence_ns`, `reply` | when the count last moved; how long before that reply the one before it came; when the latest reply came |
| `stopped` | the reply that showed the platter stopped: no period and the count where it was. Null once the count moves |
| `touch`, `touched` | the switch as the latest reply had it, and when it last changed |
| `seq` | the number the next reply should carry |
| `recent` | the last `deck.jog.recent` (8) replies: each its time, count, speed as decayed at its own time, period, and when its next count was due |

`feed` returns the reply's edges: the touch gone on or off, a gap in the numbers, and the
counts moved, signed.

**A period is believed** only when the last two counts went the same way (two or more counts
in this reply, or this movement the same way as the one before) and byte 6 agrees with the
way the count moved. Until then the speed is 0.

### What it answers

`at(t)` gives the place (a count in 2^-16) and the speed (a deck's step):

| `t` is | Place | Speed |
|---|---|---|
| between two kept replies | a line between their counts | a line between their speeds; where the older reply's speed has fallen still before the newer came, the older's fall at `t` |
| at or after the newest reply | the newest count plus the speed times the time since, held within one count of it | the reply's speed until its next count is due, then the fall |
| before the oldest kept reply | the oldest's count | the oldest's speed |
| any, with no reply kept | `count` | 0 |

- **Due.** The next count is due one cadence after the reply that last moved the count: the
  time between that reply and the one before it, held to `deck.jog.cadence_most_ms` (10).
- **The fall.** Past due the speed is `K / max(period, ticks overdue)`: two counts over the
  time the count is overdue. Replies sparse but steady are never overdue; a platter stopped
  dead is overdue one cadence on.
- **Still.** A speed under `deck.jog.still_ppm` (50,000: 0.05 of the record's) is 0; past the
  newest reply a still platter is on its count.
- `rested(t)`: still at `t`, and either `stopped` is at or before `t` or the count has
  stood `deck.jog.rest_after_ms` (10).
- `pastNewest(t)`: `t` is after the newest reply kept.

### The look-back

A block made at the turn's wake reads the platter at `readAt(wake)`: `deck.jog.look_back_ms`
(2) before the wake, so that the time nearly always falls between two replies; but never
before a reply that has shown the platter stopped (`stopped`), so the first block that
knows of a stop is made at it. Blocks whose time fell past the newest reply while the platter
moved are counted (`Counts.jog_past_newest`).

### At the edges

| Case | What the tracker does |
|---|---|
| The wrap at 16 bits | nothing to see: each movement is taken the nearer way round |
| A gap in the numbers | the count taken the nearer way: exact unless the platter moved more than 32,767 counts unseen. Counted (`Counts.jog_gaps`) |
| The link not answering (`lost`): the driver's word that a transfer failed | the speed is 0 at once, the kept replies are dropped, the touch is taken as off and its edge given. Counted (`Counts.jog_lost`) |
| No reply comes | nothing: a jog at rest, starting or busy is silence, and the driver does not call a ready line that does not come a loss. A hold with the touch down stays held until a reply, a failed transfer or the node's going: no time ends it, since the platter's state follows the jog's state and not a clock |
| The first reply after an open, or after not answering | no movement and no speed; PLAY and CUE are levels, not presses; a touch found down is given as the touch going on. The link's very first reply's count is taken as it is; after a loss the count goes on from the last one, the nearer way round 16 bits, so a hold's anchor and a scrub's last count stay in the same count |

## The platter's state machine

One a deck, on the deck's thread, pure (core's `jog.platter`). `deck.next` calls it with each
edge of the jog's reply, each SHIFT change and each load; `deck.step` calls `tick` once a
block for what the clock alone moves. A deck that holds no track runs the same machine and
nothing is heard.

### The states

`State` is a union; a field is read only in the state it belongs to.

| State | The platter is | What is heard | What it keeps |
|---|---|---|---|
| `free` | not acted on | the motor | `coasting`: the platter has not been still since the last let-go or scrub |
| `nudge` | turned untouched from rest, slowly and one way, while the motor runs: the rim | the motor bent by the platter's speed | `rest`: the count where the platter left rest, the deck's place then, and the way it left |
| `held` | the record under the hand, or followed after a let-go on a stopped deck | the platter: its speed, its place locked to its count | `anchor_count`, `anchor_frame`, set once; `follow` and `rest` ([Still, and the band](#still-and-the-band)); `by`: the switch or motion; `off`: let go at; `still_since`: untouched and still since |
| `spin` | let go of on a playing deck | the last step, returning to the motor's at the lift ramp | `provisional_until`; `ref`: a sight of the platter (its speed, time, count, and the deck's place) |
| `scrub` | turned with SHIFT held | the motor, and the playhead jumping with the count | `last`: the count the last block had |

**The motor running** is the motor's step not 0, whatever the transport: a deck braking
after PLAY is a running motor. **At rest** is its step at 0.

### The transitions

| From | On | To | And |
|---|---|---|---|
| Free, Nudge | the touch on | Held, by the switch | anchored where the deck is; at rest from its start when the platter is still |
| Free, not coasting | an untouched turn, the motor at rest | Held, by motion | anchored at the count before the turn and the deck's place at that reply. Counted |
| Free, not coasting | an untouched turn, the motor running, the platter faster than the hand's speed | Held, by motion | the same. Counted |
| Free, not coasting | an untouched turn, the motor running, slower | Nudge | |
| Free, coasting | an untouched turn | Free | ignored |
| Free, coasting | the platter still | Free, not coasting | |
| Nudge | faster than the hand's speed, or turned the other way from how it left rest | Held, by motion | anchored at the nudge's `rest`. Counted |
| Nudge | the platter still | Free | |
| Held | the touch off, the motor running | Spin, provisional | at once; provisional for the release time |
| Held | the touch off, the motor at rest | Held, let go | the deck goes on following the platter, every count, with no band |
| Held, by motion or let go | the touch on | Held, by the switch | the hold goes on, its anchor kept |
| Held, let go or by motion, untouched | the platter still and its count standing for the release time, and the deck within a frame of its place | Free on a motor at rest; Spin on a running one | a hold by motion that no touch confirmed is counted |
| Spin, provisional | the release time passed | Spin | |
| Spin | the touch on | Held, by the switch | anchored where the deck is, nothing repaid; counted when the spin was provisional |
| Spin | a braking hand seen in the motion | Held, by motion | anchored at the sight's count and the deck's place then. Counted |
| Spin | the step reaches the motor's | Free | coasting if the platter still moves |
| Spin | a block finds the transport stopped | Held, let go | anchored where the deck is |
| Nudge | a load or an unload | Free | the load stops the motor the nudge bent |
| Spin | a load or an unload | Held if touched, anchored at the first frame, at rest if the platter is still at the load; else Free, coasting | |
| Held | a load or an unload | Held | anchored where the platter is at the load, at the first frame: a hold begun on an empty deck, whose follow point no block moved, keeps no count from before |
| any but Scrub | SHIFT held, and a turn | Scrub | from the count before the turn |
| Scrub | SHIFT let go | Held by the switch if touched, anchored where the deck is; else Free, coasting | |

The counted transitions are `Counts.holds_by_motion`, `holds_unconfirmed` and
`letgos_taken_back`.

### The release time

`deck.jog.release_ms` (25).

- On a running motor the let-go begins at the switch-off: the return to the motor starts at
  once. A touch again within the release time is a fresh hold anchored where the deck is
  then; what the deck moved in between is not repaid.
- On a motor at rest the switch-off does not end the hold. The deck follows the platter
  exactly, place and speed, until the platter has been still with its count standing for
  the release time and the deck is within a frame of the platter's place. It is then Free
  and stopped there. A touch before that confirms the same hold.
- A hold by motion that no touch confirms ends the same way.

### A let-go's coast

Let go, the jog coasts on by its own friction. After a spin reaches the motor, after a
scrub, and after a load ends a spin, Free keeps `coasting` until the platter has been still.
While it is set an untouched turn is ignored: it is neither a nudge nor a hold by motion.

### Motion before the touch

| Where | A hand is |
|---|---|
| Free, the motor at rest | any untouched movement from rest |
| Free, the motor running | an untouched movement faster than `deck.jog.hand_speed_ppm` (250,000: 0.25 of the record's speed). Slower is the rim: a nudge |
| Nudge | a movement that passes the hand's speed, or turns the other way from how the platter left rest. A slow drag one way stays a nudge |
| Spin | a braking hand: within `deck.jog.grab_window_ms` (20) of a sight of the platter whose speed was above the hand's speed, the platter has turned round or lost more than `deck.jog.grab_drop_ppm` (250,000: 25%) of that speed. The sight is taken at the let-go and renewed when it is older than the window |

A platter that was slower than the hand's speed at its sight is never caught by its braking:
the drift a lifting hand leaves is not a catch, and that spin is held again only by a touch.

A hold by motion is anchored at the reply where the motion began (in a spin, at the sight)
and where the deck was then: the deck's place now less what it has played since at its last
step. The correction
takes that travel up while the hand moves ([deck.md](deck.md), "The platter held").

### Still, and the band

A hold never takes its anchor again. The held place is the anchor's frame plus the follow
point's movement since the anchor's count, so the record comes back to the same sound when
the platter comes back to the same count.

| The hold | The follow point is |
|---|---|
| by the switch, the platter moving | the platter's place, exactly |
| by the switch, come to rest (`rested`) | the rest point, while the place stays within `deck.jog.hold_band` (24) counts of it: what the count does within the band is not heard |
| by the switch, the place leaving the band | the place again, exactly, with no lag carried; the rest is over. Only the band ends a rest |
| by motion with no touch, or let go | the place, exactly, always: no band |

A hold begun by the switch on a still platter begins at rest. While the platter rests the
deck is put on the follow point's place at step 0 ([deck.md](deck.md), "The platter held").

Two speed thresholds are kept apart: the platter's still speed (`deck.jog.still_ppm`), which
decides when the platter is still and never moves an anchor; and the deck's silence
threshold (`deck.still_below`, 1,024: a step under 1/1024 of the record's speed), under which
a block is silence (`engine/block.zig`).

### A flick past the greatest step

The heard step is held to `sinc.greatest_step` (8). A held platter faster than that runs
ahead of the deck; the anchor is moved so that the deck is on its place at the block's end,
and the frames given up are counted (`Counts.given_up`). The deck does not catch up after
the flick. A let-go above 8 carries 8.

### What the hardware cannot give

- A hand put straight down on a still jog to stop a playing record makes no motion: the
  record stops when the switch closes.
- A fingertip that never closes the switch is no touch: on a stopped deck it moves the
  record (a hold by motion) but does not keep it from PLAY; on a playing deck it is the rim
  unless it moves faster than the hand's speed.
- The jog's top does not turn with the motor: a hand on it is the record held, never a push.
- A hand that catches a coasting jog takes the jog's speed, which is no longer the record's.

## The gating table

The jog's inputs, and the deck's that bear on the platter, in every state. It is `deck.next`
and the state machine. While LOOP IN or LOOP OUT is held on a looping deck the
jog moves that end of the loop and the platter is given none of it
([deck.md](deck.md), "CUE under the platter, and IN and OUT ADJUST"). LOOP IN, LOOP OUT
and RELOOP in each state are [deck.md](deck.md), "Cues and loops"; the pads, 4 BEAT, CALL,
SEARCH, SLIP and REV are core's `docs/spec/deck.md`.

| Input | Free | Nudge | Held | Spin | Scrub |
|---|---|---|---|---|---|
| Touch on | Held | Held | confirms a hold by motion or one let go | Held afresh where the deck is | kept by the tracker for after |
| Touch off | | | the motor running: Spin, provisional. At rest: let go, followed until still | | kept for after |
| Turn, untouched, no SHIFT | coasting: ignored. Else the motor at rest: Held by motion; running and faster than the hand's speed: Held by motion; slower: Nudge | bends the motor; past the hand's speed or turned round: Held by motion | followed | a braking hand: Held by motion; else tracked | |
| Turn, touched, no SHIFT | | | followed through the band | | |
| The platter still | the coast is over | Free | touched: the follow point rests. Untouched: the hold ends after the release time | | |
| SHIFT held, and a turn | Scrub | Scrub | Scrub | Scrub; the spin ends | jumps the playhead |
| SHIFT let go | | | | | Held if touched, else Free, coasting. No cool-down |
| PLAY pressed | the motor starts or brakes | as Free | the motor starts or brakes underneath, heard after the let-go | the spin aims at the motor; a deck now stopped follows the platter from the next block | as Free |
| CUE pressed, let go | by what the deck does and how its platter stands: [deck.md](deck.md), "CUE under the platter, and IN and OUT ADJUST" and the table before it. A press does nothing in a scrub; a let-go acts on the cue's sound in any state | | | | |
| `load`, `unload` | the track taken or dropped, stopped at its first frame | the nudge ends, Free: the load stops the motor it bent | the hold goes on at the first frame | the spin ends: Held if touched (at rest if the platter is still at the load), else Free | the scrub goes on |
| `tempo_reset`, the slider, the vinyl times | the same in every state ([deck.md](deck.md)) | | | | |
| JOG MODE | nothing to the deck in any state | | | | |

A key found down is a level and not a press: PLAY and CUE at a jog's first reply after an
open or after not answering; LOAD, TEMPO RESET, a STOP key and every other of the mixer's and the
erp controller's at the first reply of their link after an open and after lost replies. Their first
reply after not answering is compared with the one before it: a key pressed or let go in between
acts then, and one still down goes on being held. Only a STOP key's time and BACK's, which
would act by themselves, are given up when the driver says that their link does not answer. A controller that is dead
while the bus works is not told ([links.md](links.md), "One read: a record"): a time begun before it runs
out and acts. A touch found down at a jog's
first reply holds the platter at once.

## The controls thread's state

`control/step.zig`: one pure function, `step(state, input)`, the one writer of `State` but
for what became of an event (below), which returns effects the thread carries out. Its
inputs are a control's change (from `src/devices/links/control_map.zig`, each with its time and
whether it is a level), the tick (its time and, from the decks' reports, each deck's load,
whether it plays, and what the decks hold that a drive keeps: QUANTIZE and each tempo
range), whether a link's device answers, that the disk thread's ring took a play asked or had no
room for the browser's request, a touch on the screen, the screen's device gone
(`touch_gone`), a keyboard gone (`keyboard_gone`), a drive's settings, the file list, the pairing dialog, and a pointing
device's (`pointer`): a time and one of a motion (`dx`, `dy` in the device's counts), a
button (which, down or up), the wheel's notches, a device there or one gone. Its effects are an event on a deck's
ring and a request to the disk or the network thread. What becomes of an event is noted beside it: a drive's tempo
range that a deck's ring had no room for is owed the deck (`unsent`) until its levels are
on the ring (`levelsSent`).

The interface is core's (`src/ui`, core's `docs/spec/ui.md`): `State.model` is a `ui.Model`,
the menu's tab and scroll, the browser's choice, each deck's panel in time, the pairing
box and the selection, and `ui.step` is the one function that changes it. The step here gives it what a control
asks (`menu`, `browser`, `activate`, `next` with the browse knob's steps, `load_first`,
`load_second`, and a source key as `source_first` or `source_second`; a socket's STOP key as
`eject_first` or `eject_second`, and BACK as `back`, each 1 going down and 0 coming up), the
time at each tick, by which the step times a STOP key or BACK kept down. With a deck's SHIFT
down BACK is `home`, the decks, and the knob's step in the browser is a screenful
(`targets.browser_rows_fit`). The step gives the interface too
a touch's press at the place it settled on and every other report of the
finger as a move, a page's summary (`ui.listed`), a request the disk thread's ring had no
room for (`ui.refused`), the pairing's standing (`ui.paired`), a STOP key or BACK whose standing
is not known or is only a level (`ui.unheld`), a turn of a deck's knob (`ui.adjusted`), a pointing device's input as it is: `motion`, `button`, `wheel`,
and `device`, and a keyboard's: `key`. What a motion, a button or a notch moves the selection to and what a press
of it does are core's: pressed, the selection leaves the same to carry out as a touch's press
on its target, but for the browser's chosen row, which it enters. With neither the menu nor
the browser up the knob's steps and a notch do nothing. What `ui.step` leaves is carried out here: a page, a load or an eject asked
of the disk thread, the pairing code ended, a part of a deck's panel (`pressedPart`) and a
row of the menu (`pressedRow`, by `control/menu.zig` `partOf`), of which NETWORK's FILES puts
up the browser over the menu (`ui.browsed`). The screen and the lights read
the model through `menuShown`, `browserShown`, `panelTimes` and `focused` (core's
`ui.focused`: the target the selection's mark is on at a time, null while none shows).

The thread (`threads/Controls.zig`) waits in one ring (`control.ring_entries`, 64: its 14
polls and their taking back at the stop, the open of an input device's node, the close of
one's descriptor, its wake, its tick, the motion's time and the stop's two limits are 35
requests at the most):

| On the ring | Woken | Then |
|---|---|---|
| each link it reads | a record waits | up to `control.records_a_wake` (16) records, each reply's changes to the step |
| each jog's node | it takes a frame | the display's next frame |
| the kernel's device events, a uevent socket of the thread's own | an event waits | up to 16 events: [Input devices found](#input-devices-found) |
| the touch screen's node, and each pointing device's and keyboard's, `control.input_devices` (6) at the most | a report waits, or the device went | up to 16 reads, of at most 65 reports each and a keyboard's of at most 64 and one a key of core's: each of the touch screen's and of a keyboard's to the step, [A pointing device's reports](#a-pointing-devices-reports) |
| the open of an input device's node, one at a time | the kernel has opened the node, or refused | the descriptor taken into the node's slot, or the refusal said: [Input devices found](#input-devices-found) |
| the close of an input device's descriptor, one at a time | the kernel has closed it | the slot is free: [Input devices found](#input-devices-found) |
| the tick, `control.tick_ms` (10) | every tick | the decks' reports and the rest looked at; an input device whose levels are owed after a loss read ([links.md](links.md), "A pointing device", a loss); the step given the time, by which a STOP key or BACK kept down is timed. It goes after the replies and reports that came with it, so a key that came up before it is up by then |
| the time the summed motion is due at | that time, armed only while motion is summed and not yet due | the sum given the step |
| its wake | a stop asked | the stop |

At a stop, once the machine's owner says the machine is off ([machine.md](machine.md)), it
waits at most `control.let_go_within_ms` (200) for the open of an input device's node and
the close of one's descriptor that are still out, and closes the descriptor the open gives;
one that has not ended by then is said, and a descriptor the open gives later, or the close
has not closed, stays open until the process ends, which is once the program's threads have
stopped. Then it takes its polls back, waiting at most as long again for them, and closes
what it still holds itself.

Nothing in the thread's turn allocates or waits. An input device's node is opened, and the
descriptor of one that went is closed, by the ring's worker: the kernel's open of a USB
input device sleeps 50 ms, and its close of an input node's last descriptor waits for the
readers of the device's openers to be done ([links.md](links.md), "A pointing device", the
open and Gone). Nothing is logged but a device coming or going and an open or a close
refused.

It publishes `Said` after every wake that read a link, in which an input device came, went or
gave the step an input, when the summed motion's time has come and at each tick; a read of a
pointing device that was only summed publishes nothing
([A pointing device's reports](#a-pointing-devices-reports)). It says each deck's
panel, the menu and the browser while shown, `focused` (the target the selection's mark is
on at the time it is published, null while none shows), the jogs' display's mode, the mixer's settings, whether the touch screen's device
is open, how many keyboards (`keyboards`) and pointing devices are (`pointers`), the latter's reports read and the motions of
them given the step (`pointer_reports`, `pointer_motions`: running totals that wrap), the
outputs, the machine's state and the counts of what was dropped and of each link.

### Input devices found

The touch screen's device, the pointing devices and the keyboards are found the same way, by
`src/devices/links/InputDevices.zig`, which the thread owns and runs on its ring: it
opens its device events' socket, then looks once at the kernel's input nodes (`event0` to
`event31`), and after that hears the kernel's event of each input node it adds. No timer
looks for a device.

| | Rule |
|---|---|
| The device events' socket | opened first, before the look, so that no device that comes after is missed. One that does not open ends the thread, which says so in the log at err: no control is read. The disk thread ends the same way when its own does not open |
| The touch screen's device | the node named `config.touch.name`. One is open at once, in a slot of its own, which no other device takes |
| A pointing device | a node with relative X and Y ([links.md](links.md), "A pointing device", which node) |
| A keyboard | a node with a key of core's ([links.md](links.md), "A keyboard", which node). A node that is a pointing device too is given a slot as each and opened twice: an input device takes any number of readers |
| Wanted | the kernel's word of a device, the look or the event of the node added, gives it a free slot of its kind's and marks its open wanted. Nothing is opened in the thread's turn, so a device that is there at the start is open a moment after the thread has begun |
| The open | asked of the ring, one at a time, and made by the ring's worker (`os.uring.openAside`): read-only, never to wait at a read, closed on exec. A slot whose open is asked is given to no other node until its completion has been handled, so a descriptor is taken into the slot it was asked for, with the node's number it was asked with. Opened: the slot's device takes the descriptor ([links.md](links.md), the open), that is said in the log, and the step is told `device` present when it is the first pointing device open. Refused by the kernel: said in the log at warn with the kernel's error, and the slot is free. A descriptor that will not take the clock or say its levels: said at warn, and closed as a gone device's is (the close) |
| The close | of the descriptor of a device that went, and of one that would not be taken: asked of the ring, one at a time, and made by the ring's worker (`os.uring.closeAside`), once the slot's poll has answered. The ring's poll holds the node until it answers, and whichever lets the node go last waits for the kernel (`evdev_release`): asked after the poll's answer, that is the worker's close. The slot is given to no other node until the close's completion has been handled, and is free then. A close the kernel refuses is said at warn and not tried again |
| Tried again | never by a timer. A node is wanted again only at the kernel's word that a device has come: the event of the node added, or a loss of events, which may have been its. The kernel gives a node's number to the next device as soon as the one that had it has gone, whoever still holds that node open (`evdev_disconnect`). So the word of a node whose slot has its open out, or the descriptor of its device that went still to be closed, is the next device's, and is kept: the node is looked at again, once, when that open has given no device or that close is done. The next device may be of another kind, which gets a slot of its own at once. What the node is is looked at again once it is open, and one that is no longer of its slot's kind is said and closed as a gone device's is: the kernel makes a node before it says so, so an open can be of the next device before its word has been read |
| How many | the touch screen's, and `control.input_devices` (6) others open, being opened or being closed at once. One more is refused, and that is said once in the log, at warn, until a slot is free again. The kernel says nothing more of the one refused, so the thread then looks at the input nodes again, and gives the slot to the first it finds with no slot that is of the slot's kind. The look passes over a node whose open gave no device since the kernel's last word of it: with its slot free by that open, a look would ask for the same open for ever |
| A number given again | the node open at that number is read first, which finds it gone if it went, and its number's word is then kept as above; one that stays open is the same node found twice, and is left. So is one of the same kind whose open is wanted and not yet asked |
| Events the kernel dropped (`ENOBUFS`) | each node of the look taken as one the kernel has just added |
| Gone | a read of the node says so, and the step lets go what was held, which is no click and no press. The touch screen's: the step is given `touch_gone`, and a finger that was down makes no press. A pointing device's: the step is told `device` gone, after the motion still summed. While another device is open the step is told next that one is there; a button that one held is let go too, since the step does not keep which device holds it. A keyboard's: the step is given `keyboard_gone`, and the time of an ESCAPE kept down is given up. The kernel's own release of a finger or a button, before the node goes, is no hand's and is not told ([links.md](links.md), "A pointing device"). Its descriptor is closed by the ring's worker (the close). Only an open device is read, so the step is told only of one it was told is present. A device that goes while its open is out: the open is refused; or it gives the node of the device that went, which the reader will not take (its first call on it is refused), and the descriptor is closed; or the first read of the node says gone |

### A pointing device's reports

Every pointing device moves the one selection, so their motion is summed together
(`src/devices/links/pointer.zig`, `Summed`; `Controls.pointed`). Times are the kernel's stamp of each
report, on the monotonic clock.

| A report with | Given the step |
|---|---|
| motion alone, `constants.ui.motion_ms` (core's, 16) or more after the last motion given, or the first | the sum as one `motion`, at the report's time |
| motion alone, sooner | nothing yet: the motion is summed, and the ring's one time is armed for when it is due; the sum is given then, at that time |
| a button's change or a notch | at once, in this order and all at the report's time: the sum as one `motion`, each button that changed (primary, secondary, middle), then the wheel |
| a sum of nothing | no `motion`, ever |

A control's change and a report of the touch screen are given the step after the motion
summed before them, as a button is (`Controls.feed`): a push of the browse knob presses what
the motion read before it selected.

So a device's 1,000 reports a second of motion alone are at most 63 motions a second; a
button's change, a notch, a control or a touch sends the sum before it besides, however soon after the last.
A report is at most five inputs. Every count of a motion has been given the step once the time
the last sum is due at has come.

A read that gave the step an input publishes `Said` at once: a button, a notch and a motion
that was due are published when they are given. A read whose reports were only summed
publishes nothing, the motion's time publishes when it has come, and the tick publishes
every `control.tick_ms` (10 ms) whatever was read: `Said` is published 100 times a second
by the tick alone, more often than a motion is given the step. A test counts the motions
given the step (`Said.pointer_motions`; [How it is checked](#how-it-is-checked)). No test
counts publications.

| In `State` | Is | Rule |
|---|---|---|
| `controls[deck]` | SHIFT, JOG MODE, the vinyl settings, the slider's last place | SHIFT held, or let go less than its cool-down ago, turns the brake knob to the start, and JOG MODE the same to the lift; the lock keeps the knob from setting anything. The deck is sent each change of SHIFT, the three times and the slider's place, and holds its own; JOG MODE and the lock stay here |
| (LOAD) | nothing is kept of it | LOAD pressed with the browser open on a file asks the disk thread to load that row's file; on a folder or the browser's first page (the sources), nothing; with the browser closed it opens it (the menu closes) on the source last used and asks nothing. The deck takes its track from its lane itself ([deck.md](deck.md), "The deck's track") |
| (the outputs) | not the step's | the machine's owner asks them, in its order ([machine.md](machine.md), "The start") |
| `changed` | the changes a hand has made to what is kept on a drive, a deck's answer to QUANTIZE or TEMPO RANGE among them | while it is 0 a drive's settings are applied; after a hand's change, none are. Each change publishes the settings as they stand: at either key as the deck last said them, and again when its report says another. The disk thread's wait after a change (`config.preferences.write_after_ms`) keeps the value of before the key off the drive. An eject has no wait. One asked before the deck's report of the key has come, about a block and a tick, lets the drive go without the change when nothing else is owed it or in hand there; the change is then written to the next drive the settings go to while the program runs. A save in hand holds the drive, and a report that comes during it is saved there too before the drive goes |
| `jog_display` | what the jogs' displays show | a setting of the menu's, kept on a drive |
| `kept` | QUANTIZE and each deck's tempo range as the decks' reports last said them | the decks' own, held for QUANTIZE's next press and its light, for a deck's levels after lost events, and for the drive; the settings' defaults until a deck reports |
| `on_air`, `plays` | each channel on air as the mixer last said, and how long each deck's load has been heard | [The play meter](#the-play-meter) |

The rest of `State` is the touch's press, the interface's model (the selection in it), whether
the network thread serves, the mixer's settings and whether it answers, and a kept tempo
range still owed to a deck.

### The pads and the rest of the cue and loop keys

What a deck does with each event is core's `docs/spec/deck.md`; this is the controls' half:
the bytes (`src/devices/links/control_map.zig`), and what is sent (`control/step.zig`). The bits are
stated from the firmware analysis, and [links.md](links.md) says of each how far the unit has
confirmed it. On the erp controller's link the right deck's are the left's byte plus 12. The
pads' and the mode keys' lights are [links.md](links.md)'s.

| Control | Where | The controls do |
|---|---|---|
| HOT CUE, BEAT LOOP, SLIP LOOP, BEAT JUMP (the pad mode keys) | byte 6, bits 0 to 3 | a press sends that deck `pad_mode` with the key's mode. The mode is the deck's own (core's `docs/spec/deck.md`, "The pads"), HOT CUE at a start, said in its report (`Report.view.pads`), which the screen's band shows. The controls keep nothing of it |
| REV | byte 9, bit 2 | a press sends that deck `reverse` and the let-go `reverse_up`; after a gap in the replies REV found down sends nothing and REV found up sends `reverse_up`, as a pad found up is its let-go, so a rev slip whose let-go the gap lost ends. The deck reads the press by its own SHIFT, SLIP and direction: it turns its direction over, or begins a rev slip that the let-go ends (core's `docs/spec/deck.md`, "Reverse" and "Rev slip"). The controls hold no direction; the report says it (`Report.view.reverse`) |
| SEARCH forward, back | byte 10, bits 0 and 1 | each key going down sends that deck `search` with its way and coming up `search_up`; found down after a gap sends nothing and found up sends `search_up`, which a deck that does not hold the key passes over. The controls time nothing: the deck holds the key, and its let-go before the hold's time is a tap (core's `docs/spec/deck.md`, "Search"). The scan a held key makes is the deck's too, made in its blocks; the jog picking its speed is not built |
| SLIP | byte 9, bit 1 | a press sends that deck `slip`: with its SHIFT down the deck turns its instant start over (core's `docs/spec/deck-transport.md`, "Instant start"; said in its report, `Report.view.instant`, shown by SLIP's light: [links.md](links.md), "The lights module"), and otherwise the deck turns its own SLIP over, one a deck, off at every start and kept nowhere. The controls hold no SLIP: the thread reads each deck's from its report at its tick (`Report.view.slip_on`) for each frame of the deck's jog's display, and the screen reads it from the same report ([jog-display.md](jog-display.md)). What a deck does while it is on is core's `docs/spec/deck.md`, "Slip": a hand on the platter, a loop, a held hot cue's pad or a rev slip has the deck elsewhere while its motor's place goes on, and the deck is back there when they end |
| The pads, 1 to 8 | byte 7, bits 0 to 7 | going down sends `pad`, coming up `pad_up`, each with the pad's number from 0 (the pad printed 1 is 0). What the pad does is the deck's mode's, below |
| 4 BEAT | byte 8, bit 2 | going down sends `four_beat`, coming up `four_beat_up`. Held `deck.loop_hold_ms` (700) from a press on a deck that was not looping, the deck doubles the loop itself, once: eight beats; a deck that left that loop meanwhile doubles nothing, though it plays another |
| LOOP IN held | byte 8, bit 0 | `loop_in` going down, `loop_in_up` coming up: held `deck.loop_hold_ms`, the deck makes its loop of four beats itself, once |
| LOOP OUT | byte 8, bit 1 | `loop_out` going down, `loop_out_up` coming up |
| RELOOP/EXIT | byte 9, bit 0 | a press sends `reloop` |
| TEMPO RESET, TEMPO RANGE | byte 9, bit 7; byte 8, bit 3 | a press sends `tempo_reset`; a press sends `tempo_range` ("Open" says how the range is kept) |
| CUE/LOOP CALL, next and previous | byte 8, bits 4 and 5 | a press sends `loop_call`, next or previous |
| CUE/LOOP MEMORY | byte 8, bit 6 | a press sends `loop_store` |
| CUE/LOOP DELETE | byte 8, bit 7 | a press sends `loop_delete` |
| QUANTIZE | the mixer's reply, byte 17 bit 7 (validated) | a press sends both decks `quantize`, the other of what the left deck last reported. A hand's change, as the lock's is. The deck owns its QUANTIZE: the thread reads the left deck's from its report at its tick (`Controls.seeDecks`, `Report.view.quantize`) for the next press and for what is kept in `deck.conf` by the row `quantize` of core's settings table, on until the key says otherwise. A deck begins with the settings' default; each is sent `quantize` when a drive's settings are applied, and with its levels after events were dropped, as the left deck's report then says it |

| The deck's pad mode | A pad down | Its let-go |
|---|---|---|
| HOT CUE | the hot cue of its number, with SHIFT as the deck holds it | the point's let-go |
| BEAT LOOP | pads 1 to 8 are loops of 1/4, 1/2, 1, 2, 4, 8, 16 and 32 beats | nothing |
| SLIP LOOP | the BEAT LOOP pads' beats. The deck loops that long while the pad is down, whatever SLIP is, and its motor's place goes on | the deck is where its motor has gone on to |
| BEAT JUMP | pads 1 to 8 are 1 back, 1 on, 2 back, 2 on, 4 back, 4 on, 8 back, 8 on | nothing |

Rules:

- A pad found down at a link's first reply, or the first after lost replies, is a level:
  no press is sent. A pad found up is sent as its let-go, as a loop key is: the controls
  keep nothing of the pads, and a deck that does not hold the pad passes the let-go over.
- A mode's key pressed while a pad is down: the deck lets go every pad it holds, itself,
  before it takes the mode, and the pad's own let-go then finds nothing. The key of the mode
  the deck is in is sent too, and the deck does nothing with it.
- SLIP is the deck's own level, turned over by its event. It is not kept on a drive, and a
  load leaves it as it is.
- A hold is the deck's: the controls send a key down and up and keep no time for it. The
  deck knows at the press whether it loops, so 4 BEAT's hold waits only on a deck that was
  not looping, and it is made only of the loop the deck still plays (core's
  `docs/spec/deck.md`, "Beat loops").
- A command stays within 16 bytes (`engine/command.zig`); a pad's event carries its number.
- One reply can press several pads: each pad is a row of the map and a change of its own,
  told in the pads' order after the deck's pad mode key, and each is sent. Eight pads pressed
  in one reply are eight events on that deck's ring, which holds 64 and is emptied 16 a turn;
  what the ring has no room for is dropped as any event is. `Effects.max`, the
  most one input leaves to be done, is 10: a drive's settings, which send each deck its three
  times, and QUANTIZE and its tempo range as kept.
- The step's rules for these keys take the map's controls as they stand; they move to core
  with the step's vocabulary ("Open"). The holds are in core's model already; core's
  `control.hold` is a key's cool-down and no hold.

Checked by pure tests beside the code (`control/step.zig`: one table of the keys above but TEMPO RANGE
and QUANTIZE, on both decks: each one's event going down and coming up, whatever SHIFT does, a
level, no tick making anything of it held and nothing kept of it; TEMPO RANGE and QUANTIZE, each
its own test; the holds and the modes are core's model's tests; `src/devices/links/control_map.zig`: each row;
`disk/preferences.zig`: every setting's line), and on the emulator at the links' far end, which
sets any bit of a reply (`tests/machine/far/controls_test.zig`): a pad in two modes and
TEMPO RANGE, read from each deck's ring. No deck's thread runs in those cases: for TEMPO
RANGE the test publishes the deck's report, and the jog's frames and what is published for
`deck.conf` follow it.

## The play meter

When a deck's load counts as a play. The rule and the meter, 30 s heard in total and once a
load, are zlktr-core's (`plays.Meter`, its docs/spec/plays.md); what a play becomes is
[net.md](net.md#a-play-reported-to-the-device-that-holds-the-file)'s. The step holds a meter a
deck and gives it the thread's tick.

| | |
|---|---|
| Which load | the `arena.Loaded` the deck's own report names, and by which the disk thread knows its lane's. A load asked for, or ready in its lane and not yet taken by the deck, is heard for nothing |
| Being played | the deck's thread `running`, its transport playing and its step not 0 (`Controls.seeDecks`). A paused track turned by a hand is no play, nor is a playing one held still; one scratched while it plays is |
| On air | `Control.on_air`, a deck each: the mixer's own judgment that the channel is heard, by its trim, the master level, its fader, the isolator and the crossfader (xz-linux `xz/docs/mculink/spec/mixer.md`, "A channel's on-air flag"). Before the mixer's first reply, and while its link's driver says that it does not answer or its node is gone, a deck being played is heard. A mixer whose ready line stays away is not told of, as its driver cannot tell it from one at rest: its last word stands |
| The right deck | counts whatever its channel's byte says (`on_air_sure`), as byte 25 has not been seen moving alone at the unit ([links.md](links.md), "What a look at the unit confirms"). Until it has, a track cued on the right deck's headphones for 30 s is a play |
| Counted | `played { deck, loaded }` is asked at each tick until the disk thread's ring takes it, then never again for that load. A full ring so delays a play and makes no second |
| Another load before that | nothing is asked; it begins at nothing. Another load the lane has taken but the deck not yet, at the very tick the old one counts, loses that play |
| Which channel is which deck | channel 1 the left and channel 2 the right. The mixer's reply has input selectors for CH3, CH4 and AUX alone (byte 8) and none for channels 1 and 2, so nothing the program reads says that a deck is heard on another channel |

## Standby and wake

Standby is the erp controller's own: the main supply off, every light, display, the
mixer and the sound without power, and only the controller awake on its standby rails. The
program does not imitate it. It asks the supervisor for the machine's power-off, and the
kernel's power-off with the power switch on is what leaves the controller in standby
([supervisor](../../supervisor/spec/README.md), "How a run ends"; the kernel's project,
`xz/docs/mculink/spec/power-controller.md`).

| | What | Where |
|---|---|---|
| The keys | SHIFT of either deck held, and the standby key pressed. The standby key is the one labelled REC: the erp controller's reply byte 24 bit 0 (told down a quarter of a millisecond after the press and up 20 ms after the release, by its firmware); a press is its 0 to 1 edge, never a level. SHIFT is each deck's reply bit (11 and 23, bit 0), a level. The standby key alone does nothing | `src/devices/links/control_map.zig` `.standby`, `.shift`; `threads/Controls.zig` `takenByMachine` |
| Refused | while a deck plays: `standby refused: a deck is playing` | `machine/root.zig` `toStandby` |
| Without the supervisor as parent | a program delivered by `xs deck` runs beside the supervisor, not under it, and has nobody to ask: `standby: no supervisor to ask for the power-off; nothing is done`. A delivered program cannot enter standby; the unit does when the program is the system volume's, started by the supervisor | `Controls.zig` `askPowerOff` |
| What the person sees | nothing, in both cases above: no light and no screen line says the keys were read and standby was not entered. The lines go to the log only. A sign on the screen is not built ([board](../../../board.md), Machine) | |
| Asked | once: the supervisor is sent the signal of a power-off (SIGUSR2, `os.power.askPowerOff`), where the program is its child. The machine's state does not change by it: the program runs on until the supervisor's stop, which is the stop of any end ([machine.md](machine.md), "The stop"): the decks fade and their channels leave the links, the settings go to the stick, the drives are let go; the kernel's power-off then has the jogs stand by | `machine/root.zig` `Effect.power_off`; `threads/Controls.zig` `askPowerOff`; `app/lifecycle.zig` |
| In standby | nothing of the program runs: the SoC has no supply. The erp controller lights the standby light itself | |
| Woken | by the standby key alone, which the erp controller watches (it reads no SHIFT in standby), or by the power switch off and on. The machine starts from cold: the loader, the kernel, the supervisor, the program's start ([machine.md](machine.md), "The start"). The sound is back when the controller opens its mute, by its own rule no sooner than 12.44 s after it released the resets | the erp controller's firmware |

Lines, after `machine: `: `standby: the supervisor asked for the power-off, which ends in
the erp controller's standby`, `standby refused: a deck is playing`.

Seen on the unit (2026-12-20, a power-off asked with the switch on): the kernel's log has
both jogs and the mixer prepared for standby and the last frame going; the unit then answers
nothing on the network; the standby key pressed alone starts it from cold, the driver saying
`a cold start, the mute closed`. And with this program: SHIFT held and the standby key
pressed gave the program's line, the supervisor's stop, the same power-off and standby, and
the same cold start on the key.

On the emulator, the `restart` area's third start runs the whole of it with the program
itself (`zbuild/emulator.zig`, "the standby"): the keys at the far end, the lines above, the
erp controller taking the supply with its switch on, and the key alone starting the
machine again. The keys alone, without the power-off, are `tests/machine/far/controls_test.zig`'s.

What is not built: an idle time (the mixer's reply byte 0 bit 3, its "idle" permission, is
what the stock software read for it).

## How it is checked

Pure tests are beside their code and run in their module's binary (`zig build test`); every
reply is made in the test with the field under test named. The catalog is `zbuild/tests.zig`.

| Tests | Binary | Check |
|---|---|---|
| `src/devices/links/jog_reply.zig` | `devices` | each field read from its own bytes and no other; the sample; the keys levels at the first reply, CUE's edges, CUE let go at a loss |
| core's `src/jog/tracker.zig` | core's `core-test` | the speed of a period both ways; no period; ten turns through the wrap; the first reply (in a jog described by the test); the touch's edges; due and the fall; sparse steady replies; the wait held to 10 ms; replies with the count standing; a gap in which the platter came to rest; a gap in the numbers; the link not answering; a turn-round; a time between two replies; past the newest |
| core's `src/jog/platter.zig` | core's `core-test` | the follow point and the band; the correction; a count's frames; the nudge's bend; a load and CUE |
| core's `src/deck/model.zig` | core's `core-test` | every transition through `next` and a block's step and what the block leaves: a steady drag, ten held turns, a resting hand, let-gos on a playing and a stopped deck, a platter stopped dead, a load and PLAY during a hold, a hold by motion, the provisional let-go, a flick past 8, a nudge, a scrub, a load in a spin, the coast, a press and a braking hand in a spin, a drift under the hand's speed not caught, a slow move, a creep, a hand found down when the link answers again |
| `src/deck/engine/deck.zig` | `deck` | what is heard of them, the block read from the arena: a resting hand silent, at this deck's band |
| `src/deck/control/step.zig`, `deck_controls.zig` | `deck` | the slider; TEMPO RANGE; SHIFT's and JOG MODE's cool-down; TEMPO RESET; the knob's catch-up and dead band through the step; the presets; the lock; the overlay; LOAD; the play meter: heard long enough, off the air, the right deck's byte, a ring that is full; a drive's settings; the loop keys, the pads, the pad mode keys, SEARCH, REV, QUANTIZE and SLIP: the exact event each input sends; a STOP key and BACK kept down, let go sooner, found down, and their link silent; a source key; BACK and the selector's turn with SHIFT; a pointing device's inputs: a motion as places of the selection, a primary press of a menu's row as the touch's press there, a secondary click as the next tab, a notch as the next row; a keyboard's keys: the menu opened, the selection moved and moved again by a repeat, a row entered, a release nothing. The catch-up, the stops, `Hold`, the slider's line, the presets and the lock on their own are core's tests, beside `src/control/` there |
| `tests/system/deck/controls_test.zig` | `deck-system` | the controls thread fed inputs: the events a full ring refused (the slider, a key, SHIFT) dropped and counted, with every one after them until the ring has room for `released` and the levels as they stand, sent once, SHIFT let go with no room for its event among them, the settings published at a hand's change, a drive's file applied once; a STOP key kept down asked of the disk thread as an eject; TEMPO RANGE's press not undone by the levels sent after an overflow, a drive's kept range that was dropped sent with them, and each deck's range kept as its report says it; a track a deck plays asked of the disk thread as a play, once, and not while it is paused, held still or its device's clock away; a deck held away with its SLIP by the place underneath in its track's grid, and by itself where the lane's marks are another load's; a pointing device's reports given the thread with their own times: 100 reports a millisecond apart as 7 motions and the eighth when its time has come, no count of them lost; a button after the motion before it, a notch with no motion, and one report's motion, button and notch given in that order; the selection's mark published, gone at a touch and shown again by a motion where the touch put the selection; a pointing device whose levels are owed read at the tick's call with no word of its node, and one that owes none left; a device gone with its button held as no click, with another open or none, after the motion summed before it; the touch screen's device gone with a finger down as no press; a control and a touch after that motion; a key after it too, and a keyboard gone leaving the menu as it is, and the time of an ESCAPE kept down given up |
| `tests/machine/far/jog_test.zig` | `far-jog-machine`, area `far` | a deck's thread reading its jog at the far end: a held platter turned through the wrap, stopped, let go turning and followed to rest with one reply late, the link dropped and back, CUE held when the link is lost, the display written to the same node meanwhile |
| `tests/machine/far/controls_test.zig` | `far-machine`, area `far` | the controls thread on its links: the slider, the outputs, LOAD, each jog's display, its track's tempo and its deck's hot cues, a jog's device removed and added, the knob and the overlay's lock, a pad down and up in two modes on both decks, TEMPO RANGE with its range kept and written to its jog; the runner's pointing device: plugged with the thread running and opened at the kernel's event, no mark before a motion, a motion as a place of the selection, 24 reports of one motion as fewer motions, the secondary button as the menu's next tab, a press of a row as a touch there, a touch taking the mark away, pulled, and plugged again with the selection where it was; and one in before the thread starts, found by its look; the runner's keyboard: plugged, the menu opened and closed by a key and its tab changed by one with a modifier, pulled with both held, and plugged again. Every other key's event is the host's: its bit by `control_map.zig`, what it sends by `control/step.zig` |

Which areas a change runs on the emulator is `AGENTS.md`'s table, by path.

## Proposed: refining the jog from a recording

Not built. Every threshold of the tracker and the platter's state machine is a first guess
(below, "Open"), and the only real replies are the first sitting's two slow turns, three
touches and a let-go ([The readings](#the-readings)). This
is how they are to be set: from one recording of the wheel under a hand, replayed through
the program's own code, each change tried against the same hand before it reaches the unit.

### The recording

`tools/jog-replay/capture.py` records both decks' traces for the whole sitting, joined into
one record a deck ([unit.md](../../../unit.md), "The jog's trace"); `trace_summary.py`
summarizes each episode. One sitting of about ten minutes, the trace on throughout, the
parts in this order, each begun from rest and each said aloud with its start time so the
trace can be cut by it. A deck is stopped unless the part says playing.

| Part | At the unit | What the trace shows | Sets |
|---|---|---|---|
| A. Turns | ten whole turns forwards from a mark on the platter and ten back, by hand, slowly | the counts between the marks | `counts_a_turn` (6,480 if each turn reads it) |
| B. A resting hand | the hand still on the top for a minute, light, then a minute firm | the count's wander under it: how far from where it came to rest, and how often it moves | `hold_band`, `rest_after_ms` |
| C. Slow moves | from rest, the record eased forwards a few counts at a time, at three speeds from about 0.01 to 0.1 of the record's, as onto a beat's front edge | the time between counts at a hand's slowest; what the band costs such a move | the band's upper bound; `rest_after_ms` |
| D. Scratches | the hand on throughout: small back-and-forth strokes, then faster, then chirps, for a minute | the touch's flicker (how long it reads off while the hand stays); the replies' cadence at speed; turn-rounds | `release_ms`, `look_back_ms`, a check of `cadence_most_ms` |
| E. Spins | on a stopped deck and then a playing one: a light, a medium and a hard spin, each let coast to rest | the platter's own deceleration over a coast; the last counts, ever further apart; the touch's latency at a let-go | the jog's friction, which `grab_drop_ppm` and `grab_window_ms` are to tell apart from a hand; a check of the still speed |
| F. Catches | on a playing deck, a coasting spin caught by a hand on the top, then by one on the rim | how fast a hand takes the speed off; how long the platter moves before the touch reads on (15 to 135 ms was seen) | `grab_drop_ppm`, `grab_window_ms`, `hand_speed_ppm` |
| G. Nudges | on a playing deck, the rim pushed and held back, slow and quick, never touching the top | the speeds of a rim's nudge against F's untouched catches | `hand_speed_ppm` |
| H. Stops | a stroke at speed stopped dead under the hand, ten times | whether a reply with no period comes at the stop, and when; the cadence just before it | a check of the stop's rule (deck.md, "The platter held") and of `look_back_ms` |

Each threshold is set from its part as a statistic with its margin, written beside its
value in `config.zig` as its source: `release_ms` is the longest flicker of D and a margin;
`look_back_ms` the time between moving replies that nearly all of D's fall within;
`hand_speed_ppm` sits between G's fastest nudge and F's slowest untouched catch; the grab's
drop and window between E's fastest friction and F's slowest catch. A value is then checked
by replaying the whole recording with it: `trace_summary.py`'s strays and silent blocks for
every episode, none worse than before.

### The hold band

The band is the least that keeps B's resting hand silent, and its cost is read from C:

1. From B, for each minute: the farthest the count went from the point it came to rest at.
   The band is the largest of these and a margin.
2. From C: that band's cost on the slowest move, which is silent for the band's counts and
   then caught up. At 0.01 of the record's speed one count is about 28 ms.
3. If the band from B costs C's slowest move more than a hand would accept, the band alone
   cannot do it, and what a rest is changes instead (a longer `rest_after_ms`, or a band that
   follows a rest point that creeps). That is felt at the unit, so it is written here and
   checked with a trace before tuning.

With no band the worst lag on the first sitting's slow turns is 6.7 counts
([The readings](#the-readings)), but a resting hand is heard.

### The replay reading a recorded trace

`tools/jog-replay/run.sh` replays a deck's trace ([unit.md](../../../unit.md), "The jog's
trace"). The trace holds every input a block had: the jog's replies with the wake of the turn
that took them, the link lost, the commands, and the deck when one changed it,
the last of those given up at the head of each answer (`src/deck/app/trace.zig`, the deck thread's
push). The replay applies each input at its wake and makes a block at each `b` line's wake. A
recording begins part way, so it follows the trace (the deck from its `s` lines, its place and
step from its blocks) until a block both make with the platter free, then compares each block
(the platter's state, the tracker's place modulo 2^16 counts and its speed, the deck's place,
the step, the correction) and each `s` line, and says the first that differs.

Replaying its own trace, from its start or begun part way, it matches block for block, but
for one begun in reverse, with instant start on or while slip holds the deck away, which an
`s` line does not say. Not yet
done: a trace the program wrote replayed block for block, the proof that the trace holds
every input; the next capture at the unit gives one. Only then is a change tried against it.
The platter's thresholds are one value given at run time (`platter.Limits`), so the replay
tries any of them against the recording with no rebuild: `run.sh TRACE hold_band=0` replays
the first sitting's left turn with no band, its worst stray 6.7 counts where the band of 24
gives 23.5. The tracker's numbers are a compile-time parameter, tried by a rebuild.

## Open

Unbuilt, or a stand-in:

- The outputs' settle and what asking the mute's release does are the machine's ([machine.md](machine.md)).
- A deck's pad mode, its SLIP and QUANTIZE are shown on the screen's band ([screen.md](screen.md), "The ground, the side columns and the bands"), SLIP also in the jog's frame, and in the lights: the pad mode keys', the HOT CUE pads', SLIP's and REV's in the erp controller's state and QUANTIZE's on its line ([links.md](links.md), "The lights module"). The pads in the other three modes are dark until a spec says what each shows.
- SLIP is off at every start, stays on across a load, and is kept nowhere: first choices, for physical verification with what a deck does in slip (core's `docs/spec/deck.md`, "Slip" and its Open).
- `deck.loop_hold_ms` (700) is a first value, never tried at the unit.
- CDJ mode does not exist.
- Check BEAT and beat fraction controls with and without a tagged grid.
- A preset chosen uncatches the knob, so a turn changes nothing until the knob reaches the preset's value. Asked for instead: a turn updates the time. Pickup behavior remains open.

To refactor:

- `control/step.zig` is one function over four concerns: a deck's controls, what the
  interface's step leaves to carry out, the play meter, and a drive's settings. Split it into
  a sub-step for each, each with its own part of `State` and its own tests, under the one
  `step` that stays the only writer. Its input is the XDJ-XZ's map (`control_map.Change`); it should take a
  controller's vocabulary that the map makes, so that the map alone knows bytes and the rules
  of a deck's slider, SHIFT, knob and keys can be core's. What a touch lands on is core's
  already (`scene.targets.at`, at this panel's layout).
- `threads/Controls.zig` has two jobs: the controls, and the jogs' displays (`JogDisplay`,
  `viewJogs`, `takeArt`, `writeJog`). The displays can be a module the thread calls, as the
  links line is.

Never measured on the unit:

- The jog has not been tried on the unit since the tracker and the state machine were built. The only real jog data is two slow quarter turns and three touches. Replayed through the tracker: the speed from the period and the direction byte are right, and a steady slow turn tracks within 3 to 7 counts and ends on the platter's count. No real data exists for a scratch, a fast move, a spin or a coast.
- `deck.jog.counts_a_turn` (6,480) is the stock application's constant, never checked over whole turns; the two quarter turns read 1,720 to 1,753 counts each.
- First guesses, all under `deck.jog`: `look_back_ms` (2), `release_ms` (25), `hand_speed_ppm` (250,000), `grab_drop_ppm` and `grab_window_ms` (25% in 20 ms), `rest_after_ms` (10), `cadence_most_ms` (10).
- `deck.jog.hold_band` (24) is untuned. Under a resting touch the first 24 counts of a slow move are silent, then caught up at the correction's floor: on real data about 330 ms of hand movement.
- `control.knob_dead_band` (8) and the lift's default (100, core's settings table) are unmeasured. Which stop of the knob reads 0 is not recorded.
- TEMPO RANGE (byte 8 bit 3, the right deck's byte 20) sends its deck `tempo_range` at a press: a hand's change. The controls hold each deck's range only as the deck last reported it (`State.kept`, read at the thread's tick by `Controls.seeDecks` from `Report.view.range`), for what is kept in `deck.conf` by the row `tempo.range` of core's settings table, each deck's own, and a drive's kept range is sent its deck as `tempo_range_kept`.
- Which way a TEMPO slider is faster on the stock unit is unconfirmed; the top is taken as slower. The sliders' readings (`control.sliders`) are one unit's.
- The presets' values (core's `vinyl.presets`) are untuned.

Defects: none known.
