# The screen

What the deck program draws on the unit's panel, and how a touch or a key reaches it. The
screen is a list of draw commands built from published values by zlktr-core's `scene` (core's
`docs/spec/scene.md`), at the deck's layout (`src/deck/screen.zig`), drawn by
the target's display (`src/deck/display/xdj_xz/`) on the draw thread
(`src/deck/threads/Draw.zig`). The drawing library is zlktr-core's `draw` (core's
`docs/spec/draw.md`) and knows neither.

What the controls mean beyond the screen (the knob, SHIFT, JOG MODE, LOAD) is in
[controls.md](controls.md); the file listing's reads are in [files.md](files.md); pairing
is in [net.md](net.md).

## Where things are

| Path | Holds |
|---|---|
| core's `src/scene/palette.zig` | the inks and their colours |
| core's `src/scene/face.zig` | the face and its page, read at compile time from core's `src/scene/face/` |
| core's `src/scene/screen.zig` | the frame's list type, its order, the blink |
| core's `src/scene/decks.zig` | the ground, side columns, bands, strips, lanes |
| core's `src/scene/overlay.zig` | each deck's flank block and brake/start/lift panel |
| core's `src/scene/menu.zig` | the settings menu: its tabs and a tab's rows, each a label and what it says |
| `src/deck/threads/screen_model.zig` | the screen's model made from the program: a deck's view, what each menu row says |
| core's `src/scene/browser.zig` | the file browser |
| core's `src/scene/pairing.zig` | the pairing code's box |
| core's `src/scene.zig`, core's `src/scene/layout.zig` | `Scene(layout)`, the namespace every part is reached through, and `Layout`, a machine's numbers for its screen as one compile-time value |
| `src/deck/screen.zig` | the deck's one instance: the scene at the XDJ-XZ's layout, every number `config`'s |
| core's `src/scene/targets.zig` | every touch target's place; read by the scene and by the controller |
| `src/deck/control/menu.zig` | the settings menu's content, the program's: its tabs and their names, each tab's rows, what a touch on a row acts on |
| core's `src/scene/overlay_times.zig` | when a deck's panel is out, from the controller's two times; read by both |
| core's `src/scene/cell.zig` | a cell's text and mark: a line across its middle, two lines, the bar along its foot; the overlay, the menu, the pairing box and the browser draw with it |
| `src/deck/display/xdj_xz/` | the unit's display: `Display.zig`, `Painter.zig`, `etnaviv/Gpu.zig`, `vivante/Stream.zig` |
| `src/devices/display/` | the display's card, which the planned maintenance program is to open too: `kms/Card.zig`, `drm.zig` |
| `src/deck/threads/Draw.zig` | the draw thread |
| `src/deck/app/info.zig` | INFO's versions and status, and the reads behind them |
| `src/deck/app/lifecycle.zig` | `gather`: INFO's status made at each beat |
| `src/deck/control/step.zig` | gives a touch or a key to core's `ui.step`, which holds the menu, the browser and the overlay, and does what it leaves ([controls.md](controls.md), "The controls thread's state") |
| zlktr-core's `control.vinyl` | a deck's brake, start and lift, the knob's catch, the lock, the presets |
| `src/deck/disk/browser.zig` | the listing the browser shows, read by the disk thread |
| `src/deck/config.zig` | `screen`, `display`, `control`, `browser`: the numbers below |
| `src/board/root.zig` | `panel`: its pixels and where its mode comes from |

## The drawing library

zlktr-core's `draw` (`zlktr_core.draw`; core's `docs/spec/draw.md`), taken at
the commit `build.zig.zon` names: a frame as a list of commands (`fill`, `glyphs`, `wave_whole`,
`wave_up`, `ring`) in an ink, a palette's index, at
a cover of 255; text placed from UTF-8 against a face; the waveform's arithmetic; a frame's
pacing; and what a display is (its limits, what it says of a frame shown). What it is and
does is said there, once.

## The unit's display

| Part | Does |
|---|---|
| `src/devices/display/drm.zig` | finds a card by its driver's name; hands a buffer from one card to the other |
| `src/devices/display/kms/Card.zig` | the panel's card (`config.display.driver` `"imx-drm"`): the mode, three scan-out buffers, the mode set, a flip and its event |
| `etnaviv/Gpu.zig` | the graphics cores' card (`config.display.gpu_driver` `"etnaviv"`): buffers, a stream submitted for a fence |
| `vivante/Stream.zig` | the 3D core's command stream: a draw, a run in another colour, the resolve |
| `Painter.zig` | a list as quads over one texture, one draw for each run of commands in one ink at one cover |
| `Display.zig` | the whole, meeting the contract |

The panel is 800 by 480 (`board.panel.width`, `board.panel.height`). A card is found
among `/dev/dri/card0` to `card7` (`config.display.max_cards` 8).

| `Display.limits` | Value | Source |
|---|---:|---|
| `commands` | 435 | `Painter.max_commands`, the scene's list's own (`scene.screen.List.commands`) |
| `glyphs` | 1824 | `Painter.max_glyphs`, the same list's (`scene.screen.List.glyphs`) |
| `wave_sources` | 4 | `Painter.wave_sources` |

The painter's two limits are the scene's list's, so a part the scene gains is room the painter has. A list larger than `commands` or `glyphs` fails the build (`Display.submit`). A palette is held to 16 inks (`Display.inks_most`), a face's page to 256 by 144 (`Painter.page_w`, `page_h`), a waveform's slot to 256 by 512 (`Painter.wave_w`, `wave_h`): the painter's own sizes, not stated to the program.

A frame's path:

| Step | Where |
|---|---|
| The list is painted: waveform rows and rings' parts written into the atlas, a quad a fill, a glyph, a waveform or a ring's part | `Painter.paint` |
| The drawn target is resolved into the next scan-out buffer; the stream is submitted and gives a fence | `Display.submit`, `Gpu.submit` |
| A non-blocking commit asks for the buffer at the first refresh after the fence signals | `Card.flip` |
| The flip's event gives the time and the refresh count; refreshes skipped between two flips are counted in `repeated` | `Card.events` |

The atlas is one texture, 1296 by 512, two bytes a texel: a white block 16 wide that fills
sample, the face's page, then a slot 256 wide for each of the four waveform sources. Under
the page are 35 slots of 48 by 48 (`Painter.ring_side`), each for one part of one ring at one
size. It is written when a frame first has that part, over the part not had for longest. A ring
larger than a slot is not drawn, nor is one past 35 different ones in a frame. A
whole-track slot is written when its columns (told by a hash of them) or its strip's size are
not what it holds: as a track's columns are made, which may be while it plays, and not once they all are. A scrolling slot is a ring of the
track's groups of detail rows, one a pixel row: a frame writes only groups that came into
sight or changed, and the slot is forgotten when its window's `key`, the rows of a group or
its width changes, or it held a whole track. The three scan-out buffers are drawn into in turn, so
the one the panel showed last is left alone a frame more.

The first frame may take 1000 ms (`config.display.first_frame_ms`) before
`FirstFrameNotDrawn`.

## The draw thread

