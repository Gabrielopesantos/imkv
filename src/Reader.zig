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
