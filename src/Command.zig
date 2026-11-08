//! Parses one request, runs it against the session and the store, and writes
//! the response payload to a writer.
const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;

const ClientSession = @import("ClientSession.zig");
const Config = @import("Config.zig");
const message_types = @import("message.zig");
const Request = message_types.Request;
const Response = message_types.Response;
const pow = @import("pow.zig");
const Reader = @import("Reader.zig");
const Store = @import("Store.zig");

const log = std.log.scoped(.command);

/// Largest response payload; with the length header it fills one 4 KiB frame.
pub const max_response_len = 4096 - Reader.header_len;

// A stored value comes from one request, so it is shorter than
// `Reader.max_message_size`. This makes sure the GET response for any stored
// value fits in one response frame, so PUT needs no runtime size check.
comptime {
    std.debug.assert(Reader.max_message_size + "DATA\r\n".len <= max_response_len);
}

/// Shared, read-only state that every connection uses.
pub const Context = struct {
    io: Io,
    gpa: Allocator,
    store: *Store,
    config: *const Config,
};

/// Writes the response for `message_text` to `w`. Never fails: when a command
/// fails, any partial output is discarded and an error response is written.
/// `w` must be a fixed writer (`std.Io.Writer.fixed`).
pub fn handle(ctx: *const Context, session: *ClientSession, message_text: []const u8, w: *Io.Writer) void {
    const request = Request.fromText(message_text) catch |err| {
        log.debug("Failed to parse message: {}", .{err});
        writeFallback(w, "Invalid message format");
        return;
    };

    execute(ctx, session, request, w) catch |err| {
        log.err("Failed to process command: {}", .{err});
        writeFallback(w, "internal error");
    };
}

fn writeFallback(w: *Io.Writer, msg: []const u8) void {
    w.end = 0;
    // A fixed writer always has room for these short messages.
    Response.createError(msg).write(w) catch unreachable;
}

fn execute(ctx: *const Context, session: *ClientSession, request: Request, w: *Io.Writer) !void {
    const response: Response = switch (session.state) {
        .Connected => switch (request) {
            .connect => blk: {
                session.generateNonce(ctx.io);
                session.state = .WaitingForPoW;
                break :blk Response.createChallenge(ctx.config.pow_difficulty, &session.nonce);
            },
            else => Response.createError("expected CONNECT"),
        },
        .WaitingForPoW => switch (request) {
            .pow => |counter_str| blk: {
                if (pow.verify(&session.nonce, counter_str, ctx.config.pow_difficulty)) {
                    session.state = .Ready;
                    break :blk Response.createOk(null);
                }
                session.pow_attempts += 1;
                if (session.pow_attempts >= ctx.config.pow_max_attempts) {
                    session.should_close = true;
                }
                break :blk Response.createError("invalid proof of work");
            },
            else => Response.createError("expected POW"),
        },
        .Ready => switch (request) {
            .ping => Response.createPong(),
            .put => |kv| blk: {
                ctx.store.put(ctx.io, kv.key, kv.value) catch |err| switch (err) {
                    error.StoreFull => break :blk Response.createError("store full"),
                    else => |e| return e,
                };
                break :blk Response.createOk(null);
            },
            .get => |key| {
                const value = try ctx.store.get(ctx.io, ctx.gpa, key) orelse
                    return Response.createError("not found").write(w);
                defer ctx.gpa.free(value);
                return Response.createData(value).write(w);
            },
            .delete => |key| blk: {
                try ctx.store.delete(ctx.io, key);
                break :blk Response.createOk(null);
            },
            else => Response.createError("unknown command"),
        },
    };
    try response.write(w);
}
