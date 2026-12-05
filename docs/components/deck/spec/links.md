# The links

The control surface's five microcontrollers, each behind a node of the kernel's link driver,
and the touch controller behind an input device: what this program reads and writes on each,
byte by byte, and who opens what. The jogs' display frames are
[jog-display.md](jog-display.md); what a jog's reply means to its deck is
[controls.md](controls.md), "The jog's reply".

## Where things are

| Path | Holds |
|---|---|
| `src/board/links.zig` | the table of links (`Id`, node, read and write lengths, pacing, label), `check`, `checked`, `stamp`, `power_switch_byte`, `max_read`, `max_write` |
| `src/deck/links/record.zig` | one read of a node as a `Record`: a reply (`Frame`) or the device's `State` |
| `src/deck/links/Reader.zig` | reading a node: `next`, and what is counted of the reads |
| `src/deck/links/Link.zig` | a node owned: `open` by its `Use`, `next`, `write`, `close`, the outputs call |
| `src/deck/links/idle_frames.zig` | the frame written to the panel and the mixer at each open |
| `src/deck/links/control_map.zig` | which bytes of the power controller's and the mixer's replies are which control (`map`), and the decoder that tells their changes |
| `src/deck/links/jog_display.zig` | a jog's display frame ([jog-display.md](jog-display.md)) |
| `src/deck/links/touch.zig` | the touch controller's input events as reports, a report as a pixel of the panel |
| `src/deck/links/TouchDevice.zig` | the touch controller's input device, found by its name, read, closed |
| `src/deck/threads/Controls.zig` | the thread that opens the power controller's, the panel's and the mixer's links to read and write, each jog's to write, and the touch device |
| `src/deck/threads/deck.zig` | each deck's thread, which opens its own jog's node to read ([controls.md](controls.md)) |
| `src/deck/config.zig` | `touch` (the device's name, the line to the panel's pixels, the greatest pressure), `control.records_a_wake` |
| `src/probes/links-chart/` | a probe, not part of the program: every link opened and each changed byte said as a line, for charting at the unit |

## Standing

Every byte below has one of these.

| Standing | Means |
|---|---|
| validated | seen and confirmed on the unit in repeated, isolated runs |
| candidate | seen in one run, or matched in one or two captures, with no held-out repeat |
| published | from the vendor's published source only |
| copied | written as the stock program writes it; its meaning is not understood; a named constant or a recorded frame labelled so |
| ours | a number this program counts or stamps |

Offsets are in the link driver's byte order: the stock program's buffer with each group of
four bytes reversed. The evidence for the stock side is
`../xzii/docs/boards/xdj-xz/panel-protocol.md` and the sittings in `../xz-vault/sittings/`.

## The driver, as the program meets it

The kernel's link driver is xz-linux's (`drivers/misc/mculink/`; its spec
`xz/docs/mculink/spec/README.md`).

| | |
|---|---|
| One reader a node | a second open for reading is refused (`EBUSY`). Writers are not counted: one thread reads a node while another writes it, on one file or two |
| What goes out | zeros on every transfer until the first write since the driver bound; then the frame last written, on every transfer, until the next write, across every close and open |
| When a write is taken | only while no frame written before it waits to go out: the node is writable (`EPOLLOUT`) exactly then, and a non-blocking write is otherwise refused with `EAGAIN` |
| Pacing | `power` and `panel` are polled every 2 ms from the driver's binding. `mixer` and the jogs exchange while their microcontroller asserts its ready line, at least 1 ms apart. A write starts no exchange |
| What is read | a reply only when it differs from the last delivered, once after every open, and once after the device answers again. A reader needs to write nothing to be answered |
| A node that goes | its driver unbound: a read gives `ENODEV` or nothing, a write `ENODEV`, a poll `EPOLLHUP` |
| The check | CRC-16/X-25 (reflected `0x8408`, initial and final XOR `0xffff`), big endian, over every byte but the last four of a frame or reply; the last two are zero. The driver drops a reply that fails it |

## The links

