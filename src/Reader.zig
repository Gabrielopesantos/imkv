const Reader = @This();

const std = @import("std");
const Io = std.Io;

pub const header_len: usize = 4; // 4-byte little-endian u32 length prefix

/// Maximum allowed message payload length. 4080 payload + 4 header = 4084 bytes,
/// which fits comfortably in the 4096-byte read/write buffers. GET responses for
/// a max-size value ("DATA\r\n" 6 + 4080 payload + 4 header = 4090) also fit.
pub const max_message_size: u32 = 4080;

/// Smallest buffer that can hold one max-size message with its header.
pub const min_buffer_len: usize = max_message_size + header_len;

pub const Error = error{ Closed, MessageTooLarge, BufferTooSmall } ||
    Io.Operation.NetRead.Error || Io.OperateTimeoutError;

// This is what we'll read into and where we'll look for a complete message
buf: []u8,

// This is where in buf that we're read up to, any subsequent reads need
// to start from here
pos: usize = 0,

// This is where our next message starts at
start: usize = 0,

pub fn init(buf: []u8) Reader {
    std.debug.assert(buf.len >= min_buffer_len);
    return .{ .buf = buf };
}

/// Returns the next length-prefixed message. Already-buffered complete
/// messages are returned without a syscall, so pipelined messages are never
/// stalled. Each socket read waits at most `timeout`.
///
/// The returned slice aliases `buf` and is valid only until the next call.
pub fn readMessage(self: *Reader, io: Io, stream: Io.net.Stream, timeout: Io.Timeout) Error![]u8 {
    while (true) {
        if (try self.bufferedMessage()) |msg| {
            return msg;
        }
        var data: [1][]u8 = .{self.buf[self.pos..]};
        const result = try io.operateTimeout(.{ .net_read = .{
            .socket_handle = stream.socket.handle,
            .data = &data,
        } }, timeout);
        const n = (try result.net_read).data_len;
        if (n == 0) {
            return error.Closed;
        }
        self.pos += n;
    }
}

fn bufferedMessage(self: *Reader) !?[]u8 {
    const buf = self.buf;
    const pos = self.pos;
    const start = self.start;

    std.debug.assert(pos >= start);
    const unprocessed = buf[start..pos];
    if (unprocessed.len < header_len) {
        try self.ensureSpace(header_len);
        return null;
    }

    const message_len = std.mem.readInt(u32, unprocessed[0..header_len], .little);
    if (message_len > max_message_size) return error.MessageTooLarge;

    // the length of our message + the length of our prefix
    const total_len = message_len + header_len;

    if (unprocessed.len < total_len) {
        try self.ensureSpace(total_len);
        return null;
    }

    self.start += total_len;
    return unprocessed[header_len..total_len];
}

fn ensureSpace(self: *Reader, space: usize) error{BufferTooSmall}!void {
    const buf = self.buf;
    if (buf.len < space) {
        return error.BufferTooSmall;
    }

    const start = self.start;
    const spare = buf.len - start;
    if (spare >= space) {
        return;
    }

    const unprocessed = buf[start..self.pos];
    std.mem.copyForwards(u8, buf[0..unprocessed.len], unprocessed);
    self.start = 0;
    self.pos = unprocessed.len;
}

const testing = std.testing;

fn frame(comptime payload: []const u8) [header_len + payload.len]u8 {
    var out: [header_len + payload.len]u8 = undefined;
    std.mem.writeInt(u32, out[0..header_len], payload.len, .little);
    @memcpy(out[header_len..], payload);
    return out;
}

/// Appends `bytes` as if a socket read returned them.
fn feed(r: *Reader, bytes: []const u8) void {
    @memcpy(r.buf[r.pos..][0..bytes.len], bytes);
    r.pos += bytes.len;
}

test "bufferedMessage returns one complete frame" {
    var buf: [min_buffer_len]u8 = undefined;
    var r = Reader.init(&buf);
    feed(&r, &frame("PING\r\n"));
    try testing.expectEqualStrings("PING\r\n", (try r.bufferedMessage()).?);
    try testing.expectEqual(null, try r.bufferedMessage());
}

