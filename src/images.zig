const std = @import("std");
const c = @import("c");
const file_io = @import("file_io.zig");
const ImageLimits = @import("stencil.zig").ImageLimits;
const local_stylesheets = @import("loom/local_stylesheets.zig");
const maestro = @import("maestro.zig");

pub const Fit = enum { fill, contain, cover, none, scale_down };

pub const Image = struct {
    raster: ?*c.GdkPixbuf = null,
    svg: ?*c.RsvgHandle = null,
    surface: ?*c.cairo_surface_t = null,
    width: f64,
    height: f64,

    pub fn draw(self: Image, cr: *c.cairo_t, x: f64, y: f64, width: f64, height: f64, fit: Fit) !void {
        if (width <= 0 or height <= 0) return;
        c.cairo_save(cr);
        defer c.cairo_restore(cr);
        c.cairo_rectangle(cr, x, y, width, height);
        c.cairo_clip(cr);
        var draw_width = width;
        var draw_height = height;
        if (fit != .fill) {
            const scale = switch (fit) {
                .contain => @min(width / self.width, height / self.height),
                .cover => @max(width / self.width, height / self.height),
                .none => 1,
                .scale_down => @min(1, @min(width / self.width, height / self.height)),
                .fill => unreachable,
            };
            draw_width = self.width * scale;
            draw_height = self.height * scale;
        }
        const dx = x + (width - draw_width) / 2;
        const dy = y + (height - draw_height) / 2;
        if (self.raster) |raster| {
            c.cairo_translate(cr, dx, dy);
            c.cairo_scale(cr, draw_width / @as(f64, @floatFromInt(c.gdk_pixbuf_get_width(raster))), draw_height / @as(f64, @floatFromInt(c.gdk_pixbuf_get_height(raster))));
            c.gdk_cairo_set_source_pixbuf(cr, raster, 0, 0);
            c.cairo_paint(cr);
        } else if (self.surface) |surface| {
            c.cairo_translate(cr, dx, dy);
            c.cairo_scale(
                cr,
                draw_width / @as(f64, @floatFromInt(c.cairo_image_surface_get_width(surface))),
                draw_height / @as(f64, @floatFromInt(c.cairo_image_surface_get_height(surface))),
            );
            c.cairo_set_source_surface(cr, surface, 0, 0);
            c.cairo_paint(cr);
        } else if (self.svg) |svg| {
            const viewport: c.RsvgRectangle = .{ .x = dx, .y = dy, .width = draw_width, .height = draw_height };
            var err: ?*c.GError = null;
            defer reportError(err);
            if (c.rsvg_handle_render_document(svg, cr, &viewport, &err) == 0) return error.ImageRenderingFailed;
        }
        if (c.cairo_status(cr) != c.CAIRO_STATUS_SUCCESS) return error.ImageRenderingFailed;
    }
};