`deck-draw`, on `board.cores.program`, in the default scheduling class, with a stack of
`config.display.stack_bytes` (64 KiB), of which its frame's list is about 14; the display
is made in place in the thread's own value (`Display.open`), tens of kilobytes that are
never on that stack. It is the only thread that has the display.

| Step | Detail |
|---|---|
| Start | opens the display, builds and shows the first frame, publishes, then says it is in place. The main thread waits for it to be in place or to have ended, with no limit of its own: the display's calls return, and the first frame is given 1000 ms (`first_frame_ms`) before `FirstFrameNotDrawn` ends the thread |
| Each turn | draws a frame if the last was shown; waits on its ring for the card to be readable or the watch to end; then looks whether it was asked to stop. Asked, it draws nothing more, and ends once the frame it gave is shown or late: none is on its way to the panel then, but for one that is late. Its wait on the card is taken back before the card is closed, so the display can be opened again at once |
| The watch | the panel's period times `config.display.watch_frames` (2); one that ends with no frame shown is a late period |
| Lost | `config.display.late_limit` (64) late periods in a row end the thread with `NothingShown`. A wait on the card that ends with nothing to read, or a read of its events that fails, ends it at once with `EventsLost`: the card is read without waiting, so no error of its can hold the thread from the stop |
| Its end | a display that cannot be opened, or is lost, ends the thread. One lost after its first frame was shown has its light put out; the main thread then ends the program with its display status |

What a frame is made from. Each value has two copies (`Draw.Copy`): once a frame, if its
generation has moved, it is read with one attempt into the copy not in use, which is then
the one in use. A read that meets a write leaves the copy in use as it is and counts one
`missed`:

