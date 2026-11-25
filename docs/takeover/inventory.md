# Takeover inventory: xzii to zlktr-xz

> **Frozen: the record of 2026-11-22.** This is what was found in xzii and proposed when the
> move began; it is not kept current and is not a source for what to build. Where it says
> "not started", "untouched" or "waits for Colin", that was true on 2026-11-22. Its
> decisions (section 10) are carried into [decisions.md](decisions.md), which is the record;
> the tree as built is described by the specs under `docs/components/`, and what stands now
> by [state.md](state.md). Section 6 (what is not moved) and section 7 (names) remain the
> reference for a piece still to come from xzii.

Everything found in `../xzii` that the move has to carry, change, or leave behind. Compiled
2026-11-22 from xzii `main` at `bfd982e7`, by reading; nothing was built or run. Paths are
relative to `/Volumes/PMD/Projects/xzii` unless they say otherwise.

How to read it:

- **verified** means a `git grep` over `deck/ tests/ zbuild/ build.zig tools/ Makefile` showed it.
  Everything else is a reading by one auditor and carries its file and line so the session
  that picks it up can check it first.
- `R1`..`R30` are zlktr-core's review of xzii. It is not on core's `main`: it lives in core's
  worktree `.claude/worktrees/bridge-cse_01EgJTEEG3qtsJ7DBk8j4Qep/docs/review.md` (with
  `plan.md` and `open.md` O33, O34 beside it). It is not repeated here; section 5 says where
  each item stands.
- Layouts in section 9 are proposals. Nothing here is decided unless it says who decided it.

## 1. What xzii is today

| Part | Where | Size | Goes to |
|---|---|---|---|
| The deck program | `deck/` | about 40,000 lines of Zig, 150 files | zlktr-xz, refactored |
| The supervisor (PID 1) | `supervisor/src/` | 2,435 lines, 12 files, no dependency on `deck/` | zlktr-xz, as a second program |
| Recovery tools | `recovery/{mtd,reboot}.zig` | 222 lines | zlktr-xz beside the supervisor, or xzii-services (`mtd.zig` is plumbing for `xs`) |
| Root images | `images/` | 643 lines | rootfs script, `deck.conf`, `net/` come; `nand/` goes to xz-uboot |
| Python tooling | `tools/` | 1,931 lines | build, docs and check tools come; `tools/bench/` mostly belongs with xzii-services |
| Tests | `tests/` | 6,772 lines, 79 files | split, section 7 |
| Stock-unit capture | `unit_capture/` | 2,175 lines | does not migrate (bench archive or xzii-services) |
| Vendored code | `third_party/` | 17 MB, 747 files | SQLite goes with core's schema module; Link comes, pruned |
| Documents | `docs/` | 52,000 lines counting captures | section 8 |

Sibling projects that already took parts of it: `xz-linux` (kernel, link driver), `xz-emu`
(emulator, launcher), `xz-uboot` (loaders, boot path), `xzii-services` (packaging, delivery,
leases, `xs`), `zlktr-core` (shared library). A good share of what is legacy in xzii is what
those moves left behind.

`zlktr-xz` itself is an untouched `zig init` (package `.zlktr_xz`, `src/main.zig`,
`src/root.zig`, Zig 0.17.1, no dependencies).

## 2. Winding xzii down

Asked of "xzii - Orchestrator" on 2026-11-22; Colin confirmed the wind-down to it directly.
Every position is told: no new claims, nothing more merged, work in flight parked and
committed on its branch, leases released, kept machines stopped. **xzii's `main` is final at
`bfd982e7`.** The ledger per position is still to come. Nothing in xzii was touched from here.

State as measured:

- `main` at `bfd982e7`, clean, no remote, no stash entries.
- 165 local branches, 21 not merged into `main`; about 30 worktrees under
  `.claude/worktrees/`, most locked. All are clean but two (checked after the wind-down): `fe-kernel-fit` (branch `kernel-build-lease`, dead: one deleted path) and `jog-display-capture` (three changed paths, among them `docs/boards/xdj-xz/panel-protocol.md`). The per-position ledger is [ledger.md](ledger.md).
- zlktr-core is **not** imported on `main` (`build.zig.zon` has no dependencies; verified).
  The wiring is on branch `ninep-server` (`5144fdca`).
- The review's bugs R1, R2, R3 are **not** fixed on `main` (R1 verified at
  `deck/model/published.zig:22-27`). The fix is on branch `disk-path-fixes` (`9637ddfa`).

Tasks marked active in `status.toml`:

| Position | Tasks |
|---|---|
| UI/Interaction | `deck.io-thread`, `deck.touch-input`, `deck.view-modes`, `bench.control-map`, `bench.output-map`, `bench.mixer-route` |
| CI/CD | `build.stamps`, `build.pipeline`, `build.images` (the work is in xzii-services since 2026-11-17) |
| Library/Disk Management | `deck.decode-compressed`, `deck.timing-grid` |
| Library Database | `deck.database` |
| Audio/Deck | `deck.direction` |
| Resynthesis | `deck.synth-listen` |
| Mixer | `deck.mixer-thread` |
| Timing | `deck.timing-link-adapter` |

Branches not merged into `main`, with the Orchestrator's verdicts (an owner may correct one
in its report):

| Branch | Owner | Verdict | Holds |
|---|---|---|---|
| `disk-path-fixes` | Library/Disk | reference | R1, R2, R3 fixed (`9637ddfa`) |
| `ninep-server`, `ninep-poc` | 9P Streaming | reference | zlktr-core wired in; the 9P server's thread behind `--remote` |
| `migrate-tags` | Library/Disk | reference | `deck/library/tags.zig` deleted for core's (M2, first piece) |
| `timing-midi-in`, `timing-peers` | Timing | reference | MIDI clock in on USB-A; cases on two machines over the emulator's wire |
| `kernel-no-stock-a` | the kernel session | carry the key | `kernel.lock` at key `02a7a410`, stock loader A gone from the kernel |
| `package-no-format` | Orchestrator | reference | packaging with no format field |
| `outputs-after-ready` | Mixer | a trial | the one-second unmute wait; Colin's listening decides |
| `trial-deck2-own-core` | Audio/Deck | a trial, not for main | layout data for the decks-a-core decision |
| `deck-synth-layer`, `deck-synth-settle` | Resynthesis | reference | its plan deletes them at step 1 |
| `mixer-thread-body` | Mixer | superseded | `MixerThread.zig` gave way to `MixerSource`. Its fix `b84728fe` (a read that gives nothing is the node ended) is already on `main` under another commit: `deck/input/mcu.zig:251-260` (verified) |
| `mcu-fresh-frame-on-main` | Audio/Deck | held | nothing on the unit showed the mixer needs it |
| `fit-handover-try`, `kernel-build-lease`, `stock-base-profile-wip`, `kernel-usb-a-hub`, `mculink-kinds-table`, `bench-flip-readiness`, `review-hardening-plan` | | dead | throwaway, obsolete, or moved to xzii-services and xz-linux |

