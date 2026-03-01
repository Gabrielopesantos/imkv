const std = @import("std");
const net = std.net;
const posix = std.posix;
const Allocator = std.mem.Allocator;

const Config = @import("Config.zig");
const Server = @import("Server.zig");
const CommandProcessor = @import("CommandProcessor.zig");
const Store = @import("Store.zig");

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const allocator = gpa.allocator();

    const config = Config.parse(allocator);

    var store = Store.init(allocator);
    defer store.deinit();

    // Initialize command processor and start worker thread
    var command_processor = CommandProcessor.init(allocator, &store, &config);
    defer command_processor.deinit();
    try command_processor.start();

    // Initialize server with command processor reference
    var server = try Server.init(allocator, &config, &command_processor);
    defer server.deinit();

    try server.run(config.address);
    std.debug.print("Server stopped\n", .{});
}
