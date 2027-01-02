//! The tests, as a catalog: every test binary is a spec here, and a suite is the specs of a
//! kind. A test not reached from a spec's root is not built, so nothing is run by accident
//! and nothing is left out by accident.
//!
//! Three kinds, by where a test can run:
//!
//!   pure     needs nothing of the kernel but memory. It sits beside its code, reached from
//!            its module's root.zig; the spec's root is the module itself, so what is tested
//!            is what the program is made of.
//!   system   calls the kernel: a ring, a signal, a thread at a class, a device. It sits
//!            under tests/system/<area>/ and imports the module it tests.
//!   machine  needs the whole machine: it mounts, arms a device, changes what every
//!            process sees. It sits under tests/machine/<area>/, is built for the deck
//!            alone and runs on the emulator alone.
//!
//! A spec states its kind and its area; there is no default for either. The suites (build.zig):
//!
//!   test-pure, test-system   a kind, built for the host's processor, run in the container
//!   test-pure-deck           the pure kind built for the deck's processor (32-bit), run in an
//!                            ARMv7 container
//!   test                     all three
//!   test-deck                the system and machine kinds, built for the deck, run on the
//!                            emulator's machine: only when asked for. The whole set, or with
//!                            -Dtest-area=AREA (as many as wanted) only the binaries of those
//!                            areas. Not the pure kind: it asks nothing of a kernel, and
//!                            test-pure-deck has run it at 32 bits
//!
//! An area is what a change touches, as AGENTS.md's table sends a change to its areas: the
//! binaries that are run again when that part of the tree changes, or when one of them failed.
const std = @import("std");

pub const Kind = enum {
    pure,
    system,
    machine,

    /// Whether a test of this kind runs on the host's processor, in the container.
    pub fn onHost(kind: Kind) bool {
        return kind != .machine;
    }

    /// Whether a test of this kind runs on the emulator's machine, built for the deck.
    pub fn onDeck(kind: Kind) bool {
        return kind != .pure;
    }
};

/// What part of the tree a test binary is of, and so which a run on the emulator can be
/// narrowed to. `boot`, `restart`, `root`, `recovery`, `maintenance` and `release` have no binary: each is a start of the
/// machine with the supervisor as its first program (zbuild/emulator.zig), `root` from the
/// utility root image, `release` from the system volume on the emulator's NAND as the release
/// kernel's root, `recovery` from the recovery root image on the kernel's recovery variant
/// (zbuild/recovery.zig), `maintenance` from a small root with the maintenance program, its tools
/// and a hand at the unit on that variant. `program`, `drive`, `files` and `stream` are the areas whose binaries
/// need a stick, one binary each so that each is a start of a few minutes named by what changed
/// (the whole program used by its keys, the load and play of a track, the file layer's volumes, a track streamed past its
/// window): the tests' start is given the stick's image when one of them is among the areas
/// run (zbuild/stick.zig).
pub const Area = enum {
    os,
    deck,
    supervisor,
    links,
    far,
    program,
    drive,
    files,
    stream,
    stream_desktop,
    display,
    recovery,
    maintenance,
    boot,
    restart,
    root,
    release,

    /// The areas named `-Dtest-area`: every one when none is named. Null when a name is no area.
    pub fn chosen(names: []const []const u8) ?std.EnumSet(Area) {
        if (names.len == 0) return .full;
        var set: std.EnumSet(Area) = .empty;
        for (names) |name| set.insert(std.meta.stringToEnum(Area, name) orelse return null);
        return set;
    }

    /// Whether the area's binary plugs a stick: its start is given the stick's image.
    pub fn sticks(area: Area) bool {
        return area == .program or area == .drive or area == .files or area == .stream;
    }

    /// Every area's name, for a message: "os, deck, ...".
    pub const all_names = names: {
        var text: []const u8 = "";
        for (std.enums.values(Area), 0..) |area, i| text = text ++ (if (i == 0) "" else ", ") ++ @tagName(area);
        break :names text;
    };
};

/// The modules a test can be made of or import, by the name a test imports them by.
pub const Import = enum { os, board, zlktr_core, devices, deck, supervisor, maintenance, far, links_chart };

pub const Root = union(enum) {
    /// A module's own tests: the module is the test's root.
    module: Import,
    /// A file under tests/ and what it imports.
    file: struct { path: []const u8, imports: []const Import },
};

pub const OnDeck = struct {
    area: Area,
    /// The seconds it may take on the emulator's machine before the tests' init ends it: a few
    /// times what it takes there, so that a slower run does not fail it and a hang costs
    /// seconds. They are the machine's own, which the host's load does not run out. A test that
    /// needs longer says why in `specs`, or is made cheaper.
    budget_s: u32,
};

