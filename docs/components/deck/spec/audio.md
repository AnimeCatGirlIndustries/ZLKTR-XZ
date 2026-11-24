# deck: audio out

## Purpose

A deck's blocks written to the kernel's PCM device. This file specifies what is built,
under `src/deck/audio/`: the kernel's PCM interface as data (`pcm.zig`), a block as the
device's words (`words.zig`), and one deck's device owned (`Output.zig`). Nothing in the
program calls them yet: the deck's thread that writes a device is
[the deck thread's plan](../notes/deck-thread-plan.md)'s DS5.

The program speaks the kernel's interface itself and links no sound library.

## Interfaces

### The card

The authority is xz-linux `xz/docs/audio/spec/README.md`, "The card". What is written
against here: found by its id, `ALPHATHETAD810`; device 0 deck 1's playback, device 1 deck
2's; 44,100 Hz, two channels, frames interleaved, each sample 24 bits in the low three
bytes of a 32-bit word (`S24_LE`), and nothing else; any period from 8 frames, at least
two a buffer; a period's end stamped on `CLOCK_MONOTONIC`.

### `pcm`: the kernel's records and requests

Laid out from the kernel's own header (xz-linux `include/uapi/sound/asound.h`; the status
record from `include/sound/pcm.h`, `snd_pcm_status64`).

| | Is |
|---|---|
| `HwParams`, `hwParams(want)` | the record that asks a device for exactly a rate, a count of channels, a period and a count of periods, in the card's one format, handed over by a write. Every other parameter is left open for the kernel to settle |
| `settled(params)` | the period and the buffer in the record the kernel handed back; null when either is still a range |
| `SwParams`, `swParams(settled)` | how a deck's stream is run, [below](#how-a-stream-is-run) |
| `Status`, `State` | where a stream is: its state, the frames written and taken, its room, the last period's stamp. The record with 64-bit times |
| `edge(status)` | the last period's end, as the frames the device had taken and when; null on a stream that is not running or has ended no period |
| `request` | the numbers of the four requests: `hw_params`, `sw_params`, `status`, `prepare` |

### `words`: a block as the device takes it

`words.make(out, block, from, to)`: `out`, 128 frames of two 32-bit words, from `block`,
128 frames of two `f32` where 1.0 is full scale, at a level that moves in a straight line
from `from` at the block's first frame towards `to`, which the next block's first frame
has. Returns how many samples were beyond full scale and were held to it.

### `Output`: one deck's device

| Call | Does | Says |
|---|---|---|
| `open(deck)` | finds the card by its id, opens the deck's device never waiting, asks for the deck's stream (`config.audio.periods` blocks a buffer), prepares it | the device, or why not: no card of that id; the device not there or held; the stream, the period or the stream's settings not taken; not prepared |
| `write(block)` | one block, as a plain write of its bytes; never waits | `done`; `underrun`; `suspended`; `no_room`; or the kernel's error |
| `prepare()` | the device ready to be written from a new stream's first frame; its counts begin again | the same |
| `status()` | one call: the stream's state, its number and its last period's end (`timing.Report`), the frames written, the room | the status, or the kernel's error |
| `close()` | | |

`fd`, the device's descriptor, is what a deck's thread waits on in its ring: ready for
writing when there is room for a block, and at once, with an error, when the stream has
underrun or been suspended.

## Behaviour

### What a device is asked for

Exactly the period, never "at least": a block and a period are one thing to everything
after the open, so a device that settles on another period is refused at the open, by
name. The buffer's size is the kernel's to work out from the period and the count of
periods, and is read back.

### How a stream is run

| Setting | Value | Because |
|---|---|---|
| A wait for the device ends | when there is room for a block | a deck makes and writes a block at a time |
| A prepared stream starts | when its buffer has been written full | it begins with every period it has between the device and an underrun, whatever stalls the thread in its first turns |
| A running stream is stopped as underrun | when its buffer has run empty | the kernel's default; the deck prepares it again |
| Silence filled in by the kernel | none | what the device is sent is what the deck wrote |
| Stamps | every period's end, `CLOCK_MONOTONIC` | set in this record (the interface's version 2.0.12 on), so there is no call of its own for it |

### A sample as a word

