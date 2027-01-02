//! The one way a test binary built for the deck is run: on the emulator's machine, a whole
//! 32-bit ARM system on our own kernel. Run only when asked for (zig build test-deck): it
//! takes tens of seconds.
//!
//! Fifteen starts of the machine (docs/unit.md lists them), each on the kernel kernel.lock
//! names and an initramfs made here. The tests' start is also given a stick's image when
//! an area that has one (zbuild/tests.zig, `Area.sticks`) is run
//! (zbuild/stick.zig), which the runner plugs and pulls as a test asks. tools/emu_test.zig starts each, one after the other, reads its console and stops
//! it; a start that fails does not keep the next from running, so one round says everything
//! that is wrong.
//!
//! The whole set is every test binary but the pure ones, the boot, the restart, the root, the
//! recovery, the maintenance program and the release.
//! With -Dtest-area the run is narrowed to the areas named (zbuild/tests.zig, `Area`): the
//! tests' start packs only those areas' binaries, and the boot, the restart, the root, the
//! recovery, the maintenance program and the release each run only when named. It is the same step, runner and init either way,
//! and a narrowed run says in its pass line that it is one.
//!
//! Each start's run directory is made beside the projects, in `.run/zlktr-xz/`: on the
//! projects' own disk, and under a path short enough for the machine's sockets from the main
//! checkout and from a worktree alike, which a path inside a worktree is not.
//!
//!   the tests   the test binaries and one init that runs them (tests/emulator/init.zig)
//!   the boot    the supervisor as the machine's first program, with a program that hangs
//!               where its plan has the deck program: a stand-in
//!               (tests/emulator/standin_hung.zig) that stops beating, is ended by the
//!               supervisor and started again, then is deaf to TERM and is ended at the stop's
//!               deadline before the power-off. The deck program itself, started and stopped
//!               at the switch, is the root's start and the standby's
//!   the restart the supervisor as the first program, with the power switch moved off, and back
//!               on while the program is being stopped: the stop completes, the supervisor finds the switch on again and
//!               asks the kernel to restart, and the machine restarts. Its
//!               program is a stand-in (tests/emulator/standin_deck.zig) that takes a second
//!               to stop, which the deck program must not: the switch has to be back on
//!               before the stop reaches its end, and the far end moves it when it
//!               reads the console, which it looks at every 10 ms; and a second start, the
//!               restart asked by a signal: a stand-in (tests/emulator/standin_restart.zig)
//!               mounts a file system under the sticks' directory and sends the supervisor
//!               SIGTERM, which stops it, unmounts it and restarts the machine, the power
//!               switch never moved
//!               and a third, the standby: a root with the deck program, a deck's
//!               SHIFT held and the second key pressed at the far end, the program asking
//!               the supervisor for the power-off, the erp controller taking the supply
//!               with its switch on, and the second key alone starting the machine again
//!               and a fourth, the quiet restart: the same root with a hand at the machine
//!               (tests/emulator/quiet_restart.zig, where the plan has the console's shell)
//!               that ends the deck program alone, by SIGKILL and then by SIGTERM, with the
//!               supervisor starting it again; the runner watches, at the machine's ends,
//!               that nothing the program lights and nothing of the display moves while no
//!               program runs and while the next one waits for its streams
//!               (tools/emu_test.zig, `Quiet`)
//!               and a fifth, a restart into a loaded kernel: a stand-in
//!               (tests/emulator/standin_kexec.zig) whose tool still holds the tools' lock
//!               when the restart is asked
//!               and a sixth, the restart asked with a mode: the second's stand-in writes the
//!               mode first, and the kernel restarts with its word
//!               and two of the release's plan with no program to run, so that it is given up:
//!               the kernel's line has the words that a loader which reads them gives, and not
//!               `dev` (the runner's `--line-words`). The machine restarts with
//!               the word `failed`, once: started with that word it stays up, its light put out
//!
//!   the root    the utility root image (zbuild/root.zig) as the machine's initramfs, as the
//!               unit boots it: the supervisor from /init with everything its plan starts
//!               there to be started, an address by DHCP on the emulator's network, and the
//!               machine asked over SSH for what the packaging project's tools rely on;
//!               then the switch-off, as in the boot. This start alone needs what the image
//!               does: Docker, and the network the first time. Its image lets in a key made
//!               for it by this build (kept in the build's cache, of no use anywhere else),
//!               never the owner's: the runner must hold the private half
//!
//!   the recovery
//!               the recovery root image (zbuild/recovery.zig) on the kernel's `recovery`
//!               variant, as the unit boots it for a write to its flash: the supervisor's
//!               recovery plan (the network, SSH, the maintenance program, nothing of the flash
//!               mounted, UBI attached to nothing), and the machine asked over SSH for everything the
//!               controller's software relies on there: each tool the image's manifest
//!               names, the flash's table and its partitions' geometry, one raw erase block
//!               written by `mtd-block-write` and read back equal as the controller reads
//!               it, and the writes it must refuse leaving the chip as it was. The last
//!               question has `recovery-reboot` restart the machine, into the loader's
//!               second copy as the controller asks it; the machine comes back in recovery,
//!               and is then turned off at its switch. Made with the same key as the root's
//!               start, and needing what that needs
//!   the maintenance program
//!               a small root with it and its tools on that kernel and a blank chip, the
//!               supervisor's plan recovery's, and a hand at the unit where the plan has the
//!               console's shell (tests/emulator/maintenance_hand.zig)
//!   the release two starts on one NAND chip file, kept between them: the recovery image lays
//!               the `ubi` partition out on a blank chip and writes the system volume made
//!               from the utility root (zbuild/system.zig); then the kernel's `release`
//!               variant, with no RAM root, mounts that volume as its root and runs the
//!               supervisor from it, which mounts `config` and `data`, runs the deck program,
//!               and lets the two volumes go at the switch. The release kernel's command line
//!               has `dev` (the owner's, while the deck is developed), so the supervisor
//!               runs the utility plan: of the release's own plan only the program given up is
//!               booted, above
//!
//! The recovery's starts boot the kernel's `recovery` variant, the release's second its
//! `release` variant, and every other start its `utility` variant.
//!
//! It runs every time it is asked for, and says what it did in a line a start: a pass is
//! always of this checkout on the emulator and the kernel as they are now, never one kept
//! from before.
const std = @import("std");
const sibling = @import("sibling.zig");
const catalog = @import("tests.zig");
const program_parts = @import("program.zig");
const root = @import("root.zig");
const recovery = @import("recovery.zig");
const flash = @import("flash.zig");
const system = @import("system.zig");
const stick = @import("stick.zig");

/// What the supervisor says on the console, in this order, when it is the first program of
/// the emulator's machine with the deck program and nothing else in the root,
/// while the power switch is on: its plan carried out, what wakes its loop opened, and a
/// service that cannot be run started again after its policy's first delay and then its
/// second.
const boot_says = [_][]const u8{
    "supervisor: the loop wakes on child exits and the power switch's key",
    "supervisor: udhcpc exited with status 127",
    "supervisor: udhcpc failed; restart in 500 ms",
    "supervisor: udhcpc failed; restart in 1000 ms",
};

/// What it says once the power switch has gone off: the program told to stop, its end as
/// a stop that was asked for, and the kernel asked to power off.
const boot_off_says = [_][]const u8{
    "supervisor: the power switch is off: the program is told to stop",
    "supervisor: deck exited with status 0",
    "supervisor: stopped: the kernel is asked to power off",
};

/// What the restart's start says once the power switch has gone off: the program told to
/// stop. The far end then turns the switch on again, and the erp controller itself powers
/// the machine down and starts it again, 0.3 s after the switch, whatever the host is doing
/// (its firmware, as the kernel's project reads and has run it): the stop is not finished and
/// nothing more of it is said. The start ends with the machine starting again.
const restart_off_says = [_][]const u8{
    "supervisor: the power switch is off: the program is told to stop",
};

/// What the restart asked by a signal says, in this order, with the power switch never moved:
/// the supervisor's loop open, the stand-in (tests/emulator/standin_restart.zig) mounting a
/// file system under the sticks' directory and sending PID 1 SIGTERM, the supervisor's stop
/// to restart, the stand-in told to stop and its end, the restart asked and the file system
/// unmounted before it (docs/components/supervisor/spec/README.md, "How a run ends"). The
/// machine then starts again.
const asked_restart_says = [_][]const u8{
    "supervisor: the loop wakes on child exits and the power switch's key",
    "standin: mounted /run/stick/standin",
    "standin: sends the supervisor TERM",
    "supervisor: TERM: the program is told to stop, then the machine restarts",
    "standin: told to stop",
    "supervisor: deck exited with status 0",
    "supervisor: stopped: the kernel is asked to restart",
    "supervisor: unmounted /run/stick/standin",
};

