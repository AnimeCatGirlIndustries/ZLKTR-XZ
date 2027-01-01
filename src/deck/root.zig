//! The deck program: one process that owns the display, the control surface's links and the
//! audio engine. This file is the map: one line a directory, nothing else.
//!
//!   core        zlktr-core, the data and state every zlktr program shares
//!   config      the deck program's own numbers
//!   Thread      the frame every thread is started in
//!   lifecycle   the program from its start to its end: the beat, and the stop when told
//!   info        what the INFO tab shows: the versions and the machine's status
//!   trace       the decks' traces, kept by the main thread and written into /run when asked
//!   counts      what the outputs and the screen are at, written into /run at each beat
//!   timing      a deck's device clock, as its thread reports it
//!   links       the links to the control surface's microcontrollers, and what comes in over them
//!   jog         the jog wheel, read on the deck's own thread: its reply, and the tracker of the platter
//!   arena       the deck's cache of audio: a pool of pages the disk thread fills and the decks read
//!   lights      the lights: one value for what every light shows, and what each carrier is sent
//!   control     what the controls mean: the controls thread's state and its one step
//!   machine     the owner of the machine's state: its start and stop, the outputs, in order
//!   files       files on a drive or a peer: what is asked of one, and the ring that asks, never waiting
//!   engine      a deck's state, the platter's state machine, and the block made from them
//!   waveform    a track's overview and detail, made as it loads
//!   scene       the screen as data: a list of draw commands made from what the threads publish
//!   display     what draws on the panel: the card, the GPU's command stream, the painter
//!   disk        drives and what is loaded from them: the loader, the mounter, the settings kept
//!   net         the deck on the network: its 9P server, discovery, pairing
//!   threads     the threads' bodies: deck, controls, draw, disk, net
//!   audio       the deck's audio out: the kernel's PCM interface, and a block as the device's words
pub const core = @import("zlktr_core");
pub const config = @import("config");
pub const Thread = @import("app/Thread.zig");
pub const lifecycle = @import("app/lifecycle.zig");
pub const info = @import("app/info.zig");
pub const trace = @import("app/trace.zig");
pub const counts = @import("app/counts.zig");
pub const timing = @import("timing/root.zig");
pub const links = @import("links/root.zig");
pub const jog = @import("jog/root.zig");
pub const arena = @import("arena/root.zig");
pub const lights = @import("lights/root.zig");
pub const control = @import("control/root.zig");
pub const machine = @import("machine/root.zig");
pub const files = @import("files/root.zig");
pub const engine = @import("engine/root.zig");
pub const waveform = @import("waveform/root.zig");
pub const disk = @import("disk/root.zig");
pub const net = @import("net/root.zig");
pub const threads = @import("threads/root.zig");
pub const audio = @import("audio/root.zig");
pub const scene = @import("screen.zig").scene;
pub const display = @import("display/root.zig");

test {
    _ = core;
    _ = Thread;
    _ = lifecycle;
    _ = info;
    _ = trace;
    _ = counts;
    _ = timing;
    _ = links;
    _ = lights;
    _ = jog;
    _ = arena;
    _ = control;
    _ = machine;
    _ = files;
    _ = engine;
    _ = waveform;
    _ = disk;
    _ = net;
    _ = threads;
    _ = audio;
    _ = scene;
    _ = display;
}
