# controls: the jog wheel, the platter's state and the controls

A deck's jog wheel, the tracker that models it, the state machine that says what the platter
is doing and gates every input of the deck, and the controls thread's own state (SHIFT, the
brake, start and lift settings, the knob, the overlay). The deck's half (its state, its
tempo, its step, its report) is [deck.md](deck.md).

There is one jog mode, VINYL. JOG MODE is only the button held for the knob to set the lift.

## Where it is

| File | Holds |
|---|---|
| `src/deck/jog/reply.zig` | the jog reply's byte table: `read` |
| `src/deck/jog/tracker.zig` | `Tracker`: `feed`, `lost`, `at`, `readAt`, `rested`, `pastNewest`; `speedOf`, `still` |
| `src/deck/engine/platter.zig` | the platter's state machine: `State`, `touched`, `turned`, `unshifted`, `loaded`, `tick`; the hold's `follow` and `correction`; `nudgePpm` |
| `src/deck/engine/deck.zig` | `next` and `render`, which call the machine ([deck.md](deck.md)) |
| `src/deck/engine/command.zig` | `Command`, its `Ring`, and `Surface` |
| `src/deck/threads/deck.zig` | the deck's thread: its jog's node read (`Jog`), the surface and the ring taken each turn |
| `src/deck/control/step.zig` | `step`, the one writer of the controls' state: `State`, `Input`, `Effect` |
| `src/deck/control/surface.zig` | one deck's controls: `Hold` (SHIFT, JOG MODE), `Deck`, what is published |
| `src/deck/control/settings.zig` | `Settings`: brake, start, lift, the lock, the knob's catch-up, the presets, `knobMs` |
| `src/deck/control/tempo.zig` | a TEMPO slider's reading as the tempo it asks |
| `src/deck/control/jog_view.zig` | what a jog's display shows of a deck, from its report |
| `src/deck/threads/Controls.zig` | the controls thread: feeds `step`, carries out its effects, writes the jogs' displays |
| `src/deck/links/Link.zig`, `Reader.zig`, `record.zig` | a link's node opened by its use; its records |
| `src/deck/links/control_map.zig` | the power controller's and the mixer's bytes as controls; no row for a jog |
| `src/deck/scene/targets.zig`, `scene/overlay.zig` | the overlay's boxes and its `Times`; how it is drawn |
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
| the controls | the deck | levels: SHIFT held, `brake_ms`, `start_ms`, `lift_ms`, the slider's asked tempo | one `rt.Published(Surface)` a deck (`threads/deck.zig`, `Shared.surface`), read once a turn, one attempt. The latest is the truth: nothing is sent again |
| the controls | the deck | events: `load`, `unload`, `tempo_reset` (with whether SHIFT was down) | the deck's ring (`Shared.commands`, `deck.command_ring`, 64). The controls thread is its one producer. One that finds the ring full is kept (`config.control.owed_events`, 16 a deck) and sent again before any after it, at the next event or tick, in order; one past those is dropped and counted (`events_dropped`, said at the beat) |
| the deck | every thread | its report | `Shared.report`, published once a turn |
| the controls | the screen | each deck's `Settings`, which value the knob sets, the menu, the browser, the jog display's mode, counts | `Controls.Shared.said`, published after each wake |
| the controls | the disk thread | what is kept in `deck.conf` | `Controls.Shared.preferences`, published at the start and after each change a hand makes, with the disk thread's wake |
| the disk thread | the controls | each lane's state, a drive's settings, the file list | published values, read on the controls' tick (`control.tick_ms`, 10) |
| the controls | the jog's link | the display's frames | a write-only open of the node; up to `control.jog_frames_a_tick` (4) a tick, each when the node is writable |

### The node's two opens

The kernel's link driver allows a node one reader and counts no writer. The deck's thread
opens its jog's node read-only (`threads/deck.zig`, `Jog.open`: `os.sys.open` and a
`links.Reader`); the controls thread opens the same node write-only (`Link.Use.write`) for
the display. The controls thread opens the power controller's, the panel's and the mixer's
links read-write. A node that is not there, or goes, is tried again: the jog's by its deck
every `deck.jog.reopen_ms` (1,000), the others by the controls on its tick.

## The jog's reply

