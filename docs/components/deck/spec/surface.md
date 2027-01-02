# The control surface on the XDJ-XZ

**Proposed.** What is built of it is said where it stands. This is what the program
supplies to Core's interface (`docs/spec/ui.md` in ZLKTR-Core): the devices that make its
inputs, the thread that runs its step, the display that shows its model and the lights and
levels it writes. The findings it answers are in Core's `docs/ui-audit.md` and the order
of work in Core's `docs/ui-plan.md`.

Built of it: the controls thread's step gives the controls' actions, the touch screen's
reports and a pointing device's motion, buttons and wheel to Core's `ui.step` on one
`ui.Model`, which holds the menu, the browser, each deck's panel, the pairing box and the
cursor ([controls.md](controls.md), "The controls thread's state"). The screen draws the
cursor's arrow ([screen.md](screen.md)).

Open for the owner, by their numbers in that plan's "Decisions for the owner", where each
has its recommendation and the other choice:

| # | Decision | Decides here |
|---|---|---|
| 7 | Whether the brightness and pointer rows travel on the DJ's drive | the settings under "Lights and levels"; `pointer.speed`, which is Core's (`docs/spec/ui.md`, "Targets, focus and the cursor") |
| 11 | The hotkeys | what a keyboard's key does: "Keyboards and pointers" |
| 16 | How far brightness reaches | the levels each setting has, under "Lights and levels" |

By that plan's steps: the keyboard (step 4) waits on decision 11, and that step's pointer
is built; the levels' settings are rows of step 2, which waits on decisions 2 to 7, 14 and 15, its
brightness rows on 16 as well; the levels (step 6) wait on 16. The controls thread's values
(steps 1 and 3) and the lights' carriers (step 6) wait on none.

The files `threads/Controls.zig`, `control/step.zig`, `links/control_map.zig`,
`threads/Draw.zig` and `threads/screen_model.zig` are also the deck's work's, whose order is
the [foundation plan](../foundation-plan.md): its section 2 takes a deck's controls and their
key rules to Core and leaves the step the menu, the browser, the touch screen, the mixer and
pairing, which are this surface's. Each deck's light state is Core's `deck.lights`, which
the lights module here routes. Whose each part is, is in Core's plan ("What each line of
work owns"); each line of work reviews the other's change to a file both use before it
lands.

## The contract

| Rule | |
|---|---|
| One thread runs the interface | the controls thread is the only caller of `ui.step` (built: `control/step.zig`) and the only writer of what it publishes |
| Every source is an event | a device is read when its node is readable, a frame written when its node is writable, a device found by its uevent. What a deck says is not an event: its published values are read on the thread's tick (`config.control.tick_ms`, 10 ms), and the mute's opening with them, which the driver gives no event (Gaps) |
| A timer is for a deadline | the tick stays for as long as the thread runs, for the decks' reports (Core's `docs/ui-plan.md`, gap 12); a hold, an overlay's end and the cursor's hiding are judged at it. One timer more is armed only while something is due between two ticks: a pointer's summed motion. A save is timed by the settings' keeper, on the disk thread |
| A frame is written when its content changed | to a controller, an LED or the backlight. The driver repeats the standing frame at every transfer by itself |
| Bounded | fixed storage placed before the threads start; a stated most of records a wake; a full ring counted and answered by the levels sent afresh |

## Sources

Built: the erp controller's, the mixer's and a jog's replies, read as the table says; the
touch panel found by its name; the pointing device, whose reports reach `ui.step` as
`ui.Input`s; and the uevent socket for input nodes ([controls.md](controls.md), "Input
devices found" and "A pointing device's reports"). Proposed: the keyboard, a link's node
by uevent, and the `ui.Input` the other rows end in: the step takes the decoder's changes
and the touch's reports themselves until step 3 of the plan.

| Source | Node | Read by | Becomes |
|---|---|---|---|
| The erp controller's reply (keys, pads, sliders, SHIFT) | `/dev/mcu-erp` | the controls thread, on readiness, at most `config.control.records_a_wake` | controls through `links/control_map.zig`, the file with a reply's bytes (the switch's, the SHIFT keys' and the second key's offsets are `board/links.zig`'s); then `ui.Input.action` |
| The mixer's reply (the browse encoder, LOAD, the mixer's keys) | `/dev/mcu-mixer` | the same | the same |
| A jog's reply | `/dev/mcu-jog-l`, `-r` | its deck's thread, each audio turn | the deck's own; not the interface's |
| The touch panel | the input node named by `config.touch` | the controls thread | `ui.Input.touch`, after the panel's settling |
| A keyboard | every input node with a key code the key table maps | the controls thread | `ui.Input.key` and `text`; the step binds them |
| A pointing device | every input node with relative axes | the controls thread | `ui.Input.motion`, `button`, `wheel` |
| Devices coming and going | a uevent socket of the controls thread's own, input and link nodes | the controls thread | a node opened or closed; `ui.Input.device` |

