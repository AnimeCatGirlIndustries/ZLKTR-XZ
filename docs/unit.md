# Unit and emulator checks

Use the smallest relevant [test](../AGENTS.md#test-selection). The shared build directory
is named as [README.md](../README.md) says. An image build reads its pinned packages from the store
before it downloads any (`zbuild/apk.zig`).

## The emulator

`zig build test-deck` starts the kernel named by `kernel.lock` on the emulator's 32-bit machine,
the build of the emulator `emulator.lock` names (out of `$ZLKTR_BUILD_DIR/emulator/TAG`,
where the emulator's project keeps each tagged build),
each start on the emulator's counted clock (below). A machine is started at once, whatever
else the host runs: read `zlktr-emu status` (the command is
`$ZLKTR_BUILD_DIR/emulator/TAG/.venv/bin/zlktr-emu`), which lists the machines that run, and
choose how many. The whole set is fifteen starts:
the system and machine test binaries; the boot with a program that hangs; the restart by the
switch, standby and the key's start, the quiet restart (the deck program alone ended and
started again, its lights and the display watched), the restart by SIGTERM, the restart asked
for maintenance, the release's program given up, twice: restarted for it, and not again; and
the restart into a loaded kernel; the root image; the recovery
root image, on the kernel's `recovery` variant; the maintenance program on that variant; and the release's two, its volumes laid out on the
`recovery` variant and its boot on the `release` variant. The others are on the `utility`
variant. An area named alone is its own start or starts: `program`, `drive`, `files`, `stream` and
`stream_desktop` are one binary each, so a change is checked by the one that covers it and
the five run together only in the whole set. `program` is the deck program itself, used by its
keys and heard: a stick browsed, a track loaded on each deck at once, the second ready before
the first is whole, both played while they load, a third loaded while the other deck plays, and
the program told to stop. The recovery's start asks the machine over SSH for what the controller's software
relies on in recovery, writes one erase block of the emulator's blank chip with
`mtd-block-write` and reads it back, has `recovery-reboot` restart the machine, and turns
it off at its switch once it is back ([recovery](components/recovery/spec/README.md),
"Tests").

| Option | Does |
|---|---|
| `-Dtest-area=AREA` (repeatable) | only that area's binaries and starts: `os`, `deck`, `supervisor`, `links`, `far`, `program`, `drive`, `files`, `stream`, `stream_desktop`, `display`, `recovery`, `boot`, `restart`, `root`, `release` |
| `-Dtest-filter=TEXT` | only the cases whose names hold TEXT |
| `-Dlink-hold-us=MICROSECONDS` | how long the emulator holds the mixer's and the jogs' ready lines after each frame: 20,000 by default, which `origin`'s 4-core runners need; `0` runs those links at the unit's rate, which an 8-core machine carries |
| `-Dzlktr-emu=PATH` | a checkout of the emulator to start in place of the build `emulator.lock` names: for a build its project has not tagged, v20270101-1 or later: the runner gives it nothing for a lease |

Each binary is ended at a budget and each first program's start at a limit.

The runner asks the emulator for a machine on its counted clock
(`zlktr-emu direct --counted`): the guest's clock comes from the instructions it runs, so a
time a binary measures between two of its own steps is on the machine's clock under any
host load. It is the same from run to run for work that leaves the other processors idle.
Where they spin waiting for one, the clock is charged their turns, each at most a quarter
of the emulator's round of 20 us, and a host timer or event can still end a round early. What stays on the host's clock: the
far ends, SSH and the boot server, which wake an idle guest by it; a slowed stick's limit,
so the stick gives as many bytes in a second of the machine's clock as the limit names, or
more; and
each graphics core's work, so how long the guest waits for a core's event still moves with
the host's load.

The runner reads the machine's clock from the monitor (`/machine`, `clock-ns`) twice a
second of host time, between its other questions (the monitor takes one client), each
answer given 5 s of the host's time, and counts four times on it: the start's
limit, the wait for the power-off, the wait for the SSH server and a step's 60 s (a case that
waits for the runner to have acted, `tests/emulator/ack.zig`). A reading is never ahead
of the machine and the power-off's wait is counted from a reading asked after the machine
was done, so no guard runs out early by more than a reading is behind the machine (a turn of 5 us
while the guest runs, to its next timer while it idles). A machine whose clock stands (in standby, halted) or whose monitor
does not answer the clock's question is ended once the host's clock passes 20 times the
limit. A step's questions of the monitor have the same 5 s, and the runner's others 30 s, each
from the connection to the answer. The monitor says the machine's events whenever they happen,
before its greeting too, so an answer is known by the `id` its command was given. The line that says a time ran out names the clock
it ran out on. An SSH connection is
given the limit in the host's seconds at each try and is kept through 2 minutes of unanswered probes. A
pass's line carries the machine's clock at its last reading and at the first reading asked
after its first program was seen started.

