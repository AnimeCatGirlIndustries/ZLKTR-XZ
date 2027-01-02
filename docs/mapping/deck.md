# A deck

Each deck has every control here but the ones of the centre, and its own
lights. [The panel](README.md) lists them, and says what a row's Status is.
What a press does is the definition's. Where a row of Actions is held by
step.zig, that holds the press sent to its deck as what it is, with SHIFT as
it stands, and Core's `src/deck/model.zig` holds what the deck then does.

## Actions

### Playing and cueing

| Reaches | Control | Gesture | Status | Carried by | Held by |
|---|---|---|---|---|---|
| spec:deck/play-pause#play | PLAY/PAUSE | a press, on a stopped deck | Built | [the jog][jog] | [reply.zig][reply] |
| spec:deck/play-pause#stop | PLAY/PAUSE | a press, on a playing deck | Built | [the jog][jog] | [reply.zig][reply] |
| spec:deck/cue#cue | CUE | a press | Built | [the jog][jog] | [reply.zig][reply] |
| spec:deck/cue#cue | CUE | kept up, on the cue point | Built | [the jog][jog] | [jog_test.zig][far jog] |
| spec:deck/cue#sound-play | CUE + PLAY/PAUSE | PLAY/PAUSE pressed while CUE is kept up | Built | [the jog][jog] | Core's `src/deck/model.zig` |
| Auto cue: on or off | TIME MODE/AUTO CUE | kept up for 1 s; with a deck's SHIFT down, for that deck alone | Proposed | [the mixer's reply][mixer] | |
| spec:deck/brake-start-lift#set-brake | VINYL SPEED ADJUST | turned | Built | [the erp controller's reply][erp] | [step.zig][step] |
| spec:deck/brake-start-lift#set-start | SHIFT + VINYL SPEED ADJUST | turned with SHIFT down | Built | [the erp controller's reply][erp] | [step.zig][step] |
| spec:deck/brake-start-lift#set-lift | JOG MODE + VINYL SPEED ADJUST | turned with JOG MODE down, whatever SHIFT does | Built | [the erp controller's reply][erp] | [step.zig][step] |
| spec:deck/brake-start-lift#choose-preset | A deck's panel | a touch on `IMMEDIATE`, `TURNTABLE` or `POWER OFF`, the panel put up by a touch on the deck's flank block or by a turn of VINYL SPEED ADJUST | Built | [a touch][touch] | [step.zig][step] |
| spec:deck/brake-start-lift#times-lock | A deck's panel | a touch on `LOCK` | Built | [a touch][touch] | [step.zig][step] |
| spec:deck/brake-start-lift#instant-start | SHIFT + SLIP | SLIP pressed with SHIFT down | Built | [the erp controller's reply][erp] | [step.zig][step] |
| spec:deck/quantize#switch | DECK QUANTIZE | a press | Built | [the mixer's reply][mixer] | [step.zig][step] |
| spec:deck/quantize#switch-one | SHIFT + DECK QUANTIZE | a press with that deck's SHIFT down | Proposed | [the mixer's reply][mixer] | |
| The lane's scale: more of the track, or less | The selector | turned, with the decks in sight: to the right, less | Proposed | [the mixer's reply][mixer] | |
| The lane's scale: more of the track, or less | A pointing device | its wheel turned, with the decks in sight: away from the hand, less | Proposed | [its reports][pointing] | |
| The time shown: played or remaining | TIME MODE/AUTO CUE | a press; with a deck's SHIFT down, for that deck alone | Proposed | [the mixer's reply][mixer] | |
| spec:deck/load#load | LOAD 1 | a press, with the browser on a file | Built | [the mixer's reply][mixer] | [controls_test.zig][far] |
| spec:deck/load#load | LOAD 2 | a press, with the browser on a file | Built | [the mixer's reply][mixer] | [controls_test.zig][far] |
| Instant doubles: the other deck's track, at its place | LOAD 1 | pressed twice | Proposed | [the mixer's reply][mixer] | |
| Instant doubles: the other deck's track, at its place | LOAD 2 | pressed twice | Proposed | [the mixer's reply][mixer] | |

### Loops

