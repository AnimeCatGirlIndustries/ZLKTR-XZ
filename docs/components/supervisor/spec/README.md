# supervisor

The machine's first program (PID 1), started by the kernel as `/init` (a link to
`/sbin/supervisor` in the root image). It brings the system up, starts the services and the
deck program, kicks the hardware watchdog while the program beats, starts again what
exits, and ends the run by an orderly stop. It never exits.

It allocates nothing: every buffer is fixed. It calls the kernel through `src/os/` and no
C library. Linux only.

## Where it is

| File | Holds |
|---|---|
| `src/supervisor/main.zig` | `main`: the plan chosen, its steps carried out by one switch, then the loop, a turn at a time |
| `plan.zig` | the duties as data: each plan's list of steps and the loop's numbers. Nothing here does anything |
| `start.zig` | each kind of step carried out against the kernel; what goes wrong is a line in the log, and no step stops the start |
| `cmdline.zig` | a word or a key's value on the kernel's command line; what the line lacks of the audio core's isolation |
| `identity.zig` | the unit's Ethernet address and serial number from one sector of the loader's environment. Pure |
| `irq.zig` | the audio interrupt's number and its thread's name. Pure |
| `wakes.zig` | what wakes the loop: one io_uring over the signal descriptor, the power switch's input device and a timer |
| `loop.zig` | a turn as two decisions, `begin` and `end`. Pure |
| `turn.zig` | what the decisions need found out and what they say done: the reaping, the beat, the spawn, the signals, the end |
| `services.zig` | one supervised process as a machine: when it is started, what its exit means, the report of a turn. Pure |
| `backoff.zig` | the restart policy. Pure |
| `watchdog.zig` | whether the watchdog is kicked. Pure |
| `wake.zig` | how long the loop sleeps. Pure |
| `stop.zig` | the end of a run as a state machine. Pure |
| `src/os/` | the kernel's calls: `process` (fork and exec, reap, kill), `signals` (a signalfd), `watchdog`, `heartbeat`, `power` (`reboot(2)`), `mount`, `net`, `sched`, `log`, `sys`, `uring` |
| `src/board/root.zig`, `usb.zig` | the cores, the priorities, the Ethernet driver's name, the sticks' directory |

## The plan

`main` mounts `/proc`, reads `/proc/cmdline` (4,096 bytes) and picks one plan by whole
words anywhere on the line, bare or as a key (`plan.asked`). The line is the kernel
tree's: its `/chosen/bootargs`, which the kernel project owns.

| Word | Plan | Is |
|---|---|---|
| `recovery` | recovery | the network, SSH and the serial shell; no program, no audio policy. It wins over `dev` |
| `dev` | utility | the release plan with SSH, the serial shell, debugfs, and the three files that steer the program |
| neither | release | the network and the program |
| `emu`, with any | the same plan | an emulated machine: the frequency governor is not written |

## The start

The steps, in this order (`plan.steps`). A step that fails is said and the start goes on.

