# deck: the windowed-sinc engine

## Purpose

A track's frames become a block of output frames at the deck's speed: forwards or
backwards, from a stop to the greatest step, pitch following speed; and a file whose rate
is not the output's plays at its own pitch. This file specifies what is built: the kernel
(`src/deck/dsp/`) and the resampler (`src/deck/sinc/`), which nothing in the program calls
yet. The deck that calls it, the audio it reads and the decisions still open are in
[the plan](../notes/sinc-plan.md), part B.

## Interfaces

### Terms

| Term | Is | Defined in |
|---|---|---|
| Position | a place in a track: a whole frame (32 bits) and a part of the way to the next, in 2^-32 of a frame. 8 bytes | `sinc/position.zig` |
| Step | source frames an output frame, signed, in 2^-32 of a frame. `unit` (2^32) is the source as recorded; negative is reverse. It is the deck's speed times the file's rate over the output's | `sinc/position.zig` |
| Loop | a held loop: the frames from `in` up to, not including, `out` | `sinc/position.zig` |
| Span | a run of a track's frames: `count` of them from `first` | `sinc/reach.zig` |
| Reach | how far the kernel reads either side of a place: round frame n, frames n - reach + 1 to n + reach | `dsp/kernel.zig`, `Stretch` |

### The calls

`src/deck/sinc/resample.zig`. No call holds state: what it reads is its arguments and what
it changes is its result.

| Call | Does |
|---|---|
| `held(step)` | the step a block is made at: `step`, or the greatest that way when it is greater. A caller that counts the blocks so held compares the two |
| `spans(at, step, loop, frames, out_frames)` | which frames of a track of `frames` a block of `out_frames` reads: `before`, and `after` when a held loop's seam is crossed |
| `resample(out, source, at, step, loop, frames)` | fills `out` from `source`, which is the frames `spans` named for the same arguments and `out.len`. Returns `Result` |
| `spanFrames(out_frames)` | the most frames a span holds: the room a caller keeps for each of the two |

| `Source` | |
|---|---|
| `spans` | what `spans` returned |
| `before`, `after` | each span's frames in order, as stereo `f32`. A frame the caller cannot hand over (not resident) is handed as silence; counting it is the caller's |

| `Result` | |
|---|---|
| `at` | where the next block starts |
| `made` | output frames made from the track; fewer than `out.len` when an end of the track was reached, and the rest of `out` is silence |
| `ended` | the position ran off an end of the track, in this block or on its last step |

### The numbers

