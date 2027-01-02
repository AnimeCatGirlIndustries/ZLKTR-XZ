# The machine's state

How the machine is brought up and taken down: the outputs, the streams, the mixer, the
lights, the screen and the jogs' displays. One owner decides all of it.

## The owner

`src/deck/machine/root.zig`: one pure state machine, events in, effects out, no call of the
kernel in it. The controls thread runs it on its tick (`runMachine`) and carries out what
it says, since that thread holds the links, which carry the outputs and the mixer, and the
decks' command rings. The thread hands in what it reads of each part as it is (`Seen`: the
erp controller's node and `MUTE_STATE`, the mixer's node, each deck's report, the
draw thread's frames) and decides nothing. `app/lifecycle.zig` only creates the threads
and joins them.

Nothing in the owner waits for a time. Each decision follows a state a part says. A part
not yet ready `config.machine.say_waiting_after_ms` (1 s) after the start or the stop
began is said once in the log, as a warning, and still waited for: that time is a report,
never a gate. The one limit is on a mixer that does not take its frame, of which the driver says
nothing: after `config.mixer.unanswered_ms` (1 s) the lights and the stop go on without it.

| State | Is |
|---|---|
| `starting` | from the program's first tick until the mute is open |
| `running` | the mute open and the decks heard |
| `stopping` | told to stop: the decks fading, then their channels taken off the links |
| `off` | the stop done: the controls thread lets its links go and ends |

Standby is not a state of the program: it is the erp controller's, with the main supply
off. The owner's part is to refuse it while a deck plays and else to ask the supervisor for
the power-off, once ([controls.md](controls.md), "Standby and wake"); the stop that follows
is the one below. The published state has no value 2.

## The start

The parts are looked at together on every tick; each is said once when it is ready.

| Part | Ready when | Line, after `machine: ` |
|---|---|---|
| The erp controller | a frame carried to it (`MUTE_STATE` bit 1): the driver's own, sent from binding with no release asked, or the state the program gave | `erp controller: a frame carried to it: …` |
| The mixer | its frame (`src/devices/links/mixer_frame.zig`: its settings, the startup flag set, no standby asked) written until the driver takes it, and gone out on the wire (its node writable again, `EPOLLOUT`); started with the mute open, both decks' channels off the links too (below). No reply is waited for: the mixer's reply follows its inputs, not our frame | `mixer: its frame gone out` |
| The streams | every deck's report says `running`, its last block silent, and the sound processor's clock taking its frames (the bit and frame clocks are the processor's, the SoC's port answers them, so frames taken are the stream running in fact) | `streams: every deck running silent, …` |
| The screen | the draw thread has shown a frame (`Draw.Said.frames`). It holds nothing: the screen is not part of the sound | `screen: its first frame shown` |

**When the outputs are released.** Audio must run silent. The release is
asked at the first tick on which the streams are ready and the mixer holds its frame (and,
started with the mute open, the channels are back on the links), and
asked again at each tick until the call is made (a refused call is said once,
`outputs: the call could not be made; …`). A deck no longer ready before the call is made
stops the asking until it is ready again. Two moments are said: the release asked
(`outputs: the release asked: …`) and the mute open (`running: the mute open, by the
driver's word`), on `MUTE_STATE` bit 2, waited for with no limit. When the mute opens is
the erp controller's rule, which the driver follows (the kernel's project,
`xz/docs/mculink/spec/power-controller.md`, "The release"). At a warm start whose last run
left the mute open the driver says so from its binding (bit 3 warm, bit 2 open), and
`running` follows the release at once. The mute is read at the tick, not by the blocking
`MUTE_WAIT` 2: the thread that reads it holds the jogs and the mixer, which must not stop
for it.

The backlight is the last of the lights to come up. The panel's driver in the kernel puts it on
with the display's mode, at the level its file has, and keeps it on with the picture when a
program ends. A start that finds it off (`bl_power`) writes level 0 before it sets the mode, so the
mode lights nothing. Once its turn comes, a light below the default, 89/248 of the greatest level
the kernel says it has (`max_brightness`; `board.panel.light.default`), is raised to it from where it
stands: from 0, or from as far as a program that ended had brought it. One at the default or
above, as the loader leaves it at a cold start, is left as it is. With no greatest level to be
read it writes nothing, and the mode lights the panel at the level the file has; a read or a write
that fails later is said, and tried again at the next frame. Nothing else in the program sets a level but the loss of the
display, which writes 0: no key, slider or saved setting does. The share is checked on the host
(`src/devices/lights/Backlight.zig`); the emulator's display area checks that a light found at its level stays
there, and that one found off, out or part way stays so with frames shown until the controls say
it may come up, and then reaches that share without falling
(`tests/machine/display/thread_test.zig`).

