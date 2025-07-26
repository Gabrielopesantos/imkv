const Client = @This();

const std = @import("std");
const posix = std.posix;
const Reader = @import("Reader.zig");

socket: posix.socket_t,
address: std.net.Address,

pub fn handle(self: Client) void {
    defer posix.close(self.socket);
    self._handle() catch |err| switch (err) {
        error.Closed => {},
        error.WouldBlock => {},
        else => std.debug.print("[{any}] client handle error: {}\n", .{ self.address, err }),
    };
}

fn _handle(self: Client) !void {
    const socket = self.socket;
    std.debug.print("[{}] connected\n", .{self.address});

    const timeout = posix.timeval{ .sec = 2, .usec = 500_000 };
    try posix.setsockopt(socket, posix.SOL.SOCKET, posix.SO.RCVTIMEO, &std.mem.toBytes(timeout));
    try posix.setsockopt(socket, posix.SOL.SOCKET, posix.SO.SNDTIMEO, &std.mem.toBytes(timeout));

    var buf: [1024]u8 = undefined;
    var reader = Reader{ .pos = 0, .buf = &buf, .socket = socket };

    while (true) {
        const msg = try reader.readMessage();
        std.debug.print("[{}] sent: {s}\n", .{ self.address, msg });
    }
}
