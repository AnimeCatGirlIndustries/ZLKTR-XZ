//! A device found on the network, as the network thread publishes it for the disk thread:
//! what discovery heard of it, and the session key the deck kept for it at a pairing.
//! Discovery itself is zlktr-core's (`core.discovery`), the same machine the desktop runs.
const core = @import("zlktr_core");

pub const Found = struct {
    peer: core.discovery.Peer,
    /// None when the deck never paired with it: such a device is shown, never connected to.
    key: ?[64]u8 = null,
};
