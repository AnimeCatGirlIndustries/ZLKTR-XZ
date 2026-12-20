# Proposed: the surface, one API for what a hand does and what is shown

Not built, and not agreed: a plan for the owner to read. Nothing here changes what the unit
does; it changes where the code that does it lives and how its parts meet. It covers the
controls ([controls.md](controls.md)), the links' lights and frames ([links.md](links.md),
[jog-display.md](jog-display.md)), the machine's standby ([machine.md](machine.md)) and the
screen's model ([screen.md](screen.md)), and core's `control` and `scene`.

## What is wrong today

Everything a hand does goes through one pure function (`control/step.zig`) and everything
shown comes from what the controls thread publishes (`threads/Controls.zig`). That stays.
The defects are where it meets the rest:

| | Defect | Where |
|---|---|---|
| 1 | The step's input is the XDJ-XZ's byte map: `Input.control` is `control_map.Change`. A new key is a `Control` case, a row a deck written by hand (the right deck's the left's byte plus 12), tests that count the map's rows by hand, a list of keys in `Controls.takenByMachine`, and the far test's own lists: its name in at least five places | `links/control_map.zig`, `control/step.zig`, `threads/Controls.zig`, `tests/machine/far/controls_test.zig` |
| 2 | The step is one function over five concerns (a deck's controls, loads, navigation and the touch's routing, the settings, pairing) with one `State` | `control/step.zig` |
| 3 | What is shown has no one model. The screen reads `Controls.Said`, which holds the view, the machine's state and counts together; a jog's display takes its levels as positional parameters of `jog_display.frame` (one more level changed the thread, the measuring program and six test files); "dark" is a boolean handed separately to the draw thread and the jogs | `threads/Controls.zig`, `threads/Draw.zig`, `threads/screen_model.zig`, `links/jog_display.zig` |
| 4 | Link types stand as the settings' types: `mixer_frame.Settings` and `jog_display.Mode` are held by the step, `deck.conf`'s value and the screen's model, though core's settings table owns their meaning | `control/step.zig`, `disk/preferences.zig`, `threads/screen_model.zig` |
| 5 | A touch is hit-tested in two places: core's `scene.targets`, and `control/menu.zig` for the menu's tabs and cells | `control/menu.zig`, `control/step.zig` |
| 6 | The lights have no model: each jog's four key lights are worked out in `control/jog_view.zig` with their times kept in the thread's value in milliseconds, while the screen's blink counts refreshes. No GPIO key light, no pad, no deck key's light and no standby light is driven | `control/jog_view.zig`, `threads/Controls.zig` |
| 7 | Copies kept by hand: the trace's lines and the replay's reader restate core's `Surface` and `Command`; each published value is read by its own block of "generation seen, read, keep" | `app/trace.zig`, `engine/report.zig`, `tools/jog-replay/replay.zig`, `threads/Controls.zig` `viewJogs`, `threads/Draw.zig` |
| 8 | No test checks a light, though the emulator says each jog's lights, ring and backlight and the power controller's standby light. The far tests make a key's reply from the program's own map, so a wrong row passes | `tools/emu_test.zig`, `tests/machine/far/controls_test.zig` |
| 9 | The browser's page is copied by value into the step's state and onto the controls thread's stack, and its rows are restated three times between core's listing, the navigator and the scene | `control/step.zig` `State.listing`, `threads/Controls.zig` `look`, `threads/screen_model.zig` |

The desktop has no deck's screen or controls yet and imports none of core's `scene`,
`draw`, `control` or `deck`: there is one implementation to shape, and no second to move.

## The shape proposed

Three seams, each one type that every module on its side uses.

