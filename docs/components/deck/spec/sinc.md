# deck: the windowed-sinc engine

A track's frames become a block of output frames at a step: forwards or backwards, from a
stop to the greatest step, pitch following speed. Pure code that holds no state: the
kernel (`src/deck/dsp/`) and the resampler (`src/deck/sinc/`).

| File | Holds |
|---|---|
| `dsp/window.zig` | the Kaiser window and the Bessel function it is made of |
| `dsp/kernel.zig` | the kernel's table; `Stretch`, how it is laid for a step; `frame`, one output frame from the source frames round a place |
| `sinc/position.zig` | `Position`, `Step`, `Loop`, `Ramp`, `Walk`: a place, a speed, a step's line, and the walk a block makes |
| `sinc/reach.zig` | `Span`, `Spans`, `walk`: the walk made once, its places kept, the frames it reads named |
| `sinc/resample.zig` | `held`, `walk`, `fill`, `spanFrames`: what a caller calls |

| Caller | For | Step |
|---|---|---|
| `src/deck/engine/block.zig` | a deck's block, on a deck's thread ([engine.md](engine.md)) | the deck's speed |
| `src/deck/disk/convert.zig` | a file at another rate converted to the arena's 44,100 Hz as it is loaded, on the disk thread ([files.md](files.md#formats-and-conversion)) | the file's rate over the output's, with no loop |

## Interfaces

| Term | Is |
|---|---|
| Position | a place in a track: a whole frame (32 bits) and a part of the way to the next, in 2^-32 of a frame. 8 bytes |
| Step | source frames an output frame, signed, in 2^-32 of a frame. `unit` (2^32) is the source as recorded; negative is reverse |
| Loop | a held loop: the frames from `in` up to, not including, `out`. It is of its track: it has a frame and ends no later than the track does. What is handed as a loop and is not one is no loop (`Loop.of`) |
| Span | a run of a track's frames: `count` of them from `first` |
| Reach | how far the kernel reads either side of a place (`Stretch`): `below` frames at and below the place's frame and `above` above it (round frame n: n - below + 1 to n + above) |

`src/deck/sinc/resample.zig`. A block is two calls: its walk, then, when the caller has
fetched the frames the walk named, its fill.

| Call | Does |
|---|---|
| `held(step)` | `step`, or the greatest step that way when it is greater |
| `walk(places, at, from, to, loop, frames)` | a block's walk: `places[k]` is where output frame k is read, for a block of `places.len` frames of a track of `frames`, at a step that moves from `from` to `to`, each held first. Returns `Walked`. A block that is to be silence while its position moves needs nothing more |
| `fill(out, source, places, walked)` | fills `out` from `source`, each frame read at its place; what the walk did not make is silence |
| `spanFrames(out_frames)` | the most frames a span holds: the room a caller keeps for each of the two |
| `Source.before`, `Source.after` | each span's frames in order, as stereo `f32`. A frame the caller cannot hand over is handed as silence; counting it is the caller's |
| `Walked.spans` | the frames the block reads: `before`, and `after` when the walk goes round a held loop's seam |
| `Walked.stretch`, `Walked.frames` | how the kernel is laid for the block, and the track's length: `fill`'s |
| `Walked.at`, `Walked.made`, `Walked.ended` | where the next block starts, or where the position rests when `ended`; output frames made from the track; whether the position ran off an end, in this block or on its last step |

`config.sinc` in `src/deck/config.zig`; the table and every bound are made from it at
compile time.

| Number | Value | Gives |
|---|---|---|
| `taps` | 32 | 16 source frames either side of a place at a step up to 1 (`kernel.half`) |
| `stop_band_db` | 80 | the Kaiser window's shape (beta 7.857) |
| `table_entries_per_frame` | 128 | one wing of the kernel as 2,049 values of `f32`, 8 KiB |
| `narrowing` | 4 | the step above which the kernel is stretched no further: 64 frames either side (`kernel.reach_max`) |
| `greatest_step` | 8 | the greatest step either way; `spanFrames(128)` is 1,144 |

Computed from the kernel's own transform for these values, not measured: the level is
within 0.1 dB to 19.5 kHz and 3 dB down at 21.4 kHz; the stop band is reached at 25.5
kHz; the image of a 20 kHz tone is 28 dB down; the line between two table entries errs by
-92 dB.

## Behaviour

### The kernel

A sinc whose zeros are on the whole frames, under a Kaiser window. One wing is one table,
made at compile time; a value between two entries is the line between them.

| Rule | |
|---|---|
| On a whole frame | the table is exactly 1 at its centre and exactly 0 on every other whole frame: a place on a frame gives that frame as it is |
| At a step up to 1 | the kernel as it is: 16 frames either side, a cutoff at half the source's rate |
| At a step above 1 | the kernel stretched by the step: its cutoff is half the output's rate, it reaches 16 times the step, and its sum is scaled by one over the step. The same table, walked in smaller steps |
| At a step above `narrowing` | the kernel as it is at `narrowing`: what is above the output's band folds |
| A step that moves | laid once a block, stretched for the greater of the block's two steps (`Stretch.of`) |
| A speed of 1 | at a step of `unit` either way that does not move, a walk that begins on a whole frame stays on whole frames, where every tap but the frame's own is one of the kernel's zeros. There the kernel is laid to read the frame alone (`Stretch.whole`) and the spans are the block's own frames: 128 for a block, not 159. The output is the track's frames, value for value |
| A frame the source does not hold | silence: at a track's ends the kernel reads what there is |
| Delay | none: the kernel is centred on the place |