| | Step | Plans | Does |
|---|---|---|---|
| 1 | mounts | all | `sysfs` on `/sys`; `devtmpfs` on `/dev`; `tmpfs` on `/run` (`nosuid`, `nodev`, `mode=0755`); `tmpfs` on `/tmp` (`size=32m`); `cgroup2` on `/sys/fs/cgroup`. Nothing kept on the NAND is mounted |
| | | release, utility | `tmpfs` on `/mnt/cache` (`size=64m,mode=0755`) |
| | | utility, recovery | `devpts` on `/dev/pts` (`mode=0600`); `debugfs` on `/sys/kernel/debug` |
| 2 | watchdog | all | `/dev/watchdog` opened, which arms it, and kicked. It is never closed |
| 3 | isolation check | release, utility | a warning for each of `isolcpus` (not listing core 3), `nohz_full`, `irqaffinity` the command line lacks |
| 4 | sysctls | all | `vm.min_free_kbytes` 16384, `vm.dirty_background_bytes` 4194304, `vm.dirty_bytes` 16777216, `vm.dirty_writeback_centisecs` 100, `vm.swappiness` 0, `vm.vfs_cache_pressure` 50, `kernel.printk_devkmsg` on |
| 5 | the kernel's log | all | `/dev/kmsg` opened: from here every line goes to the console and to the kernel's log |
| 6 | cgroups | all | the controllers and the three groups, below |
| 7 | governor | all, not with `emu` | `performance` to `cpufreq/policy0/scaling_governor` |
| 8 | audio interrupt | release, utility | the thread of the interrupt named `20ec000.dma-controller` made SCHED_FIFO `board.fifo.audio_interrupt` (85), then the interrupt put on `board.cores.audio` (3). If the class is refused the interrupt is left where it is |
| 9 | Ethernet | all | the interface run by the driver `fec` (`board.ethernet_drivers`) is found by `/sys/class/net/<name>/device/driver`; `@ethernet` in a later step or a service's arguments is its name |
| 10 | identity | all | below |
| 11 | links up | all | `lo`, then the Ethernet interface. Addresses are the services' to get |
| 12 | device nodes | release, utility | `/dev/mcu-power`, `/dev/mcu-panel`, `/dev/mcu-mixer`, `/dev/mcu-jog-l`, `/dev/mcu-jog-r`, each waited for up to 3 s (`main.expect_ns`) and said when missing |
| | | recovery | `/dev/mcu-power` alone |
| 13 | wakes | all | below. Before anything is started that can exit |
| 14 | services, program | all | handed to the loop, which starts them at its first turn |

Nothing kicks the watchdog between step 2 and the first turn: the rest of the start has
the driver's period.

### The cgroups and the cores

`+cpu +cpuset +memory +io +pids` is written to `cgroup.subtree_control`, then:

| Group | `cpuset.cpus` | Memory | Runs |
|---|---|---|---|
| `rt` | 2-3 | `memory.min` 256M | the deck program: its real-time threads on core 3 (`board.cores.audio`), the rest on core 2 (`board.cores.program`) |
| `io` | 0-1 | `memory.high` 256M | `udhcpc`, `zcip` |
| `system` | 0-1 | `memory.max` 96M | `dropbear`, `getty` |

The supervisor stays in the root group. A child is put in its group after it is started,
by its number written to the group's `cgroup.procs`.

### The identity

The MTD partition named `env` is read, up to 8 sectors of 0x20000 bytes. The first sector
that is an environment (its CRC-32 checks) with an `ethaddr` and a `serial_num` gives the
identity: the address is given to the Ethernet interface, which is still down, and
`/run/deck.identity` is written as a `mac` line and a `serial` line. With none the
interface keeps the kernel's address and the record is one line, `missing <why>`, the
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

**The deck's address.** The interface holds two IPv4 addresses: the DHCP lease
(`image/net/udhcpc.script`) and, always, a link-local one (`image/net/zcip.script`), so a
deck cabled straight to a laptop or another deck still has an address. The scripts route
IPv4 multicast from the leased address while there is a lease and from the link-local one
when there is none. The deck program takes its address from that route
(`os.net.sourceTo`): it is the address discovery announces and the screen shows. The root
image's start checks it in the unit's order, the lease coming after the link-local address
(`zbuild/emulator.zig`).

At most 8 processes are supervised (`loop.max_supervised`). The program's files:

| File | Plans | Is |
|---|---|---|
| `/run/deck.heartbeat` | with a program | touched by the program at each beat (`os.heartbeat`, `config.heartbeat.period_ms` 1,000 in `src/deck/config.zig`) |
| `/run/deck.exit` | with a program | how the last run ended, one line replaced at every exit: `exited with status N at S.mmm s` or `killed by signal N (NAME) at S.mmm s` |
| `/run/deck.hold` | utility | while it exists the program is not started, uncounted; started at the first turn after it is gone |
| `/run/deck.path` | utility | one absolute path of at most 255 bytes: an executable regular file named `deck` is started in the program's place. Anything else is refused and said |
| `/run/deck.args` | utility | arguments, one a line, at most 1,023 bytes and 16 arguments, used in place of the plan's. More is refused and said |

