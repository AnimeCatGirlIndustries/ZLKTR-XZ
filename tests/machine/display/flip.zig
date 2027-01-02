//! The wait for a flip of the display's card, for the cases here: the card's descriptor is
//! polled until it has events, and what reads them says whether a flip was among them.
const std = @import("std");
const os = @import("os");
const deck = @import("deck");
const draw = @import("zlktr_core").draw;
const far = @import("far");

const linux = std.os.linux;
const Display = deck.display.xdj_xz.Display;
const Card = @import("devices").display.kms.Card;

/// How long one poll of the card waits before the wait's end is looked at again.
const poll_ms = 100;

/// The display's next frame shown, waited for; null when none came in `ms`.
pub fn shown(display: *Display, ms: u64) !?draw.display.Shown {
    const wait: far.Wait = .within(ms);
    while (!wait.over()) {
        if (!os.sys.poll(display.fd(), linux.POLL.IN, poll_ms)) continue;
        if (try display.shown()) |s| return s;
    }
    return null;
}

/// The card's next flip shown, waited for; false when none came in `ms`.
pub fn flipped(card: *Card, ms: u64) !bool {
    const wait: far.Wait = .within(ms);
    while (!wait.over()) {
        if (os.sys.poll(card.fd, linux.POLL.IN, poll_ms) and try card.events()) return true;
    }
    return false;
}
