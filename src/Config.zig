const std = @import("std");
const IpAddress = std.Io.net.IpAddress;

const argsParser = @import("args");

const Store = @import("Store.zig");

const Config = @This();

const log = std.log.scoped(.config);

address: IpAddress,
max_concurrent_clients: u32,
read_timeout_ms: u32,
pow_difficulty: u8,
pow_max_attempts: u8,
store_limits: Store.Limits,

const Flags = struct {
    help: bool = false,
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

    pub const meta = .{
        .usage_summary = "[options]",
        .option_docs = .{
            .help = "Show this help and exit",
            .host = "Address to bind (default: 127.0.0.1)",
            .port = "Port to listen on (default: 8282)",
            .@"max-clients" = "Maximum concurrent clients (default: 4096)",
            .@"read-timeout" = "Read timeout in milliseconds (default: 5000)",
            .@"pow-difficulty" = "Proof-of-work difficulty (default: 20)",
            .@"pow-max-attempts" = "Proof-of-work attempts before disconnect (default: 5)",
            .@"max-keys" = "Maximum number of keys in the store",
            .@"max-store-bytes" = "Maximum total bytes in the store",
        },
    };
};

pub fn parse(init: std.process.Init) Config {
    var opts = argsParser.parseForCurrentProcess(Flags, init, .print) catch std.process.exit(1);
    defer opts.deinit();

    if (opts.options.help) {
        var buf: [1024]u8 = undefined;
        var stdout = std.Io.File.stdout().writer(init.io, &buf);
        argsParser.printHelp(Flags, opts.executable_name orelse "imkv", &stdout.interface) catch {};
        stdout.interface.flush() catch {};
        std.process.exit(0);
    }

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
