# The unit and the emulator

How a session runs something on the real XDJ-XZ or on the emulated machine. Both are leases
of `xzii-services`; the tool is `xs`, called directly:

```sh
export XZII_HOLDER='<your session>'
xs() { /Volumes/PMD/Projects/xzii-services/.venv/bin/xs "$@"; }
xs lease status
```

A session drives the unit itself: it builds, loads, restarts and reads without asking.

## The emulator

`zig build test-deck` starts the kernel named by `kernel.lock` on xz-emu's 32-bit machine,
taking one of the `emulator` lease's two places for the run. The whole set is five starts:
every test binary; the boot (the supervisor as the first program, with the deck program, to
its switch-off); the restart by the switch; the restart by SIGTERM; and the root image.

| Option | Does |
|---|---|
| `-Dtest-area=AREA` (repeatable) | only that area's binaries and starts: `os`, `board`, `deck`, `supervisor`, `links`, `far`, `drive`, `display`, `boot`, `restart`, `root` |
| `-Dtest-filter=TEXT` | only the cases whose names hold TEXT |
| `-Demulator-wait=SECONDS` | how long to queue for a lease place (120 by default; then status 75) |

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

1. `zig build root-publish` puts the root image in the root store under its SHA-256. SSH
   keys come from `.env/authorized_keys` in the main checkout (never tracked or printed).
2. Copy the newest package spec whose kernel matches `kernel.lock`
   (`/Volumes/PMD/Projects/zlktr-xz/.tmp/pkg-<commit>/hardware.toml`) and put in the new
   root's SHA-256 and path.
3. `xs package SPEC --out DIR`, `xs image add NAME DIR/boot.itb --origin ...`, `xs select NAME`.
4. Restart. Keep the last image proven on the unit selected as the way back, and
   `xs image remove` what is superseded.

To load an image without selecting it: `touch /run/deck.hold; kill -TERM $(pidof deck)` on
the unit, `echo 0 >` each `/sys/bus/usb/devices/1-1.*/authorized` for a stick still plugged
(`xs load` refuses while a block device exists), then `xs load NAME --stop-deck`.

A restart sometimes boots recovery from NAND B instead (`xzii.source=nand-b` in
`/proc/cmdline`): the boot loader asks for this machine's address once and can miss.
Restart again or `xs load` the image.

At each boot read `realigned` in `/sys/kernel/debug/mculink/{power,panel}` and note it with
how the unit got there; the kernel's session keeps the list.

### The jog's trace

The deck program records every jog reply and every block:

```sh
xs unit ssh -- touch /run/deck-trace.ask      # then wait for the file to vanish
xs unit ssh -- cat /run/deck-1.trace > deck-1.trace
xs unit ssh -- cat /run/deck-2.trace > deck-2.trace
```

A trace, or the 2026-11-23 sitting's log of real replies
(`../xz-vault/sittings/20261123-first-trip-zlktr/links-chart-20261123-2120.log`), is replayed
through the program's own tracker, platter and deck code on this machine. That replay is how
a claim about the jog is checked; the emulator's far cases are not.

### The desktop

The peer is `zlktr serve` from `../zlktr-desktop`, started by the owner on his machine,
listening on the network. No tunnel to it is ever made: ask him to start it. A reading taken
against it says whether the path was Wi-Fi or wired.
