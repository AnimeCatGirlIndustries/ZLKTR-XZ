# The jog: scratch, nudge, CDJ's tempo, scrub, brake and start, and the jog display

A short plan, by the controls session, 2026-11-23. J2 and J3 are built (the steps below);
the rest is a proposal.
The deck's half is the deck thread's session's ([deck-thread-plan.md](deck-thread-plan.md)),
which has taken it; the seam between the two is written here and in its plan in the same
words once agreed. Ids are its own: `J` a step, `JQ` a question for Colin.

Colin, 2026-11-23: "I would like to get jog wheel scratch wired up and working, this can
also land with braking and start. holding shift while adjusting the brake changes the start,
allow a 0.5 sec cool down on shift + pot/encoder controls, this might be the only one
though. the jog wheel is also going to need some state, is it in nudge, cdj or vinyl mode,
and then shift + jog encoder is track scrub. scratch needs to ensure it handles spins,
potentially slow movements, keep it's position and not drift, and this may require tuning.
Previous jog wheel captures off the stock jog wheel may capture the data sent to the jogs,
let's get the basics like track length. Rotation dial position, cue position, etc."

And his answers the same evening, his words, or the option he chose where so marked:

| Of | Answer |
|---|---|
| The modes | "vinyl/cdj, nudge just the rim, but internally these are three distinct states. cdj mode is cumulative, in that it gets progressively faster or slower. nudge is within a few percent. Scrub over rides, but touch is preserved." |
| CDJ mode's bend when the jog stops | holds until reset (option) |
| How CDJ fits, and what resets it (JQ2), 2026-11-24, to the coordinator | "I don't like the way the cdj module is architected, it should cleanly fit into the current abstractions and simply adjust the tempo. tempo reset then clears it. that's it." |
| Copied bytes in the jog display's and the idle frames (JQ3), the same day | "Yes, labelled as copied": each copied byte labelled as copied and not understood, until a capture explains it |
| The platter's scale | "this should be a setting, but 33.3 for now." A turn moves the track as a record at 33 1/3 rpm: 1.8 s |
| Brake and start | "0-5, but it should show a selector as well for 1/4 1/2 instant lock etc."; 1/4 and 1/2 are fractions of a beat at the track's tempo, instant a cut. What "lock" is he answered on 2026-11-24, to the screen's session: it locks the brake and start settings (the overlay below) |

## What the jog's link says

Charted at the sitting of 2026-11-23 (the controls plan's "The sitting's script"; the
charting probe's log, kept by xzii-services). Each jog has its own link; the same bytes on
both.

| Byte | Is | Standing |
|---|---|---|
| 4, bit 0x01 | PLAY | validated, bound |
| 5, bit 0x01 | CUE | validated, not bound |
| 6, bit 0x01 | the direction of the platter's last step: 1 counting down, 0 up | seen in every turn and in a platter rocked by one count |
| 7, bit 0x01 | the top touched | three touches each jog |
| 8 and 9 | the platter's place: a 16-bit count, high byte first, rising clockwise, wrapping | two quarter turns: about 1,720 to 1,750 counts a quarter; **the counts a turn are to measure** (JQ1) |
| 10 and 11 | a period: ff ff at rest, smaller as it turns faster | the vendor's published jog test; seen |

How often a jog replies: the links are gated (`board.links`, from the driver's table), and
the jog's board answers only when something on it changes, at least 1 ms apart. At the
sitting:
- rocked one count at a time, its replies were 13 to 90 ms apart;
- turned slowly, one count a reply about 1.9 ms apart (1.4 to 4);
- in the quarter turns, about 2.3 ms apart with about 2 counts a reply.

A fast spin is not charted; the floor allows 1,000 replies a second, several counts each. So
below about 345 counts a second, a moving rim leaves some of the deck's 2.9 ms blocks with no
count, and the deck's nudge is smoothed over a window on its side for that reason.

And on the power controller's link: SHIFT (left byte 11, right byte 23, 0x01), JOG MODE
(left 9, right 21, 0x08), VINYL SPEED ADJUST (left bytes 0 and 1, right 12 and 13, a 10-bit
word, 0 to about 1,023), TEMPO RESET (left 9, right 21, 0x80).

## The design

### One rule against drift

While the platter is the position (a scratch), the deck's place is its place when the hold
began plus the counts turned since, times the frames a count: never a speed summed over
time. A dropped or late reply loses a sample of the hand and nothing else; the next count is
absolute. The count's 16-bit wrap is read the nearer way. The deck's block moves in a line
from where it was to where the count says (the sinc engine's step that moves across a block,
S6), so slow movements are slow and a spin is held to the greatest step.

### The meanings of a jog's reply

The controls decide, from the mode, the touch, SHIFT and whether the count moved, what each
reply means, and send the deck the count with its meaning (the deck thread's `engine.Command`
case `jog: { count, as: Meaning }`):

| Meaning | When | What the deck does (its half) |
|---|---|---|
| `hold` | VINYL mode, the top touched | the place follows the platter: an anchor and the count |
| `nudge` | either mode, the top not touched, the count moving (the rim) | the step bent by the platter's speed, within a bound of config ("within a few percent"), gone when the rim stops |
| `scrub` | SHIFT held and the jog turned, in any mode | the place jumps by the counts turned times a scrub factor: an exact cut, counted |
| `free` | nobody on it, or CDJ mode's top touched | the count is noted, so the next meaning starts from where the platter is |

Scrub overrides; the touch is preserved: SHIFT let go with the top still touched goes back to
`hold`, anchored afresh at the deck's place then, so nothing jumps back.

CDJ mode is no meaning of the jog: its top touched and turned adjusts the deck's tempo
("cumulative ... progressively faster or slower"), through the one tempo the slider sets.
The controller holds each deck's tempo as two shares, the slider's and the jog's
(`control/tempo.zig`, `Tempo`): the jog's share is the counts turned in CDJ mode times
`config.control.cdj_ppm_a_turn` over the counts a turn, clockwise faster, and the deck is sent
their sum as `tempo`, held to the deck's limit. TEMPO RESET sets the jog's share to 0, and
nothing else clears it: not a load, not a let-go. The deck holds nothing of CDJ and is sent
`jog { count, .free }` meanwhile, so the next hold or scrub starts from where the platter is.
Agreed with the deck thread's session (its `deck-wheel` 5d9e474: no `Meaning.cdj`, no
`unbend`).

### The surface's state

The controller's (`control.step`), one union of inputs, as the rest of it:

| State | Moved by |
|---|---|
| The jog mode, each deck: `vinyl` or `cdj` | JOG MODE pressed toggles it |
| SHIFT held, each deck | SHIFT's bit |
| The cool-down | after SHIFT is let go, for 0.5 s a pot or encoder still takes its shifted meaning, so a hand leaving SHIFT a moment before the knob does not change the unshifted setting (Colin: "allow a 0.5 sec cool down on shift + pot/encoder controls, this might be the only one though"). A number of config |
| Brake and start, each deck | VINYL SPEED ADJUST sets the brake; with SHIFT (or in its cool-down) it sets the start. Each 0 to 5,000 ms (instant is 0, an exact cut as today), sent to the deck as `vinyl: { brake_ms, start_ms }`, a level |

The beat steps (1/4, 1/2 of a beat) need the track's tempo, which no deck has yet (no
grid): they come with the grid. What the screen shows of brake and start is the overlay below.

