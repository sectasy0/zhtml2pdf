const std = @import("std");
const temporary = @import("source");

test "creates unique temporary PDF paths" {
    const first = try temporary.TemporaryPdf.init(std.testing.allocator);
    defer first.cleanup();
    const second = try temporary.TemporaryPdf.init(std.testing.allocator);
    defer second.cleanup();

    try std.testing.expect(!std.mem.eql(u8, first.path, second.path));
    try std.testing.expect(std.mem.startsWith(u8, first.path, "/tmp/zhtml2pdf-"));
    try std.testing.expect(std.mem.endsWith(u8, first.path, ".pdf"));
    try std.testing.expectEqualSlices(u8, "file://", first.uri[0..7]);
}

test "allows local files and rejects network-capable URI schemes" {
    try std.testing.expect(temporary.isSupportedUri("file:///tmp/input.html"));
    try std.testing.expect(!temporary.isSupportedUri("http://example.test/input"));
    try std.testing.expect(!temporary.isSupportedUri("https://example.test/input"));
    try std.testing.expect(!temporary.isSupportedUri("data:text/html,hello"));
    try std.testing.expect(!temporary.isSupportedUri("javascript:alert(1)"));
    try std.testing.expect(!temporary.isSupportedUri("ftp://example.test/input"));
}

test "allows only the initial file request" {
    const initial = "file:///tmp/input.html";
    try std.testing.expect(temporary.isAllowedResource(initial, initial));
    try std.testing.expect(!temporary.isAllowedResource(initial, "file:///etc/passwd"));
    try std.testing.expect(!temporary.isAllowedResource(initial, "https://example.test/image.png"));
    try std.testing.expect(!temporary.isAllowedResource(initial, "data:text/plain,secret"));
}
