# deck: a deck's state, what it is sent and what it says

What a deck is between its thread and everything else: what it is sent and reads, its state
and the three things done to it, how each block's step is made, and what it says of itself.
The state, what a deck is sent and what is done to it are zlktr-core's model of a deck
(`zlktr_core.deck`, its `docs/spec/deck.md`), named at this deck's numbers under
`src/deck/engine/`; the block made from the arena and the report are this program's. All of
it is pure: nothing allocates, waits, reads a clock or is shared, and `next` and `stepOf`
are a constant amount of work. [The deck's thread](deck-thread.md)
holds the state, feeds it and publishes the report; the block itself is
[the engine](engine.md)'s. The jog's reply, the jog tracker, the platter's state machine and
the gating table are in [controls.md](controls.md).

## Where it is

| File | Holds |
|---|---|
| core's `deck` (`src/deck/model.zig`, `src/deck/sent.zig` there) | the model: `Deck`, `Tempo`, `Settings`, `Track`; `next`, `stepOf`, a block's `step`, and `after`, what a block leaves of the deck; `Command`. Its numbers are a `Description`'s: what names a loaded track, the jog, the rate, a block's frames, the tempo's limit, a scrub's turn, the resampler's shape |
| `src/deck/engine/command.zig` | core's `Command` named at the arena's load (`arena.Loaded`); the `Ring` |
| `src/deck/engine/deck.zig` | core's model at this deck's numbers, its `Deck`, `next`, `stepOf` and `step` named; a block's `make` |
| core's `jog.platter` | the platter's state machine, the hold's follow point and correction, the nudge's bend ([controls.md](controls.md)) |
| `src/deck/engine/report.zig` | `Report` and `of`; `Counts`; the diagnostics `Watch`, `Episode`, `Trace` |
| `src/deck/engine/block.zig` | `make`: a block from the arena at a step ([engine.md](engine.md)) |
| core's `jog.tracker`; `src/deck/jog/root.zig` | the jog tracker, held beside the deck; the deck's jog as core takes it (`jog`), its `Tracker`, `Platter` and `limits`, at `config.deck.jog` |
| `src/deck/threads/deck.zig` | the deck's thread: `Shared` (the ring, the report, the counts), the turn |
| `src/deck/config.zig` | `deck`, `deck.jog`, `audio.block_frames` (128), `arena.rate` (44,100), `sinc.greatest_step` (8) |

## What a deck is sent, and what it reads

**The ring.** `command.Ring`, `deck.command_ring` (64) events, each a command of at most 16
bytes and its time (`command.Sent`, at most 24), one producer (the controls thread), popped by the deck's thread. Events: each happened once, and the deck applies them in the
order they were sent. A deck is sent nothing else by the controls: every level it acts on
is its own field, changed only by an event (core's `docs/spec/deck.md`, "One stream of
events"). A command holds no pointer. The program's stop is not a command: it is asked through the thread.

| Command | Carries | Sent |
|---|---|---|
| `tempo_reset` | | TEMPO RESET pressed. What it does goes by SHIFT as the deck holds it |
| `loop_in`, `loop_out`, `reloop` | | LOOP IN, LOOP OUT, RELOOP/EXIT pressed ("Cues and loops") |
| `pad`, `pad_up` | the pad's number from 0 | a pad going down and coming up; a pad found up is its let-go too ([controls.md](controls.md), "The pads and the rest of the cue and loop keys"). What the pad does is the deck's pad mode's |
| `pad_mode` | the mode: hot cues, loops of beats, slip loops, jumps of beats | a pad mode key pressed. The mode is the deck's own, said in its report |
| `four_beat` | | 4 BEAT going down |
| `loop_in_up`, `loop_out_up`, `four_beat_up` | | LOOP IN, LOOP OUT or 4 BEAT came up. The deck holds LOOP IN and LOOP OUT down from their press to this, and of 4 BEAT only its hold while it waits (core's `docs/spec/deck.md`, "Beat loops"); a let-go of a key it does not hold is passed over, and a load and an unload let go of all. It times 4 BEAT's and LOOP IN's holds itself, `deck.loop_hold_ms` (700) from the wake of the turn that learnt the press to the wake of the turn that finds it due, so a hold is made within one turn of its time (2.9 ms while the stream runs); the wake is told only by a turn that emptied the deck's ring, so a let-go behind the turn's budget of events is learnt before its hold could be made; a hold not made within twice its time lapses. It reads from the keys which end of a looping deck's loop the jog moves ("IN and OUT ADJUST") |
| `loop_store`, `loop_call`, `loop_delete` | CALL's way, next or previous | MEMORY, CALL, DELETE |
| `shift` | SHIFT down or up | SHIFT went down or came up, with no cool-down: the jog scrubs only while the deck holds it down, and TEMPO RESET, a hot cue's pad, 4 BEAT and LOOP IN go by it |

| `slide` | where the TEMPO slider stands, in parts a million of its travel from its centre to a stop, faster above 0 (core's `control.tempo.place`) | a reading that stands elsewhere, or a reading as a level. Every one is a new reading to the tempo's rule; the deck makes it a tempo over its range |
| `tempo_range` | | TEMPO RANGE pressed: the deck takes its next range ("The tempo") |
| `tempo_range_kept` | the deck's tempo range as the settings have it, its place in core's `control.tempo.ranges_ppm` | when a drive's settings are applied; one dropped then is sent with the deck's levels once its ring has room, unless TEMPO RANGE was pressed meanwhile: the deck's range is set to it |
| `brake_ms`, `start_ms`, `lift_ms` | the brake's time, the start's, or the lift ramp's, in ms: each the time to change the speed by one | that time moved, one event a time. Until it is sent one the deck's is its row's default in core's settings table (`lift_ms` 100) |
| `slip` | | SLIP pressed: the deck turns its own SLIP over, or with its SHIFT down its instant start, SLIP standing. While SLIP is on and a hand holds the platter, a loop plays, a hot cue's pad is held or REV is held for a rev slip on a playing deck, the deck's motor's place goes on underneath and the deck is back there when they end (core's `docs/spec/deck.md`, "Slip") |
| `reverse`, `reverse_up` | | REV pressed and let go. The press begins a rev slip, which the let-go ends, on a playing deck with SHIFT down, or with SLIP on and the deck's direction forward; any other press with SHIFT up turns the direction over, and its let-go does nothing; REV found up after a gap in the replies is its let-go too (core's `docs/spec/deck.md`, "Reverse" and "Rev slip"). The SHIFT that decides is the level the step sent this deck in its own stream of commands (`shift`), so the press is read against the SHIFT that stood when it was sent; `Deck.shift` is the deck's copy of that level and nothing else writes it. After an overflow the step sends the level again with `released`, which ends a rev slip |
| `search`, `search_up` | the key's way, forward or back | a SEARCH key went down or came up. The deck holds it and times it: let go before 330 ms it is a tap, four beats on a playing deck (two seconds with no grid), 1/150 s on a paused one, which leaves the loop the deck plays where it is, 20 s with SHIFT as the deck holds it at the let-go; held longer it scans, heard 133 ms then skipped 6.57 s forward or 7.03 s back, to the track's ends, until it is let go (core's `docs/spec/deck.md`, "Search") |
| `quantize` | on or off | QUANTIZE pressed, one key for both decks: each is sent the other of what the left deck last reported, so the press leaves both the same. Also when a drive's settings are applied, and with the levels sent after events were dropped ("A full ring"). A deck begins with the settings' default (core's settings table, row `quantize`). While it is on a point set is on the nearest beat and a jump is taken on the beat, where the track's grid has every beat's place (core's `docs/spec/deck.md`, "Quantize") |

**A full ring.** One rule: an event the deck's ring has no room for is dropped and counted,
and so is every event after it until the ring has room for the deck to be told
([controls.md](controls.md), "What crosses between threads"). It is then sent `released`,
by which it lets go every pad it took as held (a let-go may have been dropped), and every
level as it stands: `shift`, the three times, `quantize` as the left deck's
report says QUANTIZE, the slider's place where it has been read, and a drive's kept
tempo range whose `tempo_range_kept` was dropped (`step.levels`). A deck is never sent its
own range back: the range is the deck's, so a TEMPO RANGE press that reached it stands and
one that was dropped did nothing. A
key's press dropped is a press that did nothing, a `slip` among them; a deck that lost a
`quantize` agrees with the left deck again at those levels. A ring
of 64 emptied 16 a turn is full only when the deck's thread has not turned for four turns'
worth of events.

**What a deck's thread is told outside its ring.** One thing: its stream begun, and
faded out (`Shared.told`, `deck_phase.Told`: two bits of one atomic byte, set by the owner
of the machine's state and read by the thread once a turn, at the turn's start). They are
the program's thread's and no event of a deck: core's model has no case for them. They are
not on the ring because a full ring drops events, and a stop must not be dropped. Each
stays told once told. Order against the ring does not matter for either. `start` changes
no deck: an opened thread learns its ring's events every turn whether or not its stream
has begun, so an event sent before or after `start` is applied the same. `fade` set while
events wait on the ring: the thread goes on learning its ring every turn, the turn that
reads the fade and each turn of the fade among them, so those events are applied as at
any time and the fade's blocks, each quieter, are made from the deck as they leave it. A
thread not heard (opened, suspended or trying) ends at the turn that reads the fade,
after that turn's learning and with its last report; a heard one ends when its fade is
written. Events still on a ring when its thread ends are not applied: the deck's sound is
over, and nothing reads the deck after its last report. The trace says when the thread
took either: a line at each change of its phase ([deck-thread.md](deck-thread.md), `p`).

**The jog's link.** The deck's thread opens its jog's node read-only and reads up to
`deck.jog.records_a_turn` (16) records a turn, never waiting. Each reply goes into the deck's
jog tracker as its sample, and the tracker's edges (the touch, the counts moved) with the
keys' (PLAY and CUE, `src/devices/links/jog_reply.zig`'s `Keys`) into `next`.

**The deck's track.** The deck's track is the one its lane holds. The disk thread says what
a lane holds (`lane.Said`, [files.md](files.md)); the deck's thread looks at that value's
generation once a turn, copies it when it has moved, and compares the track it names with the
one the deck has (`threads/deck.zig`, `Track.follow`). One comparison decides, and nothing else
in the program keeps which track a deck has: another reader takes it from the deck's report
(`View.of`).

| The lane holds | The deck has | The thread applies |
|---|---|---|
| a track, `ready` or `gone` | that load | nothing |
| a track, `ready` or `gone` | none, or another load | `load`: the lane's load (`arena.Loaded`) and the track's length in the arena's frames |
| none | a track | `unload` |
| none | none | nothing |

Both are applied before the turn's jog records and ring events, whatever their times: a press
learnt in the turn a track is taken in acts on that track. Both are traced, so a replay makes
them again. A lane is `gone` only after it was `ready`: a load that fails before it can be
played is `refused`, and its lane holds none. A load asked, under way or refused moves no deck: it plays on what
its lane holds.

When a lane says its track `gone` and that it is not whole, the deck is sent what there is of it
(`Event.remains`) in the same turn, after the load if there is one, and again with each word of
the lane while it is so: the same runs again change nothing. It then loops by itself at the end
of what there is (core's `docs/spec/deck.md`, "A track that can no longer be read"). It is not
traced: a trace holds no runs of frames, so a replay of a turn after it may differ.

**The track's marks.** The track's marks are the deck's own, kept beside the deck for
their size (`threads/deck.zig`, `Track.marks`): core's `model.marks.Marks`, the track's
stored points (the cue, eight hot cues, eight loops) and its beat grid, in the arena's
frames. `next` alone changes them (core's `docs/spec/deck.md`, "The track's marks"): the
thread hands them to every event and writes nothing in them itself.

| When | The marks |
|---|---|
| a `load` or an `unload` is taken | emptied by the deck: no point, no grid |
| the loader has published the lane's marks, read from the file's tags ([files.md](files.md), "A track's marks at a load"), and they are of the load the deck holds | the thread sends the deck the file's marks as an event (`Event.marks`), and the deck takes them, leaving each point it has set or cleared since the load as it left it (core's `TrackMarks.fill`): the file's other points, and the grid. Once a load. They may come before the deck has taken the track or long after it (a WAV's and an AIFF's tag lies after its audio): the thread looks at the published value's generation once a turn and copies it only when it has moved |
| an event sets or clears a point, or keeps a loop | changed by the deck as it takes the event: nothing is written back to the file, and a point set on a deck lasts until its track is unloaded |

## A deck's state

`deck.Deck`, at most 264 bytes, held by the deck's thread alone; the jog tracker and the
track's marks are held beside it, not in it. Others read the report.

| Part | Is |
|---|---|
| `tempo` | `ppm`, the deck's one tempo in parts a million; `range`, its range's place in core's `control.tempo.ranges_ppm`; `locked`; `caught`, whether the slider writes it; `slider`, the last place seen |
| `times` | `brake_ms`, `start_ms`, `lift_ms`, each set by its event |
| `shift` | SHIFT held, set by `shift` |
| `holds` | what is held down or stands for a time, one slot each (`Holds`): CUE's preview, the hand, a loop or a pad that has the deck away in slip, LOOP IN and LOOP OUT down, the holds of LOOP IN and 4 BEAT that wait their time, a rev slip, and each SEARCH key down with its time or, scanning, its count of blocks heard since its last skip. The deck's own, set by the keys' events going down and coming up, let go by `released` (core's `docs/spec/deck.md`, "Holds") |
| `quantize`, `slip`, `reverse`, `instant` | QUANTIZE, SLIP, the direction and instant start: QUANTIZE set by `quantize`, the others turned over by `slip`, `reverse` and `slip` with SHIFT down. A load makes the direction forward and keeps instant start |
| `platter` | the platter's state, a union: `free`, `nudge`, `held`, `spin`, `scrub`, each with what it keeps ([controls.md](controls.md), "The states") |
| `track` | `empty`, or `loaded`: the track's load of its lane (`arena.Loaded`), its length, `at` (where the next block starts), `transport` (`stopped` or `playing`), `motor`, `step` (the step the last block ended at), `slid`, `made_as` (the platter's state the last block was made in) |

Only a loaded deck has a position, a length and a transport. The deck works out no position
of its own: `at` is the block's answer, or a scrub's jump, and "at its end" is found by
comparing. The tempo is the deck's, not the track's: a load keeps it and its lock.

| Call | Does |
|---|---|
| `next(deck, marks, tracker, limits, event, wake_ns)` | one event applied, with the track's marks and the platter's thresholds: a command, or a reply's edges (the tracker's and the keys', core's `deck.sent.Pressed`) with its time, a turn's wake, or the file's marks. The marks are the deck's, changed here. Returns the deck after it, the cut it made if any, what it refused, and what the platter's machine did that is counted |
| `stepOf(tempo_ppm)` | the step of a tempo, in whole numbers: the one place a speed is made from a tempo |
| `step(deck, tracker, limits, wake_ns)` | the step of the deck's next block and the deck as it begins (`Stepped`): the platter after what the clock moved, its follow point and correction, a rest or a scrub's place, the motor's ramp, the step asked and the step it slides from. Pure: nothing is read of a track |
| `make(A, arena, out, deck, stepped)` | this program's: the block made into `out` at that step through `block.make`, and the deck after it, which the model's `after` gives from where the block ended, whether a step was held and whether an end was met: where the block left it, a place past the greatest step given up, an end of the track met. `deck` is the deck before the step |

