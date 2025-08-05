const std = @import("std");

// All possible message types that can be sent/received
pub const MessageType = enum {
    // Client commands
    ping,
    put,
    get,
    delete,
    // Server responses
    pong,
    ok,
    error_msg,
    data,

    pub fn fromString(s: []const u8) ?MessageType {
        const commands = .{
            .{ "PING", .ping },
            .{ "PUT", .put },
            .{ "GET", .get },
            .{ "DELETE", .delete },
            .{ "PONG", .pong },
            .{ "OK", .ok },
            .{ "ERROR", .error_msg },
            .{ "DATA", .data },
        };

        inline for (commands) |cmd| {
            if (std.mem.eql(u8, s, cmd[0])) {
                return cmd[1];
            }
        }
        return null;
    }

    pub fn toString(self: MessageType) []const u8 {
        return switch (self) {
            .ping => "PING",
            .put => "PUT",
            .get => "GET",
            .delete => "DELETE",
            .pong => "PONG",
            .ok => "OK",
            .error_msg => "ERROR",
            .data => "DATA",
        };
    }

    pub fn isClientCommand(self: MessageType) bool {
        return switch (self) {
            .ping, .put, .get, .delete => true,
            else => false,
        };
    }

    pub fn isServerResponse(self: MessageType) bool {
        return !self.isClientCommand();
    }
};

// Unified message structure - just a tagged union
pub const Message = union(MessageType) {
    // Client commands
    ping: void,
    put: struct { key: []const u8, value: []const u8 },
    get: []const u8, // key
    delete: []const u8, // key
    // Server responses
    pong: void,
    ok: []const u8, // any info related to the ok...
    error_msg: []const u8,
    data: []const u8,

    // Parse a message from text
    pub fn fromText(msg: []const u8) !Message {
        const trimmed = std.mem.trim(u8, msg, " \t\r\n");
        if (trimmed.len == 0) return error.EmptyMessage;

        // Find the delimiter to separate command from payload
        var cmd_end: usize = 0;
        while (cmd_end < trimmed.len and trimmed[cmd_end] != '\r' and trimmed[cmd_end] != '\n' and trimmed[cmd_end] != ' ') {
            cmd_end += 1;
        }

        const cmd_str = trimmed[0..cmd_end];
        const msg_type = MessageType.fromString(cmd_str) orelse return error.InvalidCommand;

        // Skip delimiter and get payload
        var payload_start = cmd_end;
        while (payload_start < trimmed.len and (trimmed[payload_start] == '\r' or trimmed[payload_start] == '\n' or trimmed[payload_start] == ' ')) {
            payload_start += 1;
        }

        const empty: []const u8 = "";
        const payload_str = if (payload_start < trimmed.len)
            std.mem.trim(u8, trimmed[payload_start..], " \t\r\n")
        else
            empty;

        return switch (msg_type) {
            .ping => .{ .ping = {} },
            .pong => .{ .pong = {} },
            .ok => .{ .ok = payload_str },
            .get => .{ .get = payload_str },
            .delete => .{ .delete = payload_str },
            .error_msg => .{ .error_msg = payload_str },
            .data => .{ .data = payload_str },
            .put => blk: {
                // const key = payload_str[0..space_idx];
                const value = std.mem.trim(u8, payload_str, " \t\r\n");
                break :blk .{ .put = .{ .key = "", .value = value } };
            },
        };
    }

    // Convert message to text
    pub fn toText(self: Message, buf: []u8) ![]u8 {
        return switch (self) {
            .ping => try std.fmt.bufPrint(buf, "PING", .{}),
            .pong => try std.fmt.bufPrint(buf, "PONG", .{}),
            .ok => |content| try std.fmt.bufPrint(buf, "OK\r\n{s}", .{content}),
            .get => |key| try std.fmt.bufPrint(buf, "GET\r\n{s}", .{key}),
            .delete => |key| try std.fmt.bufPrint(buf, "DELETE\r\n{s}", .{key}),
            .error_msg => |msg| try std.fmt.bufPrint(buf, "ERROR\r\n{s}", .{msg}),
            .data => |content| try std.fmt.bufPrint(buf, "DATA\r\n{s}", .{content}),
            .put => |put_data| try std.fmt.bufPrint(buf, "PUT\r\n{s}", .{put_data.value}),
        };
    }

    // Get the message type (if you need it)
    pub fn getType(self: Message) MessageType {
        return std.meta.activeTag(self);
    }

    // Helper constructors for common messages
    pub fn createPing() Message {
        return .{ .ping = {} };
    }

    pub fn createPong() Message {
        return .{ .pong = {} };
    }

    pub fn createOk() Message {
        return .{ .ok = {} };
    }

    pub fn createGet(key: []const u8) Message {
        return .{ .get = key };
    }

    pub fn createPut(key: []const u8, value: []const u8) Message {
        return .{ .put = .{ .key = key, .value = value } };
    }

    pub fn createDelete(key: []const u8) Message {
        return .{ .delete = key };
    }

    pub fn createError(msg: []const u8) Message {
        return .{ .error_msg = msg };
    }

    pub fn createData(content: []const u8) Message {
        return .{ .data = content };
    }
};
