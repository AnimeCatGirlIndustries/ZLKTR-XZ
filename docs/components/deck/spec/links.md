# The links

The control surface's microcontrollers this program talks to (the erp controller, the mixer
and the two jogs), each behind a node of the kernel's link driver, and the touch controller
behind an input device: what this program reads and writes on each, byte by byte, and who
opens what. The panel's microcontroller has a port from the SoC for its firmware's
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
| `src/board/links.zig` | the table of links (`Id`, node, read and write lengths, pacing, label), `check`, `stamp`, `power_switch_byte`, `max_read`, `max_write`, a deck's jog link and a jog link's deck (`jogOf`, `deckOf`) |
| `src/devices/links/record.zig` | one read of a node as a `Record`: a reply (`Frame`) or the device's `State` |
| `src/devices/links/Reader.zig` | reading a node: `next`, and what is counted of the reads |
| `src/devices/links/Link.zig` | a node owned: `open` by its `Use`, `next`, `write`, `close`, the erp controller's state call and what the driver holds of the mute |
| `src/devices/links/mixer_frame.zig` | the mixer's frame made from its fields (`of`) |
| `src/devices/links/hex.zig` | a recorded frame or reply written as hexadecimal, as its bytes |
| `src/devices/links/control_map.zig` | which bytes of the erp controller's and the mixer's replies are which control (`map`), and the decoder that tells their changes |
| `src/devices/links/jog_display.zig` | a jog's display frame ([jog-display.md](jog-display.md)) |
| `src/deck/lights/root.zig` | the lights' value: what each light shows ("The lights module") |
| `src/devices/lights/` | what carries a light, and how it is given: a jog's header, the erp controller's state and a deck's block of it, the SoC's lines, the panel's backlight |
| `src/board/lights.zig` | the twelve lights on the SoC's own lines: each one's LED device and its file |
| `src/devices/links/touch.zig` | the touch controller's input events as reports, a report as a pixel of the panel. The events' layout and codes are `os.input`'s |
| `src/devices/links/pointer.zig` | a pointing device's input events as reports (`Decoder`, `Report`), and the motion summed between the motions sent on (`Summed`) |
| `src/devices/links/keyboard.zig` | a keyboard's input events as reports (`Decoder`, `Report`): the kernel's key codes as core's keys and modifiers, and which node is a keyboard (`isKeyboard`) |
| `src/devices/links/event_node.zig` | an input device's event node (`Device`, of one of the three kinds above): its descriptor taken once the node is open, read through its kind's decoder, a loss passed over, closed |
| `src/devices/links/InputDevices.zig` | the touch device, the pointing devices and the keyboards together, for the one thread that reads them on its ring: found by the kernel's device events, a slot each, opened, read and closed; what they say is given the owner through calls of its own ([controls.md](controls.md), "Input devices found") |
| `src/os/input.zig` | the kernel's input interface: a device found by its name; an event's layout and codes; the relative axes and the keys a node has and the rule that makes it a pointer; a node's number from a device event's name; a node's path and how it is opened, its clock, the levels of its keys, buttons and absolute axes |
| `src/os/uring.zig` | a thread's ring: its wait, polls taken back, and an open and a close made by the ring's worker (`openAside`, `closeAside`) |
| `src/deck/threads/Controls.zig` | the thread that opens the erp controller's and the mixer's links to read and write, each jog's to write, and that owns the input devices (`InputDevices`) and gives the step what they say |
| `src/deck/threads/deck.zig` | each deck's thread, which opens its own jog's node to read ([controls.md](controls.md)) |
| `src/deck/config.zig` | `touch` (the device's name, the line to the panel's pixels, the greatest pressure), `control.records_a_wake`, `control.input_devices` (the pointing devices and keyboards open, being opened or being closed at once) |
| `src/probes/links-chart/` | a probe, not part of the program: every link opened and each changed byte said as a line, for charting at the unit |

## Standing

Every byte below has one of these.

| Standing | Means |
|---|---|
| validated | stated from the firmware analysis, or a setting seen to move alone, and confirmed on the unit in repeated, isolated runs |
| seen | stated from the firmware analysis and seen on the unit in one run |
| read | stated from the firmware analysis: the controller's own code says where the bit or byte comes from or what it does with it, and where the stock host reads or sends it, its code names it. A part that is inferred is said so in its row. Not yet seen on the unit. The kernel's mculink spec states the controllers' side (xz-linux, `xz/docs/mculink/spec/`) |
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
| `erp` | `/dev/mcu-erp` | 36 | 116 | polled | the controls thread: read, and the state call |
| `mixer` | `/dev/mcu-mixer` | 56 | 96 | gated | the controls thread: read and write |
| `jog-l`, `jog-r` | `/dev/mcu-jog-l`, `/dev/mcu-jog-r` | 24 | 148 | gated | its deck's thread, read; the controls thread, write-only |

### One read: a record

