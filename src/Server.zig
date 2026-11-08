const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;

const Command = @import("Command.zig");
const Config = @import("Config.zig");
const Connection = @import("Connection.zig");
const Store = @import("Store.zig");

const log = std.log.scoped(.server);

/// Accepts clients until canceled. Each client runs as its own concurrent
/// task. At most `config.max_concurrent_clients` clients are served at once;
/// further clients wait in the kernel accept backlog.
pub fn run(io: Io, gpa: Allocator, config: *const Config, store: *Store) !void {
    var server = try config.address.listen(io, .{ .reuse_address = true });
    defer server.deinit(io);

    log.info("Server accepting connections on address: {f}", .{config.address});

    const ctx: Command.Context = .{ .io = io, .gpa = gpa, .store = store, .config = config };
    var slots: Io.Semaphore = .{ .permits = config.max_concurrent_clients };
    var group: Io.Group = .init;
    defer group.cancel(io);

    while (true) {
        try slots.wait(io);

        const stream = server.accept(io) catch |err| {
            slots.post(io);
            if (err == error.Canceled) return err;
            log.err("failed to accept connection: {}", .{err});
            continue;
        };
        log.debug("Client connection accepted", .{});

        group.concurrent(io, Connection.run, .{ &ctx, stream, &slots }) catch |err| {
            log.err("failed to start client task: {}", .{err});
            stream.close(io);
            slots.post(io);
        };
    }
}