/// What the restart asked with a mode says in place of a restart for the player: the mode's word
/// taken by the supervisor and given to the kernel. A kernel with no value for the word would say
/// its line too, and the supervisor that it has none, so that is what the start may not say.
const mode_restart_says = asked_restart_says ++ [_][]const u8{
    "supervisor: restart: for maintenance, through the loader",
    "reboot: Restarting system with command 'maintenance'",
};

/// What the release's plan says with no program to run: five failures within the minute, each
/// after its delay, and the program given up.
const given_up_says = [_][]const u8{
    "supervisor: the loop wakes on child exits and the power switch's key",
    "supervisor: deck exited with status 127",
    "supervisor: deck failed; restart in 500 ms",
    "supervisor: deck failed; restart in 4000 ms",
    "supervisor: deck keeps failing; escalating",
};
/// And then, by the words the loader gave: the one restart into the maintenance program, or,
/// where this start was such a restart, a dark screen and a machine that stays up.
const given_up_restart_says = given_up_says ++ [_][]const u8{
    "supervisor: stopped: the kernel is asked to restart",
    "supervisor: restart: for failed, through the loader",
    "reboot: Restarting system with command 'failed'",
};
/// How long that machine is to stay up, in seconds of its clock: past the supervisor's longest
/// delay, 4 s, so that a restart asked after one comes within it.
const given_up_stays_s = 10;
const given_up_again_says = given_up_says ++ [_][]const u8{
    "supervisor: the panel's light is put out: its program is not started again",
};

/// What the restart into a loaded kernel says, with the power switch never moved: the stand-in
/// (tests/emulator/standin_kexec.zig) has a tool hold the lock of the tools that change the
/// unit, loads a few instructions as a kernel and sends PID 1 SIGTERM; the supervisor's stop
/// outlasts the tool, which outlasts the program, and only then starts what is loaded, which
/// says so and resets the machine.
const kexec_says = [_][]const u8{
    "supervisor: the loop wakes on child exits and the power switch's key",
    "standin: the tool holds the lock",
    "standin: loaded a kernel, and sends the supervisor TERM",
    "supervisor: TERM: the program is told to stop, then the machine restarts",
    "supervisor: deck exited with status 0",
    "standin: the tool has ended",
    "supervisor: stopped: the kernel is asked to restart",
    "supervisor: restart: into the loaded kernel by kexec",
    "standin: the loaded kernel runs",
};
/// And that the stop says what it waits for, in its own time: the two are two processes' lines.
const kexec_also = "supervisor: a tool is changing the unit: the stop waits for it";

/// What the hung start says while the switch is on (tests/emulator/standin_hung.zig): its
/// stand-in beats and hangs, the supervisor ends it when its beat stalls and starts it again,
/// and the second run, which beats, says it is deaf to TERM.
const hung_says = [_][]const u8{
    "supervisor: the loop wakes on child exits and the power switch's key",
    "standin: started",
    "standin: hangs",
    "supervisor: program heartbeat stalled: the program is ended",
    "supervisor: deck killed by signal 9 (KILL)",
    "supervisor: deck failed; restart in 500 ms",
    "standin: started, beating and deaf to TERM",
};

/// And once the switch has gone off: the program told, deaf to it, ended at the stop's
/// deadline, and the power-off.
const hung_off_says = [_][]const u8{
    "supervisor: the power switch is off: the program is told to stop",
    "supervisor: what still ran at the deadline is ended: the program and every service",
    "supervisor: deck killed by signal 9 (KILL)",
    "supervisor: stopped: the kernel is asked to power off",
};

/// What the standby's start says before its far end presses the keys: the boot's, then the
/// deck program running, so that its controls are read.
const standby_says = boot_says ++ [_][]const u8{
    "running: the mute open",
};

/// And once a deck's SHIFT is held and the second key pressed, the power switch on
/// throughout: the deck program asks the supervisor, which stops it and asks the kernel's
/// power-off, whose last frame the erp controller obeys with its switch on. The start ends
/// with the machine in standby and then started again by the second key alone.
const standby_off_says = [_][]const u8{
    "supervisor: USR2: the program is told to stop, then the machine powers off",
    "supervisor: deck exited with status 0",
    "supervisor: stopped: the kernel is asked to power off",
};

/// And what the deck program says of it in its own time, before or after the supervisor's
/// line: the two are two processes' lines.
const standby_also = "standby: the supervisor asked for the power-off";

/// What the quiet restart's start says while the switch is on: the boot's, the deck program
/// running, and its hand (tests/emulator/quiet_restart.zig) through both restarts of the
/// program, the one by SIGKILL and the one by SIGTERM. What the lights did meanwhile is not
/// on the console: the runner reads it at the far ends and says it at the run's end.
const quiet_says = boot_says ++ [_][]const u8{
    "running: the mute open",
    "quiet: kill: restarted",
    "quiet: stop: restarted",
    "quiet: done",
};

/// What its hand says of a restart it could not see through, which ends the start and fails it.
const quiet_never = "quiet: gave up";

/// When the restart's far end moves the switch back on: as soon as the supervisor has told
/// the program to stop.
const restart_on_again_at = boot_off_says[0];

/// And what others say, each in its own time: the kernel's link driver that it saw the
/// switch on and then off.
const switch_says = [_][]const u8{
    "the power switch is on",
    "the power switch is off",
};

/// The deck program (src/deck/app/lifecycle.zig): that it was told to stop and ends as one
/// that was asked to, whether the switch went off once it had started (`told to stop (TERM):
/// ending with status 0`) or while it was still placing its threads, which a slow host
/// gives (`told to stop (TERM) while starting: ending with status 0`); both begin so. That it
/// runs is the root start's: its program found started and beating over SSH.
const boot_also = switch_says ++ [_][]const u8{
    "deck: told to stop (TERM)",
};

/// The restart's stand-in: the switch's two, and that it started. That it was told to stop is
/// not asked: the machine is started again 0.3 s after the switch, and its word may not have
/// reached the console.
const restart_also = switch_says ++ [_][]const u8{
    "standin: started",
};

/// What the root's start says, in this order, while the switch is on: the supervisor finds
/// the interface its network is on, opens what wakes its loop, and the DHCP client it
/// started is given an address.
const root_says = [_][]const u8{
    "supervisor: the Ethernet interface is ",
    "supervisor: the loop wakes on child exits and the power switch's key",
    "udhcpc: lease of ",
};

/// What its console may not hold: something the plan starts that is not in the image (a
/// program that cannot be run ends with status 127), a link's node or an interface missing.
const root_never = [_][]const u8{
    "exited with status 127",
    "did not appear within",
    "was not brought up",
    "no network interface is run by",
};