24 bytes, in the order the kernel's link driver hands them over (`jog/reply.zig`). The
evidence for each byte is in
`../xz-vault/vendor/pioneer-dj/xdj-xz/extracted/v1.26-review-20261124/jog-rx-analysis-20261125.md`:
how the stock application reads the reply.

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
| The touch is a pressure switch: at every touch recorded it closed 15 to 135 ms after the hand began to move the platter, and the count went on moving 5 to 272 ms after it opened | Motion a hand alone can make is a hold before the touch ([Motion before the touch](#motion-before-the-touch)); a let-go's coast is not a turn ([A let-go's coast](#a-let-gos-coast)) |
| Under a hand resting on the top the count crept 20 to 45 counts back and forth in a second | The hold's band ([Still, and the band](#still-and-the-band)) |

## The jog tracker

One a deck, on the deck's thread, held beside the deck's state, pure (`jog/tracker.zig`). It
is fed each reply with its time and number (`feed`), told when the link stops answering
(`lost`), and answers where the platter is and how fast it turns at any time (`at`).

### What it keeps

| Field | Is |
|---|---|
| `answering` | the link has answered since it was opened, or since it last did not |
| `count`, `raw` | the platter's place unwrapped to 64 bits: the first reply's count plus every movement since, each the nearer way round 16 bits; and the latest count as it came |
| `period`, `speed` | the latest reply's period, and its speed: `K / period` signed by byte 6 when believed, else 0 |
| `believed`, `way` | whether the period is believed, and the way the count last moved |
| `moved_ns`, `cadence_ns`, `reply_ns` | when the count last moved; how long before that reply the one before it came; when the latest reply came |
| `stopped_ns` | the reply that showed the platter stopped: no period and the count where it was. Null once the count moves |
| `touch`, `touch_ns`, `play`, `cue` | the switch and the keys as the latest reply had them, and when the touch last changed |
| `seq` | the number the next reply should carry |
| `recent` | the last `deck.jog.recent` (8) replies: each its time, count, speed as decayed at its own time, period, and when its next count was due |

`feed` returns the reply's edges: the touch gone on or off, PLAY pressed, CUE pressed, a gap
in the numbers, and the counts moved, signed.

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
| The first reply after an open, or after not answering | the count taken as it is, with no movement and no speed; PLAY and CUE are levels, not presses; a touch found down is given as the touch going on |

## The platter's state machine

One a deck, on the deck's thread, pure (`engine/platter.zig`). `deck.next` calls it with each
edge of the jog's reply, each SHIFT change and each load; `deck.render` calls `tick` once a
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
| Spin | a load or an unload | Held if touched, anchored at the first frame; else Free, coasting | |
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
| `load`, `unload` | the track taken or dropped, stopped at its first frame | as Free | the hold goes on at the first frame | the spin ends: Held if touched, else Free | the scrub goes on |
| `tempo_reset`, the slider, the surface's times | the same in every state ([deck.md](deck.md)) | | | | |
| JOG MODE | nothing to the deck in any state | | | | |

A key found down is a level and not a press: PLAY and CUE at a jog's first reply after an
open or after not answering; LOAD and TEMPO RESET at the first reply of the mixer's or the
power controller's link, and at the first after lost replies. A touch found down at a jog's
first reply holds the platter at once.

## The controls thread's state

`control/step.zig`: one pure function, `step(state, input)`, the one writer of `State`, which
returns effects the thread carries out. Its inputs are a control's change (from
`links/control_map.zig`, each with its time and whether it is a level), a lane's state, the
decks' readiness on the tick, a touch on the screen, a drive's settings, the file list and
the pairing dialog. Its effects are an event on a deck's ring, a deck's surface published, a
request to the disk or the network thread, and the outputs up or down.

The thread (`threads/Controls.zig`) waits in one ring: each link it reads, each jog's node
writable, the touch screen's device, its tick (`control.tick_ms`, 10) and its wake. It takes
up to `control.records_a_wake` (16) records from a link at a wake, looks for the touch
screen's device every `control.touch_seek_ms` (1,000) while it is not open, and at a stop
waits `control.stop_within_ms` (500) for the decks before the outputs go down without them.

| In `State` | Is | Rule |
|---|---|---|
| `surface[deck]` | SHIFT, JOG MODE, the settings, the slider | below |
| `request`, `asked`, `holds` | each deck's load as asked of the disk thread and as sent to the deck, by number | LOAD pressed asks the disk thread for a load under the next number. A lane `ready` with the number last asked sends `load` once. A lane `empty` or `loading` after a load was sent sends `unload` once. A lane `gone` or `refused` sends nothing |
| (the outputs) | not the step's | the machine's owner asks them, in its order ([machine.md](machine.md), "What is built") |
| `changed` | the changes a hand has made to what is kept on a drive | below |
| `jog_display` | what the jogs' displays show | a setting of the menu's, kept on a drive |
| `menu`, `browser`, `listing`, `pairing`, `browse_count` | the settings menu, the file browser and the pairing dialog | MENU, BROWSE, the browse encoder and the touch screen |

### SHIFT and JOG MODE

Each is a `Hold`: `up`, `down`, or `cooling` until a time. Let go after being down, it cools
for `control.shift_cool_down_ms` (500), then is up. The cool-down is the knob's alone: the
deck is published only whether SHIFT is down, and `tempo_reset` carries only whether SHIFT is
down. The deck is given nothing of JOG MODE.

### The brake, start and lift settings, and the knob

`Settings`, a deck each: `brake_ms`, `start_ms`, `lift_ms` (each 0 to `control.vinyl_most_ms`,
5,000), `locked`, the overlay's times, and the knob's `reading`,
`knob_ms`, `caught` and `sets`. Each time is a rate: the time to change the speed by one.
The lift is `control.lift_default_ms` (100) until it is set.

| Held | VINYL SPEED ADJUST sets |
|---|---|
| nothing | the brake |
| SHIFT, or its cool-down | the start |
| JOG MODE, or its cool-down; over SHIFT | the lift ramp |

| Rule | |
|---|---|
| A reading as a time | `knobMs`, by what the knob sets: within `control.knob_dead_band` (8) of 0 it is 0; within it of `control.vinyl_top` (1,023), or above, it is 5,000. Between, a line for the brake and the start, and its square for the lift: a lift is set in tens to hundreds of milliseconds, where the line moves about 45 ms a step past the dead band and the square about 13 at the default 100 ms; a second of lift is under half the knob's travel (Proposed: for the owner's hand at the unit). The square keeps the whole 0 to 5,000, so every lift a drive holds is reached. A value held at either end is caught at its stop. When what the knob sets changes, its place is read again on the new value's line |
| The dead band | a change within `control.knob_dead_band` of the last change's reading is nothing: no value moves and the overlay is not kept up. A level (a link's first reply, or the first after lost replies) within the band is nothing as well; past it, it is taken and shows nothing. The first reading of all is taken whatever it is |
| Catch-up | the knob is absolute. It sets nothing until its reading reaches or passes the value it sets, then follows it. Never read before, it catches only on the value |
| What uncatches it | the program's start; what it sets changing (SHIFT or JOG MODE held, or a cool-down's end); a preset; an unlock; a drive's settings. After each it is caught only if it stands on the value |
| Not caught | the screen shows the knob's own place, blinking (`scene/overlay.zig`; `screen.blink_frames`, 15 refreshes on and 15 off) |
| A preset | sets brake and start together, not the lift; refused while locked. `control.brake_presets`: IMMEDIATE 0 and 0, TURNTABLE 700 and 700, POWER OFF / SLOW ON 4,000 and 2,000 |
| Locked | the knob sets nothing and publishes nothing; a turn still shows the overlay. Of the overlay only the lock takes a touch |
| A hand's change | a turn that set a value, a preset, the lock toggled, the jog display's mode touched: `State.changed` is counted, and the deck's surface is published when a time moved |