### A block's walk

`Walk` in `sinc/position.zig`: the place each output frame is read at.

| Step of the walk | Rule |
|---|---|
| It begins | at the position given, or on the track's nearest frame when the position rests past an end and the walk moves back. With a loop held, a position already past the loop's far end the way the walk is heading is played from inside the loop: forwards, one at or past `out` is as far past `in`; in reverse, one before `in` is as far before `out` |
| Its heading | its first step's way; its last's, when its first is 0 |
| Each output frame | is read at the walk's place, then the place moves by that frame's step |
| A held loop's seam | is gone round by a step that reaches it from the loop's side: forwards from before `out` to or past it lands as far past `in`; back from at or after `in` to before it lands as far before `out`; however many loop lengths past |
| A walk outside a held loop | past `out` going forwards, or before `in` going back, which a block reaches only by turning round out there: it goes on where it is to the block's edge, and the next block begins inside the loop. A walk outside the loop heading towards it walks into it |
| Around a seam | the kernel reads the track's own frames either side of the place, not the loop's other end |
| A step of 0 | the place stays; every output frame is the same frame |

### A step that moves

| Rule | |
|---|---|
| The line | frame k of n is made at `from + (to - from) * k / n`, in whole numbers, the division rounded towards `from` (`Ramp`). Frame 0 is made at `from`; the frame after the block's last would be made at `to` exactly, so the next block, handed this block's `to` as its `from`, takes the line up where it was left |
| The same step twice | a step that does not move: a block that begins at a new speed with no line up to it |
| A walk that turns round | each frame goes the way its own step goes. A turn inside a held loop, or by its seam, goes round the seam as any step does; a turn outside the loop stays outside for the block |
| A step past `Ramp.greatest` (2^29 frames) | held to it where the line is made. `resample.walk` holds each step to `greatest_step` first, so no block is made there |

### The ends of a track

| | Past the last frame | Before the first frame |
|---|---|---|
| Where a walk that runs off it rests | `frames`, no part. Nothing more is read | `Position.before_start`: frame and part all ones, a place of no track |
| A block from there, further off | makes nothing, every time; the position stays. With a loop held it begins inside the loop | the same |
| A block from there, back into the track | begins on the last frame | begins on the first frame |
| A step of 0 there | makes nothing | the same |

The first frame is a place like any other: in reverse it is read, and then the walk rests
before it. A position anywhere past the last frame is at rest past the end. A track cut
off mid-signal rings at any walk that is not on whole frames: the kernel filters across
the cut, reading silence past it. A 1 kHz tone at half of full scale cut off at a step 8%
over 1 peaked 11% over its level in its last blocks.

### The spans

`sinc/reach.zig`. A walk goes from a frame to a neighbouring frame except where it goes
round a held loop's seam, and a step that moves in a line turns round once at most, so a
block's places lie in two stretches of the track at most.

| | |
|---|---|
| `before`, `after` | the stretch the walk begins in, all that is read when it goes round no seam; and the other |
| A place landed on after going round a seam | joins the stretch it is nearer: the second, when that has not been begun and the place is not in the first. Every other place stays in the stretch of the one before |
| A span | the lowest to the highest frame under the kernel in its stretch, cut to the track |
| What `fill` reads from | for each frame, the span that holds every frame under its kernel: `before` when it does, else `after` (`Spans.of`). The two may overlap and are never joined |
| The bound | neither span is longer than `spanFrames`, whatever the loop and however the step moves. It holds because a walk outside a loop never enters it mid-block: a block's places are then by where it began and by one end of the loop, or by the loop's two ends |

## Limits and budgets

`walk` and `fill` are a hot path: no allocation, no lock, no system call, nothing read
but their arguments and the table. The bound, as counts, for a block of 128:

| Work | Bound | At a step up to 1 | At 4 | At 8 |
|---|---|---|---|---|
| Output frames | `out.len` | 128 | 128 | 128 |
| Source frames read an output frame | twice the reach; one at a step of exactly 1 on a whole frame | 32 | 128 | 128 |
| Multiply-adds a block | frames times that times two channels | 8,192 | 32,768 | 32,768 |
| Frames a span, of two | `(out.len - 1) * step + 2 * reach`; 128 at a step of exactly 1 on a whole frame | 159 | 636 | 1,144 |
| Divisions | three a block for the stretch, two for the line; one a frame where a step is longer than a held loop | | | |
| The caller's memory | two spans of `spanFrames` frames and the places | 18 KiB and 1 KiB | | |

