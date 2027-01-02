# The library

How a track is found and put on a deck, and how a person gets from one screen
to another. [The panel](README.md) lists the controls, and says what a row's
Status is. The browser lists the folders and files of a drive or of a desktop;
the lists of a library are not built.

A pointing device and a keyboard are plugged into a USB socket.

## Actions

| Reaches | Control | Gesture | Status | Carried by | Held by |
|---|---|---|---|---|---|
| Finding a track: the browser put up, or taken down | BROWSE | a press | Built | [the mixer's reply][mixer] | [controls_test.zig][far]; taken down, Core's `src/ui/model.zig` |
| Finding a track: the browser put up | LOAD 1 | a press, with the browser closed | Built | [the mixer's reply][mixer] | [step.zig][step] |
| Finding a track: the browser put up | LOAD 2 | a press, with the browser closed | Built | [the mixer's reply][mixer] | none |
| Finding a track: the browser put up | The settings menu | a touch on NETWORK's `FILES`. `CLOSE` then shows the menu again | Built | [a touch][touch] | [step.zig][step] |
| Finding a track: along the page | The selector | turned, with the browser up | Built | [the mixer's reply][mixer] | [step.zig][step] |
| Finding a track: a folder or a device entered | The selector | pushed, with the browser up | Built | [the mixer's reply][mixer] | [step.zig][step] |
| Finding a track: what can be done with a track | The selector | pushed on a track | Provisional | [the mixer's reply][mixer] | |
| Finding a track: a row chosen | The browser | a touch on the row | Built | [a touch][touch] | [step.zig][step] |
| Finding a track: entered, the folder above, a page on or back, read again, closed | The browser | a touch on `OPEN`, `UP`, `PREV` or `NEXT`, `REFRESH`, `CLOSE` | Built | [a touch][touch] | Core's `src/ui/model.zig` |
| Finding a track: one step back | BACK | a press | Proposed | [the mixer's reply][mixer] | |
| Finding a track: the devices | BACK | kept up for 1 s, with the browser up | Provisional | [the mixer's reply][mixer] | |
| Finding a track: back to the decks | SHIFT + BACK | a press with SHIFT down | Proposed | [the mixer's reply][mixer] | |
| Finding a track: by text | BROWSE | kept up for 1 s | Provisional | [the mixer's reply][mixer] | |
| Finding a track: a drive's folders | USB1 | a press | Provisional | [the mixer's reply][mixer] | |
| Finding a track: a drive's folders | USB2 | a press | Provisional | [the mixer's reply][mixer] | |
| Finding a track: a desktop's folders | LINK | a press | Proposed | [the mixer's reply][mixer] | |
| Categories, jumps and a track's details: the details | INFO | a press, on a track | Provisional | [the mixer's reply][mixer] | |
| Profiles: a drive's page put up | INFO | a press, on a drive's row | Proposed | [the mixer's reply][mixer] | |
| Profiles: a drive's page put up | The browser | a touch on `MORE`, on the drive's row | Proposed | [a touch][touch] | |
| Prepare playlists: a drive's shown | SHIFT + USB1 | a press with SHIFT down | Proposed | [the mixer's reply][mixer] | |
| Prepare playlists: a drive's shown | SHIFT + USB2 | a press with SHIFT down | Proposed | [the mixer's reply][mixer] | |
| Prepare playlists: the chosen profile's shown | TAG LIST | a press | Proposed | [the mixer's reply][mixer] | |
| Prepare playlists: a track added, or a list's tracks | TAG TRACK | a press, with the browser up | Proposed | [the mixer's reply][mixer] | |
| Prepare playlists: the track of the deck last loaded, added | TAG TRACK | a press, with the decks in sight | Proposed | [the mixer's reply][mixer] | |
| Prepare playlists: a track taken out | TAG TRACK | kept up for 1 s, in the prepare playlist | Proposed | [the mixer's reply][mixer] | |
| Profiles: a drive chosen | The browser | a touch on `USE`, on the drive's row | Proposed | [a touch][touch] | |
| Views and the selection: the selection moved | The selector | turned, with the menu or the browser up | Built | [the mixer's reply][mixer] | [step.zig][step] |
| Views and the selection: what is selected, pressed | The selector | pushed | Built | [the mixer's reply][mixer] | [step.zig][step]; Core's `src/ui/model.zig` |
| Views and the selection: the selection moved | A pointing device | moved: a step to the next thing that way | Built | [its reports][pointing] | [step.zig][step]; [controls_test.zig][far] |
| Views and the selection: the selection moved | A pointing device | its wheel turned, as the selector, with the menu or the browser up | Built | [its reports][pointing] | [step.zig][step]; Core's `src/ui/model.zig` |
| Views and the selection: what is selected, pressed | A pointing device | its left button | Built | [its reports][pointing] | [step.zig][step]; [controls_test.zig][far] |
| Views and the selection: to another section | A pointing device | its right button: the next. Kept down and moved sideways, one step that way | Built | [its reports][pointing] | [step.zig][step]; [controls_test.zig][far] |
| Views and the selection: moved, pressed, to another section or view | A keyboard | the keys of Core's `docs/spec/ui.md`, "Keys" | Built | [its keys][keyboard] | [step.zig][step]; [controls_test.zig][far] |

## Indications

| Reaches | Shown by | Says | Status | Carried by | Held by |
|---|---|---|---|---|---|
| Finding a track: that the browser is up | BROWSE's light | lit | Built | [a line of the SoC][lines] | [lights/root.zig][lights] |
| Finding a track: a device, a folder, the row chosen | The browser | the rows, the path, the chosen row marked; why a folder is not shown | Built | [the screen][browser] | Core's `src/scene/browser.zig` |
| Views and the selection: where the selection is | The browser | a mark round it | Built | [the screen][mark] | Core's `src/scene/screen.zig` |
| Views and the selection: where the selection is | The settings menu | a mark round it | Built | [the screen][mark] | Core's `src/scene/screen.zig` |
| Views and the selection: where the selection is | The decks | a mark round it | Built | [the screen][mark] | Core's `src/scene/screen.zig` |
| Views and the selection: where the selection is | A deck's panel | a mark round it | Built | [the screen][mark] | Core's `src/scene/screen.zig` |
| Views and the selection: where the selection is | The pairing box | a mark round it | Built | [the screen][mark] | Core's `src/scene/screen.zig` |
| Views and the selection: where the selection is | The question box | a mark round it | Proposed | the design's elements.md | |
| Finding a track: that the browser shows USB 1's drive | USB1's light | lit | Proposed | [a line of the SoC][lines] | |
| Finding a track: that the browser shows USB 2's drive | USB2's light | lit | Proposed | [a line of the SoC][lines] | |
| Categories, jumps and a track's details: that details are shown | INFO's light | lit | Proposed | [a line of the SoC][lines] | |
| Prepare playlists: that one is shown | TAG LIST's light | lit | Proposed | [a line of the SoC][lines] | |

## Not on this target

| Definition | Why |
|---|---|
| A track | proposed: the browser shows a file by its name |
| Lists | proposed: the browser lists folders alone |
| What a device holds | not built |
| A rating changed on a player | not built |
| A playlist made on a player | not built |
| A scan | a desktop's: a player reads the folder it is shown |
| The history | proposed: a play is counted, and no screen lists them |
| The history changed by hand | not built |

## Undefined

| Name | What is known | Carried by |
|---|---|---|
| TRACK FILTER | a key. What the unit's manual gives it rests on a library this project does not have | [the mixer's reply][mixer] |
| SHORTCUT | a key. The same | [the mixer's reply][mixer] |
| The selector's light | lit while the unit's lights are, and says no state | [a line of the SoC][lines] |
| LOAD 1's light | dark | [a line of the SoC][lines] |
| LOAD 2's light | dark | [a line of the SoC][lines] |

## The target's numbers

| Name | Value | Unit |
|---|---|---|
| A page of a folder | 32 | names |
| The rows in sight | 8 | rows |

[mixer]: ../components/deck/spec/links.md#read-56-bytes
[lines]: ../components/deck/spec/links.md#who-drives-which-light
[touch]: ../components/deck/spec/screen.md#a-touch-in-order
[browser]: ../components/deck/spec/screen.md#the-file-browser
[mark]: ../components/deck/spec/screen.md#the-frame
[pointing]: ../components/deck/spec/controls.md#a-pointing-devices-reports
[keyboard]: ../components/deck/spec/links.md#a-keyboard
[step]: ../../src/deck/control/step.zig
[lights]: ../../src/deck/lights/root.zig
[far]: ../../tests/machine/far/controls_test.zig
