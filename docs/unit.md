# The unit and the emulator

How a session runs something on the real XDJ-XZ or on the emulated machine. Both are leases
of `xzii-services`; the tool is `xs`, called directly:

```sh
export ZLKTR_HOLDER='<your session>'
xs() { ../xzii-services/.venv/bin/xs "$@"; }   # from this project's root in the umbrella
xs lease status
```

A session drives the unit itself: it builds, loads, restarts and reads without asking.

## The emulator

`zig build test-deck` starts the kernel named by `kernel.lock` on the emulator's 32-bit machine,
the build of the emulator `emulator.lock` names (out of `$ZLKTR_BUILD_DIR/emulator/TAG`,
where the emulator's project keeps each tagged build),
taking one of the `emulator` lease's two places for the run. The whole set is six starts:
every test binary; the boot (the supervisor as the first program, with the deck program, to
its switch-off); the restart by the switch; the restart by SIGTERM; the root image; and the
recovery root image, on the kernel's `recovery` variant, the others being on its `utility`
variant. The recovery's start asks the machine over SSH for what the controller's software
relies on in recovery, writes one erase block of the emulator's blank chip with
`mtd-block-write` and reads it back, has `recovery-reboot` restart the machine, and turns
it off at its switch once it is back ([recovery](components/recovery/spec/README.md),
"Tests").

| Option | Does |
|---|---|
| `-Dtest-area=AREA` (repeatable) | only that area's binaries and starts: `os`, `board`, `deck`, `supervisor`, `links`, `far`, `drive`, `display`, `recovery`, `boot`, `restart`, `root` |
| `-Dtest-filter=TEXT` | only the cases whose names hold TEXT |
| `-Demulator-wait=SECONDS` | how long to queue for a lease place (120 by default; then status 75) |
| `-Dlink-hold-us=MICROSECONDS` | how long the emulator holds the mixer's and the jogs' ready lines after each frame: 20,000 by default, which `origin`'s 4-core runners need; `0` runs those links at the unit's rate, which an 8-core machine carries |
| `-Dzlktr-emu=PATH` | a checkout of the emulator to start in place of the build `emulator.lock` names: for a build its project has not tagged |

A failure names its kind. A finding (a status, a signal, a timeout, a line never said, a
panic) is ours and is not retried. A machine that was not there to test (the emulator did
not start, a far end could not be reached) is started once more and logged in
`<projects>/.run/zlktr-xz/fell-over.log`; twice running is status 69. A budget met while the
host's load (`uptime`) is above 12 says nothing; run it again when the host is quiet.

What the emulator is not: the links' microcontrollers are a test's own frames at a socket,
the GPU executes 2D only, audio has no clock master, and timing means nothing. See
`../xz-emu/docs/spec/parity.md`.

## The unit

| To | Do |
|---|---|
| Hold it | `xs lease hold unit --for 'WHAT' --minutes N`, and `xs lease release unit` after |
| Copy a file | `xs unit ssh -- 'cat > /tmp/x && chmod 755 /tmp/x' < file`, then check `xs unit ssh -- sha256sum /tmp/x` |
| Run it | `xs unit ssh -- '/tmp/x ...'` |
| Restart | `xs unit ssh -- reboot`: the supervisor's orderly stop, then the loader boots the selected image by TFTP, about 25 s |
| Power off | `xs unit ssh -- poweroff` |

### A new image

An image whose kernel command line holds `ubi.mtd=` attaches the NAND's `ubi` partition at
boot. With kernel `510055db` the utility image never attaches and the release image does;
from kernel `66e1116b` the utility image attaches too.

On a unit that has not been laid out the attach is refused and nothing is written: the
stock software keeps two UBI images in that region, and UBI refuses a partition whose
images disagree. That was measured on the emulator over a copy of the unit's flash
(`../xz-vault/unit/xz-1/flash/20261115-full-nand-backup`), and the chip was byte-identical
afterwards; the unit's flash as it is now has not been measured. A utility image then goes
on with no volumes; a release image has no root and restarts for ever. An attach
formats a partition only when it is blank or already laid out. Check the line (`bootargs` in the package's `manifest.json`, or `xs image inspect DIR/boot.itb`)
before `xs select` or `xs load`, and
make the first boot of an attaching image on a unit with the owner's knowledge.

The layout writes the NAND, replacing the stock software's region, and is made on the
owner's word alone, with the unit's flash kept whole in the vault (`../xz-vault/unit/`).
The volume a release root goes in is this project's to make (`zig build system-volume`,
and `system-volume-publish` to the root store; the same keys' file); nothing here writes it
to a unit.

The root of the recovery image, which every write to the unit's flash is made from, is this
project's to make as well: `zig build recovery-root`, and `recovery-root-publish` to the
root store (the same keys' file; `kind` `recovery` in its manifest, which names every tool
in it by path). It is for the `recovery` variant of the kernel in `kernel.lock`. What it
holds and what its two tools do is its spec
([recovery](components/recovery/spec/README.md)); packaging it with that kernel and putting
it on a unit is the controller's.

1. `zig build root-publish` puts the root image in the root store under its SHA-256. SSH
   keys come from `.env/authorized_keys` in the main checkout (never tracked or printed).
2. Copy the newest package spec whose kernel matches `kernel.lock`
   (`.tmp/pkg-<commit>/hardware.toml` in the umbrella's checkout of this project) and put in the new
   root's SHA-256 and path.
3. `xs package SPEC --loader $ZLKTR_BUILD_DIR/loader/1471a695 --out DIR`. A package is made
   for a loader build's memory map and FIT configuration. The unit's installed loader
   (`386283b6`, on both copies) shares them with `1471a695` and `1471a695-ab`, which are not
   installed and differ from each other only in boot order (TFTP, NAND B, NAND A; and TFTP,
   NAND A, NAND B), so `1471a695` serves all three. Then
   `xs image add NAME DIR/boot.itb --origin ...` and `xs select NAME`.
4. Restart. Keep the last image proven on the unit selected as the way back, and
   `xs image remove` what is superseded.

To load an image without selecting it: `echo 0 >` each `/sys/bus/usb/devices/1-1.*/authorized`
on the unit for a stick still plugged (`xs load` refuses while a block device exists), then
`xs load NAME`. On an image whose supervisor has the kexec restart (zlktr-xz `22ee467` and
after) it loads the kernel and asks PID 1 for a restart: the supervisor's stop ends the
program and the services and lets the sticks and the volumes go, then starts the loaded
kernel. On an older image that restart goes through the loader instead, and the load times
out and says so: select the new image and restart. `xs load` takes a name, a boot file or a
package's directory; it does not package.

A restart sometimes boots recovery from NAND B instead (`zlktr.source=nand-b` in
`/proc/cmdline`; `xzii.source=` from a loader before its build 36ecbea7): the boot loader asks for this machine's address once and can miss.
Restart again or `xs load` the image.

At each boot read `realigned` in each link's `/sys/class/misc/mcu-<label>/stats` (`power`,
`mixer`, `jog-l`, `jog-r`; with `transfers`, `bad check`, `errors`, `dropped`, `stalled`) and
note it with how the unit got there; the kernel's session keeps the list. The mixer's and the
jogs' frame counter, as last sent, is `.../counter`. Every kernel variant has them; debugfs
holds no link counters.

### The flash root

The release root lives on the NAND's `ubi` partition, laid out as three volumes (`system`,
`config`, `data`; the sizes are `zbuild/flash.zig`'s). Putting it there replaces the stock
software's region of the flash. **`xs flashroot install` and `xs flashroot restore` write
the unit's NAND and take no confirmation of their own: neither is run against the unit
without the owner's word for that run.** `plan` only reads.

They run with the unit in the recovery image: the recovery variant of the kernel in
`kernel.lock` with the recovery root (`zig build recovery-root-publish`), which has UBI and
attaches nothing by itself.

```sh
zig build system-volume-publish -Droot-keys=...        # the volume, into the root store
xs flashroot plan    $ZLKTR_BUILD_DIR/root/KEY     # the partition against the layout, its bad blocks, the tools, the image
xs flashroot install $ZLKTR_BUILD_DIR/root/KEY     # saves the partition, formats it, makes the volumes, writes system, reads it back
xs flashroot restore store/flashroot/STAMP             # the way back: the partition erased and a save an install recorded written back
```

The layout comes from the volume's own manifest and the tools from the recovery image.
On the emulator, over a copy of the stock software's flash, the install, a second install
over the laid-out partition and the restore have each passed; none has run on the unit.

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
readings ("The readings"): its numbers and results, the build, the date and who took it.
`capture.py` runs the controller's `xs` from the PATH, or the one `XS` names.

`tools/jog-replay/run.sh` replays a trace through the program's own tracker, platter and
deck code on this machine, so a change can be tried against the same hand: it follows the
trace until a block with the platter free, then compares every block and says the first that
differs, and summarizes its own trace as `trace_summary.py` does. A trace does not hold a
track's marks, so a command that reads them (a pad, a loop of beats, a stored loop, a jump
of beats; LOOP IN, LOOP OUT and RELOOP with QUANTIZE on) is not replayed: the replay follows
the trace again from it, to the next block both make with the platter free. The replay is the build's,
`zig build jog-replay -- TRACE [THRESHOLD=VALUE ...]`, made with core at `core.lock` and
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

### The desktop

The peer is the desktop's application from `../zlktr-desktop`, started by the owner on his
machine, listening on the network. No tunnel to it is ever made: ask him to start it. A
reading taken against it says whether the path was Wi-Fi or wired.

Built there with `zig build`, on macOS it is a window, `zig-out/ZLKTR.app`: the folder to
share, the interface to announce on, and the deck to pair with by the six digits the deck
shows. With `zig build -Dshell=headless` it has no window and is driven by lines of text: it
is started as `ZLKTR_DATA=DIRECTORY zig-out/bin/zlktr` and given, on its input:

```
share FOLDER
announce INTERFACE
pair ADDRESS:564 CODE
```

`FOLDER` holds the audio it serves, `INTERFACE` is the network interface it announces itself
on, and `pair` takes the deck's address and the deck's six digits. What it does comes back as
lines on its output. Either way it keeps its identity between runs, so a deck paired with it
resumes; and it will not listen on its port (5640) while another server holds it, so an older
desktop server left running is stopped first. Its commands are the desktop's
`docs/spec/app.md`.
