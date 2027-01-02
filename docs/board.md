# XZ development status

Use the specs for implementation details and test boundaries. A model test
checks logic, a machine test checks integration, and a physical observation
checks the actual controls, display and sound. Keep these distinctions when
updating this page.

## Playback and controls

The [deck foundation plan](components/deck/foundation-plan.md) says what of a
deck is still to move to Core, and lists the readings owed at the unit in one
place.
The [control surface](components/deck/spec/surface.md) is proposed: a keyboard,
each level from a setting, and a frame only when something changed, in the
order of ZLKTR-Core's `docs/ui-plan.md`. Its pointer is built.

| Area | Implemented | Next decision or check |
|---|---|---|
| [Jog](components/deck/spec/controls.md) | Absolute count, direction, touch, period, key edges and link loss. Core tracks platter position. VINYL is the supported mode. | Replay scratches, fast turns, coasting, rest and release against real replies before changing thresholds. Check drift and the initial movement under touch. |
| [Deck](components/deck/spec/deck.md) and [engine](components/deck/spec/engine.md) | CUE, hot cues, beat loops, quantize, points, jumps and slip. Grids come from tags. The deck retains edits until unload. | Decide persistence and IN ADJUST when the loop start passes the playhead. Check slip feel, hold thresholds and pad response. Automatic beat analysis and stem mixing remain open. |
| [Deck thread](components/deck/spec/deck-thread.md) | Each deck owns its audio and jog. | Measure the deck's turn cost on the unit after the time-ordered turn (jog replies and events merged by time), before any unit sitting that judges audio timing; the emulator's times say nothing of it. Measure it with active jog displays, exercise pad events at the far end, and include track marks in replay. |
| [Machine](components/deck/spec/machine.md) | One state machine orders start, release of silent audio and stop. Standby is the erp controller's, asked through the supervisor's power-off; seen on the unit. | Measure warm restart clicks separately from power cycling. Verify output sequencing on the hardware. Decide automatic standby policy. Say on the screen when SHIFT with the standby key is refused (a deck plays) or cannot be asked (a delivered program): today the unit gives no sign; owner, the deck's screen work. |
| [Links](components/deck/spec/links.md) | Jog PLAY, CUE and loop lights, the pad mode keys', HOT CUE pads', RELOOP's, SLIP's and REV's lights, QUANTIZE's, BROWSE's and MENU's, mixer settings and control decoding. | Verify light patterns and polarity, mode and pad lights, mixer and USB routes, erp fields and knob endpoints. Confirm whether the first turn after a preset should bypass pickup. |
| [Jog display](components/deck/spec/jog-display.md) and [screen](components/deck/spec/screen.md) | Tempo, cue and loop information, waveform, overlays, menus and a USB pointing device's cursor. | Check physical legibility, backlight, overlay timing and color selection. Verify stored loops on the jog and distinguish the LCD from the physical lights. |

## Media and services

| Area | Implemented | Next decision or check |
|---|---|---|
| [Drives](components/deck/spec/files.md) | exFAT mounting, browsing, LOAD, streaming, settings and eject. | Exercise removal during reads, full and read-only media, invalid settings and failed unmounts. Confirm browser behavior while closed. |
| [Library](components/deck/spec/library.md) | File browsing works without a library. | The questions in Core's `docs/spec/library.md`, which cover where plays and points are kept. |
| [Network](components/deck/spec/net.md) | Direct LAN discovery, pairing, browsing and streamed playback. Session keys are volatile. | Check silent peers, connection deadlines, interface loss, replacement, simultaneous decks and full read paths with a real peer. Check a play reported to a real peer, and the right channel's on-air byte at the unit. |
| [Supervisor](components/supervisor/spec/README.md) and [recovery](components/recovery/spec/README.md) | PID 1, watchdog, restart, root images and recovery tools. | Check repeated failure policy, shutdown signal coverage and boot handoff. Qualify recovery and release separately. |
| [Maintenance](components/maintenance/spec/README.md) | Nothing: planned. The menu in recovery for an update from a stick, formats, backups, restarts and a self test, with every write a tool it starts. | In this order, each with its first user: the supervisor's part (the stop's wait for a tool that holds the unit's lock, a restart with a mode, a loaded kernel started only when the program has ended, and at a program's give-up the restart with `failed` or the backlight put out); the files both programs use moved into one module; the program with no writes, which waits on those two, on Core's box, painter and parts, on `zlktr-load` and on a recovery kernel with the touch driver, the mixer's link, the restart's modes and the picture kept when a program goes away; then the operations, one tool at a time, and the deck's row, which wait on the tools' document with its menu, progress file and word landed, and on a recovery kernel that mounts a stick (USB host, storage, exFAT). The self test comes after the program with no writes, and waits on `zlktr-state` in the image, on the control map telling every key by name, and for its lights on the probe's walk of them on the unit; its jogs and key lights wait on a recovery kernel that drives them. What reads the mixer's link waits for the sitting its spec names. |

## What moves to Core

Core supplies the portable deck model, platter, resampling, codecs, drawing,
scene, settings, protocol and library primitives. Keep register layouts, link
ordering, GPIOs, audio devices, thread scheduling and physical display submission
in XZ. Consolidate shared navigation and volume logic behind bounded interfaces
as the desktop and deck adopt them. Check both consumers when changing a contract.

## Integration

Use [the test matrix](../AGENTS.md#test-selection) and [integration procedure](landing.md).
Check reproducible package inputs, bounded storage use and the pinned emulator
and kernel when changing image generation. Report release, emulator and hardware
coverage separately. No host result qualifies a flash operation.

## Build

| Area | Implemented | Next decision or check |
|---|---|---|
| Finding other projects | Core and ZLKTR-Tools are Zig packages fetched at the commits in `build.zig.zon`. The emulator, kernel and services projects are found by `zbuild/sibling.zig` from Git's directories. | Give the other projects one stated path, then remove `sibling.zig`'s layout search. |
| A forked Core | `zig build --fork=DIRECTORY` builds against a checkout of Core or of ZLKTR-Tools. `root`, `recovery-root` and `system-volume` refuse either without `-Dcore-unpinned`. | A deck binary built with a fork and delivered with `xs deck` is not refused. Add a named delivery step that refuses. |