pub const Images = struct {
    allocator: std.mem.Allocator,
    input_uri: [*:0]const u8,
    root: []const u8,
    cache: std.StringHashMapUnmanaged(*Image) = .empty,
    bytes: usize = 0,
    pixels: usize = 0,
    limits: ImageLimits,
    resources: []const maestro.Resource,

    pub fn init(allocator: std.mem.Allocator, input_uri: [*:0]const u8, input_path: []const u8, limits: ImageLimits, resources: []const maestro.Resource) !Images {
        const directory = std.fs.path.dirname(input_path) orelse return error.InvalidImageRoot;
        const canonical = if (limits.allow_local) blk: {
            const path = try std.fmt.allocPrintSentinel(allocator, "{s}", .{directory}, 0);
            defer allocator.free(path);
            break :blk try canonicalizeAbsolutePath(allocator, path);
        } else try allocator.dupeSentinel(u8, directory, 0);
        errdefer allocator.free(canonical);
        var bytes: usize = 0;
        for (resources) |resource| {
            if (maestro.isImageMediaType(resource.media_type))
                bytes = std.math.add(usize, bytes, resource.bytes.len) catch return error.ImageTooLarge;
        }
        return .{ .allocator = allocator, .input_uri = input_uri, .root = canonical, .limits = limits, .resources = resources, .bytes = bytes };
    }

    pub fn deinit(self: *Images) void {
        var values = self.cache.valueIterator();
        while (values.next()) |image| {
            if (image.*.raster) |raster| c.g_object_unref(raster);
            if (image.*.svg) |svg| c.g_object_unref(svg);
            if (image.*.surface) |surface| c.cairo_surface_destroy(surface);
        }
        self.allocator.free(self.root);
    }

    pub fn load(self: *Images, raw_source: []const u8) !*Image {
        const source = std.mem.trim(u8, raw_source, " \t\r\n");
        if (self.cache.get(source)) |image| return image;
        if (source.len == 0) return error.InvalidImageSource;
        if (std.mem.startsWith(u8, source, "data:")) {
            if (!self.limits.allow_data) return error.InvalidImageSource;
            const comma = std.mem.indexOfScalar(u8, source, ',') orelse return error.InvalidImageSource;
            const header = source[5..comma];
            if (!std.mem.startsWith(u8, header, "image/")) return error.InvalidImageSource;
            const payload = source[comma + 1 ..];
            var bytes: []const u8 = undefined;
            if (std.mem.endsWith(u8, header, ";base64")) {
                if (payload.len > self.limits.bytes * 4 + 8) return error.ImageTooLarge;
                var unescaped: ?*c.GBytes = null;
                defer if (unescaped) |value| c.g_bytes_unref(value);
                var encoded = payload;
                if (std.mem.indexOfScalar(u8, payload, '%') != null) {
                    var err: ?*c.GError = null;
                    defer reportError(err);
                    unescaped = c.g_uri_unescape_bytes(payload.ptr, @intCast(payload.len), null, &err) orelse return error.InvalidImageSource;
                    var length: c.gsize = 0;
                    const ptr = c.g_bytes_get_data(unescaped, &length) orelse return error.InvalidImageSource;
                    encoded = @as([*]const u8, @ptrCast(ptr))[0..length];
                }
                const size = std.base64.standard.Decoder.calcSizeForSlice(encoded) catch return error.InvalidImageSource;
                if (size >= self.limits.bytes) return error.ImageTooLarge;
                const decoded = try self.allocator.alloc(u8, size);
                std.base64.standard.Decoder.decode(decoded, encoded) catch return error.InvalidImageSource;
                bytes = decoded;
            } else {
                if (payload.len >= self.limits.bytes * 3) return error.ImageTooLarge;
                var err: ?*c.GError = null;
                defer reportError(err);
                const decoded = c.g_uri_unescape_bytes(payload.ptr, @intCast(payload.len), null, &err) orelse return error.InvalidImageSource;
                defer c.g_bytes_unref(decoded);
                var size: c.gsize = 0;
                const ptr = c.g_bytes_get_data(decoded, &size) orelse return error.InvalidImageSource;
                bytes = try self.allocator.dupe(u8, @as([*]const u8, @ptrCast(ptr))[0..size]);
            }
            return self.loadBytes(source, bytes);
        }
        if (try local_stylesheets.resolve(self.allocator, "", source)) |name| {
            defer self.allocator.free(name);
            for (self.resources) |resource| {
                if (!std.mem.eql(u8, resource.name, name)) continue;
                if (!maestro.isImageMediaType(resource.media_type)) return error.InvalidImageSource;
                return self.loadBytesWithAccounting(source, resource.bytes, false);
            }
        }
        if (!self.limits.allow_local) return error.FileNotFound;
        const relative = try std.fmt.allocPrintSentinel(self.allocator, "{s}", .{source}, 0);
        var err: ?*c.GError = null;
        defer reportError(err);
        const uri = c.g_uri_resolve_relative(self.input_uri, relative, c.G_URI_FLAGS_NONE, &err) orelse return error.InvalidImageSource;
        defer c.g_free(uri);
        var host: [*c]u8 = null;
        defer c.g_free(host);
        const path = c.g_filename_from_uri(uri, &host, &err) orelse return error.InvalidImageSource;
        defer c.g_free(path);
        if (host != null and std.mem.span(host).len > 0 and !std.ascii.eqlIgnoreCase(std.mem.span(host), "localhost")) return error.InvalidImageSource;
        const canonical = canonicalizeAbsolutePath(self.allocator, std.mem.span(path)) catch return error.FileNotFound;
        defer self.allocator.free(canonical);
        const resolved = canonical;
        if (!isDocumentRoot(self.root) and
            (!pathWithinRoot(resolved, self.root)))
        {
            return error.ImageOutsideDocumentDirectory;
        }
        const bytes = try file_io.readFileAlloc(self.allocator, resolved, self.limits.bytes);
        return self.loadBytes(source, bytes);
    }

    pub fn loadBytes(self: *Images, key: []const u8, data: []const u8) !*Image {
        return self.loadBytesWithAccounting(key, data, true);
    }

    fn loadBytesWithAccounting(self: *Images, key: []const u8, data: []const u8, account_bytes: bool) !*Image {
        if (self.cache.get(key)) |image| return image;
        if (data.len == 0) return error.InvalidImageSource;
        if (data.len >= self.limits.bytes or
            (account_bytes and data.len > self.limits.total_bytes - self.bytes))
            return error.ImageTooLarge;
        const image = try self.allocator.create(Image);
        const start = std.mem.trimStart(u8, data, " \t\r\n");
        if (isPNG(data)) {
            var reader = PNGReader{ .data = data };
            const surface = c.cairo_image_surface_create_from_png_stream(readPng, &reader) orelse
                return error.ImageDecodeFailed;
            errdefer c.cairo_surface_destroy(surface);
            if (c.cairo_surface_status(surface) != c.CAIRO_STATUS_SUCCESS)
                return error.ImageDecodeFailed;
            const pixel_width = c.cairo_image_surface_get_width(surface);
            const pixel_height = c.cairo_image_surface_get_height(surface);
            if (pixel_width <= 0 or pixel_height <= 0 or
                @as(usize, @intCast(pixel_width)) * @as(usize, @intCast(pixel_height)) >
                    @min(self.limits.pixels, self.limits.total_pixels - self.pixels) or
                pixel_width > @as(c_int, @intCast(self.limits.dimension)) or
                pixel_height > @as(c_int, @intCast(self.limits.dimension)))
                return error.ImageTooLarge;
            image.* = .{
                .surface = surface,
                .width = @as(f64, @floatFromInt(pixel_width)) * 0.75,
                .height = @as(f64, @floatFromInt(pixel_height)) * 0.75,
            };
            try self.cache.put(self.allocator, try self.allocator.dupe(u8, key), image);
            self.pixels += @as(usize, @intCast(pixel_width)) * @as(usize, @intCast(pixel_height));
        } else if (std.mem.startsWith(u8, start, "<svg") or std.mem.startsWith(u8, start, "<?xml")) {
            var err: ?*c.GError = null;
            defer reportError(err);
            const svg = c.rsvg_handle_new_from_data(data.ptr, data.len, &err) orelse return error.InvalidImageSource;
            errdefer c.g_object_unref(svg);
            c.rsvg_handle_set_dpi(svg, 96);
            var width: f64 = 0;
            var height: f64 = 0;
            if (c.rsvg_handle_get_intrinsic_size_in_pixels(svg, &width, &height) == 0) {
                var has_viewbox: c.gboolean = 0;
                var viewbox: c.RsvgRectangle = undefined;
                c.rsvg_handle_get_intrinsic_dimensions(svg, null, null, null, null, &has_viewbox, &viewbox);
                if (has_viewbox == 0) return error.InvalidImageDimensions;
                width = viewbox.width;
                height = viewbox.height;
            }
            if (!std.math.isFinite(width) or !std.math.isFinite(height) or width <= 0 or height <= 0 or width > @as(f64, @floatFromInt(self.limits.dimension)) or height > @as(f64, @floatFromInt(self.limits.dimension))) return error.InvalidImageDimensions;
            image.* = .{ .svg = svg, .width = width * 0.75, .height = height * 0.75 };
            try self.cache.put(self.allocator, try self.allocator.dupe(u8, key), image);
        } else {
            var err: ?*c.GError = null;
            defer reportError(err);
            const loader = c.gdk_pixbuf_loader_new() orelse return error.ImageDecodeFailed;
            defer c.g_object_unref(loader);
            var guard: SizeGuard = .{ .max_pixels = @min(self.limits.pixels, self.limits.total_pixels - self.pixels), .max_dimension = self.limits.dimension };
            const handler = c.g_signal_connect_data(loader, "size-prepared", @ptrCast(&imageSizePrepared), &guard, null, 0);
            if (handler == 0) return error.ImageDecodeFailed;
            defer c.g_signal_handler_disconnect(loader, handler);
            if (c.gdk_pixbuf_loader_write(loader, data.ptr, data.len, &err) == 0) {
                _ = c.gdk_pixbuf_loader_close(loader, null);
                return error.ImageDecodeFailed;
            }
            if (c.gdk_pixbuf_loader_close(loader, &err) == 0) return error.ImageDecodeFailed;
            if (!guard.valid) return error.ImageTooLarge;
            const raster = c.gdk_pixbuf_loader_get_pixbuf(loader) orelse return error.ImageDecodeFailed;
            _ = c.g_object_ref(raster);
            errdefer c.g_object_unref(raster);
            image.* = .{ .raster = raster, .width = @as(f64, @floatFromInt(c.gdk_pixbuf_get_width(raster))) * 0.75, .height = @as(f64, @floatFromInt(c.gdk_pixbuf_get_height(raster))) * 0.75 };
            try self.cache.put(self.allocator, try self.allocator.dupe(u8, key), image);
            self.pixels += guard.pixels;
        }
        if (account_bytes) self.bytes += data.len;
        return image;
    }
};

