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
`zig build test-deck` (three starts on xz-emu's machine: 11 test binaries, the supervisor's
boot and switch-off, the restart) all passed on `a113e8e`, the last code merge.

| Stream | State |
|---|---|
| A, build and tests | done: one build over `src/<program>/`, suites by kind and by area, `-Dtest-area` to rerun what failed |
| B, `src/os/` and the thread frame | done |
| H, the supervisor | done as a program booted as PID 1 on the emulator; brings its links up itself. Not started: root images, recovery tools |
| E, timing | the pure part done. Not started: the timing thread, the Link adapter |
| F, links and the control surface's input | done, proven on the emulator from node to far end |
| S, the sinc engine | part A (the kernel and the resampler) done and reviewed. Part B (wiring, the wheel to a speed) not started |
| C, disk and streaming | not started; unblocked on core's side; a brief for its plan was given (below) |
| The engine, audio out, the runtime that joins the threads, scene and display, the 9P link, root images | not started, owned by nobody |

`kernel.lock` is at `4a89c671` (a power-off with the supply left on restarts the machine).

## One branch not merged

`test-budgets` (`04f71a5`, two commits on `a113e8e`; worktree
`.claude/worktrees/bridge-cse_01EgJTEHK6UTrgTTMSnMFVCv`): a time budget for every test
binary, a hung binary ended and the next run, a machine that was not there to test tried
once more and logged to `<projects>/.run/zlktr-xz/fell-over.log`, status 69. Reviewed by
reading. Ran on it: `zig build fmt` 0, `zig build` 0, the runner's own tests, and the whole
`test-deck` 0. **Not run: `zig build test`**, because Docker Desktop went down with the
machine's desktop session at 19:55. To finish: start Docker Desktop, run `zig build test`
and `zig build test-deck` on the branch merged with main, then merge it.

## What was in flight, by session, and where it stopped

| Session | Stopped at |
|---|---|
| Coordinator (the main checkout) | everything merged but `test-budgets`; this file |
| Development (streams A to F, H) | `test-budgets` as above; next was stream C, plan first. Its brief: only what xzii's running program reached moves; the disk thread goes on the thread frame; files at another rate converted to 44,100 Hz by the disk thread with sinc's `resample`; stored positions through core's `units.framesAt`; first runnable thing a WAV on an emulated stick read into the arena and checked by a machine test, with no engine |
| Sinc engine | part A merged. Waiting on Colin: S1's remaining numbers, S2 to S6, S8 |
| Prototype plan | merged; its P0 (a sitting at the unit) is the services session's to schedule |
| Machine setup | stopped, everything of its on main. One change it owed is now nobody's: take the blank NAND image (`blankNand`, `nand_bytes`, the 277 MB written each start) out of `tools/emu_test.zig` once xz-emu makes `--nand` optional on `direct`; the runner must still be able to be given an image, for the identity test. The emulator session announces that build to the coordinator, who gives the change to a session |

## Waiting on other projects

| Project | What |
|---|---|
| xz-emu | the faithful power controller (committed, not built); `--nand` optional on `direct`; a model of the unit's USB hub (two ports, `1-1.1`, `1-1.2`, high speed), asked for by this project. Each is announced with a build id; run our whole `test-deck` on it before relying on it |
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