| Seam | Is | In core | Stays here |
|---|---|---|---|
| In | a controller's vocabulary: a control is a key, an absolute or an encoder, a deck's or the machine's, with its kind known at compile time; a touch is a typed hit (a target, a row, a row's action, a tab, a cell) from one function of `scene.targets`. A place is kept for text, built by nobody until the library's search has a spec | `control`: the vocabulary; `scene.targets`: every hit | `links/control_map.zig`, the only file with bytes: the right deck's rows made from the left's, the counts derived |
| Middle | the step, as sub-steps under the one `step`, each with its part of `State` and its tests: a deck's controls, loads, navigation, settings. Settings are held as core's settings values. Navigation holds a page's generation, selection and scroll, never the page | the deck's controls' rules (SHIFT, the pads with their modes and beats, the holds, the loop keys, the slider, the knob): what the board's "Controls: what a control means" already names | loads, the thread, the touch device, the adapters |
| Out | one published view of the surface (each deck's state as shown, its pad mode, SLIP, the overlay; the menu, the browser, QUANTIZE, the settings; the machine's state, standby among them), and three pure projections of it: the screen (core's `scene`), a jog's face (one value in place of positional parameters), the lights (a named light is off, on or blinking with its period, the time handed in) | `scene` (is); the lights' patterns ([links.md](links.md), "Where the line falls with zlktr-core") | each light's route: a jog's byte 6, a GPIO LED, the power controller's fields, the standby light; the frames; the writes |

The navigation's page is an interface a plain listing and a library's list both fill: a
generation, a state carrying the fault itself, a count where known, whether there is a page
before and after, and for each row a kind, a name, a token handed back for enter or LOAD,
columns a track fills, and the actions it offers. Its row type, the navigator's move to core
and the drive's states' words are the disk and library line's; this side keeps today's
`disk.browser.View` behind one adapter until that lands.

## The steps

Each lands by itself with every test passing. Phase 1 changes no behaviour.

| Phase | Step | Where |
|---|---|---|
| 0 | this document read by the owner; the stale text below corrected | documents |
| 1.1 | the map's rows for the right deck made from the left's; each `Control` its kind; `takenByMachine` and the tests' counts derived from the map | here |
| 1.2 | the step split into its sub-steps, `State` in parts | here |
| 1.3 | the settings held as core's values; `mixer_frame.of` and the jog's mode take them; the step, `preferences` and the screen's model import no link type | here |
| 1.4 | the menu's tabs' and cells' boxes into core's `scene.targets`; one hit function; the step takes hits | core, then here |
| 1.5 | one reader for a published value (generation seen, read, kept) in place of each hand-written block; the jogs' displays a module of their own that the thread calls; `jog_display.frame` takes one value | here |
| 1.6 | `Controls.Said` as three: the view, the machine's state, the counts | here |
| 2 | the deck's controls' sub-step to core on the vocabulary, as a plan on a branch of core first | core, then here |
| 3 | the lights: the patterns in core; the router here (the jog's byte, the GPIO LEDs through `os`, the power controller's fields, the standby light); the runner reading the emulator's lights | core, here |
| 4 | standby as a state of the view; the standby light; an idle time from the mixer's idle flag; the jogs' screen saver; the brightnesses as rows of core's settings table | here, core's settings |
| 5 | the trace's lines and the replay's reader made from core's `Surface` and `Command`; the far tests' key bytes made apart from the map; the desktop drawing the scene from the same view | here, the desktop |

## What was found on the way

- The kernel's link spec gives the power controller's lights as a call that takes both decks'
  light blocks and the standby light (xz-linux `xz/docs/mculink/spec/README.md`,
  `MCULINK_IOC_POWER_SET`). This program still asks only the outputs call, and
  [links.md](links.md) and [controls.md](controls.md) say the lights wait on the kernel's next
  key. Whether the locked kernel build carries the call is not checked: phase 3's first step.
- Which byte of a light block is which pad's or key's light, and the standby light itself,
  are not charted on the unit ([links.md](links.md), "What only a sitting at the unit can
  chart"). The jogs' lights, the GPIO key lights and the standby light do not wait on that;
  the pads do.
- For phase 4, by the kernel's link spec: the mixer's reply's idle flag is the stock host's
  leave for its automatic standby and its screen saver, and a jog's frame has a screen-saver
  bit. The stock time before either is recorded nowhere.

Text that no longer says what the code does, to correct in phase 0:

| Document | Says | Is |
|---|---|---|
| [controls.md](controls.md), "Open" | "Standby and wake are not built" | built ("Standby and wake", above it) |
| [links.md](links.md), "Open" | "No light is driven by the program"; "The mixer's settings are written as recorded; the program sets none of them" | each jog's four lights are driven; seven settings are set |
| `docs/architecture.md`, section 6 | the outputs held 10 s from the kernel's start; the power and panel links read; the program driving no light; a 5 by 7 face; LOAD taking a stick's first file | the release on state ([machine.md](machine.md)); no panel link; the jogs' lights; Spleen 8x16; the browser |

## Open

For the owner:

- Whether the plan goes ahead as written, and whether phase 1 starts before he has read the
  later phases.
- Phase 3 moves the lights onto the power controller's fields call, which replaces the
  outputs call: the path that asks the mute's release. Proposed: last in that phase, checked
  on the emulator, and on the unit only on his word.
- A sitting at the unit to chart the power controller's light blocks and the standby light,
  each field set alone and watched.
- The time before an automatic standby and a screen saver, and whether either is wanted.

For whoever takes this up:

- Nothing is built and no board line is taken. The lines it would hold are "Controls and
  power", "Links: LEDs, mixer, jog display" and "Screen".
- The cue and loop line writes in the same files (its next piece is reverse: a key and a
  command): a new key is cheapest after step 1.1, a new command after phase 5's trace step.
  It has said it tells this line before it cuts a branch there.
- The disk and library line owns the browser's behaviour, its page's row type and the
  navigator; this line owns how a control or a touch reaches it and the published view's
  shape. Agreed between the two.
- The tests a change here must keep: the pure tests beside `control/`, `links/` and
  `threads/screen_model.zig`; `tests/system/deck/controls_test.zig` and `net_test.zig`
  (both make a `Controls` by hand, so its `init` and `Said` move both); the areas `links`,
  `far` and `display`, unheld.