### Keyboards and pointers

The kernel builds the generic HID and event drivers, so a USB keyboard or pointer is an
event node with no driver of this program's. Read on the unit (2026-12-24, kernel key
5673a1b1) with a keyboard with a pointer on a hub: the one device made four nodes
(a keyboard with LEDs and repeat; system control; consumer control; a pointer with left,
right and middle buttons, X, Y and a wheel).

| Rule | |
|---|---|
| Found | by capability, never by name or number: at start one scan of the input class, then by uevent. A node is opened as a keyboard if it has `EV_KEY` with at least one code the key table maps, as a pointer by its relative axes; a node may be both. The touch panel is the one node found by name, and the power switch's node, whose one key the table does not map, is left to the supervisor. Built for the pointer and the touch panel: [controls.md](controls.md), "Input devices found" |
| How many | at most `config.control.input_devices` nodes. Built for pointers ([controls.md](controls.md), "Input devices found"); a keyboard's nodes are proposed to count among them |
| The clock | each node set to the monotonic clock, so an event's time is on the clock a link's reply is stamped by |
| A wake | at most `config.control.input_events_a_wake` (proposed 16) events a keyboard's node |
| A pointer | built: its reader is [links.md](links.md), "A pointing device", and what the step is given of it, how often, and what is published is [controls.md](controls.md), "A pointing device's reports" |
| Key codes | Linux key codes to `ui.Key` by one table in `os/`; a character by a US layout until a setting names another |
| Repeats | the kernel's repeat is passed with its flag; the step drops it for a key bound to a deck's control |
| A loss | `SYN_DROPPED`: the node's key and button levels are read again and sent as levels. A lost uevent: the class is scanned again. Built for a pointer's buttons ([links.md](links.md), "A pointing device") and for the scan ([controls.md](controls.md), "Input devices found") |
| Gone | the node closed, its held keys released, `ui.Input.device` sent when the last keyboard or pointer goes. Built for pointers |
| Not opened | a node with no mapped key and no relative X and Y. A system or consumer control node is opened only if the key table maps one of its keys; the proposed table maps none |

## The controls thread

One thread, one wait, four values each with one turn.

| Value | Owns | Wakes on |
|---|---|---|
| The surface | the links' readers, the touch and input nodes, the decoder and `ui.Model`; `ui.step`, and the calls that drive the deck's controls' step, whose state is the deck's | a node readable; the tick; the summed motion's time |
| The machine | start, the mute's release, stop, standby | what it waits for, while it waits ([machine.md](machine.md)): the erp controller's or the mixer's node writable, in the thread's wait; the decks' reports, the draw thread's word and the mute's opening (Gaps), each read at the tick |
| The jogs' output | each jog's frame: its face from the deck's view and the model's settings | a view changed or a fragment owed, then the node writable |
| The lights | every light and level, but for the backlight's write, which is the draw thread's: see below | the tick: the decks' reports, a setting and a blink's edge as it finds them |

