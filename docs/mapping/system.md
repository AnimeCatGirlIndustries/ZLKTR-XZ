# Power, start and what the unit says of itself

[The panel](README.md) lists the controls, and says what a row's Status is.

## Actions

| Reaches | Control | Gesture | Status | Carried by | Held by |
|---|---|---|---|---|---|
| What the unit starts | The power switch | turned on; turned off, which ends the run and then the supply | The hardware's | [the erp controller's reply][erp], to the kernel's driver | |
| Standby and waking: into standby | SHIFT + REC/WAKE | a press with either deck's SHIFT down and no deck playing | Built | [the erp controller's reply][erp] | [controls_test.zig][far]; no deck playing, [machine/root.zig][machine] |
| Standby and waking: woken | REC/WAKE | a press, in standby | The hardware's | the erp controller, the one part that is awake | |

## Indications

| Reaches | Shown by | Says | Status | Carried by | Held by |
|---|---|---|---|---|---|
| Standby and waking: that the unit is in standby | REC/WAKE's light | lit in standby; dark while the program runs | The hardware's | the erp controller | |
| Update and maintenance: how far a write is, and how it ended | The progress of a write | the step, its share, and then its end. A program of its own shows it, never the player | Proposed | [the maintenance program][maintenance] | |
| What the unit starts: what runs | The settings menu | INFO's `BUILD`, `KERNEL` and `BOOT LOADER` | Built | [the screen][menu] | [screen_model.zig][rows] |

## Not on this target

| Definition | Why |
|---|---|
| Auto standby and the screen saver | not built |
| Recording | not built: REC/WAKE pressed alone does nothing |
| Language and the touch screen's calibration | not built: one language, and one unit's measured calibration |

## Undefined

| Name | What is known | Carried by |
|---|---|---|
| TRACK MARK | a key that marks a recording, and nothing here records | [the erp controller's reply][erp] |

## The target's numbers

None.

[erp]: ../components/deck/spec/links.md#read-36-bytes
[menu]: ../components/deck/spec/screen.md#the-settings-menu
[rows]: ../../src/deck/threads/screen_model.zig
[maintenance]: ../components/maintenance/spec/README.md
[machine]: ../../src/deck/machine/root.zig
[far]: ../../tests/machine/far/controls_test.zig
