const std = @import("std");
const posix = std.posix;
const Allocator = std.mem.Allocator;
const Reader = @import("Reader.zig");
const Epoll = @import("Epoll.zig");
const ClientSession = @import("ClientSession.zig");

const log = std.log.scoped(.client);

pub const ClientList = std.DoublyLinkedList;
pub const ClientNode = struct {
    node: std.DoublyLinkedList.Node = .{},
    data: *Client,
};

pub const Client = struct {
    // This probably shouldn't be a pointer. Epoll is currently lightweight
    // and is safe to copy. But, in Part 8, when we build an abstraction
    // for Epoll and Kqueue, this will be necessary.
    loop: *Epoll,

    session: ClientSession,

    socket: posix.socket_t,
    address: std.net.Address,

    // Whether the client has closed its write side of the connection
    // and we should expect no more data.
    read_closed: bool,

    // Set by business logic (e.g. PoW attempt cap exceeded) to force the
    // connection closed once the current write finishes flushing.
    should_close: bool,

    // Used to read length-prefixed messages
    reader: Reader,

    // Bytes we still need to send. This is a slice of `write_buf`. When
    // empty, then we're in "read-mode" and are waiting for a message from the
    // client.
    to_write: []u8,

    // Buffer for storing our length-prefixed messaged
    write_buf: []u8,

    // absolute time, in millisecond, when this client should timeout if
    // a message isn't received
    read_timeout: i64,

    // Node containing this client in the server's read_timeout_list
    read_timeout_node: ?*ClientNode = null,

    pub fn init(allocator: Allocator, socket: posix.socket_t, address: std.net.Address, loop: *Epoll, session: ClientSession) !Client {
        const reader = try Reader.init(allocator, 4096);
        errdefer reader.deinit(allocator);

        const write_buf = try allocator.alloc(u8, 4096);
        errdefer allocator.free(write_buf);

        return .{
            .loop = loop,
            .session = session,
            .read_closed = false,
            .should_close = false,
            .reader = reader,
            .socket = socket,
            .address = address,
            .to_write = &.{},
            .write_buf = write_buf,
            .read_timeout = 0, // let the server set this
        };
    }

    pub fn deinit(self: *const Client, allocator: Allocator) void {
        self.reader.deinit(allocator);
        allocator.free(self.write_buf);
    }

    pub fn read(self: *Client) !void {
        // Just attempt to read a message, don't process it
        _ = try self.readMessage() orelse return;
    }

    pub fn readMessage(self: *Client) !?[]const u8 {
        return self.reader.readMessage(self.socket) catch |err| switch (err) {
            error.WouldBlock => return null,
            error.Closed => {
                self.read_closed = true;
                return null;
            },
            else => return err,
        };
    }

    pub fn writeMessage(self: *Client, msg: []const u8) !void {
        if (self.to_write.len > 0) {
            // Depending on how you structure your code, this might not be possible
            // For example, in an HTTP server, the application might not control
            // the actual "writeMessage" call, and thus it would not be possible
            // to make more than one writeMessage call per request.
            // For this demo, we'll just return an error.
            return error.PendingMessage;
        }

        if (msg.len + 4 > self.write_buf.len) {
            // Could allocate a dynamic buffer. Could use a large buffer pool.
            return error.MessageTooLarge;
        }

        // copy our length prefix + message to our buffer
        std.mem.writeInt(u32, self.write_buf[0..4], @intCast(msg.len), .little);
        const end = msg.len + 4;
        @memcpy(self.write_buf[4..end], msg);

        // `loop.writeMode` issues an `epoll_ctl` syscall which acts as a full memory
        // barrier, ensuring the epoll thread observes the updated `to_write` slice
        // before any EPOLLOUT event fires. The lock-free handoff is safe on x86-64 and
        // on any platform where syscalls imply sequential consistency.
        self.to_write = self.write_buf[0..end];

        // Switch to write mode so the server's event loop will call write() when ready
        return self.loop.writeMode(self);
    }

    pub fn write(self: *Client) !void {
        var buf = self.to_write;
        while (buf.len > 0) {
            const n = posix.write(self.socket, buf) catch |err| switch (err) {
                error.WouldBlock => {
                    // Save the remaining daata and switch to write mode
                    self.to_write = buf;
                    return self.loop.writeMode(self);
                },
                else => return err,
            };

            if (n == 0) {
                return error.Closed;
            }

            buf = buf[n..];
        } else {
            self.to_write = &.{};
            if (self.read_closed or self.should_close) return error.Closed;
            return self.loop.readMode(self);
        }
    }
};
