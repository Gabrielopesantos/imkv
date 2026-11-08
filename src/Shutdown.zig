//! Turns SIGINT and SIGTERM into a value that a task can wait for, so the
//! server can stop cleanly and run its cleanup code.
const std = @import("std");
const Io = std.Io;
const posix = std.posix;
const linux = std.os.linux;

const Shutdown = @This();

fd: posix.fd_t,

/// Blocks SIGINT and SIGTERM for this thread and opens a signalfd for them.
/// Call this before any other thread starts, so every thread inherits the
/// mask and the signals are only delivered through the signalfd.
pub fn init() !Shutdown {
    var set = posix.sigemptyset();
    posix.sigaddset(&set, .INT);
    posix.sigaddset(&set, .TERM);
    posix.sigprocmask(linux.SIG.BLOCK, &set, null);
    return .{ .fd = try posix.signalfd(-1, &set, linux.SFD.CLOEXEC) };
}

pub fn deinit(self: Shutdown) void {
    _ = linux.close(self.fd);
}

/// Waits until SIGINT or SIGTERM arrives and returns the signal number.
/// Cancelable.
pub fn wait(self: Shutdown, io: Io) Io.File.ReadStreamingError!u32 {
    const file: Io.File = .{ .handle = self.fd, .flags = .{ .nonblocking = false } };
    var info: linux.signalfd_siginfo = undefined;
    var bufs: [1][]u8 = .{std.mem.asBytes(&info)};
    _ = try file.readStreaming(io, &bufs);
    return info.signo;
}