| | |
|---|---|
| Scale | a sample times 2^23, to the nearest word: the arena's scale, so a block that is a track's own samples (a deck at exactly its own speed) reaches the device as the file's 24 bits, bit for bit |
| Beyond full scale | held to the greatest or the least word, and counted (the sinc plan's S5: counted, and nothing more). A sample of exactly 1.0 is one word past the greatest, and is held |
| Not a number | silence, and counted with the clips |
| The sign | carried through the word's top byte |
| The level | 1 and 1 everywhere but where the program is switched off, which is the one fade there is (xzii's decision, kept: every other edge is a cut on the frame) |

### What the device says

| Said | When | Then |
|---|---|---|
| `underrun` | a write to a stream whose buffer ran empty and which the kernel stopped; every write until it is prepared | `prepare`: a new stream |
| `suspended` | a write to a stream the card's driver suspended: no period ended for 8 to 12 periods. On the unit that is a link whose clock is away. On the emulator's machine it is also a machine that stood still that long with the clock running | `prepare`: a new stream, which is suspended again while the clock is truly away |
| `no_room` | a write the buffer had no room for whole. Nothing waits; what did fit is counted as written | a deck's thread writes only when the device said it was ready, so this is a fault to count |

A stream's frames are counted from its prepare: `written` by this file, and the frames the
device has taken by the kernel, which counts them round a boundary (2^30 for a buffer of
256 frames on the deck, under seven hours) that `status` unwinds.

### What lies beside a stream's edge

Seen at the far end of the emulator's card, and to be expected of the unit's, since it is
how a ring of periods played by DMA behaves: when a stream is written no more, or the
machine stands still, the device plays its buffer round again, whole frames in order,
until the kernel sees the underrun at a period's end and stops it. So the last frames a
link is sent before a stop are not the last that were written. A reader of the far end's
frames judges a tone only as far as its first broken cycle (the test runner does).

## Limits and budgets

`words.make`, `write` and `status` are a deck's hot path: one pass over 128 frames, one
write and one request, no allocation, nothing shared, and no call that waits. `open` and
`prepare` may wait on the card and are never in a turn that is to be short. What any of it
costs on the unit alone is **not measured**: a whole turn of the deck's thread is, a mean of
89 to 320 us on the unit ([the deck's thread](deck-thread.md#limits-and-budgets));
xzii's conversion, which did less, took 25 us a block there.

The records' sizes and the requests' numbers are asserted at compile time for the machine
being built for: 604, 104 and 128 bytes on the deck for the three records.

## How it is checked

| Kind | Checks |
|---|---|
| At compile time | the records and requests, for the deck and for the machine the pure tests also run on |
| Pure, in the `deck` binary | what a device is asked for; what it settled on; how a stream is run; a period's end; the words (the arena's 24-bit samples back as themselves, the nearer word, clips, what is not a number, a moving level); the kernel's errors as what the device said; the count unwound from its boundary |
| Machine, `deck-machine` (`tests/machine/deck/`), the runner at the far end of the links | a device found, opened and prepared, and a second open of it refused; a 1 kHz tone written to deck 1's device heard at link 1 to within half a hertz at its level on both channels, with the device's own account of how far it is; deck 2's device at link 2 with a tone a tenth up; a write with no room; a stream left to run empty, refused until prepared, then a new stream; a link's clock held, the stream suspended, and playing again once the clock runs and it is prepared |

No machine case says that no underrun or suspension happened: the emulator's machine
stands still for tens of milliseconds, more on a loaded host. A case that plays prepares
over both and plays on, and the runner judges a take in the stretches between them.

## Decisions

| Decision | Because |
|---|---|
| No sound library; the kernel's interface spoken directly | xzii's, kept: the program is static and has no C library |
| Two periods a buffer (Colin, 2026-11-23: "2 was was thought to be adequate, I agree. Let make sure this works, and we can adjust.") | 5.8 ms from a block written to heard at the most. Whether it holds on the unit under this program is to be shown (the plan's DM3) |
| The period asked as one number | a device at another period broke xzii's arithmetic after the open; refused at the open, it cannot |
| A stream starts full | the emulator's machine can stand still for tens of milliseconds, and the unit's first turns are its coldest: starting with the whole buffer between the device and an underrun costs nothing, since the thread fills it at once either way |
| A block written by a plain write | one call, no record, and the same refusal and the same errors as the request that hands frames over. Shown on the emulator |
| The stamps' clock set in the stream's record | one call fewer at every open. Shown on the emulator |
| The device never waits, and says when it has no room | the thread's one wait is its ring's |
| The device decides nothing | what follows an underrun or a suspension is the thread's phase, a pure function tested without a device |
| The record sizes checked at compile time | the deck's layout is not the test machine's; a test that ran only where the tests run would not see the deck's |

### Two periods on the emulator

Measured 2026-11-23, the whole program run 20 s on the emulator's machine with both decks
writing silence, each line runs of the same kind, the counts each deck's:

| The emulator | The program | Periods | Underruns a deck in 20 s | The host's load |
|---|---|---|---|---|
| its 3D core under QEMU's big lock | without the draw thread | 2 | 19 to 35 | 13 to 14 |
| the same | with it | 2 | 30 to 406 | 7 to 12 |
| the same | with it | 4 | 0 to 17 | 11 |
| QEMU 40ae87d0172e: its 3D core on a thread of its own | without the draw thread | 2 | 0 to 3 | 4 to 5 |
| the same | with it | 2 | 2 to 7 | 5 to 7 |

No turn of an empty deck is the work of a millisecond (a mean of 143 to 218 us on the
second build); the turns over budget are the emulator's machine standing still. While the
emulator's 3D core rendered under QEMU's big lock, the draw thread's frames stopped the
machine five- to tenfold more often and two periods could not ride it out; with the core
on a thread of its own (the emulator's session, 2026-11-23) the program holds two periods
on the emulator but for a few underruns, the host being quieter for those runs too. None
of it says anything of the unit, where the 3D core is the chip's and the draw thread is
on another core: the unit's ten minutes (the plan's DM3) decide the number.

## Gaps

| Gap | |
|---|---|
| Nothing in the program opens a device | the plan's DS5 |
| On the unit: a block by a plain write and two periods ran 160,000 turns a deck at four tempos with no underrun and no suspension, the deck program held (`measure 20000`, 2026-11-23, [the deck's thread](deck-thread.md#limits-and-budgets)); the stamps' clock by the stream's record is read by nothing there yet, and the ten minutes with the whole program are the plan's DM3 |  |
| An open that fails does not say whether the device was missing or held | `os.sys.open` gives no error; told apart when something needs to |
| Each call's own cost (the conversion, the write, the status) on the unit: a whole turn is measured, the parts are not | the plan's DM4 |
