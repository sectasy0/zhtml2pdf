const std = @import("std");
const file_io = @import("file_io.zig");

pub const TemporaryPdf = struct {
    allocator: std.mem.Allocator,
    path: [:0]u8,
    uri: [:0]u8,

    pub fn init(allocator: std.mem.Allocator) !TemporaryPdf {
        var threaded = std.Io.Threaded.init(std.mem.Allocator.failing, .{});
        defer threaded.deinit();
        var random_bytes: [16]u8 = undefined;
        try threaded.io().randomSecure(&random_bytes);
        const random = std.mem.readInt(u128, &random_bytes, .little);
        const path = try std.fmt.allocPrintSentinel(
            allocator,
            "/tmp/zhtml2pdf-{x:0>32}.pdf",
            .{random},
            0,
        );
        errdefer allocator.free(path);
        const uri = try std.fmt.allocPrintSentinel(
            allocator,
            "file://{s}",
            .{path},
            0,
        );
        return .{ .allocator = allocator, .path = path, .uri = uri };
    }

    pub fn cleanup(self: TemporaryPdf) void {
        file_io.deleteFileAbsolute(self.path) catch |err| switch (err) {
            error.FileNotFound => {},
            else => std.log.warn("zhtml2pdf: unable to remove temporary PDF: {s}", .{@errorName(err)}),
        };
        self.allocator.free(self.uri);
        self.allocator.free(self.path);
    }
};

pub fn isSupportedUri(uri: []const u8) bool {
    return std.mem.startsWith(u8, uri, "file://");
}

pub fn isAllowedResource(initial_uri: []const u8, requested_uri: []const u8) bool {
    return std.mem.eql(u8, initial_uri, requested_uri);
}
