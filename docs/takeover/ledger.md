# xzii's wind-down ledger

What each position of xzii held when it stopped, as reported through "xzii - Orchestrator" on
2026-11-22. It is the positions' word, not checked here except where it says so. xzii's
`main` is final at `bfd982e7`; no position holds a lease or a kept machine; work in flight
is committed on its branch; no worktree or branch was removed. The branch verdicts and what
this means for the move are in [inventory.md](inventory.md).

A branch here is a **reference**: it is read when its piece moves, never merged or trusted
past what "Ran" says.

## Parked branches and what ran on them

| Branch | Position | Holds | Ran | Did not run |
|---|---|---|---|---|
| `disk-path-fixes` `757a8fd9` | Library/Disk | R1: `published.zig`, `grid.Table.read`, `waveform.Lane.stillValid` recheck by `fetchAdd(0, .acq_rel)`. R2: `Disk.handle` returns none, answer or loaded. R3: a load takes the lane and reservation at one point, after every refusal. Tests for R2, R3 | `zig fmt` only; its first commit `9637ddfa` did not compile until a rename | everything else: **unproven everywhere** |
| `migrate-tags` `26f246c9` | Library/Disk | `tags.zig` deleted; beatgrid and markers on core's tags; tempo through units | its gates ran (format, native tests, the deck check) but their results were lost with a stopped task, and the run then hung in the container's ARM tests | nothing is proven of it |
| `ninep-server` `1ddc2033` | 9P Streaming | core wired as `zlktr_core`; `deck/remote/server.zig` stand-in; `config.remote` | on `5144fdca`: whole check 400/0, host tests 517/518, deck build tests 449/459, docs | the head with main merged |
| `ninep-poc` `8ac04476` | 9P Streaming | a `deck-remote` thread on its own ring, port 564 behind `--remote`; and the deck streaming from a desktop: `--remote-from=<host:port>` and `--play=9p:<path>`, a stand-in blocking 9P client (pairing by a code file) feeding the disk thread's files, a remote page read synchronously as a FLAC fill is. All of it stand-ins and unsealed, not the design (the plan has the remote thread reading on its ring into the named page) | on that head: build; host tests 522 of 523; deck build tests 454 of 464. In the emulator a kept deck paired with the desktop's `zlktr serve`, opened an 8 s 16-bit stereo WAV and played it on deck 1 (352,800 frames, 58 pages, no failed read, no starved block) | the audio at the link was not captured; 12 underruns at host load 17 to 24; nothing on the unit |
| `timing-midi-in` `65ef62ba` | Timing | MIDI clock in on a USB-A device with the kernel's stamps (`deck/platform/rawmidi.zig`); ports by a device's directions; counters `midi_in_ticks`, `midi_in_tempo_ubpm` | on `55b1c46d`: native tests, deck check, fmt, build, `--sole startup,timing,midi_clock` 34/0 | build and whole check on the head; the deck with an out-only device (the emulator's `ways=out` is ready). The head adds a fact measured on the emulator: a one-direction USB MIDI device's missing direction refuses a non-blocking open with EBUSY, not ENXIO, and a blocking open hangs; the deck's opens are non-blocking |
| `timing-peers` `142567d6` | Timing | the check's two-machine phase on the emulator's wire; the `abl_link_pair` case; sits on `timing-midi-in` at `be1ae842`, without the EBUSY fix | the Python unit suite (145) | the pair case never ran; multicast over the wire unmeasured |
| `outputs-after-ready` `73161656` | Mixer | trial: outputs up a second after full control | host tests; whole check 306/1 (the one since fixed) | not heard on the unit; Colin never said whether the wait stays |
| `trial-takeover-at-probe` `07c2a9df` | Mixer | trial, never for main: the display taken over at probe on a diagnostic kernel | emulator subset 49/0 | not heard on the unit |
| `trial-deck2-own-core` `d74cb632` | Runtime/Supervisor | trial, never for main: deck 2 on core 2 | kernel audio 8+8 (numbers in xz-linux's audio spec) | the layout decision is Colin's |
| `mcu-fresh-frame-on-main` `0c3b4a3b` | Audio/Deck | a new frame after every read; superseded by the driver's counter | frame tests | never on the unit |
| `kernel-no-stock-a` `b9ef47e2` | kernel | `kernel.lock` at key `02a7a410…` | build; whole check 400/0 | the release variant has never booted |
| `package-no-format` `de22698d` | Orchestrator | the package spec without `format` | | |
| `bench/jog-display-capture` `3442764a` | UI/Interaction | an earlier draft of main's `346e1284`, the jog display's records. What main lacks: the evidence write-up (240x240 artwork JPEGs rebuilt byte for byte from two stock track loads; a generated 561-byte artwork seen on the right deck's jog, which shows custom artwork, not a whole-LCD framebuffer) and `unit_capture/jog_display/probe.zig`, a bounded sender under the stock software that plays 148-byte frames to the jog driver | | committed unmerged on Colin's word |

In zlktr-core: core's `main` is at `bf5644d` (2026-11-22) and holds the tags reader, the 9P
codec, CPace, the plan9port vectors, the Serato decoders, the config codec, `ninep-machine`
and `ninep-stat`, its review of xzii, and the desktop's shared specs. Core merges a verified
branch without waiting on Colin. zlktr-xz builds and passes against it (checked at
`b195640`). xzii's parked `ninep-poc` builds against core's main as it stands.

## Tasks left active

| Task | Position | Where it stands |
|---|---|---|
| `deck.database` | Library Database | D3 (open) built with 5 host tests, uncalled. D4 to D8 never started; D4 waits on the desktop's `schema.sql` |
| `deck.synth-listen` | Resynthesis | renders of recorded music wait on Colin's R4; plan steps 2 to 7 not started |
| `deck.decode-compressed` | Library/Disk | FLAC on main; MP3 not started, decoder undecided |
| `deck.timing-grid` | Library/Disk | done on main; its state never moved |
| `deck.timing-link-adapter` | Timing | landed (`6da0a910`); its state never moved |
| `deck.mixer-thread` | Mixer | the written side not built; waits on the kernel's `mculink.tx-fields` and `tx-ring` |
| `deck.direction` | Audio/Deck | slip landed, host tests only. Left: slip audio kept resident, scratch under slip, backspin; to be done in the deck-kinds shape |
| `deck.touch-input` | UI/Interaction | first point and the pressure rule landed; hold, drag and push wait on a finger's pressure measured on the unit |
| `deck.io-thread` | UI/Interaction | built; bindings beyond TEMPO and browse wait on the control map |
| `deck.view-modes` | UI/Interaction | layout, rows, apply, scroll, playhead landed. Not built: selection controls, the playhead drag, a display case a mode |
| `bench.control-map`, `bench.output-map`, `bench.mixer-route` | UI/Interaction | wait on sittings at the unit; `mixer-route` could pass to Mixer |
| `deck.rt-from-core` | Runtime/Supervisor | blocked on core in the build: now stream B here |

## Unproven on the unit

| Area | What |
|---|---|
| Timing | everything since the timing thread: the unit's image predates it. Link peers, MIDI devices, the Ethernet measurement, the USB-A socket order, the follow stage |
| 9P | all of it: the round trip, throughput, CPace on the A9, ChaCha20-Poly1305 a page; the sealed record is not built |
| Resynthesis | all of it |
| Disk | the write path beside playing lanes; the program with SQLite and musl starting its threads; R1 to R3; FLAC measures (page fill with reads, a reverse lane, a load with every point); a pull during a write; eject; two sticks |
| Database | hot-journal rollback, a read-only stick, out of memory, the SQLite heap (16 MiB is a guess) and stack, one file against two, the scan |
| Audio | two periods as the default (two-minute runs at 4 and 2 periods had no underrun; the ten-minute run with sliders moving waits on Colin); the 8 s window with a stick being read; slip; latency after the SoC. The stopped clock **is** shown on the unit |
| Mixer | the cold-start click at 4.9 s, cause unknown; the loan and recall of the mixer node against the real rebind; which power-frame fields the controller reads |
| Display | the 256-command budget with markers; `scanoutNs` against the panel's delay; the line command's look, the drag look, the face's new marks |
| UI | smooth beat lines; the usb apply action; the pressure rule on the unit's chip; the view modes |
| Runtime/Supervisor | never loaded: our udhcpc script and zcip, `lo`, the io_uring requirement and the diagnostic end, the serial getty, piecewise arena release, stop during start, the exit log. **The first load of an image with the udhcpc script is made with someone able to power-cycle the unit.** Proven: the hold file, the IRQ placement, the disk thread on core 2 |

## Bugs and dead code the positions named, beyond the docs and core's review

| Position | Finding |
|---|---|
| Library/Disk | `Disk.load` writes the lane's path slot before deciding: a `lane_in_use` refusal overwrites a loaded lane's path, and later log lines name the wrong file |
| Library/Disk | `waveform.Lane`'s generation means the opposite of `Published`'s: a third seqlock contract |
| Library/Disk | `disk.Request`'s `stick_added`, `stick_removed`, `save_config` are the runtime's requests passing through the machine; they want their own union (R17) |
| Library/Disk | `config_file.Source.stick` is `.drive` in core; the answer `ready` should be `opened` |
| Audio/Deck | reported as: a lane plays a file's frames one for one, so a 48 kHz file plays about 9% fast. Corrected by stream S from the code: xzii's `main` refuses a file whose rate is not the output's at the load (`stream/wav.zig:70`, checked; `aiff.zig:59`, `flac.zig:106`), so nothing plays fast; a file at another rate does not play at all until the sinc engine exists |
| Audio/Deck | `ring-probe`'s default run measures two rejected ring-write paths; the test build's 1,024-frame period exists only for emulator stalls; the jog links' idle frames are from mid-session, not the stock start |
| UI/Interaction | the painter's 32-texel lane slot is stretched across wide lanes (up to 536 px), so a wide lane shows 32 waveform columns: the atlas needs the layout's width |
| UI/Interaction | `Controller.deck_views` is really track names; `beats.max_beats` and `place.Scroll` each carry a row size |
| Timing | `Inputs.link_has_address` is always true, so `link_no_address` cannot be raised; `midi.Reader.passed_over` and `in_frames_passed` are counted and never published; faults `midi_in_silent` and `clock_gone` reach no counter or screen; `net_probe.zig` exists for a measurement never run |
| Mixer | `MixerSource.States`' `transfer` no longer measures clocking under changed-only delivery; `config.runtime.mixer_*` configure a timing-thread source; `Panel.zig` is the I/O thread's whole microcontroller side |
| Display/GPU | the 2D encoder, `Device.submit2d` and gfx-probe's 2D cases serve only the probe; `gfx/font.zig` is a stand-in until blocks are baked; two `max_commands` |
| Database | `sqlite.zig`'s `startForTests` is a test helper inside library code; asset kind numbers are declared in both `measure_library.zig` and `make_library.py`; `config.library`'s numbers are guesses but the page size |
| Resynthesis | `deck.worker-ring` and `deck.synth-in-engine` are one task, the seam; `dsp/biquad.zig` serves only what step 3 removes; render's parts and pass switches are for tests only |
| 9P Streaming | `--remote` must not survive past the seal; the development pairing goes with the screen's code; `remote-plan.md`'s R4 to R7 duplicate `streaming-plan.md`'s N1 to N11 |
| Runtime/Supervisor | the audio core is written twice (the supervisor's plan and `board.zig`); `runtime-plan.md`'s open list and stages are stale; the recovery image's SSH server stalls about 3 boots in 290, each stalled connection exactly 132 s |

## Waiting on Colin, as the positions report

| Position | Question |
|---|---|
| Audio/Deck, UI | deck kinds D1 to D7; three slip feel choices; the ten-minute two-period run |
| Resynthesis | R1, R2's ranges, R3 (an unfinished sentence), R4 |
| Display/GPU | the font decisions |
| Library/Disk | the MP3 decoder |
| Mixer | whether the one-second unmute wait stays; the two trial boots |
| Runtime/Supervisor | the core-a-deck layout; the USB gadget's identity; the lock decisions |
| UI/Interaction | delete on the deck and its confirmation; ending a visit while a deck plays from it; which USB-A socket is the hub's port 1 |
| 9P Streaming, Runtime/Supervisor | the venue lock and everything under it is parked (Colin, 2026-11-22): pairing and keying are rethought first; the desktop signing a key on a library stays. The lock's open questions wait on that rethink |
| Timing | the wired peer (T2) |
