const std = @import("std");
const image_module = @import("zhtml2pdf").images;
const Images = image_module.Images;
const Image = image_module.Image;
const canonicalizeAbsolutePath = image_module.canonicalizeAbsolutePath;
const pathWithinRoot = image_module.pathWithinRoot;

test "canonicalizes document paths without path-prefix false positives" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const cwd = try std.process.currentPathAlloc(std.testing.io, std.testing.allocator);
    defer std.testing.allocator.free(cwd);
    const absolute = try std.fs.path.join(std.testing.allocator, &.{ cwd, ".zig-cache", "tmp", &tmp.sub_path });
    defer std.testing.allocator.free(absolute);
    const canonical = try canonicalizeAbsolutePath(std.testing.allocator, absolute);
    defer std.testing.allocator.free(canonical);
    try std.testing.expect(pathWithinRoot("/srv/job/file", "/srv/job"));
    try std.testing.expect(!pathWithinRoot("/srv/job-sibling/file", "/srv/job"));
}

test "does not canonicalize when local images are disabled" {
    const input_path = if (@import("builtin").os.tag == .windows)
        "Z:\\zhtml2pdf-unavailable\\input.html"
    else
        "/zhtml2pdf-unavailable/input.html";
    var image_store = try Images.init(std.testing.allocator, "file:///input.html", input_path, .{
        .bytes = 1,
        .total_bytes = 1,
        .pixels = 1,
        .total_pixels = 1,
        .dimension = 1,
        .allow_local = false,
        .allow_data = false,
    }, &.{});
    defer image_store.deinit();
    try std.testing.expectEqualStrings(std.fs.path.dirname(input_path).?, image_store.root);
}

test "releases cached image ownership" {
    var image_store = try Images.init(std.testing.allocator, "file:///input.html", "/unavailable/input.html", .{
        .bytes = 1,
        .total_bytes = 1,
        .pixels = 1,
        .total_pixels = 1,
        .dimension = 1,
        .allow_local = false,
        .allow_data = false,
    }, &.{});
    defer image_store.deinit();
    const image = try std.testing.allocator.create(Image);
    image.* = .{ .width = 0, .height = 0 };
    try image_store.insertCachedImage("cached", image);
}
