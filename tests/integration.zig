const std = @import("std");
const api = @import("zhtml2pdf");
const c = @import("c");
const file_io = api.file_io;

const input_path = "/tmp/zhtml2pdf-integration-input.html";
const input_uri = "file:///tmp/zhtml2pdf-integration-input.html";
const standard_invoice = @embedFile("fixtures/invoice-standard.html");
const multipage_invoice = @embedFile("fixtures/invoice-multipage.html");
const modern_invoice = @embedFile("fixtures/invoice-modern.html");

fn reportProgress(comptime message: []const u8) void {
    std.debug.print("integration: " ++ message ++ "\n", .{});
}

fn runMainLoopUntil(finished: *std.atomic.Value(usize), expected: usize) void {
    while (finished.load(.acquire) < expected) {
        _ = c.g_main_context_iteration(null, 1);
    }
}

fn cancelConversion(_: ?*anyopaque) callconv(.c) c.gboolean {
    api.zhtml2pdf_cancel();
    return c.G_SOURCE_REMOVE;
}

test "converts HTML to a Base64-encoded PDF" {
    reportProgress("START converts HTML to a Base64-encoded PDF");
    try file_io.writeFileAbsolute(
        input_path,
        "<!doctype html><html><body><h1>ZHTML2PDF integration test</h1></body></html>",
    );
    defer file_io.deleteFileAbsolute(input_path) catch {};

    api.init_zhtml2pdf();
    defer api.deinit_zhtml2pdf();

    reportProgress("converting simple HTML");
    api.zhtml2pdf(input_uri, null, "body { font-family: sans-serif; }");
    reportProgress("simple HTML conversion returned");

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

    reportProgress("converting HTML again after freeing the result");
    api.zhtml2pdf(input_uri, null, null);
    reportProgress("second HTML conversion returned");
    try std.testing.expect(api.zhtml2pdf_base64_content_size() > 0);
}

test "rejects network URL and releases conversion lock" {
    reportProgress("START rejects network URL and releases conversion lock");
    api.init_zhtml2pdf();
    defer api.deinit_zhtml2pdf();

    reportProgress("rejecting network URL");
    api.zhtml2pdf("https://example.test/document", null, null);
    try std.testing.expectEqual(@as(c_int, 0), api.zhtml2pdf_base64_content_size());
    try std.testing.expect(api.zhtml2pdf_base64_content() == null);

    try file_io.writeFileAbsolute(input_path, "<p>local conversion after rejection</p>");
    defer file_io.deleteFileAbsolute(input_path) catch {};
    reportProgress("converting local HTML after network rejection");
    api.zhtml2pdf(input_uri, null, null);
    reportProgress("local conversion after network rejection returned");
    try std.testing.expect(api.zhtml2pdf_base64_content_size() > 0);
}

