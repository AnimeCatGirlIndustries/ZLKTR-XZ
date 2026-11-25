# The jog's modes: a spec of each, answered

> **Superseded** by [spec/controls.md](../spec/controls.md) and [spec/deck.md](../spec/deck.md) (D115, D116; drafts for Colin's reading, 2026-11-25). Kept as history: nothing below is to be built from.

By the deck thread's session (what the deck does) with the controls' session (what the
surface sends, and its state), 2026-11-24, and answered by Colin the same day, every
question (his choices and words [at the end](#decided-by-colin-2026-11-24)). When the
wheel's code lands it becomes the spec (`spec/deck.md` for the deck's half, the controls'
spec for theirs) and this note is removed.

Colin, 2026-11-24, of where CDJ had gone: "I don't think I'm explaining the cdj it's temp +
bend. it's like speeding up and having the tempo pick up to it. let's make sure we have
specs for each mode." Of the modes, 2026-11-23: "vinyl/cdj, nudge just the rim, but
internally these are three distinct states. cdj mode is cumulative, in that it gets
progressively faster or slower. nudge is within a few percent. Scrub over rides, but touch
is preserved." His other answers are in [the jog's plan](jog-plan.md).

What is built, on the branch `deck-wheel`: hold, nudge, scrub, the brake and the start, each
as its section says ("Built"), and every change of the tempo at once. CDJ's turn, the tempo
lock and TEMPO RESET are the controls' (`jog-step`, to be reworked to this).

## The numbers the examples use

| | Value | From |
|---|---|---|
| A block | 128 frames, 2.9 ms; 345 a second | the device's period |
| Counts a turn | about 7,000 | the charting's estimate, to measure (JQ1) |
| A turn held | 79,380 frames, 1.8 s of the track | Colin: 33 1/3 rpm, "a setting, but 33.3 for now" |
| Nudge | 250,000 ppm for a turn a second, at most 40,000 (4%), read over 8 blocks (23 ms) | first values; the 4% from "within a few percent" |
| Scrub | 30 s of the track a turn: 189 frames, 4.3 ms, a count | a first value |
| CDJ's turn | 50,000 ppm (5%) of the tempo a turn: 7 ppm a count | a first value (MQ4) |
| Brake and start | 0 to 5,000 ms each | Colin: "0-5" |

A speed below is the track's own times so much: 1.0 is as recorded, +2.5% is 1.025.

## Which mode the hand is in

The controls decide it from the surface and send it with each count (`jog { count, as }`).

| The surface | VINYL | CDJ |
|---|---|---|
| The top touched, turned or not | hold | CDJ: the tempo locked, and turned it moves the tempo |
| The top not touched, the rim turned | nudge | nudge |
| SHIFT held, the wheel turned (or in SHIFT's 0.5 s cool-down) | scrub | scrub |
| Nothing | free: the count noted | free |

JOG MODE toggles VINYL and CDJ. Scrub overrides; a top still touched when SHIFT is let go
goes back to hold or CDJ from where the deck is then, with no jump back ("touch is
preserved").

The surface's state, each deck's, written by the controls' step alone:

| | Is |
|---|---|
| The jog mode | VINYL at the start; JOG MODE pressed toggles it. Each deck its own, held over loads |
| SHIFT | up, down, or cooling until 0.5 s after it was let go; down and cooling are both held, for the wheel and for the knob |
| The touch | the top touched or not |
| The last `jog` sent | its count and meaning: what the still wheel's meaning is compared with |
| The tempo | the deck's one tempo, the last sent: the controls are its one writer |
| The tempo lock | on or off: on, the slider moves nothing ([below](#the-tempo-its-lock-and-tempo-reset)) |
| The brake and start | as the overlay has them: its lock, its presets and the knob's catch-up are the jog plan's "The brake and start overlay" (the controls' session's) |

### What the surface sends, in every mode

- Each reply of a jog's link whose count moved, as `jog { count, as }`, `as` the mode the
  hand is in at that reply (the touch, JOG MODE, SHIFT or its cool-down).
- A change of what the still wheel means, at once at the last count though the count did
  not move: the top touched or let go, JOG MODE pressed with the top held, a scrub's end.
- A link's first reply, or the first after lost replies, as what the still wheel means at
  that count: `free`, or `hold` with a hand already on the top (CDJ's top is `free` to the
  deck).
- Nothing while the count and the meaning stand. The board replies only on a change, at
  least 1 ms apart: about 1.9 ms a count turned slowly, 13 to 90 ms rocked a count at a
  time. A count missed is carried by the next, since the deck takes differences.
- A deck's ring with no room: the last `jog`, the last `vinyl` and the tempo are owed and
  sent at the controls' next tick (10 ms), so that a lost `free` after a hold never leaves
  the record held.

## Hold (VINYL, the top touched)

Built.

| | |
|---|---|
| The hand | is the record: where the platter is, the track is |
| The surface sends | the top touched: `jog { last count, hold }` at once, before it moves, so the record stops under the hand; each count after, `hold`; let go, `free` at the last count |
| The speed, block to block | the platter's own speed, plus 0.34 of the way still to the platter's place, so the deck settles on it with no overshoot (each block leaves 0.41 of what was left). Held to 8 either way |
| The tempo | untouched, and not heard while held |
| Held, and what clears it | the place: where the hold began plus every count since, summed whole, so a late or lost reply loses nothing and nothing drifts. Let go, the motor takes the hand's speed and goes from it to what the deck wants: on a playing deck the tempo's speed, over the start time; on a stopped deck nothing, over the brake time, so with a brake of 0 the record stays where the hand left it (at once when the time is 0) |
| A cut | none: every block's speed runs in a line from the last one's. Run back off the track's start, the deck rests on its first frame, its transport kept |
| TEMPO RESET | as anywhere ([below](#the-tempo-its-lock-and-tempo-reset)); a new tempo is heard once let go |

Example: the top held, then moved a quarter turn forward (1,750 counts) in 0.5 s: 0.45 s of
the track in 0.5 s, a speed of 0.90. Held still: within 5 blocks (15 ms) the deck is within
1.2% of the platter's place, then silent. Pulled back the quarter turn in 0.25 s: a speed of
-1.8, back to the frame it began on. A whole turn spun in 0.1 s asks for 18 and gets 8; the
deck falls 1 s of the track behind the hand and takes it up as the hand slows, since the
place is absolute. Let go with a start time of 500 ms after a pull at -1.8: the speed goes
from -1.8 to the tempo's in 1.4 s.

## Nudge (the rim, either mode)

Built.

| | |
|---|---|
| The hand | turns the rim, the top not touched |
| The surface sends | each count, with no touch and no SHIFT, `nudge`; nothing when the rim stops: the window ends the bend |
| The speed, block to block | the motor's speed bent by how fast the rim turns, read over the last 8 blocks: 250,000 ppm for a turn a second, at most 4% either way. A stopped deck is not bent into moving |
| The tempo | untouched |
| Held, and what clears it | nothing is held: the bend goes once the rim's last count is 8 blocks old (23 ms) |
| A cut | none: a block's speed slides while the bend moves |
| TEMPO RESET | as anywhere; the nudge goes on, on top of the tempo |

Example: at a tempo of 0, the rim turned a tenth of a turn a second (700 counts a second,
about 2 a block): a speed of 1.025 for as long as it turns, back to 1.0 within 23 ms of its
stopping. Turned at a fifth of a turn a second it asks for 5% and gets 4%: 1.04.

## CDJ (the top touched, CDJ mode)

The controls'. The deck holds nothing of it: to the deck the top is `free`, and what it
does is a tempo like any other. Colin: "temp + bend", the bend going into the tempo at
once, the speed held; "cumulative, in that it gets progressively faster or slower"; "tempo
lock should engage when a hand touches the top".

| | |
|---|---|
| The hand | touches the top, which locks the tempo; turns it, and each count moves the tempo 7 ppm, clockwise faster |
| The surface sends | the top touched: `jog { last count, free }`, and the lock is on in the controls; each count after, `free` to the deck, and the tempo moved by its counts sent as `tempo`, held to the tempo's limit; let go, nothing of its own (the lock stays on) |
| The speed, block to block | the tempo's, from the block after each `tempo`: an exact step each time, of 14 ppm at 2 counts a reply |
| The tempo | moved by the counts, summed, at once: it is the bend |
| Held, and what clears it | the tempo, as any tempo is; the lock, until TEMPO RESET is pressed (below) |
| A cut | none: a change of the tempo is an exact step, too small to hear count by count |
| TEMPO RESET | releases the lock (below) |

Example: the slider at +2%, the top touched: the lock is on. A quarter turn clockwise (1,750
counts) in 0.25 s: the tempo goes from +2% to +3.25% as the top turns, in steps of a reply,
and the deck's speed with it. Let go: +3.25%, the lock still on. The slider moved to +5%:
nothing, the slider is inactive. TEMPO RESET: the lock is off, the tempo still +3.25%, and
the slider takes it again once it is brought back to +3.25% (LQ2). TEMPO RESET once more:
0%, and the slider takes it again once it is brought to 0 (LQ4).

## Scrub (SHIFT and the wheel, either mode)

Built.

| | |
|---|---|
| The hand | turns the wheel with SHIFT held, touched or not |
| The surface sends | SHIFT held and a count moved: `scrub`, touched or not; a touch or let-go under SHIFT does not end it, nor does SHIFT let go for its 0.5 s cool-down. Then, at the next count or the tick after the cool-down (10 ms late at most), `hold` or CDJ with the top still touched, else `free` |
| The speed, block to block | unchanged: a playing deck plays on from where each jump left it, a stopped one stays stopped |
| The tempo | untouched |
| Held, and what clears it | nothing: each reply with a moved count jumps the position by its counts, held to the track's first frame and to just past its last |
| A cut | each jump, counted ("jumps" in the counts line); what is heard is MQ8 |
| TEMPO RESET | as anywhere |

Example: a tenth of a turn (700 counts) moves the position 3 s; at a reply every 2 ms of 2
counts, that is a jump of 8.6 ms of the track every 2 ms while it turns, each one a cut.

## Brake (PLAY pressed on a playing deck)

Built.

| | |
|---|---|
| The hand | presses PLAY; the brake's time is set by VINYL SPEED ADJUST, 0 to 5,000 ms, or a preset of the overlay |
| The surface sends | PLAY pressed (a change to down; a key found down after a gap is no press), `press play`. `vinyl { brake_ms, start_ms }` as a level when either changes: the knob's first reading, a turn once caught up, a preset. The knob moves nothing after SHIFT, its cool-down's end, an unlock or a preset until it reaches the value it sets (Colin: "cool down, and then catch up"); with the overlay's lock on it sends nothing |
| The speed, block to block | falls in a straight line to nothing, as fast as a speed of 1.0 falls in the brake's time; then still, the playhead kept |
| The tempo | untouched |
| Held, and what clears it | the transport says stopped at once; PLAY again while it falls starts from the speed it has reached |
| A cut | none with a brake time; with 0, the stop is a cut, counted |
| TEMPO RESET | a new tempo moves where a start or a let-go goes; a brake goes to nothing whatever the tempo |

Example: a brake of 1,000 ms at a tempo of 0: the speed falls by 0.0029 a block for 345
blocks (1.0 s), the track moving 0.5 s while it does. At +8% it takes 1.08 s.

## Start (PLAY pressed on a stopped deck, and a hold let go)

Built.

| | |
|---|---|
| The hand | presses PLAY, or lets the platter go on a playing deck; the start's time is VINYL SPEED ADJUST with SHIFT (or in its cool-down), 0 to 5,000 ms, or a preset |
| The surface sends | as the brake's |
| The speed, block to block | rises in a straight line from where it is to the tempo's, as fast as a speed of 1.0 rises in the start's time; a tempo changed meanwhile is where it goes, and once there a change of the tempo is at once |
| The tempo | untouched |
| Held, and what clears it | nothing held; PLAY again while it rises brakes from the speed it reached |
| A cut | none with a start time; with 0, the start is a cut, counted |
| TEMPO RESET | its new tempo is where the start goes |

Example: a start of 500 ms: the speed rises from 0 to 1.0 in 172 blocks; at a tempo of +8%,
to 1.08 in 540 ms.

## The tempo, its lock and TEMPO RESET

One tempo a deck, `Deck.tempo`, in the deck's report: the controls are its one writer,
through `tempo`, and the deck takes every change at once (Colin: "this all should be
working on the deck's tempo value, not cdj mode value or something"; "Always at once").

| Event | Unlocked | Locked |
|---|---|---|
| The slider moved | the tempo is the slider's | nothing |
| CDJ's top touched (CDJ mode only, LQ1) | the lock is on | |
| CDJ's top turned | | the tempo moved by its counts |
| TEMPO RESET pressed | the tempo is 0; the slider moves nothing until it reaches 0 (LQ4) | the lock is off; the tempo stays, and the slider moves nothing until it reaches it (LQ2) |
| SHIFT held and TEMPO RESET | the lock is on | the lock is off, as a press alone |
| TEMPO RESET in SHIFT's cool-down | as a press alone: the tempo is 0 (LQ5) | as a press alone: the lock is off |
| The top let go | nothing | nothing: the lock stays ("inactive until disabled") |
| A load | nothing | nothing: the lock and the tempo stay (LQ3) |

Colin: "the tempo reset is just the tempo lock toggle, normally tempo reset sets to zero,
shift + reset locks tempo, one click disables"; "tempo lock should engage when a hand
touches the top, the slider would be inactive until disabled".

At the deck, in every mode: a playing deck whose motor is at the tempo's speed is at the new
one from the next block, an exact step; a start, a brake or a platter let go goes on at its
own rate, to the new tempo or to nothing. A held platter, a nudge's bend and a scrub's jumps
are as their sections say, on top of whatever the tempo is.

## Decided by Colin, 2026-11-24

| | Question | His answer |
|---|---|---|
| MQ12 | CDJ's bend: the counts summed, or the platter's speed | the counts summed |
| MQ2 | The bend goes into the tempo, the speed held; or falls back | the bend goes into the tempo, the speed held |
| MQ1 | How fast the tempo picks up to the bend | at once: the tempo is the bend |
| MQ3 | What letting go of the top does | nothing of its own |
| MQ13 | A move of the slider after CDJ moved the tempo | "tempo lock should engage when a hand touches the top, the slider would be inactive until disabled" |
| MQ11 | What TEMPO RESET clears | "the tempo reset is just the tempo lock toggle, normally tempo reset sets to zero, shift + reset locks tempo, one click disables. this all should be working on the deck's tempo value, not cdj mode value or something." |
| MQ5, MQ9 | A change of the tempo while playing, TEMPO RESET's or the slider's | "Always at once." |
| MQ6 | Where CDJ is held | falls out: the tempo is one value, the deck's; the controls write it, with the lock, since the lock says which control may (both sessions, 2026-11-24) |
| MQ4, MQ7, MQ8, MQ10 | 5% a turn; nothing heard on a stopped deck; a scrub's jumps heard, exact; the beat fractions with the grid | as proposed |
| LQ1 | Does a touch on the top lock the tempo in VINYL too | no: CDJ only; in VINYL the touch holds the record (as proposed) |
| LQ2 | After an unlock, the slider standing elsewhere than the tempo | the slider catches up: it moves nothing until it reaches the tempo (as proposed) |
| LQ3 | Do the lock and the tempo hold over a load | yes (as proposed) |
| LQ4 | After TEMPO RESET sets 0, the slider standing elsewhere | the slider catches up from 0 (as proposed) |
| LQ5 | TEMPO RESET pressed in SHIFT's 0.5 s cool-down | a reset: a button needs SHIFT held (as proposed) |
