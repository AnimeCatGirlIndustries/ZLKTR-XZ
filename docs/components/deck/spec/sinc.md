# deck: the windowed-sinc engine

## Purpose

A track's frames become a block of output frames at the deck's speed: forwards or
backwards, from a stop to the greatest step, pitch following speed. The same engine is
what a file at another rate is converted with, once, as it is loaded into the cache. This
file specifies what is built: the kernel (`src/deck/dsp/`) and the resampler
(`src/deck/sinc/`). Two things call it: the arena's conversion of a file at another rate
([the arena](arena.md#a-page-from-a-file)) and the deck's block ([the engine](engine.md)).
The decisions still open are in [the plan](../notes/sinc-plan.md).

## Interfaces

### Terms

| Term | Is | Defined in |
|---|---|---|
| Position | a place in a track: a whole frame (32 bits) and a part of the way to the next, in 2^-32 of a frame. 8 bytes | `sinc/position.zig` |
| Step | source frames an output frame, signed, in 2^-32 of a frame. `unit` (2^32) is the source as recorded; negative is reverse. For a deck it is its speed; for the loader converting a file, the file's rate over the output's | `sinc/position.zig` |
| Loop | a held loop: the frames from `in` up to, not including, `out` | `sinc/position.zig` |
| Span | a run of a track's frames: `count` of them from `first` | `sinc/reach.zig` |
| Reach | how far the kernel reads either side of a place: `below` frames at and below the place's frame and `above` above it (round frame n: n - below + 1 to n + above). The same both ways, but on whole frames ([a speed of 1](#a-speed-of-1)) | `dsp/kernel.zig`, `Stretch` |

### The calls

`src/deck/sinc/resample.zig`. No call holds state: what it reads is its arguments and what
it changes is its result. A block is two calls: its walk, then, when the caller has
fetched what the walk named, its fill.

| Call | Does |
|---|---|
| `held(step)` | the step a block is made at: `step`, or the greatest that way when it is greater. A caller that counts the blocks so held compares the two |
| `walk(places, at, from, to, loop, frames)` | a block's walk, made once: `places[k]` is where output frame k is read, for a block of `places.len` frames of a track of `frames`, at a step that moves in a straight line from `from` to `to` ([a step that moves](#a-step-that-moves)). Returns `Walked`. A block that is to be silence while its position moves needs nothing more |
| `fill(out, source, places, walked)` | fills `out`, the block whose walk was made into `places`, from `source`: the frames of the spans that walk named. Each frame is read at its place; what the walk did not make is silence |
| `spanFrames(out_frames)` | the most frames a span holds: the room a caller keeps for each of the two |

| `Source` | |
|---|---|
| `before`, `after` | each span's frames in order, as stereo `f32`. A frame the caller cannot hand over (not resident) is handed as silence; counting it is the caller's |

| `Walked` | |
|---|---|
| `spans` | the frames the block reads: `before`, and `after` when the walk goes round a held loop's seam. What `fill`'s source is to hold |
| `stretch`, `frames` | how the kernel is laid for the block, and the track's length: `fill`'s |
| `at` | where the next block starts. When `ended`: where the position rests, past the end it ran off ([the ends](#the-ends-of-a-track)) |
| `made` | output frames made from the track; fewer than `places.len` when an end of the track was reached, and the rest of the block is silence |
| `ended` | the position ran off an end of the track, in this block or on its last step |

### The numbers

`config.sinc` in `src/deck/config.zig`. **Every one is a proposal**, waiting on the
decision of [the plan](../notes/sinc-plan.md#decisions-waiting-on-the-owner) named with it
there.

| Number | Value | Waits on |
|---|---|---|
| `taps` | 32 | S1. Colin, 2026-11-22: "32 is probable also fine"; to be heard on the unit |
| `stop_band_db` | 80 | S1 |
| `table_entries_per_frame` | 128 | S1 |
| `narrowing` | 4 | S2, and a block's cost on the unit |
| `greatest_step` | 8 | S2 |

## Behaviour

### The kernel

`src/deck/dsp/kernel.zig`. A sinc whose zeros are on the whole frames, under a Kaiser
window (`dsp/window.zig`) shaped for the stop band. One wing of it is one table, made at
compile time: 2,049 values of `f32`, 8 KiB, a constant of the program. A value between two
entries is the line between them.

| Rule | |
|---|---|
| On a whole frame | the table is exactly 1 at its centre and exactly 0 on every other whole frame, so a place on a frame gives that frame as it is |
| At a step up to 1 | the kernel as it is: 16 frames either side, a cutoff at half the source's rate |
| At a step above 1 | the kernel stretched by the step, so its cutoff is half the output's rate and nothing above the output's band folds. It reaches that many times as far, and its sum is scaled so a level passes as it is. The same table, walked in smaller steps |
| At a step above `narrowing` | the kernel as it is at `narrowing`: what is above the output's band folds |
| A frame the source does not hold | silence: at the track's ends the kernel reads what there is |
| Delay | none: the kernel is centred on the place and reads as far ahead as behind |

The stretch is made once a call, from the call's step (`Stretch.of`): two divisions of
whole numbers and, above a step of 1, one of floats for the scale.

### A block's walk

`Walk` in `src/deck/sinc/position.zig`: the place each output frame is read at.

| Step of the walk | Rule |
|---|---|
| It begins | at the position given, or on the track's nearest frame when the position rests past an end and the walk moves back ([the ends](#the-ends-of-a-track)). With a loop held, a position already past the loop's far end the way it is moving is played from inside the loop: forwards, one at or past `out` is as far past `in`; in reverse, one before `in` is as far before `out`. That is not a crossing |
| Each output frame | is read at the walk's place, then the place moves by that frame's step |
| A held loop's seam | after a step forwards, a place at or past the loop's end is as far past its start; after a step back, a place before its start is as far before its end; however many loop lengths past. The frame after the loop's last is its first |
| Around a seam | the kernel reads the track's own frames either side of the place, not the loop's other end |
| Either end of the track | a place before the first frame or past the last ends the walk: nothing more is read, and the position rests there |
| A step of 0 | the place stays; every output frame is the same frame |
| An empty loop | wraps nothing |

### A step that moves

`from` is the step the block before ended at and `to` the step this one ends at; frame k of
`n` is made at `from + (to - from) * k / n`, in whole numbers (`Ramp`). The same step twice
is a step that does not move. So a speed that a wheel or a brake is moving changes in a line
across the block and is whole at the block's edge, where the next block takes it up; a block
that begins at a new speed with no line up to it (after a cue, a jump, a load) is handed
that speed twice.

| Rule | |
|---|---|
| The kernel | laid once a block, as narrow as the block's fastest frame needs: stretched for the greater of the two steps |
| The way a walk begins | its first step's; its last's, when it begins standing still |
| A walk that turns round | each frame goes the way its own step goes: a step forwards past a held loop's end goes round it, a step back before its start likewise, wherever the walk was before |
| What the line leaves | the last frame's step is short of `to` by less than `n` parts in 2^32 of a frame, which is what whole numbers leave of the division |

### The ends of a track

One rule for both ends (`entered`, `Walk`).

| | Past the last frame | Before the first frame |
|---|---|---|
| Where a walk that runs off it rests | `frames`, no part | `Position.before_start`: a place of no track, since a track's frames are counted in 32 bits and its last frame is below this one's |
| A block from there, further off | makes nothing, every time; the position stays | the same |
| A block from there, back into the track | begins on the last frame | begins on the first frame |
| A step of 0 there | makes nothing | the same |

The first frame itself is a place like any other: in reverse it is read, and then the walk
rests before it. A position anywhere past the last frame is at rest past the end. A loop
held past the track's end wraps a walk to a place past the end, and the walk rests past
the end. An empty track has nothing either way.

### The spans

`src/deck/sinc/reach.zig`. A walk goes from a frame to a neighbouring frame except where it
goes round a held loop's seam, and a step that moves in a line turns round once at most. So
the places of a block lie in two stretches of the track at most: `before`, where the walk
begins, which is all that is read when it does not go round a seam; and `after`. They are
found as the block's walk is made (`reach.walk`), which is made once and its places kept:
each place the walk lands on after going round a seam joins the stretch it is nearer (the
second, when that has not been begun and the place is not in the first), and every other
place stays in the stretch of the one before. Each span is the lowest to the highest frame
under the kernel in its stretch, cut to the track.

`fill` reads each frame, at the place the walk kept for it, from the span that holds every
frame under its kernel (`Spans.of`): `before` when it does, else `after`. The two may overlap and are never joined.
Neither is ever longer than `spanFrames`, whatever the loop and however the step moves: a
loop shorter than a block's travel, a hand that turns round on a seam, a walk that begins
past a loop's end and turns into it.

### A speed of 1

At a step of `unit` either way from a whole frame the block is the track's frames, value
for value, by the kernel's own zeros: no second path makes it. A walk that begins on a
whole frame at that step stays on whole frames (a loop's ends are whole), where every tap
but the frame's own is one of those zeros; so there the kernel is laid to read the frame
alone (`Stretch.whole`), and the spans are the block's own frames and no other: 128 for a
block, not 159. A test holds it to the whole kernel, value for value.

## Limits and budgets

`walk` and `fill` are a hot path. Its bound, as counts, for a block of 128 at the proposed numbers:

| Work | Bound | At a step up to 1 | At 4 | At 8 |
|---|---|---|---|---|
| Output frames | `out.len` | 128 | 128 | 128 |
| Source frames read an output frame | twice the reach; one at a step of exactly 1 on a whole frame | 32 | 128 | 128 |
| Multiply-adds a block | frames times that times two channels | 8,192 | 32,768 | 32,768 |
| Frames a span | `(out.len - 1) * step + 2 * reach`; `spanFrames` at the greatest; 128 at a step of exactly 1 on a whole frame | 159 | 636 | 1,144 |
| Spans | 2 | | | |
| Divisions | three a call for the stretch (one of floats, above a step of 1) and one for the line of a step that moves; one a frame at most, and only where a step is longer than a held loop | | | |
| The walk | made once a block: 128 steps of whole numbers, their places kept (1 KiB, the caller's) and read back by `fill` | | | |

| Rule | How it is met |
|---|---|
| No allocation | none: `out` and the source are the caller's; the table is a constant |
| No waiting | no lock, no system call, no read of anything but its arguments and the table |
| A constant bound | every loop is bounded by `out.len` or by the reach, which `narrowing` bounds; a step past `greatest_step` is held at it |
| Memory | the caller keeps two spans of `spanFrames` frames: 2 x 1,144 x 8 bytes, 18 KiB, on its stack |

What a block costs on the unit is **not measured** ([Gaps](#gaps)).

## How it is checked

Pure tests beside the code, in the `deck` test binary: `zig build test` in the container,
`zig build test-deck` built for the deck on the emulator's machine. Every signal is made in
its test.

| File | Checks |
|---|---|
| `dsp/window.zig` | the Bessel function against a table's values; a Kaiser window is 1 at its centre, falls to its edge and is the same both ways |
| `dsp/kernel.zig` | the table is 1 at its centre and 0 on every other whole frame; the reach at steps of 1, 2, 48,000 over 44,100, 4 and past the limit; a place on a frame gives that frame; a level passes within 0.0002 at any place between frames and any stretch; frames the source does not hold are silence |
| `sinc/position.zig` | a position as one number; the wrap both ways, further past than a loop is long; a walk forwards, in reverse, round a loop, off either end, each step given as it is taken; the rule of the two ends; no wrap-round at the top of 32 bits of frames, and a loop that ends there wraps |
| `sinc/reach.zig` | one span with no seam to go round; cut to the track; two spans across a seam, both ways; a loop shorter than the block's travel; a step that moves: slowing to rest, turning round, a hand turning on a long loop's seam; a block from past an end; a seam at the top of 32 bits of frames, and steps as far as a number holds |
| `sinc/resample.zig` | a step of 1 gives the track's frames, forwards and in reverse, reading the block's own frames and no other; a block that reads nothing walks as one that reads; a loop plays round; either end ends the block, on its last step too; at rest past an end a block further off makes nothing and a block back plays from the nearest frame; a step of 0; a step past the greatest is held; a block cut into two calls is the same block; over 1,500 blocks of noise at fifteen speeds with five kinds of loop, some begun past an end, one in three with a step that moves to another speed, turns round or comes to rest, a source holding only the spans gives the same block as one holding the whole track, and the walk is the rule worked in wide whole numbers; 75 runs of 32 frames against the kernel's own formula worked directly, and seven blocks whose step moves, each frame at its own place; tones |

Run once and not kept (2026-11-22): the coordinator's reviewer's own differential test, 19.4
million cases (17.9 million of them every loop, step and place on tracks up to 12 frames):
the walk frame by frame against the spans, the walk against this rule worked in wide whole
numbers, and a block from the spans alone against a block from the whole track. Against
the code as it is: no frame read outside its span, no walk off the rule, no block that
differs.

What the tone tests hold the proposed kernel to, and what was read on the development
machine when they were written (2026-11-22), levels against the source's tone:

| Case | Held to | Read |
|---|---|---|
| 1 kHz at speeds 0.5, 0.943, 1, 1.0595, 2, 3.7, -0.8, -1.3: its level | within 0.01 dB | within 0.0002 dB |
| the same: everything else in the output | below -90 dB | -97.7 dB at worst |
| 15 kHz at 0.9: its level, and everything else | within 0.05 dB; below -90 dB | -0.0002 dB; -94.2 dB |
| 1 kHz of a 48,000 Hz source at 48,000 over 44,100, as the loader will convert it: 1 kHz of the output | within 0.01 dB; below -90 dB | 0.0002 dB; -94.3 dB |
| 17.6 kHz at twice the speed, where it would fold to 8.8 kHz | below -85 dB | -96.8 dB |
| 8.8 kHz at 3.7 times, where it would fold to 11.5 kHz | below -85 dB | -91.4 dB |
| a block of full-scale noise against the formula, worst sample | within 0.00015 of full scale | 0.000057 |

## Decisions

| Decision | Because |
|---|---|
| A position and a step are whole numbers | a position is exact, a loop wraps exactly, the same block is the same places on the host and on the deck, and nothing drifts |
| One rule for both ends of a track, and a resting place before the first frame | a walk that has run off an end makes nothing further off however often it is asked, and plays again the moment it is turned back: a deck at the end of a track that is spun back sounds |
| The kernel's cutoff is on half the rate, its zeros on the whole frames | a speed of 1 is then the file's frames by the same arithmetic as any other speed. What it costs is the top of the band: see the plan's table |
| One table and one loop for every speed | one way; a second loop for steps up to 1 waits on a reading that shows it is needed |
| A step moves in a straight line across a block (Colin, 2026-11-23, choosing it over one speed a block: "Line across the block: within each block the speed moves in a straight line from the last block's speed to the new one, so pitch under a hand or during a spin-down changes continuously"; and before it, "it needs to be smooth, this is what's going to drive scratching, spin downs, etc.") | a speed that changes 344 times a second in steps is a staircase of pitch under a hand |
| The spans are found by making the walk, not worked in closed form, and the walk is made once | with a step that moves and may turn round, the walk itself is the one statement of where a block goes. Its places are kept and the block is filled from them, so what is named and what is read are the same places and not the same sums made twice (Colin, 2026-11-23: "why are we walking twice") |
| The spans are never joined | a frame is read from the span that holds what its kernel reads, so neither span is longer than a block's travel and the reach, whatever the loop |
| A file at another rate is converted to the output's once, as it is loaded into the cache, by this same engine (Colin, 2026-11-22: "we'll use the same engine, but convert once on load") | the cache, the windows, the waveform and the deck see one rate, and a deck at a speed of 1 copies frames whatever the file was. The loader that calls it is stream C's, not built |
| The numbers are in `src/deck/config.zig` and the code reads them there (Colin, 2026-11-22: AGENTS.md, the program's numbers) | no test makes the kernel at another size |

## Gaps

| Gap | |
|---|---|
| Nothing calls it: there is no deck, arena or output here yet | the plan's part B; streams C and D |
| A block's cost on the unit is not measured, at any step. The plan's figures are estimates from the counts | a measuring program and the unit (the plan's step 5) |
| Every number of `config.sinc` is a proposal; the taps are the number to build on, not yet heard | S1, S2 |
| A step of 0 gives a constant here, and a position between two frames stays there at any step: the deck's block makes a still deck silent and puts a deck back at its own speed on a whole frame ([the engine](engine.md)). A block that clips at the link is not counted (S5): the output's | S5 |
| Not heard: no ear has been put to it, on recorded music or on the unit | the plan's step 8 |
| The inner loop is plain code with the safety checks on: a bounds check for each table read and each source frame | measured first |
