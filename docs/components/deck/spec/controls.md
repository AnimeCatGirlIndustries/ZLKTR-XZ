# controls: the jog wheel, the platter's state and the controls

**Approved by Colin, 2026-11-25 ("ok send this to the other sessions to work on"); being built.** Until the rebuild is merged, the code is the old one this replaces. It is the remediation D115
and D116 ask for, written before any code. Decisions are cited by id from
[decisions.md](../../../takeover/decisions.md); a choice that is not his is marked
"a choice" and listed at the end.

CDJ mode is paused until Colin takes it up (D111). The old CDJ code is removed (D116); until
then the deck has one jog mode, VINYL. JOG MODE's only use is as the button held for the knob to set the lift (D122).

## Purpose

What a deck's jog wheel is, how its state is tracked, and how every control of a deck is
gated by one state machine. The deck's half (its state, its step, what it is sent) is
[deck.md](deck.md); this file is the jog, the platter's state machine, the gating, and the
controls thread's own state.

The design starts from the wheel. A **jog tracker** on each deck's thread keeps a model of
the physical platter from every reply. A **platter state machine** on the same thread says
what the platter is doing (free, nudged, held, spinning on after a let-go, scrubbing) and
gates every input of the deck. The controls thread keeps what is not the platter: SHIFT,
the brake, start and lift settings, the knob and the overlay. It is not a layer over the old
code: the old code goes (section [What is removed](#what-is-removed)).

## Why: what is wrong today

From the jog review ([jog-review.md](../notes/jog-review.md) on `main`, right about the code;
its doubt about the touch byte is wrong) and the field check of 2026-11-25:

- The jog is read on the controls thread (N8), against D55.
- Only the count and a per-reply meaning (free, hold, nudge, scrub) reach the deck. There is
  no model of the platter between replies, so a press after a spin starts from nothing.
- A held platter's speed is the counts that land in one 2.9 ms block (N6). Counts arrive in
  1 ms groups of 1 to 4, so the speed swings from block to block: the warble.
- The jog's own speed (its period and direction) is decoded and dropped.
- The counts a turn is 7,000; the stock application's is 6,480.
- A spin's let-go runs through the brake and start ramps (N7).

## The jog's reply

24 bytes, in the order the kernel's link driver hands them over. What each byte means was
read from the stock application, the service schematics and the 2026-11-23 sitting's log.
The evidence, with every reference, is
`../xz-vault/vendor/pioneer-dj/xdj-xz/extracted/v1.26-review-20261124/jog-rx-analysis-20261125.md`.

| Bytes | Meaning |
|---|---|
| 4 | PLAY: nonzero while down |
| 5 | CUE: nonzero while down |
| 6 | the direction of the last step: nonzero is counting down, the sign of the speed |
| 7 | the touch: a pressure membrane switch under the jog's top, on or off |
| 8-9 | the platter's absolute count, high byte first, wrapping at 16 bits; 6,480 a turn |
| 10-11 | the period: ticks of 1.92 µs that the last two counts took; 0 and ffff mean none |
| 20-21 | the check, tested by the kernel |

What these say about the hardware, and what the design takes from it:

- **The speed is in the reply.** Stock's speed is `289.35 / period`, negative when byte 6 is
  set, where 1.0 is the record's own speed (one turn in 1.8 s, 33⅓ turns a minute). The
  constant is `turn time × 2 counts / (6,480 counts × 1.92 µs)`, so it follows the turn time
  of D40. After 10 ms with no new reply, stock decays it every 3 ms as
  `289.35 / max(period, ticks since the count last moved)`. Its player holds the speed to
  ±8 and treats less than 0.05 as 0. Stock passes the position and the speed on every
  event, touched or not.
- **The touch is late.** It is a pressure switch. A hand grips and turns the platter 15 to
  135 ms before byte 7 sets, and the switch can release while the platter still moves.
- **Replies are irregular and merge.** The kernel clocks the jog on its ready line, about
  1 kHz. It queues only replies that changed, so intermediate states merge into the next;
  the count is absolute, so nothing is lost. Each record carries the monotonic time of the
  ready edge, to about 1 ms. Each delivered reply carried 1 to 4 counts.

A 1 ms uncertainty in a reply's time is 3.6 counts at the record's own speed. That is why
the speed must come from the period, which the jog's own timer measures to 1.92 µs, and
never from counts divided by time.

## Who owns what, and what crosses between threads

| Piece | Thread | Because |
|---|---|---|
| The jog's link, read | the deck's (FIFO 80, core 3) | D44, D55 |
| The jog tracker | the deck's | it is fed by that link |
| The platter state machine, and all the gating of a deck | the deck's | the touch, the turn, PLAY and CUE are on that link |
| The transport (PLAY) | the deck's | PLAY is byte 4 of the jog's reply |
| The deck's tempo, its lock and the slider's catch-up | the deck's | D51: one tempo, the deck's, and the lock with it |
| The jog's link, written (the jog display) | the controls' (default class, core 2) | D55 |
| SHIFT and its cool-down | the controls' | on the power controller's link |
| The TEMPO slider's reading, TEMPO RESET's press | read by the controls, decided by the deck | on the power controller's link |
| VINYL SPEED ADJUST, the brake, start and lift settings, the overlay, `deck.conf` | the controls' | the knob is on the power link, the overlay on the touch screen |
| LOAD | the controls', then the disk thread | as built |

The tempo's lock is the deck's, with its tempo (D51). Its writers are TEMPO RESET and
SHIFT with TEMPO RESET (D51); a touch never locks anything. One owner means nothing is
decided twice.

What crosses:

| From | To | What | How |
|---|---|---|---|
| the jog's link | the deck | every reply, with its time | the deck's own read of its node, each turn |
| the controls | the deck | whether SHIFT is held, the brake and start times and the lift ramp, the slider's asked tempo | one published `Surface` a deck, read once a turn, one attempt. Levels: the latest is the truth, so nothing is owed again |
| the controls | the deck | load, unload, TEMPO RESET (with whether SHIFT was down) | the deck's ring. Events: each happened once |
| the deck | everyone | its report: transport, tempo, the lock, whether the slider has caught up, the platter's state and touch, the playhead | the published report, once a turn |
| the controls | the screen | the settings, the knob, the overlay | the controls' published `Said`, as built, less the tempo and the lock |
| the controls | the jog's link | the display's frames | a write-only open of the node |

The ring is no longer how the deck learns of the wheel: the deck reads the wheel itself.

**The node's two opens.** The deck opens its jog's node for reading; the controls thread
opens it write-only for the display. The driver allows exactly this: one reader a node, and
writers are not counted, "so one thread may read while another writes, on one shared file or
two" (xz-linux `xz/docs/mculink/spec/README.md`, "One reader a node"). Our `links/Link.zig`,
which opens every node read-write, is changed to open the jog's node by its use.

## The jog tracker

One a deck, on that deck's thread, pure. It is the one source of truth about the wheel. It
is fed each reply with its time, and answers, for any time, where the platter is and how
fast it is turning.

### What it keeps

| Field | Is |
|---|---|
| `count` | the platter's place, unwrapped to 64 bits: the first reply's count, plus every movement since, each the nearer way round 16 bits |
| `speed` | the platter's speed from the latest reply: `K / period`, signed by byte 6, as a deck's step (1.0 is the record's own speed). `K` is derived in `config.zig` from the turn time (D40), 6,480 counts a turn, 2 counts a period and the 1.92 µs tick |
| `moved_ns` | when the count last moved |
| `recent` | the last 8 replies' time, count and speed: what a time between replies is answered from |
| `touch` | the switch as the latest reply had it, and when it last changed. Raw: the state machine judges it |
| `play`, `cue` | the keys as the latest reply had them, for their edges |
| `seq` | the next reply's number, for gaps |

The tracker is held beside the deck's state in its thread, not inside it.

### What it answers

`at(t)` gives the platter's place (a count with a fraction) and speed at time `t`:

- **Between two replies,** place and speed each in a line between them, by their times;
  each reply's speed is its period's decayed at its own time as below, so that a reply with
  the count standing and the old period still in it (the touch's or a key's) is not the
  speed the platter had when its count last moved. Where the older reply's speed has fallen
  still before the newer reply came, the platter was at rest in the gap: the speed there is
  that fall, not a line to the newer reply's.
- **After the newest reply,** its speed until the next count is due, one cadence after the
  reply that last moved it (the cadence the time between that reply and the one before it,
  held to `cadence_most_ms`, 10 ms); past that, stock's formula from when it was due:
  `K / max(period, ticks overdue)`, two counts over the time the count is overdue, so no
  faster than a platter whose count has not come can be turning. Replies sparse but steady
  are never overdue and their speed stands; a platter stopped dead is overdue one cadence on.
  Stock's player instead waits 10 ms whatever the cadence; the deck steps at this speed, and
  that wait ran a deck 35 counts past a platter stopped dead at the record's speed and 144
  after a flick at 3 with one late reply, then crawled it back (the coordinator, 2026-11-25:
  drop the wait; the cadence rule agreed after measuring that decay from the last reply with
  no wait goes stop-and-go on replies 10 ms apart). The place is the newest count plus that
  speed times the time since, held to within one count of the newest (a further count would
  have sent a reply), and the newest count once the speed is still: a still platter is on
  its count, not past it (the coordinator's rule, 2026-11-25: a let-go ends within one count
  of where the counts put the track; a platter still but placed a count ahead let a deck end
  two past).
- **Still:** a speed under 0.05 of the record's own is 0 (stock's player).

**A period is believed only when the last two counts went the same way.** The period spans
two counts, so one taken across a turn-round, or a count rocked back and forth, measures
nothing. Until two counts go the same way the speed is 0. (A choice, from what the period
is.)

### The look-back: a small fixed delay

The deck asks the tracker for time `T = the turn's wake − look_back`. With `look_back` at
2 ms, `T` nearly always falls between two replies while the platter moves (they come about
1 ms apart), so the answer is a line between two measured points and not a guess past the
newest. `T` is never before a reply that has shown the platter stopped: a stop is heard at
the first block that knows of it, not a look-back later (the coordinator, 2026-11-25). The cost is 2 ms more from hand to ear, on top of the output's two periods
(5.8 ms). With no look-back the speed is a stair that steps each millisecond, a few
percent at a time. 2 ms is a choice, to set at the sitting: the deck counts the times `T`
fell past the newest reply while the platter moved, and the look-back is lowered to the
least that keeps that count small.

### At the edges

| Case | What the tracker does |
|---|---|
| The wrap at 16 bits | nothing to see: the count is 64 bits, and each movement is taken the nearer way round 16 bits |
| At rest | no replies come. The speed decays to under 0.05 within about 11 ms of the next count's being due, and is 0 |
| A gap in `seq` (the queue overflowed) | the count is taken the nearer way: exact unless the platter moved more than 32,767 counts (five turns) unseen, which at the greatest speed takes over a second. The speed is the new reply's. Counted |
| The link not answering | the speed is 0 at once, and the switch is taken as off. The next reply is as after an open |
| The first reply after an open, or after not answering | the count is taken as it is, with no movement; the speed is 0 until a second reply; PLAY and CUE are levels, not edges (a key found down was not pressed now). A touch found down is a hand already on the record, a state, as on a turntable: it is taken as the touch going on, and the platter is held at once, anchored where the deck is, nothing repaid (the coordinator's choice, 2026-11-25, from a turntable's behaviour; not Colin's words) |

## The platter's state machine

One a deck, on the deck's thread, pure: `engine/platter.zig`, called by the deck's `next`
and `render` ([deck.md](deck.md)). It replaces the per-reply meanings. Its state persists:
a let-go does not forget the platter, and the tracker never starts again.

### The states

| State | The platter is | What is heard | What it keeps |
|---|---|---|---|
| **Free** | not acted on | the motor: the tempo's step playing, nothing stopped, over the start and brake times | whether the platter has been still since the last let-go: until it has, it is coasting from the hand, and its turn is not a turn ([A let-go's coast](#a-let-gos-coast)) |
| **Nudge** | turned untouched from rest, slowly and one way, while the motor runs: the rim (D39) | the motor bent by the platter's speed, within the nudge's most | the reply where the platter left rest, and the deck's place then, for a hold that a hand turns it into (D119) |
| **Held** | the record under the hand (D39) | the platter: its speed, its place locked to its count | the anchor (a count and a frame of the track), set once; the follow point in the band ([Still, and the band](#still-and-the-band)); whether a switch or a motion began it |
| **Spin** | let go of on a playing deck: the record returning to the motor (D118) | the platter's speed at the let-go, returning to the tempo's at the lift ramp, the let-go's own ramp (D118): a rate, so the faster the spin, the longer it takes. On a stopped deck there is no spin: the let-go is the platter followed as it coasts, a hold untouched, until it is still (D115: a spin is "a continuation of the scratch state"; the coordinator, for Colin, 2026-11-25, of a light spin that did not track: the brake's rate there was the coordinator's reading of D118, and wrong) | the speed at the let-go and its time; whether it is provisional (begun at a switch-off on a running motor, within the release time) |
| **Scrub** | turned with SHIFT held (D38, D120) | the motor, and the playhead jumping with the count | the count at the last block |

A deck that holds no track runs the same machine; nothing is heard.

### The diagram

```
     untouched turn from rest, slow and one way,
     motor running                              platter still
   Free ─────────────────────────► Nudge ────────────────► Free
    │ ▲                              │
    │ │                              └── fast or turned round (D119) ───┐
    │ │ the ramp reaches the motor's step                                │
    │ └────────────────────────── Spin ◄──── touch off ─────────────── Held
    │                               │   (provisional at once on a        ▲
    │                               │    running motor; else after       │
    │                               │    the release time)               │
    │                               └── touch, or a braking hand ────────┤
    │                                   seen in the motion               │
    ├── touch; or, from rest, an untouched turn: any on a motor at rest, ┘
    │   fast or turned round on a running one (D119)
    │
   Nudge takes a touch as Free does.
   any state ── SHIFT held, and a turn ──► Scrub
   Scrub ── SHIFT let go ──► Held (touched), else Free
```

### The transitions

| From | On | To | And |
|---|---|---|---|
| Free | a touch | Held | anchored where the deck is now |
| Free | an untouched turn from rest, the motor at rest | Held, by motion | anchored at the reply where the platter left rest; exact, since the deck has not moved |
| Free | an untouched turn from rest, the motor running, faster than the hand's speed or turned round (D119) | Held, by motion | anchored at the reply where the platter left rest, and where the deck was then |
| Free | an untouched turn from rest, the motor running, slower and one way | Nudge | |
| Free | an untouched turn, the platter not still since the last let-go | Free | ignored: the platter is coasting from the hand |
| Nudge | past the hand's speed, or turned round (D119) | Held, by motion | anchored at the reply where the platter left rest, and where the deck was then |
| Nudge | the platter still | Free | |
| Nudge | a touch | Held | as from Free |
| Held | the switch off, the motor running | Spin, provisional | at once, at the platter's speed then: the return to the motor begins at the switch-off |
| Held | the switch off, the motor at rest | Held, let go | the deck goes on following the platter exactly as it coasts, its place and speed, the hand's spin carried on (D115) |
| Held, let go | the platter still, its count standing, for the release time, and the deck within a count of its place | Free | stopped, where the counts put the track, within one count |
| Held, by motion | a touch | Held | the hold goes on, now by the switch |
| Held, by motion | the platter still for the release time with no touch | Free on a motor at rest; Spin on a running one | on a running motor at the platter's speed then (near 0), returning to the tempo at the lift ramp |
| Spin, provisional | the switch on again within the release time | Held | a fresh touch: anchored where the deck is now, nothing repaid |
| Spin, provisional | the release time passed with the switch off | Spin | confirmed |
| Spin | the step at the motor's | Free | the platter not yet still since the let-go |
| Spin | the deck stopped (PLAY) | Held, let go | the platter followed from where the deck is, until it is still |
| Spin | a touch | Held | taking the platter's speed at once, anchored where the deck is |
| Spin | a braking hand seen in the motion | Held, by motion | anchored at the reply where the braking began |
| any | SHIFT held, and a turn | Scrub | a spin ends |
| Scrub | SHIFT let go | Held (touched), else Free | from the tracker's state then; the touch was kept (D39). Free with the platter not yet still, so the scrub's coast is not a turn |

**The motor running** is the motor's step not 0; **at rest** is its step at 0. The transport
does not decide it: a deck braking after PLAY is still moving, and is as a running motor.

**The release time** (25 ms, a choice, as N25's; lowered at the sitting to the least that
outlasts the switch's flicker under a scratching hand). A switch that flickers does not let
go, and a let-go is not late by it:

- *On a running motor* the let-go begins at the switch-off, provisionally: the return to the
  motor starts at once, so a release on the beat is on the beat. A switch on again within the
  release time is a fresh touch, anchored where the deck is then; what the deck moved in
  between is not repaid, since repaying it would be a slip or a jump. Following the platter
  instead would be wrong here: with the hand gone, the record is the motor's, and the jog is
  only coasting.
- *On a motor at rest* the let-go does not end the hold: the deck goes on following the
  platter exactly, place and speed, as it coasts, until it has been still, its count
  standing, for the release time, and the deck is within a count of the platter's place; it
  is then Free and stopped there. With no motor under it, the coasting platter is what
  the record does: a spin is the scratch carried on (D115), never a wind-down of the deck's
  own. There is no hand on it, so there is no band: every count of the coast is followed,
  the last ones too, which come under the still speed and ever further apart, and however
  late its replies come (the coordinator, 2026-11-25: a let-go must end exactly where the
  counts put the track, within one count, every time; the band once held a coast's counts
  as a resting hand's, and a let-go ended up to 24 counts short).

### A let-go's coast

The jog is light and turns freely: let go, it coasts on from the hand's speed, slowing by
its own friction. That coast is not a hand and not the rim. After every let-go, and after a
scrub, Free keeps that the platter has not yet been still, and an untouched turn counts (as
a nudge, or as a hold by motion) only once the platter has been still since. A spin that
reaches the motor before the jog stops turning, as after a backspin, so goes to Free with
the coast ignored: no nudge bends the music after a release, and a stopped deck does not
take the coasting jog up again as a new hold.

### Motion before the touch

The switch closes 15 to 135 ms after the hand moves the platter. The tracker sees that
motion, and a motion that only a hand can make is a hold from its first reply. Motion counts
only from rest ([A let-go's coast](#a-let-gos-coast)).

- *A motor at rest.* An untouched platter that leaves rest past the still speed is held at
  once, anchored at the reply where it left rest. The deck had not moved, so the anchor is
  exact, and a scratch from a stop starts with the hand and not with the switch. Turned by
  the rim with no touch, it is what a stopped record does under a hand: the record moves.
- *A motor running* (D119). The platter is at rest under a playing deck, so a moving platter
  is a hand or the rim. A movement faster than the hand's speed (0.25 of the record's speed,
  a choice) or one that turns round is a hand: a hold by motion, anchored at the reply where
  the platter left rest, and where the deck was then. The deck has played on since at its
  own steps, which it knows, and the correction, whose bound grows with the platter's speed,
  takes that up while the hand moves ([deck.md](deck.md), "The platter held"). A movement
  slower than that and one way is the rim: a nudge (D39). A nudge that passes the hand's
  speed or turns round becomes the same hold, from the reply where it left rest. "Turned
  round" is a reversal within the one movement, so a slow drag back on the rim, one way, is
  still a nudge (a choice, the reading of D119's "reversing").
- *A spin.* After a let-go the platter coasts, slowing by friction. A hand that catches it
  slows it much faster: more than a set share of its speed lost within a short window, or
  turned round (first values 25% within 20 ms; inference that friction never does this, to
  be measured at the sitting). That is taken as a hold by motion, anchored at the reply
  where the braking began. The deck has played at most the window past it at the spin's
  speed, and the correction takes that up while the hand still moves.
- A hold by motion that no touch confirms ends when the platter goes still for the release
  time: a let-go at the platter's speed then, the same as any let-go.

A hand that stops a playing record dead makes no motion, so that hold waits for the switch
([What a motorless jog can't do](#what-a-motorless-jog-cant-do)).

### Still, and the band

A hold never takes its anchor again. The held place is always the anchor plus the count's
movement since, so whatever the hand does, slow or fast, one way then the other, the record
comes back to the same sound when the platter comes back to the same count (D38: "keep its
position and not drift"; D56: "track exactly what the jog wheel is doing"). Moving the
anchor with the count while the platter is slow, which this draft first proposed, loses a
slow deliberate move (the hand easing onto a kick's front edge) and lets a creep that is
slow one way and quick the other add up: the wander of D111, brought back.

A resting hand is silenced by a **band around the rest point** instead, which holds still
only the jitter of a platter at rest and never lags a deliberate move (D38: a band that
lagged a move would be drift under the hand):

- The held platter has a **follow point**, a count. **While the platter moves, the follow
  point is the exact count.**
- **When it comes to rest under a hand** (its speed under the still speed, and its count
  unmoved for `rest_after_ms`, 10 ms), the band is centred on the rest point. A hand is
  known by its touch: a let-go, or a hold by motion before any touch, has no band, and every
  count is followed (the coordinator, 2026-11-25: a hold by motion that began on a coast's
  late counts held them as a resting hand's jitter). While the count stays
  within `hold_band` counts of it, the follow point stays at the rest point, and the count's
  jitter is not heard. A hold begun by the switch on a still platter begins at rest there.
- **A count leaving the band ends the rest**: the follow point is the exact count again, with
  no lag carried. Only the band ends a rest: a resting hand rocking a few counts one way may
  read as a speed, and is still a resting hand. A slow deliberate move, a count every few
  milliseconds one way, never comes to rest, so it is followed exactly once it leaves the
  band.
- The heard place is the anchor's frame plus the follow point's movement since the anchor.
  So ten held turns end within one count, as deck.md says, and a move and back ends where it
  began.
- While the platter rests, its speed is not heard: the deck is on the rest point at step 0,
  put there at once, never crawling back to it (D38, D115; deck.md, "The platter held").

`hold_band` is a choice, set at the sitting from the creep measured under a resting hand
(20 to 45 counts back and forth in a second, jog-review.md): the least that keeps a minute's
resting hand silent. The scrub's last count moves with the count while the platter is still:
a scrub is relative jumps, and has no place to keep.

Two speed thresholds stay, kept apart:

1. **The platter's still speed** (0.05 of the record's own: stock's). Under it the tracker's
   speed is 0. It decides when the platter is still (for a nudge's end, a hold by motion's
   end, and a let-go's coast); it never moves an anchor.
2. **The deck's silence threshold** (D24, `config.deck.still_below`): a deck slower than it
   is silent. The engine's, unchanged.

Beside them, the hold's place has a dead band of one count (12.25 frames) in the
correction while the platter moves: a platter at a count's edge does not make the deck hunt.
With the platter still there is none, and the deck settles onto its place (deck.md).

### A flick past 8

The heard step is held at the greatest, 8 (stock's player holds its speed there too). A
held platter faster than that runs ahead of the deck; the place the deck cannot reach is
given up (the anchor moved with it), and counted. After the flick the deck does not race to
catch up. A let-go above 8 carries 8.

## What a motorless jog can't do

The aim is a turntable's feel (D117). Some of a turntable this hardware cannot give,
whatever the program does; they are said here so that nothing implies otherwise.

- **A record stopped dead on a playing deck stops late.** The jog does not turn under a
  playing deck, so a hand put on it to stop the record makes no motion; only the switch
  says so, 15 to 135 ms later. Until then the music plays on. A forward cut caught by a hand
  coming straight down is that much longer than the hand meant; one caught by pulling back
  is a hand from its first movement (D119).
- **A light hold does not hold.** A fingertip that never closes the pressure switch is no
  touch: on a stopped deck it moves the record (a hold by motion) but does not keep it from
  PLAY; on a playing deck it is the rim, unless it moves fast or turns round (D119).
- **The label cannot be pushed.** On a turntable, light pressure on a turning label speeds
  the record while it turns with the motor. The jog's top does not turn with the motor: a
  hand on it is the record held. The nudge is the rim alone (D39).
- **A caught spin meets the jog, not the record.** After a let-go the record is the motor's
  and the jog coasts on by its own friction; they part. A hand that catches the jog takes
  the jog's speed, which is not the record's: the step is the jog's from the grab's first
  block, never a line from the spin it caught.
- **The platter's limit is the player's.** Past 8 the place cannot be followed, and is given
  up ([A flick past 8](#a-flick-past-8)).

## The gating table

Every input of a deck, in every state. Nothing about the wheel or the deck's controls is
decided outside this table. "The motor" is the deck's own speed: the tempo's step playing,
nothing stopped, reached over the start or brake time.

| Input | Free | Nudge | Held | Spin | Scrub |
|---|---|---|---|---|---|
| Touch | Held | Held | confirms a hold by motion | provisional: Held afresh, nothing repaid. Else Held, at the platter's speed | kept for after (D39) |
| Touch off | | | motor running: Spin, provisional, at once. Motor at rest: the platter followed, let go, until it is still, then Free | | kept for after |
| Turn, untouched, no SHIFT | not still since the last let-go: ignored (the coast). Else, from rest: the motor at rest, Held by motion; the motor running, fast or turned round, Held by motion (D119); slow and one way, Nudge | bends the motor; past the hand's speed or turned round, Held by motion (D119) | followed | a braking hand: Held by motion; else ignored, tracked | |
| Turn, touched, no SHIFT | | | followed through the band | | |
| The platter still | marks the coast over | Free | the follow point rests: silent, the place kept | ignored | creep absorbed |
| SHIFT held, and a turn | Scrub | Scrub | Scrub | Scrub; the spin ends | jumps the playhead |
| SHIFT let go | | | | | Held if touched, else Free (D120: no cool-down for the jog) |
| JOG MODE | nothing to the platter, in every state; held, the brake knob sets the lift (D122) | | | | |
| TEMPO RESET | D51, in every state | | | | |
| TEMPO slider | locked: ignored. Else it writes the tempo once it has caught it (D50, D53), in every state | | | | |
| VINYL SPEED ADJUST | never the deck's: the controls' (below). The times it sets reach the deck as settings | | | | |
| Brake, start or lift changed | from the next block, in every state | | | | |
| PLAY pressed | the motor starts or brakes | as Free | the motor starts or brakes underneath, heard after the let-go | the spin aims at the tempo's speed at the lift ramp if the deck now plays; if it is stopped, the platter is followed from where the deck is, until it is still | as Free |
| CUE pressed | ignored in every state: CUE comes with its own spec | | | | |
| LOAD (the track ready) | the new track, at its first frame, stopped | Free | the hold goes on; the platter's place is the new track's first frame | the spin ends: Held if touched (anchored at the new track's first frame), else Free; the new track still | the scrub goes on, from the first frame |
| Unload | as a load of nothing: a spin ends, any other state goes on, nothing heard | | | | |

TEMPO RESET's rule (D51): locked, it unlocks and the slider catches up to the tempo; else
with SHIFT down (not cooling, D53) it locks; else it sets the tempo to 0 and the slider
catches up from 0. A touch never locks the tempo.

A key found down at a link's first reply, or the first after a gap, is a level and not a
press: PLAY, CUE and TEMPO RESET do nothing then. A touch found down there holds the platter
at once (At the edges, above).

## The controls thread's state

What is not the platter. One `step` function, pure, the one writer of the controls' state,
fed by the power controller's link, the mixer's, the touch screen, the disk thread's lanes
and a drive's settings.

### SHIFT

| Piece | States | Rule |
|---|---|---|
| SHIFT, a deck | up; down; cooling until a time | down while held; let go, it cools for 0.5 s, then is up. The cool-down is for SHIFT with the brake knob alone, never the jog (D38, D120): the deck is published only whether SHIFT is held, and scrubs only while it is |
| JOG MODE, a deck | up; down; cooling until a time | held, the brake knob sets the lift (D122); let go, it cools for 0.5 s as SHIFT does (D120). No mode: CDJ is paused (D111) |

### The brake, start and lift settings, and the knob

A deck's settings: the brake time, the start time (each 0 to 5 s, D41), the lift ramp
(D112, D117, D118), the overlay's lock (D61), and BEAT (refused until a deck has a beat
grid, N24).

**The let-go is a turntable's** (D117, D118), and each of its two ramps is a rate: the time
to change the speed by one, so a record let go further from where it is going takes
proportionally longer to get there, never a fixed time for the whole way.

- **The lift ramp** is lifting the hand off a playing deck: a ramp of its own back to the
  tempo (D118: "When you lift your hand and it is playing, there is a _separate_ ramp for
  the lift up"). A hold let go at 0 reaches the record's speed in the lift's time; a
  backspin at −3 returns to +1 in four times it. A lift of 0 is a let-go straight to the
  tempo. Its default is 100 ms, a choice, set by ear at the sitting.
- **Onto a stopped deck** the let-go is the platter followed: the deck goes on with the
  coasting jog, its place and its speed, until the jog is still, and stops there (D117: "It
  stops"; D115). No ramp of the deck's own is run. The brake's rate here was the
  coordinator's reading of D118, wrong: the platter is still turning, and the sound must
  track it (the coordinator, for Colin, 2026-11-25).

How the knob sets them:

- **The brake knob (VINYL SPEED ADJUST) sets:**

  | Held | The knob sets |
  |---|---|
  | nothing | the brake |
  | SHIFT | the start (D38) |
  | JOG MODE, the button printed "VINYL" | the lift ramp (D122) |

  Letting go of SHIFT or JOG MODE keeps the knob on what it set for the 0.5 s cool-down
  (D38, D120); the cool-down is the knob's alone, never the jog's. The jog and its top
  have nothing to do with the knob.
- The knob is absolute, so after anything changes what it sets under it (the program's
  start, SHIFT or JOG MODE held and let go, a preset, a drive's file) it is not
  caught: it sets nothing until its reading reaches or passes the value, then follows it
  (D54, D63; at the start, N1). While not caught the screen blinks its place (D63, in time
  with the panel, D64).
- A value at either end of the range (no time, or 5 s) is caught at its stop within the
  dead band: a reading within `knob_dead_band` of a stop reads as that stop, since a pot
  cannot pass its own stop, and one resting a few readings short of it would never catch a
  value held there (D54; the dead knob of the unit test, 2026-11-24).
- A preset sets brake and start together and the knob catches up to it (D62; the values,
  N13). With a preset chosen, turning the knob still updates that time once caught (D65).
- The brake settings panel (the overlay) shows the lift ramp beside the brake and the start
  (D117), and pops out when the knob sets it, as for the brake.
- Locked, the knob sets nothing and sends nothing; a turn still shows the overlay, dark
  (D63).

### The overlay

| State | Becomes | On |
|---|---|---|
| hidden | popping out | a change: the knob's reading moved by more than its dead band since the last change, a touch on the deck's block on the flank or on the side panel's value (D62) |
| popping out, whole | hiding | 1.5 s after the last change (D61, D62) |
| hiding | popping out | a change |

**The knob's dead band** (8 readings of its 1,023, a choice): a raw wobble at rest is not a
change, so it neither keeps the overlay up nor moves a value. This replaces N16's "any
change of the raw reading". The pop takes 150 ms (N15).

### What is kept in `deck.conf`

Each deck's brake and start times, lift ramp and the overlay's lock, and the jogs' display
mode (D70). Written by the disk thread about 5 s after a hand's change (D63). A drive's file
is applied at the start only while no hand has changed anything. The tempo and its lock are
not kept.

## What is removed

None of the old jog, CDJ or per-reply code survives (D116). Nothing is kept as an adapter,
a compatibility path or a second route. Where an old abstraction does not fit, it is
replaced, and the replacement is named; the CDJ code has no replacement while CDJ is paused
(D111).

### Where the change goes deeper than the jog files

- **The deck's state.** The deck owns its transport from its own link, its tempo with the
  lock and the slider's catch-up, a motor separate from what is heard, and the platter's
  state. The `wheel` with its meanings goes.
- **The commands' shape.** The ring carries events only: load, unload, TEMPO RESET. PLAY,
  the tempo, the brake and start, and the jog leave it. Levels cross as a published
  `Surface`, so nothing is owed again when a ring is full.
- **What crosses between threads.** The deck reads its own link; the controls write it.
  PLAY moves from the controls to the deck. The report grows by the tempo's lock, the
  slider's catch-up and the platter's state and touch, and the controls stop publishing a
  tempo.
- **The deck thread's turn** reads its jog's records and the surface before it takes its
  ring ([deck.md](deck.md), "The deck's thread's turn").
- **The control map** loses the jog's links: their bytes are read by the jog's own reply
  table, not as changes.

### By file

| File | What goes | Its replacement |
|---|---|---|
| `src/deck/engine/command.zig` | `Button`, `Meaning`, `Jog`, `Vinyl`; the `press`, `tempo`, `jog` and `vinyl` commands | `Command` is `load`, `unload`, `tempo_reset`. The `Surface` level is a new type beside it |
| `src/deck/engine/deck.zig` | `Wheel`, `Hand`, `Held`, `Nudge` and its window; `moved`; the `jog` arm of `next`; in `render`, the held platter's counts-per-block speed, the follow share and the nudge window; "let go: the motor takes the platter's step"; `tempo` as a bare number; `vinyl` | the deck's tempo (value, lock, slider), its settings, and the platter's state; the step of [deck.md](deck.md) |
| `src/deck/control/jog.zig` | the whole file: `Surface` with `turned`, `still`, `adjusting`, `held`; `Mode`; `Shift` | `control/surface.zig`: SHIFT, published; no mode while CDJ is paused |
| `src/deck/control/tempo.zig` | `Tempo` (value, lock, slider, catch-up, CDJ's `base` and `turned`, `take`, `turn`, `reset`) | the lock and catch-up rewritten on the deck; CDJ's parts go with no successor (D111). Kept: `of`, the slider's reading as a tempo, which is not the jog's |
| `src/deck/control/step.zig` | the `jog`, `jog_touch` and `play` arms; CDJ's arm; `sendJog`, `restate`, `sendTempo`; the tick's end of a scrub; `State.tempo`; the deck commands for tempo, brake and start, jog and PLAY | a `step` for the power and mixer links, the touch screen, lanes and settings, whose effects are ring events and the published surface |
| `src/deck/control/brakes.zig` | `Brakes` | `control/settings.zig`: brake, start, lift, the knob's catch-up with its dead band, the overlay. Kept: the knob's line from reading to milliseconds, and the presets |
| `src/deck/threads/Controls.zig` | reading the jogs; `Owed` (tempo, brake and start, jog); `Said.tempo`, `Said.tempo_locked` | a write-only open of each jog for its display |
| `src/deck/threads/deck.zig` | the turn's step 3 as the only input | the turn of [deck.md](deck.md) |
| `src/deck/links/control_map.zig` | the jog rows (PLAY, CUE, direction, touch, count, period); `Control.play`, `.jog`, `.jog_touch`; `Reads.jog_period` | `src/deck/jog/reply.zig`, the jog reply's one field table |
| `src/deck/config.zig` | `deck.jog.counts_a_turn` at 7,000; `nudge_window_blocks`; `follow`; `control.cdj_ppm_a_turn`, with no successor (D111); the tick's scrub sentence | the numbers below |
| tests | the wheel's cases in `engine/deck.zig`, the jog and CDJ cases in `step.zig`, `jog.zig`'s, CDJ's in `tempo.zig`, the jog case of `tests/machine/far/controls_test.zig` | section [How it is checked](#how-it-is-checked) |

The new directory `src/deck/jog/` gets its row in AGENTS.md (areas `deck`, `links`, `far`)
in the change that adds it.

### The numbers in `config.zig`

| Number | Value | Source |
|---|---|---|
| `deck.jog.counts_a_turn` | 6,480 | stock's engine constant; checked by ten turns at the sitting |
| `deck.jog.counts_a_period` | 2 | stock; the sitting's log (2.006 and 1.999) |
| `deck.jog.period_tick_ps` | 1,920,000 | stock |
| `deck.jog.cadence_most_ms` | 10 | a choice: the longest the next count is waited for, after however late a reply; stock's player's wait, as a ceiling |
| `deck.jog.still` | 0.05 of the record's speed | stock's player |
| `deck.jog.turn_frames` | 1.8 s at the arena's rate | D40, as now |
| `deck.jog.look_back_ms` | 2 | a choice, set at the sitting |
| `deck.jog.release_ms` | 25 | a choice (N25's value), lowered at the sitting to the least that outlasts the switch's flicker |
| `deck.jog.hand_speed` | 0.25 of the record's speed | a choice (D119's threshold), set at the sitting |
| `deck.jog.grab_drop`, `grab_window_ms` | 25%, 20 | a choice, set from the coast measured at the sitting |
| `deck.jog.correction_ms`, the dead band | 50, one count | a choice ([deck.md](deck.md)) |
| `deck.jog.correction_floor`, `correction_share` | 3% of the record's speed, 15% of the platter's speed | a choice: the correction's bound is the greater of the two ([deck.md](deck.md)) |
| `deck.jog.hold_band` | set at the sitting | a choice: the least band that keeps a minute's resting hand silent |
| `deck.jog.rest_after_ms` | 10 | a choice: a held platter has come to rest when its speed is still and its count has stood this long |
| `deck.jog.nudge_ppm_a_turn_a_second`, `nudge_most_ppm` | as now | N4 |
| `deck.jog.scrub_turn_frames` | as now | N5 |
| `deck.jog.records_a_turn` | 16 | a choice: a turn's bound; about 3 come a block |
| `control.lift_default_ms` | 100 | a choice, set by ear at the sitting, until he sets his own (D112: "set once to preference"): a speed of one regained in a tenth of a second |
| `control.knob_dead_band` | 8 readings | a choice |
| `control.shift_cool_down_ms`, `overlay_hide_ms` | 500, 1,500 | D38 (the knob's alone, D120), D62 |
| `deck.greatest_step` | 8 | N11; stock's player holds its speed at 8 too |

## How it is checked

### Pure tests

Every reply is made in the test with the field under test named; no captured bytes
(AGENTS.md).

| Of | Cases |
|---|---|
| The jog's reply | each field from a reply made with that field alone set: the count's two bytes, the period's, byte 6 as the sign, byte 7 as the touch, PLAY, CUE |
| The tracker | a period of 289 ticks with byte 6 clear is the record's speed forwards, and with it set backwards; 0 and ffff are no speed; ten turns forwards through the 16-bit wrap are 64,800 counts more; the speed stands until the next count is due a cadence on, held to 10 ms, then falls by stock's formula, between replies with the count standing too, and under 0.05 it is 0; replies 10 ms apart and steady are never overdue; the first reply has no movement and no speed; a gap in `seq` takes the nearer way; a link not answering zeroes the speed; a period after a turn-round is not believed until two counts go the same way; a time between two replies is answered in a line; past the newest, held within one count, and on its count once still; across a gap in which it came to rest, the older reply's fall |
| The platter's state machine | every cell of the gating table; a let-go on a playing deck returns to the tempo at the lift ramp, from −3 in four times the lift; onto a stopped deck the coasting platter is followed exactly until it is still, then Free and stopped where the counts put it, within one count, for coasts slow and quick, forwards and back, a hand rested before the let-go, a tail under the still speed, replies stalled or late, replies with the count standing and the period still in them, and silence after the last reply past the release time, and replies in bursts too far apart for one hold; a press during a spin takes the platter's speed at once, with no step in what is heard; a deck whose motor is at rest, turned before its switch, is held from the first counts, its anchor exact; on a running motor, an untouched movement past the hand's speed, or one that turns round, is held from the reply where it left rest, and the deck's travel since is repaid within the stroke; a slow one-way rim turn is a nudge, and becomes that hold when it passes the hand's speed or turns round; a deck braking after PLAY is as a running motor; a hold by motion with no touch ends as a let-go when the platter goes still; on a running motor a switch-off begins the let-go at once, and a switch on again within the release time is a fresh hold anchored where the deck is, nothing repaid; on a motor at rest a switch off for less than the release time does not let go; after a let-go or a scrub, a jog still coasting is neither a nudge nor a hold by motion, and an untouched turn counts again once the platter has been still; a turn with SHIFT held scrubs, and a turn just after SHIFT is let go does not; JOG MODE changes nothing; a touch never locks the tempo; a load during a spin ends it, the new track still; a flick past 8 is held at 8, the place given up and counted, and let go at 8; a load, PLAY and a pause during a hold |
| The deck's step | below, in [deck.md](deck.md): no warble on a steady drag with replies 1 ms ± 0.5 ms apart, 1 to 4 counts each; ten held turns are ten turns of the track to within a count; a resting hand that rocks the count within the band leaves the deck still and silent; a slow deliberate move under the still speed, past the band, is followed to within the band; a creep slow one way and quick the other, a hundred times, leaves the place where it began, to within the band; a held platter turned steadily with replies 10 ms apart is heard steadily; a platter under the hand stopped dead from 5.6 times the record's speed, at 1 ms and 10 ms cadence, has the deck silent on its place at the first block that knows of the stop, and it never moves back; a platter stopped dead, from the record's speed and from a flick at 3, touched and let go, runs the deck on no further than its cadence, a block and stock's formula allow, and the deck ends within one count of it. Every case gives a block only the replies stamped before its wake, as the deck's thread has them |
| The controls | SHIFT's cool-down for the knob; the knob's catch-up after the start, SHIFT or JOG MODE held and let go, an unlock and a preset; its dead band; the overlay's show and hide; the lift ramp set by the knob with JOG MODE held, and shown on the brake settings panel; a drive's settings; TEMPO RESET sent with SHIFT down, and not in its cool-down |

### On the emulator

`tests/machine/far/jog_test.zig`, new, areas `far` and `deck`: the deck's thread started as
the program starts it, with its jog's far end. Replies sent turning and touching the platter
show in the deck's report as Held, at the place the counts give; a let-go shows Spin; PLAY
in the jog's reply toggles the transport; the controls thread writes the display to the same
node while the deck reads it. The jog case leaves `controls_test.zig`.

### At the unit

A sitting must show:

1. Ten whole turns of a marked platter read 64,800 counts.
2. A press after a spin lands where the hand is: spun, then caught with a firm press, the
   sound stops when the platter stops, with no run-on and no backward chirp; a mark put on a
   sound stays on it after spins and catches.
3. No warble on a steady drag, by ear and in the deck's counts of its step from block to
   block.
4. No wander under a resting hand: a minute with the hand on the top, the deck silent and its
   place unchanged.
5. The touch's own delay: five firm presses straight down with the rim held still, then five
   fast taps, as the field check proposed.
6. A coasting platter's slowing with no hand, to set the braking hand's threshold.
7. The second, write-only open of a jog's node.
8. The catch latency on a still jog: on a playing deck, a hand put down on the still top,
   from the hand to the sound stopping, firm and light. It is the latency of the first
   limit in [What a motorless jog can't do](#what-a-motorless-jog-cant-do).
9. The switch-off: its latency from the hand lifting, and its flicker under a scratching
   hand, to set the release time to the least that outlasts the flicker.
10. The creep under a resting hand, to set the hold's band.
11. The hand's speed: the quickest rim nudges against the slowest scratch strokes begun on a
    playing deck, to set the threshold of D119 between them.
12. The lift ramp's default by ear: hold-releases, release starts and backspins on a playing
    deck, against a slipmatted direct-drive.

## Questions for Colin

None open on the basics.

## Choices that are not Colin's

New in this spec, each to stand until he says otherwise: the look-back of 2 ms; the release
time of 25 ms, to be lowered at the sitting; on a running motor, a let-go begun at the
switch-off, provisionally, and a re-close within the release time a fresh touch with nothing
repaid; a period believed only after two counts the same way; "the motor running" as the
motor's step not 0, whatever the transport; the hand's speed of 0.25 (D119's threshold), and
"turned round" read as a reversal within one movement, so a slow one-way drag back on the
rim stays a nudge; a hold by motion on a motor at rest from any movement, and in a spin from
a braking hand; a let-go's coast, and a scrub's, ignored until the platter has been still; a
hold that never takes its anchor again, with a resting hand silenced by a band around the
rest point (its width set at the sitting), the follow point exact while the platter moves and
a rest begun once its count has stood 10 ms; the braking hand's 25% in 20 ms; the correction's 50 ms and
one-count dead band, and its bound the greater of 3% of the record's speed and 15% of the
platter's; a load or an unload ending a spin; the place given up past 8; the knob's dead
band of 8; the lift ramp's default of 100 ms; the tempo's lock owned by the deck; 16 records
a turn. N3 (a scrub's jumps heard), N4, N5, N11, N13, N15 and N24 stand as
listed in decisions.md. N6, N7, N8 and N16 are replaced here. N2, N3's CDJ turn, N22 and N23
wait with CDJ (D111).

## Decisions this rests on

D24, D26, D38, D39, D40, D41, D44, D45, D50 (the slider inactive while locked), D51, D53,
D54, D55, D56, D61, D62, D63, D64, D65, D70, D111, D112, D115, D116, D117, D118, D119, D120, D122.
C3 (who turns the wheel into a speed) is open until Colin's review (D111); this spec puts all
of it on the deck, as D45 and D55 do.
