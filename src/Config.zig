const Config = @This();

const std = @import("std");
const IpAddress = std.Io.net.IpAddress;
const argsParser = @import("args");
const Store = @import("Store.zig");

const log = std.log.scoped(.config);

address: IpAddress,
max_concurrent_clients: u32,
read_timeout_ms: u32,
pow_difficulty: u8,
pow_max_attempts: u8,
store_limits: Store.Limits,

const Flags = struct {
    host: ?[]const u8 = null,
    port: u16 = 8282,
    @"max-clients": u32 = 4096,
    @"read-timeout": u32 = 5_000,
    @"pow-difficulty": u8 = 20,
    @"pow-max-attempts": u8 = 5,
    @"max-keys": usize = (Store.Limits{}).max_keys,
    @"max-store-bytes": usize = (Store.Limits{}).max_bytes,

    pub const shorthands = .{
        .h = "host",
        .p = "port",
    };
};

pub fn parse(init: std.process.Init) Config {
    var opts = argsParser.parseForCurrentProcess(Flags, init, .print) catch std.process.exit(1);
    defer opts.deinit();

    const flags = opts.options;
    const host = flags.host orelse "127.0.0.1";
    const address = IpAddress.parse(host, flags.port) catch |err| {
        log.err("Invalid --host/--port: {}", .{err});
        std.process.exit(1);
    };

    return .{
        .address = address,
        .max_concurrent_clients = flags.@"max-clients",
        .read_timeout_ms = flags.@"read-timeout",
        .pow_difficulty = flags.@"pow-difficulty",
        .pow_max_attempts = flags.@"pow-max-attempts",
        .store_limits = .{
            .max_keys = flags.@"max-keys",
            .max_bytes = flags.@"max-store-bytes",
        },
    };
}
