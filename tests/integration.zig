const std = @import("std");
const api = @import("zhtml2pdf");
const file_io = @import("file_io");

const input_path = "/tmp/zhtml2pdf-integration-input.html";
const input_uri = "file:///tmp/zhtml2pdf-integration-input.html";

test "converts HTML to a Base64-encoded PDF" {
    try file_io.writeFileAbsolute(
        input_path,
        "<!doctype html><html><body><h1>ZHTML2PDF integration test</h1></body></html>",
    );
    defer file_io.deleteFileAbsolute(input_path) catch {};

    api.init_zhtml2pdf();
    defer api.deinit_zhtml2pdf();

    api.zhtml2pdf(input_uri, null, "body { font-family: sans-serif; }");

    const encoded_size = api.zhtml2pdf_base64_content_size();
    try std.testing.expect(encoded_size > 4);

    const encoded_ptr = api.zhtml2pdf_base64_content() orelse {
        return error.MissingPdfContent;
    };
    const encoded = encoded_ptr[0..@intCast(encoded_size)];
    const decoded_size = try std.base64.standard.Decoder.calcSizeForSlice(encoded);
    const decoded = try std.testing.allocator.alloc(u8, decoded_size);
    defer std.testing.allocator.free(decoded);
    try std.base64.standard.Decoder.decode(decoded, encoded);

    try std.testing.expect(decoded.len >= 5);
    try std.testing.expectEqualStrings("%PDF-", decoded[0..5]);

    api.zhtml2pdf_base64_content_free();
    try std.testing.expect(api.zhtml2pdf_base64_content() == null);

    api.zhtml2pdf(input_uri, null, null);
    try std.testing.expect(api.zhtml2pdf_base64_content_size() > 0);
}

test "rejects network URL and releases conversion lock" {
    api.init_zhtml2pdf();
    defer api.deinit_zhtml2pdf();

    api.zhtml2pdf("https://example.test/document", null, null);
    try std.testing.expectEqual(@as(c_int, 0), api.zhtml2pdf_base64_content_size());
    try std.testing.expect(api.zhtml2pdf_base64_content() == null);

    try file_io.writeFileAbsolute(input_path, "<p>local conversion after rejection</p>");
    defer file_io.deleteFileAbsolute(input_path) catch {};
    api.zhtml2pdf(input_uri, null, null);
    try std.testing.expect(api.zhtml2pdf_base64_content_size() > 0);
}

test "serializes conversions from multiple worker threads" {
    try file_io.writeFileAbsolute(input_path, "<p>thread-safe conversion</p>");
    defer file_io.deleteFileAbsolute(input_path) catch {};

    api.init_loop_zhtml2pdf();
    defer api.deinit_loop_zhtml2pdf();

    const Worker = struct {
        fn convert(success: *std.atomic.Value(usize)) void {
            api.zhtml2pdf(input_uri, null, null);
            if (api.zhtml2pdf_base64_content_size() <= 0) return;
            if (api.zhtml2pdf_base64_content() == null) {
                api.zhtml2pdf_base64_content_free();
                return;
            }
            api.zhtml2pdf_base64_content_free();
            _ = success.fetchAdd(1, .acq_rel);
        }
    };

    var successful = std.atomic.Value(usize).init(0);
    const first = try std.Thread.spawn(.{}, Worker.convert, .{&successful});
    const second = try std.Thread.spawn(.{}, Worker.convert, .{&successful});
    first.join();
    second.join();
    try std.testing.expectEqual(@as(usize, 2), successful.load(.acquire));
}

test "times out slow work and leaves the converter reusable" {
    try file_io.writeFileAbsolute(input_path, "<html><body>timeout test</body></html>");
    defer file_io.deleteFileAbsolute(input_path) catch {};

    api.init_zhtml2pdf();
    defer api.deinit_zhtml2pdf();
    api.zhtml2pdf_set_timeout_ms(1);
    defer api.zhtml2pdf_set_timeout_ms(60_000);

    api.zhtml2pdf(input_uri, null, null);
    try std.testing.expectEqual(@as(c_int, 0), api.zhtml2pdf_base64_content_size());

    api.zhtml2pdf_set_timeout_ms(60_000);
    api.zhtml2pdf(input_uri, null, null);
    try std.testing.expect(api.zhtml2pdf_base64_content_size() > 0);
}

test "cancels an active conversion and leaves the converter reusable" {
    const page_size = 8 * 1024 * 1024;
    const html = try std.testing.allocator.alloc(u8, page_size);
    defer std.testing.allocator.free(html);
    @memset(html, 'x');
    @memcpy(html[0..6], "<html>");
    @memcpy(html[html.len - 7 ..], "</html>");
    try file_io.writeFileAbsolute(input_path, html);
    defer file_io.deleteFileAbsolute(input_path) catch {};

    api.init_loop_zhtml2pdf();
    defer api.deinit_loop_zhtml2pdf();

    const thread = try std.Thread.spawn(.{}, struct {
        fn run() void {
            api.zhtml2pdf(input_uri, null, null);
        }
    }.run, .{});

    var waits: usize = 0;
    while (api.zhtml2pdf_is_converting() == 0 and waits < 10_000) : (waits += 1) {
        std.Thread.yield() catch {};
    }
    try std.testing.expectEqual(@as(c_int, 1), api.zhtml2pdf_is_converting());
    api.zhtml2pdf_cancel();
    thread.join();

    try std.testing.expectEqual(@as(c_int, 0), api.zhtml2pdf_base64_content_size());
    try file_io.writeFileAbsolute(input_path, "<p>conversion after cancel</p>");
    api.zhtml2pdf(input_uri, null, null);
    try std.testing.expect(api.zhtml2pdf_base64_content_size() > 0);
}

test "load test serializes repeated concurrent conversions" {
    try file_io.writeFileAbsolute(input_path, "<h1>load test</h1>");
    defer file_io.deleteFileAbsolute(input_path) catch {};

    api.init_loop_zhtml2pdf();
    defer api.deinit_loop_zhtml2pdf();

    const Worker = struct {
        fn run(success: *std.atomic.Value(usize)) void {
            for (0..5) |_| {
                api.zhtml2pdf(input_uri, null, null);
                if (api.zhtml2pdf_base64_content_size() <= 0) return;
                api.zhtml2pdf_base64_content_free();
                _ = success.fetchAdd(1, .acq_rel);
            }
        }
    };

    var successful = std.atomic.Value(usize).init(0);
    var threads: [4]std.Thread = undefined;
    for (&threads) |*thread| {
        thread.* = try std.Thread.spawn(.{}, Worker.run, .{&successful});
    }
    for (threads) |thread| thread.join();
    try std.testing.expectEqual(@as(usize, 20), successful.load(.acquire));
}
