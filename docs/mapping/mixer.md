# The mixer

The mixer's own controllers do nearly all of this: they read its keys and
knobs, make its sound and light its lights, and the program has no part in it.
What the program does is set seven of the mixer's settings, give it the
decks' sound, and read a part of its state. [The panel](README.md) lists the
controls, and says what a row's Status is.

"Not told" under Carried by: nothing of it reaches the program.

## Actions

| Reaches | Control | Gesture | Status | Carried by | Held by |
|---|---|---|---|---|---|
| Channels: the level coming in | The TRIM knobs | turned | The hardware's | not told | |
| Channels: the level going out | The channel faders | moved | The hardware's | not told; [the reply][reply] says whether a channel is on air | |
| Channels: the faders' curve | The settings menu | a touch on MIXER's `CH FADER` | Built | [the mixer's frame][frame] | [step.zig][step] |
| Channels: what comes in on 3 and 4 | The CH 3 and CH 4 INPUT selectors | moved | The hardware's | [the reply][reply] | |
| Channels: what comes in on 3 and 4 | PHONO and LINE | plugged | The hardware's | not told | |
| On air | The channel faders | moved, with the other controls that the mixer's own rule takes in. The right deck counts as on air whatever its channel says | Built | [the reply][reply] | [step.zig][step] |
| The crossfader: moved | The crossfader | moved | The hardware's | not told | |
| The crossfader: a channel's side | The CROSSFADER ASSIGN switches | moved | The hardware's | [the reply][reply] | |
| The crossfader: its curve | The settings menu | a touch on MIXER's `CROSSFADER` | Built | [the mixer's frame][frame] | [step.zig][step] |
| The equaliser: a band's level | The EQ knobs | turned | The hardware's | not told | |
| The equaliser: an equaliser or an isolator | The settings menu | a touch on MIXER's `EQ CURVE` | Built | [the mixer's frame][frame] | [step.zig][step] |
| The master and the booth: the master's level | MASTER LEVEL | turned | The hardware's | not told | |
| The master and the booth: the master's equaliser | The master's EQ knobs | turned | The hardware's | not told | |
| The master and the booth: the booth's level | BOOTH LEVEL | turned | The hardware's | not told | |
| The master and the booth: the attenuation, what the equaliser acts on, the limiter | The settings menu | a touch on MIXER's `MASTER ATT`, `BOOTH ATT`, `MASTER EQ` or `LIMITER` | Built | [the mixer's frame][frame] | [step.zig][step] |
| The master and the booth: the sound | MASTER1 and MASTER2 | plugged | The hardware's | not told | |
| The master and the booth: the sound | BOOTH | plugged | The hardware's | not told | |
| Headphones: a channel heard before it is played | The channel CUE keys | a press | The hardware's | not told | |
| Headphones: the master heard | The master's CUE key | a press | The hardware's | not told | |
| Headphones: the level | HEADPHONES LEVEL | turned | The hardware's | not told | |
| Headphones: between what is cued and the master | HEADPHONES MIX | turned | The hardware's | not told | |
| Headphones: the sound | PHONES | plugged | The hardware's | not told | |
| Microphones and the auxiliary input: a microphone on | The MIC switches | moved | The hardware's | [the reply][reply] | |
| Microphones and the auxiliary input: a microphone's level | The MIC LEVEL knobs | turned | The hardware's | not told | |
| Microphones and the auxiliary input: a microphone's bands | The MIC EQ knobs | turned | The hardware's | not told | |
| Microphones and the auxiliary input: the other channels turned down under speech | TALK OVER | a press | The hardware's | not told | |
| Microphones and the auxiliary input: howling taken out | FEEDBACK REDUCER | a press; its switch moved, for a narrow cut or a wide one | The hardware's | [the reply][reply], the switch | |
| Microphones and the auxiliary input: a microphone's sound | MIC1 and MIC2 | plugged | The hardware's | not told | |
| Microphones and the auxiliary input: the auxiliary's source | The AUX selector | moved | The hardware's | [the reply][reply] | |
| Microphones and the auxiliary input: the auxiliary's level | AUX TRIM | turned | The hardware's | not told | |
| Microphones and the auxiliary input: the auxiliary's sound | AUX | plugged | The hardware's | not told | |
| Beat effects: which one | The BEAT FX selector | turned | The hardware's | [the reply][reply] | |
| Beat effects: what it is put on | The BEAT FX channel selector | turned | The hardware's | [the reply][reply] | |
| Beat effects: on or off | BEAT FX ON/OFF | a press | The hardware's | [the reply][reply] | |
| Beat effects: its length in beats | The BEAT keys | a press | The hardware's | [the reply][reply] | |
| Beat effects: its time | TIME | turned | The hardware's | [the reply][reply] | |
| Beat effects: its amount | LEVEL/DEPTH | turned | The hardware's | not told | |
| Beat effects: whether its beat is measured or tapped | AUTO/TAP | a press | The hardware's | [the reply][reply] | |
| Beat effects: its beat tapped | TAP | pressed in time | The hardware's | [the reply][reply], the beat it makes | |
| Beat effects: brought in on the beat | FX QUANTIZE | a press | The hardware's | [the reply][reply] | |
| Beat effects: the bands it acts on | The FX FREQUENCY keys | a press | The hardware's | not told | |
| Beat effects: on for a touch, its length by the place | X-PAD | touched, and slid along | The hardware's | [the reply][reply] | |
| Beat effects: the sound sent out | SEND | plugged | The hardware's | not told | |
| Colour effects: which one | The SOUND COLOR FX keys | a press | The hardware's | not told | |
| Colour effects: a channel's amount | The COLOR knobs | turned | The hardware's | not told | |
| Colour effects: its second amount | PARAMETER | turned | The hardware's | not told | |
| The mixer and a computer | The USB socket for a computer | plugged | The hardware's | not told | |

