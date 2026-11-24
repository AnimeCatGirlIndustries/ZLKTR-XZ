# The jog's modes: a spec of each, proposed

A proposal, for Colin to read before any more of the wheel's code, by the deck thread's
session (what the deck does) with the controls' session (what the surface sends, and its
state), 2026-11-24. Once read and answered it becomes the
spec (`spec/deck.md` for the deck's half, the controls' spec for theirs) and this note is
removed. Ids are its own: `MQ` a question for Colin, each with a proposal, all of them
at [the end](#asked-of-colin-in-the-order-to-answer-them).

Colin, 2026-11-24, of where CDJ had gone: "I don't think I'm explaining the cdj it's temp +
bend. it's like speeding up and having the tempo pick up to it. let's make sure we have
specs for each mode." Of the modes, 2026-11-23: "vinyl/cdj, nudge just the rim, but
internally these are three distinct states. cdj mode is cumulative, in that it gets
progressively faster or slower. nudge is within a few percent. Scrub over rides, but touch
is preserved." His other answers are in [the jog's plan](jog-plan.md).

What is built, on the held branch `deck-wheel`: hold, nudge, scrub, the brake and the start,
each as its section says ("Built"). CDJ is not built: the branch's first CDJ (a bend held
until a reset) and its second (a tempo the controls summed) are both not what Colin means.

## The numbers the examples use

| | Value | From |
|---|---|---|
| A block | 128 frames, 2.9 ms; 345 a second | the device's period |
| Counts a turn | about 7,000 | the charting's estimate, to measure (JQ1) |
| A turn held | 79,380 frames, 1.8 s of the track | Colin: 33 1/3 rpm, "a setting, but 33.3 for now" |
| Nudge | 250,000 ppm for a turn a second, at most 40,000 (4%), read over 8 blocks (23 ms) | first values; the 4% from "within a few percent" |
| Scrub | 30 s of the track a turn: 189 frames, 4.3 ms, a count | a first value |
| CDJ's bend | 50,000 ppm (5%) a turn: 7 ppm a count | a first value |
| Brake and start | 0 to 5,000 ms each | Colin: "0-5" |

A speed below is the track's own times so much: 1.0 is as recorded, +2.5% is 1.025.

## Which mode the hand is in

The controls decide it from the surface and send it with each count (`jog { count, as }`).

| The surface | VINYL | CDJ |
|---|---|---|
| The top touched, turned or not | hold | CDJ |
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
| The brake and start | as the overlay has them: its lock, its presets and the knob's catch-up are the jog plan's "The brake and start overlay" (the controls' session's) |

### What the surface sends, in every mode

- Each reply of a jog's link whose count moved, as `jog { count, as }`, `as` the mode the
  hand is in at that reply (the touch, JOG MODE, SHIFT or its cool-down).
- A change of what the still wheel means, at once at the last count though the count did
  not move: the top touched or let go, JOG MODE pressed with the top held, a scrub's end.
- A link's first reply, or the first after lost replies, as what the still wheel means at
  that count: `free`, or `hold` or CDJ with a hand already on the top.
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
| TEMPO RESET | clears the tempo's adjustment (CDJ's, below); heard only once let go |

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
| TEMPO RESET | the tempo's adjustment cleared; the nudge goes on on top of what is left |

Example: at a tempo of 0, the rim turned a tenth of a turn a second (700 counts a second,
about 2 a block): a speed of 1.025 for as long as it turns, back to 1.0 within 23 ms of its
stopping. Turned at a fifth of a turn a second it asks for 5% and gets 4%: 1.04.

## CDJ (the top touched, CDJ mode)

Not built. Colin's words are the requirement: "temp + bend ... like speeding up and having the
tempo pick up to it", "cumulative, in that it gets progressively faster or slower", the bend
"holds until reset", and "tempo reset then clears it". What follows reads them as a bend the
hand builds, which the tempo then moves to meet, so the speed the hand made stays and is the
tempo's in the end.

| | |
|---|---|
| The hand | turns the top: each count adds to the bend, 7 ppm a count, clockwise faster |
| The surface sends | under MQ6: the top touched, `jog { last count, cdj }`; each count after, `cdj`; let go, `free`; JOG MODE pressed with the top held, the other mode's meaning at once. TEMPO RESET pressed, `press tempo_reset`; the slider's tempo alone, as now |
| The speed, block to block | the slider's tempo, the tempo's adjustment and the bend, summed: `slider + adjustment + bend`. While the hand turns, the speed changes as the bend does, sliding across each block |
| The tempo | picks up to the bend: each block a share of the bend moves into the adjustment, so the adjustment rises as the bend falls and the speed does not move while it does (MQ1, MQ2) |
| Held, and what clears it | the adjustment, until TEMPO RESET. Not a load, not a touch, not the slider (the slider moves its own share, and the adjustment stays on top of it: MQ13) |
| A cut | none from the hand. TEMPO RESET is a change of speed: MQ5 |
| TEMPO RESET | the adjustment and the bend are 0: the speed is the slider's tempo |

