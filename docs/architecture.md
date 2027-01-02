# Architecture

zlktr-xz is our own software for the Pioneer DJ XDJ-XZ controller. Two programs run on the
unit, which is what this document calls the real controller: the supervisor, which is the
machine's first program, and the deck program it starts. The programs are written in Zig
0.17.1 and run on Linux only; the one piece of C is a vendored MP3 decoder.

This document says how the pieces fit and how the main mechanisms work. The detail of each
component is its spec: the deck's under `components/deck/spec/`, linked below section by
section, the [supervisor's](components/supervisor/spec/README.md) and the
[recovery image's](components/recovery/spec/README.md). Running things on the emulator and
the unit is [unit.md](unit.md). What is open, and what has run only on the emulator, is
[board.md](board.md).

The sibling projects are other repositories:
[ZLKTR-Core](https://github.com/AnimeCatGirlIndustries/ZLKTR-Core) (the shared library),
[ZLKTR-Linux](https://github.com/AnimeCatGirlIndustries/ZLKTR-Linux) (the kernel),
[ZLKTR-UBoot](https://github.com/AnimeCatGirlIndustries/ZLKTR-UBoot) (the boot loader),
[ZLKTR-Emulation](https://github.com/AnimeCatGirlIndustries/ZLKTR-Emulation) (the emulator)
and [ZLKTR-Services](https://github.com/AnimeCatGirlIndustries/ZLKTR-Services) (packaging,
the unit's commands and the flash writers).

## 1. The programs and the modules

| Program | Source | Is |
|---|---|---|
| supervisor | `src/supervisor/` | PID 1. It mounts, sets the machine up, starts and restarts the services and the deck program, kicks the hardware watchdog, and stops the machine. It allocates nothing. Of this project's modules it imports only `os` and `board` |
| deck | `src/deck/` | one process: the two decks' sound, the control surface, the screen, the drives and the network. It reads no arguments |
| maintenance | `src/maintenance/` | the recovery system's menu on the unit's screen ([maintenance](components/maintenance/spec/README.md)): what the flash holds, and the restarts, each tool a program it starts. Only in the recovery root image. It reads no arguments |
| mtd-block-write, recovery-reboot, zlktr-state, zlktr-backup, zlktr-load | the package `zlktr_tools` ([ZLKTR-Tools](https://github.com/AnimeCatGirlIndustries/ZLKTR-Tools)) | the recovery image's tools: one raw erase block of a NAND partition written, a restart asked of the kernel with a word, what the flash holds, a region copied out, and a kernel put in memory for the next restart. Only in the recovery root image |
| measure | `src/measure/` | times the deck's hot paths (`measure BLOCKS`, `measure load`). Run by hand on the unit with the deck program stopped; in no image |
| links-chart | `src/probes/links-chart/` | says which bytes of which link's reply a control moves, and sets the lights as the firmware analysis states them, a step at a time. Run by hand on the unit; in the probe image alone (`zbuild/probe.zig`) |

Three modules are shared. `src/os/` is the kernel as the programs call it: the kernel's own
calls, with no C library. A program does not call the kernel itself where `os` has the call.
`src/board/` holds the unit's facts: what more than one program must agree on (which core is
whose, the real-time priorities) and what the unit is (the links' table, the USB sockets, the
key lights, the panel's pixels). `src/devices/` is the unit's devices as the programs reach
them, with no deck in it: the display's card, the links, the input devices and what carries a
light. The drawing library, a list of draw
commands with no I/O, is zlktr-core's `draw`.

`src/deck/config.zig`, the deck's numbers, is a module of its own (`config`). The screen
as data is zlktr-core's `scene`, made at the unit's layout in `src/devices/screen.zig` from
`config`, once by the deck (`src/deck/screen.zig`) and once by the maintenance program; the program's side of the screen, what it says of the program's state, is
`threads/screen_model.zig`.

The shared library, ZLKTR-Core, is imported as `zlktr_core`. It is a Zig package at the
commit `build.zig.zon` names, built by Core's own `build.zig` (`zbuild/core.zig`). The deck program imports these parts of
it today:

| Core module | Used for | Where |
|---|---|---|
| `rt` | `Published`, `PublishedList`, `Ring`, `Generation`: what threads share without a lock | `threads/`, `arena/arena.zig`, `engine/command.zig` |
| `sinc` | the windowed-sinc resampler, positions and steps | `engine/block.zig`, `engine/deck.zig`, core's `jog` and `deck`; through core's `audio.convert`, `disk/Loader.zig` |
| `deck` | a deck's model: its state, what it is sent, an event applied, a block's step and what the block leaves of the deck | `engine/deck.zig`, `engine/command.zig`, `src/devices/links/jog_reply.zig` |
| `audio` | the formats: a file's header, where its audio lies, its embedded picture; a WAV's or an AIFF's frames unpacked, a FLAC frame decoded; a file's frames from a window of its bytes (`audio.decoding`); the waveforms | `disk/Loader.zig`, `disk/root.zig` |
| `zlktr_mp3` (a module of its own: it links minimp3) | an MP3's frames decoded | `disk.Decoding` (core's `audio.decoding`) |
| `ninep` | the 9P server machine and protocol, the client, the link, the opening, pairing and the table of pairs, the tree's fixed places | `net/tree.zig`, `net/pairing.zig`, `files/Files.zig`, `disk/Loader.zig`, `disk/browser.zig` |
| `discovery`, `mdns` | finding devices on the local network | `threads/Net.zig`, `net/multicast.zig` |
| `listing` | the form of a directory's entries, the same from a drive and a peer | `files/dir.zig`, `disk/browser.zig`, `disk/Loader.zig` |
| `settings`, `config_file` | the settings table and the codec of `deck.conf` | `disk/preferences.zig` |
| `text` | text held in a value: a version, a track's or a row's name, a block device's name | `app/info.zig`, `disk/lane.zig`, `disk/volume.zig` |
| `ids` | a device's uid | `net/identity.zig`, `net/tree.zig`, `files/Files.zig` |
| `model`, `units`, `constants`, `Refusal` | a waveform's column, the `Device` record, colours, a length converted between rates, shared limits, why a load or what is in a socket is refused | `waveform/`, `net/tree.zig`, `display/`, `disk/Loader.zig`, `disk/volume.zig`, `threads/screen_model.zig` |
| `draw` | a frame as a list of draw commands, text placed against a face, the waveform's arithmetic, a frame's pacing, what a display is | `scene/`, `display/xdj_xz/`, `threads/Draw.zig` |
| `scene` | the screen as data: a frame's draw list from a model of plain fields, at the deck's layout | `screen.zig`, `threads/Draw.zig`, `threads/screen_model.zig`, `control/` |
| `ui` | the interface: one model of the menu, the browser, each deck's panel and the pairing box, the step that is its only writer, and what an action or a touch leaves to be done | `control/step.zig` |

The conversion to the arena's rate is still here; [board.md](board.md) says what is to move
to the core next.

## 2. The deck program's life and its threads

`src/deck/app/lifecycle.zig` is the program from start to end. The start, in order:

1. Its stop signals (TERM, INT) become a descriptor, and the main thread makes its ring.
2. The memory the process has is locked in place. Then the arena's memory and the load
   window are mapped. They are mapped after the lock, so they are not locked.
3. The unit's identity record is read and the deck's uid made from it.
4. The threads start in this order: disk, network (only with a uid), the two decks,
   controls, draw. Each but the draw thread is waited for, up to 5 s, until it says it is
   in place. The draw thread is waited for with no limit of the main thread's, until it is in
   place or has ended: its display's calls return, and its first frame's drawing is given
   `config.display.first_frame_ms` before the thread ends.

Then, every 1,000 ms, the main thread makes its beat. It ends the program if the disk
thread, the controls thread, a deck's thread or the draw thread has ended by itself. It logs
what each deck counted, gathers the status the settings menu shows, writes the outputs' and
the screen's counts to `/run/deck.counts` (`src/deck/app/counts.zig`), which `tools/health`
reads and which goes when the program is told to stop, and drains the decks' traces. It
touches `/run/deck.heartbeat` at the first beat, and after that only if each deck has
published a report since the last beat. The network thread is not watched: a deck that
cannot serve still plays.

Told to stop, it stops the controls thread first. The machine's owner, on that thread, tells
both decks to fade, so they fade together, waits for them, and has the mixer take both decks'
channels off the links; the lights stay as they are
([machine.md](components/deck/spec/machine.md), "The stop"). Then the decks' threads are asked
to end and joined, and the draw, network and disk threads stop, in that order. The exit
status is 0 for a stop that was asked, 1 for an internal fault, 3 for the display, 4 for audio and 7
for an event ring. Every thread starts in the same frame (`src/os/Thread.zig`): it is named,
put on its core, put in its class, and then given to its body.

| Thread | Body | Core | Class | Owns |
|---|---|---|---|---|
| main | `app/lifecycle.zig` | not set by the program; the supervisor's group holds the process to cores 2 and 3 | not set | the beat, the status, the traces |
| `deck-1`, `deck-2` | `threads/deck.zig` | 3 | `SCHED_FIFO` 80 | one deck's state, its jog tracker, its sound device, its jog's node for reading |
| `deck-controls` | `threads/Controls.zig` | 2 | default | the erp and mixer links, each jog's node for writing, the touch screen's device, its socket for the kernel's device events, the pointing devices' and the keyboards' nodes, the controls' state |
| `deck-draw` | `threads/Draw.zig` | 2 | default | the display |
| `deck-disk` | `threads/Disk.zig` | 2 | default | the drives, the files in hand, the loader, the 9P client. The arena's one writer |
| `deck-mount` | `disk/Mounter.zig` | 2 | default | the disk thread's helper: the mount, unmount and directory calls that can block |
| `deck-net` | `threads/Net.zig` | 2 | default | the 9P server, the mDNS socket, pairing |

No thread takes a lock. Each thread but the helper waits in one place, its own io_uring;
the helper sleeps on a futex. Threads share in three ways. A **published value**
(`rt.Published`) is the latest state: a reader copies it in one attempt, and an attempt that
meets a write gives nothing, so the reader tries again at its next turn. A **ring**
(`rt.Ring`) carries events that happened once, from one sender to one receiver. An
**eventfd** wakes a thread's io_uring when something is pushed for it.

| From | To | What | Mechanism |
|---|---|---|---|
| a jog's link | its deck | each reply the driver hands over, with its time and number | the deck's own non-blocking read, up to 16 records a turn |
| controls | a deck | events, applied in the order sent: the keys' and the pads', and each change of SHIFT, the brake, start and lift times, where the slider stands, the tempo's range, SLIP and QUANTIZE | the deck's ring of 64; up to 16 taken a turn. An event a full ring refuses is dropped and counted, and each after it until the ring has room for the deck to be told: `released`, then its levels as they stand |
| a deck | any thread | its report: transport, tempo, playhead, device clock, phase | published once a turn |
| a deck | main | its counts; platter episodes; the trace | published; a ring of 16; a ring of 2,048. Read and drained at the beat |
| controls | disk | `load`, `browse` | a ring of 8, then the disk thread's eventfd |
| disk | a deck | what its lane holds (`lane.Said`) and the track's marks as its file had them (`lane.Marks`) | two published values a lane; the deck's thread looks at each one's generation once a turn. The deck's track is the one its lane holds |
| controls | disk | the settings to keep in `deck.conf` | published, then the disk thread's eventfd |
| disk | controls, draw, main | each lane's state, overview, detail rows and picture; each drive's state; the settings read; the navigator's page; the peer's connection | published |
| a deck | disk | the playhead | the deck's report, read by the disk thread |
| disk | its helper, and back | mount, unmount, list; the answers | a ring each way; a futex wakes the helper, an eventfd the disk thread |
| controls | net | `pair`, `cancel` | a ring, then the network thread's eventfd |
| net | disk | the devices found, each with its key | a published list, then the disk thread's eventfd |
| net | controls, draw | the pairing shown | published |
| controls | draw | each deck's settings, the menu, the browser, the jog display's mode | published |
| main | draw | the status, each beat | published |
| a starter | a thread | in place, ended, asked to stop | one atomic word slept on with a futex; an atomic flag |

## 3. The arena and a load

The arena (`src/deck/arena/`, [arena.md](components/deck/spec/arena.md)) is the deck's cache
of audio: one pool of pages for both decks. A lane is one stream a deck plays; there are
two, one a deck. The sizes are in `src/deck/config.zig`:

| Number | Value |
|---|---|
| Memory (`arena.bytes`) | 512 MiB, a first value |
| A page (`arena.page_frames`) | 4,096 frames of 6 bytes: 24,576 bytes, 93 ms |
| Every frame (`arena.rate`) | 44,100 Hz, 24-bit, stereo |
| A lane's share | half the pages: about 17 minutes |
| A load's window (`load.window_bytes`), one read (`load.read_bytes`) | 4 MiB, 256 KiB |
| Pages made before a track is ready (`load.ready_pages`) | 22, about two seconds |
| File rates taken (core's `constants.audio.file_rates_hz`) | 44,100, 48,000, 88,200 and 96,000 Hz, and MPEG's lower rates: 32,000, 24,000, 22,050, 16,000, 12,000, 11,025 and 8,000 |

Loads run on the disk thread (`disk/Loader.zig`, [files.md](components/deck/spec/files.md)),
side by side, each with a window of its own. LOAD pressed is a request on the disk thread's ring. The loader finds a file,
opens it, and reads it front to back into its window. The core's `audio.start` reads
the header from what has arrived. The loader then commits the lane: the rate must be one
taken, and the whole track must fit the lane's share, which it reserves. A track that does
not fit is refused.

Pages are then made in the file's order. Core's `audio.convert` names the frames of the file a
page needs. A WAV's or an AIFF's are unpacked; a FLAC's or an MP3's are decoded a frame at a
time (zlktr-core's `audio` and its `zlktr_mp3`, the vendored minimp3). A file at 44,100 Hz is
stored as it is. A file at another rate is converted once, through the same resampler the
decks play with. Each page is published in the arena and taken into the overview and the
detail rows. The work has a budget of 5,000 us a turn of the thread. After 22 pages the
lane says `ready`, the deck takes the track at its next turn, and the rest of the pages go
on being made.

The reader and writer contract lets a deck read without waiting. The writer closes a page,
writes it, opens it, and only then sets the lane's table entry to name it. To take a page
back it clears the entry first, then closes the page. A reader loads the entry, begins on
the page's generation, copies, loads the entry again, and ends on the generation. The read
is good only if the generation did not move and the entry still names the page. Anything
else is silence for that part of the block, and is counted. A deck is given a `Loaded`
handle with its track; once the lane is unloaded that handle reads nothing, whatever the
lane holds next.

## 4. A deck's turn, the block and the resampler

A deck's thread (`threads/deck.zig`, [deck-thread.md](components/deck/spec/deck-thread.md))
makes one block of 128 frames a turn: 2.9 ms. A turn, in order:

1. One wait in its ring, for the sound device to have room.
2. The track its lane holds is taken, when it is another than the deck's, and the track's
   marks.
3. Its jog's replies are read, each fed to the tracker and its edges applied to the deck,
   and up to 16 events are taken from its ring: each in its own order, and the two by
   their times, the earlier first.
4. The block is made and turned into the device's words.
5. One write. After an underrun, one prepare and the same block written once more.
6. The device's status is asked; the report is published; the turn's cost is counted
   against a budget of 1,000 us, a first value.

The deck moves only by a block the device took. The thread allocates nothing and takes no
lock. What it has to say is its report and its counts, which the main thread logs.

The deck's state is a plain value: zlktr-core's model of a deck (`zlktr_core.deck`), named at
this deck's numbers in `engine/deck.zig` ([deck.md](components/deck/spec/deck.md)).
`next` applies one event and returns the state after it: a command (a load, an unload,
TEMPO RESET, SHIFT, the slider), or a jog reply's edges (the touch, PLAY, a movement). A block of
the deck is its step (`step`, pure) and then its making (`make`, this program's, which reads
the track and finds its end, the model saying what the deck is after it). The step reads the tracker a little before the turn's wake, lets the
platter's state machine move by the clock, and moves the motor towards the tempo's step, or
towards rest, over the start or brake time. The step asked depends on the platter's state
(section 5). A block either starts at its step, which is an exact cut, or slides in a
straight line from the step the last block ended at. An end of the track stops the deck.

`engine/block.zig` makes the block ([engine.md](components/deck/spec/engine.md)). `make`
holds each step to the greatest the resampler takes, walks the block once to find where
each output frame is read, reads one or two runs of frames from the arena, and fills the
block. A deck slower than one frame in 1,024 output frames makes silence. At a step of
exactly one from a whole frame the block is the track's own frames. The resampler is the
core's: `zlktr_core.sinc.Resampler(sinc.shape.shared)`, the shape both the deck and the
desktop program play with. The deck calls it in `engine/block.zig` (`block`, which holds the
steps and walks, and `fill`), core's model of a deck holds a step by it (`held`), and core's
`audio.convert` resamples by it a file at another rate. A
position is a whole number in 2^-32 of a frame, and a step is how far it moves in one output
frame. The spec gives the greatest step as 8 and a run as 1,144 frames at most.

The sound device (`src/deck/audio/`, [audio.md](components/deck/spec/audio.md)) is the
kernel's PCM interface, spoken directly, with no sound library. The card is found by its
id. Device 0 is deck 1's and device 1 is deck 2's. The stream is 44,100 Hz, two channels,
24 bits in a 32-bit word, with a period of one block and a buffer of two. A stream the
driver suspends is prepared again after 20 ms. At a stop the deck fades over 35 blocks.

## 5. The jog

Each jog wheel has a microcontroller on its own link. Its reply (`src/devices/links/jog_reply.zig`) carries
PLAY and CUE as levels, the direction of the last step, the touch (a pressure switch under
the jog's top), the platter's absolute count in 16 bits, and a period: the time its last two
counts took, in the jog's own timer's ticks.

The tracker (core's `jog.tracker`, at the deck's numbers in `jog/root.zig`) is a model of the platter. It unwraps the count, taking each
movement the nearer way. It takes the speed from the period, signed by the direction, and
believes it only when the last two counts went the same way. It keeps the last 8 replies and
answers, for any time, where the platter is and how fast it turns. Past the newest reply the
speed falls once the next count is overdue. It also gives the edges a reply made: the touch
on or off, a gap in the replies' numbers, the counts moved; PLAY's and CUE's are `src/devices/links/jog_reply.zig`'s.

The platter's state machine (core's `jog.platter`,
[controls.md](components/deck/spec/controls.md)) turns that into one of five states:

| State | The platter is | What is heard |
|---|---|---|
| `free` | not acted on | the motor |
| `nudge` | turned untouched from rest, slowly and one way, while the motor runs | the motor, bent by the platter's speed |
| `held` | under the hand, or followed after a let-go on a stopped deck | the platter: its speed, with a correction that keeps the track on the platter's place |
| `spin` | let go of on a playing deck | the last step, returning to the motor's over the lift time |
| `scrub` | turned with SHIFT held | the motor, and the playhead jumping with the count |

A touch begins a hold. So does motion alone: a turn on a motor at rest, or one faster than a
hand's speed. A held platter that rests keeps a band around its place, so a resting hand is
not heard. One turn of a held platter moves the track 1.8 s, as a record at 33⅓ turns a
minute. The thresholds are first values, not yet set from the real wheel. Among them, in
`config.deck.jog`: the look-back (2 ms), the release time (25 ms), the hand's speed (a
quarter of the record's), the grab (a quarter of the speed lost in 20 ms), the hold band
(24 counts), the correction's numbers and the counts in a turn. The tracker and the state
machine have not been tried on the unit since they were built. No real replies exist for a
scratch, a fast move, a spin or a coast. PLAY and CUE use key edges. CDJ mode is not built.

## 6. The other parts of the deck program

**The controls thread** ([controls.md](components/deck/spec/controls.md)). `deck-controls`
waits for the erp and mixer links to be readable, each jog's node to be writable,
the kernel's device events, the touch screen's node, each pointing device's and each keyboard's, the open of
one and the close of one's descriptor, a 10 ms tick, the time the pointing devices' summed motion is due at and its
wake. A reply goes to the control map's
decoder (`src/devices/links/control_map.zig`), which says what changed. Each change goes to
`control/step.zig`, one pure function that is the only writer of the controls' state. The
thread carries out its effects: an event on a deck's ring, a
request to the disk or network thread, or an output change. The [machine state](components/deck/spec/machine.md)
requests output release when audio runs silent and the mixer frame has gone out.

**The links** ([links.md](components/deck/spec/links.md),
[jog-display.md](components/deck/spec/jog-display.md)). The control surface has five
microcontrollers, each a device node of the kernel's link driver, which is ZLKTR-Linux's.
`src/board/links.zig` holds the table of the four the program opens. The fifth, the panel's,
is that controller's update port: it transfers only for a frame written to it, and the
program opens it never. The erp controller's reply is 36 bytes, exchanged every 2 ms. The
mixer's is 56 bytes and each jog's 24, exchanged while the device says it is ready. Every
frame, either way, ends in a CRC-16 check.

A read gives one record: a reply, or word that the device stopped or started answering. The
driver hands over a reply only when it differs from the last, and once after each open. A
node has one reader, so a jog's node is opened twice: read by its deck, written by the
controls thread, which sends the jog its display frames and PLAY, CUE and loop lights.
The controls thread writes the mixer's selected settings. The panel port is separate.

**The screen** ([screen.md](components/deck/spec/screen.md)). The scene (core's `scene`, at the unit's layout: `src/devices/screen.zig`)
builds a list of draw commands from what the threads publish and from nothing else. The
unit's display (`src/deck/display/xdj_xz/`) draws the list on the 800 by 480 panel: the
painter turns it into the 3D core's command stream, the stream is submitted to the graphics
cores' card, and the panel's card flips to the result at the next refresh. The draw thread
draws a frame only when the one before was shown. After 64 late periods in a row, or once
the card's events cannot be read, it ends, and the program with it.

**The disk thread and the drives** ([files.md](components/deck/spec/files.md); what is not
built, [library.md](components/deck/spec/library.md)). `deck-disk` waits for the kernel's
device events, each file op in flight, its helper's answers, its wake and, while something
is owed, a 20 ms tick. A stick plugged into one of the two USB sockets has its first sector
read. If it holds exFAT the helper mounts it under `/run/stick/`. Every file is asked of
through `files/Files.zig`, which never waits: a drive's ops are requests on the thread's
ring, and a peer's go over a 9P session. The thread also keeps the settings in a drive's
`deck.conf`, written 5 s after the last adjustment. LOAD uses the navigator selection.

**The network thread** ([net.md](components/deck/spec/net.md)). `deck-net` is started only
when the unit has a uid. It serves 9P on port 5640 to two connections at most. Each is one
of the core's server links over the deck's tree, which holds only `device`, the record of
what this deck is. A client must prove itself: by a six-digit code shown at the deck, or by
the session key an earlier pairing left. The code is shown only when a person at the deck
asks. Keys are kept in memory only. From the attach on, every 9P message is a sealed record
of the core's link; there is no unsealed mode. Discovery is the core's, over mDNS, on IPv4
only today. The deck is also a client: the disk thread connects to the first desktop it
holds a key for, to browse it and load from it.

## 7. The supervisor

The supervisor's duties are data (`src/supervisor/plan.zig`,
[spec](components/supervisor/spec/README.md)). It first mounts `/proc` and reads the
kernel's command line. The bare word `recovery` picks the recovery plan, `dev` the utility
plan, and neither the release plan. `emu` says the machine is emulated. The utility plan
adds SSH, a shell on the serial console and debugfs. The recovery plan has no deck program
and mounts nothing of the flash.

The start carries out the plan's steps in order. No step stops the start; what fails is a
line in the log.

1. Mounts: `/sys`, `/dev`, `/run`, `/tmp` and the cgroup tree; with the deck program, a cache and
   `/var/log` in RAM. Then the hardware watchdog is opened, which arms it, and kicked.
2. With the deck program, the kernel's command line is checked for the audio core's isolation.
   Seven sysctls are written and the kernel's log is opened.
3. With the deck program, the NAND's volumes `ubi0:config` and `ubi0:data` are mounted.
4. Three cgroups: `rt` on cores 2 and 3 for the deck program, `io` and `system` on cores 0
   and 1 for the services. Their memory numbers are starting values, never tried on a unit.
   The frequency governor is set to `performance`, except on the emulator.
5. With the deck program, the audio interrupt's thread is made `SCHED_FIFO` 85, above the deck
   threads' 80, and the interrupt is put on core 3.
6. The Ethernet interface is found. The unit's identity is read from the boot loader's
   environment and recorded in `/run/deck.identity`. The loopback and Ethernet are brought up.
7. The links' device nodes the plan expects are each waited for, up to 3 s. Then what wakes
   the loop is opened: one io_uring over a signal descriptor, the power switch's input
   device and a timer.

The loop then starts what the plan lists: a DHCP client and a link-local address client in
`io`; in the utility and recovery plans an SSH server and the serial shell in `system`; and
the plan's program, the deck in `rt` or, in the recovery plan, the maintenance program in `io`. A turn of the loop is two pure decisions (`loop.zig`) carried out
by `turn.zig`. `begin` takes the children that ended and the deck's last beat, and says
whether to kick the watchdog, whether a hung program is ended and what is due to start. `end` takes the power switch and any
signal, and says whether a stop begins or goes on. The loop sleeps 2 s at most, and wakes
sooner for a child's end, a signal or the switch.

**The heartbeat and the watchdog.** The deck program's beat is the time
`/run/deck.heartbeat` was last written. While no stop is under way, a program that is
running and whose beat is 10 s old or more has hung: the supervisor sends it SIGKILL and
goes on kicking the watchdog,
since it is itself well and starts the program again. Only when the program is still running
1 s after that signal do the kicks stop, and the hardware watchdog resets the machine at its
own period, which the supervisor never sets. While a tool is changing the unit they go on
there too, since the reset would cut its write. Each run has 10 s of grace from
its start. A program that is not running has not hung, so the kicks go on.

**Restarts** (`services.zig`, `backoff.zig`). An exit with status 0 is a stop that was asked:
the process starts again after 500 ms and nothing is counted. Any other end is a failure.
The delay doubles from 500 ms, 4 s at the longest. The fifth failure within 60 s gives the
process up: it is not started again. When it is the program of the release that is given up,
the machine restarts into the maintenance program; where no such restart can be made, and in
every other plan, the machine stays up and the panel's light is put out, once no tool is
changing the unit.

**The stop** (`stop.zig`). The power switch reading off, or SIGUSR2, asks a power-off. SIGTERM
asks a restart. SIGUSR1 is refused. A power-off is never turned into a restart. Who asks for a
restart may say what it is for in `/run/zlktr-restart.mode`: maintenance, an update, or the
loader's second copy. The kernel keeps that word through the reset for the loader.

| | Step | Time |
|---|---|---|
| 1 | every running process, services and program, is asked to stop: SIGTERM, but the serial shell SIGHUP, once no tool is at work; nothing starts again | at once |
| 2 | the program and every service are waited for, until none is running, and a tool that is changing the unit, which is not signalled | up to 12 s from step 1 or from when a tool was last seen; 85 s at the most |
| 3 | what is still there is sent SIGKILL, the program and every service | 1 s more |
| 4 | everything is written out; what is mounted under `/run/stick/` is unmounted; then `/var/lib/data` and `/var/lib/config` | the kernel's |
| 5 | the kernel is asked to power off or restart | the kernel's |

With nothing running and no tool at work, an end asked is step 4 at once; with no program,
the services are told and waited for as in steps 1 to 3. The watchdog is kicked through steps 1
to 3 and not after, so a step that never ends is ended by the reset.

**The flash root.** A release kernel mounts the `system` volume of the NAND read-only as the
root itself, and runs `/sbin/supervisor` from it with no root in RAM. No plan mounts
`system`. The supervisor mounts the two writable volumes, `config` on `/var/lib/config` and
`data` on `/var/lib/data`, in the release and the utility plans alike. A volume that does
not mount is logged and the start goes on. At the stop each volume is unmounted. One that
is busy is made read-only. One held open for writing is left mounted, already written out.
The supervisor's spec still marks the flash root as proposed. It has been shown only on the
emulator: [board.md](board.md) records a release kernel there booting the volume, with the
supervisor as its first program, mounting both volumes and letting them go at a switch-off.
This project's own start of a release kernel (`zbuild/emulator.zig`) asks the same of the volume
made here. None of it has run on the unit.

## 8. The images, the build and the tests

`build.zig` holds the targets and the steps; `zbuild/` says how each thing is made. A build
is for two machines: the host, which is Linux with musl on the build machine's processor,
and the deck, which is 32-bit ARM Cortex-A9, statically linked, always with the safety
checks on.

| Image | Made by | Is |
|---|---|---|
| The utility root | `zbuild/root.zig` | a gzip-compressed cpio archive a kernel boots as its root in RAM. It holds the supervisor as `/init`, the deck program, BusyBox, an SSH server and kexec. The packages are Alpine's, each pinned by version and SHA-256. SSH is by key only; the keys' file is never tracked |
| The system volume | `zbuild/system.zig` | a UBIFS image of the utility root's tree, for the flash root: no `/init`, every mount point the supervisor needs, and a real `/dev/console`. No release userland exists yet, so it holds what the utility image holds |
| The recovery root | `zbuild/recovery.zig` | the root for the kernel's `recovery` variant, from which every write to the unit's flash is made: the supervisor's recovery plan, SSH, the flash tools of mtd-utils, kexec, and ZLKTR-Tools' programs |

`zbuild/flash.zig` holds the flash layout once: pages of 2 KiB, erase blocks of 128 KiB, one
UBI partition from 25 MiB to 255 MiB, and its volumes `system` (64 MiB), `config` (8 MiB)
and `data` (the rest). The numbers are ZLKTR-Linux's. Images are packaged, and written to a
unit, by ZLKTR-Services. Two records pin what is outside this repository: `build.zig.zon`
names the commits of ZLKTR-Core and ZLKTR-Tools this tree builds with, and `kernel.lock`
is the key and commit of the ZLKTR-Linux build the emulator's test machine boots. Every Alpine package an image, the stick
or the reference encoders take is pinned by version and SHA-256 (`zbuild/apk.zig`), and its
file, once fetched, is kept by SHA-256 in a store on the build machine (`build/apk` beside the
projects' directory; on `origin`, the workflow's cache), where the
build looks before Alpine's mirror: a pin goes on working after the mirror drops its file.

| Step | Does |
|---|---|
| `zig build` | compiles every program and every test for both machines; installs the deck program, the supervisor and the recovery tools. Runs nothing |
| `zig build check`, `fmt` | the same with nothing installed; the sources' format checked |
| `zig build run` | runs the deck program on the build machine |
| `zig build deck`, `tools`, `probes`, `measure` | install the deck program's two builds; the supervisor and the recovery tools; the probe; the measuring program |
| `zig build net-deck` | installs the deck's network and disk threads as a program for the host: the umbrella runs the desktop against it (`tools/test desktop-deck`) |
| `zig build test` | `test-pure` and `test-system`, and the pure tests again built for the deck (`test-pure-deck`, 32-bit, in an ARMv7 container) |
| `zig build test-deck` | the system and machine tests, built for the deck, on the emulator |
| `zig build root`, `system-volume`, `recovery-root` | make an image and its manifest; each has a `-publish` twin that copies it to a store under its SHA-256 |
| `zig build stick` | a stick's image for the drive tests |

`zig build check` compiles every test suite, `test-deck-compile` the deck's alone. The host suites run in a container and need Docker.
The image steps need Docker, the network and the keys' file, and are run only when asked.

A test is one of three kinds, decided by where its file is. A pure test sits beside its code
and needs nothing of the kernel. A system test (`tests/system/<area>/`) calls the kernel.
Both run on the host, in a Linux container; the system tests run again on the emulator, where
the kernel is the deck's and a call's arguments are 32 bits wide. A machine test
(`tests/machine/<area>/`) needs the whole machine and runs on the emulator only. The catalog is
`zbuild/tests.zig`. `zig build test` also runs the build tools' own tests and checks the decoders
against files made by reference encoders. `zig build test-deck` runs on ZLKTR-Emulation's
32-bit machine, each start on its counted clock ([unit.md](unit.md#the-emulator)). The whole set is fifteen starts of the
machine, one after another:

1. The tests: every system and machine test binary, run by an init that ends any still running at its budget.
2. The boot with a deck program that hangs: started again, then ended at the stop's deadline.
3. The restart by the switch: the power switch moved back on while the program stops.
4. The restart from standby by the key, with the deck program.
5. The quiet restart: the deck program alone ended and started again, its lights and the display watched.
6. The restart by SIGTERM, the switch never moved.
7. The restart asked for maintenance: the mode's word taken by the supervisor and given to the kernel.
8. The release's plan with no program to run: given up, and the machine restarted with the word `failed`.
9. The same started with that word: no restart, the panel's light put out and the machine up until its switch goes off.
10. The restart into a loaded kernel, a tool still changing the unit when it is asked for.
11. The root: the utility root image with the deck program, an address by DHCP, questions asked over SSH and a switch-off.
12. The recovery: the recovery root image on the kernel's `recovery` variant.
13. The maintenance program on that variant and a blank flash, with a hand at the unit: the flash read, the program killed and started again beside its tool, and the restart asked in its menu.
14. The release's volumes laid out, on the `recovery` variant.
15. The release: the system volume as the root, on the kernel's `release` variant.

`-Dtest-area` narrows a run to named areas and `-Dtest-filter` to named cases. The emulator
is not the unit: the links' microcontrollers are a test's own frames, the graphics core
runs 2D only, audio has no clock master, and timing means nothing ([unit.md](unit.md)).
