# ZLKTR-XZ

> [!WARNING]
> **Here be dragons.** ZLKTR replaces the software on a Pioneer DJ XDJ-XZ. Using it
> means building and flashing your own boot images, kernels and root filesystems, and
> writing to the unit's NAND flash. **You need to know what you are doing: a mistake can
> brick your controller.** Back up the stock flash before you touch it, and keep a way
> to restore it.
>
> This is **very much a work in progress**. Interfaces, formats and procedures change
> without notice, much is unfinished or unproven on hardware, and nothing here is
> supported by or affiliated with Pioneer DJ / AlphaTheta.

ZLKTR-XZ is the software that runs on the XDJ-XZ in place of the stock software: the
supervisor, which is the machine's first program, and the deck program it starts, which
plays the audio, reads the controls, draws the screen, reads the drives and talks to a
desktop over the network. It also builds the root images those programs live in. It is
written in Zig and runs on Linux only.

## Where things are

| Path | Is |
|---|---|
| `src/supervisor/` | the supervisor: brings the machine up, starts and restarts the deck program, feeds the watchdog, stops the machine |
| `src/deck/` | the deck program; `src/deck/root.zig` lists its directories, one line each |
| `src/os/` | the only place system calls are made |
| `src/board/` | the hardware's facts: cores, priorities, links, USB sockets |
| `src/devices/` | the unit's devices as its programs reach them; `src/devices/root.zig` lists its parts |
| `src/measure/`, `src/probes/` | programs run by hand on the unit |
| `tests/` | tests that need a kernel (`system/`), the emulated machine (`machine/`, `emulator/`), or reference encoders' files (`encoded/`); tests that need neither sit beside their code |
| `zbuild/`, `build.zig`, `tools/` | the build and its host tools |
| `image/` | what the root images hold beside the programs |
| `build.zig.zon` | the commits of the shared library and the unit's tools this tree builds with, and their hashes |
| `kernel.lock`, `emulator.lock` | the kernel build this tree is built and tested with, and the emulator's release the checks on GitHub test it on |

## What to read

| For | Read |
|---|---|
| How the pieces fit and how the main mechanisms work | [docs/architecture.md](docs/architecture.md) |
| What each control, light, screen and socket of the unit does | [docs/mapping/](docs/mapping/README.md) |
| What a component does, and what of it is unbuilt, guessed or wrong | its spec under [docs/components/](docs/components/) (the [deck's](docs/components/deck/spec/), the [supervisor's](docs/components/supervisor/spec/README.md), the [recovery image's](docs/components/recovery/spec/README.md), the planned [maintenance program's](docs/components/maintenance/spec/README.md)) |
| Current features, gaps and validation needs | [docs/board.md](docs/board.md) |
| Running something on the unit or the emulator, the flash root, the jog's trace | [docs/unit.md](docs/unit.md) |
| The rules for changing this tree | [AGENTS.md](AGENTS.md) |

## Building and testing

