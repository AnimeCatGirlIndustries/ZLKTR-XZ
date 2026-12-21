# Deck foundation plan

Cue, hot cues, loops and slip are built in Core's model and bound to the
controls, but they rest on a jog, a key map, lights and jog-display frames
that have not been observed on the unit at the current revision. This plan
closes that base. Cue, loop and further deck functions resume when the
[exit criteria](#exit-criteria) hold.

Status: proposed. The stages needing the unit wait on the owner's direction
to deliver a build and on a sitting at the controls. On acceptance the state
table and readings below move to [the board](../../board.md) and the specs;
this file keeps the stages, boundaries and exit criteria.

## Where the base stands

The unit runs deck build `8a878cf` with Core `92a8597`. Main is `0444bc7`
with Core `548fe48`, 47 and 58 commits later. Core's deck model, marks,
hot cues, loops, quantize, slip, CUE at the jog, and the jog display's
tempo and hot cues have therefore never run on the unit.

| Area | Model tests | Emulator | Unit |
|---|---|---|---|
| Jog reply, tracker, platter | Reply parsing here; tracker, platter and model in Core | Hold through wrap, let-go on a stopped deck, dead stop, link loss, PLAY, CUE. No nudge, spin on a playing deck, hold by motion, coast or scrub | Two slow quarter turns, three touches and one let-go (2026-11-23), replayed. No scratch, fast move, spin or coast. `counts_a_turn` and every `deck.jog` threshold unset |
| PLAY and CUE | Core | Far-end PLAY and CUE | None. A press is taken 3 to 10 ms late, a first value |
| Tempo | Slider line, catch-up, reset, lock | Slider to surface, ±8% pitch | Slider bytes from one unit. Direction on stock unconfirmed. Range fixed at ±10%; no range selection or master tempo in Core |
| Control map | Decoder | Candidate bits pressed by a test's frames | Loop keys, SLIP, pads, pad modes, 4 BEAT, CALL, MEMORY and DELETE never pressed |
| Jog lights | Patterns in `jog_view.zig` | Steady playing lights only; no blink compared | No light watched. Patterns were each seen once or twice on stock's wire |
| Jog display | Record builders and view | Bytes at the socket; nothing draws a jog display | Our frames have never been seen drawn |
| Deck and pad lights | None | Light blocks reach the socket undecoded | Not driven: no caller of `MCULINK_IOC_POWER_SET` in `src/` |
| Deck thread | Phases, block, report | Lifecycle | Turn cost measured before the thread read its jog |

### Readings from the unit, 2026-12-21

Taken over SSH from the owner's unit in the deck program's standby, kernel
7.3.4, image `dd16c3f069b0`, deck build `8a878cf`, about 25,000 s after
start. Nothing was loaded or played during this start.

| Reading | Value |
|---|---|
| Deck thread period, 8,191 blocks a deck | Mean 2,902 µs, range 2,774 to 3,030 µs, none late |
| Deck turn cost | Mean 49 to 52 µs, longest 271 µs, 0 over budget, 0 underruns |
| Platter at rest | Each deck held one count for the 23.8 s trace; no reply record arrived |
| Link transfers over 10.05 s | Each jog 1,586 a second, mixer 2,239, power controller 490 |
| Link errors since start | 0 errors, drops, bad checks, realignments or stalls in 39.5 M jog and 56.3 M mixer transfers |
| Draw thread | Reads missed 599, about one every 40 s, still counting in standby while frames stay at 1,317,875. Periods late 0, longest submit 17.6 ms |
| Load average | 4.3 to 4.4 in standby |

The jog rate is below the 1,672 a second recorded for an earlier kernel.
Whether standby or the kernel explains it is unread. The draw thread's
missed reads and the standby load are undiagnosed.

## Stages

Each stage names its check. Stages 1 to 4 need main on the unit (stage 0).
Stage 5 and the model work in stage 1 do not.

### 0. Main on the unit

Two routes put main's deck program on the unit. The owner chooses.

| Route | Delivers | Cost |
|---|---|---|
| One image with the standby work | Main plus the agreed `topic/power-standby` revisions, its kernel and loader, in one delivery and one sitting | Flash writes for the kernel slot and loader; waits for that work |
| `xs deck` now | The program alone over the running image. `xs deck --back` restores the image's program | No flash write. Reply timing is repeated after the later kernel |

Before each sitting read the selected image from `xs list` and
`zlktr.image` and `zlktr.source` from the unit's command line, and record
both with the readings: a restart can boot a selected network image in
place of the flash image. Hold the `unit` lease for each sitting and keep
the level down for restarts.

`xs deck` replaces the program only. The unit keeps the kernel and root of
its flash image, made at `8a878cf`, whose `kernel.lock` names key
`b895ea0c`; main's names `2f0e990a`. The running kernel reports 7.3.4 and
no build key, so the key is taken from that revision's lock, not read from
the unit. Between `8a878cf` and main the program's kernel boundary is
unchanged: `links/Link.zig`, `Reader.zig` and `record.zig` are identical,
the only `mculink` calls remain outputs and outputs-state (numbers 1 and 2),
and `src/os` gained only standard socket requests. Main's program needs
nothing of the newer kernel. If the check below fails on a kernel
difference, stage 0 becomes an image delivery, which is a separate request.

The standby work changes the link driver, so a later kernel will reach the
unit. Counts a turn, touch flicker, friction and a hand's speeds are
properties of the jog and its firmware and stand across kernels. Reply
timing (stage 1 step 5) is the driver's: repeat that step and the replay on
the new kernel.

Check: the log names main's build and Core `548fe48`; both jogs' link
statistics show no bad check; a track loads and plays on each deck.

### 1. Jog on the unit

1. Extend `tools/test jog` to run Core's tracker, platter and deck model
   tests, `control/jog_view.zig` and `engine/deck.zig`. It now runs 31
   cases covering reply parsing and display records only.
2. Record marks in the trace so a pad, a loop of beats, a stored loop and a
   beat jump replay. Then replay a trace the program wrote block for block
   ([controls.md](spec/controls.md), "Not yet done"). Replace the remote
   busy wait in `tools/jog-replay/capture.py` with a sleep; it spins a
   shell on the unit's shared cores for the whole recording.
3. Run the recording sitting, parts A to H of [controls.md](spec/controls.md).
   Part A settles `counts_a_turn`: ten marked turns read 64,800 if it is
   6,480. The quarter turns of 2026-11-23 read 1,720 to 1,753, nearer 7,000.
4. Set every `deck.jog` threshold and Core's platter numbers from the
   recording, each with its statistic and margin beside its value. Replay
   the recording with the new values before changing `config.zig`.
5. From the recording's reply times, state whether a moving platter's reply
   changes at every transfer and the spread of the driver's timestamp. The
   driver queues 64 records and drops the oldest: 38 ms at one changed
   reply a transfer. Size the deck's read of it against the result.
6. Add far-end cases for a nudge, a spin on a playing deck, a hold by
   motion, a coast and a scrub, driven by replies cut from the recording.
7. Check drift at rest and the first movement under touch on a playing
   deck, and CUE under a held and a spinning platter.

Check: no threshold in `config.zig` or Core is labelled a first guess; the
recording replays with no differing block and no episode strays from the
platter by more than the band it was set with; then the owner accepts the
feel of a scratch, a spin, a catch and a nudge.

### 2. Transport and tempo

1. Press PLAY and CUE on each deck at the unit: start, stop, cue set,
   preview and return. Record the press latency from the trace, from the
   reply's timestamp to the first block it changes. The limit is 10 ms: one
   key debounce of 1.7 ms, two transfers and at most two periods of 2,902 µs.
   A longer press is a defect in the deck's read and is fixed in this stage.
2. Confirm which way a TEMPO slider is faster against the panel's legend.
3. Decide tempo range selection and master tempo. The jog status record
   carries both fields; this program sends constants copied from a capture,
   different on each deck. Either build them in Core and send their state,
   or send one stated constant on both decks.
4. Show the tempo's lock and caught state, which no display carries.

Check: the trace of each press matches the model; the jog display's tempo
fields are derived from deck state.

### 3. Key map

One sitting under the links chart: press each loop key, SLIP, each pad in
each pad mode, the mode keys, 4 BEAT, CALL, MEMORY, DELETE and QUANTIZE on
both decks. Correct `links/control_map.zig` and promote the rows from
candidate. Try `loop_hold_ms` (700) and the SLIP defaults in the same
sitting. Add one machine case that presses a pad on a deck whose track has
marks; none exists.

Check: no candidate row remains in [links.md](spec/links.md); each key's
bit is cited from the sitting.

### 4. Lights and jog display

1. Watch the jog's PLAY, CUE, LOOP IN and LOOP OUT lights and its ring for
   each deck state, and state each pattern's period. Compare blinks in the
   emulator's far cases, which now compare steady lights only.
2. Look at each jog display in its three modes with a track loaded: tempo,
   position, cue, loop, hot cues and slip. Our frames have never been seen.
3. Reconcile the cadence of record kinds `2d`, `30` and `3f`: this program
   sends them every round and stock sends them on change.
4. Deck, pad and mode-key lights go through the power controller's frame.
   That frame, the light blocks and the machine's states belong to the
   standby work on `topic/power-standby`, which produces the output map
   (the power controller's light blocks, the GPIO lights and jog byte 6)
   from a charting sitting. This plan supplies the per-deck light state as
   its input.

Check: [jog-display.md](spec/jog-display.md) and [links.md](spec/links.md)
state observed patterns; the pad lights follow the pad mode at the unit.

### 5. Timing and consistency

1. Measure the deck turn at main on the unit with a jog turning, both jog
   displays active and both decks playing, and with the whole program over
   two periods ([deck-thread.md](spec/deck-thread.md), [audio.md](spec/audio.md)).
   The limit is `turn_budget_us`, 1,000 µs a deck, so both turns and their
   wakes fit one period of 2,902 µs. It passes with no turn over budget and
   no underrun in ten minutes. A turn over it is counted and the block is
   still made; a repeat is reduced by moving work off the turn.
2. Name the cause of the draw thread's missed reads: which publication
   loses the read and whether a frame showed an old value. It closes with
   the cause stated and either no missed read in ten minutes or a stated
   bound on the staleness, read while the program runs. The load average
   and missed reads in the dark standby are not pursued: `topic/power-standby`
   replaces that state with the power controller's own standby.
3. Fix the partial-write replay defect in [audio.md](spec/audio.md).
4. Document the `fade` and `start` commands in [deck.md](spec/deck.md),
   which lists neither. Bind Core's `loop_halve` or ask Core to remove it;
   this program reaches halving another way.
5. Correct this repository's specs that contradict the code:

| Document | Stale statement |
|---|---|
| [controls.md](spec/controls.md), [deck.md](spec/deck.md) | CUE "ignored in every state"; command size 16 bytes (12); outputs listed as a step effect; `control.stop_within_ms` (`let_go_within_ms`); file line counts |
| [architecture.md](../../architecture.md), [deck-thread.md](spec/deck-thread.md) | Decks stop before controls (controls stop first); a full ring drops events; the platter in the report; a panel link read |
| [links.md](spec/links.md) | `Link.Use.read`; the reader's skipped result |
| [engine.md](spec/engine.md) | The section kept from before the cue and loop plan |

Check: `tools/test jog`, `tools/test xz` and `tools/test core` pass; each
row above is corrected or deleted.

## The controls and display proposal

[The surface proposal](https://github.com/AnimeCatGirlIndustries/ZLKTR-XZ/blob/2e4c9ff81a3774ae2940cfe510e2422bb89609cb/docs/components/deck/spec/surface.md)
is absorbed in this order.

| Its phase | Placement |
|---|---|
| 0 and 1, no behaviour change | After stage 1. Its equivalence cases use the recording and the block-for-block replay |
| 2, deck-control rules to Core | After stage 3, when the key map is fixed |
| 3, lights | Stage 4, with the output map |
| 4, standby in the view | Decided on `topic/power-standby`, which owns the machine states and ends standby in the power controller's supply-off state |
| 5, trace generated from Core types | After stage 1's thresholds are set. It rewrites the trace the tuning depends on |

## Boundaries with other work

| Work | Owns | This plan's contact |
|---|---|---|
| Standby | The power controller's frame, the light blocks, the machine's states, the link driver | Stage 4 takes the output map and supplies per-deck light state |
| Library | `src/deck/disk/`, `src/deck/files/` and the peer side of the disk and network threads | A load waiting behind a directory listing delays stage 2's load-to-play check; it is fixed there |

Stale statements found in other repositories are reported, not edited here.

| Finding | Owner |
|---|---|
| Linux `mculink` status and mixer spec cite `deck/input/outframe.zig` and `links/idle_frames.zig`, which do not exist | The next change landing in Linux, expected from the standby work |
| Core's deck and design specs cite open-item numbers no longer in `open.md` | The library plan's first phase |

## Exit criteria

- Main's deck program runs on the unit and its build is read from the log.
- `counts_a_turn` and every jog threshold are set from a recording that
  replays without a differing block.
- PLAY, CUE and the TEMPO slider are observed on both decks.
- Every key the cue and loop functions read is confirmed at the unit.
- The jog's lights and display are observed for play, cue and loop states.
- The deck turn is measured at main with jogs and displays active.

## Decisions for the owner

| Decision | Needed for |
|---|---|
| Deliver main to the unit: one image with the standby work, or `xs deck` now | Stages 1 to 4 |
| Two sittings at the controls: the jog recording, then keys, lights and displays | Stages 1, 3 and 4 |
| Build tempo range and master tempo now, or send a stated constant | Stage 2 |
| Absorb the surface proposal in the order above | After stage 1 |