The streams are begun by the owner. A deck's thread opens its device and its jog and is
`opened`: it writes nothing, so its stream has not begun, and it reads its jog
and its ring and publishes its report. Once the mixer's frame has
gone out the owner tells every deck's thread to begin its stream
(`deck_phase.Told`, outside the deck's ring: [deck.md](deck.md), "What a deck's thread is
told outside its ring"), again at each tick while a deck is still `opened`: it keeps no
word of having told, and what a thread is told stays told. Each then writes silence, and the streams part above waits for them to run silent. A
stop while a deck is `opened` tells it to fade, which ends it unheard.

## With the mute open

The erp controller's mute, once released, closes only at its power-down. So a program started
again, after its stop, a crash, a restart of the machine or a kexec, starts with the mute open,
and everything that moves between the decks' streams and the amplifiers is heard. The owner
takes a start as one of these when the driver says the mute is open at the first tick, or when
there is no erp controller's node to say it is not.

What the program does about it, in order:

| | Step | Held until |
|---|---|---|
| 1 | The mixer's first frame has both decks' channels off the SoC's links (byte 1 bits 6 and 7; [links.md](links.md), "The mixer's settings") and every setting as the mixer holds it ("The mixer's settings stay as they were", below) | the frame has gone out, and `config.mixer.source_silent_ms` (20 ms) later the channels are silent |
| 2 | The streams begin | each deck's stream runs, its clock taking frames |
| 3 | Each deck's channel goes back on its link once its own stream runs: both in one frame, where both run by then | that frame has gone out, and the whole change is done, `config.mixer.source_change_ms` (120 ms) later |
| 4 | The release is asked, and the lights come up one carrier after another, each over `config.lights.rise_ms` (500 ms): the erp controller's, the twelve lines, the jogs, the backlight ([links.md](links.md), "The lights module"): about 2 s for the four | |

The two times of a change are the longest it takes by the mixer's firmware and its sound
processor's program, as read and not measured. The mixer's reply does not show the change, so
they are counted (`links/Mixer.zig`). The two channels change side by side; a change asked of a
channel while one of its own runs begins when that one ends.
What does not come keeps nothing else waiting for ever:

- a deck whose link has no clock (`suspended`, `trying`) stays off its link until its stream runs,
  and the other deck is heard and the lights come up meanwhile, so its channel can go back while
  they rise;
- a mixer that takes no frame for `config.mixer.unanswered_ms` (1 s) keeps no light waiting, nor does
  one with no node. The streams do wait for its frame.

The mixer's settings stay as they were. The driver repeats the frame the program before wrote
and gives it back (`MCULINK_IOC_GIVEN`), and the program takes its seven settings from it before
it writes its own. A drive's settings, once read, stand over them. Where the driver has no frame
to give, after a start of the kernel with the mute left open, the settings are the defaults, but
the master attenuator, whose pins would step: it stays where it was until a drive's settings or a
touch on its row says where it is to stand, and the settings screen says `AS LEFT` until then. A
drive's file with no line of it says 0 dB, as of any setting, so reading one moves pins that were
left at −6 or −12 dB.

The lights rise and do not step because what they draw comes from the same source as the
amplifiers' supply. They move from where they were found: after a program's own restart the
driver still holds the last program's lights, and nothing goes dark first. One light does not
wait for them: the USB STOP light of a drive that is not to be pulled
([links.md](links.md), "The lights module"). The time of the rise
is a choice; no reading at the unit says how slow is slow enough.

With the mute closed, as at a cold start, none of this is needed: the channels stay on the
links, the attenuator takes its value, and every light is up at the first tick, but a backlight
found below its default, which rises all the same.

## The stop

| | Step | Done when | Line |
|---|---|---|---|
| 1 | every deck's thread told to fade (`deck_phase.Told`, outside the deck's ring, so a full ring does not lose it), once: its last blocks, each quieter, then the device's buffer of silence (`threads/deck_phase.zig`) | every deck's report says `done` or `failed`; a deck that never published is not waited for | `stopping: every deck told to fade`, then `stopping: every deck's fade done` |
| 2 | both decks' channels taken off the SoC's links, in the mixer's frame. The driver repeats that frame after the program has gone, so they stay off until the next program's streams run. Passed over with the mute closed (with no erp controller's node to say so it is taken as open), with no mixer's node, and where the mixer never took a frame | the frame has gone out and the channels are silent, 20 ms later; or the mixer has not taken it for `config.mixer.unanswered_ms` (1 s), and the channels are left as they are | `stopping: the decks' channels off the links`, or the warning that the mixer does not take the frame; then `off: …` |

The stop puts out no light, leaves one still coming up where it has come to, and asks nothing of the outputs. What it leaves, which is no fault:

- The deck lights and the twelve lines stay as they stand. The kernel puts the lines out at a
  restart of the machine.
- Each jog keeps its last picture and its lights: it goes on showing the last frame it was sent.
- The panel keeps the last frame and its light: the kernel holds both after any end of the program,
  a crash or a kill included, until the next program's first frame (ZLKTR-Linux
  `xz/docs/kernel/spec/README.md`, "Between programs"). The stop closes the display and removes no
  framebuffer: removing the one on the screen would switch the display off. A restart of the machine,
  a power-off or a kexec puts the panel out, at the kernel's own shutdown.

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

