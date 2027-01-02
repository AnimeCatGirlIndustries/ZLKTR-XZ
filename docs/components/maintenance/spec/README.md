# maintenance

**Planned.** Nothing of it is built. This is the program the recovery system will run on the
unit's screen: a menu for everything that interrupts playing and has to follow a sequence.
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
| One kernel starting the other, what each device is left as, the picture kept when a program goes away, the restart's words | ZLKTR-Linux `xz/docs/kernel/spec/README.md` | planned; today it says only that devices are handed over as the kernel before left them. The kept picture and the words are in a change there that has not landed |
| The mixer's replies | ZLKTR-Linux `xz/docs/mculink/spec/mixer.md` | see [the inputs](#the-inputs) |
| The stop and its wait for a tool that holds the unit's lock, a restart with a mode, what a plan does when its program is given up, a program in the recovery plan | [supervisor](../../supervisor/spec/README.md) | the stop, the watchdog's gate and the heartbeat's limit of 10 s; the rest is planned: today the recovery plan has no program, the stop knows nothing of the unit's lock and a restart carries no mode, and a program that is given up leaves the machine up with two lines in the log and nothing on the screen |
| The menu, a box for a yes, the cursor, the focus, `back`, a CPU painter | ZLKTR-Core `docs/spec/ui.md` | the menu's tab and scroll, and a pointing device's cursor. The focus and `back` are proposed there; a box for a yes and a CPU painter are in no document of Core's yet |
| The image it is part of | [recovery](../../recovery/spec/README.md) | the image; its two tools' contracts are in ZLKTR-Tools |

## What is decided

