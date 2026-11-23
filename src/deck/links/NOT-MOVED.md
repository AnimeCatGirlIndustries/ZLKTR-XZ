# Links: what was left in xzii, and what brings each back

xzii's `deck/input/` is 1,135 lines in five files: `mcu.zig` (407), `controls.zig` (300),
`panel.zig` (93), `outframe.zig` (137) and `touch.zig` (198). All five ran in xzii's program.
They have moved, restructured; this file is the map of where each went, of what did not
move and what would bring it, and of what never will. A links branch that brings something
over removes its row; one that leaves something new behind adds one.

Paths are in `../xzii` at its last `main`, `bfd982e7`. Sizes are lines of code with their
comments, without tests.

## Moved

| What | Where in xzii | Here |
|---|---|---|
| Which microcontrollers there are, each one's node, name and lengths: five switches in three files | `input/mcu.zig:30-82`, `input/controls.zig:77-84` (`covered`), `input/outframe.zig:41-49` (`writeLen`) | one table, `src/board/links.zig` |
| The check, written twice | `input/panel.zig:10-20`, `input/outframe.zig:87-94` | `board.links.check`, once |
| A deck's index, `2` and `u1` written where each was needed | `input/panel.zig:22-25` (`jog.decks`) | `board.Deck`, `board.decks` (zlktr-core's review, R10) |
| One read as a record | `input/mcu.zig:83-131, 278-320` (`parse`) | `record.zig`: a function of the bytes that counts nothing; a state is `answering` or `not_answering` with its reason (R19) |
| The control map and its decoder, and the jog links' decoder over it | `input/controls.zig:15-75, 86-212`, `input/panel.zig:26-55` | `control_map.zig`: one decoder. `Control` is a union over `board.Deck` (R10). A row says what its value is to the decoder: a control, a deck's jog period, or a known byte bound to nothing |
| Touch: the event, the report and its decoder, the line to the panel's pixels, the smoother | `input/touch.zig` | `touch.zig`, as it was. Its numbers (the device's name, the line, the pressure limit, the smoothing, the panel's pixels) are the deck's own, in `src/deck/config.zig`: xzii's `board.zig:89-91, 102-109` and `config.zig:215-217` |
| Reading a node and owning it: open, the next record, a node that has gone, the outputs call on the power controller's node | `input/mcu.zig:21-28, 133-165, 206-276` | `Reader.zig` and `Link.zig`: reading split from owning. A reader holds the counts and no descriptor; a link owns its node as a descriptor it has or has not (R19: no `fd = -1`, no `borrowed`). `outputsState` is `outputsAsked` |
| The frame written to a link at each open | `input/outframe.zig`, `input/mcu.zig:166-192` (`open`, `writeIdle`) | `idle_frames.zig`, and `Link.open` writes it. The four recorded frames are xzii's, byte for byte. `writeLen` is the board's table's; the second `crc16` is `board.links.check`; `idleAtOpen` is `idle_frames.of` giving none for the power controller. A write refused because the frame before still waits is counted and no longer logged as an error: the frame that stands is an idle frame too |

## Not moved

