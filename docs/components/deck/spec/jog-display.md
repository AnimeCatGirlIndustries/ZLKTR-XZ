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
| `src/deck/control/jog_view.zig` | `of`: a `View` from a deck's report; `stripOf`: a `Strip` from a lane's overview |
| `src/deck/threads/Controls.zig` | `viewJogs`, `takeArt`, `writeJog`, and the reopening in `onTick` |
| `src/deck/links/Link.zig` | a node opened write-only, `write`, the frame counter |
| `src/board/links.zig` | the links' table (a jog's write is 148 bytes), `stamp`, `checked` |
| `src/deck/control/step.zig` | `State.jog_display`, the mode, and the touch that steps it |
| `src/deck/disk/preferences.zig` | the mode kept on a drive as `jog.display` |
| `src/deck/config.zig` | `control.tick_ms`, `control.jog_frames_a_tick`, `load.artwork_most`, `arena.rate` |

## Standing

Every field below has one of these.

| Standing | Means |
|---|---|
| understood | in the protocol reference, `../xzii/docs/boards/xdj-xz/panel-protocol.md`; written by name |
| candidate | matched against prepared tracks in one or two captures, with no held-out repeat; written by name |
| copied | sent as the stock program sent it; its meaning is not understood; a named constant labelled `copied` |
| ours | a number this program counts |

Offsets are of the frame in the link driver's byte order.

## The frame

| Offset | Width | Written | Name in the code | Standing |
|---:|---:|---|---|---|
| 0 | 1 | `00` | `header_0` | copied: stock sends `02` in the first frames of a start, then `00` |
| 1 | 1 | `00` | `header_1` | copied: `20` in one day's captures and one stock start |
| 2 | 2 | zero | | not written |
| 4 | 1 | the mode: `02` INFO, `12` SIMPLE, `22` ARTWORK | `modeOf` | understood (bits 4 and 5); the other bits copied |
| 5 | 1 | `22` | `header_5` | copied: `21` in one day's captures |
| 6 | 1 | `0c` with no track, `0e` with one | `header6` | copied: stock toggles bit 0 every half second and clears bit 2 for a moment during a load; neither is reproduced |
| 7 | 1 | `83` | `header_7` | copied: SLIP adds `04`, not built |
| 8 | 2 | `01 40`, the first record's header | `record_head` | understood |
| 10 | 2 | the record's number, big endian | `Record.number` | understood; ours |
| 12 | 1 | the side: `10` left, `20` right | `sideOf` | understood |
| 13 | 1 | the record's kind | `kindOf` | see the kinds |
| 14 | 62 | the record's body | | see each record |
| 76 | 2 | `01 c0`, the second record's header | `second_head` | copied |
| 78 | 2 | the link's frame counter, big endian | `Link.counter` | ours |
| 80 | 1 | the side again | `sideOf` | copied |
| 81 | 1 | zero | | not written |
| 82 | 1 | `20` | `second_82` | copied: SLIP adds `01` |
| 83 | 2 | `01 01` | `second_83` | copied: byte 84 blinks with SLIP |
| 85 | 8 | zero | | not written |
| 93 | 2 | `7f 7f` | `second_93` | copied |
| 95 | 49 | zero | | zero in every capture |
| 144 | 2 | CRC-16/X-25 of bytes 0 to 143, big endian | `links.stamp` | understood |
| 146 | 2 | zero | | understood |

The second record (76 to 143) is the same in every frame the program sends, but for the
counter and the side.

### The kinds

| Kind | `Body` | Carries | Standing |
|---|---|---|---|
| `21` | `status` | the status record | understood |
| `2c` | `strip`, `strip_clear` | the waveform strip, in fragments; or one fragment that clears it | understood |
| `33` | `artwork`, `artwork_clear` | a picture, in fragments; or one fragment that clears it | understood |
| `2d` | `zeros_2d` | one fragment of zeros | copied |
| `30` | `zeros_30` | one fragment of zeros | copied |
| `3f` | `length` | one fragment: the track's length, or zeros | candidate |

### A record in fragments

Every kind but the status.

| Offset | Width | Written | Standing |
|---:|---:|---|---|
| 14 | 2 | the fragment's number from 1, little endian | understood |
| 16 | 2 | the count of fragments, little endian | understood |
| 18 | 58 | the fragment's data; the record's data is the fragments' in order, the last padded with zeros | understood |