| Link | Node | Read | Written | Pacing | Opened by, for |
|---|---:|---:|---:|---|---|
| `power` | `/dev/mcu-power` | 36 | 116 | polled | the controls thread: read, and the outputs call |
| `panel` | `/dev/mcu-panel` | 20 | 20 | polled | the controls thread: read and write |
| `mixer` | `/dev/mcu-mixer` | 56 | 96 | gated | the controls thread: read and write |
| `jog-l`, `jog-r` | `/dev/mcu-jog-l`, `/dev/mcu-jog-r` | 24 | 148 | gated | its deck's thread, read; the controls thread, write-only |

### One read: a record

A read gives one record: a 16-byte header, little endian (the monotonic time of the reply in
nanoseconds, its number, the payload's length, the kind), then the payload (`record.zig`).

| Kind | Payload | Means |
|---|---|---|
| 0, a frame | the reply, the link's read length, its check included | the device's reply, numbered: a gap in the numbers is replies the reader was too slow for |
| 1, a state | 4 bytes: answering or not, why, two zeros | `answering`, or `not_answering` with a reason: 1 its ready line did not come (a written frame waited longer than the driver allows, 500 ms), 2 the transfer failed |

Anything else is `malformed`; a kind not known is passed over and counted `unknown`.

### Reading and owning a node

`Link` owns a node as a descriptor it has or has not. It is made with its `Use`: `read_write`,
`read` or `write`, which is the open's access mode; only an opener that reads takes the
node's one reader. `open` writes the link's idle frame where it writes and has one, and
begins the reader where it reads. `next` reads one record without waiting; a node that has
gone is closed there. `write` writes one frame without waiting: taken, refused `busy` while
the frame before waits, or `failed`; a write refused with `ENODEV` closes the link. A closed
link is opened again by its owner's tick.

`Reader` holds no descriptor and counts what it reads: `frames`, `lost` (gaps in the
numbers), `malformed`, `unknown`.

## The power controller

### Read (36 bytes)

| Bytes | Field | Is | Standing |
|---:|---|---|---|
| 0–1 | `vinyl_speed` left | VINYL SPEED ADJUST, 10 bits, high byte first, 0 at one stop, about 1,023 at the other; which stop is 0 is not recorded | candidate |
| 2–3 | `tempo` left | TEMPO slider, 14 bits used, larger towards the top | validated |
| 9, `0x08` | `jog_mode` left | JOG MODE (printed VINYL), 1 while down | candidate |
| 9, `0x80` | `tempo_reset` left | TEMPO RESET, 1 while down | candidate |
| 11, `0x01` | `shift` left | SHIFT, 1 while down | candidate |
| 12–13 | `vinyl_speed` right | as 0–1 | candidate |
| 14–15 | `tempo` right | as 2–3 | validated |
| 21, `0x08` | `jog_mode` right | as 9 | candidate |
| 21, `0x80` | `tempo_reset` right | as 9 | candidate |
| 23, `0x01` | `shift` right | as 11 | candidate |
| 27 | the power switch | 1 on, 0 off; read by the driver, which keeps the machine on and turns it off (`board.links.power_switch_byte`) | validated |
| 32–33 | the check | | |

The right deck's keys are each the left's byte plus 12. Every other byte is unread.

### Written

Nothing by the program. The driver's outputs call on this node (`Link.outputs`:
`_IOW(0xd8, 1, int)`, 1 up, 0 down) makes the driver send its own recorded frame, the stock
program's settled frame or its wound-down one, from the next poll. By the power controller's
firmware, as the kernel's project reads it: "up" asks the release of the controller's mute,
which it grants 2 s after the later of the request and its own 12 s from power-up; "down"
darkens lights and closes nothing; once released the mute closes only at the controller's
power-down. Nothing written, the controller is sent zeros, which fail its check and are
ignored. The machine's owner makes the call ([machine.md](machine.md)).

The stock program writes this link 116 bytes a transfer from its start; once settled its
frame is the driver's up frame byte for byte. Byte 51 of it turns between `01` and `00`
about every quarter second for some 5 s after its start, then holds `01`: a light or the
mute, not known (`../xz-vault/sittings/20261124-stock-cold-start/`).

## The panel

### Read (20 bytes)

Nothing is read. The control map has no row of this link, and no control is charted on it:
every reply seen at rest is the same.

### Written (20 bytes), at each open