const PNGReader = struct { data: []const u8, offset: usize = 0 };

fn canonicalizeAbsolutePath(allocator: std.mem.Allocator, path: []const u8) ![:0]u8 {
    var threaded = std.Io.Threaded.init(allocator, .{});
    defer threaded.deinit();
    return std.Io.Dir.cwd().realPathFileAlloc(threaded.io(), path, allocator);
}

fn isDocumentRoot(path: []const u8) bool {
    if (path.len == 1) return std.fs.path.isSep(path[0]);
    if (path.len == 3 and path[1] == ':' and std.fs.path.isSep(path[2])) return true;
    return false;
}

fn pathWithinRoot(resolved: []const u8, root: []const u8) bool {
    if (@import("builtin").os.tag == .windows) {
        if (resolved.len < root.len or !std.ascii.eqlIgnoreCase(resolved[0..root.len], root)) return false;
    } else {
        if (!std.mem.startsWith(u8, resolved, root)) return false;
    }
    if (resolved.len == root.len) return true;
    return std.fs.path.isSep(resolved[root.len]);
}

fn isPNG(data: []const u8) bool {
    return data.len >= 8 and std.mem.eql(u8, data[0..8], "\x89PNG\r\n\x1a\n");
}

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
    var images = try Images.init(std.testing.allocator, "file:///input.html", input_path, .{
        .bytes = 1,
        .total_bytes = 1,
        .pixels = 1,
        .total_pixels = 1,
        .dimension = 1,
        .allow_local = false,
        .allow_data = false,
    }, &.{});
    defer images.deinit();
    try std.testing.expectEqualStrings(std.fs.path.dirname(input_path).?, images.root);
}

