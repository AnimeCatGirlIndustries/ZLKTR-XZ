# The machine's state

How the machine is brought up and taken down: the outputs, the streams, the mixer, the
lights, the screen and the jogs' displays. The first half says what the program does today.
The second, **Proposed**, is one owner of that state; none of it is built, and what is felt
at the unit in it is for the owner to read first.

## Today

No part of the program holds the machine's state. What state there is, is the order of the
code in `src/deck/app/lifecycle.zig` (`run` and its deferred stops), one enum for the
outputs in the controls' step (`control/step.zig`, `State.outputs`), and each deck thread's
phase (`threads/deck_phase.zig`). Standby is not built.

### The start, as it happens

| | What happens to the machine | Where it is decided |
|---|---|---|
| 1 | The kernel's link driver clocks every link from its binding. A link nothing has written is sent zeros, which carry no check a microcontroller accepts. The power controller is assumed to keep the outputs muted on them: it is not known what it does with frames it refuses, and it may hold the last frame it accepted | the kernel |
| 2 | The supervisor writes the governor, places the audio interrupt, sets the identity, brings the interface up and starts the program | `src/supervisor/plan.zig` |
| 3 | Each deck's thread opens its sound device, asks its stream, prepares it and writes blocks of silence from its first turn: the card's streams run from here. It opens its jog's node to read | `threads/deck.zig`, `audio/Output.zig` `open` |
| 4 | The controls thread opens the five links in the board's order (power, panel, mixer, the two jogs). Opening writes nothing: the panel's and the mixer's frames are the machine's owner's to write, in its steps; the jogs' displays are written from its panel step. The power controller is written nothing | `threads/Controls.zig` `run`, `links/Link.zig` `open` |
| 5 | The draw thread opens the display and shows its first frame. The backlight is as the kernel left it | `threads/Draw.zig` |
| 6 | The machine's owner takes the start's steps in order (below, "What is built") and asks the outputs open at the first tick on which their conditions all hold, with no wait of a fixed time | `machine/root.zig`, run by `threads/Controls.zig` |

### The stop, as it happens

| | What happens to the machine | Where |
|---|---|---|
| 1 | Both decks are asked to stop: 35 blocks of fade, then two periods of silence, then each says it is done | `lifecycle.zig`'s deferred stop, `threads/deck_phase.zig` |
| 2 | The controls thread waits for both, 500 ms at the most, asks the outputs down, and closes the links | `threads/Controls.zig` `run` |
| 3 | The deck threads end and their devices close; the draw thread stops, the last frame left on the panel and the backlight as it was; the network and disk threads stop | `lifecycle.zig` |
| 4 | The supervisor lets the volumes go and asks the kernel for the end; the last frame to the power controller is the kernel's | [supervisor](../../supervisor/spec/README.md), "How a run ends" |

### What the review found

| | Finding | Source |
|---|---|---|
| 1 | The time that held the outputs down was counted on the kernel's clock since its start (10 s), not from anything the program did: a timer standing in for the machine's state, against the owner's decision (below, "When the outputs are released"). The outputs are now asked on the state alone | `control/step.zig`, `config.zig` |
| 2 | The reason for the 10 s was never known (`config.zig` says so): it was a time found by ear at cold starts, standing in for an order | `config.zig` |
| 3 | Nothing is said when the outputs come up, when a link's first frame is written, or when a stream starts. The stop says its steps; the start says `started` twice | `threads/Controls.zig`, `lifecycle.zig` |
| 4 | A link's first frame is a side effect of opening its node, in the order of the board's table. A node that goes and comes back mid-run is opened the same way: the mixer is written its idle frame again with the outputs up | `links/Link.zig` `open` |
| 5 | The outputs are a call that can be owed: with the power controller's node not open the request is kept and tried each tick. At a stop with that node closed the outputs stay up | `threads/Controls.zig` `outputs`, `outputs_owed` |
| 6 | A program that ends by itself (a fault, a kill) takes nothing down: the outputs are left as the driver last held them, open, with the streams gone, which may itself be heard. The supervisor then starts it again, which is finding 1 | `lifecycle.zig`; the kernel's driver |
| 7 | "The decks are silent" is each deck thread's own word about what it wrote. Nothing asks whether the mixer has taken its frame or the card's clocks have run a period before the outputs open | `control/step.zig` |
| 8 | The screen and the backlight have no part in the start or the stop: the first frame is drawn when the draw thread is in place, and nothing darkens the panel at the end | `threads/Draw.zig` |
| 9 | The lights are whatever the copied idle frames hold. Nothing sets one for a state | `links/idle_frames.zig` |
| 10 | The numbers that stand in for facts: 10 s before the outputs, 500 ms for the decks to be done, 5 s for a thread to be in place | `config.zig`, `lifecycle.zig` |

