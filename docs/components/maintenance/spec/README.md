# maintenance

**In part built.** The program runs and writes nothing yet: [what is built](#what-is-built) says
what there is, and the rest of this page is the plan. It is the program the recovery system runs
on the unit's screen: a menu for everything that interrupts playing and has to follow a sequence.
It updates the unit from a stick, follows an update across its restarts, formats the NAND's
volumes and a USB drive, backs a region up, and restarts the unit. It is built as the deck
is: the [supervisor](../../supervisor/spec/README.md) is PID 1, and its plan names one
program.

This document is the program's own contract. What it rests on is specified elsewhere, and
much of that is planned as well:

| Part | Its home | There today |
|---|---|---|
| The tools that write the flash, their lock and progress file, the go, the saves, the steps of an update, the word a restart leaves | ZLKTR-UBoot `docs/flash-tool.md` | the adopted design. Its maintenance menu, its progress file and its word for the next start are in a change to that document that has not landed. The renewal of a progress line every 5 s is agreed for it and not written there |
| The loader's two pictures and the register that holds the word | ZLKTR-UBoot `docs/display.md` | planned |
| One kernel starting the other, what each device is left as, the picture kept when a program goes away, the restart's words | ZLKTR-Linux `xz/docs/kernel/spec/README.md` | there, in the kernel that `kernel.lock` names. Not run on the unit |
| The mixer's replies | ZLKTR-Linux `xz/docs/mculink/spec/mixer.md` | see [the inputs](#the-inputs) |
| The stop and its wait for a tool that holds the unit's lock, a restart with a mode, what a plan does when its program is given up, a program in the recovery plan | [supervisor](../../supervisor/spec/README.md) | all of it |
| The menu, the selection, a box for a yes, `back`, a painter that needs no graphics core | ZLKTR-Core `docs/spec/ui.md`, and `docs/spec/draw.md` for the painter | all of it, and this program calls it. The box is there as "a question", with what is shown while a tool works as "a progress" |
| The image it is part of | [recovery](../../recovery/spec/README.md) | the image; its tools' contracts are in ZLKTR-Tools |

## What is decided

| | |
|---|---|
| Where it runs | in the recovery system only. The deck has one row, which loads recovery and stops. "Back to the player" loads the release. Both are a kexec; a restart through the loader is the other way |
| PID 1 | the supervisor. Its recovery plan has one program |
| Processes | one program: the menu, the order of an operation and the screen. Every write to the unit is a separate tool it starts. With a go to carry out, the display is tried before the tool, which waits for it a bounded time and no longer: no update depends on the screen |
| Code | what is decided (the order of an operation, the go, the progress record) is a library in zlktr-tools with no Core and no device in it. The program is here, in `src/maintenance/`, and takes zlktr-tools at a pinned commit as it takes Core |
| Inputs | the touch screen; keys on the erp link; the browse encoder with its push, MENU and BACK |
| The go | given only in this menu. The deck's row says that a stick has releases or that an update is waiting, and starts recovery |
| Formats | the NAND's, and a USB drive's, which takes a yes of its own that names the drive |
| A USB drive made ready | formatting and initialising one are done here, and the running player does neither. The scan that fills a drive's library runs here or in the application on the Mac, and the running player never scans |
| Sound in the self test | left out for now. It is decided once the quiet stop is proven on the unit |
| A self test | the menu has one: [the self test](#the-self-test) |
| Several starts | a restart leaves one word for the loader, kept in the processor until the power goes. The loader shows the picture that goes with it and hands the word to the kernel, so an update goes on with no input |
| The picture when a program goes away | the kernel keeps the last picture, the display's controller and the backlight until the next program's first frame. A restart or a kexec turns the display off |
| A player that will not stay up | a still picture never stands for good. When the deck program has failed five times in 60 s, the release restarts into this menu, which says so; where that restart cannot be made, the light of the panel is put out |
| The pop at the outputs | a fault to be fixed in the stop, not a property of this design |

## What is built

`src/maintenance/`, one program (`/usr/bin/maintenance` in the recovery image, the recovery
plan's program), over the operation's step in ZLKTR-Tools. It changes nothing on the unit.

| File | Holds |
|---|---|
| `started.zig` | how this kernel came to run, by the loader's words on its command line |
| `screen.zig` | what the rows, the questions and a tool's progress say |
| `Interface.zig` | Core's model with no decks: an input to what it asks, a state to its picture |
| `Hands.zig` | the touch screen, the erp link's keys and what is on USB, as the interface's inputs |
| `Attempt.zig` | the display opened and its first picture shown, on a thread of its own |
| `Follow.zig` | the running tool: started, noted, heard, told to stop, taken in |
| `Program.zig`, `main.zig` | all of it on one ring: what the step says is carried out |

The menu has two tabs. STATUS checks the flash (`zlktr-state`), says how the unit was started and
what each region holds. RESTART has the player, this menu again and the power off, each behind its
box. The player is `zlktr-load --slot a` and then a restart by kexec. Where the release is not
loaded, `zlktr-load --unload` clears what may be in memory, whoever put it there, and the
restart is the loader's. While a tool started elsewhere is at work no restart is asked for: a
load that met one ends as refused, with the reason.

| In `/run` | Is |
|---|---|
| `maintenance.lock` | held by the one copy that runs |
| `maintenance.display` | the mark: there while an attempt at the display has not ended well |
| `maintenance.tool` | the running tool's name, process number and start time |
| `maintenance.progress`, `maintenance.output` | that tool's standard error, which is its progress, and its standard output. Written anew by each tool |

Not built: the mixer's link and with it the encoder, MENU and BACK; the erp's lights put out at a
start; a go; every tool that writes; the self test.

## The processes

```
recovery kernel
└─ supervisor (PID 1, the recovery plan)     mounts, watchdog, restarts, the stop
   ├─ udhcpc, zcip, dropbear, getty          as today
   └─ maintenance  (one process)             the menu, the order of an operation, the screen
      └─ one tool at a time                  every write
```

- The program writes no flash and has no MTD code. Every change to the unit is a run of one
  of the tools, which it starts and watches.
- A tool depends on the program for nothing once it is started: it is in a process group
  of its own, takes the unit's lock itself, and writes its progress to the progress file.
  It is given no pipe: its output and its errors go to files under `/run` that are opened
  before the fork, so a program that is stuck cannot stall it, and one that has ended cannot
  end it by a write no one reads.
- A tool is started by an exec straight after the fork, with nothing allocated and no lock
  taken between the two: the display thread may be stuck in a call at that moment, and a
  child that waited for a lock that thread holds would never reach the tool. The program's
  descriptors are closed at the exec, the card's among them, so a tool never holds the card.
- A tool outlives the program. If the program ends while a tool writes, the tool goes on and
  keeps the unit's lock. The supervisor starts the program again. It finds the lock held,
  opens neither display nor inputs, and waits for the tool's end, which it reads from the
  progress file's last line since it is not that tool's parent. A lock that is free with no
  result in the file means that the tool died. Then it goes on. It starts nothing twice, and
  does not repeat a tool that refused or stopped under this kernel.
- A stop asked of a program whose tool an earlier run started is passed on all the same: the
  note of the run ("A tool that hangs", below) gives its process number and start time. The
  program opens that process, checks the start time of what it opened, and only then signals
  through what it opened: a number that another process has been given meanwhile is never
  signalled.
- A program that fails five times in 60 s is not started again, as any program of a plan.
  In an update that means: a tool that writes finishes, no next step is made, SSH stays, and
  turning the unit off and on goes on from what the chip holds. At the give-up the
  supervisor puts the backlight out and says so in the log
  ([supervisor](../../supervisor/spec/README.md#restarts), "Restarts"), so that the program's
  last picture does not stand as if it were live. While a tool still writes it waits with that
  until the tool has ended, since a screen that goes dark in a write asks a person for the
  switch. It makes no restart into this same menu.
- Of what the supervisor's plan ties to a program, the recovery plan takes the program's
  path, the heartbeat file and its limit (`/run/deck.heartbeat`, 10 s: one file whichever
  program the plan has), the link nodes waited for (the erp's and the mixer's) and the
  `io` group, for the program and its tools. It takes nothing else of what the release plan
  ties to the deck: the NAND's mounts, `/mnt/cache`, the audio interrupt, the check of the
  audio core's isolation, the exit file.
- The supervisor kicks the watchdog for a tool's sake in two places. A stop waits for a tool
  that holds the unit's lock, for at most 85 s, and never signals it: the program does
  ([supervisor](../../supervisor/spec/README.md#how-a-run-ends), "A tool at work"). Outside
  a stop, a hung program that is still there a second after its kill ends the kicks, but not
  while a tool holds that lock ([its watchdog](../../supervisor/spec/README.md#the-watchdog)).
  Else the kicks go by the program's heartbeat as in any plan.
- A tool that hangs is bounded by the program. A tool is to renew its progress line at
  least every 5 s from its work, never from a timer, so a hung tool's line goes stale: that
  is agreed for the tools' contract, which does not hold it yet. When the line has not
  changed for 5 minutes the program passes a stop on to the tool. If the lock is still held
  30 s later, it asks the supervisor for a restart with the mode `maintenance`. The stop
  waits its 85 s for that same tool, so the longest from the last line is 5 minutes, 30 s,
  85 s and the stop's own end. Under a loader that reads the word, the start that follows
  shows the menu and leaves the go alone, so the step is not repeated by itself. That the
  step hung is written to the result without waiting for the write, since a tool most
  likely hangs on the stick, where that write would hang too.
- That bound is for a tool the program started, in this run or an earlier one under this
  kernel. The progress line does not say who started a tool, so the program notes the run it
  starts, by name, process number and start time, in `/run/maintenance.tool`, as soon as the fork
  has given it the number, and removes the note at the tool's end. A tool with no such note
  is another's, the Mac's command over SSH for one. The kernel's list of locks names the
  process that holds the unit's, and one that is not the noted tool is another's, also while
  a tool of this program's runs. The program says that it was started elsewhere, takes no row
  and asks for no restart while it holds the lock, and waits for its end, at a stop too. It
  never signals it: most tools take no stop, and a signal could end one inside a write.
  Whoever started it bounds it.
- A stick is mounted under `/run/stick/`, which the stop lets go of. A tool that mounts a
  volume of the NAND lets it go itself.
- Two threads, and a third while the self test's result is saved to a stick ([how it is
  built](#how-it-is-built)). The main one has one io_uring: the inputs, the tool's end, the
  watch on `/run` that brings the progress file's changes, a timer. It beats every 1,000 ms,
  as the deck does, looks at the unit's lock when the watch fires and at each beat, and
  makes no call on the display's card. The display thread makes those, and nothing else
  ([the display](#the-display)). A picture is painted only when what it shows changed.
- The tools that write are the package's. The menu is the recovery that is installed; at a
  go it loads the recovery that is in the package and starts it with the word `update`, and
  that one carries the update out.

"Under this kernel" means since the kernel that runs was started, by the loader or by a
kexec: `/run` is memory and lasts that long.

## The state: three layers, each with one writer

| Layer | Holds | Where | Lives |
|---|---|---|---|
| The interface | what is on the screen: the menu's tab and the selection, a box, the progress | Core's `ui` parts | memory |
| The operation | what the unit is doing: idle, reading the chip, a plan shown and waiting for the go, a tool running, a restart owed, done, refused, stopped, busy with another's work, in the self test, leaving | a pure step in zlktr-tools: `step(state, input) -> effects` | memory, lost at every start |
| The sequence across starts | which step is next | nothing of the program's: worked out at every start from what the chip holds, the go on the stick, the word on the command line and the restart's note in the saves | the chip, the stick |

The third row is what makes an update over several starts safe: there is no place to lose.

The operation's inputs: what the interface's step left to be done (a row, a yes, a cancel);
a tool's progress line; a tool's end (done; refused, with nothing changed; stopped, with
something changed); the unit's lock seen held or free; a stick in or out; what the start
found (the command line's words, a go, the display's mark, the note of a tool's run); what
became of the display; the backlight found out; the self test begun, asking for a read of
the flash or for its end, and left; a stop asked; the time.

Its effects, a fixed list: start a tool with these arguments; pass a stop on to the running
tool; kill the self test's read; write every light dark; write or remove the go; write the
result; write or remove the display's mark; note the tool's run or remove the note; open the
display; put the backlight out or give it its light; open the inputs; load a kernel; take a
loaded kernel out; ask the supervisor for a restart with a mode, for the start of a loaded
kernel, or for a power-off.

| Rule | |
|---|---|
| Says, never does | the step reads no clock, file or device. One performer carries out each effect and hands back what became of it as an input |
| One tool at a time | the state holds at most one running tool, and no row of the step starts one while it does |
| No write without a go | a tool that writes is started only from the state that a person's go, or a go found at the start, leads to. The plan shown is the tool's own; the program never works out what will be written |
| A restart asked for is the last thing | once it is asked of the supervisor no tool is started: one could take the loaded kernel out again before the stop has ended. Only when the supervisor says that it makes none is the kernel taken out, by the rule below |
| A stop does not tear a write | a stop asked is passed on to the tool, which ends where what it writes is sound (the tools' contract). No input of the menu stops a tool, but for two: a drive's scan ([the menu](#the-menu)) and [the self test](#the-self-test)'s read. The unit's switch does, through the supervisor's stop, and the program does when the tool's line has gone stale |
| What is not reached is undone | a kernel loaded for a restart that is then not made is taken out again |

## One instance

| Of what | Kept by |
|---|---|
| The player or this program | the plan: one kernel runs, and its plan names one program |
| The program | the supervisor starts one, and the program holds a lock of its own. A copy started by hand over SSH that finds it taken says so and ends. The supervised copy is the one whose parent is PID 1, read once as the first thing it does: a copy started by hand has a shell for its parent, and never touches the heartbeat file. One whose shell has gone before that read is not told apart. Finding the lock taken by such a copy, it beats, waits for the lock, and does nothing else. It never ends there: an end would only be started again |
| A change to the unit | the tools' lock. The program never takes it, and sees it without trying it, as the tools' contract says: a watcher that tried the lock would refuse a real writer for that moment |
| An update across restarts | the go, at most one on a stick; and one open set of saves for a unit in each place |

## The display

The recovery kernel has the panel and no GPU, so the CPU paints every picture, in Core's
compiled-in face whatever face a deck is set to. Nothing is read at run time for a picture.
A picture is in the panel's own mode, 800 by 480, XRGB8888 with 3,200 bytes a line.

**A picture stands until the next one.** When a program that shows a picture goes away, by a
stop, a kill or a failure, the kernel keeps its last picture, the display's controller and
the backlight. The next program's first frame in the same mode, format and line length
replaces it by a flip, with no mode set. So this program's last picture stands until a later
run's first frame, and the program makes no call on the card at its end. A restart or a
kexec turns the display off, and the first frame after one is a mode set.

**The screen comes first, and no update depends on it.** With a go to carry out, the program
tries the display, waits for what became of the attempt for at most 3 s, and then starts the
tool whatever it has heard. Where the display works, the screen says that the unit must stay
on before the first write. A call on the card that does not come back, which nothing can
end, holds a write off for 3 s and no longer. Without a go the program tries the display at
its start and waits for nothing.

The calls on the card are the display thread's, so that the main thread waits in none of
them: it beats and goes on, and the 3 s are its own to count. The attempt is the same with
a go and without:

1. The main thread writes the mark, the file `/run/maintenance.display`. If it cannot be
   written, no display is tried.
2. It paints the first picture into memory of the program's own: with a go to carry out or a
   tool running, that the unit is being updated and must stay on; else the menu. Then it
   starts the display thread and goes on with its own work.
3. The display thread opens the card, makes a buffer and maps it, copies that picture into
   it, and makes one commit, that first frame, asking for the flip's event on it. The
   commit is the same call whatever stands on the panel: it names the whole state (the
   mode, the buffer, the controller on) and allows a mode set. The kernel makes a flip of
   it over a standing picture, and a mode set after a restart or a kexec. Each call is made
   once and none is retried. The thread has no painter and no draw list: its work is the
   card's calls and that one copy.
4. When the commit is back, the display thread reads the event without waiting for it,
   hands the main thread what became of the attempt, with the buffer's memory, and ends.
   The main thread copies nothing into the buffer before that.

| What became of it | Then |
|---|---|
| The flip's event is there when the commit is back | the display is in use, whenever the word comes, also after the 3 s; the main thread removes the mark. It opens the inputs at once, or, with a go to carry out or a tool running, when the tool has ended. A backlight it finds out is given the deck's default light, by [the deck's rule](../../deck/spec/machine.md) and its figure (`config.lights.panel`) |
| The commit is back with no event to read | the display is lost. The program makes no other call on the card. The mark stays |
| A call fails | said in the log; no display in this run; the mark is removed |
| A call has not come back | nothing waits for it, and nothing can end it. The mark stays |
| The mark is there at the program's start | an earlier run did not finish its attempt: no display under this kernel, and no call on a controller that may be stuck |
| Started again while a tool runs | neither display nor inputs until the tool has ended. The backlight is left as it is, lit or out: a screen that goes dark in a write asks a person for the switch, and the picture of the run before, its progress, still says that the unit must stay on |

With no display there is no menu and no input is opened. An update goes on all the same:
the main thread beats, follows the tool, writes the result, removes the go, lets the stick
go and asks for the restart the update needs, exactly as with a screen. SSH stays.

A run puts the backlight out whenever it shows no picture of its own, and says so in the
log. That is: the mark found; the mark not written; a call failed; the flip lost; and 3 s
gone since the attempt began with nothing heard, with a go or without. A picture that stood
before, the loader's or an earlier run's, would else stand lit with no program behind it. If
the attempt's word comes later and the display is in use, the light is given back as the
table says. A run that finds a tool at work does none of this until the tool has ended.

Putting it out is level 0 written to the backlight's `brightness` file, at the deck's path
for it, and no call on the card. The write is asked through the io_uring and nothing waits
for it: by reading, it can wait behind a commit that is inside the backlight's update, and
the main thread waits in nothing of the display's.

Why a lost flip is final, read in the kernel's source at ZLKTR-Linux d366c53f and, for the
close, in its later change that keeps the picture; none of it measured: the driver's commit
waits at most 10 s for the flip, cannot be interrupted while it does, and reports success
whether the flip came or not, so only the event tells. The next commit on that display, a
later run's or the kernel's own when it stops the display, then waits for the lost flip
again, 10 s for each of the CRTC, the connector and the plane it touches, and may lose its
own. So a run that finds the mark makes no commit. The close of the card is no commit: the
kernel gives up the program's frame buffers and keeps the picture.

So a program whose display is lost ends as any other does, unless its display thread is
inside the commit at that moment: its end then waits for that call, and a kill is not obeyed
meanwhile. What follows is the supervisor's, by
[its watchdog](../../supervisor/spec/README.md#the-watchdog) and its stop as they are today:

| When | What happens |
|---|---|
| The main thread beats | nothing but the screen is lost |
| A stop after a lost flip | the program ends in time. The kernel's own stop of the display then waits for the lost commit, up to 30 s, with the watchdog kicked by nobody. The restart or the kexec is late, by that wait or by the watchdog if its time runs out first, and in the mode asked: by the same reading the kernel writes the restart's mode before it stops its devices. That the mode is still there after the watchdog's reset is not measured |
| The program is killed or fails with its display thread inside the commit | its end waits for the call, at most 10 s by the reading above. Killed for a stale beat, it is still there a second later, and the supervisor withholds the kicks until it has ended, or goes on with them while a tool writes. The watchdog's period is longer (60 s from the loader, 128 s after a kexec), so the unit is not restarted. The program is started again, finds the mark and opens no display. A tool that writes goes on |
| The same with a call that never comes back | the killed program never ends. A tool that writes goes on and ends whole, the kicks going on with it. With no tool at work the kicks are withheld for good and the watchdog restarts the unit, and the next start goes on from what the chip holds. At a stop such a program is still there after its kill, the stop goes on to the kernel's end, and a loaded kernel is not started: the stop gives the kexec up for a restart through the loader. These are two faults at once, and nothing but the kicks for a tool is added for them |

A run of the program makes one commit on the display. Every later picture is painted by the
main thread into memory of the program's own and its changed rows copied into the buffer
being shown, which is mapped memory and no call. By the same reading of the source the panel
scans that buffer's memory and the driver has no call to tell it of a change, so the copy is
seen with no further call. A copy can tear for one frame, and a program that ends in the
middle of one leaves the part-copied picture standing until the next run's first frame.

Before a kexec the kernel's shutdown stops the display and the backlight. By reading, the
panel is then dark until the next program's first frame; what the next kernel's backlight
driver does at its probe is not read, and nothing of it is measured. The program says in
its box that the screen goes dark before it leaves.

## The inputs

| Input | From | |
|---|---|---|
| Touch | the touch controller | |
| Keys named on the screen | the erp link, opened read-only: an open for writing is what the kernel's driver counts as holding the outputs. The lights are the one exception: [the self test](#the-self-test)'s, and the dark ones each run writes once at its start | for a unit whose touch fails. Of either deck: SEARCH goes to the next row or the one before, and past a tab's last to the next tab, or to a box's other button; MEMORY presses it; DELETE goes back. With no mark in sight the first of them shows it and does nothing else. The second row of the first tab names them |
| The encoder, its push, MENU, BACK | the mixer's link, opened read-only | the selection, the yes, and the way back |

With a go found at the start the inputs are opened when the tool has ended. While any tool
runs the screen shows its progress and no row is taken. In the self test END and BACK end
its read of the flash. With a read that cannot be killed the menu is shown, and of its rows
only the power-off and the restarts that load no kernel are taken: they ask the supervisor
and start no tool.

The program writes the mixer nothing. Until a first write the kernel's driver sends zeros of
the whole length, which the mixer drops by their check, and the mixer keeps every setting it
has. A frame of defaults after a kexec from the deck would move what the mixer holds, the
master's attenuator among it, at outputs whose mute may be open.

That the mixer answers such zeros with the encoder's count (reply bytes 20 to 21), the push
(19 bit 0), MENU (16 bit 3) and BACK (17 bit 0), freshly at every exchange and before it has
been given its start-up flag, is based on analysis of the mixer's firmware. The mixer's
specification reads against it in two rows, both to be corrected there: its model gives
"the same reply again" after a transfer whose check fails, and its states say that the
controls' tasks do not run while the mixer is waiting or armed. None of it is seen on
the unit, and BACK has not been seen there in any state. One sitting settles it: a cold
power-on into an image in which nothing writes the mixer's node, a reader of the replies,
then one detent, one push, MENU and BACK. Nothing that reads the mixer's link is written in
the program before it.

The encoder's count is read through the deck's decoder, which takes the first reply as where
it stands. BACK is bound to nothing in the control map today; it becomes a control with this
program, and sends Core's `back`.

## How the program starts

What it does at its start follows from three things it reads: how the kernel came to run,
the word (`zlktr.start`), and whether a stick holds a go. The loader says where it took the
kernel from, as `zlktr.source`: `nand-a`, `nand-b` or `tftp`. The Mac's load by kexec gives
`kexec`. What `zlktr-load` gives is the tools' document's to say, and no row here turns on
it.

| The kernel came | Word | A go on the stick | Then |
|---|---|---|---|
| any way | `update` | one whose hash is the package's | the update goes on by itself |
| any way | `update` | none, or another package's | the menu; the word alone writes nothing |
| any way | `maintenance` | any | the menu; a go is left alone until a person takes it up |
| any way | `failed` | any | the menu, saying that the player failed to start five times in a minute; a go is left alone |
| by the loader from `kernel_b` (`nand-b`) | none | one | the update goes on by itself: a power cut in an update, or a release that no longer starts |
| by the loader from `kernel_b` (`nand-b`) | none | none | the menu, saying the release did not start |
| by the loader from the network (`tftp`), or by a kexec | none | any | the menu; a go is left alone |

The deck's row, with no deck playing and after its box, loads a recovery and asks for the
stop. When a go waits it is the recovery in the go's own package, since a cut may have left
`kernel_b` half written; loading from a package puts the word `update` on its line. Else it
is `kernel_b`'s, with no word, which is the table's last row. Where `kernel_b` does not
verify and no go waits, the recovery of a package on the stick is offered.

Back: "Back to the player" loads the release from `kernel_a` and asks for the stop. A
restart through the loader where the update needs the loader to have run, or where a load is
refused.

A restart's mode is one of seven: `normal`, `maintenance` and `update`, each for the first
copy of the loader or, as `secondary`, for the second; and `failed`, which has no secondary
form. It names the loader's copy and the word together.

`failed` is asked by the supervisor alone ([supervisor](../../supervisor/spec/README.md#restarts),
"Restarts"). The loader's part of it, below, is planned.

- In the release plan, when the deck program is given up after five failures in 60 s, the
  supervisor makes one restart with the mode `failed` through its one stop.
- The loader is to treat the word as `maintenance`: recovery's picture, and `kernel_b`
  first. Where `kernel_b` does not start, the loader's order comes to the release again,
  with the word on its line. So a release that was itself started with `failed` makes no
  such restart at its give-up: it would go round without end.
- Where that restart is not made, the supervisor puts the backlight out and says so in the
  log: in a release started with `failed`, where the kernel or the loader does not know
  the word (a `normal` restart would start the failing program again without end), and in
  the plans that keep the machine up for SSH.

A word reaches the next system in one of two ways, never both. At a kexec it is on the
loaded kernel's command line, put there when the kernel was loaded, and the restart asked of
the supervisor is a `normal` one. Through the loader it is the restart's mode, which the
loader acts on: a restart with a mode other than `normal` never goes by kexec, even with a
kernel loaded.

## The menu

Status (what each region holds, what runs and how it was started). Update (the releases on
the stick, the plan, the go, the progress, the result; an update that is waiting: go on or
cancel). Way back (from the saves). Storage (format `config`, `data`; lay the NAND out;
format or initialise a USB drive; let a drive go). Backup (a region to the stick). Self test
(what the unit itself can check, then its controls and lights with a person). Restart (to
the player, through the loader, power off).

Every row that changes the unit shows what will be done and takes a yes in a box, never
under the row. So does each row of the restart tab, as it takes the display away: a restart's
box says that the display comes back by itself, and the power off's that it stays dark until
REC/WAKE is pressed. A tool that starts elsewhere while a box stands takes its place with its
progress, and the box gives no yes.

- Laying the NAND out removes the release: its box says that the unit then has no player
  until an update puts one in, and the tools' contract gives the order it is done in.
- A USB drive is named in its box by its socket, its size in bytes, its partition table's
  signature and its volume's label, since two sticks of one model share name and size. What
  `zlktr-drive-state` gave as its `identity` goes with the yes, and each tool that writes the
  drive refuses another. So a drive pulled between the question and the act is not written.
- Formatting a USB drive erases it to exFAT (`zlktr-drive-format`). The program looks at the
  drive before it asks, as it does for a stick's releases, and the box says what it found: a
  waiting go, saves, which are a unit's way back, or that the drive cannot be looked into.
  Only after such a box is the tool told that it may erase that too. The tool looks for itself
  and refuses what it was not told.
- Initialising a drive keeps its files and makes our library on it, in the two steps of
  [Core's contract](https://github.com/AnimeCatGirlIndustries/ZLKTR-Core/blob/main/docs/spec/scan.md#a-library-made-on-a-drive),
  mark and fill, behind one yes. It follows a format by itself, under the format's yes, with
  the `identity` that the format gave at its end. After a format that did not end done it
  does not.
- Fill runs straight after mark, with a stop on its screen. The unit is no player meanwhile,
  for hours on a large drive: the application does the same with the drive in the Mac. Fill
  holds the unit's lock all the time, so an update asked from the Mac is refused.
- On a drive whose library is whole the row has two choices: bring it up to date, and check
  everything, which is the contract's `--full`.
- No other tool has a stop on the screen, the format neither: it ends in its own time, or at the
  unit's switch.

The contracts of `zlktr-drive-state` and `zlktr-drive-format` are
[ZLKTR-Tools'](../../../../../zlktr-tools/docs/README.md).

## The self test

One row of the menu, begun by a person and never by a start, a go or an update. It says of
each part of the unit whether it works. It writes nothing to the flash, plays nothing and
changes no setting.

**A part is never said to pass that was not tested.** Each check ends as one of four:

| Result | Means |
|---|---|
| passed | what the check asks for was seen |
| failed | something else was seen, and it is said |
| not seen | a person was asked, and nothing came before the step ended |
| not tested | the check could not be made, and why |

One key, one pad, one slider or knob, one colour, one mark, one step of the lights, one
region and one link are each a check, and a step is only the order they are asked in. So
a step left half way keeps what was done.

The whole has no word of its own, only the count of each result, the failed ones first. Some
parts are never tested here (sound, the mixer section's lights), so a word such as "passed"
for the unit would be false, and its absence would make a sound unit look faulty.

### By itself

These run one after the other, and one that fails ends none of the rest.

| Check | Passes when | Else |
|---|---|---|
| The flash is read | `zlktr-state` ended with status 0, and of its report: `volumes` laid out and attachable, every region `whole`, and none empty but `config` and `data` | failed, by the region's name. Each region's bad blocks and mended pages are shown and judged by nobody: a chip wears. A read with no whole report: see below |
| The flash holds what it says | a region's `verified` is true | false is failed. Null is "not tested", region by region: a loader of a build the tool does not know, and the volumes, of which nothing on the chip says what they should hold |
| The boot ROM's four control blocks | a block of `control` names `loader-1` | one that names `loader-2` is failed: an update of the loader was not ended. A null is "not tested", as the ROM may still take the block; with all four null each is failed |
| Each microcontroller's link that this kernel drives | a good reply was read after the open, and over 5 s, of the link's `stats`, `transfers` moved by at least 2,000 for the erp and 500 for the mixer and each jog, and `errors`, `bad-check`, `realigned` and `stalled` stood. Of the erp alone, whose replies can be zeros after a start, `errors` and `bad-check` may move by less than one in a hundred of its transfers | failed, with the counts. A ready line that never comes is no error to the driver, so the count of `transfers` is what shows it. A jog is asked no sooner than 10 s after the kernel's start: after a cold start it has no link for about 6 |
| The touch controller | its input device is there: the driver makes it only when the chip has answered | failed |
| The USB hub | the hub, `1-1`, is in `/sys/bus/usb/devices` | failed. A socket with a drive in it passes, with the drive's name and size shown; an empty one is "not tested", since nothing tells of an empty socket |
| The network | an address was given by DHCP | "not tested": the port is behind a switch with a fixed link, so the unit sees no cable |
| The processor's temperature | it is under the kernel's first trip | failed, with the figure |

- An earlier kernel's crash kept in `/sys/fs/pstore` is shown above the results and is no
  check. It may be many starts old, and with the power gone it is lost.
- A read of the flash that gives no whole report is failed, for every region and with the
  tool's own reason, in two cases: the tool refused with the volumes not attached, which is
  then about the chip, or its progress stood for 5 minutes. After any other end (a person's,
  a stop's, a refusal with the volumes attached, the tool's own death) it is "not tested",
  with why. What the chip holds and its control blocks are "not tested" in all of them.
- All that comes from the read of the flash is "not tested" when the unit's lock was seen
  held at any time while the chip was read: another's tool was writing.
- The flash is read as it is now. What an attach before it can have erased is the tool's
  document's to say
  ([zlktr-state](../../../../../zlktr-tools/docs/contracts/zlktr-state.md)).

### With a person

| Step | Asked | Passes when |
|---|---|---|
| The touch | a mark pressed in each corner and in the middle | a press within 40 pixels of the mark, let go. One elsewhere is shown where it was read, and the mark stands to be tried again. A mark with presses and none of them near is failed at the step's end |
| The screen | whole pictures of red, green, blue, white and black, each for 2 s and then the question | the person says that it was even |
| The keys and pads | each of the decks' keys and pads, and each key beside the display, pressed once in any order, on a picture of the unit that marks what was seen | it was seen up, then down, then up |
| The sliders and knobs the links tell | moved from stop to stop | readings came within 2 % of the range from each of its ends. TEMPO's stops are short of its range's ends, and by another amount on each unit. The ranges are [the links' document](../../deck/spec/links.md)'s |
| The encoder | turned both ways and pushed | a detent each way, and the push |
| The jogs | each turned both ways, touched and let go | the count moved each way, and the touch came and went |
| The lights | the steps of the charting probe ([the unit's checks](../../../unit.md#the-lights)) that this kernel can light but the last, which writes the mixer, then the twelve lights on the SoC's lines, one at a time. Under each stand its words and the question | the person says that it is as the step says |

**The question**, which is no box of Core's, has three answers on the screen: as it says,
not as it says, and again. The second is "failed". They are chosen as any row of the menu
is, by touch, the encoder or the named keys, so one of these that is broken leaves the
others. No answer is marked when the question appears: the encoder or a key marks one, and
the first mark is on "again". Only a press that began after the question appeared counts,
touch answers only once every mark of the touch's step has passed, and "again" is nothing
new for the 60 s below. So a key that chatters or a panel that reports touches by itself
does not say that a light is right. In every other step no control does what it does in the
menu.

**A key that is down.** One that is down when the keys' step begins and never comes up in
it, or goes down in it and has not come up when it ends, failed: it is stuck. One that comes
up is then asked for as the others are. The press of BACK that ends a step is not judged.
Some keys share a resistor ladder, which tells one key at a time ([the links'
document](../../deck/spec/links.md)). The others of a stuck key's ladder are "not tested",
and the stuck key is named as why.

**A way out of everything.** A step ends when it is done, and before that in three ways:

- END is touched, or BACK is held for 2 s. Both count only from a press that began in this
  step, so a stuck BACK or a touch that stands ends nothing.
- 60 s have gone in which the step marked nothing new. A slider that trembles or a key that
  chatters marks nothing new, so it holds no step open.

The next step then begins. Two steps in a row that end by the 60 s end the self test: no one
is there, or nothing works. END and BACK also end a check that the unit makes by itself. What
was not reached is "not tested".

### What it must not do

| Rule | Because |
|---|---|
| The analogue mute is never asked open. The erp node is opened for writing for lights alone, in their step and for the dark ones at a start, with the state call's `mute_off` 0, and the mute's own call is not used | after a cold start the mute is closed, and stays so |
| It does not promise silence | a restart or a kexec leaves a mute open that a deck had opened, and nothing the SoC sends closes it. The lights are then switched with the outputs open |
| The mixer is written nothing, in this step as in all others ([the inputs](#the-inputs)) | its settings would move. So the mixer section's lights and the channel meters are "not tested", by name |
| The mixer's own test mode is never asked for | only a reset of the mixer leaves it |
| Neither a jog nor the mixer is sent its standby request, and a jog's frame is built by the shared layout alone | the request is the kernel's, at a power-off |
| **Every light is written dark at each way out of the lights' step, a stop included**: the erp's by the state call, each jog's by a frame, and the twelve. On each link the program waits until a frame can be written, writes the dark one, waits until it has gone, and closes; 1 s for all of it, in the ring, so that the beat goes on | a close, a stop or a kill leaves every light as it was last written. A run that was killed in this step cannot do it, so each run writes them dark once at its start, with a display or without. A link whose node is not there is passed over. A jog needs that first frame for its replies too: one that has been sent only zeros gives its old reply again. It is judged from the third reply after that frame: the first two are still old |
| It does not begin while a tool holds the unit's lock or a go is carried out | its flash check would read what is being written |

`zlktr-state` only reads, so it is the one tool that a person's END, a BACK or a stop ends at
once, by a kill. So does a progress line that has not changed for 5 minutes, and the flash is
then "failed". It says its progress on its standard error and takes no lock, so neither
[the progress file](#the-processes) nor the restart for a hung tool has a part in this.

A read that the kernel does not let go of cannot be killed. The self test goes on without
it. No tool is started until it has gone, and the screen says so and that a restart is the
way out. The note of a tool's run, `/run/maintenance.tool`, is written for it as for any
other and holds its name, so a later run under this kernel knows of it too.

### The result

It is shown, said in the log line by line, and written to `/run/maintenance.selftest.json`,
where it is kept until the kernel ends. A row saves it to a stick as `selftest.json`, whole
or not at all, over an older one. Without a stick the row cannot be taken. A stick that is
full or is pulled is said, and the row can be taken again.

The file holds each check's name, its result, the counts and figures that were judged, and
why a check was not made. It leaves out what tells one unit or one person from another: every
hash and UUID that `zlktr-state` gives, the network's address and a drive's name.

### How it is built

It is a step of its own beside the operation's, pure in the same way, in `src/maintenance/`
and not in zlktr-tools, since it knows the unit's controls. The operation has one more state
for it, in which no tool that writes can be started.

Its effects, a fixed list: ask the operation for the read of the flash or for that read's
end; read the links' counters and the devices that are there; set the erp's, the jogs' and
the twelve lights; write the result; save it to the stick. Whether the flash's volumes are
attached is read from `/sys/class/ubi`, as the tool reads it. The operation alone starts and
ends a tool, so its rule of one tool at a time holds here too.

A failing stick can hold a call for minutes. So the saving has a thread of its own, as the
display's calls have: it mounts the stick under `/run/stick/`, or takes it where it is mounted
already, writes, syncs, and lets go what it mounted. The main thread beats meanwhile. When
nothing has come back after 60 s the screen says so, and the row cannot be taken again until
it has.

It keeps no list of the unit's controls and lights. The control map, the lights' layouts and
the probe's steps with their words move into the module both programs use, and the probe's
own copy goes in the same change. The map needs three things first:

- what each row is: a key, a slider, a knob or an encoder that a person can move, or a field
  that is none (the power switch, whose turning off ends the machine, the factory's trimmers,
  a version, a flag);
- a name and a row for each key that the player does nothing with. Today several of them share
  one row, which cannot tell them apart;
- each slider's and knob's range, and each key's ladder.

The jogs are not in the map, and are read by their own reply's layout.

### What it cannot test

The recovery kernel drives all that the checks above ask for. These are "not tested", by name:

| Part | Why |
|---|---|
| The jogs' displays | no step shows a picture on them |
| The mixer section's lights and the channel meters | they are lit by what is written to the mixer, and it is written nothing ([what it must not do](#what-it-must-not-do)) |
| The panel controller's link | the recovery kernel leaves it off: it carries that controller's update and nothing else |
| The mixer section's faders, knobs and headphone keys | its controller acts on them itself and does not tell the SoC |
| The mixer section's switches, its effect's state and the touch strip, which it does tell | it is not known that it tells them before the start-up flag, which this program never gives ([Open](#open)) |
| Sound, in and out | see [Open](#open) |

## Tests

| Level | What | Where |
|---|---|---|
| Unit | the operation's step: every input in every state; one tool at most; no write without a go; a stale line of another's tool, for which nothing is done; a stop during a write; with a go, the mark and the display before the tool, and the tool started at the attempt's word or when the 3 s are over, whichever is first; a line gone stale, the stop passed on, and the restart with `maintenance` asked only with the lock still held; no display with the mark found, and the backlight put out in each case that has no picture of the run's own, but left as it is while a tool of an earlier run is at work; from every row of the start's table the first effect; every light written dark at a start; the self test's read killed at its end or a stop, no tool that writes killed in any state, and after a read that cannot be killed no tool, in the next run either, with the power-off and the restarts that load no kernel still taken; no tool once a restart is asked for, but the loaded kernel taken out when the supervisor says that it makes none; a drive formatted only after a yes and with the identity the box was for, another drive put in between refused; the box's words for a go, for saves and for a drive that cannot be looked into; no initialise after a format that was refused or stopped, and after one that is done the initialise given the new identity; a stop offered for the scan and for no other tool; the second choice offered only for a library that is whole | zlktr-tools, host and 32-bit |
| Unit | the step run against a made-up tool and chip with cuts, restarts and the program ended at every point: it ends at the release or stops with a stated reason, never with two goes or two tools | zlktr-tools |
| Unit | the self test's step: each check's four results; no word for the whole; a null `verified` never passed; a link whose `transfers` stand, failed; the lock seen held in the flash's read; a key stuck from the start and one that never comes up, with the rest of its ladder; a BACK stuck down and a slider that trembles, which neither end a step nor hold it open; the BACK that ended a step not called stuck in the next; a key that chatters or a touch that stands at a question, which gives no "as it says"; each way out of a step, each with every light dark after it; no effect that writes the flash or the mixer or asks the mute, in any state; the controls asked for are exactly those the map says a person can move; the saved file with no hash, UUID, address or drive's name | here, host and 32-bit |
| Unit | each screen's draw list and the painter's picture of it | ZLKTR-Core |
| Integration | the program built for the host with a display in memory and its inputs as lines, the real tools over a file that stands for the chip and a directory that stands for the stick: a whole update with its restarts made by ending and starting the program; the program ended in a write and started again; a display that does not open; with the supervisor beside it, a display lost in both forms (a call that never comes back, and one back with no flip), each with a go: the beat stays fresh, the tool is started when the 3 s are over, with the display thread stuck by then in the first form, runs once, the result is written, the go removed and the restart asked, with no screen; after the flip lost, a second start that opens no display; the same with a write longer than the heartbeat's limit and the watchdog's period together, which completes uncut; a stop passed on to a tool an earlier run started, and not to another process that has its number, nor to a tool started elsewhere; a tool that renews its line no more, which is told to stop and, holding the lock still, restarted away from, and the start after it showing the menu with the go left alone; a second copy started by hand; each screen's picture | here, in the Linux container |
| Machine | an area of its own, `maintenance`: the recovery image on the recovery kernel with a NAND file and a stick. The supervisor starts the program; the picture; a touch, the erp keys and the encoder at the far ends through the menu; `data` formatted; a stick formatted and then initialised, its scan stopped and gone on with, and the stick pulled in each; the program ended and started again, its last picture standing until the first frame of the new run; a start with the word `failed` on the kernel's line, the menu saying so; a run with no display, the backlight out, and the light given back by a run whose display comes into use; the self test with every control moved at the far ends, which passes what is there, and again with a key held down, a link that does not answer, replies that fail their check and a page of the flash past mending, each of which fails by name (the two faults of a link are to be made at the emulator's far ends, which have neither today); the lights read at the far ends, dark after the step and after a stop in it, and after a kill once the next run has started; a go carried out with no card in the tree, and with the end of a frame held back; "Back to the player" by kexec into the release | `zig build test-deck -Dtest-area=maintenance` |
| Integration, built | a tool started, heard and taken in, a shell's script for the tool: by the run that started it, and by a later one that finds its note, which also tells it to stop; a note of another process | `tests/system/maintenance/follow_test.zig`, in the container |
| Machine, built | of that area, one start: a small root with the program and its tools on the recovery kernel and a blank chip, and a hand where the plan has the console's shell. The picture compared with the painter's at points all over it; a copy by hand, which ends; the flash read by the erp keys; a tool started elsewhere, seen and left alone; the program killed while its tool reads, the next run finding that tool, ending it and starting none; by touch a question cancelled, and the player asked for, whose load a blank chip refuses, so that the restart which the supervisor makes is the loader's | `tests/emulator/maintenance_hand.zig` |
| Machine | the real release, its root on UBIFS, to recovery and back by kexec, the volumes read back whole after one written | here |
| The unit | the two kexecs timed, heard and looked at; the menu by hand | by separate direction for each change to the unit |

No case asserts a time on the host's clock, and nothing of a test is compiled into the
program.

## Open

| Point | Settled by |
|---|---|
| That the mixer fills the encoder's and the keys' bytes before it has had a frame | the sitting in [the inputs](#the-inputs) |
| How long the panel is dark across a kexec, and what the new kernel's backlight driver does at its probe | the machine's picture, then one look at the unit |
| That REC/WAKE starts the unit again after the power off asked here, as its box says. The unit has been seen to do it from the release, and recovery's kernel has the same driver | the key pressed after a power off from recovery, at a sitting. If it does not, the box's line changes |
| The pop at the outputs at a kexec, a restart and a power-off | the kernel's part of the stop made quiet, with its test; the outputs measured on the unit |
| The restart an update makes into the new loader is today's `recovery-reboot`, which restarts at once with the supervisor's stop not run and refuses while a stick is mounted. So that restart is outside the one stop | a restart with a mode is asked of the supervisor. In an update the tool writes its note and syncs it, then asks; the supervisor runs its one stop, which lets the sticks go, and ends it with the restart and its mode; a stick that something still holds is made read-only, or left mounted with its writes out, and the restart goes on; the note says which step is next. The tool's own restart, and its refusal while a stick is mounted, then go. The supervisor's part is built ([supervisor](../../supervisor/spec/README.md#how-a-run-ends), "How a run ends"); the tool's is to be specified in the tools' document |
| A tool that hangs while the program is given up or cannot be ended, or whose note was not written because the program ended between starting it and noting it, is bounded by nothing: the unit waits for a person, who stops it by the switch or over SSH, a stop that has the 85 s | not planned |
| A go can still be repeated after a hung step, in three ways. The word `maintenance` is lost with the power, so switching the unit off and on lets the go go on by itself once more. A restart made by the watchdog carries no word. And the loaders the unit holds today know no word: with `kernel_a` closed they start `kernel_b`, where the go goes on | the first is accepted, as a person did it. The third ends with the loader that reads the word. The second stays open |
| The 5 minutes: a failing stick can hold one read for about 3, worked out from the kernel's limits (30 s a try, up to six tries) | a stick that fails, measured |
| What the restart with `maintenance` comes to when the hung tool was writing `kernel_b` | the loader's order of sources, in the tools' cases of a cut |
| The 3 s the tool waits for the display are chosen: a mode set on this panel is not timed | the machine's count, then the unit |
| That the restart's mode outlasts the watchdog's reset | the unit, with the loader that reads it |
| The kernel's stop of the display after a lost commit, and the late restart it makes, are read in the source and not made to happen | the machine with the end of a frame held back |
| The self test makes no sound, so the outputs, the inputs, the converters and the DSP are "not tested". Sound would need the audio drivers in the recovery kernel and the mute opened there, which today the deck program alone does, and a step with a yes of its own that says sound will come | the owner, once the quiet stop is proven on the unit |
| Whether the memory is tested. A program can test only what the kernel lets it have, and not what it runs from | not planned. The loader could test all of it before Linux, which is the loader's to propose |
| How long the flash's check takes, every page being read twice, and whether a sound unit has all four control blocks named | `zlktr-state` on the unit, which only reads |
| What the lights' steps say is read in the firmware, and none has been looked at: a "not as it says" may be the reading's fault and not the unit's | the probe's walk on the unit ([the unit's checks](../../../unit.md#the-lights)), before the self test judges a light by it |
| The self test's figures are chosen: 5 s, 2,000, 500 and one in a hundred for a link, 10 s before a jog's, 40 pixels, 2 %, 60 s, 2 s, 1 s | the first run on the unit |
| Which of the mixer's switches it tells before it is given its start-up flag, which this program never gives | the sitting in [the inputs](#the-inputs) |
| The USB drive's tools are not built, and how long a format takes is not measured | the tools, then a drive on the unit by the owner's word |
| How long the scan takes: [Core's figures](https://github.com/AnimeCatGirlIndustries/ZLKTR-Core/blob/main/docs/spec/scan.md#how-long) are worked out and not measured | the unit, on a drive the owner gives for it |
| What `back` does on the menu itself. Core's closes the menu to the decks, and here nothing is beneath | Core's `docs/spec/ui.md`, with this program's first screen |
| The deck's row needs `zlktr-load` in the release's image too, which holds none of ZLKTR-Tools' programs, and its `--release`, which is not built | this repository's build of the release's image (`zbuild/root.zig`), and the tools' document, with the package's form |
| The initialise's two steps have a contract and no name, and are not built | the program that does them |
| What the library's code adds to the recovery image. The last one before this kernel and the three tools beside the first two was 3.9 MB, in a slot of 10 MiB | the image, when that code exists |
| A failing release still needs the Mac where no program is given up: its kernel or its supervisor fails, or its program fails more slowly than five times in 60 s. So does every failing release today: the loader does not know the word `failed` yet, which the kernel and the supervisor have, and the release has `dev` on its line, with which the supervisor makes no such restart ([supervisor](../../supervisor/spec/README.md#open)) | a count of failed starts, which is not built; the loader's part of the word; and what the supervisor's document proposes for `dev` |
| The loader's part of the word `failed` is in the tools' document's change, which has not landed. The kept picture and the close of the card that makes no commit are the kernel's, read and not seen with this program | that change landed, and the machine's case of a program ended with its picture standing |
| A unit that updates with no display is dark, and says nothing to a person in front of it | not planned |
