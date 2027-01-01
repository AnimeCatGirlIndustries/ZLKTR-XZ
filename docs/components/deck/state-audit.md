# Deck state audit

The rule: a deck owns its state, each piece is defined once, nothing else
manages it, and every message is applied in the order it happened; the
track a deck has is what its lane holds, looked at once a turn before them.

The rule holds in part. Core's `Deck` owns the transport, playhead, cue,
loop, tempo value and platter, and SHIFT, the loop key held, the vinyl
times, SLIP and QUANTIZE, each changed only by an event on the deck's
ring, applied in the order sent (step 1 of the remediation). The deck holds
its loop keys and times their holds (step 4) and owns its pad mode and the
pads it holds (step 5), and changes its track's marks itself (step 6). The deck thread keeps the marks beside the deck and reads the file's. A jog reply and a ring's event are
applied by their times within a turn (step 3). The lights are
worked out from a 10 ms sample of the deck's report.

Read at XZ `92acd57` and Core `b428cf0`: the findings say the code as it
was there. Step 1 is built on the branch state after that; what it closed,
and what of finding 1 remains, is under the remediation's table. Every
other finding stands. Findings come from the code
paths; no scenario below was reproduced on the emulator or the unit. The
remediation is in the last section and its Core side is specified in
Core's `docs/spec/deck-engine.md`.

## Findings

### 1. Messages are applied by channel, not in order

A deck's turn (`threads/deck.zig`) takes four channels in a fixed order:

| Order | Channel | Carrier | Applied as it happened |
|---|---|---|---|
| 1 | Track marks | Published value, polled | Polled |
| 2 | Jog replies: platter, PLAY, CUE | The deck's own descriptor, at most 16 a turn | In order, each with its time, but always before 3 and 4 |
| 3 | Surface: SHIFT, SLIP, QUANTIZE, loop key held, slider, brake, start and lift | Published level, read once a turn, applied if its generation moved | No. Latest wins. Two changes inside one turn collapse. A torn read skips it for the turn |
| 4 | Commands: load, loop keys, pads, TEMPO RESET | Ring of 64, at most 16 popped a turn; 16 more kept by the sender and re-sent on its 10 ms tick; past that dropped and counted | In order within the ring, with no time |

Consequences:

| Case | What the deck does |
|---|---|
| SHIFT down, LOOP IN, SHIFT up handled by the controls in one wake | `loop_in` reads the sampled `shift`, now false: IN ADJUST begins where SHIFT+IN should cut to the loop's start |
| LOOP IN, then SHIFT, inside one turn | Applied as SHIFT+IN: the surface goes before the commands |
| Slider moved, then TEMPO RESET, inside one turn | The slider is always applied first, whatever the order was |
| SHIFT pressed and the jog turned inside one turn | The turn is applied under the old SHIFT |
| A command kept for a full ring | Arrives up to a tick late; the levels are never queued and overtake it |
| Ring and kept list both full | A press is dropped; its let-go is still sent |

SHIFT has two carriers. `tempo_reset`, `hot_cue` and `four_beat` carry
SHIFT as it stood at the press. `loop_in` and the jog read the sampled
level.

### 2. State owned outside the deck

