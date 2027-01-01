# The control surface on the XDJ-XZ

**Proposed.** What is built of it is said where it stands. What this program supplies to Core's interface
(`docs/spec/ui.md` in ZLKTR-Core): the devices that make its inputs, the thread that runs
its step, the display that shows its model and the lights and levels it writes. The
findings it answers are in Core's `docs/ui-audit.md` and the order of work in Core's
`docs/ui-plan.md`.

The files `threads/Controls.zig`, `control/step.zig`, `links/control_map.zig`,
`threads/Draw.zig` and `threads/screen_model.zig` are also the deck's work's, whose order is
the [foundation plan](../foundation-plan.md): its stage 2 takes a deck's controls and their
key rules to Core and leaves the step the menu, the browser, the touch screen, the mixer and
pairing, which are this surface's; its stage 4 gives each deck's light state, which the
lights module here routes. Whose each part is, is in the table under "The controls thread";
each line of work reviews the other's change to a file both use before it lands.

## The contract

| Rule | |
|---|---|
| One thread runs the interface | the controls thread is the only caller of `ui.step` and the only writer of what it publishes |
| Every source is an event | a device is read when its node is readable, a frame written when its node is writable, a device found by its uevent. No timer asks whether something changed |
| A timer is for a deadline | one timer on the controls thread, armed to the nearest thing due (a hold, an overlay's end, the cursor's hiding, a pointer's summed motion), and not armed when nothing is. A save is timed by the settings' keeper, on the disk thread |
| A frame is written when its content changed | to a controller, an LED or the backlight. The driver repeats the standing frame at every transfer by itself |
| Bounded | fixed storage placed before the threads start; a stated most of records a wake; a full ring counted and answered by the levels sent afresh |

## Sources

| Source | Node | Read by | Becomes |
|---|---|---|---|
| The erp controller's reply (keys, pads, sliders, SHIFT) | `/dev/mcu-erp` | the controls thread, on readiness, at most `config.control.records_a_wake` | controls through `links/control_map.zig`, the only file with a reply's bytes; then `ui.Input.action` |
| The mixer's reply (the browse encoder, LOAD, the mixer's keys) | `/dev/mcu-mixer` | the same | the same |
| A jog's reply | `/dev/mcu-jog-l`, `-r` | its deck's thread, each audio turn | the deck's own; not the interface's |
| The touch panel | the input node named by `config.control.touch` | the controls thread | `ui.Input.touch`, after the panel's settling |
| A keyboard | every input node with a key code the key table maps | the controls thread | `ui.Input.key` and `text`; the step binds them |
| A pointing device | every input node with relative axes | the controls thread | `ui.Input.motion`, `button`, `wheel` |
| Devices coming and going | a uevent socket of the controls thread's own, input and link nodes | the controls thread | a node opened or closed; `ui.Input.device` |

### Keyboards and pointers

The kernel builds the generic HID and event drivers, so a USB keyboard or pointer is an
event node with no driver of this program's. Read on the unit (2026-12-24, kernel key 5673a1b1) with a keyboard with a pointer on a hub: the one device made four nodes
(a keyboard with LEDs and repeat; system control; consumer control; a pointer with left,
right and middle buttons, X, Y and a wheel).

| Rule | |
|---|---|
| Found | by capability, never by name or number: at start one scan of the input class, then by uevent. A node is opened as a keyboard if it has `EV_KEY` with at least one code the key table maps, as a pointer if it has `EV_REL` with X and Y; a node may be both. The touch panel is the one node found by name, and the power switch's node, whose one key the table does not map, is left to the supervisor |
| How many | at most `config.control.input_devices` (proposed 8) nodes open; one more is counted and left |
| The clock | each node set to the monotonic clock, so an event's time is on the clock a link's reply is stamped by |
| A wake | at most `config.control.input_events_a_wake` (proposed 16) events a keyboard's node |
| A pointer | its node is read whenever it has events, so the kernel's queue does not fill. Motion is summed and sent as one `motion` no more often than once in Core's `constants.ui.motion_ms` (proposed 16); a button or the wheel goes at once, after the motion summed before it. At most 63 motion steps and publications a second from a device that reports 1,000 |
| A wheel | the kernel reports a notch twice in one report: `REL_WHEEL` 1 and `REL_WHEEL_HI_RES` 120 (seen on the emulator). The notch count is taken and the finer count passed over, so a notch is one `wheel` |
| Key codes | Linux key codes to `ui.Key` by one table in `os/`; a character by a US layout until a setting names another |
| Repeats | the kernel's repeat is passed with its flag; the step drops it for a key bound to a deck's control |
| A loss | `SYN_DROPPED`: the node's key and button levels are read again and sent as levels; a pointer's motion lost with it is gone and is not made up. A lost uevent: the class is scanned again |
| Gone | the node closed, its held keys released, `ui.Input.device` sent when the last keyboard or pointer goes |
| Not opened | a node with no mapped key and no relative X and Y. A system or consumer control node is opened only if the key table maps one of its keys; today it maps none |

## The controls thread

One thread, one wait, four values each with one turn.

