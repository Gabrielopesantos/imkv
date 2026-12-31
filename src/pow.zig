//! Proof of work: find a counter so that sha256("<nonce>:<counter>") starts
//! with at least `difficulty` zero bits. Shared by the server and the test
//! client.
const std = @import("std");
const Sha256 = std.crypto.hash.sha2.Sha256;

pub const Digest = [Sha256.digest_length]u8;

pub fn digest(nonce: []const u8, counter: []const u8) Digest {
    var hasher = Sha256.init(.{});
    hasher.update(nonce);
    hasher.update(":");
    hasher.update(counter);
    var out: Digest = undefined;
    hasher.final(&out);
    return out;
}

pub fn leadingZeroBits(d: *const Digest) u32 {
    var counted: u32 = 0;
    for (d) |byte| {
        counted += @clz(byte);
        if (byte != 0) break;
    }
    return counted;
}

pub fn verify(nonce: []const u8, counter: []const u8, difficulty: u8) bool {
    return leadingZeroBits(&digest(nonce, counter)) >= difficulty;
}

/// Returns the decimal counter that solves the challenge, written into `buf`.
pub fn solve(nonce: []const u8, difficulty: u8, buf: *[20]u8) []u8 {
    var counter: u64 = 0;
    while (true) : (counter += 1) {
        const counter_str = std.fmt.bufPrint(buf, "{d}", .{counter}) catch unreachable;
        if (verify(nonce, counter_str, difficulty)) return counter_str;
    }
}

test "leadingZeroBits all-zero is 256" {
    const d: Digest = @splat(0);
    try std.testing.expectEqual(@as(u32, 256), leadingZeroBits(&d));
}

test "leadingZeroBits 0xFF is 0" {
    var d: Digest = @splat(0);
    d[0] = 0xFF;
    try std.testing.expectEqual(@as(u32, 0), leadingZeroBits(&d));
}

test "leadingZeroBits 0x0F is 4" {
    var d: Digest = @splat(0);
    d[0] = 0x0F;
    try std.testing.expectEqual(@as(u32, 4), leadingZeroBits(&d));
}

test "leadingZeroBits 0x00 0x0F is 12" {
    var d: Digest = @splat(0);
    d[1] = 0x0F;
    try std.testing.expectEqual(@as(u32, 12), leadingZeroBits(&d));
}

test "verify difficulty 0 always passes" {
    const nonce: [32]u8 = @splat('a');
    try std.testing.expect(verify(&nonce, "0", 0));
    try std.testing.expect(verify(&nonce, "999", 0));
}

test "solve result passes verify" {
    var buf: [20]u8 = undefined;
    const counter = solve("0123456789abcdef", 8, &buf);
    try std.testing.expect(verify("0123456789abcdef", counter, 8));
}
