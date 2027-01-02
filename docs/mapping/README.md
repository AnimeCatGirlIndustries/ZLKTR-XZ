# The XDJ-XZ's map

What each control, light, screen and socket of the unit does, and which of the
project's definitions it reaches. A definition says what a thing means, for any
machine; this folder says where it is on this one.

The definitions are the umbrella's `docs/specs/`: a row names one as its index
does, or cites a rule of one that is written in its form, as
spec:deck/loop#loop-in. The words are the glossary's there. The form of these
files is the umbrella's `docs/development/documentation.md`, "A target's
mapping", and its `tools/check-docs` holds them to it: everything on this page
is in a row of the file it names, and every definition is reached or said not
to be.

| File | Holds |
|---|---|
| [deck.md](deck.md) | playing, cueing, loops, tempo, the jog, the pads |
| [mixer.md](mixer.md) | the channels, the effects, the microphones, the outputs |
| [library.md](library.md) | finding a track and putting it on a deck |
| [drive.md](drive.md) | the two USB sockets, the settings, letting a drive go |
| [link.md](link.md) | the network, and a desktop |
| [system.md](system.md) | power, standby, what the unit says of itself |

A row's Status is the guide's: `Built`; `Proposed`, the project's meaning, not
built; `Provisional`, the unit's user manual's meaning for the time being, not
built; or `The hardware's`, done by a controller of the unit with no part of
the program in it.

