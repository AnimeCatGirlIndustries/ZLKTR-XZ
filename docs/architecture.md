# Architecture

Two programs run on the unit: the supervisor, which is the machine's first program, and the
deck program it starts. Each component's detail is its spec under
`docs/components/<component>/spec/`.

## The programs

| Program | Source | Is |
|---|---|---|
| supervisor | `src/supervisor/` | PID 1. Mounts, sets up the machine, starts and restarts the services and the deck program, feeds the watchdog, stops the machine. Allocates nothing. Uses `src/os` and `src/board` only |
| deck | `src/deck/` | one process: the audio engine, the control surface, the screen, the drives and the network. Takes no arguments |
| measure | `src/measure/` | a timing tool run by hand on the unit, made of the deck's library; in no image |
| links-chart | `src/probes/links-chart/` | logs what each control link says, run by hand on the unit; in no image |
| mtd-block-write, recovery-reboot | `src/recovery/` | the recovery image's own two tools, run over SSH by the controller's software on a unit booted into recovery: one raw erase block of the flash written, and the restart into the loader's second copy. In the recovery root image alone ([recovery](components/recovery/spec/README.md)) |

`src/os/` is the only place a system call is made. `src/board/` holds the hardware's facts.
`src/draw/` is the drawing library, with no I/O. `../zlktr-core` is the library shared with
the desktop: real-time rings and published values, units, the 9P and mDNS codecs, pairing,
the settings table.

## The supervisor

1. **Start.** It reads the kernel's command line for a plan (`dev` is the utility plan, the
   one the utility image and every test but one boots; `recovery` is the recovery plan,
   which the recovery image boots: no deck program, no audio policy, nothing of the flash
   mounted), then in order: mounts; the watchdog; the sysctls;
   cgroups `rt` (cores 2 and 3), `io` and `system` (cores 0 and 1); the audio interrupt's
   thread to FIFO 85 on core 3; the unit's identity to `/run/deck.identity`; the network
   interfaces; the control links' nodes; then its services (DHCP, link-local addressing,
   SSH, a console) and the deck program.
2. **Each turn.** It reaps children, reads the deck's heartbeat file, feeds the watchdog
   unless a running deck's beat is older than 10 s, starts what is due, and sleeps at most
   2 s.
3. **A child that ends.** Status 0 restarts in 500 ms; failures back off.
4. **Stop.** The power switch or SIGUSR2 is a power-off, SIGTERM a restart: TERM to every
   child, the deck waited for 12 s then killed, sync, the sticks unmounted, `reboot(2)`.

## The deck program

`src/deck/app/lifecycle.zig` is its whole life. It locks its memory, maps the arena, starts
its threads in order (disk, net, the two decks, controls, draw), and then every second:
ends the program if a thread has ended, touches `/run/deck.heartbeat` when both decks'
reports have moved, gathers the INFO tab's status, and drains the decks' traces.

| Thread | Body | Core, class | Owns |
|---|---|---|---|
| `deck-1`, `deck-2` | `threads/deck.zig` | 3, FIFO 80 | a deck's state, its sound device, its jog link (read). Makes a block every 128 frames |
| `deck-controls` | `threads/Controls.zig` | 2, default | the power, panel and mixer links, the touch screen, the jogs' displays (written), the controls' state |
| `deck-draw` | `threads/Draw.zig` | 2, default | the panel: a frame at each refresh |
| `deck-disk` | `threads/Disk.zig` | 2, default | the drives, the loader, the settings file, the 9P client. Its helper `deck-mount` does the calls that block |
| `deck-net` | `threads/Net.zig` | 2, default | the 9P server, discovery, pairing. Started only when the unit has an identity |
| main | `app/lifecycle.zig` | 2 or 3, default | the beat |

No thread takes a lock. A thread publishes what it knows as a value others read in one
attempt (`rt.Published`), sends an event that happened once through a ring (`rt.Ring`), and
wakes another thread through an eventfd.

| From | To | What | How |
|---|---|---|---|
| a jog's link | its deck | every reply, with the kernel's time | the deck's own read, each turn |
| controls | a deck | SHIFT, the brake, start and lift times, the tempo slider | a published surface, read once a turn |
| controls | a deck | load, unload, TEMPO RESET | the deck's ring |
| a deck | everyone | its report: transport, tempo, playhead, platter, device clock | published once a turn |
| a deck | main | its counts, platter episodes and trace | published; rings |
| controls | disk | load and browse requests | a ring and a wake |
| disk | everyone | each lane's state, its overview and detail, artwork, the browser's page, the settings read | published |
| controls | net | pair, cancel | a ring and a wake |
| net | disk, screen | the peers found, the pairing shown | published |
| controls | screen | the settings, the overlay, the menu, the browser's highlight | published |

### Sound

A load turns a file into 44,100 Hz 24-bit pages in the arena (`disk/Loader.zig`,
`disk/convert.zig`, `arena/`). Each turn the deck's thread reads its jog, applies what it
learnt (`engine/deck.zig` `next`), and makes a block (`render`): the platter's state machine
(`engine/platter.zig`) says what is heard, the block reads the arena through the
windowed-sinc resampler at the deck's step (`engine/block.zig`, `zlktr_core.sinc`), and the thread
writes it to its device (`audio/`).

### The jog

The jog's reply carries the platter's absolute count and the time its last two counts took.
The tracker (`jog/tracker.zig`) keeps the platter's place and speed from every reply and
answers for any time. The platter's state machine turns that and the touch into one of five
states (free, nudge, held, spin, scrub) and gates every control of the deck.

### The screen

The scene (`scene/`) builds a list of draw commands from what the threads publish; the
painter (`display/xdj_xz/`) turns the list into the GPU's command stream; the draw thread
shows a frame at each refresh.

## The build

`build.zig` holds the targets and steps; `zbuild/` says how each program and test is put
together. The host target is Linux with musl; the deck's is ARM Cortex-A9, 32-bit.

| Step | Does |
|---|---|
| `zig build` | compiles every program and every test for both targets, installs the deck's programs |
| `zig build test` | pure and system tests in a Linux container; the build host's tool tests; the decoders against reference encoders' files |
| `zig build test-deck` | machine tests on the emulator: six starts ([unit.md](unit.md)) |
| `zig build root`, `root-publish` | the utility root image, and its copy to the root store |
| `zig build recovery-root`, `recovery-root-publish` | the recovery root image, for the kernel's `recovery` variant, and its copy to the root store: the supervisor, SSH, the flash tools pinned as packages and the two of `src/recovery/`, with no deck program ([recovery](components/recovery/spec/README.md)). Both root images are one description each (`zbuild/root.zig`, `zbuild/recovery.zig`), made into an image the same way |
| `zig build system-volume`, `system-volume-publish` | the system volume, the read-only root a release kernel mounts from the unit's flash: a UBIFS image made from the utility root image for the flash layout in `zbuild/flash.zig`, and its copy to the root store ([supervisor](components/supervisor/spec/README.md), "The root on the unit's flash") |
| `zig build stick` | a stick's image for the drive tests |
| `zig build measure`, `probes` | the hand-run programs, for the deck |

`kernel.lock` names the kernel the emulator and the images use. It moves only to a key the
kernel's session has handed over for zlktr-xz. The hand-over comes to the session that holds
the Integration line, which moves the lock after the whole `test-deck`.