## An event applied

What every input does in every platter state is the gating table of
[controls.md](controls.md). What the deck itself does:

| Event | Does | A cut |
|---|---|---|
| `load` | holds the track from its first frame, stopped, its motor at 0; the tempo and its lock kept; the platter's machine told (`platter.loaded`) | `replaced`, if the deck was playing |
| `unload` | holds nothing; the platter's machine told | `replaced`, if the deck was playing |
| PLAY pressed, a stopped deck | plays from the playhead: the motor goes to the tempo's step over the start's time | `start`, when the start's time is 0 and the platter is Free or Nudge |
| PLAY pressed, a playing deck | stops, the playhead kept: the motor goes to nothing over the brake's time | `stop`, when the brake's time is 0 and the platter is Free or Nudge |
| PLAY pressed, an empty deck | nothing | |
| `tempo_reset` | the tempo's rule, below | |
| `shift`, a vinyl time | the deck's field set, from the next block; SHIFT let go ends a scrub | |
| `slide`, `tempo_range`, `tempo_range_kept` | a new reading, or the range changed: the tempo's rule, below | |
| `slip`, `quantize` | the deck's SLIP (its instant start with SHIFT down) turned over; QUANTIZE set | |
| `reverse`, SHIFT up, where it begins no rev slip (next row) | the direction turned over: the motor goes through rest, down over the brake's time and up over the start's, which is none with instant start on | |
| `reverse` on a playing deck, SHIFT down, or SLIP on and the direction forward | a rev slip begun: the deck is heard the other way from its motor while the motor's place goes on underneath; `reverse_up`, `released` or PLAY ends it and the deck is at that place | `slip`, at its end |
| a reply's touch edge | `platter.touched` | |
| a reply's counts moved | `platter.turned` | `jump`, for each block a scrub moved the playhead |
| CUE pressed, let go | as "Cues and loops" below has it | |

