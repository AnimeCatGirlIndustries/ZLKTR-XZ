# recovery

The recovery root image and its two tools. Every write to the unit's flash is made from a
unit booted into recovery: the kernel's `recovery` variant with this image as its root in
RAM. The controller's software (another project) logs in over SSH and runs the writers
there. This spec is what the image holds and what the two tools of ours do; what is written
to the flash, in which order, and whether it then reads back as it should, is the
controller's.

The tools allocate nothing, call the kernel through `src/os/` and no C library, and are
Linux only.

## Where it is

| File | Holds |
|---|---|
| `src/recovery/block.zig` | what `mtd-block-write` decides: its arguments, the device and place accepted, a raw block's length and pages. Pure |
| `src/recovery/mtd_block_write.zig` | the program: the file read, the device asked, the block erased and its pages programmed |
| `src/recovery/restart.zig` | what `recovery-reboot` decides: its word, and whether the machine may be restarted so. Pure |
| `src/recovery/recovery_reboot.zig` | the program: the kernel's files read, the restart asked |
| `src/os/mtd.zig` | the kernel's MTD calls and structures: a device's geometry, a block's bad mark, an erase, a page programmed raw |
| `src/os/power.zig` | `restartNamed`: `reboot(2)` with a word |
| `zbuild/recovery.zig` | the image's one description: its packages by version and SHA-256, what is kept of them, BusyBox's tools that have a name, ours, and the tools its manifest names |
| `zbuild/root.zig`, `tools/root_image.zig` | how a description is made into an image, checked, given its manifest and published: shared with the utility root |

## The image

`zig build recovery-root` makes `zig-out/root/recovery/initramfs.cpio.gz` and its
`manifest.json`; `zig build recovery-root-publish` copies both to the root store under the
image's SHA-256, as the utility root's steps do. Neither is part of `zig build` or
`zig build test`: they need Docker, the network and the SSH keys' file, the same file the
utility root takes (`.env/authorized_keys` in the main checkout, or `-Droot-keys=PATH`).

It is for the kernel's `recovery` variant, whose command line has the word `recovery`: the
supervisor then runs its recovery plan ([supervisor](../../supervisor/spec/README.md), "The
plan"): the network, SSH by key, a shell on the serial console, the watchdog; no deck
program, and nothing of the flash mounted. That kernel has UBI and attaches nothing by
itself (its command line names no partition for it), so the flash is free for a writer.

| In the image | From | Why |
|---|---|---|
| `/sbin/supervisor`, `/init` linked to it, `/usr/share/deck/udhcpc.script`, `zcip.script` | this build | the first program and the network's scripts, as in every root |
| `/sbin/mtd-block-write` | this build (`src/recovery/`) | one raw erase block written: the loader's copies, whose layout the kernel's error correction cannot make |
| `/sbin/recovery-reboot` | this build (`src/recovery/`) | the restart into the loader's second copy |
| `/bin/busybox` and a link for each tool named in `zbuild/recovery.zig` | `busybox` | the shell; what the supervisor's plan starts (`udhcpc`, `zcip`, `getty`, `sh`) and its scripts run (`ip`); the ends of a run (`reboot`, `poweroff`); what the controller calls (`sh`, `awk`, `cat`, `chmod`, `df`, `echo`, `head`, `kill`, `ls`, `mkdir`, `mv`, `nohup`, `pidof`, `printf`, `readlink`, `rm`, `sleep`, `test`, `true`, `umount`, `uname`, `sha256sum`, `dd`, `sync`, `reboot`); and for a person at the shell `dmesg`, `ps`, `mount`, `cp`, `ln`, `tail`, `top`, `free`, `find`, `hexdump`, `ping`, `touch` |
| `busybox nanddump` | `busybox`, with no link | a block read raw with its spare bytes (`-n -o`), as the controller reads one back. BusyBox's `-o` puts the spare bytes in and mtd-utils' leaves them out, so each is called its own way |
| `/usr/sbin/dropbear` | `dropbear` | SSH |
| `/usr/sbin/kexec` | `kexec-tools` | the next kernel started from this one |
| `/usr/sbin/ubiformat` | `mtd-utils-ubi` | a partition erased and laid out for UBI, each block's erase count kept. It writes the partition itself |
| `/usr/sbin/ubiattach`, `ubidetach`, `ubimkvol`, `ubirmvol`, `ubiupdatevol`, `ubinfo` | `mtd-utils-ubi` | a laid-out partition attached, its volumes made, removed and written, through the kernel's UBI |
| `/usr/sbin/mtdinfo` | `mtd-utils-ubi` | the flash's partitions and their geometry |
| `/usr/sbin/flash_erase` | `mtd-utils-flash` | a partition's blocks erased |
| `/usr/sbin/nandwrite`, `/usr/sbin/nanddump` | `mtd-utils-nand` | a partition written and read through the kernel's error correction |
| the C library, and the libraries `dropbear` and `kexec` load | `musl`, `zlib`, `xz-libs`, `utmps-libs`, `skalibs-libs` | every packaged program is linked to them; mtd-utils' programs to the C library alone |
| `/etc/passwd`, `group`, `shadow`, `/root/.ssh/authorized_keys` | the description; the keys' file | one account, root, with no password that can be given; logins by key |

Four more packages are pinned and nothing of them is kept (`libcrypto3`, `libuuid`, `lzo`,
`zstd-libs`): `mtd-utils-ubi` does not unpack without them, and only its `mkfs.ubifs`, which
is not kept, loads them.

Not in it: the deck program, a probe, a tracer. The old project's recovery root also had
`strace`, a link for every tool BusyBox has, a host name file and mount points of its own
layout; nothing the controller calls is among them.

The manifest has what the utility root's has (`image`, `sha256`, `bytes`, `commit`,
`uncommitted_changes`, `authorized_keys`, `userland`, `ours`), with `kind` `recovery`, and:

