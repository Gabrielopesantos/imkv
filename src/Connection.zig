//! Serves one client: reads length-prefixed requests, runs them, and writes
//! length-prefixed responses, in order, until the client leaves, times out or
//! is told to close.
const std = @import("std");
const Io = std.Io;
const Reader = @import("Reader.zig");
const Command = @import("Command.zig");
const ClientSession = @import("ClientSession.zig");

const log = std.log.scoped(.connection);

/// Largest response payload; with the 4-byte header it fills one 4 KiB frame.
const max_response_len = 4096 - Reader.header_len;

/// Task entry point. Always closes `stream` and returns the slot to `slots`.
pub fn run(ctx: *const Command.Context, stream: Io.net.Stream, slots: *Io.Semaphore) Io.Cancelable!void {
    defer slots.post(ctx.io);
    defer stream.close(ctx.io);

    serve(ctx, stream) catch |err| switch (err) {
        error.Canceled => return error.Canceled,
        error.Closed => log.debug("Client closed the connection", .{}),
        error.Timeout => log.debug("Read timeout exceeded, closing down client", .{}),
        else => log.err("Closing connection after error: {}", .{err}),
    };
}

fn serve(ctx: *const Command.Context, stream: Io.net.Stream) !void {
    const io = ctx.io;
    const timeout: Io.Timeout = .{ .duration = .{
        .raw = .fromMilliseconds(ctx.config.read_timeout_ms),
        .clock = .awake,
    } };

    var read_buf: [Reader.min_buffer_len]u8 = undefined;
    var reader = Reader.init(&read_buf);

    var write_buf: [Reader.header_len + max_response_len]u8 = undefined;
    var stream_writer = stream.writer(io, &write_buf);
    const out = &stream_writer.interface;

    var session = ClientSession.init();

    while (true) {
        const msg = try reader.readMessage(io, stream, timeout);

        var payload_buf: [max_response_len]u8 = undefined;
        var payload: Io.Writer = .fixed(&payload_buf);
        Command.handle(ctx, &session, msg, &payload);

        const bytes = payload.buffered();
        out.writeInt(u32, @intCast(bytes.len), .little) catch return stream_writer.err.?;
        out.writeAll(bytes) catch return stream_writer.err.?;
        out.flush() catch return stream_writer.err.?;

        if (session.should_close) return;
    }
}
