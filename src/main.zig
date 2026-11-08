const std = @import("std");
const Io = std.Io;

const Config = @import("Config.zig");
const Server = @import("Server.zig");
const Shutdown = @import("Shutdown.zig");
const Store = @import("Store.zig");

const log = std.log.scoped(.main);

pub fn main(init: std.process.Init) !void {
    // Must run before any thread starts; see Shutdown.init.
    const shutdown = try Shutdown.init();
    defer shutdown.deinit();

    const io = init.io;
    const config = Config.parse(init);

    var store = Store.init(init.gpa, config.store_limits);
    defer store.deinit();

    // Run the server and the signal wait side by side. Whichever ends first
    // cancels the other: a signal stops the server, and a server error (for
    // example AddressInUse) stops the signal wait.
    const Outcome = union(enum) {
        server: @typeInfo(@TypeOf(Server.run)).@"fn".return_type.?,
        signal: Io.File.ReadStreamingError!u32,
    };
    var buffer: [2]Outcome = undefined;
    var select: Io.Select(Outcome) = .init(io, &buffer);
    try select.concurrent(.server, Server.run, .{ io, init.gpa, &config, &store });
    try select.concurrent(.signal, Shutdown.wait, .{ shutdown, io });

    const first = try select.await();
    _ = select.cancel();

    switch (first) {
        .server => |result| return result,
        .signal => |result| log.info("Received signal {d}, shutting down", .{try result}),
    }
}