| Value | Published by | Looked at |
|---|---|---|
| each deck's `engine.Report` | the deck's thread | every frame |
| each deck's lane, `lane.Said` (stem 0) | the disk thread | every frame |
| each lane's `waveform.Overview` | the disk thread | every frame |
| each lane's `waveform.Detail` | the disk thread | every frame |
| each deck's `engine.report.Points`: its hot cues, its stored loops, the beats of the loop it plays | the deck's thread, when they change | every frame |
| each lane's `lane.Marks`: its file's grid (about 3 KiB) | the disk thread, once a load | every frame |
| `Controls.Said`: each deck's `overlay.PanelView` (its core `Vinyl`, the overlay's times, `knob`), `menu`, `browser`, `focused`, `jog_display`, `end_warning`, `mixer`, `panel_lit`, `attenuator_left` | the controls thread | every frame, before the decks are made |
| `info.Status` | the main thread, each beat (`config.heartbeat.period_ms` 1000) | every frame while the menu is open |
| the peer's `Outgoing` | the disk thread | every frame while the menu is open |
| the listing, `disk.browser.View` | the disk thread | every frame while the browser is open (a page may be published again under one of its own generations, so the publication's is the one that counts) |
| `net.pairing.Pairing` | the deck-net thread | every frame, when the deck serves |
| `info.Versions` | read once by the main thread before the draw thread starts | never again |

The frame's time is `lit_ns`: when the playhead's row (y 360) of the frame drawn next is
lit, from the last flip's time, the panel's period and its blanking (`Display.litNs`);
before any frame was shown, the clock now. Each deck is drawn where it is heard at that
time (`engine.Report.heardFrame`, which the jog's display shows too), not at its next block.

The thread publishes `Draw.Said`: `frames`, `repeated`, `late`, `dropped`,
`missed`, `unread` (the rows the last frame's lanes showed as not read yet) and
`unread_frames` (the frames that showed any), the `times` of a frame's parts (below) and
`refresh_us`. The program logs it as one `draw:` line when `repeated`, `late` or `dropped`
moved or a longest time grew; when a mean time is 1 ms or more from the one last said
(`config.heartbeat.draw_mean_moved_us`) and 600 frames were drawn since
(`draw_mean_apart_frames`); and for `missed` alone only once 64 more are counted since the last line
(`config.heartbeat.draw_missed_said`): a read that meets a write is expected, one every
10 to 90 s measured on the unit. So the log's `reads missed` may be up to 63 behind the
count, at the program's end too; INFO does not show it.

A frame's parts (`Display.Times`), each with the longest since the display was opened and
the mean of the last 64 frames counted together, 0 before there are 64:

| Part | From | To |
|---|---|---|
| `begun` | the refresh that showed the frame before | the painting begun, the list made |
| `paint` | that | the stream encoded |
| `submit` | that | the graphics core's submit call returned |
| `drawn` | the submit call made | the graphics core done, by the kernel's time in the fence. A frame whose fence ended in an error is not counted |
| `commit` | the flip's call made | it returned |
| `shown` | that | the refresh that showed the frame |

`drawn` holds the submit call's own work: the kernel copies the stream and prepares its
buffers on the processor before the graphics core begins. So the core's share of `drawn` is
about `drawn` less `submit`, and the parts do not add up to a period. A frame is late when
`begun`, `paint` and `drawn` together reach one, or `begun`, `paint`, `submit` and `commit` do:
the flip is asked for once the submit has returned.

It keeps the panel's rate as far as its pictures are done in time. The display area's cases
hold two rules of that, neither by the host's time:

| Rule | Held by |
|---|---|
| A frame is begun before the refresh after the one that showed the last. The time from a frame shown to the next begun, its longest in the run (`Display.Times.begun`), is under one period | the draw thread's case. A thread that lets a refresh pass shows at best every second one a new frame, however soon its pictures are done |
| A flip asked for with its picture done is shown at the next refresh, by the kernel's count of them. One asked for as a refresh falls due may be the second's, so at least half of eight are to be the next's | the frame's path: the display's card and the graphics cores' alone, with a stream that draws nothing |

Between the two, that `Display.draw` asks for the flip as soon as the stream is submitted is
held by no case, nor that a flip asked for before its picture is done, as the program asks,
loses no refresh once it is: either fault would repeat refreshes and pass both cases. On the
unit it shows in `repeated`. How long a picture takes is not judged either: the graphics cores of the emulator's machine
work on the host's clock. The rate is read on the unit, from `repeated` and the times of the
program's `draw:` line.

## The frame

`scene.screen.build` writes the list from nothing, each part over the last:

| Order | Part | Drawn when |
|---:|---|---|
| 1 | the decks' view (`decks.build`) | always |
| 2 | the file browser (`browser.build`) | the browser is open |
| 2 | the settings menu (`menu.build`) | the menu is open and the browser is not |
| 3 | the selection's mark on a row or a button of either | the mark shows |
| 4 | the pairing box (`pairing.build`) | a code stands, or one ended less than `config.screen.pairing_said_ms` (3000) ago. An end later than the frame's time counts as just come: the two times are two threads' |
| 5 | the mark on CANCEL | the mark shows |
| 6 | each deck's flank block, and its panel while it is out (`overlay.build`) | the block always |
| 7 | the mark on a deck's block or a part of its panel | the mark shows |

The mark is a frame 2 wide in ink `focus` just inside the box of the target the controls
thread says (`Controls.Said.focused`; [controls.md](controls.md), "The controls thread's
state"), one of the three places above for the target it is on. It is drawn only in a frame
that shows its target. Where the target's foot has the bar of what is chosen, the bar stands
for the frame's foot. What moves the selection, and when its mark shows, is core's
`docs/spec/ui.md`, "Targets and the selection".

The list's size is worked when the program is built from each part's `worst` (the decks,
the larger of the menu and the browser, the pairing box, both overlays, the selection's mark).

| Ink | Number | Colour | For |
|---|---:|---|---|
| `background` | 0 | `#101010` | the ground; the dark over a locked overlay |
| `column` | 1 | `#202020` | the side columns, the bands |
| `label` | 2 | `#E0E0E0` | text, the pairing code's figures |
| `overview` | 3 | `#909090` | the whole-track strip |
| `position` | 4 | `#FFB300` | the playhead's mark on the strip |
| `playhead` | 5 | `#FFFFFF` | the playhead's line |
| `lane` | 6 | `#43A047` | the scrolling lane |
| `panel` | 7 | `#2C2C2C` | the ground of the overlay, the menu, the browser, the pairing box |
| `cell` | 8 | `#3C3C3C` | a cell, a tab, a button, a row that takes a touch |
| `dim` | 9 | `#686868` | text of what cannot be chosen or could not be had |
| `chosen` | 10 | `#FFB300` | the mark on what is chosen; INFO's headings |
| `cue` | 11 | `#E53935` | a deck's cue point: its tick on the strip, its line across the lane (a choice) |
| `loop` | 12 | `#00ACC1` | a deck's loop: its span on the strip and the lane, its in and out lines (a choice) |
| `hot` | 13 | `#AB47BC` | a deck's hot cues: each one's tick on the strip, its line and number on the lane (a choice) |
| `beat` | 14 | `#B0BEC5` | the grid's beats on the lane (a choice) |
| `focus` | 15 | `#FFFFFF` | the selection's mark |

## The face

core's `src/scene/face.zig`: Spleen 8x16, a monospaced bitmap face under the BSD 2-Clause licence,
vendored as core's `src/scene/face/` (its README says the release and the cut). Every glyph is 8
pixels across and moves the pen 8; a line is 16 tall, 12 above the baseline and 4 below
it, where a `g`'s or a `y`'s tail hangs. Its glyphs sit at the pen with no margin of their
own. The page is the face's glyphs in cells of 10 by 18, 25 across, eight rows (250 by 144),
which a display is given once.

| Has a drawing | Drawn as |
|---|---|
| U+0020 to U+007E | the face's: the ASCII characters, small letters their own |
| U+00A0 to U+00FF | the face's: Latin-1's, the accented letters among them (`é`, `ü`, `ñ`, `ß`) |
| a space, a no-break space | nothing, the pen moving on |
| a control (U+0000 to U+001F, U+007F to U+009F) | nothing, and no width (`draw.text`) |
| anything past U+00FF, and bytes that are not UTF-8 | the box: an outline as tall as a capital, one a character or a byte |

Every text is drawn one way, as its bytes are (`list.text`): a file's name, a desktop's,
a track's, the path. Text the program writes itself is in capitals, a refusal's word
among it.

## The views

### The ground, the side columns and the bands

| Part | Place | Ink | Numbers |
|---|---|---|---|
| The ground | x 0, y 0, 800 by 480 | `background` | `board.panel` |
| The left column | x 0, 120 wide, full height | `column` | `config.screen.flank_width` 120 |
| The right column | x 680, 120 wide, full height | `column` | the same |
| A deck's half | 280 wide: the left from x 120, the right from x 400 | | (800 - 2 * 120) / 2 |
| A deck's band | the top of its half, 56 tall | `column` | `config.screen.header_height` 56 |

A deck that holds a track (its report names a load and its lane says `ready` or `gone` for
the same load) has, in its band:

| Line | y | Text | Driven by |
|---:|---:|---|---|
| 1 | 2 | the track's name, from x + 2, cut to 276 pixels (34 characters) less what the pads' words take and a space: 26 characters beside `HOT CUE`, 22 beside `Q BEAT LOOP` | the lane's `Track.name` |
| 1 | 2 | what the deck's pads do, as its report says (`Report.view.pads`), dim, ending 2 pixels from the band's right edge: `HOT CUE`, `BEAT LOOP`, `SLIP LOOP` or `BEAT JUMP`; before it `Q` while QUANTIZE is on, and before that `S` while the deck's SLIP is, a space between each (`decks.padsText`). The pads are lit in HOT CUE alone ([links.md](links.md), "The lights module"): this says what a press will do in every mode | the deck's report: `view.pads`, `view.slip_on`, `view.quantize` |
| 2 | 20 | `PLAY` or `PAUSE`, at the left | the report's `transport` |
| 2 | 20 | the tempo, ending 2 pixels from the band's right edge: signed percent to two places, `+0.00%` at none, held to 99.99 | the report's `tempo`, parts a million |
| 3 | 38 | the next track: while it loads, `LOADING` and its name, dim, on the blink; refused, why, in `chosen`. With neither, where the cue point is: `CUE 1:23.45`, minutes and seconds to the hundredth into the track (`decks.cueText`); while the deck loops, the loop's length in its place: `LOOP 2.00 S` (`decks.loopText`) | the lane's `Said.asked`; the report's `cue` and `loop` |
| 3 | 38 | beside CUE or LOOP, ending 2 pixels from the band's right edge: the deck's tempo in beats a minute to the hundredth, `128.00` (`decks.bpmText`): its track's grid's tempo at the playhead (a tempo alone, the whole track's) at the deck's tempo. Nothing with no grid, or above `999.99` | the lane's `Marks`, its grid; the report's `tempo` |

A deck that holds no track shows in its band only what is asked of its lane: while a file
loads, its name dim on line 1 and `LOADING` dim on line 3, on the blink; refused, `NOT
LOADED` dim on line 1 and why on line 3 in `chosen`. No strip, lane or line. Why is
core's word for the refusal (`core.Refusal`), its parts spaced: `UNSUPPORTED RATE`, `NO
STICK`, `TOO LONG`. It stands until the next load is asked of the lane, which is state: it
has no time of its own (`screen_model.deckView`, `decks.build`).

Once the lane commits the next file, the track it held is let go: its pages are the next's,
and the deck's load reads as silence though its report still names it ([files.md](files.md),
the lane's `holds`). Until the next is ready the deck holds no track, and its band is a
deck's loading the next. It is never the old track's name, which nothing of it is heard
under.

### The overview strip and the scrolling lane

Drawn for a deck that holds a track.

| Part | Left deck | Right deck | Command | Drawn when |
|---|---|---|---|---|
| The strip | x 120, y 56, 20 by 424 | x 660, y 56, 20 by 424 | `wave_whole`, source the deck's number, ink `overview` | the overview read is of the deck's load |
| The loop's span | the strip's width, from the loop's in to its out, 1 tall at the least | the same | `fill`, ink `loop` at cover 64 | the loop is set or looping |
| The cue's tick | the strip's width, 2 tall, under the mark where they meet | the same | `fill`, ink `cue` | the track has a length |
| The playhead's mark | the strip's width, 2 tall | the same | `fill`, ink `position` | the track has a length |
| The lane | x 142, y 56, 256 by 424 | x 402, y 56, 256 by 424 | `wave_up`, source 2 + the deck's number, ink `lane` | the detail rows read are of the deck's load |
| The loop's span | the lane's width from the out's row to the in's, as much as the lane shows | the same | `fill`, ink `loop` at cover 48 | the loop is set or looping |
| The loop's in line | the lane's width at the in's row, 1 tall | the same | `fill`, ink `loop` | the loop is started, set or looping, and the lane shows the row |
| The loop's out line | the lane's width at the out's row, 1 tall; while the deck loops, 2, the second the row above | the same | `fill`, ink `loop` | the loop is set or looping, and the lane shows the row |
| The cue's line | the lane's width at the cue point's row, 1 tall, under the playhead's line | the same | `fill`, ink `cue` | the track has a length and the lane shows the cue's row |
| The playhead's line | the lane's width at y 360, 1 tall | the same | `fill`, ink `playhead` | always |

| Number | Entry | Value |
|---|---|---:|
| The strip's width | `config.screen.overview_width` | 20 |
| The mark's height | `config.screen.marker_height` | 2 |
| The cue's tick's height | `config.screen.cue_tick_height` | 2 |
| The loop's cover on the strip, on the lane | `config.screen.loop_strip_cover`, `loop_lane_cover` | 64, 48 |
| The out line's height while looping | `config.screen.loop_out_looping` | 2 |
| The space each side of the lane | `config.screen.lane_margin` | 2 |
| The line's row under the band | `config.screen.playhead_row` | 304 |
| The detail window's rows | `config.waveform.detail_rows` | 2048 |
| Detail rows a pixel row of the lane shows | `scene.decks.lane_group` | 2, which are 441 frames, 10 ms |

The mark is `min(at, frames) * (424 - 2) / frames` rows down the strip. The lane puts the
playhead's pixel row on the line, time running up: 304 pixel rows (3.04 s) to come above it,
119 below. The place is `frame * 256 / 441` in 256ths of a pixel row (`decks.placeOf`), whose
two detail rows are counted from the track's start; it has the greatest of each of their
fields. The cue's tick is `min(cue, frames) * (424 - 2) / frames` rows down the strip, as the
mark is; its line is as many pixel rows above the playhead's line as the cue is ahead of where
the deck is heard, below as it is behind, to the nearest (`decks.rowOf`); the loop's in and out
lines the same.

### Cues and loops

The deck's cue point and loop are the engine's ([deck.md](deck.md), "Cues and loops"),
said in its report (`engine.Report`: `cue`; `loop`, its state and its in and out). Drawn
as "The overview strip and the scrolling lane" and the band's third line say:

| Where | Cue | Loop |
|---|---|---|
| The overview strip | a tick 2 tall across the strip at the cue's place, ink `cue` | set or looping: the strip between in and out under ink `loop` at cover 64 |
| The scrolling lane | a line 1 tall across the lane at the cue's row, ink `cue` | started: its in line alone; set or looping: the lane between in and out under `loop` at cover 48, its in and out lines 1 tall in `loop`; while the deck loops, the out line 2 tall |
| The band's third line, while no next track is loading or refused | `CUE 1:23.45` | while looping, `LOOP 2.00 S`, the loop's length, in place of the cue's line |

A deck's hot cues and the beats of the loop it plays are its thread's other publication
(`engine.report.Points`, [deck-thread.md](deck-thread.md#the-points)), read by the draw
thread when its generation has moved and shown only over the report of the same load
(`threads/screen_model.zig`, `deckView`):

| Where | Shows |
|---|---|
| The overview strip | each hot cue a tick 2 tall across the strip at its place, ink `hot`, under the cue's tick; each stored loop its span under `loop` at cover 32 (half the deck's own loop's), under the deck's own |
| The scrolling lane | each hot cue in the lane's sight a line 1 tall across the lane at its row, ink `hot`, with its number (1 to 8) over the line's left end; each stored loop's in and out lines, 1 tall, `loop` at cover 128, under the deck's own loop |
| The band's third line | while the deck loops a loop two to a power beats long by its track's grid, `LOOP 4 BEATS` (`LOOP 1 BEAT`, `LOOP 1/2 BEAT`) in place of its seconds |

The track's grid is its file's: the lane's marks as the disk thread publishes them
([files.md](files.md), "A track's marks at a load"), which a deck takes and never changes,
so the draw thread reads them where the deck's thread does and shows them only over the
report of the same load. With a grid of beats (not a tempo alone, which has no beat's
place):

| Where | Shows |
|---|---|
| The scrolling lane | a line 1 tall across the lane at each beat in its sight, ink `beat`, under everything else drawn on it: a bar's first whole (every fourth from the grid's stated bar, or from its first beat when the file states none), the others at cover 96. No beat before the track's start or past its end. Beats nearer than 8 rows (above 750 a minute at this lane) draw none: lines that close say nothing, and the list holds a known most, 53 a lane |
| The band's third line | the deck's tempo in beats a minute, as "The ground, the side columns and the bands" says; this a tempo alone gives too |

The frame's worst list, with eight hot cues, eight stored loops and 53 beats a deck in
sight and the selection's mark, is 435 commands and 1,824 glyphs at this layout:
the list's size, and the painter's.
The covers, the 8 rows and the two inks (`hot` `#AB47BC`, `beat` `#B0BEC5`) are core's
`scene` defaults. User-selectable point colours require more palette entries. One ink
for every hot cue until the palette grows, the number saying which.

### The flank block

One a deck, in its side column, drawn in every frame (`targets.opener`, `overlay.block`).

| | Left | Right |
|---|---|---|
| Place | x 8, y 60, 104 by 112 | x 688, y 60, 104 by 112 |

It is a `cell` with six lines of text: `BRAKE`, its time, `START`, its time, `LIFT`, its
time, as last set: a deck's instant start, which makes its start take no time, is not shown here. A time is seconds to two places (`0.70 S`) or `INSTANT` at 0
(`overlay.valueText`). The text stands 4 in from the block's top, its left and its foot, and 4 lie between a
time and the next label (`config.screen.overlay_block_pad`, `overlay_block_gap`). While the deck's settings are locked the `background` ink is laid
over it at `config.screen.overlay_dark` (176). A touch anywhere on it shows the deck's
panel or keeps it up, locked or not.

### The brake, start and lift panel

One a deck, against its outer edge under its band (`targets.panel`, `overlay.panel`).

| Number | Entry | Value |
|---|---|---:|
| Top | `config.screen.overlay_top` | 60 |
| Width | `config.screen.overlay_width` | 264 |
| A row's height | `config.screen.overlay_row` | 40 |
| Space round and between cells | `config.screen.overlay_pad` | 8 |
| Stays after the last adjustment | `config.control.overlay_hide_ms` | 1500 |
| A pop, out or in | `config.control.overlay_pop_ms` | 150 |
| The dark's cover | `config.screen.overlay_dark` | 176 |

The panel is 264 by 296: the left deck's at x 120, the right's at x 416. Six rows of two
cells, each 120 by 40:

| Row | Left cell | Right cell |
|---:|---|---|
| 0 | `BRAKE` and its time | `START` and its time |
| 1 | `LIFT` and its time | `LOCK` |
| 2 | `IMMEDIATE` | `TURNTABLE` |
| 3 | `POWER OFF` / `SLOW ON` | `BEAT` (dim) |
| 4 | `1/8` (dim) | `1/4` (dim) |
| 5 | `1/2` (dim) | `1` (dim) |

| Thing | Rule |
|---|---|
| An adjustment | a turn of VINYL SPEED ADJUST past `config.control.knob_dead_band` (8 readings), a touch on the flank block, or a touch on the panel while it is whole |
| Growing | from the deck's outer edge over a pop, width `1 - (1 - f)^2` of the whole; the box alone, no text, until whole |
| Hiding | shrinks the same way from 1500 ms after the last adjustment |
| Adjusted while it shrinks | grows back from the size it has, not from nothing (`overlay_times.Times.adjust`): the box never jumps |
| Never adjusted since the start | gone, whatever the clock (`Times.adjusted_ns` 0) |
| Whole | only then are its cells drawn and its targets live |
| Which time the knob sets | LIFT while JOG MODE is held or within `config.control.shift_cool_down_ms` (500) of its release; else START while SHIFT is held or cooling the same way; else BRAKE |
| The knob's mark | a bar 2 tall in `chosen` along the foot of the cell the knob sets |
| The knob's place, blinking | while the knob has not caught the value it sets and has been read, that cell's value line shows the knob's own place on the blink, and nothing when the blink is off; once caught, the value, steady |
| A preset's mark | the same bar on the preset whose brake and start are the ones in force |
| The lock's mark | the same bar on `LOCK` while locked |
| Locked | `background` at cover 176 over the whole panel but the `LOCK` cell, in four fills; the box is dark while it pops too |

| Preset | Entry | Brake, start (ms) |
|---|---|---|
| `IMMEDIATE` | core's `vinyl.presets`, `.immediate` | 0, 0 |
| `TURNTABLE` | core's `vinyl.presets`, `.turntable` | 700, 700 |
| `POWER OFF` / `SLOW ON` | core's `vinyl.presets`, `.power` | 4000, 2000 |

Touch targets (`targets.hit`), live while the panel is whole, acted on when the finger goes
down:

| Target | Does |
|---|---|
| `LOCK` | toggles the lock; unlocked, the knob must catch its value again |
| `IMMEDIATE`, `TURNTABLE`, `POWER OFF` | sets brake and start together and sends the deck each that moved; the knob must catch the new value before it sets anything; refused while locked |
| `BEAT`, `1/8`, `1/4`, `1/2`, `1` | nothing |
| `BRAKE`, `START`, `LIFT`, the space between cells | nothing but keeping the panel up |

A change by the lock, a preset or a knob's turn that set a value is kept on a drive
([files.md](files.md)).

### The settings menu

Between the side columns under the bands: x 120, y 56, 560 by 424 (`targets.menu`), ink
`panel`.

| Number | Entry | Value |
|---|---|---:|
| A tab's height | `config.screen.menu_tab` | 40 |
| A row's height | `config.screen.menu_row` | 24 |
| Space round its parts | `config.screen.menu_pad` | 8 |

| Part | Place |
|---|---|
| The tabs | five cells (`config.screen.menu_tabs`) 102 by 40 at y 64, named by the program (`control/menu.zig` `tab_names`): `DECK` x 128, `MIXER` x 238, `SYSTEM` x 348, `INFO` x 458, `NETWORK` x 568; a bar 2 tall in `chosen` along the foot of the one shown |
| The rows | fifteen at once (`targets.rows_fit`), from y 112, x 128, 544 wide. Its text stands a character in from each end: a label from x 136, 96 wide (12 characters, `config.screen.menu_label_chars`), a value from x 232, 432 wide (54 characters) |

| Control | Does |
|---|---|
| MENU pressed, menu closed | opens it on the tab last shown (INFO at the start) |
| MENU pressed, menu open | closes it |
| MENU pressed, browser open | closes the browser and opens the menu on the tab last shown |
| A touch on a tab | shows that tab from its top |
| The browse knob turned | moves the selection along the tab's rows by its steps, held at each end; the rows scroll to keep it in sight, and only INFO's are more than are shown, by 4 |
| The browse knob pushed | a touch on the row the selection is on |
| A touch on a row | see each tab |

A key found already down at a link's first reply is not a press.

| Tab | Row | Label | Value | A touch |
|---|---:|---|---|---|
| DECK | 0 | `JOG DISPLAY` (a cell) | `INFO`, `SIMPLE` or `ARTWORK` | steps to the next of the three, kept on a drive ([jog-display.md](jog-display.md)) |
| DECK | 1 | `END WARNING` (a cell) | `ON` or `OFF`; `ON` by default | the other value, kept on a drive: whether a jog's ring blinks while its track runs out ([links.md](links.md), "The lights module") |
| MIXER | 0 | `CH FADER` (a cell) | `CURVE 1`, `CURVE 2` or `CURVE 3`; `CURVE 2` by default | steps to the next of its values, round to the first, kept on a drive and written in the mixer's frame ([links.md](links.md), "The mixer's settings"); each of MIXER's rows alike |
| MIXER | 1 | `CROSSFADER` (a cell) | `CURVE 1`, `CURVE 2` or `CURVE 3`; `CURVE 2` by default | as row 0 |
| MIXER | 2 | `MASTER ATT` (a cell) | `0DB`, `-6DB` or `-12DB`; `0DB` by default; `AS LEFT` while where it stands is a program's before this one and not known ([machine.md](machine.md), "With the mute open") | as row 0; from `AS LEFT` to `0DB` |
| MIXER | 3 | `BOOTH ATT` (a cell) | `0DB`, `-6DB` or `-12DB`; `0DB` by default | as row 0 |
| MIXER | 4 | `EQ CURVE` (a cell) | `EQUALIZER` or `ISOLATOR`; `EQUALIZER` by default | as row 0 |
| MIXER | 5 | `MASTER EQ` (a cell) | `MASTER` or `MASTER+BOOTH`; `MASTER` by default | as row 0 |
| MIXER | 6 | `LIMITER` (a cell) | `ON` or `OFF`; `ON` by default | as row 0 |
| SYSTEM | 0 | `PAIR` (a cell) | `WITH THE DESKTOP`; `NOT SERVING` dim when no pairing was read | asks the deck-net thread for a code, when one was read |
| NETWORK | 0 | `9P CLIENT` | `DISCONNECTED`, `CONNECTING`, `CONNECTED` | |
| NETWORK | 1 | `SERVER` | the server's name, `UNNAMED`, or `--` | |
| NETWORK | 2 | `SERVER IP` | its address, or `--` | |
| NETWORK | 3 | `PORT` | its port, or `--` | |
| NETWORK | 4 | `FILES` (a cell) | `BROWSE SERVER`; `NO SERVER` dim | opens the file browser |

INFO's nineteen rows (`control/menu.zig` `InfoRow`, `screen_model.value`). A heading is its label in `chosen`.
A value that could not be had is dim.

| Row | Label | Value | From |
|---:|---|---|---|
| 0 | `VERSIONS` | heading | |
| 1 | `BUILD` | the commit, then `CORE` and the first seven places of zlktr-core's commit it was built with (`build.zig.zon`'s, or a fork's), then ` CHANGED` for a build from changed files | the build (`build_version`) |
| 2 | `KERNEL` | the release, or `--` | `uname` |
| 3 | `BOOT LOADER` | the version, then our build of it when the tree names one; `--` | `/proc/device-tree/chosen/u-boot,version`, `.../zlktr,u-boot-build` (a loader from its build 36ecbea7) |
| 4 | `HARDWARE` | heading | |
| 5 | `LINK ERP` | `N/S OUTPUTS OPEN` or `N/S OUTPUTS NOT OPEN`, or `SILENT` | the controls thread's count of replies, over a beat, and the outputs as it last confirmed them (`Controls.Said.outputs`) |
| 6 | `LINK MIXER` | `N/S`, or `SILENT` | the controls thread's count of replies, over a beat |
| 7, 8 | `LINK JOG L`, `LINK JOG R` | `N/S`, then `DRAWN N/S` (the display frames written it a second), `REOPENED N` and `GAPS N` when not 0; `SILENT` | the deck's own counts; the frames, the controls thread's (`Controls.Said.written`) |
| 9 | `SOUND` | each deck's phase (`RUNNING`, `SUSPENDED`, `TRYING`, `FADING`, `OPENED`, `DONE`, `FAILED`, `--`), then `UNDERRUNS N`, both decks' summed | the decks' reports and counts |
| 10 | `DISPLAY` | `61.6 HZ REPEATED N` at the panel's 16.24 ms a refresh, or `--` | `Draw.Said` |
| 11 | `TOUCH` | `FOUND`, or `NOT FOUND` | `Controls.Said.touch` |
| 12, 13 | `USB 1`, `USB 2` | `EMPTY`, or `CHECKING`, `REFUSED` (with core's word for why: `NOT EXFAT`, `UNREADABLE` or `NOT MOUNTED`), `MOUNTING`, `PRESENT`, `LEAVING`, `EJECTED`, `STUCK` and the volume's name | the disk thread's `volume.State` |
| 14 | `TEMPERATURE` | `48.3 C`, or `--` | `/sys/class/thermal/thermal_zone0/temp` |
| 15 | `NETWORK` | heading | |
| 16 | `ETHERNET` | the interface, then `UP N MB/S`, `UP`, `DOWN` or `NOT READY`; `NOT FOUND` | `/sys/class/net/<name>/operstate`, `speed` |
| 17 | `ADDRESS` | the deck's IPv4 address as discovery announces it (the DHCP lease while there is one, else the link-local address), `NONE`, or `--` | `os.net.find`, the one way discovery finds the interface |
| 18 | `PEER` | the last desktop paired, by its name; `UNNAMED`; `NONE`; `NOT SERVING` | `net.pairing.Pairing` |

The status is made by the main thread at each beat (`lifecycle.gather`) on the last one: a
source read while it was being written keeps what it said last. A rate is the count's move
since the source was last read, as a second's worth (`info.perSecond`).

### The file browser

In the menu's place (core's `src/scene/browser.zig`). Its first page is the sources: `USB 1`, `USB 2`
and `DESKTOP`. Entered, a source's folders are listed from its root (a stick's own root, the
desktop's `lib`), a page of core's `constants.browser.rows_most` (32) names sorted by their bytes, a name
beginning `.` never shown (`disk/browser.zig`).

| Part | Place |
|---|---|
| The toolbar | six cells 84 by 40 at y 64, placed as the tabs are (`targets.topCell`): `UP` x 128, `OPEN` x 220, `PREV` x 312, `NEXT` x 404, `REFRESH` x 496, `CLOSE` x 588; a label is dim when its button does nothing now |
| The path | one dim line at y 112: `SOURCES` on the first page, else the source's name and the folders below its root (`USB 1/a folder`, `DESKTOP/a library/audio`), cut to 544 pixels, 64 characters at most (a run's most, `draw.text.run_most`), and two characters short of what stands beside it |
| Beside the path | at the line's right end, dim, on a page that is ready: `33-64 OF 900`, the page's rows in the folder, where the deck holds all of the folder's names; `2 NOT SHOWN`, the names that are no names |
| The rows | eight at once (`targets.browser_rows_fit`), each 544 by 40 (`config.screen.overlay_row`) from y 136, placed as a tab's rows are (`targets.rowAt`) |
| A row | a `cell`; the name, from a character in, 52 characters at most, ending a character short of the row's end; across the middle of the row's end, 108 wide (`config.screen.browser_row_end`, `targets.browserRowEnd`), dim, `DIR` or `FILE`; on the first page a present stick's `EJECT` in the label's ink on panel grey, an ejected one's `EJECTED`, else `EMPTY`; the desktop `PRESENT` or `NO SERVER` |
| The row chosen | the mark along its foot (`cell.mark`), as a chosen cell of the overlay or the menu has; its name in `chosen` |

A message takes the first row's place, dim, and no rows are drawn:

| Message | When |
|---|---|
| `READING FILES` | a request is on its way, or the page is being read |
| `EMPTY FOLDER` | the page is ready and the folder has nothing to show |
| `NAMES CANNOT BE SHOWN - RENAME THEM ON A COMPUTER` | the page is ready and the folder has only names that are no names |
| `NO LONGER THERE - CHECK THE DRIVE OR THE DESKTOP` | the read failed: `gone` |
| `NO ANSWER IN TIME - PRESS REFRESH TO TRY AGAIN` | `late` |
| `FOLDER NOT FOUND - PRESS UP` | `not_found` |
| `NOT A FOLDER - PRESS UP` | `not_a_file` |
| `FOLDER CANNOT BE OPENED - PRESS REFRESH OR UP` | `refused`: `REFRESH` shows the folder again where a folder in it has too long a path |
| `READ FAILED - PRESS REFRESH TO TRY AGAIN` | `failing` |

Core has a line for `no_space` and `read_only` too, which no read of a folder gives.

| Control | Does |
|---|---|
| BROWSE pressed | closes the menu; opens the browser, or closes it if open |
| The browse knob turned | moves the choice by its steps, held to the page; the rows scroll to keep it in sight. The selection goes with it, from a button to the rows; where the page has no row to choose it stays on the button |
| `OPEN`, or the browse knob pushed on the row chosen | enters the chosen folder, or on the first page the chosen source when it is there |
| The browse knob pushed elsewhere | a touch on the button or the stick's `EJECT` the selection is on |
| A touch on a row | chooses it |
| A touch on a present stick's `EJECT` (the first page) | ejects it: what is owed it written, then let go; its row then says `EJECTED`, and it may be pulled |
| `UP` | the folder above; at a source's root, the first page |
| `PREV`, `NEXT` | the page before or after, when there is one |
| `REFRESH` | reads the folder again, when a source is entered |
| `CLOSE` | closes the browser; put up from NETWORK's FILES row, it shows the menu again as it was |
| LOAD, with the browser open | loads the chosen file into that deck; nothing for a folder or on the first page |
| LOAD, with the browser closed | closes the menu and opens the browser on the source last used (the first page when that source is gone); nothing is loaded |
| MENU | back to the menu |

A choice belongs to one generation of the page: a page of another generation shows no row
chosen, and a control acts on nothing until the controller has that page. A page that is
not ready, or whose count of rows differs from the last, is met at its first row with its
rows at the top, and a stick's row end ejects it only on a page that is ready with nothing
asked of it (Core's `docs/spec/ui.md`, "The model"). While a request
waits (`pending`), of the toolbar, the rows and LOAD only `CLOSE` acts, and no row can be
chosen: the browse knob's turn puts the selection on `UP`, or leaves it on the button it is
on, and a pointing device's roll goes along the buttons. MENU and BROWSE still act.

### The pairing box

Centred under the bands across both decks: x 160, y 156, 480 by 224 (`targets.pairing`),
ink `panel`.

| Number | Entry | Value |
|---|---|---:|
| Width, height | `config.screen.pairing_width`, `pairing_height` | 480, 224 |
| CANCEL's width | `config.screen.pairing_cancel_width` | 160 |
| How long it says why a code ended | `config.screen.pairing_said_ms` | 3000 |

| While | Shows |
|---|---|
| A code stands | `TYPE THIS CODE ON THE DESKTOP` at y 168; the six digits as seven-segment figures, each 40 by 64 with strokes 8 wide, 16 apart, from x 240, y 196; `N S LEFT  N TRIES LEFT` at y 276 (whole seconds rounded up, held to 999; tries held to 9; `1 TRY` for one); `CANCEL`, a cell 160 by 40 at x 320, y 332 |
| A code ended less than 3000 ms ago | `PAIRED`, `TIMED OUT`, `TOO MANY TRIES` or `CANCELLED` across its middle; under `PAIRED` the desktop's name, when known |
| Otherwise | nothing |

While the box is up a touch that goes down on it never reaches the menu or the browser
beneath. On `CANCEL`, while a code stands, it asks the deck-net thread to cancel. The
selection is on `CANCEL` then. The browse knob's first turn or push shows its mark there and
does nothing else, so that a push meant for what the box came over cancels nothing; a push
after that is a touch on it, and a turn is nothing.

### The question box and a progress

Two parts of core's scene that this program never puts up: it asks no question and has no
tool at work. What an input does to them is core's `docs/spec/ui.md` ("A question", "A
progress"). Their sizes are in `config.screen` because the scene is made for a panel with all
of its sizes.

| Number | Entry | Value |
|---|---|---:|
| The question box: its place and size | the pairing box's | |
| Its two buttons | each of CANCEL's size, CANCEL left; the space between them `question_button_gap` | 40 |
| A progress: its place and size | the menu's | |
| From the menu's top to its heading, to the line that the unit must stay on, and to the step | `progress_heading_top`, `progress_keep_top`, `progress_step_top` | 16, 48, 96 |
| To its bar, the bar's height, to its figures, and to the lines of what was said | `progress_bar_top`, `progress_bar_height`, `progress_figures_top`, `progress_said_top` | 120, 16, 144, 192 |

### The blink

One blink for the whole screen (`screen.Frame.blinkOn`): on for
`config.screen.blink_frames` (15) of the panel's refreshes and off for as many. The
refresh a frame falls on is the display's last count plus the periods from then to the
frame's lit time, to the nearest (`screen.refreshOf`). Two things blink: a deck's
`LOADING` line on its band while its next track loads (`decks.build`), and the knob's place
on the overlay while the knob has not caught the value it sets (`overlay.build`).

### The backlight

The draw thread holds the panel's light (`src/devices/lights/Backlight.zig`) and raises it when the controls
thread says it may come up (`Controls.Said.panel_lit`), a write a frame at the most, in step with
the frames it gives. When that is, and what a start that finds the light on or off does, is
[machine.md](machine.md)'s ("The start", "With the mute open"). The stop leaves it.

## A touch, in order

The controls thread reads the touch screen's device, turns each report into a pixel of the
panel (`src/devices/links/touch.zig`, `config.touch`) and gives it to `step`. One touch is tried
against these in turn; the first that takes it ends it.

| Order | Target | Takes |
|---:|---|---|
| 1 | each deck's flank block | any report on it |
| 2 | each deck's panel, while whole | any report on it; a target's action when the finger goes down |
| 3 | the pairing box, while up | a finger going down on it |
| 4 | the file browser, while open | a finger going down |
| 5 | the settings menu, while open | a finger going down |

## Tests

| What | Where | Kind |
|---|---|---|
| Commands, the list, text, waveform arithmetic, the contract, pacing | zlktr-core's `draw`, its own tests | pure, in core |
| The decks' view, the tempo's text, where a deck is heard | core's `src/scene/decks.zig` | pure |
| The overlay's cells, marks, blink, dark, pop | core's `src/scene/overlay.zig` | pure |
| Every target's place, hit-testing, the overlay's times | core's `src/scene/targets.zig` | pure |
| The menu's tabs and rows: what a touch on a row acts on; as it compiles, a name a tab | `src/deck/control/menu.zig` | pure |
| The menu's tabs and rows: a heading, a dim row, a row to touch, the scroll, the largest | core's `src/scene/menu.zig` | pure |
| What each menu row says of the program | `src/deck/threads/screen_model.zig` | pure |
| The browser's largest frame, a stale page, the chosen row's mark, a long name short of the row's end | core's `src/scene/browser.zig` | pure |
| The pairing box | core's `src/scene/pairing.zig` | pure |
| The face: every printable character to U+00FF its own glyph, the box past it, the page as the file draws it | core's `src/scene/face.zig` | pure |
| The blink, the refresh count, the largest frame fits | core's `src/scene/screen.zig` | pure |
| INFO's values from their bytes | `src/deck/app/info.zig` | pure |
| Touches and keys to the menu, browser, overlay | core's `src/ui/model.zig`; `src/deck/control/step.zig` | pure |
| The listing: paging, sorting, stale choices | `src/deck/disk/browser.zig` | pure |
| The painter's quads, runs and scrolling slot; a ring's part against core's reference painter, and when its slot is written; the stream; the card's commit and turn of buffers | beside each file of `src/deck/display/xdj_xz/` | pure |
| The frame at the scene's list's largest fits the painter's vertices and stream | `src/deck/display/xdj_xz/Painter.zig` | pure |
| A card's events: none yet, and a card that cannot be read | `tests/system/deck/card_test.zig` | system |
| The card found, its mode set | `tests/machine/display/card_test.zig` | machine |
| A stream submitted, flipped, shown once it is drawn; a flip asked for with the drawing done shown at the next refresh | `tests/machine/display/frame_test.zig` | machine |
| The display whole with the scene's frame; asked what was shown with nothing to say, it does not wait | `tests/machine/display/display_test.zig` | machine |
| The picture of each thing a list asks for | `tests/machine/display/picture_test.zig` | machine |
| The draw thread: the picture follows what is published (decks, what a deck's pads do as its report says, a deck's hot cue and stored loop and no other load's, a beat of its file's grid, overlay, menu, browser, pairing box, the selection's mark on the target said and none when none is said); a stop at any place in a refresh, with no frame left on its way, nothing of the display held and the light as it was; the light kept with the picture at a stop, and left by a start that finds it at its level; one found off with the display, out or part way staying so until the controls say it may come up, then rising from there; the display lost while it is shown, the light put out; each frame begun before the refresh after the last was shown; the rows in sight shown as not read counted: 48 with the window still at the track's first row and the playhead 7.67 s in, none with the window moved as the loader moves it | `tests/machine/display/thread_test.zig` | machine |
| INFO's reads of the kernel | `tests/machine/deck/info_test.zig` | machine |
| INFO's address as the interface's addresses change: none, link-local, then a lease, the lease lost, and a lease that came before the link-local address; the kernel's word of every change heard by a watch, each route's by itself. The interface is set by rtnetlink to the states the image's scripts leave; the scripts themselves are asked of the root image's start | `tests/machine/deck/address_test.zig` | machine |
| MENU, BROWSE, a deck's knob and a touch through the controls thread to `Controls.Said` | `tests/machine/far/controls_test.zig` | machine |
| A finger on a flank block through the controls thread and the draw thread to the panel on the picture | `tests/machine/display/touch_picture_test.zig` | machine |
| The browser's and pairing's requests reach their rings | `tests/system/deck/controls_test.zig` | system |

The areas are `deck` (the pure suites), `display`, and `far`.

## To change it

| To | Change |
|---|---|
| Move or size a part | its entry in `config.screen`, or its place in `targets.zig` when a touch reads it |
| Add a touch target | in Core: its box and its place in `targets.at` (`scene/targets.zig`), its drawing in the scene, what a press on it does in `ui.step`; here, what that leaves to this program in `step.zig` `carry` |
| Add a view | in Core: a part of core's `scene` with `build` and `worst`, its place in `screen.build` and in `screen.List`'s sums; then `build.zig.zon` moved to it here |
| Add a row to a tab | the tab's enum in `control/menu.zig`, its label and value in `threads/screen_model.zig`, what a touch on it acts on in `menu.partOf`, and what that does in `step.pressedRow` |
| Add an INFO value | a field of `info.Status`, its read in `lifecycle.gather`, its row |
| Add an ink | `palette.zig`: the number and its colour, in step |
| Add a character | its drawing in `face.zig` `drawn`, its case in `drawing` |
| Add a draw operation | a case of `cmd.Op`, a call in `list.zig`, its case in `Painter.paint` |
| Give the draw thread a new value | a field handed to `Draw.init`, read once in `Draw.frame` |

The scene never names a colour or a device, and reads nothing but what `build` is given:
the same inputs are the same list. A frame larger than the list, or a list larger than
the display's limits, fails the build.

## Proposed

Review the proposed layouts at panel size. Validate timing and contrast on hardware.

### Implemented layouts awaiting validation

| Choice | Where |
|---|---|
| The panel's six rows, LIFT and LOCK in row 1, BEAT in the presets bank's fourth place | "The brake, start and lift panel" |
| The overlay's greys (`panel` `#2C2C2C`, `cell` `#3C3C3C`, `dim` `#686868`), the amber mark | "The frame" |
| The pop, 150 ms, and its ease | `config.control.overlay_pop_ms` |
| The blink, 15 refreshes on and 15 off | `config.screen.blink_frames` |
| The presets' values: 0/0, 0.70/0.70, 4.00/2.00 s | core's `vinyl.presets` |
| The flank block's six lines | "The flank block" |
| The menu's tabs, rows and their sizes; INFO's wording | "The settings menu" |
| The pairing box: seven-segment figures, its lines, CANCEL | "The pairing box" |
| The hot cues' and the beats' inks, a stored loop's and a beat's covers, the fewest rows between drawn beats, what the pads do and the tempo in beats a minute on the band | "Cues and loops" |

### The mixer's settings

The MIXER tab holds the mixer's seven validated settings: the menu's rows table
above (`control/menu.zig` `MixerRow`, `threads/screen_model.zig`). Their meaning is core's settings table (rows
`mixer.*`); the bytes are the links line's ([links.md](links.md), "The mixer's settings").
Five more are proposed, and the control tones after them ([links.md](links.md), "Proposed: the
rest of the mixer's settings"): rows after the seven, each a cell stepped by a touch.
A setting of one of a few values is the label and its value in a cell, and a touch or the
browse knob's push steps it to its next value, as JOG DISPLAY does. How a number in a range is
changed is proposed in core's `docs/spec/ui.md`, "The menu".

A change is kept on a drive as the deck's other settings are. The tab scrolls as INFO does
when its rows outnumber fifteen.

### A file browser for a stick

Built: [the file browser](#the-file-browser) above. Not built: a
file a deck holds marked `L` or `R` at its row's right; the volume's name on the first page;
the library's lists in place of the folders, when the disk line's library is built.

### What is core's

The drawing library is core's `draw` and the scene core's `scene`. A machine's numbers reach
the scene as one compile-time value, `Scene(layout)`, which the deck makes once from `config`
(`src/deck/screen.zig`). It takes a screen model of plain fields and core's own types, and
knows nothing of the program: `threads/screen_model.zig` makes the model from what the draw
thread reads, and its tests hold what each row says. The desktop builds the same list from a
model it makes. A display meets `draw.display`'s contract with its machine's graphics; the
unit's (`xdj_xz`) is here. The emulator's pictures check the unit's driver, and a picture of
the whole program on the unit closes a row.

## Open

- The face stops at U+00FF: a name in another script (Greek, Cyrillic, Japanese) or with a sign past Latin-1 (`€`, a curly quote) draws a box for each such character. A face holds 256 code points; a block of more is the drawing library's to add.
- The face's strokes are a pixel wide; check it on the panel.
- `BEAT` and the four beat fractions are drawn dim, hit-tested and discarded: no setting is bound to them.
- A waveform is one ink: a bar as wide as the peak, brighter with the high band. The low and mid bands are not drawn.
- A menu's value over 54 characters is cut. None the program says of itself is longer; a name it is given (the server's, the last desktop's) may be.
- The browser's path line draws the path's first 64 characters: a deep folder's own name is cut off.
- The overlay's layout and greys, `overlay_pop_ms` (150), `blink_frames` (15) and the three presets' values are choices; verify them on the panel.
- After a preset is touched the knob sets nothing until it reaches or passes the preset's value, a value at either end being reached within `config.control.knob_dead_band` (8 readings) of that stop (core's `vinyl.Vinyl.choose`). Whether the knob should instead take the time over at its first turn is open.
- Nothing of the scene sends a `ring` yet. What a beat pulse's parts cost to work out on the unit's processor is not measured: each is a square root a pixel, and up to four products for each segment it draws, over 48 by 48 pixels at the design's size. A deck has up to 6 to work out as its pulse comes, then up to 2 as a segment begins, and in 4/4 none once its bar has gone round.
- The picture tests assert the blended colours of the emulator's model of the graphics core, not the unit's.
- On the unit the overlay, the INFO values, the pairing box and the blink are unverified; so is the painter's ring of scrolling rows.
- MENU, BROWSE, the browse knob's push and its rotation are fields of the control map (`src/devices/links/control_map.zig`) stated from the firmware analysis, each seen on the unit in a few presses or clicks of one capture.
- The scene's own tests carry the XDJ-XZ's layout as their data (`layout.for_tests`), beside the program's `config`, which gives the running scene its values: a change to a layout number is made in both, and the tests then say what moved.
