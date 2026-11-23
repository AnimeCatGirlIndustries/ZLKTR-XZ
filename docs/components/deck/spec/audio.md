# deck: audio out

## Purpose

A deck's blocks written to the kernel's PCM device. This file specifies what is built,
under `src/deck/audio/`: the kernel's PCM interface as data (`pcm.zig`) and a block as the
device's words (`words.zig`). Both are pure and nothing in the program calls them yet. The
device opened and written with them, and the deck's thread that writes it, are not built:
they are [the deck thread's plan](../notes/deck-thread-plan.md)'s DS4 and DS5.

The program speaks the kernel's interface itself and links no sound library.

## Interfaces

### The card

The authority is xz-linux `xz/docs/audio/spec/README.md`, "The card". What is written
against here: 44,100 Hz, two channels, frames interleaved, each sample 24 bits in the low
three bytes of a 32-bit word (`S24_LE`), and nothing else; any period from 8 frames, at
least two a buffer; a period's end stamped on `CLOCK_MONOTONIC`.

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

A block is handed over by a plain write of its bytes to the device's file, so there is no
record for it.

### `words`: a block as the device takes it

`words.make(out, block, from, to)`: `out`, 128 frames of two 32-bit words, from `block`,
128 frames of two `f32` where 1.0 is full scale, at a level that moves in a straight line
from `from` at the block's first frame towards `to`, which the next block's first frame
has. Returns how many samples were beyond full scale and were held to it.

## Behaviour

### What a device is asked for

Exactly the period, never "at least": a block and a period are one thing to everything
after the open, so a device that settles on another period is refused by the caller, by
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

## Limits and budgets

`words.make` is a hot path: one pass over 128 frames, two multiplies and one conversion a
sample, no allocation, no call into the kernel, nothing shared. What it costs on the unit
is **not measured**; xzii's conversion, which did less, took 25 us a block there.

The records' sizes and the requests' numbers are asserted at compile time for the machine
being built for: 604, 104 and 128 bytes on the deck for the three records.

## How it is checked

Pure tests beside the code, in the `deck` test binary.

| Checks | |
|---|---|
| The records and requests | at compile time, for the deck and for the machine the pure tests also run on |
| What a device is asked for | one access, one format, the four numbers each as one whole number, all else open, what the header reserves zero |
| What it settled on | read from a record made as the kernel hands it back; a period or a buffer still a range is not settled |
| How a stream is run | each setting of the table above |
| A period's end | from a running stream that has taken frames; from no other state, and not before the first period |
| The words | 24-bit samples put in an arena's page and read back as a deck reads them reach the device as themselves, the ends of the range among them; a sample between two words goes to the nearer; beyond full scale held and counted; not a number silent and counted; a moving level a straight line, two blocks of it meeting |

## Decisions

| Decision | Because |
|---|---|
| No sound library; the kernel's interface spoken directly | xzii's, kept: the program is static and has no C library |
| The period asked as one number | a device at another period broke xzii's arithmetic after the open; refused at the open, it cannot |
| A stream starts full | the emulator's machine can stand still for tens of milliseconds, and the unit's first turns are its coldest: starting with the whole buffer between the device and an underrun costs nothing, since the thread fills it at once either way |
| A block written by a plain write | one call, no record, and the same refusal and the same errors as the request that hands frames over |
| The stamps' clock set in the stream's record | one call fewer at every open |
| The record sizes checked at compile time | the deck's layout is not the test machine's; a test that ran only where the tests run would not see the deck's |

## Gaps

| Gap | |
|---|---|
| Nothing opens a device or writes one | the plan's DS4, DS5 |
| Never run against the card, on the emulator or the unit | the same |
| The conversion's cost on the unit | the plan's DM1 |