/// What the machine is asked over SSH once it has its address, as root with the start's own
/// key, and what each command is to write. The first three and the freshness of the beat
/// are what the packaging project's tools read of a running image; the rest is what they
/// and the kernel project said a utility root must have.
const Asked = struct { command: []const u8, says: []const u8, terminal: bool = false };
const root_asks = [_]Asked{
    // the first program is the supervisor's file, by the link at /init
    .{ .command = "readlink /proc/1/exe", .says = "/sbin/supervisor" },
    // one program named deck, in the application's group and nowhere else
    .{ .command = "pidof deck | awk '{ print NF }'", .says = "1" },
    .{ .command = "cat /proc/$(pidof deck)/cgroup", .says = "0::/rt" },
    // the supervisor and the SSH server (this session is its child) outside that group
    .{ .command = "cat /proc/1/cgroup /proc/self/cgroup", .says = "0::/\n0::/system" },
    // what freezes and ends the application as one
    .{ .command = "for f in freeze kill; do test -w /sys/fs/cgroup/rt/cgroup.$f || echo \"no $f\"; done; test -e /sys/fs/cgroup/rt/cgroup.events && echo there", .says = "there" },
    // the program's beat, no older than two of its periods
    .{ .command = "test $(( $(date +%s) - $(stat -c %Y /run/deck.heartbeat) )) -le 2 && echo fresh", .says = "fresh" },
    // the watchdog is the supervisor's and is open. How soon after the kernel's start is not
    // asked: the machine's clock when a question arrives is the host's load, and a watchdog
    // opened too late has already reset the machine, which fails the start
    .{ .command = "ls -l /proc/1/fd | grep -c ' /dev/watchdog$'", .says = "1" },
    // everything the plan starts is running
    .{ .command = "for p in udhcpc zcip dropbear deck; do pidof $p >/dev/null || echo \"no $p\"; done; echo all", .says = "all" },
    // the address is on the SoC's own Ethernet controller, as on the unit, asked for by the deck's name
    .{ .command = "readlink /sys/class/net/$(ip -4 -o addr show scope global | awk '{ print $2 }')/device/driver | awk -F/ '{ print $NF }'", .says = "fec" },
    .{ .command = "grep -c hostname:xdj-xz /proc/$(pidof udhcpc)/cmdline", .says = "1" },
    // IPv4 multicast leaves from the leased address, not the link-local one that stands
    // beside it: the address the deck announces and shows is the DHCP one while there is a
    // lease. Asked in the unit's order, where the lease comes after the link-local address:
    // once that address is there, the lease is released and taken again
    .{ .command = "w() { i=0; while eval \"$1\" && [ $i -lt 20 ]; do sleep 1; i=$((i + 1)); done; }; w '[ -z \"$(ip -4 -o addr show dev eth0 scope link)\" ]'; p=$(pidof udhcpc); kill -USR2 $p; w '[ -n \"$(ip -4 -o addr show dev eth0 scope global)\" ]'; kill -USR1 $p; w '[ -z \"$(ip -4 -o addr show dev eth0 scope global)\" ]'; sleep 1; ip -4 -o addr show dev eth0 | awk '{ printf \"%s \", $6 }'; leased=$(ip -4 -o addr show dev eth0 scope global | awk '{ split($4, a, \"/\"); print a[1] }'); from=$(ip -4 route get 224.0.0.251 | awk '{ for (i = 1; i < NF; i++) if ($i == \"src\") print $(i + 1) }'); test -n \"$leased\" && test \"$from\" = \"$leased\" && echo leased", .says = "link global leased" },
    // the tools the packaging project runs, each by its name
    .{ .command = "for c in sh cat uname readlink pidof awk df sha256sum mkdir rm mv chmod kill ls test umount nohup sleep kexec; do command -v $c >/dev/null || echo \"no $c\"; done; echo all", .says = "all" },
    // kexec runs, and the kernel has it
    .{ .command = "kexec --version | awk '{ print $1 }'", .says = "kexec-tools" },
    .{ .command = "cat /sys/kernel/kexec_loaded", .says = "0" },
    .{ .command = "test -s /proc/device-tree/model && echo there", .says = "there" },
    // what is mounted where, in the plan's order, and which take no device and no program with
    // its owner's rights; and /tmp has room for an image
    .{ .command = "awk '$2 == \"/run\" || $2 == \"/tmp\" || $2 == \"/sys/fs/cgroup\" || $2 == \"/sys/fs/pstore\" || $2 == \"/mnt/cache\" || $2 == \"/var/log\" || $2 == \"/dev/pts\" { printf \"%s=%s%s \", $2, $3, ($4 ~ /nosuid,nodev/) ? \",guarded\" : \"\" }' /proc/mounts", .says = "/run=tmpfs,guarded /tmp=tmpfs /sys/fs/cgroup=cgroup2 /sys/fs/pstore=pstore /mnt/cache=tmpfs /var/log=tmpfs,guarded /dev/pts=devpts" },
    .{ .command = "df -k /tmp | awk 'NR == 2 { print ($4 >= 16384) ? \"room\" : \"short\" }'", .says = "room" },
    // the program started again by the supervisor, twice: told to stop, which is a stop that
    // was asked for; then killed, which is a failure. Each time another process named deck
    // is there within the supervisor's delay, in the application's group, still the same
    // one four seconds on, and beating: a program that dies takes nothing down itself, and
    // the next must find the sound devices and the links' nodes free
    .{ .command = "a=$(pidof deck); kill -TERM $a; i=0; while b=$(pidof deck); [ -z \"$b\" -o \"$b\" = \"$a\" ] && [ $i -lt 30 ]; do sleep 1; i=$((i + 1)); done; sleep 4; [ -n \"$b\" ] && [ \"$(pidof deck)\" = \"$b\" ] && [ $(( $(date +%s) - $(stat -c %Y /run/deck.heartbeat) )) -le 2 ] && cat /proc/$b/cgroup", .says = "0::/rt" },
    .{ .command = "a=$(pidof deck); kill -KILL $a; i=0; while b=$(pidof deck); [ -z \"$b\" -o \"$b\" = \"$a\" ] && [ $i -lt 30 ]; do sleep 1; i=$((i + 1)); done; sleep 4; [ -n \"$b\" ] && [ \"$(pidof deck)\" = \"$b\" ] && [ $(( $(date +%s) - $(stat -c %Y /run/deck.heartbeat) )) -le 2 ] && cat /proc/$b/cgroup", .says = "0::/rt" },
    // a login that asks for a terminal is given one
    .{ .command = "tty", .says = "/dev/pts/0", .terminal = true },
};

/// Seconds the root's start may take to the last line it is to say: the boot, the lease
/// (the client's first try is answered within a second or two), and the questions over
/// SSH, each a connection of its own to a server that makes its host key at the first.
const root_s = 120;

/// What the recovery's start says once the machine has started again, in this order: the
/// kernel, as `recovery-reboot` asked it to restart with the word for the loader's second
/// copy; then the supervisor of the second start, its loop open, and the program it started.
const recovery_restarted_says = [_][]const u8{
    "reboot: Restarting system with command 'secondary'",
    "supervisor: the loop wakes on child exits and the power switch's key",
    // and its program, which a stop that came before would end by the signal
    "maintenance: the display is in use",
};

/// What it says once the power switch has gone off and everything has ended (docs/components/supervisor/spec/README.md, "How a run ends").
const power_off_says = [_][]const u8{
    "supervisor: stopped: the kernel is asked to power off",
    "supervisor: the kernel is asked for the power_off now",
};

/// The same of the recovery image, whose program ends first; and what that program says while it
/// runs, of each start of the machine.
const recovery_off_says = [_][]const u8{"supervisor: maintenance exited with status 0"} ++ power_off_says;
const recovery_also = switch_says ++ [_][]const u8{"maintenance: the display is in use"};

/// The flash's partitions by name, in the kernel's order: its tree's table (the kernel's
/// flash-root note, "The proposed map").
const nand_table = "boot bb1 env kernel_a kernel_b ubi bbt";

/// The partition the recovery's start writes a block of: stock's bad-block reserve, which
/// nothing of ours or of the loader's reads. On the emulator's chip, which is blank and in
/// memory, any would do; this one would do least harm on a chip that was not.
const written_partition = "bb1";

/// What the two questions that write begin with: the written partition's device by its
/// name, its number, its geometry as the kernel gives it, and a block read back raw with
/// its spare bytes, by its offset, exactly as the controller's software reads one
/// (BusyBox's `nanddump`: `-n` no error correction, `-o` the spare bytes with the data),
/// as its SHA-256.
const block_setup =
    "d=$(for m in /sys/class/mtd/mtd?; do if [ \"$(cat $m/name)\" = " ++ written_partition ++ " ]; then echo $m; fi; done); n=${d##*mtd}; " ++
    "e=$(cat $d/erasesize); w=$(cat $d/writesize); o=$(cat $d/oobsize); " ++
    "back() { " ++ recovery.busybox_nanddump ++ " -n -o --bb=padbad -s $1 -l $e /dev/mtd${n}ro | sha256sum; }; at=$e; ";

/// One raw erase block, the partition's second, made on the machine and written by
/// `mtd-block-write`: each page's data is a page of BusyBox's own file, its spare bytes
/// the two of the bad-block mark left 0xff and then bytes of the same file, and page 5 is
/// left all 0xff, as an erased page is. The block is then to read back as it was written,
/// with the blocks on either side of it as they were.
const block_written = "set -e; " ++ block_setup ++
    "blank=$(back $at); p=0; while [ $p -lt $((e / w)) ]; do " ++
    "if [ $p -eq 5 ]; then i=0; while [ $i -lt $((w + o)) ]; do printf '\\377'; i=$((i + 1)); done; " ++
    "else dd if=/bin/busybox bs=$w skip=$((p + 1)) count=1 2>/dev/null; printf '\\377\\377'; dd if=/bin/busybox bs=$((o - 2)) skip=$((p + 100)) count=1 2>/dev/null; fi; " ++
    "p=$((p + 1)); done > /tmp/block; " ++
    "[ \"$(sha256sum < /tmp/block)\" != \"$blank\" ] || { echo 'the block made is a blank one'; exit 1; }; " ++
    "mtd-block-write /dev/mtd$n $at /tmp/block; " ++
    "[ \"$(back $at)\" = \"$(sha256sum < /tmp/block)\" ] || { echo 'the block read back is not the block written'; exit 1; }; " ++
    "[ \"$(back 0)\" = \"$blank\" ] && [ \"$(back $((2 * e)))\" = \"$blank\" ] || { echo 'a block beside it is not as it was'; exit 1; }; " ++
    "echo written";