## The wakes

`wakes.open` blocks SIGCHLD, SIGTERM, SIGUSR1 and SIGUSR2 and reads them from a signal
descriptor; there is no signal handler. The loop sleeps in one io_uring and nowhere else.

| Wake | From |
|---|---|
| A child ended, or a signal PID 1 takes | the signal descriptor |
| The power switch's key moved | the input device named `xdj-xz power switch`, looked for among `event0` to `event31`. One that goes away is closed and looked for again each turn |
| The clock | a timer to the turn's deadline, never more than `kick_period_ms` (2,000) away |

A kernel with no signal descriptor or no ring is not ours: the start ends at
`DIAGNOSTIC: the supervisor cannot wait on its children: this kernel is not one of ours`,
nothing is started, and the watchdog is kicked every 2 s so the machine stays up to be
read.

## A turn

| | `main` does | Decided by |
|---|---|---|
| 1 | reaps up to 16 ended children (`turn.max_reaped`); reads the time of the program's last beat, the heartbeat file's modification time | `turn.reap`, `turn.lastBeat` |
| 2 | kicks the watchdog, or not; takes each exit; finds what is due | `Loop.begin` |
| 3 | says the turn's lines, writes the exit file | `turn.carryOut` |
| 4 | for each process due: looks at its hold, arguments and path files, starts it, puts it in its group | `Supervised.launch`, `turn.spawn` |
| 5 | reads the switch's level (`/sys/class/misc/mcu-power/switch` reading `off`), takes the end a signal asked; steps the stop; sends its signals; at its end, finishes | `Loop.end`, `turn.finish` |
| 6 | sleeps until the soonest of: `kick_period_ms` on, a restart that is due, the stop's deadline | `wake.deadline`, `wakes.wait` |

A turn's report holds 20 lines and 8 file writes; what does not fit is counted and the
count said.

## The watchdog

| Rule | Is |
|---|---|
| The gate | the watchdog is kicked every turn unless the program is running and its last beat is `heartbeat_limit_s` (10) old or older (`watchdog.shouldKick`) |
| A start's grace | each run has 10 s from its start; a beat from before the start is an earlier run's and counts for nothing |
| Not running | a program waiting to be started again, held, or given up is no hang: the kicks go on. So do they through the whole stop |
| A stalled beat | no kick, and `program heartbeat stalled: watchdog not kicked` every turn. The program is not signalled. The hardware watchdog resets the machine at its own period, the kernel driver's, which nothing here sets |
| The program's side | it beats every 1,000 ms while each deck has published a report since the last beat (`src/deck/app/lifecycle.zig`) |

## Restarts

| An exit | Then |
|---|---|
| Status 0 | a stop that was asked for: started again after 500 ms, not counted. `NAME exited cleanly; restart in 500 ms` |
| Any other status, or a signal | a failure, counted: `NAME failed; restart in N ms`. Status 127 is a program that could not be run (`os.process.not_run`) |
| The fifth failure within 60 s | given up: `NAME keeps failing; escalating`, and for the program `DIAGNOSTIC: deck failed repeatedly`. It is not started again |
| Any, while the machine stops | said and written; it stays down |

The policy's numbers (`backoff.Policy`):