The mixer's node opened again mid-run is written its frame as it is to stand then.

## The outputs, by the firmware

What asking the outputs does, by the erp controller's firmware as the kernel's project reads
it. The controls thread asks by the driver's state call, the lights in the same state
([links.md](links.md), "The lights module"): it asks the controller to release its mute,
and the driver says when the mute is open. It is not taken back: that would close nothing, and
the driver drops the request when the program's node is closed. Once
released the mute is closed only by the controller's power-down. So on a restart of the
program, a restart of the machine or a kexec the mute is open, and whatever moves is heard:
"With the mute open", above. The mixer's standby is the kernel's, at a
power-off alone: the program never asks it.

The kernel's driver holds what must be true with no program: muted from its binding (a
frame the erp controller accepts, made by named field), its unheld frame when nobody
holds the node (the release not asked), and the mixer's and jogs' standby at a
power-off.

## Tests

| Kind | Where | Checks |
|---|---|---|
| Pure | `src/deck/machine/root.zig` | the start: the mixer's frame written until taken, the outputs asked at the first tick the decks run silent and the mixer's frame has gone out, asked again until made, `running` on the driver's word; the screen holding nothing; a mixer whose frame never goes out holding the outputs, said once, never passed on a time; a deck no longer ready; a refused call; started with the mute open, the channels off the links before a stream begins, back once the streams run, and the lights only after that change; one deck's link with no clock, the other heard and the lights up; a mixer that takes no frame holding the streams and no light, and no stop; with the mute closed, the lights at once; no word of the mute taken as open, at the start and the stop; no mixer's node keeping no light waiting; the stop's fade, the channels off, and off; standby refused while a deck plays, else asked of the supervisor once; a stop with the mute closed, with no mixer, or before the mixer took a frame; a deck that never says done, said once and waited for |
| Machine (`far`) | `tests/machine/far/controls_test.zig` | the controls thread with the owner: the outputs down while a deck is not running silent or its clock has taken no frames, up once both are; at the stop each deck told to fade once, the outputs left up; started again with the mute open, the mixer's settings those it was last told, the decks' channels off the links before a stream is told to begin and back after, no light moved before that; the stop's mixer frame with the channels off, and the erp controller's lights held by the driver as they were last given; the standby key alone doing nothing, and with SHIFT held asking standby |
| The emulator, `restart`, `root` | `zbuild/emulator.zig` | the program started, stopped at the switch, told to stop and killed, each time started again by the supervisor and beating |
| The emulator, `restart`, the quiet restart | `tests/emulator/quiet_restart.zig`, `tools/emu_test.zig` (`Quiet`) | a restart of the program alone moves no light and no part of the display: the program under the supervisor, its lights standing with MENU's among them, is ended by SIGKILL and then by SIGTERM and started again each time. With no program running, and again with the new one stopped (SIGSTOP) once the mixer has taken its frame and its first picture is shown, every one stands as it stood: bytes 0 to 105 of every frame the erp controller's far end received, bytes 4 to 7 of every frame each jog's received, the twelve key lights, the backlight (the PWM, its enable line, the level in the kernel's backlight class) and the image processing unit (not reset, its configuration and channels, scanning out and ending frames). The key lights and the backlight are read at each step and whenever a far end has received more, so one that moves and moves back between two readings is not seen. A program that sets all its lights as it starts, or resets the display, is found. Lights that begin to rise too early are not: the first that would differ is most of a second into the rise. When they come up, and in what order, is the pure and the `far` tests' |

## Open

| | |
|---|---|
| No mute on a warm path | by the erp controller's firmware its mute, once released, closes only at its power-down; by the mixer's firmware no field mutes its converters and its standby request holds the DSP in reset. So a restart of the program, a reboot, a kexec or a program that died have no mute to close. Read in the firmware; untested at the unit |
| A flick of the power switch | the erp controller powers the machine down and starts it again by itself; nothing of the program's stop runs past that ([supervisor](../../supervisor/spec/README.md), "A flick of the switch") |
| The lights in each state | once up, each is sent its rule whatever the machine's state ([links.md](links.md), "The lights module"); the erp controller takes no light in its first 7 s. None of the erp controller's lights has been looked at on the unit |
| The restart with the mute open | read in the firmware and checked in the emulator, which has no supply and no amplifier: not heard at the unit |
| The off frame of the mixer and the jogs | not known: what the microcontrollers do with no traffic |
