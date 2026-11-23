# The windowed-sinc engine: what it is, what it needs, and the order of work

Working notes of stream S, the sinc engine. A proposal: nothing in it is decided unless it
says who decided it, and nothing is built unless [Steps](#steps) says so. What is built is
specified in [`spec/sinc.md`](../spec/sinc.md), which grows as each piece is.

The owner's direction, which this is built to (2026-11-22, to this stream's session): the
sinc engine is built and wired; it is new work, which leans on the DSP library and extends
it; its hot path is constant in time and in memory, never blocks, never allocates, and
works on the stack; it has a spec and design documents, and the plan comes first. And from
xzii's deck-kinds plan, which he directed: beside resynthesis there is a windowed-sinc
engine, which makes the sound "when keyshift is off or scratching".

What it is for. A track deck's frames become its block of 128 output frames at the deck's
speed: forwards or backwards, from a stop to the fastest the wheel is spun, pitch following
speed. It replaces the straight line between two frames, which is all xzii's lane had, and
the same engine turns a file whose rate is not the output's into the output's rate, once,
as it is loaded into the cache.

## What was read

xzii at `bfd982e7`, by reading; nothing of it was built or run.

| Read | For |
|---|---|
| `docs/components/deck/notes/deck-kinds-plan.md` | the three layers; the sinc engine's place; D1 to D7 |
| `docs/components/deck/notes/resynthesis-plan.md`, `spec/synthesis.md` | the other engine and the seam |
| `docs/components/deck/spec/audio.md`, `storage.md`, `control.md`, `input.md` | the block, the lane, the arena, the wheel |
| `deck/engine/lane.zig`, `deck/stream/{arena,reader,reservation,schedule,pcm}.zig`, `deck/dsp/` | what runs today |
| `docs/design/design-guide.md` | the real-time rules |
| zlktr-core `docs/review.md` (R15, R20, R23, R24, R30), `docs/open.md` (O33), `docs/spec/realtime.md` | what the engine is to become |

## Where it stands