/// The SHA-256 of nothing: of a region with every page erased.
const empty_sha256 = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855";

/// What `mtd-block-write` must refuse, each with its word and status 1: a file one byte
/// short of a raw block, an offset one page into a block, and the block past the
/// partition's end. The block written before is then still there, as it was.
const block_refused = block_setup ++
    "was=$(back $at); dd if=/tmp/block bs=$((e / w * (w + o) - 1)) count=1 of=/tmp/short 2>/dev/null; " ++
    "mtd-block-write /dev/mtd$n $at /tmp/short 2>&1; echo $?; " ++
    "mtd-block-write /dev/mtd$n $w /tmp/block 2>&1; echo $?; " ++
    "mtd-block-write /dev/mtd$n $(cat $d/size) /tmp/block 2>&1; echo $?; " ++
    "[ \"$(back $at)\" = \"$was\" ] && [ \"$was\" = \"$(sha256sum < /tmp/block)\" ] && echo unchanged";

/// The `ubi` partition laid out with mtd-utils' tools on a kernel that has UBI and has
/// attached nothing: formatted, attached, the layout's volumes made (zbuild/flash.zig), a
/// file written to the first as a volume update and read back from the volume's device,
/// and the partition detached again.
const volumes_laid_out = std.fmt.comptimePrint(
    "n=; for m in /sys/class/mtd/mtd?; do [ \"$(cat $m/name)\" = {s} ] && n=${{m##*mtd}}; done; " ++
        "ubiformat -y -q /dev/mtd$n >/dev/null && ubiattach -p /dev/mtd$n >/dev/null && " ++
        "ubimkvol /dev/ubi0 -N {s} -s {d} >/dev/null && ubimkvol /dev/ubi0 -N {s} -s {d} >/dev/null && ubimkvol /dev/ubi0 -N {s} -m >/dev/null && " ++
        "head -c 300000 /dev/urandom > /tmp/volume && ubiupdatevol /dev/ubi0_0 /tmp/volume && " ++
        "[ \"$(head -c 300000 /dev/ubi0_0 | sha256sum)\" = \"$(sha256sum < /tmp/volume)\" ] && " ++
        "echo \"$(ubinfo -a | awk '/^Volume ID/ {{ n++ }} END {{ print n + 0 }}') volumes, the first written and read back\"; " ++
        "ubidetach -p /dev/mtd$n >/dev/null && test ! -e /sys/class/ubi/ubi0 && echo detached",
    .{ flash.ubi.name, flash.system.name, flash.system.bytes.?, flash.config.name, flash.config.bytes.?, flash.data.name },
);

/// The release's layout start (on the recovery variant, the recovery root image) asked over
/// SSH: the system volume's bytes taken in from the runner (`--ssh-input`); then the `ubi`
/// partition laid out on the blank chip as the controller's install does (formatted,
/// attached, the layout's volumes made, zbuild/flash.zig), the system volume written to the
/// first and read back whole from the volume's device, and the partition detached again.
const system_taken = "cat > /tmp/system && echo taken";
const system_laid_out = std.fmt.comptimePrint(
    "n=; for m in /sys/class/mtd/mtd?; do [ \"$(cat $m/name)\" = {s} ] && n=${{m##*mtd}}; done; " ++
        "ubiformat -y -q /dev/mtd$n >/dev/null && ubiattach -p /dev/mtd$n >/dev/null && " ++
        "ubimkvol /dev/ubi0 -N {s} -s {d} >/dev/null && ubimkvol /dev/ubi0 -N {s} -s {d} >/dev/null && ubimkvol /dev/ubi0 -N {s} -m >/dev/null && " ++
        "ubiupdatevol /dev/ubi0_0 /tmp/system && s=$(ls -ln /tmp/system | awk '{{ print $5 }}') && " ++
        "[ \"$(head -c $s /dev/ubi0_0 | sha256sum)\" = \"$(sha256sum < /tmp/system)\" ] && " ++
        "echo \"$(ubinfo -a | awk '/^Volume ID/ {{ n++ }} END {{ print n + 0 }}') volumes, the system volume written and read back\"; " ++
        "ubidetach -p /dev/mtd$n >/dev/null && test ! -e /sys/class/ubi/ubi0 && echo detached",
    .{ flash.ubi.name, flash.system.name, flash.system.bytes.?, flash.config.name, flash.config.bytes.?, flash.data.name },
);

/// The release start's root: the release kernel, with no RAM root, mounts the system volume
/// and runs the supervisor from it (its command line's `init=`).
const release_first_program = "Run /sbin/supervisor as init process";

/// What the release start is asked over SSH: the UBI volumes the kernel and the supervisor
/// mounted, in /proc/mounts' order: the system volume as the root, then the plan's two.
const release_mounts: Asked = .{
    .command = "awk '$1 ~ /^ubi0:/ { print $1, $2, $3 }' /proc/mounts",
    .says = "ubi0:system / ubifs\nubi0:config /var/lib/config ubifs\nubi0:data /var/lib/data ubifs",
};

/// What it says once the switch has gone off: the boot's stop, then the two writable
/// volumes let go before the power-off, data first.
const release_off_says = boot_off_says ++ [_][]const u8{
    "supervisor: unmounted /var/lib/data",
    "supervisor: unmounted /var/lib/config",
};

/// What its console may not hold beside the root's: a root that cannot be mounted.
const release_never = root_never ++ [_][]const u8{"VFS: Unable to mount root"};

/// The release's two starts share one chip: the layout start makes it blank and writes the
/// volumes, the release start boots from it. The runner makes the file under this name
/// and the time its run began, and removes it at the run's end.
fn releaseChip(b: *std.Build) []const u8 {
    return b.pathJoin(&.{ sibling.runs(b), "release.nand" });
}

