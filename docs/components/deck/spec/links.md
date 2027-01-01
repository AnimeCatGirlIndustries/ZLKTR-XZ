# The links

The control surface's microcontrollers this program talks to (the power controller, the
mixer and the two jogs), each behind a node of the kernel's link driver, and the touch
controller behind an input device: what this program reads and writes on each, byte by byte,
and who opens what. The panel's microcontroller has a port from the SoC for its firmware's
update only (the service manual's schematic: "PNL_xCS1: For Update from i.MX / PNL_xCS2: For
Normal operation from MIXER UCOM"; its block diagram: "SPI/CS For only update"). Its keys,
knobs and lights travel on the mixer's link, its firmware only echoes what that port is sent,
and the kernel transfers on it only when a frame is written (its node
`/dev/mcu-panel-update`, the pacing "written"). The program never opens it. The jogs'
display frames are [jog-display.md](jog-display.md); what a jog's reply means to its deck
is [controls.md](controls.md), "The jog's reply".

## Where things are

| Path | Holds |
|---|---|
| `src/board/links.zig` | the table of links (`Id`, node, read and write lengths, pacing, label), `check`, `checked`, `stamp`, `power_switch_byte`, `max_read`, `max_write` |
| `src/deck/links/record.zig` | one read of a node as a `Record`: a reply (`Frame`) or the device's `State` |
| `src/deck/links/Reader.zig` | reading a node: `next`, and what is counted of the reads |
| `src/deck/links/Link.zig` | a node owned: `open` by its `Use`, `next`, `write`, `close`, the outputs call |
| `src/deck/links/mixer_frame.zig` | the mixer's frame as recorded (`frame`), and what is known of its bytes, named |
| `src/deck/links/hex.zig` | a recorded frame or reply written as hexadecimal, as its bytes |
| `src/deck/links/control_map.zig` | which bytes of the power controller's and the mixer's replies are which control (`map`), and the decoder that tells their changes |
| `src/deck/links/jog_display.zig` | a jog's display frame ([jog-display.md](jog-display.md)) |
| `src/deck/lights/` | the lights' value and what each carrier of a light is sent ("The lights module") |
| `src/deck/links/touch.zig` | the touch controller's input events as reports, a report as a pixel of the panel |
| `src/deck/links/TouchDevice.zig` | the touch controller's input device, found by its name, read, closed |
| `src/deck/threads/Controls.zig` | the thread that opens the power controller's and the mixer's links to read and write, each jog's to write, and the touch device |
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
| read | the stock host's own name and meaning for it, or the microcontroller's, read from their code; not seen moving on the unit. The kernel's mculink spec states it (xz-linux, `xz/docs/mculink/spec/`) |
| copied | written as the stock program writes it; its meaning is not understood; a named constant or a recorded frame labelled so |
| ours | a number this program counts |
| the driver's | a number the link driver writes over what the program sends: the frame counter and the check |

Offsets are in the link driver's byte order: the stock program's buffer with each group of
four bytes reversed. The rankings below distinguish on-device readings from inference.

## The driver, as the program meets it

The kernel's link driver is xz-linux's (`drivers/misc/mculink/`; its spec
`xz/docs/mculink/spec/README.md`).

| | |
|---|---|
| One reader a node | a second open for reading is refused (`EBUSY`). Writers are not counted: one thread reads a node while another writes it, on one file or two |
| What goes out | zeros on every transfer until the first write since the driver bound; then the frame last written, on every transfer, until the next write, across every close and open |
| When a write is taken | only while no frame written before it waits to go out: the node is writable (`EPOLLOUT`) exactly then, and a non-blocking write is otherwise refused with `EAGAIN` |
| Pacing | `erp` is polled every 2 ms from the driver's binding. `mixer` and the jogs exchange once each time their microcontroller asserts its ready line, with no least gap: measured on the unit with the deck up and the jogs still, 2,231 transfers a second on `mixer` and 1,547 and 1,549 on the jogs. Based on analysis of the stock firmware, neither microcontroller has a timer or a least period on its line (it is taken away at a frame's last byte and given again when the next reply is armed), and the stock host paced each of these links at 1 ms, start to start (997.6 to 997.7 transfers a second, measured from stock). A period for these links is proposed and not built, and its value is a choice still to be made by runs on the unit (xz-linux, `xz/docs/mculink/spec/README.md`, "The jogs' rate is ours to choose"): a jog's is the longest that passes that run and that the hand does not tell from no period, for the system time and interrupts it saves; the deck's bounds on it are in [controls.md](controls.md), "The jog's reply". A write starts no exchange |
| What is read | an open for reading starts from the present: the device's state, then its present reply, and nothing queued before the open. After that a reply only when it differs from the last delivered, and once after the device answers again. A reader needs to write nothing to be answered |
| A node that goes | its driver unbound: a read gives `ENODEV` or nothing, a write `ENODEV`, a poll `EPOLLHUP` |
| The check | CRC-16/X-25 (reflected `0x8408`, initial and final XOR `0xffff`), big endian, over every byte but the last four of a frame or reply; the last two are zero. The driver stamps it on every frame it sends to the mixer and the jogs, whatever the program wrote there, and drops a reply that fails it |
| The frame counter | the mixer's bytes 8–9 and a jog's 78–79, big endian: the driver's, stamped on every transfer. 1 on the first transfer with a frame written since the driver bound, one more on each transfer while a file is open for writing on the node, standing while none is; `/sys/class/misc/mcu-<label>/counter` says the last sent. The program leaves those bytes zero |