### The overlay

One a deck, `Settings.overlay` (`scene/targets.zig`, `Times`: when it began to show, when it
was last adjusted).

| Event | Does |
|---|---|
| The knob turned past its dead band, locked or not | shows the overlay, or keeps it up |
| A touch on the deck's block on its flank (`targets.opener`), at any time | the same |
| A touch on the panel while it is whole | keeps it up; put down on a target, that target's action: a preset, or the lock |
| `control.overlay_hide_ms` (1,500) after the last adjustment | it hides |

It grows and shrinks over `control.overlay_pop_ms` (150); its targets are live only while it
is whole. The panel shows the brake, the start and the lift, the three presets, the lock,
and BEAT with its fractions, which take no touch.

### The TEMPO slider and TEMPO RESET

`tempo.of(deck, reading)`: within `control.tempo_hold` (96) readings of the slider's centre
the tempo is exactly 0; either side a line to `control.tempo_range_ppm` (100,000) at the
stop, held there past it. Towards the top is slower. Each slider has its own bottom, centre
and top (`control.sliders`). The surface's `slider` is published when the reading asks
another tempo, or as a level, each time with its count of readings one more.

TEMPO RESET pressed puts `tempo_reset` on the deck's ring with whether SHIFT is down, not
cooling. What the deck does with the slider and the reset is [deck.md](deck.md), "The tempo".

