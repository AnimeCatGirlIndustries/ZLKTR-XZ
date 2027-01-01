# The jog's display

What each jog wheel's own display is sent, and which thread sends it. A jog is written a
148-byte frame on its link (`/dev/mcu-jog-l`, `/dev/mcu-jog-r`); the frame is made by
`src/deck/links/jog_display.zig` from a view of the deck, and written by the controls
thread. The jog's replies (the wheel, its touch) are read by the deck's thread and are in
[controls.md](controls.md).

## Where things are

| Path | Holds |
|---|---|
| `src/deck/links/jog_display.zig` | `View`, `Record`, `Body`, `frame` (the bytes), `Sender` (which record goes next), `Strip`, `Picture`, `pictureFits` |
| `src/deck/control/jog_view.zig` | `of`: a `View` from a deck's report and its track's grid; `stripOf`: a `Strip` from a lane's overview |
| `src/deck/lights/` | the header's light fields, bytes 4 to 7, and the deck's SLIP beside them (`jog.zig`), and what they are at a frame's making (`root.zig`, `jogAt`) |
| `src/deck/threads/Controls.zig` | `viewJogs`, `takeArt`, `writeJog`, and the reopening in `onTick` |
| `src/deck/links/Link.zig` | a node opened write-only, `write` |
| `src/board/links.zig` | the links' table (a jog's write is 148 bytes) |
| `src/deck/control/step.zig` | `State.jog_display`, the mode, and the touch that steps it |
| `src/deck/disk/preferences.zig` | the mode kept on a drive as `jog.display` |
| `src/deck/config.zig` | `control.tick_ms`, `control.jog_frames_a_tick`, `load.artwork_most`, `arena.rate` |

## Standing

What each field is, its name and what the jog does with it is xz-linux's spec of the jog's
protocol, `xz/docs/mculink/spec/jog.md` (the one statement of it; this file does not restate
it). Here, for each field: what the program sends, its name in the code, and one of these.

| Standing | Means |
|---|---|
| named | sent by name, as jog.md names it, from what the deck holds |
| as captured | sent by name, at the value the stock program sent, because the program has no source for it yet |
| ours | a number this program counts |
| the driver's | left zero: the link driver writes it on every transfer ([links.md](links.md), "The driver, as the program meets it") |

Offsets are of the frame in the link driver's byte order.

## The frame

