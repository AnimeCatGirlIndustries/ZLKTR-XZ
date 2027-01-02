# recovery

The recovery root image. Every write to the unit's flash is made from a
unit booted into recovery: the kernel's `recovery` variant with this image as its root in
RAM. The controller's software (another project) logs in over SSH and runs the writers
there. This spec is what the image holds; what is written
to the flash, in which order, and whether it then reads back as it should, is the
controller's.

Five of its programs are the unit's own tools, from
[ZLKTR-Tools](https://github.com/AnimeCatGirlIndustries/ZLKTR-Tools) at the commit `build.zig.zon` names:
[mtd-block-write](../../../../../zlktr-tools/docs/contracts/mtd-block-write.md),
[recovery-reboot](../../../../../zlktr-tools/docs/contracts/recovery-reboot.md),
[zlktr-state](../../../../../zlktr-tools/docs/contracts/zlktr-state.md),
[zlktr-backup](../../../../../zlktr-tools/docs/contracts/zlktr-backup.md) and
[zlktr-load](../../../../../zlktr-tools/docs/contracts/zlktr-load.md).
Their forms, words, statuses and own tests are there. Those
that change something hold the tools' lock, `/run/zlktr-tools.lock`, while they do, and refuse with
status 1 when another tool has it; the supervisor's plan mounts `/run`.

## Where it is

| File | Holds |
|---|---|
| `zbuild/recovery.zig` | the image's one description: its packages by version and SHA-256, what is kept of them, BusyBox's tools that have a name, this build's and ZLKTR-Tools' programs, and the tools its manifest names |
| `zbuild/root.zig`, `tools/root_image.zig` | how a description is made into an image, checked, given its manifest and published: shared with the utility root |

## The image

`zig build recovery-root` makes `zig-out/root/recovery/initramfs.cpio.gz` and its
`manifest.json`; `zig build recovery-root-publish` copies both to the root store under the
image's SHA-256, as the utility root's steps do. Neither is part of `zig build` or
`zig build test`: they need Docker, the network and the SSH keys' file, the same file the
utility root takes (`.env/authorized_keys` in the main checkout, or `-Droot-keys=PATH`).
As the utility root, one tree is one image, the same bytes at every making
(`zbuild/root.zig`).

It is for the kernel's `recovery` variant, whose command line has the word `recovery`: the
supervisor then runs its recovery plan ([supervisor](../../supervisor/spec/README.md), "The
plan"): the network, SSH by key, a shell on the serial console, the watchdog, the
[maintenance program](../../maintenance/spec/README.md); no deck program, and nothing of the flash mounted. That kernel has UBI and attaches nothing by
itself (its command line names no partition for it), so the flash is free for a writer.

| In the image | From | Why |
|---|---|---|
| `/sbin/supervisor`, `/init` linked to it, `/usr/share/deck/udhcpc.script`, `zcip.script` | this build | the first program and the network's scripts, as in every root |
| `/usr/bin/maintenance` | this build | the unit's own menu, which runs ZLKTR-Tools' programs |
| `/sbin/mtd-block-write` | ZLKTR-Tools | one raw erase block written: a loader package's blocks, and the ROM's control blocks, whose layout the kernel's error correction cannot make |
| `/sbin/recovery-reboot` | ZLKTR-Tools | the restart into the loader's second copy |
| `/sbin/zlktr-state`, `/sbin/zlktr-backup` | ZLKTR-Tools | what the flash holds, by content and name, before and after a write; a region copied out, to go back to |
| `/sbin/zlktr-load` | ZLKTR-Tools | a kernel from a FIT or a slot, checked and put in memory for the next restart |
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

Not in it: the deck program, a probe, a tracer, `strace`, a link for every tool BusyBox has,
a host name file: nothing the controller calls is among them.

The manifest has what the utility root's has (`image`, `sha256`, `bytes`, `commit`,
`uncommitted_changes`, `pinned`, `authorized_keys`, `userland`, `ours`), with `kind` `recovery`, and:

| Key | Holds |
|---|---|
| `kernel_variant` | `recovery` |
| `tools` | every tool: `command` (how it is called: its name, or `busybox nanddump`), `path` (its file in the image), and for a packaged one its `package` and that package's `version`; for each of ZLKTR-Tools', `sha256` and `bytes` of the file as the build put it in |

`pinned` true: Core and the tools are the commits `build.zig.zon` names at `commit`. False: a
trial, made with `-Dcore-unpinned`, which may be of a fork of either.

## Tests

| Kind | Where | Checks |
|---|---|---|
| The build's own (run by `zig build test`) | `tools/root_image.zig`, `tools/newc.zig`, `tools/emu_test.zig` | what an image was made of read from the manifest step's arguments, and what is not whole refused; two archivers' archives of one tree made one archive, inode numbers given in order with a hard link's kept, and what is not a whole newc archive refused; a gzip stream with no time or name, the same at every making, reading back whole; a start's variant, and a restart on its way, read from the runner's arguments |
| The emulator, `recovery` (start) | `zbuild/emulator.zig` | the image on the `recovery` variant of the kernel in `kernel.lock`. The supervisor from `/init` on a command line with `recovery`; `udhcpc`, `zcip`, `dropbear` and the console's shell and the maintenance program running, its display in use, no deck program run or there; the watchdog open; an address by DHCP; exactly the plan's mounts and nothing of the flash; a UBI control device and nothing attached; the `ubi` partition formatted, attached, its three volumes made at the layout's sizes (`zbuild/flash.zig`), the first written by a volume update and read back, and detached; `/tmp` with room; `/sys/firmware/fdt`; `reboot_modes` holding the seven words a restart may be for; the flash's seven partitions by name through `mtdinfo`, and `ubi` from 25 MiB for 230 MiB; each partition's ten sysfs attributes the controller reads, and the chip's geometry with no bad block; root's path; every BusyBox tool of the description linked and BusyBox's; every mtd-utils program at its path saying its name and version 2.2.1; `busybox nanddump` being BusyBox's while `nanddump` is mtd-utils'; `kexec`; `mtd-block-write --version` and its refusal of no arguments; `recovery-reboot`'s status 2 for what is not its form; each of ZLKTR-Tools' programs found at `/sbin`; the blank `kernel_a` said by `zlktr-state` to be empty, copied out by `zlktr-backup` as nothing, and refused by `zlktr-load`. Then the write: one raw erase block made on the machine (one page left erased), written by `mtd-block-write` to the second block of `bb1`, read back by `busybox nanddump -n -o --bb=padbad` with the same SHA-256, the blocks on either side unchanged. Then the refusals: a file one byte short (`InvalidLength`), an offset one page into a block and the block past the partition's end (`InvalidGeometry`), each status 1, the written block unchanged after them. Last, `recovery-reboot secondary`: the kernel says it restarts with that word, the machine starts again, the supervisor's loop opens; then the switch goes off, the program ends and the supervisor asks for the power-off |

The start's chip is the emulator's blank one in memory. `bb1` is the partition written
because nothing of ours or of the loader's reads it.

## Open

| | |
|---|---|
| With these programs, not on the unit | The unit holds an earlier image (root 94b8ecc7, with the first two of ZLKTR-Tools' programs, built here), in its second kernel slot. This one, with ZLKTR-Tools' builds, has run on the emulator only |
| mtd-utils' raw tools | `flash_erase`, `nandwrite` and `nanddump` were each run once by hand on the emulator's blank chip and did their work; no start runs them beyond their `--version`. The UBI tools are run by the start, on a blank chip only: not over a partition already laid out, and not over the stock software's contents |
| A failed erase or program | No test here makes the kernel refuse an erase or a page: that the write stops there, with nothing tried again, is read from the program (ZLKTR-Tools, `src/bin/mtd_block_write.zig`, `run`). The boot loader's project runs it: its recovery suite's power-cut and write-failure cases for both loader copies and both kernel slots go through this `mtd-block-write` on the emulator (`../xz-uboot`) |
| What `secondary` starts | This project's emulator start runs no boot ROM, so which loader copy a `secondary` restart starts is not shown here. The boot loader's project shows it: its loader-install cases run this `recovery-reboot secondary` from the boot ROM's captured reset, and the ROM starts the second copy. Not shown on the unit |
| The manifest's hashes of ZLKTR-Tools' programs | `sha256` of each is of the files the build gave the container, which installs them unchanged; the build does not unpack the image to hold it to them. Checked once by hand |
| The size limit is the utility root's | 32 MiB; the image is under 3 MiB. The slot a recovery image lies in on the unit holds 10 MiB, kernel and tree with it; no limit of this build is derived from that |
| The serial console's shell | Whoever holds the serial cable has a root shell with no password, as in the utility root |
