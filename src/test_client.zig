// E2E test client: CONNECT -> PoW -> PUT/GET/DELETE/PING with assertions
const std = @import("std");
const Io = std.Io;
const sha256 = std.crypto.hash.sha2.Sha256;

const Conn = struct {
    reader: *Io.Reader,
    writer: *Io.Writer,
};

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    const allocator = init.gpa;

    const address = try Io.net.IpAddress.parse("127.0.0.1", 8282);
    const stream = try address.connect(io, .{ .mode = .stream });
    defer stream.close(io);

    var read_buf: [8192]u8 = undefined;
    var write_buf: [8192]u8 = undefined;
    var stream_reader = stream.reader(io, &read_buf);
    var stream_writer = stream.writer(io, &write_buf);
    const socket: Conn = .{ .reader = &stream_reader.interface, .writer = &stream_writer.interface };

    // 1. CONNECT -> CHALLENGE
    try writeMessage(socket, "CONNECT\r\n");
    const challenge_resp = try readMessage(socket, allocator);
    defer allocator.free(challenge_resp);
    if (!std.mem.startsWith(u8, challenge_resp, "CHALLENGE\r\n")) {
        std.debug.print("Expected CHALLENGE, got: {s}\n", .{challenge_resp});
        return error.TestFailed;
    }

    // Parse difficulty and nonce from challenge payload
    const challenge_payload = challenge_resp["CHALLENGE\r\n".len..];
    const space_idx = std.mem.indexOf(u8, challenge_payload, " ") orelse return error.TestFailed;
    const difficulty = try std.fmt.parseInt(u8, challenge_payload[0..space_idx], 10);
    const nonce = challenge_payload[space_idx + 1 ..];

    // 2. Solve PoW and send POW response
    var counter_buf: [32]u8 = undefined;
    const counter_str = solvePoW(nonce, difficulty, &counter_buf);
    const pow_msg = try std.fmt.allocPrint(allocator, "POW\r\n{s}", .{counter_str});
    defer allocator.free(pow_msg);
    try writeMessage(socket, pow_msg);
    const pow_resp = try readMessage(socket, allocator);
    defer allocator.free(pow_resp);
    if (!std.mem.startsWith(u8, pow_resp, "OK")) {
        std.debug.print("Expected OK after POW, got: {s}\n", .{pow_resp});
        return error.TestFailed;
    }

    // 3. PUT hello world -> OK
    try writeMessage(socket, "PUT\r\nhello world");
    const put_resp = try readMessage(socket, allocator);
    defer allocator.free(put_resp);
    if (!std.mem.startsWith(u8, put_resp, "OK")) {
        std.debug.print("Expected OK after PUT, got: {s}\n", .{put_resp});
        return error.TestFailed;
    }

    // 4. GET hello -> DATA\r\nworld
    try writeMessage(socket, "GET\r\nhello");
    const get_resp = try readMessage(socket, allocator);
    defer allocator.free(get_resp);
    if (!std.mem.startsWith(u8, get_resp, "DATA\r\nworld")) {
        std.debug.print("Expected DATA\\r\\nworld after GET, got: {s}\n", .{get_resp});
        return error.TestFailed;
    }

    // 5. DELETE hello -> OK
    try writeMessage(socket, "DELETE\r\nhello");
    const del_resp = try readMessage(socket, allocator);
    defer allocator.free(del_resp);
    if (!std.mem.startsWith(u8, del_resp, "OK")) {
        std.debug.print("Expected OK after DELETE, got: {s}\n", .{del_resp});
        return error.TestFailed;
    }

    // 6. GET hello after delete -> ERROR\r\nnot found
    try writeMessage(socket, "GET\r\nhello");
    const get2_resp = try readMessage(socket, allocator);
    defer allocator.free(get2_resp);
    if (!std.mem.startsWith(u8, get2_resp, "ERROR\r\nnot found")) {
        std.debug.print("Expected ERROR\\r\\nnot found after GET, got: {s}\n", .{get2_resp});
        return error.TestFailed;
    }

    // 7. PING -> PONG
    try writeMessage(socket, "PING\r\n");
    const ping_resp = try readMessage(socket, allocator);
    defer allocator.free(ping_resp);
    if (!std.mem.startsWith(u8, ping_resp, "PONG")) {
        std.debug.print("Expected PONG, got: {s}\n", .{ping_resp});
        return error.TestFailed;
    }

    std.debug.print("All tests passed!\n", .{});
}

fn readMessage(conn: Conn, allocator: std.mem.Allocator) ![]u8 {
    const len = try conn.reader.takeInt(u32, .little);
    return allocator.dupe(u8, try conn.reader.take(len));
}

fn solvePoW(nonce: []const u8, difficulty: u8, buf: []u8) []u8 {
    var counter: u64 = 0;
    while (true) {
        const counter_str = std.fmt.bufPrint(buf, "{d}", .{counter}) catch unreachable;
        var hasher = sha256.init(.{});
        hasher.update(nonce);
        hasher.update(":");
        hasher.update(counter_str);
        var digest: [32]u8 = undefined;
        hasher.final(&digest);
        if (leadingZeroBits(&digest) >= difficulty) {
            return counter_str;
        }
        counter += 1;
    }
}

fn leadingZeroBits(digest: *const [32]u8) u32 {
    var counted: u32 = 0;
    for (digest) |byte| {
        counted += @clz(byte);
        if (byte != 0) break;
    }
    return counted;
}

fn writeMessage(conn: Conn, msg: []const u8) !void {
    try conn.writer.writeInt(u32, @intCast(msg.len), .little);
    try conn.writer.writeAll(msg);
    try conn.writer.flush();
}
