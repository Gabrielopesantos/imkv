const Store = @This();

const std = @import("std");
const Allocator = std.mem.Allocator;

allocator: Allocator,
data: std.StringHashMap([]u8),
lock: std.Thread.RwLock,

pub fn init(allocator: Allocator) Store {
    return .{
        .allocator = allocator,
        .data = std.StringHashMap([]u8).init(allocator),
        .lock = .{},
    };
}

pub fn deinit(self: *Store) void {
    var it = self.data.iterator();
    while (it.next()) |entry| {
        self.allocator.free(entry.key_ptr.*);
        self.allocator.free(entry.value_ptr.*);
    }
    self.data.deinit();
}

pub fn get(self: *Store, allocator: Allocator, key: []const u8) !?[]u8 {
    self.lock.lockShared();
    defer self.lock.unlockShared();
    const value = self.data.get(key) orelse return null;
    return try allocator.dupe(u8, value);
}

pub fn put(self: *Store, key: []const u8, value: []const u8) !void {
    self.lock.lock();
    defer self.lock.unlock();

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
        try self.data.put(duped_key, duped_value);
    }
}

pub fn delete(self: *Store, key: []const u8) void {
    self.lock.lock();
    defer self.lock.unlock();

    if (self.data.fetchRemove(key)) |kv| {
        self.allocator.free(kv.key);
        self.allocator.free(kv.value);
    }
}

test "put and get returns value" {
    var store = Store.init(std.testing.allocator);
    defer store.deinit();
    try store.put("hello", "world");
    const val = try store.get(std.testing.allocator, "hello");
    defer std.testing.allocator.free(val.?);
    try std.testing.expectEqualStrings("world", val.?);
}

test "get missing key returns null" {
    var store = Store.init(std.testing.allocator);
    defer store.deinit();
    const val = try store.get(std.testing.allocator, "missing");
    try std.testing.expectEqual(@as(?[]u8, null), val);
}

test "put twice overwrites value" {
    var store = Store.init(std.testing.allocator);
    defer store.deinit();
    try store.put("key", "first");
    try store.put("key", "second");
    const val = try store.get(std.testing.allocator, "key");
    defer std.testing.allocator.free(val.?);
    try std.testing.expectEqualStrings("second", val.?);
}

test "delete removes key" {
    var store = Store.init(std.testing.allocator);
    defer store.deinit();
    try store.put("foo", "bar");
    store.delete("foo");
    const val = try store.get(std.testing.allocator, "foo");
    try std.testing.expectEqual(@as(?[]u8, null), val);
}

test "delete missing key is no-op" {
    var store = Store.init(std.testing.allocator);
    defer store.deinit();
    store.delete("nonexistent"); // must not crash
}
