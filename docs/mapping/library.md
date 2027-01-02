# The library

How a track is found and put on a deck, and how a person gets from one screen
to another. [The panel](README.md) lists the controls, and says what a row's
Status is. The browser lists the folders and files of a drive or of a desktop;
the lists of a library are not built.

A pointing device and a keyboard are plugged into a USB socket.

## Actions

| Reaches | Control | Gesture | Status | Carried by | Held by |
|---|---|---|---|---|---|
| spec:library/finding-a-track#open | BROWSE | a press; with the browser up, `close` | Built | [the mixer's reply][mixer] | [controls_test.zig][far]; taken down, Core's `src/ui/model.zig` |
| spec:library/finding-a-track#open | LOAD 1 | a press, with the browser closed | Built | [the mixer's reply][mixer] | [step.zig][step] |
| spec:library/finding-a-track#open | LOAD 2 | a press, with the browser closed | Built | [the mixer's reply][mixer] | none |
| spec:library/finding-a-track#open | The settings menu | a touch on NETWORK's `FILES`. `CLOSE` then shows the menu again | Built | [a touch][touch] | [step.zig][step] |
| spec:library/finding-a-track#close | MENU | a press, with the browser up: the menu takes its place | Built | [the mixer's reply][mixer] | [step.zig][step] |
| spec:library/finding-a-track#move | The selector | turned, with the browser up | Built | [the mixer's reply][mixer] | [step.zig][step] |
| spec:library/finding-a-track#enter | The selector | pushed, with the browser up | Built | [the mixer's reply][mixer] | [step.zig][step] |
| spec:library/finding-a-track#what-can-be-done | The selector | pushed on a track | Proposed | [the mixer's reply][mixer] | |
| spec:library/finding-a-track#choose | The browser | a touch on the row | Built | [a touch][touch] | [step.zig][step] |
| spec:library/finding-a-track#enter | The browser | a touch on `OPEN` | Built | [a touch][touch] | Core's `src/ui/model.zig` |
| spec:library/finding-a-track#up | The browser | a touch on `UP` | Built | [a touch][touch] | Core's `src/ui/model.zig` |
| spec:library/finding-a-track#page | The browser | a touch on `PREV` or `NEXT` | Built | [a touch][touch] | Core's `src/ui/model.zig` |
| spec:library/finding-a-track#read-again | The browser | a touch on `REFRESH` | Built | [a touch][touch] | Core's `src/ui/model.zig` |
| spec:library/finding-a-track#close | The browser | a touch on `CLOSE` | Built | [a touch][touch] | Core's `src/ui/model.zig` |
| spec:library/finding-a-track#back | BACK | a press | Built | [the mixer's reply][mixer] | [step.zig][step] |
| spec:library/finding-a-track#back | A keyboard | ESCAPE | Built | [its keys][keyboard] | [step.zig][step]; [controls_test.zig][far] |
| spec:library/finding-a-track#to-devices | BACK | kept up for 1 s, with the browser up | Built | [the mixer's reply][mixer] | [step.zig][step]; [browser.zig][navigator]; its time, Core's `src/ui/model.zig` |
| spec:library/finding-a-track#to-devices | A keyboard | ESCAPE kept up for 1 s, with the browser up | Built | [its keys][keyboard] | [controls_test.zig][system]; its time, Core's `src/ui/model.zig` |
| spec:library/finding-a-track#to-the-decks | SHIFT + BACK | a press with SHIFT down | Built | [the mixer's reply][mixer] | [step.zig][step] |
| spec:library/finding-a-track#by-text | BROWSE | kept up for 1 s | Proposed | [the mixer's reply][mixer] | |
| spec:library/finding-a-track#to-a-device | USB1 | a press | Built | [the mixer's reply][mixer] | [step.zig][step]; [browser.zig][navigator] |
| spec:library/finding-a-track#to-a-device | USB2 | a press | Built | [the mixer's reply][mixer] | [step.zig][step]; [browser.zig][navigator] |
| spec:library/finding-a-track#to-a-device | LINK | a press | Proposed | [the mixer's reply][mixer] | |
| Categories, jumps and a track's details: the details | INFO | a press, on a track | Proposed | [the mixer's reply][mixer] | |
| Categories, jumps and a track's details: the details of a deck's track | INFO | a press, with the decks in sight | Proposed | [the mixer's reply][mixer] | |
| Categories, jumps and a track's details: a screenful of rows at a time | SHIFT + The selector | turned with SHIFT down, with the browser up | Built | [the mixer's reply][mixer] | [step.zig][step] |
| Categories, jumps and a track's details: to the cells that narrow the list, and back | TRACK FILTER | a press, with the browser up | Proposed | [the mixer's reply][mixer] | |
| Categories, jumps and a track's details: what narrows the list, cleared | TRACK FILTER | kept up for 1 s | Proposed | [the mixer's reply][mixer] | |
| Profiles: a drive's page put up | INFO | a press, on a drive's row | Proposed | [the mixer's reply][mixer] | |
| Profiles: a drive's page put up | The browser | a touch on `MORE`, on the drive's row | Proposed | [a touch][touch] | |
| Prepare playlists: a drive's shown | SHIFT + USB1 | a press with SHIFT down | Proposed | [the mixer's reply][mixer] | |
| Prepare playlists: a drive's shown | SHIFT + USB2 | a press with SHIFT down | Proposed | [the mixer's reply][mixer] | |
| Prepare playlists: the chosen profile's shown | TAG LIST | a press | Proposed | [the mixer's reply][mixer] | |
| Prepare playlists: a track added, or a list's tracks | TAG TRACK | a press, with the browser up | Proposed | [the mixer's reply][mixer] | |
| Prepare playlists: the track of the deck last loaded, added | TAG TRACK | a press, with the decks in sight | Proposed | [the mixer's reply][mixer] | |
| Prepare playlists: a track taken out | TAG TRACK | kept up for 1 s, in the prepare playlist | Proposed | [the mixer's reply][mixer] | |
| Profiles: a drive chosen | The browser | a touch on `USE`, on the drive's row | Proposed | [a touch][touch] | |
| spec:library/views-and-selection#turn | The selector | turned, with the menu or the browser up | Built | [the mixer's reply][mixer] | [step.zig][step] |
| spec:library/views-and-selection#press | The selector | pushed | Built | [the mixer's reply][mixer] | [step.zig][step]; Core's `src/ui/model.zig` |
| spec:library/views-and-selection#move-way | A pointing device | moved: a step to the next thing that way | Built | [its reports][pointing] | [step.zig][step]; [controls_test.zig][far] |
| spec:library/views-and-selection#turn | A pointing device | its wheel turned, as the selector, with the menu or the browser up | Built | [its reports][pointing] | [step.zig][step]; Core's `src/ui/model.zig` |
| spec:library/views-and-selection#press | A pointing device | its left button | Built | [its reports][pointing] | [step.zig][step]; [controls_test.zig][far] |
| spec:library/views-and-selection#section-next | A pointing device | its right button: the next. Kept down and moved sideways, one step that way | Built | [its reports][pointing] | [step.zig][step]; [controls_test.zig][far] |
| spec:library/views-and-selection#view-named | BROWSE | a press: the browser | Built | [the mixer's reply][mixer] | [controls_test.zig][far] |
| spec:library/views-and-selection#view-named | MENU | a press: the settings menu | Built | [the mixer's reply][mixer] | [controls_test.zig][far] |
| spec:library/views-and-selection#touch | The browser | a touch on a row or a button | Built | [a touch][touch] | [step.zig][step] |
| spec:library/views-and-selection#touch | The settings menu | a touch on a tab or a row | Built | [a touch][touch] | [step.zig][step] |
| spec:library/views-and-selection#view-named | A keyboard | F1 the settings menu, F2 the browser | Built | [its keys][keyboard] | [step.zig][step]; [controls_test.zig][far] |
| spec:library/views-and-selection#move-way | A keyboard | an arrow | Built | [its keys][keyboard] | [step.zig][step]; [controls_test.zig][far] |
| spec:library/views-and-selection#place-next | A keyboard | TAB; with SHIFT the one before | Built | [its keys][keyboard] | [step.zig][step]; [controls_test.zig][far] |
| spec:library/views-and-selection#page | A keyboard | PAGE DOWN, PAGE UP | Built | [its keys][keyboard] | [step.zig][step]; [controls_test.zig][far] |
| spec:library/views-and-selection#press | A keyboard | ENTER or SPACE | Built | [its keys][keyboard] | [step.zig][step]; [controls_test.zig][far] |
| spec:library/views-and-selection#section-next | A keyboard | CTRL and PAGE DOWN, or PAGE UP | Built | [its keys][keyboard] | [step.zig][step]; [controls_test.zig][far] |
| spec:library/views-and-selection#view-next | A keyboard | CTRL and TAB; with SHIFT the one before | Built | [its keys][keyboard] | [step.zig][step]; [controls_test.zig][far] |
| spec:library/views-and-selection#home | SHIFT + BACK | a press with SHIFT down | Built | [the mixer's reply][mixer] | [step.zig][step] |
| spec:library/views-and-selection#home | A keyboard | HOME, or SHIFT and ESCAPE | Built | [its keys][keyboard] | [step.zig][step]; [controls_test.zig][far] |
| spec:library/views-and-selection#back | BACK | a press | Built | [the mixer's reply][mixer] | [step.zig][step]; Core's `src/ui/model.zig` |
| spec:library/views-and-selection#back | A keyboard | ESCAPE | Built | [its keys][keyboard] | [step.zig][step]; [controls_test.zig][far] |

## Indications

| Reaches | Shown by | Says | Status | Carried by | Held by |
|---|---|---|---|---|---|
| spec:library/finding-a-track#shows-open | BROWSE's light | lit | Built | [a line of the SoC][lines] | [lights/root.zig][lights] |
| spec:library/finding-a-track#shows-place | The browser | the path, cut to 64 bytes | Built | [the screen][browser] | Core's `src/scene/browser.zig` |
| spec:library/finding-a-track#shows-rows | The browser | the rows: a name, and `DIR` or `FILE`; of a device, `EMPTY`, `EJECT` or `EJECTED`, `PRESENT` or `NO SERVER` | Built | [the screen][browser] | Core's `src/scene/browser.zig` |
| spec:library/finding-a-track#shows-chosen | The browser | the chosen row marked | Built | [the screen][browser] | Core's `src/scene/browser.zig` |
| spec:library/finding-a-track#shows-how-far | The browser | `33-64 OF 900` and `2 NOT SHOWN`, at the path's end | Built | [the screen][browser] | Core's `src/scene/browser.zig` |
| spec:library/finding-a-track#shows-why-none | The browser | a message in the rows' place | Built | [the screen][browser] | Core's `src/scene/browser.zig` |
| spec:library/views-and-selection#shows-selection | The browser | a mark round it | Built | [the screen][mark] | Core's `src/scene/screen.zig` |
| spec:library/views-and-selection#shows-selection | The settings menu | a mark round it | Built | [the screen][mark] | Core's `src/scene/screen.zig` |
| spec:library/views-and-selection#shows-selection | The decks | a mark round it | Built | [the screen][mark] | Core's `src/scene/screen.zig` |
| spec:library/views-and-selection#shows-selection | A deck's panel | a mark round it | Built | [the screen][mark] | Core's `src/scene/screen.zig` |
| spec:library/views-and-selection#shows-selection | The pairing box | a mark round it | Built | [the screen][mark] | Core's `src/scene/screen.zig` |
| spec:library/views-and-selection#shows-selection | The question box | a mark round it | Proposed | the design's elements.md | |
| spec:library/views-and-selection#shows-view | The browser | itself, over the decks | Built | [the screen][browser] | Core's `src/scene/browser.zig` |
| spec:library/views-and-selection#shows-view | The settings menu | itself, over the decks | Built | [the screen][menu] | Core's `src/scene/menu.zig` |
| spec:library/views-and-selection#shows-section | The settings menu | its open tab, marked | Built | [the screen][menu] | Core's `src/scene/menu.zig` |
| spec:library/finding-a-track#shows-device | USB1's light | lit while the browser shows that drive | Built | [a line of the SoC][lines] | [lights/root.zig][lights] |
| spec:library/finding-a-track#shows-device | USB2's light | lit while the browser shows that drive | Built | [a line of the SoC][lines] | [lights/root.zig][lights] |
| Categories, jumps and a track's details: that details are shown | INFO's light | lit | Proposed | [a line of the SoC][lines] | |
| spec:deck/load#shows-can-load | LOAD 1's light | lit while the row chosen is a track; else dark | Built | [a line of the SoC][lines] | [lights/root.zig][lights] |
| spec:deck/load#shows-can-load | LOAD 2's light | lit while the row chosen is a track; else dark | Built | [a line of the SoC][lines] | [lights/root.zig][lights] |
| spec:deck/load#shows-loading | LOAD 1's light | blinks while the left deck loads | Built | [a line of the SoC][lines] | [lights/root.zig][lights] |
| spec:deck/load#shows-loading | LOAD 2's light | blinks while the right deck loads | Built | [a line of the SoC][lines] | [lights/root.zig][lights] |
| Prepare playlists: that one is shown | TAG LIST's light | lit | Proposed | [a line of the SoC][lines] | |

## Not on this target

| Definition | Why |
|---|---|
| A track | proposed: the browser shows a file by its name |
| Lists | proposed: the browser lists folders alone |
| What a device holds | not built |
| A rating changed on a player | not in the first release |
| A playlist made on a player | not in the first release |
| spec:library/finding-a-track#order | a desktop's: a folder has one order |
| spec:library/finding-a-track#shows-order | the same |
| spec:library/finding-a-track#shows-file-place | the same: the path says it |
| spec:library/scan#add-folder | a desktop's: a player reads the folder it is shown |
| spec:library/scan#take-folder | the same |
| spec:library/scan#read-new | a desktop's: a player reads the folder it is shown |
| spec:library/scan#read-all | a desktop's: a player reads the folder it is shown |
| spec:library/scan#stop | a desktop's: a player reads the folder it is shown |
| spec:library/scan#shows-scanning | a desktop's: a player reads the folder it is shown |
| spec:library/scan#shows-how-many | a desktop's: a player reads the folder it is shown |
| spec:library/scan#shows-outcome | a desktop's: a player reads the folder it is shown |
| The history | proposed: a play is counted, and no screen lists them |
| The history changed by hand | not built |

## Undefined

| Name | What is known | Carried by |
|---|---|---|
| SHORTCUT | a key. It does nothing in the first release | [the mixer's reply][mixer] |
| The selector's light | lit while the unit's lights are. It says no state, and is to say none | [a line of the SoC][lines] |

## The target's numbers

| Name | Value | Unit |
|---|---|---|
| A page of a folder | 32 | names |
| The rows in sight | 8 | rows |
| How long BACK is kept up for the devices (Core's `constants.ui.back_hold_ms`) | 1,000 | ms |

[mixer]: ../components/deck/spec/links.md#read-56-bytes
[lines]: ../components/deck/spec/links.md#who-drives-which-light
[touch]: ../components/deck/spec/screen.md#a-touch-in-order
[browser]: ../components/deck/spec/screen.md#the-file-browser
[menu]: ../components/deck/spec/screen.md#the-settings-menu
[mark]: ../components/deck/spec/screen.md#the-frame
[pointing]: ../components/deck/spec/controls.md#a-pointing-devices-reports
[keyboard]: ../components/deck/spec/links.md#a-keyboard
[step]: ../../src/deck/control/step.zig
[navigator]: ../../src/deck/disk/browser.zig
[lights]: ../../src/deck/lights/root.zig
[far]: ../../tests/machine/far/controls_test.zig
[system]: ../../tests/system/deck/controls_test.zig
