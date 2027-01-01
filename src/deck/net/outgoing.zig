//! The outgoing 9P connection, published by the disk thread. Discovery supplies the
//! endpoint; only an authenticated session is present. No key is published here.
const core = @import("zlktr_core");

pub const Outgoing = struct {
    state: State = .none,
    /// The desktop chosen, and where it is. In `none` they are the last one's, or empty.
    uid: core.ids.Uid = .from(0),
    name: core.discovery.Name = .{},
    address: [4]u8 = @splat(0),
    port: u16 = 0,

    pub const State = enum { none, reaching, present };
};
