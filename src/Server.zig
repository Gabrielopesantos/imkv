const Server = @This();

const std = @import("std");
const net = std.net;
const posix = std.posix;
const linux = std.os.linux;
const Allocator = std.mem.Allocator;
const Epoll = @import("Epoll.zig");
const client_types = @import("client.zig");
const Client = client_types.Client;
const ClientList = client_types.ClientList;
const ClientNode = client_types.ClientNode;
const message_types = @import("message.zig");
const Message = message_types.Message;
const CommandProcessor = @import("CommandProcessor.zig");

const log = std.log.scoped(.server);

// 1 minute
const READ_TIMEOUT_MS = 60_000;

// creates our polls and clients slices and is passed to Client.init
// for it to create our read buffer.
allocator: Allocator,

// maximum # of allowed clients
max: usize,

loop: Epoll,

// The number of clients we currently have connected
connected: usize,

read_timeout_list: ClientList,

// for creating client
client_pool: std.heap.MemoryPool(Client),
// for creating nodes for our read_timeout list
client_node_pool: std.heap.MemoryPool(ClientList.Node),

// Command processor for handling business logic
command_processor: *CommandProcessor,

pub fn init(allocator: Allocator, max: usize, command_processor: *CommandProcessor) !Server {
    const loop = try Epoll.init();
    errdefer loop.deinit();

    const clients = try allocator.alloc(*Client, max);
    errdefer allocator.free(clients);

    return .{
        .max = max,
        .loop = loop,
        .connected = 0,
        .allocator = allocator,
        .read_timeout_list = .{},
        .client_pool = std.heap.MemoryPool(Client).init(allocator),
        .client_node_pool = std.heap.MemoryPool(ClientNode).init(allocator),
        .command_processor = command_processor,
    };
}

pub fn deinit(self: *Server) void {
    self.loop.deinit();
    self.client_pool.deinit();
    self.client_node_pool.deinit();
}

pub fn run(self: *Server, address: std.net.Address) !void {
    const tpe: u32 = posix.SOCK.STREAM | posix.SOCK.NONBLOCK;
    const protocol = posix.IPPROTO.TCP;
    const listener = try posix.socket(address.any.family, tpe, protocol);
    defer posix.close(listener);

    try posix.setsockopt(listener, posix.SOL.SOCKET, posix.SO.REUSEADDR, &std.mem.toBytes(@as(c_int, 1)));
    try posix.bind(listener, &address.any, address.getOsSockLen());
    try posix.listen(listener, 128);
    var read_timeout_list = &self.read_timeout_list;

    std.debug.print("Server accepting connections on address: {}\n", .{address});

    try self.loop.addListener(listener);

    while (true) {
        const next_timeout = self.enforceTimeout();
        var iterator = self.loop.wait(next_timeout);
        while (iterator.next()) |event| {
            switch (event) {
                .accept => self.accept(listener) catch |err| log.err("failed to accept connection: {}", .{err}),
                .read => |client| {
                    client.read_timeout = std.time.milliTimestamp() + READ_TIMEOUT_MS;
                    read_timeout_list.remove(client.read_timeout_node);
                    read_timeout_list.append(client.read_timeout_node);
                    self.handleClientRead(client) catch self.closeClient(client);
                },
                .write => |client| {
                    client.write() catch self.closeClient(client);
                },
            }
        }
    }
}

fn enforceTimeout(self: *Server) i32 {
    const now = std.time.milliTimestamp();
    var node = self.read_timeout_list.first;
    while (node) |n| {
        const client = n.data;
        const diff = client.read_timeout - now;
        if (diff > 0) {
            // this client's timeout is the first one that's in the
            // future, so we now know the maximum time we can block on
            // poll before having to call enforceTimeout again
            return @intCast(diff);
        }

        // This client's timeout is in the past. Close the socket
        // Ideally, we'd call server.removeClient() and just remove the
        // client directly. But within this method, we don't know the
        // client_polls index. When we move to epoll / kqueue, this problem
        // will go away, since we won't need to maintain polls and client_polls
        // in sync by index.
        posix.shutdown(client.socket, .recv) catch {};
        node = n.next;
    } else {
        // We have no client that times out in the future (if we did
        // we would have hit the return above).
        return -1;
    }
}

fn accept(self: *Server, listener: posix.socket_t) !void {
    const space = self.max - self.connected;
    for (0..space) |_| {
        var address: net.Address = undefined;
        var address_len: posix.socklen_t = @sizeOf(net.Address);
        const socket = posix.accept(listener, &address.any, &address_len, posix.SOCK.NONBLOCK) catch |err| switch (err) {
            error.WouldBlock => return,
            else => return err,
        };

        const client = try self.client_pool.create();
        errdefer self.client_pool.destroy(client);
        client.* = Client.init(self.allocator, socket, address, &self.loop) catch |err| {
            posix.close(socket);
            log.err("failed to initialize client: {}", .{err});
            return;
        };
        errdefer client.deinit(self.allocator);

        client.read_timeout = std.time.milliTimestamp() + READ_TIMEOUT_MS;
        client.read_timeout_node = try self.client_node_pool.create();
        errdefer self.client_node_pool.destroy(client.read_timeout_node);

        client.read_timeout_node.* = .{
            .next = null,
            .prev = null,
            .data = client,
        };
        self.read_timeout_list.append(client.read_timeout_node);
        try self.loop.newClient(client);
        self.connected += 1;
    } else {
        // we've run out of space, stop monitoring the listening socket
        try self.loop.removeListener(listener);
    }
}

fn handleClientRead(self: *Server, client: *Client) !void {
    const msg_text = try client.readMessage() orelse return;

    // Queue the raw message text for processing by worker thread
    try self.command_processor.queueCommand(client, msg_text);
}

fn closeClient(self: *Server, client: *Client) void {
    self.read_timeout_list.remove(client.read_timeout_node);

    posix.close(client.socket);
    self.client_node_pool.destroy(client.read_timeout_node);
    client.deinit(self.allocator);
    self.client_pool.destroy(client);
}
