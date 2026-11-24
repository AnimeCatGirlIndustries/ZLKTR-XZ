# The jog's modes: a spec of each, proposed

A proposal, for Colin to read before any more of the wheel's code, by the deck thread's
session with the controls' session, 2026-11-24. Once read and answered it becomes the
spec (`spec/deck.md` for the deck's half, the controls' spec for theirs) and this note is
removed. Ids are its own: `MQ` a question for Colin, each with a proposal.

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

## Hold (VINYL, the top touched)

Built.

| | |
|---|---|
| The hand | is the record: where the platter is, the track is |
| The speed, block to block | the platter's own speed, plus 0.34 of the way still to the platter's place, so the deck settles on it with no overshoot (each block leaves 0.41 of what was left). Held to 8 either way |
| The tempo | untouched, and not heard while held |
| Held, and what clears it | the place: where the hold began plus every count since, summed whole, so a late or lost reply loses nothing and nothing drifts. Let go, the motor takes the hand's speed and goes from it to the tempo's over the start time (at once when 0) |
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
| The speed, block to block | the slider's tempo, the tempo's adjustment and the bend, summed: `slider + adjustment + bend`. While the hand turns, the speed changes as the bend does, sliding across each block |
| The tempo | picks up to the bend: each block a share of the bend moves into the adjustment, so the adjustment rises as the bend falls and the speed does not move while it does (MQ1, MQ2) |
| Held, and what clears it | the adjustment, until TEMPO RESET. Not a load, not a touch, not the slider (the slider moves its own share, and the adjustment stays on top of it: MQ13) |
| A cut | none from the hand. TEMPO RESET is a change of speed: MQ5 |
| TEMPO RESET | the adjustment and the bend are 0: the speed is the slider's tempo |

Example, with the tempo picking up over 1 s (MQ1): the slider at 0, the top turned a quarter
turn clockwise (1,750 counts) in 0.25 s. The bend rises to about +1.1% under the hand (a
little of it has already moved into the tempo), and the speed with it: the deck speeds up.
Let go, the speed stays at +1.25% while the tempo shown climbs to meet it: +0.8% after 1 s,
+1.1% after 2 s, +1.2% after 3 s, the bend going as it climbs. A second quarter turn, later,
adds as much again: +2.5%. The slider moved to +2% then plays at +4.5%. TEMPO RESET: +2%,
the slider's.

### Asked of Colin

| | Question | Proposed |
|---|---|---|
| MQ1 | How fast the tempo picks up to the bend | a share each block that moves it in about a second (it is 63% there after 1 s, 95% after 3 s), a number of config to tune by ear |
| MQ2 | Whether the bend goes as the tempo arrives, the speed held; or the speed returns as a nudge's does, the tempo moving only part way | the bend goes into the tempo, the speed held: what the hand made stays, as "holds until reset" says |
| MQ3 | What letting go does | nothing of its own: the tempo goes on picking up; a touch again adds to what is left of the bend |
| MQ4 | How much a turn adds | 5% a turn, a number of config to tune by ear; the adjustment held to the tempo's limit, ±100% with the slider |
| MQ5 | TEMPO RESET's change of speed: at once, or over the start time | over the start time when one is set, at once when it is 0, as every change of the tempo is today (below) |
| MQ6 | Where the bend and the adjustment are held | in the deck, beside the slider's tempo: the bend changes the speed block by block, and the tempo picking up must stay in step with it so the speed does not jump, which one thread does with no messages between two. The deck's report says the tempo with its adjustment, so the screen and the jog show it climbing. The controls send the slider's tempo as now and TEMPO RESET as a press |
| MQ7 | A stopped deck's top turned in CDJ mode | nothing heard: the bend is of the motor's speed, and a stopped motor has none; the bend is still built and picked up |
| MQ12 | Whether the bend is the counts turned, summed, or the platter's speed while it turns (a bend that is there only while the top moves, the tempo picking up to it meanwhile) | the counts summed: "cumulative ... progressively faster or slower" and "holds until reset" |
| MQ13 | Whether a move of the slider keeps the difference CDJ made, or the slider's tempo takes over and the adjustment is gone | kept: the slider moves its own share and the adjustment stays on top, until TEMPO RESET |

## Scrub (SHIFT and the wheel, either mode)

Built.

| | |
|---|---|
| The hand | turns the wheel with SHIFT held, touched or not |
| The speed, block to block | unchanged: a playing deck plays on from where each jump left it, a stopped one stays stopped |
| The tempo | untouched |
| Held, and what clears it | nothing: each reply with a moved count jumps the position by its counts, held to the track's first frame and to just past its last |
| A cut | each jump, counted ("jumps" in the counts line) |
| TEMPO RESET | the tempo's adjustment cleared, as anywhere |

Example: a tenth of a turn (700 counts) moves the position 3 s; at a reply every 2 ms of 2
counts, that is a jump of 8.6 ms of the track every 2 ms while it turns, each one a cut.

| | Question | Proposed |
|---|---|---|
| MQ8 | What is heard while scrubbing: the jumps, each a cut, or silence until the hand stops | the jumps, as built, decided by ear on the unit (cuts stay exact, counted) |

## Brake (PLAY pressed on a playing deck)

Built.

| | |
|---|---|
| The hand | presses PLAY; the brake's time is set by VINYL SPEED ADJUST, 0 to 5,000 ms |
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
| The hand | presses PLAY, or lets the platter go; the start's time is VINYL SPEED ADJUST with SHIFT (or in its cool-down), 0 to 5,000 ms |
| The speed, block to block | rises in a straight line from where it is to the tempo's, as fast as a speed of 1.0 rises in the start's time |
| The tempo | untouched |
| Held, and what clears it | nothing held; PLAY again while it rises brakes from the speed it reached |
| A cut | none with a start time; with 0, the start is a cut, counted |
| TEMPO RESET | the tempo's change while playing goes at the start's rate too (MQ9) |

Example: a start of 500 ms: the speed rises from 0 to 1.0 in 172 blocks; at a tempo of +8%,
to 1.08 in 540 ms.

| | Question | Proposed |
|---|---|---|
| MQ9 | A change of the tempo while playing, the slider's or TEMPO RESET's, goes to its new speed at the start's rate when a start time is set (as built), or always at once | as built: with a start time it glides, with none it is exact |
| MQ10 | The beat fractions (1/4, 1/2) and lock | with the grid, as Colin said; until then milliseconds |

## TEMPO RESET in each mode

| Mode | What it does |
|---|---|
| Any | the tempo's adjustment and CDJ's bend are 0; the slider's tempo stays (MQ11) |
| Hold | heard once let go |
| Nudge | the nudge goes on, on top of the slider's tempo |
| CDJ | the bend and the adjustment are 0 |
| Scrub | nothing else |
| Brake, start | the speed they go to, or come from, is the slider's tempo |

| | Question | Proposed |
|---|---|---|
| MQ11 | Whether TEMPO RESET also sets aside the slider's own tempo (a deck at 0% until the slider is moved), or clears only CDJ's adjustment | only CDJ's adjustment, as "tempo reset then clears it" says; the slider's tempo is where the slider is |