Also from the Orchestrator, not in the docs or core's review:

- Every merge in xzii conflicted on the generated `docs/status` pages. Generated pages are
  not tracked in zlktr-xz.
- `tools/build/stamps.py` is heavy for what it guards.
- The CI/CD position is archived and holds nothing.
- A known open bug for the move: the recovery image's SSH server goes silent about 3 boots
  in 290 (the loader session's evidence, with Runtime/Supervisor); the emulator session's
  guess is a 132 s outbound time-out in the guest. Stream H takes it.

### What was measured on the emulator during the move

- The emulator's machine models the watchdog (`imx2+ watchdog`, with magic close): armed and
  kicked it stays up; left open and unkicked it resets within the timeout; closed with the
  magic character it is disarmed; closed without it the machine resets about every 2 s. A
  reset boots straight back into the test init, so a second start line on the console is the
  runner's sign of one. The watchdog is therefore proven on the emulator, not left to the unit
  (stream H, kernel `02a7a410`, QEMU `9428c0655582`).

### What each sibling project handed over

Told to this session by each project's own session on 2026-11-22; each project's documents
are the source, and these are the pointers.

| Project | What zlktr-xz starts from |
|---|---|
| xzii-services (`docs/packaging.md`) | Once its removal of stock loader A lands: an `xs package` spec is TOML with `schema = 2` and the keys `profile`, `target`, `kernel_release`, `provenance` and `[inputs.kernel\|dtb\|initrd\|system_map]` (a path and a sha256 each); no `format` key (every package is a FIT) and no `bootargs` key (the command line is the input tree's `/chosen/bootargs`). `xs` is called directly from its `.venv/bin`, never through `uv run` |
| xz-emu (`README.md`) | `xz-emu` with the verbs `build`, `status`, `direct`, `boot`, `stop`; every start under the `emulator` lease (two places, `--sole` for a whole check). QEMU build `9428c0655582` in place (it adds the USB MIDI device's `ways`: `both`, `out`, `in`; build `c4746a022eba` is skipped, it crashed on any plug of that device). Available: the touch controller, a pluggable USB MIDI device, `--wire` (two machines on one wire), `--pcap`, `--sound-rate`. A change to a verb, option, exit status, file or `machine.json` field is told here before it lands. Waiting on our word, both left as they are: the USB-A hub's two ports; removing `direct` once our check starts machines through `boot` |
| xz-linux (`xz/docs`, its `AGENTS.md`) | The kernel to take: key `02a7a410a17d406424d15baea39bbdf54875237d6c9bba2937f0f956392f3dc6`, commit `fb8f02b153b2`: xzii's final kernel with stock loader A's support removed. Variants `release`, `utility`, `recovery`. Its whole emulator check on xzii's parked branch `kernel-no-stock-a`: 400 pass, 0 fail. **The release kernel has never booted anywhere.** Taken from the store at `/Volumes/PMD/build/kernel` by `xzk path` or `xzk require KEY VARIANT`, never by "latest"; a variant must have `CONFIG_IO_URING=y` and `CONFIG_SIGNALFD=y`. Seams: the command line's plan words (`dev`, `emu`, `recovery`, `rdinit=/init`) in the trees' `/chosen/bootargs`, changed on both sides together; the link driver's `/dev/mcu-*` records and ioctls; what the loader hands over. A kernel change reaches us as a lock bump with one passing whole emulator check. Open there: the outputs click when opened within about 5 s of the kernel's start; the link's write side is designed, not built; three kernel tasks for timing |

What this leaves open here: zlktr-xz has no `kernel.lock`, no packaging and no emulator check
yet. xzii's check (`tests/e2e/emulator/`, 47 cases) is frozen with xzii; what replaces it is
stream I's, and until it exists nothing here can prove a kernel bump.

## 3. Components and their dependencies

| Directory | Lines | Owns |
|---|---|---|
| `runtime/` | 5,579 | one module per thread, start and stop order, CLI, counters |
| `stream/` | 4,480 | five jobs: codecs, the arena, read policy, the disk machine, stick writes, waveforms |
| `timing/` | 2,692 | clocks, the coordinator, MIDI, the Link adapter |
| `gfx/` | 2,437 | draw list, font, 2D and 3D stream encoders, etnaviv |
| `ui/` | 2,244 | controller, layout, scene builder, strip maths, palette |
| `engine/` | 2,022 | control vocabulary, the deck machine, lanes, the engine |
| `synth/` + `dsp/` | 2,058 | resynthesis; **not on the program's path** |
| `display/` | 1,823 | KMS, the frame loop, the painter |
| `library/` | 1,825 | tag readers, Serato codecs, the conf codec, SQLite, the database |
| `input/` | 1,135 | MCU link records, control map, idle frames, touch |
| `platform/` | 1,010 | syscalls, io_uring, scheduling, signals, uevent, log, stats |
| `model/` | 976 | points, grid, published, settings, track |
| `audio/` | 762 | the kernel's PCM devices |
| `host/` | 144 | `Mailbox.zig`: `Spsc`, `Latest` |
| probes and measures, loose in `deck/` | about 6,400 | `gfx_probe`, `display_probe`, `panel_probe`, `net_probe`, `ring_probe`, `measure*`, `synth_listen` |
| `config.zig`, `board.zig`, `root.zig`, `main.zig` | 862 | numbers, the board, the module map |

Cycles and upward imports to break:

| Cycle | Evidence |
|---|---|
| model, ui | `model/settings.zig:17,18,21` imports `ui/palette`, `place`, `layout`; `ui/layout.zig:14` imports `model/settings` |
| model, timing | `model/settings.zig:20`, `model/grid.zig:14`; `timing/records.zig:8` |
| model, stream, library | `model/track.zig:5` imports `stream/pcm`; `stream/disk.zig:13-16` imports model and library; `library` imports model |
| library to ui | `library/config_file.zig:120` |
| ui, display | `ui/view.zig:68-69` takes glyph sizes from `display/Painter`; `display/Screen.zig:18-19,283` imports `ui/view` and calls `view.build` |
| display to stream | `display/Painter.zig:32` reads `stream/waveform.Lane` |
| Runtime, Ui | `runtime/Runtime.zig:54` and `runtime/Ui.zig:16,20,144,323` |
| platform upward | `platform/Events.zig:17,26-30` (config, and the UI thread's own sources), `stats.zig:5,14-18`, `sched.zig:7,49` (board) |
| within input | `mcu.zig:21` and `outframe.zig:23`; `controls.zig:13` and `panel.zig:7` |
| within gfx | `viv3d/Stream.zig:7,12-13` borrows `Buffer`, `Reloc`, `Format` from viv2d; `etnaviv/Device.zig:10` imports viv2d |
| types in the wrong layer | `timing/records.zig:98,101` carries fds for runtime loans; `engine/control.zig:176-188` models runtime thread faults |

## 4. Modules that have grown past one job

| File | Lines | Jobs today | Split |
|---|---|---|---|
| `runtime/Disk.zig` | 1,454 | thread loop; stick discovery, mount, eject; config staging and atomic save; publishing waveforms, grids, points; counters. It also spawns its own thread with its own stop and failure atomics and polls with `nanosleep` (`:296-300,346-348,385-392`), against the runtime plan's one frame | thread body, stick, config store, counts; started on `Thread` like every other |
| `stream/` (directory) | 4,480 | codecs (wav, aiff, flac, flac_pages, file, pcm); arena; reservation, schedule, reader; the disk machine with tag reading inside the load; stick and write; waveform and peaks | one directory a job, section 9 |
| `timing/coordinator.zig` | 997 | tempo, tap, transport, master election, Link commit policy, MIDI-in fitting, MIDI-out machine, fault levels, per-deck republish | by concern; `LinkSession`/`LinkCommit` to records |
| `display/Painter.zig` | 833 | atlas layout, CPU waveform rows (`:306-441`), quad batching, budgets | atlas, waveform ring, painter |
| `synth/render.zig` | 818 | renderer, bank, sine table, tests with their own analysis | after the resynthesis plan's deletions |
| `engine/machine.zig`, `engine/lane.zig` | 778, 682 | see R15, R20, R23, R24: waits for Colin's word | |
| `ui/view.zig` | 646 | scene, header text, `positionAt`, a `Sample` fixture | fixture to test support |
| `runtime/Runtime.zig` | 597 | CLI parse, arena reserve and lock, tone generator, dry run, fault text, exit log | options, arena, self-test, start |
| `runtime/TimingThread.zig` | 535 | thread body, Link clock holding, MIDI-out scheduling | |
| `runtime/MixerSource.zig` | 509 | the source, plus `States` bench diagnostics (`:91-140`) | |
| `ui/Controller.zig` | 410 | state machine, screen geometry, panel bindings, tempo curve, levels shadow | areas, bindings; with R21 |
| `input/mcu.zig` | 407 | wire record parse and fd lifecycle, writes, ioctl | pure record, link |
| `runtime/Panel.zig` | 373 | link lifecycle, mixer loan, output mute policy | |
| `runtime/Ui.zig` | 370 | frame loop, stop machine, settings in force, deck fault logging | stop, settings |
| `display/Screen.zig` | 369 | device bring-up and card search, frame loop, timing spans, calls `view.build` | take a built draw list |
| `model/settings.zig` | 356 | value codec and rows built from ui and timing types | codec below, rows registered by their owners |
| `model/grid.zig` | 351 | grid arithmetic and a hand-written seqlock `Table` (`:183-218`) | with R6 and `rt.Published` |
| `timing/records.zig` | 214 | wire types, index maps, settings parsing with hard-coded `usb_a_0`/`usb_a_1` | |
| `display_probe/drawn.zig` | 733 | redoes `Screen`'s path with its own atlas and glyph sizes | fold into a shared harness |
| `supervisor/` | | identity parsing and MAC assignment, network bring-up, audio IRQ placement with its own `audio_cpu`, three dev-only hooks, the recovery profile | one shared board module; network scripts beside it |

## 5. Issues identified in core's review

| Items | Stand | Where the work is done |
|---|---|---|
| R1, R2, R3 (bugs) | unfixed on xzii's `main`; the fix is on its branch `disk-path-fixes` | zlktr-xz (decision 1): R1 goes with `rt.Published` in stream B, R2 and R3 with the disk work in stream C, using `disk-path-fixes` as the reference |
| R4, R5, R6, R8, R9, R13, R14 | core's own | zlktr-core; zlktr-xz adopts the unions |
| R7 | xzii's `disk.Refusal`, `database.Refusal`, `Disk.SaveFailure`; `Disk.zig:178,956` packs a refusal into one byte, which core's u16 numbering breaks | core, then zlktr-xz |
| R10, R11, R16, R17, R18, R19, R21, R22, R26, R27 | confirmed present by the audits (R26 not examined) | zlktr-xz, at the move |
| R12, R25 | `host/Mailbox.zig` and `model/published.zig` still xzii's | replaced by `rt.Ring` and `rt.Published` (M2, M3; `deck.rt-from-core`) |
| R15, R20, R23, R24 (the engine) | untouched | **waits for Colin's word** |
| R28 | with R5, R6 | Timing; Audio/Deck |
| R29 | to measure on the unit | core |
| R30 | a `u32` for hot frames | Colin (core O33) |

Found by these audits beyond the review:

| Finding | Evidence |
|---|---|
| `Mailbox.Spsc` indexes with plain `+` on `usize`: on the 32-bit target, in the deck's ReleaseSafe build, a safety panic after 2^32 pushes, not a silent wrap; core's wraps. A stream B test states it | `host/Mailbox.zig:29-30,39-40` |
| `counters.zig` reads `disk.saved.value` directly, past the seqlock | `runtime/counters.zig:116` |
| `etnaviv/Device.zig:38` has the same `fd = -1` sentinel as R19's | |
| The same loan enum twice and the same borrower bookkeeping twice | `Midi.zig:19-29` and `Panel.zig:29-41`; `MixerSource.zig:167-175,245-253` and `MidiPorts.zig:39-41,90-98` |
| The core split is spelt three ways: `board.cores.audio`, the kernel's command line (`isolcpus=3`), and the supervisor's cgroup cpu sets (`"2-3"` for the real-time group, `"0-1"` for the rest). The strings are kept as xzii's; they are made from `board` once the UI core has a reader there (found by stream H) | `src/supervisor/plan.zig` on branch `supervisor-plan` |
| A second deck count, `panel.jog.decks = 2`, sizing arrays | `input/panel.zig:24`, `runtime/Panel.zig:117` |
| The literal `4294967296.0` in six places redoing `units`' conversions | `timing/units.zig:66`, `coordinator.zig:614`, `beatgrid.zig:126`, `Disk.zig:928`, `ui/beats.zig:137`, `model/grid.zig:55-56` |
| The 3D-only program finds its GPU card by asking for a 2D core | `display/Screen.zig:149` (`Device.openWith2d`) |
| The rootfs steps' stamp inputs are `build_rootfs.sh`, `rootfs.Dockerfile` and `docker-compose.yml`; the script also copies `images/net/{udhcpc,zcip}.script` and `images/deck.conf` (`build_rootfs.sh:78-79,84`), which are not inputs. `plan.py:23` routes `images/` to rootfs, so `make check` rebuilds while `make status` would call a stale rootfs current | `tools/build/steps.py:53,60,66` |
| The build spec's "Root image" section says one image a kernel variant, "utility and release", and omits recovery, which `VARIANTS` and `steps.py` both build | `docs/components/build/spec/README.md` |

## 6. Dead, test-only and legacy code

The rule for all of it (Colin, 2026-11-22, given to the stream A session and relayed by it):
what only a test calls, every wrapper, legacy code and second code path is not carried over.
One consistent path through the project. xzii is the read-only record, so this section is a
list of what is **never moved**, not of what to delete later. What is "built ahead" below is
moved only by the stream that wires it, in the change that wires it.

Not on any path the program runs:

| What | Evidence | Verdict |
|---|---|---|
| `synth/` and `dsp/`, 2,058 lines | used only by `measure.zig` and `synth_listen.zig` | not dead: built ahead. The resynthesis plan deletes `Partial`, `Live`, pastes, residual bands, `estimateF0`, maybe `dsp/biquad.zig` (`notes/resynthesis-plan.md:125,146-149`). Comes over off the program's import graph |
| `timing/follow.zig` | no importer but `root.zig:79` | built ahead (plan step 5) |
| Master election | `DeckThread.zig:189-201` leaves the grid, beat and source unfed, so `drives()` is always false | inert |
| MIDI in (`Coordinator.midiIn`, `portGone`, `midi.Reader`) | called only in coordinator tests | inert on `main`; branch `timing-midi-in` wires it |
| `TimingThread.clocks` / the `DeckClocks` mailbox | published, read only by tests (verified) | inert |
| `Command` cases `.follow`, `.tempo`, `.tap`, `.transport`, `.link`, `.levels`, `.quantum` | no sender outside tests; production sends `.settings`, `.midi_node`, `.mixer_node` | cut (R18) |
| `Disk.saveConfig` and the whole save path (`Writing`, `Saved`, `SaveFailure`, `:825-922`) | called only from Disk's tests (verified) | waits on `deck.settings-write` |
| `library/database.zig` | only `measure_library.zig` uses it | goes to core's schema module |
| `library/sqlite.zig` | the program uses it for a version log line; `memoryUsed` has no references | with the schema module |
| `audio/pcm/Capture.zig` | only `ring_probe.zig` | moves with the probe |
| Screen-look pieces: `place.markers`, `nextEvent`, `countdown`, `trail`, `outline`; draw-list `symbol`/`outline`/`trail`; `palette.mix`, `dim`, `dimmed`, `swatch` | own tests only | built ahead (screen-look plan steps 5 to 7) |
| The viv2d encoder, `submit2d`, `gfx/probe/*` | serve only `gfx-probe`; the live draw path is viv3d alone | decide, section 10 |

Test-only (verified): `Ring.send` and `Ring.fd` (`platform/Ring.zig:39,69`, called only by its
own tests at `:90,112`; the spec still documents `send`). A test does not keep code alive.

No references at all (verified): `sched.Cpu`, `root.zig:157,158,160` (`scene_width`, `scene_height`,
`panel_hz`), the `DeckThread` import at `Outbox.zig:6`, `viv2d.Stream.reset`,
`sqlite.memoryUsed`, `Thread.Class.normal` outside tests.
`stream/peaks.zig:49,51` writes zeros for the waveform's `low`/`mid`/`high`; only `peak` is
computed.

`Snapshot.Stopped.priority` (`engine/control.zig:179`) is never set, but it is a published
number: 2 in the comptime assert at `runtime/counters.zig:17`, the value `deck.<n>.stopped`
reports, listed in `runtime.md`. It is retired, not deleted with the rest renumbered. The
deck thread's own `stop()` takes a different enum (`Why`, with `.ring` and `.device_write`):
R16's stop reasons three times.

Duplicates inside xzii:

| What | Where |
|---|---|
| `crc16` | `input/panel.zig:10`, `input/outframe.zig:87` |
| `Point` | `input/touch.zig:38`, `ui/Controller.zig:131` |
| `max_commands` | `display/Painter.zig:89`, `ui/view.zig:31` |
| the test helper `Bytes`, six times, and `Memory` | `stream/{wav,aiff,flac,flac_pages,file}.zig`, `library/tags.zig`, `stream/disk.zig:408` |
| config-file read | `runtime/system_config.zig:27-47`, `runtime/Disk.zig:770-791` |
| teardown; `releaseArena` and `freeAudioArena` | `runtime/Runtime.zig:280-290,392-397,485,496` |
| ring pause helpers | `DeckThread.zig:291-305`, `TimingThread.zig:267-290` |
| timespec conversion | four places in `runtime/` |
| "the sibling checkout beside git's common directory" | `tools/xzemu.py:17`, `tools/services.py:19`, `tools/build/kernel.py:39`, `tools/bench/make_library.py:63`, `Makefile:17` |
| the e2e build list | `Makefile:27`, `tests/e2e/emulator/check.py:22` |

Copies of what zlktr-core holds, deleted at the move:

| xzii | Core | Note |
|---|---|---|
| `host/Mailbox.zig` `Spsc`, `Latest` | `rt.Ring`, `rt.Published` | callers that read in place need a scratch value (`Ui.zig:164`, `DeckThread.zig:270`) |
| `model/published.zig`, `grid.Table`, the waveform table's generation | `rt.Published`, `rt.PublishedList` | carries R1 |
| `library/tags.zig` | `src/tags.zig` | deleted on branch `migrate-tags` |
| `timing/units.zig` | `src/units.zig` | bodies identical; the f64 helpers (`fromBpm`, `framesFromNs`, `nsFromFrames`) have no core form and stay or get an integer one |
| `config.zig`: `hot_cues`, `loops`, `grid_anchors`, `overview_columns`, `tempo_min/max_bpm`, the settings file's name and size | `constants` | |
| `model/points.zig`, `model/grid.zig` | core step 7 | not moved yet (O2, O3) |
| `library/beatgrid.zig`, `markers.zig`, `config_file.zig` | core step 10 | M2 |
| `library/database.zig`, `sqlite.zig`, `third_party/sqlite/` | core step 9 | |
| the waveform `Column`; `disk.Refusal` | `model/waveform.zig`; `refusal.zig` | |
| candidates, undecided: the wav, aiff and flac header parsers, `pcm.Info` | | core's audio key may need them |

Legacy from before the sibling projects split off:

| What | Evidence |
|---|---|
| `unit_capture/` | reverse-engineering of the stock unit; `registers/` (422 lines) has no test and says its values are xz-linux's; `compare_dts.py` is named only in its own README |
| `images/nand/` (452 lines) | compiles xz-emu's `machine/bch.c` by path; `nandpack.py:3-4` says it moves to xz-uboot |
| Sixteen e2e cases that check the kernel or the emulator's models, with `guest/{ubi,mcuio,spit}.c` | `bound`, `fuses`, `dma`, `gpu2d`, `gpu3d`, `power`, `probing`, `timers`, `nand`, `nand_ecc`, `nand_faults`, `leds`, `wire`, `link_receive`, `link_send`, `link_sequence` |
| `tools/build/package.py`, `make try` | thin wrappers over `xs`; `package.py:14` hard-codes the path to `xs` and ignores `XZII_SERVICES` |
| `tests/toolchain/cxx_probe.cpp` | kept "until the first C++ library is linked"; Link now is |
| `.gitignore:15-22` `drivers/**`; `fmt-check` over `drivers` in the spec; "three build containers" where compose has two (`Makefile:48`, build spec `:132`); `pyproject.toml:17` naming an `emulator` package; `steps.py:49` listing `app/bin/bench`, which nothing builds; `build_rootfs.sh:59` making `/mnt/settings`, which nothing mounts | |
| Vendored and unused in Link: `link_audio/*`, `LinkAudio.*`, the Windows and ESP32 headers. asio is 6.4 MB of Link's 7.1 | |
| `zbuild/deck.zig` compiles the library three times for ARM, each time with SQLite and Link | |
| The supervisor and recovery tools are built by raw `zig build-exe` lines in `tests/test_all.sh`, outside `build.zig` and `zig build check` | |

Stale comments worth a sweep at the move (each names something that is no longer so):
`gfx.zig:1-10`, `root.zig:8-9,19-20`, `etnaviv/Device.zig:1-4`, `viv3d/Stream.zig:2-3`,
`DrawList.zig:2-3`, `input/mcu.zig:4`, `build.zig:5-15`, `stream/disk.zig:6-8`,
`engine/control.zig:7-8`, `synth/model.zig:3`, `Disk.zig:16,645`, `sched.zig:1-2,23,40`,
nine e2e and image comments citing `emulator/machine/*.c`, `cases/startup.py:3`.

## 7. Names

One thing under several names, or one name for several things:

| Name | Problem | Proposed |
|---|---|---|
| the I/O thread | `deck-io` in the spec, "UI thread", "I/O thread", `Ui.zig`; no thread name is ever set | one name, set as the thread's own |
| `Ring` | `platform/Ring.zig` is io_uring; core's `rt.Ring` is the queue, which here is `Mailbox.Spsc` | done: no wrapper type; callers use `std.os.linux.IoUring`, and `os/uring.zig` holds the one wait |
| `panel` | the LCD (`board.panel_hz`, display-probe) and the control surface (`input/panel.zig`, `runtime/Panel.zig`, `panel_probe`) | `links` for the surface |
| `link` | Ableton Link, the MCU links, the audio links | qualify each |
| `Disk` | `stream/disk.zig` (the machine) and `runtime/Disk.zig` (the thread) | machine and thread named as such |
| `Tracks` / `tracks` / `track` | `runtime/Tracks.zig` (the UI's load broker), `synth/tracks.zig` (partial tracker), `model/track.zig` | |
| `peaks.zig` | `stream/` (waveform builder) and `synth/` (spectral peaks) | |
| `pcm` | `stream/pcm.zig` (sample format) and `audio/pcm/` (kernel device) | |
| `Audio` | `model/track.zig:8` (memory or arena) and `stream/file.zig:18` (pcm or flac) | `Source`, `Container` |
| `audio/alsa.zig` | uses no ALSA library, by decision | `output` |
| `engine/deck.zig` | not a deck: the board-sized engine and arena | `sizes` |
| `config` | compile-time numbers (`config.zig`) and user settings (`system_config`, `saveConfig`, `followConfig` twice) | `config` for numbers, `settings` for the user's |
| `probe` | `gfx/probe/`, `gfx_probe/`, `gfx_probe.zig` | one directory a probe |
| `view` | `ui/view.zig`, `Controller.View`, `Controller.DeckView`, `display_probe/view.zig` | |
| `place` | `ui/place.zig` and `layout.place()` | `strip` |
| `host/` | one file; "host" elsewhere is the development machine | gone with `Mailbox` |
| `library/` | holds tag and conf codecs, not a library | dissolves into core |
| `Midi` / `MidiPorts`, `Panel` / `MixerSource` | lender and borrower sides, not named so | |
| `records.zig` / `report.zig`; `Follows`/`Follower`/`follow`; `Shape` three times; `Lane` four times; `Refusal` twice; `Settings` three times; `Decoder` three times; `Live` and `Info` twice | near-homonyms | |
| `utility` / `dev` / "test image" | one image, three names (`supervisor/src/plan.zig:97,153`, `main.zig:299`) | |
| `bench` | the hardware bench, a benchmark library tool, a phantom binary | |
| `unit` | the device, `unit/`, `unit_capture/`, `tests/unit/` | `tests/host/` for unit tests |
| `tests/test_all.sh` | the build script for the `app` step, not a test | into `build.zig` |
| file case | `TypeName.zig` struct-files in `runtime/`, `audio/pcm/`; snake_case namespaces elsewhere; `Mailbox.zig` is a namespace | one rule: a struct-file is `TypeName.zig`, a namespace is lower-case |

The project's own name is baked in at 167 places in 54 files. Most are prose and
`status.toml` owners. Three are contracts with other projects and cannot change alone:

| Name | Shared with |
|---|---|
| the `XZII/` directory on a drive (`library/database.zig:51`) | zlktr-desktop's schema, core's `constants.drive` (core O9, Colin's to name) |
| the kernel command line's `xzii.image=` and `xzii.source=` (`supervisor/src/main.zig:318`, `images/identity.py:3`) | xzii-services, xz-uboot |
| `XZII_HOLDER`, `XZII_SERVICES`, the directory `xzii-services` | xzii-services |

What a running image is assumed to be by other projects' tools. Each changes only together
with its owner, through the coordinator:

| Assumption | Who relies on it |
|---|---|
| PID 1 is `/sbin/supervisor` (`readlink /proc/1/exe`) | xzii-services: quiesce and kexec decide by it whether a deck can be restarted under them |
| The program's process is named `deck` (`pidof deck`), also when `/run/deck.path` names a development binary | xzii-services (`xs load`, `xs deck`) |
| The application cgroup is `/sys/fs/cgroup/rt`, with `cgroup.freeze`, `cgroup.kill` and `cgroup.events` writable; a deck task's `/proc/PID/cgroup` is exactly `0::/rt`; the supervisor and SSH are outside it | xzii-services |
| Removable media mount under `/run/stick/` (vfat, exfat, hfsplus) | xzii-services: `xs load --stop-deck` unmounts them after the freeze |
| SIGTERM to `deck` ends it with status 0 (the program catches it), which is a stop asked for: restarted from `/run/deck.path` after 500 ms and not counted. Only a signal that kills it outright counts | xzii-services, which relies on the restart and not on the count |
| `/run/deck.path` (the only `/run/deck.*` file its tools use); `/run/deck.args` and `/run/deck.hold` kept with it, in the utility plan only | xzii-services' program delivery |
| The command line carries `xzii.image=`, `xzii.source=` and `xzii.utility.mac=`; kexec carries `xzii.utility.mac` over. Nothing of ours reads or writes them: the line is the tree's and the loader's. `xzii.utility.mac`'s reader is xzii-services' shim for the stock image, which takes the address from it after a kexec; `xs load` writes the word itself from the running interface's address (`/sys/class/net/eth0/address`), which is the address the supervisor's identity step set: so that step feeds a kexec into the stock image | xzii-services |
| The plan words `dev`, `emu`, `recovery` and `rdinit=/init` in the trees' `/chosen/bootargs` | xz-linux |
| The supervisor's log lines read `<level>: supervisor: <text>`; a reader matches from `supervisor: ` | our own harness to come; nothing of xzii-services reads them |

Also baked: package `.deck`, module `deck`, the binary `deck`, `/etc/deck.conf`,
`/run/deck.*`, compose project `xzii`, `pyproject` name `xzii`.

## 8. Documents

What the docs already call for (task ids from the `status.toml` files):

| What | Task | State | Waits on |
|---|---|---|---|
| Sizes, counts, rates as one configuration, a compile-time parameter | `deck.config` | todo | nothing |
| Budgets in `board.zig`, tested and reported | `deck.budgets` | todo | `deck.config` |
| Every hot path's bound a count, every miss counted | `deck.realtime-rules` | todo | `deck.config` |
| `Spsc`/`Latest` replaced by core's; a thread's state and fault one word | `deck.rt-from-core` | blocked | core in the build |
| `Disk.answer()` and its queue go; the I/O thread stops being the disk's asker | `deck.io-thread` | active | |
| `load(lane, path)`, the path table, `--play=FILE` go | `deck.database` | active | load by row |
| Direct header reads beside ring reads go | `deck.decode-compressed` | active | |
| Outgoing-frame counter and check leave `input/outframe.zig` for the driver | `deck.mixer-thread` | active | xz-linux |
| Jog nodes leave the I/O thread for the deck threads | `deck.jog-path` | todo | `deck.io-thread` |
| The old synth pieces deleted | `deck.synth-frames`, `deck.synth-layer`, `deck.synth-analysis` | todo | `deck.synth-listen` |
| The render-ahead worker ring dropped | `deck.worker-ring`, `deck.synth-in-engine` | todo | |
| The analysis file and its codec removed | `deck.analysis-file` | todo | the container decision |
| The supervisor's own `audio_cpu` goes | `supervisor.rt-policy` | todo | xz-linux |
| The board as data generating Zig, C and Python constants | `build.board-data` | todo | |
| Every claim audited; procedures out of script headers | `build.audit` | todo | |
| The supervisor under `build.zig`; one planner list | `build.pipeline`, `build.stamps` | active | |
| Board docs cut to reference | `docs.board-prune` | todo | |
| No task: `palette.txt` and its parser removed (config plan C1, C2); no colour constant in `ui/view.zig` (screen-look step 1); exit status 5 goes (runtime plan D3); `Engine.Deck` to a frame and a kind, `config.timing.grid_lane` gone, the arena to 18 lanes (deck-kinds plan) | | | |

Only `deck.rt-from-core` exists as a migration task; units, grid, tags, Serato, the conf
codec and the schema have none.

Plans that restructure the program, and how far each is built:

| Plan (`docs/components/deck/notes/`) | Change | Built |
|---|---|---|
| deck-kinds | a deck is a frame and a kind; stem sets; a sinc resampler | nothing; waits on D1 to D7 |
| config | one settings table, `deck.conf`, three layers | file, staging, apply; not the compile-time parameter |
| runtime | one thread frame, a stop by SIGTERM | frame, deck threads, stop; the disk thread is outside it |
| ui-pipeline | the I/O thread whole, on vblank | partly |
| container, database | `library.db` and `assets.db`; bounded calls on the disk thread | the database layer, uncalled |
| streaming, remote | a remote thread, 9P, sealing, the lock | codec and pairing in core; the rest todo |
| mixer | no mixer thread: the source on the timing thread | read side |
| timing | the timing thread with its sources | thread and MIDI out; follow, MIDI in, Link join todo |
| resynthesis | a fixed-record model, bounded voices | old code, uncalled |
| stick, drag, jog-display, screen-look | | mount and pull only |

Problems in the documents themselves:

| Problem | Where |
|---|---|
| `decisions.md:19` holds "Open: whether the 3D core draws the whole frame"; `spec/display.md:10,456` and the code say it does | settle and rewrite |
| "The kernel is a pinned submodule" where the kernel is xz-linux | `design/system.md`, build spec |
| "No C library, no third-party code" where Link and SQLite are linked | `components/deck/spec/README.md` |
| Gaps stale against built code: touch, controller, Link, fault reaction, timing reports | `runtime.md`, `faults.md`, `timing.md:700,711`, `control.md` |
| Lanes 8 or 9 a deck; block cost quoted three ways; links owned by `deck-io` or the UI thread | `input.md`, `audio.md`, `storage.md`, `runtime.md` |
| Id collisions: D in deck-kinds, database and runtime; R in remote, resynthesis, runtime and core's review; K | notes |
| Oversize: `timing.md` 716 lines, `runtime.md` 509, `display.md` 467 | |
| Unbuilt behaviour written as spec; measurements and probe manuals in specs; history and quotes in the rules | `storage.md`, assets spec, design guide |
| Pointer-only components: `kernel/`, `mculink/`; `emulator/` half so, citing `emulator.*` tasks that live in xz-emu | |
| Sibling-owned material: mculink ioctls, kernel audio, recovery and packaging, the emulator's machine | `input.md`, `display.md`, build spec |
| `docs/components/bench/reference/`: 8.5 MB of captures. Six files are fixtures tests read (`stock-start-links`, `panel-tx-fixtures`, `panel-tempo-fixtures`, `usb-ch1-fixtures`, `power-press`, `touch-calibration`); ten records name tools that are gone | fixtures to `tests/fixtures/`; the rest to a bench archive |
| Fixtures under `docs/` mean a fixture change runs no tests (`tools/check/plan.py:17`) | |
| `supervisor/notes/identity-restore.md` says itself it no longer describes the unit | |
| Rules the tree admits it does not follow: constants, budgets, hot-path counts; "one way" (two read paths, a supervisor fallback); "nothing unused" | design guide |

## 9. Proposed layout for zlktr-xz

A proposal reconciling the audits. `src/` holds every program; xzii renamed `src/` to `deck/`
because the tree held several programs side by side, and one `build.zig` over `src/<program>/`
answers the same need.

```
build.zig  build.zig.zon        zlktr_core found as xzii's ninep-server does it, below
src/
  os/                           built: sys, ioctl, uring (one wait over std's IoUring), sched, signals,
                                uevent, log, heartbeat. Its own module, for the deck and the supervisor
  board/                        the machine's numbers both programs read: cores, the real-time ladder;
                                its own module, as os/ is (arrives with stream H)
  deck/                         the program
    main.zig  Options.zig  config.zig
    app/       start, stop, Exit, Arena, Thread (the frame), stats
    threads/   deck/  timing/  disk/  io/  Loan.zig
    engine/    control, machine, lane, engine, sizes, track
    arena/     arena, sample
    codec/     wav, aiff, flac, flac_seek, container
    reader/    reservation, schedule, reader
    disk/      machine, stick, write
    waveform/  table, build
    timing/    clocks, coordinator (split), midi, link adapter
    settings/  the deck's rows; ui and timing register their own
    audio/     output, pcm/
    links/     record, Link, idle_frames, control_map, crc, touch
    control/   Controller (step only), bindings
    scene/     DrawList, font, symbols, palette, areas, layout, strip, beats, build
    render/    Painter, Atlas, WaveRing
    screen/    Screen, kms/
    gpu/       vivante/, etnaviv/
    synth/     with dsp/, off the program's graph until wired
  supervisor/
  recovery/
  probes/      gfx/ display/ links/ net/ ring/, one directory each
  measure/     measure*, synth_listen
third_party/   link (pruned)
image/         rootfs script, deck.conf, net/
container/     Dockerfiles, seccomp
tools/         build, docs, check
tests/         host/ (pytest of tools), fixtures/, e2e/{harness,cases/{system,deck,link}}
docs/
```

How core is found (built, `zbuild/core.zig`): one way, the option `-Dzlktr-core=PATH`, by
default `zlktr-core` beside the main checkout through git's common directory, which is the
same from every worktree. Not a `.path` in `build.zig.zon`: that resolves from the checkout
and is wrong from a worktree (core's `docs/design.md`, Builds, which also binds a consumer:
core's root imports only `std` and its own files, and the module has no imports or build
options). No `ZLKTR_CORE` environment tier, as xzii's `ninep-server` has: it was a second
way, and Zig 0.17.1 caches a build's configuration by `build.zig` and the options, not the
environment, so a changed value was silently ignored (measured by stream A). A container
passes the option. A zon dependency by hash comes once core pins releases.

Dependency direction: core, then `os`, then `arena` and `codec`, then `reader`, then `disk`;
`engine` on core and `arena` only; `scene` on the model only; `render` on `scene` and `gpu`;
`screen` on `render` and `kms`; `threads` on everything, nothing on `threads`. `model/`,
`library/` and `host/` dissolve into core.

## 10. Decisions this move needs

| | Question | Recommendation |
|---|---|---|
| 1 | Does xzii land `disk-path-fixes`, `ninep-server` and `migrate-tags` before the hand-over, or does zlktr-xz take them? | **Decided, Colin, 2026-11-22: they land here.** xzii winds down and the work is implemented in zlktr-xz; the three branches are parked in xzii and their changes arrive with the pieces they touch. This replaces the review's "fixed in xzii now" for R1 to R3 |
| 2 | History: does zlktr-xz start from xzii's history or from a fresh tree? | **Decided, Colin, 2026-11-22: a fresh repository.** Pieces move in one at a time; xzii stays as the read-only record |
| 3 | The engine (R15, R20, R23, R24) | Yours; it gates the Audio/Deck work, and the deck-kinds decisions D1 to D7 decide its shape |
| 4 | `src/` holding every program, or `deck/` at the top as xzii has it | **Decided, Colin, 2026-11-22: `src/<program>/`** |
| 5 | The 2D core's encoder and its emulator cases: carried as a probe, or dropped | Drop from the program; keep under `probes/` only if xz-emu wants the cases |
| 6 | Where `unit_capture/`, the bench captures, `images/nand/` and the kernel and model e2e cases go | Out: a bench archive, xz-uboot, xz-linux and xz-emu, each asked of its owner |
| 7 | Names shared with other projects: `XZII/` on a drive, `xzii.image=`, `XZII_*` | Keep until each owner agrees a change; core O9 is already yours |
| 8 | Whether the supervisor is in this repository | Yes, as a second program: it shares the `/run/deck.*` contract and the e2e |
| 9 | Which docs come over: the rule book and specs as they are, or rewritten against the new layout | Carry the rule book; specs move with their code, cut to what is built |
| 11 | Where the deck's 32-bit tests run. An `arm/v7` container on the development machine is qemu-user, with no io_uring, and xzii's skip-if-no-ring guards are not carried | **Decided, Colin, 2026-11-22 (in stream B's session, relayed): in the emulator, as their one way.** No qemu-user, no skip. They are their own suite, run when asked: the everyday build and the default tests never wait for an emulator. The build gets named test suites after RAMBO's `build.zig`, so a session runs only the suite it touches. How it runs, from the emulator session: `xz-emu direct` on the utility kernel and root with a blank NAND image, the static binary copied and run over the machine's SSH, its status from ssh; 10 to 15 s from holding a lease place to SSH answering. It needs a kernel with io_uring (key `02a7a410` has it in every variant) and a root image, neither of which this repository has yet |
| 12 | Whether the programs run anywhere but Linux | **Decided, Colin, 2026-11-22 (in stream B's session, relayed): Linux only.** xzii's `is_linux` branches and the guards that skip a test are not carried; the build's host target is Linux on the native processor, and on a Mac the tests run in a Linux container |
| 13 | Whether the supervisor, PID 1, is built with safety checks | **Decided, Colin, 2026-11-22 (in stream H's session, relayed): it keeps them.** ReleaseSafe, still stripped and single-threaded: a bug is a named panic and a watchdog reset, not undefined behaviour. The cost, measured on xzii's supervisor for the deck: 285,424 bytes against 80,304. His rule with it: there is about 3 MB of room uncompressed, and size is looked at as a whole when the root image actually runs short, not piece by piece before then |
| 14 | Whether the supervisor brings the network link up itself by ioctl, in place of `ip link set` | **Decided, Colin, 2026-11-22: yes**, "dhcp and anything else needed to stand the network up": standing the network up is the supervisor's. The link by its own call first; whether DHCP becomes the supervisor's own client or stays the `udhcpc` service it starts is asked of him |
| 15 | How long a hung deck program may hang before the machine resets | Open: 70.4 s measured (the supervisor's 10 s on the beat's age, then the watchdog device's own 60 s, which nothing sets). Colin, 2026-11-22, on stopping: there is little to write back and drives and networks can change at any point, so nothing is lost by going down fast. Proposed on that: the supervisor sets the device's period short at its start, and a hung program resets in about 15 s; his number is asked |
| 16 | What happens when the power switch goes off and comes back on | **Decided, Colin, 2026-11-22: the stop completes.** "It should shut down once it gets the signal and flush"; there is little to write back, and drives and networks can change at any point. So the supervisor does not call the stop off. With the switch back on the supply stays, and the kernel's end is then its own: today a panic and a restart 10 s later; the kernel session proposes a deliberate restart with a line saying why, and has his answer relayed |
| 17 | Who owns how the wheel becomes a speed (stream S's G5, G6) | **Decided, Colin, 2026-11-22: the deck, as a multiplier tied to a config.** He is working it with the sinc engine's session |
| 18 | Whether a third place is added to the emulator's lease | Colin answered twice on 2026-11-22. First, here: no, "a third isn't going to fix anything right now"; what is revisited is the process, the tests' granularity and what a merge needs (done: areas, budgets, the table in AGENTS.md). Later, to the machine-setup session, asked whether one may be added so the emulator session can measure two machines against three before anyone uses it: "sure, yes, but it if this becomes a timing issue with tests, we'll need to bring this up in emulator tuning." So: the place is added by xzii-services to be measured first; this project does not count on it until the emulator session has measured |
| 19 | Network libraries: a remote scan, a network eject | **Decided, Colin, 2026-11-22: "network disks should behave like local".** What is asked of a library over the network is held to the rules of the same act on a local stick |
| 20 | The whole-library copy between decks (core's O43) | Colin is taking it to a session of its own |
| 21 | The prototype, and the engine with it (the prototype plan's Q1 to Q8; Colin, 2026-11-22, in that plan's session, relayed) | Q1, the engine: "a stereo file for now the passes through the window sinc module works here. Let's make sure we can scale the abstraction out to stems with many lanes in a deck." Read by the plan's session and by this one as the engine released for a stereo track deck through the sinc engine, with stem sets designed in; a reading, not his words. Q2, the library's first form: not decided, "something we need to visit". Q3, the desktop link: not critical; wired in with the file-system work; 9P and the stream protocol to a session of their own, after the basics. Q4: FLAC is enough for now, no MP3. Q5: drawing on its own thread, agreed. Q7: no timing thread in the prototype, but it is planned work and must not be designed out. Q8: no second display; the jogs' are a stream of images. Files at another sample rate are converted to 44,100 Hz once, at the load (in the sinc engine's session). The plan is `docs/components/deck/notes/prototype-plan.md` |
| 10 | Already waiting on you in xzii and core, and blocking structure here: deck kinds D1 to D7; the container (core O10); a `u32` for hot frames (O33); runtime D3 to D13; fonts | |

## 11. Work streams for the development sessions

A first cut, in dependency order. Each is a session's scope; decisions 1, 2 and 4 are made, so A may start.

| | Stream | Takes | Needs |
|---|---|---|---|
| A | Skeleton and build | `build.zig` for every program under `src/<program>/`, core wired, containers, `tests/` shape, the docs check | nothing |
| B | `os/`, the thread frame, core's `rt` | `platform/`, `Thread.zig`, `Mailbox` deleted; R12, R19, R25 | A |
| C | Disk and streaming | `stream/` split, `Disk.zig` split and put on the frame; R2, R3, R7, R11, R17, R27. The frame (`src/deck/app/Thread.zig`) takes real-time threads only, since only tests used xzii's normal class; the disk thread runs in the default class, so that class returns here, as a case of `Spec`, in the change that starts the disk thread | B; core steps 7, 9, 10 |
| D | Engine | R15, R20, R23, R24, R4, R5 | decision 3; deck kinds |
| E | Timing | **The pure part is moved** (`src/deck/timing/`, on main at `bf0774d`): the timeline, MIDI clock out, the fitted relation between an audio clock and the host clock, the Link session's commit policy, the turn; about 630 lines of code for what ran in xzii's 2,692, R18 closed for what moved. What was built ahead and ran nowhere (a deck following a clock, master election, MIDI in, seven commands, the mixer's tempo, faults nothing read) stays in xzii, mapped in `src/deck/timing/NOT-MOVED.md`. Left: the Link adapter with the SDK, and the timing thread's body, which needs the runtime (a deck thread publishing its report, the settings, the stats) | B |
| F | Links and control | `input/`, `Panel`, `MixerSource`, `Midi*`, one `Loan`; R10, R19, R21, R22 | B |
| G | Scene, render, screen, GPU | the ui/display/gfx cycle broken; R26 | B; decision 5 |
| H | Supervisor, recovery, images | **The supervisor is moved and boots as the emulator's first program** (`src/supervisor/`, `src/board/`, on main at `7ac769f`): the start as a list of steps, the loop as a pure turn, effects through `src/os/`, no dry-run recorder. Installed for the deck with safety checks: 363,000 bytes. The switch-off runs whole on the machine, the test runner standing at the power controller's socket in every start. Owed, each needing something not built yet: the identity found and applied (a NAND image holding an environment, from xz-uboot's `xzboot nand-image`, to come); a start refused its ring (a kernel without io_uring, which none of ours is); a thread refused its class and a program that cannot be spawned (written, no real run). Not started: the recovery tools, the root images, the 132 s SSH stall | A |
| I | Tests and tooling | e2e split, fixtures out of docs, tools de-duplicated | A; decision 6 |
| J | Documents | specs moved with their code, stale gaps fixed, ids made unique | every stream, as each lands |
| K | Resynthesis | `synth/` under its plan | off the main path; after D |