### What is kept in `deck.conf`

Each deck's brake, start and lift times and its lock, and the jogs' display mode. The
controls publish what they hold at the start and after each change a hand makes; the disk
thread writes it `preferences.write_after_ms` (5,000) after the last change, and at the stop.
A drive's file is applied only while no hand has changed anything since the start
(`State.changed` is 0): each time and the lock taken, the knob to catch up. The tempo and its
lock are not kept.

## CUE and the loop keys: the controls' half (Proposed)

Not built. Agreed with the cues and loops line, whose half (what the deck and the engine do
with each) is [engine.md](engine.md), "Proposed: cues and loops".

| Key | Read by | What the controls do |
|---|---|---|
| CUE | the deck: byte 5 of the jog's reply, an edge given by `jog/tracker.zig` | nothing. Its gating is the platter's machine; the only control state the deck needs with it is SHIFT, which the surface carries |
| IN, OUT, RELOOP/EXIT, 4 BEAT/8 BEAT; later CALL, MEMORY, DELETE | the controls, once charted: no row in `links/control_map.zig` yet, and which link carries them is not known | each press an event on the deck's ring |

The events, each happened once, as `tempo_reset`:

| Event | Carries |
|---|---|
| `loop_in`, `loop_out` | `at_ns`: the monotonic time of the key's reply. The deck sets the end at the frame heard then, from its report's clock, rounded to a whole frame of the arena |
| `reloop` | `at_ns`. RELOOP/EXIT toggles; whether a loop is held is the deck's to know |
| `beat_loop` | `beats`: 4 or 8, and `at_ns`. Refused by the controls while a deck has no beat grid, as BEAT is: a beat's length comes only from core's grid |
| later `call`, `memory`, `delete` | `call` its way, back or on |

The holds, as levels in the published surface beside `shift`:

| Field | Is |
|---|---|
| `in_held`, `out_held` | IN or OUT held: with a turn of the jog, IN ADJUST and OUT ADJUST move that end. The turn's gating is the platter's machine (the jog line's) |

Rules:

- A key found down at a link's first reply, or the first after lost replies, is a level, not a press: nothing is sent.
- The controls send every charted press. A loop key on an empty deck, OUT with no IN, RELOOP/EXIT with no loop: refused and counted by the deck, which alone knows its state.
- The keys' lights (CUE, IN, OUT, RELOOP) follow the deck's report (a cue set, a loop held, a loop set and not held), not the presses: the links line's.
- Stored points are core's `model.points`; the controls hold none.

Needs a reading: which link and bits carry each loop key, and the names printed on the unit,
by a charting run with each key pressed.

## The play meter (Proposed)

Not built. The owner's rule, relayed through zlktr-core's sessions: a deck that plays a file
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
| On air | `Control.on_air`, a deck each, from the mixer's reply: byte 24 for CH1, the left deck (validated), and byte 25 for CH2, the right (a candidate; its held-out reading is in [links.md](links.md)'s sitting steps). The byte is the mixer's own judgment that the channel is on air, by its firmware's rule (xz-linux `xz/docs/mculink/spec/mixer.md`, "A channel's on-air flag"): its trim above 2 of 255, the master level above 22, its fader at 6 or more of 1,023 (5 with the fader curve's third value), not all three EQ knobs down with the ISOLATOR curve, and its crossfader side passing, that term standing 250 ms; made only while the mixer's tasks run. A fader alone moved off its stop agrees with it. The two rows are charted today and bound to nothing; they are bound in the meter's change, their only caller |
| Which channel is which deck | CH1 is the left deck and CH2 the right only while each channel's input selector is on its deck, the stock routing. This program neither reads nor sets the selector, and no byte of it is charted: a deck routed to the other channel is counted against the wrong channel's on-air flag |

Needs, before it is built: the `played` request on `main` (the network line's branch
`net-played`); the on-air rows bound (above); and, for the on-air and the scratch's part only, the owner's answer on what counts as
heard: the channel on air by the mixer's rule (which takes in the fader, the trim, the master level, the isolator's kill and the crossfader), and whether a scratch counts. The meter has no XDJ-XZ
byte in it: if the desktop wants the same meter, it moves to core with the board's "Controls:
what a control means".

