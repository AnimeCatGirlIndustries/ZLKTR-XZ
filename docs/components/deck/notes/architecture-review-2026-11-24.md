# Application architecture review: cache, sinc and loading

Review date: 2026-11-24. This is a hand-over report, not an implementation plan already
carried out. The request was to review the prototype's architecture, especially its memory
cache, sinc processing and decode-to-memory cost, without development work. Disk and network
throughput are not the optimization target.

## Assessment

**Keep the ownership model, compact audio arena and shared sinc engine. Fix the loader's
operation lifetime and progress defects before optimizing it.** The architecture does not
need replacing. Its useful boundaries are already present: one arena writer, audio readers
that never wait for a page, pure deck transitions, bounded audio blocks, and one asynchronous
file interface for local and remote sources.

The weak point is the work between that file interface and page publication. A load's
logical lifetime can end before its borrowed memory is released by an outstanding operation.
There are also two ordinary input cases that can stop loading or panic the application.
After those are fixed, remove repeated planning and intermediate sample copies, and make
background work yield at smaller units. Increasing read size, file concurrency or cache
capacity would not fix these problems.

The existing measurements justify keeping sinc as the starting point. They do not establish
the current application's performance with both decks playing while a compressed, high-rate
track loads, waveforms update and controls run.

## Baseline and evidence

| Item | Reviewed state |
|---|---|
| Application | `96a93407a2df49d0f7f9f3c90c89b3a40f0c7963` |
| Shared library | `zlktr-core` at `43d694ca63a2044c28bcf7e7601bfdebaa3d383c`, clean when inspected |
| Compiler | Local `zig version`: `0.17.1` |
| Review branch | `review/architecture-memory-20261124`, cut from the application commit above |
| Work performed | Source, test and documentation inspection; arithmetic from configured sizes |
| Not performed | Implementation changes, new executable tests, builds, test-suite runs, emulator or unit runs |

Findings below distinguish a **source trace** from a **recorded measurement** and a
**validation gap**. The defect scenarios are traced through the code, not reproduced by a
new run. Source line numbers refer to the application baseline above. Core references name
that separate repository explicitly. Recheck the named functions if another session has
changed them before taking a finding on.

The detailed review covers `arena/`, `sinc/`, `dsp/kernel.zig`, `engine/block.zig`,
`disk/Loader.zig`, `disk/convert.zig`, the file-operation boundary, waveform construction and
their runtime wiring. Lifecycle, controls, audio threads and the existing test/measurement
programs were inspected for their contracts with these pieces. This is not a complete audit
of networking, display drivers, supervisor recovery, or every decoder's bitstream arithmetic.

## The running architecture

```mermaid
flowchart LR
    Source[Drive or peer] --> Files[Asynchronous file operations]
    Files --> Window[4 MiB encoded-byte window]
    Window --> Decode[PCM unpack or compressed decoder]
    Decode --> Convert[Convert to 44.1 kHz]
    Convert --> Page[Pack 24-bit stereo page]
    Page --> Arena[Publish arena page]
    Page --> Peaks[Overview and detail builders]
    Arena --> Block[Deck block: read, mix, sinc]
    Block --> Output[Audio device]
    Peaks --> Views[Published display snapshots]
```

The disk thread owns the mutable file/loader state and arena publication. Audio threads
receive a load handle through their command rings; they copy bounded runs of published
pages, render a block and advance their deck only when the device accepts it. Controls and
drawing use published state. The supervisor and application lifecycle remain outside the
sample-generation path.

These are sound boundaries to preserve:

- [Arena publication](../../../../src/deck/arena/arena.zig), especially `take`, `publish`,
  `release` and `end`, distinguishes filling pages, readable pages, and the identity of a
  track loaded into a lane. The load handle protects a reader from accepting a later track
  merely because it reused the same lane.
- [The audio read](../../../../src/deck/arena/read.zig):43–69 makes one guarded copy per
  touched page. An unavailable or invalidated copy becomes counted silence. It does not
  allocate, perform file I/O, wait for the writer or retry until successful.
- [The deck thread](../../../../src/deck/threads/deck.zig):130–205 limits commands per turn,
  calls the pure renderer, and commits rendered state only after a successful write.
  [Thread placement](../../../../src/deck/app/Thread.zig):118–138 also touches realtime
  stacks before entering their scheduling class.
