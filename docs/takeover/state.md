# Where zlktr-xz stands

What is true now, for whoever picks the project up. It says only the present: what was
decided is in [decisions.md](decisions.md), how the project came to be is in
[inventory.md](inventory.md) (the 2026-11-22 record, frozen) and the git log. Written by the
coordinator at each merge that changes any line here; last 2026-11-24, at `main` `caec554`.

## Read first

| For | Read |
|---|---|
| The rules | [AGENTS.md](../../AGENTS.md) |
| Colin's decisions, what is not his, what conflicts, what waits on him | [decisions.md](decisions.md) |
| What a component does | its spec: `docs/components/<component>/spec/` ([deck](../components/deck/spec/), [supervisor](../components/supervisor/spec/README.md)) |
| What xzii's positions left, and what is unproven on the unit | [ledger.md](ledger.md) |
| Evidence: manuals, firmware, the unit's flash, sittings' captures | `../xz-vault/README.md` (never in git) |

A plan under `notes/` is a working record of how a spec was reached; where a plan and a spec
disagree, the spec is what is built and the plan is stale.

## The goal (Colin, 2026-11-23)

"I want to load file from a drive, load into a deck, press play sound comes out with temp adj
changing the pitch. UI can be extremely limited. Track, and stretch goal of wave form,
scroll. Play again pauses. If we get this, we have this basics."

Heard on the unit on 2026-11-23 at about 22:45. Since then main carries: WAV, AIFF, FLAC and MP3
loads through a 4 MiB load window; embedded artwork; both decks scrolling; the sockets named
by the panel; settings kept in `deck.conf`; the settings menu with INFO; the jog display;
the jog modes (one tempo a deck, a tempo lock); the deck's own 9P server, discovery, pairing
and the peer as a source for LOAD; the supervisor's orderly stop by signal.

## On the unit

| | |
|---|---|
| Selected (the next boot) | `zlktr-utility-caec554-4948a58b`: main `caec554`, root `4948a58b…`, kernel `bd03c76e` |
| Running at the last look | `zlktr-utility-0bcbebe-33ed6d76` (main `0bcbebe`, the same kernel): deck started, the stick mounted, the power link clean |
| The way back | `zlktr-utility-939c14fd1b2e`, the image the goal was heard on |
| How to restart onto the selected image | `xs unit ssh -- reboot`: the supervisor's orderly stop (the program's fade, its drives let go, the sticks unmounted), then the loader by TFTP; `poweroff` the same then off |
| The power link | every reply rejected on its check from a frame slipped 6 bits (found 2026-11-24); kernel `bd03c76e` realigns it, its counter `realigned` in `/sys/kernel/debug/mculink/power`; on the unit since, the controller has been in step without needing it |

The coordinator packages, selects and kexecs images itself (`xs`, `XZII_HOLDER=zlktr-xz`);
an image goes to the unit from a `main` that passed its checks, and the image proven on the
unit is kept as the way back.

## The build and its checks

`kernel.lock` is `bd03c76e` (xz-linux `414352c4`). QEMU in place is `8dee9dd5cebc` (xz-emu
`ac32aff`). The whole `test-deck` is five starts: 17 test binaries, the boot, the restart by
the switch, the restart asked by SIGTERM, and the root; it passed on `13a48c3` with this
kernel. Merges since ran the areas their changes touch (AGENTS.md's tables).

zlktr-core is read from its working tree beside the main checkout; a change there can break a
build here (2026-11-24: core's late-request rule failed `files.peer` until `peer-late` was
merged).

## Held, parked, and not merged

| Branch | State | Why |
|---|---|---|
| `deck-platter`, `jog-read-note`, `knob-said`, `jog-at` | held | the jog, knob, overlay and controls work is frozen until Colin has read the docs audit (2026-11-24); `jog-at` is dropped (decks read their jog) |
| `tdm-trial-t2`, `tdm-trial-t2-silent`, `audio-shape` | parked | TDM parked by Colin, 2026-11-24 (decisions.md); kernel trial key `847ae381` stays unused |
| `review/firmware-inventory-20261124`, `review/architecture-memory-20261124` | reviews in progress | their sessions hand over what they find |
| `draw-wave`, `draw-overview`, `draw-join`, `scroll-trial`, `peer-volume` | stale | superseded by work merged since; their owners to confirm and delete |

## Sessions

| Session | Holds |
|---|---|
| zlktr-xz (the coordinator, the main checkout) | reviews, the checks, merges, `docs/takeover/`, the unit's images |
| Deck thread architecture and performance | the deck thread, audio out, the deck's state, the supervisor's stop |
| Filesystem and cache abstraction layer | `src/deck/files/`, `src/deck/disk/`, the 9P peer as a source |
| Sinc engine build and design | `src/deck/dsp/`, `src/deck/sinc/`, `src/deck/engine/block.zig` |
| Prototype refactoring and architecture plan | the controls thread (held) |
| Jog wheel interface development, UI port development plan | the jog's link and display, the screen (jog work held) |
| Architecture memory review issues | the architecture review's fixes (AR1 to AR6 merged) |

Beside the project: `emu`, `linux` and "Linux kernel audio drivers", `xzii-services`,
`zlktr-core` and its 9P session, `uboot`.

## Next at the unit

What a sitting with Colin reads, in order of what it settles:

1. JOG MODE (VINYL/CDJ) and TEMPO RESET: do they act? They arrive on the jog links, which pass
   every check, so a failure is the program's.
2. The power switch off: the fade, the stick unmounted, the power-off (the power link's fix
   on the unit).
3. The links chart during scratches, the knob at rest and at its stops, SHIFT; INFO's power
   link replies a second; the counts a jog turns; the jog display's frames.
4. Both decks scrolling; DM3 with an 11-minute file; a few of Colin's own tagged files.
5. The 9P peer wired (not Wi-Fi), a pulled cable (M4), both decks playing; pairing at the deck
   and LOAD from Colin's `zlktr serve`.

## The development machine

Docker Desktop must be running for `zig build test`, the root image and the stick's image.
`xs lease status` shows who holds the emulator's two places. A run while the host's load is
above 12 says nothing of a budget.
