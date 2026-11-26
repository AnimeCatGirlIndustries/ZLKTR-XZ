//! The outgoing 9P connection, published by the disk thread. Discovery supplies the
//! endpoint; only an authenticated session is present. No key is published here.
const discovery = @import("discovery.zig");

pub const Connection = struct {
    state: State = .none,
    uid: discovery.Uid = .from(0),
    name: [discovery.name_most]u8 = undefined,
    name_len: u8 = 0,
    address: [4]u8 = @splat(0),
    port: u16 = 0,

    pub const State = enum { none, reaching, present };

    pub fn nameText(self: *const Connection) []const u8 {
        return self.name[0..self.name_len];
    }
};