fn readPng(closure: ?*anyopaque, destination: ?[*]u8, length: c_uint) callconv(.c) c.cairo_status_t {
    const reader: *PNGReader = @ptrCast(@alignCast(closure orelse return c.CAIRO_STATUS_READ_ERROR));
    const size: usize = length;
    if (reader.offset + size > reader.data.len) return c.CAIRO_STATUS_READ_ERROR;
    const output = destination orelse return c.CAIRO_STATUS_READ_ERROR;
    @memcpy(output[0..size], reader.data[reader.offset..][0..size]);
    reader.offset += size;
    return c.CAIRO_STATUS_SUCCESS;
}

const SizeGuard = struct { valid: bool = false, pixels: usize = 0, max_pixels: usize, max_dimension: c_uint };

fn imageSizePrepared(loader: ?*c.GdkPixbufLoader, width: c_int, height: c_int, data: ?*anyopaque) callconv(.c) void {
    const guard: *SizeGuard = @ptrCast(@alignCast(data));
    if (width > 0 and height > 0 and @as(c_uint, @intCast(width)) <= guard.max_dimension and @as(c_uint, @intCast(height)) <= guard.max_dimension) {
        guard.pixels = @as(usize, @intCast(width)) * @as(usize, @intCast(height));
        guard.valid = guard.pixels <= guard.max_pixels;
    }
    if (!guard.valid) c.gdk_pixbuf_loader_set_size(loader, 1, 1);
}

fn reportError(err: ?*c.GError) void {
    if (err) |value| {
        defer c.g_error_free(value);
        std.log.warn("zhtml2pdf-fast: image: {s}", .{std.mem.span(value.message)});
    }
}