| Record | Fragments | Data |
|---|---|---|
| `2d`, `30` | 1 of 1 | zeros |
| `3f` | 1 of 1 | bytes 18 to 21 the length in the clock form, once after a load; zeros otherwise |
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
| 14 | 1 | `08` | `0c` cued, `08` playing, `0a` paused | `transportOf` | candidate, against PLAY and CUE pressed in one capture; SLIP adds `01`, not built |
| 15 | 1 | `04` | `04` | `status_15` | copied: stock toggles bit 1 about every quarter second, not reproduced |
| 16 | 1 | `40` left, `24` right | the same | `status16` | copied: `20` on the left in another capture |
| 17 | 1 | `41` | `41` | `status_17` | copied: `81` on the right in one capture; SLIP adds `08` |
| 18 | 1 | `01` | `01` | `status_18` | copied: `29` in the earliest capture |
| 19 | 2 | zero | zero | | not written |
| 21 | 1 | `5e` | `fe` | `status21` | copied: `de` while a stock load is under way |
| 22 | 1 | `80` | `80` | `status_22` | copied: it moved as a loop was halved |
| 23 | 4 | zero | the playhead, clock form | `Loaded.playhead` | understood |
| 27 | 4 | zero | the track's length, clock form | `Loaded.length` | candidate: three tracks against their prepared lengths |
| 31 | 1 | zero | `01` | a literal | candidate: 1 with a track loaded |
| 32 | 1 | zero | zero | | not written |
| 33 | 1 | zero | the tempo heard, whole BPM; zero with no BPM | `Loaded.bpm`, `heard` | candidate: three tracks |
| 34 | 1 | zero | the tempo heard's hundredths as two decimal digits; zero with no BPM | the same | candidate: one value |
| 35 | 2 | the deck's tempo offset, hundredths of a percent, signed, little endian | the same | `View.tempo` | candidate: one value; the sign and scale are doubtful, since a stock cold start at rest sent values that read as -56.50% and +1.25% |
| 37 | 3 | `ff ff ff` | the loop's start; with no loop the cue with the flag set; `ff ff ff` with neither | `Loaded.loop`, `Loaded.cue` | understood for a loop; the cue with the flag a candidate from two captures |
| 40 | 3 | `ff ff ff` | the loop's end; `ff ff ff` with no loop | `Loaded.loop` | understood |
| 43 | 3 | `ff ff ff` | the cue point; `ff ff ff` with none | `Loaded.cue` | understood |
| 46 | 4 | zero | the playhead again, clock form | `Loaded.playhead` | understood as a second playhead; its own role is not known |
| 50 | 1 | `99` | the track's whole BPM; `99` with no BPM | a literal; `Loaded.bpm` | candidate: three tracks |
| 51 | 1 | `95` | `95` with no BPM, `00` with one | `status51` | copied: 9, 6 and 2 for three tracks, which nothing here can make |
| 52 | 3 | zero | zero | | not written |
| 55 | 2 | `ff ff` | `ff ff` | `status_55` | copied |
| 57 | 2 | zero | zero | | not written |
| 59 | 2 | `99 59` | little-endian u16: the track's BPM in tenths in the low 12 bits, the top four `5`; `99 59` with no BPM | literals; `Loaded.bpm` | candidate: three tracks |
| 61 | 6 | zero | zero | | not written |
| 67 | 3 | `ff ff ff` | zero | | understood as a second copy of the cue point; not written for a track |
| 70 | 1 | zero | zero | | not written; candidate: stock sends 1, then 2 once a cue is set |
| 71 | 1 | zero | zero | | not written |
| 72 | 1 | `00` | `02` | `status72` | copied: `10` for one track |
| 73 | 1 | `0d` | `0d` | `status_73` | copied |
| 74 | 2 | zero | zero | | not written |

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

`jog_view.of` makes a `View` from the deck's `engine.Report`.

| Report | View | Frame |
|---|---|---|
| `tempo`, parts a million | `View.tempo`: over 100, held to 16 bits | status 35 |
| `of`, the load | `Track.loaded.id`; no load is `Track.empty` | header 6; status 21, 31, 72; and it starts the load's records |
| `transport` | `playing` is `.playing`; `stopped` is `.paused` | status 14 |
| `at.frame`, the next block's place | `playhead`: milliseconds at `config.arena.rate` (44,100), held to the track; before its start, 0 | status 23 and 46 |
| `frames` | `length`, milliseconds | status 27; the `3f` record |
| nothing | `cue`, `loop`, `bpm`: null | status 33, 34, 37 to 45, 50, 59 at their values for none |

| Other source | Published by | Becomes |
|---|---|---|
| the lane's `waveform.Overview` | the disk thread | the strip, when whole and of the load shown |
| the lane's `lane.Artwork` | the disk thread | the picture, when it fits and is of the load shown |
| `step.State.jog_display` | the controls thread's own state | byte 4 of every frame, both jogs |

## Which record goes next

`Sender.next` gives one record a frame, from the view as it stands (`Sender`, one a jog).

| The view | Records, in order |
|---|---|
| No track | a status every frame |
| A load the jog was not told of | `2d`, `30`, an empty `3f`, the strip cleared, the artwork cleared; then rounds |
| A track held | rounds of four: the status, `2d`, `30`, `3f`; the first round's `3f` carries the length |
| A strip ready, once a load | its 73 fragments take the places of `2d`, `30` and `3f`; the status and the first `3f` keep theirs |
| A picture ready | its fragments follow the strip's in the same places; one taken again for the same load is sent again from its start |
| A track let go | the strip cleared, the artwork cleared; then a status every frame |