test "bufferedMessage returns pipelined frames in order" {
    var buf: [min_buffer_len]u8 = undefined;
    var r = Reader.init(&buf);
    feed(&r, &(frame("one") ++ frame("two") ++ frame("")));
    try testing.expectEqualStrings("one", (try r.bufferedMessage()).?);
    try testing.expectEqualStrings("two", (try r.bufferedMessage()).?);
    try testing.expectEqualStrings("", (try r.bufferedMessage()).?);
    try testing.expectEqual(null, try r.bufferedMessage());
}

test "bufferedMessage waits for partial header and partial body" {
    var buf: [min_buffer_len]u8 = undefined;
    var r = Reader.init(&buf);
    const f = frame("hello");
    feed(&r, f[0..2]);
    try testing.expectEqual(null, try r.bufferedMessage());
    feed(&r, f[2..6]);
    try testing.expectEqual(null, try r.bufferedMessage());
    feed(&r, f[6..]);
    try testing.expectEqualStrings("hello", (try r.bufferedMessage()).?);
}

test "bufferedMessage rejects a frame above max_message_size" {
    var buf: [min_buffer_len]u8 = undefined;
    var r = Reader.init(&buf);
    var header: [header_len]u8 = undefined;
    std.mem.writeInt(u32, &header, max_message_size + 1, .little);
    feed(&r, &header);
    try testing.expectError(error.MessageTooLarge, r.bufferedMessage());
}

test "bufferedMessage moves a frame that crosses the buffer end" {
    var buf: [min_buffer_len]u8 = undefined;
    var r = Reader.init(&buf);
    // Consume a large frame so the next one starts near the end of buf.
    var big: [header_len + max_message_size - 100]u8 = undefined;
    std.mem.writeInt(u32, big[0..header_len], max_message_size - 100, .little);
    @memset(big[header_len..], 'x');
    feed(&r, &big);
    _ = (try r.bufferedMessage()).?;

    const xs: [200]u8 = @splat('x');
    const f = frame(&xs);
    feed(&r, f[0..50]);
    try testing.expectEqual(null, try r.bufferedMessage());
    try testing.expectEqual(@as(usize, 0), r.start); // compacted to the front
    feed(&r, f[50..]);
    try testing.expectEqualStrings(&xs, (try r.bufferedMessage()).?);
}

const Pair = struct {
    server: Io.net.Stream,
    client: Io.net.Stream,

    /// Connected TCP pair over loopback. (Linux socketpair has no AF_INET.)
    fn init() !Pair {
        const io = testing.io;
        const any_port = try Io.net.IpAddress.parse("127.0.0.1", 0);
        var listener = try any_port.listen(io, .{});
        defer listener.deinit(io);
        const client = try listener.socket.address.connect(io, .{ .mode = .stream });
        errdefer client.close(io);
        return .{ .server = try listener.accept(io), .client = client };
    }

    fn deinit(p: Pair) void {
        p.server.close(testing.io);
        p.client.close(testing.io);
    }

    fn send(p: Pair, bytes: []const u8) !void {
        var wbuf: [64]u8 = undefined;
        var w = p.client.writer(testing.io, &wbuf);
        try w.interface.writeAll(bytes);
        try w.interface.flush();
    }
};

const test_timeout: Io.Timeout = .{ .duration = .{ .raw = .fromSeconds(5), .clock = .awake } };

test "readMessage reads a frame from a socket" {
    const p = try Pair.init();
    defer p.deinit();
    var buf: [min_buffer_len]u8 = undefined;
    var r = Reader.init(&buf);
    try p.send(&(frame("GET\r\nkey") ++ frame("PING\r\n")));
    try testing.expectEqualStrings("GET\r\nkey", try r.readMessage(testing.io, p.server, test_timeout));
    try testing.expectEqualStrings("PING\r\n", try r.readMessage(testing.io, p.server, test_timeout));
}

test "readMessage returns Closed when the peer shuts down" {
    const p = try Pair.init();
    defer p.deinit();
    var buf: [min_buffer_len]u8 = undefined;
    var r = Reader.init(&buf);
    try p.client.shutdown(testing.io, .send);
    try testing.expectError(error.Closed, r.readMessage(testing.io, p.server, test_timeout));
}

test "readMessage returns Timeout when no data arrives" {
    const p = try Pair.init();
    defer p.deinit();
    var buf: [min_buffer_len]u8 = undefined;
    var r = Reader.init(&buf);
    const short: Io.Timeout = .{ .duration = .{ .raw = .fromMilliseconds(50), .clock = .awake } };
    try testing.expectError(error.Timeout, r.readMessage(testing.io, p.server, short));
}