pub const Spec = struct {
    /// The test binary's name, and its file's name on the emulator's machine.
    name: []const u8,
    kind: Kind,
    /// Its place in a run on the emulator: none for the pure kind, which does not run there.
    on_deck: ?OnDeck,
    root: Root,
};

// Budgets: what each takes on the emulator, in milliseconds, and a few times that. os-system about
// 420 with the thread frame's cases (the area's time on the machine's clock less its other two
// binaries'); os-machine 57 to 59; supervisor-machine 2,246 to 2,344 (it waits for a program's restarts), and half a second more for the program's beat it waits out;
// links-machine 615 to 630; far-machine 163 to 169
// (and it waits on the runner, which looks at the console every 10 ms); os-watchdog 3,029 to
// 3,039 (it sits out the watchdog's hand-back). The deck program's life, which waits out one of its beats, is
// deck-machine's since it starts the decks' threads on the card.
// drive-machine plugs a stick and pulls it, the kernel finding it and letting it go each
// time; its disk thread's cases and the load's each plug a stick or two; a page's read
// failing loads twice from a stick slowed to 200,000 bytes a second and plugs it twice more;
// a track is loaded and played by a deck's thread for a few seconds; the load stage's cases
// (a file bigger than the load window, an AIFF, a FLAC) write two files of 5.6 MB to the
// stick and read them back. The area's start took 82.1 s whole, the machine's own start in
// it, at the host's load of 6.5. Its budget is a few times the binary's time: that time is
// the kernel's finding and letting go of sticks and a slowed stick's reads, not the
// program's.
pub const specs = [_]Spec{
    .{ .name = "os", .kind = .pure, .on_deck = null, .root = .{ .module = .os } },
    .{ .name = "board", .kind = .pure, .on_deck = null, .root = .{ .module = .board } },
    .{ .name = "devices", .kind = .pure, .on_deck = null, .root = .{ .module = .devices } },
    .{ .name = "deck", .kind = .pure, .on_deck = null, .root = .{ .module = .deck } },
    .{ .name = "supervisor", .kind = .pure, .on_deck = null, .root = .{ .module = .supervisor } },
    .{ .name = "maintenance", .kind = .pure, .on_deck = null, .root = .{ .module = .maintenance } },
    // the charting probe's lines (src/probes/links-chart/): of the links' area, whose replies it says
    .{ .name = "links-chart", .kind = .pure, .on_deck = null, .root = .{ .module = .links_chart } },
    .{ .name = "os-system", .kind = .system, .on_deck = .{ .area = .os, .budget_s = 5 }, .root = .{ .file = .{ .path = "tests/system/os/root.zig", .imports = &.{.os} } } },
    // deck-system's budget: 1,958 to 2,434 ms at the host's load 6 to 10, read while the thread
    // frame's cases were its too. A budget is for a binary that hangs, on the slowest host the
    // tests run on, and that is one of origin's runners, not the development machine: there
    // os-system took 587 ms when it took a quarter of that here, and this one was still running
    // at 6 s. So about twice its time there
    .{ .name = "deck-system", .kind = .system, .on_deck = .{ .area = .deck, .budget_s = 15 }, .root = .{ .file = .{ .path = "tests/system/deck/root.zig", .imports = &.{ .os, .board, .devices, .deck, .far } } } },
    // in the container alone: its tools are a shell's scripts
    .{ .name = "maintenance-system", .kind = .system, .on_deck = null, .root = .{ .file = .{ .path = "tests/system/maintenance/follow_test.zig", .imports = &.{ .os, .maintenance } } } },
    .{ .name = "os-machine", .kind = .machine, .on_deck = .{ .area = .os, .budget_s = 2 }, .root = .{ .file = .{ .path = "tests/machine/os/root.zig", .imports = &.{.os} } } },
    // its turn cases start the deck program four times, and the program starts its
    // threads whole (its memory locked, both decks' devices prepared, the controls' links
    // opened) and stops them with a fade: 5,040 to 6,533 ms at the host's load 11 to 17,
    // over 8 s at 19
    .{ .name = "supervisor-machine", .kind = .machine, .on_deck = .{ .area = .supervisor, .budget_s = 15 }, .root = .{ .file = .{ .path = "tests/machine/supervisor/root.zig", .imports = &.{ .os, .board, .supervisor, .far } } } },
    .{ .name = "links-machine", .kind = .machine, .on_deck = .{ .area = .links, .budget_s = 3 }, .root = .{ .file = .{ .path = "tests/machine/links/root.zig", .imports = &.{ .os, .board, .devices, .far } } } },
    // after links-machine, whose cases are of links nothing has answered on before them. Its
    // budget holds the charting probe's case (1.3 s of waits on the runner and the probe). The
    // controls thread's case waits for the tenth second since the kernel's start, when the
    // outputs come up: run alone, soon after the start, that is up to seven seconds of
    // waiting; in the whole set the tenth second has passed before this binary begins. 5.9 to
    // 6.1 s at the host's load 6 to 8, its jog cases in far-jog-machine.
    // far-machine's budget: 13.5 s on one of origin's runners with the emulator's erp
    // controller as its firmware is read, each controls case's start waiting on a part or
    // two; 29.7 to 29.9 s here at the host's load 9 to 13 since a start with the mute open waits
    // for its channels and its lights' rise, 16 s before that; and the pointer's five cases,
    // about 5 s at the host's load 11 to 15 (seven plugs of a USB device, each found and let go
    // by the kernel, and forty-five things asked of the runner, each waited for on the machine's
    // clock while the runner acts on the host's). Twice the two together
    .{ .name = "far-machine", .kind = .machine, .on_deck = .{ .area = .far, .budget_s = 70 }, .root = .{ .file = .{ .path = "tests/machine/far/root.zig", .imports = &.{ .os, .board, .devices, .deck, .far, .links_chart } } } },
    // a deck's thread reading its jog, the runner sending the platter's replies: each case
    // waits for what the deck says of them, and two for its jog opened again, tried each
    // second. 7.6 to 11.3 s at the host's load 6 to 8 with two cases more than it has now
    .{ .name = "far-jog-machine", .kind = .machine, .on_deck = .{ .area = .far, .budget_s = 30 }, .root = .{ .file = .{ .path = "tests/machine/far/jog_root.zig", .imports = &.{ .os, .board, .devices, .deck, .far } } } },
    // a deck's device on the card, the runner listening at the far end of its links: its
    // cases play sound to the card and sit out held clocks and an underrun, the device's
    // own and a deck's thread's: about 11 s when nothing stalls (the host's load at 4); a
    // case plays on until it has a run of blocks with no stall in it, so a loaded host makes
    // it longer: 44,929 ms at the host's load 8.5 with fourteen seconds of stalls in one case
    .{ .name = "deck-machine", .kind = .machine, .on_deck = .{ .area = .deck, .budget_s = 60 }, .root = .{ .file = .{ .path = "tests/machine/deck/root.zig", .imports = &.{ .os, .board, .deck, .far } } } },
    // the deck program itself, started and used: a binary of its own, since it takes every
    // device the program does
    .{ .name = "program-machine", .kind = .machine, .on_deck = .{ .area = .program, .budget_s = 120 }, .root = .{ .file = .{ .path = "tests/machine/drive/program_test.zig", .imports = &.{ .os, .board, .devices, .deck, .far } } } },
    // a stick plugged, written, pulled and plugged again by the runner: it waits for the
    // kernel to find the stick each time
    .{ .name = "drive-machine", .kind = .machine, .on_deck = .{ .area = .drive, .budget_s = 200 }, .root = .{ .file = .{ .path = "tests/machine/drive/root.zig", .imports = &.{ .os, .board, .deck, .far } } } },
    // the file layer's volumes, a binary of their own beside drive-machine: one binary with
    // both ran out of its 200 s with the host's load at 36 to 96 before these cases began.
    // Run alone, each with the machine's own start, the stick's three cases took 83 s and the peer's five about
    // 70 s, with the host's load near 40; no reading on a quiet host. So the budget is
    // drive-machine's own
    .{ .name = "files-machine", .kind = .machine, .on_deck = .{ .area = .files, .budget_s = 200 }, .root = .{ .file = .{ .path = "tests/machine/drive/files_root.zig", .imports = &.{ .os, .board, .deck, .far } } } },
    // a track longer than a lane's share, streamed: its first pass makes 12,000 pages, then
    // refills move its window. Run alone, with the machine's own start, it took 138 s on a
    // quiet host (load 4, the links unheld) on the emulator's build before 5f32fc3, about
    // 95 s of it the case; on 5f32fc3 the first pass alone took 165 s here (load 12), and
    // the binary met 200 s: a binary of its own, so drive-machine keeps its room, its budget
    // twice what was measured
    .{ .name = "stream-machine", .kind = .machine, .on_deck = .{ .area = .stream, .budget_s = 450 }, .root = .{ .file = .{ .path = "tests/machine/drive/stream_test.zig", .imports = &.{ .os, .board, .deck, .far } } } },
    // a desktop's converted track longer than the share: all of it crosses the loopback, sealed
    // and opened on the one machine. Apart from stream-machine, for the two together are more
    // than a targeted run may take. Run alone, the machine's clock last read 105,565 ms, its
    // start in it, with the host's load at 17 to 20 (567 s of the host's time): its budget is
    // twice that
    .{ .name = "stream-desktop-machine", .kind = .machine, .on_deck = .{ .area = .stream_desktop, .budget_s = 220 }, .root = .{ .file = .{ .path = "tests/machine/drive/stream_desktop_test.zig", .imports = &.{ .os, .board, .deck, .far } } } },
    // the display's card on the machine's display unit: found, its mode set
    // its budget: about 1.7 s of its own on a quiet host; it met 5 s twice with the host's
    // load at 25 and another machine running beside it
    .{ .name = "display-machine", .kind = .machine, .on_deck = .{ .area = .display, .budget_s = 15 }, .root = .{ .file = .{ .path = "tests/machine/display/root.zig", .imports = &.{ .os, .board, .zlktr_core, .devices, .deck, .far } } } },
    // last, and a binary of its own: it arms the watchdog. Were its hand-back to fail, the
    // machine would reset; nothing runs after it whose result that could take
    .{ .name = "os-watchdog", .kind = .machine, .on_deck = .{ .area = .os, .budget_s = 10 }, .root = .{ .file = .{ .path = "tests/machine/os/watchdog_test.zig", .imports = &.{.os} } } },
};