## Indications

| Reaches | Shown by | Says | Status | Carried by | Held by |
|---|---|---|---|---|---|
| Channels: a channel's level | The channel meters | eleven steps, the peak kept for 2 s | The hardware's | not told | |
| Channels: the faders' curve | The settings menu | MIXER's `CH FADER`: `CURVE 1`, `2` or `3` | Built | [the screen][menu] | [screen_model.zig][rows] |
| The crossfader: its curve | The settings menu | MIXER's `CROSSFADER`: `CURVE 1`, `2` or `3` | Built | [the screen][menu] | [screen_model.zig][rows] |
| The equaliser: an equaliser or an isolator | The settings menu | MIXER's `EQ CURVE` | Built | [the screen][menu] | [screen_model.zig][rows] |
| The master and the booth: the master's level | The master meter | eleven steps a side, and CLIP | The hardware's | not told | |
| The master and the booth: the attenuation, what the equaliser acts on, the limiter | The settings menu | MIXER's other four rows | Built | [the screen][menu] | [screen_model.zig][rows] |
| Headphones: what is heard | The CUE keys' lights | lit | The hardware's | not told | |
| Microphones and the auxiliary input: what is on, and too loud | The microphones' lights | lit | The hardware's | not told | |
| Beat effects: what is on | The beat effects' lights | lit, ON/OFF blinking | The hardware's | not told | |
| Colour effects: which one | The SOUND COLOR FX keys' lights | all lit, the chosen one blinking | The hardware's | not told | |

## Not on this target

None.

## Undefined

None.

## The target's numbers

| Name | Value | Unit |
|---|---|---|
| The brightness the mixer's lights are given | 2, which is full; 0 and 1 are about half | the frame's own |

[reply]: ../components/deck/spec/links.md#read-56-bytes
[frame]: ../components/deck/spec/links.md#written-96-bytes
[menu]: ../components/deck/spec/screen.md#the-settings-menu
[step]: ../../src/deck/control/step.zig
[rows]: ../../src/deck/threads/screen_model.zig
