const std = @import("std");

pub const FromTextError = error{
    EmptyMessage,
    MissingCommandDelimiter,
    MalformedPayload,
    InvalidCommand,
};

/// Parses `msg` without allocating. All slice fields in the returned value alias
/// the input buffer directly. The caller must ensure `msg` remains valid for the
/// entire lifetime of the returned value.
pub const Request = union(enum) {
    connect: void,
    ping: void,
    put: struct { key: []const u8, value: []const u8 },
    get: []const u8,
    delete: []const u8,
    pow: []const u8,

    pub fn fromText(msg: []const u8) FromTextError!Request {
        if (msg.len == 0) return error.EmptyMessage;

        const delimiter_idx = std.mem.indexOf(u8, msg, "\r\n") orelse
            return error.MissingCommandDelimiter;

        const cmd_str = msg[0..delimiter_idx];
        const payload_str = std.mem.trim(u8, msg[delimiter_idx + 2 ..], " \t");

        if (std.mem.eql(u8, cmd_str, "CONNECT")) return .{ .connect = {} };
        if (std.mem.eql(u8, cmd_str, "PING")) return .{ .ping = {} };
        if (std.mem.eql(u8, cmd_str, "GET")) return .{ .get = payload_str };
        if (std.mem.eql(u8, cmd_str, "DELETE")) return .{ .delete = payload_str };
        if (std.mem.eql(u8, cmd_str, "POW")) return .{ .pow = payload_str };
        if (std.mem.eql(u8, cmd_str, "PUT")) {
            const space_idx = std.mem.indexOf(u8, payload_str, " ") orelse
                return error.MalformedPayload;
            const key = payload_str[0..space_idx];
            const value = std.mem.trim(u8, payload_str[space_idx + 1 ..], " \t\r\n");
            return .{ .put = .{ .key = key, .value = value } };
        }

        return error.InvalidCommand;
    }
};

pub const Response = union(enum) {
    challenge: struct { difficulty: u8, nonce: []const u8 },
    pong: void,
    ok: ?[]const u8,
    error_msg: []const u8,
    data: []const u8,

    pub fn toText(self: Response, allocator: std.mem.Allocator) ![]u8 {
        return switch (self) {
            .pong => try std.fmt.allocPrint(allocator, "PONG\r\n", .{}),
            .ok => |content| try std.fmt.allocPrint(allocator, "OK\r\n{s}", .{content orelse ""}),
            .error_msg => |msg| try std.fmt.allocPrint(allocator, "ERROR\r\n{s}", .{msg}),
            .data => |content| try std.fmt.allocPrint(allocator, "DATA\r\n{s}", .{content}),
            .challenge => |ch| try std.fmt.allocPrint(allocator, "CHALLENGE\r\n{d} {s}", .{ ch.difficulty, ch.nonce }),
        };
    }

    pub fn createChallenge(difficulty: u8, nonce: []const u8) Response {
        return .{ .challenge = .{ .difficulty = difficulty, .nonce = nonce } };
    }

    pub fn createPong() Response {
        return .{ .pong = {} };
    }

    pub fn createOk(content: ?[]const u8) Response {
        return .{ .ok = content };
    }

    pub fn createError(msg: []const u8) Response {
        return .{ .error_msg = msg };
    }

    pub fn createData(content: []const u8) Response {
        return .{ .data = content };
    }
};

test "fromText connect" {
    const req = try Request.fromText("CONNECT\r\n");
    try std.testing.expect(req == .connect);
}

test "fromText pow" {
    const req = try Request.fromText("POW\r\n12345");
    try std.testing.expectEqualStrings("12345", req.pow);
}

test "fromText put" {
    const req = try Request.fromText("PUT\r\nfoo bar baz");
    try std.testing.expectEqualStrings("foo", req.put.key);
    try std.testing.expectEqualStrings("bar baz", req.put.value);
}

test "fromText ping" {
    const req = try Request.fromText("PING\r\n");
    try std.testing.expect(req == .ping);
}

test "toText challenge" {
    const resp = Response.createChallenge(20, "nonce");
    const text = try resp.toText(std.testing.allocator);
    defer std.testing.allocator.free(text);
    try std.testing.expectEqualStrings("CHALLENGE\r\n20 nonce", text);
}

test "fromText put missing space returns error" {
    const result = Request.fromText("PUT\r\nonly_key");
    try std.testing.expectError(error.MalformedPayload, result);
}