Example, with the tempo picking up over 1 s (MQ1): the slider at 0, the top turned a quarter
turn clockwise (1,750 counts) in 0.25 s. The speed rises to +1.25% under the hand: the deck
speeds up. Of that, the bend is about +1.1% and the tempo already +0.14%, picked up while
the hand turned. Let go, the speed stays at +1.25% while the tempo shown climbs to meet it: +0.8% after 1 s,
+1.1% after 2 s, +1.2% after 3 s, the bend going as it climbs. A second quarter turn, later,
adds as much again: +2.5%. The slider moved to +2% then plays at +4.5%. TEMPO RESET: +2%,
the slider's.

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
| TEMPO RESET | the tempo's adjustment cleared, as anywhere |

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
| TEMPO RESET | moves where a start goes, not a brake |

Example: a brake of 1,000 ms at a tempo of 0: the speed falls by 0.0029 a block for 345
blocks (1.0 s), the track moving 0.5 s while it does. At +8% it takes 1.08 s.

## Start (PLAY pressed on a stopped deck, and a hold let go)

Built.

| | |
|---|---|
| The hand | presses PLAY, or lets the platter go on a playing deck; the start's time is VINYL SPEED ADJUST with SHIFT (or in its cool-down), 0 to 5,000 ms, or a preset |
| The surface sends | as the brake's |
| The speed, block to block | rises in a straight line from where it is to the tempo's, as fast as a speed of 1.0 rises in the start's time |
| The tempo | untouched |
| Held, and what clears it | nothing held; PLAY again while it rises brakes from the speed it reached |
| A cut | none with a start time; with 0, the start is a cut, counted |
| TEMPO RESET | the tempo's change while playing goes at the start's rate too (MQ9) |

Example: a start of 500 ms: the speed rises from 0 to 1.0 in 172 blocks; at a tempo of +8%,
to 1.08 in 540 ms.

## TEMPO RESET in each mode

| Mode | What it does |
|---|---|
| Any | the tempo's adjustment and CDJ's bend are 0; the slider's tempo stays (MQ11) |
| Hold | heard once let go |
| Nudge | the nudge goes on, on top of the slider's tempo |
| CDJ | the bend and the adjustment are 0 |
| Scrub | nothing else |
| Brake, start | the speed they go to, or come from, is the slider's tempo |

## Asked of Colin, in the order to answer them

CDJ's first, as they decide what is built; then those that confirm what is built. Each is a
choice, the proposal first.

| | Question | Proposed | Or |
|---|---|---|---|
| MQ12 | CDJ's bend: the counts turned, summed, or the platter's speed while it turns | the counts summed ("cumulative", "holds until reset") | a bend only while the top moves, the tempo picking up to it meanwhile |
| MQ2 | As the tempo picks up, the bend goes into it and the speed holds; or the speed falls back as a nudge's does | the bend goes into the tempo, the speed held | the speed falls back, the tempo moving part way |
| MQ1 | How fast the tempo picks up to the bend | most of the way in about a second (63% in 1 s, 95% in 3 s), tuned by ear | another time; or at once, the tempo the bend |
| MQ3 | What letting go of the top does in CDJ | nothing of its own: the tempo goes on picking up | the pick-up waits for the hand to let go |
| MQ4 | How much a turn of the top adds | 5% a turn, tuned by ear | another rate |
| MQ13 | A move of the slider after CDJ has moved the tempo | keeps CDJ's difference on top, until TEMPO RESET | the slider takes over and the difference is gone |
| MQ11 | What TEMPO RESET clears | CDJ's difference only: the slider's tempo is where the slider is | the slider's too: 0% until the slider is moved |
| MQ5 | TEMPO RESET's change of speed | over the start time when one is set, at once when it is 0 | always at once |
| MQ6 | Where CDJ's bend and the tempo's adjustment are held | in the deck, beside the slider's tempo, so the speed never jumps between two threads; the controls send TEMPO RESET as a press | in the controls, summed into the tempo they send |
| MQ7 | CDJ's top turned on a stopped deck | nothing heard; the bend is still built | it moves the stopped deck, as a search |
| MQ9 | A change of the tempo while playing (the slider's) | over the start time when one is set, at once when it is 0 (as built) | always at once |
| MQ8 | What is heard while scrubbing | each jump, an exact cut, decided by ear (as built) | silence until the hand stops |
| MQ10 | The brake's and start's beat fractions and lock | with the grid; milliseconds until then | |