| Value | Owns | Wakes on |
|---|---|---|
| The surface | the links' readers, the touch and input nodes, the decoder and `ui.Model`; `ui.step`, and the calls that drive the deck's controls' step, whose state is the deck's | a node readable; the timer |
| The machine | start, the mute's release, stop, standby | the erp controller's node writable, while it waits |
| The jogs' output | each jog's frame: its face from the deck's view and the model's settings | a view changed or a fragment owed, then the node writable |
| The lights | every light and level: see below | a deck's light message; a setting; a blink's next edge |

What it publishes: the model, when it changed; the status (link counts, losses, the
machine's state) at its own beat. What it is sent: the listing's summary, the pairing, the
store's state, and each deck's messages.

| A deck's messages | |
|---|---|
| The ring | one a deck, written by the deck's thread, read by the controls thread: the mirror of the ring down. 32 elements, each a `Notice`, Core's, defined beside the deck's command |
| An element | the turn's time and one of: QUANTIZE as the deck took it, its tempo range, its four lights with the time they change, its phase, an event it refused and why |
| A refusal | a press the deck's state refuses (a loop key with no beat grid, a pad with no point, an empty deck) comes with Core's reason. The controls thread counts it by reason, a count a reason a deck in the status, and sends the step `ui.Input.refused` with the deck and the reason; the model marks that deck's panel with the reason for `constants.ui.refusal_ms` (proposed 1,000). No line is logged a press. Today one count a deck says how many and not why: 495 on one deck of the unit after about 2 h 40 min of use |
| Full | the deck drops, counts and marks the loss; the controls thread then reads the deck's report, where every level stands whole |
| The report | read once a wake. The ring is transitions with their times, the report the levels; neither needs the other to be right |

The element is the deck's, defined in Core beside what a deck is sent.

| Whose | Files |
|---|---|
| The surface's | the links' readers and the decoder's mechanism, the touch and input nodes, the thread's wait and timer, the machine, the jogs' output's sender, `ui.Model` and its step, the lights' value in the thread |
| The deck's | the deck's controls' half of the step and its holds, the map's rows that name a deck's keys, the jog's view until it is Core's, the lights' rule, the deck's messages |

Each reviews the other's change to a file both use before it lands.

## The display

| Rule | |
|---|---|
| A frame | is built and painted when the card's frame event comes and what is drawn would differ from the last frame: the model's generation moved; a deck's view, compared with the one last drawn, differs; a deck is moving (it plays or is scrubbed), so its lane is placed anew; a waveform's generation moved; a blink's edge is due. A deck's report alone is no cause: a deck publishes every turn |
| Nothing changed | a vertical-blank event is asked in place of a frame, so the thread stays on the display's clock and paints nothing |
| Stop and dark | the thread's wake counter, which a stop adds to, lit or dark. Built for the dark panel, which waits on it alone with no timer; while lit the stop is a flag looked at once a turn |
| Liveness | judged at the program's one-second beat from the count of frames and blanks: none in `config.display.lost_ms` (proposed 2,000; today's limit is 2,079) ends the program with the display's status |
| The card | opened non-blocking; an error on it is the display lost. Built |
| Cost | the paint's and the commit's largest a beat, reset each beat, with the frames painted and skipped |
| The cursor and the focus's mark | draw commands at the list's end, from the model |

The panel's refresh is 61.58 Hz by its timing, 16.24 ms. A frame's deadline is the next
refresh; a frame not ready is shown one refresh late and counted.

## Lights and levels

One module is the only writer of every light and level. Its inputs are each deck's light
messages, the model and the settings; its outputs are bytes, written when they change.
The module is `src/deck/lights/`: built, it holds each deck's rule, the levels and the
stop's dark, and says a jog's header fields and the mixer's buttons' level. The other
carriers below, the levels' settings and the write on change are proposed. Every field
named here is stated in [links.md](links.md) from the firmware's analysis.

| Carrier | Holds | Written by |
|---|---|---|
| The erp controller's state | both decks' twelve colour lights (the pads and the pad mode keys), their sixteen key lights and two USB STOP lights; the REC light, which is the standby light; the key lights' level | the driver's state call |
| A jog's frame, header 4 to 7 | PLAY, CUE, LOOP IN and LOOP OUT; their level; the ring; the display's backlight | the jogs' output |
| The mixer's frame | the mixer section's buttons' level | the mixer's frame, from named fields |
| Twelve LED-class lights | QUANTIZE, USB 1 and 2, MIDI, rekordbox, BROWSE, TAG LIST, INFO, MENU, the rotary selector's, LOAD 1 and 2 | each LED's brightness file (`/sys/class/leds/xz:<name>/brightness`), opened once |
| The backlight | the main panel's level | the backlight's file, opened once |

