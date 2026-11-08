const std = @import("std");

const Config = @import("Config.zig");
const Server = @import("Server.zig");
const Store = @import("Store.zig");

pub fn main(init: std.process.Init) !void {
    const config = Config.parse(init);

    var store = Store.init(init.gpa);
    defer store.deinit();

    try Server.run(init.io, init.gpa, &config, &store);
}
