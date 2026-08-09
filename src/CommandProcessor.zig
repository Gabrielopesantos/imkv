const CommandProcessor = @This();

const std = @import("std");
const hash = std.crypto.hash;
const Allocator = std.mem.Allocator;
const Thread = std.Thread;
const client_types = @import("client.zig");
const Client = client_types.Client;
const message_types = @import("message.zig");
const Request = message_types.Request;
const Response = message_types.Response;
const Store = @import("Store.zig");
const Config = @import("Config.zig");

const log = std.log.scoped(.command_processor);

const digest_len = hash.sha2.Sha256.digest_length;

// Command event for thread-safe processing
pub const CommandEvent = struct {
    client: *Client,
    message_text: []const u8,
};

allocator: Allocator,
command_queue: std.ArrayList(CommandEvent),
command_queue_head: usize,
queue_mutex: Thread.Mutex,
work_available: Thread.Condition,
processing_done: Thread.Condition,
currently_processing: ?*Client,
should_stop: std.atomic.Value(bool),
worker_thread: ?Thread,
store: *Store,
config: *const Config,

pub fn init(allocator: Allocator, store: *Store, config: *const Config) CommandProcessor {
    return .{
        .allocator = allocator,
        .command_queue = .{},
        .command_queue_head = 0,
        .queue_mutex = .{},
        .work_available = .{},
        .processing_done = .{},
        .currently_processing = null,
        .should_stop = std.atomic.Value(bool).init(false),
        .worker_thread = null,
        .store = store,
        .config = config,
    };
}

pub fn deinit(self: *CommandProcessor) void {
    self.stop();
    self.command_queue.deinit(self.allocator);
}

pub fn start(self: *CommandProcessor) !void {
    self.worker_thread = try Thread.spawn(.{}, workerThreadFn, .{self});
}

pub fn stop(self: *CommandProcessor) void {
    self.should_stop.store(true, .monotonic);
    // Signal under mutex to avoid a race where the worker checks the queue,
    // finds it empty, and then we signal before it calls wait.
    self.queue_mutex.lock();
    self.work_available.signal();
    self.queue_mutex.unlock();
    if (self.worker_thread) |thread| {
        thread.join();
        self.worker_thread = null;
    }
}

pub fn enqueueMessage(self: *CommandProcessor, client: *Client, message_text: []const u8) !void {
    const owned = try self.allocator.dupe(u8, message_text);
    errdefer self.allocator.free(owned);

    self.queue_mutex.lock();
    defer self.queue_mutex.unlock();

    log.debug("Enqueueing message: '{s}'", .{owned});
    try self.command_queue.append(self.allocator, .{ .client = client, .message_text = owned });
    self.work_available.signal();
}

/// Cancel all pending and in-flight commands for `client`.
/// Blocks until any currently executing command for `client` completes.
/// Must be called before freeing the client to prevent use-after-free.
pub fn cancelClientCommands(self: *CommandProcessor, client: *Client) void {
    self.queue_mutex.lock();
    defer self.queue_mutex.unlock();

    // Drain pending queue entries for this client.
    var write_idx = self.command_queue_head;
    var read_idx = self.command_queue_head;
    while (read_idx < self.command_queue.items.len) : (read_idx += 1) {
        const ev = self.command_queue.items[read_idx];
        if (ev.client == client) {
            self.allocator.free(ev.message_text);
        } else {
            self.command_queue.items[write_idx] = ev;
            write_idx += 1;
        }
    }
    self.command_queue.shrinkRetainingCapacity(write_idx);

    // Wait for any in-flight processCommand for this client to finish.
    while (self.currently_processing == client) {
        self.processing_done.wait(&self.queue_mutex);
    }
}

fn workerThreadFn(self: *CommandProcessor) void {
    log.debug("Command processor thread started", .{});

    self.queue_mutex.lock();
    defer self.queue_mutex.unlock();

    while (!self.should_stop.load(.monotonic)) {
        if (self.command_queue_head >= self.command_queue.items.len) {
            self.work_available.wait(&self.queue_mutex);
            continue;
        }

        const event = self.command_queue.items[self.command_queue_head];
        self.command_queue_head += 1;

        // CommandEvent must remain trivially copyable (no destructor, no arena
        // ownership) for this in-place compaction to be correct.
        if (self.command_queue_head * 2 >= self.command_queue.items.len) {
            const remaining = self.command_queue.items[self.command_queue_head..];
            std.mem.copyForwards(CommandEvent, self.command_queue.items[0..remaining.len], remaining);
            self.command_queue.shrinkRetainingCapacity(remaining.len);
            self.command_queue_head = 0;
        }

        self.currently_processing = event.client;
        self.queue_mutex.unlock();

        self.processCommand(event.client, event.message_text) catch |err| {
            log.err("Failed to process command: {}", .{err});
        };
        self.allocator.free(event.message_text);

        self.queue_mutex.lock();
        self.currently_processing = null;
        self.processing_done.broadcast();
    }

    log.debug("Command processor thread stopped", .{});
}