| Setting | Reaches |
|---|---|
| `display.brightness`, 1 to 1,000 | the backlight: mapped in `board/` onto the driver's `max_brightness`, read at the start, by a curve and from a lowest value that the backlight trial on the unit gives. The kernel's tree gives the driver 3,300 levels that rise with the light |
| `jog.brightness`, 1 to 5 | each jog's header 5, high four bits: the level less one |
| `lights.brightness` | the erp controller's level, which reaches its sixteen key lights; each colour light's own dim flag; each jog's header 4 low four bits and its ring; the mixer's frame's two bits. Not the USB STOP lights or REC, which the level does not reach, nor the twelve LED-class lights: each is a plain output pin, on or off |
| At a start | the program sets every level from the settings in force: the driver puts its state back to unheld, the level with it, when the last writer closes, so no level outlives the program and none needs to |

Based on the firmware's analysis: a jog's key lights are full at two values of their field
and half at every other; its ring is off, dim or bright; its display has five levels and
its backlight is on only with header 7 bit 7; the erp controller ignores light data for
its first 7 s after it starts the machine and while a switch-off waits; no controller
blinks a light for the host but for its own fault flash. So a blink is the module's, two
writes a period, and no timer waits out the 7 s: the standing state is what the driver
sends when the window ends.

Never written: the erp controller's frame byte 111 other than its standby request, byte
110, or the mixer's and jogs' own standby requests, each one-way until a supply cycle.

## What the interface needs of the links

Based on the firmware's analysis a jog discards a display frame whose sequence equals the
last, so a frame written only when its content changed costs the jog nothing; a fragment
owed still goes.

Stated here once; the links' pacing is the kernel project's
(`xz/docs/mculink/spec/README.md`, "The gated links' pacing").

| Need | Bound |
|---|---|
| A control's change reaches the controls thread | within one audio turn, 2.9 ms, of the transfer that carried it. Proposed: the thread is of the default class and its delay is not measured |
| Order | as the controller reported; a gap said by the record's sequence |
| After a gap or an open | every level as it stands, once |
| A written frame | the last one written is the one that stands; a frame not yet sent may be replaced |

The last is not what the driver does for the mixer and the jogs today: each written frame
goes out once, in order, and a write is refused while one waits, which a paced send of
artwork or a waveform relies on. A write that says whether it replaces or follows is asked
of the kernel project (its task `mculink.write-replace`), not worked around here. The third
need is met: at an open the driver passes over what was queued before it, tells the state
first and queues the next good reply.

## Names

| Now | Proposed | Why |
|---|---|---|
| "the power controller", in comments and documents | the erp controller, described as the decks' and power controller | by the firmware's analysis it scans both decks' keys, pads and sliders and lights both decks, and it switches the supply, holds the resets, times the mute and takes the standby request. The node, the calls and every identifier are `erp`, the schematic's name for its nets |
| `outputs`, `Outputs`, `Said.outputs` | mute release | the call sets the one bit that asks it |
| `os/power.zig` | `os/reboot.zig` | the kernel's reboot call; unrelated to the controller |
| `board.links.erp_second_key_byte` | `standby_key_byte` | the key it is |
| `jog_mode` | `vinyl_key` | the key printed VINYL |

## Which clock

| A time here | is measured on |
|---|---|
| An input's time, the timer's deadlines, `motion_ms`, a hold | the program's monotonic clock: the unit's on the unit, the guest's on the emulator. An event node's record carries the kernel's own stamp on that clock, so a key sent over the emulator's monitor needs no stamp of the sender's |
| A frame | the display's frame events, counted: "no frame with nothing changed" is none painted over a count of frame events, and the rate with a deck playing is frames painted for frame events seen |
| At most 63 motion steps a second | publications counted against the program's monotonic clock, whatever the rate motion was sent at; with it, the motion summed equals the motion sent |
| Liveness, `display.lost_ms` | the program's monotonic clock |
| A control's change within one audio turn | the kernel's stamp of the transfer and the program's monotonic clock at the step: one clock |

No machine case of this surface asserts a time on the host's clock: a host-side wait is for
an event (a reader's node open, a node gone) and means hung when it runs out, never slow.

## How it is checked

| Check | Where |
|---|---|
| a key, a motion and a click through the controls thread to a picture | the display area, with the emulator's keyboard and pointer |
| a keyboard plugged, pulled and plugged; a lost uevent | a machine case |
| no frame painted with nothing changed; the rate held with a deck playing | the display area |
| each light as the runner reads it from the emulator | the links area |
| wakes a second of each thread, idle and playing, before and after | INFO, the unit |
| a keyboard and a pointer attached while both decks play: no underrun, no turn over budget | the unit |
| each level of each brightness looked at | the unit |

## Gaps

| Gap | What closes it |
|---|---|
| A second device on the owner's hub is bound by the HID driver and makes no input node | whether it matters: what the device is |
| A deck's light block and each level are stated from the firmware's analysis ([links.md](links.md)) and have not been looked at on the unit | the confirmation [links.md](links.md) lists, "What a look at the unit confirms" |
| The key lights' level is not in the driver's call. From the analysis it has two levels that differ | the kernel project's task `mculink.light-level`; the confirmation |
| A vertical-blank event without a flip: available by the display driver's source, not run | the emulator, if its display model raises the end-of-frame interrupt; then the unit |
| The rate a playing deck's jog display needs | the display looked at on the unit at lower rates |
| A deck key's delay through a thread of the default class | the deck's trace, which holds the driver's stamp and the wake |