## Standby and wake (Proposed)

Not built. The shape is the owner's, in his words as the kernel's session quoted them: "turn
off the leds, the lcd, jogwheels and mute outputs, then maybe drop to a lower cpu and turn off
the mixer. It doesn't suspend to disk or ram, it's still running, just nothing is on except
the standby led (this is shared by rec, and have a different behavior)." Everything else here
is for him to read before it is built.

### What standby is

| Off | On |
|---|---|
| every light of the surface but one, the screen, the jogs' displays, the mixer's lights and meters | the standby light, which is shared with REC and shows differently in standby |
| the sound: the outputs muted | the machine: the program, its threads, the network, the drives |
| perhaps: the processor's clock lowered | the supervisor and its watchdog, untouched |

What the stock unit does where it is known: its own "standby" takes the main supply, as our
power-off does (the kernel's session's reading). So the stock unit has no running standby
to copy, and this one is ours. Nothing is known of the standby light: no capture has the key
pressed or the light's bits, so its colour, its blink and how it shares REC are to be read at
the unit. It sits at the power controller with the WAKE UP key (the service manual).

### Going in

The controls thread owns it: the standby key is on the power controller's link, and the
outputs are already the controls'. `State` gains `power`: `on`, or `standby` since a time. In
this order:

| | What | How | Known? |
|---|---|---|---|
| 1 | Refused while a deck plays, or the decks stopped first | the owner's to answer (the board) | |
| 2 | The outputs muted | the outputs call down, as at a stop. The power controller holds one analogue mute, for the master and the headphones together, after the DSP; the external inputs pass through the DSP's mix, so they are muted by the same path (the kernel's session's reading of the path, not checked with an external source playing). The decks' streams go on writing silence: no device is closed, so nothing is opened again on the way out | built: the call is proven on the unit |
| 3 | `deck.conf` written | what a hand changed published to the disk thread with its wake at once, as at a stop, not after `preferences.write_after_ms`. It goes to the stick; nothing of the unit's flash is written | built: the path is the stop's |
| 4 | The screen dark | the drawing thread draws a frame of the ground alone and then nothing while nothing changes (screen.md, "Standby"). The backlight's level (`/sys/class/backlight/backlight/brightness`, 0 to 248, rising with the light) is read and kept, then set to 0: at 0 the kernel's driver stops the PWM and lowers the enable line, which is dark | the levels' sense under kernel `b430ae71` is unshown on the unit (the owner's look, the kernel's `kernel.backlight`). Whether a step of level while lit behaves is not known: a dimming was seen with the old, inverted table, not yet looked at with the new one |
| 5 | The key lights off | the twelve `xz:*` LEDs (`quantize`, `usb1`, `usb2`, `midi`, `rekordbox`, `browse`, `taglist`, `info`, `menu`, `enc-illumi`, `load1`, `load2`) to 0 through the kernel's LED class. The program writes none of them today | QUANTIZE's polarity seen; the other eleven are the schematic's |
| 6 | The jogs' lights off | each jog's frame, byte 6 bits 0 to 2 (PLAY, CUE, the ring) clear, bit 3 kept as stock keeps it | a candidate, never seen by eye |
| 7 | The jogs' displays dark | one of the jog frame's fields the stock software names: header byte 0 bit 7 (a standby request, acknowledged in the jog's reply byte 0 bit 7), byte 0 bit 2 (a screen-saver flag), byte 7 bit 7 (the backlight), byte 5's high nibble (the brightness). Stopping the writes is not dark: the driver repeats the last frame. Byte 0 bit 6 is never set: its rising edge resets the jog's link | none exercised |
| 8 | The deck's and pads' lights off, the standby light kept | the power controller's frame, two 52-byte deck blocks, none of whose lights is charted. Our program writes the power controller nothing today (`links/idle_frames.zig`: it has no idle frame); what goes out are the driver's own running and wound-down frames, by the outputs call, whose deck blocks are the stock pattern. Agreed with the kernel's session (`mculink.standby`): the driver composes. The program hands the driver the deck's light blocks (bytes 0 to 51 and 52 to 103) and the standby light, as a record written to `/dev/mcu-power` or by a call; the driver lays them over whichever of its frames stands, running or wound down, from the next transfer, and keeps them across outputs calls. The frame and its mute stay the driver's, so the outputs call and the lights do not fight and the program never needs the mute's byte. Its exact form waits on the sitting that reads the standby light's and the key's bits | not charted; the seam's form after the sitting |
| 9 | The mixer dark | the mixer controller's lights and meters, by its own frame: byte 0 bit 7, which the stock software names a standby request. Nothing the kernel's driver does. Whether it darkens the meters and lights, and whether it changes the sound, is not known. Its settings bytes (4, 6, 7) are kept as they are | none exercised |
| 10 | The clock lowered, perhaps | the kernel's session adds the `userspace` governor to the release kernel (`kernel.standby-clock`); the program writes `scaling_setspeed` down on the way in and back on the way out, to a frequency read from `scaling_available_frequencies` on the unit (the tree's: 396, 792, 996 MHz, and 1.2 GHz where the part allows). The audio path's clocks (SDMA, the SSIs) are not the ARM's and should not change rate. The decks go on writing silence on the slowed audio core: a turn that takes at most 708 us at full clock takes about two and a half times that at 396 MHz, inside the 2,902 us period but with less to spare; whether the decks' streams stop in standby instead is a choice for when it is measured. The time a change takes is not measured | the kernel's to build; not measured |

