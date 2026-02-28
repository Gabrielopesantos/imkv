const Reader = @This();

const std = @import("std");
const posix = std.posix;
const Allocator = std.mem.Allocator;

const log = std.log.scoped(.reader);

const header_len: usize = 4; // 4-byte little-endian u32 length prefix

/// Maximum allowed message payload length. 4080 payload + 4 header = 4084 bytes,
/// which fits comfortably in the 4096-byte read/write buffers. GET responses for
/// a max-size value ("DATA\r\n" 6 + 4080 payload + 4 header = 4090) also fit.
pub const max_message_size: u32 = 4080;

// This is what we'll read into and where we'll look for a complete message
buf: []u8,

// This is where in buf that we're read up to, any subsequent reads need
// to start from here
pos: usize = 0,

// This is where our next message starts at
start: usize = 0,

pub fn init(allocator: Allocator, size: usize) !Reader {
    const buf = try allocator.alloc(u8, size);
    return .{
        .pos = 0,
        .start = 0,
        .buf = buf,
    };
}

pub fn deinit(self: *const Reader, allocator: Allocator) void {
    allocator.free(self.buf);
}

/// In non-blocking mode `posix.read` returns WouldBlock after at most one call,
/// so this loop issues at most one syscall per invocation. The loop exists to
/// extract multiple already-buffered complete messages without an extra syscall:
/// after a successful read, `bufferedMessage` is called again before yielding
/// control back to epoll.
pub fn readMessage(self: *Reader, socket: posix.socket_t) ![]u8 {
    var buf = self.buf;

    while (true) {
        if (try self.bufferedMessage()) |msg| {
            return msg;
        }
        const pos = self.pos;
        const n = try posix.read(socket, buf[pos..]);
        log.debug("Read {} bytes into the buffer, contents {any}", .{ n, buf[pos .. pos + n] });
        if (n == 0) {
            return error.Closed;
        }
        self.pos = pos + n;
    }
}

fn bufferedMessage(self: *Reader) !?[]u8 {
    const buf = self.buf;
    const pos = self.pos;
    const start = self.start;

    std.debug.assert(pos >= start);
    const unprocessed = buf[start..pos];
    if (unprocessed.len < header_len) {
        try self.ensureSpace(header_len - unprocessed.len);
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
        log.debug("buf.len {} | space {}", .{ buf.len, space });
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
