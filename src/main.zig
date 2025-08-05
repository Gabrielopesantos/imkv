const std = @import("std");
const net = std.net;
const posix = std.posix;
const Allocator = std.mem.Allocator;

const Server = @import("Server.zig");

// TODO
// Modifiable parameters to be added;
// - Maximum number of connections;
// - Address;
// - Timeouts (read and write);
//
// Auto reload config??

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const allocator = gpa.allocator();

    var server = try Server.init(allocator, 4096);
    defer server.deinit();

    const address = try std.net.Address.parseIp("127.0.0.1", 8282);
    try server.run(address);
    std.debug.print("Server stopped\n", .{});
}
