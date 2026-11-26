# supervisor

## Purpose

PID 1 on the deck: it brings the system up, starts the services and the deck program,
gates the watchdog on the program's heartbeat, restarts what exits, and ends the run. This
file specifies what is built under `src/supervisor/`. It holds one section so far, how a
run ends; the rest of the supervisor is described by its files' own comments
(`src/supervisor/main.zig` lists them) until it is written here.

## How a run ends

A run ends in one of two ways, power-off or restart, and both by one orderly stop. What asks
for it:

| Asked by | The end | Said when the stop begins |
|---|---|---|
| The power switch off | power-off | `the power switch is off: the program is told to stop` |
| SIGUSR2 to PID 1 (busybox's `poweroff`) | power-off | `USR2: the program is told to stop, then the machine powers off` |
| SIGTERM to PID 1 (busybox's `reboot`) | restart | `TERM: the program is told to stop, then the machine restarts` |
| SIGUSR1 to PID 1 (busybox's `halt`) | none: refused and said | `USR1 (halt) is not offered: the watchdog would reset a halted machine; reboot or poweroff` |

Colin, 2026-11-24, of getting the unit onto a new image: "send a sigterm to the sup and
have it dismount and prepare like a shutdown". These are the conventions busybox's `reboot`,
`poweroff` and `halt` follow for PID 1, and the root image carries the first two.

### The orderly stop

The same for every end, and the stop the power switch has always made:

1. Every running process (the services and the program) is sent SIGTERM; nothing is
   started again from here, and an exit is no failure. The deck program's own stop runs:
   its decks fade, its drives are let go (`src/deck/app/lifecycle.zig`).
2. The program is waited for, up to 12 s from the stop's start; past that it is sent
   SIGKILL, and waited for 1 s more. The watchdog is kicked throughout.
3. The program gone (or its wait over), the end is said: `stopped: the kernel is asked to
   power off`, or `stopped: the kernel is asked to restart`. Everything is written out
   (`sync`), said with how long it took: `written out in N ms`; and every file system mounted
   under the sticks' directory (`/run/stick/`) is unmounted, each one said: `unmounted PATH`,
   or why not.
4. The kernel is asked for the end, said just before: `the kernel is asked for the restart
   now` (or `power_off`). It does not come back; if it does, why is said.

Each wait in steps 3 and 4 is the kernel's and has no bound of its own: a write-out stuck on
a drive, an unmount that flushes to one, a driver's shutdown handler. The watchdog is not
kicked from step 3 on, so one that does not end is ended by the watchdog's reset (the
driver's period, 60 s as the emulator's machine reads it; in the kernel's own shutdown its
driver arms it at its longest). Each step is said so that the line that does not come says
where an end waited (the coordinator, 2026-11-26, after a `reboot` on the unit from which it
never came back).

A restart is the kernel's restart of the machine: the loader starts again and boots whatever
image is selected. A power-off is the kernel's: its link driver sends the power controller
its last frame, and the controller takes the supply while its switch is off; with the switch
on, the supply stays and the kernel restarts the machine (xz-linux 25b8cfe5). So `poweroff`
with the switch on is a restart too, by the kernel's word.

### When ends cross

| During a stop to | Asked | Then |
|---|---|---|
| restart | the power switch off, or SIGUSR2 | the stop ends in a power-off: said `the stop ends in a power-off, not a restart` |
| restart or power-off | SIGTERM again | nothing |
| power-off | SIGTERM | nothing: a power-off is not turned into a restart |
| power-off | the power switch back on | nothing: the stop completes, and the kernel, asked to power off with the switch on, restarts |

A signal is taken by the loop's one wait, from a signal descriptor beside the one for its
children's exits: the supervisor blocks SIGCHLD, SIGTERM, SIGUSR1 and SIGUSR2 before it starts
anything, and every process it starts has none blocked. A signal sent before the loop's wait
is open (in the first second of a boot) is ignored by the kernel, as any signal to PID 1 with
no way to take it is.

### How it is checked

| Kind | Checks |
|---|---|
| Pure (`stop.zig`, `loop.zig`) | each end asked: the stop's three steps and its end; a restart's stop turned into a power-off by the switch or SIGUSR2, and nothing turning a power-off into a restart; the report's lines |
| The emulator, the area `restart` | the restart asked: the supervisor as the machine's first program with a stand-in for the program (`tests/emulator/standin_restart.zig`) that mounts a file system under the sticks' directory, then sends PID 1 SIGTERM. The console says the stop, the stand-in told to stop and ending, the restart asked and the file system unmounted, and the machine starts again with the power switch never moved |
| The emulator, the area `boot` and `restart` | the power switch's stop as before: its lines unchanged |
