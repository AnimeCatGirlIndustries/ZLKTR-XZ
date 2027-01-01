# The machine's state

How the machine is brought up and taken down: the outputs, the streams, the mixer, the
lights, the screen and the jogs' displays. One owner decides all of it.

## The owner

`src/deck/machine/root.zig`: one pure state machine, events in, effects out, no call of the
kernel in it. The controls thread runs it on its tick (`runMachine`) and carries out what
it says, since that thread holds the links, which carry the outputs and the mixer, and the
decks' command rings. The thread hands in what it reads of each part as it is (`Seen`: the
power controller's node and `MUTE_STATE`, the mixer's node, each deck's report, the
draw thread's frames) and decides nothing. `app/lifecycle.zig` only creates the threads
and joins them.

Nothing in the owner waits for a time. Each decision follows a state a part says. A part
not yet ready `config.machine.say_waiting_after_ms` (1 s) after the start or the stop
began is said once in the log, as a warning, and still waited for: that time is a report,
never a gate.

| State | Is |
|---|---|
| `starting` | from the program's first tick until the mute is open |
| `running` | the mute open and the decks heard |
| `stopping` | told to stop: the decks fading, then the lights |
| `off` | the stop done: the controls thread lets its links go and ends |

Standby is not a state of the program: it is the power controller's, with the main supply
off. The owner's part is to refuse it while a deck plays and else to ask the supervisor for
the power-off, once ([controls.md](controls.md), "Standby and wake"); the stop that follows
is the one below. The published state's value 2, which a standby with the program running
had, is not given again.

## The start

The parts are looked at together on every tick; each is said once when it is ready.

| Part | Ready when | Line, after `machine: ` |
|---|---|---|
| The erp controller | a frame carried to it (`MUTE_STATE` bit 1): the driver's own, sent from binding with no release asked, or the state the program gave, its lights from the first tick the node is open | `erp controller: a frame carried to it: …` |
| The mixer | its frame (`links/mixer_frame.zig`: its settings, the startup flag set, no standby asked) written until the driver takes it, and gone out on the wire (its node writable again, `EPOLLOUT`). No reply is waited for: the mixer's reply follows its inputs, not our frame | `mixer: its frame gone out` |
| The streams | every deck's report says `running`, its last block silent, and the sound processor's clock taking its frames (the bit and frame clocks are the processor's, the SoC's port answers them, so frames taken are the stream running in fact) | `streams: every deck running silent, …` |
| The screen | the draw thread has shown a frame (`Draw.Said.frames`). It holds nothing: the screen is not part of the sound | `screen: its first frame shown` |

**When the outputs are released.** Audio must run silent. The release is
asked at the first tick on which the streams are ready and the mixer holds its frame, and
asked again at each tick until the call is made (a refused call is said once,
`outputs: the call could not be made; …`). A deck no longer ready before the call is made
stops the asking until it is ready again. Two moments are said: the release asked
(`outputs: the release asked: …`) and the mute open (`running: the mute open, by the
driver's word`), on `MUTE_STATE` bit 2, waited for with no limit. When the mute opens is
the power controller's rule, which the driver follows (the kernel's project,
`xz/docs/mculink/spec/power-controller.md`, "The release"). At a warm start whose last run
left the mute open the driver says so from its binding (bit 3 warm, bit 2 open), and
`running` follows the release at once. The mute is read at the tick, not by the blocking
`MUTE_WAIT` 2: the thread that reads it holds the jogs and the mixer, which must not stop
for it.

The backlight: at the draw thread's first frame a level of 0, which a stop of the program before left, is given the default light, 89/248 of the greatest level the kernel says the backlight has (`max_brightness`; `config.lights.panel.default`): 1,184 of the 3,300 levels the kernel's tree has. A level that lights is left as it is, and so is a dark one once the stop's dark word has been given ([screen.md](screen.md), "Dark"). With no greatest level to be read it is left dark, and said. Nothing else in the program sets a level but the stop and the loss of the display, which write 0: no key, slider or saved setting does. The share is checked on the host, for that tree's levels and others (`lights/Backlight.zig`). The emulator's display area checks that a start lights a dark backlight to that share (`tests/machine/display/thread_test.zig`).

