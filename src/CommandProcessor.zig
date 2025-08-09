const CommandProcessor = @This();

const std = @import("std");
const Allocator = std.mem.Allocator;
const Thread = std.Thread;
const client_types = @import("client.zig");
const Client = client_types.Client;
const message_types = @import("message.zig");
const Message = message_types.Message;

const log = std.log.scoped(.command_processor);

// Command event for thread-safe processing
pub const CommandEvent = struct {
    client: *Client,
    message_text: []const u8,
};

allocator: Allocator,
command_queue: std.fifo.LinearFifo(CommandEvent, .Dynamic),
queue_mutex: Thread.Mutex,
should_stop: std.atomic.Value(bool),
worker_thread: ?Thread,

pub fn init(allocator: Allocator) CommandProcessor {
    return .{
        .allocator = allocator,
        .command_queue = std.fifo.LinearFifo(CommandEvent, .Dynamic).init(allocator),
        .queue_mutex = Thread.Mutex{},
        .should_stop = std.atomic.Value(bool).init(false),
        .worker_thread = null,
    };
}

pub fn deinit(self: *CommandProcessor) void {
    self.stop();
    self.command_queue.deinit();
}

pub fn start(self: *CommandProcessor) !void {
    self.worker_thread = try Thread.spawn(.{}, workerThreadFn, .{self});
}

pub fn stop(self: *CommandProcessor) void {
    self.should_stop.store(true, .monotonic);
    if (self.worker_thread) |thread| {
        thread.join();
        self.worker_thread = null;
    }
}

pub fn queueCommand(self: *CommandProcessor, client: *Client, message_text: []const u8) !void {
    self.queue_mutex.lock();
    defer self.queue_mutex.unlock();

    try self.command_queue.writeItem(.{ .client = client, .message_text = message_text });
}

fn workerThreadFn(self: *CommandProcessor) void {
    log.info("Command processor thread started", .{});

    while (!self.should_stop.load(.monotonic)) {
        // Process available commands
        while (true) {
            self.queue_mutex.lock();
            const cmd_event = self.command_queue.readItem();
            self.queue_mutex.unlock();

            const event = cmd_event orelse break;

            self.processCommand(event.client, event.message_text) catch |err| {
                log.err("Failed to process command: {}", .{err});
            };
        }

        // Sleep briefly to avoid busy waiting
        std.time.sleep(1 * std.time.ns_per_ms);
    }

    log.info("Command processor thread stopped", .{});
}

fn processCommand(_: *CommandProcessor, client: *Client, message_text: []const u8) !void {
    var response_msg_buf: [256]u8 = undefined;

    // Parse the message text first
    const message = Message.fromText(message_text) catch |err| {
        log.info("Failed to parse message: {}", .{err});
        // Send error response for parse failures
        const response = try Message.createError("Invalid message format").toText(&response_msg_buf);
        try client.writeMessage(response);
        return;
    };

    // Process the parsed command
    switch (message) {
        .ping => {
            const response = try Message.createPong().toText(&response_msg_buf);
            try client.writeMessage(response);
        },
        .put => |payload| {
            const response = try Message.createData(payload.value).toText(&response_msg_buf);
            try client.writeMessage(response);
        },
        .get => |key| {
            // For now, just echo the key back
            const response = try Message.createData(key).toText(&response_msg_buf);
            try client.writeMessage(response);
        },
        .delete => |key| {
            // For now, just acknowledge
            const response = try Message.createOk(key).toText(&response_msg_buf);
            try client.writeMessage(response);
        },
        else => {
            const response = try Message.createError("Command not implemented").toText(&response_msg_buf);
            try client.writeMessage(response);
        },
    }
}
