# A drive

The two USB sockets, what is set and kept on a drive, and letting a drive go.
[The panel](README.md) lists the controls, and says what a row's Status is.

## Actions

| Reaches | Control | Gesture | Status | Carried by | Held by |
|---|---|---|---|---|---|
| Layout: a drive read | The USB 1 and USB 2 sockets | a drive plugged | Built | [the drives][drives] | [disk_test.zig][disk] |
| Eject: a drive let go in order | The browser | a touch on `EJECT`, on the drive's row | Built | [a touch][touch] | [step.zig][step] |
| Eject: a drive let go in order | USB1 STOP | kept up for 2 s | Built | [the erp controller's reply][erp] | [step.zig][step] |
| Eject: a drive let go in order | USB2 STOP | kept up for 2 s | Built | [the erp controller's reply][erp] | [step.zig][step] |
| Eject: a drive pulled | The USB 1 and USB 2 sockets | a drive pulled | Built | [the drives][drives] | [disk_test.zig][disk] |
| Settings: the menu put up, or taken down | MENU | a press | Built | [the mixer's reply][mixer] | [controls_test.zig][far]; taken down, [step.zig][step] |
| Settings: along the rows of a tab | The selector | turned, with the menu up | Built | [the mixer's reply][mixer] | [step.zig][step] |
| Settings: another tab | The settings menu | a touch on the tab | Built | [a touch][touch] | [step.zig][step] |
| Settings: one stepped to its next value | The settings menu | a touch on its row | Built | [a touch][touch] | [step.zig][step] |
| Brightness: the display's | The settings menu | a slider dragged | Proposed | [a touch][touch] | |
| Brightness: a jog's display's, the lights' | The settings menu | a touch on its row | Proposed | [a touch][touch] | |

## Indications

| Reaches | Shown by | Says | Status | Carried by | Held by |
|---|---|---|---|---|---|
| Settings: that the menu is up | MENU's light | lit | Built | [a line of the SoC][lines] | [lights/root.zig][lights] |
| Settings: what each is | The settings menu | its row's value | Built | [the screen][menu] | [screen_model.zig][rows] |
| Layout: how a socket's drive stands, and why it was refused | The settings menu | INFO's `USB 1` and `USB 2` | Built | [the screen][menu] | [screen_model.zig][rows] |
| Eject: whether a drive is there, and may be pulled | The browser | `EJECT`, `EJECTED` or `EMPTY` at the end of its row | Built | [the screen][browser] | Core's `src/scene/browser.zig` |
| Eject: whether USB 1's drive is in use | USB1 STOP's light | lit while it is in use, blinking while it is let go, dark when it may be pulled | Built | [the erp controller's state][erp lights] | [lights/root.zig][lights] |
| Eject: whether USB 2's drive is in use | USB2 STOP's light | lit while it is in use, blinking while it is let go, dark when it may be pulled | Built | [the erp controller's state][erp lights] | [lights/root.zig][lights] |

## Not on this target

| Definition | Why |
|---|---|
| The look's file | proposed: the built-in look is the only one |
| Settings carried from another unit | not built |

## Undefined

None.

## The target's numbers

| Name | Value | Unit |
|---|---|---|
| How long after the last change the settings are written | 5,000 | ms |
| How long USB1 STOP and USB2 STOP are kept up to eject (Core's `constants.ui.eject_hold_ms`) | 2,000 | ms |
| The blink of a USB STOP light while its drive is let go, lit and then out | 250 | ms |

[drives]: ../components/deck/spec/library.md#managing-a-drive
[erp]: ../components/deck/spec/links.md#read-36-bytes
[erp lights]: ../components/deck/spec/links.md#the-erp-controllers-lights
[mixer]: ../components/deck/spec/links.md#read-56-bytes
[lines]: ../components/deck/spec/links.md#who-drives-which-light
[touch]: ../components/deck/spec/screen.md#a-touch-in-order
[menu]: ../components/deck/spec/screen.md#the-settings-menu
[browser]: ../components/deck/spec/screen.md#the-file-browser
[step]: ../../src/deck/control/step.zig
[lights]: ../../src/deck/lights/root.zig
[rows]: ../../src/deck/threads/screen_model.zig
[far]: ../../tests/machine/far/controls_test.zig
[disk]: ../../tests/machine/drive/disk_test.zig