| Bytes | Written | Standing |
|---:|---|---|
| 0–11 | `a5` twelve times | copied: the stock program writes this one frame from its first to its last |
| 12–15 | `00` | copied |
| 16–17 | the check | |
| 18–19 | `00` | |

## The mixer

### Read (56 bytes)

| Bytes | Field | Is | Standing |
|---:|---|---|---|
| 16, `0x01` | `browse_open` | the key printed BROWSE, 1 while down | candidate |
| 16, `0x08` | `menu` | MENU, 1 while down | candidate |
| 17, `0x10` | `load` left | LOAD 1, 1 while down | validated |
| 17, `0x20` | `load` right | LOAD 2, 1 while down | validated |
| 17, `0x80` | known, bound to nothing | DECK QUANTIZE, 1 while down | validated |
| 19, `0x01` | `browse_push` | the rotary selector pushed, 1 while down; bit 7 of the byte also moves for a moment at a push | candidate |
| 20–21 | `browse` | the rotary selector's counter, around `0x8000`, one a detent, rising clockwise | candidate |
| 24 | known, bound to nothing | CH1 fader off its bottom stop: 0 at the bottom, 1 above | validated |
| 25 | known, bound to nothing | CH2 fader off its bottom stop | candidate |
| 52–53 | the check | | |

### Written (96 bytes), at each open

The mixer's settings are bits of this frame. The program writes the frame the stock program
settles on, with the unit's settings as they were when it was recorded; it sets none of them.

| Bytes | Written | Is | Standing |
|---:|---|---|---|
| 4 | `0x2c` | bit 0 equalizer curve (0 EQUALIZER, 1 ISOLATOR), 0; bit 1 master equalizer (0 MASTER OUT, 1 MASTER OUT and BOOTH), 0; bit 2 peak limiter (1 on), 1; bits 3 and 5 set and not known | validated (bits 0–2); copied (3, 5) |
| 6 | `0x05` | bits 0–1 channel fader curve (0, 1, 2 = CURVE 1, 2, 3), 1; bits 2–3 crossfader curve, 1; bits 4–5 master attenuator (0, 1, 2 = 0, −6, −12 dB), 0; bits 6–7 booth monitor attenuator, 0 | validated |
| 8–9 | the counter | how many frames this link has been written, big endian | ours |
| 92–93 | the check | | |
| every other byte | as recorded | | copied |

At a stock cold start byte 33 is `0x10` in the first 49 frames and `00` after; the program
writes `00`. With that, the stock start's frame and this one differ only in the counter and
the check.

## The jogs

Read by each deck's thread, never through the control map: [controls.md](controls.md), "The
jog's reply". Written by the controls thread, write-only, one frame each time the node is
writable, up to `config.control.jog_frames_a_tick` a tick: [jog-display.md](jog-display.md).
Nothing is written at an open.

## What a stock cold start sends

From a bus trace of the stock software's cold start with nothing touched
(`../xz-vault/sittings/20261124-stock-cold-start/`). Against it, what this program writes:

| Link | The stock start | This program |
|---|---|---|
| all | zeros on every link from the driver's binding until the first frame | the same |
| `power` | 116 bytes a transfer; byte 51 toggling for some 5 s, then the driver's up frame byte for byte | nothing; the outputs call makes the driver send that frame |
| `panel` | the one frame above, from its first frame to its last | that frame |
| `mixer` | the frame above with its counter from 1, byte 33 `0x10` in the first 49 frames | that frame, byte 33 `00` |
| the jogs | the first five or six frames with header byte 0 `02`, bytes 6–7 `00 80`, bytes 83–84 and 93–94 zero; then byte 0 `00`, 6–7 `0c 83`, 83–84 `01 01`, 93–94 `7f 7f`, and from about 30 ms on the display's records every 10 to 15 ms. Byte 12 is `10` on the left jog's link and `20` on the right's | at rest with nothing loaded, the stock frame at rest but for the record's number and bytes 35–36 ([jog-display.md](jog-display.md)) |

At rest the stock left jog's frame differs from the right's only in bytes 12, 16 and 80 (`10`,
`40`, `10` against `20`, `24`, `20`) and 35–36.

## The control map and its decoder

