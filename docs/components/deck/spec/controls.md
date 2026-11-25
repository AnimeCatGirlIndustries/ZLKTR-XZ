# controls: the jog wheel, the platter's state and the controls

**DRAFT for Colin's reading, 2026-11-25.** Nothing here is built. It is the remediation D115
and D116 ask for, written before any code. Decisions are cited by id from
[decisions.md](../../../takeover/decisions.md); a choice that is not his is marked
"a choice" and listed at the end.

## Purpose

What a deck's jog wheel is, how its state is tracked, and how every control of a deck is
gated by one state machine. The deck's half (its state, its step, what it is sent) is
[deck.md](deck.md); this file is the jog, the platter's state machine, the gating, and the
controls thread's own state.

The design starts from the wheel. A **jog tracker** on each deck's thread keeps a model of
the physical platter from every reply. A **platter state machine** on the same thread says
what the platter is doing (free, nudged, held, spinning on after a let-go, bending CDJ's
tempo, scrubbing) and gates every input of the deck. The controls thread keeps what is not
the platter: the mode, SHIFT, the brake, start and scratch settings, the knob and the
overlay. It is not a layer over the old code: the old code goes (section
[What is removed](#what-is-removed)).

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
- CDJ's tempo is summed from count deltas on the controls thread, and a resting hand's
  creep adds up in it.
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
| The deck's tempo, its lock and the slider's catch-up | the deck's | D51 (one tempo, the deck's); D50 (the lock engages on a touch, which only the deck sees); D114 (CDJ's turn moves it) |
| The jog's link, written (the jog display) | the controls' (default class, core 2) | D55 |
| JOG MODE, SHIFT and its cool-down | the controls' | on the power controller's link |
| The TEMPO slider's reading, TEMPO RESET's press | read by the controls, decided by the deck | on the power controller's link |
| VINYL SPEED ADJUST, the brake, start and scratch settings, the overlay, `deck.conf` | the controls' | the knob is on the power link, the overlay on the touch screen |
| LOAD | the controls', then the disk thread | as built |

The tempo's lock is the deck's, not the controls'. Two of its three writers (the touch that
engages it, CDJ's turn) are on the deck's link, and D51 puts all of it on the deck's one
tempo. One owner means nothing is decided twice.

What crosses:

| From | To | What | How |
|---|---|---|---|
| the jog's link | the deck | every reply, with its time | the deck's own read of its node, each turn |
| the controls | the deck | the mode, SHIFT (with the time of its last change), the brake and start times and the scratch wind-down, the slider's asked tempo | one published `Surface` a deck, read once a turn, one attempt. Levels: the latest is the truth, so nothing is owed again |
| the controls | the deck | load, unload, TEMPO RESET (with whether SHIFT was down) | the deck's ring. Events: each happened once |
| the deck | everyone | its report: transport, tempo, the lock, whether the slider has caught up, the platter's state, the playhead | the published report, once a turn |
| the controls | the screen | the mode, the settings, the knob, the overlay | the controls' published `Said`, as built, less the tempo and the lock |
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

- **Between two replies,** place and speed each in a line between them, by their times.
- **After the newest reply,** its speed, decayed as stock's after 10 ms since the count
  last moved: `K / max(period, ticks since then)`. The place is the newest count plus that
  speed times the time since, held to within one count of the newest (a further count would
  have sent a reply).
- **Still:** a speed under 0.05 of the record's own is 0 (stock's player).

**A period is believed only when the last two counts went the same way.** The period spans
two counts, so one taken across a turn-round, or a count rocked back and forth, measures
nothing. Until two counts go the same way the speed is 0. (A choice, from what the period
is.)

### The look-back: a small fixed delay

The deck asks the tracker for time `T = the turn's wake − look_back`. With `look_back` at
2 ms, `T` nearly always falls between two replies while the platter moves (they come about
1 ms apart), so the answer is a line between two measured points and not a guess past the
newest. The cost is 2 ms more from hand to ear, on top of the output's two periods
(5.8 ms). With no look-back the speed is a stair that steps each millisecond, a few
percent at a time. 2 ms is a choice, to set at the sitting: the deck counts the times `T`
fell past the newest reply while the platter moved, and the look-back is lowered to the
least that keeps that count small.

### At the edges

| Case | What the tracker does |
|---|---|
| The wrap at 16 bits | nothing to see: the count is 64 bits, and each movement is taken the nearer way round 16 bits |
| At rest | no replies come. The speed decays to under 0.05 within about 11 ms of the last count, and is 0 |
| A gap in `seq` (the queue overflowed) | the count is taken the nearer way: exact unless the platter moved more than 32,767 counts (five turns) unseen, which at the greatest speed takes over a second. The speed is the new reply's. Counted |
| The link not answering | the speed is 0 at once, and the switch is taken as off. The next reply is as after an open |
| The first reply after an open, or after not answering | the count is taken as it is, with no movement; the speed is 0 until a second reply; the touch, PLAY and CUE are levels, not edges (a key found down was not pressed now) |

## The platter's state machine

One a deck, on the deck's thread, pure: `engine/platter.zig`, called by the deck's `next`
and `render` ([deck.md](deck.md)). It replaces the per-reply meanings. Its state persists:
a let-go does not forget the platter, and the tracker never starts again.

### The states

| State | The platter is | What is heard | What it keeps |
|---|---|---|---|
| **Free** | not acted on | the motor: the tempo's step playing, nothing stopped, over the start and brake times | nothing |
| **Nudge** | turned untouched while the motor runs: the rim (D39) | the motor bent by the platter's speed, within the nudge's most | nothing: the speed is the tracker's |
| **Held** | the record under the hand, VINYL (D39) | the platter: its speed, its place locked to its count | the anchor (a count and a frame of the track), whether a switch or a motion began it, and when the switch went off, if it has |
| **Spin** | let go of: the record carried on (D115), as a turntable's | the platter's speed at the let-go, winding toward the motor's speed at the scratch rate (D117): pulled back up or down to the tempo on a playing deck, winding down until it stops on a stopped one. The faster the spin, the longer it takes | the speed at the let-go and its time |
| **Bend** | the top touched in CDJ mode (D39) | the motor at the deck's tempo, which the platter's turn moves as it is spun (D114) | the tempo at the touch and the count at the touch |
| **Scrub** | turned with SHIFT held, in any mode (D38, D39) | the motor, and the playhead jumping with the count | the count at the last block |

A deck that holds no track runs the same machine; nothing is heard.

### The diagram

```
          untouched turn, playing             platter still
   Free ─────────────────────────► Nudge ────────────────► Free
    │ ▲
    │ │ the ramp reaches the motor's step
    │ └────────────────────────── Spin ◄──── touch off, confirmed ──── Held
    │                               │                                    ▲
    │                               └── touch (VINYL), or a braking ─────┤
    │                                   hand seen in the motion          │
    ├── touch (VINYL), or, stopped, an untouched turn ───────────────────┘
    │
    └── touch (CDJ) ──► Bend ── touch off, confirmed ──► Free

   Nudge takes a touch as Free does.
   any state ── SHIFT held or cooling, and a turn ──► Scrub
   Scrub ── SHIFT's cool-down over ──► Held or Bend (touched, by the mode), else Free
```

### The transitions

| From | On | To | And |
|---|---|---|---|
| Free | a touch, VINYL | Held | anchored where the deck is now |
| Free | a touch, CDJ | Bend | the tempo locked (D50, D53) |
| Free | an untouched turn, the deck playing | Nudge | |
| Free | an untouched turn, the deck stopped, VINYL | Held, by motion | anchored at the reply where the platter left rest; exact, since the deck has not moved |
| Nudge | the platter still | Free | |
| Nudge | a touch | as from Free | |
| Held | the switch off for the release time | Spin | at the platter's speed then |
| Held, by motion | a touch | Held | the hold goes on, now by the switch |
| Held, by motion | the platter still for the release time with no touch | Spin | at the platter's speed then (near 0) |
| Spin | the step at the motor's | Free | |
| Spin | a touch, VINYL | Held | taking the platter's speed at once, anchored where the deck is |
| Spin | a braking hand seen in the motion, VINYL | Held, by motion | anchored at the reply where the braking began |
| Spin | a touch, CDJ | Bend | the heard step to the motor's in one block's line |
| Bend | the switch off for the release time | Free | the tempo and its lock stay (D48, D50) |
| any | SHIFT held or cooling, and a turn | Scrub | a spin ends; a bend's tempo stays |
| Scrub | SHIFT's cool-down over | Held (touched, VINYL), Bend (touched, CDJ), else Free | from the tracker's state then; the touch was kept (D39) |

**The release time** (25 ms, a choice, as N25's): the switch must stay off that long before
a hold ends. A switch that flickers under a scratching hand does not let go. Meanwhile the
deck goes on following the platter, which is right whether or not the hand is still on it.

**The mode** is read at a touch. JOG MODE pressed during a hold or a bend takes effect at
the next touch (a choice; N23 is not taken).

### Motion before the touch

The switch closes 15 to 135 ms after the hand moves the platter. The tracker sees that
motion; the question is what the machine does with it.

**Proposed: a hold by motion, where nothing else can explain the motion** (the question below).

- *A stopped deck, VINYL.* An untouched platter that moves past the still speed is held at
  once, anchored at the reply where it left rest. The deck had not moved, so the anchor is
  exact, and a scratch from a stop starts with the hand and not with the switch. Turned by
  the rim with no touch, it is what a stopped record does under a hand: the record moves.
- *A spin.* After a let-go the platter coasts, slowing by friction. A hand that catches it
  slows it much faster: more than a set share of its speed lost within a short window, or
  turned round (first values 25% within 20 ms; inference that friction never does this, to
  be measured at the sitting). That is taken as a hold by motion, anchored at the reply
  where the braking began. The deck has played at most the window past it at the spin's
  speed, and the correction takes that up ([deck.md](deck.md), "The platter held").
- *A playing deck, free.* The platter is at rest under a playing deck, so a moving platter
  is a hand or the rim, and nothing tells them apart until the switch. It stays a nudge
  (D39) until the touch, and the hold is anchored where the deck is when the touch comes.
  The lag's travel is not repaid: repaying it would be a long slip or a jump.
- A hold by motion that no touch confirms ends when the platter goes still for the release
  time: a let-go at the platter's speed then, the same as any let-go.

*The alternative:* only the switch starts a hold, everywhere. Simpler, and the hold always
starts 15 to 135 ms late: a scratch from a stop loses its first stroke, and a spin is caught
late, which is the "press after a spin" fault.

A third way, a hold from any untouched motion, is not proposed: on a playing deck it turns
every rim nudge into a scratch, against D39.

### Still, and the dead bands

Two thresholds, kept apart:

1. **The platter's still speed** (0.05 of the record's own: stock's). Under it the platter is
   still. A held, bent or scrubbing platter that is still has its reference moved with the
   count each block: the hold's anchor, the bend's count, the scrub's last count. Creep
   under a resting hand (20 to 45 counts back and forth in a second at the sitting,
   jog-review.md) is never heard and never repaid. A held record that is still is heard at
   a step of 0.
2. **The deck's silence threshold** (D24, `config.deck.still_below`): a deck slower than it
   is silent. The engine's, unchanged.

Beside them, the hold's place has a dead band of one count (12.25 frames) in the
correction: a platter at a count's edge does not make the deck hunt.

### A flick past 8

The heard step is held at the greatest, 8 (stock's player holds its speed there too). A
held platter faster than that runs ahead of the deck; the place the deck cannot reach is
given up (the anchor moved with it), and counted. After the flick the deck does not race to
catch up. A let-go above 8 carries 8.

### CDJ: the bend

In Bend the deck's tempo is the tempo at the touch plus the platter's turn since the touch,
`cdj_ppm_a_turn` a whole turn (5%, N3), held to the deck's limit. It is worked from the
tracker's absolute count, not summed from deltas, so nothing is lost and nothing creeps.
The tempo moves as the platter is spun and the heard speed is that tempo at once (D52,
D114): nothing catches up afterwards. Turning one way speeds up and back slows down,
cumulatively (D39). A touch locks the tempo (D50, CDJ mode only, D53); letting go does
nothing of its own (D48). This is the spec's reading of D114: the tempo is where the
platter's turn puts it.

## The gating table

Every input of a deck, in every state. Nothing about the wheel or the deck's controls is
decided outside this table. "The motor" is the deck's own speed: the tempo's step playing,
nothing stopped, reached over the start or brake time.

| Input | Free | Nudge | Held | Spin | Bend | Scrub |
|---|---|---|---|---|---|---|
| Touch | VINYL: Held. CDJ: Bend, locked | as Free | confirms a hold by motion | VINYL: Held, at the platter's speed. CDJ: Bend | (already) | kept for after (D39) |
| Touch off, confirmed | | | Spin | | Free; tempo and lock stay | kept for after |
| Turn, untouched, no SHIFT | playing: Nudge. Stopped, VINYL: Held by motion. Stopped, CDJ: ignored | bends the motor | followed | a braking hand, VINYL: Held by motion; else ignored, tracked | (touched) | |
| Turn, touched, no SHIFT | | | followed | | moves the tempo | |
| The platter still | | Free | heard at 0; creep absorbed | ignored | creep absorbed | creep absorbed |
| SHIFT held or cooling, and a turn | Scrub | Scrub | Scrub | Scrub; the spin ends | Scrub; the tempo stays | jumps the playhead |
| SHIFT's cool-down over | | | | | | Held, Bend or Free, by the touch and the mode |
| JOG MODE (the mode changes) | at the next touch | at the next touch | this hold goes on | at the next touch | this bend goes on | at the next touch |
| TEMPO RESET | D51 | D51 | D51 | D51 | ignored (a choice) | D51 |
| TEMPO slider | locked: ignored. Else it writes the tempo once it has caught it (D50, D53) | as Free | as Free | as Free | ignored: locked | as Free |
| VINYL SPEED ADJUST | never the deck's: the controls' (below). The times it sets reach the deck as settings | | | | | |
| Brake, start or scratch wind-down changed | from the next block, in every state | | | | | |
| PLAY pressed | the motor starts or brakes | as Free; the bend kept | the motor starts or brakes underneath, heard after the let-go | the spin aims at the motor's new speed | as Free | as Free |
| CUE pressed | ignored in every state: CUE comes with its own spec | | | | | |
| LOAD (the track ready) | the new track, at its first frame, stopped | Free | the hold goes on; the platter's place is the new track's first frame | the spin goes on, on the new track, aiming at nothing (stopped) | the bend goes on; the tempo and lock kept (D53) | the scrub goes on, from the first frame |
| Unload | as a load of nothing: the state goes on, nothing heard | | | | | |

TEMPO RESET's rule (D51): locked, it unlocks and the slider catches up to the tempo; else
with SHIFT down (not cooling, D53) it locks; else it sets the tempo to 0 and the slider
catches up from 0. With a hand on CDJ's top it is ignored (a choice: the lock would engage
again at once, D50, and a reset under a moving bend would fight the hand).

A key found down at a link's first reply, or the first after a gap, is a level and not a
press: PLAY, CUE, JOG MODE and TEMPO RESET do nothing then.

## The controls thread's state

What is not the platter. One `step` function, pure, the one writer of the controls' state,
fed by the power controller's link, the mixer's, the touch screen, the disk thread's lanes
and a drive's settings.

### SHIFT, the mode

| Piece | States | Rule |
|---|---|---|
| SHIFT, a deck | up; down; cooling until a time | down while held; let go, it cools for 0.5 s (D38), then is up. Published with the time of its last change, so the deck judges it on the same clock as its jog's replies. One function, `shifted(t)`, used by both threads |
| JOG MODE, a deck | VINYL, CDJ | toggled by a press, not by a level. VINYL at every start (N22) |

### The brake, start and scratch settings, and the knob

A deck's settings: the brake time, the start time (each 0 to 5 s, D41), the scratch
wind-down (D112, D117), the overlay's lock (D61), and BEAT (refused until a deck has a beat
grid, N24).

**The scratch wind-down is a turntable's** (D117). It is the time a let-go platter takes to
lose a speed of one: a record spun at twice its speed takes twice it to come back to the
tempo or to stop, a flick at 8 takes eight times it. It is a rate, as the brake and start
are, never a fixed time for the whole way. A wind-down of 0 is a let-go straight to the
motor's speed.

- VINYL SPEED ADJUST sets the brake; with SHIFT held or cooling, the start (D38); **with the
  jog's top held, the scratch wind-down** (D117: "a combo of holding scratch + the knob").
  The deck publishes its touch in its report, and the controls read it there; the hold
  the hand makes goes on as any hold (the gating table), so setting the wind-down is done
  with the record under the hand, as on a turntable.
- The knob is absolute, so after anything changes what it sets under it (the program's
  start, SHIFT over and back, an unlock, a preset, a drive's file) it is not caught: it sets
  nothing until its reading reaches or passes the value, then follows it (D54, D63; at the
  start, N1). While not caught the screen blinks its place (D63, in time with the panel,
  D64).
- A preset sets brake and start together and the knob catches up to it (D62; the values,
  N13). With a preset chosen, turning the knob still updates that time once caught (D65).
- The brake settings panel (the overlay) shows the scratch wind-down beside the brake and
  the start (D117), and pops out when the knob sets it, as for the brake.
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

Each deck's brake and start times, scratch wind-down and the overlay's lock, and the jogs' display
mode (D70). Written by the disk thread about 5 s after a hand's change (D63). A drive's file
is applied at the start only while no hand has changed anything. The tempo, its lock and
the mode are not kept.

## What is removed

None of the old jog, CDJ or per-reply code survives (D116). Nothing is kept as an adapter,
a compatibility path or a second route. Where an old abstraction does not fit, it is
replaced, and the replacement is named.

### Where the change goes deeper than the jog files

- **The deck's state.** The deck owns its transport from its own link, its tempo with the
  lock and the slider's catch-up, a motor separate from what is heard, and the platter's
  state. The `wheel` with its meanings goes.
- **The commands' shape.** The ring carries events only: load, unload, TEMPO RESET. PLAY,
  the tempo, the brake and start, and the jog leave it. Levels cross as a published
  `Surface`, so nothing is owed again when a ring is full.
- **What crosses between threads.** The deck reads its own link; the controls write it.
  PLAY moves from the controls to the deck. The report grows by the tempo's lock, the
  slider's catch-up and the platter's state, and the controls stop publishing a tempo.
- **The deck thread's turn** reads its jog's records and the surface before it takes its
  ring ([deck.md](deck.md), "The deck's thread's turn").
- **The control map** loses the jog's links: their bytes are read by the jog's own reply
  table, not as changes.

### By file

| File | What goes | Its replacement |
|---|---|---|
| `src/deck/engine/command.zig` | `Button`, `Meaning`, `Jog`, `Vinyl`; the `press`, `tempo`, `jog` and `vinyl` commands | `Command` is `load`, `unload`, `tempo_reset`. The `Surface` level is a new type beside it |
| `src/deck/engine/deck.zig` | `Wheel`, `Hand`, `Held`, `Nudge` and its window; `moved`; the `jog` arm of `next`; in `render`, the held platter's counts-per-block speed, the follow share and the nudge window; "let go: the motor takes the platter's step"; `tempo` as a bare number; `vinyl` | the deck's tempo (value, lock, slider), its settings, and the platter's state; the step of [deck.md](deck.md) |
| `src/deck/control/jog.zig` | the whole file: `Surface` with `turned`, `still`, `adjusting`, `held`; `Mode`; `Shift` | `control/surface.zig`: the mode and SHIFT, published |
| `src/deck/control/tempo.zig` | `Tempo` (value, lock, slider, catch-up, CDJ's `base` and `turned`, `take`, `turn`, `reset`) | the lock and catch-up rewritten on the deck; CDJ's turn has no successor in kind (the bend is the deck's, from the absolute count). Kept: `of`, the slider's reading as a tempo, which is not the jog's |
| `src/deck/control/step.zig` | the `jog`, `jog_touch` and `play` arms; CDJ's arm; `sendJog`, `restate`, `sendTempo`; the tick's end of a scrub; `State.tempo`; the deck commands for tempo, brake and start, jog and PLAY | a `step` for the power and mixer links, the touch screen, lanes and settings, whose effects are ring events and the published surface |
| `src/deck/control/brakes.zig` | `Brakes` | `control/settings.zig`: brake, start, scratch, the knob's catch-up with its dead band, the overlay. Kept: the knob's line from reading to milliseconds, and the presets |
| `src/deck/threads/Controls.zig` | reading the jogs; `Owed` (tempo, brake and start, jog); `Said.tempo`, `Said.tempo_locked` | a write-only open of each jog for its display |
| `src/deck/threads/deck.zig` | the turn's step 3 as the only input | the turn of [deck.md](deck.md) |
| `src/deck/links/control_map.zig` | the jog rows (PLAY, CUE, direction, touch, count, period); `Control.play`, `.jog`, `.jog_touch`; `Reads.jog_period` | `src/deck/jog/reply.zig`, the jog reply's one field table |
| `src/deck/config.zig` | `deck.jog.counts_a_turn` at 7,000; `nudge_window_blocks`; `follow`; `control.cdj_ppm_a_turn` (moves to the deck); the tick's scrub sentence | the numbers below |
| tests | the wheel's cases in `engine/deck.zig`, the jog and CDJ cases in `step.zig`, `jog.zig`'s, CDJ's in `tempo.zig`, the jog case of `tests/machine/far/controls_test.zig` | section [How it is checked](#how-it-is-checked) |

The new directory `src/deck/jog/` gets its row in AGENTS.md (areas `deck`, `links`, `far`)
in the change that adds it.

### The numbers in `config.zig`

| Number | Value | Source |
|---|---|---|
| `deck.jog.counts_a_turn` | 6,480 | stock's engine constant; checked by ten turns at the sitting |
| `deck.jog.counts_a_period` | 2 | stock; the sitting's log (2.006 and 1.999) |
| `deck.jog.period_tick_ps` | 1,920,000 | stock |
| `deck.jog.decay_after_ms` | 10 | stock. Its 3 ms re-send is not carried: the deck reads the same curve at each block |
| `deck.jog.still` | 0.05 of the record's speed | stock's player |
| `deck.jog.turn_frames` | 1.8 s at the arena's rate | D40, as now |
| `deck.jog.look_back_ms` | 2 | a choice, set at the sitting |
| `deck.jog.release_ms` | 25 | a choice (N25's value) |
| `deck.jog.grab_drop`, `grab_window_ms` | 25%, 20 | a choice, set from the coast measured at the sitting |
| `deck.jog.correction_ms`, `correction_most`, the dead band | 50, 3% of the record's speed, one count | a choice ([deck.md](deck.md)) |
| `deck.jog.nudge_ppm_a_turn_a_second`, `nudge_most_ppm` | as now | N4 |
| `deck.jog.scrub_turn_frames` | as now | N5 |
| `deck.jog.cdj_ppm_a_turn` | 50,000 | N3, moved from the controls |
| `deck.jog.records_a_turn` | 16 | a choice: a turn's bound; about 3 come a block |
| `control.scratch_default_ms` | 1,000 | a choice, until he sets his own (D112: "set once to preference"): a speed of one lost in a second, the feel of a light platter |
| `control.knob_dead_band` | 8 readings | a choice |
| `control.shift_cool_down_ms`, `overlay_hide_ms` | 500, 1,500 | D38, D62 |
| `deck.greatest_step` | 8 | N11; stock's player holds its speed at 8 too |

## How it is checked

### Pure tests

Every reply is made in the test with the field under test named; no captured bytes
(AGENTS.md).

| Of | Cases |
|---|---|
| The jog's reply | each field from a reply made with that field alone set: the count's two bytes, the period's, byte 6 as the sign, byte 7 as the touch, PLAY, CUE |
| The tracker | a period of 289 ticks with byte 6 clear is the record's speed forwards, and with it set backwards; 0 and ffff are no speed; ten turns forwards through the 16-bit wrap are 64,800 counts more; 10 ms with no reply begins stock's decay, and under 0.05 the speed is 0; the first reply has no movement and no speed; a gap in `seq` takes the nearer way; a link not answering zeroes the speed; a period after a turn-round is not believed until two counts go the same way; a time between two replies is answered in a line; past the newest, held within one count |
| The platter's state machine | every cell of the gating table; a spin carries the let-go's speed and winds to the motor's at the scratch rate, so a faster spin takes proportionally longer, and on a stopped deck it stops; a press during a spin takes the platter's speed at once, with no step in what is heard; a stopped deck turned before its switch is held from the first counts, its anchor exact; a hold by motion with no touch ends as a let-go when the platter goes still; a switch off for less than the release time does not let go; a flick past 8 is held at 8, the place given up and counted, and let go at 8; a load, PLAY and a pause during a hold |
| The deck's step | below, in [deck.md](deck.md): no warble on a steady drag with replies 1 ms ± 0.5 ms apart, 1 to 4 counts each; ten held turns are ten turns of the track to within a count; a resting hand that rocks the count 40 counts in a second leaves the deck still and silent, and in CDJ leaves the tempo where it was |
| The controls | SHIFT's cool-down; the knob's catch-up after the start, SHIFT, an unlock and a preset; its dead band; the overlay's show and hide; the scratch wind-down set by the knob with the jog's top held, and shown on the brake settings panel; a drive's settings; TEMPO RESET sent with SHIFT down, and not in its cool-down |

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

## Questions for Colin

1. **Should motion start a hold before the switch closes,** on a stopped deck and when
   catching a spin? On a turntable the record moves the moment a hand moves it; our touch is
   a pressure switch that closes 15 to 135 ms later. *Recommended: yes*, as a turntable
   behaves (section [Motion before the touch](#motion-before-the-touch)). The alternative is
   the switch alone, late everywhere.

## Choices that are not Colin's

New in this spec, each to stand until he says otherwise: the look-back of 2 ms; the release
time of 25 ms; a period believed only after two counts the same way; the braking hand's 25%
in 20 ms; the correction's 50 ms, 3% and one-count dead band; the place given up past 8;
JOG MODE read at the next touch; TEMPO RESET ignored with a hand on CDJ's top; the knob's
dead band of 8; the scratch wind-down's default of 1 s; the tempo's lock owned by the deck; 16
records a turn. N3, N4, N5, N11, N13, N15, N22 and N24 stand as listed in decisions.md. N6,
N7, N8 and N16 are replaced here. N2 is replaced: CDJ's tempo is the deck's.

## Decisions this rests on

D24, D26, D38, D39, D40, D41, D44, D45, D48, D50, D51, D52, D53, D54, D55, D56, D61, D62,
D63, D64, D65, D70, D111, D112, D114, D115, D116. C3 (who turns the wheel into a speed) is
open until Colin's review (D111); this spec puts all of it on the deck, as D45 and D55 do,
CDJ's tempo included.