/// What the recovery's machine is asked over SSH once it has its address, as root with the
/// start's own key, and what each command is to write: what the controller's software
/// reads of a unit in recovery before it writes, every tool the image's description names
/// (zbuild/recovery.zig), and the write itself. The last asks for the restart.
fn recoveryAsks(b: *std.Build) []const Asked {
    const ubi_bytes = flash.ubi.end_bytes - flash.ubi.start_bytes;
    const asks = [_]Asked{
        // the first program is the supervisor's file, by the link at /init, on the recovery
        // image's command line
        .{ .command = "readlink /proc/1/exe", .says = "/sbin/supervisor" },
        .{ .command = "awk '{ for (i = 1; i <= NF; i++) if ($i == \"recovery\" || $i == \"dev\" || $i == \"emu\") printf \"%s \", $i }' /proc/cmdline", .says = "recovery emu" },
        // the recovery plan: its services and its program running, no deck program run or there; and
        // the fourth, the serial console's shell, which getty has become: one program of
        // BusyBox's whose input is the serial port
        .{ .command = "for p in udhcpc zcip dropbear maintenance; do pidof $p >/dev/null || echo \"no $p\"; done; pidof deck >/dev/null && echo 'a deck runs'; test -e /usr/bin/deck && echo 'a deck program'; echo all", .says = "all" },
        .{ .command = "for p in /proc/[0-9]*; do if [ \"$(readlink $p/fd/0)\" = /dev/ttymxc0 ]; then readlink $p/exe; fi; done", .says = "/bin/busybox" },
        // the supervisor outside the services' group, with the watchdog open
        .{ .command = "cat /proc/1/cgroup /proc/self/cgroup", .says = "0::/\n0::/system" },
        .{ .command = "ls -l /proc/1/fd | awk '/ \\/dev\\/watchdog$/ { n++ } END { print n + 0 }'", .says = "1" },
        // everything mounted, in the plan's order: the root in RAM and the kernel's own, and
        // nothing of the flash. It is also what `recovery-reboot` restarts from
        .{ .command = "awk '{ printf \"%s=%s \", $2, $3 }' /proc/mounts", .says = "/=rootfs /proc=proc /sys=sysfs /dev=devtmpfs /run=tmpfs /tmp=tmpfs /sys/fs/cgroup=cgroup2 /sys/fs/pstore=pstore /dev/pts=devpts /sys/kernel/debug=debugfs" },
        // /tmp has room for what the controller stages there
        .{ .command = "df -k /tmp | awk 'NR == 2 { print ($4 >= 16384) ? \"room\" : \"short\" }'", .says = "room" },
        // the kernel has UBI, for a writer to attach the flash with, and has attached nothing
        // of its own
        .{ .command = "test -e /dev/ubi_ctrl && echo 'a UBI control device'; for d in /sys/class/ubi/ubi[0-9]*; do test -e \"$d\" && echo \"attached: $d\"; done; echo end", .says = "a UBI control device\nend" },
        // the kernel's tree, which the controller reads the machine's kind from
        .{ .command = "test -s /sys/firmware/fdt && echo there", .says = "there" },
        // the words the kernel's reboot-mode driver writes a value for
        .{ .command = "echo $(cat /sys/class/reboot-mode/syscon-reboot-mode/reboot_modes)", .says = "normal maintenance update failed secondary secondary-maintenance secondary-update" },
        // the flash's table, by mtd-utils' own reading of it, and where the `ubi` partition is
        .{ .command = "mtdinfo -a | awk '$1 == \"Name:\" { printf \"%s \", $2 }'", .says = nand_table },
        .{ .command = "for m in /sys/class/mtd/mtd?; do if [ \"$(cat $m/name)\" = " ++ flash.ubi.name ++ " ]; then echo $(cat $m/offset $m/size); fi; done", .says = b.fmt("{d} {d}", .{ flash.ubi.start_bytes, ubi_bytes }) },
        // every partition's attributes the controller reads, readable; and the chip's
        // geometry, on a chip with no bad block, that can be written
        .{ .command = "for m in /sys/class/mtd/mtd?; do for f in name type size erasesize writesize oobsize bad_blocks flags ecc_failures corrected_bits; do cat $m/$f >/dev/null || echo \"no $m/$f\"; done; done; echo all", .says = "all" },
        .{ .command = "for m in /sys/class/mtd/mtd?; do echo $(cat $m/type $m/erasesize $m/writesize $m/oobsize $m/bad_blocks $m/flags); done | awk '{ seen[$0]++ } END { for (s in seen) print seen[s], s }'", .says = b.fmt("7 nand {d} {d} {d} 0 0x400", .{ flash.nand.erase_block_bytes, flash.nand.page_bytes, flash.spare_bytes_a_page }) },
        // the names a command is found by, and each of BusyBox's tools the image names: a
        // link to BusyBox where the description has it, and a tool BusyBox has
        .{ .command = "echo $PATH", .says = "/usr/sbin:/usr/bin:/sbin:/bin" },
        .{ .command = b.fmt("l=\" $(echo $(busybox --list)) \"; for a in {s}; do n=${{a##*/}}; [ \"$(readlink /$a)\" = /bin/busybox ] || echo \"no /$a\"; case \"$l\" in *\" $n \"*) ;; *) echo \"not BusyBox's: $n\" ;; esac; done; echo all", .{std.mem.join(b.allocator, " ", &recovery.applets) catch @panic("OOM")}), .says = "all" },
        // mtd-utils' programs, each where the description has it, saying it is that program
        // of the version pinned
        .{ .command = b.fmt("for t in {s}; do [ \"$(/usr/sbin/$t --version 2>/dev/null | head -n 1)\" = \"$t (mtd-utils) {s}\" ] || echo \"no $t\"; [ \"$(command -v $t)\" = /usr/sbin/$t ] || echo \"$t is not the one found\"; done; echo all", .{ std.mem.join(b.allocator, " ", &recovery.flash_program_names) catch @panic("OOM"), recovery.flash_tools_version }), .says = "all" },
        // BusyBox's own nanddump, by BusyBox's name, beside mtd-utils', which has the name
        .{ .command = recovery.busybox_nanddump ++ " --help 2>&1 | awk 'NR == 1 { print $1 } $1 == \"Usage:\" { print $2, $3 }'", .says = "BusyBox\nnanddump [-no]" },
        // kexec runs, and the kernel has it
        .{ .command = "kexec --version | awk '{ print $1 }'; cat /sys/kernel/kexec_loaded", .says = "kexec-tools\n0" },
        // the unit's tools, each the one found by its name
        .{ .command = b.fmt("for t in {s}; do [ \"$(command -v $t)\" = /sbin/$t ] || echo \"no $t\"; done; echo all", .{std.mem.join(b.allocator, " ", &recovery.unit_tools) catch @panic("OOM")}), .says = "all" },
        // the writer says its version, and the two that act refuse what is not their form
        .{ .command = "mtd-block-write --version; mtd-block-write 2>&1; echo $?", .says = "mtd-block-write v1\nArguments\n1" },
        .{ .command = "recovery-reboot; echo $?; recovery-reboot primary; echo $?; recovery-reboot normal secondary; echo $?", .says = "2\n2\n2" },
        // the kernel slot of a blank chip: read as empty, copied out as nothing, and no kernel
        // taken from it, for what was read there
        .{ .command = "zlktr-state kernel_a 2>/dev/null | awk '{ print (index($0, \"\\\"sha256\\\":\\\"" ++ empty_sha256 ++ "\\\"\") > 0) }'; zlktr-backup kernel_a 2>/dev/null >/tmp/copy && sha256sum < /tmp/copy; zlktr-load --slot a 2>/tmp/said; echo $?; tail -n 1 /tmp/said | awk '{ print (index($0, \"\\\"reason\\\":\\\"it is no whole image\\\"\") > 0) }'; cat /sys/kernel/kexec_loaded", .says = "1\n" ++ empty_sha256 ++ "  -\n1\n1\n0" },
        // the write, and what is refused
        .{ .command = block_written, .says = "written" },
        .{ .command = block_refused, .says = "InvalidLength\n1\nInvalidGeometry\n1\nInvalidGeometry\n1\nunchanged" },
        // the flash root laid out as the controller's install lays it out, from recovery: the
        // partition formatted, attached, its three volumes made at the layout's sizes, the
        // first written and read back, and the partition let go
        .{ .command = volumes_laid_out, .says = "3 volumes, the first written and read back\ndetached" },
        // last: the restart into the loader's second copy, asked for as the controller's
        // script asks, a second after this command has answered
        .{ .command = "nohup sh -c 'sleep 1; recovery-reboot secondary' >/dev/null 2>&1 & echo asked", .says = "asked" },
    };
    return b.allocator.dupe(Asked, &asks) catch @panic("OOM");
}

/// What the maintenance program's start says: its hand's steps (tests/emulator/maintenance_hand.zig),
/// then the restart that the hand asks for in the menu and the supervisor makes.
const maintenance_says = [_][]const u8{
    "hand: the menu is shown",
    "hand: a copy ends",
    "hand: the flash is read",
    "hand: another's tool is seen",
    "hand: the next run ends the read it finds",
    "hand: a question is cancelled",
    "maintenance: load_release: refused it is no whole image",
    "maintenance: unload: done",
    "maintenance: asks the supervisor: player",
    "supervisor: maintenance exited with status 0",
    "reboot: Restarting system",
};

/// What ends that start and fails it: what its hand could not see through, and an attempt at the
/// display that did not end well.
const maintenance_never = [_][]const u8{ "hand: gave up", "maintenance: no display in this run", "maintenance: the display is lost" };

/// Seconds that start may take to its last line: the root's, and the blank flash read whole twice.
const maintenance_s = 300;

/// Seconds the recovery's start may take to the last line it is to say: the root's, with
/// more questions, a block erased, written and read back several times, and a second boot.
const recovery_s = 180;

/// Seconds the machine may take to boot to its first program: 2.0 to 4.7 of the machine's own
/// on the emulator's counted clock (docs/unit.md, "The emulator").
const boot_s = 30;
/// Seconds a start whose first program is the supervisor may take to the last line it is to
/// say: the boot, the supervisor's two restarts of a service (1.5 s) and, for the restart, the
/// stand-in's second to stop and the driver's three for the supply.
const first_program_s = 60;
/// The hung start's limit: its first program's, with the beat's 10 s stall and the stop's 13 s
/// deadline on top.
const hung_s = 90;
/// The quiet restart's limit: its first program's, and for each of its two restarts the
/// supervisor's delay, the second a new program waits before it says its streams do not
/// run, and the program's start again.
const quiet_s = 120;

/// What a run on the emulator is made of.
pub const Suite = struct {
    os: *std.Build.Module,
    /// The board's numbers and what a machine test asks of the far ends
    /// (tests/emulator/far.zig), for the deck: what the quiet restart's hand is made of.
    board: *std.Build.Module,
    far: *std.Build.Module,
    /// Every test binary built for the deck, in the catalog's order: those that run there are
    /// taken, and the pure ones are the container's.
    tests: []const catalog.Compiled,
    supervisor: *std.Build.Step.Compile,
    /// The deck program as it is installed on the deck.
    deck: *std.Build.Step.Compile,
    /// The maintenance program's library, for the deck: what its start's hand is made of.
    maintenance: *std.Build.Module,
    /// What the recovery root image is made from.
    recovery: recovery.Parts,
    /// The areas to run: every one, or those -Dtest-area named.
    areas: std.EnumSet(catalog.Area),
    /// What -Dtest-filter narrowed the binaries' cases to, for the pass line.
    filters: []const []const u8,
};