| Reaches | Control | Gesture | Status | Carried by | Held by |
|---|---|---|---|---|---|
| spec:deck/loop#loop-in | LOOP IN | a press, and kept up | Built | [the erp controller's reply][erp] | [step.zig][step] |
| spec:deck/loop#loop-restart | SHIFT + LOOP IN | a press with SHIFT down | Built | [the erp controller's reply][erp] | [step.zig][step] |
| spec:deck/loop#loop-out | LOOP OUT | a press | Built | [the erp controller's reply][erp] | [step.zig][step] |
| spec:deck/loop#adjust-which | LOOP IN + The jog's rim | turned while LOOP IN is kept up | Built | [the erp controller's reply][erp], [the jog][jog] | Core's `src/deck/model.zig` |
| spec:deck/loop#adjust-which | LOOP IN + The jog's top | turned while LOOP IN is kept up | Built | [the erp controller's reply][erp], [the jog][jog] | none |
| spec:deck/loop#adjust-which | LOOP OUT + The jog's rim | turned while LOOP OUT is kept up | Built | [the erp controller's reply][erp], [the jog][jog] | Core's `src/deck/model.zig` |
| spec:deck/loop#adjust-which | LOOP OUT + The jog's top | turned while LOOP OUT is kept up | Built | [the erp controller's reply][erp], [the jog][jog] | none |
| spec:deck/loop#reloop | RELOOP/EXIT | a press | Built | [the erp controller's reply][erp] | [step.zig][step] |
| spec:deck/loop#beat-loop | Pads 1 to 8 | a press, in BEAT LOOP: 1/4, 1/2, 1, 2, 4, 8, 16 and 32 beats | Built | [the erp controller's reply][erp] | [step.zig][step] |
| spec:deck/loop#four-beat | 4 BEAT | a press, and kept up | Built | [the erp controller's reply][erp] | [step.zig][step] |
| spec:deck/loop#halve | SHIFT + 4 BEAT | a press with SHIFT down | Built | [the erp controller's reply][erp] | [step.zig][step] |
| spec:deck/loop#loop-store | MEMORY | a press | Built | [the erp controller's reply][erp] | [step.zig][step] |
| spec:deck/loop#loop-call-previous | CUE/LOOP CALL, back | a press | Built | [the erp controller's reply][erp] | [step.zig][step] |
| spec:deck/loop#loop-call-next | CUE/LOOP CALL, on | a press | Built | [the erp controller's reply][erp] | [step.zig][step] |
| spec:deck/loop#loop-delete | DELETE | a press | Built | [the erp controller's reply][erp] | [step.zig][step] |
| spec:deck/kept-points#store-cue | MEMORY | a press, with no loop | Proposed | [the erp controller's reply][erp] | |
| spec:deck/kept-points#cue-previous | CUE/LOOP CALL, back | a press | Proposed | [the erp controller's reply][erp] | |
| spec:deck/kept-points#cue-next | CUE/LOOP CALL, on | a press | Proposed | [the erp controller's reply][erp] | |
| spec:deck/kept-points#delete-cue | DELETE | a press, on a cue point gone to | Proposed | [the erp controller's reply][erp] | |

### Moving through the track

