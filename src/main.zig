const std = @import("std");
const net = std.net;
const posix = std.posix;
const Allocator = std.mem.Allocator;

const Server = @import("Server.zig");
const CommandProcessor = @import("CommandProcessor.zig");

// TODO
// Configurable parameters to be added;
// - Maximum number of connections;
// - Timeouts (read and write);
// - Address and port;
// - PoW difficulty;

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const allocator = gpa.allocator();

    // Initialize command processor and start worker thread
    var command_processor = CommandProcessor.init(allocator);
    defer command_processor.deinit();
    try command_processor.start();

    // Initialize server with command processor reference
    var server = try Server.init(allocator, 4096, &command_processor);
    defer server.deinit();

    const address = try std.net.Address.parseIp("127.0.0.1", 8282);
    try server.run(address);
    std.debug.print("Server stopped\n", .{});
}
