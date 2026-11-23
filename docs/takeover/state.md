# Where zlktr-xz stands: for whoever picks it up

Written 2026-11-22 before the development machine was restarted and its sessions archived
(Colin's word). Everything a successor needs is on `main` or named here; nothing lives only
in a conversation. `main` at the time of writing is the commit that adds this file.

## Read first

| For | Read |
|---|---|
| The rules | [AGENTS.md](../../AGENTS.md): how work reaches main, what a change needs before it is merged, test data, config |
| What xzii was, the target layout, every decision (1 to 21) and each stream's state | [inventory.md](inventory.md) |
| What xzii's positions left, and what is unproven on the unit | [ledger.md](ledger.md) |
| The prototype Colin wants, its findings, steps and his answers | [../components/deck/notes/prototype-plan.md](../components/deck/notes/prototype-plan.md) |
| The sinc engine: plan and spec | [../components/deck/notes/sinc-plan.md](../components/deck/notes/sinc-plan.md), [../components/deck/spec/sinc.md](../components/deck/spec/sinc.md) |
| What stayed in xzii and what brings it back | `src/deck/timing/NOT-MOVED.md`, `src/deck/links/NOT-MOVED.md` |

## What is on main and works

`zig build`, `zig build test` (in a Linux container; needs Docker Desktop running) and
`zig build test-deck` (four starts on xz-emu's machine: 11 test binaries, the supervisor's
boot and switch-off, the restart, the root image) all pass on main as of the merge of `runner-no-nand`.

| Stream | State |
|---|---|
| A, build and tests | done: one build over `src/<program>/`, suites by kind and by area, `-Dtest-area` to rerun what failed |
| B, `src/os/` and the thread frame | done |
| H, the supervisor and the root | the supervisor done; the deck program has its lifecycle (started, a beat a second, a requested stop ending 0; nothing else yet); a utility root image is built as data (`zig build root`, `zbuild/root.zig`: pinned Alpine packages, our two programs, the owner's key from the untracked `.env/authorized_keys`), booted on the emulator and asked over SSH (the area `root`), and published to `/Volumes/PMD/build/root/<sha256>/` for xzii-services to package as a FIT (`zig build root-publish`). The first published: `b9f1d2b6…` from `7ac4f92`. Not started: the release and recovery roots, the recovery tools |
| E, timing | the pure part done. Not started: the timing thread, the Link adapter |
| F, links and the control surface's input | done, proven on the emulator from node to far end |
| S, the sinc engine | part A (the kernel and the resampler) done and reviewed. Part B (wiring, the wheel to a speed) not started |
| C, disk and streaming | not started; unblocked on core's side; a brief for its plan was given (below) |
| The engine, audio out, the runtime that joins the threads, scene and display, the 9P link, root images | not started, owned by nobody |

`kernel.lock` is at `a24a39f1` (xz-linux `d798e81d`): a power-off with the supply left on restarts the machine, and the emulator's tree has the deck's USB-A hub on. xz-emu's build in place is QEMU `e412e597c3ca`, with the hub's model: a device plugged over the monitor with bus `usb-bus.1` and port `1.1` or `1.2` appears as `1-1.1` or `1-1.2` at high speed, a stick and a MIDI device together. The whole set passes on both.

## Nothing is unmerged

As of 2026-11-22, after the restart: `test-budgets` (a time budget a test binary, a hung one
ended and the next run, a machine that was not there to test tried once and logged) and
`runner-no-nand` (the runner gives the machine no NAND image) are merged, each with
`zig build fmt`, `zig build`, `zig build test` and the whole `zig build test-deck` passing on
the merged tree, on xz-emu's QEMU `ef945dfdee3b` (the faithful power controller). No
development session of this project is running.

## What was in flight, by session, and where it stopped

| Session | Stopped at |
|---|---|
| Coordinator (the main checkout) | everything merged; this file |
| Development (streams A to F, H) | archived; all of its work is merged. Next was stream C, plan first. Its brief: only what xzii's running program reached moves; the disk thread goes on the thread frame; files at another rate converted to 44,100 Hz by the disk thread with sinc's `resample`; stored positions through core's `units.framesAt`; first runnable thing a WAV on an emulated stick read into the arena and checked by a machine test, with no engine |
| Sinc engine | part A merged. Waiting on Colin: S1's remaining numbers, S2 to S6, S8 |
| Prototype plan | merged; its P0 (a sitting at the unit) is the services session's to schedule |
| Machine setup | done: the runner's blank NAND image is gone (`runner-no-nand`, merged). Nothing owed |

## Waiting on other projects

| Project | What |
|---|---|
| xz-emu | done and in place: the faithful power controller (QEMU `ef945dfdee3b`) and `--nand` optional on `direct`. The hub's model is in place too (above). A third lease place is on trial, to be measured by the emulator session before anyone counts on it |
| xz-uboot | `xzboot nand-image --out IMG [--env name=value]`, written, landing with its batch: for the test that the supervisor finds and applies an identity. Its campaigns will lease a place a machine start from the next one |
| zlktr-core | the schema module (the database); distinct unit types (R9) in one commit, announced before it lands since signatures change. This project answers for the deck in core's shared specs (`docs/review-shared-specs.md` there) |
| xzii-services | the capture sitting under the stock software (PLAY, CUE, a jog's touch, LOAD and the browse press have no charted bytes): needs the stock capture image rebuilt, one emulator boot, then Colin at the unit |
| xz-linux | nothing in flight; a kernel change reaches us as a lock bump with the whole `test-deck` |

## What audio out is written against

From the kernel's audio session, 2026-11-22, for whoever takes audio out (the prototype
plan's P2; unowned). The authority is xz-linux `xz/docs/audio/spec/README.md` ("The card",
"A link whose clock has stopped", "The wake from the device"); the kernel `kernel.lock`
names has all of it.

- The card is found by its id, `ALPHATHETAD810`, never by number. Device 0 is deck 1's
  playback; device 1 is deck 2's playback and the DSP's record output as capture. 44,100 Hz,
  S24_LE (a 32-bit word holding 24 bits; a captured word's top byte is zero, so the sign is
  bit 23), 2 channels, and nothing else: anything else is refused at `hw_params`. Any period
  from 8 frames, at least 2 a buffer; the pointer moves once a period; time stamps are
  CLOCK_MONOTONIC.
- Faults the program handles: an underrun is EPIPE and PREPARE recovers. A link whose clock
  has stopped is the driver's to say: after 8 periods with no period interrupt the stream is
  SUSPENDED, poll gives POLLERR, a write gives ESTRPIPE, PREPARE brings it back, and it is
  suspended again 8 periods later while the clock is away. The deck has no time-out of its
  own on the wait. xzii's program did this and it was shown on the unit (xzii
  `docs/components/deck/spec/audio.md`, Faults and "On the unit").
- On the emulator: the machine has the real card (the SSIs, the audio mux and SDMA
  modelled), so frames can be counted at the far end; the QMP properties `clock-1` and
  `clock-2` on `/machine/sound` stop and restart a link's clock.
- The audio interrupt is on core 3, above the deck threads, placed by the supervisor at its
  start (`src/board/`, `src/supervisor/`).

## The image on its way to the unit

Colin's priority (2026-11-22, relayed by the kernel's session): a new zlktr FIT image,
booted, with the application's lifecycle in place and no graphics. The root is published
(above). Next, not ours: xzii-services packages it with kernel `a24a39f1` utility as
`zlktr-utility-emu-<id>` and `zlktr-utility-<id>`, boots the first on the emulator through
the loader's route, records a check, and selects the second for the unit's TFTP boot on
Colin's word; he power-cycles; the present image stays in the catalog. Unproven until
then: this exact image booted anywhere; DHCP on the unit's own Ethernet controller; the
hostname on the wire; `xs load` and `xs deck` against it.

