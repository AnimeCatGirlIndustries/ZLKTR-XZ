# Where zlktr-xz stands: for whoever picks it up

Brought up to date 2026-11-23, at the merge of `draw-scroll`. The table under The goal is
the current state; the streams' table below it is the longer record and is older where the
two differ. Everything a successor needs
is on `main` or named here; nothing lives only in a conversation.

## Read first

| For | Read |
|---|---|
| The rules | [AGENTS.md](../../AGENTS.md): how work reaches main, what a change needs before it is merged, test data, config |
| What xzii was, the target layout, every decision (1 to 21) | [inventory.md](inventory.md) |
| What xzii's positions left, and what is unproven on the unit | [ledger.md](ledger.md) |
| The prototype Colin wants, its thread table, steps (P0 to P5) and his answers | [prototype-plan.md](../components/deck/notes/prototype-plan.md) |
| The sinc engine and the deck's block | [sinc-plan.md](../components/deck/notes/sinc-plan.md), [spec/sinc.md](../components/deck/spec/sinc.md), [spec/engine.md](../components/deck/spec/engine.md) |
| The arena (the cache of audio pages) | [cache-plan.md](../components/deck/notes/cache-plan.md), [spec/arena.md](../components/deck/spec/arena.md) |
| Files, the drive, the disk thread, the load, a 9P source | [files-plan.md](../components/deck/notes/files-plan.md), [spec/files.md](../components/deck/spec/files.md) |
| Drawing, the scene, the display, the screen's half of the controller | [ui-plan.md](../components/deck/notes/ui-plan.md) |
| What stayed in xzii and what brings it back | `src/deck/timing/NOT-MOVED.md`, `src/deck/links/NOT-MOVED.md` |

## The goal (Colin, 2026-11-23)

"I want to load file from a drive, load into a deck, press play sound comes out with temp adj
changing the pitch. UI can be extremely limited. Track, and stretch goal of wave form,
scroll. Play again pauses. If we get this, we have this basics." The image is packaged as a
FIT with that application and booted on the unit.

**Heard on the unit, 2026-11-23 about 22:45**, image `zlktr-utility-939c14fd1b2e` (root
`06518fc4…`, main `fb1b0a2`) by TFTP: LOAD on the left deck loaded a 96 kHz 24-bit tone from a
stick (ready 1,058 ms after the press, whole in 37.6 s), PLAY played it, the TEMPO slider moved
its pitch ("no click or pops on pitch either"), the waveform scrolled with its mark, and PLAY
again paused and resumed ("state between pause and start behave correctly"). The deck: 0
underruns at two periods, mean turn 44 us; the screen: no refresh repeated, no period late,
the longest submit 16.4 ms. Readings in the specs (engine.md, deck-thread.md, arena.md, the
files plan). What follows: the load stage's formats (AIFF, FLAC, MP3), the sockets named by the
panel, the 9P peer, and DM3 (ten minutes, both decks).

| On its line | Holder | Where it is (2026-11-23, evening) |
|---|---|---|
| A stick found and mounted, one audio file read into the arena, a lane published as ready | Filesystem session | done on the emulator: the disk thread mounts a stick, the loader reads a WAV's pages into the arena from the playhead, retries a failing read, publishes the lane, the overview and a window of detail rows |
| The deck thread, audio out, the deck's state, play and pause, the tempo to a step | Deck thread session | done on the emulator: a track heard at its pitch, moved by a tempo, PLAY again pausing; the program's start joins every thread. Open: both decks underrun steadily in the packaged image on the emulator (two periods); the unit decides |
| The block and the resampler | Sinc session | built, reviewed three times; `measure 2000` waits on the unit |
| The controls thread: the slider to a tempo, PLAY, LOAD, the outputs brought up | Prototype plan's session | built and joined; PLAY's and LOAD's rows are charted at the sitting, bound on the spot if the log is plain (`controls-press` waits for them) |
| The screen: a track's name, the waveform and its scroll | UI session | done on the emulator: each deck's name, PLAY or PAUSE, the tempo, the overview strip, the scrolling lane; pixels checked. To measure on the unit: 434 KB of rows written a frame |
| The image | coordinator, xzii-services | root `a19248e5…` from main `5ead81c` published; the image from `67504243…` (all threads started) booted on the emulator by the loader's route and selected for the unit's next power-on |