### What is heard on the unit

Three noises, one class: the outputs are not muted when they must be. As the kernel's
session reports them from the unit, by the owner's ear.

| | Heard | Why | Whose |
|---|---|---|---|
| A start of the machine | a click just before the main screen, at every restart | the driver sends the power controller zeros from its binding, not a frame it accepts, so nothing is known to hold the outputs muted while the program's start goes by (the start's step 1) | the kernel's: muted from binding |
| A restart of the program | a pop as it starts | finding 1 | the program's: the release asked on the state alone |
| A restart of the machine | a pop as the screen goes dark | the reset comes 90 ms after the outputs are asked down: the program ends as soon as it has asked, before the mute is known to have taken effect | both: the program leaves only when the mute is confirmed; the kernel makes it effective before any reset, kexec or power-off |

## Proposed: one owner of the machine's state

### The states

The machine is in one state, and each part of it has, in that state, one named setting.
The table is the design: a state is selected, and the owner brings each part to its
setting in a stated order.

| Part | off | starting | running | standby | stopping |
|---|---|---|---|---|---|
| The outputs (the power controller) | muted | muted | open | muted | muted |
| The streams | closed | silence | the decks | silence | fade, then closed |
| The mixer's frame | the kernel's | the start's frame | its settings | standby | the start's frame |
| The lights | off | off | the controls' | the standby light | off |
| The screen and its backlight | dark | the first frame, lit | frames | dark | the last frame, then dark |
| The jogs' displays | dark | at rest | the decks' | dark | dark |

`off` is the machine with no program: what the kernel holds by itself. It is the state a
program that ended by itself must leave behind, so it is asked of the kernel (below).

### The owner

One pure state machine, `src/deck/machine/`, in the shape of the controls' step and the
supervisor's stop: events in, effects out, no call of the kernel in it. It holds the state
selected, the state reached, and each part's setting as last confirmed. The controls thread
runs it, since that thread holds the links, which carry the outputs, the mixer, the lights
and the jogs' displays; the streams are asked of the deck threads and the screen of the
draw thread by the commands they already take. `State.outputs` and its rule leave the
controls' step. `lifecycle.zig` keeps the threads' start and stop and no longer orders the
machine by the order it starts them in.

A step of a transition has a condition that is observed, a limit after which it is said
and the transition goes on or stops (stated for each), and one line in the log when it is
done: the part, its setting, and how long the step took. A time stands in a condition only
where the machine gives nothing to observe, and then it is counted from the step before
it, never from the kernel's start. The controls thread looks at each condition on its
tick, so a step's time is said to within 10 ms.

Steps 1 to 3 below wait on a frame seen to have gone out. Today the thread sees only that
a write was taken; the rest is the kernel's third ask.

### When the outputs are released