- [The sinc block](../../../../src/deck/engine/block.zig):103–168 plans its bounded source
  spans, sums stems at a common position, then filters the sum once. File-rate conversion
  uses the same sinc implementation. Preserve that common numerical definition.
- [The file vocabulary](../../../../src/deck/files/op.zig) provides one asynchronous
  contract for drives and peers. The loader should satisfy its borrowing contract rather
  than bypass it with another file-reading path.

The current application has one stereo stem per deck. Although the block implementation
supports more stems and loops, [the running deck](../../../../src/deck/engine/deck.zig):375
passes no loop, and `config.deck.stems` is one. Library capabilities are not evidence that
all their application workflows are complete.

## Findings in priority order

P1 means fix before relying on repeated prototype loading. P2 means address during the
architecture/performance work before treating the prototype as a validated baseline.
P3 is a hand-over and reproducibility issue.

| ID | Priority | Finding | Evidence |
|---|---|---|---|
| AR1 | P1 | A load can release and reuse memory while an operation still borrows it; directory handles can also escape cleanup | Source trace |
| AR2 | P1 | A valid FLAC metadata layout can put the decoder cursor beyond arrived bytes and produce an invalid slice | Source trace |
| AR3 | P1 | A zero-byte candidate can hold the only load slot indefinitely | Source trace |
| AR4 | P2 | A full deck command ring can permanently lose the ready-track handoff | Source trace |
| AR5 | P2 | Rate-converted pages repeat position planning, and decoding crosses avoidable intermediate buffers | Source structure; performance magnitude unmeasured here |
| AR6 | P2 | The loader's time budget excludes waveform rebuilding and is checked only after a complete page | Source trace; older page timings exceed the nominal budget |
| AR7 | P2 | Current combined-load timing, peak memory and concurrent cache-read evidence are insufficient | Validation gap |
| AR8 | P3 | Stale architecture descriptions and incomplete dependency provenance weaken hand-over | Source/document mismatch |

### AR1 — retire operations before recycling their memory

The file contract says that an operation's path, input and output memory remains untouched
until its result ([`op.zig`](../../../../src/deck/files/op.zig):9–10).
[`Loader.unload`](../../../../src/deck/disk/Loader.zig):266–299 instead increments the lane
epoch, calls `endLoad`, queues a file close, discards the window's physical pages and clears
`active`. It does not wait for `load.flying` to finish. The next `turn` can begin another
load and read into the same region (:855, :878–883).

Ignoring a stale completion in `done` (:398–406) protects logical state, but cannot undo
bytes written into the borrowed buffer. [`Files`](../../../../src/deck/files/Files.zig):542–557
submits the read against the caller's buffer; close is a separate operation. Its timeout
and detach paths request cancellation and still deliver the operation's terminal result
(:165–178, :590–605). The cancellation request is not the end of the buffer's lifetime.

The same issue needs checking on every terminal path, not only LOAD pressed twice:

- Source departure calls `Loader.left` before `Files.detach`
  ([`Disk.zig`](../../../../src/deck/threads/Disk.zig):541–545). `left` can clear `flying`
  and continue consuming already-arrived bytes while the outstanding read is unresolved.
- Successful completion can call `endLoad` while read-ahead is pending: `turn` asks for
  another read before `makePages`, which ends the load when the final audio page is made.
- `endLoad` closes `load.file`, but not `load.listing`. Cancelling after `list_open` and
  before `list_read` completes loses that directory handle; the stale-result branch closes
  only a result tagged `opened`. Shared listing bytes and paths also require retirement.

**Reproduction to implement:** delay a read into load A's window; unload it and start B;
then complete A's read after B has initialized its window. Use a second volume or a peer so
the one-operation limit on a single drive does not hide the overlap. Also cancel a peer
directory read repeatedly, and complete a track while a trailing read remains pending.

**Required outcome:** a retired load still owns every borrowed byte and handle until all
its operations return terminal results. New work can queue, but cannot recycle that memory
early. Close every opened handle exactly once. Cover normal completion, rejection, reload,
source departure and stop through this same rule. A generation check or an asynchronous
cancel alone is insufficient. Keep the chosen one-active-load policy and single arena writer.

### AR2 — distinguish a parsed header from available audio bytes

