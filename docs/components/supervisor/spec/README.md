# supervisor

The machine's first program (PID 1), started by the kernel as `/init` (a link to
`/sbin/supervisor` in the root image). It brings the system up, starts the services and the
deck program, kicks the hardware watchdog, ends a program whose beat has stalled, starts again what
exits, and ends the run by an orderly stop. It never exits.

It allocates nothing: every buffer is fixed. It calls the kernel through `src/os/` and no
C library. Linux only.

## Where it is

| File | Holds |
|---|---|
| `src/supervisor/main.zig` | `main`: the plan chosen, its steps carried out by one switch, then the loop, a turn at a time |
| `plan.zig` | the duties as data: each plan's list of steps and the loop's numbers. Nothing here does anything |
| `start.zig` | each kind of step carried out against the kernel; what goes wrong is a line in the log, no step stops the start, and none answers |
| `kernel.zig` | the kernel's files and tasks as the steps and the turns read and write them: a small file's text, a value written, a task by its name, the Ethernet interface's name once found |
| `cmdline.zig` | what the kernel's command line lacks of the audio core's isolation. Pure; the line is read once, by `os.cmdline` |
| `identity.zig` | the unit's Ethernet address and serial number from one sector of the loader's environment. Pure |
| `irq.zig` | the audio interrupt's number and its thread's name. Pure |
| `wakes.zig` | what wakes the loop: one io_uring over the signal descriptor, the power switch's input device and a timer |
| `loop.zig` | a turn as two decisions, `begin` and `end`. Pure |
| `turn.zig` | what the decisions need found out and what they say done: the reaping, the beat, the spawn, the signals, the end; `Turns` carries out a turn's two halves with them |
| `services.zig` | one supervised process as a machine: when it is started, what its exit means, the report of a turn. Pure |
| `backoff.zig` | the restart policy. Pure |
| `units.zig` | the unit of time, nanoseconds of the monotonic clock: `ms`, `s` |
| `watchdog.zig` | whether the watchdog is kicked. Pure |
| `wake.zig` | how long the loop sleeps. Pure |
| `stop.zig` | the end of a run as a state machine. Pure |
| `mode.zig` | what a restart is for, by its word. Pure |
| `src/os/` | the kernel's calls: `process` (fork and exec, reap, kill), `signals` (a signalfd), `watchdog`, `heartbeat` (the beat's age), `identity` (the record's path, an address read), `power` (`reboot(2)`), `flock` (whether a file is locked), `mount` (and the list of mounts), `net`, `dir` (a directory's entries), `cmdline` (a word, a key's value), `input` (an input device by its name), `sched`, `log`, `sys`, `uring` |
| `src/board/root.zig`, `usb.zig`, `links.zig` | the cores, the priorities, the Ethernet driver's name, the sticks' directory, the links' nodes and labels |

## The plan

`main` mounts `/proc`, reads `/proc/cmdline` once (4,096 bytes, `os.cmdline`) and picks
one plan by bare words anywhere on the line, each a whole word (`plan.asked`); the
isolation check reads the same line. The line is the kernel tree's: its `/chosen/bootargs`, which the kernel project owns.

| Word | Plan | Is |
|---|---|---|
| `recovery` | recovery | the network, SSH, the serial shell and the maintenance program; no audio policy. It wins over `dev` |
| `dev` | utility | the release plan with SSH, the serial shell, debugfs, and the two files that steer the program |
| neither | release | the network and the program |
| `emu`, with any | the same plan | an emulated machine: the frequency governor is not written |

## The start

The steps, in this order (`plan.steps`). A step that fails is said and the start goes on.

| | Step | Plans | Does |
|---|---|---|---|
| 1 | mounts | all | `sysfs` on `/sys`; `devtmpfs` on `/dev`; `tmpfs` on `/run` (`nosuid`, `nodev`, `mode=0755`); `tmpfs` on `/tmp` (`size=32m`); `cgroup2` on `/sys/fs/cgroup`; `pstore` on `/sys/fs/pstore`, the kernel's persistent store, where the previous boot's console and a panic's record are read after a restart. Nothing kept on the NAND is mounted here |
| | | release, utility | `tmpfs` on `/mnt/cache` (`size=64m,mode=0755`); `tmpfs` on `/var/log` (`nosuid`, `nodev`, `size=8m,mode=0755`): logs are never written to the flash |
| | | utility, recovery | `devpts` on `/dev/pts` (`mode=0600`); `debugfs` on `/sys/kernel/debug` (the link driver's counters are in sysfs, `/sys/class/misc/mcu-<label>/stats`, not here); a kernel without debugfs refuses it, which is said |
| 2 | watchdog | all | `/dev/watchdog` opened, which arms it, and kicked. It is never closed |
| 3 | isolation check | release, utility | a warning for each of `isolcpus` (not listing core 3), `nohz_full`, `irqaffinity` the command line lacks |
| 4 | sysctls | all | `vm.min_free_kbytes` 16384, `vm.dirty_background_bytes` 4194304, `vm.dirty_bytes` 16777216, `vm.dirty_writeback_centisecs` 100, `vm.swappiness` 0, `vm.vfs_cache_pressure` 50, `kernel.printk_devkmsg` on |
| 5 | the kernel's log | all | `/dev/kmsg` opened: from here every line goes to the console and to the kernel's log |
| 5a | the NAND's volumes | release, utility | `ubi0:config` on `/var/lib/config`, then `ubi0:data` on `/var/lib/data`, each `ubifs` with `nosuid`, `nodev`, `noexec` (`plan.volumes`). After the watchdog, since a mount that replays a journal takes a while, and after the log, so that a volume that is not there (a unit whose NAND is not laid out, or a kernel that attached no `ubi` partition) is said: `mount ubi0:config on /var/lib/config: ERROR`. The start goes on without it |
| 5b | the host keys' directory | utility | `/var/lib/config/dropbear` made on `config` (`plan.host_keys`): on the flash root `/etc/dropbear` is a link to it, since the SSH server makes its host keys at its first connection and cannot on a read-only root. On a root in RAM it is made and unused. A `config` that did not mount leaves it unmade, said, and SSH on a flash root then refuses every connection |
| 6 | cgroups | all | the controllers and the three groups, below |
| 7 | governor | all, not with `emu` | `performance` to `cpufreq/policy0/scaling_governor` |
| 8 | audio interrupt | release, utility | the thread of the interrupt named `20ec000.dma-controller` made SCHED_FIFO `board.fifo.audio_interrupt` (85), then the interrupt put on `board.cores.audio` (3). If the class is refused the interrupt is left where it is |
| 9 | Ethernet | all | the interface run by the driver `fec` (`board.ethernet_drivers`) is found by `/sys/class/net/<name>/device/driver`; `@ethernet` in a later step or a service's arguments is its name |
| 10 | identity | all | below |
| 11 | links up | all | `lo`, then the Ethernet interface. Addresses are the services' to get |
| 12 | device nodes | release, utility | `/dev/mcu-erp`, `/dev/mcu-mixer`, `/dev/mcu-jog-l`, `/dev/mcu-jog-r` (not the panel's update port, `/dev/mcu-panel-update`, which the program never opens), each waited for up to 3 s (`main.expect_ns`) and said when missing |
| | | recovery | `/dev/mcu-erp` alone |
| 13 | wakes | all | below. Before anything is started that can exit |
| 14 | services, program | all | handed to the loop, which starts them at its first turn |

Nothing kicks the watchdog between step 2 and the first turn: the rest of the start has
the driver's period.

### The cgroups and the cores

`+cpu +cpuset +memory +io +pids` is written to `cgroup.subtree_control`, then:

| Group | `cpuset.cpus` | Memory | Runs |
|---|---|---|---|
| `rt` | 2-3 | `memory.min` 256M | the deck program: its real-time threads on core 3 (`board.cores.audio`), the rest on core 2 (`board.cores.program`) |
| `io` | 0-1 | `memory.high` 256M | `udhcpc`, `zcip`, `maintenance` and its tools |
| `system` | 0-1 | `memory.max` 96M | `dropbear`, `getty` |

The supervisor stays in the root group. A child joins its group before its program runs:
between the fork and the exec it writes itself (`0`) to the group's `cgroup.procs`
(`os.process.spawn`), so nothing of the program runs, or forks, outside it.

### The identity

The MTD partition named `env` is read, up to 8 sectors of 0x20000 bytes. The first sector
that is an environment (its CRC-32 checks) with an `ethaddr` and a `serial_num` gives the
identity: `/run/deck.identity` is written as a `mac` line and a `serial` line, and the
Ethernet interface's address is checked against it, a difference said. The address is
never set here: it is the kernel's, from the tree's `local-mac-address`, which the loader
writes at every start through it and the controller writes into a kexec'd kernel's tree,
so the interface's permanent address is the unit's.
With no identity the record is one line, `missing <why>`, the
first sector's reason:

| Why | Is |
|---|---|
| `no-environment` | no partition, or the sector's checksum does not match |
| `no-address` | no `ethaddr`, or not six hexadecimal bytes |
| `default-address` | the loader's default address, a group address, or all zeros |
| `no-serial` | no `serial_num`, or one empty, over 32 characters or not printable |

The deck program makes its uid from the record (`src/deck/net/identity.zig`).

## What is started

Each with the one environment variable `PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin`,
no signal blocked, the supervisor's console as its output, and no session of its own.

| Name | Runs | Group | Plans |
|---|---|---|---|
| `udhcpc` | `/sbin/udhcpc -f -i @ethernet -x hostname:xdj-xz -s /usr/share/deck/udhcpc.script` | `io` | all |
| `zcip` | `/sbin/zcip -f @ethernet /usr/share/deck/zcip.script` | `io` | all |
| `dropbear` | `/usr/sbin/dropbear -F -E -s -g -R` (SSH by key only) | `system` | utility, recovery |
| `getty` | `/sbin/getty -n -l /bin/sh -L 115200 ttymxc0 vt100` (a root shell on the serial console) | `system` | utility, recovery |
| `deck` | `/usr/bin/deck`, no arguments: the program | `rt` | release, utility |
| `maintenance` | `/usr/bin/maintenance`, no arguments: the program ([maintenance](../../maintenance/spec/README.md)) | `io` | recovery |

**The deck's address.** The interface holds two IPv4 addresses: the DHCP lease
(`image/net/udhcpc.script`) and, always, a link-local one (`image/net/zcip.script`), so a
deck cabled straight to a laptop or another deck still has an address. The scripts route
IPv4 multicast from the leased address while there is a lease and from the link-local one
when there is none. The deck program takes its address from that route,
on its Ethernet (`os.net.find`): it is the address discovery announces and the screen shows. The root
image's start checks it in the unit's order, the lease coming after the link-local address
(`zbuild/emulator.zig`).

At most 8 processes are supervised (`loop.max_supervised`). The program's files:

| File | Plans | Is |
|---|---|---|
| `/run/deck.heartbeat` | with a program | touched by the program at each beat (`os.heartbeat`, `config.heartbeat.period_ms` 1,000 in `src/deck/config.zig`) |
| `/run/deck.exit` | with the deck program | how the last run ended, one line replaced at every exit: `exited with status N at S.mmm s` or `killed by signal N (NAME) at S.mmm s` |
| `/run/deck.hold` | utility | while it exists the program is not started, uncounted; started at the first turn after it is gone |
| `/run/deck.path` | utility | one absolute path of at most 255 bytes: an executable regular file named `deck` is started in the program's place. Anything else is refused and said |

## The wakes

`wakes.open` blocks SIGCHLD, SIGTERM, SIGUSR1 and SIGUSR2 and reads them from a signal
descriptor; there is no signal handler. The loop sleeps in one io_uring and nowhere else.

| Wake | From |
|---|---|
| A child ended, or a signal PID 1 takes | the signal descriptor |
| The power switch's key moved | the input device named `xdj-xz power switch`, looked for among `event0` to `event31` (`os.input`). One that goes away is closed and looked for again each turn |
| The clock | a timer to the turn's deadline, never more than `kick_period_ms` (2,000) away |

A kernel with no signal descriptor or no ring is not ours: the start ends at
`DIAGNOSTIC: the supervisor cannot wait on its children: this kernel is not one of ours`,
nothing is started, and the watchdog is kicked every 2 s so the machine stays up to be
read.

## A turn

| | Is done | Decided by |
|---|---|---|
| 1 | reaps up to 16 ended children (`turn.max_reaped`); reads the time of the program's last beat: the turn at which the heartbeat file's modification time was last seen to change, by the monotonic clock, so a wall clock set back or forward changes nothing | `turn.reap`, `turn.Beats` |
| 2 | with a hung program still there a second after its SIGKILL, looks whether a tool holds the tools' lock; kicks the watchdog, or not; says whether a hung program is ended; takes each exit; finds what is due | `Loop.begin` |
| 3 | says the turn's lines, writes the exit file | `turn.carryOut` |
| 4 | for each process due: looks at its hold and path files, starts it, puts it in its group | `Supervised.launch`, `turn.spawn` |
| 5 | reads the switch's level (`/sys/class/misc/mcu-erp/switch` reading `off`), takes the end a signal asked; in a stop, and while the panel's light is to be put out, looks whether a tool holds the tools' lock (`turn.changing`); steps the stop; sends its signals; at its end, finishes | `Loop.end`, `turn.finish` |
| 6 | sleeps until the soonest of: `kick_period_ms` on, a restart that is due, the stop's deadline, the stop's next look for a tool | `wake.deadline`, `wakes.wait` |

A turn's report holds 20 lines and 8 file writes; what does not fit is counted and the
count said.

## The watchdog

| Rule | Is |
|---|---|
| The gate | the watchdog is kicked every turn. While no stop is under way, a running program whose last beat is `heartbeat_limit_s` (10) old or older (`watchdog.shouldKick`) is hung: it is sent SIGKILL, said `program heartbeat stalled: the program is ended`, and started again as after any failure, the kicks going on. One still running a second after (`stop.kill_wait_ns`) has not ended: the kicks stop, said (`the hung program did not end: watchdog not kicked`), and the hardware watchdog resets the machine at its own period, the kernel driver's, which nothing here sets |
| The same while a tool is changing the unit | the kicks go on, since that reset would cut the tool's write, said: `the hung program did not end: watchdog kicked while a tool is changing the unit`. They stop at the first turn with no tool at work. A tool begun between then and the reset has its kicks too. Each change is said, so the last line is the one that holds. A tool that never ends is bounded by a stop alone, which someone asks for |
| A start's grace | each run has 10 s from its start; a beat from before the start is an earlier run's and counts for nothing |
| Not running | a program waiting to be started again, held, or given up is no hang: the kicks go on. So do they through the whole stop |
| The program's side | it beats every 1,000 ms while each deck has published a report since the last beat (`src/deck/app/lifecycle.zig`) |

## Restarts

| An exit | Then |
|---|---|
| Status 0 | a stop that was asked for: started again after 500 ms, not counted. `NAME exited cleanly; restart in 500 ms` |
| Any other status, or a signal | a failure, counted: `NAME failed; restart in N ms`. Status 127 is a program that could not be run (`os.process.not_run`) |
| The fifth failure within 60 s | given up: `NAME keeps failing; escalating`. It is not started again. Of the program, "The program given up", below |
| Any, while the machine stops | said and written; it stays down |

**The program given up** is said (`DIAGNOSTIC: deck failed repeatedly`), and then:

| Where | Then |
|---|---|
| The release, where a restart into the maintenance program can be made (`mode.mayFail`) | that restart, by the one stop ("How a run ends"), with the word `failed`: `the program is given up: what else runs is told to stop, then the machine restarts for maintenance`. The panel keeps its picture until the kernel's shutdown puts the display out, and is dark until the loader shows its own |
| Everywhere else | the machine stays up, the watchdog kicked and the services running, and the panel's light is put out (`board.panel.light`): `the panel's light is put out: its program is not started again`. The kernel keeps the last picture of a program that is gone, and that one would look alive and answer nothing. With a tool changing the unit it stays, said once (`a tool is changing the unit: the panel's light stays until it has ended`), and is put out at the first turn with no tool at work: a screen that goes dark during a write asks for the switch |

The restart can be made when the command line has `zlktr.copy=`, which a loader that reads the
words puts there, when the kernel's list has `failed`, and when this start was not one itself
(`zlktr.start=failed` on the line). A loader that finds no maintenance program to start comes
back to the release, which then would fail and restart for ever. The utility plan stays up
to be reached over SSH.

The policy's numbers (`backoff.Policy`):

| Field | Value | Is |
|---|---|---|
| `base` | 500 ms | the delay after a first failure, doubled at each one remembered: 500, 1,000, 2,000, 4,000 ms |
| `window` | 60 s | how long a failure is remembered |
| `max_in_window` | 5 | failures remembered at once that give it up |

Every exit is said (`NAME exited with status N`, `NAME killed by signal N (NAME)`). The
program's statuses are `Exit`'s in `src/deck/app/lifecycle.zig`: 0 stopped, 1 internal,
3 display, 4 audio, 7 event ring. 2 (usage) and 8 (stop incomplete) are kept for causes
the program does not have, and no number is given a second meaning.

## How a run ends

A run ends in a power-off or a restart, both by the same stop.

| Asked by | The end | Said |
|---|---|---|
| The power switch's level reading `off` | power-off | `the power switch is off: the program is told to stop` |
| SIGUSR2 to PID 1 (busybox's `poweroff`; the deck program's standby) | power-off | `USR2: the program is told to stop, then the machine powers off` |
| SIGTERM to PID 1 (busybox's `reboot`) | restart | `TERM: the program is told to stop, then the machine restarts` |
| The program given up, in the release ("Restarts") | restart, for maintenance | `the program is given up: what else runs is told to stop, then the machine restarts for maintenance` |
| SIGUSR1 to PID 1 (busybox's `halt`) | none: refused | `USR1 (halt) is not offered: the watchdog would reset a halted machine; reboot or poweroff` |

The order, with the times in `stop.zig`:

| | Step | Time |
|---|---|---|
| 1 | Every running process, services and program, is asked to stop: SIGTERM, but the serial shell SIGHUP (`Service.asked_by`), since a shell takes no notice of SIGTERM and held every stop of the utility plan to the deadline of step 2 (seen on the unit: 12 s from the standby keys to the power-off). The shell is asked only once no tool is at work ("A tool at work", below). Nothing is started again from here, and an exit is no failure. The deck program fades its decks and lets its drives go | at once |
| 2 | The program and every service are waited for, each told in step 1, until none is running; and so is a tool that is changing the unit ("A tool at work", below), until it has ended | up to `deadline_ns`, 12 s from step 1 or from when a tool was last seen, and never past `limit_ns`, 85 s from step 1 |
| 3 | What is still there is sent SIGKILL, the program and every service: `what still ran at the deadline is ended: the program and every service` | waited `kill_wait_ns`, 1 s more; one still there then is gone on without: `what was ended has not gone: the stop goes on without it` |
| 4 | `stopped: the kernel is asked to power off` (or `to restart`); `sync`, said `written out in N ms`; every file system mounted under `/run/stick/` (`board.usb.sticks_dir`) is unmounted, said `unmounted PATH`; one still held is made read-only where it stands (said `PATH is busy: made read-only`, or `PATH is held open for writing: left mounted, written out by the sync`), as the volumes are; another error is said `unmount PATH: ERROR`; then `/var/lib/data` and `/var/lib/config`, each that is mounted (`turn.letGoVolumes`): unmounted, which commits a UBIFS volume's journal; when something still holds a file on it, made read-only where it stands, which commits it too: `PATH is busy: made read-only`. The kernel refuses read-only while a file on it is open for writing; then it is left mounted, what was written being on the flash already by the `sync`: `PATH is held open for writing: left mounted, written out by the sync` | the kernel's |
| 5 | `the kernel is asked for the power_off now` (or `restart`), then `reboot(2)`. A restart for the player ("What a restart is for", below) with a kernel loaded for a kexec (`/sys/kernel/kexec_loaded` reads 1, a controller's `kexec -l`) is that kernel started by kexec, said `restart: into the loaded kernel by kexec`, the loader not run; a kexec that comes back is a restart through the loader, said. When the stop went on without something that still runs, the restart is through the loader, kernel loaded or not (`restart: through the loader, not into the loaded kernel: something still runs`): nothing stops a core still drawing or a write under way before the next kernel has its memory | the kernel's |

**A tool at work.** The unit's tools that change it (an update, a copy of the system written)
hold the lock on `/run/zlktr-tools.lock` (`plan.tools_lock`) while they run. A stop waits for
that lock's holder, whoever started it, said once: `a tool is changing the unit: the stop waits
for it`. It is not signalled: a tool ended in the middle of a write leaves what it wrote
half done. So the serial shell is asked to stop (SIGHUP) only at the first turn with no tool at
work: a shell's end hangs up its terminal, and with it a tool started there. The lock is looked
for in the kernel's list (`/proc/locks`) each turn of the stop and every 250 ms, and not tried,
since trying it would refuse a tool that takes it in that instant. At 85 s from step 1 the stop
goes on without the tool: `a tool is still changing the unit: the stop waits no longer`, and
the shell's SIGKILL of step 3 then ends one started at the serial console. By the erp
controller's firmware it waits 100 s for the last frame once the power switch is off, then takes
the supply by itself; on the unit a last frame was taken 93 s after the switch. The 15 s left are
the kill's, the writing out's and the unmounts', and that they are enough is not measured. A
restart's stop has the same limit, since the switch may go off in it. The lock is looked at once
more before a kexec, since a tool may have begun during step 4. Outside a stop it is looked at
only while a hung program has not ended after its SIGKILL, and while the panel's light is to be
put out: reading the list makes every other taker of a lock on the machine wait.

With nothing running and no tool at work an end asked is step 4 at once, and who asked is not said. With no program (one
held, waiting or given up) the services are told and waited for as
in steps 1 to 3.

The watchdog is kicked through steps 1 to 3 and not from step 4 on: a write-out, an
unmount or a driver's shutdown that does not end is ended by the watchdog's reset, and
the line that does not come says where the end waited. If `reboot(2)` returns, the loop goes on
with the watchdog fed no more, said once (`the kernel did not end the run: the watchdog is
fed no more, and resets the machine`), so the hardware watchdog resets the machine.

**What a restart is for.** Who asks for a restart may first write a mode to
`/run/zlktr-restart.mode` (`os.power.restart_mode_path`), whole, one word; then it sends SIGTERM.
The stop is the same for every mode. The file is read once, when the stop has ended, so an asker
that does not go on to its SIGTERM removes it: the next restart would take it for its own.

| The word | The restart |
|---|---|
| `normal`, or no file | the player: the loaded kernel by kexec when there is one, else the loader |
| `maintenance` | the maintenance program |
| `update` | the update under way, to go on |
| `secondary`, `secondary-maintenance`, `secondary-update` | the same three by the loader's second copy |
| `failed` | none: it is the supervisor's own, for the program given up ("Restarts"), and from a file it is as any other text |
| any other | as `normal`, and said: `restart: PATH names no mode: for the player` |

For every mode but `normal` the kernel is asked to restart with the word
(`LINUX_REBOOT_CMD_RESTART2`), which its reboot-mode driver keeps through the reset for the
loader to read: `restart: for MODE, through the loader`. That is never a kexec, a kernel loaded or
not, since the word is the loader's to read. A kernel whose list
(`/sys/class/reboot-mode/syscon-reboot-mode/reboot_modes`) has no such word still restarts, and
the loader starts the player: `restart: this kernel has no word for MODE: the loader starts the
player`. A stop that ends in a power-off reads no mode.

A restart is the kernel's: the loader starts again and boots the image selected, or what the
mode's word asks of a loader that reads it. A
power-off is the kernel's too: its link driver sends the erp controller its power-down
frame. By the controller's firmware, as the kernel's project reads it, the controller obeys
a power-down whatever the switch says, takes the main supply and stays in its own standby
(the standby light lit) until the switch is cycled or its wake key pressed. So SIGUSR2's
power-off with the switch on leaves the unit in that standby with its switch on.

**A flick of the switch** (off, then on again while the machine runs) is the controller's,
not the supervisor's: it powers the machine down at once and starts it again by itself, the
mute closed 8 ms after the switch comes back, the supply off at 318 ms, back at 1.33 s, the
SoC's reset released at 1.67 s (the kernel's project, in its firmware harness). The stop the
switch's going off began is cut short by it: nothing more is stopped, synced or unmounted.
What it costs is a power cut's: the writable volumes (`/var/lib/config`, `/var/lib/data`)
replay their journals at the next start and lose what was written since their last commit,
and a stick in a socket is pulled without its unmount.

When ends cross:

| During a stop to | Asked | Then |
|---|---|---|
| restart | the switch off, or SIGUSR2 | the stop ends in a power-off: `the stop ends in a power-off, not a restart` |
| restart or power-off | SIGTERM | nothing: a power-off is never turned into a restart |
| power-off asked by the switch | the switch back on | the erp controller restarts the machine itself within 0.3 s ("A flick of the switch"): the stop goes no further |
| none | the switch off and a signal in one turn | the switch's: a power-off |
| restart for the program given up, or none and the program given up in the same turn | SIGTERM | the restart is for the mode its asker wrote, so an update whose tool the stop waited for goes on by `update`; with none written, or `normal`, it is for maintenance (`failed`) as before, and a kernel loaded for a kexec is not started (`mode.ofRestart`) |

A signal sent before the wakes are open is dropped by the kernel, as any signal to PID 1
with no way to take it is.

## Standby

Standby is the power-off of "How a run ends", asked with the power switch on: the erp
controller takes the main supply and stays in its own standby, the standby light lit, until
its key is pressed or the switch cycled; the machine then starts from cold. Seen on the
unit (2026-12-20).

The deck program asks it by SIGUSR2 to the supervisor when SHIFT and the standby key are
pressed and no deck plays ([controls.md](../../deck/spec/controls.md#standby-and-wake)).
The supervisor does nothing more for it than for busybox's `poweroff`: the same signal, the
same stop.

## The root on the unit's flash (Proposed)

Not built, but for the `system` volume's image; pending review. The kernel's half
(the partition map, UBI and its volumes, the command line) is the kernel project's proposal,
`../xz-linux/xz/docs/kernel/notes/flash-root.md`: one UBI partition from 25 MiB to 255 MiB,
volumes `system` (the read-only root), `config` and `data`. This is the supervisor's half.

The `system` volume's image is built: `zig build system-volume` (`zbuild/system.zig`) makes
it from the utility root image's tree, as UBIFS with zstd, for the numbers of that layout
(`zbuild/flash.zig`, which holds them once and works out what the file system is told). One
root image is one volume, the same bytes at every making on any machine: mkfs.ubifs is
given each directory in the order of its names (`tools/sorted_dirs.zig`), and the build
sets every inode's times to 0 and makes the UUID from the image (`tools/ubifs.zig`). No
release userland exists yet, so the volume holds what the utility image holds. The emulator's
release start boots it, with `dev` on the kernel's line.

### How it starts

| | On a RAM root | With the root on flash |
|---|---|---|
| The root | the image's RAM root, the kernel running `/init` (`rdinit=/init`) | the release image: the kernel attaches UBI and mounts `ubi0:system` read-only itself (`ubi.mtd=ubi root=ubi0:system rootfstype=ubifs ro rootwait`), then runs `init=/sbin/supervisor`. No RAM root. The utility image and the recovery image keep their RAM roots and `rdinit=/init` |
| The plan's words | read from `/proc/cmdline`, wherever they are | the same: the release plan is still the line with neither `dev` nor `recovery` |
| `/dev` | the supervisor mounts devtmpfs | the same: the kernel mounts no devtmpfs of its own (`DEVTMPFS_MOUNT` is off in every variant). The `system` volume ships a real `/dev/console` (character 5, 1) under that mount point: the kernel opens it on the root to give init its descriptors 0 to 2, and without it init starts with none. The devtmpfs mount then hides it |
| A root that will not mount | not a case | the kernel panics before the supervisor exists and restarts 10 s later, for ever. Falling back to `kernel_b`'s recovery after repeated failures is the loader's (a boot count), not the supervisor's |

### What the plans mount

Built: the release and the utility plans mount `/var/log` in RAM and the NAND's two writable
volumes ("The start", steps 1 and 5a), and the stop lets the volumes go ("How a run ends",
step 4). A volume that does not mount is said and the program is started without it: it
keeps nothing it cannot lose, and its settings are on the stick. The plan's test says the
plans with the deck program mount `ubi0:config` and `ubi0:data` and nothing else of the NAND, that
recovery mounts nothing of it, and that no plan mounts `ubi0:system`.

| Plan | With the root on flash |
|---|---|
| release | the flash root, and the mounts above |
| utility | the RAM root by TFTP, and the same volumes as the release, read-write. The program writes the NAND in its use, and development is to exercise that, not avoid it; the kernel's next key attaches the `ubi` partition in the utility image too |
| recovery | unchanged: its RAM root from `kernel_b`, nothing of the NAND mounted. Its use grows: the image a person repairs or lays out the UBI partition from, by SSH, with the tools its image holds ([recovery](../../recovery/spec/README.md); its kernel has UBI and attaches nothing by itself, so the layout is made whole from it), and the image the loader's boot count falls back to |

### What it must not assume is in RAM

- The root is read-only. Every directory a mount needs must be in the `system` volume, since a mount on a read-only root cannot make its target: `/dev`, `/proc`, `/sys`, `/run`, `/tmp`, `/mnt/cache`, `/var/log`, `/var/lib/config`, `/var/lib/data`. The volume's build makes them, and leaves out `/init` (`zbuild/system.zig`).
- Nothing is written outside `/run`, `/tmp`, `/mnt/cache`, `/var/log`, the two writable volumes and the sticks. The supervisor and the program meet that: the identity's record, the exit file, the heartbeat and the program's traces are under `/run`, and `deck.conf` is on the stick. `dropbear -R` makes its host keys under `/etc/dropbear` at its first connection, always there whatever `-r` says. On the flash root that is a link to `/var/lib/config/dropbear` (`zbuild/system.zig`), which the utility plan makes after mounting `config` (step 5b): so the utility plan, which the unit's flash root runs while the deck is developed (`dev` on the release tree's line), keeps one host key across starts. The release plan runs no SSH.
- The programs' code is read from flash, not from RAM. The program locks every page mapped at its start (`os.sched.lockPresentMemory`, `mlockall(MCL_CURRENT)`), so its code is read once, as it starts, and never faulted in from NAND by a real-time thread. The supervisor locks nothing: its code can be evicted and read again from flash, which costs a stop or a restart a few milliseconds. Proposed: the supervisor locks its pages at its start too, so a stop never waits on the flash for code.
- Reading the identity from the `env` partition (`/proc/mtd`, `/dev/mtdN`) is unchanged: `env` keeps its name and place.

**An attach on a unit not laid out.** From kernel `66e1116b` every image of ours attaches the
`ubi` partition, the utility's included. On a unit whose NAND has not been laid out the
attach is refused and nothing is written: the stock software keeps two UBI images in that
region, and UBI refuses a partition whose images disagree. That was measured on the emulator
over a copy of the unit's flash,
the chip byte-identical afterwards; the unit's flash as it stands has not been measured. An attach formats a partition only when it is
blank or already laid out ([unit.md](../../../unit.md), "A new image"). The utility plan then
goes on with no volumes, its mounts of `config` and `data` refused and said; a release image
has no root and the kernel restarts for ever. The first boot of an attaching image on the
unit requires authorization.

### The stop

Built ("How a run ends", step 4): after the sticks, `/var/lib/data` then `/var/lib/config`,
each unmounted; or made read-only where it stands when it is busy, which the kernel allows
only while nothing on it is open for writing; or else left mounted, the `sync` before having
written it out. A place with nothing mounted on it is passed over unsaid.

The watchdog is not kicked from step 4: a commit that never ends is ended by the
reset, and the line not said says where it waited. A power cut with no stop (the supply
pulled) never risks the root, which is read-only; the writable volumes lose what was written
since their last commit, and UBIFS replays its journal at the next mount. `/proc/mounts` is
read into 4,096 bytes ("Open"): with the new mounts its list is about a kilobyte.

### How standby meets it

Standby is a power-off ("Standby"): the stop above, the volumes unmounted or read-only
before the last frame.

### The `config` volume: the system's configuration

The `config` volume holds system configuration. DJ settings stay in `deck.conf`
on the stick, and the program reads them there; the unit keeps no second
copy.

What the system's configuration is for this project: nothing yet. The supervisor's plan is
data in its code (`plan.zig`, "there is no other configuration") and reads no file of
`/etc`; the program reads its numbers from `config.zig`. What would go on `config` when it
exists, each its own proposal:

| Candidate | Why it is not there yet |
|---|---|
| SSH host keys, if the release plan ever runs SSH | the release plan runs no SSH |
| Network settings that differ from the defaults (a fixed address, a hostname) | the deck takes DHCP and a link-local address, and has a fixed hostname |
| System-wide settings | Automatic standby policy remains open |

Until one exists the volume is made and mounted, and empty.

### What the deck needs kept in the kernel

Beyond the kernel's own list (`io_uring`, `signalfd`, `epoll`, `timerfd`, `eventfd`,
`inotify`, devtmpfs, tmpfs, proc, sysfs, UBI, UBIFS, the watchdog, the link driver, exFAT),
what the supervisor and the program open:

| What | For |
|---|---|
| the MTD character devices and `/proc/mtd` | the identity from `env` |
| `/dev/kmsg`, `printk_devkmsg` | every line of both programs |
| cgroup v2 with `cpu`, `cpuset`, `memory`, `io`, `pids` | the three groups |
| `SCHED_FIFO`, `isolcpus`, `nohz_full`, `irqaffinity`, `/proc/irq/*/smp_affinity_list` | the audio core and its interrupt |
| `mlockall` with an unlimited `RLIMIT_MEMLOCK` | the program's memory |
| the `performance` governor (`cpufreq/policy0`) | written at the start |
| `/proc/device-tree` (`chosen/u-boot,version`, `chosen/zlktr,u-boot-build`) | what the loader and the image say of themselves |
| DRM/KMS (`/dev/dri/card*`) and the GPU's 2D | the screen |
| ALSA's PCM (`/dev/snd/pcmC*D*p`, `/sys/class/sound`) | the decks' outputs |
| evdev (`/dev/input/event*`, their names in sysfs) | the touch screen and the power switch |
| the misc attribute `mcu-erp/switch` and the `/dev/mcu-*` nodes | the switch's level and the links |
| USB host, mass storage, the uevent netlink socket | the sticks |
| `fec`, IPv4 with multicast, TCP and UDP, `/sys/class/net/*`; IPv6, built into the release and utility kernels, which no program here uses | the network and discovery |
| `/sys/class/thermal/thermal_zone0` | INFO's temperature |
| the backlight class | the screen's light raised at a start that finds it below its default |

Nothing beyond what runs: the kernel project finds all of it in the release kernel's built configuration. The init path is `/sbin/supervisor`; the RAM roots keep
`/init` as a link to it.

## Tests

| Kind | Where | Checks |
|---|---|---|
| Pure | `plan.zig` | the words on the line; each plan's steps and their order; the services, the cgroup tree's controllers before its groups, the processor's clock, the NAND's volumes and their order at the stop |
| Pure | `loop.zig`, `stop.zig`, `services.zig`, `backoff.zig`, `watchdog.zig`, `wake.zig` | the gate, and with a tool at work; restarts, back-off and the give-up, its light put out or left for a tool; the hold and path files; each end asked, the deadline, the kill, the ends that cross; a tool waited for and the limit; what the kernel is asked for; the report's lines |
| Pure | `mode.zig` | a mode by its word, every other text none; a word known by the kernel's list; when a program given up may restart; an asker's mode over `failed` |
| Pure | `identity.zig`, `irq.zig`, `cmdline.zig` | an environment sector's identity and each reason for none; the interrupt by name; the isolation check |
| Pure | `src/os/cmdline.zig`, `identity.zig`, `mount.zig` | a word and a key's value on the command line; an address read; what is mounted at and under a place |
| System | `tests/system/os/process_test.zig`, `signals_test.zig` | a program that cannot be run ends with 127; a signal and a child's end read from the descriptor |
| System | `tests/system/os/flock_test.zig` | a file's lock seen while it is held; looking makes no file |
| Machine (`supervisor`) | `tests/machine/supervisor/start_test.zig` | a mount, a directory, a write, a node waited for, the isolation check, the audio interrupt placed, the identity's record, the Ethernet interface found and brought up |
| Machine (`supervisor`) | `tests/machine/supervisor/turn_test.zig` | a program started in its group and reaped; the path file; the beat's time; what a due process finds; the switch's level; the unmount under the sticks' directory; the NAND's volumes let go (one unmounted, one held by a reader made read-only, one held by a writer left mounted, a place with nothing mounted passed over, tmpfs standing in for UBIFS); the loop's sleep; the panel's light put out with the program given up, and with a lock held only once it is let go; a program its SIGKILL does not end (a thread of the kernel's stands for it), not kicked for but while a lock is held; a restart's mode read from its file |
| Machine (`os`) | `tests/machine/os/` | the watchdog opened and kicked; mounts and unmounts; an interface's address and bringing it up |
| The emulator, `boot` | `tests/emulator/standin_hung.zig`, `zbuild/emulator.zig` | the supervisor as `/init` with a stand-in for the program: one whose beat stalls is ended and started again in 500 ms; one deaf to being told to stop is ended at the stop's deadline once the switch goes off, and the power-off asked |
| The emulator, `restart` | `tests/emulator/standin_deck.zig`, `standin_restart.zig` | two starts with a stand-in for the program: the switch off, the program told to stop, and the switch on again, at which the erp controller itself starts the machine again with the stop unfinished; and SIGTERM to PID 1, the stand-in's mount under `/run/stick/` unmounted, the restart, the switch never moved; and a third with the deck program itself, the standby: a deck's SHIFT held and the second key pressed at the far end, the program's SIGUSR2, the stop, the kernel's power-off obeyed by the erp controller with its switch on, and the second key alone starting the machine again; and a fourth, the quiet restart, with the deck program and a hand where the plan has the console's shell (`tests/emulator/quiet_restart.zig`): the program ended alone by SIGKILL and then by SIGTERM, held by `/run/deck.hold` and started again, while the runner watches the lights and the display ([the machine](../../deck/spec/machine.md), "Tests"). And `standin_kexec.zig`: a kernel loaded and SIGTERM sent while a tool holds the lock; the stop outlasts the program and then the tool, and only then starts what is loaded, which says so. And a restart asked with `maintenance` in the mode's file, which the kernel restarts with |
| The emulator, `restart` | `zbuild/emulator.zig`, `tools/tree_line.zig` | the release's plan with no program to run, on a line with a loader's words and without `dev`: given up after five failures, the machine restarts with `failed`; started with `zlktr.start=failed`, it says that it puts the panel's light out (that the level is 0 is the machine case's), no write of it is refused, it stays up for 10 s, and the switch then powers it off |
| The emulator, `root` | `zbuild/root.zig`, `zbuild/emulator.zig` | the utility root image: everything the plan starts running, each in its group, an address by DHCP, the watchdog held open, the beat fresh; the file systems in RAM mounted in the plan's order, `/run` and `/var/log` taking no device and no program with its owner's rights; and the program started again by the supervisor after a stop it was told (TERM) and after a kill (KILL), each time another process in its group within the delay, still there four seconds on and beating |
| The emulator, `recovery` | `zbuild/recovery.zig`, `zbuild/emulator.zig` | the recovery root image on the kernel's recovery variant: the recovery plan carried out (its three services, the console's shell and the maintenance program running, no deck program, the watchdog held open, an address by DHCP, exactly its mounts and nothing of the flash); and, after a restart the image's own tool asks the kernel for, the plan carried out again, the switch off, the program told to stop and the power-off asked. What else that start asks is the recovery image's ([recovery](../../recovery/spec/README.md), "Tests") |
| The build's own (run by `zig build test`) | `zbuild/flash.zig`, `tools/ubifs.zig`, `tools/sorted_dirs.zig` | the flash layout's numbers and what the `system` volume's file system is told from them; a UBIFS superblock's sizes, compressor, areas and UUID read, and what is not a whole one refused; two makings of one tree at two moments with two UUIDs made one image, every node sound after, another tree another UUID, and a damaged node, stray bytes, a node longer than its block, a signed image and a short one refused, the image left as it was; a directory's records handed out in their names' order |

Every emulator start boots the utility plan with `emu`, but the recovery's, which boots the
recovery plan with `emu`, and the two of the program given up, which boot the release's. What a change here needs before it is merged is in `AGENTS.md`.

## Open

| | |
|---|---|
| The give-up says nothing on the screen | where no restart into the maintenance program is made, the panel is dark and the log alone says why, until the machine is restarted. A service given up is one line, and the panel as it is |
| No image restarts into the maintenance program yet | the kernel's `release` variant has `dev` on its command line while the deck is developed, so the supervisor carries out the utility plan there, which stays up with the panel dark |
| Proposed: that restart with `dev` on the line | it is made wherever the root is the flash's and the line has `zlktr.copy=`, whatever the plan. Without that word the machine stays up as now: a loader that does not read the restart's word would start the same release again, without end |
| Proposed: `dev` taken from the release's line | the release's plan then runs, which has no SSH, so a Mac reaches the unit through recovery alone. It needs all four first: a loader that reads the words on the unit; the maintenance program's update from a stick, with one update and one return to the release made on the unit; the deck's own way into maintenance; and another way for the emulator's checks that log in to a running release to see that it is up |
| A failed fork spins | A process waiting to be started again whose fork fails stays due: the loop turns without sleeping, a line each turn, until one succeeds |
| No session | A child is not made a session's leader and has no controlling terminal from the supervisor |
| `/proc/locks` is read into 4,096 bytes | about 60 locks. In a longer list the tools' lock is looked for in what was read; not found there, or the list not read, no tool is waited for, and that is said |
| `/proc/mounts` is read into 4,096 bytes | A longer list is not read: nothing under the sticks' directory and none of the volumes is let go of, and that is said |
| More than 16 exits at once | The rest are reaped at the next turn, up to `kick_period_ms` later: their signal was read before the first 16 were taken. The comment on `turn.max_reaped` says the turn comes at once |
| The release plan is data alone | For the release plan only its root's volume is built, from the utility image's tree (`zig build system-volume`), and no start boots that plan from it: the release's start boots it with `dev`, and the two starts of the program given up carry the plan out on a RAM root with no program, no volume and no library |
| The system volume is checked by its superblock and its nodes' checksums alone | The build holds the image to the layout's sizes and the compressor, and every node outside the LEB properties' tree to its checksum; that it holds the root's files, the mount points and `/dev/console` is not checked by the build. The release's start boots it, which shows the files that start runs and no other |
| Not run on the emulator | the refusal of SIGUSR1. A hung program that does not end at its SIGKILL, and the panel's light kept for a tool, are the machine case's, by the turns `main` takes (`turn.Turns`), and not a whole start's. (A stalled beat ending the program, its restart, and SIGKILL at the stop's deadline are the `boot` area's hung start.) `wakes.zig` has one test, the machine case of the loop's sleep: which signal asks which end is checked only by the `restart` area's SIGTERM and its standby's SIGUSR2 |