## The links

| Link | Node | Read | Written | Pacing | Opened by, for |
|---|---:|---:|---:|---|---|
| `erp` | `/dev/mcu-erp` | 36 | 116 | polled | the controls thread: read, and the outputs call |
| `mixer` | `/dev/mcu-mixer` | 56 | 96 | gated | the controls thread: read and write |
| `jog-l`, `jog-r` | `/dev/mcu-jog-l`, `/dev/mcu-jog-r` | 24 | 148 | gated | its deck's thread, read; the controls thread, write-only |

### One read: a record

A read gives one record: a 16-byte header, little endian (the monotonic time of the reply in
nanoseconds, its number, the payload's length, the kind), then the payload (`record.zig`).

| Kind | Payload | Means |
|---|---|---|
| 0, a frame | the reply, the link's read length, its check included | the device's reply, numbered: a gap in the numbers is replies the reader was too slow for |
| 1, a state | 4 bytes: answering or not, why, two zeros | `answering`, or `not_answering` with a reason: 2 the transfer failed. Reason 1 is reserved and not sent: a ready line that stays away produces no record, the written frame keeps waiting and the node is not writable until it goes. The program still decodes 1 under its former name (`record.Reason.ready_timeout`, and its test) and a deck takes any `not_answering` on its jog as the link lost |

Anything else is `malformed`; a kind not known is passed over and counted `unknown`.

### Reading and owning a node

`Link` owns a node as a descriptor it has or has not. It is made with its `Use`, `read_write`
or `write`, which is the open's access mode; only an opener that reads takes the node's one
reader. A deck reads its jog's node itself, not through a link ([controls.md](controls.md),
"The node's two opens"). `open` writes nothing, and begins the reader where it reads. `next`
reads one record without waiting; a node that has gone is closed there. `write` writes one
frame without waiting: taken, refused `busy` while the frame before waits, or `failed`; a
write refused with `ENODEV` closes the link. A closed link is opened again by its owner's
tick.

