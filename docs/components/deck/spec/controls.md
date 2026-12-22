# controls: the jog wheel, the platter's state and the controls

A deck's jog wheel, the tracker that models it, the state machine that says what the platter
is doing and gates every input of the deck, and the controls thread's own state (SHIFT, the
brake, start and lift settings, the knob, the overlay). The deck's half (its state, its
tempo, its step, its report) is [deck.md](deck.md).

There is one jog mode, VINYL. JOG MODE is only the button held for the knob to set the lift.

## Where it is

| File | Holds |
|---|---|
| `src/deck/jog/reply.zig` | the jog reply's byte table: `read`; the reply as the tracker's `Sample` (`sample`); PLAY's and CUE's edges (`Keys`) |
| core's `jog.tracker` | `Tracker(jog)`, a jog's tracker given its numbers as a `Jog`: `feed`, `lost`, `at`, `readAt`, `rested`, `pastNewest`; `speedOf`, `still`. Fed a `Sample`. No controller's bytes, keys or numbers are in it |
| `src/deck/jog/root.zig` | the deck's `Tracker` and `Platter` (`jog.platter.Of` at its jog and the arena's rate) and the platter's `limits`, all from `config.deck.jog` |
| core's `jog.platter` | the platter's state machine: `State`, and `Of(jog, rate)`'s `touched`, `turned`, `unshifted`, `loaded`, `tick`, the hold's `follow` and `correction` and a nudge's `nudgePpm`; its thresholds one value given at run time (`Limits`, carried in `Seen` by value; the deck's are `jog/root.zig`'s `limits`) |
| core's `deck`, named at the deck's numbers in `src/deck/engine/deck.zig` | `next` and a block's `step`, which call the machine ([deck.md](deck.md)) |
| `src/deck/engine/command.zig` | core's `Command` at the arena's load, and the `Ring` |
| `src/deck/threads/deck.zig` | the deck's thread: its jog's node read (`Jog`), and the ring taken each turn |
| `src/deck/control/step.zig` | `step`, the one writer of the controls' state: `State`, `Input`, `Effect` |
| `src/deck/control/deck_controls.zig` | one deck's controls, `Deck`: SHIFT and JOG MODE, its vinyl, the overlay's times, the slider; the XDJ-XZ's numbers as core's `control` takes them (`knob_line`, `cool_down_ns`, `tempo_line`) |
| zlktr-core's `control` (its `docs/spec/control.md`) | what the controls mean, with no XDJ-XZ number in it: `catchup` (an absolute control's reading as a value, its dead band and stop zones, its catch-up), `hold` (`Hold`, up, down or cooling), `tempo` (`ppm`: a slider's reading as a tempo, given its calibration and line), `vinyl` (`Vinyl`: the brake, start and lift, the lock, the presets, the knob; `Kept`, what the settings table keeps of them) |
| `src/deck/control/jog_view.zig` | what a jog's display shows of a deck, from its report |
| `src/deck/threads/Controls.zig` | the controls thread: feeds `step`, carries out its effects, writes the jogs' displays |
| `src/deck/links/Link.zig`, `Reader.zig`, `record.zig` | a link's node opened by its use; its records |
| `src/deck/links/control_map.zig` | the power controller's and the mixer's bytes as controls; no row for a jog |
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
| the controls | the deck | events, each with the time what it says happened (`engine.command.Sent`), and nothing else: `load`, `unload`, `tempo_reset`, a loop key's and a pad's ("The pads and the rest of the cue and loop keys"), and each change of SHIFT, the loop's end the jog moves (`adjust`), the slider's asked tempo, `brake_ms`, `start_ms`, `lift_ms`, SLIP and QUANTIZE ([deck.md](deck.md), "What a deck is sent, and what it reads") | the deck's ring (`Shared.commands`, `deck.command_ring`, 64). The controls thread is its one producer. An event the ring has no room for is dropped and counted (`events_dropped`, said at the beat, logged once), and every event after it until the ring has room for `released` and every level as it stands (`step.levels`), which the deck is then sent, at an event or a tick (`Controls.recover`). A `load` or an `unload` dropped is sent again at its lane's next word (`step.unsent`). Nothing is kept beside the ring ([deck.md](deck.md), "A full ring") |
| the deck | every thread | its report, its SLIP and QUANTIZE in it | `Shared.report`, published once a turn |
| the controls | the screen | each deck's core's `src/scene/overlay.zig` `PanelView` (its `Vinyl`, the overlay's times, which value the knob sets), the menu, the browser, the jog display's mode, what each deck's pads send and QUANTIZE, counts | `Controls.Shared.said`, published after each wake |
| the controls | the disk thread | what is kept in `deck.conf` | `Controls.Shared.preferences`, published at the start and after each change a hand makes, with the disk thread's wake |
| the disk thread | the controls | each lane's state, a drive's settings, the file list; for the jogs' displays each lane's overview, its picture and its track's marks (the grid, for the tempo) | published values, read on the controls' tick (`control.tick_ms`, 10); the three large ones only when their generation has moved, into values the thread keeps, never onto its stack |
| the controls | the jog's link | the display's frames | a write-only open of the node; up to `control.jog_frames_a_tick` (4) a tick, each when the node is writable |

### The node's two opens

The kernel's link driver allows a node one reader and counts no writer. The deck's thread
opens its jog's node read-only (`threads/deck.zig`, `Jog.open`: `os.sys.open` and a
`links.Reader`); the controls thread opens the same node write-only (`Link.Use.write`) for
the display. The controls thread opens the power controller's and the mixer's links
read-write. A node that is not there, or goes, is tried again: the jog's by its deck
every `deck.jog.reopen_ms` (1,000), the others by the controls on its tick.

## The jog's reply

24 bytes, in the order the kernel's link driver hands them over (`jog/reply.zig`). What each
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
| The driver delivers a reply only when it differs from the last, at most one a millisecond; the count is absolute | A merged or lost reply loses no movement. At rest no reply comes |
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
`config.deck.jog`'s (`jog/root.zig`). PLAY and CUE are not the tracker's: `reply.zig`'s `Keys`
gives their edges, levels at a link's first reply or the first after it was not answering,
and CUE let go when the link stops answering while it is down.

### What it keeps

| Field | Is |
|---|---|
| `answering` | the link has answered since it was opened, or since it last did not |
| `count`, `raw` | the platter's place unwrapped to 64 bits: the first reply's count plus every movement since, each the nearer way round 16 bits; and the latest count as it came |
| `period`, `speed` | the latest reply's period, and its speed: `K / period` signed by byte 6 when believed, else 0 |
| `believed`, `way` | whether the period is believed, and the way the count last moved |
| `moved_ns`, `cadence_ns`, `reply_ns` | when the count last moved; how long before that reply the one before it came; when the latest reply came |
| `stopped_ns` | the reply that showed the platter stopped: no period and the count where it was. Null once the count moves |
| `touch`, `touch_ns` | the switch as the latest reply had it, and when it last changed |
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
- `rested(t)`: still at `t`, and either `stopped_ns` is at or before `t` or the count has
  stood `deck.jog.rest_after_ms` (10).
- `pastNewest(t)`: `t` is after the newest reply kept.

### The look-back

A block made at the turn's wake reads the platter at `readAt(wake)`: `deck.jog.look_back_ms`
(2) before the wake, so that the time nearly always falls between two replies; but never
before a reply that has shown the platter stopped (`stopped_ns`), so the first block that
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
| `held` | the record under the hand, or followed after a let-go on a stopped deck | the platter: its speed, its place locked to its count | `anchor_count`, `anchor_frame`, set once; `follow` and `rest` ([Still, and the band](#still-and-the-band)); `by`: the switch or motion; `off_ns`: let go at; `still_ns`: untouched and still since |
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

Every input of a deck in every state. It is `deck.next` and the state machine.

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
| CUE pressed | ignored in every state | | | | |
| `load`, `unload` | the track taken or dropped, stopped at its first frame | the nudge ends, Free: the load stops the motor it bent | the hold goes on at the first frame | the spin ends: Held if touched (at rest if the platter is still at the load), else Free | the scrub goes on |
| `tempo_reset`, the slider, the vinyl times | the same in every state ([deck.md](deck.md)) | | | | |
| JOG MODE | nothing to the deck in any state | | | | |

A key found down is a level and not a press: PLAY and CUE at a jog's first reply after an
open or after not answering; LOAD and TEMPO RESET at the first reply of the mixer's or the
power controller's link, and at the first after lost replies. A touch found down at a jog's
first reply holds the platter at once.

## The controls thread's state

`control/step.zig`: one pure function, `step(state, input)`, the one writer of `State`, which
returns effects the thread carries out. Its inputs are a control's change (from
`links/control_map.zig`, each with its time and whether it is a level), a lane's state, the
tick (its time, and whether each deck is looping, from its report), a touch on the screen, a
drive's settings, the file list and the pairing dialog. Its effects are an event on a deck's ring, a
request to the disk or the network thread, and the outputs up or down.

The thread (`threads/Controls.zig`) waits in one ring: each link it reads, each jog's node
writable, the touch screen's device, its tick (`control.tick_ms`, 10) and its wake. It takes
up to `control.records_a_wake` (16) records from a link at a wake, looks for the touch
screen's device every `control.touch_seek_ms` (1,000) while it is not open, and at a stop
waits `control.stop_within_ms` (500) for the decks before the outputs go down without them.

| In `State` | Is | Rule |
|---|---|---|
| `controls[deck]` | SHIFT, JOG MODE, the settings, the slider's last reading, LOOP IN and LOOP OUT held | below. The controls' own: the deck is sent each change as an event and holds its own |
| `request`, `asked`, `holds` | each deck's load as asked of the disk thread and as sent to the deck, by number | LOAD pressed with the browser open on a file asks the disk thread to load that row's file under the next number; on a folder or the browser's first page (the sources), nothing; with the browser closed it opens it (the menu closes) on the source last used and asks nothing. Only what a lane holds moves a deck: `held` `ready` with the number last asked sends `load` once; `held` `none` after a load was sent sends `unload` once; `gone` sends nothing. A load under way or refused (`asked`) sends nothing: the deck plays on what it has |
| (the outputs) | not the step's | the machine's owner asks them, in its order ([machine.md](machine.md), "The start") |
| `changed` | the changes a hand has made to what is kept on a drive | below |
| `jog_display` | what the jogs' displays show | a setting of the menu's, kept on a drive |
| `keys[deck]` | the deck's pad mode, its pads down as hot cues or as slip loops, and 4 BEAT and LOOP IN held | "The pads and the rest of the cue and loop keys" |
| `looping[deck]` | whether the deck is looping, as its report said at the last tick | what 4 BEAT's hold goes by at its press |
| `menu`, `browser`, `listing`, `pairing`, `browse_count` | the settings menu, the file browser and the pairing dialog | MENU, BROWSE, the browse encoder and the touch screen |

### SHIFT and JOG MODE

Each is core's `control.Hold`: `up`, `down`, or `cooling` until a time. Let go after being
down, it cools for `control.shift_cool_down_ms` (500, given core in nanoseconds as
`deck_controls.cool_down_ns`), then is up. The cool-down is the knob's alone: the
deck is sent `shift` when SHIFT goes down and at once when it is let go. The deck is given
nothing of JOG MODE.

### The brake, start and lift settings, and the knob

Core's `control.Vinyl`, a deck each (`deck_controls.Deck.vinyl`): its `times`, `brake_ms`,
`start_ms`, `lift_ms` (each 0 to its row's top in core's settings table, 5,000), `locked`,
the knob's catch (`reading`, `place`, `caught`) and what the knob `sets`. The overlay's times
are beside it, `deck_controls.Deck.overlay`. Each time is a rate: the time to change the speed by
one. Each is its row's default until it is set: the lift 100, the brake and the start 0.

| Held | VINYL SPEED ADJUST sets |
|---|---|
| nothing | the brake |
| SHIFT, or its cool-down | the start |
| JOG MODE, or its cool-down; over SHIFT | the lift ramp |

| Rule | |
|---|---|
| A reading as a time | core's `catchup.value` on `deck_controls.knob_line`, its curve by what the knob sets (`Vinyl.curve`): within `control.knob_dead_band` (8) of 0 it is 0; within it of `control.vinyl_top` (1,023), or above, it is 5,000. Between, a line for the brake and the start, and its square for the lift: a lift is set in tens to hundreds of milliseconds, where the line moves about 45 ms a step past the dead band and the square about 13 at the default 100 ms; a second of lift is under half the knob's travel (Proposed: for physical validation). The square keeps the whole 0 to 5,000, so every lift a drive holds is reached. A value held at either end is caught at its stop. When what the knob sets changes, its place is read again on the new value's line |
| The dead band | a change within `control.knob_dead_band` of the last change's reading is nothing: no value moves and the overlay is not kept up. A level (a link's first reply, or the first after lost replies) within the band is nothing as well; past it, it is taken and shows nothing. The first reading of all is taken whatever it is |
| Catch-up | the knob is absolute. It sets nothing until its reading reaches or passes the value it sets, then follows it. Never read before, it catches only on the value |
| What uncatches it | the program's start; what it sets changing (SHIFT or JOG MODE held, or a cool-down's end); a preset; an unlock; a drive's settings. After each it is caught only if it stands on the value |
| Not caught | the screen shows the knob's own place, blinking (core's `src/scene/overlay.zig`; `screen.blink_frames`, 15 refreshes on and 15 off) |
| A preset | sets brake and start together, not the lift; refused while locked. Core's `vinyl.presets`: IMMEDIATE 0 and 0, TURNTABLE 700 and 700, POWER OFF / SLOW ON 4,000 and 2,000 |
| Locked | the knob sets nothing and publishes nothing; a turn still shows the overlay. Of the overlay only the lock takes a touch |
| A hand's change | a turn that set a value (core's `Turned.moved`), a preset, the lock toggled, the jog display's mode touched: `State.changed` is counted, and the deck is sent each time that moved |