A counted boot takes 2.0 to 4.7 s of the machine's clock to the first program.
Each start's end on the machine's clock against its limit, the whole set counted
in one run:

| Start | First program by | Ended at | Limit |
|---|---|---|---|
| the test binaries | 4.7 s | 214.4 s | 1,127 s |
| `boot` | 3.6 s | 28.0 s | 90 s |
| `restart` | 3.7 s | 7.4 s | 60 s |
| `restart`, standby and the key's start | 3.7 s | 18.9 s | 60 s |
| `restart`, asked by SIGTERM | 3.7 s | 7.5 s | 60 s |
| `restart`, asked for maintenance (in a run of the area alone) | 3.7 s | 7.8 s | 60 s |
| `restart`, the program given up (in a run of the area alone) | 3.7 s | 14.2 s | 60 s |
| `restart`, the program given up again, 10 s of it staying up (in a run of the area alone) | 3.6 s | 21.8 s | 60 s |
| `restart`, into a loaded kernel (in a run of the area alone) | 3.6 s | 9.2 s | 60 s |
| `root` | 3.8 s | 33.1 s | 120 s |
| `recovery` | 2.0 s | 20.8 s | 180 s |
| `maintenance` (in a run of the area alone) | 2.2 s | 19.8 s | 300 s |
| `release`, its volumes laid out | 2.0 s | 5.4 s | 180 s |
| `release` | 2.6 s | 9.5 s | 120 s |

Read on the owner's workstation on 2026-12-26, XZ b9a9f02, emulator v20261226-2 at its
shift of 1 and round of 20 us, the utility, recovery and release kernels, one machine of this run at a time,
other machines on the host for part of it: exit 0 in 779 s of the host's time. A start of
that run took 1.5 to 2.5 s of the host's time for each of the machine's, the hung program's
the most:
the host's time from the machine's appearing to its being done (the emulator's starting it
is not in it), over the machine's clock at its last reading.
The three rows of a mode and a given-up program were read on 2027-01-02, emulator v20270102-1,
kernel 2296342ff70d.
Why the round is bounded is in the umbrella's `docs/development/emulator.md`
("Why the clock is counted").

The storage areas, each alone as a start of one test binary:

| Area | First program by | Ended at | Limit | Host's time for the machine |
|---|---|---|---|---|
| `files` | 3.7 s | 16.7 s | 230 s | 34.0 s |
| `drive` | 3.8 s | 89.8 s | 230 s | 192.4 s |
| `stream` | 3.7 s | 57.2 s | 480 s | 202.7 s |
| `stream_desktop` | 3.7 s | 105.6 s | 250 s | not read alone: 567.1 s with the start and its checks |

Read on the owner's workstation on 2026-12-26, XZ 3976615, the same emulator, the utility
kernel, counted, other machines on the host; the host's load was not
recorded. The limit is the start's: the binary's budget (`zbuild/tests.zig`) and 30 s for
the boot. `stream` took 3.5 s of the host's time for each of the machine's, the most read;
whether that is the area or the host's load at that run is not measured. `stream_desktop` is
of 2026-12-27, the area's first commit, with the host's load at 17 to 20, and passed.

A failure names its kind. A finding (a status, a signal, a timeout, a line never said, a
panic) is ours and is not retried. A machine that was not there to test (the emulator did
not start, a far end could not be reached) is started once more and logged in
`<projects>/.run/zlktr-xz/fell-over.log`; twice running is status 69.

What the emulator is not: the links' microcontrollers are a test's own frames at a socket,
the GPU executes 2D only, audio has no clock master, and timing means nothing. See
`../xz-emu/docs/spec/parity.md`.

## The unit

Physical trials, power cycles, deployment and flash writes require separate
authorization. Check the active image and keep a verified recovery path. An
emulator pass does not establish physical timing.

The unit is reached with Services' `xs`:

```sh
xs() { "${ZLKTR_SERVICES_DIR:-../zlktr-services}/.venv/bin/xs" "$@"; }
xs unit status
```

