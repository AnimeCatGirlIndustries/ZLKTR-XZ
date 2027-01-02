# deck: audio out

A deck's blocks written to the kernel's PCM device, under `src/deck/audio/`. The program
speaks the kernel's PCM interface itself and links no sound library. Each deck's thread
owns one device and is its only caller ([deck-thread.md](deck-thread.md)).

| File | Holds |
|---|---|
| `pcm.zig` | the kernel's records and the numbers of its requests, as data; what a deck asks of a device. Pure |
| `words.zig` | a block of `f32` as the device's 24-bit words, clips counted. Pure |
| `Output.zig` | one deck's device: found, opened, prepared, written, asked where it is |
| `src/deck/audio/clock.zig` | `Clock`: a stream's number and its last period's end, as `Output.status` gives it |

## Interfaces

### The card

The authority is xz-linux `xz/docs/audio/spec/README.md`, "The card". What is written
against here, and what a deck asks of it:

| | |
|---|---|
| The card | found by its id, `config.audio.card` (`ALPHATHETAD810`), read from `/sys/class/sound/card<n>/id` for n from 0 to 7; never by its number |
| The devices | `/dev/snd/pcmC<card>D<n>p`: device 0 is deck 1's playback, device 1 deck 2's |
| The stream | 44,100 Hz (`config.arena.rate`), two channels, frames interleaved and handed over by a write, each sample 24 bits in the low three bytes of a 32-bit word (`S24_LE`). The card takes nothing else |
| The period | exactly `config.audio.block_frames` (128) frames; the card takes any from 8 |
| The buffer | exactly `config.audio.periods` (2) periods, 256 frames: 5.8 ms from a block written to heard at the most. The card takes two or more |
| A device that settles on another period or buffer | refused at the open: a block and a period are one thing to everything after it |

### `pcm`: the kernel's records and requests

Laid out from the kernel's header (xz-linux `include/uapi/sound/asound.h`; the status
record from `include/sound/pcm.h`, `snd_pcm_status64`). Their sizes, their fields' places
and the requests' numbers are asserted at compile time for the machine being built for:
604, 104 and 128 bytes on the deck for `HwParams`, `SwParams` and `Status`.

| | Is |
|---|---|
| `HwParams`, `hwParams(want)` | the record that asks a device for exactly a rate, a count of channels, a period and a count of periods, in the card's one format. Every other parameter is left open for the kernel to settle |
| `settled(params)` | the period and the buffer in the record the kernel handed back; null when either is still a range |
| `SwParams`, `swParams(settled)` | how a deck's stream is run: a wait for the device ends when there is room for a block; a prepared stream starts when its buffer has been written full; a running one is stopped as underrun a period after its buffer has run empty (`stop_threshold`); the kernel fills what has been played with silence (`silence_size` past the stream's boundary), so that a program that has gone leaves silence after its last block, and a kernel that ramps down to it has that period to play the ramp in; every period's end is stamped on `CLOCK_MONOTONIC`, set in this record (the interface's version 2.0.12 on) |
| `Status`, `State` | where a stream is: its state, the frames written and taken, its room, the last period's stamp. The record with 64-bit times |
| `edge(status)` | the last period's end, as the frames the device had taken and when; null on a stream that is not running or has ended no period |
| `request` | the numbers of the four requests: `hw_params`, `sw_params`, `status`, `prepare` |

### `words`: a block as the device takes it

`words.make(out, block, from, to) u32`: `out`, 128 frames of two 32-bit words, from
`block`, 128 frames of two `f32` where 1.0 is full scale. Returns how many samples were
held to full scale.

