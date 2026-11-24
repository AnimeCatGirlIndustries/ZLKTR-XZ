# The jog's interface: one data model in and out, and the jog display

A plan, by the jog interface's session, 2026-11-24. A proposal: nothing in it is built. It
takes the jog plan's J6 ([jog-plan.md](jog-plan.md)) and writes down what the jog plan's J2
to J4 already hold, so that the jog has one data model from its link's reply to the
frame written back. Ids are its own: `JD` a step, `JDQ` a question for Colin.

Colin, 2026-11-23, to this session: "We need to make sure there is a common data model,
well define state map controlled used tagged enums and switch statements ... constant time
and constant memory usage across hot paths, never block or allocate on hot paths, prefer
the stack over the heap ... the encoder and touch information (and anything else), and
either there is the background image, but also the information displayed on the screen
depending on the mode (this also changes how the images are displayed). There is track
length, title, key? tempo slide? etc."

## Where the jog stands, 2026-11-24

| Part | Where | Standing |
|---|---|---|
| The reply's rows: CUE, direction, touch, place; SHIFT, JOG MODE, VINYL SPEED ADJUST, TEMPO RESET (J2) | branch `jog-decode`, `links/control_map.zig` | built, not merged; rows `charted`, bound to nothing |
| The deck's half: `Command.jog`, `vinyl`, `unbend`; the wheel, the motor, the slide (J4) | branch `deck-wheel` | built, not merged |
| The controller's half: the mode, SHIFT and its cool-down, the meanings (J3) | branch `jog-step` (both of the above merged in, nothing of its own yet) | the controls' session's, in work |
| What is written to a jog's link | `links/idle_frames.zig`: one frame copied from the middle of a stock session, written once at the open | nothing written by name |

So the half that is not started is the frame the jog is sent. It is this plan's.

## What the stock captures say the jog is sent

