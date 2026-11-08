const Store = @This();

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;

pub const Limits = struct {
    max_keys: usize = 100_000,
    /// Sum of all key and value lengths.
    max_bytes: usize = 64 * 1024 * 1024,
};

pub const PutError = error{StoreFull} || Allocator.Error || Io.Cancelable;

allocator: Allocator,
data: std.StringHashMapUnmanaged([]u8),
lock: Io.RwLock,
limits: Limits,
/// Sum of all key and value lengths now stored. Protected by `lock`.
used_bytes: usize,

pub fn init(allocator: Allocator, limits: Limits) Store {
    return .{
        .allocator = allocator,
        .data = .empty,
        .lock = .init,
        .limits = limits,
        .used_bytes = 0,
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

/// Returns `error.StoreFull` when the write would pass `limits`. Replacing a
/// value with one of the same or smaller size always succeeds.
pub fn put(self: *Store, io: Io, key: []const u8, value: []const u8) PutError!void {
    try self.lock.lock(io);
    defer self.lock.unlock(io);

    const entry = self.data.getEntry(key);
    const freed = if (entry) |e| e.value_ptr.len else 0;
    const added = if (entry == null) key.len + value.len else value.len;
    if (entry == null and self.data.count() >= self.limits.max_keys) return error.StoreFull;
    const new_used = self.used_bytes - freed + added;
    if (added > freed and new_used > self.limits.max_bytes) return error.StoreFull;

    const duped_value = try self.allocator.dupe(u8, value);
    errdefer self.allocator.free(duped_value);

    if (entry) |e| {
        // Key exists: free old value and replace
        self.allocator.free(e.value_ptr.*);
        e.value_ptr.* = duped_value;
    } else {
        // New key: dupe it and insert
        const duped_key = try self.allocator.dupe(u8, key);
        errdefer self.allocator.free(duped_key);
        try self.data.put(self.allocator, duped_key, duped_value);
    }
    self.used_bytes = new_used;
}

pub fn delete(self: *Store, io: Io, key: []const u8) !void {
    try self.lock.lock(io);
    defer self.lock.unlock(io);

    if (self.data.fetchRemove(key)) |kv| {
        self.used_bytes -= kv.key.len + kv.value.len;
        self.allocator.free(kv.key);
        self.allocator.free(kv.value);
    }
}

const testing = std.testing;

test "put and get returns value" {
    var store = Store.init(testing.allocator, .{});
    defer store.deinit();
    try store.put(testing.io, "hello", "world");
    const val = try store.get(testing.io, testing.allocator, "hello");
    defer testing.allocator.free(val.?);
    try testing.expectEqualStrings("world", val.?);
}

test "get missing key returns null" {
    var store = Store.init(testing.allocator, .{});
    defer store.deinit();
    const val = try store.get(testing.io, testing.allocator, "missing");
    try testing.expectEqual(@as(?[]u8, null), val);
}

test "put twice overwrites value" {
    var store = Store.init(testing.allocator, .{});
    defer store.deinit();
    try store.put(testing.io, "key", "first");
    try store.put(testing.io, "key", "second");
    const val = try store.get(testing.io, testing.allocator, "key");
    defer testing.allocator.free(val.?);
    try testing.expectEqualStrings("second", val.?);
}

test "delete removes key" {
    var store = Store.init(testing.allocator, .{});
    defer store.deinit();
    try store.put(testing.io, "foo", "bar");
    try store.delete(testing.io, "foo");
    const val = try store.get(testing.io, testing.allocator, "foo");
    try testing.expectEqual(@as(?[]u8, null), val);
}

test "delete missing key is no-op" {
    var store = Store.init(testing.allocator, .{});
    defer store.deinit();
    try store.delete(testing.io, "nonexistent"); // must not crash
}

test "put fails with StoreFull at max_keys, overwrite still works" {
    var store = Store.init(testing.allocator, .{ .max_keys = 2 });
    defer store.deinit();
    try store.put(testing.io, "a", "1");
    try store.put(testing.io, "b", "2");
    try testing.expectError(error.StoreFull, store.put(testing.io, "c", "3"));
    try store.put(testing.io, "a", "11");
    try store.delete(testing.io, "b");
    try store.put(testing.io, "c", "3");
}

test "put fails with StoreFull at max_bytes and tracks used_bytes" {
    var store = Store.init(testing.allocator, .{ .max_bytes = 10 });
    defer store.deinit();
    try store.put(testing.io, "key", "1234"); // 3 + 4
    try testing.expectEqual(@as(usize, 7), store.used_bytes);
    try testing.expectError(error.StoreFull, store.put(testing.io, "k2", "12")); // 7 + 4 > 10
    try store.put(testing.io, "key", "1234567"); // 3 + 7 = 10
    try testing.expectEqual(@as(usize, 10), store.used_bytes);
    try store.put(testing.io, "key", "1"); // shrink
    try testing.expectEqual(@as(usize, 4), store.used_bytes);
    try store.delete(testing.io, "key");
    try testing.expectEqual(@as(usize, 0), store.used_bytes);
}
