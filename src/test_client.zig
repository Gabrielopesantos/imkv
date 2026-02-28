// E2E test client: CONNECT -> PoW -> PUT/GET/DELETE/PING with assertions
const std = @import("std");
const posix = std.posix;
const sha256 = std.crypto.hash.sha2.Sha256;

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    defer if (gpa.deinit() == .leak) @panic("Memory leak detected in test client");
    const allocator = gpa.allocator();

    const address = try std.net.Address.parseIp("127.0.0.1", 8282);
    const socket = try posix.socket(address.any.family, posix.SOCK.STREAM, posix.IPPROTO.TCP);
    defer posix.close(socket);
    try posix.connect(socket, &address.any, address.getOsSockLen());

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

fn readMessage(socket: posix.socket_t, allocator: std.mem.Allocator) ![]u8 {
    var len_buf: [4]u8 = undefined;
    try readAll(socket, &len_buf);
    const len = std.mem.readInt(u32, &len_buf, .little);
    const buf = try allocator.alloc(u8, len);
    errdefer allocator.free(buf);
    try readAll(socket, buf);
    return buf;
}

fn readAll(socket: posix.socket_t, buf: []u8) !void {
    var total: usize = 0;
    while (total < buf.len) {
        const n = try posix.recv(socket, buf[total..], 0);
        if (n == 0) return error.ConnectionClosed;
        total += n;
    }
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

fn writeMessage(socket: posix.socket_t, msg: []const u8) !void {
    var buf: [4]u8 = undefined;
    std.mem.writeInt(u32, &buf, @intCast(msg.len), .little);
    var vec = [2]posix.iovec_const{
        .{ .len = 4, .base = &buf },
        .{ .len = msg.len, .base = msg.ptr },
    };
    try writeAllVectored(socket, &vec);
}

fn writeAllVectored(socket: posix.socket_t, vec: []posix.iovec_const) !void {
    var i: usize = 0;
    while (true) {
        var n = try posix.writev(socket, vec[i..]);
        while (n >= vec[i].len) {
            n -= vec[i].len;
            i += 1;
            if (i >= vec.len) return;
        }
        vec[i].base += n;
        vec[i].len -= n;
    }
}
