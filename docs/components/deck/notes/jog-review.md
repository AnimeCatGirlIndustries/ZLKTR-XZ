# The jog's scratch and CDJ code: a review for Colin

For Colin's review of the jog code (D111): what it assumes, how a hand's movement becomes
sound, what causes each symptom he reported, and what a sound base would be. It was written
from the code on `main` at `702c985`, the decisions register, the jog notes, and the links
chart of the sitting of 2026-11-23 (`../xz-vault/sittings/20261123-first-trip-zlktr/`).
CDJ is reviewed against D114 ("cdj need to adjust tempo as spun and match, it doesn't catch
up"), which supersedes D110.

Each finding is marked as **read** (seen in the code), **measured** (a figure below from the
sitting's log or from a model of the code's arithmetic), or **inference**. The model is a
short program that redoes the held platter's arithmetic (`engine/deck.zig:356-374`, with the
block's straight-line step from `sinc/position.zig:107-112`) on jog replies made to the
sitting's pattern. It is not the code itself, and it ignores rounding below a frame. Where it
needs the controls thread's latency it assumes 0.05 to 2 ms, which nobody has measured on
the unit. The scripts were scratch and are not kept.

## 1. What the code assumes

| # | Assumption | Where | Backed by |
|---|---|---|---|
| A1 | The controls thread reads the jog's link and sends the deck commands; the deck never sees the link | `threads/Controls.zig:21-22`, `:189`; `control/step.zig:145-157` | nobody (N8); against D44 and D55 ("Yes, decks read their jog"), not applied |
| A2 | A jog reply is a count and a meaning. The reply's kernel time is used only for SHIFT's cool-down and goes no further | `engine/command.zig:41-44`; `control/step.zig:148`, `:372-376` | nobody (N6). The prototype plan wanted "from two replies, a speed" (`prototype-plan.md:233-234`) |
| A3 | A held platter's speed is the counts that reached the deck in one 2.9 ms block, plus 0.34 of the gap to the platter's place | `engine/deck.zig:356-362`; `config.zig:216-225` | nobody (N6); the 0.34 is derived, not tuned |
| A4 | The place is absolute only inside one hold: the anchor is wherever the deck is when the hold command reaches it, plus every count since | `engine/deck.zig:87-94`, `:256-259`, `:357` | D38 ("keep its position and not drift"), for within a hold |
| A5 | The touch bit marks when the hand lands and when it leaves | `control/step.zig:162-167`; `control/jog.zig:74-87` | nobody. **Measured false**: the bit lags the hand (section 3) |
| A6 | A touch bit that goes off is a let-go at once (no debounce) | `control/step.zig:164` | nobody. A 25 ms window was approved by the coordinator (N25) and is parked on a held branch |
| A7 | Every count is movement. There is no dead band at rest | `engine/deck.zig:266`, `:356-362` | nobody |
| A8 | A step under 1/1024 of the record's speed is silence, cut hard with no fade | `config.zig:165`; `engine/block.zig:119`, `:136-140` | D24 (a threshold, "tune later"); the hard cut is nobody's |
| A9 | 7,000 counts a turn | `config.zig:186-189` | an estimate from quarter turns |
| A10 | A turn is 1.8 s of the track (33 1/3) | `config.zig:191-194` | D40 |
| A11 | Each block's step runs in a straight line from the last block's, including the first block of a grab | `engine/deck.zig:369-374` | D26 for the wheel; nobody for the grab |
| A12 | Let go, the motor starts from the hand's last step and moves at the start or brake time's rate, defined as 0 to 1.0 in that time | `engine/deck.zig:247-251`, `:284-288`, `:348-350` | nobody (N7); D112 asks for a let-go setting of its own |
| A13 | A flick faster than 8x is held at 8x, and the place catches up after the hand slows | `engine/deck.zig:366`; `sinc/resample.zig:52` | N11 (8 is a proposal) |
| A14 | Nudge: 250,000 ppm for a turn a second, at most 4%, read over 8 blocks | `config.zig:196-210`; `engine/deck.zig:293-300` | D39 ("a few percent"); the numbers are N4 |
| A15 | Scrub: 30 s of the track a turn, one jump (a cut) a reply | `config.zig:212-214`; `engine/deck.zig:268-274` | N5; MQ8 "as proposed" |
| A16 | CDJ: the counts turned since the hand landed are summed into the deck's tempo at once, 7 ppm a count; the controls own it | `control/step.zig:149-155`; `control/tempo.zig:65-80` | D46, D48, D114 for the behaviour, which the code matches; N2 and N3 for where it is held and how much; C3 is open |
| A17 | A reply after a gap is a level. In CDJ its counts do not move the tempo; an untouched turning jog is `free` for that reply, not a nudge | `control/step.zig:149`, `:156`; `links/control_map.zig:216` | nobody |
| A18 | The jog's own period field (bytes 10-11, smaller when the platter turns faster) is decoded and discarded | `links/control_map.zig:64-66`, `:102-104` | nobody |

## 2. How it works today

```
platter -> jog's microcontroller --(link, kernel time)--> deck-controls (core 2, default class)
        --(ring: {count, meaning})--> deck-1/2 (core 3, FIFO 80) --(block)--> device --> DAC
```

1. **The jog's microcontroller.** It holds a 16-bit counter, the touch bit, a direction bit
   and the period, and exchanges a frame when it raises its ready line. The driver delivers a
   reply only when the reply changes, stamped with the kernel's time (`links/record.zig:5-8`).
   Measured at the sitting: replies came about 2 ms apart while the platter moved (median
   2 ms, at the log's 1 ms resolution), 1 to 4 counts each in a quarter turn of about 2 s,
   and none at rest.
2. **The controls thread** (`deck-controls`, default class, core 2, sharing the core with
   drawing, the disk thread and the network). An io_uring poll wakes it. It decodes the reply
   (`control_map`), and `step` decides the meaning (free, hold, nudge, scrub, or CDJ's tempo)
   and pushes `jog {count, as}` onto the deck's ring. Its latency is whatever the scheduler
   gives it behind the other three threads, and nobody has measured it on the unit.
3. **The deck's thread** (`deck-1`/`deck-2`, FIFO 80, core 3). Once a turn, every 2.9 ms on
   the device's call, it takes up to 16 commands and applies them (`engine/deck.zig:next`).
   A command waits 0 to 2.9 ms for the turn.
4. **The block** (`engine/deck.zig:render`). While held, the step is this block's counts as
   frames, plus 0.34 of the gap to the platter's place, divided over 128 frames. The step
   runs in a line from the last block's step, and the sinc engine makes the 128 frames.
5. **The device.** It holds two periods, so a block is heard up to 5.8 ms after it is written
   (`config.zig:349-355`).

From a hand's move to the ear: the reply's exchange, plus the controls thread's latency, plus
0 to 2.9 ms waiting for a turn, plus one block (2.9 ms), plus up to 5.8 ms in the device.
That is about 9 to 12 ms before the controls thread's share. **A grab waits a further 15 to
135 ms for the touch bit** (section 3).

## 3. His symptoms, traced

### "Still warbles"

**Main cause: A3, measured.** A hand moving steadily delivers about 8 counts every ~2 ms. A
block is 2.9 ms, so it catches one reply or two, and its speed term swings about 2:1 from
block to block. The follow term puts the place right on average (the mean speed comes out
1.000), but the pitch is heard block by block.

| A steady hand at the record's own speed, in the model | Heard speed per block (the mean of each block's two ends) |
|---|---|
| Replies every 2.000 ms exactly, no thread latency | 0.54 to 1.13 (-1084 to +209 cents) |
| Replies 1 to 3 ms apart, no thread latency | 0.35 to 1.71 |
| Replies 1 to 3 ms apart, controls latency 0.05 to 2 ms | 0.08 to 1.87 |
| For comparison, not built: the reply times kept, the platter read 3 to 6 ms behind the deck's clock and interpolated between replies | 0.96 to 1.04 (about ±70 cents, from the counter's whole counts) |

So the per-block count is the warble. The thread's latency makes it worse but is not the
root, and **moving the read to the deck's thread (D55) will not remove the warble on its
own**. Keeping the reply's time does.

Slow drags (measured, the model): at 5% of the record's speed the step per block runs from
-0.7 to 4.4 times the hand's speed; at 1%, from -1.2 to 11.9. A slow drag is heard as a train
of per-count chirps, one for each 11.3-frame count.

### "Doesn't track press after a spin"

1. **The touch bit lags the hand: measured, at 8 touches out of 8.** At every touch in the
   sitting, the counter began moving 15 to 135 ms before the touch bit came on (91, 38, 26
   and 15 ms on the left; 50, 24, 135 and 51 ms on the right). Until the bit comes, the code
   reads those counts as the rim: a nudge of at most 4% (`control/jog.zig:74-78`). A playing
   deck runs on at its speed, and the anchor is set where the deck is when the bit arrives
   (`engine/deck.zig:256-259`). At 1.0, a 40 ms lag is 1,764 frames, about 156 counts of
   platter, played past the point where the hand landed. **Read and measured; this is the
   likely main cause.**
2. **The grab runs on and backs up: measured, the model.** The first held block slides from
   the deck's previous step down to the hand's step (A11), so the deck runs past the anchor
   and the follow term pulls it back. With the hand dead still, grabbed at a step of 1.0 it
   runs 64 frames on, then plays 9 blocks backwards. At 3.0 it runs 194 frames on. At 8.0 it
   runs 516 frames on (12 ms of the track), then 11 blocks backwards at up to -1.4. After a
   spin this is a short backward chirp.
3. **A spin's let-go lasts long: read.** On let-go the motor takes the hand's step and moves
   toward the tempo at the start time's rate, which is defined as 0 to 1.0 in that time
   (`engine/deck.zig:284-288`). From a step of 8 that takes 7 times the start time: 4.9 s
   with the TURNTABLE preset (700 ms). A backward pull at -1.8 plays backwards for 1.8 times
   the start time before it turns. On a stopped deck with a brake of 0, a spin dies the
   moment the hand leaves. Either way, the deck under the next press is not where the hand
   expects it. **Inference** that he heard this.

### "A tendency to wander after holding the jog down for a while"

Within a hold there is no drift from integration. The place is the anchor plus every count,
summed whole (read, `engine/deck.zig:266`, `:357-361`; the test at `:733-768`). The causes are
elsewhere:

1. **The platter moves under a resting hand: measured.** In the "touched, not turned" touches
   (about 1 s each), the counter travelled 20 to 45 counts back and forth and ended -5 to +17
   counts from where it started. That is up to 193 frames (4.4 ms of the track). With no dead
   band (A7), every count is heard. In the model, one count out and back while held still
   gives 25 heard blocks of chirp.
2. **In CDJ mode the same counts move the locked tempo: read.** Each count is 7 ppm, summed
   (D48), so a resting hand's net 17 counts is 119 ppm, kept, and it adds up touch after
   touch. Counts in a reply after a gap are dropped from the tempo, though the count is
   noted (A17), so the tempo is not tied to the platter either.
3. **The late grab: measured (from 1 above).** The anchor is set 15 to 135 ms of play late,
   so a mark on the platter no longer sits at the sound it was put on. After the bit goes
   off, the counter still moved for 5 to 272 ms at every let-go (measured), and those counts
   go to the rim as nudges.
4. **A flicker of the touch bit re-anchors (A6): read, but not seen.** The sitting's 8 touches
   had no drop-out, so it is unproven as a cause.
5. **SHIFT under a resting hand: read.** A count with SHIFT held is a scrub jump of 189
   frames. A rocking hand gives jumps of thousands of frames, then a re-anchor at the
   cool-down's end.

Which of these he hears is **inference**. The first is always present when he holds the
platter. The second applies only in CDJ mode.

### "Etc."

- **A flick past 8x (A13), read.** The deck falls behind the platter and then catches up at
  up to 8x after the hand has stopped. D56's "quick movements totally cut out" may be the
  same thing, or the hard silence cut (A8). Inference.
- **The still threshold (A8), measured.** It silences only very slow movement: 13 blocks out
  of 990 at 1% of the record's speed, and none above. Where it bites, it cuts each count's
  chirp to silence with no fade.

### The earlier audit, checked

| Claim | Verdict |
|---|---|
| 1. The jog is read on the controls thread (default class, core 2), not the deck's | Right (`Controls.zig:189`; `threads/deck.zig:86`). But it is not the main cause of the warble (above) |
| 2. Only `{count, as}` reach the deck; speed is a block's counts, swinging 2:1 | Right, and worse than 2:1 once the controls thread's latency is added (0.08 to 1.87 in the model). The log gives about 2 ms between replies while moving, not 2.3 ms |
| 3. Slow moves fall under `still_below` into blocks of zeros with no fade | **Mostly wrong.** The threshold bites only below about 1% of the record's speed. Above that, slow moves are not silent: they are chirps, one a count. The hard cut without fade is right where it applies |
| 4. The touch release is not debounced | Right by reading. The sitting showed no flicker, so it is unproven as a cause. The touch's real fault is its lag at the grab, which the audit missed |
| 5. 7,000 counts a turn is an estimate | Right. The sitting's quarter turns read 1,753 and 1,720 to 1,724 counts, which gives 6,880 to 7,012 if they were exact quarter turns. A wrong value scales the 33 1/3 feel. It causes none of the symptoms, because place and speed use the same scale |
| 6. The let-go runs through the brake and start times | Right. It also takes longer the further the hand's speed is from the tempo (above) |

## 4. The basics a working scratch needs

Each item is an option with its trade-off. **Decided** means he has decided it; **choice**
means it is his to make.

| # | Basic | Options and trade-offs | Status |
|---|---|---|---|
| B1 | The deck's thread reads its own jog link | Removes the controls thread's scheduling from the path and puts touch, count and time on one thread. It costs a few microseconds a turn (one read and a decode a reply). The split is proposed in `jog-read.md` on the held branch `jog-read-note` | **decided** (D55); not built |
| B2 | The reply's time travels with its count | (a) the kernel's time of each reply: needed for anything below. (b) Also the microcontroller's period field as a direct speed: no quantizing of counts, but its unit is not charted, and it reads `ffff` at rest | (a) follows from D56 ("track exactly what the jog wheel is doing") and N25 (the coordinator's); (b) **choice** |
| B3 | Position absolute from the counter, read by time | (a) The platter's place read a fixed delay behind the deck's clock, interpolated between replies: smooth, at the cost of 3 to 6 ms more latency. In the model this took the warble from thousands of cents to about ±70. (b) Extrapolate past the newest reply: no extra latency, but it overshoots when the hand stops or turns. The held branch `deck-platter` started (a) | **choice**: how much delay |
| B4 | Speed over a window of replies by time, not one block's counts | A longer window is smoother; a shorter one follows a scratch's reversals (tens of ms). A fit over the last 3 to 5 replies is a starting point. With B3(a) the speed falls out of the place | **choice** (the window) |
| B5 | Touch: the grab and the let-go | Let-go: a short debounce (25 ms, N25) keeps a flicker from re-anchoring. Grab, which matters more: (a) wait for the bit, as today, 15 to 135 ms late; (b) back-date the anchor to where the deck was when the counter first broke from its free motion, which needs a short history of the deck's place by time and a jump back of up to that much track (a cut, or a fast slide); (c) treat a sudden counter deceleration on a coasting platter as a grab before the bit arrives | debounce: **choice** (N25 is not his); the grab: **choice** |
| B6 | A dead band for still | Counts within ±1 or 2 of rest, with hysteresis, are still, and the still threshold fades over a block instead of cutting. Trade-off: the slowest creeps are lost (2 counts is 23 frames), against D38's "slow movements". It applies to CDJ's tempo as well | **choice**; the threshold's existence is D24 |
| B7 | The let-go as a ramp of its own | A setting on the brake/start overlay. Shape: a fixed time from the hand's speed to the tempo, whatever the difference, so that a release from 8x is no longer than one from 0 | the setting: **decided** (D112, his reading to confirm); the shape: **choice** |
| B8 | A grab with no run-on | The hold's first block starts at the hand's step, or slides over a fraction of a block, instead of the full line from the previous step (A11) | **choice** (an exception to D26's line) |
| B9 | A flick past the greatest step | (a) catch up afterwards (today); (b) drop the lag, re-anchoring while clamped, so the deck stops when the hand stops | **choice** |
| B10 | CDJ | The behaviour (tempo moved as spun, matching, no catch-up) is D114, and the code already does it at 7 ppm a count. Still open: where it lives (C3; `jog-read.md` moves it to the deck with the jog), counts lost in gap replies (A17, a defect whichever thread holds it), and resting-hand counts (B6) | behaviour **decided** (D114); C3 open |
| B11 | Counts a turn measured over whole turns, both ways | Not a cause of the symptoms; one sitting's task | to do |

## 5. Questions for Colin

1. **The grab.** Should a press be taken from when the counter shows the hand (a small jump
   back of up to about 135 ms of track) or from the touch bit, as now? *Recommendation:*
   back-date it (B5 b) with a slide of a block or two, after one sitting has checked how the
   stock unit grabs a coasting platter.
2. **Latency against smoothness.** Is 3 to 6 ms more latency acceptable for a held platter
   read behind its replies (B3 a)? *Recommendation:* about 4 ms, two replies' worth, tuned on
   the unit.
3. **A dead band at rest.** How many counts of a resting hand are still? *Recommendation:*
   ±2 with hysteresis, for VINYL's hold and CDJ's tempo alike, and a one-block fade at the
   still threshold instead of the cut.
4. **A flick past 8x.** Should the deck catch up afterwards, or stop with the hand?
   *Recommendation:* stop with the hand (B9 b), as a record slipping under the hand would.
5. **The grab's first block.** Should it stop at once (B8) or keep D26's line, which runs on
   and backs up? *Recommendation:* stop within a block.
6. **The let-go ramp's shape** (D112). Should it be a fixed time whatever the speed, or a
   rate? *Recommendation:* a fixed time.
7. **CDJ's home (C3).** Now that D114 fixes the behaviour, should CDJ's tempo move to the deck
   with the jog (`jog-read.md`, section 4), or stay with the controls? *Recommendation:* to
   the deck, in the same change as B1, so that one thread holds the touch, the count and the
   tempo it moves.