### The overlay

One a deck, `deck_controls.Deck.overlay` (core's `src/scene/overlay_times.zig`, `Times`: when it began to show,
when it was last adjusted), moved by `Deck.shown`.

| Event | Does |
|---|---|
| The knob turned past its dead band, locked or not (core's `Turned.seen`) | shows the overlay, or keeps it up |
| A touch on the deck's block on its flank (`targets.opener`), at any time | the same |
| A touch on the panel while it is whole | keeps it up; put down on a target, that target's action: a preset, or the lock |
| `control.overlay_hide_ms` (1,500) after the last adjustment | it hides |

### A touch's press

Every report of a finger on the screen shows what it covers (the overlay kept up). What it
hits (a preset, the lock, a tab, a row, a button) is done once a touch, at its press
(`control/step.zig`, `Press`):

| The press is made | At |
|---|---|
| at its `control.touch_settle`th (3) held report | the median of those reports, axis by axis |
| `control.touch_settle_ms` (30) after its first report, on the tick, when fewer have come | its last report |
| at its lift, when it is lifted before either | its last report |

A resistive panel's first reports are its least sure: the driver reads the two axes one after
the other, so a report can hold one axis of the new place and the other of the old (seen in the
emulator through the kernel's own driver, `tests/machine/far/touch_test.zig`), and a finger
spreads over tens of pixels while it settles, where a row is 40. A finger held still may give
one report, since the input layer leaves out unchanged values: the time makes that press. Both
numbers are first values, for physical validation (Proposed). After the press the
finger moving presses nothing more until it is lifted and put down again.

It grows and shrinks over `control.overlay_pop_ms` (150); its targets are live only while it
is whole. The panel shows the brake, the start and the lift, the three presets, the lock,
and BEAT with its fractions, which take no touch.

### The TEMPO slider and TEMPO RESET

Core's `tempo.ppm`, given the deck's slider's calibration (`control.sliders`) and
`deck_controls.tempo_line`: within `control.tempo_hold` (96) readings of the slider's centre
the tempo is exactly 0; either side a line to `control.tempo_range_ppm` (100,000) at the
stop, held there past it. Towards the top is slower. Each slider has its own bottom, centre
and top (`control.sliders`). The deck is sent `slider` when the reading asks
another tempo, or as a level.

TEMPO RESET pressed puts `tempo_reset` on the deck's ring, after SHIFT's own events in the
order they happened: the deck goes by SHIFT as it holds it. What the deck does with the slider and the reset is [deck.md](deck.md), "The tempo".

### What is kept in `deck.conf`

Each deck's brake, start and lift times and its lock, and for the machine the jogs' display
mode, the mixer's settings and QUANTIZE. The
controls publish what they hold, and QUANTIZE as the left deck's report says it
(`step.preferences`), at the start and after each change a hand makes, and again when that
report's QUANTIZE moves after a hand's change. The QUANTIZE key's press is published when
the deck has turned its own over, or `quantize_ticks` (2) of the thread's ticks after the
press where its report has not moved. The disk
thread writes it `preferences.write_after_ms` (5,000) after the last change, and at the stop.
A drive's file is applied only while no hand has changed anything since the start
(`State.changed` is 0): each time and the lock taken, the knob to catch up, and the display
mode and the mixer's settings with them, and each deck sent QUANTIZE as `quantize_kept`.
The tempo and its lock are not kept.

## CUE and the loop keys: the controls' half

What the deck and the engine do with each is [engine.md](engine.md) and
[deck.md](deck.md), "Cues and loops".

| Key | Read by | What the controls do |
|---|---|---|
| CUE | the deck: byte 5 of the jog's reply, an edge given by `jog/reply.zig`'s `Keys` | nothing. Its gating is the platter's machine; the only control state the deck needs with it is SHIFT, which it holds from its `shift` events |
| LOOP IN, LOOP OUT, RELOOP/EXIT | the controls: the power controller's reply, LOOP IN byte 8 bit 0, LOOP OUT byte 8 bit 1, RELOOP byte 9 bit 0, the right deck's each the left's byte plus 12 (`links/control_map.zig`; candidates, read from the stock host's reading of the reply, not yet seen on the unit) | each press its event on that deck's ring: `loop_in`, `loop_out`, `reloop`, with nothing carried. The deck takes the press at the turn it reads it. LOOP IN and LOOP OUT going down and coming up also send `adjust` (IN's while LOOP IN is down, else OUT's), after the press's own event, and a found-down key sends it alone: on a looping deck the jog moves that end |
| 4 BEAT, CALL, MEMORY, DELETE, the pads and their mode keys, QUANTIZE | the controls: the same reply's bytes 6 to 8, and the mixer's for QUANTIZE | "The pads and the rest of the cue and loop keys" |

Rules:

- A press is a change to down. A key found down at a link's first reply, or the first after lost replies, is a level, not a press: no press's event is sent. Let go sends none either, but for LOOP IN, LOOP OUT and 4 BEAT, which their deck holds: each sends its let-go (`loop_in_up`, `loop_out_up`, `four_beat_up`). One of the three found up is sent as its let-go too, at a link's first reply and after lost replies: the controls keep nothing of these keys, and a deck that holds no such key passes the let-go over.
- Every press is sent. A loop key on an empty deck, OUT with no IN, RELOOP/EXIT with no loop: refused and counted by the deck, which alone knows its state.
- SHIFT with LOOP IN (back to the loop's start) is the deck's to read, from SHIFT as it holds it: the same `loop_in` is sent.
- LOOP IN held its time is a loop of four beats from the start it set: the deck's own hold, timed by the deck from the press it was sent ([deck.md](deck.md), "What a deck is sent, and what it reads"). The controls send the key down and up and time nothing.
- IN ADJUST and OUT ADJUST (IN or OUT held while the jog turns) are the deck's, from the keys it holds ([deck.md](deck.md#cues-and-loops)); the controls send each key down and up.
- The keys' lights (CUE, IN, OUT, RELOOP) follow the deck's report (a cue set, a loop held, a loop set and not held), not the presses: the links line's.
- Stored points are core's `model.points`; the controls hold none.

## The pads and the rest of the cue and loop keys

What a deck does with each event is zlktr-core's `docs/spec/deck.md` (steps 39 to 43),
felt, for physical verification; this is the controls' half: the bytes
(`links/control_map.zig`), the pad modes and what is sent (`control/step.zig`). The bits are
candidates, each pressed twice on each deck at the charting sitting of 2026-11-23 in the stock
host's order ([links.md](links.md), "The power controller"), the right deck's each the left's
byte plus 12; the pads' and the mode
keys' lights are [links.md](links.md)'s.

| Control | Where | The controls do |
|---|---|---|
| HOT CUE, BEAT LOOP, SLIP LOOP, BEAT JUMP (the pad mode keys) | byte 6, bits 0 to 3 | a press chooses the deck's pad mode, a state of the step (`State.keys[deck].mode`), one a deck, HOT CUE at a start. Nothing is sent the deck. The thread says each deck's mode, its SLIP, and QUANTIZE, in `Controls.Said` (`pads`, `slip`, `quantize`), which the screen's band shows ("Open"); SLIP and QUANTIZE are as the decks' reports say |
| SLIP | byte 9, bit 1 | a press sends that deck `slip`: the deck turns its own SLIP over, one a deck, off at every start and kept nowhere. The controls hold no SLIP: the thread reads each deck's from its report at its tick (`Controls.seeLevels`, `Report.slip_on`), for `Said.slip` and each frame of the deck's jog's display ([jog-display.md](jog-display.md)). What a deck does while it is on is core's `docs/spec/deck.md`, "Slip": a hand on the platter, a loop or a held hot cue's pad has the deck elsewhere while its motor's place goes on, and the deck is back there when they end |
| The pads, 1 to 8 | byte 7, bits 0 to 7 | by the deck's pad mode, below |
| 4 BEAT | byte 8, bit 2 | going down sends `four_beat`, coming up `four_beat_up`. Held `deck.loop_hold_ms` (700) from a press on a deck that was not looping, the deck doubles the loop itself, once: eight beats; a deck that left that loop meanwhile doubles nothing, though it plays another |
| LOOP IN held | byte 8, bit 0 | `loop_in` going down, `loop_in_up` coming up: held `deck.loop_hold_ms`, the deck makes its loop of four beats itself, once |
| CUE/LOOP CALL, next and previous | byte 8, bits 4 and 5 | a press sends `loop_call`, next or previous |
| CUE/LOOP MEMORY | byte 8, bit 6 | a press sends `loop_store` |
| CUE/LOOP DELETE | byte 8, bit 7 | a press sends `loop_delete` |
| QUANTIZE | the mixer's reply, byte 17 bit 7 (validated) | a press sends each deck `quantize`: each turns its own QUANTIZE over. A hand's change, as the lock's is. The controls hold no QUANTIZE: the thread reads the left deck's from its report at its tick (`Report.quantize`), for `Said.quantize` and for what is kept in `deck.conf` by the row `quantize` of core's settings table, on until the key says otherwise. A deck begins with the settings' default; each is sent `quantize_kept` when a drive's settings are applied, and with its levels after events were dropped, as the left deck's report then says it: a deck that lost a `quantize` agrees with the left again from there |

| Pad mode | A pad pressed | A pad let go |
|---|---|---|
| HOT CUE | `hot_cue`: the pad's number from 0 (the pad printed 1 is 0), and SHIFT as it stands | `hot_cue_up`: the pad's number |
| BEAT LOOP | `beat_loop`: pads 1 to 8 are 1/4, 1/2, 1, 2, 4, 8, 16 and 32 beats, sent as the power of two (-2 to 5) | nothing |
| SLIP LOOP | `slip_loop`: the BEAT LOOP pads' beats, sent the same way. The deck loops that long while the pad is down, whatever SLIP is, and its motor's place goes on | `slip_loop_up`: the same power; the deck is where its motor has gone on to |
| BEAT JUMP | `beat_jump`: pads 1 to 8 are 1 back, 1 on, 2 back, 2 on, 4 back, 4 on, 8 back, 8 on, sent as the power of two (0 to 3) and the way | nothing |

Rules, beside those of the loop keys:

- A pad found down at a link's first reply, or the first after lost replies, is a level:
  nothing is sent, and its let-go sends `hot_cue_up` or `slip_loop_up` only if its press was
  sent as a hot cue or a slip loop (`Keys.hot`, `Keys.slip`, a bit a pad). A pad whose press
  was sent and that is found up after lost replies is let go then.
- A mode changed while a pad is down lets that pad go first: its `hot_cue_up` or its
  `slip_loop_up` is sent, in the pads' order, and its own let-go then sends nothing. The key
  of the mode the deck is in changes no mode and lets no pad go.
- SLIP is the deck's own level, turned over by its event. It is not kept on a drive, and a
  load leaves it as it is.
- A hold is the deck's: the controls send a key down and up and keep no time for it. The
  deck knows at the press whether it loops, so 4 BEAT's hold waits only on a deck that was
  not looping, and it is made only of the loop the deck still plays (core's
  `docs/spec/deck.md`, "Beat loops").
- A command stays within 16 bytes (`engine/command.zig`); a pad's event carries a number, and
  a jump's a flag with it.
- One reply can press several pads: each pad is a row of the map and a change of its own,
  told in the pads' order after the deck's pad mode key, and each is sent. Eight pads pressed
  in one reply are eight events on that deck's ring, which holds 64 and is emptied 16 a turn;
  what the ring has no room for is dropped as any event is. `Effects.max`, the
  most one input leaves to be done, is 8: a pad mode key pressed with every pad of its deck
  down as a hot cue.
- In standby each of these keys, pressed, wakes the machine and does nothing else.
- The step's rules for these keys take the map's controls as they stand; they move to core
  with the step's vocabulary ("Open"), after the deck's model, and the hold with them: core's
  `control.hold` is a key's cool-down and has no hold's time.

Checked by pure tests beside the code (`control/step.zig`: each mode's pads, a level, a
let-go, a mode changed with pads down, each hold made once and not when let go early or
begun on a looping deck, QUANTIZE, SLIP, the right deck; `links/control_map.zig`: each row;
`disk/preferences.zig`: QUANTIZE's line), and on the emulator at the links' far end, which
sets any bit of a reply (`tests/machine/far/controls_test.zig`): a pad in each mode, SLIP, 4 BEAT
and LOOP IN pressed and held, LOOP OUT, RELOOP/EXIT, CALL, MEMORY and DELETE and QUANTIZE,
read from each deck's ring. No deck's
thread runs in those cases: for SLIP and QUANTIZE the test publishes the deck's report, and
the screen's `Said`, the jog's frames and what is published for `deck.conf` follow it. What the emulator cannot say: that a pad's bit is the pad's. A
sitting at the unit pressing each closes that, with the loop keys' ("Open").

## The play meter (Proposed)

Not built. A deck that plays a file
it reads over 9P has the play counted on the device that holds the file, and a load counts
once heard 30 s in total (core's `model.library.Play.counts`, `constants.play.counted_heard_ms`).
The disk thread's half (`played` on its ring, and what it reports to the peer) is
[net.md](net.md)'s; this is the half that decides when.

`control/meter.zig`, pure, fed by the step: for each deck, the milliseconds heard of its
current load and whether that load is counted.

| Rule | |
|---|---|
| Which load | the one the step last sent the deck, by its request number (`State.holds`) and the `arena.Loaded` it carried, which the step keeps beside it. A tick counts only while the deck's report names that load (`Report.of`); a report still on the old load after a new `load` counts nothing. A new load starts at 0 |
| What a tick adds | the time since the last tick (the `decks` input's `since_start_ms`) while the deck's phase is `running`, its step is not 0, and its channel is on air (below). One tick adds at most 4 × `control.tick_ms`, so a thread that stalled credits nothing it did not see. A held platter moved back and forth moves the step, so it counts |
| When it is counted | the first tick at which `Play.counts` says the heard time counts: `played { deck, request }` goes on the disk thread's ring, once |
| Not lost, not twice | the disk thread makes a new play for every `played` it takes for a held load, with no check for one taken before, and drops a `played` for a load its lane no longer holds. So the load is marked counted only when the ring takes the request: one the ring has no room for is tried again at each tick, while the load is still the deck's, and never again once taken. (The ring holds 8 requests and is emptied at each of the disk thread's turns; a refusal is rare) |
| Unloaded or replaced before it counts | nothing is sent; the next load starts at 0 |
| On air | `Control.on_air`, a deck each, from the mixer's reply: byte 24 for CH1, the left deck (validated), and byte 25 for CH2, the right (a candidate; its held-out reading is in [links.md](links.md)'s sitting steps). The byte is the mixer's own judgment that the channel is on air, by its firmware's rule (xz-linux `xz/docs/mculink/spec/mixer.md`, "A channel's on-air flag"): its trim above 2 of 255, the master level above 22, its fader at 6 or more of 1,023 (5 with the fader curve's third value), not all three EQ knobs down with the ISOLATOR curve, and its crossfader side passing, that term standing 250 ms; made only while the mixer's tasks run. A fader alone moved off its stop agrees with it. The two rows are charted and bound to nothing; they are bound in the meter's change, their only caller |
| Which channel is which deck | CH1 is the left deck and CH2 the right only while each channel's input selector is on its deck, the stock routing. This program neither reads nor sets the selector, and no byte of it is charted: a deck routed to the other channel is counted against the wrong channel's on-air flag |

Needs, before it is built: the `played` request on `main` (the network line's branch
`net-played`); the on-air rows bound (above); and, for the on-air and the scratch's part only, a decision on what counts as
heard: the channel on air by the mixer's rule (which takes in the fader, the trim, the master level, the isolator's kill and the crossfader), and whether a scratch counts. The meter has no XDJ-XZ
byte in it: if the desktop wants the same meter, it moves to core with the board's "Controls:
what a control means".

## Standby and wake

Standby is the power controller's own: the main supply off, every light, display, the
mixer and the sound without power, and only the controller awake on its standby rails. The
program does not imitate it. It asks the supervisor for the machine's power-off, and the
kernel's power-off with the power switch on is what leaves the controller in standby
([supervisor](../../supervisor/spec/README.md), "How a run ends"; the kernel's project,
`xz/docs/mculink/spec/power-controller.md`).

| | What | Where |
|---|---|---|
| The keys | SHIFT of either deck held, and the standby key pressed. The standby key is the one labelled REC: the power controller's reply byte 24 bit 0 (debounced 20 ms by its firmware); a press is its 0 to 1 edge, never a level. SHIFT is each deck's reply bit (11 and 23, bit 0), a level. The standby key alone does nothing | `links/control_map.zig` `.standby`, `.shift`; `threads/Controls.zig` `takenByMachine` |
| Refused | while a deck plays: `standby refused: a deck is playing` | `machine/root.zig` `toStandby` |
| Without the supervisor as parent | a program delivered by `xs deck` runs beside the supervisor, not under it, and has nobody to ask: `standby: no supervisor to ask for the power-off; nothing is done`. A delivered program cannot enter standby; the unit does when the program is the system volume's, started by the supervisor | `Controls.zig` `askPowerOff` |
| What the person sees | nothing, in both cases above: no light and no screen line says the keys were read and standby was not entered. The lines go to the log only. A sign on the screen is not built ([board](../../../board.md), Machine) | |
| Asked | once: the supervisor is sent the signal of a power-off (SIGUSR2, `os.power.askPowerOff`), where the program is its child. The machine's state does not change by it: the program runs on until the supervisor's stop, which is the stop of any end ([machine.md](machine.md), "The stop"): the decks fade, the settings go to the stick, the screen and the jogs' displays go dark, the drives are let go | `machine/root.zig` `Effect.power_off`; `threads/Controls.zig` `askPowerOff`; `app/lifecycle.zig` |
| In standby | nothing of the program runs: the SoC has no supply. The power controller lights the standby light itself | |
| Woken | by the standby key alone, which the power controller watches (it reads no SHIFT in standby), or by the power switch off and on. The machine starts from cold: the loader, the kernel, the supervisor, the program's start ([machine.md](machine.md), "The start"). The sound is back when the controller opens its mute, by its own rule no sooner than 12.44 s after it released the resets | the power controller's firmware |

Lines, after `machine: `: `standby: the supervisor asked for the power-off, which ends in
the power controller's standby`, `standby refused: a deck is playing`.

Seen on the unit (2026-12-20, a power-off asked with the switch on): the kernel's log has
both jogs and the mixer prepared for standby and the last frame going; the unit then answers
nothing on the network; the standby key pressed alone starts it from cold, the driver saying
`a cold start, the mute closed`. And with this program: SHIFT held and the standby key
pressed gave the program's line, the supervisor's stop, the same power-off and standby, and
the same cold start on the key.

On the emulator, the `restart` area's third start runs the whole of it with the program
itself (`zbuild/emulator.zig`, "the standby"): the keys at the far end, the lines above, the
power controller taking the supply with its switch on, and the key alone starting the
machine again. The keys alone, without the power-off, are `tests/machine/far/controls_test.zig`'s.

What is not built: an idle time (the mixer's reply byte 0 bit 3, its "idle" permission, is
what the stock software read for it).

## How it is checked

Pure tests are beside their code and run in the `deck` binary (`zig build test`); every
reply is made in the test with the field under test named. The catalog is `zbuild/tests.zig`.

| Tests | Binary | Check |
|---|---|---|
| `src/deck/jog/reply.zig` | `deck` | each field from a reply with that field alone set; the sample; the keys levels at the first reply, CUE's edges, CUE let go at a loss |
| core's `src/jog/tracker.zig` | core's `core-test` | the speed of a period both ways; no period; ten turns through the wrap; the first reply (in a jog described by the test); the touch's edges; due and the fall; sparse steady replies; the wait held to 10 ms; replies with the count standing; a gap in which the platter came to rest; a gap in the numbers; the link not answering; a turn-round; a time between two replies; past the newest |
| core's `src/jog/platter.zig` | core's `core-test` | the follow point and the band; the correction; a count's frames; the nudge's bend; a load and CUE; every transition compiled |
| core's `src/deck/model.zig` | core's `core-test` | every transition through `next` and a block's step and what the block leaves: a steady drag, ten held turns, a resting hand, let-gos on a playing and a stopped deck, a platter stopped dead, a hold by motion, the provisional let-go, a flick past 8, a nudge, a scrub, a load in a spin, the coast, a press and a braking hand in a spin, a drift under the hand's speed not caught, a slow move, a creep, a hand found down when the link answers again |
| `src/deck/engine/deck.zig` | `deck` | what is heard of them, the block read from the arena: a resting hand silent, a platter stopped dead silent from the first block that knows of it, PLAY under a held record not heard |
| `src/deck/control/step.zig`, `deck_controls.zig` | `deck` | the slider; SHIFT's and JOG MODE's cool-down; TEMPO RESET; the knob's catch-up and dead band through the step; the presets; the lock; the overlay; LOAD; the outputs; a drive's settings; the loop keys, the pads in each mode, the holds, QUANTIZE and SLIP: the exact event each input sends. The catch-up, the stops, `Hold`, the slider's line, the presets and the lock on their own are core's tests, beside `src/control/` there |
| `tests/system/deck/controls_test.zig` | `deck-system` | the controls thread fed inputs: the events a full ring refused (the slider, a key, SHIFT) dropped and counted, with every one after them until the ring has room for `released` and the levels as they stand, sent once, SHIFT let go with no room for its event among them, the settings published at a hand's change, a drive's file applied once |
| `tests/machine/far/jog_test.zig` | `far-jog-machine`, area `far` | a deck's thread reading its jog at the far end: a held platter through the wrap, let-gos on a stopped deck, a platter stopped dead, the link dropped and back, PLAY, CUE (sounding from the cue point while held, the cue point set on a stopped deck, a playing deck taken back to it, the link lost while it is down), the display written to the same node meanwhile |
| `tests/machine/far/controls_test.zig` | `far-machine`, area `far` | the controls thread on its links: the slider, the outputs, LOAD, each jog's display, its track's tempo and its deck's hot cues, a jog's device removed and added, the knob and the overlay's lock, JOG MODE held while the knob sets the lift, TEMPO RESET pressed after SHIFT down, a pad in each mode, SLIP and the SLIP LOOP pads, 4 BEAT and LOOP IN pressed and held, LOOP OUT, RELOOP/EXIT, CALL, MEMORY and DELETE, QUANTIZE |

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

Replaying its own trace, from its start or begun part way, it matches block for block. Not yet
done: a trace the program wrote replayed block for block, the proof that the trace holds
every input; the next capture at the unit gives one. Only then is a change tried against it.
The platter's thresholds are one value given at run time (`platter.Limits`), so the replay
tries any of them against the recording with no rebuild: `run.sh TRACE hold_band=0` replays
the first sitting's left turn with no band, its worst stray 6.7 counts where the band of 24
gives 23.5. The tracker's numbers are a compile-time parameter, tried by a rebuild.

## Open

Unbuilt, or a stand-in:

- The controls hold state that is a deck's and send it as a level a turn: the
  [deck state audit](../state-audit.md) lists it and the order of its remedy.
- The outputs' settle and what the outputs call does are the machine's ([machine.md](machine.md)).
- A deck's pad mode, its SLIP and QUANTIZE are shown on the screen's band alone ([screen.md](screen.md), "The ground, the side columns and the bands"), SLIP also in the jog's frame: the pads', the mode keys', SLIP's, 4 BEAT's, CALL's, MEMORY's and DELETE's lights and QUANTIZE's are not driven ([links.md](links.md), "Proposed: the pads' and the keys' lights").
- SLIP is off at every start, stays on across a load, and is kept nowhere: first choices, for physical verification with what a deck does in slip (core's `docs/spec/deck.md`, "Slip" and its Open). REVERSE is read by no row: reverse is not built.
- `deck.loop_hold_ms` (700) is a first value, never tried at the unit.
- CDJ mode does not exist.
- Check BEAT and beat fraction controls with and without a tagged grid.
- A preset chosen uncatches the knob, so a turn changes nothing until the knob reaches the preset's value. Asked for instead: a turn updates the time. Pickup behavior remains open.

To refactor, and what moves to `zlktr-core` (no XDJ-XZ byte in it; the board's "What moves
to core", "Controls: what a control means"):

| File | Refactor | To core |
|---|---|---|
| `control/step.zig` (1,703 lines) | one function over five concerns: a deck's controls (SHIFT, JOG MODE, the knob, the slider, TEMPO RESET, the loop keys, the pads and their holds, QUANTIZE), loads (LOAD and the lanes), the menu, browser and pairing (the touch screen's routing and the browse encoder), the outputs, a drive's settings. Split into a sub-step for each, each with its own part of `State` and its own tests, under the one `step` that stays the only writer. `Input.control` is `control_map.Change`, whose `Control` is the XDJ-XZ's map: the step should take a controller's vocabulary (a deck's slider, its SHIFT, its knob, its loop keys) that the map produces, so the map is the only file that knows bytes | the deck's controls' rules, once they take that vocabulary: what a slider, a SHIFT, a knob mean to a deck is another controller's too. The touch routing stays: it is this panel's geometry (core's `src/scene/targets.zig`) |
| `control/settings.zig` | done: deleted. `deck.conf`'s value takes core's `vinyl.Kept`, read and written through the settings table (`Kept.of`, `into`) | done: core's `catchup` and `vinyl` (core `c2e8783`), the knob's range, top and band given as `deck_controls.knob_line`. The overlay's times stay with the screen, beside the deck's `Vinyl` in `deck_controls.Deck` |
| `control/deck_controls.zig` | done: `Hold` gone from it; `Deck` publishes nothing: each change of it a deck acts on is sent as an event | done for `Hold`: core's `hold`, its cool-down a parameter. `Deck` goes with the board's "A deck's model" decision |
| `control/tempo.zig` | done: deleted; the step calls core's `tempo.ppm` with the deck's calibration | done: core's `tempo`; the calibration stays in `config.zig` as the XDJ-XZ's |
| `threads/Controls.zig` (662 lines) | two jobs: the controls (links, the touch screen, the step, its effects) and the jogs' displays (`JogDisplay`, `viewJogs`, `takeArt`, `writeJog`, about 200 lines). The displays could be a module of their own the thread calls, as the links line's. | none: it is the thread, the links' nodes, `io_uring` and `os` |

Never measured on the unit:

- The jog has not been tried on the unit since the tracker and the state machine were built. The only real jog data is two slow quarter turns and three touches. Replayed through the tracker: the speed from the period and the direction byte are right, and a steady slow turn tracks within 3 to 7 counts and ends on the platter's count. No real data exists for a scratch, a fast move, a spin or a coast.
- `deck.jog.counts_a_turn` (6,480) is the stock application's constant, never checked over whole turns; the two quarter turns read 1,720 to 1,753 counts each.
- First guesses, all under `deck.jog`: `look_back_ms` (2), `release_ms` (25), `hand_speed_ppm` (250,000), `grab_drop_ppm` and `grab_window_ms` (25% in 20 ms), `rest_after_ms` (10), `cadence_most_ms` (10).
- `deck.jog.hold_band` (24) is untuned. Under a resting touch the first 24 counts of a slow move are silent, then caught up at the correction's floor: on real data about 330 ms of hand movement.
- `control.knob_dead_band` (8) and the lift's default (100, core's settings table) are unmeasured. Which stop of the knob reads 0 is not recorded.
- Which way a TEMPO slider is faster on the stock unit is unconfirmed; the top is taken as slower. The sliders' readings (`control.sliders`) are one unit's.
- The presets' values (core's `vinyl.presets`) are untuned.

Defects: none known.