The owner's decision (D113, 2026-11-25): "The program unmutes through the driver as soon as
its audio is running and silent, with no fixed wait." So the release is asked at the first
tick on which the start's conditions all hold: the mixer's frame gone out, the panel's, every
deck's stream running with its block silent and the sound processor's clock taking its frames
(the bit and frame clocks are the processor's, the SoC's port answers them, so frames taken
are the stream running in fact), and the screen's first frame. Each is state the program
reads; no time stands in for any of them. A step whose part never answers is said at its
limit, which is a report, not a wait. Two moments are said: the release asked (`outputs: the
release asked`) and the mute open (`running`), on the driver's word (`OUTPUTS_STATE` bit 2),
waited for with no limit. When the mute opens is the power controller's rule, which the
driver follows (the kernel's project, `xz/docs/mculink/spec/power-controller.md`, "The
release"); the program holds no time of its own for it. At a warm start whose last run left
the mute open the driver says so from its binding (bit 3, warm; bit 2, open), and `running`
follows the release at once; the release is still asked only once the start's conditions
hold.

On a warm path (a restart of the program or of the machine, a kexec) the mute is already open
and no SoC line, codec register or amplifier enable exists to close it (the kernel's project:
the service manual's schematic, the tree's lines, its codec driver). What keeps such a start
silent is what the sound processor is fed: the streams silent and continuous from their first
block, and the mixer written the frame it already holds, never settings that move the
processor (`xz/docs/mculink/spec/mixer.md`). The mixer's standby is the kernel's, at a
power-off alone: the program never asks it.

### The transitions

**To running** (from off at a start, from standby at a wake). Each step waits for the one
before:

| | Step | Done when |
|---|---|---|
| 1 | The power controller's frame, muted, lights off | the link has answered a frame |
| 2 | The mixer's frame: its settings, the startup flag set, no standby asked. By the mixer's firmware byte 33 is part of player 2's slider tempo, not a start flag, and the startup flag only starts its tasks, no sooner than 7 s of its own clock, touching neither the DSP nor the converters | the mixer has answered a frame |
| 3 | The panel's frame and the jogs' displays at rest | each has answered |
| 4 | The streams, silence | each deck's stream has ended a period: its clock seen running |
| 5 | The screen: the first frame, then the backlight | the frame's flip is done |
| 6 | The outputs | asked at the first tick on which steps 1 to 5 are done and every deck still runs silent: no wait of a fixed time |
| 7 | The outputs open | the driver's call has returned |
| 8 | The lights, the decks, the mixer's settings | at once |

**To stopping, then off** (a stop, a power-off, a restart): the decks fade; the outputs
muted and that confirmed; the lights off; the streams closed; the jogs' displays and the
screen dark; each link left holding its off frame, then closed.

**To standby and back**: the same steps, for the parts whose settings differ between
running and standby in the table. [controls.md](controls.md), "Standby and wake
(Proposed)", says when; this says how.

A node that goes and comes back mid-run is brought to its part's setting for the state
the machine is in, not to the start's frame.

### Selecting a state

In the utility plan one file, `/run/deck.machine`, read like the three files that steer the
program: a state's name selects it; a line `PART=SETTING` holds one part at a setting
whatever the state says (the outputs muted, the mixer's frame not written, the streams
closed). So which part makes a noise, or what order cures it, is found by writing a line,
not by making a build. The release plan reads no such file.

### The kernel's part and the program's

The kernel's driver holds what must be true with no program, and nothing else:

| | |
|---|---|
| Muted from the driver's binding | a frame the power controller accepts, made by named field, from the first transfer |
| Muted whenever nobody holds the node | at a stop, and when a program dies: finding 6 is then nobody's to handle here |
| The mute given its time before a reset, a kexec or a power-off | whatever the program did or did not ask |

The driver's states are the power controller's link's: unheld, held, ending. The machine's
states (starting, running, standby, stopping) are this owner's alone, since they take in the
mixer, the streams, the lights and the screen, of which the driver knows nothing.

What the owner needs of the driver's calls:

| | |
|---|---|
| A request returns at once, and its taking effect is observed: the state readable, and the node readable or a count moved when the state asked for holds | the controls thread reads the knobs, the touch screen and the jogs' displays in the loop that would otherwise wait. At a stop the program may wait in the call: it is leaving |
| For each link, that a frame written has gone out, readable by the writer | the conditions of steps 1 to 3 |
| The lights and the standby light set by field, and no whole frame written to the power controller's node | a frame of bytes there can ask the controller for more than a light |
| What the driver sends a link whose node has been closed, stated | the off column |

The power controller's frame, its states and its timers are described once, by the kernel's
project, and this spec and [controls.md](controls.md) point there.

### What is built

`src/deck/machine/root.zig`, pure, run by the controls thread (`runMachine`) on its tick and
after a link's records; `State.outputs` is gone from the controls' step. On the kernel's link
driver of key `c011bf6b` (xz-linux `xz/docs/mculink/spec/README.md`): a frame has gone out
when its node is writable again (`EPOLLOUT`, read by `Link.goneOut`), and the outputs call's
state says what was asked, whether a transfer carried it, whether the mute is open and
whether the start is warm (`Link.outputsState`, bits 0 to 3; the mute's two bits from key
`ce0a06dd`).

| Step | Built as | Its line, after `machine: ` |
|---|---|---|
| — | the first tick | `starting` |
| 1 | the power controller's frame carried (`OUTPUTS_STATE` bit 1): the driver's own, sent from its binding with no release asked; the program writes the node nothing (the driver refuses a write) | `power controller: the driver's frame carried, the release not asked; nothing written by the program (N ms)` |
| 2 | the mixer's frame (its settings, the startup flag set, no standby asked), written until the driver takes it; done when it has gone out on the wire. No reply is waited for: the driver delivers a reply only when it changes, and the mixer's follows its inputs | `mixer: its frame gone out (N ms)` |
| 3 | the panel's frame, written until the driver takes it; done when it has gone out. The jogs' displays are written from the start, as before: they carry no sound | `panel: its frame gone out (N ms)` |
| 4 | every deck's report says `running` and its last step 0 | `streams: every deck running silent (N ms)` |
| 5 | the draw thread has shown a frame (`Draw.Said.frames`); passed where nothing draws | `screen: its first frame shown (N ms)` |
| 6 | the outputs asked at the first tick on which steps 1 to 5 are done, every deck still running silent and nothing held by the selection; a deck no longer ready goes back to step 4 | `outputs: the release asked: every deck running silent, the mixer's frame gone out (N ms)`, N from the first tick |
| 7 | the outputs call with "open", which returns at once | the controls' `the running frame taken: the mute's release asked (N ms)` |
| — | the driver says the mute is open (`OUTPUTS_STATE` bit 2), waited for with no limit and nothing said while it is not | `running: the mute open, by the driver's word (N ms)`, from the first tick |
| stop | at the controls' stop, once the decks are done or after their wait, a sequence of steps each looked at on the tick with its limit; the controls thread lets the links go once it is `off`. Today one step: the outputs call with "muted", where they were asked open (the wound-down frame: lights) | `stopping`, then `off: the wound-down frame taken: the lights; the mute is not closed by it (N ms)`, or `off: the wound-down frame not taken in the limit; going on (N ms)` |

Steps 1, 2, 3 and 5 are passed at `config.machine.step_limit_ms` (1 s) when their part says
nothing, or their frame never goes out, the line then a
warning (`... in the limit; going on`); step 4 is waited
for, said once at the limit. A node opened again mid-run is written its setting for the
state reached: the mixer's settled frame and the panel's, once each was taken.

In the utility plan (`dev` on the kernel's line) `/run/deck.machine` is read every
`config.machine.selection_read_ms` (500): `starting` holds the machine short of asking the
outputs open; `outputs=muted` the same, said as the outputs held; `mixer=none` the mixer's frame
not written; `running`, `outputs=open` and `mixer=settled` undo them.
The release plan reads no such file.

What the outputs call does, by the power controller's firmware as the kernel's project
reads it: "open" asks the controller to release its mute, and the driver says when the
request has carried; when the mute opens is the controller's and the driver's (the kernel's
link spec), and the program waits on the driver's word, never on a time; "muted" is the wound-down
frame, which darkens lights and closes nothing. Once released the mute is closed only by the
controller's power-down. So on a restart of the program, a restart of the machine or a
kexec the mute is open, and the silence at those starts and stops is the audio path's. Not
built: standby; the stop waiting on a real mute, which does not exist on a warm path.

A stop during the threads' start: while `app/lifecycle.zig` waits for each thread to be
placed (up to 5 s a thread) it looks at its signals' descriptor every 50 ms (`placing`), so a
TERM or INT then ends the start at once, said `told to stop (TERM) while starting: ending with
status 0`, and the threads already started are stopped by their deferred stops, the
controls' through the owner. Once the controls thread runs, the owner's own start is
interrupted at any step.

### The order it is built in

Built first against the earlier driver (a frame "gone out" taken as a write taken), then on
key `c011bf6b`'s: a frame gone out is its node writable again; on key `ce0a06dd`'s, `running`
waits for the mute open. The mute is read at the controls' tick, not by the blocking wait
(`OUTPUTS_WAIT` 2): the thread that reads it holds the jogs, the panel and the mixer, which
must not stop for it. The lights by field (`MCULINK_IOC_POWER_SET`) are not used: no light
of the power controller's frame is charted ([links.md](links.md)), so the program has none of
its own to set, and the driver's stock lights stand.


### Tests

| Kind | Where | Checks |
|---|---|---|
| Pure | `src/deck/machine/root.zig` | "To running" in its order, the outputs asked at the first tick every condition holds and never before the streams run silent, and `running` said when the driver says the mute is open, waited for with no limit; a warm start with the mute open running at the tick after the release; a restart of the program with the kernel long up taking the whole start; a deck no longer ready before the outputs are asked; the selection's three holds; the stop; a node coming back mid-run; a part that never takes its frame or never answers passed at its limit |
| Machine (`far`) | `tests/machine/far/controls_test.zig` | the controls thread with the owner in it: the outputs down while a deck's stream is not running silent or its clock has taken no frames, and asked once both are, with no wait of a fixed time |
| The emulator, `boot`, `restart`, `root` | `zbuild/emulator.zig` | the program with the owner started, stopped at the switch, and in `root` told to stop and then killed, each time started again by the supervisor and beating |

Not built, the runner's (`tools/emu_test.zig`), which is the far end of every link in a
start and sees each frame the machine sends. What it can hold follows from the hardware:
the mute opens once and is not closed again short of a power-down, so the invariant is of
what is asked and of the first opening, not of a mute at every stop.

| | Held by | In |
|---|---|---|
| The release is asked of the power controller only once `machine: running` is near: no frame that asks it is sent before the owner's step 7 | the frames at the power controller's far end, read by the kernel's project's description of the frame, against the console's lines | a start of the machine; a restart of the program; the program killed |
| `machine: running` is never said before the mute line is raised | the emulator's power controller model, its mute line read over the monitor | the same, on the emulator's release that has the model |
| After a power-off nothing asks the release again until a start | the frames | a restart of the machine; a power-off |

At the unit: a start and a stop by the switch, a restart of the program, a restart of the
machine, by ear: the kernel's session's list.


## Open

| | |
|---|---|
| For the owner: what the screen shows while starting | the decks drawn at once and silent until the outputs are released |
| For the owner: a restart of the program is a start | it takes the whole of "To running", however long the kernel has been up |
| For the owner: the lights in each state | the table's row is a guess until the lights are charted ([links.md](links.md)) |
| No mute on a warm path | by the power controller's firmware (the kernel's project) its mute, once released, closes only at its power-down, and nothing the SoC sends closes it; by the mixer's firmware (`../xz-vault/vendor/pioneer-dj/xdj-xz/extracted/v1.26-review-20261124/mixer-protocol-20261205/findings.md`) no field mutes its converters, the master attenuator goes to −12 dB at most, and its standby request (byte 0 bit 7) holds the DSP in reset about 82 ms later, which nothing found releases. So a restart of the program, a reboot, a kexec or a program that died have no mute to close: their quiet is the SoC's audio lines' and the streams' order. Read in the firmware; untested at the unit |
| A flick of the power switch | off and on again while the machine runs: the power controller powers the machine down and starts it again by itself, the supply off 318 ms after the switch comes back (the kernel's project, its firmware harness). Nothing of the program's stop runs past that: the writable volumes replay their journals at the next start ([supervisor](../../supervisor/spec/README.md), "A flick of the switch") |
| The mixer's standby at a power-off | the stop's step for it (the request, then "standby prepared" in the reply's byte 0 bit 7 within a limit) goes before the power controller's power-down, only on a stop that ends in a power-off: never at a restart, since the DSP would stay in reset. The kernel's driver puts it in its own power-off path too, for a machine with no program; done twice it is harmless. Not built |
| What keeps a warm start silent with the mute already open | the kernel's and audio sessions are asked what hardware or codec mute exists, owned by the driver and exposed to the program; it becomes a condition of the start when named |
| Whether the streams close in standby | the table says silence; closing them saves power and costs the start of the card's clocks at a wake |
| The off frame of the mixer, the panel and the jogs | not known: what the microcontrollers do with no traffic, and what the stock start sends first ([links.md](links.md), "What a stock cold start sends") |