A new load part way through anything starts the load's records again. A strip or a picture
of another load than the view's is not sent. A record's number is one more than the last
and wraps at 16 bits; `Record.held`, whether the view holds a track, sets header byte 6 in
every frame.

## Which thread writes, and when

The controls thread (`deck-controls`) opens each jog's node write-only; the deck's thread
is the node's one reader. Nothing is written at the open: a jog has no idle frame.

| When | What happens |
|---|---|
| The thread's start, and every tick (`config.control.tick_ms`, 10) | each deck's view is made again from its report, one read attempt (one that meets a write leaves the view as it was); each jog's budget is set to `config.control.jog_frames_a_tick` (4); the strip is made again if the overview's generation moved; the picture is taken again if its slot's generation moved |
| A jog's node says it takes a frame (`POLLOUT`), with budget left | one frame is written, never waiting, and one of the budget is spent |
| The write is taken | the link's counter moves on; the next wake sends the next record |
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
| A view from a report; a strip from an overview | `src/deck/control/jog_view.zig` | pure |
| The mode applied from a drive's settings; its line in `deck.conf` | `src/deck/control/step.zig`, `src/deck/disk/preferences.zig` | pure |
| Where the JOG DISPLAY row is and that a touch falls on it; what the row says | `src/deck/scene/targets.zig`, `src/deck/scene/menu.zig` | pure |
| Each jog written its deck's display; the strip; the artwork; a jog's device removed and added while its frame waits; a jog read by its deck while written | `tests/machine/far/controls_test.zig` | machine, area `far` |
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

## What the firmware analysis reads differently

An analysis of the jog's firmware, on the branch `review/firmware-inventory-20261124` and
not in this tree, reads these fields. The code's names and constants do not follow it.

| Field | The code | The analysis |
|---|---|---|
| Kind `2d` | `zeros_2d`, copied | the cue-point list: a reference time, a count, entries of five bytes |
| Kind `30` | `zeros_30`, copied | the hot-cue list: a reference time, eight entries of six bytes |
| Kind `3f` | `length`, the track's length | a second bank of eight entries in the hot-cue list's layout (the memory bank); the four bytes the code writes are its reference time |
| Header 0 | `header_0`, copied | bit 7 a standby request, bit 4 the test pattern on, bit 2 a screen-saver flag |
| Header 1 | `header_1`, copied | bits 0 to 2 which test pattern, bit 3 a calibration request |
| Header 4, low nibble | part of the mode's byte, `2` | the pads' and buttons' brightness, less one |
| Header 5 | `header_5`, `22` | high nibble the jog's LCD brightness less one; low nibble the ring's brightness |
| Header 6 | `header6`, `0c` or `0e` by whether a track is held | bits 0 to 3 four outputs, their lamps not identified |
| Header 7 | `header_7`, `83` | bit 7 gates the backlight |
| The second record | copied whole | parsed on its own path: status bits and pairs of seven-bit values used as positions |

## Open

- `zeros_2d`, `zeros_30` and `length`, and header bytes 0, 1, 4, 5, 6 and 7, are named against what the firmware analysis reads (the table above); nothing is renamed.
- The second record is copied and nothing of it is parsed or named.
- Literals in `writeStatus` and `frame` that are neither named nor labelled copied: `0x99` at byte 50, `99 59` at bytes 59 and 60, `1` at byte 31, `0x5000` in bytes 59 and 60, and the `0x80` of the strip's clear, which repeats `strip_prefix`.
- The cue, the loop and the BPM are written only by tests: `jog_view.of` never sets them, so bytes 33, 34, 37 to 45, 50 and 59 always carry their values for none.
- The transport is `paused` for any stop: `cued` is never sent, and nothing shows the end of a track.
- The playhead sent is the report's next block, not where the deck is heard; the main screen draws where it is heard.
- `config.control.jog_frames_a_tick` (4) is the stock program's pace from a capture; it is unproven on the unit under this program.
- Whether the unit's jog has ever drawn this program's frames, strip or artwork is not known.
- The strip is sent once a load, when the overview is whole: it is not sent again as the overview grows, and every column has one colour.
- A picture of any other form than the one `pictureFits` takes is not shown.
- The tempo offset's sign and scale at byte 35 are doubtful.
- The stock program's toggles (header 6 bit 0, status 15 bit 1) and SLIP's bits are not sent.
- The frame counter and the check are stamped by the program, not by the link driver.
- Positions past 18 s and times past a minute were in no capture: the three-byte form's width and flags, and the clock form's rollover, are unmeasured.
- What each mode draws on the jog is not stated anywhere in the code.
- No test steps the mode by a touch (`step.zig`, the `.jog_display` case), and no machine case sees byte 4 change: the far cases send the mode at its start value.