[`flac.parse`](../../../../src/deck/codec/flac.zig):79–123 can skip a metadata body by its
declared length. On the final metadata block it returns `audio_offset` without reading
that body. This is reasonable for parsing, but the loader treats the result as immediately
decodable. `parse` sets `load.cursor` to that offset, and
[`decodeOne`](../../../../src/deck/disk/Loader.zig):671–673 slices from `cursor - base` to
`arrived - base` without checking their order.

A concrete valid layout is the four-byte FLAC marker, a 34-byte STREAMINFO block, then a
final PADDING block with a 512 KiB body and audio after it. Its audio begins at byte
524,334. Both metadata headers fit in the first 256 KiB read, so parsing can succeed with
only 262,144 bytes arrived. The first decode then attempts a slice whose start exceeds its
end. This is within the configured 4 MiB window; it does not require an oversized file
header. In the deck's ReleaseSafe build this invalid slice traps.

**Required outcome:** enforce `base <= cursor <= arrived` before constructing a decode
slice. A known header with audio not yet arrived must wait or advance the byte window
safely; EOF must produce a named refusal/end condition. Define the behavior for metadata
larger than the window explicitly, and preserve artwork extraction while skipping bytes.

**Acceptance cases:** construct metadata spanning one and several read boundaries, truncated
metadata at EOF, and an offset beyond the supported window. Vary read segmentation without
changing the decoded result. Apply the same availability invariant to MP3 frame/header
boundaries and PCM offsets, not a FLAC-only special case.

### AR3 — an empty candidate makes no progress

After a successful zero-byte open, [`Loader.done`](../../../../src/deck/disk/Loader.zig):410–418
sets `read_end = false`, `info = null` and state `reading`. `turn` computes a read size of
zero (:878–885), so no read is submitted. Parsing only starts from a read completion
(:433), and `makePages` returns immediately without `info` (:753). There is no operation
whose deadline will resolve this state.

The active load therefore holds the sole window indefinitely and later loads queue behind
it. This is reachable through normal candidate discovery:
[`Mounter.first`](../../../../src/deck/disk/Mounter.zig):212–235 chooses regular files by
name without requiring a recognized audio extension.

**Acceptance case:** put a zero-byte `0-empty` before a valid audio file, ask to load it,
and queue the other deck. The empty candidate must be skipped or refused with a defined
reason; discovery and the queued load must continue. Handle zero-length/EOF directly in
the progress state machine rather than adding a timeout to mask a state with no pending work.

### AR4 — structural commands need reliable delivery

[`control/step.zig`](../../../../src/deck/control/step.zig):235–258 records a request in
`state.holds` before emitting its one-time `.load` effect. It also clears that state before
emitting `.unload`. [`Controls.send`](../../../../src/deck/threads/Controls.zig):587–597
can fail to push to the ring; it retries tempo, vinyl and jog values, but not load or unload.
Subsequent `.ready` snapshots do not re-emit the dropped load because `holds` already equals
the request. The screen can report a ready track which the audio deck never adopted.

This is conditional on saturation, not a claim that ordinary control traffic regularly
fills the 64-command ring. Nevertheless, bounded queues need a defined failure contract.
Counting a lost user press is a separate, explicitly documented policy; silently losing
the transfer of a successfully prepared track is a state-consistency defect.

**Required outcome:** retain structural intent until accepted, or reconcile desired and
acknowledged load identity. Preserve command ordering, coalesce superseded intent where
appropriate, and never block the audio thread. Test a full ring during ready/unload, then
drain it and verify eventual adoption of exactly the latest intended track with no stale
load applied afterward.

## Memory cache: keep the representation, make its costs explicit

These are configured capacities and source-derived sizes, not measured resident memory.
Sources: [`config.zig`](../../../../src/deck/config.zig):384–412, :497–549;
[`arena/root.zig`](../../../../src/deck/arena/root.zig):27–55;
[`Loader`](../../../../src/deck/disk/Loader.zig):182–208.

