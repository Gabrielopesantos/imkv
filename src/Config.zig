const Config = @This();

const std = @import("std");
const Allocator = std.mem.Allocator;
const argsParser = @import("args");

const log = std.log.scoped(.config);

address: std.net.Address,
max_concurrent_clients: u32,
read_timeout_ms: u32,
pow_difficulty: u8,
pow_max_attempts: u8,

const Flags = struct {
    host: ?[]const u8 = null,
    port: u16 = 8282,
    @"max-clients": u32 = 4096,
    @"read-timeout": u32 = 5_000,
    @"pow-difficulty": u8 = 20,
    @"pow-max-attempts": u8 = 5,

    pub const shorthands = .{
        .h = "host",
        .p = "port",
    };
};

pub fn parse(allocator: Allocator) Config {
    var opts = argsParser.parseForCurrentProcess(Flags, allocator, .print) catch std.process.exit(1);
    defer opts.deinit();

    const flags = opts.options;
    const host = flags.host orelse "127.0.0.1";
    const address = std.net.Address.parseIp(host, flags.port) catch |err| {
        log.err("Invalid --host/--port: {}\n", .{err});
        std.process.exit(1);
    };

    return .{
        .address = address,
        .max_concurrent_clients = flags.@"max-clients",
        .read_timeout_ms = flags.@"read-timeout",
        .pow_difficulty = flags.@"pow-difficulty",
        .pow_max_attempts = flags.@"pow-max-attempts",
    };
}