While in standby every control is read and none acts: the TEMPO sliders, the knobs and the
touch screen change nothing, so what a hand moved in the dark is not applied on the way out,
and the knobs come back uncaught. The drives stay mounted, the network stays up (a paired
desktop can still browse), the decks keep their tracks and places, and the program still
beats.

### Coming out

| | What |
|---|---|
| 1 | What wakes it is the owner's to answer: the standby key alone, or any key. The press that wakes does nothing else |
| 2 | The clock as it was |
| 3 | The backlight back to the level read before going dark, or the tree's default 89 when none was read; never a fixed number, since a number's brightness changed with the kernel's table. The drawing thread presenting, its first frame the state as it stands |
| 4 | The lights as the state says they are: the key lights, the jogs' frames, the power controller's and the mixer's frames back to running |
| 5 | The outputs up at the next tick every deck is `running` and silent. Whether bringing them up late in a run gives the transient heard in the first seconds is not known |

### What the owner sees and presses (for the owner to read)

| He | Sees and hears |
|---|---|
| presses the standby key | the sound goes, the screen, the jogs' displays and every light go dark but the standby light, which shows standby |
| presses it with a deck playing | the owner's answer: nothing, or the deck stopped and standby |
| presses the standby key, or any key (his answer), in standby | the screen back as he left it, the lights back, the sound back a tick later. The press does nothing else |
| leaves the unit with nothing touched for the idle time | standby, if he sets one: the screen first shows `STANDBY IN N S` with `CANCEL` (screen.md). Its default, and whether it is the machine's setting or a DJ's, are his |
| turns the power switch off | the power-off, as today |

### What it needs from others

| From | What |
|---|---|
| The kernel's session (`mculink.standby`, `kernel.standby-clock`) | the light-blocks record the driver lays over its own frames, its form after the sitting; the standby key's bit and the standby light's bits, read at that sitting while the owner presses the key; the `userspace` governor in the release kernel, with the time a clock change takes and the worst deck turn at 396 MHz measured on the unit |
| The links line (`links.md`, "Proposed: the lights and the mixer's settings") | the deck blocks' lights charted; the jog's dark field and the mixer's standby bit tried; the twelve key lights' polarity seen |
| The screen line (`screen.md`, "Standby") | the ground frame and no drawing while in standby; the countdown box if an idle time is set |

### What needs a reading on the unit

- The standby key's bit in the power controller's reply (bytes 24 and 25 carry keys).
- The standby light: which bits of the power controller's frame, and what it shows in standby against REC.
- Each `xz:*` LED written 1 then 0, and what lights.
- A jog's frame byte 6 bits 0 to 3, each against what lights.
- Each of the jog display's four candidate fields alone: what the jog shows, whether it wakes cleanly, whether the reply's acknowledgement moves.
- The mixer's standby bit with a track playing and the outputs up: the meters and lights watched, the output listened to.
- Whether the outputs brought up again in a long run give the transient.
- The unit's draw on and in standby, at the wall.

### Where it is checked (when built)

Pure, beside `control/`: the standby's rules in the step (in, refused, out, the swallowed
press, the idle time). On the emulator, area `far`: the key at the power controller's far end
taking the outputs down and up, and the frames the program writes to each link's far end in
standby. The emulator has no lights, no backlight and no real mixer: what is dark is the
unit's to show.

## How it is checked