So the goal runs on the emulator end to end but for one thing: nothing presses LOAD or PLAY on
a real control until their bytes are charted. On the unit nothing of it has run yet.

Not known, and on the line: PLAY and LOAD have no charted bytes (the map has the two TEMPO
sliders and the browse encoder's turn), and PLAY, CUE and a jog's touch likely arrive on the
jog boards' links. Ready: a sitting under our own probe, about twenty minutes, driven by
xzii-services under the unit's lease, its script in
[controls-plan.md](../components/deck/notes/controls-plan.md); `measure 2000` is run at the
same sitting. It waits on Colin: the unit power-cycled onto the zlktr image, and a time.

How the checks are run since 2026-11-23: the whole `test-deck` is the coordinator's alone,
on gathered branches (AGENTS.md); a session runs the areas it touched. The host under six
sessions and other projects' machines runs at a load of 10 to 25, and the emulator's time
follows it.

## What is on main and works

`zig build fmt`, `zig build`, `zig build test` and the whole `zig build test-deck` (four
starts: 15 test binaries, the boot, the restart, the root) pass on main, the whole set three
times running at the merge of `drive-whole-set`, on kernel `9f68b230` and QEMU `e412e597c3ca`.
A merge is made with `git merge --no-ff --no-commit`, the checks run on the merged tree, and
only then committed. Kept failed runs are under `<projects>/.run/zlktr-xz/`.

What the area `drive` found on the way (2026-11-23): Linux suspends an empty hub at once, and
a stick plugged while the hub was being suspended was never seen on the emulator's machine.
Whether the unit's hub wakes for such a connect is not known. The kernel no longer
autosuspends the deck's hub (xz-linux `ebd59b5e`), and a machine case reads the hub active
with both sockets empty. An unmount straight after a file closed through a ring can be
refused as busy for a moment (once in about 25): it is asked again for a second at most.

| Stream | State |
|---|---|
| A, build and tests | done: one build over `src/<program>/`, suites by kind and by area, budgets, `-Dtest-area` to rerun what failed |
| B, `src/os/` and the thread frame | done |
| H, the supervisor and the root | the supervisor done, and it stands the network up (the Ethernet interface is the one the SoC's controller, `fec`, runs, on the unit and on both of the emulator's starts); the deck program has its lifecycle only (started, a beat a second, a requested stop ending 0); the utility root image is built, booted on the emulator and published (below). Not started: the release and recovery roots, the recovery tools |
| E, timing | the pure part done. Not started: the timing thread (not in the prototype, Colin's Q7, but nothing may shut it out), the Link adapter |
| F, links and the control surface's input | done, proven on the emulator from node to far end |
| S, the sinc engine | done and independently reviewed: the kernel, the resampler, and the deck's block (`src/deck/engine/block.zig`, a pure function from a set's stems, a position, a step and a loop to 128 frames and a report). Decided: S3 (the whole-frame start at a speed of exactly 1), S4 (still below a threshold in config). To measure on the unit first: the block's 27 KiB of stack |
| The arena | done and independently reviewed twice (the second clean): the pool, a page's life, a deck's read of a run across pages, pages as 24-bit stereo, the conversion to 44,100 Hz at the load, a load's handle `Loaded`. The lock-free read is core's `rt.Generation.endNamed` |
| C, files and the disk | in progress: an act on a file as an op on a ring (`files-op`, T1) and the emulator's stick with the area `drive` (T2) are merged. Not built: the disk thread, the loader, so nothing puts a track in the arena in the running program |
| The deck thread, audio out, the deck's state (P1, P2, P3, P5) | a session started 2026-11-23, plan first; nothing built |
| Drawing, scene, display | a plan, merged as notes; nothing built |
| The 9P client | in zlktr-core, by a session of its own |

`kernel.lock` is at `9f68b230` (xz-linux `ebd59b5e`). It moves only on the kernel session's
own hand-over of a key (AGENTS.md). xz-emu's build in place is QEMU `e412e597c3ca`, with the
hub's model: a device plugged over the monitor with bus `usb-bus.1` and port `1.1` or `1.2`
appears as `1-1.1` or `1-1.2`.

## Unmerged

Nothing.

## The sessions, 2026-11-23

| Session | Holds | Where it is |
|---|---|---|
| Coordinator (the main checkout) | reviews, the checks, merges, `docs/takeover/` | this file |
| Sinc engine build and design | `src/deck/dsp/`, `src/deck/sinc/`, `src/deck/engine/block.zig` | all merged; building `sinc-smooth` (a step that moves in a line inside a block, S6, decided) |
| Prototype refactoring and architecture plan | `src/deck/arena/`, the prototype plan | all merged; takes none of P1 to P3; has asked Colin whether it takes the controls side (P13, P14) or the rest of the runtime |
| Filesystem and cache abstraction layer | `src/deck/files/`, `src/deck/disk/`, the runner's stick | T1, T2 and the `drive` fix merged; next the disk thread and the loader |
| UI port development plan | the UI plan | notes merged; waits on Colin's Z1 to Z5 |
| Deck thread architecture and performance | the deck thread, audio out, the deck's state | its plan is on main ([deck-thread-plan.md](../components/deck/notes/deck-thread-plan.md)), agreed with its neighbours; code waits on Colin's read (DQ1 to DQ5); its controls thread (DS7) is held for DQ1 and DQ2; the runner's sound far end (DS3) is its to write |
| 9p protocol development plan | the 9P client, in zlktr-core | not this repository's |

Beside this project and answering questions: `emu` (the emulator), `linux` and "Linux
kernel audio drivers" (the kernel and its card), `xzii-services` (leases, packaging, the
unit), `zlktr-core`, `uboot`, "Development machine setup".