Known and left: the supervisor's emulator plan still passes `--tone` to the deck program,
which reads no arguments (it goes, or comes back with the audio work); the build reads
zlktr-core's working tree live, so a half-finished edit there can break a build here for a
moment.

## Waiting on Colin

| Question | Where it is written |
|---|---|
| How long a hung deck program may hang before the machine resets (70.4 s measured; a short watchdog period would make it about 15 s) | inventory, decision 15 |
| Whether DHCP becomes the supervisor's own client or stays the `udhcpc` service it starts | inventory, decision 14 |
| Whether the four idle frames the program writes at a link's open, copied from what the stock software sent, may stay (their known parts are labelled; the rest cannot be made from names) | `src/deck/links/idle_frames.zig` |
| What "build images" he wants streamlined: the unit's root images, or the containers used to build and test | not written elsewhere |
| How many sessions on the unowned work (runtime and audio out; the engine; scene and display; control) | prototype plan, Steps |
| The library's first form | prototype plan, Q2; he is taking it to a session of its own |
| Whether xzii's built-ahead features move ahead of their callers (they do not, today) | AGENTS.md, How a piece moves |
| The Zig compiler fault: filed by him, or by a session from which account | [zig-strip-inline-issue-draft.md](zig-strip-inline-issue-draft.md), not posted |
| The sinc engine's S1 to S6, S8; the mixer's settings frozen in its idle frame | sinc plan; `idle_frames.zig` |

## The development machine

On 2026-11-22 at 19:55 the desktop session ended and Docker Desktop with it; the directory
service was failing (`id colin`: no such user), which refused ssh, so nothing reached the
unit. Colin restarts the machine. After it: Docker Desktop must be running for
`zig build test`; `xs lease status` should show the emulator free before a `test-deck`.
