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
const CommandProcessor = @import("CommandProcessor.zig");
const ClientSession = @import("ClientSession.zig");
const Config = @import("Config.zig");

const log = std.log.scoped(.server);

// creates our polls and clients slices and is passed to Client.init
// for it to create our read buffer.
allocator: Allocator,

config: *const Config,

loop: Epoll,

// The number of clients we currently have connected
connected: usize,

read_timeout_list: ClientList,

// for creating client
client_pool: std.heap.MemoryPool(Client),
// for creating nodes for our read_timeout list
client_node_pool: std.heap.MemoryPool(ClientNode),

// Command processor for handling business logic
command_processor: *CommandProcessor,

pub fn init(allocator: Allocator, config: *const Config, command_processor: *CommandProcessor) !Server {
    const loop = try Epoll.init();
    errdefer loop.deinit();

    return .{
        .config = config,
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

    std.debug.print("Server accepting connections on address: {f}\n", .{address});

    try self.loop.addListener(listener);

    while (true) {
        const next_timeout = try self.enforceTimeout();
        var iterator = self.loop.wait(next_timeout);
        while (iterator.next()) |event| {
            switch (event) {
                .accept => self.accept(listener) catch |err| log.err("failed to accept connection: {}", .{err}),
                .read => |client| {
                    // If the client has already sent FIN (read_closed), ignore further read events
                    if (client.read_closed) {
                        log.debug("Ignoring read event for client that has sent FIN", .{});
                        continue;
                    }

                    // Reset timeout on a read
                    client.read_timeout = std.time.milliTimestamp() + self.config.read_timeout_ms;
                    read_timeout_list.remove(&client.read_timeout_node.?.node);
                    read_timeout_list.append(&client.read_timeout_node.?.node);

                    self.handleClientRead(client) catch |err| {
                        log.err("Error handling client read: {}. Closing connection...", .{err});
                        self.closeClient(client) catch |close_err| {
                            log.err("Failed to close client after read error: {}", .{close_err});
                        };
                        continue;
                    };

                    // If the client closed its read side during this read, either close
                    // immediately (nothing pending) or flush the in-flight response first.
                    if (client.read_closed) {
                        if (client.to_write.len == 0) {
                            self.closeClient(client) catch |err| {
                                log.err("Failed to close client after FIN: {}", .{err});
                            };
                        } else {
                            log.debug("Client sent FIN, switching to write-only mode", .{});
                            self.loop.writeMode(client) catch |err| {
                                log.err("Error switching client to write mode: {}. Closing connection...", .{err});
                                self.closeClient(client) catch |close_err| {
                                    log.err("Failed to close client after write mode error: {}", .{close_err});
                                };
                            };
                        }
                    }
                },
                .write => |client| {
                    client.write() catch |err| {
                        log.err("Error handling client write: {}. Closing connection...", .{err});
                        self.closeClient(client) catch |close_err| {
                            log.err("Failed to close client after write error: {}", .{close_err});
                        };
                    };
                },
            }
        }
    }
}

fn enforceTimeout(self: *Server) !i32 {
    const now = std.time.milliTimestamp();
    var node = self.read_timeout_list.first;
    while (node) |n| {
        const timeout_node: *ClientNode = @fieldParentPtr("node", n);
        const client = timeout_node.data;
        const diff = client.read_timeout - now;
        if (diff > 0) {
            // this client's timeout is the first one that's in the
            // future, so we now know the maximum time we can block on
            // poll before having to call enforceTimeout again
            return @intCast(diff);
        }

        // Save the next node BEFORE closing the client
        // because closeClient will destroy the current node
        const next_node = n.next;
        log.debug("Read timeout exceeded, closing down client", .{});
        try self.closeClient(client);
        node = next_node;
    } else {
        // We have no client that times out in the future (if we did
        // we would have hit the return above).
        return -1;
    }
}

fn accept(self: *Server, listener: posix.socket_t) !void {
    const space = @as(usize, self.config.max_concurrent_clients) - self.connected;
    for (0..space) |_| {
        var address: net.Address = undefined;
        var address_len: posix.socklen_t = @sizeOf(net.Address);
        const socket = posix.accept(listener, &address.any, &address_len, posix.SOCK.NONBLOCK) catch |err| switch (err) {
            error.WouldBlock => return,
            else => return err,
        };

        const client = try self.client_pool.create();
        errdefer self.client_pool.destroy(client);
        client.* = Client.init(self.allocator, socket, address, &self.loop, ClientSession.init()) catch |err| {
            posix.close(socket);
            log.err("failed to initialize client: {}", .{err});
            return;
        };
        errdefer client.deinit(self.allocator);

        client.read_timeout = std.time.milliTimestamp() + self.config.read_timeout_ms;
        client.read_timeout_node = try self.client_node_pool.create();
        errdefer self.client_node_pool.destroy(client.read_timeout_node.?);

        client.read_timeout_node.?.* = .{ .data = client };
        self.read_timeout_list.append(&client.read_timeout_node.?.node);
        log.debug("Client connection accepted", .{});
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
    try self.command_processor.enqueueMessage(client, msg_text);
}

fn removeFromEpoll(self: *Server, client: *Client) !void {
    try self.loop.removeClient(client);
}

fn closeClient(self: *Server, client: *Client) !void {
    // Cancel pending/in-flight commands first to prevent use-after-free.
    self.command_processor.cancelClientCommands(client);
    self.connected -= 1;

    self.removeFromEpoll(client) catch |err| switch (err) {
        error.FileDescriptorNotRegistered => return,
        else => return err,
    };
    posix.close(client.socket);

    self.read_timeout_list.remove(&client.read_timeout_node.?.node);
    self.client_node_pool.destroy(client.read_timeout_node.?);

    client.deinit(self.allocator); // Free client's internal resources first
    self.client_pool.destroy(client); // Then free the client struct
}