| Storage or limit | Current value | Implication |
|---|---|---|
| Published audio | Stereo signed 24-bit, 44,100 frames/s; 6 bytes/frame | Compact shared representation; playback expands only the runs it needs |
| Arena | 21,845 pages × 24,576 bytes = 536,862,720 bytes | 512 MiB configured, rounded down to whole pages |
| A page | 4,096 frames, about 92.88 ms | Publication/allocation unit; need not be the minimum scheduling unit |
| Guaranteed share | 10,922 pages per lane, two lanes | 44,736,512 frames, about 16 min 54.43 s per deck |
| Track index limit | One hour | An indexing bound, not the current accepted whole-track duration |
| Ready threshold | 22 pages, about 2.043 s of audio | Playback begins before the whole track is resident |
| Arena bookkeeping | Under 512 KiB according to its existing size assertion | Separate from audio storage |
| Encoded-byte window | 4 MiB, one active load | No whole-file encoded copy |
| Source staging | 72 KiB of interleaved `i32` stereo | Intermediate input to page conversion |
| Decoded retention | 200 KiB of interleaved `i32` stereo | Sliding buffer, compacted with a copy; not a circular buffer |
| FLAC block workspace | 128 KiB | Planar samples copied into decoded retention |
| Waveform page workspace | 32 KiB of `f32` stereo | Immediately expanded from each newly packed page |
| Audio thread stack | 256 KiB each | Block sum/source/place arrays alone are about 28 KiB |

The table is not a complete process budget: decoder internals, metadata, artwork, snapshots,
other thread stacks, display surfaces, kernel allocations and file page cache also matter.
The loader currently reserves the entire track from its lane's guaranteed share
([`Loader.parse`](../../../../src/deck/disk/Loader.zig):550–557). Spare-page eviction is
available in the arena but is not the main loading policy. Tuning its replacement algorithm
is therefore lower priority than fixing the path actually used. Raising the stem count is
also not a capacity-neutral change: it divides this same pool among more lanes.

The lifecycle locks present memory **before** mapping the arena and load window
([`lifecycle.zig`](../../../../src/deck/app/lifecycle.zig):123–145). The code deliberately
relies on demand-filled pages and the unit having no swap; it does not precommit or lock the
full arena. Unload returns arena pages to the application's free pool without discarding
their backing memory, so resident usage follows the high-water mark. Measure repeated
large loads, not just a small first load, before claiming the 512 MiB choice leaves enough
memory for the whole application. Do not solve this by blindly touching all 512 MiB at startup.

There is also a CPU-cache cost to validate: core's `src/rt/generation.zig:55–68` ends a read
with an atomic read-modify-write of zero. This writes the generation word's cache line even
for a successful reader. The protocol is intentional; do not remove its fences as a speed
fix. Measure coherence traffic with both readers and a publisher active before changing
metadata layout or asking core's owner to alter the protocol. No fence defect is established
by this review.

## AR5 — improve the path from decoded samples to published pages

### Reuse the conversion plan

For a full 4,096-frame page at another rate, the current path performs three walks of its
128-frame blocks:

1. `Loader.makePages` calls `convert.needs` to request source frames.
2. `convert.make` calls `needs` again to obtain the same span.
3. `convert.converted` walks those blocks again to render them.

See [`Loader.zig`](../../../../src/deck/disk/Loader.zig):759–775 and
[`convert.zig`](../../../../src/deck/disk/convert.zig):64–83, :95–131, :147–151.
At source level this is 96 block walks, covering 12,288 output positions, for one page.
The window-retention calculation can call `needs` again when moving PCM bytes. This counts
algorithmic work, not generated instructions or a measured percentage of CPU time.

Make one canonical plan usable by both source acquisition and rendering. It may be retained
block by block to keep storage and yielding bounded. Keep the exact page/block origins,
end padding, sample counts and phase rules; `placeOf` deliberately computes an absolute
position with wide integer arithmetic. Do not replace the repeated walks with independently
maintained reach formulas that can diverge from the renderer.

Native-rate pages already bypass the FIR. Integer-position playback at unit speed also
already has the kernel's `.whole` optimization. These are not missing fast paths.
For fixed file-rate conversion, coefficient/phase reuse is a later profiling candidate
within this same engine. Do not assume a repeating rational phase table is automatically
identical to the current Q32 step and per-block absolute-origin behavior.

### Remove representation round trips

The present routes are:

- Native PCM: encoded bytes → interleaved `i32` staging → packed 24-bit page → `f32` page
  for overview/detail accumulation.
- FLAC: encoded window → planar `i32` block → interleaved decoded retention → `i32`
  staging → conversion/packing → `f32` waveform workspace.
- MP3 at another rate: decoder `f32` → rounded 24-bit-scale `i32` retention → `i32`
  staging → `f32` sinc input/output → rounded packed page → `f32` waveform workspace.
  Native-rate MP3 skips the sinc stage but still crosses retention and staging.