A command that changes the unit holds it for its own run, and a second is refused at once
with exit status 75 and a line that names who has it. Nothing is reserved beforehand, and
reading asks for nothing. `xs unit ssh` holds nothing, whatever is done in it, and a sitting
of several commands is held only while each runs: whoever shares the unit agrees on those.

### A new image

Use `zig build root`, `zig build recovery-root` or `zig build system-volume`.
Keep SSH keys private. Check the kernel variant, FIT configuration, loader memory
map and hashes against the Services package manifest. A local build neither
registers an image nor changes the boot selection.

### The flash root

Inspect the package boot arguments before any trial. Attaching UBI may write
NAND. Verify the layout, preserve the original flash and confirm a working
recovery image before changing storage. The [recovery tools](components/recovery/spec/README.md)
and Services handle different parts of the write path.

### The jog's trace

The deck program keeps each deck's last inputs and blocks, about four seconds of a
turning jog, and writes them to `/run/deck-1.trace` and `/run/deck-2.trace` when
`/run/deck-trace.ask` appears (the text is described in `src/deck/app/trace.zig`).

```sh
uv run --no-project python tools/jog-replay/capture.py 300 DIR     # record both decks for 300 s, joined into one record each, into DIR
uv run --no-project python tools/jog-replay/trace_summary.py DIR/deck-1.trace --episodes
```

The summary says what the deck did with each movement of the platter: its states in order,
how far the deck strayed from the platter, the blocks made silent while it moved, a catch
straight after a let-go, where it ended. What a recording shows is written into controls.md's
readings ("The readings"): its numbers and results, the build and the test conditions.
`capture.py` runs the controller's `xs` from the PATH, or the one `XS` names.

`tools/jog-replay/run.sh` replays a trace through the program's own tracker, platter and
deck code on this machine, so a change can be tried against the same hand: it follows the
trace until a block with the platter free, then compares every block and says the first that
differs, and summarizes its own trace as `trace_summary.py` does. A trace does not hold a
track's marks, so a command that reads them (a pad, a loop of beats, a stored loop, a jump
of beats; LOOP IN, LOOP OUT and RELOOP with QUANTIZE on) is not replayed: the replay follows
the trace again from it, to the next block both make with the platter free. The replay is the build's,
`zig build jog-replay -- TRACE [THRESHOLD=VALUE ...]`, made with core at the commit in `build.zig.zon` and
compiled with every build; `run.sh` runs it from anywhere in a checkout and writes its trace
to the system's temporary directory.

```sh
tools/jog-replay/run.sh DIR/deck-1.trace --episodes
tools/jog-replay/run.sh DIR/deck-1.trace hold_band=16 release_ms=40   # with other thresholds of the platter's, no rebuild
uv run --no-project python tools/jog-replay/chart_trace.py LOG jog-l 44 48 playing > l.trace   # a links-chart log's replies as a trace
```

The first sitting's links log has its turns at 44 to 48 s (the left jog) and 107 to 111 s
(the right); controls.md's readings give what they showed.

A claim about the jog is checked against a recording or a replay. The emulator's far cases
are not evidence about the wheel.

### The lights

That the unit's lights do what the firmware analysis states ([links.md](components/deck/spec/links.md),
"What a look at the unit confirms"), with the charting probe alone on the unit.
`zig build probe-root` makes the probe image (`zbuild/probe.zig`): the kernel's
`utility` variant, with the deck program held from the start and none of the recovery image's
writers. It is loaded by kexec as any image is and ends with another load or a power cycle.
As the utility image does, it mounts the unit's `config` and `data` volumes where the flash
has them, and the start itself may write to them as that image's does; the probe writes to
neither. The probe asks nothing of the analogue mute, never the jogs' or the mixer's standby,
and puts the lights and levels back when it ends.

In a shell on the unit, `links-chart | busybox tee /tmp/lights.log`, then `:confirm`. Each
of its twenty-six steps sets one stated thing and says what is seen if the analysis is right;
the line typed for it, `as stated` or what is seen instead, is kept in the log and sets the
next. `:back` goes a step back, `:step 14` to that step, `:stop` ends it. The replies' lines
stop while it is on. About three and a half minutes at 8 s a step.

| Steps | Says to expect |
|---|---|
| 1 to 3 | the left deck's four pad mode keys and eight pads all red, then all green, then all blue |
| 4 | HOT CUE, BEAT LOOP and pads 1 to 4 white; SLIP LOOP and BEAT JUMP a dim white; pads 5 to 8 blue |
| 5 to 8 | the right deck as the left |
| 9, 10 | on both decks RELOOP, REV, MASTER and MASTER TEMPO lit; then SLIP, VINYL, SYNC and TEMPO RESET |
| 11, 12, 13 | USB1 STOP, USB2 STOP, REC, each lit alone |
| 14 to 19 | the left jog's PLAY, CUE, LOOP IN and LOOP OUT, each alone; the four at half with the ring dim; the four full with the ring bright |
| 20 to 25 | the right jog as the left |
| 26 | the mixer section's lights and meters at about half |

