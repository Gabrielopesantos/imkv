const std = @import("std");
const posix = std.posix;
const linux = std.os.linux;
const Allocator = std.mem.Allocator;
const Reader = @import("Reader.zig");
const Epoll = @import("Epoll.zig");
const messagetypes = @import("message.zig");
const MessageType = messagetypes.MessageType;
const Message = messagetypes.Message;

const Command = enum([]u8) {
    PING,
    PUT,
    GET,
};

const ConfirmationCommand = enum {
    PONG,
    OK,
    NOK,
};

pub const ClientList = std.DoublyLinkedList(*Client);
pub const ClientNode = ClientList.Node;

pub const Client = struct {
    // This probably shouldn't be a pointer. Epoll is currently lightweight
    // and is safe to copy. But, in Part 8, when we build an abstraction
    // for Epoll and Kqueue, this will be necessary.
    loop: *Epoll,

    socket: posix.socket_t,
    address: std.net.Address,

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
    read_timeout_node: *ClientNode,

    pub fn init(allocator: Allocator, socket: posix.socket_t, address: std.net.Address, loop: *Epoll) !Client {
        const reader = try Reader.init(allocator, 4096);
        errdefer reader.deinit(allocator);

        const write_buf = try allocator.alloc(u8, 4096);
        errdefer allocator.free(write_buf);

        return .{
            .loop = loop,
            .reader = reader,
            .socket = socket,
            .address = address,
            .to_write = &.{},
            .write_buf = write_buf,
            .read_timeout = 0, // let the server set this
            .read_timeout_node = undefined, // hack/ugly, let the server set this when init returns
        };
    }

    pub fn deinit(self: *const Client, allocator: Allocator) void {
        self.reader.deinit(allocator);
        allocator.free(self.write_buf);
    }

    pub fn read(self: *Client) !void {
        const msgText = try self.readMessage() orelse return;

        var response_msg_buf: [256]u8 = undefined;
        const msg = Message.fromText(msgText) catch |err| {
            std.log.info("failed to parse message: {}", .{err});
            // If there was an issue in the parsing of the message, we reply right away
            try self.writeMessage(try Message.createError("Invalid message format").toText(&response_msg_buf));
            return;
        };

        // Otherwise we might want to queue for a response... Not the case atm
        switch (msg) {
            .ping => try self.writeMessage(try Message.createPong().toText(&response_msg_buf)),
            .put => |payload| {
                try self.writeMessage(try Message.createData(payload.value).toText(&response_msg_buf));
            },
            else => {},
        }
    }

    pub fn readMessage(self: *Client) !?[]const u8 {
        return self.reader.readMessage(self.socket) catch |err| switch (err) {
            error.WouldBlock => return null,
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

        // setup our to_write slice
        self.to_write = self.write_buf[0..end];

        // immediately write what we can
        return self.write();
    }

    // Returns `false` if we didn't manage to write the whole message
    // Returns `true` if the message is fully written
    pub fn write(self: *Client) !void {
        var buf = self.to_write;
        defer self.to_write = buf;
        while (buf.len > 0) {
            const n = posix.write(self.socket, buf) catch |err| switch (err) {
                error.WouldBlock => return self.loop.writeMode(self),
                else => return err,
            };

            if (n == 0) {
                return error.Closed;
            }
            buf = buf[n..];
        } else {
            return self.loop.readMode(self);
        }
    }
};

// Just here for convinence
pub const Event = union(enum) {
    accept: void,
    read: *Client,
    write: *Client,
};

// Same reason ...
pub const Iterator = struct {
    index: usize,
    ready_list: []linux.epoll_event,

    pub fn next(self: *Iterator) ?Event {
        const index = self.index;
        const ready_list = self.ready_list;
        if (index == ready_list.len) {
            return null;
        }

        self.index = index + 1;
        const ready = ready_list[index];
        switch (ready.data.ptr) {
            0 => return .{ .accept = {} },
            else => |nptr| {
                const client: *Client = @ptrFromInt(nptr);
                if (ready.events & linux.EPOLL.IN == linux.EPOLL.IN) {
                    return .{ .read = client };
                }
                return .{ .write = client };
            },
        }
    }
};
