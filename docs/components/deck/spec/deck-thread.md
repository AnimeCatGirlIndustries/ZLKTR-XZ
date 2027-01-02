# deck: a deck's thread

The one thread that makes a deck's sound: `deck-1` and `deck-2`. It holds the deck's
state, its jog's tracker, its phase and its device, and no other thread touches them. It
decides nothing: it calls [a deck's state](deck.md), [its block](engine.md),
[its device](audio.md) and the phase below, all tested without it. It allocates nothing,
takes no lock and has one wait.

| File | Holds |
|---|---|
| `src/deck/threads/deck.zig` | `Shared`, `Of(A)`: the thread's start and its turn; `Jog`: its jog's node read |
| `src/deck/threads/deck_phase.zig` | the phase: `State`, `waits`, `turn`, `after`. Pure |
| `src/deck/engine/report.zig` | `Report`, `Counts`, `Episode`, `Watch`, `Trace`: what a deck says and counts. Pure |
| `src/deck/app/lifecycle.zig` | the program's start, beat and stop; the log lines of the counts and episodes |
| `src/deck/app/trace.zig` | the decks' traces kept and written by the main thread |
| `src/measure/turn.zig` | the turn's cost read on the unit |

## Interfaces

| | Is |
|---|---|
| `deck.Of(A)` | a deck's thread over an arena of type `A`: `init(which, shared, arena, lane_said, file_marks)`, the last two what the disk thread says of the deck's lane (`Disk.Shared.lane`, `.marks`), `start()`, `stop()` (asks, and waits for it) |
| `deck.name(which)` | `deck-1`, `deck-2`: the thread's name in the kernel |
| Its place | the audio core (`board.cores.audio`, 3), SCHED_FIFO `board.fifo.deck_thread` (80), a stack of `config.audio.stack_bytes` (256 KiB) with every page written before the thread takes its class (`src/os/Thread.zig`) |
| Its start | the device opened and prepared, the ring made, the jog's node tried, then it says it is in place. A device or a ring it cannot have is logged and ends it as failed |
| `deck.Shared` | what every other thread reaches of a deck, placed once and never moved: the six below |
| `Shared.commands` | a ring of `config.deck.command_ring` (64) `engine.Command`s ([deck.md](deck.md), "What a deck is sent, and what it reads"), pushed by the controls thread: all the controls send a deck, its levels among them (SHIFT, the loop's end the jog moves, the brake, start and lift times, the slider, QUANTIZE, SLIP) |
| `Shared.report` | `engine.Report`, 104 bytes, published every turn; read by the controls, draw, disk and main threads. Its fields: [deck.md](deck.md#what-a-deck-says) |
| `Shared.points` | `engine.report.Points`: the load, each hot cue's frame, each stored loop's two ends and the beats of the loop that plays, published when it changes; read by the draw thread, by the controls thread for the hot cues a jog's display is written ([jog-display.md](jog-display.md)), and by the disk thread for the pages a streamed lane keeps round each ([The points](#the-points); [files.md](files.md), "A track longer than its lane's share") |
| `Shared.counts` | `engine.report.Counts`, published; read by the main thread |
| `Shared.episodes`, `Shared.trace` | rings of 16 `Episode`s and 2,048 `Trace` lines, popped by the main thread |

## The points

What a deck holds of its track's marks changes rarely and is wanted whole by whoever draws
it, so it is not in the report: `engine.report.Points` is published in `Shared.points` only
when it differs from what was last published (`threads/deck.zig`, `Track.say`).

| Field | Is |
|---|---|
| `of` | the load the points are of; absent on an empty deck. A reader shows them only over the report of the same load |
| `hot` | each of the eight hot cues' frames, the file's and those set on the deck; null where none is |
| `loops` | each of the eight stored loops' two ends, the file's and those kept on the deck (MEMORY); null where none is |
| `loop_beats` | while the deck loops a loop two to a power beats long by its track's grid, that power (`Grid.expOf`); null for any other loop, with no grid, and while it does not loop |

A loop's beats are looked for once a loop, not once a turn: the thread keeps the loop it
last looked for and what was found (`Points.Beats`), and begins that again when the track's
marks are another's (a load, an unload, the file's marks taken). The report's loop and the
points are two publications: for a turn or a frame one may be ahead of the other, so a
reader says a loop's beats only while the report too says the deck loops.

Checked by `engine/report.zig`'s test of `Points.standing`, by the drive area's case that
loads a file with marks under a deck's thread (`tests/machine/drive/play_test.zig`; it ends
with a slip loop's pad and, with SLIP on, a held hot cue's, each heard back where the deck's
motor had gone on to), and on
the panel by the display area's (`tests/machine/display/thread_test.zig`).

## A turn

| | Step | Bound | Calls the kernel |
|---|---|---|---|
| 1 | The one wait, in the thread's ring: the device ready for a block; or, with the stream suspended, `config.audio.retry_ms` (20). Beside it, while the jog's node is not open and its next try is due, the node's open (the ring's OPENAT): the kernel opens it, never the turn. Only the wait's own completion begins the turn: the open's alone gives the jog its node and the wait goes on, and a wait that a signal ends after its request was taken returns no completion and is waited again, no request queued twice | [the phase](#the-phase) | one |
| 2 | The clock; whether a stop is asked; the turn the phase names (`deck_phase.turn`) | | one clock read |
| 3 | What the deck learns. First its track: one look at the generation of the lane's published value, one copy (at most 384 bytes) when it has moved, a `load` or an `unload` applied when the lane holds another track than the deck, and then, of a track that can no longer be read, what there is of it (`Event.remains`) ([deck.md](deck.md), "The deck's track"). Then the track's marks as the file had them: one look at the generation of the loader's published value, one copy (about 3 KiB) when it has moved, and, when they are of the load the deck holds, sent to the deck once as an event, which takes them once and keeps what it has set or cleared ([deck.md](deck.md), "The track's marks"). Then each event applied by `engine.deck.next`, which changes the deck's marks itself, its cut and what its platter did counted: its jog's records and the events popped from the ring, each in its own order and the two by their times, the earlier first, a record first at one time (`deck_phase.learnt`; [deck.md](deck.md), "The deck's thread's turn"). Then, on a deck with a key's hold waiting its time (`Deck.holds.waiting`) and its ring emptied by this turn (`deck_phase.holdTold`: an event left behind the budget may be the key's let-go), one `wake` event with the turn's wake: the deck makes the hold that has come due itself ([deck.md](deck.md), "What a deck is sent, and what it reads"). Then the platter's episode, when what was learnt ended one | `config.deck.jog.records_a_turn` (16) records, `config.deck.commands_a_turn` (16) commands; the rest wait a block | one read a record and one that finds none: once the node has said it has no more it is not read again that turn, however many events follow, so a turn with no reply waiting makes one read, and at most `records_a_turn` in any turn. A record that arrives within a turn is the next turn's |
| 4 | By the phase: the deck's block made (`engine.deck.step`, then `engine.deck.make`, the platter read `config.deck.jog.look_back_ms` (2) before the turn's wake, or at a reply that showed it stopped) and made the device's words at the phase's level (`words.make`), clips counted; or a block of silence; or nothing | the block's own | |
| 5 | The write, or the prepare. After an underrun: one prepare, and the same block written once more | one write, or two and a prepare | one to three |
| 6 | The device's status: its stream and last period's end; the phase after what the device said (`deck_phase.after`) | | one |
| 7 | The report published; then the track's points made (`Points.standing`: sixteen lookups, and the grid searched only when the loop that plays is another) and published when they differ from the last published | one copy of 96 bytes; one of the points, at a change | |
| 8 | The clock: the turn's time added to the counts, counted when over `config.audio.turn_budget_us` (1,000), the longest kept; the counts published when they differ from the last published | | one clock read |

| Rule | |
|---|---|
| The deck moves only by a block the device took | then the deck is the block's, the block is counted and traced, and its step goes into the report |
| A block refused (no room, a stream suspended) | is made again next turn from the same place; what step 3 learnt stays applied, and the report's step is 0 |
| An empty deck, a stopped one | make their block of silence by the same turn |
| A jog's reply | traced with the turn's wake, its sample fed to the tracker (core's `jog.tracker`) and its keys to `src/devices/links/jog_reply.zig`'s `Keys`, counted, a gap in its number counted; both's edges go to `engine.deck.next`. A frame of another length is passed over |
| The jog's link not answering (the driver's word that a transfer failed), or its node gone | counted in `jog_lost` and traced; the tracker's speed 0 and its touch let go, and CUE let go when it was down, applied to the deck, which plays on under its motor |
| The jog's node | the deck's own (`jog_l`, `jog_r`), opened read-only and never waiting, the thread its one reader. Opened at once before the thread is in place; gone, or not there then, its open is asked of the thread's ring every `config.deck.jog.reopen_ms` (1,000), beside the turn's wait, and taken when it completes, each open counted |

## The phase

One union, `deck_phase.State`, whose tag is the report's `phase`. `waits(state)` names
the wait, `turn(state, stop asked)` what a turn does, `after(state, what the device said,
an edge seen)` the next state.

| Phase | Waits on | The turn | Leaves by |
|---|---|---|---|
| `opened` | a timer in the ring, `config.deck.opened_wait_ms` (5): a jog unheld sends 1,550 to 1,700 replies a second (two readings on the unit), under `jog.records_a_turn` in that time | nothing written nor prepared: the stream not begun. Its jog read and its ring taken, its report published, as in `running`. The thread's first phase | told to start (`Shared.told`, by the owner of the machine's state, [machine.md](machine.md), or by whatever runs a deck with no owner): `running`. A stop asked, or told to fade: `done`, unheard |
| `running` | the device, polled in the ring: a period (2.9 ms), or, the link's clock gone, the driver's 8 to 12 periods (23 to 35 ms) | the deck's block, at a level of 1 | the stream suspended: `suspended`. A stop asked: `fading`. An underrun that could not be prepared over, or any other error: `failed` |
| `suspended` | a timer in the ring, `retry_ms` | the device prepared; nothing written, the deck held | prepared: `trying`. Still suspended: `suspended`. A stop asked: `done` |
| `trying` | the device | silence written, the deck held | a period of the new stream has ended: `running`. Suspended again: `suspended`. A stop asked: `done` |
| `fading` | the device | `config.audio.fade_blocks` (35) blocks of the deck at a level falling in a line from 1 to 0, then `config.audio.periods` (2) blocks of silence, which is what the card plays once it is written no more ([audio.md](audio.md#what-lies-beside-a-streams-edge)) | the last written: `done`. Suspended: `done` |
| `done`, `failed` | nothing | the last report published; the thread returns as asked, or as failed | |

A block the device had no room for leaves the phase as it was. A suspended stream is a
link whose clock is away or, on the emulator, a machine that stood still: the thread does
not tell them apart, and while a clock stays away the stream is prepared and suspended
again and again, the deck's place held. A stop is taken within 35 ms in any phase, if
the driver wakes the thread or suspends the stream.

## What it says

`engine.report.Counts`: each from the thread's start, wrapping. At its beat the main
thread says one line a deck, `deck-N: cuts: ...`, when a count marked "brings the line"
has changed since the line was last said (`Counts.movedSince`).

| Count | Counted | In the log line |
|---|---|---|
| `starts`, `stops`, `replaced`, `jumps` | a cut, by its kind: a start or a stop with no time to come or go in, a track taken from under a playing deck, a scrub's jump or a jump of beats | said; brings the line |
| `cues`, `reloops`, `hot_cues`, `slips`, `refused` | a cut, by its kind: CUE's, a loop's start gone back to, a hot cue's point gone to, at once or at the block that took a jump that waited for its beat (`Rendered.taken`), a deck put back where its motor had gone on to when slip ended; a cue or loop key the deck's state refused | said; brings the line |
| `ended`, `moved` | a block an end of the track stopped playing, or that ran onto its last: a hand pushing the record on against it after is held there and not counted again; a block that put the position on a whole frame | said; brings the line |
| `seams` | a block that read the track on both sides of a loop's seam (`Made.seam`) | said; brings the line |
| `at_greatest` | a block whose step was held to the greatest | said; brings the line |
| `starved`, `missing` | blocks with frames not resident; those frames | said; brings the line |
| `clipped` | samples held to full scale in `words.make`, counted when the device takes the block, so a block refused and made again counts once | said; brings the line |
| `underruns`, `suspensions`, `no_room` | what the device said to a write; a block taken late is an underrun too ([audio.md](audio.md), "What the device says") | said; brings the line |
| `over_budget`, `turn_us_most` | turns over the budget; the longest turn | said; brings the line |
| `turns`, `turn_us_total` | every turn, and its time | said as their mean |
| `jog_replies`, `jog_gaps`, `jog_opens` | replies read, gaps in their numbers, opens of the node | not said; the screen's INFO shows replies a second, gaps and opens |
| `jog_lost` | a transfer of the jog's link failed, or its node went | said; brings the line |
| `jog_replies_lost`, `jog_malformed`, `jog_unknown` | the jog's reader's totals: replies the driver dropped unread, reads that were no record, records of a kind not known | said on a line of their own, `deck-N: jog's link: replies lost ...`, when one moves |
| `jog_past_newest` | blocks whose time on the platter fell past the newest reply while it moved | said; does not bring the line: a slowly turning platter makes them, and a held or spinning platter's episode says its own |
| `holds_by_motion`, `holds_unconfirmed`, `letgos_taken_back`, `given_up` | what the platter's state machine noted; frames of a held platter's place given up | said; brings the line |
| `episodes_dropped`, `trace_dropped` | an episode, or a trace line, that found its ring full | said; brings the line |

| | |
|---|---|
| The counts file | at each beat the main thread replaces `/run/deck.counts` whole (`app/counts.zig`): a line for the screen, the frames that showed a row not read among its counts, and one a deck, with its phase, the frames written to its device and its counts of trouble. The device holds 256 frames at the most, so those frames going up by more is the device playing. One that cannot be written is taken away, and the program takes it away as it starts and when it is told to stop; `tools/health` judges the sound by it on every kernel, as a release has no `/proc/asound` |
| An episode | `report.Watch`, held by the thread, is shown the platter's state after step 3 and after each block the device took. When the platter leaves Held or Spin the `Episode` gathered is pushed to `Shared.episodes`; the main thread logs one line each at its beat, `deck-N: platter held 420 ms, begun by the switch to spin: ...` |
| `Episode` | `left`, `to`: the state it was and went to. `by`: how a hold began, `touch` or `motion`. `ms`. `peak_speed`, `peak_step`, `left_at`: the platter's greatest speed, the greatest step heard and the platter's speed when it left, in thousandths of the record's speed. `at_greatest`, `past_newest`, `stilled`: blocks held at the greatest step, past the newest reply, silenced by the still threshold. `given_up`: frames |
| The trace | every input the deck took, in the order its thread took it, and every block the device took, so that a replay given the inputs remakes the blocks (`tools/jog-replay/`). The track's marks and what there is of a track that can no longer be read are not in it, and nothing marks where the second was taken: where a track's drive was pulled, its desktop went or its file could not be read before all of it was there, a replay differs from the blocks once the deck comes to the end of what there was, or is put inside it. The thread pushes a line to `Shared.trace` for each jog reply read, the link lost, each command, the deck after step 3 and after a block when it is not as the trace last said, and each block. At its beat the main thread drains each ring into that deck's history, the last 8,192 lines, and the last deck line it gave up (`app/trace.zig`) |
| The trace asked for | when `/run/deck-trace.ask` is there at a beat, each history is written to `/run/deck-1.trace` and `/run/deck-2.trace`, the deck line it gave up first, the lines written are logged, and the ask is removed: its going says the traces are written |
| `r NS COUNT PERIOD DOWN TOUCH PLAY CUE WAKE` | a reply: its time; its count; its period in ticks of 1.92 us, 0 for none; four bits; the wake of the turn that took it |
| `l WAKE` | the jog's link not answering, or its node gone |
| `p WAKE PHASE` | the thread's phase by name, at its first turn and at each change: `opened`, `running`, `suspended`, `trying`, `fading`, `done`, `failed`. What the thread is told of its stream is not on the deck's ring, so this line is where a trace says when it began its stream and its fade. A replay passes over it |
| `h WAKE FOUR IN` | a turn whose wake ended a hold's wait: 4 BEAT's (FOUR 1), LOOP IN's (IN 1), whether the hold was made, refused or let lapse. A replay follows the trace's blocks from it, as after an event that reads the grid |
| `c WAKE KIND FRAMES FLAG VALUE` | a command by name; a load's track length in frames, else 0; the command's flag, else 0: SHIFT down, QUANTIZE as kept, CALL to the loop before, a SEARCH key's way back; the command's number, else 0: a pad's from 0, a pad mode's (0 hot cues, 1 loops of beats, 2 slip loops, 3 jumps of beats), the slider's place in parts a million of its travel (`slide`), a kept tempo range in parts a million at the slider's stop (0 for a place no deck has; a replay refuses one its decks do not have), a vinyl time's ms. |
| `s WAKE PLAYING TEMPO LOCKED CAUGHT FRAMES CUE LOOP IN OUT SHIFT BRAKE START LIFT ADJUST SLIP QUANTIZE RANGE SLIDER` | the deck: playing; its tempo in ppm, locked, caught; its track's length, 0 for none; its cue point; its loop by name, and its start and end (a started loop's start, 0 for none); SHIFT; the three times in ms; the loop's end the jog moves by name, from the keys the deck holds; SLIP; QUANTIZE; the tempo's range in parts a million at the slider's stop, and where the slider last stood in parts a million of its travel, `null` until it is read. Reverse, instant start and a deck that slip holds away are not said: a replay begun in one of them takes the deck as without it, and differs |
| `b WAKE STATE PAST PLACE SPEED AT STEP CORRECTION` | a block: the turn's wake; the platter's state by name; whether its time fell past the newest reply; the tracker's place in counts in 2^-16; its speed; where the deck was after the block in 2^-32 of a frame; the step the block ended at; a held platter's correction. Speeds and steps in 2^-32 of the record's speed |

## In the program

`lifecycle.run`, on the main thread.

| | |
|---|---|
| Before any thread | the memory the process has is locked: its code, its data and what the threads share, each deck's `Shared` among them. The arena is mapped after the lock and is not locked: a deck reads only pages the disk thread has filled |
| The start's order | the disk thread, told where each deck publishes its report; the network thread; both decks' threads, started and then each waited for up to 5 s to be in place; the controls thread, handed each deck's ring, report and points; the draw thread |
| A deck's thread not started, not in place, or ended by itself | the program ends with status 4 (`Exit.audio`) |
| The beat, every `config.heartbeat.period_ms` (1,000) | each deck's counts and episodes said, INFO's status gathered, the traces drained and written when asked. The beat is given to the supervisor only if each deck's report has been published since the last beat, or it is the first; else a warning is logged. The supervisor ends the program when the beat is 10 s old (`src/supervisor/plan.zig`, `heartbeat_limit_s`), and starts it again |
| The stop's order | the machine's owner first, on the controls thread: it fades both decks together and waits for them ([machine.md](machine.md), "The stop"); then each deck's thread asked to end and waited for; then the draw, network and disk threads |

## What a turn costs on the unit

Read by `measure BLOCKS` (`src/measure/turn.zig`): both decks' threads on the card at two
periods of 128 frames, the deck program stopped, a 1 kHz tone, 20,000 turns a reading. With
no controls thread, the program writes each jog its display's first frame itself before it
asks for PLAY: a jog takes its platter's inputs only while it is written frames
([controls.md](controls.md), "The jog's reply").
The turn measured took commands and made its block; it did not yet read the jog's node,
run the platter's state machine, or push a trace.

| The deck at | Mean turn, deck 1 / deck 2 | Longest turn | Over 1,000 us | Underruns, suspensions |
|---|---|---|---|---|
| its own speed (the track's frames copied) | 89 / 90 us | 160 / 164 us | 0 | 0 |
| +8% (the sinc engine between frames) | 219 / 222 us | 300 / 368 us | 0 | 0 |
| -8% | 210 / 211 us | 297 / 264 us | 0 | 0 |
| twice its speed (the tempo's limit) | 319 / 320 us | 396 / 451 us | 0 | 0 |

The program's fourth reading is at +50%, the widest range's stop and the fastest a
slider asks; it has not been read on the unit, and no reading says how its turn
compares with the row above.

## How it is checked

| Kind | Where | Checks |
|---|---|---|
| Pure, in the `deck` binary | `threads/deck_phase.zig` | running; a suspension through its wait, its prepare and its silence to running; the fade's blocks each quieter, then the buffer's silence, then done; a stop asked of a deck not heard; a suspension under a fade; what ends the thread as failed |
| | `threads/deck.zig` | the deck's track is its lane's: taken once when ready, kept through a load asked, refused or a drive that left, let go when the lane holds none, and the next one taken when both moved between two looks; the file's marks taken once and under what the deck has set |
| | `engine/report.zig`, `app/trace.zig` | the report's fields for an empty and a playing deck; the counts by kind; a watched hold and its spin, each said when it ends; a trace line of each kind as text; the history keeps the last lines, and the last deck line it gave up |
| Machine, `deck-machine`, the runner at the far end of the links | `tests/machine/deck/thread_test.zig`, on an arena of 432 pages filled by the test | an empty deck's thread writes its link silence and stopped is done; a 1 kHz tone loaded and played is heard at 1 kHz, at 1,080 Hz with the tempo 8% up and 920 Hz with it 8% down, each to within half a hertz; PLAY again is silence with the playhead where it was, and PLAY once more goes on; cuts counted by kind, nothing starved or clipped; a link whose clock is held is a deck that says suspended and holds its place, and plays on when the clock is back; a track with its first pages alone and its drive gone, played 8% up, is looped at their end by the deck itself and heard going round, nothing starved; both decks' threads at once, each on its own link |
| | `tests/machine/deck/lifecycle_test.zig` | the program beats and stops with status 0; it locks its memory and not the arena; its counts file says both outputs running and more frames written to each than its device holds, and is gone once it has stopped; asked by `/run/deck-trace.ask`, it writes both traces, with blocks in them, and removes the ask |

A machine case waits for what the deck says of itself, never for a time but the one a take
begins after ([audio.md](audio.md)), and judges a take over a run of blocks the deck's own
counts say no stall fell in. Its track is longer
than the case plays it for, since a track that runs out rings
(zlktr-core's `docs/spec/sinc.md`, "The ends of a track"); one that runs out fails the case by name.

## Open

`threads/deck.zig` stays in the deck program: it is the machine (the thread, the sound
device, the jog's node). What of its turn's work is core's is said file by file in
[deck.md](deck.md), "Open".

| | |
|---|---|
| An open in flight at the thread's end | the ring is torn down with it; a node opened then is the process's until it exits |
| The counts are published every turn | `turns` moves every turn, so the counts always differ from the last published |
| A still block is in no count | `Made.still` is only in an episode's `stilled` |
| The turn's cost | the readings above are of an earlier turn; today's, with the jog read and the trace, is not measured. Nor is a turn at the wheel's faster steps (to 8) or with stems |
| `src/measure/turn.zig` at twice the tempo | the track holds the reading's turns at twice the speed and eight pages more, counted from when both decks play; a deck whose PLAY was pressed more than a third of a second before the other's runs off its track, and the reading is still reported, its mean taken over a stopped deck's turns too, with the track's end counted in its line |
| Two periods with the whole program | not shown on the unit with the draw thread, the controls and a drive read running and both decks playing |
| No musical time | there is no timing thread, no MIDI clock and no Link |