The streams are begun by the owner. A deck's thread opens its device and its jog and is
`opened`: it writes nothing, so its stream has not begun, and it reads its jog
and its ring and publishes its report. Once the mixer's frame has
gone out the owner tells every deck's thread to begin its stream
(`deck_phase.Told`, outside the deck's ring: [deck.md](deck.md), "What a deck's thread is
told outside its ring"), again at each tick while a deck is still `opened`: it keeps no
word of having told, and what a thread is told stays told. Each then writes silence, and the streams part above waits for them to run silent. A
stop while a deck is `opened` tells it to fade, which ends it unheard. The jogs' displays
are written from the start: they carry no sound.

## The stop

| | Step | Done when | Line |
|---|---|---|---|
| 1 | every deck's thread told to fade (`deck_phase.Told`, outside the deck's ring, so a full ring does not lose it), once: its last blocks, each quieter, then the device's buffer of silence (`threads/deck_phase.zig`) | every deck's report says `done` or `failed`; a deck that never published is not waited for | `stopping: every deck told to fade`, then `stopping: every deck's fade done` |
| 2 | the screen and the jogs' displays dark: the owner says `dark`. The draw thread puts the backlight out (level 0, `lights/Backlight.zig`), draws the ground alone, and says the panel dark once that frame is shown and nothing is drawn after it (`Draw.Said.dark`); the controls thread writes each jog its display's frame with its lights dark (`lights/jog.zig`, `Jog.dark`), gives the driver the erp controller's state with both decks' lights dark, and puts out the twelve lights on the SoC's lines. What the program gave them last is what they show after it: the driver repeats a jog's last frame, and the backlight stays at 0 | the draw thread says the panel dark, or lost its display and says so too, or never showed a frame (none runs), as its word last read whole has it, and every jog whose node is open has had a dark frame taken by the driver. Not ready 1 s after the stop began: said once, and waited for | `stopping: the lights, the screen and the jogs' displays dark` |
| 3 | the outputs asked "muted": the erp controller's state with the request for the mute's release taken back, its lights dark since step 2 (with the twelve lines, `lights/Lines.zig`). It closes nothing. Asked again at each tick until the driver takes it. With the outputs never opened, or no erp controller's node, there is nothing to take back | the state taken, or nothing to take back | `off: no release of the mute is asked; …` |

The stop is the owner's from the first step: `lifecycle.zig` stops the controls thread
first, then asks the decks' threads, done by then, to end, and joins them; then the draw,
network and disk threads. Where the controls thread never started, the decks are asked to
end themselves, and a deck that is heard fades as it does. A deck that never says its fade
is done holds the stop, said once; the supervisor's limit on the whole program's stop
(12 s, then KILL) is what ends that.

A stop during the threads' start: while `lifecycle.zig` waits for each thread to be placed
it looks at its signals' descriptor, so a TERM or INT ends the start at once, said
`told to stop (TERM) while starting: ending with status 0`; the threads already started are
stopped as above.

The mixer's node opened again mid-run is written its settled frame, once it was taken.

## The outputs, by the firmware

What asking the outputs does, by the erp controller's firmware as the kernel's project reads
it. The controls thread asks by the driver's state call, the lights in the same state
([links.md](links.md), "The lights module"): "open" asks the controller to release its mute,
and the driver says when the mute is open; "muted" takes the request back, which closes
nothing. Once
released the mute is closed only by the controller's power-down. So on a restart of the
program, a restart of the machine or a kexec the mute is open, and the silence at those
starts and stops is the audio path's: the streams silent and continuous from their first
block, and the mixer written the frame it already holds, never settings that move the
processor (`xz/docs/mculink/spec/mixer.md`). The mixer's standby is the kernel's, at a
power-off alone: the program never asks it.

The kernel's driver holds what must be true with no program: muted from its binding (a
frame the power controller accepts, made by named field), its unheld frame when nobody
holds the node (lights dark, the release not asked), and the mixer's and jogs' standby at a
power-off.

## Tests

| Kind | Where | Checks |
|---|---|---|
| Pure | `src/deck/machine/root.zig` | the start: the mixer's frame written until taken, the outputs asked at the first tick the decks run silent and the mixer's frame has gone out, asked again until made, `running` on the driver's word; the screen holding nothing; a mixer whose frame never goes out holding the outputs, said once, never passed on a time; a deck no longer ready; a refused call; the stop's fade, lights and off; standby refused while a deck plays, else asked of the supervisor once; a stop with nothing to darken; a deck that never says done, said once and waited for; the mixer's node coming back |
| Machine (`far`) | `tests/machine/far/controls_test.zig` | the controls thread with the owner: the outputs down while a deck is not running silent or its clock has taken no frames, up once both are; at the stop each deck told to fade once, then the outputs down; the standby key alone doing nothing, and with SHIFT held asking standby |
| The emulator, `restart`, `root` | `zbuild/emulator.zig` | the program started, stopped at the switch, told to stop and killed, each time started again by the supervisor and beating |

## Open

| | |
|---|---|
| No mute on a warm path | by the power controller's firmware its mute, once released, closes only at its power-down; by the mixer's firmware no field mutes its converters and its standby request holds the DSP in reset. So a restart of the program, a reboot, a kexec or a program that died have no mute to close. Read in the firmware; untested at the unit |
| A flick of the power switch | the power controller powers the machine down and starts it again by itself; nothing of the program's stop runs past that ([supervisor](../../supervisor/spec/README.md), "A flick of the switch") |
| The lights in each state | each is sent its rule from the controls thread's first tick to the stop's dark step, whatever the machine's state ([links.md](links.md), "The lights module"); the erp controller takes no light in its first 7 s. None of the erp controller's lights has been looked at on the unit |
| The off frame of the mixer and the jogs | not known: what the microcontrollers do with no traffic |