/// Makes `run_step` run the suite's areas on the emulator's machine, and `compile_step` build
/// everything the whole set needs but the root's image (which needs Docker and the
/// network, and is made when its start is run) and start nothing. The tests, the supervisor and `os` are
/// built for the deck.
pub fn suite(b: *std.Build, s: Suite, run_step: *std.Build.Step, compile_step: *std.Build.Step) void {
    const init = program(b, "init", "tests/emulator/init.zig", s.os);
    const standin = program(b, "deck", "tests/emulator/standin_deck.zig", s.os);
    const standin_restart = program(b, "deck", "tests/emulator/standin_restart.zig", s.os);
    const standin_kexec = program(b, "deck", "tests/emulator/standin_kexec.zig", s.os);
    standin_kexec.root_module.addImport("zlktr_tools", b.dependency("zlktr_tools", .{}).module("zlktr_tools"));
    const standin_hung = program(b, "deck", "tests/emulator/standin_hung.zig", s.os);
    const quiet_hand = program(b, "getty", "tests/emulator/quiet_restart.zig", s.os);
    quiet_hand.root_module.addImport("board", s.board);
    quiet_hand.root_module.addImport("far", s.far);
    const maintenance_hand = program(b, "getty", "tests/emulator/maintenance_hand.zig", s.os);
    maintenance_hand.root_module.addImport("board", s.board);
    maintenance_hand.root_module.addImport("far", s.far);
    maintenance_hand.root_module.addImport("maintenance", s.maintenance);
    for ([_][]const u8{ "zlktr_core", "zlktr_tools", "devices" }) |name| maintenance_hand.root_module.addImport(name, s.maintenance.import_table.get(name).?);
    compile_step.dependOn(&s.deck.step);
    const runner = runnerProgram(b);
    const whole = s.areas.count() == std.enums.values(catalog.Area).len and s.filters.len == 0;

    // one run of the runner: each start a group of its arguments, one start after another
    const run = b.addRunArtifact(runner);
    // its own output is the report, and it is never a pass kept from an earlier run
    run.stdio = .inherit;
    var groups: usize = 0;

    // the tests: the init, each test binary of the areas asked for, their names in the
    // catalog's order, and the deck program for the tests that start one
    const pack = b.addRunArtifact(tool(b, "initramfs", "tools/initramfs.zig"));
    const tests_initramfs = pack.addOutputFileArg("tests.cpio");
    pack.addPrefixedArtifactArg("init=", init);
    var list: std.ArrayList(u8) = .empty;
    var packed_count: usize = 0;
    var budgets_s: u32 = 0;
    for (s.tests) |t| {
        // every binary is compiled whatever is run
        compile_step.dependOn(&t.binary.step);
        const on_deck = t.spec.on_deck orelse continue;
        if (!s.areas.contains(on_deck.area)) continue;
        pack.addPrefixedArtifactArg(b.fmt("tests/{s}=", .{t.binary.name}), t.binary);
        list.appendSlice(b.allocator, b.fmt("{s} {d}\n", .{ t.binary.name, on_deck.budget_s })) catch @panic("OOM");
        packed_count += 1;
        budgets_s += on_deck.budget_s;
    }
    pack.addArg(b.fmt("tests.list:={s}", .{list.items}));
    pack.addPrefixedArtifactArg("fixtures/deck=", s.deck);
    if (packed_count != 0) {
        // the machine may take its boot and every binary's budget, and no more
        start(b, run, &groups, utility, tests_initramfs, boot_s + budgets_s, scope(b, s, whole, false));
        var sticks = false;
        for (std.enums.values(catalog.Area)) |area| sticks = sticks or (area.sticks() and s.areas.contains(area));
        // the stick a drive's cases ask the runner for, and what checks it afterwards: made
        // only when those cases are run, since making it needs Docker and the network
        if (sticks) {
            const tools_package = stick.package(b);
            run.addArg("--stick");
            run.addFileArg(stick.image(b, tools_package));
            run.addArg("--stick-tools");
            run.addFileArg(tools_package);
            run.addArgs(&.{ "--stick-container", root.alpine.container });
        }
        // the far end of the sound path, which the deck's device's cases ask the runner for,
        // and the drive's case of a track loaded from a stick and played; a start with it
        // and no take asked captures nothing
        if (s.areas.contains(.deck) or sticks) {
            run.addArgs(&.{ "--sound", "yes" });
        }
        // the machine's picture, which the display's cases ask the runner for
        if (s.areas.contains(.display)) {
            run.addArgs(&.{ "--picture", "yes" });
        }
        var area: ?catalog.Area = null;
        for (s.tests) |t| {
            const on_deck = t.spec.on_deck orelse continue;
            if (!s.areas.contains(on_deck.area)) continue;
            if (area != on_deck.area) run.addArgs(&.{ "--area", @tagName(on_deck.area) });
            area = on_deck.area;
            run.addArg(t.binary.name);
        }
        compile_step.dependOn(&pack.step);
    } else {
        // only an area with no binary was asked for: said, never passed over in silence
        separate(run, &groups);
        run.addArgs(&.{ "--say", b.fmt("no test binary is in what was asked for ({s}): the tests' start is not run", .{scope(b, s, whole, true)}) });
    }

    // the standby's root: the supervisor as /init, the deck program where the plan has it
    const pack_standby = b.addRunArtifact(tool(b, "initramfs", "tools/initramfs.zig"));
    const standby_initramfs = pack_standby.addOutputFileArg("standby.cpio");
    pack_standby.addPrefixedArtifactArg("init=", s.supervisor);
    pack_standby.addPrefixedArtifactArg("usr/bin/deck=", s.deck);
    // the boot: the supervisor as /init with a stand-in that hangs, ended by the supervisor when its beat
    // stalls and started again, then deaf to TERM, ended at the stop's deadline
    const pack_hung = b.addRunArtifact(tool(b, "initramfs", "tools/initramfs.zig"));
    const hung_initramfs = pack_hung.addOutputFileArg("hung.cpio");
    pack_hung.addPrefixedArtifactArg("init=", s.supervisor);
    pack_hung.addPrefixedArtifactArg("usr/bin/deck=", standin_hung);
    if (s.areas.contains(.boot)) {
        start(b, run, &groups, utility, hung_initramfs, hung_s, "the area boot");
        run.addArgs(&.{ "--area", "boot" });
        for (hung_says) |text| run.addArgs(&.{ "--says", text });
        for (hung_off_says) |text| run.addArgs(&.{ "--off-says", text });
        for (switch_says) |text| run.addArgs(&.{ "--also", text });
    }

    // the restart: the supervisor as /init with the stand-in, slow to stop, the switch back on meanwhile
    const pack_restart = b.addRunArtifact(tool(b, "initramfs", "tools/initramfs.zig"));
    const restart_initramfs = pack_restart.addOutputFileArg("restart.cpio");
    pack_restart.addPrefixedArtifactArg("init=", s.supervisor);
    pack_restart.addPrefixedArtifactArg("usr/bin/deck=", standin);
    if (s.areas.contains(.restart)) {
        start(b, run, &groups, utility, restart_initramfs, first_program_s, "the area restart");
        run.addArgs(&.{ "--area", "restart", "--ends", "restart", "--on-again-at", restart_on_again_at });
        for (boot_says) |text| run.addArgs(&.{ "--says", text });
        for (restart_off_says) |text| run.addArgs(&.{ "--off-says", text });
        for (restart_also) |text| run.addArgs(&.{ "--also", text });
    }

    // the standby: the deck program itself; the keys, the supply taken with
    // the switch on, and the second key's start
    if (s.areas.contains(.restart)) {
        start(b, run, &groups, utility, standby_initramfs, first_program_s, "the area restart, standby and the key's start");
        run.addArgs(&.{ "--area", "restart", "--ends", "standby" });
        for (standby_says) |text| run.addArgs(&.{ "--says", text });
        for (standby_off_says) |text| run.addArgs(&.{ "--off-says", text });
        run.addArgs(&.{ "--also", switch_says[0] });
        run.addArgs(&.{ "--also", standby_also });
    }

    // the quiet restart: the deck program itself under the supervisor, and where the plan has
    // the console's shell a hand that ends the program alone, twice; the runner is at the
    // far end of the sound path too, whose clocks the hand has it hold
    const pack_quiet = b.addRunArtifact(tool(b, "initramfs", "tools/initramfs.zig"));
    const quiet_initramfs = pack_quiet.addOutputFileArg("quiet.cpio");
    pack_quiet.addPrefixedArtifactArg("init=", s.supervisor);
    pack_quiet.addPrefixedArtifactArg("usr/bin/deck=", s.deck);
    pack_quiet.addPrefixedArtifactArg("sbin/getty=", quiet_hand);
    if (s.areas.contains(.restart)) {
        start(b, run, &groups, utility, quiet_initramfs, quiet_s, "the area restart, the quiet restart");
        run.addArgs(&.{ "--area", "restart", "--sound", "yes" });
        for (quiet_says) |text| run.addArgs(&.{ "--says", text });
        for (boot_off_says) |text| run.addArgs(&.{ "--off-says", text });
        run.addArgs(&.{ "--also", switch_says[0] });
        run.addArgs(&.{ "--never", quiet_never });
    }

    // the restart asked by a signal: its stand-in mounts under the sticks' directory and sends
    // the supervisor SIGTERM, and the switch is never moved
    const pack_asked = b.addRunArtifact(tool(b, "initramfs", "tools/initramfs.zig"));
    const asked_initramfs = pack_asked.addOutputFileArg("restart-asked.cpio");
    pack_asked.addPrefixedArtifactArg("init=", s.supervisor);
    pack_asked.addPrefixedArtifactArg("usr/bin/deck=", standin_restart);
    if (s.areas.contains(.restart)) {
        start(b, run, &groups, utility, asked_initramfs, first_program_s, "the area restart, asked by SIGTERM");
        run.addArgs(&.{ "--area", "restart", "--ends", "restart", "--switch", "stays-on" });
        for (asked_restart_says) |text| run.addArgs(&.{ "--says", text });
    }

    // the same with a mode written first, in a root that has one
    const pack_mode = b.addRunArtifact(tool(b, "initramfs", "tools/initramfs.zig"));
    const mode_initramfs = pack_mode.addOutputFileArg("restart-mode.cpio");
    pack_mode.addPrefixedArtifactArg("init=", s.supervisor);
    pack_mode.addPrefixedArtifactArg("usr/bin/deck=", standin_restart);
    pack_mode.addArg("restart.mode:=maintenance\n");
    if (s.areas.contains(.restart)) {
        start(b, run, &groups, utility, mode_initramfs, first_program_s, "the area restart, asked for maintenance");
        run.addArgs(&.{ "--area", "restart", "--ends", "restart", "--switch", "stays-on" });
        for (mode_restart_says) |text| run.addArgs(&.{ "--says", text });
        run.addArgs(&.{ "--never", "this kernel has no word for" });
    }

    // the release's plan with no program to run, on the line of a loader that reads the words:
    // first as ever, then as the restart that the first asks for. Each start of the release's
    // plan has none of the utility plan's services
    const pack_given_up = b.addRunArtifact(tool(b, "initramfs", "tools/initramfs.zig"));
    const given_up_initramfs = pack_given_up.addOutputFileArg("given-up.cpio");
    pack_given_up.addPrefixedArtifactArg("init=", s.supervisor);
    if (s.areas.contains(.restart)) {
        start(b, run, &groups, utility, given_up_initramfs, first_program_s, "the area restart, the program given up");
        run.addArgs(&.{ "--area", "restart", "--line-words", "zlktr.copy=1", "--ends", "restart", "--switch", "stays-on" });
        for (given_up_restart_says) |text| run.addArgs(&.{ "--says", text });
        for ([_][]const u8{ "supervisor: dropbear", "this kernel has no word for" }) |text| run.addArgs(&.{ "--never", text });

        start(b, run, &groups, utility, given_up_initramfs, first_program_s, "the area restart, the program given up again");
        run.addArgs(&.{ "--area", "restart", "--line-words", "zlktr.copy=1 zlktr.start=failed", "--stays", b.fmt("{d}", .{given_up_stays_s}) });
        for (given_up_again_says) |text| run.addArgs(&.{ "--says", text });
        for (power_off_says) |text| run.addArgs(&.{ "--off-says", text });
        for ([_][]const u8{ "supervisor: dropbear", "reboot: Restarting system", "write /sys/class/backlight" }) |text| run.addArgs(&.{ "--never", text });
    }

    // the restart into a loaded kernel, with a tool that still changes the unit at the stop
    const pack_kexec = b.addRunArtifact(tool(b, "initramfs", "tools/initramfs.zig"));
    const kexec_initramfs = pack_kexec.addOutputFileArg("restart-kexec.cpio");
    pack_kexec.addPrefixedArtifactArg("init=", s.supervisor);
    pack_kexec.addPrefixedArtifactArg("usr/bin/deck=", standin_kexec);
    if (s.areas.contains(.restart)) {
        start(b, run, &groups, utility, kexec_initramfs, first_program_s, "the area restart, into a loaded kernel");
        run.addArgs(&.{ "--area", "restart", "--ends", "restart", "--switch", "stays-on" });
        for (kexec_says) |text| run.addArgs(&.{ "--says", text });
        run.addArgs(&.{ "--also", kexec_also });
    }

    // the key the starts of a root image let in, made here for them alone, when one is run
    const keygen = b.addSystemCommand(&.{ "ssh-keygen", "-q", "-t", "ed25519", "-N", "", "-C", "zlktr-xz test-deck", "-f" });
    keygen.setName("make the root starts' SSH key");
    const private = keygen.addOutputFileArg("root_start_key");
    const public = private.dirname().path(b, "root_start_key.pub");

    // the root: the utility image
    if (s.areas.contains(.root)) {
        const image = root.image(b, root.utility(b, s.supervisor, s.deck), public);
        start(b, run, &groups, utility, image, root_s, "the area root");
        run.addArgs(&.{ "--area", "root" });
        for (root_says) |text| run.addArgs(&.{ "--says", text });
        for (boot_off_says) |text| run.addArgs(&.{ "--off-says", text });
        for (boot_also) |text| run.addArgs(&.{ "--also", text });
        for (root_never) |text| run.addArgs(&.{ "--never", text });
        run.addArg("--ssh-key");
        run.addFileArg(private);
        for (root_asks) |asked| run.addArgs(&.{ if (asked.terminal) "--ssh-tty" else "--ssh", asked.command, "--ssh-says", asked.says });
    }

    // the recovery: the recovery image on the kernel's recovery variant, with the same key
    if (s.areas.contains(.recovery)) {
        const image = root.image(b, recovery.description(b, s.recovery), public);
        start(b, run, &groups, recovery.kernel_variant, image, recovery_s, "the area recovery");
        run.addArgs(&.{ "--area", "recovery" });
        for (root_says) |text| run.addArgs(&.{ "--says", text });
        for (recovery_restarted_says) |text| run.addArgs(&.{ "--restarted-says", text });
        for (recovery_off_says) |text| run.addArgs(&.{ "--off-says", text });
        for (recovery_also) |text| run.addArgs(&.{ "--also", text });
        for (root_never) |text| run.addArgs(&.{ "--never", text });
        run.addArg("--ssh-key");
        run.addFileArg(private);
        for (recoveryAsks(b)) |asked| run.addArgs(&.{ "--ssh", asked.command, "--ssh-says", asked.says });
    }

    // the maintenance program, at work on a blank chip, with a hand in the console's shell's place
    const pack_maintenance = b.addRunArtifact(tool(b, "initramfs", "tools/initramfs.zig"));
    const maintenance_initramfs = pack_maintenance.addOutputFileArg("maintenance.cpio");
    pack_maintenance.addPrefixedArtifactArg("init=", s.supervisor);
    pack_maintenance.addPrefixedArtifactArg("usr/bin/maintenance=", s.recovery.maintenance);
    pack_maintenance.addPrefixedArtifactArg("sbin/getty=", maintenance_hand);
    for (recovery.unit_tools, s.recovery.unit_tools) |name, unit_tool| pack_maintenance.addPrefixedArtifactArg(b.fmt("sbin/{s}=", .{name}), unit_tool);
    if (s.areas.contains(.maintenance)) {
        start(b, run, &groups, recovery.kernel_variant, maintenance_initramfs, maintenance_s, "the area maintenance");
        run.addArgs(&.{ "--area", "maintenance", "--picture", "yes", "--ends", "restart", "--switch", "stays-on" });
        for (maintenance_says) |text| run.addArgs(&.{ "--says", text });
        for (maintenance_never) |text| run.addArgs(&.{ "--never", text });
    }

    // the release: two starts on one chip. The layout start, the recovery image on its
    // kernel, lays the `ubi` partition out on a blank chip and writes the system volume made
    // from the utility root with this run's key; then the release kernel, with no RAM root,
    // boots from that chip with the supervisor as its first program
    if (s.areas.contains(.release)) {
        const volume = system.image(b, root.image(b, root.utility(b, s.supervisor, s.deck), public));
        const layout = root.image(b, recovery.description(b, s.recovery), public);
        start(b, run, &groups, recovery.kernel_variant, layout, recovery_s, "the area release, its volumes laid out");
        run.addArgs(&.{ "--area", "release", "--nand", releaseChip(b), "--nand-blank", b.fmt("{d}", .{flash.chip_file_bytes}) });
        for (root_says) |text| run.addArgs(&.{ "--says", text });
        for (recovery_off_says) |text| run.addArgs(&.{ "--off-says", text });
        for (recovery_also) |text| run.addArgs(&.{ "--also", text });
        for (root_never) |text| run.addArgs(&.{ "--never", text });
        run.addArg("--ssh-key");
        run.addFileArg(private);
        run.addArgs(&.{ "--ssh", system_taken, "--ssh-input" });
        run.addFileArg(volume);
        run.addArgs(&.{ "--ssh-says", "taken" });
        run.addArgs(&.{ "--ssh", system_laid_out, "--ssh-says", "3 volumes, the system volume written and read back\ndetached" });

        start(b, run, &groups, "release", null, root_s, "the area release");
        run.addArgs(&.{ "--area", "release", "--nand", releaseChip(b), "--first-program", release_first_program });
        for (root_says) |text| run.addArgs(&.{ "--says", text });
        for (release_off_says) |text| run.addArgs(&.{ "--off-says", text });
        for (boot_also) |text| run.addArgs(&.{ "--also", text });
        for (release_never) |text| run.addArgs(&.{ "--never", text });
        run.addArg("--ssh-key");
        run.addFileArg(private);
        run.addArgs(&.{ "--ssh", release_mounts.command, "--ssh-says", release_mounts.says });
    }

    run_step.dependOn(&run.step);
    compile_step.dependOn(&pack_standby.step);
    compile_step.dependOn(&pack_restart.step);
    compile_step.dependOn(&pack_asked.step);
    compile_step.dependOn(&pack_mode.step);
    compile_step.dependOn(&pack_given_up.step);
    compile_step.dependOn(&pack_kexec.step);
    compile_step.dependOn(&pack_quiet.step);
    compile_step.dependOn(&pack_hung.step);
    compile_step.dependOn(&pack_maintenance.step);
    compile_step.dependOn(&runner.step);
}