| | |
|---|---|
| Where it runs | in the recovery system only. The deck has one row, which loads recovery and stops. "Back to the player" loads the release. Both are a kexec; a restart through the loader is the other way |
| PID 1 | the supervisor. Its recovery plan gains one program |
| Processes | one program: the menu, the order of an operation and the screen. Every write to the unit is a separate tool it starts. With a go to carry out, the display is tried before the tool, which waits for it a bounded time and no longer: no update depends on the screen |
| Code | what is decided (the order of an operation, the go, the progress record) is a library in zlktr-tools with no Core and no device in it. The program is here, in `src/maintenance/`, and takes zlktr-tools at a pinned commit as it takes Core |
| Inputs | the touch screen; keys on the erp link; the browse encoder with its push, MENU and BACK |
| The go | given only in this menu. The deck's row says that a stick has releases or that an update is waiting, and starts recovery |
| Formats | the NAND's, and a USB drive's, which takes a yes of its own that names the drive |
| A self test | the menu has one: [the self test](#the-self-test) |
| Several starts | a restart leaves one word for the loader, kept in the processor until the power goes. The loader shows the picture that goes with it and hands the word to the kernel, so an update goes on with no input |
| The picture when a program goes away | the kernel keeps the last picture, the display's controller and the backlight until the next program's first frame. A restart or a kexec turns the display off |
| A player that will not stay up | a still picture never stands for good. When the deck program has failed five times in 60 s, the release restarts into this menu, which says so; where that restart cannot be made, the light of the panel is put out |
| The pop at the outputs | a fault to be fixed in the stop, not a property of this design |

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
  of its own, takes the unit's lock itself, and writes its progress to the progress file
  and to no pipe the program holds, so a program that is stuck cannot stall it.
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
- A stop asked of a program that did not start the running tool is passed on all the same.
  The progress file's line gives the tool's process number and its start time. The program
  opens that process, checks the start time of what it opened, and only then signals through
  what it opened: a number that another process has been given meanwhile is never signalled.
- A program that fails five times in 60 s is not started again, as any program of a plan.
  In an update that means: a tool that writes finishes, no next step is made, SSH stays, and
  turning the unit off and on goes on from what the chip holds. At the give-up, also
  while a tool still writes, the supervisor puts the backlight out and says so in the log,
  so that the program's last picture does not stand as if it were live (planned, the
  supervisor's). It makes no restart into this same menu.
- Of what the supervisor's plan ties to a program, the recovery plan takes the program's
  path, a heartbeat file of its own (`/run/maintenance.heartbeat`), the limit on a heartbeat
  that every plan has (10 s), the link nodes waited for (the erp's and the mixer's) and the
  `io` group, for the program and its tools. It takes nothing else of what the release plan
  ties to the deck: the NAND's mounts, `/mnt/cache`, the audio interrupt, the check of the
  audio core's isolation, the exit file.
- The supervisor kicks the watchdog for a tool's sake only inside a stop. The stop is to wait
  for a tool that holds the unit's lock, for at most 85 s from the stop's own start and kicking
  meanwhile, then goes on as if none held it and says so. It never signals a tool: the
  program does. Outside a stop the lock plays no part in the kicks, which go by the
  program's heartbeat and the services as in any plan.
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
  starts, by process number and start time, in `/run/maintenance.tool`, as soon as the fork
  has given it the number, and removes the note at the tool's end. A tool with no such note
  is another's, the Mac's command over SSH for one: the program shows its progress, passes
  on a stop that is asked, and does nothing for a stale line. Whoever started it bounds it.
- A stick is mounted under `/run/stick/`, which the stop lets go of. A tool that mounts a
  volume of the NAND lets it go itself.
- Two threads. The main one has one io_uring: the inputs, the tool's end, the watch on
  `/run` that brings the progress file's changes, a timer. It beats every 1,000 ms, as the
  deck does, looks at the unit's lock when the watch fires and at each beat, and makes no
  call on the display's card. The display thread makes those, and nothing else
  ([the display](#the-display)). A picture is painted only when what it shows changed.
- The tools that write are the package's. The menu is the recovery that is installed; at a
  go it loads the recovery that is in the package and starts it with the word `update`, and
  that one carries the update out.

"Under this kernel" means since the kernel that runs was started, by the loader or by a
kexec: `/run` is memory and lasts that long.

## The state: three layers, each with one writer

| Layer | Holds | Where | Lives |
|---|---|---|---|
| The interface | what is on the screen: the menu's tab and focus, a box, the progress | Core's `ui` parts | memory |
| The operation | what the unit is doing: idle, reading the chip, a plan shown and waiting for the go, a tool running, a restart owed, done, refused, stopped, busy with another's work, leaving | a pure step in zlktr-tools: `step(state, input) -> effects` | memory, lost at every start |
| The sequence across starts | which step is next | nothing of the program's: worked out at every start from what the chip holds, the go on the stick, the word on the command line and the restart's note in the saves | the chip, the stick |

The third row is what makes an update over several starts safe: there is no place to lose.

The operation's inputs: what the interface's step left to be done (a row, a yes, a cancel);
a tool's progress line; a tool's end (done; refused, with nothing changed; stopped, with
something changed); the unit's lock seen held or free; a stick in or out; what the start
found (the command line's words, a go, the display's mark, the note of a tool's run); what
became of the display; the backlight found out; a stop asked; the time.

Its effects, a fixed list: start a tool with these arguments; pass a stop on to the running
tool; write or remove the go; write the result; write or remove the display's mark; note the
tool's run or remove the note; open the display; put the backlight out or give it its
light; open the inputs; load a kernel; take a
loaded kernel out; ask the supervisor for a restart with a mode, for the start of a loaded
kernel, or for a power-off.

| Rule | |
|---|---|
| Says, never does | the step reads no clock, file or device. One performer carries out each effect and hands back what became of it as an input |
| One tool at a time | the state holds at most one running tool, and no row of the step starts one while it does |
| No write without a go | a tool that writes is started only from the state that a person's go, or a go found at the start, leads to. The plan shown is the tool's own; the program never works out what will be written |
| A stop does not tear a write | a stop asked is passed on to the tool, which ends where what it writes is sound (the tools' contract). No input of the menu stops a tool. The unit's switch does, through the supervisor's stop, and the program does when the tool's line has gone stale |
| What is not reached is undone | a kernel loaded for a restart that is then not made is taken out again |

## One instance

| Of what | Kept by |
|---|---|
| The player or this program | the plan: one kernel runs, and its plan names one program |
| The program | the supervisor starts one, and the program holds a lock of its own. A copy started by hand over SSH that finds it taken says so and ends. The supervised copy is the one started with its heartbeat file named, which a copy started by hand is not. Finding the lock taken by such a copy, it beats, waits for the lock, and does nothing else. It never ends there: an end would only be started again |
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
| Started again while a tool runs | neither display nor inputs until the tool has ended. The backlight is put out meanwhile: the picture of the run before, its progress, would else stand still and lit |

With no display there is no menu and no input is opened. An update goes on all the same:
the main thread beats, follows the tool, writes the result, removes the go, lets the stick
go and asks for the restart the update needs, exactly as with a screen. SSH stays.

A run puts the backlight out whenever it shows no picture of its own, and says so in the
log. That is: the mark found; the mark not written; started again while a tool runs; a call
failed; the flip lost; and 3 s gone since the attempt began with nothing heard, with a go
or without. A picture that stood before, the loader's or an earlier run's, would else stand
lit with no program behind it. If the attempt's word comes later and the display is in use,
the light is given back as the table says.

Putting it out is level 0 written to the backlight's `brightness` file, at the deck's path
for it, and no call on the card. The write is asked through the io_uring and nothing waits
for it: by reading, it can wait behind a commit that is inside the backlight's update, and
the main thread waits in nothing of the display's.

Why a lost flip is final, read in the kernel's source at ZLKTR-Linux d366c53f and, for the
close, in its change that keeps the picture, which has not landed; none of it measured: the
driver's commit waits at most 10 s for the flip, cannot be interrupted while
it does, and reports success whether the flip came or not, so only the event tells. The next
commit on that display, a later run's or the kernel's own when it stops the display, then
waits for the lost flip again, 10 s for each of the CRTC, the connector and the plane it
touches, and may lose its own. So a run that finds the mark makes no commit. The close of
the card is no commit: the kernel gives up the program's frame buffers and keeps the
picture.

So a program whose display is lost ends as any other does, unless its display thread is
inside the commit at that moment: its end then waits for that call, and a kill is not obeyed
meanwhile. What follows is the supervisor's, by
[its watchdog](../../supervisor/spec/README.md#the-watchdog) and its stop as they are today:

| When | What happens |
|---|---|
| The main thread beats | nothing but the screen is lost |
| A stop after a lost flip | the program ends in time. The kernel's own stop of the display then waits for the lost commit, up to 30 s, with the watchdog kicked by nobody. The restart or the kexec is late, by that wait or by the watchdog if its time runs out first, and in the mode asked: by the same reading the kernel writes the restart's mode before it stops its devices. That the mode is still there after the watchdog's reset is not measured |
| The program is killed or fails with its display thread inside the commit | its end waits for the call, at most 10 s by the reading above. Killed for a stale beat, it is still there a second later, and the supervisor withholds the kicks until it has ended. The watchdog's period is longer (60 s from the loader, 128 s after a kexec), so the unit is not restarted. The program is started again, finds the mark and opens no display. A tool that writes goes on |
| The same with a call that never comes back | the killed program never ends, the kicks are withheld for good and the watchdog restarts the unit. A tool that writes is cut. The tools' order of writes is made for a cut at any point, and the next start goes on from what the chip holds. At a stop such a program is still there after its kill, the stop goes on to the kernel's end, and a loaded kernel is not started: the stop gives the kexec up for a restart through the loader (planned, the supervisor's). These are two faults at once, and nothing is added for them |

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
| Touch | the touch controller | needs its driver in the recovery kernel |
| Keys named on the screen | the erp link, opened read-only: an open for writing is what the kernel's driver counts as holding the outputs. [The self test](#the-self-test)'s lights are the one exception | for a unit whose touch fails. Which keys, and what each does, is set with the program |
| The encoder, its push, MENU, BACK | the mixer's link, opened read-only, which needs that link in the recovery kernel | the menu's focus, its yes, and the way back |

With a go found at the start the inputs are opened when the tool has ended. While any tool
runs the screen shows its progress and no row is taken.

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
program, as Core's `back` does.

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

`failed` is asked by the supervisor alone. All of the following is planned. The word is in
the kernel's and the loader's changes that have not landed; the give-up is to be specified
in the supervisor's document.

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
format a USB drive; let a drive go). Backup (a region to the stick). Self test (what the unit
itself can check, then its controls and lights with a person). Restart (to the player,
through the loader, power off).

Every row that changes the unit shows what will be done and takes a yes in a box, never
under the row.

- Laying the NAND out removes the release: its box says that the unit then has no player
  until an update puts one in, and the tools' contract gives the order it is done in.
- A USB drive's format has no tool yet. Planned with it: the yes names the drive by its
  socket, its size in bytes, its partition table's signature and its own name, since two
  sticks of one model share name and size; the tool is given the four and refuses another
  drive; it refuses the drive that holds a waiting go or an open set of saves unless that is
  said as well; the file system is exFAT, made by our own code, as the recovery image has no
  formatter. Its contract goes into the tools' document with the tool.

## The self test

One row of the menu, begun by a person and never by a start, a go or an update. It says of
each part of the unit whether it works. It writes nothing to the flash, asks nothing that is
heard, and changes no setting.

**A part is never said to pass that was not tested.** Each check ends as one of four:

| Result | Means |
|---|---|
| passed | what the check asks for was seen |
| failed | something else was seen, and it is said |
| not seen | a person was asked, and nothing came before the time or before they went on |
| not tested | the check could not be made, and why |

The whole is "passed" only when every check passed. Otherwise it is the count of each
result, with the failed ones first.

### By itself

These need no one, and run one after the other. A check that fails ends nothing.

| Check | Passes when | Shown beside it |
|---|---|---|
| The flash | `zlktr-state` ends done, `volumes` are laid out and attachable, every region is whole, and none has a `verified` of false | each region's bad blocks, corrected pages and most bits mended in a part: a chip wears, and no number of them is a failure here |
| The last start's end | `/sys/fs/pstore` holds no panic | the panic's first line |
| Each microcontroller's link that this kernel drives | over 5 s it answers, and neither the errors nor the bad checks of its `stats` move | the version it reports, which is not judged |
| The touch controller | its input device is there | |
| The USB hub | the hub and its sockets are in `/sys/bus/usb/devices` | the drive in each socket, by its name and size |
| The network | an address was given by DHCP | with none it is "not tested": the unit sees no cable, since its port is behind a switch with a fixed link |
| The display | the flip's event of [the attempt](#the-display) came | without it there is no menu to begin a self test from |
| The processor's temperature | it is under the kernel's first trip | the figure |

### With a person

Each step stands until it is done, until END is touched, until BACK is held for 2 s, or
until 60 s have gone with nothing moved. So a broken touch panel, a broken BACK, or both,
leaves a way out. While a step stands no control does what it does in the menu.

| Step | Asked | Passes when |
|---|---|---|
| The screen | whole pictures of red, green, blue, white and black | the person says each is even |
| The touch | a mark pressed in each corner and in the middle | each press is within 40 pixels of its mark, and is let go |
| The keys and pads | each of the decks' keys and pads, and each key beside the display, pressed once in any order, on a picture of the unit that marks what was seen | it was seen down, then up. One that is down when the step begins, and stays down, failed: it is stuck |
| The sliders and knobs the links tell | moved from end to end | both ends were reached, by the ranges [the links' document](../../deck/spec/links.md) gives |
| The encoder | turned both ways and pushed | a detent each way, and the push |
| The jogs | each turned both ways, touched and let go | the count moved each way, and the touch came and went |
| The lights | the steps of the charting probe ([the unit's checks](../../../unit.md#the-lights)) that this kernel can light, and the twelve lights on the SoC's lines | the person says it is as the step says |

- The power switch is not among the keys: turned off, it ends the machine. Its level is
  shown.
- The names and bytes of the controls and lights are the deck's own, from the control map and
  the lights' layouts, which move into the module both programs use. So a control that is
  added there is asked for here with no second list.
- The probe's walk of the lights (`:confirm`) is the same steps with the same words. They
  move to that module too, and the probe's own copy goes in the same change.

### What it must not do

| Rule | Because |
|---|---|
| The analogue mute is never asked open | a start from a cold unit has it closed, and nothing the SoC sends closes it again |
| The mixer is written nothing, in this step as in all others | its settings would move ([the inputs](#the-inputs)). So the lights and meters of the mixer section are "not tested" |
| The mixer's own test mode is never asked for | only a reset of the mixer leaves it |
| The erp node is opened for writing for the lights' steps alone, with the state call's `mute_off` 0, and closed after them | with no file open for writing the driver sends the lights dark and asks no release, so the close is also the way back to rest |
| It does not begin while a tool holds the unit's lock or a go is carried out | its flash check would read what is being written |
| A stop ends it at once | `zlktr-state` only reads, and the lights go dark with the node's close |

### The result

It is shown, said in the log line by line, and kept until the kernel ends. A row saves it to
a stick as `selftest.json`: each check's name, its result and what was seen. Nothing of the
unit's identity is in it. Nothing of it is written to the flash.

### How it is built

It is a step of its own beside the operation's, pure in the same way, in `src/maintenance/`
and not in zlktr-tools, since it knows the unit's controls. The operation has one more state
for it, in which no tool that writes can be started.

### What recovery lacks for it

The recovery kernel drives the erp controller and, in its change that has not landed, the
mixer's link and the touch. Until it also drives them, these are "not tested", by name:

| Part | Needs |
|---|---|
| The jogs: their links, wheels, touch, keys, lights and displays | the two nodes that its tree turns off; the driver is already built in |
| The twelve lights on the SoC's lines | the kernel's LED class and its driver for lines |
| The mixer section's faders, knobs and keys | nothing would do: its controller acts on them itself and tells the SoC only some switches and a channel's on-air flag |
| Sound, in and out | see [Open](#open) |

## Tests

| Level | What | Where |
|---|---|---|
| Unit | the operation's step: every input in every state; one tool at most; no write without a go; a stale line of another's tool, for which nothing is done; a stop during a write; with a go, the mark and the display before the tool, and the tool started at the attempt's word or when the 3 s are over, whichever is first; a line gone stale, the stop passed on, and the restart with `maintenance` asked only with the lock still held; no display with the mark found, and the backlight put out in each case that has no picture of the run's own; from every row of the start's table the first effect | zlktr-tools, host and 32-bit |
| Unit | the step run against a made-up tool and chip with cuts, restarts and the program ended at every point: it ends at the release or stops with a stated reason, never with two goes or two tools | zlktr-tools |
| Unit | the self test's step: each check's four results; the whole never "passed" with one not tested or not seen; a key stuck from the start; each way out of a step; no effect that writes the flash or the mixer or asks the mute, in any state; the controls asked for are exactly the map's | here, host and 32-bit |
| Unit | each screen's draw list and the painter's picture of it | ZLKTR-Core |
| Integration | the program built for the host with a display in memory and its inputs as lines, the real tools over a file that stands for the chip and a directory that stands for the stick: a whole update with its restarts made by ending and starting the program; the program ended in a write and started again; a display that does not open; with the supervisor beside it, a display lost in both forms (a call that never comes back, and one back with no flip), each with a go: the beat stays fresh, the tool is started when the 3 s are over, with the display thread stuck by then in the first form, runs once, the result is written, the go removed and the restart asked, with no screen; after the flip lost, a second start that opens no display; the same with a write longer than the heartbeat's limit and the watchdog's period together, which completes uncut; a stop passed on to a tool the program did not start, and not to another process that has its number; a tool that renews its line no more, which is told to stop and, holding the lock still, restarted away from, and the start after it showing the menu with the go left alone; a second copy started by hand; each screen's picture | here, in the Linux container |
| Machine | an area of its own, `maintenance`: the recovery image on the recovery kernel with a NAND file and a stick. The supervisor starts the program; the picture; a touch, the erp keys and the encoder at the far ends through the menu; `data` formatted; the program ended and started again, its last picture standing until the first frame of the new run; a start with the word `failed` on the kernel's line, the menu saying so; a run with no display, the backlight out, and the light given back by a run whose display comes into use; the self test with every control moved at the far ends, which passes what is there, and again with a key held down, a link that does not answer, replies that fail their check and a page of the flash past mending, each of which fails by name; a go carried out with no card in the tree, and with the end of a frame held back; "Back to the player" by kexec into the release | `zig build test-deck -Dtest-area=maintenance` |
| Machine | the real release, its root on UBIFS, to recovery and back by kexec, the volumes read back whole after one written | here |
| The unit | the two kexecs timed, heard and looked at; the menu by hand | by separate direction for each change to the unit |

No case asserts a time on the host's clock, and nothing of a test is compiled into the
program.

## Open

| Point | Settled by |
|---|---|
| That the mixer fills the encoder's and the keys' bytes before it has had a frame | the sitting in [the inputs](#the-inputs) |
| How long the panel is dark across a kexec, and what the new kernel's backlight driver does at its probe | the machine's picture, then one look at the unit |
| The pop at the outputs at a kexec, a restart and a power-off | the kernel's part of the stop made quiet, with its test; the outputs measured on the unit |
| The restart an update makes into the new loader is today's `recovery-reboot`, which restarts at once with the supervisor's stop not run and refuses while a stick is mounted; and the supervisor's own restart carries no word. So that restart is outside the one stop | a restart with a mode is asked of the supervisor. In an update the tool writes its note and syncs it, then asks; the supervisor runs its one stop, which lets the sticks go, and ends it with the restart and its mode; a stop that fails says so and restarts nothing, and the note still says which step is next. The tool's own restart, and its refusal while a stick is mounted, then go. To be specified in the supervisor's and the tools' documents |
| A tool that hangs while the program is given up, or whose note was not written because the program ended between starting it and noting it, is bounded by nothing: the unit waits for the switch, whose stop has the 85 s | not planned |
| A go can still be repeated after a hung step, in three ways. The word `maintenance` is lost with the power, so switching the unit off and on lets the go go on by itself once more. A restart made by the watchdog carries no word. And the loaders the unit holds today know no word: with `kernel_a` closed they start `kernel_b`, where the go goes on | the first is accepted, as a person did it. The third ends with the loader that reads the word. The second stays open |
| The 5 minutes: a failing stick can hold one read for about 3, worked out from the kernel's limits (30 s a try, up to six tries) | a stick that fails, measured |
| What the restart with `maintenance` comes to when the hung tool was writing `kernel_b` | the loader's order of sources, in the tools' cases of a cut |
| The 3 s the tool waits for the display are chosen: a mode set on this panel is not timed | the machine's count, then the unit |
| That the restart's mode outlasts the watchdog's reset | the unit, with the loader that reads it |
| The kernel's stop of the display after a lost commit, and the late restart it makes, are read in the source and not made to happen | the machine with the end of a frame held back |
| The self test makes no sound, so the outputs, the inputs, the converters and the DSP are "not tested" | sound would need the audio drivers in the recovery kernel and the mute opened there, which today the deck program alone does, and then the pop that the stop has to lose. Proposed: not before the quiet stop has landed, and then as a step with a yes of its own that says sound will come. The owner's to choose |
| Whether the memory is tested. A program can test only what the kernel lets it have, and not what it runs from | not planned. The loader could test all of it before Linux, which is the loader's to propose |
| How long the flash's check takes: every page is read twice, and `zlktr-state` has not run on the unit | the unit, read only |
| The 5 s, 40 pixels, 60 s and 2 s of the self test are chosen | the first run on the unit |
| Which of the mixer's switches it tells before it is given its start-up flag, which this program never gives | the sitting in [the inputs](#the-inputs) |
| The USB drive's format has no tool and no contract | the tool, with its contract in the tools' document ([the menu](#the-menu)) |
| A failing release still needs the Mac where no program is given up: its kernel or its supervisor fails, or its program fails more slowly than five times in 60 s. So does every failing release until the word `failed` is in the loader, the kernel and the supervisor | a count of failed starts, which is not built; and the three parts of the word |
| The kept picture, the close of the card that makes no commit and the word `failed` are read in a change to the kernel that has not landed. The loader's part of the word is in the tools' document's change, not landed either, and the supervisor's give-up is in no document yet | those changes landed, and the machine's case of a program ended with its picture standing |
| A unit that updates with no display is dark, and says nothing to a person in front of it | not planned |
