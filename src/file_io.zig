const std = @import("std");

pub fn readFileAlloc(allocator: std.mem.Allocator, absolute_path: []const u8, max_bytes: usize) ![]u8 {
    var threaded = std.Io.Threaded.init(std.mem.Allocator.failing, .{});
    defer threaded.deinit();

    return std.Io.Dir.cwd().readFileAlloc(
        threaded.io(),
        absolute_path,
        allocator,
        .limited(max_bytes),
    );
}

pub fn writeFileAbsolute(absolute_path: []const u8, contents: []const u8) !void {
    var threaded = std.Io.Threaded.init(std.mem.Allocator.failing, .{});
    defer threaded.deinit();

    return std.Io.Dir.writeFile(.cwd(), threaded.io(), .{
        .sub_path = absolute_path,
        .flags = .{ .truncate = true },
        .data = contents,
    });
}

pub fn deleteFileAbsolute(absolute_path: []const u8) !void {
    var threaded = std.Io.Threaded.init(std.mem.Allocator.failing, .{});
    defer threaded.deinit();

    return std.Io.Dir.deleteFileAbsolute(threaded.io(), absolute_path);
}