What it publishes: the model, when it changed; the status (link counts, losses, the
machine's state) at its own beat. What it is sent: the listing's summary, the pairing, the
store's state. What it reads of each deck: its report at the tick, and its track's points
when they change.

A deck has no ring up to the controls (Core's `docs/spec/deck-transport.md`, "What a deck
says, and whose files"). What this thread does with what it reads:

| Of a deck's report | |
|---|---|
| The lights | to the lights' value at the tick: shown a tick late, or two when the read meets the deck's write |
| A refusal | a press the deck's state refuses (a loop key with no beat grid, a pad with no point, an empty deck) is counted by the deck. Built: one count a deck, which says how many and not why. Proposed: a count a reason, by Core's reasons, in the deck's report; and, if the owner's decision 18 of Core's plan is answered so, the controls thread sends the step `deck_refused` with the deck and the reason when a count moves, and the model marks that deck's panel with the reason for `constants.ui.refusal_ms` (proposed 1,000). No line is logged a press |

## The display

| Rule | |
|---|---|
| A frame | is built and painted when the card's frame event comes and what is drawn would differ from the last frame, by Core's list (`docs/spec/ui.md`, "Work and storage"). On this target a deck's view is compared with the one last drawn, and a deck that plays or is scrubbed is moving, so its lane is placed anew. A deck's report alone is no cause: a deck publishes every turn |
| Nothing changed | a vertical-blank event is asked in place of a frame, so the thread stays on the display's clock and paints nothing |
| Stop | a flag the thread looks at once a turn; it draws nothing more, and leaves once the frame given is shown or late. Built |
| Liveness | judged at the program's one-second beat from the count of frames and blanks: none in `config.display.lost_ms` (proposed 2,000; today's limit is 2,079) ends the program with the display's status |
| The card | opened non-blocking; an error on it is the display lost. Built |
| Cost | the paint's and the commit's largest a beat, reset each beat, with the frames painted and skipped |
| The cursor and the focus's mark | draw commands at the list's end, from the model |

The panel's refresh is 61.58 Hz by its timing, 16.24 ms (`board.panel`). A frame's deadline is the next
refresh; a frame not ready is shown one refresh late and counted.

## Lights and levels

One module, `src/deck/lights/`, says every light and level. Built: it holds each deck's
rule, the levels and how far each carrier has come up at a start; it says a jog's header
fields and the mixer's buttons' level, which go out in those frames; it is the writer of each deck's block of the
erp controller's state and of the twelve LED-class lights, each written when it changes;
and its backlight is held and written by the draw thread, which orders the light with the
frames it gives: 0 when the display is lost, and at a start that finds it off 0 before the
display's mode; then one below the default raised to it from where it stands, once the controls say
the panel may come up. A
stop writes no light. A light no spec gives a meaning is dark ([links.md](links.md), "The lights
module"). Proposed: its inputs
each deck's report, the model and the settings; the backlight's level from
`display.brightness`, still the draw thread's write, after the frame is given; the key
lights' level; the levels' settings; a jog's frame written on change; and each file opened
once, where a write opens it today. Every field named here is stated in
[links.md](links.md) from the firmware's analysis.

| Carrier | Holds | Written by |
|---|---|---|
| The erp controller's state | both decks' twelve colour lights (the pads and the pad mode keys), their sixteen key lights and two USB STOP lights; the REC light, which is the standby light; the key lights' level | the driver's state call |
| A jog's frame, header 4 to 7 | PLAY, CUE, LOOP IN and LOOP OUT; their level; the ring; the display's backlight | the jogs' output |
| The mixer's frame | the mixer section's buttons' level | the mixer's frame, from named fields |
| Twelve LED-class lights | QUANTIZE, USB 1 and 2, MIDI, rekordbox, BROWSE, TAG LIST, INFO, MENU, the rotary selector's, LOAD 1 and 2 | the module, to each LED's brightness file (`/sys/class/leds/xz:<name>/brightness`) |
| The backlight | the main panel's level | the draw thread, to the backlight's file |

| Setting | Reaches |
|---|---|
| `display.brightness`, 1 to 1,000 | the backlight: mapped in `board/` onto the driver's `max_brightness`, read at the start, by a curve and from a lowest value that the backlight trial on the unit gives. The kernel's tree gives the driver 3,300 levels that rise with the light |
| `jog.brightness`, 1 to 5 | each jog's header 5, high four bits: the level less one |
| `lights.brightness`, `dim` or `bright` | the erp controller's level, which reaches its sixteen key lights: 2 at `bright`, which lights them in every scan, and 0 at `dim`, about half. Each jog's header 4 low four bits, its key lights: 2 and 0, full and half. Its ring, header 5 low four bits: 2 and 1, bright and dim. The mixer's frame's two bits, its buttons' level less one: 2 and 0. Each colour light: at `dim` its own dim flag, with its counts sent lower ([links.md](links.md), "The colours' counts"). The values at `bright` are those sent today (`config.lights.levels`, and the driver's 2); those at `dim` are proposed. Not the USB STOP lights or REC, which the level does not reach, nor the twelve LED-class lights: each is a plain output pin, on or off |
| At a start | the program sets every level from the settings in force. Of what the last run left, the erp controller's lights and their level are kept by its driver, which takes back the outputs' release alone at the last writer's close; a jog's and the mixer's last frame is repeated by the driver; and the kernel keeps the panel's picture and its light. Each stands until the start comes to it ([machine.md](machine.md)) |

Based on the firmware's analysis ([links.md](links.md)) no controller blinks a light for
the host, so a blink is the module's, two writes a period. The erp controller takes no
light data in its first 7 s after it starts the machine, and no timer waits that out: the
standing state is what the driver sends when the window ends.

## What the interface needs of the links

Based on the firmware's analysis a jog discards a display frame whose sequence equals the
last, so a frame written only when its content changed costs the jog nothing; a fragment
owed still goes.

Stated here once; the links' pacing is the kernel project's
(`xz/docs/mculink/spec/README.md`, "The gated links' pacing: the firmware, stock's host, and
two changes").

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
| `outputs`, `Outputs`, `Said.outputs` | mute release | the call sets the one bit that asks it |
| `os/power.zig` | `os/reboot.zig` | the kernel's reboot call; unrelated to the controller |
| `board.links.erp_second_key_byte` | `standby_key_byte` | the key it is |
| `jog_mode` | `vinyl_key` | the key printed VINYL |

## Which clock

| A time here | is measured on |
|---|---|
| An input's time, the timer's deadlines, `motion_ms`, a hold | the program's monotonic clock: the unit's on the unit, the guest's on the emulator. An event node's record carries the kernel's own stamp on that clock, so a key sent over the emulator's monitor needs no stamp of the sender's |
| A frame | the display's frame events, counted: "no frame with nothing changed" is none painted over a count of frame events, and the rate with a deck playing is frames painted for frame events seen |
| A motion given the step no more often than once in `motion_ms` | the kernel's stamp of each report and the time the sum is due at, both on the program's monotonic clock, whatever the rate motion was sent at; with it, the motion summed equals the motion sent |
| Liveness, `config.display.lost_ms` | the program's monotonic clock |
| A control's change within one audio turn | the kernel's stamp of the transfer and the program's monotonic clock at the step: one clock |

No machine case of this surface asserts a time on the host's clock: a host-side wait is for
an event (a reader's node open, a node gone) and means hung when it runs out, never slow.

## How it is checked

| Check | Where |
|---|---|
| a key, a motion and a click through the controls thread to a picture | the display area, with the emulator's keyboard and pointer. Built for the pointer in two parts that meet at `Controls.Said.cursor`: the device's motion and click to what the controls thread says, in the far area; and the cursor that word says to the picture, in the display area, where the case publishes the place. No case carries a motion from the device to the picture: the cursor is hidden a while after its last use, in the machine's time, and the runner takes the picture in the host's |
| a keyboard plugged, pulled and plugged; a lost uevent | a machine case |
| which nodes are opened, as what: a keyboard, a pointer, both, neither, from made capability bits | a host test |
| `SYN_DROPPED`: the key and button levels read again and sent as levels | a host test, from a made stream of events |
| motion sent to the emulator's pointer more often than once in `motion_ms`: a motion given the step no more often than that, and the motion summed equal to the motion sent | a machine case. Built: the motions given the step counted from made reports in `tests/system/deck/controls_test.zig`, the sum and fewer motions than reports in the far area. Publications are counted by no test ([controls.md](controls.md), "A pointing device's reports") |
| no frame painted with nothing changed; the rate held with a deck playing | the display area |
| each light as the runner reads it from the emulator | the far area. Built for the erp controller's state, read at its far end, and the LED devices, read back |
| wakes a second of each thread, idle and playing, before and after | INFO, the unit |
| a keyboard and a pointer attached while both decks play: no underrun, no turn over budget | the unit |
| each level of each brightness looked at | the unit |

## Gaps

| Gap | What closes it |
|---|---|
| In the reading above (the unit, 2026-12-24, kernel key 5673a1b1) a second device on the same hub is bound by the HID driver and makes no input node | its report descriptor, read on the unit, which says what it is |
| A deck's light block and each level are stated from the firmware's analysis ([links.md](links.md)) and have not been looked at on the unit | the confirmation [links.md](links.md) lists, "What a look at the unit confirms" |
| The key lights' level is not in the driver's call. From the analysis it has two levels that differ | the kernel project's task `mculink.light-level`; the confirmation |
| A colour light's dim is its own flag with its counts sent lower ([links.md](links.md), "The colours' counts"), and the deck's lights' rule already shows a pad mode key not chosen that way. At `lights.brightness` `dim` the chosen key would look as the others do | a way to tell the chosen key apart at `dim`, decided with the levels (decision 16) |
| The mute's opening has no event a wait can hold: the driver's `poll` says a node readable or writable, and its wait for the mute is a blocking call | an event for it in the driver's `poll`, which no task of the kernel project names yet; until then the machine reads the state at a timer's beat while it waits for the mute, and at no other time |
| A vertical-blank event without a flip: available by the display driver's source, not run | the emulator, if its display model raises the end-of-frame interrupt; then the unit |
| The rate a playing deck's jog display needs | the display looked at on the unit at lower rates |
| A deck key's delay through a thread of the default class | the deck's trace, which holds the driver's stamp and the wake |