### The brake and start overlay: the seam with the screen

Colin's answers of 2026-11-24 are in the screen's plan ([ui-plan.md](ui-plan.md), "The brake
and start overlay"): two modes of the setting, time (0 to 5 s) and tempo sync (beats at the
track's tempo); a lock that freezes the settings and darkens the panel but its lock toggle;
one panel a deck, up while the knob is turned and gone a few seconds after. The seam was
agreed with the screen's session in both plans the same day (its "The seam, agreed"); the
controller's half, each a deck, written by `control.step` alone and published in the
thread's `Said`:

| Field | What | Moved by |
|---|---|---|
| `vinyl` | brake and start in milliseconds, as sent to the deck (J3) | the knob; with SHIFT or in its cool-down, the start |
| `mode` | `time` or `sync` | a touch on the panel's mode target. `sync` is refused until a deck has a grid; until then it is always `time`, and no beat fractions are held (the knob does not step through any) |
| `locked` | whether the settings are frozen | a touch on the lock target. While locked, the knob, with or without SHIFT, changes nothing and sends nothing |
| `knob` | `brake` or `start`: which the knob sets now | worked out at publish, from SHIFT and its cool-down against the clock |
| `shown_ns` | when the panel last began to show | an adjustment that finds it hidden or shrinking: `t - size(t) * pop`, so a panel caught on its way out grows back from where it is, and a gone one from `t` |
| `adjusted_ns` | the last adjustment: a knob turn, or a touch inside the whole panel | each adjustment |

Times are monotonic nanoseconds, the clock a reply's time and the draw thread's `litNs` are on.
The panel's size, 0 to 1, at `t` is `min((t - shown_ns) / pop, (adjusted_ns + hide + pop - t)
/ pop)`, held to 0 and 1: one function, in `src/deck/scene/targets.zig` beside the targets,
which the step calls for whether a target is live and the scene for the box (the scene eases
it; the step does not). `hide` (3 s) and `pop` (about 150 ms) are numbers of `config.control`
(`overlay_hide_ms`, `overlay_pop_ms`), added by whichever change lands first.

A touch is an input of the step: `touch: ?links.touch.Point`, the panel's pixel or let go,
read by the controls thread from the touch device in its ring. The targets are the screen's
table (`scene/targets.zig`, pure data importing only `config`: rectangles in the panel's
pixels and what each does), live only while that deck's panel is whole (size 1); while locked
the lock toggle is the only one. A touch-down on a live target is its action; a touch inside
the whole panel is an adjustment; any other touch is nothing to the overlay. Choosing the mode
and toggling the lock change the step's own state, which is published: they are not effects,
since no other thread carries them out.

When the grid comes, the beats go to the deck as beats, not as milliseconds worked out here:
the deck knows the track's tempo. `vinyl` is then `{ brake: Length, start: Length }` with
`Length` a union of milliseconds and beats, agreed with the deck thread's session then.

### The numbers

Each in `config`, with its source; the deck's in `config.deck.jog` (the deck thread's):

| Number | First value | From |
|---|---|---|
| Counts a turn | about 7,000 | an estimate from two quarter turns; **measured at the next sitting** (JQ1) |
| A turn, in the track's frames | 79,380: 1.8 s | Colin: 33 1/3 rpm |
| Nudge's bound | a few percent | Colin; a first value to tune |
| CDJ's tempo a turn (`config.control.cdj_ppm_a_turn`, 5%), scrub a count | first values | to tune by ear |
| The cool-down | 500 ms | Colin |
| Brake and start | 0 to 5,000 ms | Colin |

### The jog display

The frames the program writes to each jog's link. What is known of them is what xzii read
of the frames the stock software sent (xzii `docs/boards/xdj-xz/panel-protocol.md`, "Jog
playhead, cue and loop positions", "Jog display modes", "SLIP state"):

| Field | Understood |
|---|---|
| The status record (`21`), playhead (minutes, seconds, milliseconds), cue point (milliseconds), loop start and end, the display mode (frame byte 4) | yes: each its offset and meaning, positions below 18 s only |
| The track's length | **not charted** |
| The dial's position | **not charted**: whether the jog draws it from the playhead or is sent it is not known |
| Everything else of the frame (its header bytes, the second record) | **only copied**, not understood |

Copied bytes may stay, each labelled as copied and not understood (Colin, JQ3: "Yes,
labelled as copied"), until a capture explains them: a capture of the stock software's start
and a track loaded, on the jog links, the next trip's stock capture.

## Steps

| | Step | Shows it works | Needs |
|---|---|---|---|
| J1 | This note; the seam agreed with the deck thread's session in both plans | their word | **done**: `jog: { count, as }`, `vinyl: { brake_ms, start_ms }` (its `deck-wheel`); CDJ a tempo's share, no `unbend` (5d9e474) |
| J2 | The rows of the control map for the jog's CUE, direction, touch and place, and for SHIFT, JOG MODE, VINYL SPEED ADJUST and TEMPO RESET, as known bytes: the one decoder reads a jog's reply as it reads every other, and a row gets its control in the change that binds it (J3) | pure tests, bytes made in the test | **built** |
| J3 | The step: the jog mode, SHIFT and its cool-down, the meanings, brake and start; the thread sending `jog` and `vinyl` | pure tests; a far case turning a jog at the far end and a `jog` on the deck's ring | **built**: `control/jog.zig` (a deck's surface and what it means), the step's rules, the thread owing a `jog` and a `vinyl` again when a ring is full, as a tempo. A jog is sent at each count the decoder tells and at each change of what the still jog means; a scrub ends at the platter's next count or at the tick after SHIFT's cool-down. VINYL SPEED ADJUST is a line from 0 ms at its 0 to 5,000 at its top; which way the knob turns for longer is not known (the sitting did not note which stop is 0) |
| J4 | The deck's half | its own | the deck thread's session |
| J5 | At the unit: the counts a turn measured; scratch, spins, slow moves, nudge, CDJ, scrub, brake and start heard and tuned | Colin's ear | J3, J4; a trip |
| J6 | The jog display: the status record's fields written by name, the rest copied and labelled so | far cases; the jog's screen at the unit | the stock capture for the length and the dial |
| J7 | The overlay's half here: `mode`, `locked`, `knob`, `shown_ns`, `adjusted_ns` in the step and published; the touch device read in the thread's ring; a touch hit-tested against the screen's targets | pure tests on the step; with the screen's O3, a machine case with a touch at the emulator's controller reaching a target | the screen's `scene/targets.zig` (its O2) |

## Asked of Colin

| | Question | Proposed |
|---|---|---|
| JQ1 | The counts a turn, measured | at the next sitting: one slow whole turn each jog, a mark on the platter |
| JQ2 | What resets the CDJ bend | answered, Colin, 2026-11-24: CDJ only adjusts the tempo, and TEMPO RESET clears it; built |
| JQ3 | Whether the jog display's frames may carry bytes copied from what the stock software sent where they are not understood | answered, Colin, 2026-11-24: "Yes, labelled as copied" |
| JQ4 | A knob turned while locked: whether the overlay shows, darkened (the screen's OQ4) | yes, so the hand sees why nothing moved |
| JQ5 | The knob reads where it stands, so after an unlock, or after a change under SHIFT, its next turn takes the knob's place: a jump from the held value. Or it picks up only once it passes the held value (the screen's OQ5) | pick-up: the setting moves only once the knob has reached it, and the overlay shows the knob's place until then |
