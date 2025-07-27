const Reader = @This();

const std = @import("std");
const posix = std.posix;
const Allocator = std.mem.Allocator;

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

pub fn readMessage(self: *Reader, socket: posix.socket_t) ![]u8 {
    var buf = self.buf;

    while (true) {
        if (try self.bufferedMessage()) |msg| {
            return msg;
        }
        const pos = self.pos;
        const n = try posix.read(socket, buf[pos..]);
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
    if (unprocessed.len < 4) {
        self.ensureSpace(4 - unprocessed.len) catch unreachable;
        return null;
    }

    const message_len = std.mem.readInt(u32, unprocessed[0..4], .little);

    // the length of our message + the length of our prefix
    const total_len = message_len + 4;

    if (unprocessed.len < total_len) {
        try self.ensureSpace(total_len);
        return null;
    }

    self.start += total_len;
    return unprocessed[4..total_len];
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