/// What a start covers, as its pass line says it: the whole set, or what it was narrowed to.
/// `areas_only` leaves the cases out, for a line about the areas alone.
fn scope(b: *std.Build, s: Suite, whole: bool, areas_only: bool) []const u8 {
    if (whole) return "the whole set";
    var text: std.ArrayList(u8) = .empty;
    if (s.areas.count() != std.enums.values(catalog.Area).len) {
        text.appendSlice(b.allocator, if (s.areas.count() == 1) "only the area" else "only the areas") catch @panic("OOM");
        var first = true;
        var it = s.areas.iterator();
        while (it.next()) |area| {
            text.appendSlice(b.allocator, if (first) " " else ", ") catch @panic("OOM");
            text.appendSlice(b.allocator, @tagName(area)) catch @panic("OOM");
            first = false;
        }
    } else {
        text.appendSlice(b.allocator, "every area") catch @panic("OOM");
    }
    if (!areas_only) for (s.filters) |filter| {
        text.appendSlice(b.allocator, b.fmt(", only the cases whose names hold \"{s}\"", .{filter})) catch @panic("OOM");
    };
    return text.items;
}

/// The runner's word between one start's arguments and the next's.
fn separate(run: *std.Build.Step.Run, groups: *usize) void {
    if (groups.* != 0) run.addArg("--then");
    groups.* += 1;
}