A light is stated from the analysis of the controller that drives it. Whether
it has also been seen on the unit is in
[links.md](../components/deck/spec/links.md#what-a-look-at-the-unit-confirms),
and is not repeated here.

What only powers the unit or fastens it is not listed.

## Controls

| Name | Where | Mapped in |
|---|---|---|
| PLAY/PAUSE | each deck | [deck](deck.md) |
| CUE | each deck | [deck](deck.md) |
| The jog's top | each deck | [deck](deck.md) |
| The jog's rim | each deck | [deck](deck.md) |
| JOG ADJUST | each deck, a knob | [deck](deck.md) |
| JOG MODE | each deck; VINYL is printed with it | [deck](deck.md) |
| VINYL SPEED ADJUST | each deck, a knob | [deck](deck.md) |
| LOOP IN | each deck | [deck](deck.md) |
| LOOP OUT | each deck | [deck](deck.md) |
| RELOOP/EXIT | each deck | [deck](deck.md) |
| 4 BEAT | each deck; printed 4/8BEAT | [deck](deck.md) |
| CUE/LOOP CALL, back | each deck | [deck](deck.md) |
| CUE/LOOP CALL, on | each deck | [deck](deck.md) |
| MEMORY | each deck | [deck](deck.md) |
| DELETE | each deck | [deck](deck.md) |
| SLIP | each deck | [deck](deck.md) |
| REV | each deck; printed with DIRECTION | [deck](deck.md) |
| SEARCH, back | each deck | [deck](deck.md) |
| SEARCH, on | each deck | [deck](deck.md) |
| TRACK SEARCH, back | each deck | [deck](deck.md) |
| TRACK SEARCH, on | each deck | [deck](deck.md) |
| SHIFT | each deck | [deck](deck.md), [library](library.md), [system](system.md) |
| HOT CUE | each deck, a pad mode key | [deck](deck.md) |
| BEAT LOOP | each deck, a pad mode key | [deck](deck.md) |
| SLIP LOOP | each deck, a pad mode key | [deck](deck.md) |
| BEAT JUMP | each deck, a pad mode key | [deck](deck.md) |
| Pads 1 to 8 | each deck | [deck](deck.md) |
| The TEMPO slider | each deck | [deck](deck.md) |
| TEMPO RANGE | each deck; printed TEMPO with the ranges | [deck](deck.md) |
| TEMPO RESET | each deck | [deck](deck.md) |
| MASTER TEMPO | each deck | [deck](deck.md) |
| BEAT SYNC | each deck; printed SYNC in the group BEAT SYNC | [deck](deck.md) |
| MASTER | each deck, in the group BEAT SYNC | [deck](deck.md) |
| DECK QUANTIZE | the centre | [deck](deck.md) |
| TIME MODE/AUTO CUE | the centre | [deck](deck.md) |
| LOAD 1 | the centre | [deck](deck.md), [library](library.md) |
| LOAD 2 | the centre | [deck](deck.md), [library](library.md) |
| The selector | the centre; turned and pushed | [deck](deck.md), [drive](drive.md), [library](library.md) |
| BROWSE | the centre | [library](library.md) |
| BACK | the centre | [library](library.md) |
| INFO | the centre | [library](library.md) |
| TAG TRACK | the centre | [library](library.md) |
| TAG LIST | the centre | [library](library.md) |
| TRACK FILTER | the centre | [library](library.md) |
| SHORTCUT | the centre | [library](library.md) |
| USB1 | the centre, a source key | [library](library.md) |
| USB2 | the centre, a source key | [library](library.md) |
| LINK | the centre, a source key | [library](library.md) |
| rekordbox | the centre, a source key | [link](link.md) |
| MENU | the centre | [drive](drive.md) |
| USB1 STOP | by the USB sockets | [drive](drive.md) |
| USB2 STOP | by the USB sockets | [drive](drive.md) |
| REC/WAKE | by the USB sockets | [system](system.md) |
| TRACK MARK | by the USB sockets | [system](system.md) |
| The power switch | the unit | [system](system.md) |
| The TRIM knobs | the mixer, one a channel | [mixer](mixer.md) |
| The EQ knobs | the mixer, three a channel | [mixer](mixer.md) |
| The COLOR knobs | the mixer, one a channel | [mixer](mixer.md) |
| The channel CUE keys | the mixer, one a channel | [mixer](mixer.md) |
| The channel faders | the mixer, one a channel | [mixer](mixer.md) |
| The CROSSFADER ASSIGN switches | the mixer, one a channel | [mixer](mixer.md) |
| The crossfader | the mixer | [mixer](mixer.md) |
| The CH 3 and CH 4 INPUT selectors | the mixer | [mixer](mixer.md) |
| The AUX selector | the mixer | [mixer](mixer.md) |
| AUX TRIM | the mixer, a knob | [mixer](mixer.md) |
| MASTER LEVEL | the mixer, a knob | [mixer](mixer.md) |
| The master's EQ knobs | the mixer | [mixer](mixer.md) |
| The master's CUE key | the mixer | [mixer](mixer.md) |
| BOOTH LEVEL | the mixer, a knob | [mixer](mixer.md) |
| HEADPHONES LEVEL | the mixer, a knob | [mixer](mixer.md) |
| HEADPHONES MIX | the mixer, a knob | [mixer](mixer.md) |
| The MIC switches | the mixer, one a microphone | [mixer](mixer.md) |
| The MIC LEVEL knobs | the mixer, one a microphone | [mixer](mixer.md) |
| The MIC EQ knobs | the mixer, one set a microphone | [mixer](mixer.md) |
| TALK OVER | the mixer | [mixer](mixer.md) |
| FEEDBACK REDUCER | the mixer: a key, and a switch LIGHT or HEAVY | [mixer](mixer.md) |
| The SOUND COLOR FX keys | the mixer: SPACE, DUB ECHO, SWEEP, NOISE, CRUSH, FILTER | [mixer](mixer.md) |
| PARAMETER | the mixer, a knob | [mixer](mixer.md) |
| The BEAT FX selector | the mixer, fourteen places | [mixer](mixer.md) |
| The BEAT FX channel selector | the mixer | [mixer](mixer.md) |
| BEAT FX ON/OFF | the mixer | [mixer](mixer.md) |
| The BEAT keys | the mixer, back and on | [mixer](mixer.md) |
| TIME | the mixer, a knob | [mixer](mixer.md) |
| LEVEL/DEPTH | the mixer, a knob | [mixer](mixer.md) |
| AUTO/TAP | the mixer | [mixer](mixer.md) |
| TAP | the mixer | [mixer](mixer.md) |
| FX QUANTIZE | the mixer | [mixer](mixer.md) |
| The FX FREQUENCY keys | the mixer: LOW, MID, HI | [mixer](mixer.md) |
| X-PAD | the mixer: the touch strip, with eight lengths in beats printed along it | [mixer](mixer.md) |
| A pointing device | not the unit's: a mouse or a trackball in a USB socket | [deck](deck.md), [library](library.md) |
| A keyboard | not the unit's: in a USB socket | [library](library.md) |

## Lights

| Name | Where | Mapped in |
|---|---|---|
| PLAY/PAUSE's light | each jog's controller | [deck](deck.md) |
| CUE's light | each jog's controller | [deck](deck.md) |
| LOOP IN's light | each jog's controller | [deck](deck.md) |
| LOOP OUT's light | each jog's controller | [deck](deck.md) |
| The jog's ring | each jog | [deck](deck.md) |
| The jog's VINYL light | each jog | [deck](deck.md) |
| RELOOP/EXIT's light | each deck | [deck](deck.md) |
| SLIP's light | each deck | [deck](deck.md) |
| REV's light | each deck | [deck](deck.md) |
| JOG MODE's light | each deck | [deck](deck.md) |
| The pad mode keys' lights | each deck, four, in colour | [deck](deck.md) |
| The pads' lights | each deck, eight, in colour | [deck](deck.md) |
| TEMPO RESET's light | each deck | [deck](deck.md) |
| MASTER TEMPO's light | each deck | [deck](deck.md) |
| BEAT SYNC's light | each deck | [deck](deck.md) |
| MASTER's light | each deck | [deck](deck.md) |
| DECK QUANTIZE's light | the centre | [deck](deck.md) |
| LOAD 1's light | the centre | [library](library.md) |
| LOAD 2's light | the centre | [library](library.md) |
| The selector's light | the centre | [library](library.md) |
| BROWSE's light | the centre | [library](library.md) |
| INFO's light | the centre | [library](library.md) |
| TAG LIST's light | the centre | [library](library.md) |
| USB1's light | the centre | [library](library.md) |
| USB2's light | the centre | [library](library.md) |
| MENU's light | the centre | [drive](drive.md) |
| MIDI's light | the centre, beside LINK | [link](link.md) |
| rekordbox's light | the centre | [link](link.md) |
| USB1 STOP's light | by the USB sockets | [drive](drive.md) |
| USB2 STOP's light | by the USB sockets | [drive](drive.md) |
| REC/WAKE's light | by the USB sockets | [system](system.md) |
| The channel meters | the mixer, one a channel | [mixer](mixer.md) |
| The master meter | the mixer, two rows with CLIP | [mixer](mixer.md) |
| The CUE keys' lights | the mixer, each channel's and the master's | [mixer](mixer.md) |
| The SOUND COLOR FX keys' lights | the mixer | [mixer](mixer.md) |
| The beat effects' lights | the mixer: ON/OFF, QUANTIZE, TAP, the FX FREQUENCY keys and X-PAD | [mixer](mixer.md) |
| The microphones' lights | the mixer: ON, TALK OVER, FEEDBACK REDUCER, and each input's SIGNAL and CLIP | [mixer](mixer.md) |

## Screens

What is on each, and where, is the umbrella's `docs/design/screens/`. The
display is touched as well as seen, so a screen is under Control too.

| Name | Where | Mapped in |
|---|---|---|
| The decks | the display | [deck](deck.md), [library](library.md) |
| A deck's panel | the display, with the flank block that opens it | [deck](deck.md), [library](library.md) |
| The settings menu | the display | [drive](drive.md), [library](library.md), [link](link.md), [mixer](mixer.md), [system](system.md) |
| The browser | the display | [drive](drive.md), [library](library.md), [link](link.md) |
| The pairing box | the display | [library](library.md), [link](link.md) |
| The question box | the display; proposed | [library](library.md), [link](link.md) |
| The loader's picture | the display, before the program has it | [system](system.md) |
| The progress of a write | the display; proposed, the maintenance program's | [system](system.md) |
| A jog's display | each jog | [deck](deck.md) |

## Sockets

| Name | Where | Mapped in |
|---|---|---|
| The USB 1 and USB 2 sockets | the top | [drive](drive.md), [link](link.md) |
| The LINK sockets | the back, three: EXTENSION, CH 3 and CH 4 | [link](link.md) |
| The USB socket for a computer | the back | [mixer](mixer.md) |
| PHONES | the front, two | [mixer](mixer.md) |
| MASTER1 and MASTER2 | the back | [mixer](mixer.md) |
| BOOTH | the back | [mixer](mixer.md) |
| SEND | the back | [mixer](mixer.md) |
| PHONO and LINE | the back, a pair of each for channels 3 and 4 | [mixer](mixer.md) |
| AUX | the back | [mixer](mixer.md) |
| MIC1 and MIC2 | the back | [mixer](mixer.md) |

## On no control and no light

Definitions that a person meets through others, and nothing on the panel
reaches by itself.

| Definition | Why |
|---|---|
| Files that play | what a load accepts. A file refused says why on [the decks](deck.md#indications) |
| A track's text and marks | read at a load |
| The converted form | read at a load from a desktop |
| The audio's fingerprint | how a track is known. Nothing shows it |
| Waveform data | what the strip and the lane are drawn from |
| The configuration file | how the settings are kept on a drive |
| The library's files | how a library is kept on a drive |
| Tracks in memory | what a load leaves in memory. Nothing shows it |
| Plays | counted while a deck is heard |
| A play sent | sent when a play is counted |
| Who talks to whom | what a player asks of a desktop |
| A machine's files | what the browser lists of a desktop |
| A machine's state | what another machine would be told |
| Identity | how the unit is known to another machine |