After `:stop` the probe says each reply's moved bytes again: the keys, switches and
controls of links.md's list are moved once each, the name typed first. The twelve lights on the SoC's lines
take no probe:

```sh
for l in quantize usb2 usb1 midi rekordbox browse taglist info menu enc-illumi load1 load2; do
    echo 1 > /sys/class/leds/xz:$l/brightness; sleep 2; echo 0 > /sys/class/leds/xz:$l/brightness
done
```

Ctrl-D ends the probe, and not Ctrl-C, which ends the log too. `/tmp/lights.log` is in
RAM: it is copied off before anything else is loaded. The erp controller's own level for
its key lights (byte 105) is not among these: the driver sends one value and has no field
for it.

### The desktop

Use the Desktop application on the same LAN. Select the advertised interface
and shared directory, pair with the code displayed on the deck, then verify
browsing and playback. Record whether the connection is wired or wireless.
Check link loss, a new session and a replaced peer separately.

#### A converted track's load, timed

Not taken yet with a file stored as it came. It answers whether a whole track loads from the desktop in the owner's 2 to
5 s. The steps write nothing to the unit's flash; the start itself may, as any utility
image's does. Change no setting while the stick is in: the deck saves settings to it.

The deck's own link to its switch is 100 Mbit/s, whatever the cable does, so four minutes
converted, 63.5 MB, take at least 5.1 s, and about 5.4 s with the network's own framing. A
track of about three minutes and forty seconds is the longest whose bytes alone can cross
in 5 s. The reading says what is added to that, and when a track can play, which does not
wait for the whole.

- **Builds:** a deck image of the utility kind (`zig build root`) with zlktr-xz `86edbd9`
  or later, since a release start has no shell for step 6; and the Desktop application at
  zlktr-desktop `bfdb85b` or later.
- **Files:** in the shared folder, one track of about four minutes as a 320 kbit/s MP3 at
  44,100 Hz (A), and any other track of that length (B). The same A alone in a stick's root.

1. Note whether the computer is on a cable, and the speed its own port and the router's or
   switch's port to the deck say. One at 10 Mbit/s, or a wireless hop, can make the loads
   slower; none makes them faster than the deck's own link. The deck's INFO screen says that
   link's 100 and nothing of the cable.
2. Start the Desktop application afresh, so it holds nothing converted; share the folder and
   pair again. With both decks stopped, load A from the desktop on the left deck and wait
   until its waveform is whole. This load has the desktop's converting in it.
3. Load B on the left deck and wait until its waveform is whole, then load A there again.
   The desktop holds A converted now.
4. Load B on the right deck and wait until its waveform is whole: two loads at once share the
   link, and each takes longer for it. Play B. Load A on the left once more and
   wait until it is whole. Stop the right deck.
5. Load A from the stick on the left deck.
6. At once, since the kernel's log keeps only its newest lines, in a shell on the unit (SSH
   or the serial console): `dmesg | busybox grep -E 'lane |underruns'`. Keep the output.

`lane 0` is the left deck, `lane 1` the right, and `deck-2` the right deck's counts. Each
load has a line that names its file before its `ready`; A's on the left are steps 2, 3, 4
and 5 in that order.

| Read, for each load of A | Line |
|---|---|
| The time until it can play | `ready N ms after it was asked` |
| The time of the whole track, the bytes and the rate | `the whole track, stored as it came, ... N ms after it was asked: ... kB/s`. From the stick it says `converted`, and its rate is of the MP3's own bytes, so only the times compare. If a load from the desktop says `converted`, the file did not come in the page form and the reading is not of this |
| Where the deck's own time went | `on the disk thread: ...`. The rest of the whole time is the wait for bytes, from the desktop and the link |
| Whether the playing deck was disturbed, step 4 | `deck-2: cuts: ...`, whose counts run from the start of the program: a line is written whenever `underruns` or `blocks starved` moves, so between B's start and its stop, no line with either higher than in the line before it means neither moved |

The stick's load of such a file has been timed with the deck program stopped, at 7,632 ms
([files.md](components/deck/spec/files.md), "Measured on the unit").