| Key | Holds |
|---|---|
| `kernel_variant` | `recovery` |
| `tools` | every tool: `command` (how it is called: its name, or `busybox nanddump`), `path` (its file in the image), and for a packaged one its `package` and that package's `version`; for the two of ours, `sha256` and `bytes` of the file as the build put it in |

## mtd-block-write

```
mtd-block-write DEVICE OFFSET FILE
mtd-block-write --version
```

It writes one raw erase block of a NAND partition and nothing else. DEVICE is the
partition's MTD character device. OFFSET is where the block starts, in bytes from the
partition's start: decimal, or with `0x`, `0o` or `0b` before it. FILE holds the block as it
is to lie on the chip: every page in order, its data then its spare bytes, the error
correction and the spare bytes made by the caller.

In this order, the first thing that fails ending it there:

| | Step | Fails with |
|---|---|---|
| 1 | The arguments are read | `Arguments`, `InvalidCharacter`, `Overflow` |
| 2 | FILE is read whole. It must be shorter than 256 KiB | `InputOpen`, `InputRead`, `InputTooLarge` |
| 3 | DEVICE is opened for reading and writing | `DeviceOpen` |
| 4 | The device is asked its geometry | `MtdIoctl` |
| 5 | The device must be NAND (SLC or MLC) and writable; its erase block, page and spare sizes none of them 0; its erase block whole pages; OFFSET a multiple of the erase block; the block whole inside the device | `InvalidGeometry` |
| 6 | FILE must be exactly the block's pages, each with its spare bytes: on the unit's chip 64 pages of 2,048 and 64, 135,168 bytes | `InvalidLength` |
| 7 | The block must not be marked bad | `MtdIoctl` when the kernel does not say; `BadBlock` |
| 8 | The block is erased | `MtdIoctl` |
| 9 | Each page in order is programmed raw, data and spare bytes as given. A page that is all `0xff` is left as the erase made it | `MtdIoctl` |

