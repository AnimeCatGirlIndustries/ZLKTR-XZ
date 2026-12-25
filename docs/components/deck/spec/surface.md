# The control surface on the XDJ-XZ

**Proposed; nothing here is in code.** What this program supplies to Core's interface
(`docs/spec/ui.md` in ZLKTR-Core): the devices that make its inputs, the thread that runs
its step, the display that shows its model and the lights and levels it writes. The
findings it answers are in Core's `docs/ui-audit.md` and the order of work in Core's
`docs/ui-plan.md`. It replaces the proposal on `wip/surface-api-plan`.

The files `threads/Controls.zig`, `control/step.zig`, `links/control_map.zig`,
`threads/Draw.zig` and `threads/screen_model.zig` are also the deck's work's. No step here
edits them before the split below is agreed in writing with that work.

## The contract

| Rule | |
|---|---|
| One thread runs the interface | the controls thread is the only caller of `ui.step` and the only writer of what it publishes |
| Every source is an event | a device is read when its node is readable, a frame written when its node is writable, a device found by its uevent. No timer asks whether something changed |
| A timer is for a deadline | one timer, armed to the nearest thing due (a hold, an overlay's end, the cursor's hiding, a save), and not armed when nothing is |
| A frame is written when its content changed | to a controller, an LED or the backlight. The driver repeats the standing frame at every transfer by itself |
| Bounded | fixed storage placed before the threads start; a stated most of records a wake; a full ring counted and answered by the levels sent afresh |

## Sources

| Source | Node | Read by | Becomes |
|---|---|---|---|
| The decks' controller's reply (keys, pads, sliders, SHIFT) | `/dev/mcu-power` | the controls thread, on readiness, at most `config.control.records_a_wake` | controls through `links/control_map.zig`, the only file with a reply's bytes; then `ui.Input.action` |
| The mixer's reply (the browse encoder, LOAD, the mixer's keys) | `/dev/mcu-mixer` | the same | the same |
| A jog's reply | `/dev/mcu-jog-l`, `-r` | its deck's thread, each audio turn | the deck's own; not the interface's |
| The touch panel | the input node named by `config.control.touch` | the controls thread | `ui.Input.touch`, after the panel's settling |
| A keyboard | every input node with key codes of a keyboard | the controls thread | `ui.Input.key`, `text`, and `action` through `ui.keys` |
| A pointing device | every input node with relative axes | the controls thread | `ui.Input.motion`, `button`, `wheel` |
| Devices coming and going | a uevent socket of the controls thread's own, input and link nodes | the controls thread | a node opened or closed; `ui.Input.device` |

### Keyboards and pointers

The kernel builds the generic HID and event drivers, so a USB keyboard or pointer is an
event node with no driver of this program's. Based on a reading of the unit with a
keyboard with a pointer on a hub: one such device made four nodes (keys with LEDs and
repeat; system control; consumer control; a pointer with keys and relative axes).

| Rule | |
|---|---|
| Found | by capability, never by name or number: at start one scan of the input class, then by uevent. A node is a keyboard if it has `EV_KEY` with letter keys, a pointer if it has `EV_REL` with X and Y |
| How many | at most `config.control.input_devices` (proposed 8) nodes open; one more is counted and left |
| The clock | each node set to the monotonic clock, so an event's time is on the clock a link's reply is stamped by |
| A wake | at most `config.control.input_events_a_wake` events a node; motion summed to one input |
| Key codes | Linux key codes to `ui.Key` by one table in `os/`; a character by a US layout until a setting names another |
| Repeats | the kernel's repeat is passed for an interface key and dropped for a key bound to a deck's control |
| A loss | `SYN_DROPPED`: the node's key levels are read again and sent as levels. A lost uevent: the class is scanned again |
| Gone | the node closed, its held keys released, `ui.Input.device` sent when the last keyboard or pointer goes |
| Not taken | system and consumer control keys are read as keys; a node with neither capability is not opened |

## The controls thread

One thread, one wait, four values each with one turn.

| Value | Owns | Wakes on |
|---|---|---|
| The surface | the links' readers, the touch and input nodes, the decoder, `ui.Model` and the deck controls' state; `ui.step` | a node readable; the timer |
| The machine | start, the mute's release, stop, standby | the decks' controller's node writable, while it waits |
| The jogs' output | each jog's frame: its face from the deck's view and the model's settings | a view changed or a fragment owed, then the node writable |
| The lights | every light and level: see below | a deck's light message; a setting; a blink's next edge |