comptime {
    std.debug.assert(std.mem.eql(u8, specs[specs.len - 1].name, "os-watchdog"));
    // an area with no binary is a start of its own; every other has one, so that naming it
    // runs something
    for (std.enums.values(Area)) |area| {
        if (area == .boot or area == .restart or area == .root or area == .recovery or area == .maintenance or area == .release) continue;
        const has = for (specs) |spec| {
            if (spec.on_deck) |run| if (run.area == area) break true;
        } else false;
        std.debug.assert(has);
    }
    // a system test may need what the emulator's tests do not have, a shell, and is then the
    // container's alone; a machine test has nowhere else to run
    for (specs) |spec| std.debug.assert(if (spec.on_deck != null) spec.kind.onDeck() else spec.kind != .machine);
}

/// The modules for one target and mode.
pub const Modules = struct {
    os: *std.Build.Module,
    board: *std.Build.Module,
    /// zlktr-core, as a test imports it: its drawing library among it.
    zlktr_core: *std.Build.Module,
    /// The unit's devices (src/devices/).
    devices: *std.Build.Module,
    deck: *std.Build.Module,
    supervisor: *std.Build.Module,
    maintenance: *std.Build.Module,
    /// What a machine test asks of the runner's far ends (tests/emulator/far.zig).
    far: *std.Build.Module,
    /// The charting probe (src/probes/links-chart/).
    links_chart: *std.Build.Module,

    fn of(self: Modules, import: Import) *std.Build.Module {
        return switch (import) {
            .os => self.os,
            .board => self.board,
            .zlktr_core => self.zlktr_core,
            .devices => self.devices,
            .deck => self.deck,
            .supervisor => self.supervisor,
            .maintenance => self.maintenance,
            .far => self.far,
            .links_chart => self.links_chart,
        };
    }
};

/// Where a set of test binaries is to run.
pub const Where = enum { host, deck };

pub const Compiled = struct {
    spec: Spec,
    binary: *std.Build.Step.Compile,
};

/// The test binaries for one target, in the catalog's order: for the host, every spec whose
/// kind runs there; for the deck, every spec.
pub fn compile(b: *std.Build, modules: Modules, filters: []const []const u8, where: Where) []const Compiled {
    var compiled: std.ArrayList(Compiled) = .empty;
    for (specs) |spec| {
        if (where == .host and !spec.kind.onHost()) continue;
        const root = switch (spec.root) {
            .module => |import| modules.of(import),
            .file => |file| module: {
                const made = b.createModule(.{
                    .root_source_file = b.path(file.path),
                    .target = modules.os.resolved_target,
                    .optimize = modules.os.optimize,
                });
                for (file.imports) |import| made.addImport(@tagName(import), modules.of(import));
                break :module made;
            },
        };
        compiled.append(b.allocator, .{ .spec = spec, .binary = b.addTest(.{ .name = spec.name, .root_module = root, .filters = filters }) }) catch @panic("OOM");
    }
    return compiled.items;
}