In one reply the touch is applied first, then PLAY, then the turn.

A cut is exact: the block is made at one step, the same at its start and its end, and the
cut is counted by its kind (`deck.Cut`). Nothing fades but the program's stop. A start or a
stop with a time is no cut: the speed comes and goes in a line.

## The tempo

| Event | Unlocked | Locked |
|---|---|---|
| A new slider reading, caught | the tempo is what the slider asks over the deck's range: its share of the range | nothing |
| A new slider reading, not caught | nothing, until what a reading asks is on the tempo or the last reading and this one ask either side of it; then caught, and the tempo is the slider's | nothing |
| `tempo_range`, or `tempo_range_kept` | the range is the next (or the one kept); caught and the slider read, the tempo is at once what the slider asks over it; not caught, the slider catches the tempo if what it asks over the new range is on it or past it, as a reading does; else the tempo stays | the range changes; the tempo stays |
| `tempo_reset`, SHIFT not down | the tempo is 0; caught if the slider stands on 0 over the range, else not caught | unlocked; the tempo stays; caught if the slider stands on it, else not caught |
| `tempo_reset`, SHIFT down | locked | unlocked; the tempo stays; caught if the slider stands on it, else not caught |

A deck starts at a tempo of 0, unlocked and caught, so the slider's first reading is its
tempo. A touch never locks the tempo.

