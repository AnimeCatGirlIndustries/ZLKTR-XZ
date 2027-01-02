# Power, start and what the unit says of itself

[The panel](README.md) lists the controls, and says what a row's Status is.

## Actions

| Reaches | Control | Gesture | Status | Carried by | Held by |
|---|---|---|---|---|---|
| spec:system/what-the-unit-starts#turn-on | The power switch | turned on | The hardware's | the erp controller, which gives the supply | |
| spec:system/what-the-unit-starts#turn-off | The power switch | turned off, which ends the run and then the supply | Built | [the erp controller's reply][erp], to the kernel's driver, and [the supervisor][supervisor] | [loop.zig][stop] |
| spec:system/standby#rest | SHIFT + REC/WAKE | a press with either deck's SHIFT down and no deck playing | Built | [the erp controller's reply][erp] | [controls_test.zig][far]; no deck playing, [machine/root.zig][machine] |
| spec:system/standby#wake | REC/WAKE | a press, in standby | The hardware's | the erp controller, the one part that is awake | |

## Indications

| Reaches | Shown by | Says | Status | Carried by | Held by |
|---|---|---|---|---|---|
| spec:system/standby#shows-standby | REC/WAKE's light | lit in standby; dark while the program runs | The hardware's | the erp controller | |
| Update and maintenance: how far a write is, and how it ended | The progress of a write | the step, its share, and then its end. A program of its own shows it, never the player | Proposed | [the maintenance program][maintenance] | |
| spec:system/what-the-unit-starts#shows-starting | The loader's picture | plain magenta, until the player's first picture | Built | the loader: ZLKTR-UBoot's `docs/display.md` | ZLKTR-UBoot's `tests/test_display.py` and `xzboot/diagnostic.py` |
| spec:system/what-the-unit-starts#shows-what-runs | The settings menu | INFO's `BUILD`, `KERNEL` and `BOOT LOADER` | Built | [the screen][menu] | [screen_model.zig][rows] |

## Not on this target

| Definition | Why |
|---|---|
| spec:system/standby#shows-refused | not built: a refusal is a line in the log alone |
| spec:system/standby#shows-kept-awake | a desktop's |
| Auto standby and the screen saver | not built. The screen saver is not in the first release |
| Recording | not in the first release: REC/WAKE pressed alone does nothing |
| Language and the touch screen's calibration | not in the first release: one language, and one unit's measured calibration |

## Undefined

| Name | What is known | Carried by |
|---|---|---|
| TRACK MARK | a key. It does nothing in the first release: nothing here records | [the erp controller's reply][erp] |

## The target's numbers

None.

[erp]: ../components/deck/spec/links.md#read-36-bytes
[menu]: ../components/deck/spec/screen.md#the-settings-menu
[rows]: ../../src/deck/threads/screen_model.zig
[maintenance]: ../components/maintenance/spec/README.md
[machine]: ../../src/deck/machine/root.zig
[supervisor]: ../components/supervisor/spec/README.md#how-a-run-ends
[stop]: ../../src/supervisor/loop.zig
[far]: ../../tests/machine/far/controls_test.zig
