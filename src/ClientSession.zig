const Self = @This();

const std = @import("std");
const Io = std.Io;

pub const ClientState = enum {
    Connected, // Just connected, waiting for CONNECT
    WaitingForPoW, // PoW challenge sent, waiting for solution
    Ready, // Session established, can send some actions
};

state: ClientState,
nonce: [32]u8 = undefined, // 32-byte buffer storing hex encoding of 16 random bytes
pow_attempts: u8 = 0,

// Set by business logic (e.g. PoW attempt cap exceeded) to close the
// connection after the current response is sent.
should_close: bool = false,

pub fn init() Self {
    return .{ .state = .Connected };
}

pub fn generateNonce(self: *Self, io: Io) void {
    var raw: [16]u8 = undefined;
    io.random(&raw);
    const hex = "0123456789abcdef";
    for (raw, 0..) |byte, i| {
        self.nonce[i * 2] = hex[byte >> 4];
        self.nonce[i * 2 + 1] = hex[byte & 0xf];
    }
}