test "serializes conversions from multiple worker threads" {
    reportProgress("START serializes conversions from multiple worker threads");
    try file_io.writeFileAbsolute(input_path, "<p>thread-safe conversion</p>");
    defer file_io.deleteFileAbsolute(input_path) catch {};

    api.init_zhtml2pdf();
    reportProgress("GTK main loop initialized");
    defer api.deinit_zhtml2pdf();

    const Worker = struct {
        fn convert(success: *std.atomic.Value(usize), finished: *std.atomic.Value(usize)) void {
            defer _ = finished.fetchAdd(1, .acq_rel);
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
    var finished = std.atomic.Value(usize).init(0);
    const first = try std.Thread.spawn(.{}, Worker.convert, .{ &successful, &finished });
    reportProgress("first worker spawned");
    const second = try std.Thread.spawn(.{}, Worker.convert, .{ &successful, &finished });
    reportProgress("second worker spawned");
    runMainLoopUntil(&finished, 2);
    first.join();
    reportProgress("first worker joined");
    second.join();
    reportProgress("both worker threads joined");
    try std.testing.expectEqual(@as(usize, 2), successful.load(.acquire));
}

test "times out slow work and leaves the converter reusable" {
    reportProgress("START times out slow work and leaves the converter reusable");
    try file_io.writeFileAbsolute(input_path, "<html><body>timeout test</body></html>");
    defer file_io.deleteFileAbsolute(input_path) catch {};

    api.init_zhtml2pdf();
    defer api.deinit_zhtml2pdf();
    api.zhtml2pdf_set_timeout_ms(1);
    defer api.zhtml2pdf_set_timeout_ms(60_000);

    reportProgress("running conversion with 1 ms timeout");
    api.zhtml2pdf(input_uri, null, null);
    reportProgress("timed conversion returned");
    try std.testing.expectEqual(@as(c_int, 0), api.zhtml2pdf_base64_content_size());

    api.zhtml2pdf_set_timeout_ms(60_000);
    reportProgress("retrying conversion with 60 s timeout");
    api.zhtml2pdf(input_uri, null, null);
    reportProgress("retry conversion returned");
    try std.testing.expect(api.zhtml2pdf_base64_content_size() > 0);
}

test "cancels an active conversion and leaves the converter reusable" {
    reportProgress("START cancels an active conversion and leaves the converter reusable");
    const page_size = 8 * 1024 * 1024;
    const html = try std.testing.allocator.alloc(u8, page_size);
    defer std.testing.allocator.free(html);
    @memset(html, 'x');
    @memcpy(html[0..6], "<html>");
    @memcpy(html[html.len - 7 ..], "</html>");
    try file_io.writeFileAbsolute(input_path, html);
    defer file_io.deleteFileAbsolute(input_path) catch {};

    api.init_zhtml2pdf();
    defer api.deinit_zhtml2pdf();

    var finished = std.atomic.Value(usize).init(0);
    const thread = try std.Thread.spawn(.{}, struct {
        fn run(finished_count: *std.atomic.Value(usize)) void {
            defer _ = finished_count.fetchAdd(1, .acq_rel);
            api.zhtml2pdf(input_uri, null, null);
        }
    }.run, .{&finished});

    var waits: usize = 0;
    while (api.zhtml2pdf_is_converting() == 0 and finished.load(.acquire) == 0 and waits < 10_000) : (waits += 1) {
        std.Thread.yield() catch {};
    }
    try std.testing.expectEqual(@as(c_int, 1), api.zhtml2pdf_is_converting());
    try std.testing.expect(c.g_timeout_add_full(
        c.G_PRIORITY_DEFAULT_IDLE,
        1,
        cancelConversion,
        null,
        null,
    ) > 0);
    reportProgress("cancelling conversion and joining worker");
    runMainLoopUntil(&finished, 1);
    thread.join();
    reportProgress("cancelled worker joined");

    try std.testing.expectEqual(@as(c_int, 0), api.zhtml2pdf_base64_content_size());
    try file_io.writeFileAbsolute(input_path, "<p>conversion after cancel</p>");
    reportProgress("converting after cancellation");
    api.zhtml2pdf(input_uri, null, null);
    reportProgress("conversion after cancellation returned");
    try std.testing.expect(api.zhtml2pdf_base64_content_size() > 0);
}

test "load test serializes repeated concurrent conversions" {
    reportProgress("START load test serializes repeated concurrent conversions");
    try file_io.writeFileAbsolute(input_path, "<h1>load test</h1>");
    defer file_io.deleteFileAbsolute(input_path) catch {};

    api.init_zhtml2pdf();
    defer api.deinit_zhtml2pdf();

    const Worker = struct {
        fn run(success: *std.atomic.Value(usize), finished: *std.atomic.Value(usize)) void {
            defer _ = finished.fetchAdd(1, .acq_rel);
            for (0..5) |_| {
                api.zhtml2pdf(input_uri, null, null);
                if (api.zhtml2pdf_base64_content_size() <= 0) return;
                api.zhtml2pdf_base64_content_free();
                _ = success.fetchAdd(1, .acq_rel);
            }
        }
    };

    var successful = std.atomic.Value(usize).init(0);
    var finished = std.atomic.Value(usize).init(0);
    var threads: [4]std.Thread = undefined;
    for (&threads) |*thread| {
        thread.* = try std.Thread.spawn(.{}, Worker.run, .{ &successful, &finished });
    }
    runMainLoopUntil(&finished, threads.len);
    for (threads) |thread| thread.join();
    reportProgress("all load-test workers joined");
    try std.testing.expectEqual(@as(usize, 20), successful.load(.acquire));
}

test "renders realistic invoice formats and preserves visible text" {
    reportProgress("START renders realistic invoice formats and preserves visible text");
    const cases = [_]struct {
        html: []const u8,
        pdf_path: []const u8,
        expected_text: []const u8,
        min_pages: usize,
    }{
        .{
            .html = standard_invoice,
            .pdf_path = "/tmp/zhtml2pdf-standard.pdf",
            .expected_text = "FV/2026/001",
            .min_pages = 1,
        },
        .{
            .html = multipage_invoice,
            .pdf_path = "/tmp/zhtml2pdf-multipage.pdf",
            .expected_text = "Dokumentacja techniczna",
            .min_pages = 2,
        },
        .{
            .html = modern_invoice,
            .pdf_path = "/tmp/zhtml2pdf-modern.pdf",
            .expected_text = "30 073,50",
            .min_pages = 1,
        },
    };

    api.init_zhtml2pdf();
    defer api.deinit_zhtml2pdf();

    for (cases) |case| {
        std.debug.print("integration: rendering {s}\n", .{case.pdf_path});
        try file_io.writeFileAbsolute(input_path, case.html);
        defer file_io.deleteFileAbsolute(input_path) catch {};

        reportProgress("starting invoice HTML-to-PDF conversion");
        api.zhtml2pdf(input_uri, null, null);
        reportProgress("invoice HTML-to-PDF conversion returned");
        const encoded_size = api.zhtml2pdf_base64_content_size();
        try std.testing.expect(encoded_size > 1_000);

        const encoded_ptr = api.zhtml2pdf_base64_content() orelse return error.MissingPdfContent;
        const encoded = encoded_ptr[0..@intCast(encoded_size)];
        const decoded_size = try std.base64.standard.Decoder.calcSizeForSlice(encoded);
        const decoded = try std.testing.allocator.alloc(u8, decoded_size);
        try std.base64.standard.Decoder.decode(decoded, encoded);
        try file_io.writeFileAbsolute(case.pdf_path, decoded);
        std.testing.allocator.free(decoded);
        api.zhtml2pdf_base64_content_free();
        const preview_path = try std.fmt.allocPrint(
            std.testing.allocator,
            "{s}-preview",
            .{case.pdf_path[0 .. case.pdf_path.len - 4]},
        );
        defer std.testing.allocator.free(preview_path);

        reportProgress("running pdfinfo");
        const info = try std.process.run(std.testing.allocator, std.testing.io, .{
            .argv = &.{ "pdfinfo", case.pdf_path },
        });
        reportProgress("pdfinfo returned");
        defer std.testing.allocator.free(info.stdout);
        defer std.testing.allocator.free(info.stderr);
        try std.testing.expect(info.term.success());
        const pages_line_start = std.mem.indexOf(u8, info.stdout, "Pages:") orelse
            return error.MissingPdfPageCount;
        const pages_after_label = info.stdout[pages_line_start + "Pages:".len ..];
        const pages_line_end = std.mem.indexOfScalar(u8, pages_after_label, '\n') orelse pages_after_label.len;
        const pages = try std.fmt.parseInt(
            usize,
            std.mem.trim(u8, pages_after_label[0..pages_line_end], " \t\r"),
            10,
        );
        try std.testing.expect(pages >= case.min_pages);

        reportProgress("running pdftotext");
        const text = try std.process.run(std.testing.allocator, std.testing.io, .{
            .argv = &.{ "pdftotext", case.pdf_path, "-" },
        });
        reportProgress("pdftotext returned");
        defer std.testing.allocator.free(text.stdout);
        defer std.testing.allocator.free(text.stderr);
        try std.testing.expect(text.term.success());
        try std.testing.expect(std.mem.indexOf(u8, text.stdout, case.expected_text) != null);
        try std.testing.expect(info.stdout.len < 32 * 1024);

        reportProgress("running pdftoppm");
        const preview = try std.process.run(std.testing.allocator, std.testing.io, .{
            .argv = &.{
                "pdftoppm",
                "-png",
                "-f",
                "1",
                "-singlefile",
                "-scale-to",
                "1400",
                case.pdf_path,
                preview_path,
            },
        });
        reportProgress("pdftoppm returned");
        defer std.testing.allocator.free(preview.stdout);
        defer std.testing.allocator.free(preview.stderr);
        try std.testing.expect(preview.term.success());
    }
}