## Waiting on other projects

| Project | What |
|---|---|
| xz-emu | nothing in flight: `direct` puts its network on the board's own Ethernet controller (7948bad) and QEMU `096b226d44b0` is in place; two lease places (a third was measured unsound) |
| xz-uboot | `xzboot nand-image --out IMG [--env name=value]`, for the test that the supervisor finds and applies an identity |
| zlktr-core | the 9P client; the schema module (the database); distinct unit types (R9), announced before it lands since signatures change |
| xzii-services | the unit's boot of the zlktr image (below); the capture sitting under the stock software (the prototype plan's P0) |
| xz-linux | nothing in flight; a kernel change reaches us as its session's hand-over of a key, a lock bump and the whole `test-deck` |

## What audio out is written against

From the kernel's audio session, 2026-11-22, for audio out (the prototype
plan's P2; the deck thread's session). The authority is xz-linux `xz/docs/audio/spec/README.md` ("The card",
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
booted, with the application's lifecycle in place and no graphics. The root published is
`47021ecc…` (from `4fd74b4`, 1,515,451 bytes; the program is still its lifecycle only), under
`/Volumes/PMD/build/root/<sha256>/`; xzii-services is asked to package it with kernel
`9f68b230`. Before it, `f798abe8…` (from `f84c2cf`):
The unit (Colin, 2026-11-23, relayed by core's 9P session: "the unit is available any time
and may be used") is still used one session at a time through xzii-services' lease, and a
run of ours through the coordinator. xzii-services packaged the root with kernel `a24a39f1` as `zlktr-utility-emu-919ca6d1bbc9`, which
booted on the emulator through the loader's route with its address by DHCP, and as
`zlktr-utility-1f4041c987e6`, which is selected for the unit's TFTP boot. It waits on
Colin's power cycle of the unit; the services session reports what it sees. Unproven until
then: this image on the unit; DHCP on the unit's own Ethernet controller; the hostname on
the wire; `xs load` and `xs deck` against it. Nothing of the audio path has run on the unit
under zlktr-xz.

Known and left: the root has no `hostname` applet (added at the next change to the root);
the supervisor's emulator plan still passes `--tone` to the deck program, which reads no
arguments (it goes, or comes back with the audio work); the build reads zlktr-core's working
tree live, so a half-finished edit there can break a build here for a moment.

## Waiting on Colin

| Question | Where it is written |
|---|---|
| How long a hung deck program may hang before the machine resets (70.4 s measured; a short watchdog period would make it about 15 s) | inventory, decision 15 |
| Whether DHCP becomes the supervisor's own client or stays the `udhcpc` service it starts | inventory, decision 14 |
| What "build images" he wants streamlined: the unit's root images, or the containers used to build and test | not written elsewhere |
| The deck thread's DQ1 to DQ5 (what it holds, what load and play are before the sitting, periods a buffer, a core a deck, who brings the outputs up) | deck thread plan, Questions |
| What the prototype plan's session takes next: the controls side (P13, P14) or the rest of the runtime | prototype plan, Steps |
| Whether sessions may run unsealed for development (the 9P session's K1) | zlktr-core `docs/ninep-plan.md` |
| The arena's A1 (what "the width and the double read" meant; overlapping pages are not to be built: "Scratch the overlap and scrub it", Colin, 2026-11-23) | cache plan |
| The UI plan's Z1 to Z5 | UI plan |
| Names: the `zlktr.` prefix (recommended), the drive's directory, the services' rename; the answer goes to the kernel's session | asked by the kernel's session |
| The library's first form | prototype plan, Q2; he is taking it to a session of its own |
| The Zig compiler fault: filed by him, or by a session from which account | [zig-strip-inline-issue-draft.md](zig-strip-inline-issue-draft.md), not posted |
| The sinc engine's remaining questions (S1's numbers, S2, S5, S6, S8) | sinc plan |

## Decided since the goal (2026-11-24)

| Question | Colin's answer |
|---|---|
| Bytes copied from what the stock software sent, where not understood (the idle frames, the jog display's frames) | "Yes, labelled as copied": they may stay as named constants labelled copied and not understood, until a capture explains them |
| The click at PLAY | "leave cut as is, there should be a feature at some point to snap hot cue point at zero crossing" |
| The load path | a load window, one file at a time, converted whole to 44,100 Hz 24-bit into the arena; WAV, AIFF, FLAC, MP3 (all four on main; MP3 by vendored minimp3, CC0) |
| The 9P peer | found by discovery on the network; the deck shows the pairing code; LOAD the peer's first file; unsealed sessions for now; "let's just get a proof of concept" (built, held on its branch) |
| The jog wheel's CDJ mode | "it's temp + bend. it's like speeding up and having the tempo pick up to it. let's make sure we have specs for each mode": a spec of every mode is being written before more wheel code; the wheel's branches are held |

Since: the deck's own 9P server, discovery, pairing with CANCEL and the peer as a source for LOAD are built (the files session, Colin's choice); the jog wheel to the modes spec (notes/jog-modes.md, every question answered: one tempo a deck, a tempo lock); the brake and start overlay; settings kept in the drive's `deck.conf`; the settings menu with INFO; the jog's display written. What waits on the next trip: MENU and the browse press charted (the menu, PAIR and CANCEL bound), the counts a jog turns, the wheel's feel, the jog display taken, both decks scrolling, DM3, and the 9P runs against Colin's own `zlktr serve` (no tunnel).

## The development machine

Docker Desktop must be running for `zig build test`, the root image and the stick's image;
`xs lease status` shows who holds the emulator's places before a `test-deck`. Timing on the
emulator follows the host's load: a slow run is first the host's, not the test's.