/// The kernel's variant of every start but the recovery's and the release's.
const utility = "utility";

/// One start of the machine on a variant of the kernel and an initramfs: the arguments every
/// start has. What the start is to do follows them.
fn start(b: *std.Build, run: *std.Build.Step.Run, groups: *usize, variant: []const u8, initramfs: ?std.Build.LazyPath, limit_s: u32, covers: []const u8) void {
    separate(run, groups);
    run.addArg("--lock");
    run.addFileArg(b.path("kernel.lock"));
    run.addArgs(&.{ "--variant", variant });
    run.addArgs(&.{ "--xzk", b.pathJoin(&.{ sibling.project(b, "xz-linux"), "xz" }) });
    // the emulator: the build emulator.lock names, out of the emulators' store; or the
    // checkout `-Dzlktr-emu` names
    if (emulatorCheckout(b)) |checkout| {
        run.addArgs(&.{ "--zlktr-emu", b.pathJoin(&.{ checkout, ".venv", "bin", "zlktr-emu" }) });
    } else {
        run.addArg("--emulator-lock");
        run.addFileArg(b.path("emulator.lock"));
        run.addArgs(&.{ "--emulators", sibling.store(b, "emulator") });
    }
    // the kernel's xzk, which the runner asks for the kernel's files, reads the build
    // directory from its environment and nowhere else: the one this build was given
    run.setEnvironmentVariable("ZLKTR_BUILD_DIR", sibling.buildDirectory(b));
    sibling.needs(b, &run.step, sibling.buildDirectory(b));
    run.addArgs(&.{ "--link-hold-us", b.fmt("{d}", .{linkHoldUs(b)}) });
    run.addArgs(&.{ "--runs", sibling.runs(b) });
    // a start with none boots its root from the emulator's NAND
    if (initramfs) |ram_root| {
        run.addArg("--initramfs");
        run.addFileArg(ram_root);
    }
    run.addArgs(&.{ "--limit", b.fmt("{d}", .{limit_s}) });
    run.addArgs(&.{ "--covers", covers });
}

/// How long the emulator holds the mixer's and the jogs' ready lines after each frame, in
/// microseconds: the option `-Dlink-hold-us`, 20,000 by default. On the unit those
/// microcontrollers answer continuously, some 2,200 exchanges a second on the mixer's link
/// and 1,550 to 1,700 on each jog's, and the emulator's models do the same when not held. The kernel's
/// work for them then runs under emulation: on one of origin's 4-core runners the machine does
/// its other work at about half its speed and binaries meet their budgets; on an 8-core
/// development machine it costs about a tenth (the emulator's project's measure, its
/// parity.md). Held 20 ms the machine is as fast on such a runner as with no models of them,
/// and the kernel sees 50 exchanges a second at the most on each of those links: a start so
/// says nothing of them at the unit's rate. `-Dlink-hold-us=0` runs them at the unit's rate.
var link_hold_asked = false;
var link_hold_us: u32 = 20_000;

fn linkHoldUs(b: *std.Build) u32 {
    if (!link_hold_asked) {
        link_hold_us = b.option(u32, "link-hold-us", "How long the emulator holds the mixer's and the jogs' ready lines after each frame, in microseconds (20000; 0 for the unit's rate)") orelse 20_000;
        link_hold_asked = true;
    }
    return link_hold_us;
}

/// Another build of the emulator than the one `emulator.lock` names, when one is asked for:
/// the option `-Dzlktr-emu=PATH`, a checkout of the emulator's project (one it has not tagged,
/// say). Asked of the build once.
var emulator_asked = false;
var emulator_checkout: ?[]const u8 = null;

fn emulatorCheckout(b: *std.Build) ?[]const u8 {
    if (!emulator_asked) {
        emulator_checkout = b.option([]const u8, "zlktr-emu", "A checkout of the emulator to start in place of the build emulator.lock names");
        emulator_asked = true;
    }
    return emulator_checkout;
}

/// The runner's own tests, of how it reads a console: run on the machine the build runs on,
/// where the runner runs.
pub fn runnerTests(b: *std.Build) *std.Build.Step.Compile {
    return b.addTest(.{ .name = "emu_test", .root_module = runnerProgram(b).root_module });
}

/// The runner: a tool of the build, over the board's numbers, since it stands at the far end
/// of the machine's microcontroller links and must agree with the programs about them
/// without being made of one.
fn runnerProgram(b: *std.Build) *std.Build.Step.Compile {
    const runner = tool(b, "emu_test", "tools/emu_test.zig");
    runner.root_module.addImport("board", program_parts.board(b, b.graph.host, .Debug));
    return runner;
}

/// A program of the emulator's machine that is not shipped: built for the deck, over os.
fn program(b: *std.Build, name: []const u8, source: []const u8, os: *std.Build.Module) *std.Build.Step.Compile {
    return b.addExecutable(.{
        .name = name,
        .root_module = b.createModule(.{
            .root_source_file = b.path(source),
            .target = os.resolved_target,
            .optimize = os.optimize,
            .imports = &.{.{ .name = "os", .module = os }},
        }),
    });
}

/// A tool of the build: it runs on the machine the build runs on.
fn tool(b: *std.Build, name: []const u8, source: []const u8) *std.Build.Step.Compile {
    return b.addExecutable(.{
        .name = name,
        .root_module = b.createModule(.{
            .root_source_file = b.path(source),
            .target = b.graph.host,
            .optimize = .Debug,
        }),
    });
}