| Field | Value | Is |
|---|---|---|
| `base` | 500 ms | the delay after a first failure, doubled at each one remembered: 500, 1,000, 2,000, 4,000 ms |
| `cap` | 8 s | the longest delay |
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
| SIGUSR2 to PID 1 (busybox's `poweroff`) | power-off | `USR2: the program is told to stop, then the machine powers off` |
| SIGTERM to PID 1 (busybox's `reboot`) | restart | `TERM: the program is told to stop, then the machine restarts` |
| SIGUSR1 to PID 1 (busybox's `halt`) | none: refused | `USR1 (halt) is not offered: the watchdog would reset a halted machine; reboot or poweroff` |

The order, with the times in `stop.zig`:

| | Step | Time |
|---|---|---|
| 1 | Every running process, services and program, is sent SIGTERM. Nothing is started again from here, and an exit is no failure. The deck program fades its decks and lets its drives go | at once |
| 2 | The program is waited for. The services are not | up to `deadline_ns`, 12 s from step 1 |
| 3 | A program still there is sent SIGKILL, it alone: `the program did not exit in time: ended` | waited `kill_wait_ns`, 1 s more |
| 4 | `stopped: the kernel is asked to power off` (or `to restart`); `sync`, said `written out in N ms`; every file system mounted under `/run/stick/` (`board.usb.sticks_dir`) is unmounted, said `unmounted PATH` or `unmount PATH: ERROR` | the kernel's |
| 5 | `the kernel is asked for the power_off now` (or `restart`), then `reboot(2)` | the kernel's |

With no program running (the recovery plan, or a program held, waiting or given up) an
end asked is step 4 at once: nothing is signalled.

The watchdog is kicked through steps 1 to 3 and not from step 4 on: a write-out, an
unmount or a driver's shutdown that does not end is ended by the watchdog's reset, and
the line that does not come says where the end waited.

A restart is the kernel's: the loader starts again and boots the image selected. A
power-off is the kernel's too: its link driver sends the power controller its last frame,
and the controller takes the supply while its switch is off. With the switch on the
supply stays and the kernel restarts the machine, so `poweroff` with the switch on is a
restart.

When ends cross:

| During a stop to | Asked | Then |
|---|---|---|
| restart | the switch off, or SIGUSR2 | the stop ends in a power-off: `the stop ends in a power-off, not a restart` |
| restart or power-off | SIGTERM | nothing: a power-off is never turned into a restart |
| power-off | the switch back on | nothing: the stop completes, and the kernel restarts the machine |
| none | the switch off and a signal in one turn | the switch's: a power-off |

A signal sent before the wakes are open is dropped by the kernel, as any signal to PID 1
with no way to take it is.

## Standby (Proposed)

Not built; for the owner to read before it is built. The deck program's half, and the three
shapes standby can take on this unit, are in [controls.md](../../deck/spec/controls.md),
"Standby and wake (Proposed)".

| Shape | The supervisor's part |
|---|---|
| A: the program's standby, the SoC running | none. The program goes on beating and the watchdog is kicked as at any time. The services run: the deck keeps its address and a paired desktop can still reach it |
| B: the power-off | built: it is "How a run ends". The stock unit's standby is the same last frame to the power controller, so a power-off is the stock unit's standby. If the standby key is to power off as the switch does, the supervisor takes it as a fourth way to ask the power-off: from the program, which reads the key, by `SIGUSR2` to PID 1 as busybox's `poweroff` does, so nothing new is opened. Whether the key then wakes the unit with the switch on is the power controller's, not known |
| C: suspend to RAM | the end of a run grows a third outcome, a suspend: the program told first (as at a stop, but kept running), `sync`, the watchdog left to its driver (it stops counting in the SoC's low-power modes), `/sys/power/state` written, and on resume the program told it is back. Not proposed: nothing can wake the machine as wired today |

Open for shape B: whether a power-off asked by the standby key with the power switch still
on is a restart (as `poweroff` with the switch on is today) or a power-off held until the key
is pressed again; that is the power controller's, and a reading on the unit.

## Tests

| Kind | Where | Checks |
|---|---|---|
| Pure | `plan.zig` | the words on the line; each plan's steps and their order; the services, the groups, the mounts, the loop's numbers |
| Pure | `loop.zig`, `stop.zig`, `services.zig`, `backoff.zig`, `watchdog.zig`, `wake.zig` | the gate; restarts, back-off and the give-up; the hold, path and arguments files; each end asked, the deadline, the kill, the ends that cross; the report's lines |
| Pure | `identity.zig`, `irq.zig`, `cmdline.zig` | an environment sector's identity and each reason for none; the interrupt and its thread by name; the isolation check |
| System | `tests/system/os/process_test.zig`, `signals_test.zig` | a program that cannot be run ends with 127; a signal and a child's end read from the descriptor |
| Machine (`supervisor`) | `tests/machine/supervisor/start_test.zig` | a mount, a write, a node waited for, the isolation check, the audio interrupt placed, the identity's record, the Ethernet interface found and brought up |
| Machine (`supervisor`) | `tests/machine/supervisor/turn_test.zig` | a program started in its group and reaped; the path file; the beat's time; what a due process finds; the switch's level; the unmount under the sticks' directory; the loop's sleep |
| Machine (`os`) | `tests/machine/os/` | the watchdog opened and kicked; mounts and unmounts; an interface's address and bringing it up |
| The emulator, `boot` | `zbuild/emulator.zig` | the supervisor as `/init` with the deck program: the plan carried out, a service that cannot be run started again after 500 and 1,000 ms; the switch off, the program stopped with status 0, the power-off asked |
| The emulator, `restart` | `tests/emulator/standin_deck.zig`, `standin_restart.zig` | two starts with a stand-in for the program: the switch back on during the stop, the kernel restarting; and SIGTERM to PID 1, the stand-in's mount under `/run/stick/` unmounted, the restart, the switch never moved |
| The emulator, `root` | `zbuild/root.zig` | the utility root image: everything the plan starts running, each in its group, an address by DHCP, the watchdog held open, the beat fresh |

Every emulator start boots the utility plan with `emu`. What a change here needs before
it is merged is in `AGENTS.md`.

## Open

| | |
|---|---|
| The give-up is silent | A program that fails five times within 60 s is given up until the machine is restarted: two lines in the log, nothing on the screen, the watchdog kicked. A service likewise, with one line |
| A hung program is never killed | The kicks stop and the hardware watchdog resets the whole machine; the program is not sent a signal or started again |
| `reboot(2)` returning | Its error is said and the loop goes on: the machine is left up with nothing running, the watchdog kicked |
| The unmount is one try | Not forced and not lazy: a file system with a file still open stays mounted, and the end goes on |
| Services are not waited for | They are sent SIGTERM with the program and may still be running when the kernel is asked for the end |
| A failed fork spins | A process waiting to be started again whose fork fails stays due: the loop turns without sleeping, a line each turn, until one succeeds |
| No session | A child is not made a session's leader and has no controlling terminal from the supervisor |
| `/proc/mounts` is read into 4,096 bytes | A longer list is read as empty: nothing under the sticks' directory is unmounted and nothing is said |
| More than 16 exits at once | The rest are reaped at the next turn, up to `kick_period_ms` later: their signal was read before the first 16 were taken. The comment at `turn.zig:16` says the turn comes at once |
| The arguments file feeds nothing | `/run/deck.args` is passed to a program that reads no arguments (`src/deck/main.zig`) |
| Two plans are data alone | No image is built for the release or the recovery plan and no start boots either; only their pure tests read them |
| `src/recovery/` | Two programs with empty `main`s, built by `zig build tools` |
| The beat's age is by the wall clock | `turn.lastBeat` compares the file's time with the wall clock and counts a beat in the future as fresh: a clock set back hides a hung program for as long as it was set back |
| A child is in the root group until it is moved | What it does or forks between its start and the write to `cgroup.procs` is outside its group |
| Not run on the emulator | SIGKILL at the deadline, the power-off by SIGUSR2, the refusal of SIGUSR1, the give-up, and kicks withheld on a stalled beat. `wakes.zig` has one test, the machine case of the loop's sleep: which signal asks which end is checked only by the `restart` start's SIGTERM |