| What | Where in xzii | Size | Its tests in xzii | What it is for | What must exist before it comes |
|---|---|---|---|---|---|
| `Id.fromNode` | `input/mcu.zig:60-69` | 10 | part of "each device has its node name and frame length" | which link a device event's node belongs to | its caller: the I/O thread opening a node again when its device is added (xzii `runtime/Panel.zig`, `device`) |
| `Link.adopt` and `borrowed` | `input/mcu.zig:152-154, 194-199, 233-236` | 12 | | a link read on a descriptor another thread opened: the mixer's, lent to the timing thread | replaced, not moved: the thread that is lent a descriptor holds a `Reader` and no link, and calls `begin` when it is lent one. The loan itself is the runtime's (xzii `runtime/Panel.zig`, `Loan`; `runtime/MixerSource.zig`) |
| `Reason.none` | `input/mcu.zig:104` | 1 | | the reason of a device that is answering | replaced: a device that is answering has no reason |
| `Link.gone` | `input/mcu.zig:144-145` | 2 | | how many times a node went away under the program | never: it was counted in five places and read by none, not the stats either. A node that has gone is told as `gone` by the reader and said in the log by its caller |
| The cases `ch1_fader_up`, `ch2_fader_up` and `deck_quantize` of `Control` | `input/controls.zig:21-24` | 3 | "a button is a bit, a fader's stop a byte…" | a channel fader off its bottom stop; the DECK QUANTIZE button | a binding that acts on each: xzii's controller bound none of the three (`ui/Controller.zig:66-70`). Their rows are in the map as known bytes, so that a change of one is not counted as a change the map does not know; a row gets its control in the change that binds it. xzii's controller counted a change it had no binding for (`unbound`, `ui/Controller.zig:154`), and nothing read the count |
| The cases `jog_period_1`, `jog_period_2` of `Control` | `input/controls.zig:25-27` | 3 | in `panel.zig`'s one test | a jog's period told as a change | a reader of the change: xzii's controller bound neither, and only the stats read the period the decoder kept. The decoder keeps it here too. The jogs are to be read by the deck threads (xzii's task `deck.jog-path`), and the case comes with that |
| The second `Point` | `ui/Controller.zig:131` | 1 | | a pixel of the scene, the same thing as touch's `Point`: xzii's `runtime/Touch.zig:99-105` copied one into the other field by field | never: the controller takes `touch.Point`, or both take the scene's when the scene moves and has one |
| The evdev codes as public names (`ev_syn`, `btn_touch`, …) | `input/touch.zig:23-30` | 8 | | the kernel's numbers for the events the decoder reads | they moved, private to the decoder: nothing else read them |
| `stampCrc` | `input/controls.zig:127-130` | 4 | used by four | a frame given its check | never: only tests and `panel_probe` called it. A test that needs a checked frame makes one in its own block; the frame written at an open is stamped where it is written |
| `Row.standing` and `Standing` | `input/controls.zig:45-47, 55` | 4 | | how a row of the map is known: seen and confirmed on the unit, seen once, or from the vendor's published source only | never as a field: no code read it. Each row says its standing in its comment; the evidence is xzii's `docs/boards/xdj-xz/panel-protocol.md` |
| `panel.Decoder` as a second decoder, and its sums `jog_ok`, `jog_bad_crc` | `input/panel.zig:26-55` | 30 | 1 | the jog links' counts and each deck's jog period, copied out of the map's decoder at every reply | never as a wrapper: the one decoder keeps the period and each link's counts, and the stats add the two jog links' when they print `jog.ok` and `jog.bad_crc` |
| `panel_probe` | `panel_probe.zig` | | | the links read and shown from a shell | the probes (the takeover's stream I) |

## What behaves differently from xzii

The moves above changed shape, not behaviour, except here.

| What | xzii | Here | Why |
|---|---|---|---|
| A write at an open that the driver refuses with `EAGAIN` | counted in `refused` and logged as an error (`input/mcu.zig:185-189`) | counted in `refused`, not logged (`Link.zig`, `writeIdle`) | the frame written before still waits, and that frame is an idle frame too: nothing is wrong on the wire, and the count is the published `mcu.<label>.refused`. Any other refusal is still an error line |
| A reply that is not its link's length, given to the decoder | checked over the link's covered bytes whatever followed them (`input/controls.zig:121-125`, `crcValid`) | counted as a failed check (`control_map.zig`, `feed`) | a frame is exactly a reply: `record.parse` gives no other |
| A jog's period | told to the controller as a change, which had no binding for it | kept by the decoder, told to nobody | nothing acted on it; the stats read the kept value |

## What a link is sent

What the kernel session said of the written side (2026-11-22), which is what the write at an
open rests on. The driver's spec is xz-linux `xz/docs/mculink/spec/README.md`; the design
that is to change it is its `notes/write-ring.md`.

| | |
|---|---|
| What goes out | On every transfer the driver sends zeros until the first write since it bound, then the frame last written. That frame stands until the next write, across every close and open of the node |
| So one write is all of it | xzii's program writes one frame to the panel, the mixer and each jog at each open, and nothing after. That frame is then on the wire at every transfer, with the counter and the check it was written with |
| The polled links (`power`, `panel`) | transfer every 2 ms from binding, whatever was written. The power controller is written no frame by the program: its outputs are opened and closed by a call on its node, and sent zeros they are muted |
| The gated links (`mixer`, the jogs) | exchange whenever the microcontroller asserts its ready line, from binding. A write does not start exchanges. On the unit all three exchanged from the first second, before the program's first frame |
| So a reader needs no write | replies arrive with nothing written: one after every open, one when the reply changes, one when a device answers again |

To leave the program for the driver, decided by Colin on 2026-11-19 and not yet built
(xz-linux's tasks `mculink.tx-fields` and `mculink.tx-ring`): the counter the mixer's and the
jogs' frames carry, and every written frame's check. The driver is then to stamp both on
each frame it sends, and later a mapped ring replaces the write. The content of a frame
stays the program's. Until the locked kernel has it, the frame written at an open carries
the program's counter and check as xzii's did (`idle_frames.counterAt`, `Link.counter`,
the stamp in `idle_frames.of`), and that code goes in the change that takes the kernel's.

## Published names that are not here yet

`/run/deck.stats` prints these (xzii `runtime/counters.zig:69-92, 123-124`). They say `mcu`,
`jog` and `panel` where the code here says links. They are published, so they are kept as
they are when the stats move; nobody renames them to match the code.

| Name | Is |
|---|---|
| `mcu.<label>.frames`, `.lost`, `.malformed`, `.unknown` | replies read; replies the reader was too slow for; reads that were not a record; records of a kind not known |
| `mcu.<label>.open`, `.answering` | whether the node is open; whether the device answers |
| `mcu.<label>.written`, `.refused` | frames written; writes the driver refused |
| `mcu.mixer.passed`, `mcu.mixer.dropped` | the mixer's records passed from the timing thread to the I/O thread, and those there was no room for |
| `jog.ok`, `jog.bad_crc` | the jog links' replies that passed the check, and that failed it |
| `jog.period.0`, `jog.period.1` | each deck's jog period as last read |
| `panel.uncharted` | replies in which a byte changed that the map does not know |
| `touch.open`, `touch.reports` | whether the touch device is open; reports read |

`<label>` is `board.links.Link.label`: `power`, `panel`, `mixer`, `jog-l`, `jog-r`.

## The runtime's, later

Not this stream's part, and named here so that the links' callers are found: xzii's
`runtime/Panel.zig` (373 lines: the nodes opened and read on the I/O thread, the mixer's node
lent to the timing thread, a node opened again on a device event, the outputs opened again
when the power controller answers again), `runtime/Touch.zig` (116), `runtime/MixerSource.zig`
(509) and `platform/Events.zig` (460). The remaining parts of the review's R19 (the loan as
`fd == -1`, `Watch`, `Forward.handed`) are theirs, as R21 and R22 are the controller's.