What it costs on the unit is measured with the deck's block round it:
[engine.md](engine.md#what-a-block-costs-on-the-unit).

## How it is checked

Pure tests beside the code, in the `deck` test binary. Every signal is made in its test.

| File | Checks |
|---|---|
| `dsp/window.zig` | the Bessel function against a table's values; a Kaiser window is 1 at its centre, falls to its edge and is the same both ways |
| `dsp/kernel.zig` | the table is 1 at its centre and 0 on every other whole frame; the reach by step, to its limit; a place on a frame gives that frame; a level passes as it is at any place and stretch; frames the source does not hold are silence; on whole frames the kernel reaching one frame gives what the whole kernel gives |
| `sinc/position.zig` | a position as one number; a position past a loop's far end played from inside it; a walk forwards, in reverse, round a loop and off either end; the rule of the two ends; what is not a loop is none; a step's line, exact at both ends, and held past `Ramp.greatest`; a walk outside a loop that turns round stays outside; no wrap-round and no sum past a number at the top of 32 bits of frames |
| `sinc/reach.zig` | one span with no seam; a span cut to the track; two spans across a seam; a loop shorter than the block's travel; a step that moves; a block from past an end; a seam at the top of 32 bits of frames; a walk begun outside a loop that turns round; random walks at steps that move, loops of every length and walks begun outside them: every place under one of the two spans and neither span over its bound |
| `sinc/resample.zig` | a step of 1 gives the track's frames both ways and reads no other frame; the walk alone is the walk of a block that is filled; a loop plays round; either end ends the block; at rest past an end; a step of 0; a step past the greatest held; a block cut into two calls is the same block; 1,500 random blocks from the spans alone equal the same blocks from the whole track, with the walk checked against the rule in wide whole numbers; blocks against the kernel's formula worked directly, steady and moving; the tones below |

| Tone test | Held to |
|---|---|
| 1 kHz at speeds 0.5, 0.943, 1, 1.0595, 2, 3.7, -0.8, -1.3: its level; everything else | within 0.01 dB; below -90 dB |
| 15 kHz at 0.9: its level; everything else | within 0.05 dB; below -90 dB |
| 1 kHz of a 48,000 Hz source at a step of 48,000 over 44,100: 1 kHz of the output; everything else | within 0.01 dB; below -90 dB |
| 17.6 kHz at twice the speed, where it would fold to 8.8 kHz; 8.8 kHz at 3.7 times, where it would fold to 11.5 kHz | below -85 dB |
| a block of full-scale noise against the formula, worst sample | within 0.00015 of full scale |

## Proposed: in zlktr-core

The resampler moves to `zlktr-core`, so that the desktop plays and renders with the same one
(the board's "What moves to core"). The plan is core's `docs/spec/sinc.md`, headed Proposed,
and row 22 of its `docs/plan.md`, on core's main; once the code lands there, this file's
rules are core's spec and this file says what of the deck calls it.

| | |
|---|---|
| In core | `core.sinc`: `src/sinc.zig`, and `src/sinc/` with what is here `dsp/` folded in. `Position`, `Step`, `Loop`, `Ramp`, `Walk`, `Span`, `Spans` as they are; `Kernel(shape)` and `Resampler(shape)` generic over a comptime `Shape` (the five numbers of `config.sinc`); `constants.sinc` the shape both programs play with, its numbers still proposals |
| Its interface, with no deck in it | `walk(places, at, from, to, loop, frames) Walked` and `fill(out, source, places, walked)`: the caller's buffers, the caller's fetch of the frames `Walked.spans` names. Nothing of the arena: the deck's block reads the arena and hands `fill` floats, as it does today |
| Its rules there | `f32` only for audio and the kernel's table, never stored or sent; every `usize` built from a frame count made fixed-width as it moves, with a test in the deck's 32-bit build; no allocation, no state, a stated bound |
| Its tests | every test of `dsp/` and `sinc/` moves, made at `constants.sinc`, run in core's ARMv7 container. The deck's pure binary on the emulator loses most of its time with them |
| What stays here | `engine/block.zig` (the arena's reads, the stems, still, the move onto a whole frame), `src/measure/block.zig`, `disk/convert.zig` until the files line moves it, and the block's length and still threshold in `config.zig` |
| The order | core lands `sinc` with its tests; then one change here imports `zlktr_core.sinc` and deletes `src/deck/dsp/`, `src/deck/sinc/` and `config.sinc` |

## Open

| | |
|---|---|
| Every number of `config.sinc` is a proposal | `taps` 32, `stop_band_db` 80, `table_entries_per_frame` 128, `narrowing` 4 and `greatest_step` 8 were never settled |
| Above `narrowing` | what is above the output's band folds into it |
| A step past `greatest_step` | is held at 8: the walk covers less than was asked. What the deck does about it is [engine.md](engine.md#open) |
| No band limit at a cut | a track's end, and any cut in a source, rings off whole frames ([the ends](#the-ends-of-a-track)) |
| The inner loop | scalar code built with safety checks on: a bounds check for each table read and each source frame. No vector code |