| Fact | So |
|---|---|
| Nothing the engine is wired into exists in this repository: no arena, no reader, no decoders, no lane, no deck thread's body, no audio output, no measuring program | the work is in two parts. Part A is the resampler alone, proven on the host and on the deck's build with nothing around it. Part B is its wiring, and waits on what it is wired into |
| The engine (xzii's `engine/lane.zig`, `machine.zig`; R15, R20, R23, R24) waits for Colin's word, and deck kinds D1 to D7 with it | part B names which of them it needs, and proposes an answer to each ([what part B needs decided](#what-part-b-needs-decided)) |
| The streaming of audio into the arena is stream C, not started | what the sinc engine reads is a requirement on C, given here as numbers ([what it asks of stream C](#what-it-asks-of-stream-c)) |
| xzii's `deck/dsp/` is a transform, a Hann window and a band-pass, used by resynthesis alone | none of the three is called by a resampler, so none moves with this stream. The library here begins with what the resampler calls |

## Issues and gaps found

| | Finding | Evidence | So |
|---|---|---|---|
| G1 | A deck that has ever left a speed of 1 is filtered for good in xzii. A lane's position is a float; once it holds a part of a frame, coming back to a speed of exactly 1 keeps that part, and every frame after is a straight line between two frames at a fixed place between them: a low-pass that takes out the top of the band, wholly at half a frame | `lane.zig:24,189,227-234`: `position: f64`, `sample` reads two frames whenever `along != 0`; nothing brings a position back onto a frame but a jump | "at a speed of exactly 1 the engine copies frames" (deck-kinds plan) is not enough as written: the position must be on a whole frame too. S3 |
| G2 | xzii's ledger says a 48 kHz file plays about 9% fast. Every decoder refuses a file whose rate is not the output's, so on xzii's `main` such a file does not load at all | `stream/wav.zig:70`, `aiff.zig:59`, `flac.zig:106` (`UnsupportedRate`); `storage.md` Gaps ("a file at another rate is refused") | the engine closes the fault when stream C's loader takes those files and converts them with it. C1 |
| G3 | The streaming's windows are counted in frames at 44,100 a second, as literals | `config.zig:355-359`: `point_frames = 2 * 44_100`, `behind_frames`, `ahead_frames`, `max_track_frames` | withdrawn: the cache holds 44,100 Hz frames (S7), so the windows are right as counts of frames at that rate |
| G4 | A sinc overshoots where a straight line cannot: between the frames of a loud master the true waveform is above full scale, and a resampler makes those values. The output clamps to full scale as it converts, uncounted | `audio.md`: "A sample is clamped to -1.0..1.0"; "The sum on a pair is not clamped in the block" | off a speed of 1 a loud master clips at the link, where at 1 it does not. S5 |
| G5 | No speed is the fastest. The wheel's counter is uncharted, no velocity is derived from it, and nothing states the fastest a wheel is spun | `input.md` Gaps: the jog counter "unverified", "No jog velocity is derived" | work a block grows with speed, so a bound needs a greatest speed and a rule above it. S2. Who makes a speed of the wheel is decided: the deck, by a multiplier in its configuration ([part B](#part-b-the-wiring)) |
| G6 | A deck's speed changes once a block: 344 steps a second. Under a hand that is a staircase of pitch | `lane.zig:150`: `step = rate * tempo`, one a block | how the wheel becomes a speed is the deck's (decided; part B), and not built. S6 |
| G7 | At a speed of 0 xzii's lane plays the one value under the playhead, every frame: a constant, which is a step on the outputs when it begins and ends | `lane.zig:189-193` with `step == 0` | S4 |
| G8 | A loop shorter than a block's travel wraps several times a block; at a high speed that is many seams a block. Nothing bounds it | `lane.zig:171-180`, a wrap for each output frame | a block reads at most two spans of the track, whatever the loop ([one block](#one-block)) |
| G9 | The window xzii's lane copies is refilled every block with up to 256 frames where 129 are used, and switches on the audio and on the depth for every frame | R24 | the run is sized to the block and the speed, and the depth is switched on once a run. C4 |
| G10 | xzii's renderer held its own sine table by value: four renderers, four copies | the resynthesis plan, "16,976 bytes" | the kernel's table is one constant in the program, read by both decks |
| G11 | The utility lane's sampler plays a sample "at its own rate", and the preview streams a file: either can be a file at another rate | `audio.md` Decisions | withdrawn as a gap: everything in the cache is 44,100 Hz, a sample and a preview too. The resampler holds no state, which is what lets the loader call it |
| G12 | Resynthesis works in hops of 256 source frames and speaks at the output's rate; with a file at its own rate its model is in the file's frames | the resynthesis plan | withdrawn: the cache holds 44,100 Hz frames, so a model is in the output's frames |
| G13 | There is no way to say what a block costs on the unit: xzii's `measure` has not moved, the emulator proves what is right and never how long it takes, and the unit needs its lease and Colin's word | the coordinator, 2026-11-22 | every cost below is a count or an estimate marked as one, until a measuring program runs on the unit (step 5) |

## Part A: the resampler

General code under `src/deck/dsp/`, and the engine's own under `src/deck/sinc/`. It imports
`std` and zlktr-core's `units` and nothing else: no arena, no thread, no kernel.

| File | Holds |
|---|---|
| `src/deck/dsp/window.zig` | the Kaiser window (with the Bessel function it is made from): a function of a place and a shape, no table of its own |
| `src/deck/dsp/kernel.zig` | the windowed sinc as one table, made at compile time from the deck's configuration, one copy in the program's constants; and the one output frame it makes from the source frames around a place |
| `src/deck/sinc/position.zig` | a position and a speed as whole numbers; a held loop's wrap |
| `src/deck/sinc/reach.zig` | which frames of the track a block reads: at most two spans |
| `src/deck/sinc/resample.zig` | `resample`: source frames in, a block out, at a position and a speed. No state |
| `src/deck/sinc/root.zig` | the map |

### The numbers

Each is declared once, in `src/deck/config.zig` (`config.sinc`), with its source and its
standing; the table and every bound are made from them at compile time. The code reads
them there and takes no description of its sizes: no test makes the kernel at another size
(Colin, 2026-11-22: AGENTS.md, the program's numbers).

| Number | Proposed | Why |
|---|---|---|
| Taps at a speed up to 1 | 32: 16 frames either side of the position, a third of a millisecond | below |
| Window | Kaiser, shaped for a stop band of 80 dB (beta 7.86) | below |
| Cutoff | half the lower of the two rates: at a speed up to 1, the source's own | the kernel is then exactly 1 at its centre and exactly 0 on every other whole frame: a position on a frame gives that frame alone, and a speed of 1 gives the file's frames by the same arithmetic as any other speed |
| Table | 128 entries a source frame, one wing: 2,049 values of `f32`, 8 KiB; a value between two entries is the straight line between them | computed: the line's worst error is -92 dB, below the stop band; 8 KiB leaves three quarters of the A9's 32 KiB first-level cache to the audio |
| Narrowing above a speed of 1 | the kernel is stretched by the speed, so its cutoff falls to half the output's rate and nothing folds; its taps grow with it: 32 times the speed | the one table serves every speed: a stretched kernel is the same table walked in smaller steps |
| The narrowing's limit | a speed of 4: 128 taps, 64 frames either side. Above it the kernel stays as it is at 4, and what is above the output's band folds | work a frame must have a bound; above four times, a record is two octaves up and under a hand |
| Greatest step | 8 source frames an output frame, either way: the deck's greatest speed, the same for every file, since the cache holds one rate (S7). To be set from the wheel once it is charted (S2) | a block's travel, and so what is read and summed, must have a bound |

What the kernel gives, computed for these numbers (a windowed sinc's own transform; not a
measurement of code):

| Taps, stop band | Level within 0.1 dB to | 1 dB down at | 3 dB down at | Stop band reached at | An image of a tone at 16, 18, 20 kHz |
|---|---|---|---|---|---|
| 16, 80 dB | 16.9 kHz | 19.1 | 20.7 | 28.9 kHz | -52, -27, -14 dB |
| 24, 80 dB | 18.6 kHz | 20.1 | 21.1 | 26.6 kHz | -81, -53, -20 dB |
| **32, 80 dB** | **19.5 kHz** | **20.6** | **21.4** | **25.5 kHz** | **-98, -98, -28 dB** |
| 32, 96 dB | 19.1 kHz | 20.4 | 21.3 | 26.3 kHz | -99, -78, -24 dB |
| 48, 80 dB | 20.3 kHz | 21.1 | 21.6 | 24.3 kHz | -88, -95, -54 dB |
| 64, 80 dB | 20.8 kHz | 21.3 | 21.7 | 23.8 kHz | -99, -91, -91 dB |

Reading it: with the cutoff on half the rate, what a kernel gives up is the top of the band.
At 32 taps everything to 18.6 kHz is whole and its images 80 dB down; a tone at 20 kHz has
an image only 28 dB down, at 24.1 kHz of the source, which a slowed deck brings down
towards the top of hearing. 64 taps holds to 20.3 kHz for twice the work. The table's size
by its entries a frame, for 32 taps: 64 gives -80 dB of error in 4 KiB, 128 gives -92 dB in
8 KiB, 256 gives -104 dB in 16 KiB. The gain at 0 Hz moves by less than -88 dB across the
places between two frames.

### The interface

Sketched, to be fixed in the spec before code; the Resynthesis stream reads it before it
is fixed, since a shift of key made as a stretch and a resample uses the same call.

```zig
/// A place in a track: a whole frame and a part of one, as 2^-32 of a frame.
/// The frame is 32 bits (zlktr-core O33: a longer track is refused at the load).
pub const Position = struct { frame: u32, part: u32 };

/// Source frames an output frame, signed, in 2^-32 of a frame: 1 << 32 is as recorded.
pub const Step = i64;

/// How far either side of a position the kernel reads at this speed: 16 to 64 frames.
pub fn reachOf(step: Step) u32

/// What a block reads of its track: one span, or two when a held loop's seam is crossed.
pub fn spans(at: Position, step: Step, loop: ?Loop, frames: u32, out_frames: u32) Spans

/// `out` from `source`, the frames `spans` named, at `at`, moving by `step` a frame.
/// Returns where the next block starts, and how many frames were made before an end of
/// the track.
pub fn resample(out: [][2]f32, source: Source, at: Position, step: Step, loop: ?Loop, frames: u32) Result
```

| Property | |
|---|---|
| State | none. Everything it reads is an argument and everything it changes is its result: the caller owns the position |
| Position and speed | whole numbers, so a position is exact, a loop wraps exactly, the same block is the same samples on the host and on the deck, and nothing drifts |
| Delay | none: the kernel is centred on the position and reads as far ahead as behind. A frame of the track reaches the output at the same time by this engine as by resynthesis |
| Backwards | the same call with a negative step; the kernel is the same both ways |
| Outside the track | silence: a position near either end reads zeros beyond it. Not a starve |
| What is not resident | the caller's to mark: it hands zeros for those frames and counts them |
| A speed of exactly 1 on a whole frame | the result is the source's frames, bit for bit, by the kernel's own zeros. The caller may then copy; a test holds the copy to the filter, so the copy is the same function made cheaply and not a second way |

### One block

The bound, as counts the code enforces:

| Work | Bound | At the proposed numbers |
|---|---|---|
| Output frames | the block | 128 |
| Taps an output frame | 32 times the speed, to the narrowing's limit | 32 at a speed up to 1; 128 at 4 and above |
| Multiply-adds a block | frames times taps times two channels | 8,192 at up to 1; 32,768 at 4 and above |
| Source frames a span | the block's travel and the reach on both sides | 159 at 1; 636 at 4; 1,144 at 8 |
| Spans a block | 2 | a block crosses a long loop's seam once at most; a block that would cross it more than once has a loop shorter than its travel, and then the loop with its reach is one span, no longer than a travel's |
| Memory | the caller's stack: the source as `f32`, two spans | 2 x 1,144 x 8 bytes: 18 KiB at the greatest speed; 2.5 KiB at 1 |

Nothing in it is bounded by a file or a device. A speed above the greatest is held at the
greatest, and counted by the caller.

### What it costs

Not measured: no code exists and nothing here can be timed on the unit yet (G13). What
xzii measured on the unit, for scale: a lane read between frames by a straight line cost
52 us a block, 1.8% of the block's 2,902 us; eight lanes of a deck, 293 us.

An estimate from the counts, to be replaced by step 5's readings: if a multiply-add with
its table read costs 10 to 20 cycles on the A9 at 996 MHz, one deck's block is 80 to
160 us at a speed up to 1 (3 to 6% of the block) and 330 to 660 us at 4 and above (11 to
23%), in one loop of plain code for every speed. That is one resampler a deck, not one a
lane. A deck that follows a clock is seldom at exactly 1, so the filter's cost is the cost
to plan on, as xzii's spec said of the straight line.

If the reading is too high, in order: the taps (the numbers above are a configuration);
then a second loop for speeds up to 1, where every tap shares one place between entries and
four taps go in one vector. It is not proposed first: it is a second loop for one result,
and the first reading may show it is not needed.

### How it is checked

All pure tests, beside the code, run on the host by `zig build test` and built for the deck
and run on the emulator's machine by `zig build test-deck`. Written before the code.

| Test | Shows |
|---|---|
| The kernel is 1 at its centre and 0 on every other whole frame | a frame is given as it is |
| A speed of 1 from a whole frame gives the source bit for bit, forwards and backwards | the copy and the filter are one function |
| A tone through a sweep of speeds, each way: its level, and the level of its images and of what folds, against the table above | the stop band and the narrowing (the deck-kinds plan's step 3) |
| A tone in a 48,000 Hz source played at 48,000 over 44,100 comes out at its own pitch | the loader's case: a file converted as it is loaded |
| A block's result does not depend on how it is cut into calls | no hidden state |
| The position after a block, a loop's wrap included, at the extremes of frame and part | the arithmetic, where 32 bits wrap |
| A block against the kernel's own formula worked directly, at speeds, places and loops taken at random | the table, its walk and the spans together |
| The spans a block names hold every frame it reads, for every case of speed, direction, loop and track end; never more than two; never longer than the bound | the bound, which the code asserts as well |
| A short loop at the greatest speed | G8 |
| A speed of 0 | S4, as decided |

The tests' own analysis (a tone's level by correlation) is in the tests. No transform moves
from xzii for it: xzii's `dsp/fft.zig` moves with resynthesis, which calls it.

## Part B: the wiring

The track deck's block, in the deck-kinds shape. Its ground is stream D's (the engine) and
it reads stream C's arena; neither exists yet.

| Step of a block | |
|---|---|
| The speed | the deck's tempo, its direction and the wheel: one `Step`. No rate is in it: the cache holds the output's. The wheel's part is the deck's own, and a multiplier whose value is a number of the deck's configuration: **decided, Colin, 2026-11-22**, in the coordinator's session and relayed, of who makes a speed of the wheel: "This is going to be the deck and a multiplier tied to a config." What the multiplier multiplies waits on the wheel's counter being charted |
| The spans | `spans` for the set's one position |
| The sum | for each span, each sounding stem's frames fetched from the arena, turned to `f32`, scaled by its level, and added into one run on the deck thread's stack; a muted or empty lane adds nothing; a frame that is not resident is silence and counted |
| The block | at exactly 1 forwards on a whole frame, the sum's frames copied; otherwise `resample` |
| The report | the new position, the frames starved, the block's peak: returned to the deck thread, which publishes them (R20) |

The straight line between two frames is never moved into this repository: the first lane
that plays here plays through this. One path.

### A file at another rate: converted once, on load

**Decided, Colin, 2026-11-22**: "We can now play other sample rates"; and how, when this
plan had read that as a conversion at every block: "I thought we were going to down sample
everything to 44100 when loaded into the cache", and "we'll use the same engine, but
convert once on load."

| Part | |
|---|---|
| Who converts | the disk thread, as it fills a page of the cache: decoding and converting are its, never a deck thread's |
| With what | this engine's `resample`, at a step of the file's rate over 44,100. It holds no state, so a page is made alone and pages in any order |
| What the cache holds | 44,100 Hz frames, and nothing else. The windows, the waveform, the deck, resynthesis and the sampler all see one rate, so nothing downstream of the loader knows a file had another |
| What a page reads | for a page of N frames from a file at rate R: the source frames under it, N x R / 44,100, and the kernel's reach either side, 16 x max(1, R / 44,100): 18 frames at 48,000, 35 at 96,000 |
| Where a page starts | its first frame's place in the source is worked from the page's index and the two rates by whole-number division, never by a running sum, so pages made apart meet exactly |
| A deck at a speed of exactly 1 | copies frames, whatever the file's rate was: the filter runs once, at the load, and not again |
| Points and grids | settled with zlktr-core (2026-11-22, on its main): what is stored and sent is always in the file's own frames. The loader turns a position into a cache frame with `units.framesAt(frames, from_hz, to_hz)`, exact and to the nearest frame, and a point set on the deck goes back by the same call; from a file at or above 44,100 Hz a cache frame goes to the file's and comes back to the same frame. A grid's tempo goes by `units.beatFramesAt`. The loader uses those two and does no arithmetic of its own. No rate below 44,100 is built for, since none is proposed to load |
| What it costs | the disk thread's, not a block's: for a second of 48,000 Hz stereo, 44,100 frames of 35 taps on two channels, 3.1 million multiply-adds. Not measured |

### What part B needs decided

| | Needs | Proposed |
|---|---|---|
| The engine | Colin's word on R15, R20, R23, R24 | as the review has them: a render that returns its report (R20); the set's hot state apart from its points, a position and a step of 8 bytes each (R23); the run sized to the block and the speed, one switch on the depth a run (R24) |
| D3 | whether a lane may hold something that is not a stem of the deck's set | no, as the deck-kinds plan proposes: it is what allows one resampler a deck. If yes, a resampler a lane: eight times the cost, the same code |
| D4, D5, D6 | which engine is in force, and the cut between them | not needed until resynthesis exists (stream K): with one engine nothing changes engine. The deck-kinds plan's answers stand as proposals |
| D1, D2, D7 | deck programs | not needed |
| O33 | a track's frames as `u32` in the hot state | decided, Colin, 2026-11-22 (core's `open.md`) |

### What it asks of stream C

| | Requirement | Number |
|---|---|---|
| C1 | A file at a rate that is not the output's loads (decided, S7): the loader converts it to 44,100 Hz as it fills the cache, with this engine, as [above](#a-file-at-another-rate-converted-once-on-load). The deck never sees a rate | proposed rates: 44,100, 48,000, 88,200, 96,000 Hz |
| C2 | Withdrawn: the cache holds 44,100 Hz frames, so the windows stay counts of frames at that rate, as xzii's | |
| C3 | The audio at a position is resident when the frames the kernel reads there are: the lane waits for the reach on both sides, not for one frame | 64 frames either side, at any speed |
| C4 | One call that gives a run of a lane's frames across pages as `f32`, and says which of them were resident. A page is read as zlktr-core's published value is: one attempt, and a read that meets a write may leave its output torn, so a page that misses is not resident for that block and nothing of it is used (the coordinator, 2026-11-22) | a run of up to 1,144 frames: one page's edge at most at 24 bits (4,096 frames a page) |
| C5 | Calls a block | two spans times eight stems: 16 at most; 8 without a loop's seam |
| C6 | The playhead a deck publishes carries its speed, not only its direction, so that what is read first is what is needed soonest in time | a block travels up to 1,016 frames at a speed of 8; the 8 s ahead is then 1 s. Past what is resident a lane is silent and counted, as it is today |
| C7 | One playhead a deck, its stems read in step | the deck-kinds plan's |

## Decisions waiting on the owner

| | Question | What is known | Proposed |
|---|---|---|---|
| S1 | The kernel: taps and stop band | the table above; cost is the taps | 32 taps, 80 dB. **Colin, 2026-11-22: "32 is probable also fine."** Taken as the number to build on; heard on the unit against 64 before it is called settled |
| S2 | The greatest speed, and what happens above it | the wheel is uncharted (G5). The cache holds one rate (S7), so the step is the deck's speed and the bound is the same for every file | a step of 8; above it the deck moves at that step and the blocks are counted. Set again from the wheel's fastest spin when the control map's sitting charts it |
| S3 | Coming back to a speed of exactly 1 with the position between two frames (G1) | staying there filters every frame after; moving onto the frame is a cut of less than half a frame, 11 us | **Decided, Colin, 2026-11-22: "yes on whole frame. I was thinkng about this, and I don't think it's optimal, but it works for now, if you have suggestions, let me know."** Built in the block: at exactly 1 forwards the block begins on the nearest whole frame. Suggested to him in its place and withdrawn: the step bent for one block so that the position arrives on a whole frame. His answer when it and two other ramps were put to him, 2026-11-23: "no ramp, if something is a cue, it starts playing from there, filter and catch artifacts." The move is counted (`Made.moved`) |
| S4 | A speed of 0 (G7) | a constant on the outputs, or nothing | **Decided, Colin, 2026-11-22: "we can tun this as some slow speed stuff wil be wanted, but silence and a certain thresh hold works. we can tune later."** A deck slower than a step that is a number of the configuration makes silence, its position still moving; any speed above it is rendered. Built in the block (`config.deck.still_below`, a first value of a thousandth of the deck's speed, to tune by ear) |
| S5 | Overshoot (G4) | the mixer's DSP is after the link; a limiter is a shaping nobody asked for | clipped samples counted where the block is converted, and no more. **Decided for every artifact of a cut, Colin, 2026-11-23**, asked what should handle the click or thump a hard cut can leave: "Count them, decide by ear": no extra processing now, cuts stay exact, they are counted and logged, and a filter is added only where one is heard on the unit. The count of clips is the output's, the deck thread's plan |
| S6 | A speed that moves inside a block (G6) | a wheel and a brake move the speed; a cue does not | **Decided, Colin, 2026-11-23.** First: "it needs to be smooth, this is what's going to drive scratching, spin downs, etc." Then, asked how a speed should change between one block and the next for the wheel and spin-downs, he chose "Line across the block" over one speed a block. Built: `resample` and the block take the step the last block ended at and the step this one ends at; the same twice after a cue, a jump, a load or a start, which have no line up to their speed |
| S7 | Which rates load, and where they are converted | the links carry 44,100 Hz only | **Decided, Colin, 2026-11-22: files at other sample rates play, converted to 44,100 once, on load into the cache, by this same engine** ([his words](#a-file-at-another-rate-converted-once-on-load)). Which rates is still the proposal: the four in C1, any other refused by name |
| S8 | Whether "build and wire" is the word the engine waits for | the coordinator has not been told | yes for what part B touches: the track deck's block, in the deck-kinds shape, with D3 as proposed |

## Steps

Each is a branch handed to the coordinator with what ran; each lands with its tests and the
spec's change.

| | Step | Shows it works | Needs |
|---|---|---|---|
| 1 | This note, read by Colin, the coordinator and whoever takes streams C, D and K | their word | |
| 2 | The spec, [`spec/sinc.md`](../spec/sinc.md): what is built, written with it | the coordinator's review | **built** with steps 3 and 4, on the proposed numbers |
| 3 | `dsp/window.zig`, `dsp/kernel.zig`: the table at compile time | pure tests; the table adds under two seconds to a build | **built** |
| 4 | `sinc/position.zig`, `sinc/reach.zig`, `sinc/resample.zig` | pure tests on the host and on the deck's build | **built** |
| 5 | The cost on the unit: a measuring program under `src/measure/` that times a block at each speed, as xzii's `measure engine` did | readings on the unit, mean and worst; the numbers in the spec | 4; the unit's lease and Colin's word |
| 6 | The sum and the track deck's block; the copy at exactly 1; the report | pure tests on a small arena | **built**: `src/deck/engine/block.zig`, [its spec](../spec/engine.md); S5 is the output's |
| 7 | Files at other rates, converted on load: the loader's call of `resample` and a page's exact place, with stream C | a pure test from a page's index to its frames; a system test from a file's header to the cache | stream C's loader; C1 |
| 8 | On the unit: heard at speeds off 1, under the wheel, with a 48,000 Hz file | Colin's ear; the counters | 6; the jog path; the unit |
| 9 | The seam to resynthesis: which engine is in force | the deck-kinds plan's step 5 | stream K; D4 to D6 |

Steps 2 to 4 and 6 are built, on the proposed numbers. The resampler's callers are the
arena's conversion and the block; nothing calls the block yet: the deck's thread and its
state are the prototype plan's P2 and P3.

## Not in this plan

| | |
|---|---|
| Reading the wheel: its link's frames, its counter charted | the links, and the control map's sitting at the unit. What the deck makes of it is part B's ([the speed](#part-b-the-wiring)) |
| Resynthesis, key lock, key shift | stream K, under xzii's resynthesis plan |
| The arena, the reader, the decoders | stream C |
| The deck's kinds, the state machine, the deck thread | stream D |
| The sampler and the preview | their own plan; G11 |