What it publishes: the model, when it changed; the status (link counts, losses, the
machine's state) at its own beat. What it is sent: each deck's messages (a row it took, a
light's transition), the listing's summary, the pairing, the store's state.

## The display

| Rule | |
|---|---|
| A frame | is built and painted when the card's page-flip event comes and the model's, a deck's or a waveform's generation moved since the last frame |
| Nothing changed | a vertical-blank event is asked in place of a frame, so the thread stays on the display's clock and paints nothing |
| Stop and dark | the thread's eventfd; no timer while dark |
| Liveness | judged at the program's one-second beat from the count of frames and blanks: none in `config.display.lost_ms` ends the program with the display's status |
| The card | opened non-blocking; an error on it is the display lost |
| Cost | the paint's and the commit's largest a beat, reset each beat, with the frames painted and skipped |
| The cursor and the focus's mark | draw commands at the list's end, from the model |

The panel's refresh is 61.58 Hz by its timing, 16.24 ms. A frame's deadline is the next
refresh; a frame not ready is shown one refresh late and counted.

## Lights and levels

One module is the only writer of every light and level. Its inputs are each deck's light
messages, the model and the settings; its outputs are bytes, written when they change.

| Carrier | Holds | Written by |
|---|---|---|
| The decks' controller's state | both decks' panel and pad lights; the standby light; the lights' level | the driver's state call |
| A jog's frame, header 4 to 7 | PLAY, CUE, LOOP IN and LOOP OUT; their level; the ring; the display's backlight | the jogs' output |
| The mixer's frame | the mixer section's buttons' level | the mixer's frame, from named fields |
| Twelve LED-class lights | QUANTIZE, USB 1 and 2, LOAD 1 and 2, BROWSE, TAG LIST, INFO, MENU and the rest | each LED's brightness file, opened once |
| The backlight | the main panel's level | the backlight's file, opened once |

| Setting | Reaches |
|---|---|
| `display.brightness`, 1 to 6 | the backlight: 10, 20, 42, 89, 159, 248 of 248 |
| `jog.brightness`, 1 to 5 | each jog's header 5, high four bits: the level less one |
| `lights.brightness` | the decks' controller's level field; each jog's header 4 low four bits and its ring; the mixer's frame's two bits |

Based on the firmware's analysis: a jog's key lights are full at two values of their field
and half at every other; its ring is off, dim or bright; its display has five levels and
its backlight is on only with header 7 bit 7; the decks' controller ignores light data for
its first 7 s after it starts the machine and while a switch-off waits; no controller
blinks a light for the host but for its own fault flash. So a blink is the module's, two
writes a period, and no timer waits out the 7 s: the standing state is what the driver
sends when the window ends.

Never written: the decks' controller's frame byte 111 other than its standby request, byte
110, or the mixer's and jogs' own standby requests, each one-way until a supply cycle.

## What the interface needs of the links

Stated here once; the links' pacing is the kernel project's
(`xz/docs/mculink/spec/README.md`, "The gated links' pacing").

| Need | Bound |
|---|---|
| A control's change reaches the controls thread | within one audio turn, 2.9 ms, of the transfer that carried it |
| Order | as the controller reported; a gap said by the record's sequence |
| After a gap or an open | every level as it stands, once |
| A written frame | the last one written is the one that stands; a frame not yet sent may be replaced |

The last is not what the driver does for the mixer and the jogs today: a write is refused
while one waits. It is asked of the kernel project, not worked around here.

## Names

| Now | Proposed | Why |
|---|---|---|
| the power controller, `mcu-power`, `Id.power` | the decks' controller, `mcu-decks` | by the firmware's analysis it scans both decks' keys, pads and sliders and lights both decks, besides the supply and the mute |
| `outputs`, `Outputs`, `Said.outputs` | mute release | the call sets the one bit that asks it |
| `os/power.zig` | `os/reboot.zig` | the kernel's reboot call; unrelated to the controller |
| `board.links.power_second_key_byte` | `standby_key_byte` | the key it is |
| `jog_mode` | `vinyl_key` | the key printed VINYL |

The node's name is the kernel's and the emulator's as well: one landing across the
projects, with the kernel key that adds the lights' level.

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
| The pointer's buttons and wheel, and a second device on the same hub that is bound and has no input node | the unit: each node's capability bits |
| Which byte of a deck's light block is which light; what each value of the level field looks like | a sitting, each set alone |
| The lights' level is not in the driver's call | the kernel project |
| A vertical-blank event without a flip from this display's driver | the emulator, then the unit |
| The rate a playing deck's jog display needs | the display looked at on the unit at lower rates |
| The emulator plugs no keyboard or pointer | the emulator's launcher |
| A deck key's delay through a thread of the default class | the deck's trace, which holds the driver's stamp and the wake |
