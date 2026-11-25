# The screen: portable drawing primitives, a driver behind them, and the order of work

A plan for stream G (the scene, the display, the GPU) and the screen's half of the
controller, asked for by Colin on 2026-11-22. A proposal: nothing in it is built, and nothing
in it is decided unless it says who decided it.

Colin, 2026-11-22, as written: "We are going to start porting over the UI. [...] We need to
make se we care exposing a set of primitives that are portable and can have many backend
drivers. We need to make sure we are not pricing, and there is ideally a constant time and
memory implementation, especially on the library proving the api side. Investigate and build
a development plan." He meant "blocking" (Z1, answered).

Its ids are its own: `L` what was found, `N` a number to measure, `U` a step, `Z` a question
for Colin. `R` is zlktr-core's review, `P`, `F`, `M` and `Q` the
[prototype plan](prototype-plan.md)'s, `T` and `Y` the [files plan](files-plan.md)'s.

## The answers, as things stand

| Asked | Answer |
|---|---|
| Where the screen is ported from | xzii's `deck/ui/` (2,244 lines), `deck/gfx/` (2,437), `deck/display/` (1,823) and the frame loop in `deck/runtime/Ui.zig`. About 7,000 lines, of which the running program reached roughly half: one view of two decks, drawn by the 3D core alone (L1, L2) |
| Is there a portable set of primitives today | Nearly. xzii's draw list is already the seam, and the program emitted five things through it. It is not portable as it stands: a command borrows a string, carries floats, and its look is in places whatever one GPU's sampler makes of it (L3, L4) |
| Is the side that gives the API constant in time and memory | The list is: a fixed store, a push of one command, an overflow counted. What is behind it is not: a waveform rewrites every row in sight after a jump (about 495 KB in one frame), and the hand-over to the GPU took up to 15.2 ms on the unit (L5, L6) |
| Does anything wait | The library waits for nothing. One kernel call in the driver can: the GPU's submit. Drawing is on its own thread so that nothing else stands behind it (Q5, answered), and why that call takes so long is to find: a trace on the unit, the kernel's session its author (N1) |
| Can many drivers sit behind it | Yes, as types: a driver is checked against one contract at compile time and a build takes one. No table of function pointers. One driver is built, the unit's; what keeps the contract honest without a second is in [many drivers, one path](#many-drivers-one-path) |
| What is proposed | A library of its own, `src/draw/`: three primitives, placed glyphs, a stated cost for each command, a driver's contract, the frame's pacing as a pure turn. Over it the scene (`src/deck/scene/`), under it one driver (`src/deck/display/xdj_xz/`), and a thread that joins them |

## What this covers, and where it stops

