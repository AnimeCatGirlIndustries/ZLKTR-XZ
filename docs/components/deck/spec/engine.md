# deck: the engine

## Purpose

What a deck plays. This file specifies what is built, under `src/deck/engine/`: a track
deck's block (`block.zig`), which reads a set's stems from [the arena](arena.md), sums
them, and makes the deck's block of output frames through [the sinc engine](sinc.md).
Its caller is `deck.render` ([a deck's state](deck.md)), which nothing in the program calls
yet: the thread that holds a deck and the output it writes to are not built. They are
[the deck thread's plan](../notes/deck-thread-plan.md)'s DS4 and DS5, and the sinc
plan's part B ([its plan](../notes/sinc-plan.md)).

## Interfaces

### Terms

| Term | Is | Defined in |
|---|---|---|
| Set | what a track deck plays: one or more stems of one item, with one position, one step and one loop for all of them. A stereo file is a set of one | the prototype plan, A set of stems |
| Stem | one of a set's streams of audio: its level, and the load of a lane of the arena its audio is in (`arena.Loaded`, which the disk thread gives the deck with the track). 8 bytes, asserted | `block.Stem` |
| Mutes | a bit a stem, by its place in the set: a muted stem adds nothing and is not read; its audio and its place are kept | the call's `muted` |
| Block | `config.audio.block_frames` output frames, stereo, as `f32`: 128, 2.9 ms | `block.block_frames` |
| Still | a deck both of whose steps for a block are smaller than `block.still`: one frame in `config.deck.still_below` output frames | `block.still` |

### The call

`block.make(A, arena, out, stems, muted, at, from, to, loop, frames)`: makes `out`, a
deck's block, from `stems`, whose audio is in `arena` (an arena of type `A`), less those
`muted`: a set `frames` long, walked from `at` (a `sinc.Position`), round `loop` if one is
held, at a step that moves in a straight line from `from`, the step the deck's last block
ended at, to `to`, the step this one ends at (each a `sinc.Step`;
[the sinc spec](sinc.md#a-step-that-moves)). The same step twice is a step that does not
move: a deck at a steady speed, and the first block after a cue, a jump, a load or a
start, which begin at their speed with no line up to it. It
holds nothing between calls and writes nothing but `out`: the position, the step and the
loop are the caller's, and what it found is what it returns.

| `Made` | |
|---|---|
| `at` | where the next block starts; where the position rests, when `ended` |
| `made` | output frames made from the set: fewer than a block when an end of the track was reached, and the rest is silence |
| `ended` | the position ran off an end of the track |
| `held` | a step asked for was greater than the greatest, and was held at the greatest |
| `still` | both steps were below `still`: the block is silence by rule, not for want of audio. Its going true and false between blocks is a cut to silence and from it |
| `moved` | the block moved the position onto a whole frame before it began ([a speed of 1](#a-speed-of-1)) |
| `missing` | frames the block asked of the arena that were not resident, over every stem. They were read as silence |
| `starved` | a bit a stem, by its place in the set: that stem had frames that were not resident |

### The numbers

| Number | Value | Standing |
|---|---|---|
| `config.audio.block_frames` | 128 | a choice: xzii's block, which the unit took on both links |
| `config.deck.still_below` | 1,024 | a first value, to tune by ear. Colin, 2026-11-22, of a speed of 0: "we can tun this as some slow speed stuff wil be wanted, but silence and a certain thresh hold works. we can tune later." At a thousandth of its speed the top of the band, 20 kHz, comes out at 20 Hz |
| `config.deck.stems` | 1 | a choice: a stereo file, until a set of stems is loaded. The call takes a slice, and its tests make a set of two |
| `block.stems_max` | 8 | the bits of the mutes and of `starved` |

## Behaviour

### A block

| | Step | |
|---|---|---|
| 1 | Each step is held to the greatest (`sinc.resample.held`), and said in `held` | |
| | Where the block begins: the position given; or, at a step of exactly one frame forwards that is not moving, with the position between two frames, the nearest whole frame to it, half a frame going up; said in `moved` | [a speed of 1](#a-speed-of-1) |
| 2 | The block's walk, made once (`sinc.resample.walk`): where each frame is read, the spans that takes (one, or two when the walk goes round a held loop's seam), and where the deck is after it | |
| 3 | A still deck, or a set with no stem sounding: `out` is silence and nothing is read; the position has moved by the walk | a muted stem's audio is not asked for, so it is never counted missing |
| 4 | For each sounding stem, for each span: a run of its lane's frames from the arena (`arena.read.run`), added into the span's sum at the stem's level. What was not resident is silence in the sum, and counted | the stems in the set's order |
| 5 | The block filled from the sums at the walk's places (`sinc.resample.fill`) | the filter runs once, whatever the count of stems: a sum of stems resampled is the stems resampled and summed |

### A speed of 1

At a step of one frame either way from a whole frame the sinc engine's kernel is 1 on the
frame and 0 on every other, so it reads the frame alone ([the sinc spec](sinc.md#a-speed-of-1)).
The block then asks the arena for its own 128 frames and no other, adds them, and what comes
out is the track's frames at the stems' levels. There is no second path for it.

A deck that comes back to exactly that step forwards and stays there (both of a block's
steps are it) with its position between two frames begins its block on the nearest whole
frame: a move of half a frame at most, 11
microseconds, and the one place a position is moved that nothing asked to move. Left
between two frames, every frame after would be filtered until a cue, a jump or a load put
it on one. In reverse, and at any other step, a position is left as it is. It is moved
whether or not the block sounds: the position is the deck's.

### What is not resident

A page of the arena that is not there, is being filled, or changes hands under the read is
silence for its part of a run, all of it; and a stem whose load of its lane is over (the
lane was unloaded, whatever it holds since) is silence for the whole run, every frame
counted ([the arena](arena.md#a-run)). No order of commands between threads is relied on
for it. The block plays on:
its position moves by the walk, whatever was read. Whether a deck waits for its audio is
the caller's, from `missing` and `starved`.

### The loop

A held loop is of the set: it has a frame and it ends no later than the set does. The deck
makes no other: its state's `next` is the one place a loop is made (the deck thread's
plan; agreed with its session, 2026-11-23). The block asserts it where it takes the loop,
so a deck that handed another is a named stop and not a walk gone wrong. Below the block,
the walk takes what is not a loop as none ([the sinc spec](sinc.md#terms)).

### The length of a set

A set is taken to be no longer than the longest track its arena holds
(`A.max_track_pages` pages): a length beyond it is cut to it, so no run asks past what the
arena's tables hold.

## Limits and budgets

A hot path. Its bound, as counts, at the deck's numbers:

| Work | Bound |
|---|---|
| Stems read | the set's sounding stems, `stems_max` at most |
| Runs of the arena | two a sounding stem: 2 for a stereo file, 16 for eight stems |
| Frames a run | `sinc.resample.spanFrames(128)` at most: 128 at a speed of 1 on a whole frame, 159 between frames, 1,144 at the greatest step. Two pages of the arena at most |
| Frames added | each run once |
| The resample | [the sinc spec](sinc.md#limits-and-budgets): 128 frames, 2 to 256 multiply-adds each |

| Rule | How it is met |
|---|---|
| No allocation | its working memory is its own stack: the two spans' sums and one stem's run, three times 1,144 frames of `f32`, and the block's 128 places: 28 KiB, whatever the step |
| No waiting | no lock, no system call; the arena's read is one attempt a page |
| A constant bound | the loops are over the set, two spans, a span's frames and the block |
| Nothing shared is written | it returns `Made`; the caller publishes |

### What a block costs on the unit

Read by `measure 20000` (`src/measure/block.zig`), 2026-11-23, by xzii-services at the unit:
image `zlktr-utility-7bc21632125d`, the program built from zlktr-xz `a55ce7d`, the deck
program held, started from inside the application's cgroup, on core 3 at SCHED_FIFO 80 with
memory locked and no audio interrupt beside it. Each case is 20,000 blocks (58 s of audio)
of noise from an arena of the program's own (the deck's page and longest track, 512 pages),
every block timed alone, the clock's two reads (2.3 us mean, 40 us worst) included. A block
is 2,902 us. Exit 0, no frame missing in any case. The output is kept at
xzii-services `.tmp/measure-20000-20261123.log`.

| A block at | 1 stem, mean | worst | 8 stems, mean | worst |
|---|---|---|---|---|
| exactly 1 from a whole frame: the frames copied | 38.1 us | 80.3 us | 91.6 us | 130.0 us |
| one part in 2^32 over 1: the kernel, unstretched | 151.5 us | 233.3 us | 218.9 us | 312.0 us |
| 1.0595, a semitone up | 168.3 us | 247.6 us | 239.2 us | 333.6 us |
| 1.0595 in reverse | 169.4 us | 250.0 us | 243.2 us | 324.6 us |
| a spin down, 1 to rest in the block | 156.8 us | 238.6 us | 198.2 us | 292.6 us |
| 2 | 271.8 us | 355.3 us | 395.3 us | 479.0 us |
| 4 | 518.8 us | 602.0 us | 757.9 us | 851.0 us |
| 8, the greatest | 550.0 us | 627.3 us | 984.8 us | 1,080.0 us |
| The stack one call uses, at 8 with 8 stems | 28,471 bytes, to within 512 | | | |

What the rows say:

| Reading | |
|---|---|
| A stereo file off a speed of 1 is under a tenth of the block: 168 us mean, 248 us worst at a semitone, 5.8% and 8.5% | the prototype's deck. Two decks on the one audio core, at their worst together, are 17% of a block |
| At the greatest step one stem is 550 us mean and 627 us worst, 19% and 22% | two decks spun at 8 together are 43% of the shared core's block at worst |
| Eight stems at the greatest step are 985 us mean and 1,080 us worst, 34% and 37% | two such decks on one core leave about 740 us of a block at worst for the device's wake and write: too close. That case is a core a deck, as xzii found for eight lanes at two periods; then the kernel's narrowing (`config.sinc.narrowing`) and four taps in one vector, in that order, if it is still too much |
| The copy at a speed of 1 is 38 us, what xzii's lane read cost (35 to 41 us) | the filter's cost is the difference: 113 us for 8,192 multiply-adds at a step just over 1, about 14 ns each with its table read, 14 cycles at 996 MHz. The plan's estimate was 10 to 20 |
| A stem more is about 8 us at a speed of 1 and about 60 us at 8 | the sum before the one filter: eight stems are not eight filters |
| The stack is 28,471 bytes, as the block is made to use (28 KiB) | it fits the 32 KiB first-level cache with little over at the greatest step; at a speed up to 1 a block touches about 5 KiB of it (three runs of 159 frames and its places). Its readings show no sign of the cache's edge: a block at 8 costs what its taps say |

Not read here: the block on the deck program's own thread beside the device's write and
the other deck (the deck thread's `turn` reading, in the same program); the deck's 512 MiB
arena, whose pages lie further apart than 12 MiB's; the audio interrupt beside it.

## How it is checked

Pure tests beside the code, in the `deck` test binary, on an arena of 64 pages of 256
frames for two lanes. Every track is noise made in the test and placed as a loader would.

| Checks | |
|---|---|
| One stem at a level of 1 | the block is the sinc engine's block of the whole track held as floats, value for value: seven steps either way, with no loop, a long one and one shorter than a block's travel, from four places including both ends of the track; and `Made` is what the sinc engine returned |
| A speed of 1 | with one page of a track resident, a block from that page's first frame forwards, and from its last in reverse, is its frames with nothing missing; between two frames the same block misses the fifteen frames it reaches into the page before |
| A set of two | the block is the sinc engine's block of the two tracks summed at their levels; with one muted, the other alone; a muted stem whose audio is gone is not counted; every stem muted is silence with the position moved |
| What is not resident | one stem missing a page: silence there in the sum, the frames asked counted, its bit set, the position where it would have been; nothing resident: silence, every frame of each stem counted; a stem's lane loaded with another track: silence, and nothing of the new track |
| Back at a speed of 1 | under half a frame past a frame: that frame, and the block is the track's frames with nothing else read; half a frame or more: the frame above; in reverse and at any other step the position is left; a muted set's position is moved the same |
| A step that moves | the block is the sinc engine's at the same two steps: a spin down to rest and up from it, a bend, a turn of the hand, a brake from the greatest step, a step held, each with no loop, a short one and a long one; a deck coming to rest is heard to the end of its line and is silent only when both steps are below the still step; a step that is moving is not moved onto a whole frame |
| Still | just under the step: silence and the block's travel taken, both ways; at the step: sound; at 0: silence and the position where it was |
| The ends | a step past the greatest held and said; the track's end ends the block; a length past the arena's longest track is cut to it |

## Decisions

| Decision | Because |
|---|---|
| The sum first, the filter once | a set has one position and one step, so resampling the sum is resampling each stem; eight stems cost seven more reads and adds, not seven more filters |
| A still deck is silent, below a step that is a number of the configuration (Colin, 2026-11-22) | a record held still has nothing to say, and the one value under a stopped playhead is a constant on the outputs; slow speeds above the step are wanted and are rendered |
| A still deck's position moves | the hand is still turning the platter, however slowly: the position is the wheel's, the silence is the rule's |
| The block returns what it found and holds nothing | zlktr-core's review, R20: the deck's thread publishes |
| One run a stem on its way into the sum, for one stem as for eight | one loop; a set of one pays one extra pass over at most 1,144 frames. To measure before it is made cleverer |
| At exactly its own speed forwards a deck begins on a whole frame (Colin, 2026-11-22: "yes on whole frame. I was thinkng about this, and I don't think it's optimal, but it works for now") | playing as recorded is then a copy of the file's frames and costs no filter. What is not optimal about it is in the sinc plan's S3, with what was suggested in its place |
| A step moves in a line across the block, and a block after a cue, a jump, a load or a start is handed its speed twice (Colin, 2026-11-23: "Line across the block", with the question's own words that a cue or a play press "starts from its frame at full speed and full level, no ramp"; and "no ramp, if something is a cue, it starts playing from there") | scratching and spin-downs are this engine's, and need a pitch that moves without steps; a cue is a cut |
| What a cut can leave is counted, and nothing is done to it yet (Colin, 2026-11-23, choosing "Count them, decide by ear: no extra processing now. Cuts stay exact; we count and log where they happen, listen on the unit, and add a filter only where one is actually heard") | `Made.moved` and `Made.still` are the block's two; the deck's own edges and the output's clips are its caller's. Heard once since, at the unit: a slight click at PLAY on a 96 kHz tone at a quarter of full scale. Colin, 2026-11-23, told the deck thread's session: "leave cut as is, there should be a feature at some point to snap hot cue point at zero crossing." So a start stays a cut on its frame; where a cue lands is what may change, with hot cues ([the deck thread's plan](../notes/deck-thread-plan.md)) |
| The arena's type is a parameter | its tests make a small arena |
| A stem names a load of a lane, not a lane (agreed with the arena's session, 2026-11-22) | a deck still holding a track that has been unloaded is given nothing of what the lane holds next, with no order between three threads to keep. 32 bits, so a stem stays 8 bytes |
| The mutes are a bit a stem, beside the stems | as `starved` is; a stem is then its level and its audio and nothing else |

## Gaps

| Gap | |
|---|---|
| No deck thread and no output: its one caller, `deck.render`, is itself uncalled | the deck thread's plan, DS4 and DS5 |
| A sample beyond full scale is not counted here | the output's conversion, the sinc plan's S5 |
| What makes a step move: the wheel, a brake | the deck's `stepOf` and the wheel's reading: the deck thread's plan; the prototype plan's P5 |
| Eight stems at the greatest step on both decks on one core leave about 740 us of a block at worst ([above](#what-a-block-costs-on-the-unit)) | a core a deck before any change to the block; the deck thread's plan's layout |
| The stack's 28 KiB beside the deck thread's own on the audio core: measured alone, not in the deck program | the deck thread's `turn` reading |
| Not heard | |