A read gives one record: a 16-byte header, little endian (the monotonic time of the reply in
nanoseconds, its number, the payload's length, the kind), then the payload (`record.zig`).

| Kind | Payload | Means |
|---|---|---|
| 0, a frame | the reply, the link's read length, its check included | the device's reply, numbered: a gap in the numbers is replies the reader was too slow for |
| 1, a state | 4 bytes: answering or not, why, two zeros | `answering`, or `not_answering` with a reason: 2 the transfer failed. Reason 1 is reserved and not sent: a ready line that stays away produces no record, the written frame keeps waiting and the node is not writable until it goes. A deck takes any `not_answering` on its jog as the link lost |

Anything else is `malformed`; a kind not known is passed over and counted `unknown`.

`not_answering` is a fault of the SoC's own transfer, told at the first that fails, and
`answering` comes with the next that works. The two are told as neither where nothing was read
in between. A controller that is dead or held in reset while the bus works gives no record, and
its link stays `answering`:

| Link | What a dead controller looks like |
|---|---|
| `erp` | its replies fail their check, are counted by the driver (`bad-check` in the node's `stats`) and are not given |
| `mixer`, the jogs | no ready line, so no transfer: the same as at rest. A line that stays asserted gives a transfer every 500 ms, which the driver counts as stalled |

When such a controller is back, its next good reply is given only where it differs from the
last one given.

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

## The erp controller

The decks' and power controller. Based on analysis of its firmware it scans both decks'
keys, pads and sliders and lights both decks, and it switches the supply, holds the resets,
times the mute and takes the standby request. Its node, its calls and every identifier are
`erp`, the schematic's name for its nets.

### Read (36 bytes)

| Bytes | Field | Is | Standing |
|---:|---|---|---|
| 0–1 | `vinyl_speed` left | VINYL SPEED ADJUST: 10 bits, high byte first, 0 to 1,023, the last ten steps at each end held to the end, a change of 4 or less not told. The controller does not invert it: 0 at the end of its track that meets ground, which the drawing puts anticlockwise | seen: turned to each stop and back; which stop read 0 was not recorded |
| 2–3 | `tempo` left | the TEMPO slider: sixteen samples summed, 0 to 16,368, high byte first, a change of 24 or less not told; larger towards the top | validated |
| 4–5 | known, bound to nothing | a trimmer beside the slider, in the slider's scale and near its middle: not a control. That it is there to null the slider's centre is inferred from the drawing's mark | read |
| 6, `0x01` to `0x08` | `pad_mode` left | the pad mode keys, HOT CUE, BEAT LOOP, SLIP LOOP and BEAT JUMP, a bit each in that order, 1 while down. One resistor ladder: one key is told at a time, HOT CUE before the others, a new key after about 3 ms and none after about 13 ms | seen: pressed twice on each deck at the sitting of 2026-11-23, its bit rising exactly twice |
| 7 | `pad` left | the eight pads, a bit each from pad 1, 1 while down: down above 838 of 1,023 of the pad's sensor and up below 155, after 1.5 ms and 21 ms. There is no measure of how hard | as 6 |
| 8, `0x01`, `0x02` | `loop_in`, `loop_out` left | LOOP IN and LOOP OUT, 1 while down | as 6 |
| 8, `0x04` | `four_beat` left | 4 BEAT, 1 while down | as 6 |
| 8, `0x08` | `tempo_range` left | TEMPO RANGE, 1 while down | as 6 |
| 8, `0x10`, `0x20` | `call_next`, `call_previous` left | CUE/LOOP CALL, next and previous, 1 while down | as 6 |
| 8, `0x40`, `0x80` | `memory`, `delete` left | CUE/LOOP MEMORY and DELETE, 1 while down | as 6 |
| 9, `0x01` | `reloop` left | RELOOP/EXIT, 1 while down | as 6 |
| 9, `0x02` | `slip` left | SLIP, 1 while down | as 6 |
| 9, `0x04` | `reverse` left | REV, 1 while down | as 6 |
| 9, `0x08` | `jog_mode` left | JOG MODE (printed VINYL), 1 while down | as 6 |
| 9, `0x10`, `0x20`, `0x40` | known, bound to nothing | MASTER, BEAT SYNC and MASTER TEMPO, 1 while down | as 6 |
| 9, `0x80` | `tempo_reset` left | TEMPO RESET, 1 while down | as 6 |
| 10, `0x01`, `0x02` | `search_forward`, `search_back` left | SEARCH forward and back, 1 while down | as 6 |
| 10, `0x04`, `0x08` | known, bound to nothing | TRACK SEARCH forward and back, 1 while down | as 6 |
| 10, `0x10` | `usb_stop` USB 1 | USB1 STOP, 1 while down: a key of the right deck's board, told in the left deck's byte | read |
| 11, `0x01` | `shift` left | SHIFT, 1 while down | as 6 |
| 12–23 | the right deck's | each the left's byte plus 12; byte 22 `0x10` is USB2 STOP | as the left's |
| 24, `0x01` | `standby` | the standby key, printed REC/WAKE: 1 from a quarter of a millisecond after it goes down until 20 ms after it comes up; a press is its 0 to 1 edge ([controls.md](controls.md), "Standby and wake") | seen: pressed with SHIFT under this program; its times read |
| 25, `0x01` | known, bound to nothing | TRACK MARK, a key of the right deck's board, 1 while down | read |
| 27, `0x01` | the power switch | 1 on, 0 off; read by the driver, which keeps the machine on and turns it off (`board.links.power_switch_byte`) | validated |
| 28–29 | | `01 00` | read |
| 32–33 | the check | | |

A key of the grid (bytes 8 to 11 and their right deck's) is told down after two scans,
1 to 2 ms, and up after 21, about 20 ms. No other bit of the reply is ever set: byte 6 bits
4 to 7, 10 bits 5 to 7, 11 bits 1 to 7, 24 and 25 bits 1 to 7, and byte 26 are 0, so there
is no key behind them. What the controls do with each key is [controls.md](controls.md),
"The pads and the rest of the cue and loop keys". No byte reports the mute, the supply or
the controller's state.

### Written

Nothing by the program: the erp controller's frame is the driver's, and its fields, their
states and timers are the kernel's spec (xz-linux, `xz/docs/mculink/spec/power-controller.md`):
the two decks' light blocks (bytes 0–51, 52–103), the standby light (104 bit 0), a level for
the lights (105), the request to release the analogue mute (109 bit 0), the power-down
(111 = `53`). The controller opens its mute 2 s after the release is requested, and no
earlier than 10 s after it releases the machine's resets; nothing sent closes it again. It
ignores the lights for its first 7 s.

The driver composes the frame from the fields a program gives it by its state call on this
node (`Link.erpSet`, `_IOW(0xd8, 3, struct mculink_erp_state)`): both decks' light blocks,
the request to release the mute and the standby light, every field at once. The call
returns at once, the driver sends the state from its next transfer, and a state given
before the last has gone out replaces it. The controls thread makes the call whenever the
state it is to stand differs from the one the driver last took: each deck's lights as the
lights' value says them ("The lights module"), and the release as the machine's owner asks
it ([machine.md](machine.md)). While no program holds the node the driver asks no release; a
node opened again is given the state afresh. The program reads the state the driver holds once,
before it gives its first (`Link.erpHeld`, `_IOR(0xd8, 4, struct mculink_erp_state)`): what its
lights rise from. It does not use the driver's mute call (`_IOW(0xd8, 1, int)`), which lights the stock program's
settled lights for a holder that has set none. The charting probe sets lights by the same
state call.

The stock program's frame moves at its start only in byte 51 bit 0, the USB1 STOP light,
on and off every quarter second for some 5 s, then on.

### The erp controller's lights

Based on the firmware analysis: the controller's own code, which says what each byte of
the frame drives, and the stock host's builder of the frame, which names each light, agree.
`src/devices/lights/deck_block.zig` holds the layout and its tests hold these bytes. Every row
is read and none has been looked at on the unit.

A deck's block is 52 bytes, deck 1's at the frame's 0 to 51 and deck 2's at 52 to 103.

| Bytes of the block | Light | Is |
|---:|---|---|
| 0–3, 4–7, 8–11, 12–15 | the pad mode keys: HOT CUE, BEAT LOOP, SLIP LOOP, BEAT JUMP | a colour light each: red, green, blue, then a flag |
| 16–19 … 44–47 | pads 1 to 8 | the same four bytes each |
| 48, 50 | | not read |
| 49 | RELOOP, SLIP, REV, VINYL, MASTER, SYNC, MASTER TEMPO, TEMPO RESET, bit 0 to bit 7 | on or off; the order of the keys in the reply's byte 9 |
| 51, bit 0 | a USB STOP light | USB1 STOP in deck 1's block, USB2 STOP in deck 2's; both lights are on the right deck's board. The other bits are not read |

A colour is the time it is on in the controller's own cycle of 90 ticks (about 11 ms), not
a level it scales: red and green are full at 30, a pad's blue at 90, a pad mode key's blue
at 30, and a greater value is the same as full. Every colour full, 30, 30, 90, is not
white: the three colours are not equally bright for a count, and the counts that show
white are 21, 30, 33 ("The colours' counts"). The flag, any
value but 0, dims the light by taking its full current away; a light not lit is sent as
colours 0 with the flag 1, which is the dark block. A colour changes at the controller's
next cycle; a key light within a millisecond. Which of a light's three lines is red, green
or blue is traced on the drawings to the light's pins for one of the eight groups of lines
(BEAT JUMP's with pads 4 and 8); for the others it is inferred from the same parts' values,
and the host's colour table is in the same order. The flag leaves a lesser current through
a resistor for each colour; for a pad's blue the drawing marks those parts not fitted, so
the flag is inferred not to dim a pad's blue, and the stock host divides a dim pad's blue
by 20 itself. Beside the flag it divides each count of a dim pad mode key by 5.

The rest of the frame's lights: byte 104 bit 0 is the REC/WAKE light, 1 lit. Byte 105 bits
7 and 6 are a level for the eight key lights of byte 49 and nothing else: 0 and 1 light
them in 11 scans of 21, about half, and 2 and 3 in every scan; the pads, the USB STOP
lights and REC do not change with it. The stock host sends its pad and button brightness
setting, 1 to 4, less one; the driver sends 2. Byte 108 is the controller's own: 1 puts
every light out and 2 lights every one, whatever else the frame says; the stock host sends
them in its display test, with the mixer's and the jogs' test patterns 1 and 2; the driver
sends 0 and has no field for it. Bytes 49, 104 and 105 are applied when they differ from
the value the controller last applied; the colours are copied from every frame.

What the controller does by itself, which a look at the lights will show:

- For its first 7 s it lights everything, in colours of its own, and takes no light from
  a frame. It then dims the pads and the mode keys and leaves VINYL alone lit until the
  next frame it takes, which sets every light: a byte 49 of 0 is a change from what it
  holds then, so VINYL goes out.
- Running, REV, VINYL, SYNC and MASTER glimmer one scan in 21 whatever is sent.
- After those 7 s, and after byte 108's 1 or 2, it holds the REC light's bit as 1 with the
  light out: a first 1 is then not applied until a 0 has been sent. The driver sends 0
  while no program sets the light, so under it a 1 is always a change.
- With the power switch off and the machine not yet down, every light is out but the USB
  STOP lights, which the frame still sets.

No frame of any controller has a blink, a fade or a pattern: a blink is the program turning
a bit on and off. There is no light of 4 BEAT, CUE/LOOP CALL, MEMORY, DELETE, TEMPO RANGE,
SEARCH, TRACK SEARCH or SHIFT in any frame.

## The mixer

### Read (56 bytes)

| Bytes | Field | Is | Standing |
|---:|---|---|---|
| 0, `0x80` | known, bound to nothing | standby prepared: the mixer has begun what a standby request asks | read |
| 0, `0x10` | known, bound to nothing | the mixer's test mode entered, its pattern in byte 1 bits 0–2 | read |
| 0, `0x08` | known, bound to nothing | the mixer idle, which permits the host to stand by by itself; 0 to 1 after its first reply | read |
| 0, `0x40`; 1, `0x07` | known, bound to nothing | the frame's byte 0 bit 6 echoed; the test pattern's number | read |
| 8, `0x3f` | known, bound to nothing | the CH3, the CH4 and the AUX input selectors, two bits each from bit 0, from the panel's controller. A channel's: 0 LINE, 1 the computer's (USB), 2 PHONO. AUX's: 0 LINE, 1 OFF, 2 PORTABLE. That 3 is not made is inferred: two contacts, three positions | read |
| 9 | known, bound to nothing | the crossfader assign of channels 1 to 4, two bits each from bit 0: 0 through, 1 side A, 2 side B | read |
| 10, `0x0f` | known, bound to nothing | MIC1 on (bits 0 and 1 read 1) and MIC2 on (bits 2 and 3) | read |
| 11, `0x01`, `0x80` | known, bound to nothing | the feedback eliminator's switch; the level of a port line of the mixer's, the factory's test | read |
| 12–15 | known, bound to nothing | the touch strip: 12 bits 7 and 6 its two touch flags, bits 0 to 5 the chosen touch's zone; 13 the chosen touch's place; 14 and 15 each touch's place | read |
| 16, `0x01` | `browse_open` | the key printed BROWSE, 1 while down | seen |
| 16, `0x02`, `0x04` | known, bound to nothing | TAG LIST, INFO, 1 while down | read |
| 16, `0x08` | `menu` | MENU, 1 while down | seen |
| 16, `0x10`, `0x20` | known, bound to nothing | the source keys rekordbox, LINK, 1 while down | read |
| 16, `0x40`, `0x80` | `usb_source` USB 1, USB 2 | the source keys USB1, USB2, 1 while down | read |
| 17, `0x01` | `back` | BACK, 1 while down | read |
| 17, `0x02`, `0x04`, `0x08` | known, bound to nothing | TAG TRACK, TRACK FILTER, SHORTCUT, 1 while down | read |
| 17, `0x10` | `load` left | LOAD 1, 1 while down | validated |
| 17, `0x20` | `load` right | LOAD 2, 1 while down | validated |
| 17, `0x40` | known, bound to nothing | TIME MODE/AUTO CUE, 1 while down | read |
| 17, `0x80` | `quantize` | DECK QUANTIZE, 1 while down | validated |
| 19, `0x01` | `browse_push` | the rotary selector pushed, 1 while down | seen |
| 20–21 | `browse` | the rotary selector's counter, the mixer's own timer's, around `0x8000`, one a detent, rising clockwise | seen |
| 24 | `on_air` left | channel 1's on-air flag, 1 when the mixer's own rule says the channel is on air: its fader past the curve's threshold, its EQ knobs, the crossfader and more (mixer.md), for the play meter ([controls.md](controls.md#the-play-meter)) | validated, with a fader moved alone |
| 25 | `on_air` right | channel 2's. It keeps no play from counting until it is validated | seen |
| 26, 27 | known, bound to nothing | channels 3's and 4's | read |
| 28–39 | known, bound to nothing | the beat effect: 28 on; 29 its type, the selector's position, 0 to 13; 30 its channel, 0 to 10, `ff` none; 31 quantize (1 or 3 on); 32 the beats' index plus one; 33 tap; 34 out of range; 35 high half the master's level not zero, low half the AUX's; 36–37 the BPM times ten; 38–39 a parameter. The types, 0 to 13: DELAY, ECHO, PING PONG, SPIRAL, REVERB, TRANS, FILTER, FLANGER, PHASER, PITCH, SLIP ROLL, ROLL, VINYL BRAKE, HELIX (the host's table of their pictures; that the code is the picture's number is inferred). The channels, 0 to 10, inferred from what the host tests for each, as it has no name for them: CH1 to CH4, MIC, crossfader A, crossfader B, MASTER, AUX, MIC 1 alone, MIC 2 alone | read |
| 40–41, 44–45, 46–47, 48–49 | known, bound to nothing | versions: the sound processor's, the panel controller's, the touch strip's, the mixer controller's | read |
| 52–53 | the check | | |

The keys of bytes 16, 17 and 19 are read by the mixer's controller itself, three resistor
ladders on its own converter: one key of a ladder is told at a time, a new one after 10
scans and none after 39. The ladders: LOAD 1, MENU, INFO, TAG LIST, BROWSE; LOAD 2, the
selector's push, SHORTCUT, TRACK FILTER, BACK, TAG TRACK; DECK QUANTIZE, TIME MODE/AUTO CUE,
USB2, USB1, LINK, rekordbox. Bits the mixer's reply builder does not write show the bits of
the cycle before, mirrored: byte 0 bits 0 to 2, 1 bits 5 to 7, 8 bits 6 and 7, 10 bits 4 to
7, and 19 bit 7, which moves for a moment at a push of the selector. Bytes 2, 3, 18, 22,
23, 42, 43, 50 and 51 are never written; bytes 4 to 7 are copied from two words of the
mixer's for which no writer was found. No key of the mixer section proper (a channel's
CUE, the effects' keys, the microphones') reaches the program: the mixer's controller acts
on them itself.

### Written (96 bytes)

Made from its fields (`mixer_frame.of`): the seven validated settings from the deck's
(`Settings`; below, "The mixer's settings"), the buttons' level from the lights' value, and
every other field as the unit had it when the stock program's settled frame was recorded
(`as_recorded`). With the defaults it is that recorded frame, which its test holds it to.
Written by the owner of the machine's state at the start, and by the controls thread again
whenever what it says changes (`links/Mixer.zig`, `show`). The driver gives the last one written
back (`Link.mixerGiven`, `_IOC(read, 0xd8, 6, 96)`; no data when none was since the kernel
started or the device came), which a start with the mute open takes the settings from
(`mixer_frame.heldIn`). This table is the one place the frame's fields are stated.

| Bytes | Name in the code | Written | Is | Standing |
|---:|---|---|---|---|
| 0, bit 7 | none | 0 | the request to stand by. Not a pause or a mute: the mixer then shuts its USB side, says it is prepared, and some 80 ms later holds its sound processor in reset, which nothing releases but a power cycle. The kernel asks it at its power-off; the program never does | read |
| 0, bit 6 | none | 0 | a change from 0 to 1 re-arms the mixer's link; the stock host never sets it, nor does this program | read |
| 0, bit 5 | `startup` | 1 | the startup flag: the mixer starts its tasks once it is set and its own clock has run 7 s. It touches neither the sound processor nor the converters; clearing it later does nothing. The stock host sets it once its engine is up and never clears it | read |
| 0, bit 4 | none | 0 | asks for the mixer's test mode | read |
| 1, bits 0–2, 3–4 | none | 0 | the test pattern; the host's port state | read |
| 1, bits 6, 7 | `Sent.decks_away`, the left deck's and the right's | 0; 1 while that deck is off its link ([machine.md](machine.md), "With the mute open") | channel 1's and channel 2's source: 0 the SoC's link, 1 the computer. On a change the mixer has its sound processor fade the channel to silence and take no source, waits for its answer and 50 ms more, and gives it the new source, which fades in: silent within 20 ms, whole within 120 ms of the frame's going out (read in both programs, not measured). The reply does not show it. Before the mixer's tasks have started the bits are kept and nothing changes. With both set the mixer also turns on a group of its USB MIDI messages, and a computer attached and playing is heard on the two channels | read |
| 2, bits 7, 6 | none | 0 | SHIFT held on deck 2 (bit 7), on deck 1 (bit 6): with byte 1's bit for that channel under a computer's control, the mixer locks the channel CUE keys and holds their lights lit | read |
| 4, bit 0 | `Settings.eq_curve` | `equalizer` by default | 0 EQUALIZER, 1 ISOLATOR | validated |
| 4, bit 1 | `Settings.master_eq` | `master_out` by default | 0 MASTER OUT, 1 MASTER OUT and BOOTH | validated |
| 4, bit 2 | `Settings.peak_limiter` | on by default | the peak limiter, 1 on | validated |
| 4, bit 3 | `as_recorded.mic_to_booth` | 1 | the microphones to the booth output too | read |
| 4, bit 4 | `as_recorded.talkover_mode` | 0 | the talkover's mode: ADVANCED, and 1 NORMAL, by the menu at rest | read |
| 4, bit 5 | `as_recorded.headphones_stereo` | 1 | the headphones in stereo; 0 is MONO SPLIT | read |
| 4, bits 6, 7 | `as_recorded.control_tone` | 0 | CH3's and CH4's control tone: 0 PHONO, 1 LINE. The mixer uses it while the channel's input selector is at the computer | read |
| 5, bits 0–1 | `as_recorded.midi` | 1 | the mixer's MIDI messages: 0 off, 1 sent, 2 sent with the time parameter. Three of the mixer's tasks read it, and at 1 the browse selector's steps sent to USB are held to a range (the kernel's spec, xz-linux, `xz/docs/mculink/spec/mixer.md`); what else it changes in the messages is not read | read |
| 6, bits 0–1, 2–3 | `Settings.channel_fader_curve`, `crossfader_curve` | `curve2` by default | the channel faders' and the crossfader's curve: CURVE 1, 2, 3 as 0, 1, 2 | validated |
| 6, bits 4–5, 6–7 | `Settings.master_attenuator`, `booth_attenuator` | `db0` by default | the master's and the booth's attenuation, 0, −6, −12 dB as 0, 1, 2: the master's are the mixer's own −6 and −12 dB lines, not its converters. The master's at 3 leaves its lines as they are (`Sent.attenuator_left`; read) | validated |
| 7, bits 0–1 | `as_recorded.talkover_level` | 1 | the talkover's level, −24, −18, −12, −6 dB as 0 to 3 | read |
| 7, bits 2–3 | `as_recorded.usb_level` | 0 | the USB output's level, −19, −15, −10, −5 dB as 0 to 3 | read |
| 7, bits 4–5 | `levels_at` | 2 | the brightness of the mixer section's lights, which the mixer passes to the panel's controller. Two levels: 0 and 1 light them in 11 counts of 21, about half; 2 and 3 in every count. Every light and meter of the mixer section but MIC ON, the microphones' CLIP and input lights | read |
| 7, bits 6–7 | `as_recorded.fx_quantize` | 2 | the FX quantize mode: the host's first mode is 2, its second 3 | read |
| 8–9 | none | zero | the driver's; the mixer reads bytes 10–91 only from a frame whose counter moved | the driver's |
| 10, bits 0–3 | `linked_at` | `03` | a link flag for each player, from player 1: players 1 and 2 | read |
| 11 | `carried_at` | `30` | bits 4 to 7 which players' records this frame carries, bits 0 to 3 which players' beat records are new: players 1's and 2's records, no beat | read |
| 12–59 | `players_at` | players 1 and 2 with no track, the rest zero | four players' records of 12 bytes, three big-endian words each: the play state, the track's BPM × 100 before the slider (`7fffffff` none; the mixer drops the top bit), the tempo as a ratio, 2^20 the track's own speed (seen filling at a load: an 83 BPM track read `8000206c`). The states by the host's names: 0 no track, 2 track search, 3 playing, 4 looping, 5 paused, 6 standing at the cue, 7 and 8 the cue's and the jog's sampler, 9 scan, 10 stopped, 14 an error, 16 a computer's, 17 the end, 18 the emergency loop. The mixer takes 3, 4 and 7 as running, and 5 too in one of its modes, and tests no other | read |
| 60–91 | none | zero | four beat records of 8 bytes, which the stock host leaves zero but at a new beat: the BPM × 100, and the time from this beat to the next in milliseconds at the track's own speed (`ffffffff` none; the unit is inferred from the host's sum and the mixer's division by the ratio). The mixer takes a record only when its bit in byte 11 is set and the counter moved, and uses the players' and the beats' records for its beat effects' quantize and tempo alone: [The mixer's settings](#the-mixers-settings) | read |
| 92–95 | | zero | the check, two zeros | the driver's |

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
| `erp` | 116 bytes a transfer, the release of the mute asked in its first frame; byte 51 bit 0, a light, toggling for some 5 s; then the driver's settled frame byte for byte | the state call: each deck's lights as the program has them, the release once the machine asks it; no toggling light |
| the panel's update port | one frame of twelve `a5`, from its first frame to its last, which the panel's firmware only echoes | nothing: not opened |
| `mixer` | the frame above with its counter from 1, the second player's tempo its own speed (byte 33 `0x10`) in the first 49 frames | that frame, the tempo 0 |
| the jogs | the first five or six frames with header byte 0 `02`, bytes 6–7 `00 80`, bytes 83–84 and 93–94 zero; then byte 0 `00`, 6–7 `0c 83`, 83–84 `01 01`, 93–94 `7f 7f`, and from about 30 ms on the display's records every 10 to 15 ms. Byte 12 is `10` on the left jog's link and `20` on the right's | at rest with nothing loaded, the stock frame at rest but for the record's number and bytes 35–36 ([jog-display.md](jog-display.md)) |

At rest the stock left jog's frame differs from the right's only in bytes 12, 16 and 80 (`10`,
`40`, `10` against `20`, `24`, `20`) and 35–36.

## The control map and its decoder

`map` is the one place a control's bytes are declared: a row is a link, an offset, a field
(bits of a byte, a byte, or a big-endian word) and what it reads (a `Control`, or `charted`:
known and bound to nothing). `Decoder.feed` takes one reply of a link from its reader. The
driver queues no reply that failed its check and the reader gives none that is not the
link's length, so neither is looked at again here; the reader alone follows the replies'
numbers and says when one is the first or follows a gap (`Reader.fresh`):

| | |
|---|---|
| The link's first reply, or the first after a gap in the numbers | every control of the link told as a level, its value as it stands |
| Any other | each control whose own bytes changed told as a change, with the reply's time, in the map's order (SHIFT before VINYL SPEED ADJUST, so one reply with both tells SHIFT first) |
| A changed bit no row reads | counted once a reply in `uncharted` |

At most `max_changes` changes come of one reply. The controls thread feeds the erp
controller's and the mixer's replies, up to `config.control.records_a_wake` a wake, and
gives each change to its step ([controls.md](controls.md)).

## The touch controller

The panel's resistive touch controller, through the kernel's tsc2007 driver as an input
device named `TSC2007 Touchscreen` (`config.touch.name`). The controls thread finds it by
that name among the kernel's input nodes ([controls.md](controls.md), "Input devices
found"), and reads it as it reads a pointing device, by the one reader (`event_node.Device`):
the open, the clock, a read, a loss and a device gone are the rules of the section below. An
input device takes any number of readers.

`touch.Decoder` keeps the last X, Y and pressure, since the input layer leaves out a value
equal to the last sent, and makes a report at each `SYN_REPORT`: held at raw X and Y, or
lifted. A report at the greatest pressure (`config.touch.pressure_max`, 3300,
the device tree's `ti,max-rt`) is no report: the driver gives it with the plates apart. A
touch made only of such reports is no touch, and its lift is not told. `calibrate` puts a
raw reading on the panel's pixels by the measured line in `config.touch`, held to the
panel's edges.

| Case | |
|---|---|
| The node's levels | whether the screen is touched (`EVIOCGKEY`), and X, Y and the pressure (`EVIOCGABS`): read once at the open, and after a loss |
| A finger on the screen by the levels at the open | no touch until it has been lifted and is down again. Where the levels have the last X, Y and pressure stands for what the input layer then leaves out |
| A finger that rests on the screen as the program starts | can be either. The driver reads the panel only while its node is open (`tsc2007_open`), so the finger goes down by the driver's first report. One that comes after the levels are read is a touch, and makes a press; one that comes before them is in them, and is no touch until it is down again |
| After a loss | nothing is told until the levels are read, since a report would have one axis as it is and the other as it was before. The finger is then where they say: a held report there, or its lift, told once; nothing when it stands where it was last told. At the greatest pressure, nothing |
| A lift by the kernel | not told: a `SYN_REPORT` of 1, as the device is taken away (below, "A button the kernel lets go"). The controls thread's step lets the finger go with the device, and makes no press of it |

## A pointing device

A USB pointing device is an event node of the kernel's HID and event drivers, with no
driver of this program's. These are the rules of its reader (`event_node.Device`, with
`pointer` what its events mean).
The controls thread's are [controls.md](controls.md)'s: how a device is found, opened and
how many at once ("Input devices found"), and what the step is given of its reports, how
often, and what is published ("A pointing device's reports").

It has read the emulator's pointer through the kernel's drivers ("The emulator's pointer",
below). One USB device with several interfaces has been read on the unit only for which
nodes it makes ([surface.md](surface.md), "Keyboards and pointers"), not through this
reader.

| Rule | |
|---|---|
| Which node | by what it reports, never by name: `os.input.relativeAxes` reads `/sys/class/input/eventN/device/capabilities/rel`, the kernel's bitmap as hexadecimal words, the most significant first, each an `unsigned long` of the program's, 32 bits on the deck. `os.input.isPointer`: a node with relative X and relative Y is a pointer. A node that is not there, or whose text is not that form, has no axes |
| The open | `/dev/input/eventN` (`os.input.nodePath`), read-only and never to wait at a read (`os.input.open_flags`). The open itself sleeps: the first open of a USB device's node wakes the device if it is suspended and then sleeps 50 ms in the kernel's HID driver, whatever its flags (`usbhid_open`, reached through `evdev_open`, `input_open_device` and `hidinput_open`). So the reader does not open the node. Its owner has the open made where the sleep holds nothing up, and gives the reader the descriptor (`adopt`): two calls on it, and one for each absolute axis its kind has, none of which waits. They set its clock to the monotonic clock (`EVIOCSCLOCKID`) and read its levels once (`EVIOCGKEY`, `EVIOCGABS`). A descriptor that refuses one is not taken, and stays its owner's to close |
| A button held at the open | taken as the decoder's start (`pointer.Decoder.start`) and not told: a press acts on the selection, and a device that comes with a button held has selected nothing. Its release is a change, and is told |
| The clock | a report's time is the kernel's stamp of its `SYN_REPORT` on the monotonic clock, in nanoseconds: the clock the program reads. A report made of the levels read after a loss carries the program's time when they were read |
| A read | one read of the node, never waiting: at most 64 events and at most 65 reports: one an event, and the levels' after a loss. The kernel queues more than a read takes before it drops: eight reports of the most events the device says a report has, no fewer than 64, rounded up to a power of two (`evdev_compute_buffer_size`), so 128 or more for a node with relative X and Y. A read can leave events queued, and the node stays readable |
| A report | `pointer.Decoder` makes at most one `Report` at each `SYN_REPORT`, of everything the kernel's report held: the motion (`dx`, `dy`, each summed over the report and held at an `i32`'s ends), the buttons that changed with every button's level after, and the wheel's notches. Its reader takes them in that order. A report that held none of them is no report |
| The buttons | `BTN_LEFT`, `BTN_RIGHT` and `BTN_MIDDLE` are primary, secondary and middle. A button's change is its level at the report's end against the level last told |
| The wheel | a notch comes twice in one report, `REL_WHEEL` 1 and `REL_WHEEL_HI_RES` 120: the notches are taken and the 120ths passed over, so a notch is one. `REL_WHEEL` counts up for the wheel turned away from the hand and `wheel` is positive towards a list's end, so the sign is turned. The emulator's pointer counts so; no real device has been read |
| A loss | at `SYN_DROPPED` the events up to and including the next `SYN_REPORT` are passed over, with what the report being read held. The events after it are taken as they come (`event_node.Device.take`), in that read and the reads after it, until a read has left the node with no event queued: one that gave fewer events than it has room for, or found nothing waiting. Then the device reads the buttons' levels, and the buttons that differ from what was last told are a report, that read's last. With the queue empty and not where the loss ended, because the kernel's call for the levels takes the button events still queued with it (`evdev_handle_get_val`). Read where the loss ended, the levels would be followed by events already read that are older than they are, which can leave a button held that is up; read after one read of a queue that held more, they would take a press and its release from the queue and say nothing of either. A loss fills the queue, so the first read after one leaves events queued. While the levels are owed the controls thread reads the node at each tick, readable or not: a read that took all it has room for and left nothing is followed by no word that the node is readable. The motion lost is not made up |
| A button the kernel lets go | not told. The kernel lets a device's keys go as the device is taken away, before its node is, and ends that report with a `SYN_REPORT` of 1 where a device's own ends with 0 (`input_disconnect_device`, `input_sync`): the read that finds the device gone says what became of the button. It does the same as the system sleeps, with no device gone after, and the step then holds the button until its next press |
| Gone | an error of the read other than nothing waiting or an interrupt, a read that gives no bytes, or a node that does not say its levels after a loss: what was held is no report, and the descriptor is the reader's no longer and its owner's to close (`event_node.Device.Gone`). The close of a node's last descriptor waits in the kernel, in the thread that closes, for every reader of the device's list of openers to be done (`evdev_release`, `evdev_detach_client`, `synchronize_rcu`), so the owner has it made where that holds nothing up, as the open is. The kernel answers a read of a node whose device has gone with `ENODEV`, whatever its queue still holds (`evdev_read`), and a read with nothing waiting with `EAGAIN`, never with no bytes: no bytes is a descriptor at its end, which stays readable |
| Motion sent on | `pointer.Summed` holds the motion a caller adds from the reports, says whether a motion is due (something is summed and the last was taken an interval before; the first at once), gives the sum and clears it, and says from when the next is due, or nothing while nothing is summed. A caller takes the sum early to send it before a button, a notch, a control's change or a touch. The interval and the times are the caller's ([controls.md](controls.md), "A pointing device's reports") |

### The emulator's pointer

The emulator's pointing device is QEMU's `usb-mouse` in one of the hub's two sockets (the
emulator's spec, "A keyboard and a pointer"), which the test runner plugs, moves and pulls
as a case asks (`tools/emu_test.zig`, `Pointer`; `tests/emulator/pointer.zig`). What the
kernel writes of it, and the reader makes of that, is held by
`tests/machine/far/pointer_test.zig`:

| | The kernel writes | The reader's report |
|---|---|---|
| A motion | `REL_X` and `REL_Y` with the signs the motion was sent with: X counts up to the right and Y counts up downwards, as QEMU's windows send a motion. A report carries at most 127 a way (the device's report is a byte an axis, -127 to 127), so a motion of 300 across and 200 up is three reports: (127, -127), (127, -73), (46, 0) | `dx` and `dy` as written, a report each; their sums are the motion |
| A button | `MSC_SCAN` with the button's HID usage, then `BTN_LEFT`, `BTN_RIGHT` or `BTN_MIDDLE` at 1, and at its release at 0 | that button changed, held and then not, with every other button's level |
| A notch away from the hand (QEMU's `wheel-up`) | `REL_WHEEL` 1, then `REL_WHEEL_HI_RES` 120 | `wheel` -1 |
| A notch towards the hand (`wheel-down`) | `REL_WHEEL` -1, then `REL_WHEEL_HI_RES` -120 | `wheel` 1 |
| The time | each report stamped on the monotonic clock once the open has set it | `at_ns` between the program's reading of that clock before the event was asked for and its reading after the report was read |
| A motion and a button's press asked as one change (`pointer press`), no longer than 127 a way | one report: `MSC_SCAN`, the button's code at 1, then `REL_X` and `REL_Y` | one report with the motion and that button changed and held |
| A button down before the reader takes the node, the node open beside it | the button's code at 1, read by the other open | not told: the decoder starts with it held; a motion after says it held and not changed, and its release is that button changed |
| A pull | the node leaves the kernel's list and a read of it is refused with `ENODEV` | gone and closed; a button held is no report, whether the kernel's own release was read first or not |
| A plug after a pull | a new node, its number the kernel's to give | it opens with nothing held and reads as the first did |

The device has a wheel of whole notches only: the 120ths are the kernel's, 120 a notch.

## A keyboard

A USB keyboard is an event node of the same drivers, read by the same reader
(`event_node.Device`, with `keyboard` what its events mean). What is said of the open and of
Gone under "A pointing device" is the reader's, and holds here. What a key does is core's (its
`docs/spec/ui.md`, "Keys").

| Rule | |
|---|---|
| Which node | by its keys, never by name: `os.input.keysOf` reads `/sys/class/input/eventN/device/capabilities/key`, and `keyboard.isKeyboard` takes a node with at least one key of the table. A node of volume and player keys only, a pointer's buttons, the touch screen's and the power switch's have none. A node with relative X and Y too is a pointing device as well, and is opened as each |
| The keys | `keyboard.zig`'s table: each of core's keys (`ui.Key`) has one of the kernel's codes, which is a place on the keyboard, named as a US keyboard is printed. A code that is not in the table is passed over |
| The modifiers | control, shift, alt and super, each side's key as the same one. One is held while either side's is. It is no report: every key's report carries those held then on its own keyboard. One held on another keyboard is not among them |
| A report | one a key's event, as it comes and not at the `SYN_REPORT`: the key, down or up, whether it is the kernel's repeat, the modifiers, and the kernel's stamp of the event on the clock a pointing device's has |
| A read | as a pointing device's, of at most 64 events. It gives a report an event at most, and after a loss one a key |
| A key held at the open | not told: nor are its repeats and its release, until it goes down again, which a press after its release was lost says too. A modifier held then is held |
| A loss | nothing is told until the levels are read, since a modifier can have changed in the loss and a key told with the wrong one asks for something else. Then each key that differs from what was last told is a report, those that came up first, with the modifiers as they stand. A key down and up again in between is not told. All of them are told by one reading of the levels (`Decoder.levels_most`) |
| A key the kernel lets go | told, as any release: it ends no more than its press began |
| Gone | nothing is told of the keys still down; the step is told that the keyboard has gone ([controls.md](controls.md), "Input devices found") |

The emulator's keyboard is QEMU's `usb-kbd` in one of the hub's two sockets, which the test
runner plugs, presses and pulls as a case asks (`tools/emu_test.zig`, `Keyboard`;
`tests/emulator/keyboard.zig`). No real keyboard has been read by this reader.

## Counted

What is counted is the reader's and the link's: replies read, lost, malformed and unknown;
frames written, and for the erp controller, whose frame is the driver's, the states its
driver took; the decoder's `uncharted`. The controls
thread publishes the replies and frames written per link in its `Said`, and for the two
links it reads, the erp controller's and the mixer's, the reader's lost, malformed and
unknown (`Said.trouble`). When one of those moves the program says, at its next beat, the
line of its drops and then the line of the link it moved at and no other link's: `controls:
mixer: replies lost 3, reads that were no record 0, records of a kind not known 1`. Every
count here is a running total from the program's start, kept when a link is opened again,
and wraps at 2^32. A jog's replies
are read by its deck's thread, which counts the gaps in their numbers (`jog_gaps`); its
reader's lost, malformed and unknown are in the deck's counts and said on a line of the
deck's own ([deck-thread.md](deck-thread.md)).

## The lights and the mixer's settings

Each jog drives PLAY, CUE, LOOP IN and LOOP OUT. The mixer accepts seven validated
settings. Every light's route is stated from the firmware analysis; the field tables say
which rows have also been seen on the unit.

### Who drives which light

Based on the firmware analysis, every light of the unit is reached by one of four routes,
and the mixer section's by none the program has. The stock host's own list of lights has
sixty entries; the ones it sends are the ones below.

| Route | Lights | How |
|---|---|---|
| The SoC's GPIO lines | twelve key lights: QUANTIZE 158, USB2 159, USB1 160, MIDI 161, rekordbox 162, BROWSE 163, TAG LIST 164, INFO 165, MENU 112, the rotary selector's light 114, LOAD 1 115, LOAD 2 116 | Under this program's kernel each is an LED device, `/sys/class/leds/xz:<name>/brightness` (0 off; `gpio-leds` in xz-linux's tree, active high, off at boot): `quantize`, `usb2`, `usb1`, `midi`, `rekordbox`, `browse`, `taglist`, `info`, `menu`, `enc-illumi`, `load1`, `load2`. The stock host writes 1 for lit on every one, all twelve every 20 ms, with no inversion; the twelve are one circuit on the schematic (`LED_L1` to `LED_L12`). DECK QUANTIZE is validated (1 lit); the other eleven lines are read, and of their names USB1, USB2, MIDI, rekordbox, BROWSE, TAG LIST, INFO and MENU are inferred from the host's states that drive them and the selector's light (114) from the circuit's order and the kernel tree's name. USB1 and USB2 here are the source keys' lights: lit for the source chosen, blinking at a quarter second while a drive is found |
| A jog's frame | PLAY, CUE, LOOP IN, LOOP OUT and the ring light of that deck; its display's backlight | header byte 6 bits 0 to 3 the PLAY, CUE, LOOP IN and LOOP OUT lights; byte 4 low nibble their level: 2 or 3 full, any other value half; byte 5 high nibble plus one the backlight's level, of five; byte 5 low nibble the ring: 0 off, 1 dim, 2 or more bright; byte 7 bit 0 lights the ring, bit 7 gates the backlight (xz-linux, `xz/docs/mculink/spec/jog.md`). Bytes 6 and 7 clear put out the four lights, the ring and the backlight, and the next frame brings them back: nothing of it latches, as the jog's standby (byte 0 bit 7) does |
| The erp controller's frame | each deck's four pad mode keys and eight pads, in colour; RELOOP, SLIP, REV, VINYL, MASTER, SYNC, MASTER TEMPO and TEMPO RESET; the two USB STOP lights; REC/WAKE | "The erp controller's lights" above. The driver composes this frame from fields; the lights are asked of it, never written to the node (the kernel's spec, power-controller.md) |
| The mixer's frame | the brightness of the mixer section's lights, and nothing else | byte 7 bits 4–5: two levels, 0 and 1 about half and 2 and 3 full, on every light and meter of the mixer section but MIC ON and the microphones' CLIP and input lights |

The mixer section's lights are the mixer's controller's own: each channel's CUE and MASTER
CUE (toggled by their keys), the six SOUND COLOR FX keys (all lit, the chosen one
blinking), BEAT FX ON/OFF, its QUANTIZE, TAP and the three frequency keys, the touch
strip's three lights, MIC ON, talkover and the feedback eliminator, the microphones' input
and clip lights, the master clip light, and the six meters of eleven segments, which it
makes from the sound processor's levels with a peak held 2 s. It sends them to the panel's
controller, which lights them, over a link the SoC does not see. Nothing the program sends
sets one: beyond the brightness it reaches them only through the mixer's standby, its test
mode, the lock of the channel CUE keys under a computer's control (byte 2 bits 6 and 7
with byte 1's), and, for the effects' QUANTIZE light, the quantize setting and the
players' and beat records that the effects follow. Their blinks are the mixer's own timers.

The USB lights: the USB1 and USB2 source keys' lights are the SoC's lines 160 and 159; the
USB1 STOP and USB2 STOP lights are bit 0 of byte 51 of deck 1's and deck 2's block of the
erp frame.

The program drives each jog's PLAY, CUE, LOOP IN and LOOP OUT, in its byte 6, by the
patterns below ([jog-display.md](jog-display.md)); each deck's block of the erp
controller's state; and the twelve lights on the SoC's lines. Which light shows what, and
which are dark for want of a stated meaning, is the next section's.

### The lights module

`src/deck/lights/` is the one place the program says what a light it sets shows. Its value
(`lights.Lights`) is the controls thread's, which is its one writer: each deck's view is
handed in as it is seen at a tick. It says what each carrier is
sent, and the code that makes a carrier's bytes takes the lights from it and holds none of
its own. The erp controller's state and the lines are written when what they are to show
differs from what they last took; a jog's lights go in each frame its node takes, and the
mixer's level in every frame the mixer is written.

| Carrier | What the value says | Where it is written |
|---|---|---|
| A jog's frame | `jogAt`: the four key lights by Core's rule, the ring at its level or 0 by the same rule, the Vinyl light, the backlight's gate, the three levels, and the deck's SLIP as its view last said it, which is not the rule's light for SLIP's key (`src/devices/lights/jog.zig`) | `src/devices/links/jog_display.zig`, `frame`, header bytes 4 to 7; the deck's SLIP in status byte 17 and byte 82 too |
| The mixer's frame | `mixerButtons`: the buttons' level | `src/devices/links/mixer_frame.zig`, `of`, byte 7 bits 4 and 5, in every frame the mixer is written |
| The erp controller's state | `erpAt`: each deck's block, made by `src/devices/lights/deck_block.zig` (`of`) from Core's rule: the four pad mode keys and eight pads in colour, and RELOOP, SLIP, REV and TEMPO RESET; the other four key lights dark; and the USB STOP light the block carries, from whether that socket's drive may be pulled, which the disk thread publishes (`Shared.drive`, `Drive.use`) | `src/devices/lights/Erp.zig`, held by the controls thread: the driver's state call when the state differs from the one it last took, with the mute's release as the machine's owner last had it taken. A state refused is said once and given again at the next tick; a node opened anew is given the state afresh |
| The panel's backlight | that it may come up, by the word the controls thread publishes (`Controls.Said.panel_lit`) | `src/devices/lights/Backlight.zig`, held and written by the draw thread, which orders the light with the frames it gives |
| The SoC's twelve lines | `linesAt`: the lights lit, from what the interface shows (`Lights.surface`, handed in at each tick), and each deck's LOAD by Core's rule | `src/devices/lights/Lines.zig`, held by the controls thread: a light's LED file, every one once as it comes up and then one that changed |

The lights come up from when the machine's owner says they may, in the table's order without the
mixer's, whose level is in its first frame: the erp controller's, the lines, the jogs, the
backlight (`lights.Carrier`). Until its turn a carrier is given nothing, but for the light of a drive that is not to be pulled, in the state the erp controller's driver was found to hold. With the mute closed all
are up at once, but a backlight found below its default, which rises. With it open each takes `config.lights.rise_ms`: the erp controller's colours move
evenly from what its driver was found to hold to what they are to show, and its key lights turn
one after another (`deck_block.between`); the lines are written one after another; a jog's frames
begin whole, since a jog keeps its lights over a restart; the backlight rises from where it stands, if below its default
([machine.md](machine.md), "With the mute open").

What each light shows. A deck's are Core's rule (`core.deck.lights`; Core's
`docs/spec/deck.md`, "A deck's lights"); the lines' are this program's.

| Light | Shows |
|---|---|
| The pad mode keys | each in its colour: HOT CUE white, BEAT LOOP orange, SLIP LOOP blue, BEAT JUMP red; the chosen one as its colour's counts, the others dim |
| The pads, in HOT CUE | lit white where a hot cue is set in the track the deck holds |
| The pads, in BEAT LOOP and SLIP LOOP | the pad whose length is that of the loop played round blinks with RELOOP, in the mode's colour; the rest dark, and all of them with no beat's length known |
| RELOOP | lit while a loop is set; blinking with LOOP IN and LOOP OUT while it is played round |
| SLIP | lit while slip is on; with instant start on, turned over for `instant_for_ms` every `instant_every_ms`. While something holds the deck away from its place underneath it goes by the beat instead, whatever slip and instant start are: lit in the first half of each beat of that place, by the track's grid. With no beat known there, or once the place has stood still for `away_ms`, it blinks at `away_ms` |
| REV | lit while the direction is reverse, and while a rev slip is held |
| TEMPO RESET | lit while the deck holds a track at its own speed |
| A jog's ring | lit; blinking at `ending_ms` while the deck plays towards its track's end and that is less than Core's `constants.deck.ending_s` (30 s) off at the deck's tempo, unless `jog.end_warning` is off |
| LOAD 1, LOAD 2 (lines) | lit while what the key would load is a track: the browser is open on a folder with a file chosen. Blinking with LOOP IN while the deck's track loads |
| USB1 STOP, USB2 STOP | lit while the socket's drive is not to be pulled: looked at, mounted, or one that would not unmount. Blinking, `config.lights.letting_go_ms` lit and then out, from when its eject is asked to when it may be pulled, the settings' last save to it among that. Dark with no drive, one that is none of ours, and one let go. It waits for no turn of the lights at a start with the mute open: lit as soon as the drive is looked at, and one the last program left lit is not put out before the turn. A stop leaves it lit for a drive that was mounted or being let go, since the disk thread lets go of it after the links are: it stands so until the next program or the power-down. A program that is killed leaves the blink at the half it was in. One of several partitions may be dark for a moment between two that are looked at, with nothing of it mounted |
| USB1, USB2 (lines) | lit while the browser is open on a folder of that drive |
| QUANTIZE (a line) | lit while quantize is on |
| BROWSE (a line) | lit while the browser is open |
| MENU (a line) | lit while the settings menu is open |
| The rotary selector's (a line) | always lit: an illumination, which says no state |

Dark, since nothing states what they show: the pads in BEAT JUMP;
VINYL, MASTER, SYNC and MASTER TEMPO; and the lines of MIDI, rekordbox, TAG LIST and INFO.

#### The colours' counts

A colour of the rule's is red, green and blue of 255. `deck_block.counts` makes of it the
controller's counts for these lights, based on the firmware analysis (the stock host's
conversion). One conversion serves a pad and a pad mode key: a mode key's blue past 30 is
full.

| Colour | Counts: red, green, blue |
|---|---|
| One colour alone, `x` of 255 | red and green `31x / 256`, blue `91x / 256`, towards 0: 30, 30 and 90 at 255 |
| A grey, `v` of 255 each | `(v + 1) / 256` of white's 21, 30, 33, towards 0 |
| Blue greatest, green above red | red as alone; green from `255 (g/255)^(17/21)`; blue from `b - 150g/255` |
| Blue greatest, otherwise | red from `255 (r/255)^(85/126)`; green as alone; blue from `b - 129r/255` |
| Green greatest, blue above red | red and green as alone; blue from `105b/255` |
| Green greatest, otherwise | red from `173r/255`; green and blue as alone |
| Red greatest, blue not under green | red and green as alone; blue from `126b/255` |
| Red greatest, otherwise | red from `r - 82g/255`; green from `255 (g/255)^(170/173)`; blue as alone |

"From" is the value of 255 that is then counted as a colour alone; each step is towards 0.
Of two colours equal and greatest, blue's rows are taken when blue is one of them, else
red's: green's rows need green above red.
The rule's four colours are white 21, 30, 33; orange (255, 128, 0) 25, 15, 0; blue 0, 0,
90; red 30, 0, 0.

| Light | Sent |
|---|---|
| Lit, not dim | its counts, the flag 0 |
| A dim pad mode key | each count divided by 5, the flag 1: white 4, 6, 6; orange 5, 3, 0; blue 0, 0, 18; red 6, 0, 0 |
| A dim pad | red and green as they are and blue divided by 20, the flag 1, since the flag is inferred not to dim a pad's blue ("The erp controller's lights"): white 21, 30, 1 |
| Not lit, or a colour too faint for a count | 0, 0, 0, the flag 1 |

A count that is not 0 is never divided to 0. A grey between the host's own four (255, 127,
63 and 31 of 255) is this program's: the host sends white for it. How white, orange and a
dim mode key look has not been seen on the unit ("What a look at the unit confirms").

The levels are `config.lights.levels`; the blinks' times are `config.lights.blinks`; the
backlight's files and its default are `board.panel.light`. Nothing puts the lights out at the
program's end: the erp controller's stand in its driver, the lines in the kernel and the jogs' in
the jogs, as last given, until the next start's turn for each. A line
whose file refused its write stays as it was until it is to show something else, so
the selector's light, refused once, stays as the last program left it for that run. The jog's own
standby (its header's byte 0 bit 7) is not a light and no caller of the module can set it.

### The patterns

What the stock program does with PLAY and CUE, read from a jog's byte 6 against its display's
transport byte (`20261118-jog-display-capture/jog-cue-buttons-04`, `20261117-jog-display-capture/jog-left-heat-01`).
They are the stock program's choice, not a controller's: no controller blinks a light.
Each state was seen once or twice in the captures, with no look at the lights themselves.

| The deck | PLAY (bit 0) | CUE (bit 1) | LOOP IN (bit 2) |
|---|---|---|---|
| no track | off | off | on |
| a track loading | on | off | blinking, about 0.3 s |
| stopped at its cue | blinking, 0.5 s on and 0.5 s off | on | on |
| playing | on | on | on |
| stopped elsewhere | blinking, 1 Hz | blinking, 2 Hz | on |
| a cue just set or returned to | as its state | as its state | blinking, about 0.3 s, for about 1.5 s |

LOOP OUT (bit 3) is on in every state seen. The stock program toggles the bits itself, on
its own clock: the blink is not the jog's. The two decks' blinks are not in phase. Other blinks seen: USB1 at 0.25 s through a start; the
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

### The loop's lights

For physical verification: no capture has a loop played, so these are a
choice, not the stock program's. On a deck that holds a track, from its report's loop
(`Report.view.loop.state`), each blink begun lit when the loop's state begins:

| The loop | LOOP IN (bit 2) | LOOP OUT (bit 3) |
|---|---|---|
| none, or set and not played round | as the patterns above | on |
| started: IN set, OUT not yet | blinking, `loop_in_ms` | on |
| played round | blinking, `looping_ms` | blinking with LOOP IN |

An empty or loading deck's lights are as above, whatever its loop. PLAY and CUE are as
above in every case.

The patterns are data (below, "Where the line falls"); the bits are this file's.

### Proposed: the lights still to come

Of the lights the program sets, these are proposed and not built: a pad in the colour of its point once a point has one;
the key lights' level as a field of two values in the driver's state call (the kernel's
link spec's row for the level); and a meaning for each light "The lights module" lists as
dark.

### The mixer's settings

The frame's fields, what each is written and its standing are the table of
[Written](#written-96-bytes).

Each validated setting moved in its bits within 2 ms of the utility menu's encoder being
turned, and nothing else moved; the mixer echoes nothing.

The seven validated settings are configurable. Core's settings table defines them (rows `mixer.*`, one for the
machine, their options in `mixer_frame`'s enums' order); they are kept in `deck.conf`, shown
and stepped in the menu's MIXER tab ([screen.md](screen.md)), held in the controls' step
(`State.mixer`), and written in the mixer's frame (`mixer_frame.of`), which the controls
thread writes again whenever one changes: one write, which the driver then repeats. The rest
of the frame is as the unit had it (`as_recorded`). Not seen at the unit under this program.

Proposed, not built: the players' and the beat records written with what each deck reports
once BEAT FX or the mixer's sync needs them. Until then they stay as at rest. To settle
before they are: based on analysis of the stock firmware, the mixer hands a flagged beat
record to its quantize task on every frame whose counter moved, and the driver moves the
counter on every transfer while a file is open for writing on the node, as the deck's
is, so a flagged record would be handed over again at the link's rate. The flag has to go out on one transfer only.

### Proposed: the rest of the mixer's settings

The stock utility menu's MIXER group has fifteen settings: the seven above and eight more.
None of the eight has been seen moving on the unit: their bits are read from the host's and
the mixer's firmware ([Written](#written-96-bytes)) and match the recorded
frame. Each is to be stepped and heard on the unit.

| Setting | Values, the first sent as 0 | At rest |
|---|---|---|
| microphone out to booth | off, on | on |
| talkover mode | ADVANCED, NORMAL, by the menu at rest | ADVANCED |
| headphones | MONO SPLIT, STEREO | STEREO |
| talkover level | −24, −18, −12, −6 dB | −18 dB |
| USB output level | −19, −15, −10, −5 dB | −19 dB |
| CH3 control tone, CH4 control tone | PHONO, LINE | PHONO |
| mixer MIDI message | OFF, SEND, SEND WITH TIME PARAM | SEND |

Also in the frame and not in the menu's MIXER group: the pads' and buttons' brightness (byte
7 bits 4–5, 1 to 4 sent less one; the menu's GENERAL group) and FX quantize (byte 7 bits
6–7). Neither is a row of the MIXER tab until their behavior is specified.

The build, in two parts.

1. The first five rows of the table. Core's settings table gains a row each, asked of core's
   session (`mixer.mic_to_booth`, a boolean, on; `mixer.talkover_mode`, `advanced` or
   `normal`; `mixer.talkover_level`, four choices, the second by default; `mixer.headphones`,
   `mono_split` or `stereo`, the second by default; `mixer.usb_output_level`, four choices,
   the first by default), and `build.zig.zon` takes that Core commit in the commit that adopts them. The controls
   line is told the rows.
   `mixer_frame.Settings` gains the five fields, their enums in core's options' order, and
   `of` writes byte 4 bits 3 to 5 and byte 7 bits 0 to 3; its tests hold that the defaults
   still make the frame as recorded and that each setting moves its own bits alone.
   `disk/preferences.zig` maps the five keys to `deck.conf` with the same compile-time check
   as the seven ([files.md](files.md)'s table of keys follows). The step's `stepMixer` and
   the menu's `MixerRow` gain the rows, after the seven, twelve in all, which fit the tab
   unscrolled (fifteen do); [screen.md](screen.md)'s rows table gains `MIC TO BOOTH`,
   `TALKOVER MODE`, `TALKOVER LEVEL`, `HEADPHONES` and `USB OUT LEVEL`. Beyond `fmt`,
   `build` and `test`: the areas `links`, `far` and `display`.
2. The control tones and the mixer's MIDI message, in the same way: a row each in core's
   table, a field each in `Settings`.

At the unit, under this program: each new row stepped and heard. The talkover, the
microphone to the booth and the headphones are heard directly; the USB output level needs a
computer on the USB-B port.

### Where the line falls with zlktr-core

What a second controller or the desktop needs goes to core, as data a board fills in; the
bytes stay here.

| In zlktr-core | Here |
|---|---|
| The mixer's settings as rows of `settings.zig`: names, kinds and values (`mixer.channel_fader_curve`, a choice of `curve1`, `curve2`, `curve3`; `mixer.master_attenuator`, `0db`, `minus6db`, `minus12db`; `mixer.peak_limiter`, on or off; and the rest above), scope one, class user | which bits of the mixer's frame each setting is, and the frame |
| The light patterns: a deck's state to each light's mode (off, on, or blinking with its period and duty), and the mode at a time; pure, the time handed in | which bit of which frame, or which GPIO line, is each light; the clock; the writes |
| The lights' names (PLAY, CUE, the jog's light, LOAD, the key lights) as a fixed list | each light's route on this unit |

The line: core answers "what does PLAY show now", and this program answers "which byte lights
PLAY on an XDJ-XZ". The settings' table is in core's `settings.zig` beside `jog.display`;
the patterns are core's `deck.lights` (`src/deck/lights.zig`), which takes each blink's time
from this program.

### What a look at the unit confirms

Every field above is stated from the analysis, so a look at the unit confirms a stated
answer and walks no bytes. With the charting probe (`src/probes/links-chart/`;
[unit.md](../../../unit.md), "The lights"), its `:confirm`: each step sets one stated thing
and says what is seen if the analysis is right.

| Steps | Set | Seen if the analysis is right |
|---|---|---|
| 1 to 3, 5 to 7 | a deck's twelve colour lights all red (30, 0, 0), all green (0, 30, 0), all blue (a mode key's 30, a pad's 90) | the four pad mode keys and the eight pads red, then green, then blue: the colours' order on every light |
| 4, 8 | the twelve white (21, 30, 33), SLIP LOOP, BEAT JUMP and pads 5 to 8 with the flag | HOT CUE, BEAT LOOP and pads 1 to 4 white; SLIP LOOP and BEAT JUMP a dim white; pads 5 to 8 blue, their red and green dimmed and their blue not |
| 9, 10 | byte 49 of both decks `55`, then `aa` | RELOOP, REV, MASTER and MASTER TEMPO lit, then SLIP, VINYL, SYNC and TEMPO RESET; the others dark, or the glimmer |
| 11, 12, 13 | byte 51 bit 0 of deck 1's block, of deck 2's, then the REC light | USB1 STOP, then USB2 STOP, then REC, each alone |
| 14 to 19, 20 to 25 | a jog's byte 6 bits 0 to 3 one at a time; then all four with the level 0 and the ring 1; then the level 2 and the ring 2 | PLAY, CUE, LOOP IN, LOOP OUT each alone; the four at half with the ring dim; the four full with the ring bright |
| 26 | the mixer's brightness 0 | the mixer section's lights and meters at about half, MIC ON as it was |

Beside it, with no step of the probe:

- The twelve SoC lights, each LED device written 1 and then 0 in the order of "Who drives
  which light": each named light lit in turn.
- The keys not yet seen in a reply, each pressed once with the probe saying the byte that
  moved: USB1 STOP (10 `0x10`), USB2 STOP (22 `0x10`),
  TRACK MARK (25 `0x01`); on the mixer's link INFO, TAG LIST, rekordbox, LINK, USB1, USB2
  (16 `0x04`, `0x02`, `0x10`, `0x20`, `0x40`, `0x80`), BACK, TAG TRACK, TRACK FILTER,
  SHORTCUT, TIME MODE (17 `0x01`, `0x02`, `0x04`, `0x08`, `0x40`).
- The mixer's switches and the effects' controls, each moved once with the probe saying the
  bytes that moved: the CH3, CH4 and AUX input selectors (8), each channel's crossfader
  assign (9), MIC1 and MIC2 on (10), the feedback eliminator (11 `0x01`), a touch on the
  strip (12 to 15), CH2's, CH3's and CH4's fader alone (25, 26, 27), the beat effects'
  ON/OFF, selector, channel, beats and TAP (28 to 33), with its tempo and its parameter as
  they move with those (36 to 39).
- The trimmer of bytes 4 and 5 and its right deck's is not moved: a reply read with the
  slider at each end shows it steady near the middle, as a reply recorded on the unit has
  it.
- One stop and start of the deck program: every light but the panel's stands through both, and
  what differs after the start comes up evenly.
- With the deck program and a track that has a hot cue, each pad mode chosen in turn: the
  chosen key in its colour (HOT CUE's and a hot cue's pad white at 21, 30, 33, BEAT LOOP
  orange at 25, 15, 0), and each of the other three dim in its own colour and told from
  the chosen one at a glance.

What the analysis leaves, and why:

| | Why | Settled by |
|---|---|---|
| Whether the dim flag dims a pad's blue | inferred that it does not: the drawing marks the parts of that line not fitted, and the controller dims a pad's blue itself in its own idle routine | steps 4 and 8: pads 5 to 8 |
| How the counts look: white at 21, 30, 33, orange, and a dim pad mode key at a fifth with the flag | the counts are the stock host's conversion, read in its code; no light has been looked at with them | white by steps 4 and 8; the rest by the deck program's pad mode keys |
| The colours' order on the lights whose lines were not traced | traced to the light's pins for one group of eight; the rest follow by the parts' values | steps 1 to 3 and 5 to 7 |
| Byte 108's two modes, and the level of byte 105 | read in the controller's code; the driver has no field for either | a field of the driver's, when one is wanted (the kernel's link spec has the level proposed) |
| The REC light's first 1 not applied | read in the controller's code; the driver's frames carry a 0 first, so it does not show | nothing under this driver |
| Which stop of VINYL SPEED ADJUST reads 0 | the controller does not invert it and the drawing puts ground at the left; which side of the drawing is the knob's is not said | one turn with the probe |
| The BEAT FX channel selector's eleven names | the host has no name for a code; each is inferred from what the host tests for it, and the panel's legend for the positions is in no text read | the selector turned with the probe |
| Whether the stock host's player records carry the unit's own decks, and which play states its engine gives | the one writer found of the host's table is a received status packet's; who sends the unit's own decks' was not found. The beats of its own decks do arrive | more reading, when the beat effects are to follow the decks |
| What the mixer's MIDI message mode changes in its messages | three of the mixer's tasks read the setting, and at 1 the browse selector's steps sent to USB are held to a range; the rest is not read | more reading, when a computer's control is wanted |
| Every time in real time | each is the firmware's count of its own ticks | a measurement, where one matters |

## Tests

| Test | Shows |
|---|---|
| `record.zig`, `control_map.zig`, `mixer_frame.zig`, `touch.zig`, `Link.zig` (pure) | a read's layout and states; every control at its byte and bit, held to a table written out apart from the map, told alone when it moves, no two rows on one bit, a reply off the unit witnessing the sliders; the mixer's frame made from its fields and the defaults' held to the recording, its counter and check left zero for the driver; the touch decoder and the line, a report's time, a finger lost in a loss, one on the screen at the open, and the kernel's own lift |
| `src/deck/lights/root.zig`; `deck_block.zig`, `Erp.zig`, `Lines.zig`, `Backlight.zig` of `src/devices/lights/`; `src/board/lights.zig` (pure) | a deck walked through its states with its jog's byte 6 written out at each: each pattern of the rule, a cue marked beside a loop, a load on a deck that holds a track, and each blink counted from when its state began; each jog its own deck's lights; the carriers coming up one after another, or all at once; a jog's value carrying its deck's SLIP as the view last said it, steady where instant start turns SLIP's key over; SLIP of a deck held away by the beat of the place underneath and not of its own, and by its own time with no grid; REV in reverse and in a rev slip; the levels the configuration's; the erp frame's deck block: the twelve colour lights at their bytes, a light's four bytes, the eight key lights' bits, the USB STOP light, the dark block; the block a deck's lights make, each key light its own bit; a colour's counts for one colour alone, white, a grey and each order of a mixed colour, none past its full; a dim pad mode key's counts a fifth and a dim pad's blue a twentieth, never to 0; each deck's block its own deck's, RELOOP blinking with a loop played round; a block on its way from one to another; the lines lit for QUANTIZE, BROWSE, MENU, each drive's key and each deck's LOAD, and the selector's at rest; each USB STOP light in its own block, its blink counted from when the drive is let go, and lit at the last that is shown; a ring dark by turns while its own deck's track runs out, and lit with the warning off; the erp controller's state given once while it stands, again when a light changes and after its node is opened anew, and whether the driver holds it already, by what it was found with until it takes one; the release with it from when it is asked, and a refused ask leaving the release as it stood; a line written once as it comes up and then when it changes, one that refuses not tried again until it is to show something else; the twelve lines' devices; the backlight's default share and its rise |
| `src/devices/links/keyboard.zig` (pure) | every key of core's with one code and no code with two, each key that stands alone, the ends of each run of codes and every modifier held to the kernel's header written out apart; which keys make a node a keyboard; a key down, repeated and up with the modifiers held at each, either side's; a key found down at the open not told until its next press, its release lost or not; after a loss nothing told before the levels, then each key that differs once, those up first; every key differing at once |
| `src/os/input.zig`, `pointer.zig`, `event_node.zig` (pure) | an input event's size and its time; the three calls' numbers written out; an event node's number from a device event's name, and the names that are none; a bitmap's text read by a word's size, 32 bits and 64, of one word and of several, and text that is no bitmap; which axes make a pointer; a report's motion summed, a button down and up, a notch as one with its sign, all three in one report, a report of nothing; a loss: what is passed over, the levels asked for once, the buttons that changed by the levels read, no motion made up; the events after a loss's end all taken before the levels are read, a button down in them and up by the levels told as both, a button held before a loss, released in it and pressed again in the read told as held throughout, the levels owed once for two losses and in the read a loss ends in; a button held at the open not told, and its release a change; a button the kernel lets go not told, and its next press told; the buttons among a node's keys; the sums held at their ends; the motion summed, due or not, taken and cleared, when the next is due, a sum taken before it is due and the next timed from then; a node's path; every key that differs after a loss told by one reading of the levels |
| `tests/system/os/uring_test.zig` (`os-system`) | an open asked aside: made by the ring's worker, which the kernel's name of the thread that opened the file says, its descriptor closed on exec; of a path that is not there, the kernel's error and no descriptor. A close asked aside: the descriptor closed when its completion comes; of a number that is no descriptor, the kernel's error |
| `tests/system/os/input_test.zig` (`os-system`), `tests/system/deck/pointer_device_test.zig` (`deck-system`) | with no pointer there: a node that is not there has no axes, is no pointer and is not opened; a descriptor that is no input node takes neither call, is not taken by the reader and is left open for its owner. The reader on a socket written events: the events of a read as its reports in order, a report ending in the read its `SYN_REPORT` is in, nothing waiting; more events than a read takes, read in as many reads as they need, each of no more reports than a read gives; the far end closed as the device gone, what was written read first, the descriptor given up, open, and a button held no report; after a loss, a descriptor that refuses the levels' call as the device gone, with the read's reports, those after the loss among them, and no release; the levels asked for only by a read that leaves nothing queued: after a loss in a read that took all it has room for, a press and its release queued behind it both told before they are, and with nothing queued behind it, asked for by the read that finds nothing waiting |
| `tests/system/deck/controls_test.zig` (`deck-system`), `tests/machine/far/controls_test.zig` (`far`), `tests/machine/display/thread_test.zig` (`display`) | the controls thread with a pointing device: its reports as motions, buttons and notches given the step and the selection's mark published ([controls.md](controls.md), "How it is checked"); the runner's device found, opened, read, pulled and plugged again; the mark on the picture round the target the controls thread's word says, published by the case ([screen.md](screen.md), "Tests") |
| `tests/system/deck/controls_test.zig` (`deck-system`), `tests/machine/far/controls_test.zig` (`far`) | the controls thread with a keyboard: a key acting after the motion summed before it, and a keyboard gone leaving the menu as it is, and the time of an ESCAPE kept down given up; the runner's keyboard plugged, its keys and one with a modifier doing what core's table says, pulled, and plugged again |
| `tests/machine/far/pointer_test.zig` (`far`) | with the runner's pointing device and no controls thread: no event node a pointer before a plug, one after it, found by its axes, which opens with nothing held; a motion as one report, a longer one as reports of at most 127 a way whose sums are the motion, either way on each axis; each button down and up as that button changed, held and then not; a notch each way as `wheel` -1 and 1; a motion and a press asked as one change as one report; each with the events the kernel writes for it, read beside the reader, and its report's time between the monotonic clock read before and after; a button down before the reader takes the node not told, and its release told; pulled, the node's read refused and the reader gone with no report; pulled with a button held, that button not told up and the device closed; plugged again, a pointer found, opened and read again |
| `tools/emu_test.zig` (the build's own, with the pure tests) | what a case asks of the pointing device and of the keyboard as the runner reads it and as it tells the machine's monitor: each line's form and what is no line; a plug's own name, a motion's two axes in one change, each button, a motion and a button's press in one change, a notch pressed and released; a device not in refused before the machine is asked |
| `tests/machine/links/link_test.zig` (`links`) | the driver as the program meets it, with no far end: an open's state and reply, the state call's release asked and taken back, one reader, a write-only open beside a reader, the mixer's first frame taken and answered, a node unbound and bound again |
| `tests/machine/far/links_test.zig` (`far`) | with the runner at the far end: a mixer reply told once, a slider moved as a tempo change, a jog's replies read in order with a display frame written beside |
| `tests/machine/far/touch_test.zig` (`far`) | a touch at the far end as held, moved and lifted reports |
| `tests/machine/far/controls_test.zig` (`far`), the lights' case | with the runner at the erp controller's far end: both decks' blocks as their lights, sent with the mute's release, a deck handed another load's hot cues lighting no pad; no state given while nothing changes, and one more after the controller's device is unbound and bound again; the kernel's LED devices read back, lit for QUANTIZE, MENU and BROWSE as each is shown, QUANTIZE's out when it is turned off, and every one dark after the stop; the stop's dark state sent with the release still asked |
| `tests/machine/far/chart_test.zig` (`far`) | the charting probe's lines; steps of its confirmation as the frame each link is sent |
| `tests/system/deck/links_reader_test.zig` (`deck-system`) | a read a record, a gap in the numbers as replies lost, `fresh` at the first reply, after a gap and after `begin` and not at a reply that follows the last, what is no record counted and passed over, a node ended, a count wrapping |
| `tests/system/deck/controls_test.zig` (`deck-system`) | the trouble at the two links the controls read published a link each, a jog's left out; each count and each drop alone a reason to speak, an uncharted reply not; a link's line said when its own counts moved, and its text |
| `src/probes/links-chart/lights.zig` (pure) | the confirmation's steps set, one by one, the bytes the analysis states, each alone, and its end is the rest; a line that is no command changes nothing |

## Open

- The jog's standby (header byte 0 bit 7) is one way, until the jog's reset: it is a named
  setting nothing in the program sets.
- Physically verify the seven configurable mixer fields in the MIXER tab.
- The rows marked read have not been seen on the unit; "What a look at the unit confirms"
  lists the look for each that a control or a light of the unit can show. The versions
  (40 to 49), the mixer's own flags (0, 1), its port line (11 `0x80`), the effect's
  out-of-range flag and the levels' (34, 35), the erp reply's bytes 28 and 29 and the bits
  the mixer does not write have none.
- The touch decoder's reading of a release at the greatest pressure has not been seen on the
  unit.
- No more pointing devices than one have been open at once: the emulator has one. So no
  case holds the refusal of one past `config.control.input_devices`, the look at the input
  nodes when a device goes after a refusal, two opens wanted at once, two devices' motion
  in one sum, or a node's number given again to another device. A device event the kernel
  dropped has not been made either.
- No case holds a pointing device's open that gives no device: the kernel's refusal of the
  open, a descriptor the controls thread's slot will not take, a node named again while
  its open is out, a device pulled while its open is out, and the thread stopped with an
  open still out. The thread wants a node only at the kernel's word of one, and the
  emulator's device opens whenever it is named, so none is made without a change to the
  program. The reader's refusal of a descriptor that is no input node is held on a socket,
  and the open by the ring's worker for `os.uring.openAside` alone: that the controls
  thread's turn does not sleep in a pointing device's open is not measured.
- The close of a pointing device's descriptor by the ring's worker is held for
  `os.uring.closeAside` alone, and on the machine by the device pulled and plugged again,
  which opens only once the slot is free. No case holds which thread the kernel's wait at
  the close falls to: that the controls thread's turn does not wait there is not measured.
  No case holds a close the kernel refuses, a node named again while its slot's descriptor
  is being closed, or the thread stopped with a close still out.
- After a loss the levels wait for a read that leaves no event queued: held on a socket,
  which is gone when the levels are asked of it, so by when the reader goes. No case makes
  a loss on a node, so none holds a press and its release queued behind the first read.
- No test counts the publications of `Controls.Said`: the motions given the step are
  counted (`pointer_motions`).
- No case carries a pointing device's motion to the picture through both threads. The far
  area holds the device to the mark the controls thread says, and a touch taking it away;
  the display area holds the mark said to the picture, with the target published by the
  case.
- A device plugged with a button held: on the emulator the level read at the open is held,
  with the node open beside the reader so that the kernel has the level. On a USB device
  the kernel reads no report before a node's first open (`usbhid_open` starts the reading),
  so the level read at that open is up, and a button held comes with the device's next
  report, as the kernel's event of it going down, which is told as a press. A device
  plugged into the unit with a button held, and the step's inputs read, says whether it
  does.
- The pointer's reader has read no device on the unit, and none but the emulator's: one
  device with one interface, whole notches, three of its five buttons pressed. The wheel's
  sign on a real device is the HID usage's as the kernel's driver passes it on, and which
  way X and Y count is the device's: both are as the emulator's pointer has them ("The
  emulator's pointer") and neither has been seen on a device at the unit. A loss
  (`SYN_DROPPED`) has not been made on a real node.
- The jog's PLAY and CUE patterns are the stock program's as captured, never looked at on
  the unit's lights.
- The standby light is a field of the state call the program always writes 0.
- No light the program sets on the erp controller or the SoC's lines has been looked at on
  the unit under it: "What a look at the unit confirms" lists the look for the fields.
- The mixer's players' and beat records are not written from the decks: players 1 and 2
  are sent with no track, which the beat effects' quantize and tempo follow.