You need Zig 0.17.1.
[ZLKTR-Core](https://github.com/AnimeCatGirlIndustries/ZLKTR-Core) is a Zig package and
its own `build.zig` makes its modules. `build.zig.zon` names the one Core commit this tree
builds with, and its hash; the first build fetches it. To take another Core commit:

```sh
zig fetch --save=zlktr_core git+https://github.com/AnimeCatGirlIndustries/ZLKTR-Core#COMMIT
```

The unit's own tools, which the recovery image carries, are a package of
[ZLKTR-Tools](https://github.com/AnimeCatGirlIndustries/ZLKTR-Tools) taken the
same way, as `zlktr_tools`.

To build against a Core checkout while changing both, pass `--fork=../zlktr-core` to
`zig build`, from this component's root (`--fork=../zlktr-tools` for the tools). Zig
0.17.1 keeps a fork's place as an earlier build spelt it, so a build started in another
directory, or given `--build-file`, would compile whatever lies there: a build of a
program with a forked Core stops and says so; one with forked tools does not. The steps
that make an image for a unit (`root`, `recovery-root`, `system-volume`) refuse a forked
Core or forked tools unless `-Dcore-unpinned` is passed for a trial, whose manifest then
has `pinned` false.

For local iteration start with the affected boundary. `test-jog` runs natively
every pure module between a jog's reply and what its deck plays and shows:
Core's tracker, platter, deck model and control, and this
program's reply, display records, jog view and deck. No container, emulator,
flash image or device is involved. Change tracker and platter behavior in Core.

```sh
zig build test-jog
zig build test-jog -Dtest-filter=CUE
```

For wider checks use a Linux container runtime compatible with Docker.

```sh
zig build fmt        # checks the sources' format; changes nothing
zig build            # compiles every program and every test, for the host and for the deck
zig build test       # the tests that need no machine, in Linux containers, the pure ones for the deck's processor too (needs Docker)
```

The machine's shared build directory is named, never defaulted:
`-Dbuild-dir=PATH`, else `ZLKTR_BUILD_DIR` in the environment, else, in the
umbrella and its worktrees, the umbrella's `git config zlktr.build`. The build
A step that reads a store (the pinned packages, a root's publishing, the
machine tests) is refused when nothing names one, when the name is not an
absolute path and when the directory is not there (the umbrella's
`tools/prepare-machine` makes it on a new host); the format's check, the
compiling and the tests on this machine need none, so a lone clone runs them.
Zig keeps a build's configuration while its options are unchanged, so the
environment and the setting are read, and the directory looked for, when the
configuration is made; give another directory by the option. The machine tests' commands are given
the same directory as `ZLKTR_BUILD_DIR`. Pass absolute paths for shared stores.

The machine tests run on the emulated XDJ-XZ and need more than this repository: the
emulator's release `emulator.lock` names
([ZLKTR-Emulation](https://github.com/AnimeCatGirlIndustries/ZLKTR-Emulation)), unpacked as
`emulator/TAG` in the shared build directory `ZLKTR_BUILD_DIR` names (or `-Dbuild-dir`); and the kernel build `kernel.lock`
names ([ZLKTR-Linux](https://github.com/AnimeCatGirlIndustries/ZLKTR-Linux)), fetched by
that project's command in `xz-linux` beside this one.
`.github/workflows/ci.yml` is the whole of it, step by step. A machine is started at once,
whatever else the host runs; the emulator records each under the name `ZLKTR_HOLDER` gives.

```sh
ZLKTR_HOLDER='<who you are>' zig build test-deck                     # every start
ZLKTR_HOLDER='<who you are>' zig build test-deck -Dtest-area=AREA    # one area
```

The root images are separate steps, since they fetch pinned packages and need Docker:
`zig build root`, `zig build system-volume` and `zig build recovery-root`, each with a
`-publish` twin. [AGENTS.md](AGENTS.md) says which checks a change needs, and
[docs/unit.md](docs/unit.md) how an image reaches a unit.

### Is the controller well?

    xs unit ssh < tools/health

Run it after every load. It reads for 2 s and changes nothing: the kernel's and the programs' faults in
the log, each microcontroller link's counters moving on, both decks' outputs playing on and the counts
of late frames and underruns, as the deck program writes them to `/run/deck.counts`, and the network. A
line an item, then `WELL` (exit 0), `NOT WELL` (1), or `NOT KNOWN` (2) when none is bad but one could
not be read. The log is a ring: after long playing its start is gone, and the answer is `NOT KNOWN`. A
service that failed since the start counts as a fault though the supervisor started it again. On an
emulated machine the program's counts of time may not be zero; that has not been measured.
`tools/test-health` holds what is well, each fault and each thing unread.

## State

The deck loads WAV, AIFF, FLAC and MP3 files from a USB drive or a paired desktop, plays
them on two decks with tempo and the jog wheel, and draws its screen. Much else is not
built or has run only on the emulator; [docs/board.md](docs/board.md) is the list, and
each spec ends with what is open.

## The ZLKTR projects

| Repository | What it is |
|---|---|
| [ZLKTR-XZ](https://github.com/AnimeCatGirlIndustries/ZLKTR-XZ) | The primary ZLKTR runtime on the XDJ-XZ: the deck program, the supervisor (PID 1), and the root images they live in (the utility image, the recovery image with its flash tools, and the system volume for the root on flash) |
| [ZLKTR-Core](https://github.com/AnimeCatGirlIndustries/ZLKTR-Core) | The core library shared across targets: the data model and its codecs, real-time primitives, 9P with pairing and encryption, mDNS discovery, settings, the library's database |
| [ZLKTR-Linux](https://github.com/AnimeCatGirlIndustries/ZLKTR-Linux) | The Linux kernel for the XDJ-XZ, with its drivers: the microcontroller links, the audio card, the display |
| [ZLKTR-UBoot](https://github.com/AnimeCatGirlIndustries/ZLKTR-UBoot) | The U-Boot loader and boot tooling for the XDJ-XZ: network boot by TFTP and the NAND slots |
| [ZLKTR-Emulation](https://github.com/AnimeCatGirlIndustries/ZLKTR-Emulation) | QEMU, its extensions and tooling for emulating the XDJ-XZ, used to test without the hardware |
| [ZLKTR-Services](https://github.com/AnimeCatGirlIndustries/ZLKTR-Services) | Development tools for the project's resources: image packaging, the TFTP server, the unit's commands, NAND writers |