| Offset | Written | Name in the code | Standing |
|---:|---|---|---|
| 0 | `00`: the standby (bit 7) not asked; the link re-arm (bit 6) never; no test pattern, no screen saver | `header_0` | named. The standby is one way, until the jog's reset; nothing in the program asks it |
| 1 to 3 | zero: no PC control, calibration or test number; no Jog light value | `header_1` | as captured |
| 4 | the buttons' brightness less one, 2, in bits 0 to 3; the display mode in bits 4 and 5 (0 INFO, 1 SIMPLE, 2 ARTWORK) | the lights' `jog.Levels.buttons`, `modeOf` | as captured; the mode named |
| 5 | `22`: the display's brightness less one, 2, and the ring's brightness, 2 | the lights' `jog.Levels.display`, `.ring` | as captured |
| 6 | the PLAY, CUE, LOOP IN and LOOP OUT lights: the deck's state in the stock program's patterns, and its loop's in those proposed for it ([links.md](links.md), "The patterns", "Proposed: the loop's lights"), as the lights' value says them at the frame's making | the lights' `jog.Keys`; core's `deck.lights`, by `lights/root.zig`'s `jogAt` | named; the patterns the stock program's as captured |
| 7 | `83`: the JogRing light, the Vinyl light, the RT display flag (the backlight's gate); `87` with the deck's SLIP on (bit 2) | `header7`, from the lights' `Jog`, which carries the deck's SLIP (`Jog.slip`) | as captured; SLIP named, which the jog does not read |
| 6, 7 at the stop's dark step | both `00`: the four lights, the ring and Vinyl lights and the backlight's gate off, the records unchanged. Byte 0 bit 7, the jog's one-way standby, is never sent: it is the kernel's, at the power-off ([machine.md](machine.md), "The stop") | the lights' `Jog.dark` | built; not seen at the unit |
| 8 | `01 40`: the first record there, its length 64 | `record_head` | named |
| 10 | the record's number, big endian | `Record.number` | ours |
| 12 | the deck: `10` left, `20` right | `sideOf` | named |
| 13 | the record's kind | `kindOf` | named |
| 14 | the record's body, 62 bytes | | below |
| 76 | `01 c0`: the second record there, on its second path, length 64 | `second_head` | named |
| 78 | the frame counter, big endian | | the driver's |
| 80 | the deck again | `sideOf` | named |
| 82 | `20`: the logo on; `21` with the deck's SLIP on, the Slip light (bit 0) | `logoAndSlip` | as captured; the light named, not seen at the unit |
| 83, 84 | `01 01`: the Vinyl light, the JogRing light | `vinyl_and_ring` | as captured |
| 93, 94 | `7f 7f`: no Jog light value | `no_jog_light` | named |
| 144 | CRC-16/X-25 of bytes 0 to 143, big endian, then two zeros | | the driver's |

Every other byte is zero. The jog draws the second record only in its PC-control view.

### The kinds

| Kind | `Body` | Carries |
|---|---|---|
| `21` | `status` | the status record |
| `2c` | `strip`, `strip_clear` | the waveform strip, in fragments; or one fragment that clears it |
| `33` | `artwork`, `artwork_clear` | a picture, in fragments; or one fragment that clears it |
| `2d` | `cue_points` | the cue points' list, sent empty: all zeros. A count above ten would overrun the jog's storage and is never sent |
| `30` | `memory_hot_cues` | the memory's hot cues, sent empty |
| `3f` | `hot_cues` | the current hot cues: the track's whole time, then the deck's eight hot cues, an entry each ([below](#the-hot-cues-3f)); all zeros at a load, which clears the list |

### A record in fragments

Every kind but the status.

| Offset | Width | Written |
|---:|---:|---|
| 14 | 2 | the fragment's number from 1, little endian |
| 16 | 2 | the count of fragments, little endian |
| 18 | 58 | the fragment's data; the record's data is the fragments' in order, the last padded with zeros |

| Record | Fragments | Data |
|---|---|---|
| `2d`, `30` | 1 of 1 | zeros |
| `3f` | 1 of 1 | the hot cues' list; zeros at a load |
| `2c` clear | 1 of 1 | byte 18 `80`, then zeros |
| `33` clear | 1 of 1 | zeros: a length of zero |
| `2c` strip | 73 of 58 bytes (`strip_fragments`) | the strip's 4,201 bytes |
| `33` artwork | `(3 + length + 57) / 58` | a three-byte little-endian length, then the JPEG |

### The status record (`21`)

Two encodings of a time:

| Form | Bytes | Encoding | Limit |
|---|---:|---|---|
| The clock form (`writeClock`) | 4 | minutes, seconds, then milliseconds as a little-endian u16 | held at 255 minutes 59.999 s |
| The three-byte form (`writeThree`) | 3 | milliseconds in the low 23 bits, little endian; bit 23 a flag; `ff ff ff` for none | held at the most 23 bits hold |

| Offset | Width | No track | A track | Name in the code | Standing |
|---:|---:|---|---|---|---|
| 14 | 1 | `08` | `0c` at the cue, `08` playing, `0a` paused; bit 0 set while slip holds the deck away, which opens 46 to 49 to the jog | `transportOf`, `Loaded.slip` | named |
| 15 | 1 | `04`: auto cue | the same | `status_15` | as captured; on air, the time mode and the touch not sent |
| 16 | 1 | the deck's tempo range in bits 4 to 6: `10` 6%, `20` 10%, `30` 16%, `40` WIDE; master tempo's bit 2 never set | the same | `status16`, `Range` | the range named, the deck's own (50% said as WIDE: `config.deck.tempo_ranges_jog`, a choice not seen at the unit); master tempo not built |
| 17 | 1 | `41`: vinyl mode, not the master; `49` with the deck's SLIP on (bit 3) | the same | `status17` | as captured; SLIP named |
| 18 | 1 | `01` | the same | `status_18` | as captured; the jog does not read it |
| 21 | 1 | `5e` | `de`; `fe` with a BPM | `status21` | named: the BPM valid (bit 5) and the times valid (bit 7) from the view; bit 4 set, as in every capture |
| 22 | 1 | `80`: no beat loop | the same | `no_beat_loop` | named |
| 23 | 4 | zero | the time shown, the playhead, clock form | `Loaded.playhead` | named |
| 27 | 4 | zero | the track's whole time, clock form | `Loaded.length` | named |
| 31 | 2 | zero | 1, the track's number, low byte first | `track_number` | as captured; the jog does not read it |
| 33 | 2 | zero | the BPM heard: its whole part in 12 bits low byte first, its tenths digit in 34's high nibble; zero with no BPM | `Loaded.bpm`, `heard` | named |
| 35 | 2 | the deck's tempo rate, signed hundredths of a percent, low byte first | the same | `View.tempo` | named |
| 37 | 3 | `ff ff ff` | the loop's in time; with no loop the cue with bit 23 set; `ff ff ff` with neither | `Loaded.loop`, `Loaded.cue` | named |
| 40 | 3 | `ff ff ff` | the loop's out time; `ff ff ff` with none | `Loaded.loop` | named |
| 43 | 3 | `ff ff ff` | the cue's time; `ff ff ff` with none | `Loaded.cue` | named |
| 46 | 4 | zero | the slip time, clock form: while slip holds the deck away, the place its motor has gone on to; else the playhead, as captured | `Loaded.slip`, `Loaded.playhead` | named: the jog reads it only with 14's bit 0 |
| 50 | 2 | `99 95`: no BPM | the track's whole BPM and `00`; `99 95` with none | `no_bpm_50` | the whole BPM named; 51's meaning not known, written 0 |
| 55 | 2 | `ff ff`: no cue countdown | the same | `no_cue_countdown` | named |
| 59 | 2 | `99 59`: no BPM | the track's own BPM in tenths, 12 bits low byte first, `5` in 60's high nibble; `99 59` with none | `no_bpm_59` | named; the `5` as captured; the jog does not read it |
| 67 | 3 | `ff ff ff` | zero | | the cue marker's place: as captured with no cue set by hand |
| 70, 71 | 1, 1 | zero | zero | | the cue marker's kind and colour: as captured |
| 72 | 1 | `00` | `02` | `keyIndex` | as captured: the program has no key |
| 73 | 1 | 13 | 13 | `status_73` | named |

Every other byte is zero.

One captured frame is kept in `jog_display.zig` (`witness`): a status the stock program
sent a jog. The test rebuilds it from its view byte for byte, but for bytes 6 and 51.

### The strip (`2c`)

4,201 bytes (`strip_bytes`): one prefix byte, then 600 columns (`strip_columns`) of seven.

| Offset in a column | Width | Written | Standing |
|---:|---:|---|---|
| prefix | 1 | `80` (`strip_prefix`) | copied: the prefix's bits are not understood |
| 0 | 2 | the colour, RGB565 little endian: `0x00d3` (`strip_colour`) for every column | understood as a colour; the value copied |
| 2 | 2 | zero | understood |
| 4 | 1 | the bar's height, 0 to 39 (`strip_height_most`) | understood; what a height measures is not |
| 5 | 1 | the inner height: 0 | understood; 0 as stock sends it |
| 6 | 1 | zero | understood |

`jog_view.stripOf` makes it from the lane's overview once every column of the overview is
made: each of the 600 columns is the largest peak of the overview's columns it covers,
scaled `(peak * 39 + 127) / 255`.

### The artwork (`33`)

The picture embedded in the loaded file, as the loader found it (`lane.Artwork`, at most
`config.load.artwork_most`, 32,768 bytes), passed through unchanged. It is sent only when
`pictureFits`: a baseline JPEG, 240 by 240, eight bits, three components sampled 2 by 2, 1
by 1, 1 by 1, with no restart interval, read from the markers before the scan and never
decoded. Any other picture is not sent, and the jog keeps the load's cleared artwork.

## Where the bytes come from

### The hot cues (`3f`)

The fragment's 58 bytes, as jog.md names them. The first 52 are written; the last six are
zero.

| Offset in the data | Width | Written | From |
|---:|---:|---|---|
| 0 | 4 | the track's whole time, clock form | `HotList.whole`, the view's `length` |
| 4 + 6 × n, n from 0 to 7 | 6 | hot cue n's entry; zeros when it is not set | `HotList.at[n]` |

| Entry byte | Written |
|---:|---|
| 0 | the state: 1, set (`hot_cue_set`). jog.md has the states 0, 1 and 2; 0 is none, and which of 1 and 2 is which is not read |
| 1 | the colour's index: 0 (`hot_cue_colour`). The jog's table of colours is not read |
| 2 to 5 | the hot cue's time, clock form |

`jog_view.hotCuesOf` makes the eight times from the deck's `engine.report.Points`, each
hot cue's frame in milliseconds, rounded down. The controls thread takes the points when
the deck has published them anew and gives them to the sender with their load; points of
another load than the view's are no hot cues (`ofLoad`).

`jog_view.of` makes a `View` from the deck's `engine.Report`, its track's grid and the
controls thread's clock.

| Report | View | Frame |
|---|---|---|
| `tempo`, parts a million | `View.tempo`: over 100, held to 16 bits | status 35 |
| `of`, the load | `Track.loaded.id`; no load is `Track.empty` | status 21, 31, 72; and it starts the load's records |
| `transport`, `at.frame`, `cue` | `playing` is `.playing`; `stopped` at the cue is `.cued`, elsewhere `.paused` | status 14; with the lane's loading, header 6 (core's `deck.lights`) |
| `heardFrame` at the controls' clock: where the deck is heard, as the main screen draws it | `playhead`: milliseconds at `config.arena.rate` (44,100), held to the track; before its start, 0 | status 23 and 46 |
| `frames` | `length`, milliseconds | status 27; the `3f` record's whole time |
| `cue` | `cue`, milliseconds | status 37 to 39 (the loop's start, with no loop) and 43 to 45 |
| `loop`: `set` or `looping`, its `in` and `out` | `loop`, milliseconds; a start alone (`started`) or none is null | status 37 to 42 |
| `slip`: while slip holds the deck away, the frame its motor has gone on to | `slip`, milliseconds, held to the track; null while nothing holds it away | status 14's bit 0, and 46 in the playhead's place |
| the track's grid (below), at `heardFrame` | `bpm`: the track's own tempo there in hundredths of a beat a minute (core's `Grid.beatFramesAt`), a tempo alone the whole track's; null with no grid known of the load, with no beats, or past 655.35 | status 21's bit 5, 33, 34, 50 and 59; at their values for none when null |

| Other source | Published by | Becomes |
|---|---|---|
| the lane's `waveform.Overview` | the disk thread | the strip, when whole and of the load shown |
| the lane's `lane.Marks` (the file's tags' grid) | the disk thread | the track's grid, kept a jog when the marks are published anew (`threads/Controls.zig`, `viewJogs`); given to `of` only while it is of the load the deck reports, so another load's grid is never this track's tempo |
| the lane's `lane.Artwork` | the disk thread | the picture, when it fits and is of the load shown |
| the deck's `engine.report.Points` | the deck's thread, when they change | the `3f` record's entries, while they are of the load shown |
| `step.State.jog_display` | the controls thread's own state | byte 4 of every frame, both jogs |
| `Report.view.slip_on`, the deck's SLIP as its report last said it | the deck's thread; read by the controls thread at its tick (`Controls.viewJogs`) and handed the lights with the deck's view, which say it in the jog's value (`jogAt`, `Jog.slip`) | header 7's bit 2, status 17's bit 3 and byte 82's bit 0, in every frame of that deck's jog |

## Which record goes next

`Sender.next` gives one record a frame, from the view as it stands (`Sender`, one a jog).

| The view | Records, in order |
|---|---|
| No track | a status every frame |
| A load the jog was not told of | `2d`, `30`, an empty `3f`, the strip cleared, the artwork cleared; then rounds |
| A track held | rounds of four: the status, `2d`, `30`, `3f`; every round's `3f` carries the track's whole time and the deck's hot cues as they stand |
| A strip ready, once a load | its 73 fragments take the places of `2d`, `30` and `3f`; the status keeps its place, and so does a `3f` whose list is not the one last sent: the first after a load, and one after a hot cue is set, moved or cleared |
| A picture ready | its fragments follow the strip's in the same places; one taken again for the same load is sent again from its start |
| A track let go | the strip cleared, the artwork cleared; then a status every frame |

A new load part way through anything starts the load's records again. A strip or a picture
of another load than the view's is not sent. A record's number is one more than the last
and wraps at 16 bits. Header byte 6 in every frame is the lights the controls thread gives
`frame` for that moment, from core's lights (`deck.lights`, its `State` kept a jog and
given the deck's view and its lane's loading at each tick): what the deck shows (no track,
its lane loading, stopped on its cue point, playing, stopped elsewhere), how long it has
shown it, and how long since a cue was set or returned to; each blink begins lit when its
state begins.

## Which thread writes, and when

The controls thread (`deck-controls`) opens each jog's node write-only; the deck's thread
is the node's one reader. Nothing is written at the open: a jog has no idle frame.

| When | What happens |
|---|---|
| The thread's start, and every tick (`config.control.tick_ms`, 10) | each deck's view is made again from its report, one read attempt (one that meets a write leaves the view as it was); the deck's hot cues are taken again if its points' generation moved; each jog's budget is set to `config.control.jog_frames_a_tick` (4); the strip is made again if the overview's generation moved; the picture is taken again if its slot's generation moved |
| A jog's node says it takes a frame (`POLLOUT`), with budget left | one frame is written, never waiting, and one of the budget is spent |
| The write is taken | the next wake sends the next record |
| The write is refused because the frame before still waits (`EAGAIN`) | the record is kept and written first at the next wake, with its number; a kept status is filled again from the view as it then stands |
| The write fails another way | the record is kept, the budget is set to 0, and it is said in the log once until a frame is taken again; tried again at the next tick |
| The node has gone (`ENODEV`) | `Link.write` closes it; every tick tries to open it again |
| The node opens again | the sender starts afresh from the number the kept record had, or else its next number; the kept record is dropped; so the jog is told what its deck holds from the start: the load's records, the strip and the picture again |

So a jog is written at most 4 frames in 10 ms, each only when the one before has gone out.
At that pace a round is a tick: a status every 10 ms, a strip in about 25 rounds, a
picture three fragments a round.

## The display mode

One setting for both jogs.

| | |
|---|---|
| Values | `Mode`: `info` (`02`), `simple` (`12`), `artwork` (`22`) |
| At the start | `simple` |
| Set by | a touch on the JOG DISPLAY row of the menu's DECK tab ([screen.md](screen.md)): INFO, SIMPLE, ARTWORK, in turn |
| Kept | on a drive, as `jog.display` (`disk/preferences.zig`); a drive's value is applied only while no hand has changed a kept setting since the start |
| Sent | in byte 4 of every frame, read from the controller's state at each write; a change sends no record again |

## Tests

| What | Where | Kind |
|---|---|---|
| The frame's bytes for each record, the two time forms, the captured status rebuilt, the sender's order, the strip, the fragments, `pictureFits` | `src/deck/links/jog_display.zig` | pure |
| A view from a report, its tempo from a grid, its slip's place; the hot cues' times from the deck's points; a strip from an overview | `src/deck/control/jog_view.zig` | pure |
| The header's byte 6 for a deck walked through its states; the levels in bytes 4 and 5; bytes 6 and 7 dark; the deck's SLIP in the jog's value, lit and dark | `src/deck/lights/root.zig`, `src/deck/links/jog_display.zig` | pure |
| The mode applied from a drive's settings; its line in `deck.conf` | `src/deck/control/step.zig`, `src/deck/disk/preferences.zig` | pure |
| Where the JOG DISPLAY row is and that a touch falls on it; what the row says | core's `src/scene/targets.zig`, core's `src/scene/menu.zig` | pure |
| Each jog written its deck's display; its track's tempo from the lane's marks, and none from another load's; its deck's hot cues in every round's list, and none from another load's points; SLIP on once its deck reports it; the strip; the artwork; a jog's device removed and added while its frame waits; a jog read by its deck while written | `tests/machine/far/controls_test.zig` | machine, area `far` |
| A jog's node read by one opener and written by another | `tests/machine/links/link_test.zig`, `tests/machine/far/links_test.zig` | machine, areas `links`, `far` |

## To change it

| To | Change |
|---|---|
| Name a copied byte | replace its constant in `jog_display.zig` with a field of `View` or `Loaded`, written in `writeStatus` or `frame`; state its bytes in a pure test |
| Show something new of a deck | a field of `Loaded`, set in `jog_view.of` from the report |
| Send a new record | a case of `Body`, its kind in `kindOf`, its bytes in `frame`, its place in `Sender` |
| Change the pace | `config.control.jog_frames_a_tick` |

A test's bytes are made in the test with the field named. `witness` is the one captured
sample.

## Where the program and jog.md differ

| | The program | jog.md |
|---|---|---|
| Kinds `2d`, `30`, `3f` | rounds of four after a load, from the left jog's load capture, where the stock program cycles them with new record numbers | the stock host sends them on a change only, and two captures of 45 s and 112 s hold none in rounds. Not changed until the two are reconciled |

## Open

- The lights' bits are stated from the firmware analysis (links.md). Their patterns are the
  stock program's, each state seen once or twice in a capture and the lights themselves
  never looked at.
- The kinds `2d`, `30` and `3f` go in rounds, where jog.md has them on a change only.
- Slip's fields are written as jog.md names them and none has been seen at the unit: SLIP on
  as the header's bit, status 17's and the Slip light; the deck held away as status 14's bit
  with the slip time. Whether the Slip light blinks while a deck is held away is not known:
  it is steady with SLIP.
- The hot cues' list has not been seen at the unit: whether the jog draws a hot cue from
  this program's `3f`, with what state 1 and colour 0 look like. Which of the states 1 and 2
  is which, and the colours' table, are not read: both are first values.
- The list is sent whole in every round, the hot cues with the whole time. The stock
  program's rounds in the one capture of a load are all zeros, on a track with no hot cue
  set; jog.md has zeros clear the list, so a list that is to stay is sent as it stands.
- The deck's stored loops are not written, nor a hot cue to the memory's list: `2d` and `30`
  go empty. The flags of a `2d`'s entries are not read, and what the memory's list is for
  beside the current one is not known.
- Status byte 70, the cue marker's kind (1 the current cue, 3 a hot cue), is zero as
  captured: nothing says a hot cue there.
- The tempo heard (status 33) is the track's own times the deck's tempo: a platter held or
  nudged is not in it. Whether the jog draws either number from this program's frames is
  not seen at the unit.
- Nothing shows the end of a track.
- `config.control.jog_frames_a_tick` (4) is unproven on the unit under this program.
- Whether the unit's jog has ever drawn this program's frames, strip or artwork is not known.
- The strip is sent once a load, when the overview is whole: it is not sent again as the
  overview grows, and every column has one colour.
- A picture of any other form than the one `pictureFits` takes is not shown.
- The status fields sent as captured (vinyl mode, the track's number, the key) are the
  capture's values, not the deck's.
- The jog's display has no 50% range: a deck at 50% is said as WIDE. What the display
  draws for it, and for the codes 0 and 5 to 7, is not seen.
- No capture holds a time past a minute.
- What each mode draws on the jog is not stated anywhere in the code.
- No test steps the mode by a touch (`step.zig`, the `.jog_display` case), and no machine
  case sees byte 4 change: the far cases send the mode at its start value.