`config.sinc` in `src/deck/config.zig`. **Every one is a proposal**, waiting on the
decision of [the plan](../notes/sinc-plan.md#decisions-waiting-on-the-owner) named with it
there.

| Number | Value | Waits on |
|---|---|---|
| `taps` | 32 | S1 |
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

The stretch is made once a call, from the call's step (`Stretch.of`): two divisions.

### A block's walk

`Walk` in `src/deck/sinc/position.zig`: the place each output frame is read at.

| Step of the walk | Rule |
|---|---|
| It begins | at the position given. With a loop held, a position already past the loop's far end the way it is moving is played from inside the loop: forwards, one at or past `out` is as far past `in`; in reverse, one before `in` is as far before `out`. That is not a crossing |
| Each output frame | is read at the walk's place, then the place moves by the step |
| A held loop's seam | a place that has moved to or past the loop's far end is wrapped as above, however many loop lengths past, and the walk has crossed. The frame after the loop's last is its first |
| Around a seam | the kernel reads the track's own frames either side of the place, not the loop's other end |
| Either end of the track | a place before the first frame or past the last ends the walk: nothing more is read |
| A step of 0 | the place stays; every output frame is the same frame |
| An empty loop | wraps nothing |

### The spans

`src/deck/sinc/reach.zig`, worked in closed form. `before` is every frame read until a
held loop's seam is first crossed: all of it when none is. `after` is every frame read from
the first crossing on. A block that crosses a seam more than once has a loop shorter than
its travel, and then `after` is the loop with the reach round it. Both are cut to the
track. `resample` reads `before` until its walk has crossed and `after` from then on, so
the two may overlap and are never joined.

### A speed of 1

At a step of `unit` either way from a whole frame the block is the track's frames, value
for value, by the kernel's own zeros: no second path makes it.

## Limits and budgets

`resample` is a hot path. Its bound, as counts, for a block of 128 at the proposed numbers:

| Work | Bound | At a step up to 1 | At 4 | At 8 |
|---|---|---|---|---|
| Output frames | `out.len` | 128 | 128 | 128 |
| Source frames read an output frame | twice the reach | 32 | 128 | 128 |
| Multiply-adds a block | frames times that times two channels | 8,192 | 32,768 | 32,768 |
| Frames a span | `(out.len - 1) * step + 2 * reach`; `spanFrames` at the greatest | 159 | 636 | 1,144 |
| Spans | 2 | | | |
| Divisions | two a call for the stretch; one a frame at most, and only where a step is longer than a held loop | | | |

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
| `sinc/position.zig` | a position as one number; the wrap both ways, further past than a loop is long; a walk forwards, in reverse, round a loop, off either end; no wrap-round at the top of 32 bits of frames |
| `sinc/reach.zig` | one span with no seam to cross; cut to the track; two spans across a seam, both ways; a loop shorter than the block's travel |
| `sinc/resample.zig` | a step of 1 gives the track's frames, forwards and in reverse; a loop plays round; either end ends the block, on its last step too; a step of 0; a step past the greatest is held; a block cut into two calls is the same block; over 1,500 blocks of noise at fifteen speeds with five kinds of loop, a source holding only the spans gives the same block as one holding the whole track, and the walk is the rule worked in wide whole numbers; 75 runs of 32 frames against the kernel's own formula worked directly; tones |

What the tone tests hold the proposed kernel to, and what was read on the development
machine when they were written (2026-11-22), levels against the source's tone:

| Case | Held to | Read |
|---|---|---|
| 1 kHz at speeds 0.5, 0.943, 1, 1.0595, 2, 3.7, -0.8, -1.3: its level | within 0.01 dB | within 0.0002 dB |
| the same: everything else in the output | below -90 dB | -97.7 dB at worst |
| 15 kHz at 0.9: its level, and everything else | within 0.05 dB; below -90 dB | -0.0002 dB; -94.2 dB |
| 1 kHz of a 48,000 Hz source at 48,000 over 44,100: 1 kHz of the output | within 0.01 dB; below -90 dB | 0.0002 dB; -94.3 dB |
| 17.6 kHz at twice the speed, where it would fold to 8.8 kHz | below -85 dB | -96.8 dB |
| 8.8 kHz at 3.7 times, where it would fold to 11.5 kHz | below -85 dB | -91.4 dB |
| a block of full-scale noise against the formula, worst sample | within 0.00015 of full scale | 0.000057 |

## Decisions

| Decision | Because |
|---|---|
| A position and a step are whole numbers | a position is exact, a loop wraps exactly, the same block is the same places on the host and on the deck, and nothing drifts: 48,000 over 44,100 is wrong by one frame in more than a day |
| The kernel's cutoff is on half the rate, its zeros on the whole frames | a speed of 1 is then the file's frames by the same arithmetic as any other speed. What it costs is the top of the band: see the plan's table |
| One table and one loop for every speed | one way; a second loop for steps up to 1 waits on a reading that shows it is needed |
| The spans are never joined | a place reads the span its side of the first crossing, so neither span is longer than a block's travel and the reach, whatever the loop |
| A file at a rate other than the output's plays (Colin, 2026-11-22) | it is a step like any other |
| The numbers are in `src/deck/config.zig` and the code reads them there (Colin, 2026-11-22: AGENTS.md, the program's numbers) | no test makes the kernel at another size |
| No ramp of the step inside a block | nothing calls for one until the wheel is read; it comes with its first caller |

## Gaps

| Gap | |
|---|---|
| Nothing calls it: there is no deck, arena or output here yet | the plan's part B; streams C and D |
| A block's cost on the unit is not measured, at any step. The plan's figures are estimates from the counts | a measuring program and the unit (the plan's step 5) |
| Every number of `config.sinc` is a proposal | S1, S2 |
| Coming back to a step of exactly `unit` between two frames stays between them; a step of 0 gives a constant, not silence; a block that clips at the link is not counted. Each is the caller's, and undecided | S3, S4, S5 |
| Not heard: no ear has been put to it, on recorded music or on the unit | the plan's step 8 |
| The inner loop is plain code with the safety checks on: a bounds check for each table read and each source frame | measured first |
