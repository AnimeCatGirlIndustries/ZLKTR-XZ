# The unit and a desktop

Finding a desktop on the network, and being known to it. [The panel](README.md)
lists the controls, and says what a row's Status is.

## Actions

| Reaches | Control | Gesture | Status | Carried by | Held by |
|---|---|---|---|---|---|
| Discovery: on the network | The LINK sockets | a cable to the network a desktop is on | Built | [the network][net] | [net_test.zig][net test] |
| spec:link/pairing#ask-code | The settings menu | a touch on SYSTEM's `PAIR` | Built | [a touch][touch] | [controls_test.zig][controls] |
| spec:link/pairing#cancel-code | The pairing box | a touch on `CANCEL` | Built | [a touch][touch] | [controls_test.zig][controls] |
| Access by a drive: asked for | The USB 1 and USB 2 sockets | a drive plugged that is tied to a desktop | Proposed | [the drives][drives] | |
| Access by a drive: a drive tied, asked for again, shown, untied | The browser | a row of the drive's page, and `OPEN` | Proposed | [a touch][touch] | |
| Access by a drive: a tie ended, answered | The question box | a touch on `UNTIE` or `CANCEL` | Proposed | [a touch][touch] | |

## Indications

| Reaches | Shown by | Says | Status | Carried by | Held by |
|---|---|---|---|---|---|
| spec:link/who-talks#shows-connected | The browser | whether a desktop is there: `PRESENT` or `NO SERVER` at the end of its row | Built | [the screen][browser] | Core's `src/scene/browser.zig` |
| spec:link/who-talks#shows-connected | The settings menu | which desktop, and whether it is connected or being reached: NETWORK's rows | Built | [the screen][menu] | [screen_model.zig][rows] |
| spec:link/who-talks#shows-not-serving | The settings menu | `NOT SERVING`, beside SYSTEM's `PAIR` and INFO's `PEER` | Built | [the screen][menu] | [screen_model.zig][rows] |
| spec:link/pairing#shows-code | The pairing box | six digits, the time and the tries left | Built | [the screen][pairing] | Core's `src/scene/pairing.zig` |
| spec:link/pairing#shows-end | The pairing box | how the code ended, for 3 s | Built | [the screen][pairing] | Core's `src/scene/pairing.zig` |
| Access by a drive: how the drive's tie stands | The browser | the second line of the drive's row | Proposed | [the screen][browser] | |
| Access by a drive: what ending a tie means | The question box | its words | Proposed | the design's question.md | |
| spec:link/pairing#shows-paired | The settings menu | INFO's `PEER` | Built | [the screen][menu] | [screen_model.zig][rows] |

## Not on this target

| Definition | Why |
|---|---|
| spec:link/pairing#give-code | a desktop's: a player types no code |
| spec:link/pairing#give-up | the same |
| spec:link/pairing#shows-why-not | the same |
| spec:link/who-talks#stop-serving | a desktop's |
| spec:link/who-talks#tell-each | a desktop's |
| spec:link/who-talks#shows-clients | a desktop's: a player says nothing of who connects to it |
| spec:link/who-talks#shows-messages | a desktop's |
| Accounts and venues | proposed |
| Libraries kept alike | proposed |
| Linked players | not in the first release: LINK is the key of a desktop's folders here |
| Control mode | not in the first release: the decks' controls play the unit's own decks |

## Undefined

| Name | What is known | Carried by |
|---|---|---|
| rekordbox | a key. It does nothing in the first release | [the mixer's reply][mixer] |
| rekordbox's light | dark, and stays so | [a line of the SoC][lines] |
| MIDI's light | dark, and stays so. No key that goes with it reaches the program | [a line of the SoC][lines] |

## The target's numbers

| Name | Value | Unit |
|---|---|---|
| How long the pairing box says why a code ended | 3,000 | ms |

[net]: ../components/deck/spec/net.md
[drives]: ../components/deck/spec/library.md#managing-a-drive
[mixer]: ../components/deck/spec/links.md#read-56-bytes
[lines]: ../components/deck/spec/links.md#who-drives-which-light
[touch]: ../components/deck/spec/screen.md#a-touch-in-order
[menu]: ../components/deck/spec/screen.md#the-settings-menu
[browser]: ../components/deck/spec/screen.md#the-file-browser
[pairing]: ../components/deck/spec/screen.md#the-pairing-box
[rows]: ../../src/deck/threads/screen_model.zig
[controls]: ../../tests/system/deck/controls_test.zig
[net test]: ../../tests/system/deck/net_test.zig