Offsets in the 148-byte frame in the driver's order (the stock buffer with each group of
four bytes reversed), as xzii's `docs/boards/xdj-xz/panel-protocol.md` counts them. The
documented rows are in that file and are not repeated here. These are the ones it lacks.
They were read on 2026-11-24 from xzii's captures on its branch `bench/jog-display-capture`
(`unit/bench/jog-display-20261117/`, `-20261118/`, and that branch's `.tmp/`). The tracks
were prepared by xzii's own tool, with the tempo and the length known for each. Every row
is a **candidate**: it is matched against the prepared tracks in one or two captures, with
no held-out repeat.

### The status record (`21`)

| Offset | Width | Reads as | Evidence |
|---:|---:|---|---|
| 27 | 4 | the track's length: minutes, seconds, then milliseconds as a little-endian u16, the playhead's encoding; zero with no track | three tracks: 5:19.713, 3:37.191 and 3:40.291 against their prepared lengths. 5:19.713 checked by this session in the left deck's load capture |
| 31 | 1 | 1 with a track loaded | the same captures |
| 33 | 1 | the track's tempo, whole BPM; 0 with no track | 83, 120, 105 against the prepared 83, 120 and 105. 83 checked by this session |
| 34 | 1 | the tempo's hundredths, perhaps BCD | one value: `30` with the right slider just off its centre |
| 35 | 2 | the TEMPO slider's offset, perhaps hundredths of a percent | one value, `19 00` (+0.25%), which agrees with the playhead running 0.2 to 0.25% fast. Sign and scale not confirmed, and doubtful: at the cold start of 2026-11-24, at rest, the left jog was sent `ee e9` and the right `7d 00`, which as hundredths of a percent would be -56.50% and +1.25% |
| 50 | 2 | the whole BPM again, then a byte not known (9, 6, 2 in three tracks); `99 95` with no track | the same three tracks |
| 59 | 2 | little-endian: the low 12 bits the BPM times ten, the top four 5; `99 59` with no track | 830, 1200, 1050. 830 checked by this session |
| 14 | 1 | the transport: `0c` paused at the cue, `08` playing, `0a` paused elsewhere; +`01` with SLIP | against PLAY and CUE pressed in the same capture |
| 15 | 1 | bit 1 toggles about every quarter second: a blink | |
| 21 | 1 | `5e` no track, `de` and `fe` with one | |
| 70 | 1 | 1, then 2 once a cue is set | |

There is no field for the dial: during playback nothing moves but the playheads, the cue
copies, the sequence numbers and the blink. The jog draws its dial and the time remaining
from the playhead and the length. That is inferred, not shown.

### The records sent at a load

At a load the stock program sends five one-fragment records before the status takes up
again: `2d` and `30`, all zeros in every capture; `3f`, whose first four data bytes are the
length in the status record's encoding, sent once without the milliseconds and once with;
then the `2c` (strip) clear and the `33` (artwork) clear. The left jog went on cycling `3f`,
`21`, `2d` and `30` with zero data, the status about a tenth of its frames, for reasons not
known.

### The header and the second record

| Offset | Seen |
|---|---|
| 0 | `02` in the first frames of a start, then `00` |
| 4 | the display mode (documented) |
| 5 | `22`, or `21` in one day's captures |
| 6 | `00`, then `0c` once the stock start has set up; then bit 0 toggling every half second on both jogs (`0e`/`0f`) |
| 7 | `80`, then `83` at set-up; +`04` with SLIP, bit 0 blinking |
| 76 | the second record's header, `01 c0` |
| 78 | the frame counter, big endian (the program stamps it today; the driver is to) |
| 80 | the side again: `10` left, `20` right |
| 82, 83, 84 | `20`, `01`, `01`; SLIP +`01` at 82, 84 blinking with SLIP |
| 93, 94 | `7f 7f`, set in the same start phase as header bytes 6 and 7 |
| 95 to 143 | zero in every capture |

### What no capture holds

The title, the artist, the key, hot cues, beats and phrases: none of them appears in any
record sent to an XZ jog. If the XZ's jog shows any of them it is through a record no
capture holds, so they are the main screen's, which is the screen's session's
([ui-plan.md](ui-plan.md)). Also missing: a playhead past a minute or past 18 s, so the
widths and the rollover are unmeasured; a slider moved with a track loaded; MASTER TEMPO or
TEMPO RANGE pressed.

## The data model, end to end

One path from the reply to the frame, each type with one owner and a switch over every
case. The types in **bold** are this plan's; the others are built on the branches named
above, or are the controls' session's J3.

```
jog reply ─▶ control_map.Decoder ─▶ Change ─▶ control.step(State) ─▶ Effect.deck ─▶ engine.Command ─▶ deck thread
                                                   │                                                     │
                                                   │ State.surface[deck]                         engine.Report (published)
                                                   ▼                                                     │
                                     **jog_display.View** ◀────────── controls thread's tick reads ──────┘
                                                   │
                                     **jog_display.Sender.next** ─▶ [148]u8 ─▶ Link.write (non-blocking)
```

### Coming in (J2, J3, J4, as built or proposed there)

| Type | Owner | Cases |
|---|---|---|
| `control_map.Control` | links | a union over `board.Deck`; the jog's cases arrive with J3: `jog_place`, `jog_touch`, `cue`, `shift`, `jog_mode`, `vinyl_adjust`, `tempo_reset` |
| `control.State.surface[deck]` (J3) | the controller, written by `step` alone | proposed: `mode: JogMode` (`vinyl`, `cdj`); `shift: Shift`, a union of `up`, `held` and `cooling: u64` (the time the cool-down ends); `touched: bool`; `count: ?u16`; `vinyl: engine.Vinyl` |
| `engine.Meaning` | the deck's command | `free`, `hold`, `nudge`, `cdj`, `scrub`: decided from the surface by one switch in `step` |
| `engine.Command` | the deck's command | `load`, `unload`, `press`, `tempo`, `jog`, `vinyl`, `unbend` |
| `engine.Report` | the deck, once a block | the load, the position, the step, the transport, the length, the tempo |

The deck's `Wheel` is a union over `Meaning`. The deck's session took this from this plan on
2026-11-24 (`deck-wheel`, c28112f): `Wheel = { count, hand: Hand, bent, nudge }`, with
`Hand = union(Meaning) { free, hold: Held, nudge, cdj, scrub }`. Each meaning's payload is
made afresh in the one switch that enters it, so a field is never read in a meaning where
it is stale. `bent` and the nudge's window sit beside `hand`, because both outlive a
meaning.

What the report gives the display, the deck's session, 2026-11-24:

| Field | Is | The display's use |
|---|---|---|
| `at`, `frames` | the position and the length, in the arena's frames | turned into `Ms` on the controls thread |
| `transport` | `stopped` or `playing` | with the cue, the display's `Transport` |
| `tempo` | parts a million | the slider's offset, `tempo / 100` hundredths of a percent |
| `step` | the speed heard, the wheel and the brake in it | not used; there if a mode wants the heard speed |
| the cue, the loop, SLIP, the BPM | each absent until it exists | the status record's fields, `none` until then |

At the cue or away from it is not a case of the deck's transport. It is `at` compared with
the cue point while `stopped`, as at the end is `at` compared with `frames` (the deck's
rule: a position is a fact, not a case; zlktr-core's review, R15). The display's own
`Transport` exists only for the jog's byte, and the controls thread derives it from the
report.

### Going out (this plan)

`links/jog_display.zig`, pure, beside the control map. It knows the frame and nothing
else of the program.

| Type | Is |
|---|---|
| `Mode` | `enum(u8) { info, simple, artwork }`: the jog display's mode. Its byte on the wire comes from one switch (`02`, `12`, `22`), never from the enum's own number |
| `Transport` | `enum { empty, cued, playing, paused }`: its byte from one switch (`08` with no track, as the stock program sends it; `0c`, `08`, `0a`), and SLIP added when that exists. Derived by the controls thread from the report: `cued` is `stopped` with `at` at the cue point |
| `Ms` | a time in milliseconds, `u32`, and its two encodings: the minute, second and millisecond form of the playhead, length and `3f`; the three-byte form of the cue and the loop |
| `View` | what the jog is to show, one deck: the deck's tempo (its one tempo, which the slider or CDJ's turn moves) in hundredths of a percent, and `Track = union(enum) { empty, loaded: Loaded }`, where `Loaded` holds the load's number (a new number is a new track), the transport, the playhead, the length, the cue or none, the loop or none, and the track's BPM in hundredths or none. Made by the controls thread from the deck's report and its own state, by value. The mode is not in it: it is given to `frame` |
| `Record` | a record number and a `Body`: `union(enum) { status: View, zeros_2d, zeros_30, length: ?Ms, strip_clear, artwork_clear }`, what one frame carries in its first record. Each case is written by one function, by name, its kind byte from one switch |
| `Sender` | the state of what has been sent, one jog: `At = union(enum) { empty, changing: Change, round: Round }`. `next(view) Record` says what goes in the next frame, in the stock program's order: with no track a status every frame; at a load `2d`, `30`, an empty `3f`, the strip and the artwork cleared; while a track is held rounds of the status, `2d`, `30` and `3f`, the `3f` carrying the length in the first round. Artwork and strip runs join it as cases with JD5 and JD6. Fixed-size; nothing queued |
| `frame(record, side, mode, out: *[148]u8)` | the frame: header, the record, the second record, and the check (stamped here until the kernel's `mculink.tx-fields`, then not) |

Bytes whose meaning is not known (header 0 to 7 bar the mode, second record 82 to 94,
status 15 to 21, 51, 72 and 73) are named constants, each labelled as copied from what the
stock program sent and not understood, with what was seen, until a capture explains it
(JDQ1, answered).

### Where it runs, and the hot path

The jog's link has one owner, the controls thread, which already reads the replies (J3).
So the frame is written there too, and no deck thread touches the link:

| Rule | How |
|---|---|
| One write a reply | each jog reply that wakes the thread gives at most one frame written to that jog. The jog asks about once a millisecond, so a 310-fragment artwork takes about a third of a second |
| Never blocks | the write is non-blocking: one refused because the last still waits is counted, and the next reply brings the next frame. Nothing is lost, because the frame is made again from the view |
| Constant time, no allocation | `next` and `frame` are bounded work on a `[148]u8` on the stack. The view is copied by value from the report the thread already reads on its tick |
| Constant memory | the strip is 4,201 bytes a deck and the artwork at most `config` bytes a deck (xzii's plan had 32 KiB; 17,958 is the largest seen). Each is a fixed buffer filled away from this path and read by generation, as the arena is |
| The deck's threads | untouched: they publish their report as today, and the jog adds nothing to their turn |

The strip and the artwork are made off this path: the strip from the overview that
`waveform/overview.zig` makes at a load, resampled to 600 columns; the artwork as the bytes
of a JPEG the files session has found in the right form (the program never encodes or
decodes a JPEG, as xzii decided). Both are the files session's to fill and this plan's to
read.

## Steps

| | Step | Shows it works | Needs |
|---|---|---|---|
| JD1 | This note; its seams agreed with the controls' session (where the frame is written, `View` from its state), the deck's (the report's fields: **agreed** 2026-11-24), the files' (the strip and artwork buffers) and the screen's (who sets the mode) | their word | |
| JD2 | `links/jog_display.zig`: `Ms` and its encodings, `Record`, `frame`; the status record written by name. **Built**, branch `jog-display`: the captured frame rebuilt byte for byte but for header byte 6 and status byte 51, two copied bytes that move by themselves | pure tests with the bytes made in the test and each field named; the left deck's loaded status frame from the capture kept as the one witness, rebuilt from its `View` byte for byte | the jog modes' spec (below), for what `View` takes of the controller |
| JD3 | `Sender`: the load sequence, the round, a new load midway through starting again, a track let go. **Built** for all but the artwork and strip runs, which come with JD5 and JD6 | pure tests: every edge of the sender's union | JD2 |
| JD4 | **Built**, branch `jog-write`: the controls thread writes a frame each time a jog's node says the last has gone out (`EPOLLOUT`), up to `config.control.jog_frames_a_tick` (four in 10 ms, the stock pace) a tick, from the view made from each deck's report at the start and on each tick (`control/jog_view.zig`); a refused write is kept and sent first next. Replies alone could not pace it: a still platter gives none. A jog's device removed while its write poll waits, and added again: the link is opened again on a tick, read and written (a `far` case). A frame left waiting by an earlier writer stands across opens, so the first write after an open waits for one transfer. Planned as: the controls thread writes a frame at each jog reply, from the view made on its tick; `idle_frames` loses the jog frames, and the frame written at an open is the sender's first, the status of no track. That status is the stock cold start's at-rest frame on the right jog (NOT-MOVED.md, "What a stock cold start sends") but for the slider's value and the record's number, so it is a truer idle than the frames from mid-session it replaces. The tempo shown is the deck's one tempo from its report, not the slider's reading ([jog-modes.md](jog-modes.md)) | a `far` case: the runner's `sent jog-l` lines carry the status with the length and playhead of a track the case loaded | JD3; J3 on `main` |
| JD5 | The strip, from the overview. **Built**, branch `jog-strip`: the lane's overview (`Disk.Shared.overview`, 1,024 columns) read by the controls thread when its generation moves, and once whole made the strip (`control/jog_view.zig`, `stripOf`): each of 600 columns the largest peak it covers, scaled to the tallest column the stock program sent (39), in the one colour it gave most columns (`0x00d3`, copied) with its prefix (`80`, copied); sent once a load as 73 fragments of `2c`, three a round in the places of `2d`, `30` and `3f`, the status and the first length keeping theirs. The stock program sends its strip again as its preview grows, and gives a few columns another colour (`0x001e`, perhaps the part played); neither is done until understood | pure tests of the strip, its fragments and the sender's interleaving; the `far` case: a whole overview published, the strip's 73 fragments sent between the statuses (seen to fail when one peak differs) | |
| JD6 | **Built**, the jog's side on branch `jog-art` over the files session's `artwork`: the controls thread reads a lane's slot (`Disk.Shared.artwork`) when its generation moves, into one scratch slot of its value, and takes the picture when `jog_display.pictureFits` passes it; the sender sends it as `33` fragments after the strip's, in the round's places, again from its start when a picture is taken again for the same load. The artwork: the picture embedded in the loaded file, found by the loader as it reads the file (a FLAC's PICTURE block, an ID3 frame in a WAV, AIFF or MP3), kept in a fixed slot a deck published with the lane's load; sent as a run of `33` fragments only when it is a baseline JPEG of 240 × 240, YCbCr 4:2:0, with no restart markers (what the jog was seen to show), read from its frame header and never decoded; otherwise the artwork cleared | the `far` case sees a run of `33` fragments that rebuilds the JPEG; a pure test that a picture of another form is not sent | the files session: the loader's find and the slot, with JD5 |
| JD8 | The mode a setting: a row of core's settings table (`jog.display`, a choice of `info`, `simple`, `artwork`, default `simple`, one for the machine, since the stock program sets both jogs together), a field of the controller's preferences, the row in the menu's DECK tab that sets it; `config.control.jog_display_mode` goes | pure tests: the row read and written in `deck.conf`; the step setting it from the menu; the frames carrying it. The `far` case: the mode's byte after the row is touched | core's session (the row and its first choice kind); the controls' session (the field and the step); the files session (`Preferences`); the screen's session (the row) |
| JD7 | At the unit: the jog's screen in each mode; the held-out capture for the candidate rows (a track over a minute played past the minute, a slider moved with a track loaded) | Colin's eye; the rows moved to validated in xzii's protocol reference, by its owner | a trip |

Before JD2: Colin asked, 2026-11-24, for a spec of each jog mode (vinyl, CDJ, nudge, scrub)
before more wheel code, written by the deck thread's and the controls' sessions (relayed by
the coordinator). The display reads the deck's report and the controller's state, so JD2
reads that spec first. JD2 and JD3 need nothing else. CUE, loops, SLIP and the tempo's BPM are fields of `View`
that read `none` until a deck has them (a cue is CUE bound; a BPM needs a grid): the frame
says "no track tempo" exactly as the stock program does for a deck with no track.

## Asked of Colin

| | Question | Proposed |
|---|---|---|
| JDQ1 | The jog plan's JQ3, sharpened: may the jog frame carry bytes seen in the stock program's frames whose meaning is not known (the header's 0 to 7, the second record, a few status bytes), as named constants each with what was seen? | **Answered, Colin, 2026-11-24, to the coordinator, of the idle frames and the jog display's frames as one question: "Yes, labelled as copied".** Each such byte is a named constant labelled as copied and not understood, until a capture explains it |
| JDQ2 | What sets the jog display's mode (INFO, SIMPLE, ARTWORK), and what each mode shows: xzii's open question (the screen's plan lists it as waiting on you) | **Answered, Colin, 2026-11-24, to the coordinator, as proposed: a setting, the menu's, kept in `deck.conf`, default SIMPLE as the stock start sends it.** What each mode draws is the jog's own: it is sent the same records in every mode (JD8) |
| JDQ3 | Is artwork wanted on the jog before there is a library, and from where: the picture embedded in a file, when it is already a 240 × 240 baseline JPEG, passed through as it is | **Answered, Colin, 2026-11-24, to the coordinator, as proposed: embedded art only, a 240 × 240 baseline JPEG in the loaded file passed through as it is; nothing shown otherwise** (JD6) |
