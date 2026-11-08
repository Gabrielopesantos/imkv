//! Parses one request, runs it against the session and the store, and writes
//! the response payload to a writer.
const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const Sha256 = std.crypto.hash.sha2.Sha256;
const message_types = @import("message.zig");
const Request = message_types.Request;
const Response = message_types.Response;
const Store = @import("Store.zig");
const Config = @import("Config.zig");
const ClientSession = @import("ClientSession.zig");
const Reader = @import("Reader.zig");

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
                if (verifyPoW(&session.nonce, counter_str, ctx.config.pow_difficulty)) {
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

fn verifyPoW(nonce: *const [32]u8, counter_str: []const u8, difficulty: u8) bool {
    var hasher = Sha256.init(.{});
    hasher.update(nonce);
    hasher.update(":");
    hasher.update(counter_str);
    var digest: [Sha256.digest_length]u8 = undefined;
    hasher.final(&digest);
    return checkLeadingZeroBits(digest, difficulty);
}

fn checkLeadingZeroBits(digest: [32]u8, bits: u8) bool {
    var counted: u32 = 0;
    for (digest) |byte| {
        counted += @clz(byte);
        if (byte != 0) break;
    }
    return counted >= bits;
}

test "checkLeadingZeroBits all-zero passes 32" {
    const digest: [32]u8 = @splat(0);
    try std.testing.expect(checkLeadingZeroBits(digest, 32));
}

test "checkLeadingZeroBits 0xFF fails 1" {
    var digest: [32]u8 = @splat(0);
    digest[0] = 0xFF;
    try std.testing.expect(!checkLeadingZeroBits(digest, 1));
}

test "checkLeadingZeroBits 0x0F has 4 leading zero bits" {
    var digest: [32]u8 = @splat(0);
    digest[0] = 0x0F;
    try std.testing.expect(checkLeadingZeroBits(digest, 4));
    try std.testing.expect(!checkLeadingZeroBits(digest, 5));
}

test "checkLeadingZeroBits 0x00 0x0F has 12 leading zero bits" {
    var digest: [32]u8 = @splat(0);
    digest[0] = 0x00;
    digest[1] = 0x0F;
    try std.testing.expect(checkLeadingZeroBits(digest, 12));
    try std.testing.expect(!checkLeadingZeroBits(digest, 13));
}

test "verifyPoW difficulty 0 always passes" {
    const nonce: [32]u8 = @splat('a');
    try std.testing.expect(verifyPoW(&nonce, "0", 0));
    try std.testing.expect(verifyPoW(&nonce, "999", 0));
}