Nothing is erased before step 8. A failure at step 8 or 9 leaves the block as far as it
got: no block is marked bad, nothing is written elsewhere in its place, nothing is tried
again, and nothing is erased a second time.

| | |
|---|---|
| Written, the block as FILE has it | nothing said; status 0 |
| Not written, or not all of it | the one word above and a line end, on standard error; status 1 |
| `--version`, alone | `mtd-block-write v1` and a line end, on standard output; status 0 |

The form, the words and the two statuses are the old project's tool's (`xzii`,
`recovery/mtd.zig`), kept: the controller calls it as
`/sbin/mtd-block-write /dev/mtdN OFFSET FILE` and refuses a writer whose `--version` says
anything else. Two differences, both still status 1: `--version` with a word after it is
`Arguments` (the old tool then took `--version` for a device's name); and the old tool's
word `NotLinux` is retired, never said, since no build of this one is for another system.

## recovery-reboot

```
recovery-reboot normal
recovery-reboot secondary
```

It asks the kernel to restart the machine with that word (`reboot(2)`, `RESTART2`). The
kernel's reboot-mode driver writes the word's value where the boot ROM reads it, when the
kernel's tree gives the word one: the tree names `secondary` alone, which has the ROM start
the second of the loader's two copies. `normal` has no value, and nothing is written for
it.

The restart is the kernel's, at once: what was written is put on its devices (`sync`), and
nothing is stopped first, the supervisor's stop not run. So it restarts only when all of
these hold:

- the kernel's command line (`/proc/cmdline`) has the whole word `recovery`
- for `secondary`: the driver's list of words
  (`/sys/class/reboot-mode/syscon-reboot-mode/reboot_modes`) has the whole word `secondary`
- every file system in `/proc/mounts` is of a kind that holds nothing on a device:
  `rootfs`, `ramfs`, `tmpfs`, `devtmpfs`, `proc`, `sysfs`, `devpts`, `cgroup2`, `pstore` (its records in RAM the kernel reserves), `debugfs`,
  `tracefs`, `configfs`

Each of the three files must be shorter than 8 KiB, or it is not judged.

| | |
|---|---|
| The machine restarts | it does not come back, and says nothing |
| The argument is not one of the two words, alone | nothing said; status 2 |
| One of the conditions does not hold, a file could not be read whole, or the kernel refused the restart | nothing said; status 1 |

The form and the statuses are the old project's tool's (`xzii`, `recovery/reboot.zig`),
kept: the controller runs `/sbin/recovery-reboot secondary` from a script it stages.

## Tests

| Kind | Where | Checks |
|---|---|---|
| Pure | `src/recovery/block.zig` | the two forms of the arguments and what is neither; a writable NAND's block accepted at an erase block's start, with its pages and raw length; the unit's geometry giving 135,168 bytes; each refusal of a place, a device and a length, the geometry judged before the length; a page as its data and spare bytes at its place, and a page that is all `0xff` not programmed |
| Pure | `src/recovery/restart.zig` | the two words and what is neither; RAM-only mounts told from a volume of the flash, a stick and a line that is no mount; each condition of a restart |
| Pure | `src/os/cmdline.zig` | a word counted only whole, on the command line and in `reboot_modes` alike |
| Pure | `src/os/mtd.zig` | the three structures' sizes and offsets, and the four request numbers, as the kernel has them |
| System | `tests/system/os/mtd_test.zig` | a descriptor that is no MTD device answers none of the four calls |
| The build's own (run by `zig build test`) | `tools/root_image.zig`, `tools/emu_test.zig` | what an image was made of read from the manifest step's arguments, and what is not whole refused; a start's variant, and a restart on its way, read from the runner's arguments |
| The emulator, `recovery` (binary) | `zbuild/tests.zig` | the pure tests above, built for the deck |
| The emulator, `recovery` (start) | `zbuild/emulator.zig` | the image on the `recovery` variant of the kernel in `kernel.lock`. The supervisor from `/init` on a command line with `recovery`; `udhcpc`, `zcip`, `dropbear` and the console's shell running, no deck program run or there; the watchdog open; an address by DHCP; exactly the plan's mounts and nothing of the flash; a UBI control device and nothing attached; the `ubi` partition formatted, attached, its three volumes made at the layout's sizes (`zbuild/flash.zig`), the first written by a volume update and read back, and detached; `/tmp` with room; `/sys/firmware/fdt`; `reboot_modes` holding `secondary`; the flash's seven partitions by name through `mtdinfo`, and `ubi` from 25 MiB for 230 MiB; each partition's ten sysfs attributes the controller reads, and the chip's geometry with no bad block; root's path; every BusyBox tool of the description linked and BusyBox's; every mtd-utils program at its path saying its name and version 2.2.1; `busybox nanddump` being BusyBox's while `nanddump` is mtd-utils'; `kexec`; `mtd-block-write --version` and its refusal of no arguments; `recovery-reboot`'s status 2 for what is not its form. Then the write: one raw erase block made on the machine (one page left erased), written by `mtd-block-write` to the second block of `bb1`, read back by `busybox nanddump -n -o --bb=padbad` with the same SHA-256, the blocks on either side unchanged. Then the refusals: a file one byte short (`InvalidLength`), an offset one page into a block and the block past the partition's end (`InvalidGeometry`), each status 1, the written block unchanged after them. Last, `recovery-reboot secondary`: the kernel says it restarts with that word, the machine starts again, the supervisor's loop opens; then the switch goes off and the supervisor asks for the power-off |

The start's chip is the emulator's blank one in memory. `bb1` is the partition written
because nothing of ours or of the loader's reads it.

## Open

| | |
|---|---|
| Not on the unit | The image has not been booted on the unit, and the controller's own writers have not run against it anywhere: the start runs the commands the controller's code shows, not the controller |
| mtd-utils' raw tools | `flash_erase`, `nandwrite` and `nanddump` were each run once by hand on the emulator's blank chip and did their work; no start runs them beyond their `--version`. The UBI tools are run by the start, on a blank chip only: not over a partition already laid out, and not over the stock software's contents |
| A failed erase or program | No test here makes the kernel refuse an erase or a page: that the write stops there, with nothing tried again, is read from the program (`mtd_block_write.zig`, `run`). The boot loader's project runs it: its recovery suite's power-cut and write-failure cases for both loader copies and both kernel slots go through this `mtd-block-write` on the emulator (`../xz-uboot`) |
| A bad block | `BadBlock` is not reached by any test: the emulator's chip has none |
| `recovery-reboot`'s refusals | Outside recovery, with something of a device mounted, or with no `secondary` in the kernel's list: checked by the pure tests alone |
| What `secondary` starts | This project's emulator start runs no boot ROM, so which loader copy a `secondary` restart starts is not shown here. The boot loader's project shows it: its loader-install cases run this `recovery-reboot secondary` from the boot ROM's captured reset, and the ROM starts the second copy. Not shown on the unit |
| `normal` clears nothing | `normal` writes nothing, so a selector left by an earlier `secondary` restart is as it was; what clears it is the boot ROM's or the loader's, and is not known here |
| `reboot_modes` ends in a NUL | The kernel's file holds `secondary`, a line end and a byte 0. Both the tool and the controller split it at white space and are not troubled; it is the kernel's to look at |
| The manifest's two hashes | `sha256` of `/sbin/mtd-block-write` and `/sbin/recovery-reboot` is of the files the build gave the container, which installs them unchanged; the build does not unpack the image to hold it to them. Checked once by hand |
| Not the same bytes at every making | As the utility root: the archiver writes each entry's inode and device numbers, which are the container's ([board](../../../board.md), "Process and build") |
| The size limit is the utility root's | 32 MiB; the image is under 2 MiB. The slot a recovery image lies in on the unit holds 10 MiB, kernel and tree with it; no limit of this build is derived from that |
| The serial console's shell | Whoever holds the serial cable has a root shell with no password, as in the utility root |