| Reaches | Control | Gesture | Status | Carried by | Held by |
|---|---|---|---|---|---|
| spec:deck/slip#slip | SLIP | a press | Built | [the erp controller's reply][erp] | [step.zig][step] |
| spec:deck/reverse-rev-slip#reverse | REV | a press | Built | [the erp controller's reply][erp] | [step.zig][step] |
| spec:deck/reverse-rev-slip#reverse | REV | kept up, pressed with SLIP on and the deck playing forwards, for a rev slip | Built | [the erp controller's reply][erp] | [step.zig][step] |
| spec:deck/reverse-rev-slip#rev-slip | SHIFT + REV | kept up, pressed with SHIFT down | Built | [the erp controller's reply][erp] | [step.zig][step] |
| spec:deck/search#tap | SEARCH, back | a press let go within 330 ms | Built | [the erp controller's reply][erp] | [step.zig][step] |
| spec:deck/search#keep-up | SEARCH, back | kept up | Built | [the erp controller's reply][erp] | [step.zig][step] |
| spec:deck/search#tap | SEARCH, on | a press let go within 330 ms | Built | [the erp controller's reply][erp] | [step.zig][step] |
| spec:deck/search#keep-up | SEARCH, on | kept up | Built | [the erp controller's reply][erp] | [step.zig][step] |
| spec:deck/search#far-tap | SHIFT + SEARCH, back | a press let go within 330 ms, with SHIFT down as it comes up | Built | [the erp controller's reply][erp] | [step.zig][step] |
| spec:deck/search#far-tap | SHIFT + SEARCH, on | a press let go within 330 ms, with SHIFT down as it comes up | Built | [the erp controller's reply][erp] | [step.zig][step] |
| Search by the jog | SEARCH, back + The jog's rim | turned while the key is kept up | Proposed | [the erp controller's reply][erp], [the jog][jog] | |
| Search by the jog | SEARCH, back + The jog's top | turned while the key is kept up | Proposed | [the erp controller's reply][erp], [the jog][jog] | |
| Search by the jog | SEARCH, on + The jog's rim | turned while the key is kept up | Proposed | [the erp controller's reply][erp], [the jog][jog] | |
| Search by the jog | SEARCH, on + The jog's top | turned while the key is kept up | Proposed | [the erp controller's reply][erp], [the jog][jog] | |
| spec:deck/track-search#track-previous | TRACK SEARCH, back | a press, and kept up | Proposed | [the erp controller's reply][erp] | |
| spec:deck/track-search#track-next | TRACK SEARCH, on | a press, and kept up | Proposed | [the erp controller's reply][erp] | |
| Needle search | The decks | a touch on a deck's strip, the deck stopped or its record held | Proposed | [a touch][touch] | |

### The jog

| Reaches | Control | Gesture | Status | Carried by | Held by |
|---|---|---|---|---|---|
| spec:deck/jog#touch | The jog's top | a hand put on it | Built | [the jog][jog] | [jog_test.zig][far jog] |
| spec:deck/jog#let-go | The jog's top | the hand taken off it | Built | [the jog][jog] | [jog_test.zig][far jog] |
| spec:deck/jog#turn-held | The jog's top | turned with a hand on it | Built | [the jog][jog] | [jog_test.zig][far jog] |
| spec:deck/jog#turn-rim | The jog's rim | turned with no hand on the top | Built | [the jog][jog] | Core's `src/deck/model.zig` |
| spec:deck/jog#turn-through | SHIFT + The jog's rim | turned with SHIFT down | Built | [the erp controller's reply][erp], [the jog][jog] | Core's `src/deck/model.zig` |
| spec:deck/jog#turn-through | SHIFT + The jog's top | turned with SHIFT down | Built | [the erp controller's reply][erp], [the jog][jog] | none |
| The jog's weight: lighter or heavier | JOG ADJUST | turned | The hardware's | the jog itself; not told to the program | |
| The jog's second way: chosen | JOG MODE | a press | Proposed | [the erp controller's reply][erp] | |

### The pads

