const Epoll = @This();

const std = @import("std");
const posix = std.posix;
const linux = std.os.linux;
const client_types = @import("client.zig");
const Client = client_types.Client;

const log = std.log.scoped(.epoll);

pub const Event = union(enum) {
    accept: void,
    read: *Client,
    write: *Client,
};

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

efd: posix.fd_t,
ready_list: [128]linux.epoll_event = undefined,

pub fn init() !Epoll {
    const efd = try posix.epoll_create1(0);
    return .{ .efd = efd };
}

pub fn deinit(self: Epoll) void {
    posix.close(self.efd);
}

pub fn wait(self: *Epoll, timeout: i32) Iterator {
    const ready_list = &self.ready_list;
    const count = posix.epoll_wait(self.efd, ready_list, timeout);

    return .{
        .index = 0,
        .ready_list = ready_list[0..count],
    };
}

pub fn addListener(self: Epoll, listener: posix.socket_t) !void {
    var event = linux.epoll_event{
        .events = linux.EPOLL.IN,
        .data = .{ .ptr = 0 },
    };
    try posix.epoll_ctl(self.efd, linux.EPOLL.CTL_ADD, listener, &event);
}

pub fn removeListener(self: Epoll, listener: posix.socket_t) !void {
    try posix.epoll_ctl(self.efd, linux.EPOLL.CTL_DEL, listener, null);
}

pub fn newClient(self: Epoll, client: *Client) !void {
    var event = linux.epoll_event{
        .events = linux.EPOLL.IN,
        .data = .{ .ptr = @intFromPtr(client) },
    };
    try posix.epoll_ctl(self.efd, linux.EPOLL.CTL_ADD, client.socket, &event);
}

pub fn removeClient(self: Epoll, client: *Client) !void {
    try posix.epoll_ctl(self.efd, linux.EPOLL.CTL_DEL, client.socket, null);
}

// Switch the client to read mode
pub fn readMode(self: Epoll, client: *Client) !void {
    log.debug("Setting client to read mode", .{});
    return self.setMode(client, linux.EPOLL.IN);
}

// Switch the client to write mode
pub fn writeMode(self: Epoll, client: *Client) !void {
    log.debug("Setting client to write mode", .{});
    return self.setMode(client, linux.EPOLL.OUT);
}

fn setMode(self: Epoll, client: *Client, events: u32) !void {
    var event = linux.epoll_event{
        .events = events,
        .data = .{ .ptr = @intFromPtr(client) },
    };
    try posix.epoll_ctl(self.efd, linux.EPOLL.CTL_MOD, client.socket, &event);
}