| State | Owner today | How the deck gets it | Shown from |
|---|---|---|---|
| SLIP on | Controls (`control/step.zig`, toggled there) | Surface copy | The controls' copy: the screen and the jog's light can show a state the deck has not applied |
| QUANTIZE on | Controls, machine-wide, with preferences | Surface copy | The controls' copy |
| SHIFT, loop key held | Controls | Surface copy, and a flag on three commands | Nowhere |
| Slider tempo and its reading count | Was the controls' (`control/deck_controls.zig`), as a tempo. The slider's event is its place since step 9, and the tempo the deck's alone | Was a surface copy. The slider's own event since step 1 | The deck's report |
| Tempo range | Was a controls constant, ±10%. The deck's since step 9 | Was folded into the slider's value. TEMPO RANGE's own event since | Was a copied constant on the jog display. The deck's report since |
| Brake, start, lift | Controls and preferences | Surface copy, narrowed from 32 to 16 bits | The controls' overlay |
| Pad mode, pads held | Was the controls'. The deck's since step 5 | Was never: the controls translated a pad into a command by mode. The pads' and mode keys' own events since | Was the controls' copy. The deck's report since |
| 4 BEAT and LOOP IN hold timers | Was the controls', due on the 10 ms tick. The deck's since step 4 | Was `loop_double`, `loop_in_held` commands. The keys' own events since | Nowhere |
| "Is the deck looping" | Was a copy in the controls, read from the report each tick. Gone since step 4 | It decided what a held 4 BEAT means | n/a |
| Hot cues, stored loops, edits | Was the deck thread's `Track`: the model returned an edit and the thread had to apply it before the next event. The deck's since step 6: `next` changes the marks | Passed into `next` | Points published by the thread |
| Tracker and PLAY/CUE key levels | The deck thread's `Jog`, passed beside the deck | Passed into `next` | The report (touch only) |
| Lights and their blink start times | Controls (`threads/Controls.zig`, the lights' value of `lights/root.zig`) | n/a | Recomputed from tick samples |
| Stream fade and start | The thread. Were carried as `fade` and `start` in Core's `Command`, which the model ignored; told outside the ring since step 10 | n/a | n/a |
| Which track the deck has | Was the controls' too (`asked`, `holds`), beside the lane's and the deck's. The deck's alone, taken from its lane | Was `load` and `unload` events from the controls. The lane's published word since | The deck's report (`View.of`) |

Defects that follow:

| Defect | Case |
|---|---|
| Stale copy decides an action (closed by step 4) | 4 BEAT pressed on a deck not looping, RELOOP/EXIT at 300 ms with the key still down: at 700 ms `loop_double` was sent and applied to the loop that was exited. A loop that began under one tick before the press was doubled at the press and again at 700 ms |
| Two derivations disagree | The jog display shows "cued" when the frame equals the cue. The model also requires no fraction of a frame; stopped on the cue's frame with a fraction, CUE moves the cue where the display promised a preview |
| A second caller diverges silently (closed by step 6) | Any caller of `next` that does not apply the returned edit plays stale marks. The turn is composed four times: the deck thread, the jog replay, and Core's and this program's test renders |
| Light timing follows the sample | A loop made and left inside 10 ms never blinks; a blink's phase starts at the tick, not at the event |

### 3. State the deck owns and reports to nobody

The report carries none of: CUE or pad preview, a waiting quantized jump,
a loop end being adjusted, tempo locked, slider caught, the platter's
state. A CUE preview shows as "playing". The lock cannot be shown. A
comment in `threads/Controls.zig` says lock and caught are in the report;
they are not.

### 4. One concept, several types

| Concept | Definitions |
|---|---|
| Loop | Core model, report, scene, jog display record, jog view, trace, resampler: 7 |
| Transport | Core model, jog display record, jog view, and two booleans: 5 |
| Tempo | Core model, report, scene, jog display record (16-bit), trace: 5 |
| Hot cue set | Core marks, report points, scene, jog display record, draw thread, controls: 6 |
| Vinyl times | Core `Times`, `Kept`, the surface's fields, the deck's `Settings`: 4 |
| Surface | Core `Surface`, the trace's restatement, the controls' `Deck`: 3 |
| Key held | Two in the model, bitmasks in the controls: 3 |
| Pad mode | Controls and scene, bridged by name: 2 |

A new loop state means editing at least six types. The trace and the jog
replay restate Core's `Surface` and `Command` by hand.

### 5. Earlier refactors that did not land

| Work | State | Bearing |
|---|---|---|
| Tracker and platter to Core | Landed. No copy remains here. `spec/controls.md` still lists it as open | None |
| Deck model (`next`, `step`, `after`) to Core | Landed for the model. The turn, block, report, marks and trace stayed here | The model moved; ownership did not |
| Decks read their own jog; controls publish a surface value | Landed. It is the origin of the once-a-turn surface copy | Created finding 1 |
| The surface proposal: three seams, one view model, a lights model, six phases | Never built or agreed. Its nine listed defects are all still present; `control/step.zig` has grown since | Would have removed findings 2 to 4 on the controls side |
| CDJ jog mode (a top touch locks the tempo, counts add to the deck's tempo) | Built before the jog rebuild of 2026-11-25 and lost in it. `spec/controls.md` says it does not exist | Tempo ownership: it was to act on the deck's one tempo value |
| Knob readings and settings in the log | Built, held, never landed | None |
| Platter easing past the newest reply; jog command times | Superseded by Core's tracker; dropped | None |
| Foundation plan stages 1, 3 to 8 | Not started. Of stage 2, the ten key rows landed | Stages 1, 2 and 4 are this remediation |

## Remediation

One rule decides each item: the deck's state is Core's `Deck`, an input
is one event in one ordered stream, and a reader gets one view.

| Step | Change | Removes | Closes |
|---|---|---|---|
| 1 | One input stream a deck. `Surface` goes. SHIFT, a loop key down and up, the slider, each vinyl time, SLIP and QUANTIZE become events on the deck's ring, sent in the order the controls read them. The deck owns SLIP and QUANTIZE and turns them over itself. SHIFT comes off the three commands that carry it | Core `sent.Surface`, `next(.surface)`; here `control/deck_controls.zig`'s published level, the trace's `u` line, the per-turn surface read | Finding 1 except the jog's order; SLIP, QUANTIZE, SHIFT in finding 2 |
| 2 | One overload rule: the sender's kept list goes; the ring is sized for the worst burst, a full ring drops the event and counts it, and the deck releases every held key when it is told events were lost | `Owed` | The lost-press case |
| 3 | Jog replies and ring events merged by time inside the turn. Ring events carry the time the controls read them | — | The jog's order in finding 1 |
| 4 | Key holds in the model: 4 BEAT and LOOP IN go down and up with times; the deck decides what a hold means from its own loop state | The controls' hold timers, `loop_double` and `loop_in_held` as sent commands, the `looping` copy | The stale-copy defects |
| 5 | Pad modes in the deck: the controls send pad n down and up and the mode key; the deck knows its mode | The controls' pad translation and synthesised let-goes | Pad state in finding 2 |
| 6 | Marks inside the deck's state: `next` applies its own edits | `Track.applied` and the returned edit | The silent-divergence defect |
| 7 | One `View` from Core a turn, holding the deck's state that something shows or says, "on cue" among it; a field joins it with its first reader. The report, the screen and the jog display read it. The duplicate types go | The types of finding 4; the screen's and jog's own derivations | Findings 3 and 4 |
| 8 | Lights as a function of the view and the event's time, in Core | The controls' `Lit` and blink times | Light timing |
| 9 | Tempo range and tempo owned by the deck: the slider event is a position, the range is deck state | The two range constants | Range in finding 2 |
| 10 | `fade` and `start` leave Core's `Command`; PLAY and CUE become transport events from any source | — | Lifecycle in finding 2 |

Built: step 1. A deck is sent events and nothing else
([deck.md](spec/deck.md), "What a deck is sent, and what it reads"; Core's
`docs/spec/deck.md`, "One stream of events").

| Of | Closed by step 1 | Remains |
|---|---|---|
| Finding 1 | channel 3: no level is published, sampled or collapsed. SHIFT against LOOP IN, the slider against TEMPO RESET and a level overtaking a kept command are applied in the order sent. SHIFT has one carrier, the deck's own field | the jog's order and event times: a jog reply is applied before the ring's events of its turn, so SHIFT pressed and the jog turned inside one turn stands (step 3). The lost press with the ring and the kept list both full (step 2) |
| Finding 2 | SLIP and QUANTIZE are the deck's, shown and kept from its report; SHIFT and the loop key held reach the deck as events; the slider's reading count is gone | every other row. The vinyl times are still edited by the controls and narrowed to 16 bits in their events |
| Finding 4 | Core's `Surface` and the trace's restatement of it | the rest |

Built: step 2. One rule for a full ring ([deck.md](spec/deck.md), "A full
ring"): the event is dropped and counted with every one after it, and once
the ring has room the deck is sent `released` and every level as it stands.
The controls keep no list beside the ring; `Owed` and `owed_events` are
gone.
A key's press dropped did nothing: the lost-press case is closed as a rule,
since no held key outlives it and no level stays wrong. `fade` and `start`
were dropped as any event was, until step 10 took them off the ring.

Built: step 9, the range. The tempo's range is the deck's: one of Core's
ranges (the settings row `tempo.range`: 6, 10, 16 and 50 parts a hundred, a deck
beginning at 10, the owner's choice), each deck its own, changed by TEMPO
RANGE's event alone. The slider's event is where the slider stands, and the
deck makes it a tempo over its range; a change of range moves a tempo the
slider writes at once. The controls hold no range and the jog display copies
none: the display's range and what a drive keeps are read from the deck's
report, and a deck is never sent its own range back
([deck.md](spec/deck.md), "The tempo"). Not built:
master tempo, which needs a resampler that holds pitch; the key is known and
bound to nothing. The screen draws no range. Checked on the emulator at the
links' far end; the key's row and what the jog draws for 8 and 50 are not
seen at the unit.

Open, QUANTIZE after an overflow: a deck that lost events is sent
`quantize_kept` as the left deck last reported it. A press that toggled the
left deck while the right deck's ring was full, with the levels sent before
the controls read the left deck's new report, leaves the right deck at the
old value, and the next press keeps the two apart. The tempo's range does
not share this: no deck is sent its own range back.

Built: step 10, in part. `fade` and `start` are no longer cases of Core's
`Command` and do not ride the deck's ring: the owner of the machine's state
sets them in one atomic byte of the deck thread's shared state, which the
thread reads once a turn, so a full ring cannot drop a stop. The machine's
re-telling of `fade` at every tick is gone with its reason. The trace says
the thread's phase at each change, in place of the two command lines. Not built: PLAY
and CUE as events from any source. They reach the deck in its jog's reply
only, and no other sender exists yet; an event joins with its first sender.

Built: step 8, for the four lights the program writes (PLAY, CUE, LOOP IN
and LOOP OUT, in the jog's byte 6). Their rules are Core's `deck.lights`:
one state a deck, given the view at each tick, and one function of that
state and a time. The controls' `Lit`, their five timing fields and the
jog view's `litOf`, `lightsOf` and `cueMarked` are gone; the blink times
stay in this program's configuration. A test runs 2,910 ticks of a deck's
states through the rules as they were and through Core's and compares byte
6 three times a tick: the same. One difference outside that sequence: a cue
point moved by less than a millisecond now counts as moved, since Core
compares frames where the jog view compared milliseconds. The patterns
remain candidates: none has been looked at on the unit. The pads' and the
other keys' lights are not built and wait for the chart sitting.

Built: step 7. The report holds Core's `View` (`Deck.view`), the one
definition of what a deck shows, holding only fields something reads; the thread adds its device's clock, the
last block's step, the touch and its phase. The report's own loop type and
its copies of the deck's fields are gone, as are the jog view's own on-cue
rule (it disagreed with the deck's by a part of a frame), its loop state
type, and the SLIP and QUANTIZE the controls republished for the screen.
The report is 104 bytes, from 96. Still several types: the scene's and the
jog display's records of a loop, a transport and a tempo, which are what
those drawings and that wire take, made from the view in one place each.

Built: step 6. The track's marks are the deck's: Core's `next` takes them
to change, makes a point set or cleared and a loop kept in them, empties
them at a load and an unload, and fills them from the file's marks when the
thread sends those as an event. The returned edit, the thread's `applied`
edit and its emptying of the marks are gone, so the thread and the tests'
renders cannot hold different marks after the same events. The file's marks
are taken once a load and leave every point the deck set or cleared as the
deck left it. The replay holds no marks: a trace has none, and it replays no
event that reads them. The
marks stay beside the deck, not inside its 240 bytes: they are about 3 KiB
and a deck is copied at every event.

Built: step 5. The pad mode is the deck's (Core's `Deck.pads`), said in
its report, which the screen reads. The controls send a pad down, a pad up
and a mode's key, and keep no mode and no record of which pads are down:
their translation of a pad by mode, their let-gos made up at a mode change
and `Controls.Said.pads` are gone, with Core's events `hot_cue`,
`hot_cue_up`, `beat_loop`, `beat_jump`, `slip_loop` and `slip_loop_up`.
The deck lets go the pads it holds when its mode changes.

Built: step 4. The deck holds LOOP IN and LOOP OUT from their press to
their let-go, keeps 4 BEAT's hold while it waits, and times the holds from
its turns' wakes (Core's
`Deck.holds` and `Event.wake`). The controls' `Held` timers, their copy of
whether a deck loops, the `adjust` and `loop_in_held` events and the
`loop_double` sent from a timer are gone. Both stale-copy cases are closed:
the deck knows at the press whether it loops, and a hold is of the loop
its press made: it ends when the deck leaves that loop. The keys are let go
at a load and an unload, a hold not made within twice its time lapses, and
a hold is told its wake only by a turn that emptied the ring. Core's
`loop_halve` and `loop_double`, which nothing sent, are removed. The trace
says a hold the deck made (`h`), and a replay follows the trace's blocks
from there, as after any event that reads the grid.

Built: step 3. Each event on a deck's ring carries the time what it says
happened: the driver's time of the record a control changed in, on the clock
a jog reply's time is on. A deck's turn learns its jog's records and its
ring's events by those times, the earlier first
([deck.md](spec/deck.md), "The deck's thread's turn"). SHIFT pressed and the
jog turned inside one turn are applied as they happened. The limit that
stands: an event its sender delivers a turn after a jog reply of a later
time is applied after that reply; nothing a turn has applied is undone.
The order is tested as a pure function (`deck_phase.learnt`) and the
machine cases are its regression: no case forces a record and an event into
one turn of the emulator's machine, which would be a race. The turn's cost
is not measured: the measuring program's times mean nothing on the emulator
and it has not been run on the unit with this change. Its reads of the jog
are as before, one in a turn with no reply waiting.

Each step
lands in Core first; each consumer then takes that commit in its `build.zig.zon` and is tested.
Each is checked on the emulator at the links' far end before the unit.

Steps 6 to 10 are stages 1 to 4 of the
[foundation plan](foundation-plan.md); steps 1 to 5 precede its stage 1.
