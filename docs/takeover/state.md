# Where zlktr-xz stands

What is true now, for whoever picks the project up. It says only the present: what was
decided is in [decisions.md](decisions.md), how the project came to be is in
[inventory.md](inventory.md) (the 2026-11-22 record, frozen) and the git log. Written by the
coordinator at each merge that changes any line here; last 2026-11-26, at `main` `5b80cdf`.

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
and the peer as a source for LOAD; the supervisor's orderly stop by signal; the jog and controls rebuilt on a jog tracker and one platter state machine (spec/controls.md; CDJ paused); the NETWORK tab and 9P file browser.

## On the unit

**Offline from 2026-11-26 for a few days** (Colin away). Nothing waits on it: work goes on
against the emulator, and the list below is for his return.

| | |
|---|---|
| Selected and running at the last look | `zlktr-utility-5b80cdf-d089d79a`: main `5b80cdf`, kernel `8088cc78`, booted by TFTP; deck started, 9P serving, stick mounted |
| The way back | `zlktr-utility-f5cf0fa-33f72e0a` (kernel `bd03c76e`, proven 2026-11-26); `zlktr-utility-939c14fd1b2e`, the image the goal was heard on |
| Restarting | `xs unit ssh -- reboot`. The loader ARPs this Mac once, with no retry, over a Wi-Fi relay, and sometimes misses: then it boots recovery on NAND B (`xzii.source=nand-b` in /proc/cmdline). Restart again, or `xs load` the image. uboot proposes more ARP tries to Colin |
| The microcontroller links | a frame cut by a restart left a link slipped (6 or 3 bits); kernel `bd03c76e` realigns, `8088cc78` stops each link after its transfer at a restart, kexec or halt. Read `realigned` in /sys/kernel/debug/mculink/{power,panel} at each boot with how the unit got there, for the linux session |

## The build and its checks

`kernel.lock` is `8088cc78` (xz-linux `10f4c827`). QEMU in place is `8dee9dd5cebc` (xz-emu
`ac32aff`). The whole `test-deck` is five starts: 18 test binaries (far-jog-machine is the
jog's far cases), the boot, the restart by the switch, the restart asked by SIGTERM, and the
root; it passed on `5b80cdf`. A test that fails once in a whole run and passes alone is a
broken test or a real race, never a pass.

zlktr-core is read from its working tree beside the main checkout; a change there can break a
build here.

## Held, parked, and not merged

| Branch | State | Why |
|---|---|---|
| `tdm-trial-t2`, `tdm-trial-t2-silent`, `audio-shape` | parked | TDM parked by Colin, 2026-11-24; kernel trial key `847ae381` unused |
| `deck-platter`, `jog-read-note`, `knob-said`, `jog-at`, `jog-diagnostics` | dropped | superseded by the jog rebuild |
| `review/firmware-inventory-20261124`, `review/architecture-memory-20261124` | reviews in progress | their sessions hand over what they find |
| `draw-wave`, `draw-overview`, `draw-join`, `scroll-trial`, `peer-volume` | stale | superseded; their owners to confirm and delete |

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

What Colin's return settles, in order:

1. The jog: light spins on a stopped deck track and stop where the platter stops; a press
   after a spin lands where the hand is; no warble on a steady drag; a scratch stopped dead
   stays put; after his spins, pull the trace (`touch /run/deck-trace.ask`, then
   /run/deck-1.trace and deck-2.trace) and the episode lines.
2. The knob: brake at both stops; SHIFT + knob the start; JOG MODE (VINYL) + knob the lift
   (D122), shown on the panel.
3. The power switch off: the fade, the stick unmounted, the power-off.
4. The 9P browser against his `zlktr serve`: NETWORK tab, pairing, browse, LOAD; then wired,
   a pulled cable (M4), both decks playing.
5. Ten whole jog turns reading 64,800 counts; the link slip counters across restarts.

## The development machine

Docker Desktop must be running for `zig build test`, the root image and the stick's image.
`xs lease status` shows who holds the emulator's two places. A run while the host's load is
above 12 says nothing of a budget.
