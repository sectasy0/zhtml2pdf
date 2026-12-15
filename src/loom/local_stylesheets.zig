const std = @import("std");

pub fn resolve(allocator: std.mem.Allocator, base: []const u8, reference: []const u8) !?[]const u8 {
    if (reference.len == 0 or std.mem.startsWith(u8, reference, "//") or std.mem.indexOfAny(u8, reference, ":\\?#") != null) return null;
    var components: std.ArrayList([]const u8) = .empty;
    defer components.deinit(allocator);
    for ([_][]const u8{ if (reference[0] == '/') "" else base, reference }) |path| {
        var segments = std.mem.splitScalar(u8, path, '/');
        while (segments.next()) |segment| {
            if (segment.len == 0 or std.mem.eql(u8, segment, ".")) continue;
            if (std.mem.eql(u8, segment, "..")) {
                if (components.items.len == 0) return null;
                _ = components.pop();
            } else {
                try components.append(allocator, segment);
            }
        }
    }
    if (components.items.len == 0) return null;
    return try std.mem.join(allocator, "/", components.items);
}
