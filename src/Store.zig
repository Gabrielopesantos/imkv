const Store = @This();

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;

allocator: Allocator,
data: std.StringHashMapUnmanaged([]u8),
lock: Io.RwLock,

pub fn init(allocator: Allocator) Store {
    return .{
        .allocator = allocator,
        .data = .empty,
        .lock = .init,
    };
}

pub fn deinit(self: *Store) void {
    var it = self.data.iterator();
    while (it.next()) |entry| {
        self.allocator.free(entry.key_ptr.*);
        self.allocator.free(entry.value_ptr.*);
    }
    self.data.deinit(self.allocator);
}

pub fn get(self: *Store, io: Io, allocator: Allocator, key: []const u8) !?[]u8 {
    try self.lock.lockShared(io);
    defer self.lock.unlockShared(io);
    const value = self.data.get(key) orelse return null;
    return try allocator.dupe(u8, value);
}

pub fn put(self: *Store, io: Io, key: []const u8, value: []const u8) !void {
    try self.lock.lock(io);
    defer self.lock.unlock(io);

    const duped_value = try self.allocator.dupe(u8, value);
    errdefer self.allocator.free(duped_value);

    if (self.data.getEntry(key)) |entry| {
        // Key exists: free old value and replace
        self.allocator.free(entry.value_ptr.*);
        entry.value_ptr.* = duped_value;
    } else {
        // New key: dupe it and insert
        const duped_key = try self.allocator.dupe(u8, key);
        errdefer self.allocator.free(duped_key);
        try self.data.put(self.allocator, duped_key, duped_value);
    }
}

pub fn delete(self: *Store, io: Io, key: []const u8) !void {
    try self.lock.lock(io);
    defer self.lock.unlock(io);

    if (self.data.fetchRemove(key)) |kv| {
        self.allocator.free(kv.key);
        self.allocator.free(kv.value);
    }
}

const testing = std.testing;

test "put and get returns value" {
    var store = Store.init(testing.allocator);
    defer store.deinit();
    try store.put(testing.io, "hello", "world");
    const val = try store.get(testing.io, testing.allocator, "hello");
    defer testing.allocator.free(val.?);
    try testing.expectEqualStrings("world", val.?);
}

test "get missing key returns null" {
    var store = Store.init(testing.allocator);
    defer store.deinit();
    const val = try store.get(testing.io, testing.allocator, "missing");
    try testing.expectEqual(@as(?[]u8, null), val);
}

test "put twice overwrites value" {
    var store = Store.init(testing.allocator);
    defer store.deinit();
    try store.put(testing.io, "key", "first");
    try store.put(testing.io, "key", "second");
    const val = try store.get(testing.io, testing.allocator, "key");
    defer testing.allocator.free(val.?);
    try testing.expectEqualStrings("second", val.?);
}

test "delete removes key" {
    var store = Store.init(testing.allocator);
    defer store.deinit();
    try store.put(testing.io, "foo", "bar");
    try store.delete(testing.io, "foo");
    const val = try store.get(testing.io, testing.allocator, "foo");
    try testing.expectEqual(@as(?[]u8, null), val);
}

test "delete missing key is no-op" {
    var store = Store.init(testing.allocator);
    defer store.deinit();
    try store.delete(testing.io, "nonexistent"); // must not crash
}