`Reader` holds no descriptor and counts what it reads: `frames`, `lost` (gaps in the
numbers), `malformed`, `unknown`. Its `next` reads one record without waiting and says what
came: a record (a reply, or the device's state); `skipped`, a record malformed or of a kind
this program does not know, counted and passed over; `nothing`, when nothing waits; `gone`,
when the node has ended. A read a signal interrupted is read again. Each caller counts a
skipped record against its own bound on what it reads in a turn (the deck's
`deck.jog.records_a_turn`, the controls thread's `control.records_a_wake`) and reads on, so
no stream of bad records holds a turn.

## The power controller

### Read (36 bytes)

| Bytes | Field | Is | Standing |
|---:|---|---|---|
| 0–1 | `vinyl_speed` left | VINYL SPEED ADJUST, 10 bits, high byte first, 0 at one stop, about 1,023 at the other; which stop is 0 is not recorded. One of the controller's two 16-bit values (0–1, 12–13), whose measure it does not say | candidate |
| 2–3 | `tempo` left | TEMPO slider, 14 bits used, larger towards the top | validated |
| 6, `0x01` to `0x08` | `pad_mode` left | the pad mode keys, HOT CUE, BEAT LOOP, SLIP LOOP and BEAT JUMP, a bit each in that order, 1 while down | candidate: pressed twice on each deck at the charting sitting of 2026-11-23, its bit rising exactly twice (re-read 2026-12-21), in the stock host's order |
| 7 | `pad` left | the eight pads, a bit each from pad 1, 1 while down | as 6 |
| 8, `0x01`, `0x02` | `loop_in`, `loop_out` left | LOOP IN and LOOP OUT, 1 while down | as 6 |
| 8, `0x04` | `four_beat` left | 4 BEAT, 1 while down | as 6 |
| 8, `0x10`, `0x20` | `call_next`, `call_previous` left | CUE/LOOP CALL, next and previous, 1 while down | as 6 |
| 8, `0x40`, `0x80` | `memory`, `delete` left | CUE/LOOP MEMORY and DELETE, 1 while down | as 6 |
| 9, `0x01` | `reloop` left | RELOOP/EXIT, 1 while down | as 6 |
| 9, `0x02` | `slip` left | SLIP, 1 while down | as 6 |
| 8, `0x08` | `tempo_range` left | TEMPO RANGE, 1 while down | as 6 |
| 9, `0x04` | `reverse` left, from analysis | REV, 1 while down: the left deck's, and byte 21's the right's. To be seen in a reply off the unit | as 6 |
| 9, `0x10`, `0x20`, `0x40` | known, bound to nothing | MASTER, BEAT SYNC and MASTER TEMPO, 1 while down | as 6 |
| 10, `0x01`, `0x02` | `search_forward`, `search_back` left | SEARCH forward and back, 1 while down; the right deck's in byte 22 | as 6 |
| 10, `0x04`, `0x08` | known, bound to nothing | TRACK SEARCH forward and back, 1 while down | as 6 |
| 10, `0x10` | known, bound to nothing | USB STOP, 1 while down | published: the stock host's table, not pressed at the sitting |
| 9, `0x08` | `jog_mode` left | JOG MODE (printed VINYL), 1 while down | candidate |
| 9, `0x80` | `tempo_reset` left | TEMPO RESET, 1 while down | candidate |
| 11, `0x01` | `shift` left | SHIFT, 1 while down | candidate |
| 12–13 | `vinyl_speed` right | as 0–1 | candidate |
| 14–15 | `tempo` right | as 2–3 | validated |
| 18–22 | the right deck's pad mode keys, pads, loop keys, 4 BEAT, TEMPO RANGE, CALL, MEMORY, DELETE, RELOOP/EXIT, SLIP, REVERSE, MASTER, BEAT SYNC, MASTER TEMPO, SEARCH, TRACK SEARCH and USB STOP | as 6 to 10 | as 6 to 10 |
| 21, `0x08` | `jog_mode` right | as 9 | candidate |
| 21, `0x80` | `tempo_reset` right | as 9 | candidate |
| 23, `0x01` | `shift` right | as 11 | candidate |
| 24, `0x01` | `standby` | the standby key, labelled REC (the light shared with REC), 1 while pressed, after 20 ms; a press is its 0 to 1 edge ([controls.md](controls.md), "Standby and wake") | read |
| 25, `0x01` | known, bound to nothing | one more key, which not known | read |
| 27 | the power switch | 1 on, 0 off; read by the driver, which keeps the machine on and turns it off (`board.links.power_switch_byte`) | validated |
| 28–29 | | `01 00` | read |
| 32–33 | the check | | |

The right deck's keys are each the left's byte plus 12. Bytes 2–5 and 14–17 are analogue
readings and 6–11 and 18–23 keys, 7 and 19 the eight pads of each deck; what of those no row
above names is unread. What the controls do with each key is [controls.md](controls.md), "The
pads and the rest of the cue and loop keys". No byte reports the mute, the supply or the
controller's state.

### Written

Nothing by the program: the power controller's frame is the driver's, and its fields, their
states and timers are the kernel's spec (xz-linux, `xz/docs/mculink/spec/power-controller.md`):
the two decks' light blocks (bytes 0–51, 52–103), the standby light (104 bit 0), a level for
the lights (105), the request to release the analogue mute (109 bit 0), the power-down
(111 = `53`). The controller opens its mute 2 s after the release is requested, and no
earlier than 10 s after it releases the machine's resets; nothing sent closes it again. It
ignores the lights for its first 7 s.

Under the locked kernel the program asks the driver by its outputs call on this node
(`Link.outputs`: `_IOW(0xd8, 1, int)`, 1 up, 0 down), which makes the driver send the stock
program's settled frame or the one with its lights dark. The dark-lights frame is "outputs
down" by name only: it darkens the lights and does not close the mute. The controls thread makes
the call ([machine.md](machine.md)). While no program asks, the
driver sends the lights dark and asks no release. The driver also composes the frame from the fields it is
given by its state call (`Link.erpSet`), which the charting probe uses and the program does
not yet.

The stock program's frame moves at its start only in byte 51 bit 0, a light of the left
deck's block, on and off every quarter second for some 5 s, then on.

## The mixer

### Read (56 bytes)

| Bytes | Field | Is | Standing |
|---:|---|---|---|
| 0, `0x80` | known, bound to nothing | standby prepared: the mixer has begun what a standby request asks | read |
| 0, `0x10` | known, bound to nothing | the mixer's test mode entered, its pattern in byte 1 bits 0–2 | read |
| 0, `0x08` | known, bound to nothing | the mixer idle, which permits the host to stand by by itself; 0 to 1 after its first reply | read |
| 16, `0x01` | `browse_open` | the key printed BROWSE, 1 while down | candidate |
| 16, `0x08` | `menu` | MENU, 1 while down | candidate |
| 17, `0x10` | `load` left | LOAD 1, 1 while down | validated |
| 17, `0x20` | `load` right | LOAD 2, 1 while down | validated |
| 17, `0x80` | `quantize` | DECK QUANTIZE, 1 while down | validated |
| 19, `0x01` | `browse_push` | the rotary selector pushed, 1 while down; bit 7 of the byte also moves for a moment at a push | candidate |
| 20–21 | `browse` | the rotary selector's counter, around `0x8000`, one a detent, rising clockwise | candidate |
| 24 | `on_air` left | channel 1's on-air flag, 1 when the mixer's own rule says the channel is on air: its fader past the curve's threshold, its EQ knobs, the crossfader and more (mixer.md), for the play meter ([controls.md](controls.md#the-play-meter)) | validated, with a fader moved alone |
| 25 | `on_air` right | channel 2's. It keeps no play from counting until it is validated | candidate |
| 26, 27 | | channels 3's and 4's | read |
| 52–53 | the check | | |

### Written (96 bytes), at each open

The frame the stock program settles on, as recorded with the unit's settings as they were,
with the seven validated settings written over it from the deck's (`mixer_frame.of`,
`Settings`; below, "The mixer's settings") and the buttons' level from the lights' value.
What else is known of its bytes is named in `mixer_frame.zig`, and its test holds the
recording to those names. Written by the owner of
the machine's state at the start, and by the controls thread again whenever a setting changes.

| Bytes | Name in the code | Written | Is | Standing |
|---:|---|---|---|---|
| 0, bit 7 | `standby` | 0 | the request to stand by. Not a pause or a mute: the mixer then shuts its USB side, says it is prepared, and some 80 ms later holds its sound processor in reset, which nothing releases but a power cycle. The kernel asks it at its power-off; the program never does | read |
| 0, bit 6 | `rearm` | 0 | a change from 0 to 1 re-arms the mixer's link; the stock host never sets it, nor does this program | read |
| 0, bit 5 | `startup` | 1 | the startup flag: the mixer starts its tasks once it is set and its own clock has run 7 s. It touches neither the sound processor nor the converters; clearing it later does nothing. The stock host sets it once its engine is up and never clears it | read |
| 0, bit 4 | `test_mode` | 0 | asks for the mixer's test mode | read |
| 1, bits 0–2, 3–4, 6, 7 | `host_at` | 0 | the test pattern; the host's port state; a computer's controller on channel 1, on channel 2 | read |
| 4, bit 0 | `Settings.eq_curve` | `equalizer` by default | EQUALIZER or ISOLATOR | validated |
| 4, bit 1 | `Settings.master_eq` | `master_out` by default | MASTER OUT, or MASTER OUT and BOOTH | validated |
| 4, bit 2 | `Settings.peak_limiter` | on by default | the peak limiter | validated |
| 4, bit 3 | `settings_at` | 1 | the microphones to the booth output too | read |
| 4, bit 4 | `settings_at` | 0 | one of two talkover modes, which is which not known | read |
| 4, bit 5 | `settings_at` | 1 | | read |
| 6, bits 0–1, 2–3 | `Settings.channel_fader_curve`, `crossfader_curve` | `curve2` by default | the channel faders' and the crossfader's curve: CURVE 1, 2, 3 as 0, 1, 2 | validated |
| 6, bits 4–5, 6–7 | `Settings.master_attenuator`, `booth_attenuator` | `db0` by default | the master's and the booth's attenuation, 0, −6, −12 dB as 0, 1, 2: the master's are the mixer's own −6 and −12 dB lines, not its converters | validated |
| 7, bits 0–1 | `levels_at` | 1 | the talkover's level, −24, −18, −12, −6 dB as 0 to 3 | read |
| 7, bits 4–5 | `levels_at` | 2 | the buttons' brightness, as sent | read |
| 7, bits 6–7 | `levels_at` | 2 | the FX quantize mode: the host's first mode is 2, its second 3 | read |
| 8–9 | `counter_at` | zero | the driver's; the mixer reads bytes 10–91 only from a frame whose counter moved | the driver's |
| 92–95 | | zero | the check, two zeros | the driver's |
| 2 bits 6–7, 4 bits 6–7, 5 bits 0–1, 7 bits 2–3 | | as recorded | a key's state and four utility settings whose meaning is not known | copied |
| 10–91 | | as recorded | the link's and beats' flags, four players' records (play state, BPM × 100, the slider's tempo at 2^20 its own speed), four channels' beats: [The mixer's settings](#the-mixers-settings) | copied |

No field of the frame mutes the mixer's converters.

At a stock cold start byte 33 is `0x10` in the first 49 frames and `00` after: bytes 32–35
are the second player's slider tempo, `0x00100000` its own speed, which the stock host sends
for a player it holds invalid. The program writes `00` there. With that, the stock start's
frame and this one differ only in the counter and the check.

## The jogs

Read by each deck's thread, never through the control map: [controls.md](controls.md), "The
jog's reply". Written by the controls thread, write-only, one frame each time the node is
writable, up to `config.control.jog_frames_a_tick` a tick: [jog-display.md](jog-display.md).
Nothing is written at an open.

## What a stock cold start sends

From a bus trace of the stock software's cold start with nothing touched. Against it, what this program writes:

| Link | The stock start | This program |
|---|---|---|
| all | zeros on every link from the driver's binding until the first frame | the same |
| `erp` | 116 bytes a transfer, the release of the mute asked in its first frame; byte 51 bit 0, a light, toggling for some 5 s; then the driver's settled frame byte for byte | nothing; the outputs call makes the driver send that frame |
| the panel's update port | one frame of twelve `a5`, from its first frame to its last, which the panel's firmware only echoes | nothing: not opened |
| `mixer` | the frame above with its counter from 1, the second player's tempo its own speed (byte 33 `0x10`) in the first 49 frames | that frame, the tempo 0 |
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
device named `TSC2007 Touchscreen` (`config.touch.name`). `TouchDevice` finds it by that name
through `os.input.findByName` (the first 32 input devices, as the supervisor finds its keys),
opened read-only and non-blocking, and reads up to 16 events a read. An input device takes any number of readers.

`touch.Decoder` keeps the last X, Y and pressure, since the input layer leaves out a value
equal to the last sent, and makes a report at each `SYN_REPORT`: held at raw X, Y and a
pressure, or lifted. A report at the greatest pressure (`config.touch.pressure_max`, 3300,
the device tree's `ti,max-rt`) is no report: the driver gives it with the plates apart. A
touch made only of such reports is no touch, and its lift is not told. `calibrate` puts a
raw reading on the panel's pixels by the measured line in `config.touch`, held to the
panel's edges.

## Counted

What is counted is the reader's and the link's: replies read, lost, malformed and unknown;
frames written; the decoder's `ok`, `bad_check` and `uncharted`. The controls
thread publishes the replies and frames written per link in its `Said`.

## The lights and the mixer's settings

Each jog drives PLAY, CUE, LOOP IN and LOOP OUT. The mixer accepts seven validated
settings. Check light patterns on the unit. Other routes remain proposed. The
field tables distinguish protocol readings from observations.

### Who drives which light

The inventory lists 191 lights: 77 LEDs, 48 pad colour channels (two decks, eight pads, red,
green, blue) and 66 meter segments. One is validated; 11 have an address from the schematic
alone; the rest have none. They are reached by five routes.

| Route | Lights | What is known |
|---|---|---|
| The SoC's GPIO lines | twelve key lights | Under this program's kernel each is an LED device, `/sys/class/leds/xz:<name>/brightness` (0 off; `gpio-leds` in xz-linux's tree, active high, off at boot): `quantize`, `usb2`, `usb1`, `midi`, `rekordbox`, `browse`, `taglist`, `info`, `menu`, `enc-illumi` (the rotary selector's light), `load1`, `load2`. The stock program writes them through its own driver, `/dev/gpiodrv`, one byte at the file offset of the global line. DECK QUANTIZE is line 158, validated (1 lit). The others are source only, their visible polarity not seen: USB2 159, USB1 160, MIDI 161, rekordbox 162, BROWSE 163, TAG LIST 164, INFO 165, MENU 112, the rotary selector's light 114, LOAD 1 115, LOAD 2 116. The stock program writes all twelve every cycle, about every 20 ms, beside its erp and panel frames. At rest it holds 114, 115 and 116 at 1 and the rest at 0; MENU is 1 in the utility menu |
| A jog's frame | PLAY, CUE, LOOP IN, LOOP OUT and the ring light of that deck; its buttons', its display's and its ring's brightness | header byte 6 bits 0 to 3 the PLAY, CUE, LOOP IN and LOOP OUT lights; byte 7 bit 0 the ring light (lit only with byte 5's low nibble not 0); byte 4 low nibble the buttons' brightness less one; byte 5 the display's brightness less one and the ring's; byte 7 bit 7 the backlight's gate (read: xz-linux, `xz/docs/mculink/spec/jog.md`) |
| The power controller's frame | the deck and pad lights: the pads' colours and modes (HOT CUE, BEAT LOOP, SLIP LOOP, BEAT JUMP), loop in, loop out, reloop, 4 BEAT, SLIP, REVERSE, VINYL, SYNC, MASTER, MASTER TEMPO, TEMPO RESET, and the wake light | bytes 0–51 are deck 1's lights and 52–103 deck 2's (read): in each, 48 levels, one a light (the pads and the grid of lights), then byte 49 eight on/off lights, byte 51 bit 0 one more; 104 bit 0 the standby light; 105 a level for the lights. Which light each level and flag is, is not charted. The driver composes this frame from fields; the lights are asked of it, never written to the node (the kernel's spec, power-controller.md). The controller lights everything itself for its first 7 s |
| The mixer's frame | none charted | byte 7 bits 4–5 are the buttons' brightness less one (read), agreeing with the jogs' byte 4. The mixer section's lights (each channel's CUE, SOUND COLOR FX, BEAT FX, MIC, talkover, feedback, MASTER CUE, MASTER CLIP, every meter segment) move with no byte the SoC writes: their own microcontrollers drive them, or the link between the mixer's and the panel's, which the SoC does not see. Not known |

USB 1's and USB 2's access lights have no known route.

The program drives each jog's PLAY, CUE, LOOP IN and LOOP OUT, in its byte 6, by the
patterns below ([jog-display.md](jog-display.md)). The key lights stay off as the kernel leaves
them; the power controller is sent the driver's recorded frame, whose light blocks are the
stock program's at rest; no GPIO line is written.

### The lights module

`src/deck/lights/` is the one place the program says what a light it sets shows. Its value
(`lights.Lights`) is the controls thread's, which is its one writer: each deck's view is
handed in as it is seen at a tick, and the stop's dark once. It says what each carrier is
sent, and the code that makes a carrier's bytes takes the lights from it and holds none of
its own. The power controller's lights are not set light by light: the outputs call lights
and darkens them whole, and is the machine's ([machine.md](machine.md), "The stop").

| Carrier | What the value says | Where it is written |
|---|---|---|
| A jog's frame | `jogAt`: the four key lights by Core's rule, the ring and Vinyl lights, the backlight's gate, and the three levels (`lights/jog.zig`) | `links/jog_display.zig`, `frame`, header bytes 4 to 7 |
| The mixer's frame | `mixerButtons`: the buttons' level | `links/mixer_frame.zig`, `of`, byte 7 bits 4 and 5, in every frame the mixer is written |
| The power controller's frame | no light of it: `lights/deck_block.zig` holds a deck's block's layout and its dark, which the charting probe sets lights by | by the driver, from the outputs call: the running frame and the wound-down one |
| The panel's backlight | dark, by the word the controls thread publishes (`Controls.Said.dark`) | `lights/Backlight.zig`, held and written by the draw thread, which orders the light with the frames it gives |
| The SoC's twelve lines | nothing | not written |

The levels are `config.lights.levels`; the blinks' times are `config.lights.blinks`; the
backlight's files and its default are `config.lights.panel`. Dark turns every jog's key
lights, ring and Vinyl lights and backlight's gate off, whatever its deck does, and is not
undone; the power controller's lights go dark at the stop's next step. The jog's own
standby (its header's byte 0 bit 7) is not a light and no caller of the module can set it.

### The patterns

What the stock program does with PLAY and CUE, read from a jog's byte 6 against its display's
transport byte (`20261118-jog-display-capture/jog-cue-buttons-04`, `20261117-jog-display-capture/jog-left-heat-01`).
Candidate: each state seen once or twice, with no look at the lights themselves.

| The deck | PLAY (bit 0) | CUE (bit 1) | LOOP IN (bit 2) |
|---|---|---|---|
| no track | off | off | on |
| a track loading | on | off | blinking, about 0.3 s |
| stopped at its cue | blinking, 0.5 s on and 0.5 s off | on | on |
| playing | on | on | on |
| stopped elsewhere | blinking, 1 Hz | blinking, 2 Hz | on |
| a cue just set or returned to | as its state | as its state | blinking, about 0.3 s, for about 1.5 s |

LOOP OUT (bit 3) is on in every state seen. The stock program toggles the bits itself, on its own clock: the blink is not the jog's. The
two decks' blinks are not in phase. Other blinks seen: USB1 at 0.25 s through a start; the
rotary selector's light at about 0.12 s for 2 s after a setting is saved; LOAD 1 at about
0.3 s while its track loads.

Built for the jogs: each light shows these patterns from the deck's report (its view: its
transport, and whether it stands on its cue point) and its lane (loading), worked out by
core's `deck.lights` (its spec, "A deck's lights", which carries each row's source as this
table does) and written in the jog's byte 6 by the controls thread with each frame
(`lights/root.zig`, `jogAt`). The lights' value holds one rule state a deck and no rule.
A blink begins lit when its state begins, so the two
decks' blinks fall in phase only by chance, as the stock program's do not. The blink times
are `config.lights.blinks`, the one place they are written: core has no default. "A cue
just set or returned to" is the deck stopped on its cue point from playing or from
elsewhere, or the same track's cue point moved, by a frame or more.

### Proposed: the loop's lights

Built, for physical verification: no capture has a loop played, so these are a
choice, not the stock program's. On a deck that holds a track, from its report's loop
(`Report.view.loop.state`), each blink begun lit when the loop's state begins:

| The loop | LOOP IN (bit 2) | LOOP OUT (bit 3) |
|---|---|---|
| none, or set and not played round | as the patterns above | on |
| started: IN set, OUT not yet | blinking, `loop_in_ms` | on |
| played round | blinking, `looping_ms` | blinking with LOOP IN |

An empty or loading deck's lights are as above, whatever its loop. PLAY and CUE are as
above in every case.

Proposed, not built: the key lights by the same thread on the GPIO lines. The patterns are
data (below, "Where the line falls"); the bits are this file's.

### Proposed: the pads' and the keys' lights

Not built, and not this program's alone. The pads' lights and colours, the pad mode keys'
lights and RELOOP/EXIT's, 4 BEAT's, CALL's, MEMORY's and DELETE's are in the power
controller's frame, which the kernel's driver makes from fields and takes from no program
("Who drives which light"). Which byte each is, is not charted ("What only a sitting at the
unit can chart", steps 3 and 4). So, in order:

1. The sitting's steps 3 and 4: the frame against each pad's colour and each key's light.
2. The kernel's driver gives a deck's lights as fields a program sets (its link spec,
   `power-controller.md`): a level a key, a colour a pad. That is the kernel's project's
   part of the cue and loop plan ([engine.md](engine.md#the-plan-from-here)), with a kernel
   build `kernel.lock` then moves to.
3. Here, the patterns from the deck's state, as the jog's four keys are today
   (`lights/root.zig`): a pad lit where its point is set, in the point's colour once a
   point has one; the mode key of the deck's pad mode lit; RELOOP/EXIT lit while a loop is
   set, blinking with LOOP IN while it plays; 4 BEAT lit while the loop that plays is a beat
   loop.

Until then the pads are dark under this program, and the screen says the pad mode and which
points are set ([screen.md](screen.md), "Marks").

QUANTIZE's light is not in that frame: it is a line of the SoC's, an LED device of the
kernel's. The controls thread writes it from the level `quantize`, through `os`, with the
plan's quantize step.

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
| 4, bit 3 | microphone to the booth | set at rest | read |
| 4, bit 4 | talkover mode | an enumeration, labels not known | read |
| 4, bit 5 | headphones in stereo | set at rest | read |
| 7, bits 0–1 | talkover level | 0–3 = −24, −18, −12, −6 dB; −18 at rest | read |
| 7, bits 4–5 | the buttons' brightness less one | 2 at rest | read |
| 7, bits 6–7 | FX quantize | an enumeration, labels not known | read |
| 0, bits 7, 5, 4; 1 | standby, startup, test mode; the test pattern, port state, a computer's controller | as [Written](#written-96-bytes-at-each-open) | read |
| 2 bits 6–7, 4 bits 6–7, 5 bits 0–1, 7 bits 2–3 | a key's state and four utility settings, not known | | read |
| 11, bits 4–7 and 0–3 | which players' records are valid; a new beat of each | `30` at rest: players 1 and 2 | read |
| 12–59 | four players' records, 12 bytes each: play state, BPM × 100, the slider's tempo (1,048,576 its own speed), each a big-endian word | a loaded 83 BPM track read `8000206c`, the top bit a flag not known; an empty player's BPM `7fffffff` | read; seen filling at a load |
| 60–91 | four beat records, 8 bytes each: BPM and a time whose unit is not known; zero but at a new beat | | read |

Each validated setting moved in its bits within 2 ms of the utility menu's encoder being
turned, and nothing else moved; the mixer echoes nothing. Byte 33, `0x10` early in a stock start,
is the second player's tempo word: its own speed.

The seven validated settings are configurable. Core's settings table defines them (rows `mixer.*`, one for the
machine, their options in `mixer_frame`'s enums' order); they are kept in `deck.conf`, shown
and stepped in the menu's MIXER tab ([screen.md](screen.md)), held in the controls' step
(`State.mixer`), and written in the mixer's frame (`mixer_frame.of`), which the controls
thread writes again whenever one changes: one write, which the driver then repeats. The rest
of the frame stays copied. Not seen at the unit under this program.

Proposed, not built: the players' and the beat records written with what each deck reports
once BEAT FX or the mixer's sync needs them. Until then they stay as at rest. To settle
before they are: based on analysis of the stock firmware, the mixer hands a flagged beat
record to its quantize task on every frame whose counter moved, and the driver moves the
counter on every transfer while a file is open for writing on the node, as the deck's
is, so a flagged record would be handed over again at the link's rate. The flag has to go out on one transfer only.

### Proposed: the rest of the mixer's settings

The stock utility menu's MIXER group has fifteen settings: the seven above and eight more.
None of the eight has been seen moving on the unit, and nothing has run the mixer's firmware:
their bits follow the host and mixer firmware. The values come from the service manual
and match the captured idle frame. Verify each field independently on the unit.

| Setting | Bytes | Values, the first sent as 0 | At rest | Standing |
|---|---:|---|---|---|
| microphone out to booth | 4, bit 3 | off, on | on | read |
| talkover mode | 4, bit 4 | ADVANCED, NORMAL | ADVANCED | read; which value is which from the menu at rest |
| headphones | 4, bit 5 | MONO SPLIT, STEREO | STEREO | read |
| talkover level | 7, bits 0–1 | −24, −18, −12, −6 dB | −18 dB | read |
| USB output level | 7, bits 2–3 | −19, −15, −10, −5 dB | −19 dB | read as the host's setting 140; paired with the menu's row by its four values, in order, and its value at rest |
| CH3 control tone, CH4 control tone | 4, bits 6, 7 | PHONO, LINE | PHONO | inferred: the host's settings 141 and 142, two one-bit fields in the menu's order; the mixer's firmware stores them and no reader of them was found |
| mixer MIDI message | not known | ON, OFF | | not paired: the field left, byte 5 bits 0–1 (the host's setting 143, 1 at rest), takes three values against the menu's two |

Also in the frame and not in the menu's MIXER group: the pads' and buttons' brightness (byte
7 bits 4–5, 1 to 4 sent less one; the menu's GENERAL group) and FX quantize (byte 7 bits
6–7). Neither is a row of the MIXER tab until their behavior is specified.

The build, in two parts.

1. The first five rows of the table. Core's settings table gains a row each, asked of core's
   session (`mixer.mic_to_booth`, a boolean, on; `mixer.talkover_mode`, `advanced` or
   `normal`; `mixer.talkover_level`, four choices, the second by default; `mixer.headphones`,
   `mono_split` or `stereo`, the second by default; `mixer.usb_output_level`, four choices,
   the first by default), and `build.zig.zon` takes that Core commit in the commit that adopts them. The controls
   line is told the rows, since it moves `control/settings.zig`'s meaning into core.
   `mixer_frame.Settings` gains the five fields, their enums in core's options' order, and
   `of` writes byte 4 bits 3 to 5 and byte 7 bits 0 to 3; its tests hold that the defaults
   still make the frame as recorded and that each setting moves its own bits alone.
   `disk/preferences.zig` maps the five keys to `deck.conf` with the same compile-time check
   as the seven ([files.md](files.md)'s table of keys follows). The step's `stepMixer` and
   the menu's `MixerRow` gain the rows, after the seven, twelve in all, which fit the tab
   unscrolled (fifteen do); [screen.md](screen.md)'s rows table gains `MIC TO BOOTH`,
   `TALKOVER MODE`, `TALKOVER LEVEL`, `HEADPHONES` and `USB OUT LEVEL`. Beyond `fmt`,
   `build` and `test`: the areas `links`, `far` and `display`.
2. The control tones, built as inferred if unverified controls are acceptable; the
   mixer MIDI message once a capture of the stock utility menu, each setting stepped through
   its values (below, step 6 of the sitting), shows which bits it moves. What that capture
   shows of the host's settings 140 to 143 is also told to the kernel's session, whose spec
   lists them as unpaired.

At the unit, under this program: each new row stepped and heard. The talkover, the
microphone to the booth and the headphones are heard directly; the USB output level needs a
computer on the USB-B port.

### Where the line falls with zlktr-core

What a second controller or the desktop needs goes to core, as data a board fills in; the
bytes stay here (the board, "What moves to core").

| In zlktr-core | Here |
|---|---|
| The mixer's settings as rows of `settings.zig`: names, kinds and values (`mixer.channel_fader_curve`, a choice of `curve1`, `curve2`, `curve3`; `mixer.master_attenuator`, `0db`, `minus6db`, `minus12db`; `mixer.peak_limiter`, on or off; and the rest above), scope one, class user | which bits of the mixer's frame each setting is, and the frame |
| The light patterns: a deck's state to each light's mode (off, on, or blinking with its period and duty), and the mode at a time; pure, the time handed in | which bit of which frame, or which GPIO line, is each light; the clock; the writes |
| The lights' names (PLAY, CUE, the jog's light, LOAD, the key lights) as a fixed list | each light's route on this unit |

The line: core answers "what does PLAY show now", and this program answers "which byte lights
PLAY on an XDJ-XZ". The settings' table goes to core's `settings.zig` beside `jog.display`;
the patterns arrive as a plan on a branch of core first (core's `docs/design.md`).

### What only a sitting at the unit can chart

Under the stock software, with every link and every GPIO write captured, the unit's controller
driving; record the observed lights after each step. Each is a capture of its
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

With the charting probe alone (`src/probes/links-chart/`; [unit.md](../../../unit.md), "The
lights"): a deck's light block, the jogs' three levels and the mixer's, one thing set a step.

Under this program, with the charting probe:

- Each of the eleven source-only GPIO lines written 1 and then 0 by a probe, recording
  what lights, which gives their polarity.
- CH1's fader, then CH2's, each raised from its bottom stop and lowered back three times,
  alone, then again in the other order: the mixer's reply bytes 24 and 25, and how far up the
  travel each becomes 1. This is the held-out repeat CH2's row lacks, and what a control
  reading "the channel's fader is up" stands on.

## Tests

| Test | Shows |
|---|---|
| `record.zig`, `control_map.zig`, `mixer_frame.zig`, `touch.zig`, `Link.zig` (pure) | a read's layout and states; every control at its byte and bit, held to a table written out apart from the map, told alone when it moves, no two rows on one bit, a reply off the unit witnessing the sliders; the mixer's frame as recorded, held to its names, its counter and check left zero for the driver; the touch decoder and the line |
| `src/deck/lights/root.zig`, `deck_block.zig`, `Backlight.zig` (pure) | a deck walked through its states with its jog's byte 6 written out at each: each pattern of the rule, a cue marked beside a loop, a load on a deck that holds a track, and each blink counted from when its state began; each jog its own deck's lights; dark, whatever the deck does, with the levels sent as they are; the levels the configuration's; the dark block; the backlight's default share |
| `tests/machine/links/link_test.zig` (`links`) | the driver as the program meets it, with no far end: an open's state and reply, the outputs call, one reader, a write-only open beside a reader, the mixer's first frame taken and answered, a node unbound and bound again |
| `tests/machine/far/links_test.zig` (`far`) | with the runner at the far end: a mixer reply told once, a slider moved as a tempo change, a jog's replies read in order with a display frame written beside |
| `tests/machine/far/touch_test.zig` (`far`) | a touch at the far end as held, moved and lifted reports |
| `tests/machine/far/chart_test.zig` (`far`) | the charting probe's lines; a step of each of its walks as the frame that link is sent |
| `src/probes/links-chart/lights.zig` (pure) | every step of every walk changes the one thing it says, and a walk's end is the rest |

## Open

- The jog's standby (header byte 0 bit 7) is one way, until the jog's reset: it is a named
  setting nothing in the program sets.
- `Link.Use.read` is reached only by tests: the deck's thread opens
  its jog's node itself, and nothing in the program asks the outputs' state.
- `Reader.next` loops without a count on malformed records.
- Physically verify the seven configurable mixer fields in the MIXER tab.
- The rows marked candidate have had no held-out repeat; which stop of VINYL SPEED ADJUST
  reads 0 is not recorded.
- The touch decoder's reading of a release at the greatest pressure has not been seen on the
  unit.
- Check the physical light patterns. One route is validated (DECK QUANTIZE on
  GPIO 158); PLAY and CUE in a jog's byte 6 are candidates; the power controller's light
  blocks are not charted light by light; the mixer section's lights and the USB access lights
  have no known route.
- The power controller's lights and the standby light are the driver's fields
  (`Link.erpSet`). The charting probe sets them; the program does not yet, and asks by the
  outputs call.
- The mixer's standby, startup and test bits, and the reply's standby prepared, are read from
  the stock host's code and not tried on the unit. The program never asks standby; when it
  does, only before a power-down.
- The jogs' fields are not yet restated from the kernel's spec, whose
  files for them are being written.
- The mixer's settings beyond the seven validated ones, and the players' and beat records, are
  meanings read from the stock software, never seen moving but at a load.