**The range is the deck's.** Its ranges are core's `control.tempo.ranges_ppm`, the options
of the settings row `tempo.range`: 6, 10, 16 and 50 parts a hundred at the slider's stop,
a deck beginning at 10 (the owner's choice). TEMPO RANGE takes the next, the first after
the last, each deck its own. The controls send where the slider stands and hold a range
only as the deck reports it; the jog's display and what a drive keeps read the range from
the deck's report (`view.range`). Core's `docs/spec/deck.md`, "The tempo's range", has the
rule. Master tempo is not built: a deck's speed and pitch move together over every range.

**A change of the tempo is at once** (`setTempo`): a playing motor that is at the old
tempo's step is at the new one from the next block, an exact step; a start or a brake goes on
to the new step at its own rate.

**A tempo as a step** (`stepOf`): `unit + unit × tempo / 1,000,000`, in whole numbers, the
tempo held to `deck.tempo_limit_ppm` (1,000,000) either way first. A tempo of 0 is exactly
the track's own step, at which the block is the track's frames with no filter. At the limit
a deck is stopped, or at twice its speed; the widest range a slider asks over is half of
it, so a slider's deck is between half and one and a half times its speed.

## A block of a deck

Two calls for every deck, the step and the making (`step`, then `make`).

| The deck | Its block |
|---|---|
| empty | silence; nothing is read; the platter's machine still runs |
| stopped, its motor at rest, the platter free | a step of 0: silence, the position held; while a SEARCH key scans it, the tempo's step |
| moving | made at its step ([below](#a-blocks-step)); its position after it is the block's answer |
| run off its track's end | stopped there, its motor and step 0; counted once (`Counts.ended`) |
| run back off its track's start | rests on its first frame, silent until it goes forward or is put elsewhere. A playing deck whose motor goes back is stopped there, by its motor or by a hand that turns it back; under a hand at rest it is stopped once the hand is off. Any other keeps its transport, one in a rev slip among them (core's `docs/spec/deck.md`, "Reverse") |
| its lane unloaded under it | silence, counted (`Counts.starved`, `missing`); its position moves |
| slower than 1/`deck.still_below` (1,024) of the record's speed at both ends | silence, its position still moving |

## A block's step

The block's time on the platter is `T = tracker.readAt(wake)`: the turn's wake less
`deck.jog.look_back_ms` (2), but never before a reply that showed the platter stopped. The
tracker gives the platter's place `p(T)`, in counts with a fraction, and its speed `v(T)`, as
a step. No count is divided by a block's time.

**The motor** goes a block towards what it wants: the tempo's step when the transport is
`playing`, nothing when `stopped`. At most `unit × 128 / (44,100 × time)` a block, `time` the
start's while playing and the brake's while stopped, so a speed of one takes that time; at
once when the time is 0. It goes on under every platter state.

| State | The step at the block's end |
|---|---|
| Free | the motor's |
| Nudge | the motor's, bent by `deck.jog.nudge_ppm_a_turn_a_second` (250,000) parts a million for a platter turning once a second, held to `deck.jog.nudge_most_ppm` (40,000). A still motor is not bent |
| Held | the platter's: `v(T)` and the correction, [below](#the-platter-held) |
| Spin | a block from the last block's step towards the motor's, at most `unit × 128 / (44,100 × lift)`: a speed of one in the lift ramp, so a spin at `v0` takes `abs(v0 − motor) × lift`. At once when the lift is 0. At the motor's step the platter is Free. A spin on a deck whose transport is stopped becomes a hold let go before the block is made |
| Scrub | the motor's; and at the block's start the playhead jumps by the counts moved since the last block, at `deck.jog.scrub_turn_frames` (1,323,000: 30 s) a turn, held to the track |

Any step past `sinc.greatest_step` (8) is held to it, and the block says so (`Made.held`, counted in `Counts.at_greatest`).

### The platter held

The held platter's place in the track is

`place = anchor_frame + (follow − anchor_count) × turn_frames / counts_a_turn`,

12.25 frames a count (`deck.jog.turn_frames`, 79,380; `deck.jog.counts_a_turn`, 6,480), held
to the track. `follow` is the follow point ([controls.md](controls.md), "Still, and the
band"). The anchor is set once, when the hold begins:

| The hold begins | The anchor |
|---|---|
| by the switch | the tracker's count, and where the deck is |
| by motion | the count at the reply where the motion began, and where the deck was then: where it is less what it has played since at its last step |
| at a load | the follow point, and the track's first frame |

The step keeps the deck locked to the place (`Limits.correction`), with `e = place − at`:

| The platter | The step | |
|---|---|---|
| at rest (`tracker.rested(T)`) | 0 | the deck is put on its place at the block's start, whatever the error was; the block does not slide |
| moving, no rest point held | `v(T) + c` | `c` is 0 within one count's frames; past it, `e` less one count towards 0, over `deck.jog.correction_ms` (50) of frames |
| still but not at rest (a slow move under the still speed), no rest point held | `c` | `c` is the whole `e` over `correction_ms` of frames, with no dead band |
| a rest point held, the count moving within the band | `c` alone | the place is the rest point's |

`c` is held either way to the greater of `deck.jog.correction_floor_ppm` (30,000: 3% of the
record's speed) and `deck.jog.correction_share_ppm` (150,000: 15%) of `abs(v(T))`.

When the step is held to the greatest, the anchor's frame is moved so that the deck is on its
place at the block's end: the frames it could not reach are given up and counted
(`Counts.given_up`).

An untouched hold ends only with the platter still for `deck.jog.release_ms` (25) and the
deck within a frame of its place.

### The line across a block

A block slides, its step in a line from the last block's end to its own, when the platter's
state is Nudge, Held or Spin (or the block before was a spin's), or the motor has not reached
what it wants; and for the one block after. Otherwise its step is the same at both ends. Two
blocks never slide: the first block of a hold, which is the platter's speed from its start,
and a block made at rest.

## The deck's thread's turn

What the deck learns each turn, each with a bound that is a count
(`threads/deck.zig`; the whole turn is [deck-thread.md](deck-thread.md)'s): the track its
lane holds, one look and at most one copy ("The deck's track"), and the track's marks; up to
`deck.jog.records_a_turn` (16) records from the jog's node, each reply into the tracker and
its edges into `next`; and up to
`deck.commands_a_turn` (16) events from the ring into `next`. Each of the two comes in its
own order, and the two are learnt by their times: an event carries the time what it says
happened (`engine.command.Sent.ns`: the driver's time of the record its control changed
in, on the monotonic clock a reply's time is on; the sender's clock for what it makes
itself), and the earlier of the next record and the next event is applied first, a record
first when their times are one (`deck_phase.learnt`). So SHIFT pressed and the jog turned
within one turn are applied as they happened. An event that reaches the ring a turn after
a reply of a later time is applied after it: a turn undoes nothing. Then the block is made at the
turn's wake. What `next` applied stands; the deck `make` returns is kept only when the
device took the block.

The jog's node is opened before the thread is in place. When it is not there, or goes, its
open is asked of the thread's ring every `deck.jog.reopen_ms` (1,000), never made in a turn; meanwhile, and when the driver says a transfer
failed (it says nothing of a ready line that does not come), the tracker is told (`lost`): the platter's speed is 0, the touch is off,
and the deck plays on under its motor.

## What a deck says

`report.Report`, 104 bytes, made once a turn by `report.of` and published in
`Shared.report`; every other thread reads it in place. What it says of the deck is
core's `View` (`Deck.view`, core's `docs/spec/deck.md`), 60 bytes: one definition of what
a deck shows, which the screen, the jogs' displays, the controls, the loader and the trace
read. No thread works out a deck's state from other fields: whether a stopped deck stands
on its cue point is `view.on_cue`, the deck's own rule.

| Field | Is |
|---|---|
| `view.of`, `view.frames` | the load the playhead is of, absent when the deck is empty; the track's length |
| `view.at` | where the next block starts |
| `view.transport`, `view.on_cue` | `stopped` or `playing`; stopped exactly on the cue point, the frame and no part of one |
| `view.cue` | the cue point, a whole frame of the load, 0 when the deck is empty: read by the disk thread, which keeps a streamed track's pages from it ([files.md](files.md), "A track longer than its lane's share") |
| `view.loop` | the deck's loop (core's `LoopView`): its state, `none`, `started`, `set` or `looping`, and its `in` and `out`, whole frames of the load (a start alone has `in` only) |
| `view.slip` | while slip holds the deck away, the whole frame its motor has gone on to underneath, where the deck returns to; null while nothing holds it away: shown by the jog's display as the slip time, and read by the lights for SLIP's ([links.md](links.md), "The lights module") |
| `view.tempo`, `view.locked`, `view.caught` | the deck's tempo, its lock, and whether the slider has caught it; the lock and the catch are read by the trace's state line |
| `view.range` | the tempo's range, its place in core's `control.tempo.ranges_ppm`: read by the jog's display (status byte 16) and by the controls for what a drive keeps |
| `view.reverse`, `view.rev_slip` | the deck's direction is reverse; a rev slip is held: read by the lights for REV's |
| `view.slip_on`, `view.instant`, `view.quantize`, `view.shift`, `view.pads` | the deck's levels: SLIP, instant start, QUANTIZE, SHIFT and what its pads do. The lights read SLIP, instant start and the pads, the screen's band and the jog's frame read SLIP, QUANTIZE and the pads here, and the trace's state line SHIFT; the controls read the left deck's QUANTIZE to keep it on a drive ([controls.md](controls.md), "The pads and the rest of the cue and loop keys") |
| `clock` | `audio.clock.Clock`: the device's stream, and its last period's end in frames and in time |
| `written` | frames written to the device in this stream, the last block included |
| `step` | the signed step the last block ended at, 0 after a turn that made none |
| `phase` | what the thread is at with its device: `running`, `suspended`, `trying`, `fading`, `done`, `failed` |

`report.Counts`, published in `Shared.counts` when one has moved and said in the log by the
main thread at its beat (`app/lifecycle.zig`):

| Counts | Of |
|---|---|
| `starts`, `stops`, `replaced`, `jumps`, `ended` | cuts by kind, and tracks run off an end |
| `moved`, `at_greatest`, `starved`, `missing` | blocks that put the position on a whole frame, blocks whose step was held to the greatest, blocks and frames not resident |
| `seams` | blocks that read the track on both sides of a loop's seam |
| `clipped`, `underruns`, `suspensions`, `no_room` | the device |
| `over_budget`, `turn_us_most`, `turns`, `turn_us_total` | the turn's cost |
| `jog_replies`, `jog_gaps`, `jog_lost`, `jog_opens`, `jog_replies_lost`, `jog_malformed`, `jog_unknown`, `jog_past_newest` | the jog's link and the look-back |
| `holds_by_motion`, `holds_unconfirmed`, `letgos_taken_back`, `given_up` | the platter's state machine |
| `episodes_dropped`, `trace_dropped` | diagnostics that found their ring full |

Two diagnostics leave the deck's thread by rings the main thread drains at its beat. An
`Episode` is a hold or a spin, said when it ends: how long, how it began, its peak speed and
step, and the limits it met (`Shared.episodes`, 16). The `Trace` is every input the deck took
(its jog's replies, the link lost, its commands), the deck when one changed it,
and every block (`Shared.trace`, 2,048); `app/trace.zig` keeps each deck's last 8,192 lines and writes
them under `/run` when the file `/run/deck-trace.ask` is there.

### Where a deck is heard

`at` is where the next block starts, and `written` frames of the stream have been handed to
the device, which had taken `clock.edge_frames` of them at `clock.edge_ns` and takes one
every 1/44,100 s. At a time t the frame leaving the device is
`written − (clock.edge_frames + frames from clock.edge_ns to t)` output frames behind `at`,
at `step` a frame. The count is signed: for a t ahead of what is queued it is negative and
the place is past `at`. On a deck that plays a loop the place goes round it as the audio
does, on both sides of `at` and both ways. What is queued of a deck still on its way to its
loop came there straight.

Exact while the step, the transport and the loop hold. After a jump, or a loop begun, left
or changed in length, a place among the blocks queued from before is reckoned on the way the
deck goes now, until they have been played: 5.8 ms at the most. So for that long a loop
begun where the deck is can show its end.

## Cues and loops

A deck's cue point and its loop, in the model's state; what a block makes of them is
[engine.md](engine.md#cues-and-loops). Hot cues, loops of beats, QUANTIZE, the stored loops
the jump of beats and slip are the model's too, and what a deck does with each is written
once, in core's `docs/spec/deck.md`, with the tests beside the model.
Here they are the commands above, the track's marks, a cut counted as
`Counts.hot_cues` or, for a deck put back where its motor had gone on to, `Counts.slips`,
and a jump that waited for its beat counted at the block that took it (`Rendered.taken`).

| Part | Is |
|---|---|
| `Playing.cue` | the cue point, a whole frame: the track's first frame at a load (stored cues are not read yet) |
| `Playing.preview` | `none`; `held`, CUE is down and the deck sounds from its cue point; `play_on`, and PLAY was pressed meanwhile |
| `Playing.loop` | `Loop`, a union: `none`; `started` (a start set); `set` (a loop not played round); `looping` (played round). A loop's ends are whole frames, `in < out <= frames` |
| `Playing.adjusting` | while an end is moved by the jog: which (`in`, `out`) and the jog's counts past that whole frame, within half a frame (`rest`, 2^-32 of a frame) |

"Where the deck is" for a press is the whole frame nearest where its next block starts, held
within the track (`here`).

| Event | The deck | Does | A cut |
|---|---|---|---|
| CUE pressed | playing, any platter but a scrub | back to the cue point and stopped at once: no motor, no step, nothing slides; a hold goes on anchored at the cue where the platter is (`platter.cued`); a spin ends, Free and coasting: the platter turning on is ignored until it has been still | `cue` |
| CUE pressed | stopped on its cue point, the platter free (not coasting) or nudged | sounds from the cue point at the tempo's step at once, `preview` held | `cue` |
| CUE pressed | stopped anywhere else, or held, or coasting | the cue point moves to where the deck is, and the deck to it; a hold is anchored at it where the platter is, so a resting hand keeps the record on the mark and a coast goes on from it | |
| CUE pressed | a scrub, or empty | nothing | |
| PLAY pressed | sounding from the cue, CUE held | `preview` is `play_on`: it plays on when CUE is let go | |
| CUE let go | `preview` held | back to the cue point and stopped at once, as above | `cue` |
| CUE let go | `preview` play_on | plays on | |
| `loop_in` | loaded, not looping | the loop's start where the deck is (a loop set is let go) | |
| `loop_in` | looping | the loop kept: its start is the jog's to move while IN is held | |
| `loop_in`, SHIFT held | looping | back to the loop's start, looping on | `reloop` |
| `loop_out` | a start set, the deck past it | the loop's end where the deck is, and the deck loops: it goes on from the start | |
| `loop_out` | looping | the loop kept, not refused: its end is the jog's to move while OUT is held | |
| `loop_out` | no start, or at or before it; empty | refused | |
| `reloop` | looping | leaves the loop and plays on; the loop is `set` | |
| `reloop` | a loop `set` | to its start, looping | `reloop` |
| `reloop` | nothing set; empty | refused | |
| LOOP IN or LOOP OUT down (`Holds.adjust`) | looping | that end moved by the jog (below); the platter has nothing of the jog, and the tracker keeps the touch | `reloop` when an end moved back past the deck sends it to the start |
| both keys up, or the deck no longer loops | an end being moved | the jog the platter's again, as a scrub's end gives it (`platter.resumed`): held where the deck is if touched, else Free and coasting | |
| `load`, `unload` | | the cue point the track's first frame, no loop, no preview | |

A CUE let go is also the link not answering while CUE was down (`Tracker.lost`). A refused
press changes nothing and is counted (`Counts.refused`); cues and reloops are counted as cuts
(`Counts.cues`, `reloops`). `make` passes `block.make` the loop while looping.

### CUE under the platter, and IN and OUT ADJUST

Both behaviors require physical validation.

**CUE in the platter's other states**. The rule is one: on a stopped deck CUE marks where the record stands;
on a playing deck it returns to the cue point and stops, whatever the platter is doing.

| The platter | The deck | CUE pressed | CUE let go |
|---|---|---|---|
| Held, touched | stopped | the cue point moves to where the deck stands: the hand finds the beat, CUE marks it | nothing |
| Held, touched | playing | the deck goes to the cue point and stops; the hold goes on, anchored at the cue point where the platter is, so the hand moves the record from the cue | nothing |
| Held, let go and coasting | stopped | the cue point moves to the frame heard at the press; the coast is followed on | nothing |
| Spin | playing | the deck goes to the cue point and stops; the spin ends, Free and coasting, so the platter turning on moves nothing | nothing |
| Held, touched, while sounding from the cue | | the hand takes the record where it is | the deck goes back to the cue point and stops, as the table of "Cues and loops" says |
| Scrub | | none: a scrub lasts only while SHIFT is held, so this is SHIFT and CUE, a control the controls line names | |

**IN ADJUST and OUT ADJUST**: with IN or OUT held on a looping deck, that end of the loop
moves at the platter's own rate, as a hold moves the track: a turn is `turn_frames` (1.8 s at
33⅓), one count 12.25 frames (`platter.count_frames`), the end the nearest whole frame. IN
held wins over OUT held. A loop under adjustment goes on looping, so its new length is heard
at once; an end moved back past where the deck is sends the deck to the loop's start, a cut
(`reloop`). Pressing IN or OUT on a looping deck keeps the loop, as on the stock unit: a new
loop is begun from out of it (RELOOP/EXIT, then IN). The end stays within the track, and
the start at least one frame before the end, a turn past that limit not owed: the engine walks a loop of any length from one frame
([engine.md](engine.md#cues-and-loops)). A longer least loop, if one is wanted by
ear, is a number in `config.deck` beside this rate.


## How it is checked

Pure tests beside the code, in the `deck` binary (`zig build test`); the tracks are made in
the tests, in an arena of 256-frame pages, and every reply is made in the test. The model's
cases are core's, beside the model and run in core's own builds, the deck's 32-bit one
among them: there a block is walked and nothing is read. The cases here are of what is
heard, the block the arena gives at the model's step.

| Tests | Check |
|---|---|
| core's `src/deck/model.zig`, `src/deck/sent.zig` | the tempo and the commands: a tempo as a step, a load and an unload, PLAY as an edge of the jog's reply, the slider, the lock and TEMPO RESET, a tempo changed while playing and during a start. A block's step: an empty and a stopped deck, a track's end, the brake and the start in a line. The platter: a steady drag moves the step less than 0.5% a block, ten held turns through the wrap end within a count, a resting hand, let-gos on a playing and a stopped deck, a platter stopped dead, a hold by motion, the correction's bounds, a flick past 8, a nudge, a scrub, a load in a spin. CUE, the loop and IN and OUT ADJUST. The names and the order of what is sent |
| `src/deck/engine/deck.zig` | what is heard at the model's step: an empty and a stopped deck silent by the same call, a tempo of 0 gives the track's frames, a block is the one the step asks (its deck, its two steps and its loop) and says all the step and the block found, a lane unloaded under a deck is silence and counted, a hand resting on the record is silent at this deck's band. What a brake and CUE sound like is core's `src/deck/heard.zig`; a hand that stops dead and PLAY under a held record are its `src/deck/model.zig` |
| `src/deck/engine/report.zig` | an empty and a playing deck's; a deck slip holds away; a deck that missed frames; the counts; an episode |
| `src/deck/app/trace.zig` | a line of the trace as text, a pad's and a jump of beats' among them |
| `tests/machine/far/controls_test.zig`, `far-machine` | a pad, a pad mode key and TEMPO RANGE pressed at the links' far end, what the deck is sent ([controls.md](controls.md)) |
| `tests/machine/deck/thread_test.zig`, `deck-machine` | a deck's thread on the card: silence, a track played at its pitch, the tempo, a pause, a suspended link, a track whose drive is gone looped at the end of what there is, both decks |
| `tests/machine/far/jog_test.zig`, `far-jog-machine` | a deck's thread reading its jog at the far end ([controls.md](controls.md), "How it is checked") |

## Open

Unbuilt, or a stand-in:

- The brake's and the start's beat fractions: not built. A track's tempo is its file's grid's, in the lane's marks, which the deck's model holds; nothing makes a time of it.
- The platter's speed is the constant `deck.jog.turn_frames` (33⅓ turns a minute), not a setting.
- Stems: one stereo file a deck. Stems are the second alpha's; `deck.stems` (1) still sizes the arena's lanes and the lane numbering.
- Nothing shows the tempo's lock or whether the slider has caught the tempo: the deck keeps both (`Tempo.locked`, `caught`), and the report carries neither until a reader asks.
- Of the track's marks the deck publishes its hot cues, its stored loops and the beats of the loop it plays ([deck-thread.md](deck-thread.md#the-points)): the screen draws them, with the file's grid from the lane's marks, and the loader keeps a streamed track's pages round each ([files.md](files.md), "The points"). The jog's display is written the track's tempo and the hot cues, not the stored loops ([jog-display.md](jog-display.md), "The hot cues (`3f`)" and Open).
- Slip: a pause in slip is not built, and what is felt of slip is first choices for physical verification (core's `docs/spec/deck.md`, Open, "Slip, what is not built"). What of it a trace's `s` line does not say is in [deck-thread.md](deck-thread.md).
- No machine test presses a pad at the links' far end on a deck whose track has marks: the drive area's case sends the deck's thread the pads' events as the controls would, and the far area presses the keys with no deck's thread.

Never measured on the unit:

- The held platter, the spin and the nudge have not been tried on the unit since they were built; the jog's data and its numbers are listed in [controls.md](controls.md), "Open".
- First guesses: `deck.still_below` (1,024); under `deck.jog`, `nudge_ppm_a_turn_a_second`, `nudge_most_ppm`, `scrub_turn_frames`, `correction_ms`, `correction_floor_ppm`, `correction_share_ppm`.

The model is core's (`deck`, `jog`), and runs, is developed and is replayed wherever core
builds. Here are its numbers (`config.deck`), the block's making (`engine/deck.zig` `make`,
`engine/block.zig`, over this arena), the ring of events (`engine/command.zig`), the counters
and the trace's text (`engine/report.zig`), the jog's reply as this controller sends it
(`src/devices/links/jog_reply.zig`), and the thread (`threads/deck.zig`; its defects are in
[deck-thread.md](deck-thread.md), "Open").

Defects:

- None known in `engine/deck.zig`, `command.zig` or `report.zig`; what the model must still fit is in core's `docs/spec/deck.md`. The platter's state machine's, the tracker's and the controls' are in [controls.md](controls.md), "Open".

Doubts, none tried at the unit, each a case for a test or physical listening:

- A loop's start moved forwards past the deck by IN ADJUST leaves the deck before its loop:
  it plays on into the loop and loops at its end, with no cut, and a hand holding the record
  still there holds it before the loop (core's model's test). Only an end moved back past
  the deck sends it to the start. A hand turning the deck there is not tested, and whether a
  start moved past the deck should take the deck with it is for physical listening (core's
  `docs/spec/deck.md`, Open).
- IN or OUT pressed on a looping deck keeps the loop, and OUT held enters OUT ADJUST at
  once: intended, pending a listening check.
- A load during IN or OUT ADJUST, and the jog's link lost while IN or OUT is held (the end
  stays held, and what the platter turned meanwhile is not the end's), are core's model's
  tests.
- CUE is pressed at the jog's far end under a deck's thread (`far-jog-machine`): sounding
  from the cue point while held, and back on it when the jog's link is lost with CUE down,
  which is its let-go. CUE's other rules are core's model's tests. The loop keys and the pads are
  pressed at the erp controller's far end with no deck's thread, and sent to a deck's
  thread as the controls would in the drive area: no machine test has both ends at once.