The copies are explicit in [`Loader.supply/decode/decodeOne`](../../../../src/deck/disk/Loader.zig):618–716
and `makePages`:774–782. Decoded retention is compacted at :646. The encoded window is
also compacted when necessary at :894–909; it is not copied in full on every page.

Even native 24-bit stereo has 42 bytes/frame of logical reads and writes across unpack,
pack and waveform expansion, before peak scanning: `6+8`, `8+6`, `6+8`. This is not a DRAM
bandwidth measurement; caches and generated code determine the actual cost. It does show
where redundant transformations are introduced despite a six-byte final frame.

Refactor the responsibilities into a single bounded pipeline:

| Responsibility | Contract to preserve |
|---|---|
| Encoded window and pending operations | Own borrowed bytes through terminal completion; expose only arrived ranges |
| Decoder cursor | Produce a bounded run with explicit frame origin, format and valid lifetime; retain required history without repeated full compaction |
| Conversion plan | Define needed frames and phases once, using the existing sinc semantics |
| Page builder | Consume those frames, quantize/pack once, and accumulate peaks without immediately unpacking the page again |
| Publication | The disk thread publishes finished pages, then snapshots that refer to those pages |

Start by eliminating redundant retention-to-staging copies and making retained decoded
frames circular or span-based where that actually reduces movement. Fuse packing and peak
accumulation using the **quantized** samples if waveforms are to retain their present meaning.
Avoid keeping a second whole-track float cache. A 32-bit stereo arena would reduce duration
by a quarter for the same bytes; require a measured benefit before reopening the compact
format decision. Likewise, separate responsibilities before adding decoder threads: more
threads would not repair borrowed-buffer lifetime and would need new ownership contracts.

Acceptance must compare samples, lengths, peak columns, clipping counts and page boundaries
across native/high-rate PCM and compressed inputs. A faster pipeline with different rounding,
lost decoder history or boundary discontinuities is not an equivalent refactor.

## AR6 — budget all background work, at a useful granularity

[`makePages`](../../../../src/deck/disk/Loader.zig):756–796 checks its 5 ms budget only after
an entire page has been decoded, converted, packed and added to both waveform builders.
The old measurements already put one 48 kHz conversion at about 5.7 ms and a 96 kHz page
around 10 ms. The value is therefore a soft stopping threshold, not a maximum time before
the disk thread handles another event. Decoder work also arrives in codec-frame units.

More significantly, [`Disk.turn`](../../../../src/deck/threads/Disk.zig):328–330 calls
`loader.playheads` **before** that budget begins. A moved detail window invokes
[`Loader.remake`](../../../../src/deck/disk/Loader.zig):949–960 synchronously. A large jump
can require up to 112 arena pages for 1,024 rows of 441 frames each: about 2.7 MB of packed
audio per lane, expanded and scanned. Nearby moves do preserve overlapping rows
([`detail.follow`](../../../../src/deck/waveform/detail.zig):72–91); the expensive case is
newly exposed rows, especially a jump that replaces the whole window.

This delays the disk thread's own completions, cancellation, stop handling and other work.
It does not by itself mean realtime controls or drawing are blocked for that duration:
they are separately scheduled threads. Shared CPU/cache contention still needs measurement.

Retain a work cursor for conversion and waveform rebuilding. Check a common background-work
budget between bounded units, prioritize terminal completions and retirement, and coalesce
detail demand to the latest playhead rather than finishing obsolete windows. A page can
remain unpublished until complete while its construction yields between blocks. State the
largest indivisible decoder operation and measure it instead of promising a tighter budget
than it can meet.

## Sinc: keep it, validate the unresolved quality and timing envelope

The implementation has several good properties: fixed-point positions, bounded reach,
one compile-time kernel table of 2,049 `f32` values (8,196 bytes), a shared mathematical
definition for playback and file conversion, and no allocation in the rendering kernel.
Its tests are stronger than comparisons against another call to the same implementation:
[`resample.zig`](../../../../src/deck/sinc/resample.zig):331–356 evaluates the direct
windowed-sinc formula, and the file also contains seeded position/ramp coverage and tone,
image and alias checks (:566–599). Preserve these oracles through optimization.

The unresolved limits should be explicit:

- The configured kernel has 32 base taps and narrows only through speed 4, while travel is
  allowed through speed 8. Aliasing above the narrowing cap is an explicit cost/quality
  policy, not full-band anti-alias protection at every supported jog speed. The current
  file-rate ratios, at most 96,000/44,100, are below that cap.
- [`stretchOf`](../../../../src/deck/sinc/resample.zig):70–77 chooses the fastest endpoint
  for the entire block. Changing speed preserves position continuity, but the filter's
  cutoff can change from block to block. Multi-block sweeps and listening during jog/brake
  changes should check this behavior; an audible defect is not established here.
- Forward unit-speed snapping and the `.whole` kernel are existing decisions. Preserve
  their exact behavior. The same applies to deliberate cuts: this review does not propose
  adding fades at cues or zero crossings, or changing loop semantics incidentally.
- Resampling changes pitch with speed. It is not a key-lock/time-stretch implementation.
  Those would be separate product and architecture work if requested.

### What the recorded timings actually establish

[The engine spec](../spec/engine.md#what-a-block-costs-on-the-unit) and
[arena spec](../spec/arena.md#on-the-unit) describe a 2026-11-23 run at application commit
`a55ce7d`, 20,000 blocks per reading, with the application stopped, memory locked and the
measuring thread on the audio core at the deck's scheduling class. Its arena was 512 pages
(12 MiB); it did not run the full application with a disk writer and audio interrupts.

| Recorded operation | Mean | Worst |
|---|---:|---:|
| One stem, exact unit speed | 38.1 us | 80.3 us |
| One stem, speed 1.0595 | 168.3 us | 247.6 us |
| One stem, speed 2 | 271.8 us | 355.3 us |
| One stem, speed 8 | 550.0 us | 627.3 us |
| Eight stems, speed 8 | 984.8 us | 1,080.0 us |
| One 4,096-frame page converted from 48 kHz | 5,695 us | 5,788 us |

The audio period is about 2,902.5 us. These records support isolated block-generation
headroom and a worthwhile focus on file conversion. Adding two isolated worst readings is
not a proof of the two-deck deadline under the current application.

[The files plan](files-plan.md#the-numbers) also records an older 180-second native WAV
load in 3.3 seconds and a 96 kHz WAV load in 30.5 seconds, with ready times of 77 and 390 ms.
Those precede the current windowed path and are reference points, not a current matched
comparison. The raw `measure-20000-20261123.log` named by the specs was not found at its
documented location in the local services checkout during this review. The table above
relies on the checked-in record; none of these measurements was independently rerun here.

## AR7 — close the evidence gaps with the existing harnesses

There is substantial existing coverage. [Drive load tests](../../../../tests/machine/drive/load_test.zig)
exercise native and converted PCM, sequential versus jumped reads, read failures, files
larger than the window, AIFF, constructed FLAC, MP3 and late artwork.
[Reference-encoded tests](../../../../zbuild/encoded.zig):57–77 check the decoders in a
host Debug executable. They do not run that reference-encoded corpus through the deck's
32-bit loader. Extend the existing test arrangement to cover actual compressed frames and
metadata segmentation on that path, without adding a parallel loading implementation.

[The concurrent arena test](../../../../tests/system/deck/arena_test.zig):14–80 checks page
turnover on a small pool. Its stamp identifies lane and page, not successive loads of that
same lane/page, and it exercises `begin/end` rather than the entire production `read.run`
path. Add load identity to the oracle and exercise cross-page reads during unload/reload.
Keep model/interleaving tests as well as a bounded physical multicore run: the test itself
correctly says host/emulator execution does not establish the target's ordering behavior.

For performance, extend the existing measuring program rather than building a second
benchmark application. [`measure load`](../../../../src/measure/load.zig):76–95 currently
drops file cache and reports end-to-end ready/whole time; it does not attribute CPU cost.
The block and audio-turn measurements isolate useful pieces but do not replace a combined
application run. Use the following future matrix after correctness is fixed:

| Question | Evidence to collect |
|---|---|
| Where does loading spend CPU? | Separate decode, plan, FIR, packing, waveform and buffer-compaction time; bytes moved; warm-input and cold-input runs of the same files |
| Did the refactor improve the prototype? | Matched ready/whole times before and after, same files and build mode; output samples and peaks checked independently |
| Do both decks meet their deadlines? | Both playing while loading a high-rate compressed file, drawing and moving controls; near-unit, changed-speed, reverse and high-speed cases; underruns, missing frames, over-budget turns and tail latency |
| Does retirement remain responsive? | Reload, source departure and stop during delayed reads, decoding and detail rebuild; time to terminal cleanup and all resource counts returning to baseline |
| Does the memory choice fit? | Peak RSS, available memory, page faults and relevant kernel/file-cache use over repeated near-capacity loads, unloads and reloads with the full application active |

The deck's current `turn_us` starts after `os.uring.wait` returns
([`threads/deck.zig`](../../../../src/deck/threads/deck.zig):141–144). It therefore does not
include time the ready thread spent waiting to be scheduled. Preserve existing maximum,
underrun and starvation counters, and relate wake timing to the device clock; mean render
time alone is not the acceptance criterion. The emulator is for correctness, not unit
throughput claims. Record exact source/dependency/kernel identities, build options and raw
results for each future measurement. No such campaign was started for this report.

## AR8 — reconcile documentation and preserve dependency identity

Some descriptions still say the disk thread or deck caller does not exist:
[`arena/root.zig`](../../../../src/deck/arena/root.zig):1–4,
[the engine spec](../spec/engine.md), [the sinc spec](../spec/sinc.md), and portions of
[takeover state](../../../takeover/state.md). The running call sites above contradict those
claims. Existing plans also mix proposals, decisions and later measured results. When the
owners make the changes, update each component's canonical spec and link it from the plans;
do not let this dated review become another live specification.

[`zbuild/core.zig`](../../../../zbuild/core.zig):20–34 imports a live sibling checkout.
[`zbuild/program.zig`](../../../../zbuild/program.zig):32–47 stamps the application commit
and tracked-dirty flag, but not core's identity. The same application commit can therefore
describe builds with different shared synchronization or codec-support code. Record the
selected core revision and dirty state/content identity in build/measurement provenance.
Whether dependency pinning is appropriate is separate from this minimum reproducibility
requirement. Changes needed inside core belong to its owner.

## Work packages for the next sessions

These are proposed follow-up changes. None was implemented by this review. Have the
coordinator assign ownership against the then-current tree; keep one owner for overlapping
edits to `Loader.zig`.

| Package | Scope and order | Done when |
|---|---|---|
| A: loader correctness | AR1–AR3 first; loader/file-operation boundary and focused cases in the existing drive/system tests | Pending operations retain their memory; every load makes progress or reaches a terminal result; empty files and segmented metadata cannot hang or trap; no handles leak |
| B: reliable track adoption | AR4; controls step/effect delivery and engine command contract | Saturation tests converge to the latest intended load without blocking or stale adoption |
| C: conversion and copy cost | AR5 after A's lifetime contract is settled; shared page plan, decoded-span consumption, packing/peak construction | Same numerical and waveform results across chunk/page boundaries, with stage measurements showing less work |
| D: background fairness | AR6, coordinated with C's yielding units | Conversion and detail work yield predictably; completions, stop and retirement are serviced within a stated measured bound |
| E: integrated acceptance | AR7 after the affected branches are gathered | Current combined workload, high-water memory and concurrent reload evidence is saved with exact provenance; limits remain explicit |
| F: documentation/provenance | AR8 alongside the relevant owners' changes | Canonical specs describe the running program, and a recorded build identifies both application and core |

For each implementation hand-over, use [AGENTS.md](../../../../AGENTS.md)'s current checks
and give their exit statuses and exact pass lines. In particular:

- Loader/files/disk-thread work requires `zig build fmt`, `zig build`, `zig build test`,
  and the affected `test-deck` areas `deck`, `drive`, `supervisor`, `boot`, `root`.
- A change to `threads/Controls.zig` falls under that same `threads/` area mapping. A
  pure-only change to `control/step.zig` follows the pure-code hand-over rule. Include
  `links`/`far` or other areas if those paths also change.
- An isolated pure sinc/converter change needs the pure-code hand-over checks; the
  coordinator runs its appropriate 32-bit area checks. Once wired into the disk thread,
  use the runtime requirements above.
- Changes to the build or test runner invoke the broader merge requirements in AGENTS.md.
  Only the coordinator runs the whole `test-deck` set; other sessions run their named areas,
  respecting leases and the documented host-load rule.

This report itself is documents only. Its hand-over does not claim a fresh test pass or
unit validation. The next useful development step is package A, followed by measured changes
to the existing pipeline; the basic cache and sinc architecture should remain recognizable.
