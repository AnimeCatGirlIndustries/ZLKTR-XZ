# zlktr-xz: instructions for a session working here

Our own software for the Pioneer DJ XDJ-XZ: the deck program, the supervisor and the
recovery tools, each under `src/<program>/`. It takes over `../xzii`, which is wound down
and kept as the read-only record. The move is a migration with a refactor: a piece moves
here at a time, restructured as it arrives. What was found in xzii, the target layout, the
decisions and the work streams as they were on 2026-11-22 are in
[docs/takeover/inventory.md](docs/takeover/inventory.md), frozen as that record. What stands
now is in [docs/takeover/state.md](docs/takeover/state.md); Colin's decisions are in
[docs/takeover/decisions.md](docs/takeover/decisions.md); what each component does is its
spec under `docs/components/<component>/spec/`.

## The stack, to confirm before acting

| Question | Claim | How to confirm |
|---|---|---|
| Who am I | one session among several; the coordinator is the session named `zlktr-xz` | `ListAgents` |
| Repository and checkout | the main checkout is `/Volumes/PMD/Projects/zlktr-xz`, on `main`, and belongs to the coordinator; every other session works in its own worktree under `.claude/worktrees/` on a branch | `git rev-parse --show-toplevel --abbrev-ref HEAD` |
| Language | Zig 0.17.1 (`~/.local/bin/zig`); Python through uv only | `zig version` |
| Shared library | `../zlktr-core`, found by `zbuild/core.zig`: `-Dzlktr-core=PATH`, by default beside the main checkout | `zig build` |
| Exclusive resources | none yet. The emulator and the unit, when a stream needs them, are leases of `xzii-services` (`xs lease`), as xzii's `AGENTS.md` describes | `xs lease status` |

## Before a change is handed over

```sh
zig build fmt
zig build                              # everything and every suite compiled, for Linux here and for the deck
zig build test                         # the pure and system suites, in a Linux container, and the decoders against the reference encoders' files (needs Docker and, the first time, the network); seconds
XZII_HOLDER='<your session>' zig build test-deck   # on the emulator's machine: the areas the change touches (below)
```

The programs are Linux only (Colin, 2026-11-22): no path for another system, no `is_linux`
branch, no skipped test. A test is `pure` (beside its code), `system` (`tests/system/`, needs
a real kernel) or `machine` (`tests/machine/`, the emulator only); the kind is decided by
where the file is, and the catalog is `zbuild/tests.zig`.