Pure tests are beside their code and run in the `deck` binary (`zig build test`); every
reply is made in the test with the field under test named. The catalog is `zbuild/tests.zig`.

| Tests | Binary | Check |
|---|---|---|
| `src/deck/jog/reply.zig` | `deck` | each field from a reply with that field alone set |
| `src/deck/jog/tracker.zig` | `deck` | the speed of a period both ways; no period; ten turns through the wrap; the first reply; the touch's edges; due and the fall; sparse steady replies; the wait held to 10 ms; replies with the count standing; a gap in which the platter came to rest; a gap in the numbers; the link not answering; a turn-round; a time between two replies; past the newest |
| `src/deck/engine/platter.zig` | `deck` | the follow point and the band; the correction; a count's frames; the nudge's bend |
| `src/deck/engine/deck.zig` | `deck` | every transition through `next` and `render`: a steady drag, ten held turns, a resting hand, let-gos on a playing and a stopped deck, a platter stopped dead, a hold by motion, the provisional let-go, a flick past 8, a nudge, a scrub, a load in a spin, the coast, a press and a braking hand in a spin, a drift under the hand's speed not caught, a slow move, a creep, a hand found down when the link answers again |
| `src/deck/control/step.zig`, `settings.zig`, `surface.zig`, `tempo.zig` | `deck` | the slider; SHIFT's and JOG MODE's cool-down; TEMPO RESET; the knob's catch-up, dead band and stops; the presets; the lock; the overlay; LOAD; the outputs; a drive's settings |
| `tests/system/deck/controls_test.zig` | `deck-system` | the controls thread fed inputs: a surface published whatever the ring holds, the events a full ring refused sent at the next look in order, one past those kept dropped and counted, the settings published at a hand's change, a drive's file applied once |
| `tests/machine/far/jog_test.zig` | `far-jog-machine`, area `far` | a deck's thread reading its jog at the far end: a held platter through the wrap, let-gos on a stopped deck, a platter stopped dead, the link dropped and back, PLAY, the display written to the same node meanwhile |
| `tests/machine/far/controls_test.zig` | `far-machine`, area `far` | the controls thread on its links: the slider, the outputs, LOAD, each jog's display, a jog's device removed and added, the knob and the overlay's lock |

Which areas a change runs on the emulator is `AGENTS.md`'s table, by path.

## Proposed: refining the jog from a recording

Not built. Every threshold of the tracker and the platter's state machine is a first guess
(below, "Open"), and the only real replies are two slow quarter turns and three touches. This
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
   read by the owner before it is built.

With no band the worst lag on the real slow turns is 7 counts, but a resting hand is heard.

### The replay reading a recorded trace

`tools/jog-replay/run.sh` reads the first sitting's log today ([unit.md](../../../unit.md)). To read a recording:

1. The trace gains the deck's inputs that it lacks: a line when the transport, the tempo's
   step, SHIFT or the brake, start and lift change, and that line at the head of each
   answer, so that a replay has every input a block had. (`src/deck/app/trace.zig` and the
   deck thread's push.)
2. `replies.py` gives way to a reader of the trace's `r` lines, making the same data.
3. The replay makes its blocks at the recorded `b` lines' wakes, not at a fixed cadence, and
   compares each block with the recorded one (the platter's state, the deck's place, the
   step), printing the first that differs.
4. On the code that made it, the replay reproduces the recording block for block: the proof
   that the trace holds every input. Only then is a change tried against it.
5. With the thresholds one parameter (deck.md, "Open"), the replay sweeps a threshold over
   the recording without rebuilding.

A recording begins mid-stream, so the replay starts at an episode that begins from rest.

## Open

Unbuilt, or a stand-in:

- The tracker and the platter's state machine move to core, decided per file in
  [deck.md](deck.md), "Open".
- The outputs' settle and what the outputs call does are the machine's ([machine.md](machine.md)).
- CUE is decoded and ignored. The loop keys are not charted. What the controls do with both is proposed above ("CUE and the loop keys").
- Standby and wake are not built: the shape is settled (the program's, the system running), the rest proposed above for the owner to read.
- CDJ mode does not exist.
- BEAT and the beat fractions have no effect: no deck has a beat grid.
- A preset chosen uncatches the knob, so a turn changes nothing until the knob reaches the preset's value. Asked for instead: a turn updates the time. Awaiting the owner's answer.

To refactor, and what moves to `zlktr-core` (no XDJ-XZ byte in it; the board's "What moves
to core", "Controls: what a control means"):

| File | Refactor | To core |
|---|---|---|
| `control/step.zig` (992 lines) | one function over five concerns: a deck's controls (SHIFT, JOG MODE, the knob, the slider, TEMPO RESET), loads (LOAD and the lanes), the menu, browser and pairing (the touch screen's routing and the browse encoder), the outputs, a drive's settings. Split into a sub-step for each, each with its own part of `State` and its own tests, under the one `step` that stays the only writer. `Input.control` is `control_map.Change`, whose `Control` is the XDJ-XZ's map: the step should take a controller's vocabulary (a deck's slider, its SHIFT, its knob, its loop keys) that the map produces, so the map is the only file that knows bytes | the deck's controls' rules, once they take that vocabulary: what a slider, a SHIFT, a knob mean to a deck is another controller's too. The touch routing stays: it is this panel's geometry (`scene/targets.zig`) |
| `control/settings.zig` | three things in one: an absolute control with catch-up, a dead band and stop zones; the brake, start and lift settings and presets; the overlay's `Times`, which is the screen's. It imports `disk/preferences.zig` for `Kept`, the wrong way round: the settings are what is kept, so `deck.conf`'s value should take the settings' type, or both core's settings table's | the catch-up control, given its range, its top and its band as parameters in place of `config.control`; the vinyl times and presets as a model. The overlay's times stay with the screen |
| `control/surface.zig` | `Hold` (up, down, cooling) is generic; `Deck` is what this thread publishes, tied to `engine.command.Surface` | `Hold`, with its cool-down a parameter. `Deck` and the `Surface` it makes go with the board's "A deck's model" decision |
| `control/tempo.zig` | the line (a detent around a centre, a range at each stop, held past it) and one unit's calibration (`config.control.sliders`) are in one function keyed by `board.Deck` | the line, taking a calibration; the calibration stays in `config.zig` as the XDJ-XZ's |
| `threads/Controls.zig` (662 lines) | two jobs: the controls (links, the touch screen, the step, its effects) and the jogs' displays (`JogDisplay`, `viewJogs`, `takeArt`, `writeJog`, about 200 lines). The displays could be a module of their own the thread calls, as the links line's. | none: it is the thread, the links' nodes, `io_uring` and `os` |

Never measured on the unit:

- The jog has not been tried on the unit since the tracker and the state machine were built. The only real jog data is two slow quarter turns and three touches. Replayed through the tracker: the speed from the period and the direction byte are right, and a steady slow turn tracks within 3 to 7 counts and ends on the platter's count. No real data exists for a scratch, a fast move, a spin or a coast.
- `deck.jog.counts_a_turn` (6,480) is the stock application's constant, never checked over whole turns; the two quarter turns read 1,720 to 1,753 counts each.
- First guesses, all under `deck.jog`: `look_back_ms` (2), `release_ms` (25), `hand_speed_ppm` (250,000), `grab_drop_ppm` and `grab_window_ms` (25% in 20 ms), `rest_after_ms` (10), `cadence_most_ms` (10).
- `deck.jog.hold_band` (24) is untuned. Under a resting touch the first 24 counts of a slow move are silent, then caught up at the correction's floor: on real data about 330 ms of hand movement.
- `control.knob_dead_band` (8) and `control.lift_default_ms` (100) are unmeasured. Which stop of the knob reads 0 is not recorded.
- Which way a TEMPO slider is faster on the stock unit is unconfirmed; the top is taken as slower. The sliders' readings (`control.sliders`) are one unit's.
- The brake presets' values are untuned.

Defects:

- `Link.Use.read` and the deck thread's own open of its jog's node (`threads/deck.zig`, `Jog.open`) are two ways to open a jog for reading; only tests use `Link.Use.read`.
- The first reply after the link was not answering restarts the tracker's `count` from the reply's 16-bit count (`jog/tracker.zig`, `feed`). A hold that outlasts the gap (let go on a motor at rest and confirmed by that reply's touch, or by motion) and a scrub's `last` keep the earlier unwrapped count: where the count had wrapped, or the platter moved meanwhile, the track's place jumps.
- A load that ends a touched spin judges whether the platter is still at time 0, which is the oldest kept reply's speed, not the present one (`engine/platter.zig`, `loaded`).
- A load leaves a nudge's `rest` with the old track's place: a hold by motion begun from that nudge is anchored there (`engine/platter.zig`, `loaded`).
