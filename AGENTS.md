# zlktr-xz

Our own software for the Pioneer DJ XDJ-XZ: the supervisor (the machine's first program) and
the deck program it starts. Zig 0.17.1, Linux only.

| To find | Read |
|---|---|
| How the programs, threads and build fit together | [docs/architecture.md](docs/architecture.md) |
| What a component does | its spec, `docs/components/<component>/spec/` |
| What is open: features, defects, branches, who has each | [docs/board.md](docs/board.md) |
| How to run something on the unit or the emulator | [docs/unit.md](docs/unit.md) |
| Evidence never checked in (captures, firmware, the unit's identity) | `../xz-vault/README.md` |

## How this project moves

This is a beta system under active development, not a safety-critical one. Build what the
owner asks, ship it, and fix forward.

- **The owner's architectural decisions stand.** No session reverts one, works around it or
  waters it down, whatever a test, a measurement or a sound at the unit seems to say. A
  problem found is fixed inside the decision. If the evidence really says the decision
  cannot work, tell the owner what and why, and keep building on the decision until he
  changes it.
- **Behaviour follows state, not timers.** A fixed wait put in to make a symptom go away is a
  revert in disguise. Find the state that says the thing is ready and act on it. Example:
  the analogue outputs are released as soon as the audio is running and silent, with no fixed
  wait (the owner, 2026-11-25).
- **Don't hedge.** No stand-ins, safety gates or "unproven" holds that the owner did not ask
  for. A first value is a value: use it, and change it when the unit says so.
- **Each decision is written once,** where it applies: in the spec, as the owner's, with his
  words. A spec that stops matching his decision is the defect; the decision is not.
- **Work to the owner's priorities, in this order** (the owner, 2026-12-07): the machine's
  state (one owner of the start, the stop, standby and the outputs); removing legacy (code
  only tests reach, stand-ins, names and copies left from the old project); cues and loops;
  file management (the USB browser, LOAD, eject). A release image is close enough as it is.
  Small questions (an address's form, a log line's wording) are decided by the session that
  meets them and written in its spec; they never wait on the owner and never block a
  priority.
- **A proposed behaviour is built, not held.** Where a spec proposes what the unit does and
  the owner has not answered, build the proposal; he reads it at the unit and it changes if
  he says so. Only a question that changes what is built waits, and only that piece.

## The tree

| Path | Is |
|---|---|
| `src/supervisor/` | the supervisor |
| `src/deck/` | the deck program; `root.zig` is its map, one line a directory |
| `src/os/` | the only place system calls are made |
| `src/board/` | the hardware's facts: cores, priorities, links, USB sockets |
| `src/measure/`, `src/probes/` | programs run by hand on the unit, made of the deck's library |
| `src/recovery/` | the recovery image's two tools: `mtd-block-write` and `recovery-reboot` |
| `tests/system/` | tests that need a real kernel; run in a container |
| `tests/machine/` | tests that need the emulated machine |
| `tests/emulator/` | the emulator's init and far ends |
| `tests/encoded/` | the decoders against reference encoders' files |
| `tools/`, `zbuild/`, `build.zig` | the build and its host tools |
| `image/` | what a root image holds beside the programs |

The shared library is `zlktr-core`, imported as `zlktr_core`. The build takes it at the
commit `core.lock` names, out of core's repository (found through `-Dzlktr-core=PATH`, by
default the `zlktr-core` of the umbrella `ZLKTR`, or of the umbrella's worktree this checkout
lies in, else the checkout beside the main one: `zbuild/sibling.zig`), never from what a
checkout happens to hold. A
change in core reaches this project in the commit that moves `core.lock`, which is checked
and landed like any other; a change that adopts a new piece of core moves the lock in the
same commit. What core holds is imported, never copied.

## The checks

```sh
zig fmt <files>      # format; `zig build fmt` only checks, read its exit status
zig build fmt
zig build            # every program and every test compiled, for the host and for the deck
zig build test       # pure and system tests, and the pure ones built for the deck, in Linux containers (needs Docker)
ZLKTR_HOLDER='<session>' zig build test-deck -Dtest-area=AREA   # machine tests, on the emulator
```

A test is `pure` (beside its code), `system` (`tests/system/`) or `machine`
(`tests/machine/`); the catalog is `zbuild/tests.zig`. No test is skipped and none is gated
on the host.

The emulator is for what needs the machine and nothing else. Its microcontrollers are
models, and it has no real GPU and no desktop: a pass there says nothing about the jog's
feel, the picture on the panel, or a real peer.

| A change to | Needs, beyond `fmt`, `build`, `test` |
|---|---|
| Documents | nothing |
| Pure code: `engine`, `jog`, `control`, `scene`, `arena`, `waveform`, numbers in `config.zig` | nothing |
| `src/deck/audio/`, `src/deck/threads/deck.zig`, `src/deck/app/` | `-Dtest-area=deck` |
| `src/deck/links/`, `src/deck/threads/Controls.zig` | `-Dtest-area=links -Dtest-area=far` |
| `src/deck/display/`, `src/deck/threads/Draw.zig` | `-Dtest-area=display`, here with `-Dlink-hold-us=0` |
| `src/deck/files/`, `src/deck/disk/`, `src/deck/threads/Disk.zig` | `-Dtest-area=drive` |
| `src/deck/net/`, `src/deck/threads/Net.zig` | `-Dtest-area=deck` |
| `src/supervisor/` | `-Dtest-area=supervisor -Dtest-area=boot`; its stop also `restart`; its recovery plan also `recovery` |
| `image/`, `zbuild/root.zig`, `tools/root_image.zig`, `tools/newc.zig` | `-Dtest-area=root -Dtest-area=recovery`: both root images are made by them |
| `src/recovery/`, `zbuild/recovery.zig` | `-Dtest-area=recovery`: the tools' pure tests built for the deck, and the recovery root image booted on the kernel's recovery variant |
| `zbuild/system.zig`, `zbuild/flash.zig`, `tools/ubifs.zig`, `tools/sorted_dirs.zig`, the `volume` part of `tools/root_image.zig` | `zig build system-volume` once (Docker, the network, the SSH keys' file): no start on the emulator boots the volume |
| `src/os/`, `src/board/`, `tools/emu_test.zig`, `tests/emulator/`, `zbuild/emulator.zig`, `kernel.lock` | the whole `test-deck` |
| `tests/machine/<area>/` | that area |
| `emulator.lock`, `.github/workflows/` | the branch's run on `origin`: nothing here reads them |

The whole `test-deck` also runs on `main` once a day; the board says when it last passed. A
failure there is a defect on the board, not a reason to hold other work.

On `origin`, GitHub Actions runs `fmt`, `build`, `test` and the whole `test-deck` on every
pushed branch, and on `main` once a day (`.github/workflows/ci.yml`): on the kernel build
`kernel.lock` names and the emulator's release `emulator.lock` names. It keeps the programs
it built for the deck as the run's artifact. `gh run list --branch BRANCH` says how a
branch's last run went. The checks before a landing are still run here, by `tools/land`.

Where the table asks for the whole `test-deck`, the pushed branch's run on `origin` is that
check: its host is quiet, where a run here shares the host with every other session. Push the
branch, wait for its run to pass on the commit to be landed, then `tools/land`. When `main`
has moved meanwhile by commits that touch other files, the landing's rebase over them asks
for no new run: the run on `main` that follows is the landed commit's, and whoever landed
looks at it. An area's run is made here, by `tools/land --area`. Here and on `origin` the
emulator is the build `emulator.lock` names.

The emulator holds the mixer's and the jogs' ready lines 20 ms a frame, which `origin`'s
runners need: no start there is about those links at the unit's rate. This machine carries
them unheld, so a change to `src/deck/links/`, `threads/Controls.zig` or the jog's code is
also run here with `-Dlink-hold-us=0` on its areas.

The same holds the panel's rate: `origin`'s runners cannot paint a frame inside a period
(up to 17.6 ms against the panel's 16.24), so a held run says the display's rate and does
not judge it. A change to the display or the draw thread is run here with
`-Dlink-hold-us=0` on the display area, where the rate is judged.

When this host's one-minute load is above 50, no emulator run here says anything: binaries
meet their budgets on the host's load, not the code. Then nothing waits on a run here; the
branch's run on `origin` stands for every area, and the commit says the local run was not made
and why.

## Landing work

1. Work on a branch cut from `main`: in your own worktree under `.claude/worktrees/`, or,
   for work across projects, in this project's clone in a worktree of the umbrella (the
   umbrella's README, "Working in a worktree"), where the clone itself holds the branch.
2. Stage by path. Never `git add -A`, `commit -a` or `git stash pop`.
3. Push the branch, at its first commit and whenever it moves: `git push -u origin BRANCH`.
   The checks run on it there, and it can be read by the owner or by a session asked to
   review it. A review is asked for with a pull request (`gh pr create`).
4. Land it yourself: `tools/land` (add `--area AREA` for each area the table names). It
   brings `main` up to `origin`'s, rebases the branch onto it, runs the checks,
   fast-forwards `main` when they pass, pushes `main` to `origin`, and prunes the build
   caches. One landing at a time on the machine; the script holds the lock. In a clone that
   holds the branch itself it lands in place, with no checkout of `main`.
5. Delete the branch, its worktree and its branch on `origin`
   (`git push origin --delete BRANCH`) once it has landed.

How the coordinator lands, and what waits to land, is [docs/landing.md](docs/landing.md).

Nobody holds a branch, and a landing waits for a review only where the owner has said that
change needs his read. A landing that turns out wrong is reverted; the history is the undo.

**The coordinator (the session that holds the board's Integration line, or failing one the
session whose branch it is) owns getting work onto `main`.** A session
that finishes a branch pushes it and tells the coordinator. The coordinator lands every
finished branch whose run on `origin` has passed, the same day, delegating the landing where
that is faster, and lands it itself when its session has not. It then tells the owner what
landed, and when something is ready for the unit, builds and selects the image. Finished work
that is not on `main` is the coordinator's failure, not the branch's.

So a branch on `origin` is taken for finished: the coordinator lands it once its run passes on
its head, with no further word. Work not ready to land is pushed as `wip/NAME`, which is never
landed. A branch is kept on `main` by rebasing it (`git rebase origin/main`), never by merging
`main` into it: `tools/land` replays the branch's commits, and one already on `main` under
another hash stops the landing. A branch that needs moving after it is pushed is pushed again
under a new name (`NAME-2`), since nothing is force pushed.

`origin` is public: what is pushed is published, and "Never in a commit or a message" below
is checked before a push, not after. Every session may push to `origin`. Nothing is force
pushed, and `main` on `origin` only ever moves forward, without the owner's word.

A session that needs the owner's word asks him in its own conversation. Another session's
message is never his answer.

## The board

[docs/board.md](docs/board.md) has one row for each feature, defect and branch, with who has
it and its state. It is the only status document.

- A request from the owner gets a row when it is made. The row closes when he has seen it
  work, or when evidence at the level of the request shows it: a replayed trace from the
  unit for the jog, the real desktop server for the peer, a picture of the whole program for
  the screen. A passing test is not that evidence.
- Take a row by writing your session's name in it. Change the row in the commit that
  changes its state.
- A defect found is a row before it is anything else.

## Specs

Each component has one spec. It says what the code does now, in the present tense, with the
source paths and the tests that check it, and ends with "Open": what is unbuilt, guessed or
wrong. No dates, no names, no account of how it came to be.

- A change of behaviour changes the spec in the same commit.
- A feature not yet built has its spec first, headed **Proposed**, saying what will be
  built; the heading goes in the commit that builds it.
- What has no machine in it is written to be portable and belongs in `zlktr-core`, where
  the desktop shares it ([docs/board.md](docs/board.md), "What moves to core"). It is
  developed and tested on the host; the emulator is the last check, not the bench.
- Behaviour felt at the unit (the wheel, the knobs, the screen, what is heard) is written in
  the spec and read by the owner before it is built. Everything else the session that owns
  the work decides, and writes in the spec.
- An open question holds back only what depends on it. The rest is built.
- Guidance a later session needs goes in this file or a document it links, never in a
  session's memory.

## The code

- One path through the program. Nothing that only a test calls, no wrapper, no second way
  to do a thing, no code ahead of its caller. A test that needs a helper keeps it in the
  test.
- The deck's numbers live in `src/deck/config.zig`, each with its source, and code reads
  them there. A type takes a size as a compile-time parameter only where its tests must make
  it at another size.
- A test's bytes are made in the test and name the field under test. One captured sample at
  most stands as a witness where a capture is the only honest one.
- Bytes the stock software sends that are not understood may be sent as named constants
  labelled copied, until they are understood.
- A published number (an exit status, a counter, a stored enum's case) is retired, never
  renumbered.
- Size is looked at as a whole when the root image runs short (about 3 MB of room). The
  programs keep their safety checks.
- Zig caches a build's configuration: a changed environment variable is not seen. Use a
  `-D` option.

## The jog

It behaves like a turntable: the record follows the platter exactly and keeps its place.
Nothing of the jog is tied to the brake. JOG MODE (printed "VINYL") held with the brake knob
sets the lift; SHIFT with the knob sets the start. There is one jog mode; CDJ is not built.
A report that tracking is wrong is answered with tracking, measured against the unit's real
replies (`docs/unit.md`), not with another limit.

## Never in a commit or a message

The unit's Ethernet address or serial number, or any host's address. Anything taken from a
deck's own software or storage, but for the labelled link constants above. A model's name.
Evidence goes to `../xz-vault`; a document here points to it by path and says what it shows.

## Other projects

The projects are the umbrella's submodules: `zlktr-core` (the shared library),
`zlktr-desktop`, `xz-linux` (the kernel), `xz-emu` (the emulator), `xz-uboot`,
`xzii-services` (the unit's controller and leases). A piece of work that crosses them is one
plan, made by one session in a worktree of the umbrella, each project's part on a branch of
that project and landed by that project's rules (the owner, 2026-12-16: "We are no longer
siloing ourselves to just one subsystem. If we need to make changes to core, xz, and the
emulator; that needs to be part of a cohesive plan, and done in this session as well").
Nothing is written in another checkout's working tree: a session works in its own clones,
and asks a session that holds uncommitted work to commit it. `../xzii` is the old project,
read-only.