// processCommand parses and executes a command from a client and sends a response
fn processCommand(self: *CommandProcessor, client: *Client, message_text: []const u8) !void {
    const request = Request.fromText(message_text) catch |err| {
        log.err("Failed to parse message: {}", .{err});
        const err_response = try Response.createError("Invalid message format").toText(self.allocator);
        defer self.allocator.free(err_response);
        client.writeMessage(err_response) catch |werr| switch (werr) {
            error.PendingMessage => return error.PendingMessage,
            error.MessageTooLarge => {},
            else => return werr,
        };
        return;
    };

    const response = try self.executeCommand(client, request);
    defer self.allocator.free(response);
    client.writeMessage(response) catch |err| switch (err) {
        error.PendingMessage => return err,
        error.MessageTooLarge => {
            const fallback = Response.createError("internal error").toText(self.allocator) catch return;
            defer self.allocator.free(fallback);
            client.writeMessage(fallback) catch {};
        },
        else => return err,
    };
}

fn executeCommand(self: *CommandProcessor, client: *Client, request: Request) ![]u8 {
    switch (client.session.state) {
        .Connected => switch (request) {
            .connect => {
                client.session.generateNonce();
                client.session.state = .WaitingForPoW;
                return Response.createChallenge(self.config.pow_difficulty, &client.session.nonce).toText(self.allocator);
            },
            else => return Response.createError("expected CONNECT").toText(self.allocator),
        },
        .WaitingForPoW => switch (request) {
            .pow => |counter_str| {
                if (verifyPoW(&client.session.nonce, counter_str, self.config.pow_difficulty)) {
                    client.session.state = .Ready;
                    return Response.createOk(null).toText(self.allocator);
                } else {
                    client.session.pow_attempts += 1;
                    if (client.session.pow_attempts >= self.config.pow_max_attempts) {
                        client.should_close = true;
                    }
                    return Response.createError("invalid proof of work").toText(self.allocator);
                }
            },
            else => return Response.createError("expected POW").toText(self.allocator),
        },
        .Ready => switch (request) {
            .ping => return Response.createPong().toText(self.allocator),
            .put => |kv| {
                if (kv.value.len > 4086) {
                    return Response.createError("value too large").toText(self.allocator);
                }
                try self.store.put(kv.key, kv.value);
                return Response.createOk(null).toText(self.allocator);
            },
            .get => |key| {
                if (try self.store.get(self.allocator, key)) |value| {
                    defer self.allocator.free(value);
                    // "DATA\r\n" (6) + value + 4-byte header must fit in write_buf (4096)
                    return Response.createData(value).toText(self.allocator);
                } else {
                    return Response.createError("not found").toText(self.allocator);
                }
            },
            .delete => |key| {
                self.store.delete(key);
                return Response.createOk(null).toText(self.allocator);
            },
            else => return Response.createError("unknown command").toText(self.allocator),
        },
    }
}

fn verifyPoW(nonce: *const [32]u8, counter_str: []const u8, difficulty: u8) bool {
    var hasher = hash.sha2.Sha256.init(.{});
    hasher.update(nonce);
    hasher.update(":");
    hasher.update(counter_str);
    var digest: [digest_len]u8 = undefined;
    hasher.final(&digest);
    return checkLeadingZeroBits(digest, difficulty);
}

fn checkLeadingZeroBits(digest: [32]u8, bits: u8) bool {
    var counted: u32 = 0;
    for (digest) |byte| {
        counted += @clz(byte);
        if (byte != 0) break;
    }
    return counted >= bits;
}

test "checkLeadingZeroBits all-zero passes 32" {
    const digest = [_]u8{0} ** 32;
    try std.testing.expect(checkLeadingZeroBits(digest, 32));
}

test "checkLeadingZeroBits 0xFF fails 1" {
    var digest = [_]u8{0} ** 32;
    digest[0] = 0xFF;
    try std.testing.expect(!checkLeadingZeroBits(digest, 1));
}

test "checkLeadingZeroBits 0x0F has 4 leading zero bits" {
    var digest = [_]u8{0} ** 32;
    digest[0] = 0x0F;
    try std.testing.expect(checkLeadingZeroBits(digest, 4));
    try std.testing.expect(!checkLeadingZeroBits(digest, 5));
}

test "checkLeadingZeroBits 0x00 0x0F has 12 leading zero bits" {
    var digest = [_]u8{0} ** 32;
    digest[0] = 0x00;
    digest[1] = 0x0F;
    try std.testing.expect(checkLeadingZeroBits(digest, 12));
    try std.testing.expect(!checkLeadingZeroBits(digest, 13));
}

test "verifyPoW difficulty 0 always passes" {
    const nonce = [_]u8{'a'} ** 32;
    try std.testing.expect(verifyPoW(&nonce, "0", 0));
    try std.testing.expect(verifyPoW(&nonce, "999", 0));
}