`map` is the one place a control's bytes are declared: a row is a link, an offset, a field
(bits of a byte, a byte, or a big-endian word) and what it reads (a `Control`, or `charted`:
known and bound to nothing). `Decoder.feed` takes one reply of a link:

| | |
|---|---|
| A reply that fails its check, or is not the link's length | counted in `bad_check`; changes nothing |
| The link's first reply, or the first after a gap in the numbers | every control of the link told as a level, its value as it stands |
| Any other | each control whose own bytes changed told as a change, with the reply's time, in the map's order (SHIFT before VINYL SPEED ADJUST, so one reply with both tells SHIFT first) |
| A changed bit no row reads | counted once a reply in `uncharted` |

At most `max_changes` changes come of one reply. The controls thread feeds the power
controller's and the mixer's replies, up to `config.control.records_a_wake` a wake, and
gives each change to its step ([controls.md](controls.md)).

## The touch controller

The panel's resistive touch controller, through the kernel's tsc2007 driver as an input
device named `TSC2007 Touchscreen` (`config.touch.name`). `TouchDevice` finds it among the
first 16 input devices by that name, opens it read-only and non-blocking, and reads up to 16
events a read. An input device takes any number of readers.

`touch.Decoder` keeps the last X, Y and pressure, since the input layer leaves out a value
equal to the last sent, and makes a report at each `SYN_REPORT`: held at raw X, Y and a
pressure, or lifted. A report at the greatest pressure (`config.touch.pressure_max`, 3300,
the device tree's `ti,max-rt`) is no report: the driver gives it with the plates apart. A
touch made only of such reports is no touch, and its lift is not told. `calibrate` puts a
raw reading on the panel's pixels by the measured line in `config.touch`, held to the
panel's edges.

## Counted, and the published names

What is counted is the reader's and the link's: replies read, lost, malformed and unknown;
frames written and refused; the decoder's `ok`, `bad_check` and `uncharted`. The controls
thread publishes the replies and frames written per link in its `Said`.

The names under which xzii's `/run/deck.stats` printed these are kept for when the stats are
built here: `mcu.<label>.frames`, `.lost`, `.malformed`, `.unknown`, `.open`, `.answering`,
`.written`, `.refused`; `jog.ok`, `jog.bad_crc`, `jog.period.0`, `jog.period.1`;
`panel.uncharted`; `touch.open`, `touch.reports`. `<label>` is `power`, `panel`, `mixer`,
`jog-l` or `jog-r`. A published name is never renamed.

## Proposed: the lights and the mixer's settings

Not built. For the owner to read before it is built: what a light shows is felt at the unit.
The evidence for the stock side is `../xzii/docs/boards/xdj-xz/panel-protocol.md`
("Transmit commands"), `../xzii/docs/boards/xdj-xz/panel-inventory.csv`, the firmware
analysis on branch `review/firmware-inventory-20261124` (`notes/controller-protocol-fields.md`,
`notes/controller-protocol-investigation.md`, `notes/power-controller-review.md`; meanings
only), and the captures named below in `../xz-vault/sittings/`. A light's standing is as
above; "firmware" is a meaning read from the stock application or a controller's firmware
and never seen moving in a capture.

### Who drives which light

The inventory lists 191 lights: 77 LEDs, 48 pad colour channels (two decks, eight pads, red,
green, blue) and 66 meter segments. One is validated; 11 have an address from the schematic
alone; the rest have none. They are reached by five routes.

| Route | Lights | What is known |
|---|---|---|
| The SoC's GPIO lines | twelve key lights | Under this program's kernel each is an LED device, `/sys/class/leds/xz:<name>/brightness` (0 off; `gpio-leds` in xz-linux's tree, active high, off at boot): `quantize`, `usb2`, `usb1`, `midi`, `rekordbox`, `browse`, `taglist`, `info`, `menu`, `enc-illumi` (the rotary selector's light), `load1`, `load2`. The stock program writes them through its own driver, `/dev/gpiodrv`, one byte at the file offset of the global line. DECK QUANTIZE is line 158, validated (1 lit). The others are source only, their visible polarity not seen: USB2 159, USB1 160, MIDI 161, rekordbox 162, BROWSE 163, TAG LIST 164, INFO 165, MENU 112, the rotary selector's light 114, LOAD 1 115, LOAD 2 116. The stock program writes all twelve every cycle, about every 20 ms, beside its power and panel frames. At rest it holds 114, 115 and 116 at 1 and the rest at 0; MENU is 1 in the utility menu |
| A jog's frame | PLAY, CUE and the jog's ring light of that deck; its buttons', its display's and its ring's brightness | byte 6, bits 0 to 3, four output states (firmware): bit 0 PLAY and bit 1 CUE (candidate, below), bit 2 the jog's light (a weak candidate: it blinks while a track loads, when the owner sees the jog light flash), bit 3 always 1 once started. Byte 4 low nibble the buttons' brightness less one, byte 5 high nibble the display's brightness less one, byte 5 low nibble the ring's brightness, byte 7 bit 7 the backlight's gate (firmware) |
| The power controller's frame | the deck and pad lights: the pads' colours and modes (HOT CUE, BEAT LOOP, SLIP LOOP, BEAT JUMP), loop in, loop out, reloop, 4 BEAT, SLIP, REVERSE, VINYL, SYNC, MASTER, MASTER TEMPO, TEMPO RESET, and the wake light | bytes 0–51 and 52–103 are two 52-byte deck blocks of light and control state (firmware); no light within them is charted. At rest each block is a 16-byte head, eight like 4-byte groups, a 4-byte tail. During a left deck's load bytes 16–19 and 32–35 changed: the first block is the left deck's (candidate). Byte 51 toggles for some 5 s at a stock start in step with USB1's light, and every 0.5 s after a load: a light or the mute, not known |
| The mixer's frame | none charted | byte 7 bits 4–5 are the buttons' brightness less one (firmware), agreeing with the jogs' byte 4. The mixer section's lights (each channel's CUE, SOUND COLOR FX, BEAT FX, MIC, talkover, feedback, MASTER CUE, MASTER CLIP, every meter segment) move with no byte the SoC writes: their own microcontrollers drive them, or the link between the mixer's and the panel's, which the SoC does not see. Not known |
| The panel's frame | none | constant in every capture, while lights blink |

USB 1's and USB 2's access lights have no known route.

Today the program drives none of them; the key lights stay off as the kernel leaves them. Its jog frames send byte 6 as `0c` with no track and
`0e` with one ([jog-display.md](jog-display.md)); the power controller is sent the driver's
recorded frame, whose light blocks are the stock program's at rest; no GPIO line is written.

### The patterns

What the stock program does with PLAY and CUE, read from a jog's byte 6 against its display's
transport byte (`20261118-jog-display-capture/jog-cue-buttons-04`, `20261117-jog-display-capture/jog-left-heat-01`).
Candidate: each state seen once or twice, with no look at the lights themselves.

| The deck | PLAY (bit 0) | CUE (bit 1) | The jog's light (bit 2) |
|---|---|---|---|
| no track | off | off | on |
| a track loading | on | off | blinking, about 0.3 s |
| stopped at its cue | blinking, 0.5 s on and 0.5 s off | on | on |
| playing | on | on | on |
| stopped elsewhere | blinking, 1 Hz | blinking, 2 Hz | on |
| a cue just set or returned to | as its state | as its state | blinking, about 0.3 s, for about 1.5 s |

The stock program toggles the bits itself, on its own clock: the blink is not the jog's. The
two decks' blinks are not in phase. Other blinks seen: USB1 at 0.25 s through a start; the
rotary selector's light at about 0.12 s for 2 s after a setting is saved; LOAD 1 at about
0.3 s while its track loads.

Proposed: each light shows these patterns as the stock program does, from the deck's report
(its transport, whether a track is held or loading, where its cue is), written in the jog's
byte 6 by the controls thread, which writes the jog's frames already; the key lights by the
same thread on the GPIO lines. The patterns are data (below, "Where the line falls"); the
bits are this file's.

### The mixer's settings

What the mixer's frame carries, besides its counter and check.

| Bytes | Field | Values | Standing |
|---:|---|---|---|
| 6, bits 0–1 | channel fader curve | 0, 1, 2 = CURVE 1, 2, 3 | validated |
| 6, bits 2–3 | crossfader curve | 0, 1, 2 = CURVE 1, 2, 3 | validated |
| 6, bits 4–5 | master attenuator | 0, 1, 2 = 0, −6, −12 dB | validated |
| 6, bits 6–7 | booth monitor attenuator | 0, 1, 2 = 0, −6, −12 dB | validated |
| 4, bit 0 | equalizer curve | 0 EQUALIZER, 1 ISOLATOR | validated |
| 4, bit 1 | master equalizer | 0 MASTER OUT, 1 MASTER OUT and BOOTH | validated |
| 4, bit 2 | peak limiter | 1 on | validated |
| 4, bit 3 | microphone to the booth | set at rest | firmware |
| 4, bit 4 | talkover mode | an enumeration, labels not known | firmware |
| 4, bit 5 | headphones in stereo | set at rest | firmware |
| 7, bits 0–1 | talkover level | 0–3 = −24, −18, −12, −6 dB; −18 at rest | firmware |
| 7, bits 4–5 | the buttons' brightness less one | 2 at rest | firmware |
| 7, bits 6–7 | FX quantize | an enumeration, labels not known | firmware |
| 0, bit 7 | standby request | | firmware |
| 0, bit 4; 1, bits 0–2 | test pattern, and which | | firmware |
| 4 bits 6–7, 5 bits 0–1, 7 bits 2–3, 1 bits 6–7, 2 bits 6–7 | four more utility settings and flags, not named | | firmware |
| 11, bits 4–7 and 0–3 | which players' records are valid; a new beat of each | `30` at rest: players 1 and 2 | firmware |
| 12–59 | four players' records, 12 bytes each: play state, BPM × 100, the slider's tempo (1,048,576 its own speed), each a big-endian word | a loaded 83 BPM track read `8000206c`, the top bit a flag not known; an empty player's BPM `7fffffff` | firmware; seen filling at a load |
| 60–91 | four beat records, 8 bytes each: BPM and a time whose unit is not known; zero but at a new beat | | firmware |

Each validated setting moved in its bits within 2 ms of the utility menu's encoder being
turned, and nothing else moved; the mixer echoes nothing
(`2026-11-xzii-bench/stock-capture-20261116/mixer-*`). Byte 33, `0x10` early in a stock start,
falls in the second player's tempo word: its own speed.

Proposed: the settings are the owner's to change (his words: "adjusting the mixer settings"),
kept in `deck.conf`, shown and stepped in the menu's MIXER tab, and written in the mixer's
frame, which the controls thread writes again whenever one changes: one write, which the
driver then repeats. The frame stops being the recorded one byte for byte: its settings bits
come from the settings, the rest stays copied. The players' and the beat records are written
with what each deck reports once BEAT FX or the mixer's sync needs them; until then they stay
as at rest.

### Where the line falls with zlktr-core

What a second controller or the desktop needs goes to core, as data a board fills in; the
bytes stay here (the board, "What moves to core").

| In zlktr-core | Here |
|---|---|
| The mixer's settings as rows of `settings.zig`: names, kinds and values (`mixer.channel_fader_curve`, a choice of `curve1`, `curve2`, `curve3`; `mixer.master_attenuator`, `0db`, `minus6db`, `minus12db`; `mixer.peak_limiter`, on or off; and the rest above), scope one, class user | which bits of the mixer's frame each setting is, and the frame |
| The light patterns: a deck's state to each light's mode (off, on, or blinking with its period and duty), and the mode at a time; pure, the time handed in | which bit of which frame, or which GPIO line, is each light; the clock; the writes |
| The lights' names (PLAY, CUE, the jog's light, LOAD, the key lights) as a fixed list | each light's route on this unit |

The line: core answers "what does PLAY show now", and this program answers "which byte lights
PLAY on an XDJ-XZ". The settings' table moves through core's session as `jog.display` did; the
patterns arrive as a plan on a branch of core first (core's `docs/design.md`).

### What only a sitting at the unit can chart

Under the stock software, with every link and every GPIO write captured, the unit's controller
driving; the owner does each step and says aloud what he sees light. Each is a capture of its
own.

1. Nothing touched for 30 s: the at-rest frame of every link and every GPIO line.
2. A track loaded on deck 1: watch PLAY, CUE, the jog's light, LOAD 1. Then CUE (stopped at
   the cue), PLAY (playing), PLAY (stopped elsewhere), CUE (back to the cue). Says which light
   blinks how. This settles byte 6's bits and the patterns above.
3. Each pad mode in turn (HOT CUE, BEAT LOOP, SLIP LOOP, BEAT JUMP), a hot cue set on pad 1,
   then pads 2 to 8: the power controller's frame against the pads' colours.
4. LOOP IN, LOOP OUT, RELOOP, 4 BEAT, SLIP, REVERSE, VINYL, SYNC, MASTER, MASTER TEMPO and TEMPO
   RESET, each on and off, on deck 1 then deck 2: the power controller's frame.
5. In the utility menu, the display's, the jog's and the buttons' brightness each stepped
   through every value: says what dims, and how many steps differ.
6. In the utility menu, every mixer setting not in the validated rows, one at a time through
   every value: the mixer's frame.
7. Each channel's CUE, a SOUND COLOR FX, BEAT FX on, MIC on, talkover: whether any written byte
   changes. None changing means the mixer section drives its own lights.
8. A stick put in each USB socket and browsed: the access lights' route.
9. With a known-tempo track playing on each deck, then the tempo slider moved: the players'
   and the beat records.

Under this program, with the charting probe (`src/probes/links-chart/`):

- Each of the eleven source-only GPIO lines written 1 and then 0 by a probe, the owner naming
  what lights, which gives their polarity.
- CH1's fader, then CH2's, each raised from its bottom stop and lowered back three times,
  alone, then again in the other order: the mixer's reply bytes 24 and 25, and how far up the
  travel each becomes 1. This is the held-out repeat CH2's row lacks, and what a control
  reading "the channel's fader is up" stands on.

## Tests

| Test | Shows |
|---|---|
| `record.zig`, `control_map.zig`, `idle_frames.zig`, `touch.zig`, `Link.zig` (pure) | a read's layout and states; every row told alone when its bytes change, no two rows on one bit, a reply off the unit witnessing the sliders; the recorded frames' lengths and checks, the mixer's counter; the touch decoder and the line |
| `tests/machine/links/link_test.zig` (`links`) | the driver as the program meets it, with no far end: an open's state and reply, the outputs call, one reader, a write-only open beside a reader, a frame waiting on a device that never asks, a node unbound and bound again |
| `tests/machine/far/links_test.zig` (`far`) | with the runner at the far end: a panel reply told once, a slider moved as a tempo change, a jog's replies read in order with a display frame written beside |
| `tests/machine/far/touch_test.zig` (`far`) | a touch at the far end as held, moved and lifted reports |
| `tests/machine/far/chart_test.zig` (`far`) | the charting probe's lines |

## Open

- The panel's reply is not charted: whether any control or state reaches it is not known.
- `Link.Use.read` and `Link.outputsAsked` are reached only by tests: the deck's thread opens
  its jog's node itself, and nothing in the program asks the outputs' state.
- `Reader.next` loops without a count on malformed records.
- The mixer's settings are written as recorded; the program sets none of them.
- The counter and the check of the mixer's and the jogs' frames are stamped by the program,
  not by the link driver.
- The power controller's byte 51 at a stock start, and the mixer's byte 33, are not known.
- The rows marked candidate have had no held-out repeat; which stop of VINYL SPEED ADJUST
  reads 0 is not recorded.
- The touch decoder's reading of a release at the greatest pressure has not been seen on the
  unit.
- No light is driven by the program. Of the lights, one route is validated (DECK QUANTIZE on
  GPIO 158); PLAY and CUE in a jog's byte 6 are candidates; the power controller's light
  blocks are not charted light by light; the mixer section's lights and the USB access lights
  have no known route.
- The power controller is written only the driver's recorded frames, for the outputs: lights
  on it need the program to write that frame, which the outputs call then must not replace.
  That is a seam with the kernel's session, not yet asked.
- The mixer's settings beyond the seven validated ones, and the players' and beat records, are
  meanings read from the stock software, never seen moving but at a load.