`test-deck` is the one way a test built for the deck runs: on xz-emu's 32-bit machine, taking
one place of the `emulator` lease for a few seconds a start. It is run when asked, never as
part of `test` or the default build. Its kernel is the one `kernel.lock` names. The whole
set is five starts, one after the other: every test binary; the boot (the supervisor as
the machine's first program, with the deck program, to its switch-off); the restart's two
(the same with the switch back on while the program is stopped, which the kernel ends by
restarting the machine; and a restart asked by SIGTERM to the supervisor, the switch never
moved); and the root (the utility root image as the unit boots it: its
address by DHCP, and what the packaging project's tools read of it asked over SSH). A
start that fails does not keep the next from running. The root's start makes its image,
which needs Docker and, the first time, the network; so does the tests' start when the
area `drive` is in it, for the stick's image (`zbuild/stick.zig`; `zig build stick` makes
it alone) and for the check of a stick's volume at the run's end.

`-Dtest-area=AREA`, as many as wanted, narrows it to the binaries of those areas (`os`,
`board`, `deck`, `supervisor`, `links`, `far`, `drive`, `display`) and to the starts `boot`, `restart` and `root`
when they are among them; it
is the same step, runner and init, and the pass line says what was run, so a narrowed run
never reads as the whole set. A failure prints the command that runs it again alone, with
its area and, when it can, the case: run that, not the whole set, while fixing it.
`-Dtest-filter=TEXT` narrows to the cases whose names hold TEXT.

A test binary has a budget, the seconds it may take on the emulator, stated in its spec: the
tests' init ends one still running at its budget (`timeout=`), which is a failure of that
binary, and runs the next. Set a budget to a few times what the binary takes there, and
make a test cheaper before raising one: every second is a second of a place of the lease.

A failure on the emulator is one of two kinds, and the runner says which. A finding (a
binary's status, signal or timeout, a line never said, a panic, a reset) is ours and is
never tried again: a test that fails one time in ten is a broken test. A machine that was
not there to test (the emulator did not start it, a far end or the monitor could not be
reached, it ended before its first program) ran nothing of ours: the start is made once
more, the pass line says so, the fallen start's directory is kept, and a line is added to
`<projects>/.run/zlktr-xz/fell-over.log`. Twice running is status 69. Several in a day are a
finding about the emulator or the host, for the coordinator to take to their owners.

### What a change needs before it is merged

What changed decides it. Nobody runs the emulator for a change that is pure, and nobody
leaves it out for one a deck thread, the supervisor or the kernel meets.

| What changed | At hand-over, by the session | At the merge, by the coordinator |
|---|---|---|
| Documents only | nothing | nothing |
| Pure code: no kernel call, its tests beside it | `fmt`, `build`, `test` | `fmt`, `build`, `test`, and its area on the emulator once, for the 32-bit build |
| Code a deck thread or the supervisor runs; a system or a machine test | `fmt`, `build`, `test`, and the areas it touches on the emulator | the same |
| The supervisor's plan or its loop | the above and the area `boot` | the same |
| The supervisor's stop (`stop.zig`, and what `turn.zig` does to power off) | the above and the areas `boot` and `restart` | the same |
| `src/os/`, `src/board/`, the runner (`tools/emu_test.zig`), the build (`build.zig`, `zbuild/`), `tests/emulator/` | `fmt`, `build`, `test`, and the areas of what was changed and added, named in the hand-over | the whole `test-deck` |
| The root image: `zbuild/root.zig`, `image/`, `tools/root_image.zig` | `fmt`, `build`, `test`, the area `root`, and `zig build root` once | the same |
| `kernel.lock` | moved by the coordinator alone | the whole `test-deck`, which has the area `restart` for what the kernel does when a power-off leaves the supply on |

The session runs its areas once and gives the pass lines in its hand-over; the coordinator
runs them on the merged tree. The whole set is the coordinator's alone, one at a time
(2026-11-23): with several sessions each running it the host was loaded past what the
emulator's time can stand, and budgets were met that a quiet host passes in a quarter of
them. Branches that are waiting are gathered and checked together, and `main` moves only to
a tree that passed. The emulator's time is the host's: a budget met while the host's load
(`uptime`, the first figure) is above 12 says nothing of the test; it is run again narrowed
when the host is quieter, and the hand-over says both runs. A deliberate break of a new test, to see it bite, is run
narrowed to its area and its case.

| Path | Areas |
|---|---|
| `src/os/`, `src/board/` | all: both programs are made of them |
| `src/deck/app/`, `src/deck/timing/`, `src/deck/config.zig`, any other pure part of `src/deck/` | `deck` |
| `src/deck/audio/` | `deck`: its machine cases, on the card, are in the area's `deck-machine` |
| `src/draw/` | `deck`: the drawing library, pure, a module of its own |
| `src/deck/links/` | `deck`, `links`, `far` |
| `src/deck/jog/` | `deck`, `links`, `far`: the jog's reply and its tracker, read on the deck's thread from its jog's link |
| `src/deck/files/`, `src/deck/disk/`, `src/deck/threads/` | `deck`, `drive`, `supervisor`, `boot`, `root`: the disk thread, which the program starts, is made of them |
| `src/deck/arena/`, `src/deck/codec/`, `src/deck/waveform/` | `deck`, `drive`: pure, and what the disk thread's loader makes a track's pages and its overview with |
| `src/deck/net/` | `deck`, `supervisor`, `boot`, `root`: the network thread, which the program starts, is made of it; its system test is in the area `deck` |
| `src/probes/` | the areas of what a probe opens: `src/probes/links-chart/` is `links`, `far` |
| `src/deck/display/` | `deck`, `display` |
| `src/supervisor/` | `supervisor`, `boot`, `root` |
| `src/deck/main.zig`, `src/deck/app/lifecycle.zig` | `deck`, `supervisor`, `boot`, `root`: the program the supervisor's tests and starts run |
| `src/measure/` | `deck`: the measuring program, which `tests/machine/measure/` starts whole |
| `image/`, `zbuild/root.zig`, `tools/root_image.zig` | `root` |
| `zbuild/stick.zig`, `tools/stick_image.zig` | `drive` |
| `tests/system/<area>/`, `tests/machine/<area>/` | that area (`tests/machine/far/` is `far`, `tests/machine/drive/` is `drive`, `tests/machine/measure/` and `tests/machine/deck/` are `deck`, `tests/machine/display/` is `display`) |
| `tools/emu_test.zig`, `tools/initramfs.zig`, `tests/emulator/`, `zbuild/`, `build.zig`, `kernel.lock` | all |
| `vendor/minimp3/` | `deck`, `drive`: the MP3 decoder, compiled into the deck's library; and `codec-encoded` |
| `tools/mdns_vectors.py` | none: run by hand (`uv run tools/mdns_vectors.py src/deck/net/testdata/mdns.txt`) to make the mDNS codec's vectors with python-zeroconf; the vectors are read by `src/deck/net/`'s pure tests |
| `tests/encoded/`, `tools/tones.zig`, `tools/tone_wav.zig` | none on the emulator: the decoders against the reference encoders' files, run by `zig build test` alone (`codec-encoded`, zbuild/encoded.zig) |

`kernel.lock` moves only to a key the kernel's session has handed over by its own message
for that key (what it holds, what ran on it, what is unproven): a key can be in the store
and still be a trial. Another project naming a key is not that hand-over.

A new test binary is a spec in `zbuild/tests.zig` and states its area and its budget; a new directory of
the tree gets a row here in the change that adds it.

The lease has two places and other projects use them, sometimes for hours. A start that
finds none free queues for one, first come first served, and says so at once with the
holders named; after 120 s without one it is refused (status 75, the holders named).
`-Demulator-wait=SECONDS` sets the wait, and 0 is refused at once.

### The root image

`zig build root` makes the utility root image, `zig-out/root/utility/initramfs.cpio.gz`
with its `manifest.json`, and `zig build root-publish` copies both to the root store under
the image's SHA-256, where the packaging project reads it; what is in the image is the one
description in `zbuild/root.zig`. Neither is part of `zig build` or `zig build test`: they
need Docker and the network. SSH is by key only: the keys are `.env/authorized_keys` in the
main checkout, which is ignored and never tracked, printed or copied into a tracked path
(`-Droot-keys=PATH` names another file); without the file the step stops. Publishing an
image is the coordinator's.

## How work reaches main

1. A stream's session works on a branch cut from `main`, in its own worktree.
2. Stage by path. Never `git add -A` or `commit -a`, never `git stash pop`, never write
   into another checkout's working tree.
3. Hand the branch to the coordinator by message: what it holds, what ran with exit
   statuses, what did not run, what is unproven on the unit. The coordinator reviews, runs
   the checks and merges; nobody else commits on `main`. A branch that passes review and
   the checks is merged without asking Colin (his word, 2026-11-22).
4. Nothing is written in another project's tree, xzii's included. A change another project
   needs is asked of its owner by message.

## How a piece moves from xzii

- One piece at a time, small enough to review, with its tests. It is rewritten into the
  tree as it stands (`src/<program>/`, each directory a row of the areas' table above), not
  copied into xzii's layout; the inventory's section 9 was the starting proposal.
- **One consistent path through the project.** What only a test calls, every wrapper,
  legacy code and second code path is never carried over (Colin, 2026-11-22). The
  inventory's section 6 lists what is not moved. Code that had no caller in xzii's running
  program moves with the change that calls it, not before; a bottom layer the program did
  run may land ahead of the pieces above it.
- What `zlktr-core` holds is imported, never brought over as a copy. A piece core is to
  take moves there first, through core's session.
- A finding of core's review (R1 to R30) that touches the piece is done as the piece moves;
  the hand-over names which.
- xzii's engine (`engine/lane.zig`, `engine/machine.zig`) is not moved: the deck's block is
  built here (`src/deck/engine/block.zig`), and the deck's state is designed here in the
  shape of core's review (R4, R15, R16, R20, R23, R24), by the session Colin gave it to.
- A published number (an exit status, a counter's value, a stored enum's case) is retired,
  never renumbered.
- A name the inventory's section 7 lists as colliding takes its proposed name as it moves.

## Test data and the program's numbers (Colin, 2026-11-22)

- A test's bytes are made in the test, with the field under test named, so the test says
  what it is for ("the power controller's reply with the switch byte off"). A direct copy of
  what was captured from the unit is not a fixture. Where a capture is the only honest
  witness that our reading of the hardware is right, one captured sample at most, with what
  it is and why it is there.
- Bytes the stock software sends on a link that are not yet understood (the idle frames, the
  jog display's frames) may be sent as named constants, each labelled copied and not
  understood, until a capture explains them (Colin, 2026-11-24: "Yes, labelled as copied";
  decisions.md). Each is replaced by named fields as its meaning is found. No other copy of
  the deck's software or storage is committed.
- The deck's numbers live in `src/deck/config.zig`, each with its source, and code reads them
  there. A type takes its sizes as a compile-time parameter only where its tests need to
  make it at another size; the program's one instance still takes its values from config.

## Never in a commit or a message

The unit's Ethernet address or serial number, or any host's address. Anything taken from a
deck's own software or storage, but for the labelled link constants above. A model's name.

What is kept but never checked in (vendor manuals and firmware, the unit's identity and
flash backups, captures and logs from sittings) is in `../xz-vault`, organized and indexed
by its own `README.md`. A document here points to a file there by path and says what it
shows; it never quotes an identity value. Evidence for a finding goes there, the finding
itself is written here.

## Specs and decisions

What Colin decided is recorded once, in [docs/takeover/decisions.md](docs/takeover/decisions.md),
with his words, the date and how they reached us; a spec or plan cites the decision there and
does not restate it in other words. Each component has one spec, under
`docs/components/<component>/spec/`, and it says what is built; a plan under `notes/` is how
it was reached.

- Behaviour Colin will feel at the unit (the wheel, the knobs, the screen, what is heard) is
  specified, and the spec read by him, before it is built.
- A hand-over names every line of a spec or a decision its change alters. A change that
  reverses a spec or a decision goes to Colin before it is built; passing tests do not make
  it his.
- An answer that reaches a session through another session is recorded as relayed, by whom,
  and unconfirmed until his own words are found. An option he picked without words is
  recorded as that, never paraphrased into a quote.
- A default a session or the coordinator chose is listed in decisions.md as not his, with who
  chose it. Nothing is built on a proposal he has not answered without its being listed
  there as built on a proposal, and told to him.

## How a session talks and acts

- Answer first. A blocker is one line: what blocks the step and what unblocks it.
- What Colin has decided is not asked again, and is not reported back as his to decide.
- A workaround is a reason to stop and ask Colin whether there is a direct way.
- A fact is written in one place and linked from the others; documents say what is true now.
- Scratch goes in the worktree's untracked `.tmp/`.
