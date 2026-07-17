const std = @import("std");

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    var da = std.heap.DebugAllocator(.{}){};
    defer _ = da.deinit();
    const allocator = da.allocator();

    const path = "package.json";

    const contents = try std.Io.Dir.cwd().readFileAlloc(io, path, allocator, .unlimited);
    defer allocator.free(contents);

    std.debug.print("{s}", .{contents});
}
