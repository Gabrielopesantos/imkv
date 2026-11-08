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
        const payload_str = msg[delimiter_idx + 2 ..];

        if (std.mem.eql(u8, cmd_str, "CONNECT")) return .{ .connect = {} };
        if (std.mem.eql(u8, cmd_str, "PING")) return .{ .ping = {} };
        if (std.mem.eql(u8, cmd_str, "GET")) return .{ .get = try nonEmpty(payload_str) };
        if (std.mem.eql(u8, cmd_str, "DELETE")) return .{ .delete = try nonEmpty(payload_str) };
        if (std.mem.eql(u8, cmd_str, "POW")) return .{ .pow = payload_str };
        if (std.mem.eql(u8, cmd_str, "PUT")) {
            const space_idx = std.mem.indexOf(u8, payload_str, " ") orelse
                return error.MalformedPayload;
            const key = try nonEmpty(payload_str[0..space_idx]);
            const value = payload_str[space_idx + 1 ..];
            return .{ .put = .{ .key = key, .value = value } };
        }

        return error.InvalidCommand;
    }

    fn nonEmpty(key: []const u8) FromTextError![]const u8 {
        if (key.len == 0) return error.MalformedPayload;
        return key;
    }
};

pub const Response = union(enum) {
    challenge: struct { difficulty: u8, nonce: []const u8 },
    pong: void,
    ok: ?[]const u8,
    error_msg: []const u8,
    data: []const u8,

    pub fn write(self: Response, w: *std.Io.Writer) std.Io.Writer.Error!void {
        switch (self) {
            .pong => try w.writeAll("PONG\r\n"),
            .ok => |content| try w.print("OK\r\n{s}", .{content orelse ""}),
            .error_msg => |msg| try w.print("ERROR\r\n{s}", .{msg}),
            .data => |content| try w.print("DATA\r\n{s}", .{content}),
            .challenge => |ch| try w.print("CHALLENGE\r\n{d} {s}", .{ ch.difficulty, ch.nonce }),
        }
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

test "write challenge" {
    var buf: [64]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    try Response.createChallenge(20, "nonce").write(&w);
    try std.testing.expectEqualStrings("CHALLENGE\r\n20 nonce", w.buffered());
}

test "fromText put missing space returns error" {
    const result = Request.fromText("PUT\r\nonly_key");
    try std.testing.expectError(error.MalformedPayload, result);
}

test "fromText empty key returns error" {
    try std.testing.expectError(error.MalformedPayload, Request.fromText("GET\r\n"));
    try std.testing.expectError(error.MalformedPayload, Request.fromText("DELETE\r\n"));
    try std.testing.expectError(error.MalformedPayload, Request.fromText("PUT\r\n value"));
}

test "fromText put empty value is allowed" {
    const req = try Request.fromText("PUT\r\nkey ");
    try std.testing.expectEqualStrings("key", req.put.key);
    try std.testing.expectEqualStrings("", req.put.value);
}