| Reaches | Control | Gesture | Status | Carried by | Held by |
|---|---|---|---|---|---|
| spec:deck/pads#choose-mode | HOT CUE | a press: hot cues | Built | [the erp controller's reply][erp] | [step.zig][step] |
| spec:deck/pads#choose-mode | BEAT LOOP | a press: loops of beats | Built | [the erp controller's reply][erp] | [step.zig][step] |
| spec:deck/pads#choose-mode | SLIP LOOP | a press: slip loops | Built | [the erp controller's reply][erp] | [step.zig][step] |
| spec:deck/pads#choose-mode | BEAT JUMP | a press: jumps of beats | Built | [the erp controller's reply][erp] | [step.zig][step] |
| spec:deck/kept-points#call-hot-cues | HOT CUE | a press, in its own mode | Proposed | [the erp controller's reply][erp] | |
| The beat grid shifted: its panel put up | The selector | kept up for 1 s, with the decks in sight | Proposed | [the mixer's reply][mixer] | |
| spec:deck/hot-cue#hot-cue | Pads 1 to 8 | a press, and kept up, in HOT CUE | Built | [the erp controller's reply][erp] | [controls_test.zig][far] |
| spec:deck/hot-cue#clear | SHIFT + Pads 1 to 8 | a press with SHIFT down, in HOT CUE | Built | [the erp controller's reply][erp] | [step.zig][step] |
| spec:deck/hot-cue#play-while-sounding | Pads 1 to 8 + PLAY/PAUSE | PLAY/PAUSE pressed while the pad sounds a stopped deck | Built | [the erp controller's reply][erp], [the jog][jog] | Core's `src/deck/model.zig` |
| spec:deck/slip#slip-loop | Pads 1 to 8 | kept up, in SLIP LOOP: 1/4, 1/2, 1, 2, 4, 8, 16 and 32 beats | Built | [the erp controller's reply][erp] | [step.zig][step] |
| spec:deck/beat-jump#jump | Pads 1 to 8 | a press, in BEAT JUMP: 1 back, 1 on, 2 back, 2 on, 4 back, 4 on, 8 back and 8 on | Built | [the erp controller's reply][erp] | [step.zig][step] |

### The tempo

| Reaches | Control | Gesture | Status | Carried by | Held by |
|---|---|---|---|---|---|
| spec:deck/tempo#slide | The TEMPO slider | moved: towards the top is slower, towards the DJ faster | Built | [the erp controller's reply][erp] | [controls_test.zig][far] |
| spec:deck/tempo#range-next | TEMPO RANGE | a press | Built | [the erp controller's reply][erp] | [controls_test.zig][far] |
| spec:deck/tempo#tempo-reset | TEMPO RESET | a press | Built | [the erp controller's reply][erp] | [step.zig][step] |
| spec:deck/tempo#tempo-lock | SHIFT + TEMPO RESET | a press with SHIFT down | Built | [the erp controller's reply][erp] | [step.zig][step] |
| Key lock: on or off | MASTER TEMPO | a press | Proposed | [the erp controller's reply][erp] | |
| spec:deck/sync#sync-switch | BEAT SYNC | a press, and no more kept up | Proposed | [the erp controller's reply][erp] | |
| spec:deck/sync#take-master | MASTER | a press | Proposed | [the erp controller's reply][erp] | |
| spec:deck/sync#choose-clock | The selector | `Follow` turned to, in the menu that a touch on the sync card opens | Proposed | [the mixer's reply][mixer], [a touch][touch] | |
| spec:deck/sync#choose-join | The selector | `Join by` turned to, in the menu that a touch on the sync card opens | Proposed | [the mixer's reply][mixer], [a touch][touch] | |
| spec:deck/sync#choose-slide | The selector | `Slide over` turned to, in the menu that a touch on the sync card opens | Proposed | [the mixer's reply][mixer], [a touch][touch] | |
| spec:deck/sync#global-tempo | The selector | `Global tempo` turned, in the menu that a touch on the sync card opens | Proposed | [the mixer's reply][mixer], [a touch][touch] | |
| spec:deck/sync#global-tap | The selector | `Tap` pushed, a push a tap, in the menu that a touch on the sync card opens | Proposed | [the mixer's reply][mixer], [a touch][touch] | |

## Indications

### Lights

What each blink's time is, is in [the numbers](#the-targets-numbers).

| Reaches | Shown by | Says | Status | Carried by | Held by |
|---|---|---|---|---|---|
| spec:deck/play-pause#shows-playing | PLAY/PAUSE's light | lit playing and through a load, blinking stopped, out with no track | Built | [the jog's frame][patterns] | [lights/root.zig][lights] |
| spec:deck/cue#shows-on-cue | CUE's light | lit playing and on the cue point, blinking stopped elsewhere, out with no track and through a load | Built | [the jog's frame][patterns] | [lights/root.zig][lights] |
| spec:deck/cue#shows-marked | LOOP IN's light | blinks for 1.5 s | Built | [the jog's frame][patterns] | [lights/root.zig][lights] |
| spec:deck/load#shows-loading | LOOP IN's light | blinks until the track is ready | Built | [the jog's frame][patterns] | [lights/root.zig][lights] |
| spec:deck/loop#shows-started | LOOP IN's light | blinks, LOOP OUT's light lit | Built | [the jog's frame][loop lights] | [lights/root.zig][lights] |
| spec:deck/loop#shows-looping | LOOP IN's light | blinks; lit in every state that has no blink of it here | Built | [the jog's frame][loop lights] | [lights/root.zig][lights] |
| spec:deck/loop#shows-looping | LOOP OUT's light | blinks with LOOP IN's; lit in every other state of the deck | Built | [the jog's frame][loop lights] | [lights/root.zig][lights] |
| spec:deck/loop#shows-looping | RELOOP/EXIT's light | blinks with LOOP IN's | Built | [the erp controller's state][shows] | [lights/root.zig][lights] |
| spec:deck/loop#shows-set | RELOOP/EXIT's light | lit | Built | [the erp controller's state][shows] | [lights/root.zig][lights] |
| spec:deck/slip#shows-slip | SLIP's light | lit | Built | [the erp controller's state][shows] | [lights/root.zig][lights] |
| spec:deck/slip#shows-away | SLIP's light | lit for the first half of each beat of the place underneath, and out for the second; where the track has no beat there, or the place stands still, it blinks by itself | Built | [the erp controller's state][shows] | [lights/root.zig][lights] |
| spec:deck/brake-start-lift#shows-instant | SLIP's light | turned over for a moment each second | Built | [the erp controller's state][shows] | Core's `src/deck/lights.zig` |
| spec:deck/reverse-rev-slip#shows-reverse | REV's light | lit | Built | [the erp controller's state][shows] | [lights/root.zig][lights] |
| spec:deck/reverse-rev-slip#shows-rev-slip | REV's light | lit | Built | [the erp controller's state][shows] | Core's `src/deck/lights.zig` |
| spec:deck/pads#shows-mode | The pad mode keys' lights | the chosen one full, the others dim: HOT CUE white, BEAT LOOP orange, SLIP LOOP blue, BEAT JUMP red | Built | [the erp controller's state][shows] | [deck_block.zig][block] |
| spec:deck/hot-cue#shows-set | The pads' lights | white, in HOT CUE; in the other three modes no hot cue is shown | Built | [the erp controller's state][shows] | [deck_block.zig][block]; out, Core's `src/deck/lights.zig` |
| Hot cues kept with a track: those a load put on the deck | The pads' lights | as any hot cue set | Built | [the erp controller's state][shows] | Core's `src/deck/lights.zig` |
| spec:deck/quantize#shows-on | DECK QUANTIZE's light | lit | Built | [a line of the SoC][lines] | [lights/root.zig][lights] |
| spec:deck/quantize#shows-on | DECK QUANTIZE's light | blinks while it is on for one deck alone | Proposed | [a line of the SoC][lines] | |
| spec:deck/pads#shows-pads-loop | The pads' lights | the pad whose loop plays blinks, in BEAT LOOP and SLIP LOOP; the rest out. In BEAT JUMP all stay out | Built | [the erp controller's state][shows] | Core's `src/deck/lights.zig` |
| spec:deck/tempo#shows-own-speed | TEMPO RESET's light | lit | Built | [the erp controller's state][erp lights] | [lights/root.zig][lights] |
| The time shown: the end of a track warned | The jog's ring | blinks in the last 30 s, unless a setting has that off; else lit | Built | [the jog's frame][who] | [lights/root.zig][lights] |
| Key lock: whether it is on | MASTER TEMPO's light | lit | Proposed | [the erp controller's state][erp lights] | |
| spec:deck/sync#shows-sync | BEAT SYNC's light | lit while the deck's sync is on, with a clock to follow or none | Proposed | [the erp controller's state][erp lights] | |
| spec:deck/sync#shows-start-waits | PLAY/PAUSE's light | as on a deck that plays | Proposed | [the erp controller's state][erp lights] | |
| spec:deck/sync#shows-master | MASTER's light | lit on the master deck | Proposed | [the erp controller's state][erp lights] | |
| The jog's second way: which way is chosen | The jog's VINYL light | as JOG MODE's | Proposed | [the jog's frame][who] | |
| The jog's second way: which way is chosen | JOG MODE's light | lit in the first | Proposed | [the erp controller's state][erp lights] | |

### The display

| Reaches | Shown by | Says | Status | Carried by | Held by |
|---|---|---|---|---|---|
| spec:deck/play-pause#shows-playing | The decks | `PLAY` or `PAUSE` on the band | Built | [the screen][band] | Core's `src/scene/decks.zig` |
| spec:deck/cue#shows-cue | The decks | a tick on the strip, a line on the lane, its time on the band | Built | [the screen][points] | Core's `src/scene/decks.zig` |
| spec:deck/hot-cue#shows-where | The decks | a tick on the strip, a line with its number on the lane | Built | [the screen][points] | [thread_test.zig][draw]; the number, Core's `src/scene/decks.zig` |
| spec:deck/loop#shows-started | The decks | the start's line on the lane | Built | [the screen][points] | Core's `src/scene/decks.zig` |
| spec:deck/loop#shows-set | The decks | its span and both its lines | Built | [the screen][points] | Core's `src/scene/decks.zig` |
| spec:deck/loop#shows-looping | The decks | its end's line twice as thick, its length on the band | Built | [the screen][points] | Core's `src/scene/decks.zig` |
| spec:deck/loop#shows-span | The decks | tinted on the strip and on the lane | Built | [the screen][points] | Core's `src/scene/decks.zig` |
| spec:deck/loop#shows-length | The decks | `LOOP 4 BEATS` or `LOOP 2.00 S` on the band, while it plays | Built | [the screen][points] | Core's `src/scene/decks.zig` |
| spec:deck/loop#shows-stored | The decks | tinted on the strip, two lines on the lane | Built | [the screen][points] | [thread_test.zig][draw] |
| spec:deck/kept-points#shows-stored-cues | The decks | as a stored loop's start | Proposed | the design's elements.md | |
| spec:deck/emergency-loop#shows-lost | The decks | not designed yet | Proposed | none | |
| spec:deck/beat-jump#shows-refused | The decks | a short word on that deck | Proposed | the design's elements.md | |
| spec:deck/hot-cue#shows-refused | The decks | a short word on that deck | Proposed | the design's elements.md | |
| spec:deck/loop#shows-refused | The decks | a short word on that deck | Proposed | the design's elements.md | |
| spec:deck/search#shows-refused | The decks | a short word on that deck | Proposed | the design's elements.md | |
| The time shown: the end of a track warned | The decks | its time blinks in the last 30 s | Proposed | the design's decks.md | |
| spec:deck/slip#shows-slip | The decks | `S` on the band | Built | [the screen][band] | Core's `src/scene/decks.zig` |
| spec:deck/quantize#shows-on | The decks | `Q` on the band | Built | [the screen][band] | Core's `src/scene/decks.zig` |
| spec:deck/pads#shows-mode | The decks | the mode's name on the band | Built | [the screen][band] | Core's `src/scene/decks.zig` |
| spec:deck/tempo#shows-tempo | The decks | in parts of a hundred, on the band | Built | [the screen][band] | Core's `src/scene/decks.zig` |
| spec:deck/tempo#shows-bpm | The decks | on the band | Built | [the screen][band] | Core's `src/scene/decks.zig` |
| spec:deck/jog#shows-place | The decks | the mark on the strip, the lane under the playhead's line | Built | [the screen][strip] | Core's `src/scene/decks.zig` |
| spec:deck/slip#shows-underneath | The decks | a second, fainter playhead on the strip and the lane | Proposed | the design's waveform.md | |
| spec:deck/track-search#shows-track | The decks | the track's name; `LOADING` while it is waited for | Proposed | [the screen][band] | |
| spec:deck/load#shows-loading | The decks | `LOADING` and its name, blinking | Built | [the screen][band] | Core's `src/scene/decks.zig` |
| spec:deck/load#shows-not-loaded | The decks | `NOT LOADED` and why | Built | [the screen][band] | Core's `src/scene/decks.zig` |
| spec:deck/brake-start-lift#shows-times | A deck's panel | on the flank block, always | Built | [the screen][panel] | Core's `src/scene/overlay.zig` |
| spec:deck/brake-start-lift#shows-set | A deck's panel | a bar under the time the knob sets; while it is not caught, where the knob stands, blinking in the time's place. For 1.5 s after the knob's last turn or the last touch | Built | [the screen][panel] | Core's `src/scene/overlay.zig`; the 1.5 s, its `overlay_times.zig` |
| spec:deck/brake-start-lift#shows-preset | A deck's panel | a bar under the preset | Built | [the screen][panel] | Core's `src/scene/overlay.zig` |
| spec:deck/brake-start-lift#shows-times-locked | A deck's panel | a bar under `LOCK`, the rest dark, the flank block too | Built | [the screen][panel] | Core's `src/scene/overlay.zig` |
| spec:deck/sync#shows-sync | The decks | the sign of a link on the track's card | Proposed | the design's decks.md | |
| spec:deck/sync#shows-no-clock | The decks | the same sign broken, and `No clock` while the deck plays | Proposed | the design's decks.md | |
| spec:deck/sync#shows-no-beats | The decks | `No grid` on the track's card, and `No beat grid` once, as BEAT SYNC is turned on | Proposed | the design's decks.md | |
| spec:deck/sync#shows-clock | The decks | the clock's name and its tempo on the sync card | Proposed | the design's decks.md | |
| spec:deck/sync#shows-join | The decks | a sign on the sync card, and the sync's menu | Proposed | the design's decks.md | |
| spec:deck/sync#shows-refused | The decks | a short word on that deck, for MASTER: `Load a track first` on an empty deck, `No beat grid` on a track without beats, `No beat grid yet` while they are still to come, `Start the deck first` on a stopped one | Proposed | the design's decks.md | |
| spec:deck/sync#shows-master | The decks | the master deck's name on the sync card, in `quiet` with the broken link while it does not play | Proposed | the design's decks.md | |
| spec:deck/sync#shows-start-waits | The decks | as a deck that plays | Proposed | the design's decks.md | |
| spec:deck/sync#shows-tempo-to-come | The decks | the tempo and its change, in their places, moving as the clock's do | Proposed | the design's decks.md | |
| spec:deck/beat-pulse#shows-place | The decks | the ring in the transport, the present segment lit | Proposed | the design's decks.md | |
| spec:deck/beat-pulse#shows-one | The decks | the ring's first segment in a colour of its own: whole where the one was said, else its outer quarter | Proposed | the design's decks.md | |
| spec:deck/beat-pulse#shows-groups | The decks | a tick outside the ring at each group | Proposed | the design's decks.md | |
| spec:deck/beat-pulse#shows-none | The decks | the ring not cut, and faint | Proposed | the design's decks.md | |

A refusal with no row here is proposed as a short word on its deck too, by the conventions'
`refused-is-shown`.

### A jog's display

The jog's own controller draws it from what it is sent, in the mode the menu
chooses: what each mode shows is not stated, and is learned by looking.

| Reaches | Shown by | Says | Status | Carried by | Held by |
|---|---|---|---|---|---|
| spec:deck/play-pause#shows-playing | A jog's display | cued, playing or paused | Built | [its frame][jog display] | [jog_view.zig][jog view] |
| spec:deck/cue#shows-cue | A jog's display | its time | Built | [its frame][jog display] | [jog_view.zig][jog view] |
| spec:deck/hot-cue#shows-where | A jog's display | each one's time, with no colour | Built | [its frame][jog display] | [controls_test.zig][far] |
| spec:deck/loop#shows-span | A jog's display | its two times | Built | [its frame][jog display] | [jog_view.zig][jog view] |
| spec:deck/slip#shows-slip | A jog's display | on or off | Built | [its frame][jog display] | [lights/root.zig][lights] |
| spec:deck/slip#shows-underneath | A jog's display | the place's time, while the deck is away | Built | [its frame][jog display] | [jog_view.zig][jog view] |
| spec:deck/tempo#shows-tempo | A jog's display | in parts of a hundred | Built | [its frame][jog display] | [jog_view.zig][jog view] |
| spec:deck/tempo#shows-bpm | A jog's display | to a tenth | Built | [its frame][jog display] | [jog_display.zig][jog frame] |
| spec:deck/tempo#shows-range | A jog's display | 6, 10, 16 or `WIDE` | Built | [its frame][jog display] | [jog_view.zig][jog view] |
| spec:deck/jog#shows-place | A jog's display | the playhead and the track's length | Built | [its frame][jog display] | [jog_view.zig][jog view] |

## Not on this target

| Definition | Why |
|---|---|
| spec:deck/quantize#shows-waits | proposed, and the design has no place for it |
| spec:deck/track-search#shows-in-list | proposed: the browser shows no list of a library |
| spec:deck/brake-start-lift#shows-start-unused | proposed, and the design has no place for it |
| spec:deck/jog#shows-held | proposed, and the design has no place for it |
| spec:deck/tempo#shows-locked | proposed, and the design has no place for it |
| spec:deck/tempo#shows-not-caught | proposed, and the design has no place for it |
| Fine placing | not in the first release. The same turn of the rim holds the record here |
| spec:deck/load#lock-loads | not built |
| spec:deck/samples#play-sample | proposed: by a pad; how the pads are put to samples is open |
| spec:deck/samples#stop-samples | proposed: on no control yet |
| spec:deck/samples#take-sample | proposed: SHIFT and its pad is recommended, and open |
| spec:deck/samples#sample-cue | proposed: by a pad, while a sample is on the record |
| spec:deck/samples#choose-sampler | proposed: on no control yet |
| spec:deck/samples#shows-sampler | proposed: the decks' screen has no place for it yet |
| spec:deck/samples#shows-places | proposed: by the pads' lights, with the actions |
| spec:deck/samples#shows-on-record | proposed: the decks' screen has no place for it yet |
| spec:deck/samples#shows-sample | proposed: the edit screen is not built |
| The active loop | not in the first release |
| The size of a quantize step | not in the first release: it is a whole beat |
| Auto play | not in the first release: a track's end stops the deck |

## Undefined

| Name | What is known | Carried by |
|---|---|---|
| TRACK SEARCH, back | kept up with the jog turned: the jog does what it does without it | [the erp controller's reply][erp] |
| TRACK SEARCH, on | the same | [the erp controller's reply][erp] |
| Pads 1 to 8 | pressed with SHIFT down in BEAT LOOP, SLIP LOOP or BEAT JUMP: the pad does what it does without it | [the erp controller's reply][erp] |

## The target's numbers

| Name | Value | Unit |
|---|---|---|
| The hold's time, of LOOP IN and 4 BEAT | 700 | ms |
| How long VINYL SPEED ADJUST goes on meaning what SHIFT or JOG MODE made of it, after the key is let go | 500 | ms |
| The stretch about the TEMPO slider's middle that asks exactly zero, either side | 96 | of the slider's 16,368 |
| The hand's speed | 0.25 | of the record's own |
| How long the platter is still before a hold by motion ends | 25 | ms |
| The most a nudge bends the speed | 4 | parts of a hundred |
| What a turn of the jog with SHIFT moves through the track | 30 | s |
| The longest brake, start or lift of VINYL SPEED ADJUST | 5,000 | ms |
| PLAY/PAUSE's blink on the cue point and stopped elsewhere, lit and then out | 500 | ms |
| CUE's blink stopped elsewhere, lit and then out | 250 | ms |
| LOOP IN's blink with a loop started, a cue marked or a track loading, and LOAD's with a track loading, lit and then out | 300 | ms |
| The blink of a loop that plays, lit and then out | 500 | ms |
| How long LOOP IN blinks after a cue is marked | 1,500 | ms |
| How often SLIP's light is turned over with instant start on | 1,000 | ms |
| SLIP's blink while the deck is away and no beat passes there, lit and then out | 250 | ms |
| How long it is turned over each time | 100 | ms |
| The blink of the jog's ring while a track runs out, lit and then out | 400 | ms |

[jog]: ../components/deck/spec/controls.md#the-jogs-reply
[erp]: ../components/deck/spec/links.md#read-36-bytes
[erp lights]: ../components/deck/spec/links.md#the-erp-controllers-lights
[mixer]: ../components/deck/spec/links.md#read-56-bytes
[who]: ../components/deck/spec/links.md#who-drives-which-light
[lines]: ../components/deck/spec/links.md#who-drives-which-light
[shows]: ../components/deck/spec/links.md#the-lights-module
[patterns]: ../components/deck/spec/links.md#the-patterns
[loop lights]: ../components/deck/spec/links.md#the-loops-lights
[touch]: ../components/deck/spec/screen.md#a-touch-in-order
[band]: ../components/deck/spec/screen.md#the-ground-the-side-columns-and-the-bands
[strip]: ../components/deck/spec/screen.md#the-overview-strip-and-the-scrolling-lane
[points]: ../components/deck/spec/screen.md#cues-and-loops
[panel]: ../components/deck/spec/screen.md#the-brake-start-and-lift-panel
[pointing]: ../components/deck/spec/controls.md#a-pointing-devices-reports
[jog display]: ../components/deck/spec/jog-display.md#the-frame
[step]: ../../src/deck/control/step.zig
[reply]: ../../src/devices/links/jog_reply.zig
[lights]: ../../src/deck/lights/root.zig
[block]: ../../src/devices/lights/deck_block.zig
[jog frame]: ../../src/devices/links/jog_display.zig
[jog view]: ../../src/deck/control/jog_view.zig
[far]: ../../tests/machine/far/controls_test.zig
[far jog]: ../../tests/machine/far/jog_test.zig
[draw]: ../../tests/machine/display/thread_test.zig