| | |
|---|---|
| Scale | a sample times 2^23, to the nearest word, a half away from 0: zlktr-core's `audio.sample.wordOf`, the scale and rule a page is stored by, so a block that is a track's own samples reaches the device as the file's 24 bits |
| Beyond full scale | held to the greatest or the least word, and counted. A sample of exactly 1.0 is one word past the greatest, and is held and counted |
| Not a number | silence, and counted with the clips |
| The level | moves in a straight line from `from` at the block's first frame towards `to`, which the next block's first frame has. 1 and 1 on every block but those of a deck's fade at the program's stop ([deck-thread.md](deck-thread.md#the-phase)) |

### `Output`: one deck's device

| Call | Does | Says |
|---|---|---|
| `open(deck)` | finds the card, opens the deck's device for reading and writing, never waiting, asks for the deck's stream, sets how it is run, prepares it. Before the thread is in place: it reads files and may wait on the card | the device, or `Refused`: `no_card`; `device` (not there, or held); `stream` (the rate, format or channels not taken); `period`; `settings`; `prepare` |
| `write(block)` | one block, as one `write` of its bytes; never waits. Every block, and once more after an underrun | `done`, or [below](#what-the-device-says) |
| `prepare()` | the device ready to be written from a new stream's first frame: `stream` goes up by one and `written` and the frames taken begin again. One request, which may wait on the card; in a turn after an underrun and when a suspended stream is tried again | `done`, or as `write` |
| `status()` | one request, every turn: the stream's state, its `Clock` (the stream's number, and the frames taken and the time at its last period's end, both 0 while it has none), the frames written, the room | the status, or the kernel's error |
| `close()` | closes the device | |

| | |
|---|---|
| `fd` | the device's descriptor, which a deck's thread waits on in its ring: ready for writing when there is room for a block, and at once, with an error, when the stream has underrun or been suspended |
| The frames of a stream | counted from its prepare: `written` by `Output`, and the frames the device has taken by the kernel, which counts them round a boundary (2^30 for a buffer of 256 frames on the deck, under seven hours) that `status` unwinds |
| The write | a plain `write`, not a request in the thread's ring: the kernel's PCM device refuses a write through io_uring |

## Behaviour

### What the device says

`Output` decides nothing: what follows each is the thread's phase.

| Said | When | Then |
|---|---|---|
| `underrun` (`EPIPE`) | a write to a stream whose buffer ran empty a period ago and which the kernel stopped; every write until it is prepared | `prepare`: a new stream |
| `done`, late | a write within that period, after all that was written had been played: the block begins behind the device, which the kernel does not say. By the stream's clock (`Clock.ranDry`) | counted as an underrun; the stream goes on |
| `suspended` (`ESTRPIPE`) | a write to a stream the card's driver suspended: no period ended for 8 to 12 periods. On the unit that is a link whose clock is away; on the emulator's machine it is also a machine that stood still that long | `prepare`: a new stream, suspended again while the clock is away |
| `no_room` (`EAGAIN`, or fewer bytes taken than the block) | a write the buffer had no room for whole. Nothing waits | a deck's thread writes only when the device said it was ready, so it is a fault, and counted |
| `failed` | any other error of the kernel's | the thread ends as failed |

### What lies beside a stream's edge

Seen at the far end of the emulator's card: when a stream is written no more, or the
machine stands still, the device plays its buffer round again, whole frames in order,
until the kernel's next look at a period's end, which makes what was played silence and, a
period after the buffer ran empty, stops the stream. So the last frames a
link is sent before a stop are not the last that were written. It is why a deck's stop
ends with `config.audio.periods` blocks of silence, and why the test runner judges a tone
at the far end only as far as its first broken cycle.

A test begins a take 100 ms after the deck last said something new, so that the link carries
it by then. The deck plays on; the test goes on once the runner has begun the take, and again
once it has ended it: the runner acts in the order it is asked and acknowledges each step by the
emulator's two words (`tests/emulator/ack.zig`). A tone that is not there from
the take's first frame fails as late, where the take begins with a stretch long enough to judge.
The silence of a stream begun again within a take does not. A jump from one place of a tone to
another that the link carries more than about 50 ms after the take began is not told: the take
has held enough of the tone by then, and what follows its break is not judged. With a prompt
runner that is a jump about 150 ms late; a late runner begins its take later by as much.

## How it is checked

| Kind | Where | Checks |
|---|---|---|
| At compile time | `pcm.zig` | the records and requests, for the deck and for the machine the pure tests run on |
| Pure, in the `deck` binary | `pcm.zig`, `words.zig`, `Output.zig` | what a device is asked for; what it settled on; how a stream is run; a period's end; the words (the arena's 24-bit samples back as themselves, clips and what is not a number counted, a moving level); the kernel's errors as what the device said; the count unwound from its boundary; the buffer's frames |
| Machine, `deck-machine`, the runner at the far end of the links | `tests/machine/deck/output_test.zig` | a device found, opened and prepared, and a second open of it refused; a 1 kHz tone written to deck 1's device heard at link 1 to within half a hertz at its level, with the device's own account of how far it is; deck 2's device at link 2 with a tone a tenth up; a write with no room; a stream left to run empty, refused until prepared, then a new stream; a link's clock held, the stream suspended, and playing again once the clock runs and it is prepared |

No machine case says that no underrun or suspension happened: the emulator's machine
stands still for tens of milliseconds, more on a loaded host. A case that plays prepares
over both and plays on, and the runner judges a take in the stretches between them.

## Open

| | |
|---|---|
| A partial write | `Output.write` adds the frames of a write the device took in part to `written` and says `no_room`. The thread then makes the block again from the same place, so the frames that were taken would be played twice. On the emulator a write with no room takes nothing |
| A device missing or held | `open` says `device` for both: `os.sys.open` gives no error |
| `config.audio.periods` | 2 has run on the unit only under `src/measure/turn.zig` with the deck program stopped ([deck-thread.md](deck-thread.md#what-a-turn-costs-on-the-unit)); not shown to hold with the whole program running |
| Each call's cost on the unit | `words.make`, `write`, `status` and a `prepare` inside a turn are not measured alone |
| The buffer played round at a stream's edge | seen on the emulator's card only |