| | |
|---|---|
| In | The primitives and the driver's contract (`src/draw/`). The scene: palette, layout, the decks' view, the browser's when a library has rows (`src/deck/scene/`). The unit's driver: the 3D core's stream, the GPU's card, mode setting (`src/deck/display/xdj_xz/`). The draw thread (`threads/draw`). The screen's half of the controller: which view is shown, the touch targets, a touch to an action (`src/deck/control/`). The runner taking the emulator's picture |
| Not in: the engine's and the runtime's session | `engine.Command`, `engine.Report` and the deck's state (P3). The scene reads a report; what it needs of one is named in [what the scene reads](#what-the-scene-reads) and not invented here. The controls thread (P14's other half) and the panel's bindings from a control to a command |
| Not in: the files session's | The waveform table and the grid as the disk thread publishes them (stream C's piece 7; the files plan). The draw side asks for one read of them ([waveforms](#a-waveform)) |
| Not in: waiting on Colin already, not asked again | The fonts (the file and its licence, the faces, four sizes, the scripts; what a glyph's two channels hold); the sixteen questions on the screens (xzii `notes/screens.md`); the jog displays' modes |
| Not in: later, each with what first calls it | Markers and symbols, the outline, the trail and the countdown, the drag, the settings view, images, baked fonts, the palette read from a stick. The jogs' displays are not displays in this plan's sense: a stream of images written to a link (Q8) |

## What was read

xzii at `bfd982e7`, by reading; nothing of it was built or run. By this session:
`gfx/DrawList.zig` and `gfx/font.zig` whole; `ui/view.zig` to line 330; `ui/Controller.zig`
and `ui/layout.zig` to their tests; `ui/palette.zig`'s roles; `display/Painter.zig:300-441`;
`gfx/etnaviv/Device.zig`'s submit and core search; `spec/display.md:40-76,280-306,355-410`;
`docs/design/decisions.md:15-27`; the assets spec's font section. By three reading agents,
whose lines have not each been opened again and are checked by whoever builds on one: the
rest of `display/`, `gfx/viv3d/`, `gfx/etnaviv/`, `runtime/Ui.zig` and the probes; the
display, control and assets documents and the screen notes; zlktr-core at `027b1e9`
(`docs/design.md`, `docs/spec/realtime.md`, `src/rt/`, `src/model/waveform.zig`,
`src/units.zig`) and zlktr-desktop. This repository at `ad14ed9`; the coordinator's account
of what is decided, the same day.

## What was found

| | Finding | Evidence | So |
|---|---|---|---|
| L1 | The program drew one view. The browser and the settings drew nothing; the only touch targets were three view switches and one row to apply a stick's settings; the only bindings were the browse encoder and two TEMPO sliders | `ui/view.zig:100-113`; `ui/Controller.zig:66-70,89-109` | the decks' view, its layout and the targets move. The browser's picture is new work, with the library (M3) |
| L2 | The frame is drawn by the 3D core alone, and whole every frame: no part is kept from the frame before. The 2D core's encoder, both probes and the list's `symbol`, `outline` and `trail` have no caller in the program | the inventory, section 6; `spec/display.md:10-11,350` | one drawing path moves. A whole frame every frame is also what keeps a frame's cost one number |
| L3 | The list is the primitive layer already: fixed store, commands in order, an overflow dropped and counted. The program emitted a fill, a text, a line, a whole-track waveform and a scrolling one | `gfx/DrawList.zig:98-162`; `ui/view.zig:83-208`; F7 | the seam stays where it is |
| L4 | What stops the list being portable: a text is a borrowed slice that must outlive the frame; a line's height is an `f32` and a waveform's row an `f64`; a colour is the panel's 24 bits with no alpha; a rectangle is four `i32`; the scene takes a glyph's size from the painter; a line's look is one sampler's filtering; a lane's waveform is 32 texels stretched over whatever width was asked (536 pixels at the widest) | `gfx/DrawList.zig:15-96`; `ui/view.zig:68-69`; `display/Painter.zig:217-226,407-426`; F8; the ledger | each is turned round in [the primitives](#the-primitives) |
| L5 | The painter's work for a waveform is not one bound. Every frame, for every lane, it walks every row in sight (16 lanes of 484) to see whether its slot is current; steady, it writes a row or two a lane. After a load, a jump or a change of direction it writes them all: 64 bytes a row, about 495 KB into write-combined memory in one frame. The whole-track strip is rewritten, 32 KB a deck, on every frame while a track loads. The loop has no clamp on the rectangle's height against the ring's 512 rows | `display/Painter.zig:306-350,434-441`; the backend's reading | a frame's waveform work is given a stated bound ([waveforms](#a-waveform)), and its worst case is what is measured (N2) |
| L6 | Nothing in a steady frame waits for the GPU by design: the stream is submitted with a fence out, the flip is committed non-blocking carrying the fence, and the thread's one wait is its ring, where the flip's event arrives. Yet the submit call itself took 8.9 ms at its longest in the probe and 15.2 ms in the program on the unit, against 0.09 to 0.14 ms on average. The first submit after the core has been idle costs 9 to 18 ms more. Runtime suspend was this plan's first candidate and is unlikely: the kernel's session reads the driver otherwise ([the submit](#the-submit-and-what-may-hold-it)) | `spec/display.md:284-292,374-405`; `gfx/etnaviv/Device.zig:145-161` | N1. The draw thread is where that time is spent, and nothing waits on the draw thread |
| L7 | Everything the display holds is taken at its start and nothing in a frame: three scan-out buffers (4.6 MB), the drawn target (1.7 MB), the vertices (184 KB), the atlas (819 KB), a stream of 5,120 words in the structure. No allocator is used; the one passed in is ignored | `display/Screen.zig:146-165`; `display/kms/Display.zig:182-205` | constant memory is already true of the driver and is kept; the allocator parameter does not move |
| L8 | A frame over its budget, a refused submit and a refused flip each ended the program. A list over its capacity was one of them | `display/Screen.zig:273-304`; `runtime/Ui.zig:186-189` | a frame over budget cannot be built here (it is refused at compile time), and what is counted is not fatal. Only the display lost ends the program, as xzii's decisions say |
| L9 | What is the board's and what is general are mixed in the backend: the GPU's card is found by asking for a 2D core first, on a program that uses only the 3D one; the register values are one core's at one revision; the deck and lane counts size the atlas | `gfx/etnaviv/Device.zig:59-103`; the inventory, section 5 | the driver is one device's directory, and says so. The card is found by the core it draws with |
| L10 | zlktr-core holds nothing that draws, and the desktop has no window and no toolkit chosen. Core does hold what the screen's data is made of: `units.Colour` (24 bits, its top byte reserved and not alpha), the waveform's `Column` (4 bytes: peak and three bands), 16 swatches, and the rule that a palette's roles are data, never an enum | core `src/units.zig:192-217`, `src/model/waveform.zig:8-17`, `docs/spec/model.md:160-164`; desktop `docs/findings.md:111` | nothing is duplicated by a drawing library. xzii's `Role` enum is against core's rule and does not move as an enum. Alpha is asked of core (U0) |
| L11 | The emulator gives the picture its machine scans out, as an image, over the machine's monitor (`screendump` of the display's device). The runner does not take it yet. Its GPU stand-ins execute the command streams and refuse what they do not know | xz-emu `README.md:103`; `tools/emu_test.zig` (no use of it); xzii `docs/design/decisions.md:16-17` | a driver can be tested by what reaches the scan-out, with no second renderer (U6) |
| L12 | The rules the library is held to are written already, in core: no allocation, no lock, no wait, no clock read, a constant stated bound on each call, capacities fixed at compile time with what does not fit refused, no function pointers on a hot path, no float in a record, no atomic wider than 32 bits, `std` only, every target compiles (among them a freestanding one and a WebAssembly one) | core `docs/design.md:65-89`, `docs/spec/realtime.md:10-25` | the library adopts them whole. They are also what would let it move to core unchanged |

## The design

### Three layers, and what each may know

The prototype plan's seam ([the scene and the display](prototype-plan.md#the-scene-and-the-display))
is kept: a scene that knows the model, a list that knows nothing, a display that knows the
device. What changes is said in [where this departs](#where-this-departs-from-the-prototype-plan).

| Layer | Where | Is | Imports |
|---|---|---|---|
| The primitives | `src/draw/`, a module of its own beside `os` and `board` | commands, the list, placed text, the waveform's arithmetic, a frame's cost, the driver's contract, the frame's pacing. The API of the brief | `std` and zlktr-core. Nothing of the deck: being a module, the build refuses it |
| The scene | `src/deck/scene/` | the application's picture: `build`, a function from the decks' reports, the library's page and the controller's view to a list | `draw`, core, `engine`'s report, `library`'s row, `control`'s view. No device, no thread |
| A driver | `src/deck/display/<device>/` | what makes a list into a picture on one device | `draw`, `os`, the device. Not the scene, not the model |
| The thread | `src/deck/threads/draw.zig` | reads the published values, calls `scene.build` and the driver, waits in one place | everything; nothing imports it |

### The primitives

Three, each plain data of one fixed size with no pointer and no float, so a list can be
compared in a test, kept, and sent as its own bytes:

| Primitive | Says | Defined as |
|---|---|---|
| `fill` | a rectangle in one ink | every pixel of the rectangle takes the ink over what is there, at the command's cover |
| `glyphs` | a run of placed glyphs in one ink | each glyph's bitmap, from a page the driver was given, at its place; the bitmap's value is the ink's cover at that pixel |
| `wave` | a waveform in a rectangle: which source, whole or scrolling and which way, and the track's row at the rectangle's top edge | one row a pixel row. A row read is a bar about the rectangle's middle, as wide as its peak says; a row not yet read is an even faint shade; a row outside the track is nothing. The arithmetic is the library's (below), so every driver draws the same bar |

Every command carries an ink and a cover:

| | Is | Why |
|---|---|---|
| Ink | an index into the palette the driver was given, 8 bits | a command is smaller; a driver chooses its own pixel format; roles stay data (L10) |
| Cover | how much of the ink, 0 to 255 | what makes a line arithmetic: a part of a row is a cover. Colin, 2026-11-23, on alpha: "use judgement on what requires an alpha channel, and what doesn't. We have a gpu, we can use this for whatever." The judgement here: a command has a cover, and at a whole cover it is opaque; a palette's colour is opaque, core's `units.Colour`, because every colour that moves from xzii is; a glyph's page carries its own coverage a pixel. A stored colour with alpha is core's `units.Rgba` (its O46) and comes into the palette with the first thing drawn that needs one, the drag's dimming or a trail, not before |

A line is not a primitive. xzii's `line` (one row tall, at a height between two rows, lit
over both in proportion) is exactly two fills, one row each, with covers that sum to the
whole: the list's `line` call pushes those two. Its look is then stated by arithmetic and is
the same on every driver, where today it is one sampler's filtering (L4). `symbol`, `outline`
and `trail` do not move until something emits them; an outline is four fills, and a symbol
is a glyph of a face of marks, so neither needs a primitive of its own when it comes.

A command as it is when all three primitives are in, a sketch (16 bytes; 24 is the
prototype plan's ceiling). It is built a case at a time: U1 has the fill alone, U2 adds the
glyphs and `arg`, U3 the waveforms and `source`:

```zig
pub const Cmd = extern struct {
    op: Op, // fill, glyphs, wave_whole, wave_up, wave_down
    ink: u8,
    cover: u8,
    /// `wave`: the source (a deck and a stem). Otherwise 0.
    source: u8,
    x: i16,
    y: i16,
    w: u16,
    h: u16,
    /// `glyphs`: the first glyph in the list's pool and how many. `wave`: the track's row
    /// at the rectangle's top edge, in 256ths of a row, signed.
    arg: u32,
};
```

### The list

One type, sized at compile time: `draw.List(.{ .commands = 256, .glyphs = 512 })`.

| Property | How |
|---|---|
| Constant memory | the commands and the glyphs are arrays inside the value: about 6 KiB at those sizes (4 KiB of commands, 2 KiB of glyphs). Nothing is borrowed and nothing outlives a frame |
| Constant time | a push writes one command. A text's push places at most a stated number of glyphs a run (64, the assets spec's first value) |
| Never fails, never waits | what does not fit is dropped and counted, as xzii's did. No error, no lock, no system call, no clock: the library compiles for a target with no operating system (L12) |
| Never over budget | the scene states its worst frame as two numbers, commands and glyphs, worked at compile time from the layout as xzii's `max_commands` was. The build asserts `scene.worst` fits the list and the list fits the driver's limits. The count of dropped commands is then a number that is 0 on the unit, kept to show it |

### Text

The list carries placed glyphs, not bytes. The library places a run: UTF-8 in, at most 64
code points; each one's block is its value divided by 256 and its glyph an index in that
block, with no search (the assets spec's rule); a code point with no glyph is the
missing-glyph box; advances are whole pixels and are summed. The scene measures with the
same function, so the font is the scene's and a driver never decodes text, reads a metric or
knows a script.

A driver is given glyph pages out of frame (`load`), each a block as the assets spec lays it
out: a page of two channels and 256 glyph rectangles. The first face is xzii's five by seven
stand-in, made into a block at compile time, so the path a baked font takes is the path from
the first frame and only the data changes when the fonts are decided.

### A waveform

| Part | Whose | Is |
|---|---|---|
| Which track row a pixel row shows; which rows came into sight since the last frame | `draw/wave.zig` | xzii's `ui/place.zig` scroll arithmetic, in whole numbers. The scene uses the same functions for the beat lines, so a line and the waveform under it cannot disagree |
| What a row looks like at a width | `draw/wave.zig` | the bar's half width and its level from a `Column`, for the rectangle's own width: the 32 stretched texels go (L4) |
| The rows themselves | the deck's waveform table (the files session's), behind one read | `rows(source, first, out) Read`: copies up to a stated count of core's `Column`s, or says the table moved under it. One attempt, as core's published values are read; a torn read draws the frame before's rows and is counted |
| Bringing its copy up to date | the driver | bounded: a driver states how many rows of one source it takes in a frame |

The bound is the point (L5). Two ways to hold it. The first is outside what the emulator's
stand-in executes ([the subset](#what-each-primitive-asks-of-the-3d-core)), so the second is
what is built, and the first is taken up only if N2 or the look on the unit asks for it:

| Way | Is | Cost |
|---|---|---|
| The worst case is cheap enough to pay every time | a row is its 4-byte `Column` in a texture one texel wide, and the bar is drawn from the value by the fragment shader. A jump on sixteen lanes is 31 KB, not 495 | the bar needs a compare, or a source's modifier and a saturated result, in the fragment shader. The stand-in refuses every opcode but NOP, MOV, ADD, MUL and TEXLD: it is model work for the emulator's session and a measurement of the arithmetic on the unit before a case can stand on it |
| The worst case is capped | xzii's way, inside the subset: rows made on the CPU into the one texture, at the rectangle's own width, at most a stated number of rows a source a frame; the rest show as not yet read and arrive over the next frames | a jump is seen to fill in over a few frames. A row at a lane's full width is up to 1,072 bytes (536 pixels of two) where xzii's was 64, so the cap is what holds the frame, and it is set from N2 |

The whole-track strip's source is agreed with the files session, 2026-11-23, and is its
to build with the loader: one `rt.Published(Overview)` a lane, in
`src/deck/waveform/overview.zig`, a type below both, where
`Overview = struct { of: ?arena.Loaded, filled: u16, columns: [overview_columns]Column }`
(core's 1,024 columns; about 4 KiB). The loader makes each column's peak and leaves its
bands 0; `filled` is the unbroken run of finished columns from the track's start, so after
a jump while a track loads the faint band lags the truth until the gap behind is read; a
track with fewer frames than columns is filled as silence and counted as filled, so nothing
of an overview is outside its track. The draw thread asks the value's generation once a
frame and copies it only when that moved, keeping its last good copy when a read tore.

### What a driver is

A type, checked at compile time by `draw.Driver(D)` against the contract below; the build
takes the one the board names. No table of function pointers and no second path, as the
prototype plan has it.

| Half | Call | Does | May wait |
|---|---|---|---|
| Facts | `D.limits` | compile-time: the picture's size, the most commands and glyphs a frame, the pages and their size, the inks, the wave sources and rows a frame, the frame's period and blanking | |
| Out of frame | `open`, `close` | takes the device and gives it back. Everything the driver ever holds is taken here (L7). The first frame and the mode set are here | yes: at the start and the stop only |
| Out of frame | `load(slot, page)`, `palette(colours)` | a glyph page, the palette: once, and when a setting changes them. Bounded by the limits | yes, bounded |
| In a frame | `draw(list, waves, at) Drawn` | makes the frame and hands it to the device. `Drawn` is a union: queued, or the device still busy with the last (the frame is dropped and counted), or the display lost | no, by contract (N1 is where the kernel is checked against it) |
| News | `shown() ?Shown` | a frame reached the screen: when, and the refresh's count | no |

How the thread comes to call `shown` is the host's and is outside the portable contract: on
Linux a driver also gives a descriptor for the thread's ring; on another target the host may
call in. The portable part never sees a descriptor.

The frame's pacing is a pure turn in the library, the shape `supervisor/turn.zig` has:
`pace.turn(state, event) Action`, from a frame shown or a period passed to draw for a
stated time, wait, or end. It holds what xzii's loop held (a frame is drawn only after the
last was shown; refreshes that repeated a frame are counted; 64 periods with no frame is
the display lost) and is tested with no device. When a row is lit, for the scene's `at`, is
worked from the limits' period and blanking, in nanoseconds as whole numbers.

### What each primitive asks of the 3D core

From the emulator's session, 2026-11-22, relayed by the coordinator, from its models'
sources; its README and specification are the authority. The 3D core's stand-in executes
exactly what xzii's encoder emitted and refuses the rest, counting each refusal with its
reason (`errors` of the machine's 3D core) and not doing the operation:

| It executes | It refuses |
|---|---|
| a draw of a triangle list or strip from one vertex stream of floats; shaders of NOP, MOV, ADD and MUL, the fragment shader also TEXLD, to any length the core allows; one 2D texture, linear, of four channels or of two, nearest or bilinear, clamped or repeating; source-alpha blending; a four-channel target; the resolve engine's clear, copy and resolve | any other opcode (a compare, a branch, MAD, a dot product, a reciprocal); another texture format or layout; a second texture or stream; another blend; depth and stencil |

Each addition is model work there and, for its arithmetic, a measurement on the unit: the
multiply's and the blend's rounding are the unit's own, measured, and nothing else's is.

| Primitive | Drawn with | Inside the subset |
|---|---|---|
| `fill` | a quad over the texture's white block, multiplied by a tint whose alpha is the ink's alpha and the command's cover together; blended source over | yes: xzii's fill, with an alpha that is no longer always whole |
| `glyphs` | a quad a glyph over its page in the two-channel texture, multiplied by the tint | yes: xzii's text |
| `wave` | a quad over rows made on the CPU in the same texture | yes, capped ([a waveform](#a-waveform)) |
| A tint for each command | xzii set the tint once for a run of commands of one colour, about 14 words of stream a run. With a cover on every command a beat line is its own run | yes as it is. A colour carried in each vertex would make a frame one draw: a third element of the one stream and a second value passed to the fragment shader, which is asked of the emulator's session before it is built on, not assumed |

So nothing of the three needs the emulator changed. What the conformance cases on the
scan-out can show, in the emulator's session's words: that what the driver asks for is drawn
and shown as the subset defines it. What they cannot: timing, throughput, tearing, or
anything outside the subset, which a refusal flags and does not imitate. The stand-in
models no time at all. From that:

| Rule for a case | Why |
|---|---|
| The picture is taken after a state the case waits for, never every frame; the case makes sure the frame it wants was shown before it asks | the dump reads the guest's memory at that instant, not a frame latched at a blank, on the emulator's main loop: about 1.1 MB a dump, not measured, and not to be trusted in a timing case |
| Every start that draws ends with the stand-in's refusals read, and they are 0 | a refused operation is not done, and the picture alone might not show it |
| A covered pixel's expected value is worked with the unit's measured rounding | the stand-in's multiply and blend are the unit's own |
| A frame every period, and every refresh a new frame, are shown on the unit and nowhere else | U10 |

The names, from the emulator's session, 2026-11-23, relayed by the coordinator:

| | |
|---|---|
| The machine | every machine, one started directly included, has the display's unit and both graphics cores; nothing more is asked of the launcher |
| The picture | the monitor's `screendump` with a file's name and the device `ipu1`. A PPM: the header `P6`, the width and height of the mode scanned out, `255`; then three bytes a pixel, red, green, blue, rows top to bottom |
| Before the first mode set | no display exists yet and the dump is an error with no file. So a case asks for a picture only after its frame was shown |
| The refusals | `qom-get` of `/machine/gpu3d`, property `errors`, a count. The reason is not a property: with the launcher's `--gpu-logs` each refusal is a line in the run's `gpu3d.log`. Whether the runner starts with it when a picture is asked for is proposed with the runner's change |

### What the kernel gives the display

From the kernel's session, 2026-11-23, relayed by the coordinator: read from the utility
configuration of the key `kernel.lock` names, both trees and the source; nothing was run on
a display for it.

| | |
|---|---|
| The GPU | the kernel's driver built in, one card for the cores a tree enables. The raw submit is the driver's own call with nothing of ours between |
| The display | atomic mode setting; a fence in on every plane; dumb buffers that are physically contiguous, from a 64 MiB pool |
| Which card's buffer is scanned out | the display's, imported into the GPU's card. The other way does not work: the display needs contiguous memory and the GPU's buffers are not. This is why xzii made its scan-out buffers on the display's card and resolved into them, and it stays |
| The flip's count | rises by one a flip: xzii's fix is in this tree. The driver counts repeated frames by it |
| The cards | found by their driver's name, never by number. The loader's picture stays lit until the program's first mode set, which takes it over; the early framebuffer's card is removed when the display's driver binds, so none is left by the time the program runs. On the emulator started directly there is none at all |
| The backlight | lit by the loader at 159 of 248 and kept so by the kernel. The program leaves it as it finds it: a step while lit left the unit's panel dimmer until switched off and on, a fault not yet understood |
| The mode, the same in both trees | 30 MHz; 800 by 480; 928 by 525 in all (horizontal 40 front, 48 sync, 40 back; vertical 13, 3, 29); 61.6 Hz, a frame 16.24 ms |

### The submit and what may hold it

From the kernel's session, 2026-11-22, relayed by the coordinator: a reading of the GPU
driver at the kernel `kernel.lock` names, not a measurement. Runtime suspend is unlikely to
be what holds the call: the driver suspends the core after 200 ms idle, which a program
drawing every frame never reaches, and a resume runs in the scheduler's own kernel thread
when it starts the job, not in the call. It would make a frame late, not a submit long.
What in the call itself can take milliseconds, likeliest first:

| Candidate | What the driver does about it, each a hypothesis until the trace runs (U10) |
|---|---|
| A buffer pinned at its first use: its pages made, cleared and mapped for the GPU. Milliseconds for one the size of the panel | every buffer the driver ever submits is made, pinned and used once in `open`, before the first frame that matters; none is made again while drawing |
| The buffers' locks, taken for every buffer of a submit and held at the same time by a flip on a buffer both name | xzii's frame resolves straight into a scan-out buffer, which the flip then names. Whether a submit and a flip can meet on one is what the trace shows first |
| The command buffers' pool, 512 KiB shared by every submit: full, the call sleeps until a job retires | only if the GPU falls behind; counted if seen |
| Another thread: the call's time includes whatever ran above the caller on its core | the draw thread's core and class are stated, and nothing above it shares the core |

Keeping the core awake, should a trace ever show the resume matters, is a write to the GPU
device's power control from user space, with no kernel change; its cost on the unit is not
measured and it is not done until a trace asks for it.

### Many drivers, one path

| Question | Answer |
|---|---|
| How many are built | One: `display/xdj_xz/`, the 3D core through the kernel's GPU interface and mode setting, on the unit and on the emulator alike. What "many" means is other controllers as targets (Z2, answered): the library is the core, and a target provides its 3D backend and pipeline. A target has one driver, and its hardware is taken to be there: no second driver, no fallback (Z4, answered) |
| What keeps the contract from being one GPU's shape without a second | Four things the build and the tests hold. The library compiles for a target with no operating system, so no device's type and no system call can be in it. A driver is given values and never asks the scene or the model anything. Each primitive's look is arithmetic in the library, not a device's behaviour. And the conformance cases below are written against the contract, not the driver |
| How a driver is tested | By conformance cases: for each primitive, a list made in the test, with a face and a waveform table made in the test, and what the picture must then hold stated by the case as arithmetic (these pixels this colour, those untouched; two rows at these two levels). On the emulator the picture is the machine's scan-out (L11). One set of cases, run against every driver on its own device. What the cases can and cannot show there is in [the subset](#what-each-primitive-asks-of-the-3d-core) |
| Does that make a second way of drawing the unit's picture | No. A case states a few pixels by rule; nothing renders a frame on the CPU. xzii's decision ("no CPU renderer anywhere, tests included", because what is tested must be what runs) is kept (Z4, answered) |
| How the scene is tested | By the list it makes, compared with a list made in the test. No picture, no device |

### What the scene reads

Named here, and the engine's to define; nothing below is a type of this plan's.
`engine.Report` is the deck thread's session's (P3; its plan is
[deck-thread-plan.md](deck-thread-plan.md), a proposal, nothing built), and the first row
and what follows are agreed with it, 2026-11-23, the first in its words.

| From | The scene needs | Standing |
|---|---|---|
| A deck's report | It reads `engine.Report` in place: the position and the step, whether a track is held and its transport, its length, the stems that missed, and `clock` and `written` to draw the deck where it is heard. No second snapshot exists (R26) | agreed. One `rt.Published` a deck, written once a block; 72 bytes as handed over (`src/deck/engine/report.zig`), 96 at most. Its transport is `stopped` or `playing` until CUE brings `held`; the scene switches on it in full |
| | The tempo the slider asks for, for the header's percent and its beats a minute: `step` carries the wheel's bend and is small or nothing on a held deck | agreed: `Report.tempo`, in parts a million, the tempo the deck was last sent, whatever the transport and the wheel make of `step` |
| | The loop in force, of the same block as the position, so a position worked back from it wraps in the loop it was made in. With a set of several stems, a bit a stem that is held | agreed: each a field of this same report when loops and sets of several stems arrive |
| | That the name and the waveform drawn are of the same load as the report's position: whether the report's `arena.Loaded` equals what the disk thread publishes with a lane's facts | agreed: equality of `arena.Loaded` is the test. It is the lane and which load of it, and a lane's published state carries the same value with the track's facts (the files session, relayed by the deck thread's) |
| The disk thread | a track's name; its waveform table and its grid (R27's last clause); a page of the library's rows; what of a track is resident, if the screen is to show it | each a value the disk thread publishes (the files session's). The draw thread never calls into the arena: its `residentFrom` and `lookup` are the disk thread's alone (the arena's session, 2026-11-22) |
| The controller | which view is shown; the row chosen; the arrangement in force | U8 |

Where a deck is drawn is the deck thread's one formula, the same for a row being lit, for
CUE and for timing: what is heard at a time `t` is
`written - (edge_frames + (t - edge_ns) * 44,100 / 1e9)` output frames behind the report's
position, at its step. The scene asks it for a `t` ahead of now, when the playhead's row is
lit, so the count is signed: for a `t` ahead of what is queued it is negative and the place is
past the position, at the step. That is the reader's own reckoning, exact only while the
step and the transport hold, and no bound is set on how far ahead it may ask. It is worked
in whole numbers; xzii's `positionAt` did it in
`f64` from a stamp of when the snapshot was taken, which the report does not need. The
header's numbers are written without float formatting.

### The controller's half

`src/deck/control/`: one `step`, the only writer of its state (R21), from an input to the
state after it and the effects to route. This plan brings the screen's part: the view, the
touch targets as one table that the scene draws from and the step hit-tests, a touch from
`links/touch` to an action. `layout.resolve` returns a mode that cannot still be `auto`
(R19). The panel's bindings, a control to an `engine.Command`, are the deck thread's session's,
which proposes the controls thread's smallest form (its DQ1, with Colin). Asked of it, so
the two halves are one path: what a control or a touch means is decided in the one `step`
and the thread's body routes its effects; the input is one union, a control's change and a
touch; an effect is one union, a deck's command and a load among its cases; what the
controller says of itself is one published view. Whichever session makes
`control/Controller.zig` first, the other adds to it.

### The draw thread

As the prototype plan's thread table has it: default class, core 2, woken by a frame shown
or a period passed, sent nothing, publishing nothing but its counts.

| | |
|---|---|
| A turn | read each published value once, keeping the last good one where a read tore; `scene.build`; `driver.draw`; back to the ring |
| Its bound | one list of at most 256 commands; one driver's frame within its limits; no wait of its own |
| What it counts | the frame's parts timed (list, driver, submit, commit, to shown); frames repeated, late, dropped; commands dropped; waveform reads torn |
| What ends the program | the display lost: exit status 3, xzii's number, kept |
| What it needs that is not built | a thread in the default class (`app/Thread.zig` has the real-time class only; it arrives with the disk thread, the files session's) |

### Where this departs from the prototype plan

| The prototype plan | Here | Why |
|---|---|---|
| The primitives are a file of the scene, `scene/DrawList.zig` | a module of their own, `src/draw/` | the brief asks for a library with drivers behind it; a module cannot import the deck, so the seam is the build's and not a habit |
| Four primitives: `fill`, `text`, `line`, `wave` | three, with a cover on every command; a line is two fills | fewer things for each driver to get right; alpha on everything |
| A text's bytes in the list's storage | placed glyphs in the list's storage | a driver is then the same few lines for every script, and text costs it one bound |
| The limits are facts `open` returns | compile-time facts of the driver's type, asserted against the scene's worst frame | a frame over budget is a build that fails, not a count on the unit |
| `draw(list, waves)`, `wake`, `shown` | the same, with the descriptor outside the portable contract and the pacing a pure turn in the library | a driver with no descriptor still meets it; the loop is tested with no device |
| | a stated bound on a waveform's rows a frame | L5 |
| | conformance cases as the one test of every driver | Z4 |
| 24 bytes a command | 16 as sketched | a wave says its row at the rectangle's top, which saves a field |

### Where it lives

```
src/draw/                 the library: its own module
  root.zig  Cmd.zig  List.zig  palette.zig
  text.zig                a block's layout, placing a run
  wave.zig                rows and bars
  Driver.zig              the contract and its check; Limits
  pace.zig                the frame's turn
src/deck/
  scene/                  roles, layout, strip, beats, header, build
  control/                Controller (step), targets
  display/xdj_xz/         Painter, Atlas, WaveRing, vivante/ (the 3D stream, its registers),
                          etnaviv/ (the card), kms/ (mode setting)
  threads/draw.zig
tests/machine/display/    the conformance cases, on the emulator
```

Names from the inventory's section 7 taken as the pieces move: `panel` is the LCD here and
`links` the control surface; `ui/place.zig` is `strip`; one `view`, the controller's.

## What does not move

| What | Why |
|---|---|
| The 2D core's encoder, `submit2d`, `gfx/probe/`, `gfx_probe`, `display_probe` | serve only probes (the inventory's decision 5). The two types the 3D stream borrowed from the 2D one move with the 3D stream |
| `symbol`, `outline`, `trail`; `place.markers`, `nextEvent`, `countdown`; `palette.mix`, `dim`, `dimmed`, `swatch` | no caller in the program |
| The browser's and the settings' empty cases; applying a stick's settings from the screen | drew nothing, or waits on the settings table |
| `view.Sample`, the allocator `Screen.init` ignored, `Screen.Config.device`, the GPU found by its 2D core, the dead constants of the kernel interfaces | test-only, unused or wrong (L7, L9) |
| `Role` as an enum; the palette file's parser | core's rule (L10); the config plan removed the file |
| `positionAt` and the scroll arithmetic in `f64` | rewritten in whole numbers |

## The numbers

Measured in xzii on the unit, and the targets here. None of the targets is measured.

| | Number | xzii, on the unit | Target or question |
|---|---|---|---|
| | The frame's period | 16.24 ms; 61.58 frames a second, none repeated in 6,564 | every refresh a new frame |
| | Building the list | 3 to 5 µs average, 6 µs longest | the same order with glyphs placed |
| | The painter and its encoding | 0.04 to 0.60 ms average, 2.1 ms longest | N3 |
| N1 | The submit | 0.09 to 0.14 ms average; 8.9 and 15.2 ms longest | **Read on the unit, 2026-11-23, one run (9,486 frames, about two and a half minutes), the left deck playing: the longest submit 16.4 ms**, about xzii's. It held no frame back: 0 refreshes repeated, 0 periods late, since the time is spent on the draw thread and nothing waits on it. Which of the four candidates makes it is still unread ([the submit](#the-submit-and-what-may-hold-it)); the kernel's session's trace (U10) tells them apart if it ever matters |
| N2 | A waveform's worst frame | not measured: about 495 KB written after a jump | **Read on the unit, the same run: the longest painting 5.8 ms**, with one deck's lane scrolling and its rows written whole each frame (217 KB of the 434 KB two decks would write), and a new frame at every refresh. With **both decks playing**, the same evening (25,425 frames, to the tracks' end): **the longest painting 10.3 ms and 15 refreshes repeated**, the repeats beginning as the second lane came in (9.6 ms then). So both lanes written whole each frame (434 KB) did not fit every refresh, and the scrolling slots became a ring of the track's rows written only where they change (the painter's `Slots`; one or two rows a lane a frame while playing, the strip whole after a jump or a load). The `draw:` line now says the most waveform rows written in a frame. Not yet read on the unit: the ring |
| N3 | The driver's frame at the scene's worst | not measured with a cover a command (a blended quad over the panel cost 2.2 ms against 1.5) | **Read on the unit, the same run: every refresh a new frame** (0 repeated, 0 late), with commands blended at their covers; the longest flip's commit 3.6 ms (a non-blocking call: worth a look if it grows), and from the commit to the frame shown 16.0 ms at its longest, one refresh. 8 reads of what a deck or a lane publishes met a write and drew the frame before's, as they may. Not read: the whole scene with both decks' lanes |
| N4 | The largest texture the core takes | not measured; 2,048 assumed safe | the assets spec's gap; bounds a glyph page |
| | Memory, all taken at `open` | 7.3 MB of buffers; about 150 KB in the painter | the same; the list about 6 KiB |

## The steps

### The order, for the first goal

Colin, 2026-11-23, to the coordinator: "I want to load file from a drive, load into a deck,
press play sound comes out with temp adj changing the pitch. UI can be extremely limited.
Track, and stretch goal of wave form, scroll. Play again pauses. If we get this, we have
this basics." So what puts a track's name on the glass comes first, and the waveform after.
The steps below keep their ids; this is the order they are done in, agreed with the
coordinator the same day.

| | Is | Of the steps | Needs |
|---|---|---|---|
| S1 | glyphs in the library | U2: built | |
| S2 | no step of its own: the display's contract (its limits, a face's page and a palette given out of frame, `draw`, a frame shown) comes with the display that meets it, in S3, and the frame's turn with the thread that calls it, in S5. Nothing would have called either before then | U4 | |
| S3 | `display/xdj_xz/` for fills and glyphs, with machine cases that read the picture. **Its first hand-over is built** (`display/xdj_xz/kms/`): the display's card found by its driver's name, the panel's mode, three buffers, the mode set, with a machine case in the new area `display`; it needs nothing of the runner. **Its second is built** (`display/xdj_xz/drm.zig`, `etnaviv/`, `vivante/`, and the card's flip): both cards found by their drivers' names through one function, the 3D core found by its own feature, the 3D stream as xzii's less what only probes called (its words unchanged, shown by tests), a stream submitted for a fence, a flip that carries it and its event; a machine case of a frame's whole path with nothing drawn. **Its third is built** (`Painter.zig`, `Display.zig`; `src/draw/display.zig`; the scene's face's page and its inks' colours): a list painted as quads over one two-channel texture, a draw a run of one ink at one cover; the display whole (`open`, `show` for the first frame with the mode set, `draw` that waits for nothing and refuses a frame while the last is not shown, `shown`), meeting the contract, which is its limits and those calls, with a list too large for it a build that fails. The scene's own frames are drawn and shown on the emulator. **Its last is built**: the runner's `picture` and `pixel`, the 3D stand-in's refusals read once a picture was taken, the emulator's graphics logs for a start whose areas hold `display`; and the cases (`tests/machine/display/picture_test.zig`) that state what a fill, the list's order, a glyph and a line on a row must leave on the picture, with the scene's own frame looked at too. A case and the runner keep in step by a touch asked for after the picture, never by a wait. Not yet stated: a part of a cover, whose blend is the core's own rounding. Two things were found by looking. Where a pixel's centre lies exactly on the edge a quad's two triangles share, the stand-in drew it for neither, in some rows (five pixels of each deck's band): the model's, fixed in the emulator's source (its f9d69c4) and on the machines with its next build; no case states such a pixel until then. And a flip's event can come one refresh before the display's unit takes the buffer: the model counts a frame's end that is overdue at the next access of the unit, which can be inside the kernel's own update of the plane, before the new buffer is marked ready, and the kernel's handler, a thread, can then send the event for that end; one in 150 flips on the emulator, and on the unit only with a real frame's end in those few accesses (the emulator's session agrees with the reading; the kernel's half is its session's to judge). Against it the display takes its three buffers in turn, so the one the panel may still be scanning is never the next drawn into, and a case looks at a frame once it has been drawn and shown twice. The core's rounding of a texel times a colour and of a blend is known now (the emulator's session, from its model, fitted to the unit on xzii's probe cases): cases of a part of a cover are next | U6, its first two hand-overs | the runner's change, cut from main after the deck thread's session's sound far end lands in the same two files (the coordinator says when); the draw thread's core in `src/board/`, riding with this step unless the file layer's default class brings it |
| S4 | **Built** (`src/deck/scene/`): the screen, the two columns, each deck's band with its track's name, PLAY or PAUSE, and the tempo's percent; xzii's stand-in face's measures; the inks by what each is for; the frame at its largest asserted to fit its list. What it is given is a small value a deck, which the draw thread fills from `engine.Report` and the ready lane's name when they are on main. The face's pixels and the inks' colours come in S3, with the display that is given them | U5, cut down | |
| S5 | the draw thread in the program's start and stop. **The thread is built** (`threads/Draw.zig`, `src/draw/pace.zig`, `scene.decks.of`): the display opened and the first frame shown before it is in place, then a frame each time the last was shown, made from each deck's `engine.Report` and its lane's `Said` read once a frame (the name only from a lane whose load is the report's), a period with nothing shown counted and 64 in a row the display lost; stopped by its word, which it reads once a turn (a frame shown or two periods at most). **Joined to the program** (`app/lifecycle.zig`, on the deck thread's session's start): started last, after the controls thread, waited for in place with its first frame on the panel; stopped after the decks are joined and before the disk thread, so frames go on through the fade; a draw thread not in place, or ended by itself, is the exit status 3, xzii's `display` | U7 | |
| then | the waveform and its scroll: the stretch goal. **The overview is built**: the library's waveform arithmetic (`draw/wave.zig`: a row the greatest of its columns, not read while any is not made, a bar's reach and cover) and command (`wave_whole`, its source in the command's spare byte); the painter's slot a source in the atlas, its rows written each frame, at most 32 by 512 texels a source; the display's waveform limits; the scene's strip on each deck's outer edge with the playhead's mark; the draw thread reading each lane's published overview when its generation moves, into the other of two copies. A part of a cover is stated in the picture cases from the core's rounding as the emulator's session gave it, marked as its model's. **The scroll is built**: the command's last four bytes one argument (a glyph run's first and count, or a scrolling waveform's place); the library's scroll arithmetic (`wave.top`, `rowAt`: a pixel row shows the row its middle lies in) and a window of rows as a view (`Window`: the rows from a track's row and a bit a row made), a frame's waveforms of either kind (`Source`); the painter's slots 256 wide for four sources (each deck's overview and rows; the atlas 1,296 by 512), a frame's rows written whole, at most 256 by 512 texels a source, which N2 measures; the scene's lane beside the strip and the playhead's white line at xzii's row 304 of the lanes' area, time running up; the draw thread reading each lane's window from the disk thread's `detail` (the shape agreed with the files session). Each deck is drawn where it is heard when its playhead's row is lit (`decks.heardFrame`, the deck thread's formula; `Display.litNs`, xzii's `scanoutNs`), not at its next block; the frame's parts are timed and said in the log for the unit's readings | U3, U6's third hand-over, the scene's strip | |

The touch's half of the controller (U8) is not on this line. The controls thread is the
prototype plan's session's, building `control.step` in the shape agreed
([controls-plan.md](controls-plan.md)): a touch joins it as a case of its input.

The runner's change, agreed with the coordinator as the smallest that serves: two lines a
machine case says, in `tests/emulator/far.zig`'s wording. `picture`: the runner takes the
picture now; the case says it only after its frame was shown. `pixel X Y RRGGBB`: the run
fails unless that pixel of the last picture taken is that colour. At the end of a start in
which a picture was asked for, the runner reads the 3D stand-in's refusals, and they are 0.
A start that asks for no picture behaves exactly as it does today. A new area, `display`,
with `tests/machine/display/`.

### The steps, by id

Each ends with its tests, in the kinds AGENTS.md names. A step's areas on the emulator
follow the table there; `src/draw/`, `scene/`, `control/` are pure (`deck`), and
`display/` and `tests/machine/display/` are a new area, `display`, whose rows are added to
AGENTS.md by U6.

| | Step | Proven by | Needs |
|---|---|---|---|
| U0 | The asks, by message through the coordinator. The emulator's session: what its 3D stand-in executes and refuses today, whether it can take a longer fragment shader, how the runner takes the picture. The kernel's: N1. zlktr-core: alpha beside `units.Colour`; whether it wants the library (Z3). The engine's session: what the scene reads. The files session: the waveform table's read; the default class | answered, 2026-11-22, and written here: the emulator's and the kernel's in the two sections after [the driver](#what-a-driver-is); core's under [the primitives](#the-primitives) and Z3; the engine's and the files session's under [what the scene reads](#what-the-scene-reads) | |
| U1 | **Built** (`src/draw/cmd.zig`, `list.zig`): a command, the list, a fill, `line` as two fills. The module in the build, its tests in the catalog under the area `deck`, compiled also for a target with no operating system. A command is a fill alone and 12 bytes until U2 and U3 bring the glyphs' and the waveform's cases and fields, each with what makes it (the coordinator's condition: nothing moves that nothing yet makes); for the same reason the palette and a frame's cost come with U4 and U5, which first use them | pure tests: order, overflow counted, the size asserted, a line's two parts the whole at every place between two rows | |
| U2 | **Built** (`src/draw/text.zig`; `List.text`): a face's glyphs by code point, a run placed and measured by the assets spec's rules, a text as one command with its glyphs in the list's store. A face holds the first 256 code points; a block's stored layout and the blocks beyond come with baked fonts. xzii's stand-in face comes as data with the scene, which is what uses it | pure tests with a face made in the test | |
| U3 | `draw/wave`: the rows a rectangle shows, the rows new since a frame, a bar at a width, all in whole numbers | pure tests with rows made in the test | |
| U4 | `draw/Driver` and `draw/pace`: the contract's check, the limits, the frame's turn | pure tests: a turn for each event; a type that misses the contract fails the build | |
| U5 | `scene/`: roles and the built-in palette as data, layout (no `auto` out of `resolve`), the header, the strips, `build` for the decks' view. Beat lines when a grid is published to read | pure tests on the lists made; the worst frame asserted against the list | P3's report; U1 to U3 |
| U6 | `display/xdj_xz/`, in three hand-overs: the card found by its 3D core, mode setting, a fill on the scan-out; then glyphs; then waveforms, rows capped. Every buffer made, pinned and used once in `open`. The runner takes the picture after a state a case waits for and reads the 3D stand-in's count of refusals, which is 0; the conformance cases. The runner's change is sent to the coordinator before it is made | machine cases, area `display`; the whole `test-deck` for the runner's change | U4; U0's answers from the emulator |
| U7 | `threads/draw` in the program's start and stop: the first frame before the mode set, a frame a period, the display lost ending the program | machine cases: a frame every period, counted; the area `boot` | U5, U6; the default class |
| U8 | `control/`: the view, the targets, a touch to an action; the controller's view published | pure tests on `step`; a machine case, a touch set on the emulator reaching a target | U5; the controls thread (P14) for the machine case |
| U9 | The browser's view: a page of rows drawn, the chosen row marked | pure tests | the library's first form (Q2) |
| U10 | **Done in part, 2026-11-23**: the program on the unit drew Colin's goal's screen, both decks' waveforms scrolling and their amber marks moving as they played, and its `draw:` line gave N1 to N3 (above). Colin, asked whether the scroll and the mark kept time with the sound, judged against the pitch moving under the TEMPO slider with a steady tone: "Yes, it appears to track well." (at the sitting of 2026-11-23 on the image zlktr-utility-939c14fd1b2e; relayed by the prototype plan's session, and the readings by xzii-services). Not done: the kernel's session's trace of the submit call; a photograph of the panel; the ring's reading | a sitting, scheduled by the services session | the image on the unit, with the screen drawing |

Two things the coordinator asks before a branch of these (2026-11-22): it is told before a
branch touches `build.zig` or `zbuild/` (U1's module is a row in AGENTS.md's table of paths
and a spec in the test catalog, in the branch that adds it), and it is sent the runner
change U6 wants before it is made, since the files session changes the runner and the
catalog for a stick and the two are put in order.

U1 to U4 need nothing from another session and are the first work. U5 waits only on the
report's types. M2 of the prototype plan (a screen: the two decks' view drawn, a touch
reaching a target) is U1 to U8.

## The brake and start overlay

The next work on the screen, asked for by Colin on 2026-11-24: "Our next session is going to
be focus on the jog wheel support, part of this is brake and start adjust, and this is going
to have an overlay panel, with time, tempo sync, a lock that should darken the entire panel
inactive except the lock toggle. The brake and start should both be shown." The jog's plan
([jog-plan.md](jog-plan.md), the controls session's) has the knob, SHIFT and its cool-down,
and the brake and start sent to a deck; it leaves "the selector that shows them on the
screen" to this one. Its ids are `O` a step, `OQ` a question.

His answers to what the request left open, the same day (the options he chose, and his
words where he wrote them):

| Asked | Answer |
|---|---|
| What "time" and "tempo sync" are | two modes of the setting: time, brake and start in seconds (0 to 5 s); tempo sync, in beats at the track's tempo (1/4, 1/2 and so on) |
| What the lock locks | the brake and start settings: while locked, VINYL SPEED ADJUST (and SHIFT with it) changes nothing; the overlay is drawn darkened and its touches ignored, except the lock toggle, which unlocks it |
| When the overlay is up | while adjusting: it appears when that deck's knob is turned (or SHIFT and it), and hides a few seconds after the last change |
| One or two | "one per deck shown on that side. it should animate by popping in and out from the deck." |

And to the first questions of this section (OQ1, OQ2), the same day, in his words: "start
animation immediate on value from the knob, loop back from position, and can complete it if
continued. 1.5 seconds should be enough, and maybe a setting. q1 1/8 1/4 1/2 1 for now. a
bank of 2x2. time should have some defaults like immediate, turnable, power of/slow on, When
the beat mode is selected the time displays "--" and inactive, default time select can be
switched while beat is enable and takes precedence when disabled. The screen may also be
called from clicking on the current value/icon on the side information panel on the root
window." So:

| He said | So |
|---|---|
| The pop starts at the knob's value, goes back from where it is, and completes if the knob goes on | as [the seam](#the-seam-agreed) has it: the grow starts at the adjustment; a shrink caught by another adjustment grows back from its size |
| 1.5 s, maybe a setting | the panel hides 1.5 s after the last adjustment; a number of config until there are settings a player sets |
| 1/8, 1/4, 1/2, 1, a bank of 2x2 | the beat fractions, four touch targets two by two |
| Time has defaults: immediate, turntable, power off / slow on | a bank of time presets. Read as each setting brake and start together: IMMEDIATE both 0, TURNTABLE both a turntable's, POWER OFF / SLOW ON a long brake and a slow start (OQ6) |
| In beat mode the time shows "--", inactive | BEAT is a toggle. While it is on, the brake and start rows show "--" dimmed and the knob's time is not in force |
| The time preset can be chosen while beat is on, and is in force once beat is off | the presets stay live under BEAT; what was chosen is held and sent when BEAT goes off |
| The panel can be opened from the current value on the side panel of the main screen | each deck's flank (the column down its side of the screen) shows its brake, start and lock; a touch on that block opens the panel, as an adjustment that changes nothing |

### What it shows

One panel a deck, over that deck's half, below its band, popping out from the deck's outer
edge, out of the block on its flank that it opens from, and back into it. Six rows:

| Row | Parts | Touch |
|---|---|---|
| 1 | BRAKE and START side by side, each its label over its value: seconds to two places ("1.20 S"), "INSTANT" at 0, "--" dimmed while BEAT is on. The one the knob sets now (brake, or start while SHIFT is held or in its cool-down) is marked | none: the knob sets them |
| 2, 3 | The time presets, two by two: IMMEDIATE, TURNTABLE, POWER OFF / SLOW ON, and a fourth place (OQ7). The preset whose brake and start are those in force is marked | a touch sets brake and start to it; under BEAT, it is held for when BEAT goes off |
| 4, 5 | The beat fractions, two by two: 1/8, 1/4, 1/2, 1; the one chosen marked | a touch chooses it |
| 6 | BEAT, on or off; and the lock | a touch toggles either; the lock is the one part not darkened while locked |

The flank's block, a deck each, on the main screen whether or not the panel is up: BRAKE and
START with their values ("--" under BEAT, the fraction beside it), and the lock's state when
locked. A touch on it opens the panel.

Proposed, each to say if wrong: a touch on the panel counts as an adjustment, so the panel
stays up while it is being touched; under BEAT the knob changes nothing, as under the lock,
and its turn shows the panel (OQ8).

Tempo sync needs the track's tempo, which no deck has until a beat grid does. Until then
BEAT and the fractions are drawn dimmed and cannot be chosen. That keeps them where they will
be without a mode that does nothing. What the fractions set is built with the grid and not
before: until then nothing would run it (the one-path rule).

The face has no "/" yet: it is drawn with the fractions (O2).

### How it pops

The panel's box grows out of the deck's outer edge to its full width over a short time, and
back in when it hides: an ease-out, about 150 ms, a number of config. The scene is a function
of what it is given (the plan's first rule), so the animation is the scene's, worked from
the two times the controller says ([the seam](#the-seam-agreed)) and when the frame is lit,
which the draw thread gives it already (`Display.litNs`). The panel's text is drawn once
the box is whole and goes before it shrinks: the primitives draw glyphs at their size and
have no clipping, so text never shows outside a box still moving. No new primitive is
needed: the box is fills, the darkening a fill of the background's ink at a cover over the
panel but the lock toggle (the cover every command has), the marks fills.

### Who holds what

| What | Whose | Where it reaches the screen |
|---|---|---|
| The knob, SHIFT, the cool-down, brake and start in milliseconds, sent to the deck | the controls session (jog plan J2, J3) | the controller's published view |
| BEAT, the fraction, the time held, the lock, which the knob sets now, when the overlay was shown and last adjusted | the controller's state, written by `control.step` alone (R21): a knob turn and a touch are its inputs | the same published view, which the draw thread reads once a frame as it reads the decks' reports |
| The touches: the touch device read, a touch to a change of the step's state | the controls thread reads the device (the touch decoder is built: `links/touch.zig`); the targets and what each does are this plan's U8, one table the scene draws from and the step hit-tests, so a target is where it is drawn | a case of `control.step`'s input; a preset, BEAT, a fraction and the lock are its state, published, not effects (an effect is what another thread carries out) |
| Brake and start heard: the ramps | the deck thread's session (jog plan J4; the sinc engine's line across a block) | not the screen's |

### The seam, agreed

Agreed with the controls session on 2026-11-24, against its step as built on `jog-step`.
Revised the same day for Colin's second answers (`beat`, `fraction`, `time`, the flank's block), to be
agreed again.
Each deck's surface is `control/jog.zig`'s `Surface`, written by `control.step` alone and
published in `Said` at each tick and each wake; the draw thread reads it there.

| Field (a deck each) | What it is |
|---|---|
| `vinyl` | brake and start in milliseconds, as sent to the deck. With the grid it becomes `{ brake: Length, start: Length }`, `Length` milliseconds or beats, agreed then with the deck thread's session: beats go to the deck, which knows the track's tempo |
| `beat` | whether BEAT is on; held off until the deck has a grid, the step refusing it until then. While on, the knob's time is not in force |
| `fraction` | the beat fraction chosen: 1/8, 1/4, 1/2 or 1. Held with the grid, not before (above) |
| `time` | brake and start as the knob and the presets last set them: what is sent while BEAT is off, and held while it is on. While BEAT is off it is `vinyl` |
| `locked` | while true the knob, with SHIFT or without, changes nothing and sends nothing; the presets, BEAT and the fractions are not live |
| `knob` | `brake` or `start`: which the knob sets now, worked out at publish from SHIFT and its cool-down against the clock |
| `knob_ms`, `caught` | the knob's own place as the milliseconds it would set, and whether it has reached the value it sets since the last unlock, preset or change of `knob` ([catch-up](#catch-up-the-blink-and-the-drive)) |
| `shown_ns` | when the overlay last began to grow |
| `adjusted_ns` | the last knob turn or touch on the panel |

The times are monotonic nanoseconds, the clock of a reply's `t_ns` and of `litNs`. Two
numbers of config both read: `config.control.overlay_hide_ms` (1.5 s) and
`config.control.overlay_pop_ms` (150 ms). The hide is not held; it is derived, in one place:

- At a time t the box's size, before the ease, is the least of `(t − shown_ns) / pop` and
  `(adjusted_ns + hide + pop − t) / pop`, held to 0 to 1: it grows from `shown_ns` and
  shrinks from `adjusted_ns + hide`.
- An adjustment that comes once the shrink has begun (t at or past `adjusted_ns + hide`)
  sets `shown_ns` to t less the size then times the pop time, so a panel caught on its way
  in grows back from where it is, and a gone one (size 0) from nothing.
- The panel is whole while the size is 1. Its targets are live then and only then; a touch
  inside the panel then is an adjustment, and anywhere else, or at another time, it is
  nothing to the overlay, but for the flank's block.
- A touch on the deck's flank block is an adjustment at any time, locked or not: it opens
  the panel, or keeps it up.
- While locked, a turn is an adjustment that changes no value: the panel shows, darkened,
  so the hand sees why nothing moved (proposed, OQ4). While locked the lock toggle is the
  one live target.

The touch input is `touch: ?links.touch.Point`, null when let go, a touch-down on a target
its action. `links.touch.Point` is a pixel of the panel from its top left, and the screen is
drawn in the panel's pixels, so a target's rectangle is the same numbers the scene draws.
The table is `src/deck/scene/targets.zig`: each deck's targets as rectangles and what each
does, pure data importing only config, so `control` depends on it and not on the scene. The
size above is one function beside it: the step calls it for whether the targets are live,
the scene for the box, eased on the scene's side alone. The controls session's side is
[jog-plan.md](jog-plan.md), "The brake and start overlay: the seam with the screen".

### Catch-up, the blink and the drive

From Colin's third answers, 2026-11-24 (OQ3 to OQ5), and his word on blinking the same
day: "One thing that's always bugged me is blinking is never synced. Synced blinking to the
panel."

- **Catch-up.** The knob is absolute. After an unlock, a preset, or SHIFT and its
  cool-down, the value the knob sets does not move until the knob reaches it. Until then
  that row shows the knob's own place, as the value it would set, blinking; once caught it
  shows the value, steady. The controller publishes, beside `knob`, the knob's place
  (`knob_ms`) and whether it has caught the value (`caught`); the scene draws what they say.
- **The blink, synced.** One blink for the whole screen, both decks and anything that
  blinks later. It is counted in the panel's frames, not in a time of its own, so every
  edge falls on a refresh and every blinking thing turns on and off on the same frame. The
  scene is given the frame's number (its lit time over the panel's period, which the draw
  thread has: `Display.litNs`, `periodNs`), and a blink is on for `config.screen.blink_frames`
  frames and off for as many: 15 proposed, a quarter second each way at 60 Hz. One function
  of the scene says whether the blink is on; nothing blinks any other way.
- **Over loads, and on the drive.** Brake, start, BEAT, the fraction, the time held and the
  lock are the deck's, held by the controller over loads. They are written to the player's
  preferences on the drive about 5 s after the last change, and read back at the start.
  Whose that is (the preferences' file, its writing by the disk thread) is for the
  coordinator to place with the files session; this plan only reads what the controller
  publishes.

### The steps

| | Step | Shown by | Needs |
|---|---|---|---|
| O1 | This section; the view's fields and the touch's input agreed with the controls session in both plans | their word: agreed 2026-11-24 ([the seam](#the-seam-agreed)) | |
| O2 | The scene: the overlay drawn from a value made in its tests, the pop worked from the two times, the darkening when locked, BEAT and the fractions dimmed with no grid, "--" under BEAT; the knob's place blinking until caught, on the one synced blink; the flank's block; "/" in the face; the targets table | pure tests on the lists | |
| O3 | The touch: the controls thread reading the touch device; the step hit-testing the targets table, live only while the panel is whole | pure tests on the step; a machine case with a touch set at the emulator's controller reaching a target | the controls session's step (`jog-step`), O1, and the table from O2 |
| O4 | The draw thread reading the controller's view; the overlay in the program | the thread's case: a view published by hand, the panel on the picture, popped and locked | O2, O3 |
| O5 | Picture cases: the panel at full, mid-pop, locked (the darkened panel by the core's rounding, the lock toggle not darkened) | machine cases | O2 |
| O6 | At the unit: the knob turned with and without SHIFT, the panel up and away, the lock tried | Colin's eye | J3, O4; a trip |

### Asked of Colin

| | Question | Proposed |
|---|---|---|
| OQ1 | The beat fractions in tempo sync | answered: 1/8, 1/4, 1/2, 1, a bank of 2x2 |
| OQ2 | How long the panel stays after the last change, and how long a pop takes | answered: 1.5 s, maybe a setting; the pop about 150 ms (not said otherwise) |
| OQ3 | Whether the settings hold over a load | answered: "yes across loads, and synced to user preferences on drive. after ~5 seconds." Held by the controller over loads; written to the player's preferences on the drive about 5 s after the last change (below) |
| OQ4 | Whether a turn while locked shows the overlay | answered: "yes still display, just dark." |
| OQ5 | After an unlock, a preset or SHIFT, whether the knob jumps or picks up | answered: "cool down, and then catch up. Show the rotational value it's at and blink it until caught." Pick-up after the cool-down; until the knob reaches the held value the row shows the knob's own place, blinking (below) |
| OQ6 | Whether a preset sets brake and start together, and its values | together. IMMEDIATE 0 and 0; TURNTABLE 0.70 s and 0.70 s (a direct-drive deck's start to 33 1/3); POWER OFF / SLOW ON a 4.00 s brake and a 2.00 s start. To tune by ear |
| OQ7 | The time bank's fourth place | empty until there is a fourth preset |
| OQ8 | What the knob does under BEAT | nothing, as under the lock; its turn shows the panel |

## The settings menu

Asked for by Colin on 2026-11-24: "let's also map the menu button a settings menu. it
should be broken by tab, deck, mixer, system, info. For now we should have info populated
by build, kernel and uboot version. status of the hardware. status of networks, etc." His
answers the same day, to what that left open:

| Asked | Answer |
|---|---|
| How much of the screen it takes | between the side columns: both decks' halves under their bands. The bands (name, PLAY/PAUSE, tempo) and the side columns stay in sight |
| How it is moved through | a touch on a tab changes tab; the browse encoder scrolls a tab longer than the screen; MENU again closes it |

It is one step from the decks and nothing is below it, which keeps to xzii's rule for the
screen ("Menu diving should be kept to an absolute minimum", Colin, 2026-11-16; xzii
docs/components/deck/spec/control.md). Its ids are `MN` a step, `MNQ` a question.

### What it shows

A row of tabs along its top: DECK, MIXER, SYSTEM, INFO and NETWORK, the one shown marked. Under
them the tab's rows, a label and a value each, scrolled by the browse encoder when there
are more than fit. DECK holds JOG DISPLAY, SYSTEM holds PAIR, and MIXER has no rows yet.
NETWORK is specified in [net.md](../spec/net.md#network); the file navigator in
[files.md](../spec/files.md#the-file-navigator). INFO opens first; later openings restore
the last tab, with its scroll reset (decisions N48).

INFO's rows, grouped:

| Group | Rows | Read from |
|---|---|---|
| Versions | the program's build (the commit it was built from, and whether the tree had changes); the kernel (its release and build); the boot loader (U-Boot's version) | the build, as an option it is compiled with; `uname`; what the loader hands the kernel (MNQ2) |
| Hardware | each controller link (replying, its replies a second, checks failed); the sound card (running, underruns); the display (its rate, refreshes repeated); the touch screen (found or not); the drive (present, its volume's name, space free); the SoC's temperature | what the controls thread, the decks, the draw thread and the disk thread already publish; the temperature from the kernel's thermal zone |
| Network | the Ethernet interface: its link (up or down, speed), its address, how it got it | the interface's state in /sys/class/net and its address from the kernel, the interface the supervisor stood up |

Proposed, each to say if wrong: rows refresh while the menu is open (a few times a second
at most); a value that cannot be read says so ("NOT FOUND", "--") rather than leaving a
row out, so the rows do not move.

### Who holds what

| What | Whose | Where it reaches the screen |
|---|---|---|
| The MENU button: its byte on the controller links, charted | [browser-controls](browser-controls.md), the mapping evidence | a control of `control_map` |
| The menu's state: open or not, the tab, the scroll | the controller's state, written by `control.step` alone, as the overlay's is: MENU, a touch on a tab and the browse encoder are its inputs | published beside the overlay's, read by the draw thread once a frame |
| The tabs' places | this plan's, in the targets table beside the overlay's, so the step hit-tests where the scene draws | `targets.zig` |
| The versions | read once at the program's start by the main thread; the build's from an option the build gives the program (`build.zig`, the coordinator's to merge) | a value published once |
| The status: links, card, display, touch, drive, temperature, network | gathered by the main thread at its beat, a second apart, from what the threads publish and a few small reads of the kernel's files: no thread with a deadline reads a file for the screen | a value published at each beat, which the draw thread reads |
| The menu drawn | this plan: the scene, from the controller's state and the two values | the scene |

The draw thread reads no file and asks the kernel nothing for the menu: what it shows is
what others published, as for the decks.

### The menu's seam, agreed

Agreed with the controls session on 2026-11-24; this section is the one place it is
written, and the controls' plans link here.

- **The state.** `control.step` holds it and the controls thread publishes it in `Said`
  beside `brakes`: `menu: ?Menu`, null while closed; `Menu = struct { tab: Tab, scroll: u16 }`,
  `Tab = enum { deck, mixer, system, info, network }` (`targets.Tab`).
- **MENU.** A press (a change to down; a level is no press) opens the menu, or closes it.
  While an overlay is up, MENU opens or closes the menu and leaves the overlay alone.
- **A tab.** A touch-down on a tab while the menu is open chooses it, the scroll back to 0.
  A touch goes first to a whole overlay panel, then to the deck's flank block, then to the
  menu's tabs; `targets.tab(x, y) ?Tab` is the hit, as `hit` is the overlay's.
- **The browse encoder.** While the menu is open it scrolls, and does nothing else: its
  byte is a running count, one a click, so a step is the count's difference from the last
  reply, the short way round its wrap. The scroll is held to 0 and to
  `targets.scrollMost(tab)`, the tab's rows less those that fit: the table is the screen's,
  in `targets.zig`. INFO's rows are a fixed list; a tab whose count comes to vary at run
  time is published then.
- **The overlay over the menu.** A knob turn pops the deck's panel over the menu, since it
  is the deck's.
- **Charting and binding.** MENU and BROWSE were captured on 2026-11-25; the earlier
  marked rotary capture was recovered. Their bindings and evidence are in
  [browser-controls](browser-controls.md). The controls now publish the menu and
  navigator states; pairing requests use the network thread's ring.

### The steps

| | Step | Shown by | Needs |
|---|---|---|---|
| MN1 | This section; the menu's state and inputs agreed with the controls session; the MENU button charted | their word: agreed 2026-11-24 ([the seam](#the-menus-seam-agreed)); the button's row in the map from the 2026-11-25 sitting | built; unit UI trial remains MN6 |
| MN2 | The build's version given to the program by the build | `zig build` and a pure test that it is there | the coordinator, for `build.zig` |
| MN3 | The versions and the status: one value each, made by pure functions from what is read and published; the main thread reading and publishing them | pure tests on the making; a machine case: the kernel's release and the network's state on the emulator | |
| MN4 | The scene: the menu between the side columns, its tabs, INFO's rows, scrolled; the tabs in the targets table | pure tests on the lists | MN1's state |
| MN5 | The draw thread reading the menu's state and the two values | the thread's case: the menu open on INFO on the picture | MN3, MN4 |
| MN6 | At the unit: MENU, the tabs, INFO read against what the unit is | Colin's eye | a trip |

### Asked

| | Question | Of | Proposed |
|---|---|---|---|
| MNQ1 | Which tab opens first | Colin | the one last shown, its scroll at 0 (the controls session's proposal); INFO the first time |
| MNQ2 | How the boot loader's version reaches the program | the U-Boot session | answered 2026-11-24: U-Boot's standard fix-up sets `/chosen/u-boot,version` on the unit's two loaders and the emulator's; read from /proc/device-tree/chosen/u-boot,version, NUL-terminated, its trailing space part of the version ("2026.10-xdj-xz-dev " on the unit, 2026-11-22). Not on the command line. "--" when absent |
| MNQ5 | Whether the loader's build should be named too: the version string is the same for every build of ours. The U-Boot session can add `/chosen/xzii,u-boot-build` (its build manifest's hash prefix) in the board's fix-up, which needs the loader installed again on the unit | Colin | answered 2026-11-24: name it. The U-Boot session added `/chosen/xzii,u-boot-build` in its loader build 4422dbd0: not the manifest's hash, which hashes the binary and so cannot be in it, but the git tree hash of its loader sources, "-dirty" for uncommitted sources. INFO shows it beside the version, and the version alone on a loader from before it, as the unit's two are until a sitting installs the new one |
| MNQ3 | What "status of networks" covers beyond the Ethernet interface: the link to the development machine, a library's server, the 9P share | Colin | the Ethernet interface now; each later network as its own rows when it exists |
| MNQ4 | Whether the drive's rows and the network's address are fit to show on the screen (the address is never put in a commit or a message; the screen is neither) | Colin | yes, on the screen only |

## The pairing code

The deck's own 9P server pairs with a desktop by a six-digit code the deck shows and the
person types at the desktop: the files session's ([peer-plan.md](peer-plan.md), where the
fields the screen draws from are agreed, "What the screen shows"). Colin's answers, 2026-11-24:

| Asked | Answer |
|---|---|
| Which control asks to pair (PQ5) | a PAIR row in the settings menu's SYSTEM tab, touched, its first row |
| Where the code is drawn (PQ6) | a box centred across both decks under their bands, over the decks and the settings menu; the brake and start panels pop over it, as they do over everything |
| Whether it has a CANCEL (PQ6) | yes: a touch on CANCEL ends the code at once, and the desktop is told it was refused |

### What it shows

While a code stands: "TYPE THIS CODE ON THE DESKTOP"; the six digits large, each seven
fills in the way of a seven-segment figure, since the face's 12 by 16 cannot be read across
a booth and fills need no page of their own; the seconds left, counted from the code's
deadline at the frame's lit time, so it moves every frame though the network thread
publishes only on a change; the tries left; and CANCEL. When the code ends, for a few
seconds (`config.screen.pairing_said_ms`), why: PAIRED, TIMED OUT, TOO MANY TRIES or
CANCELLED (the deck-net thread's `Ended`). The PAIR row in SYSTEM says what touching it does, and dim when the deck is not
serving (a unit with no uid, the emulator's machine).

### Who holds what

| What | Whose |
|---|---|
| The code, its deadline, the tries, why it ended, the peer paired: published by the deck-net thread | the files session |
| The PAIR row's touch and CANCEL's touch, each a request on the deck-net thread's ring | `control.step`, carried out by `threads/Controls.zig` |
| The box's place, CANCEL's and the PAIR row's: `targets.pairing`, `targets.pairingHit`, `targets.menuHit` | this plan |
| The box drawn, the PAIR row drawn | this plan, from what the deck-net thread publishes, handed to the draw thread only when the deck serves |

The order a touch is offered in follows what is drawn on top, written here once: the scene
draws the decks, then the menu, then the code's box, then the brake and start panels and the
flank's blocks. So a touch goes first to a whole brake and start panel, then a flank's
block, then the code's box while it is up, then the menu. The box takes every touch on it
(`targets.pairingHit`: CANCEL, or the rest of the box, which does nothing), so a finger
near CANCEL never changes a tab or asks to pair again. The box is up while a code stands and
for `pairing_said_ms` after one ends (`targets.pairingUp`), from what the deck-net thread
publishes; the controller holds nothing of the code, and reads the published `Pairing` on
its tick to route touches by it. CANCEL is live only while a code stands.

## Colin's answers

Asked 2026-11-22, answered 2026-11-23, each in his words.

| | Asked | Answer | So |
|---|---|---|---|
| Z1 | Whether "not pricing" was "not blocking" | "don't know how that got auto corrected to that, but yes, blocking." | as planned |
| Z2 | Which drivers "many backend drivers" means, and whether any is built now | "different controller targets, ideally we can have a the primitive core library, and then the target provides the 3d backend/pipeline. nothing complicated right now." | one library, a driver a target, each a 3D pipeline. One is built, this target's. The library is compiled for the deck, for the tests and for a target with no operating system; nothing is built for a browser or a window |
| Z3 | Where the library lives | "here." | `src/draw/` in this repository |
| Z4 | Whether "no CPU renderer anywhere, tests included" stands with more than one driver in view | "there should be one driver for this target. Again, we need a single consistent api. We know the hardware, and expect this to always be available." | one driver a target, no fallback and no second way of making its picture. The display absent ends the program |
| Z5 | Whether alpha is a palette's colour's and a command's | "use judgement on what requires an alpha channel, and what doesn't. We have a gpu, we can use this for whatever." | a cover on a command; opaque colours in the palette until something drawn needs one that is not ([the primitives](#the-primitives)) |
