# Colin's decisions

This is the one record of what Colin has decided for zlktr-xz. Each entry has his own words or
the option he picked, the date, and how the answer reached us. Every plan and spec links here
and cites a decision by its id (D1, D2, ...). It does not restate the decision in other words.

- Only Colin adds a decision or confirms one. A session or the coordinator may write an entry
  down, but only from his words found in a transcript. It is never written from what another
  session says he said.
- A decision he replaces is marked "superseded by Dn". It stays here and is never deleted.
- A choice made by a session or the coordinator goes under
  [Not his](#not-his-defaults-set-by-sessions-or-the-coordinator), never in the tables.
- Where two records of his disagree, the entry points to [Conflicts for Colin](#conflicts-for-colin).
  Nothing is built on either side until he answers.

How to read the columns:

- **Date** is local time (UTC−5), the day he wrote or picked the answer. The transcripts are
  stamped in UTC, so an answer late in the evening can carry the next day's date there.
- **His words** are copied exactly, spelling and all, cut only where "..." stands. Where he
  picked an option without writing anything, the entry says "option chosen: X; no words of
  his". An option's label or description is the asking session's text, not his.
- **Channel** names the session he answered: in a chat message ("direct"), by picking an
  answer to a question that session asked him ("AskUserQuestion"), or through another session
  ("relayed by"). Sessions go by their names in [state.md](state.md). "The coordinator" is the
  session `zlktr-xz`. "The kernel's session" is xz-linux's main session.
- **Status:**
  - *confirmed*: his own words, or his own pick of an option, found in a transcript;
  - *unconfirmed*: relayed or "as proposed", and none of his words found;
  - *superseded by Dn*: replaced by a later answer of his.
- **Applied** is where the decision is written or built today, as file:line in this tree
  (`docs/components/deck/` is shortened to `deck/`).

The sources were read on 2026-11-24 at `main` `caec554`. They were the zlktr-xz session
transcripts (the main checkout and every worktree), plus the transcripts of xz-linux,
xzii-services, zlktr-core and xzii for answers that bear on this project.

## Build and process

| Id | Date | Decision | His words | Channel | Status | Applied |
|---|---|---|---|---|---|---|
| D1 | 2026-11-22 | xzii's open branches (`disk-path-fixes`, `ninep-server`, `migrate-tags`) land in zlktr-xz, not xzii | "1, land these here, as we wind down and implement here." | direct, the coordinator | confirmed | inventory.md:495 (decision 1) |
| D2 | 2026-11-22 | A fresh repository; xzii stays the read-only record | "2. fresh repo." | direct, the coordinator | confirmed | inventory.md:496 (decision 2) |
| D3 | 2026-11-22 | Every program under `src/<program>/` | "3. src/<program> works." | direct, the coordinator | confirmed | inventory.md:498 (decision 4); AGENTS.md |
| D4 | 2026-11-22 | A branch that passes review and the checks is merged without asking him | "merge when everything passes review, I don't want to approve development." (Also to zlktr-core's session the same day: "I don't ever want to approve a merge again.") | direct, the coordinator | confirmed | AGENTS.md, "How work reaches main", 3 |
| D5 | 2026-11-22 or before | One consistent path: nothing test-only, no wrappers, no legacy, no second path | "delete them and anything that is only called by a test. all wrappers, legacy, bifurcated code paths need to be fixed. There needs to be a single consistent path used throughout the project and it can be obfuscated by unused code." | direct, "zlktr-xz migration development" (the stream A, B and H session). Found only in that session's own summary of its earlier conversation; the raw message is not kept | confirmed (quoted in the session's summary) | AGENTS.md, "How a piece moves from xzii". Its sentence on built-ahead code is not in these words (Not his, N42) |
| D6 | 2026-11-22 or before | The programs are Linux only: no `is_linux` branch, no skipped test | option chosen: "Linux only (Recommended)"; no words of his | AskUserQuestion, "zlktr-xz migration development" (in its summary) | confirmed (option) | AGENTS.md, "Before a change is handed over"; inventory.md:505 (decision 12) |
| D7 | 2026-11-22 or before | The 32-bit tests run on the emulator, as their own suite, when asked, never skipped | "run it in the emulator, make sure we don't always have to run these tests, but don't skip. Make sure we have a rambo style build where we can have test suites. We are getting very slowed down by having to wait for an emulator." | direct, "zlktr-xz migration development" (in its summary) | confirmed (quoted in the session's summary) | AGENTS.md; `zbuild/tests.zig`; inventory.md:504 (decision 11) |
| D8 | 2026-11-22 or before | Size is looked at as a whole when the root image runs short, not piece by piece | "I'm thinking we have about 3 mb of room with uncompressed. When we actually run into space issues will we revisit this a bit more holistically." | direct, "zlktr-xz migration development" (in its summary) | confirmed for the size rule. That the supervisor keeps its safety checks (ReleaseSafe) is that session's reading: the words do not say it | inventory.md:506 (decision 13) |
| D9 | 2026-11-22 | A test's bytes are made in the test, saying what the test is for; one captured sample at most | "I don't love it. Like not a direct copy, maybe explain what the test is for, like the power rail or w/e. 1 max." | direct, the coordinator | confirmed | AGENTS.md, "Test data and the program's numbers" |
| D10 | 2026-11-22 | The program's numbers: a config file, or a compile-time parameter | "Not sure explain. like pid? compile time? Let me know why you fronted with config, I don't find anything too bad about it." | direct, the coordinator | unconfirmed: his words ask a question; no later answer found. The AGENTS.md rule is a reading (N41) | AGENTS.md, "Test data and the program's numbers" |
| D11 | 2026-11-22 | No third emulator place now. Revisit the process: how granular the tests are, and what a merge needs | "I don't think we can get there, mainly because we keep having them fall over, and a failed test turns into hours because it gets behind a full suite blocking everything when testing again. We need to revisit this process, and how granular our tests are, and what is needed to merge.  A third isn't going to fix anything right now." | direct, the coordinator | confirmed. See C9 | AGENTS.md, "What a change needs before it is merged"; inventory.md:511 (decision 18) |
| D12 | 2026-11-22 | A third lease place may be added so that it can be measured | "2. sure, yes, but it if this becomes a timing issue with tests, we'll need to bring this up in emulator tuning." | direct, Development machine setup | confirmed. See C9 | inventory.md:511; measured unsound and removed (state.md on `main`, line 121) |
| D13 | 2026-11-22 | Every cache on the project's drive; fail loudly, with no fallback | "We need to make sure we are using the drive this project is located in for all cached data, this means vscode, qemu, uv, zig, everything should using this drive." Then: "Fail loudly, this machine isn't expected to move." | direct, Development machine setup | confirmed | the dotfiles (outside this tree) |
| D14 | 2026-11-22 | Report the Zig compiler crash upstream | "I don't see why not,  What are we doing that's crashing the compiler?" | direct, the coordinator | unconfirmed: these words follow his answer on the third lease place. That they answer the coordinator's question 12 (report it upstream) is inference | [zig-strip-inline-issue-draft.md](zig-strip-inline-issue-draft.md), not posted |
| D15 | 2026-11-24 | No SSH tunnel to his machine; ask him to start the server | "I hate that, completely hate it. If I need to run the server, let me know." | direct, xzii-services | confirmed | deck/notes/files-plan.md (V7, "no tunnel"); state.md, "Next at the unit" 5 |
| D16 | 2026-11-24 | zlktr-xz packages, selects and kexecs its own images on the unit, without asking each time | "`zlktr-xz drives its own images` I thought this was already agreed upon, and the entire reason for building the tools was for sessions to use the controller. I want this fixed now." (to xzii-services). Option chosen, to the coordinator: "Yes, drive it yourself" | direct, xzii-services; AskUserQuestion, the coordinator | confirmed | state.md, "On the unit" |
| D17 | 2026-11-24 | Testing on the unit, rebuilding and rebooting it are done without asking | "why ... is it a problem to test on the unit? Great, it crashed. Rebuild and reboot it." | direct, the coordinator | confirmed | state.md, "On the unit" |
| D18 | 2026-11-24 | `../xz-vault` holds what is kept but never checked in, organized | "It's basically anything that is somewhat sensitive, can't distribute, doesn't make sense to check in, etc. This doesn't mean it's a dumping ground. Make sure this is organized." The name: option chosen, "xz-vault (Recommended)" | direct and AskUserQuestion, the coordinator | confirmed | AGENTS.md, "Never in a commit or a message" |
| D19 | 2026-11-24 | Link bytes copied from the stock software and not understood may stay, labelled as copied, until a capture explains them | option chosen: "Yes, labelled as copied"; no words of his. The option said: "Keep them, field by field, with which parts are understood and which are only copied" | AskUserQuestion, the coordinator | confirmed (option) | AGENTS.md, "Test data" (in this branch); deck/notes/jog-plan.md:25; jog-display-plan.md:204; `src/deck/links/idle_frames.zig:22` labels every unnamed byte with one blanket line, which is less than "field by field" |

## Deck and engine

| Id | Date | Decision | His words | Channel | Status | Applied |
|---|---|---|---|---|---|---|
| D20 | 2026-11-22 | The prototype's deck: a stereo file through the windowed-sinc engine, with stems kept in view | "a stereo file for now the passes through the window sinc module works here. Let's make sure we can scale the abstraction out to stems with many lanes in a deck." | direct, Prototype refactoring (its Q1) | confirmed. "The engine is released" (R15, R20, R23, R24) is a reading (N40) | deck/notes/prototype-plan.md:499; inventory.md:514 (decision 21). Inventory decision 3 ("Yours") was never updated |
| D21 | 2026-11-22 | A file at another sample rate plays, converted to 44,100 Hz once, at the load, by the same engine | "We can now play other sample rates." Then: "Ok, so I thought we were going to down sample everything to 44100 when loaded into the cache." and "we'll use the same engine, but convert once on load." | direct, Sinc engine | confirmed. Which rates is not his (N45) | deck/notes/sinc-plan.md:261 (S7); deck/spec/sinc.md:257; deck/spec/files.md:390 |
| D22 | 2026-11-22 | The resampler's kernel: 32 taps | "32 is probable also fine." | direct, Sinc engine | confirmed | deck/spec/sinc.md:59; `config.zig:423` |
| D23 | 2026-11-22 | Back at exactly 1× forwards, the deck moves onto the nearest whole frame | "yes on whole frame. I was thinkng about this, and I don't think it's optimal, but it works for now, if you have suggestions, let me know." | direct, Sinc engine | confirmed | deck/spec/engine.md:192; `engine/block.zig:89` |
| D24 | 2026-11-22 | A deck below a threshold speed is silent; the threshold is tuned later | "we can tun this as some slow speed stuff wil be wanted, but silence and a certain thresh hold works. we can tune later." | AskUserQuestion (typed), Sinc engine | confirmed | deck/spec/engine.md:54, :188; `config.deck.still_below` |
| D25 | 2026-11-22 | Overlapping pages, so that a read never lands on a page's edge | "Ok, this reminded me of buffer overlap offset, depending on incrementing co drecementizg will select the page, that way you never land on the edge." | AskUserQuestion (typed), Sinc engine | superseded by D79 | not built |
| D26 | 2026-11-23 | The speed changes smoothly: a straight line across each block | "it needs to be smooth, this is what's going to drive scratching, spin downs, etc." Then option chosen: "Line across the block (Recommended)" | direct and AskUserQuestion, Sinc engine | confirmed. "Only applies while speed is being moved by the wheel or a brake" is the option's text, not his words (see N10) | deck/notes/sinc-plan.md:260 (S6); deck/spec/engine.md:193; deck/spec/deck.md:161 |
| D27 | 2026-11-23 | No ramp at a cue: it plays from its frame | "no ramp, if something is a cue, it starts playing from there, filter and catch artifacts." | direct, Sinc engine | confirmed | deck/spec/deck.md:119; deck/notes/deck-thread-plan.md:539 (DQ6) |
| D28 | 2026-11-23 | Cuts stay exact. They are counted and logged, and a filter is added only where one is heard | option chosen: "Count them, decide by ear"; no words of his. Its text: "No extra processing now. Cuts stay exact; we count and log where they happen, listen on the unit, and add a filter only where one is actually heard." | AskUserQuestion, Sinc engine | confirmed (option) | deck/spec/engine.md:194. deck/spec/deck-thread.md:88 and `lifecycle.zig:419` quote "count them and log where they happen" as his words; that phrase is stitched from the option's text |
| D29 | 2026-11-23 | PLAY from stopped stays an exact cut; snapping hot cues to a zero crossing comes later | "leave cut as is, there should be a feature at some point to snap hot cue point at zero crossing." | AskUserQuestion (typed), Deck thread | confirmed | deck/notes/deck-thread-plan.md:274, "What is kept open" |
| D30 | 2026-11-23 | The deck's state lives in its thread; others hear what it broadcasts | "q1. yes, deck state is in the thread, messages are board case about it." | direct, Deck thread (DQ1) | confirmed. Who writes the controls thread is not his (N39) | deck/notes/deck-thread-plan.md:534 |
| D31 | 2026-11-23 | Before PLAY and LOAD are charted, no stand-in goes in the program: unit tests, and mocks of the same interface | "q2 In a test this can be a unit test. e2e should receive the input, but mocks are fine if they replicate the api.." | direct, Deck thread (DQ2) | confirmed | deck/notes/deck-thread-plan.md:535; controls-plan.md:188 (KQ1) |
| D32 | 2026-11-23 | Two periods a buffer, checked on the unit | "q3. 2 was was thought to be adequate, I agree. Let make sure this works, and we can adjust." | direct, Deck thread (DQ3) | confirmed | deck/spec/audio.md:137; `config.zig:350` |
| D33 | 2026-11-23 | Both decks share a core until the unit is measured | "q4. we can always change this. Let's figure out where we stand on the unit." | direct, Deck thread (DQ4) | confirmed | deck/notes/deck-thread-plan.md:537 |
| D34 | 2026-11-23 | Who brings the analogue outputs up: the kernel's driver | "q5. kernel ultimately does, driver specifically." | direct, Deck thread (DQ5) | superseded by D35, for Colin to confirm (C1) | deck/notes/deck-thread-plan.md:538 |
| D35 | 2026-11-23 | The outputs stay the program's: it brings them up and down through the link driver's call; the driver sends nothing of its own | option chosen: "Keep it as it is"; no words of his. The question set out the change D34 implied and called it a reversal of his 2026-11-20 decision (D36) | AskUserQuestion, the kernel's session. This is direct; the docs say "relayed by the coordinator" | confirmed (option). See C1 | deck/notes/controls-plan.md:34; deck-thread-plan.md:538; `config.zig:281` |
| D36 | 2026-11-20 | The program brings the audio up and takes it down. The kernel sends the power controller nothing; the program unmutes when it is ready | "Wait, this is starting to get muddled. I thought that was on an already unpowered unit. The program should bring the audio online, and close down at end. The kernel and supervisor shouldn't be doing this." Options chosen the same minute: "Kernel sends nothing", "Unmute when ready" | direct and AskUserQuestion, an xzii session (the mixer's) | confirmed (words and options) | xz-linux's link spec; not met by `config.control.outputs_after_ms` (N12) |
| D37 | 2026-11-17 | The switch-off fades and gets out | "4. fade, unmount, and get out. Power switch means everything is coming down now." | direct, an xzii session | confirmed. The wider rule cited from xzii's audio spec, "Nothing but a switch-off fades", has no words of his found | deck/spec/deck.md:119 |

## Jog and controls

| Id | Date | Decision | His words | Channel | Status | Applied |
|---|---|---|---|---|---|---|
| D38 | 2026-11-23 | The wheel's scope: scratch, with brake and start; SHIFT turns the brake knob into the start knob; a 0.5 s cool-down; three modes; SHIFT and the wheel scrub the track; no drift | "I would like to get jog wheel scratch wired up and working, this can also land with braking and start. holding shift while adjusting the brake changes the start, allow a 0.5 sec cool down on shift + pot/encoder controls, this might be the only one though. the jog wheel is also going to need some state, is it in nudge, cdj or vinyl mode, and then shift + jog encoder is track scrub. scratch needs to ensure it handles spins, potentially slow movements, keep it's position and not drift, and this may require tuning." | direct, Prototype refactoring | confirmed | deck/notes/jog-plan.md:9; `config.zig:256` |
| D39 | 2026-11-23 | The modes: VINYL and CDJ, nudge at the rim, three states inside; CDJ cumulative; nudge a few percent; scrub overrides and keeps the touch | "vinyl/cdj, nudge just the rim, but internally these are three distinct states. cdj mode is cumulative, in that it gets progressively faster or slower. nudge is within a few percent. Scrub over rides, but touch is preserved." | AskUserQuestion (typed), Prototype refactoring | confirmed. The nudge's 4% is not his (N4) | deck/spec/deck.md:35; deck/notes/jog-modes.md:11 |
| D40 | 2026-11-23 | One turn of the platter is a 33 1/3 rpm record's, as a setting | "this should be a setting, but 33.3 for now." | AskUserQuestion (typed), Prototype refactoring | confirmed | `config.zig:192`; deck/spec/deck.md:213 |
| D41 | 2026-11-23 | Brake and start each run 0 to 5 s, with an on-screen selector | "0-5, but it should show a selector as well for 1/4 1/2 instant lock etc." (He was offered 0 to 3 s as the recommendation.) | AskUserQuestion (typed), Prototype refactoring | confirmed | `config.zig:266`; deck/notes/jog-plan.md:27 |
| D42 | 2026-11-23 | In that selector, 1/4 and 1/2 are beats, and "lock" keeps the time locked to the beat | option chosen: "Beats; lock = tempo-synced"; no words of his | AskUserQuestion, Prototype refactoring | confirmed (option). See C7 | deck/spec/deck.md:212; deck/notes/deck-thread-plan.md, "What is kept open" |
| D43 | 2026-11-23 | CDJ's bend holds after the turning stops, until something resets it | option chosen: "Holds until reset"; no words of his | AskUserQuestion, Prototype refactoring | superseded by D48 and D51 | deck/notes/jog-plan.md:22 |
| D44 | 2026-11-23 | The deck thread reads the jog wheel itself | "It reads off the job wheel and anything else signaling changing the rendering parameters, sets, rerenders, and feeds  frames." (from his brief of the deck thread) | direct, Deck thread | confirmed. See D55 and N8 | deck/notes/prototype-plan.md:233 |
| D45 | 2026-11-22 | The deck turns the wheel into a speed, by a multiplier tied to a config | "This is going to be the deck and a multiplier tied to a config." | direct, the coordinator | confirmed. See C3 | inventory.md:510 (decision 17); deck/notes/sinc-plan.md:202; prototype-plan.md:228 |
| D46 | 2026-11-24 | CDJ fits the existing abstractions and only adjusts the tempo; TEMPO RESET clears it | "I don't like the way the cdj module is architected, it should cleanly fit into the current abstractions and simply adjust the tempo. tempo reset then clears it. that's it." | AskUserQuestion (typed), the coordinator | superseded in part by D51 (what TEMPO RESET does). See C4 | deck/notes/jog-plan.md:23; deck/spec/deck.md:43; `engine/command.zig:21` |
| D47 | 2026-11-24 | CDJ is the tempo plus the bend, the tempo picking up to the speed; a spec of every mode first | "I don't think I'm explaining the cdj it's temp + bend. it's like speeding up and having the tempo pick up to it. let's make sure we have specs for each mode." | direct, the coordinator | confirmed. See C2 | deck/notes/jog-modes.md:8 |
| D48 | 2026-11-24 | CDJ: the counts turned are summed; the bend moves into the tempo while the heard speed holds; letting go of the top does nothing of its own | options chosen: "Counts turned, summed (Recommended)" (MQ12), "Bend moves into tempo (Recommended)" (MQ2), "Nothing of its own (Recommended)" (MQ3); no words of his | AskUserQuestion, the coordinator | confirmed (options) | deck/notes/jog-modes.md:222-225 |
| D49 | 2026-11-24 | CDJ: the tempo picks up to the bend at once | option chosen: "At once" (MQ1), over the recommended "About a second" (63% in 1 s); no words of his | AskUserQuestion, the coordinator | superseded by D110 | deck/notes/jog-modes.md:224; deck/spec/deck.md:43 lists it among his words |
| D50 | 2026-11-24 | A hand on the top engages the tempo lock; the slider does nothing until the lock is off | "tempo lock should engage when a hand touches the top, the slider would be inactive until disabled." | AskUserQuestion (typed), the coordinator (MQ13) | confirmed | deck/notes/jog-modes.md:226; `control/step.zig:160`; `control/tempo.zig:43` |
| D51 | 2026-11-24 | TEMPO RESET sets 0; SHIFT with TEMPO RESET locks the tempo; one press unlocks. All of it on the deck's one tempo | "the tempo reset is just the tempo lock toggle, normally tempo reset sets to zero, shift + reset locks tempo, one click disables. this all should be working on the deck's tempo value, not cdj mode value or something." | AskUserQuestion (typed), the coordinator (MQ11) | confirmed | deck/notes/jog-modes.md:227; `control/tempo.zig:82` |
| D52 | 2026-11-24 | Every change of the tempo while playing takes effect at once | option chosen: "Always at once" (MQ5, MQ9), over the recommended "Over the start time"; no words of his | AskUserQuestion, the coordinator | confirmed (option). deck/spec/deck.md:107 and `engine/deck.zig:227` quote the option's label as his words | deck/notes/jog-modes.md:228 |
| D53 | 2026-11-24 | The lock's details: CDJ mode only; after an unlock, the slider catches up; after a reset, it catches up from 0; a load keeps the lock; TEMPO RESET in SHIFT's cool-down resets | options chosen: "CDJ mode only (Recommended)", "Stays; slider catches up (Recommended)", "Slider catches up from 0 (Recommended)", "Load keeps lock; cool-down resets (Recommended)"; no words of his | AskUserQuestion, the coordinator (LQ1 to LQ5) | confirmed (options). jog-modes.md says "as proposed", which is right: these are his picks | deck/notes/jog-modes.md:231-235; `control/tempo.zig:48` |
| D54 | 2026-11-24 | The brake knob keeps its catch-up, even though it looked dead on the unit | "I turned the knob both directions all the way, and I am not seeing anything change on the time. Have the other session investigate. The settings panel isn't quite right and releasing. Keep the same catch up." He wrote this to a question that described the power-on case: after power-on a turn changes nothing until the knob reaches the held value | AskUserQuestion (typed), Jog wheel interface | confirmed. Whether it settles the power-on case is for him to say (N1) | `control/brakes.zig:48-51`; deck/notes/jog-plan.md:163, which still calls it the coordinator's default |
| D55 | 2026-11-24 | Each deck's own thread reads its jog link | "`Deck threads read their jog` <- yes, why wasn't this implemented?" (to the jog session). Option chosen, to the coordinator: "Yes, decks read their jog", in the shape asked: the controls thread opens the link and lends it, writes the jog's display and publishes the mode and SHIFT; the deck reads the replies each turn and decides hold, nudge or scrub | AskUserQuestion (typed), Jog wheel interface; AskUserQuestion, the coordinator | confirmed | not applied: deck/notes/deck-thread-plan.md:499-502 and `threads/Controls.zig` still read the wheel on the controls thread (N8) |
| D56 | 2026-11-24 | A scratch follows exactly what the wheel does | "You basically want to track exactly what the jog wheel is doing. Maybe the sinc needs to be more adaptive. Oh, quick movements totally cut out." | direct, Jog wheel interface | confirmed (a requirement, after the first try on the unit) | no spec yet |
| D110 | 2026-11-25 | CDJ: the tempo climbs to the bend; the pitch bends at once and the tempo catches up, heard settling | option chosen: "Tempo climbs to it" ("The pitch bends at once, and the tempo catches up over about a second, so you hear it settle"), asked against his "it's like speeding up and having the tempo pick up to it" (D47) and the earlier "At once" (D49) | AskUserQuestion, the coordinator | superseded by D114 the same day: he corrected the pick | to be written in spec/controls.md and spec/deck.md |
| D111 | 2026-11-25 | Who turns the jog into a speed is not settled: Colin reviews the CDJ and scratch code, its assumptions and its implementation, before more is built; the basics first | "I want to review the cdj code. Scratch is just not working correctly, and I don't think the base abstractions are nailed. It doesn't track press after a spin. Has a tendency to wander after holding the jog down for a while. Still warbles. Etc. Etc. Let's make sure we have the basics, and I want to review the assumptions and implementation of the cdj code." | AskUserQuestion (typed), the coordinator | confirmed; C3 stays open until his review | the jog review (deck/notes/jog-review.md) |
| D112 | 2026-11-25 | Letting go of a held platter: a configurable ramp, "scratch" beside brake, set on the brake and start setting (the overlay), not on the side; set once to preference | "configurable, scratch + brake. appears on the brake start setting, not the side. I image this is a set once to preference for of situation." Reading (the coordinator's, to be confirmed with the spec): a let-go time of its own, kept with the settings and set in the brake/start overlay, not by the VINYL SPEED ADJUST knob on the side | AskUserQuestion (typed), the coordinator | confirmed (his words); the reading unconfirmed | replaces jog-modes.md:87 (let-go through the brake/start times, N-listed) |
| D114 | 2026-11-25 | CDJ: the tempo is adjusted as the jog is spun and matches it; it does not catch up afterwards | "wait wait wait. cdj need to adjust tempo as spun and match, it doesn't catch up." (correcting his "Tempo climbs to it" pick, D110, minutes earlier) | direct, the coordinator | confirmed; supersedes D110; settles C2 | to be written in spec/controls.md and spec/deck.md |
| D115 | 2026-11-25 | Once the jog's fields are verified, the jog and controls are fully refactored around one state machine that says how the controls behave and gates which actions apply; the jog's state persists, and a spin is a continuation of the scratch state, not a different thing | "when work sorts on this it needs to be fully refactored along with the state machine tracking how the controls are to behave and properly gate which actions, and persist that as spin shouldn't be a different thing, but a continuation of the scrotch state." (after the jog review, D111; "scrotch" is his typing of scratch) | direct, the coordinator | confirmed | the refactor's spec (spec/controls.md, spec/deck.md), after the jog field verification |

## Screen and UI

| Id | Date | Decision | His words | Channel | Status | Applied |
|---|---|---|---|---|---|---|
| D57 | 2026-11-23 | The drawing library never blocks, and it lives in this repository | "1, don't know how that got auto corrected to that, but yes, blocking." and "3. here." | direct, UI port (Z1, Z3) | confirmed | deck/notes/ui-plan.md:805, :807; `src/draw/` |
| D58 | 2026-11-23 | One library of primitives; a target provides its 3D pipeline; one driver a target, with no fallback | "2. different controller targets, ideally we can have a the primitive core library, and then the target provides the 3d backend/pipeline. nothing complicated right now." and "4. there should be one driver for this target. Again, we need a single consistent api. We know the hardware, and expect this to always be available." | direct, UI port (Z2, Z4) | confirmed | deck/notes/ui-plan.md:806, :808 |
| D59 | 2026-11-23 | Alpha by judgement | "5. use judgement on what requires an alpha channel, and what doesn't. We have a gpu, we can use this for whatever." | direct, UI port (Z5) | confirmed | deck/notes/ui-plan.md:100, :809 |
| D60 | 2026-11-24 | A brake and start overlay with time, tempo sync, both values, and a lock that darkens all but its toggle | "this is going to have an  overlay panel, with time, tempo sync, a lock that should darken the entire panel inactive except the lock toggle. The brake and start should both be shown." | direct, UI port | confirmed | deck/notes/ui-plan.md:477 |
| D61 | 2026-11-24 | Time and tempo sync are two modes of the setting. The lock freezes the brake and start settings. The panel is up while adjusting, then hides. One panel a deck, popping out of the deck | options chosen: "Two modes of the setting (Recommended)", "Lock the brake/start settings (Recommended)", "While adjusting, then hides (Recommended)". Typed: "one per deck shown on that side. it should animate by popping in and out from the deck." | AskUserQuestion, UI port | confirmed (options and words). See C7 for "lock" | deck/notes/ui-plan.md:488-493 |
| D62 | 2026-11-24 | The pop, 1.5 s, beat fractions in a 2x2 bank, time presets, "--" under BEAT, opening from the side panel | "start animation immediate on value from the knob, loop back from position, and can complete it if continued. 1.5 seconds should be enough, and maybe a setting. q1  1/8 1/4 1/2 1 for now. a bank of 2x2. time should have some defaults like immediate, turnable, power of/slow on, When the beat mode is selected the time displays "--" and inactive, default time select can be switched while beat is enable and takes precedence when disabled. The screen may also be called from clicking on the current value/icon on the side information panel on the root window." | direct, UI port (OQ1, OQ2) | confirmed. The preset values, the 150 ms pop and "a touch keeps it up" are not his (N13, N15, N16) | deck/notes/ui-plan.md:495-511; `config.control.overlay_hide_ms` |
| D63 | 2026-11-24 | The settings hold over loads and are saved to the drive about 5 s after a change; a locked turn still shows the panel, dark; after the cool-down the knob catches up, its own place blinking until caught | "q3. yes across loads, and synced to user preferences on drive. after ~5 seconds. p4. yes still display, just dark. q5. cool down, and  then catch up. Show the rotational value it's at and blink it until caught." | direct, UI port (OQ3 to OQ5) | confirmed. It names unlock, preset and SHIFT, not power-on (N1) | deck/notes/ui-plan.md:652-654; deck/spec/files.md:207 |
| D64 | 2026-11-24 | Every blink on the screen is synced to the panel | "One thing that's always bugged me is blinking is never synced. Synced blinking to the panel." | direct, UI port | confirmed | deck/notes/ui-plan.md:612; `config.zig:79` |
| D65 | 2026-11-24 | With a time preset chosen, turning the brake knob still updates that time | "it never appears! It doesn't appear to be working. Your settings menu is probably clobbering everything. You are applying state on top of the current value than applying on top. If you select instant start, and then change the brake speed, that time should be updating." Also: "the egronomics. it's not wired to the knob correctly. REVIEW THE CODE." | AskUserQuestion (typed), UI port, after the unit | confirmed (a report and a requirement) | not applied |
| D66 | 2026-11-24 | MENU opens a settings menu in tabs (DECK, MIXER, SYSTEM, INFO); INFO shows the versions and the status of the hardware and networks | "let's also map the menu button a settings menu. it should be broken by tab, deck, mixer, system, info. For now we should have info populated by build, kernel and uboot version. status of the hardware. status of networks, etc." | direct, UI port | confirmed | deck/notes/ui-plan.md:661 |
| D67 | 2026-11-24 | The menu sits between the side columns; touch and the browse knob move through it | options chosen: "Between the side columns (Recommended)", "Touch + browse knob (Recommended)"; no words of his | AskUserQuestion, UI port | confirmed (options) | deck/notes/ui-plan.md:668-669 |
| D68 | 2026-11-24 | A PAIR row in the SYSTEM tab asks for a pairing code | option chosen: "PAIR in the SYSTEM tab"; no words of his | AskUserQuestion, the coordinator | confirmed (option) | deck/notes/peer-plan.md:84 (PQ5); deck/spec/net.md:89 still says it waits on him |
| D69 | 2026-11-24 | The pairing code goes in a box across both decks, with a CANCEL | options chosen: "Box over both decks (Recommended)", "Yes, a CANCEL touch (Recommended)"; no words of his | AskUserQuestion, UI port | confirmed (options) | deck/notes/peer-plan.md:85 (PQ6); deck/spec/net.md:41 |
| D70 | 2026-11-24 | The jog's display mode is a setting, SIMPLE by default; artwork only when embedded in the file | options chosen: "A setting, default SIMPLE (Recommended)", "Embedded art only (Recommended)"; no words of his | AskUserQuestion, the coordinator | confirmed (options) | deck/notes/jog-display-plan.md:205-206; deck/spec/files.md:285 |
| D71 | 2026-11-24 | INFO names the boot loader's exact build | option chosen: "Name the build"; no words of his | AskUserQuestion, the coordinator | confirmed (option) | deck/notes/ui-plan.md:753 (MNQ5); `app/info.zig:57` |
| D72 | 2026-11-16 | Menu diving kept to a minimum | none found ("Menu diving should be kept to an absolute minimum" is quoted from xzii's control spec) | xzii's record | unconfirmed: no words found in the transcripts read | deck/notes/ui-plan.md:672 |

## Files, loader and cache

| Id | Date | Decision | His words | Channel | Status | Applied |
|---|---|---|---|---|---|---|
| D73 | 2026-11-22 | Network disks behave like local ones | "Yes network disks should behave like local." | direct, the coordinator | confirmed | inventory.md:512 (decision 19) |
| D74 | 2026-11-22 | One common file interface that never blocks; filling the buffer fast enough matters, not real time | "We need to design a common abstraction for interfacing with file and not block. Real time performance is not critical, it's can we fill the buffer fast enough, and can we write fast enough." | direct, Filesystem and cache | confirmed | deck/notes/files-plan.md:9 |
| D75 | 2026-11-22 | One disk thread for the sticks and the 9P peer, with a helper for the calls that block | option chosen: "One disk thread (Recommended)"; no words of his | AskUserQuestion, Filesystem and cache | confirmed (option). The docs mark it "answered"; the audit's "as proposed" is wrong | deck/notes/files-plan.md:562 (Y2); prototype-plan.md:94 |
| D76 | 2026-11-22 | The first loads name a directory's entry, as a stated stand-in | option chosen: "Yes, as a stand-in (Recommended)"; no words of his | AskUserQuestion, Filesystem and cache | confirmed (option) | deck/notes/files-plan.md:563 (Y3) |
| D77 | 2026-11-22 | The storage measuring program runs on the unit once merged | option chosen: "Yes, once merged (Recommended)"; no words of his | AskUserQuestion, Filesystem and cache | confirmed (option) | deck/notes/files-plan.md:564 (Y4) |
| D78 | 2026-11-22 | The 9P client is core's session's; the files session works with it | "There is another session that you will work with for 9p client api in core." | direct, Filesystem and cache | confirmed. The rest of Y1 is the coordinator's reading (N38) | deck/notes/files-plan.md:561 (Y1) |
| D79 | 2026-11-23 | No overlapping pages in the cache | "Scratch the over lap and scrub it." It answers "The page-overlap decision for the cache. I'd leave it out." | direct, Prototype refactoring | confirmed | state.md on `main`, line 184; supersedes D25 |
| D80 | 2026-11-22 | The arena rebuilt: 32-bit frames, the width and double-read faults fixed, tests that document each item's lifetime | "do we have the caching engine ported over and 32u instead of 64? Have we fixed the width and double read issues. Let's make sure this is rebuilt with an attention to detail, and we build comprehensive tests, that also document it's behavior and the lifetime of items in the cache from track load, converted and placed in the cache, rendered for play back, and unloaded by the deck, freed to be allocated again." | direct, Prototype refactoring | confirmed. What "width" and "double read" mean is still asked (A1) | deck/notes/cache-plan.md:8, :266 |
| D81 | 2026-11-22 | One format for a page: 24 bits | "24 bit for one format." | direct, Prototype refactoring | confirmed | deck/spec/arena.md:62; `arena/sample.zig:1` |
| D82 | 2026-11-23 | Conversion leaves the arena: a buffer and scratch of its own, on one thread, off the hot path, with a strict lifetime; every format ends as 44,100 Hz 24-bit | "Ok, so the convertor using the area I don't love. We are going to need a buffer and cache for this. It's going to need to handle a number of formats which ultimately end up 44100 24bit,  but the intermediary buffer can be an mp3, wav, etc. The lifetime for this is strict, it's not in the hot path, and only isolated to one thread, if we allocate space needed for the file and then whatever scratch is need to process to the target format." | direct, Prototype refactoring | confirmed. How it was applied is not his (N34) | deck/notes/cache-plan.md:145-151; deck/spec/files.md:364-370 |
| D83 | 2026-11-23 | One file loaded at a time (first in a 256 MiB region) | option chosen: "256 MiB, one at a time (Recommended)"; no words of his | AskUserQuestion, Prototype refactoring | confirmed (option). The 256 MiB is superseded by D85. Whether "one at a time" still holds with the window was not asked again; that it does is inference | deck/spec/files.md:293; `disk/Loader.zig:8`; `config.zig:509` |
| D84 | 2026-11-23 | WAV, AIFF, FLAC and MP3 now, MP3 by a vendored C decoder | option chosen: "All four now, vendored C MP3", over the recommended "WAV/AIFF/FLAC now, MP3 next"; no words of his | AskUserQuestion, Prototype refactoring | confirmed (option). See C6 | deck/notes/files-plan.md:565 (Y5); `vendor/minimp3/` |
| D85 | 2026-11-23 | A window of the file's bytes, not a region holding the whole file | "I would rather a window if that's feasible. We can then expand total memory. I have a feeling our numbers will tell use we can largely stream." | direct, Prototype refactoring | confirmed. The 4 MiB size is not his (N35) | `config.load.window_bytes`; deck/spec/files.md:293 |
| D86 | 2026-11-23 | A track is converted whole into the cache, for now | options chosen: "Yes for now (Recommended)", then "Whole track in cache for now (Recommended)"; no words of his | AskUserQuestion, Prototype refactoring | confirmed (options). Both quotes in the docs are option labels: "Whole track in cache for now" (files.md:671) and "Yes for now" (`Loader.zig:13`) | deck/spec/files.md:671 |
| D87 | 2026-11-22 | The prototype plays FLAC; no MP3 | "4. yes, Flac for now is fine." (asked of a prototype with WAV, AIFF, then FLAC, and no MP3) | direct, Prototype refactoring | superseded by D84 | deck/notes/prototype-plan.md:502; inventory.md:514; files-plan.md:39, none of them updated |
| D88 | 2026-11-22 | The library (its first form, and the whole-library copy) goes to a session of its own | "2. this sounds like something we need to visit." and "I'm going to break the library into another session, as that's worth focus on." (to Prototype refactoring). To the coordinator: "I am going to be breaking this into another session." | direct, Prototype refactoring; direct, the coordinator | confirmed. That the coordinator's line answers its question 5 (the whole-library copy) is inference | deck/notes/prototype-plan.md:500 (Q2); inventory.md:513 (decision 20) |
| D89 | 2026-11-23 | The sockets are named as the panel names them: USB 1 is the socket closest to the screen | "it's the socket closest to the screen labeled "usb 1" the other is "usb 2"" | direct, Prototype refactoring, at the unit | confirmed | `src/board/usb.zig:8-14` |
| D90 | 2026-11-20 | Sticks are exFAT only | option chosen: "exFAT only"; no words of his, but to the kernel's session he wrote: "I'm willing to go just exfat. that has good cross platform support and a defacto standard in a lot of ways, as yes, disk space is tight and we are adding fsck." | AskUserQuestion, an xzii session; direct, the kernel's session | confirmed | deck/spec/files.md:126-127 |
| D91 | 2026-11-24 | Owed settings are written to the stick at the program's stop | option chosen: "Yes, write at stop (Recommended)"; no words of his | AskUserQuestion, the coordinator | confirmed (option) | deck/spec/files.md:227; `disk/preferences.zig:21` |

## Network and peer

| Id | Date | Decision | His words | Channel | Status | Applied |
|---|---|---|---|---|---|---|
| D92 | 2026-11-22 | The desktop link waits for the file-system work; 9P and the stream protocol get a session of their own, after the basics | "3. not critical, but we'll wire this in when doing file system stuff. 9p and the stream protocol needs to be split into a separate session, but not until the basics." | direct, Prototype refactoring (Q3) | confirmed | deck/notes/prototype-plan.md:501 |
| D93 | 2026-11-23 | The 9P peer: the deck finds desktops by discovery; the deck shows the code, key in memory only; before a browser, LOAD takes the first loadable file of the peer's root; unsealed sessions allowed for now | options chosen: "Discovery on the network" (its text: "The deck finds desktops on the local network by itself and offers them"), "Deck shows the code instead" ("key in memory only"), "First file, like the stick" ("LOAD loads the first loadable file of the peer's root, as it does for a stick today"), "Yes, for now"; no words of his | AskUserQuestion, the coordinator. Direct; the docs' "through the coordinator" means the coordinator asked | confirmed (options). The build departs from it (C5, N28, N29) | deck/notes/files-plan.md:566 (Y6); peer-plan.md:3-6; deck/spec/net.md:93 |
| D94 | 2026-11-24 | A proof of concept of the peer first, to see real-world use | "let's just get a proof of concept, tell the 9p desktop session we need to get a proof of concept to get an idea of what real world usage looks like." | direct, Filesystem and cache | confirmed | state.md on `main`, line 198 |
| D95 | 2026-11-24 | The files session builds the deck's own 9P server and discovery | option chosen: "Filesystem session (Recommended)"; no words of his | AskUserQuestion, the coordinator | confirmed (option) | deck/notes/peer-plan.md:7 |
| D96 | 2026-11-21 | A device proves itself by a code; keys are held in memory | option chosen: "Code, held in memory (Recommended)"; no words of his | AskUserQuestion, xzii's 9P session | confirmed (option). The same rule is in D93's option | deck/notes/peer-plan.md:32; `config.zig:601` |
| D97 | 2026-11-22 | When a club's deck streams from a visiting DJ's computer, the serving device shows the pairing code | option chosen: "Serving device shows it (Recommended)"; no words of his | AskUserQuestion, xzii's 9P session | confirmed (option). See C8 | zlktr-core's pairing design |
| D98 | 2026-11-22 | Venue features are parked until the handshake and keying are rethought; a desktop signing a key on a library is enough now | "we need to park venue features and think the hand shake and keying. Having the desktop app sign a key on a library is good enough right now." | direct, an xzii session (runtime and supervisor) | confirmed | takeover/ledger.md:99 |
| D99 | 2026-11-22 | The supervisor stands the network up, DHCP included | "Yes, dhcp and anything else needed to stand the network up." | direct, the coordinator | confirmed. Whether DHCP becomes the supervisor's own client is still asked | inventory.md:507 (decision 14) |
| D100 | 2026-11-23 | The unit may be used at any time | "the unit is available any time and may be used." | direct, zlktr-core's 9P session | confirmed. State on `main` (line 159) has it as relayed | state.md on `main`, line 159 |

## Kernel and unit

| Id | Date | Decision | His words | Channel | Status | Applied |
|---|---|---|---|---|---|---|
| D101 | 2026-11-22 | When the switch goes off, the stop completes even if it comes back on: shut down, flush, little to write back | "I should shutdown once it gets the signal and flush. There really shouldn't be much it needs to sync back over disk. Obviously usb drives and networks can change at any point." | direct, the coordinator | confirmed. inventory.md:509 misquotes it as "It should shut down once it gets the signal and flush" | inventory.md:509 (decision 16); supervisor/spec/README.md |
| D102 | 2026-11-22 | The link driver restarts the machine on purpose, with a log line, when the supply is still on, instead of panicking | option chosen: "Restart (Recommended)"; no words of his | AskUserQuestion, the kernel's session | confirmed (option). Inventory decision 16 says "has his answer relayed"; this is that answer | `kernel.lock`; AGENTS.md (the area `restart`) |
| D103 | 2026-11-22 | A new zlktr FIT image, booted, with the application's lifecycle and no graphics | "let's get everything migrated over, build a new zlktr fit image, and boot from it. I don't expect graphics, but the application lifecycle should be in place, let's relay that to the other sessions to prioritize." | direct, the kernel's session | confirmed | state.md on `main`, "The image on its way to the unit" |
| D104 | 2026-11-24 | SIGTERM to the supervisor makes the orderly stop: unmount and prepare as for a shutdown | "Why do I have to ask about obvious shit like, maybe send a sigterm to the sup and have it dismount and prepare like a shutdown." | direct, the coordinator | confirmed | supervisor/spec/README.md:23 |
| D105 | 2026-11-24 | TDM is parked; two 24-bit lanes are enough now | "I don't want to explore 4 16 bit lanes. 2 it good enough, and 24bit ideal. TDM doesn't buy us much have the branches park it for now. I would like to migrate to TDM, but it's not needed now." (to the kernel's session). To the coordinator: "tdm is parked, as we don't really gain much with the frame size and timing." | direct, the kernel's session; direct, the coordinator | confirmed | state.md, "Held, parked, and not merged" |
| D106 | 2026-11-24 | The power link's check failures are fixed at once | "Ok, relay this to the linux session: .claude/worktrees/firmware-inventory/docs/components/deck/notes/power-crc-failure.md - this needs to be fixed asap." | direct, the coordinator, to be relayed to the kernel's session | confirmed | state.md, "On the unit" (the power link); `kernel.lock` |
| D107 | 2026-11-24 | The power controller's settings are mapped to the firmware review's findings; the application is told what to change | "I want the power controller settings to get mapped to the findings. Let the application what needs to be changed." | direct, the kernel's session | confirmed | not yet applied here (the review `review/firmware-inventory-20261124`) |
| D108 | 2026-11-20 | The supervisor puts the sound interrupt on core 3, at FIFO 85 | option chosen: "Move it to core 3 (Recommended)"; no words of his | AskUserQuestion, an xzii session | confirmed (option) | `src/board/root.zig`; state.md on `main`, line 149 |
| D109 | 2026-11-22 | A supervisor started on a kernel with no io_uring sits on a diagnostic | option chosen: "Sit on diagnostic (Recommended)"; no words of his | AskUserQuestion, an xzii session | confirmed (option) | inventory.md:530 (stream H, "a start refused its ring") |
| D113 | 2026-11-25 | The program brings the analogue outputs up as soon as its audio is running and silent, with no fixed wait | option chosen: "Program, when ready (Recommended)" ("The program unmutes through the driver as soon as its audio is running and silent, with no fixed wait") | AskUserQuestion, the coordinator | confirmed; settles C1; supersedes the 10 s wait (N12) | `config.zig` `outputs_after_ms` to go; deck/notes/deck-thread-plan.md:538 |

## The 9P browser, 2026-11-25

| | Date | Decision | Words or response | Reached us | Standing | Applied |
|---|---|---|---|---|---|---|
| D122 | 2026-11-25 | A NETWORK tab, connected 9P client settings, server files navigated by encoder or touch, and LOAD into the deck cache | "We should see see a network tab, and when connected, the 9p client connection settings. We should carry over the basics of this for the file navigator. If we can display the files on the server, move the highlighted track with the encoder or touch, load moves it into the deck's cache." | direct, ninep-browser session | confirmed | deck/spec/files.md, The file navigator; deck/spec/net.md, NETWORK |
| D123 | 2026-11-25 | Use the settings UI on main | response selected: Use the settings UI already on main; no additional words | asynchronous question, ninep-browser session | confirmed | scene/menu.zig, scene/targets.zig |
| D124 | 2026-11-25 | Use discovery and pairing for servers, without manual endpoint entry | response selected: Use discovered and paired servers; no additional words. The question proposed link status, pairing, connected server name/address/port and connection state, with its libraries and folders in FILES | asynchronous question, ninep-browser session | confirmed | deck/spec/net.md, NETWORK |
| D125 | 2026-11-26 | No tunnel usage | "I don't _ever_ want to see tunnel usage. Why does this keep coming up?" | relayed by desktop, then original user text read in that session's transcript at 05:18:27 UTC | confirmed | zlktr-core docs/spec/discovery.md, Network path; direct LAN runtime and diagnostics |

## Not his: defaults set by sessions or the coordinator

Each choice below is in the docs or the code as if it were decided. No words of Colin's for it
were found. Each stands as a session's or the coordinator's until he answers. Where a choice
works against one of his decisions, the last column says which.

| | What | Set by | Where | Against or beside |
|---|---|---|---|---|
| N1 | At power-on the brake knob is not caught: its place sets nothing, and the held value (0 ms by default) stands until the knob reaches it | the coordinator, 2026-11-24 (commit `af6bdfd`). He was told on 2026-11-24, not asked | deck/notes/jog-plan.md:163; `control/brakes.zig:48-51` ("told to Colin"); `control/step.zig:895-904` | D63 covers unlock, preset and SHIFT only. His later "Keep the same catch up" (D54) answered a question that described this case; whether that confirms it is his to say. The TEMPO slider starts caught (`control/tempo.zig:50`) |
| N2 | CDJ's tempo is written by the controls; the deck holds nothing of CDJ ("falls out", MQ6) | the deck thread and controls sessions together, 2026-11-24 | deck/notes/jog-modes.md:229; deck/spec/deck.md:40 | D45 (C3) |
| N3 | CDJ's turn is 5% of the tempo a turn (7 ppm a count) (MQ4). Nothing is heard on a stopped deck (MQ7). A scrub's jumps are heard, exact (MQ8). The beat fractions come with the grid (MQ10). All marked "as proposed" | the deck thread and controls sessions. The coordinator reported them to him as decided (2026-11-24); no question was found | deck/notes/jog-modes.md:230, :29 | |
| N4 | Nudge: 250,000 ppm for a turn a second, at most 40,000 (4%), read over 8 blocks | the sessions; the 4% is their reading of "within a few percent" | deck/notes/jog-modes.md:27; `config.zig:196-210` | D39 |
| N5 | Scrub: 30 s of the track a turn | the sessions | deck/notes/jog-modes.md:28 | |
| N6 | A held platter's speed comes from the counts that arrive in a block, plus 0.34 of the gap left. The reply's time never reaches the deck | the deck thread session | `config.zig:216-225`; `engine/deck.zig:357-361`; `engine/command.zig:41-44` | prototype-plan.md:234 ("From two replies, a speed"); D56 |
| N7 | Letting go of a held platter runs on into the start time (playing) or the brake time (stopped) | the deck thread session, commit `0d3e603` | deck/notes/jog-modes.md:87; `engine/deck.zig:247-251` | never asked |
| N8 | The controls thread (default class, sharing a core with drawing, disk and network) reads the wheel and passes counts to the deck | the deck thread session, 2026-11-23 (commit `d2b853e`) | deck/notes/deck-thread-plan.md:499-502; `threads/Controls.zig:21`, `:189` | D44, then D55, which reverses it. Not yet undone |
| N9 | A deck run back past the track's start rests on its first frame, its transport kept | the deck thread session | deck/spec/deck.md:142; `engine/deck.zig:377-385` | |
| N10 | The line across a block also applies under the start, and for one block after | the deck thread session | deck/spec/deck.md:161-163; `engine/deck.zig:369-373` | D26's option names the wheel and the brake only |
| N11 | The greatest step is 8; a step above it is held at 8 (S2 is still "proposed") | the sinc session | `config.zig:442`; deck/spec/deck.md:159 | |
| N12 | The outputs go up 10 s after the kernel's start, called "a stand-in" | the deck thread and controls sessions | `config.zig:285` (`outputs_after_ms`); deck/notes/deck-thread-plan.md:538; controls-plan.md:34 | D36's "Unmute when ready"; AGENTS.md ("a workaround is a reason to stop and ask") |
| N13 | Each time preset sets brake and start together. The values: TURNTABLE 0.70 s and 0.70 s; POWER OFF / SLOW ON one preset, 4.00 s and 2.00 s. The fourth place is empty (OQ6, OQ7, still "Proposed") | the UI port session | deck/notes/ui-plan.md:509, :655-656; `config.zig:294-303`; `scene/targets.zig:42-56`; `scene/overlay.zig:122` | D62 named the presets only ("immediate, turnable, power of/slow on") |
| N14 | Under BEAT the knob changes nothing (OQ8) | the UI port session | deck/notes/ui-plan.md:531, :657 | |
| N15 | The overlay's pop takes 150 ms, recorded as "answered ... (not said otherwise)" | the UI port session | deck/notes/ui-plan.md:651; `config.zig:324` | D62 gave one number, 1.5 s, which may be the animation's |
| N16 | Any adjustment restarts the hide: a touch on the panel, a touch held on the flank block, any change of the knob's raw reading (no dead band), a turn while locked or uncaught | the UI port and controls sessions ("Proposed, each to say if wrong") | deck/notes/ui-plan.md:530, :595; `control/step.zig:210`, `:284-289` | D61's option: hides "after the last change" |
| N17 | The panel's size and motion: 264 px of the 280 px half, covering the lane and the overview; a width-only wipe, eased out | the UI port session | `config.zig:46-54`; `scene/overlay.zig:56-65` | D61 "popping in and out from the deck" |
| N18 | How dark "locked" is (cover 176); the flank block darkened too | the UI port session | `config.zig:73-75`; `scene/overlay.zig:90` | D60 darkens "the entire panel" |
| N19 | A blink is 15 frames on and 15 off, written as at 60 Hz (the panel runs at 61.6 Hz) | the UI port session | deck/notes/ui-plan.md:626; `config.zig:77-81` | D64 |
| N20 | The menu: rows refresh while open, "NOT FOUND" or "--" when unread, INFO's row list, tab and row sizes. MNQ1 (which tab opens first), MNQ3 (which networks) and MNQ4 (the address on the screen) have a proposal and no answer | the UI port and controls sessions | deck/notes/ui-plan.md:690, :751-755; `scene/targets.zig:127-148`; `config.zig:60-62` | D66 |
| N21 | The pairing box: seven-segment digits, 480 × 224, its message for 3 s | the UI port session | `config.zig:68-71`; `net/pairing.zig:7-8` | D69 |
| N22 | VINYL at every start, not kept on the drive. A drive's settings are applied only while no hand has changed anything since the start | the controls session | deck/notes/jog-modes.md:53; jog-plan.md:162; `control/step.zig:318` | |
| N23 | JOG MODE pressed with a hand on the top locks the tempo | the controls session | `control/step.zig:186` | D50 says a touch |
| N24 | BEAT's fraction and the time held under it are left out until there is a grid | the controls session | deck/notes/jog-plan.md:130; ui-plan.md:565-578 ("to be agreed again") | D62 |
| N25 | Jog replies carry their time to the deck; a touch counts as let go only after 25 ms off | the coordinator approved both, 2026-11-24 | held branches (state.md, "Held, parked, and not merged") | D56 |
| N26 | The controls side was given to the Prototype refactoring session "to stand unless Colin says otherwise" | the coordinator, 2026-11-23 | deck/notes/controls-plan.md:3-4 | state.md on `main` (line 182) listed it as his |
| N27 | LOAD from a peer takes the first file of `lib/<first library>/audio/`, credited to "Colin" | the Filesystem and cache session | deck/spec/files.md:283; deck/notes/peer-plan.md:46; `disk/Loader.zig:60`, `:360-390` | D93: "the first loadable file of the peer's root" (C5) |
| N28 | The disk thread connects by itself to the first desktop it has a key for | the Filesystem and cache session | `threads/Disk.zig:394-399`; deck/spec/files.md:270-273 | D93's option: the deck finds desktops "and offers them" |
| N29 | The peer is read only when no drive is present at all. A stick holding no audio is refused, not passed over to the peer | the Filesystem and cache session | `disk/Loader.zig:921-923`; deck/spec/files.md:283 | peer-plan.md:43, :46 ("when no stick has one") |
| N30 | Port 564 is bound because the program runs as root; the deck announces the name "DECK" (PQ2 is still "Proposed") | the coordinator, 2026-11-24 | `config.zig:576-577`, `:599-601`; deck/notes/peer-plan.md:72-74, :81 | |
| N31 | The mDNS codec's test vectors are made by python-zeroconf | the Filesystem and cache session | deck/spec/net.md; now core's `src/mdns.zig`, `src/testdata/mdns.txt` and `tools/mdns_vectors.py` (MC4) | D9; peer-plan.md:42 ("every record made in the test") |
| N32 | 2 connections served and 4 keys kept, the oldest given up (PQ4) | the Filesystem and cache session | `config.zig:590`; deck/notes/peer-plan.md:83 | |
| N33 | The arena (512 MiB) is mapped and not locked, so a deck can fault on it | the deck thread and files sessions | deck/spec/files.md:202-203, :633; `app/lifecycle.zig:125-139` | arena.md:182, cache-plan.md:65 and prototype-plan.md:272 promise a locked arena |
| N34 | The page-by-page converter was kept and moved to `disk/convert.zig`, though the cache plan said it goes ("run straight through") | the Filesystem and cache session (commit `098817b`) | deck/spec/files.md:364-370; `disk/Loader.zig:759`, `:775` | D82; deck/notes/cache-plan.md:163-165 |
| N35 | The load window is 4 MiB | the Filesystem and cache session ("A choice") | `config.zig:512` | D85 |
| N36 | At the stop the decks stop first, then the controls | the deck thread session | deck/spec/deck-thread.md:110; `app/lifecycle.zig:231-234` | deck-thread-plan.md:303 says the controls go first |
| N37 | Run numbers: 16 commands a turn, a 20 ms retry, a deck's state of 128 bytes, a report of 72 bytes | the deck thread session | `config.zig:175`, `:368`; deck/spec/deck.md:59, :204 | deck-thread-plan.md:166, :388, :391 and prototype-plan.md:246-248 give other numbers |
| N38 | Y1: the deck's 9P source is built in the files session ("the coordinator's reading") | the coordinator | deck/notes/files-plan.md:561 | D78, D92 |
| N39 | DQ1's second half: the controls thread went to the Prototype refactoring session ("This plan's reading of the second half") | the coordinator and the Deck thread session | deck/notes/deck-thread-plan.md:534 | D30 |
| N40 | The engine is released for the track deck (R15, R20, R23, R24): "This plan's reading, not his words". AGENTS.md says the deck's state is designed "by the session Colin gave it to" | the Prototype refactoring session and the coordinator | deck/notes/prototype-plan.md:499; inventory.md:514; AGENTS.md, "How a piece moves from xzii" | D20; inventory.md:497 (decision 3, "Yours") |
| N41 | The deck's numbers live in `config.zig` | the coordinator, reading D10 | AGENTS.md, "Test data and the program's numbers"; deck/spec/sinc.md:258 | D10 |
| N42 | Code built ahead of its caller moves with the change that calls it | the coordinator, beside D5 | AGENTS.md, "How a piece moves from xzii" | D5 does not say it |
| N43 | Inventory decisions 5 to 9: the 2D encoder dropped, the captures moved out, shared names kept, the supervisor in this repository, the rule book carried | the coordinator, 2026-11-22, as proposals never answered | inventory.md:499-503 | |
| N44 | Sinc engine: S2 (step 8), S5's counted clips as all there is, and S8 ("build and wire" as the word) are proposals | the sinc session | deck/notes/sinc-plan.md:256, :259, :262 | |
| N45 | The rates that load: 44,100, 48,000, 88,200 and 96,000 Hz | the sinc session | deck/notes/sinc-plan.md:243, :261 | D21 names no rates |
| N46 | A hung deck program resets in about 15 s (the watchdog's period set short); 70.4 s is measured | the coordinator, proposed | inventory.md:508 (decision 15) | still asked |
| N47 | A TEMPO slider is slower towards the top, as xzii assumed and never confirmed (KQ2) | the controls session | deck/notes/controls-plan.md:189 | |
| N48 | The first file navigator: BROWSE opens or closes it, rotary push or OPEN enters the highlighted folder; touch selects, LOAD loads; UP, PREV, NEXT, REFRESH, CLOSE are visible. It starts at lib, sorts names by bytes, and scans pages of 32 with eight visible rows. MENU opens the last settings tab, INFO first, scroll reset | ninep-browser session, 2026-11-25; behavior stated to Colin while implementing D122, defaults rather than additional answers | deck/spec/files.md, The file navigator; config.browser; scene/targets.zig | beside D122 and N20 |
| N49 | Multicast recovery uses the existing two-second interface poll for join and send retries; it examines at most 16 IPv4 interface-address rows and refuses a full or ambiguous list. Interface/carrier changes clear discovery candidates, while a live authenticated connection remains | ninep-browser session, 2026-11-25; implementation choices for MC5, stated to Colin. Core relayed development authorization, unconfirmed here against his own words in that thread; no additional product decision is attributed to Colin | deck/spec/net.md; config.net; core docs/spec/discovery.md | D93, D124 |

## Conflicts for Colin

Each item here is a place where two records of his disagree, or where a record that cites him
disagrees with his own words. Until he answers, the later answer of his stands as written in
the tables, and nothing new is built on the point.

**C1. Who brings the analogue outputs up (DQ5).** Settled 2026-11-25 by D113: the program, when ready.
- 2026-11-20, to an xzii session: "The program should bring the audio online, and close down
  at end. The kernel and supervisor shouldn't be doing this." Options chosen: "Kernel sends
  nothing", "Unmute when ready" (D36).
- 2026-11-23 01:48, direct to the Deck thread session: "q5. kernel ultimately does, driver
  specifically." (D34)
- 2026-11-23 09:24, to the kernel's session. It asked him to confirm the change D34 implied:
  the driver releases the mute 10 s after the kernel starts, and the program's call goes away.
  He picked "Keep it as it is" (D35).
- The docs call the second answer "relayed by the coordinator" (deck-thread-plan.md:538). He
  gave it himself, in the kernel's session. It reverses his typed words of seven hours before.
- The 10 s wait now built (N12) matches neither "Unmute when ready" nor D34.

**C2. How fast CDJ's tempo follows the bend (MQ1).** Settled 2026-11-25 by D114: the tempo is adjusted as the jog is spun and matches it, with no catch-up.
- 2026-11-24 09:05, direct to the coordinator: "it's temp + bend. it's like speeding up and
  having the tempo pick up to it." (D47)
- 2026-11-24 10:52, the coordinator's question. He picked "At once" ("The tempo is the bend
  immediately; no visible climb") over "About a second (Recommended)" (D49).
- "Pick up to it" reads as a climb. "At once" has none. deck/spec/deck.md:43-44 lists "goes
  into the tempo at once" among his quotes; it is an option label.

**C3. Who turns the wheel into a speed.** Open: Colin reviews the CDJ and scratch code first (D111).
- 2026-11-22, direct to the coordinator: "This is going to be the deck and a multiplier tied
  to a config." (D45). Also his brief of the deck thread, 2026-11-23: "It reads off the job
  wheel ..." (D44).
- 2026-11-24, the deck thread and controls sessions: CDJ "falls out: the tempo is one value,
  the deck's; the controls write it" (MQ6, jog-modes.md:229; N2). No words of his.
- 2026-11-24 19:17: "Yes, decks read their jog" (D55) gives hold, nudge and scrub back to the
  deck. Whether CDJ's turn also belongs to the deck, as D45 has it, or stays the controls'
  tempo, as MQ6 has it, is not settled.

**C4. What TEMPO RESET does.**
- 2026-11-23 23:36, to Prototype refactoring: CDJ's bend "Holds until reset" (option, D43).
- 2026-11-24 08:56, to the coordinator: "simply adjust the tempo. tempo reset then clears it.
  that's it." (D46)
- 2026-11-24 11:14, to the coordinator: "the tempo reset is just the tempo lock toggle,
  normally tempo reset sets to zero, shift + reset locks tempo, one click disables." (D51)
- The code does D51 (`control/tempo.zig:86-96`). "Clears it" still stands in:
  deck/notes/jog-plan.md:23-24; `engine/command.zig:21-22`; `control/jog.zig:21-22`;
  `control/tempo.zig:3-5`; `control/step.zig:28-29`. deck/spec/deck.md:44 cuts the quote
  before "clears it".

**C5. What LOAD takes from a peer.**
- 2026-11-23 22:23, to the coordinator. Option chosen: "First file, like the stick", whose
  text is "LOAD loads the first loadable file of the peer's root, as it does for a stick
  today" (D93).
- What is built, credited "Colin, 2026-11-23": "the first file of the peer's
  `lib/<library>/audio/`" (deck/spec/files.md:283; peer-plan.md:46; `disk/Loader.zig:60`).
- No words of his name `lib/`. This is his option against a record that cites him for
  something else (N27). His option also said the deck "offers" the desktops it finds; the
  build connects by itself (N28).

**C6. MP3.**
- 2026-11-22 19:59, to Prototype refactoring, asked of a prototype with "no MP3": "4. yes,
  Flac for now is fine." (D87)
- 2026-11-23 22:13, to the same session. Option chosen: "All four now, vendored C MP3" (D84).
- The later answer stands, and MP3 is on `main`. inventory.md:514 ("FLAC is enough for now,
  no MP3"), prototype-plan.md:502 and files-plan.md:39 ("Not in: later ... MP3") still say
  the first.

**C7. What "lock" locks on the brake and start selector.**
- 2026-11-23 23:36, to Prototype refactoring, asked what the "lock" of "1/4 1/2 instant lock
  etc." does. Option chosen: "Beats; lock = tempo-synced", which keeps the brake and start
  time locked to the beat (D42).
- 2026-11-24 00:19, to UI port, asked what the overlay's lock locks. Option chosen: "Lock the
  brake/start settings (Recommended)", which freezes the knob (D61).
- These may be two locks or one. deck/spec/deck.md:212 and deck-thread-plan.md:523 use the
  first. jog-plan.md:27 says the second replaced it.

**C8. Which device shows the pairing code.**
- 2026-11-22 02:34, to xzii's 9P session, for a club deck streaming from a visiting DJ's
  computer. Option chosen: "Serving device shows it (Recommended)" (D97). That is the
  computer, which serves the files.
- 2026-11-23 22:23, to the coordinator. Option chosen: "Deck shows the code instead", and the
  person types it on the desktop (D93).
- The build has the deck run its own 9P server, so the deck "serves" the pairing (peer-plan.md).
  That reconciles the two only if he meant it so (inference).

**C9. A third emulator lease place.**
- 2026-11-22 19:16, to the coordinator: "A third isn't going to fix anything right now." (D11)
- 2026-11-22 21:37, to Development machine setup: "sure, yes, but it if this becomes a timing
  issue with tests, we'll need to bring this up in emulator tuning." (D12)
- Settled in practice: the place was added to be measured, measured unsound, and removed
  (state.md on `main`, line 121). Listed here so the record shows both answers.
