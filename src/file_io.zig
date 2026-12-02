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

test "reads a binary file from an absolute path" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const io = std.testing.io;
    const expected = [_]u8{ 0, 1, 2, 0xff, '\n' };
    try tmp.dir.writeFile(io, .{ .sub_path = "input.pdf", .data = &expected });

    const cwd = try std.process.currentPathAlloc(io, std.testing.allocator);
    defer std.testing.allocator.free(cwd);
    const absolute_path = try std.fs.path.join(std.testing.allocator, &.{
        cwd,
        ".zig-cache",
        "tmp",
        &tmp.sub_path,
        "input.pdf",
    });
    defer std.testing.allocator.free(absolute_path);

    const actual = try readFileAlloc(std.testing.allocator, absolute_path, 1024);
    defer std.testing.allocator.free(actual);
    try std.testing.expectEqualSlices(u8, &expected, actual);
}

test "rejects files at the configured limit" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const io = std.testing.io;
    try tmp.dir.writeFile(io, .{ .sub_path = "large.pdf", .data = "12345" });

    const cwd = try std.process.currentPathAlloc(io, std.testing.allocator);
    defer std.testing.allocator.free(cwd);
    const absolute_path = try std.fs.path.join(std.testing.allocator, &.{
        cwd,
        ".zig-cache",
        "tmp",
        &tmp.sub_path,
        "large.pdf",
    });
    defer std.testing.allocator.free(absolute_path);

    try std.testing.expectError(
        error.StreamTooLong,
        readFileAlloc(std.testing.allocator, absolute_path, 5),
    );
}

test "deletes an absolute file path" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const io = std.testing.io;
    try tmp.dir.writeFile(io, .{ .sub_path = "output.pdf", .data = "pdf" });

    const cwd = try std.process.currentPathAlloc(io, std.testing.allocator);
    defer std.testing.allocator.free(cwd);
    const absolute_path = try std.fs.path.join(std.testing.allocator, &.{
        cwd,
        ".zig-cache",
        "tmp",
        &tmp.sub_path,
        "output.pdf",
    });
    defer std.testing.allocator.free(absolute_path);

    try deleteFileAbsolute(absolute_path);
    try std.testing.expectError(
        error.FileNotFound,
        tmp.dir.access(io, "output.pdf", .{}),
    );
}

test "reports a missing file" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const cwd = try std.process.currentPathAlloc(std.testing.io, std.testing.allocator);
    defer std.testing.allocator.free(cwd);
    const missing_path = try std.fs.path.join(std.testing.allocator, &.{
        cwd,
        ".zig-cache",
        "tmp",
        &tmp.sub_path,
        "missing.pdf",
    });
    defer std.testing.allocator.free(missing_path);

    try std.testing.expectError(
        error.FileNotFound,
        deleteFileAbsolute(missing_path),
    );
}
