const std = @import("std");
const api = @import("zhtml2pdf");
const c = @import("c");
const file_io = api.file_io;

const input_path = "/tmp/zhtml2pdf-integration-input.html";
const input_uri = "file:///tmp/zhtml2pdf-integration-input.html";
const standard_invoice = @embedFile("fixtures/invoice-standard.html");
const multipage_invoice = @embedFile("fixtures/invoice-multipage.html");
const modern_invoice = @embedFile("fixtures/invoice-modern.html");
const PreviewBackend = enum { native, webkit };
const preview_root = "tests/previews/";
const native_preview_root = preview_root ++ "native/";
const webkit_preview_root = preview_root ++ "webkit/";
extern fn zhtml2pdf_test_options_from_c(html: [*]const u8, size: usize, output: [*:0]const u8) callconv(.c) c_int;
extern fn zhtml2pdf_test_pdf_features_from_c(html: [*]const u8, size: usize, output: [*:0]const u8) callconv(.c) c_int;
extern fn zhtml2pdf_test_production_from_c() callconv(.c) c_int;

const worker_policy: api.RenderPolicy = .{ .worker_path = "./zig-out/bin/zhtml2pdf" };

fn runTool(options: std.process.RunOptions) !std.process.RunResult {
    if (!@import("builtin").sanitize_thread)
        return std.process.run(std.testing.allocator, std.testing.io, options);
    var environment = try std.testing.environ.createMap(std.testing.allocator);
    defer environment.deinit();
    // PDF inspectors are not instrumented and cannot load our TSan-only libraries.
    _ = environment.swapRemove("LD_LIBRARY_PATH");
    var child_options = options;
    child_options.environ_map = &environment;
    const result = try std.process.run(std.testing.allocator, std.testing.io, child_options);
    if (!result.term.success())
        std.log.warn("tool {s} failed ({any}): {s}", .{ options.argv[0], result.term, result.stderr });
    return result;
}

fn supervised(html: []const u8, policy: api.RenderPolicy) !*api.RenderResult {
    var result: ?*api.RenderResult = null;
    const status = api.zhtml2pdf_render(null, html.ptr, html.len, null, null, &policy, &result);
    const value = result orelse {
        std.log.warn("supervised call returned {s} without a result", .{@tagName(status)});
        return error.MissingRenderResult;
    };
    errdefer api.zhtml2pdf_result_free(value);
    try std.testing.expectEqual(status, value.status);
    return value;
}

test "production worker returns independent PDFs and a real C ABI" {
    const first = try supervised(modern_invoice, worker_policy);
    defer api.zhtml2pdf_result_free(first);
    if (first.status != .ok) std.log.warn("worker status={s}, diagnostic={s}", .{ @tagName(first.status), first.message });
    try std.testing.expectEqual(api.RenderStatus.ok, first.status);
    const second = try supervised("<p>IndependentResult</p>", worker_policy);
    defer api.zhtml2pdf_result_free(second);
    try std.testing.expectEqual(api.RenderStatus.ok, second.status);
    try std.testing.expect(first.pdf.ptr != second.pdf.ptr);
    try std.testing.expect(std.mem.startsWith(u8, first.pdf, "%PDF-"));
    try std.testing.expect(first.peak_rss_bytes > 0);
    try std.testing.expectEqual(@as(c_int, 1), zhtml2pdf_test_production_from_c());
    var unsafe_policy = worker_policy;
    unsafe_policy.require_sandbox = 0;
    var rejected: ?*api.RenderResult = null;
    defer api.zhtml2pdf_result_free(rejected);
    try std.testing.expectEqual(api.RenderStatus.invalid_request, api.zhtml2pdf_render(null, "NoBypass", 8, null, null, &unsafe_policy, &rejected));
    try std.testing.expect(rejected == null);
    const options: api.FastRendererOptions = .{ .pdf_version = .v2_0, .title = "Supervised encrypted output" };
    const features: api.PdfFeatures = .{
        .encryption = .aes_256,
        .user_password = "test-only-reader",
        .owner_password = "test-only-owner",
        .object_streams = .generate,
    };
    var encrypted: ?*api.RenderResult = null;
    try std.testing.expectEqual(api.RenderStatus.ok, api.zhtml2pdf_render(null, "EncryptedIPC", 12, &options, &features, &worker_policy, &encrypted));
    const value = encrypted orelse return error.MissingRenderResult;
    defer api.zhtml2pdf_result_free(value);
    const job = try api.maestro.Job.init(std.testing.allocator);
    defer job.deinit();
    const path = try job.path("output.pdf");
    defer std.testing.allocator.free(path);
    try file_io.writeFileAbsolute(path, value.pdf);
    const decrypted = try runTool(.{
        .argv = &.{ "pdftotext", "-upw", "test-only-reader", path, "-" },
    });
    defer std.testing.allocator.free(decrypted.stdout);
    defer std.testing.allocator.free(decrypted.stderr);
    try std.testing.expect(decrypted.term.success());
    try std.testing.expect(std.mem.indexOf(u8, decrypted.stdout, "EncryptedIPC") != null);
    const info = try runTool(.{
        .argv = &.{ "pdfinfo", "-upw", "test-only-reader", path },
    });
    defer std.testing.allocator.free(info.stdout);
    defer std.testing.allocator.free(info.stderr);
    try std.testing.expect(info.term.success());
    try std.testing.expect(std.mem.indexOf(u8, info.stdout, "Supervised encrypted output") != null);
    try std.testing.expect(std.mem.indexOf(u8, info.stdout, "algorithm:AES-256") != null);
}

test "production worker enforces page node depth and output budgets with recovery" {
    inline for (.{
        .{ .max_pages = 1 }, .{ .max_nodes = 2 }, .{ .max_depth = 1 }, .{ .max_output_bytes = 1024 },
    }) |limits| {
        var policy = worker_policy;
        inline for (@typeInfo(@TypeOf(limits)).@"struct".field_names) |name| @field(policy, name) = @field(limits, name);
        const result = try supervised("<html><body><div><p>FirstPage</p></div><div style='break-before:page'>SecondPage</div></body></html>", policy);
        defer api.zhtml2pdf_result_free(result);
        try std.testing.expectEqual(api.RenderStatus.resource_limit, result.status);
        try std.testing.expectEqual(@as(usize, 0), result.pdf.len);
    }
    const result = try supervised("<p>BudgetRecovery</p>", worker_policy);
    defer api.zhtml2pdf_result_free(result);
    try std.testing.expectEqual(api.RenderStatus.ok, result.status);
}

test "production worker reports omitted CSS and rejects it in strict mode" {
    const html = "<style>p { transform:rotate(30deg); position:absolute; }</style><p>Visible</p>";
    const warning = try supervised(html, worker_policy);
    defer api.zhtml2pdf_result_free(warning);
    try std.testing.expectEqual(api.RenderStatus.ok, warning.status);
    try std.testing.expect(std.mem.indexOf(u8, warning.message, "transform") != null);
    var strict = worker_policy;
    strict.strict_css = 1;
    const rejected = try supervised(html, strict);
    defer api.zhtml2pdf_result_free(rejected);
    try std.testing.expectEqual(api.RenderStatus.unsupported, rejected.status);
    const supported = try supervised(modern_invoice, strict);
    defer api.zhtml2pdf_result_free(supported);
    try std.testing.expectEqual(api.RenderStatus.ok, supported.status);
}

test "production worker supervises hard deadlines cancellation and missing executables" {
    const job = try api.maestro.Job.init(std.testing.allocator);
    defer job.deinit();
    const script = try job.path("slow.sh");
    defer std.testing.allocator.free(script);
    defer file_io.deleteFileAbsolute(script) catch {};
    try file_io.writeFileAbsolute(script, "#!/bin/sh\nexec /bin/sleep 5\n");
    try std.testing.expectEqual(@as(c_int, 0), c.chmod(script, 0o700));
    var policy = worker_policy;
    policy.worker_path = script.ptr;
    policy.timeout_ms = 30;
    const result = try supervised("<p>Timeout</p>", policy);
    defer api.zhtml2pdf_result_free(result);
    try std.testing.expectEqual(api.RenderStatus.timeout, result.status);
    try std.testing.expect(result.duration_ms < 1500);
    const task = api.zhtml2pdf_task_create() orelse return error.TaskAllocationFailed;
    defer _ = api.zhtml2pdf_task_free(task);
    policy.timeout_ms = 3000;
    const Caller = struct {
        fn run(handle: *api.RenderTask, settings: *const api.RenderPolicy, status: *api.RenderStatus, output: *?*api.RenderResult) void {
            status.* = api.zhtml2pdf_render(handle, "ActiveCancel", 12, null, null, settings, output);
        }
    };
    var active_status: api.RenderStatus = .internal_error;
    var active_result: ?*api.RenderResult = null;
    defer api.zhtml2pdf_result_free(active_result);
    const thread = try std.Thread.spawn(.{}, Caller.run, .{ task, &policy, &active_status, &active_result });
    var joined = false;
    defer if (!joined) {
        _ = api.zhtml2pdf_task_cancel(task);
        thread.join();
    };
    const start = std.Io.Clock.awake.now(std.testing.io);
    while (!task.in_use.load(.acquire)) {
        if (start.durationTo(std.Io.Clock.awake.now(std.testing.io)).toMilliseconds() > 1500) return error.TaskStartTimeout;
        try std.Io.sleep(std.testing.io, .fromMilliseconds(2), .awake);
    }
    try std.Io.sleep(std.testing.io, .fromMilliseconds(100), .awake);
    try std.testing.expectEqual(api.RenderStatus.busy, api.zhtml2pdf_task_free(task));
    try std.testing.expectEqual(api.RenderStatus.ok, api.zhtml2pdf_task_cancel(task));
    thread.join();
    joined = true;
    try std.testing.expectEqual(api.RenderStatus.cancelled, active_status);
    try std.testing.expect((active_result orelse return error.MissingRenderResult).duration_ms < 1500);
    try std.testing.expectEqual(api.RenderStatus.ok, api.zhtml2pdf_task_cancel(task));
    policy.timeout_ms = 1000;
    var cancelled: ?*api.RenderResult = null;
    try std.testing.expectEqual(api.RenderStatus.cancelled, api.zhtml2pdf_render(task, "Cancelled", 9, null, null, &policy, &cancelled));
    defer api.zhtml2pdf_result_free(cancelled);
    policy.worker_path = "/missing/zhtml2pdf";
    const missing = try supervised("<p>MissingWorker</p>", policy);
    defer api.zhtml2pdf_result_free(missing);
    try std.testing.expectEqual(api.RenderStatus.worker_failed, missing.status);
}

test "production worker sandbox blocks reads writes truncation network and process creation" {
    const allowed = try api.maestro.Job.init(std.testing.allocator);
    defer allowed.deinit();
    const outside = try api.maestro.Job.init(std.testing.allocator);
    defer outside.deinit();
    const path = try outside.path("sentinel");
    defer std.testing.allocator.free(path);
    defer file_io.deleteFileAbsolute(path) catch {};
    try file_io.writeFileAbsolute(path, "must remain unchanged");
    const probe = try runTool(.{
        .argv = &.{ "./zig-out/bin/zhtml2pdf-security-probe", allowed.directory, path },
    });
    defer std.testing.allocator.free(probe.stdout);
    defer std.testing.allocator.free(probe.stderr);
    if (!probe.term.success()) std.log.warn("sandbox probe: {t}; {s}", .{ probe.term, probe.stderr });
    try std.testing.expect(probe.term.success());
    const contents = try file_io.readFileAlloc(std.testing.allocator, path, 1024);
    defer std.testing.allocator.free(contents);
    try std.testing.expectEqualStrings("must remain unchanged", contents);
}

test "production worker renders Unicode fallback RTL and uppercase and rejects missing glyphs" {
    var policy = worker_policy;
    policy.strict_fonts = 1;
    const report = try supervised(@embedFile("fixtures/unicode-report.html"), policy);
    defer api.zhtml2pdf_result_free(report);
    if (report.status != .ok) std.log.warn("Unicode report: {s}: {s}", .{ @tagName(report.status), report.message });
    try std.testing.expectEqual(api.RenderStatus.ok, report.status);
    try std.testing.expect(std.mem.indexOf(u8, report.message, "missing_glyphs=0") != null);
    try writePdfPreview(report.pdf, "preview-production-unicode.pdf", .native);
    const bbox = try pdfBbox(native_preview_root ++ "preview-production-unicode.pdf");
    defer std.testing.allocator.free(bbox);
    _ = try pdfWord(bbox, "UNICODE-END");
    _ = try pdfWord(bbox, "STRASSE");
    _ = try pdfWord(bbox, "ΑΒΓ");
    const missing = try supervised("<p>\xf4\x8f\xbf\xbf</p>", policy);
    defer api.zhtml2pdf_result_free(missing);
    try std.testing.expectEqual(api.RenderStatus.unsupported, missing.status);
    const direction = try supervised("<p style='width:200pt;direction:ltr'>LTRAnchor</p><p style='width:200pt;direction:rtl'>RTLAnchor</p>", policy);
    defer api.zhtml2pdf_result_free(direction);
    try std.testing.expectEqual(api.RenderStatus.ok, direction.status);
    try file_io.writeFileAbsolute("/tmp/zhtml2pdf-direction.pdf", direction.pdf);
    defer file_io.deleteFileAbsolute("/tmp/zhtml2pdf-direction.pdf") catch {};
    const coordinates = try pdfBbox("/tmp/zhtml2pdf-direction.pdf");
    defer std.testing.allocator.free(coordinates);
    const left = try pdfWord(coordinates, "LTRAnchor");
    const right = try pdfWord(coordinates, "RTLAnchor");
    try std.testing.expect(right.x > left.x + 100);
}

test "production worker rejects excess parallel work and exposes metrics" {
    const job = try api.maestro.Job.init(std.testing.allocator);
    defer job.deinit();
    const script = try job.path("slow.sh");
    defer std.testing.allocator.free(script);
    defer file_io.deleteFileAbsolute(script) catch {};
    try file_io.writeFileAbsolute(script, "#!/bin/sh\nexec /bin/sleep 5\n");
    try std.testing.expectEqual(@as(c_int, 0), c.chmod(script, 0o700));
    var policy = worker_policy;
    policy.worker_path = script.ptr;
    policy.timeout_ms = 1000;
    const before = api.maestro.stats();
    var statuses: [4]api.RenderStatus = @splat(.internal_error);
    const Caller = struct {
        fn run(settings: *const api.RenderPolicy, status: *api.RenderStatus) void {
            var output: ?*api.RenderResult = null;
            status.* = api.zhtml2pdf_render(null, "Parallel", 8, null, null, settings, &output);
            api.zhtml2pdf_result_free(output);
        }
    };
    var threads: [4]std.Thread = undefined;
    var spawned: usize = 0;
    defer for (threads[0..spawned]) |thread| thread.join();
    for (&statuses, &threads) |*status, *thread| {
        thread.* = try std.Thread.spawn(.{}, Caller.run, .{ &policy, status });
        spawned += 1;
    }
    const start = std.Io.Clock.awake.now(std.testing.io);
    while (api.maestro.stats().active_workers < 4) {
        if (start.durationTo(std.Io.Clock.awake.now(std.testing.io)).toMilliseconds() > 500) return error.WorkersDidNotStart;
        try std.Io.sleep(std.testing.io, .fromMilliseconds(2), .awake);
    }
    const rejected = try supervised("<p>QueueOverflow</p>", policy);
    defer api.zhtml2pdf_result_free(rejected);
    try std.testing.expectEqual(api.RenderStatus.busy, rejected.status);
    for (threads[0..spawned]) |thread| thread.join();
    spawned = 0;
    for (statuses) |status| try std.testing.expectEqual(api.RenderStatus.timeout, status);
    const after = api.maestro.stats();
    try std.testing.expectEqual(@as(usize, 0), after.active_workers);
    try std.testing.expectEqual(before.rejected_busy + 1, after.rejected_busy);
    try std.testing.expectEqual(before.timeouts + 4, after.timeouts);
}

fn reportProgress(comptime message: []const u8) void {
    std.log.debug(message, .{});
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

fn renderFastPdf(html: []const u8, css: ?[*:0]const u8) ![]u8 {
    return renderFastPdfAt(html, input_path, css);
}

fn renderFastPdfAt(html: []const u8, path: []const u8, css: ?[*:0]const u8) ![]u8 {
    try file_io.writeFileAbsolute(path, html);
    defer file_io.deleteFileAbsolute(path) catch {};
    const terminated = try std.fmt.allocPrintSentinel(std.testing.allocator, "{s}", .{path}, 0);
    defer std.testing.allocator.free(terminated);
    const uri = c.g_filename_to_uri(terminated, null, null) orelse return error.InvalidInputPath;
    defer c.g_free(uri);
    api.renderTrustedForTesting(uri, css);
    return takePdf();
}

fn renderFastPdfWithOptions(html: []const u8, options: ?*const api.FastRendererOptions) ![]u8 {
    try file_io.writeFileAbsolute(input_path, html);
    defer file_io.deleteFileAbsolute(input_path) catch {};
    api.renderTrustedWithOptionsForTesting(input_uri, options);
    return takePdf();
}

fn renderFastPdfWithFeatures(html: []const u8, options: *const api.FastRendererOptions, features: *const api.PdfFeatures) ![]u8 {
    try file_io.writeFileAbsolute(input_path, html);
    defer file_io.deleteFileAbsolute(input_path) catch {};
    api.renderTrustedWithPdfFeaturesForTesting(input_uri, options, features);
    return takePdf();
}

fn takePdf() ![]u8 {
    defer api.zhtml2pdf_base64_content_free();

    const encoded_size = api.zhtml2pdf_base64_content_size();
    if (encoded_size <= 4) return error.RendererReturnedNoContent;
    const encoded_ptr = api.zhtml2pdf_base64_content() orelse
        return error.MissingPdfContent;
    const encoded = encoded_ptr[0..@intCast(encoded_size)];
    const decoded_size = try std.base64.standard.Decoder.calcSizeForSlice(encoded);
    const decoded = try std.testing.allocator.alloc(u8, decoded_size);
    errdefer std.testing.allocator.free(decoded);
    try std.base64.standard.Decoder.decode(decoded, encoded);
    if (decoded.len < 5 or !std.mem.eql(u8, decoded[0..5], "%PDF-")) {
        return error.InvalidPdfContent;
    }

    return decoded;
}

fn renderFastPreview(html: []const u8, output_name: []const u8) !void {
    const decoded = try renderFastPdf(html, null);
    defer std.testing.allocator.free(decoded);
    try writePdfPreview(decoded, output_name, .native);
}

fn writePdfPreview(decoded: []const u8, output_name: []const u8, backend: PreviewBackend) !void {
    const cwd = try std.process.currentPathAlloc(std.testing.io, std.testing.allocator);
    defer std.testing.allocator.free(cwd);
    const output_path = try std.fs.path.join(std.testing.allocator, &.{
        cwd,
        "tests",
        "previews",
        @tagName(backend),
        output_name,
    });
    defer std.testing.allocator.free(output_path);
    try std.Io.Dir.cwd().createDirPath(std.testing.io, std.fs.path.dirname(output_path).?);
    try file_io.writeFileAbsolute(output_path, decoded);
}

const PdfWord = struct { x: f64, y: f64, width: f64, height: f64 };

fn pdfWord(xml: []const u8, expected: []const u8) !PdfWord {
    var cursor: usize = 0;
    while (std.mem.indexOfPos(u8, xml, cursor, "<word ")) |start| {
        const open = std.mem.indexOfScalarPos(u8, xml, start, '>') orelse return error.InvalidPdfBbox;
        const close = std.mem.indexOfPos(u8, xml, open, "</word>") orelse return error.InvalidPdfBbox;
        cursor = close + "</word>".len;
        if (!std.mem.eql(u8, xml[open + 1 .. close], expected)) continue;
        const attributes = xml[start..open];
        const x = try bboxAttribute(attributes, "xMin");
        const y = try bboxAttribute(attributes, "yMin");
        return .{
            .x = x,
            .y = y,
            .width = try bboxAttribute(attributes, "xMax") - x,
            .height = try bboxAttribute(attributes, "yMax") - y,
        };
    }
    std.log.warn("missing PDF word: {s}; bbox excerpt: {s}", .{ expected, xml[0..@min(xml.len, 2000)] });
    return error.MissingPdfWord;
}

fn bboxAttribute(attributes: []const u8, comptime name: []const u8) !f64 {
    const start = (std.mem.indexOf(u8, attributes, name ++ "=\"") orelse return error.InvalidPdfBbox) + name.len + 2;
    const end = std.mem.indexOfScalarPos(u8, attributes, start, '"') orelse return error.InvalidPdfBbox;
    return std.fmt.parseFloat(f64, attributes[start..end]);
}

fn pdfBbox(path: []const u8) ![]u8 {
    const result = try runTool(.{
        .argv = &.{ "pdftotext", "-bbox", path, "-" },
    });
    defer std.testing.allocator.free(result.stderr);
    errdefer std.testing.allocator.free(result.stdout);
    try std.testing.expect(result.term.success());
    return result.stdout;
}

fn pdfInfoField(info: []const u8, comptime name: []const u8) ![]const u8 {
    var lines = std.mem.splitScalar(u8, info, '\n');
    while (lines.next()) |line| {
        if (std.mem.startsWith(u8, line, name ++ ":")) return std.mem.trim(u8, line[name.len + 1 ..], " \t\r");
    }
    return error.MissingPdfMetadata;
}

fn expectPdfColor(path: []const u8, x: f64, y: f64, color: [3]u8) !void {
    return expectPdfPageColor(path, 1, x, y, color);
}

fn expectPdfPageColor(path: []const u8, page: usize, x: f64, y: f64, color: [3]u8) !void {
    const page_number = try std.fmt.allocPrint(std.testing.allocator, "{d}", .{page});
    defer std.testing.allocator.free(page_number);
    const result = try runTool(.{
        .argv = &.{ "pdftoppm", "-r", "72", "-f", page_number, "-singlefile", path },
    });
    defer std.testing.allocator.free(result.stdout);
    defer std.testing.allocator.free(result.stderr);
    try std.testing.expect(result.term.success());
    var header = std.mem.tokenizeAny(u8, result.stdout, " \t\r\n");
    try std.testing.expectEqualStrings("P6", header.next() orelse return error.InvalidPpm);
    const width = try std.fmt.parseInt(usize, header.next() orelse return error.InvalidPpm, 10);
    const height = try std.fmt.parseInt(usize, header.next() orelse return error.InvalidPpm, 10);
    try std.testing.expectEqualStrings("255", header.next() orelse return error.InvalidPpm);
    const offset = header.index + 1;
    const pixel_x: usize = @intFromFloat(x);
    const pixel_y: usize = @intFromFloat(y);
    try std.testing.expect(pixel_x < width and pixel_y < height);
    const pixel = offset + (pixel_y * width + pixel_x) * 3;
    try std.testing.expect(pixel + 3 <= result.stdout.len);
    for (color, result.stdout[pixel .. pixel + 3]) |expected, actual| {
        try std.testing.expect(@abs(@as(i16, expected) - actual) <= 2);
    }
}

const variant_path = "/tmp/zhtml2pdf-fast-variant.pdf";

test "fast renderer options preserve legacy defaults and CSS page settings" {
    defer file_io.deleteFileAbsolute(variant_path) catch {};
    const html = try variantDocument("@page {size:Letter landscape;margin:15mm;}", "<div>Defaults</div><p>Unchanged</p>");
    defer std.testing.allocator.free(html);
    const legacy = try renderFastPdf(html, null);
    defer std.testing.allocator.free(legacy);
    try file_io.writeFileAbsolute(variant_path, legacy);
    const reference = try pdfBbox(variant_path);
    defer std.testing.allocator.free(reference);
    var defaults: api.FastRendererOptions = undefined;
    api.zhtml2pdf_pdf_options_init(&defaults);
    for ([_]?*const api.FastRendererOptions{ null, &defaults }) |options| {
        const pdf = try renderFastPdfWithOptions(html, options);
        defer std.testing.allocator.free(pdf);
        try file_io.writeFileAbsolute(variant_path, pdf);
        const bbox = try pdfBbox(variant_path);
        defer std.testing.allocator.free(bbox);
        const page = bbox[(std.mem.indexOf(u8, bbox, "<page ") orelse return error.InvalidPdfBbox)..];
        try std.testing.expectApproxEqAbs(792, try bboxAttribute(page, "width"), 0.1);
        try std.testing.expectApproxEqAbs(612, try bboxAttribute(page, "height"), 0.1);
        for ([_][]const u8{ "Defaults", "Unchanged" }) |label| {
            const before = try pdfWord(reference, label);
            const after = try pdfWord(bbox, label);
            try std.testing.expectApproxEqAbs(before.x, after.x, 0.001);
            try std.testing.expectApproxEqAbs(before.y, after.y, 0.001);
            try std.testing.expectApproxEqAbs(before.width, after.width, 0.001);
            try std.testing.expectApproxEqAbs(before.height, after.height, 0.001);
        }
    }
}

test "fast renderer options configure page geometry typography colors and metadata" {
    defer file_io.deleteFileAbsolute(variant_path) catch {};
    const html = "<html><head><meta charset=\"utf-8\"><title>Original</title><style>@page {size:A5;margin:1mm;} body {margin:0;}</style></head><body><div>Marker<br>Second</div><div style=\"page-break-before:always\">Third</div></body></html>";
    const options: api.FastRendererOptions = .{
        .paper = .letter,
        .orientation = .landscape,
        .margin_top_mm = 14,
        .margin_right_mm = 12,
        .margin_bottom_mm = 12,
        .margin_left_mm = 20,
        .font_family = "DejaVu Sans",
        .font_size_pt = 18,
        .line_height = 1.5,
        .text_color = .{ 17.0 / 255.0, 34.0 / 255.0, 51.0 / 255.0, 1 },
        .page_background = .{ 240.0 / 255.0, 241.0 / 255.0, 242.0 / 255.0, 1 },
        .print_backgrounds = 0,
        .css_override = "div {padding:4pt;background:red;}",
        .title = "Configured PDF",
        .author = "Zespół raportowy",
        .subject = "Options regression",
        .keywords = "PDF, native, options",
        .creator = "Document service",
        .creation_date = "2020-01-02T04:04:05+01:00",
        .modification_date = "2020-01-03T03:04:05Z",
        .pdf_version = .v1_4,
    };
    const pdf = try renderFastPdfWithOptions(html, &options);
    defer std.testing.allocator.free(pdf);
    try std.testing.expect(std.mem.startsWith(u8, pdf, "%PDF-1.4"));
    try file_io.writeFileAbsolute(variant_path, pdf);
    const bbox = try pdfBbox(variant_path);
    defer std.testing.allocator.free(bbox);
    try std.testing.expectEqual(@as(usize, 2), std.mem.count(u8, bbox, "<page "));
    const page = bbox[(std.mem.indexOf(u8, bbox, "<page ") orelse return error.InvalidPdfBbox)..];
    try std.testing.expectApproxEqAbs(792, try bboxAttribute(page, "width"), 0.1);
    try std.testing.expectApproxEqAbs(612, try bboxAttribute(page, "height"), 0.1);
    const marker = try pdfWord(bbox, "Marker");
    const second = try pdfWord(bbox, "Second");
    try std.testing.expectApproxEqAbs(20.0 * 72 / 25.4 + 4, marker.x, 0.1);
    try std.testing.expect(marker.y >= 14.0 * 72 / 25.4 + 4);
    try std.testing.expect(marker.y <= 14.0 * 72 / 25.4 + 8);
    try std.testing.expect(marker.height > 20);
    try std.testing.expectApproxEqAbs(27, second.y - marker.y, 0.1);
    try expectPdfColor(variant_path, marker.x + 3, marker.y + marker.height / 2, .{ 17, 34, 51 });
    try expectPdfColor(variant_path, marker.x + marker.width + 5, marker.y + marker.height / 2, .{ 240, 241, 242 });
    for (1..3) |index| try expectPdfPageColor(variant_path, index, 5, 5, .{ 240, 241, 242 });
    const info = try runTool(.{ .argv = &.{ "pdfinfo", "-rawdates", variant_path } });
    defer std.testing.allocator.free(info.stdout);
    defer std.testing.allocator.free(info.stderr);
    try std.testing.expect(info.term.success());
    const fields = [_][2][]const u8{
        .{ "Title", "Configured PDF" },
        .{ "Author", "Zespół raportowy" },
        .{ "Subject", "Options regression" },
        .{ "Keywords", "PDF, native, options" },
        .{ "Creator", "Document service" },
        .{ "Producer", "zhtml2pdf" },
    };
    for (fields) |field| {
        var lines = std.mem.splitScalar(u8, info.stdout, '\n');
        var found = false;
        while (lines.next()) |line| {
            if (std.mem.startsWith(u8, line, field[0]) and line.len > field[0].len and line[field[0].len] == ':') {
                try std.testing.expectEqualStrings(field[1], std.mem.trim(u8, line[field[0].len + 1 ..], " \t\r"));
                found = true;
            }
        }
        try std.testing.expect(found);
    }
    try std.testing.expectEqualStrings("20200102030405Z", try pdfInfoField(info.stdout, "CreationDate"));
    try std.testing.expectEqualStrings("20200103030405Z", try pdfInfoField(info.stdout, "ModDate"));
    const custom: api.FastRendererOptions = .{ .paper = .custom, .page_width_mm = 120, .page_height_mm = 180, .pdf_version = .v1_5 };
    const custom_pdf = try renderFastPdfWithOptions(html, &custom);
    defer std.testing.allocator.free(custom_pdf);
    try std.testing.expect(std.mem.startsWith(u8, custom_pdf, "%PDF-1.5"));
    try file_io.writeFileAbsolute(variant_path, custom_pdf);
    const custom_bbox = try pdfBbox(variant_path);
    defer std.testing.allocator.free(custom_bbox);
    const custom_page = custom_bbox[(std.mem.indexOf(u8, custom_bbox, "<page ") orelse return error.InvalidPdfBbox)..];
    try std.testing.expectApproxEqAbs(120.0 * 72 / 25.4, try bboxAttribute(custom_page, "width"), 0.1);
    try std.testing.expectApproxEqAbs(180.0 * 72 / 25.4, try bboxAttribute(custom_page, "height"), 0.1);
    const reset_info = try runTool(.{ .argv = &.{ "pdfinfo", variant_path } });
    defer std.testing.allocator.free(reset_info.stdout);
    defer std.testing.allocator.free(reset_info.stderr);
    try std.testing.expect(reset_info.term.success());
    try std.testing.expectEqualStrings("Original", try pdfInfoField(reset_info.stdout, "Title"));
    try std.testing.expect(std.mem.indexOf(u8, reset_info.stdout, "Author:") == null);
}

test "fast renderer options control stream compression linearization and dates" {
    defer file_io.deleteFileAbsolute(variant_path) catch {};
    const source = try dataImage("image/png", @embedFile("fixtures/document-logo.png"));
    defer std.testing.allocator.free(source);
    const html = try std.mem.concat(std.testing.allocator, u8, &.{ "<html><head><title>Compression</title></head><body><img width=\"80\" height=\"80\" src=\"", source, "\"><p>OutputOptions</p></body></html>" });
    defer std.testing.allocator.free(html);
    const compressed_options: api.FastRendererOptions = .{ .compression = .compress, .linearize = 1, .include_dates = 0 };
    const compressed = try renderFastPdfWithOptions(html, &compressed_options);
    defer std.testing.allocator.free(compressed);
    try std.testing.expect(std.mem.indexOf(u8, compressed[0..@min(compressed.len, 1024)], "/Linearized") != null);
    try file_io.writeFileAbsolute(variant_path, compressed);
    const info = try runTool(.{ .argv = &.{ "pdfinfo", variant_path } });
    defer std.testing.allocator.free(info.stdout);
    defer std.testing.allocator.free(info.stderr);
    try std.testing.expect(info.term.success());
    try std.testing.expectEqualStrings("yes", try pdfInfoField(info.stdout, "Optimized"));
    try std.testing.expect(std.mem.indexOf(u8, info.stdout, "CreationDate:") == null);
    try std.testing.expect(std.mem.indexOf(u8, info.stdout, "ModDate:") == null);
    const uncompressed_options: api.FastRendererOptions = .{ .compression = .uncompressed };
    const uncompressed = try renderFastPdfWithOptions(html, &uncompressed_options);
    defer std.testing.allocator.free(uncompressed);
    try std.testing.expect(uncompressed.len > compressed.len * 2);
    try file_io.writeFileAbsolute(variant_path, uncompressed);
    const bbox = try pdfBbox(variant_path);
    defer std.testing.allocator.free(bbox);
    _ = try pdfWord(bbox, "OutputOptions");
}

test "fast renderer options reject invalid configuration and enforce resource policies" {
    defer file_io.deleteFileAbsolute(input_path) catch {};
    const invalid = [_]api.FastRendererOptions{
        .{ .struct_size = 0 },                             .{ .abi_version = 99 },                            .{ .paper = @fromBackingInt(@intCast(99)) },                          .{ .orientation = @fromBackingInt(@intCast(99)) },
        .{ .pdf_version = @fromBackingInt(@intCast(99)) }, .{ .compression = @fromBackingInt(@intCast(99)) }, .{ .font_size_pt = std.math.nan(f64) },                               .{ .font_family = "" },
        .{ .font_size_pt = 0 },                            .{ .line_height = -1 },                            .{ .margin_left_mm = -2 },                                            .{ .page_width_mm = 0 },
        .{ .text_color = .{ 2, 0, 0, 1 } },                .{ .page_background = .{ 0, 0, 0, -1 } },          .{ .print_backgrounds = 2 },                                          .{ .max_image_pixels = 0 },
        .{ .max_input_bytes = 33 * 1024 * 1024 },          .{ .creation_date = "invalid-date" },              .{ .include_dates = 0, .modification_date = "2020-01-01T00:00:00Z" }, .{ .title = "\xff" },
        .{ .max_input_bytes = 1 },                         .{ .margin_left_mm = 300 },
    };
    for (invalid) |options| {
        try file_io.writeFileAbsolute(input_path, "<p>InvalidOptions</p>");
        api.renderTrustedWithOptionsForTesting(input_uri, &options);
        const size = api.zhtml2pdf_base64_content_size();
        api.zhtml2pdf_base64_content_free();
        try std.testing.expectEqual(@as(c_int, 0), size);
        const recovery = try renderFastPdfWithOptions("<p>Recovery</p>", null);
        std.testing.allocator.free(recovery);
    }
    const source = try dataImage("image/png", @embedFile("fixtures/document-logo.png"));
    defer std.testing.allocator.free(source);
    const image_html = try std.mem.concat(std.testing.allocator, u8, &.{ "<img src=\"", source, "\">" });
    defer std.testing.allocator.free(image_html);
    const image_bytes = @embedFile("fixtures/document-logo.png").len;
    for ([_]api.FastRendererOptions{ .{ .max_image_pixels = 25599 }, .{ .max_total_image_pixels = 25599 }, .{ .max_image_bytes = image_bytes }, .{ .max_total_image_bytes = image_bytes - 1 }, .{ .max_image_dimension = 159 }, .{ .allow_data_images = 0 } }) |options| {
        try file_io.writeFileAbsolute(input_path, image_html);
        api.renderTrustedWithOptionsForTesting(input_uri, &options);
        const size = api.zhtml2pdf_base64_content_size();
        api.zhtml2pdf_base64_content_free();
        try std.testing.expectEqual(@as(c_int, 0), size);
    }
    const embedded_only: api.FastRendererOptions = .{
        .allow_local_images = 0,
        .max_image_pixels = 25600,
        .max_total_image_pixels = 25600,
        .max_image_dimension = 160,
        .max_image_bytes = image_bytes + 1,
        .max_total_image_bytes = image_bytes,
    };
    const embedded_pdf = try renderFastPdfWithOptions(image_html, &embedded_only);
    std.testing.allocator.free(embedded_pdf);
    const local_path = "/tmp/zhtml2pdf-options-image.png";
    defer file_io.deleteFileAbsolute(local_path) catch {};
    try makeRaster(local_path, false);
    const local_html = "<img src=\"zhtml2pdf-options-image.png\">";
    const local_pdf = try renderFastPdfWithOptions(local_html, null);
    std.testing.allocator.free(local_pdf);
    try file_io.writeFileAbsolute(input_path, local_html);
    const no_local: api.FastRendererOptions = .{ .allow_local_images = 0 };
    api.renderTrustedWithOptionsForTesting(input_uri, &no_local);
    const size = api.zhtml2pdf_base64_content_size();
    api.zhtml2pdf_base64_content_free();
    try std.testing.expectEqual(@as(c_int, 0), size);
    const furniture = try variantDocument("header {position:fixed;top:-15pt;} footer {position:fixed;bottom:-15pt;}", "<header>FixedHeader</header><footer>FixedFooter</footer><div>Content</div>");
    defer std.testing.allocator.free(furniture);
    defer file_io.deleteFileAbsolute(variant_path) catch {};
    for ([_]c_uint{ 0, 1 }) |enabled| {
        const options: api.FastRendererOptions = .{ .print_fixed_elements = enabled };
        const pdf = try renderFastPdfWithOptions(furniture, &options);
        defer std.testing.allocator.free(pdf);
        try file_io.writeFileAbsolute(variant_path, pdf);
        const bbox = try pdfBbox(variant_path);
        defer std.testing.allocator.free(bbox);
        _ = try pdfWord(bbox, "Content");
        try std.testing.expectEqual(enabled != 0, std.mem.indexOf(u8, bbox, ">FixedHeader</word>") != null);
        try std.testing.expectEqual(enabled != 0, std.mem.indexOf(u8, bbox, ">FixedFooter</word>") != null);
    }
}

test "fast renderer options have a working public C struct ABI" {
    defer file_io.deleteFileAbsolute(variant_path) catch {};
    const html = "<html><head><title>Original</title></head><body>COptions</body></html>";
    try std.testing.expectEqual(@as(c_int, 1), zhtml2pdf_test_options_from_c(html, html.len, variant_path));
    const pdf = try file_io.readFileAlloc(std.testing.allocator, variant_path, 64 * 1024 * 1024);
    defer std.testing.allocator.free(pdf);
    try std.testing.expect(std.mem.startsWith(u8, pdf, "%PDF-1.4"));
    const bbox = try pdfBbox(variant_path);
    defer std.testing.allocator.free(bbox);
    const page = bbox[(std.mem.indexOf(u8, bbox, "<page ") orelse return error.InvalidPdfBbox)..];
    try std.testing.expectApproxEqAbs(180.0 * 72 / 25.4, try bboxAttribute(page, "width"), 0.1);
    try std.testing.expectApproxEqAbs(120.0 * 72 / 25.4, try bboxAttribute(page, "height"), 0.1);
    try std.testing.expect((try pdfWord(bbox, "COptions")).height > 20);
    const info = try runTool(.{ .argv = &.{ "pdfinfo", variant_path } });
    defer std.testing.allocator.free(info.stdout);
    defer std.testing.allocator.free(info.stderr);
    try std.testing.expect(info.term.success());
    try std.testing.expectEqualStrings("C ABI options", try pdfInfoField(info.stdout, "Title"));
    try std.testing.expectEqualStrings("Document service", try pdfInfoField(info.stdout, "Author"));
}

fn optionsShowcaseHtml(label: []const u8, logo: []const u8) ![]u8 {
    const labeled = try std.mem.replaceOwned(u8, std.testing.allocator, @embedFile("fixtures/pdf-options.html"), "{{VARIANT}}", label);
    defer std.testing.allocator.free(labeled);
    return std.mem.replaceOwned(u8, std.testing.allocator, labeled, "{{LOGO}}", logo);
}

test "fast renderer PDF features support versioned object and cross-reference streams" {
    const cases = [_]struct { slug: []const u8, version: api.fast_options.PdfVersion, text: []const u8 }{
        .{ .slug = "pdf14", .version = .v1_4, .text = "1.4" },
        .{ .slug = "pdf15", .version = .v1_5, .text = "1.5" },
        .{ .slug = "pdf16", .version = .v1_6, .text = "1.6" },
        .{ .slug = "pdf17", .version = .v1_7, .text = "1.7" },
        .{ .slug = "pdf20", .version = .v2_0, .text = "2.0" },
    };
    inline for (cases) |case| {
        const options: api.FastRendererOptions = .{ .pdf_version = case.version, .compression = .compress };
        const features: api.PdfFeatures = .{ .object_streams = if (case.version == .v1_4) .disable else .generate };
        const pdf = try renderFastPdfWithFeatures(modern_invoice, &options, &features);
        defer std.testing.allocator.free(pdf);
        try std.testing.expect(std.mem.startsWith(u8, pdf, "%PDF-" ++ case.text));
        try std.testing.expectEqual(case.version != .v1_4, std.mem.indexOf(u8, pdf, "/ObjStm") != null);
        try std.testing.expectEqual(case.version != .v1_4, std.mem.indexOf(u8, pdf, "/Type /XRef") != null);
        try writePdfPreview(pdf, "preview-features-" ++ case.slug ++ ".pdf", .native);
        const path = native_preview_root ++ "preview-features-" ++ case.slug ++ ".pdf";
        const bbox = try pdfBbox(path);
        defer std.testing.allocator.free(bbox);
        try std.testing.expectEqual(@as(usize, 1), std.mem.count(u8, bbox, "<page "));
        try expectWordsWithinPages(bbox);
        _ = try pdfWord(bbox, "FAKTURA");
        _ = try pdfWord(bbox, "Prosimy");
        try expectPdfColor(path, 20, 20, .{ 15, 118, 110 });
        const disabled: api.PdfFeatures = .{ .object_streams = .disable };
        const plain = try renderFastPdfWithFeatures(modern_invoice, &options, &disabled);
        defer std.testing.allocator.free(plain);
        try std.testing.expect(std.mem.indexOf(u8, plain, "/ObjStm") == null);
    }
    const automatic: api.FastRendererOptions = .{};
    const baseline = try renderFastPdfWithOptions(modern_invoice, &automatic);
    defer std.testing.allocator.free(baseline);
    const generate: api.PdfFeatures = .{ .object_streams = .generate };
    const pdf = try renderFastPdfWithFeatures(modern_invoice, &automatic, &generate);
    defer std.testing.allocator.free(pdf);
    try std.testing.expectEqualSlices(u8, baseline[0..8], pdf[0..8]);
    try std.testing.expect(std.mem.indexOf(u8, pdf, "/ObjStm") != null);
}

test "fast renderer PDF features encrypt with AES-256 R6 and enforce version and permissions" {
    inline for (.{ .{ "pdf17-aes256", api.fast_options.PdfVersion.v1_7 }, .{ "pdf20-aes256", api.fast_options.PdfVersion.v2_0 }, .{ "auto-aes256", api.fast_options.PdfVersion.auto } }) |case| {
        const options: api.FastRendererOptions = .{ .pdf_version = case[1], .linearize = 1, .include_dates = 0 };
        const features: api.PdfFeatures = .{
            .object_streams = .generate,
            .encryption = .aes_256,
            .user_password = "test-only-reader",
            .owner_password = "test-only-owner",
            .allow_copy = 0,
            .allow_modify = 0,
            .printing = if (case[1] == .v1_7) .none else .low_resolution,
            .encrypt_metadata = if (case[1] == .v1_7) 1 else 0,
        };
        const pdf = try renderFastPdfWithFeatures(modern_invoice, &options, &features);
        defer std.testing.allocator.free(pdf);
        try writePdfPreview(pdf, "preview-features-" ++ case[0] ++ ".pdf", .native);
        const path = native_preview_root ++ "preview-features-" ++ case[0] ++ ".pdf";
        const blocked = try runTool(.{ .argv = &.{ "pdfinfo", "-upw", "incorrect-test-password", path } });
        defer std.testing.allocator.free(blocked.stdout);
        defer std.testing.allocator.free(blocked.stderr);
        try std.testing.expect(!blocked.term.success());
        const info = try runTool(.{ .argv = &.{ "pdfinfo", "-rawdates", "-upw", "test-only-reader", path } });
        defer std.testing.allocator.free(info.stdout);
        defer std.testing.allocator.free(info.stderr);
        try std.testing.expect(info.term.success());
        try std.testing.expectEqualStrings(if (case[1] == .v1_7) "1.7" else "2.0", try pdfInfoField(info.stdout, "PDF version"));
        try std.testing.expectEqualStrings("yes", try pdfInfoField(info.stdout, "Optimized"));
        const encrypted = try pdfInfoField(info.stdout, "Encrypted");
        for ([_][]const u8{ "yes", "copy:no", "change:no", "algorithm:AES-256" }) |field| try std.testing.expect(std.mem.indexOf(u8, encrypted, field) != null);
        try std.testing.expect(std.mem.indexOf(u8, encrypted, if (case[1] == .v1_7) "print:no" else "print:yes") != null);
        try std.testing.expect(std.mem.indexOf(u8, info.stdout, "CreationDate:") == null);
        try std.testing.expect(std.mem.indexOf(u8, info.stdout, "ModDate:") == null);
        var reader = c.qpdf_init();
        try std.testing.expect(reader != null);
        defer c.qpdf_cleanup(&reader);
        c.qpdf_silence_errors(reader);
        try std.testing.expectEqual(@as(c_int, 0), c.qpdf_read_memory(reader, "encrypted-test", @ptrCast(pdf.ptr), pdf.len, "test-only-reader"));
        const trailer = c.qpdf_get_trailer(reader);
        const encryption = c.qpdf_oh_get_key(reader, trailer, "/Encrypt");
        try std.testing.expectEqual(@as(c_longlong, 6), c.qpdf_oh_get_int_value(reader, c.qpdf_oh_get_key(reader, encryption, "/R")));
        try std.testing.expectEqual(@as(c_longlong, 256), c.qpdf_oh_get_int_value(reader, c.qpdf_oh_get_key(reader, encryption, "/Length")));
        const filters = c.qpdf_oh_get_key(reader, encryption, "/CF");
        const filter = c.qpdf_oh_get_key(reader, filters, "/StdCF");
        try std.testing.expectEqualStrings("/AESV3", std.mem.span(c.qpdf_oh_get_name(reader, c.qpdf_oh_get_key(reader, filter, "/CFM"))));
        if (features.encrypt_metadata == 0) {
            const metadata_flag = c.qpdf_oh_get_key(reader, encryption, "/EncryptMetadata");
            try std.testing.expect(c.qpdf_oh_is_bool(reader, metadata_flag) != 0);
            try std.testing.expectEqual(@as(c_int, 0), c.qpdf_oh_get_bool_value(reader, metadata_flag));
        }
        const permissions = c.qpdf_oh_get_int_value(reader, c.qpdf_oh_get_key(reader, encryption, "/P"));
        try std.testing.expectEqual(@as(c_longlong, 0), permissions & ((1 << 3) | (1 << 4) | (1 << 5) | (1 << 8) | (1 << 10) | (1 << 11)));
        try std.testing.expectEqual(case[1] != .v1_7, permissions & (1 << 2) != 0);
        if (case[1] == .v1_7) {
            const root = c.qpdf_oh_get_key(reader, trailer, "/Root");
            const extensions = c.qpdf_oh_get_key(reader, root, "/Extensions");
            const adobe = c.qpdf_oh_get_key(reader, extensions, "/ADBE");
            try std.testing.expectEqual(@as(c_longlong, 8), c.qpdf_oh_get_int_value(reader, c.qpdf_oh_get_key(reader, adobe, "/ExtensionLevel")));
        }
        try std.testing.expectEqual(@as(c_int, 0), c.qpdf_has_error(reader));
        const text = try runTool(.{ .argv = &.{ "pdftotext", "-opw", "test-only-owner", path, "-" } });
        defer std.testing.allocator.free(text.stdout);
        defer std.testing.allocator.free(text.stderr);
        try std.testing.expect(text.term.success());
        try std.testing.expect(std.mem.indexOf(u8, text.stdout, "FAKTURA") != null);
        try std.testing.expect(std.mem.indexOf(u8, text.stdout, "Prosimy") != null);
    }
    const password = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef" ++
        "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcde";
    try std.testing.expectEqual(@as(usize, 127), password.len);
    const options: api.FastRendererOptions = .{ .pdf_version = .v2_0 };
    const features: api.PdfFeatures = .{ .encryption = .aes_256, .user_password = password, .owner_password = "test-only-owner" };
    const pdf = try renderFastPdfWithFeatures("<p>PasswordBoundary</p>", &options, &features);
    defer std.testing.allocator.free(pdf);
    var reader = c.qpdf_init();
    try std.testing.expect(reader != null);
    defer c.qpdf_cleanup(&reader);
    c.qpdf_silence_errors(reader);
    try std.testing.expectEqual(@as(c_int, 0), c.qpdf_read_memory(reader, "password-boundary-test", @ptrCast(pdf.ptr), pdf.len, password));
}

test "fast renderer PDF features reject incompatible profiles and preserve the public C ABI" {
    const baseline = try renderFastPdfWithOptions("<p>FeatureRecovery</p>", null);
    defer std.testing.allocator.free(baseline);
    var initialized: api.PdfFeatures = undefined;
    api.zhtml2pdf_pdf_features_init(&initialized, @sizeOf(api.PdfFeatures));
    try std.testing.expectEqual(@as(usize, @sizeOf(api.PdfFeatures)), initialized.struct_size);
    initialized.struct_size = 123;
    api.zhtml2pdf_pdf_features_init(&initialized, 1);
    try std.testing.expectEqual(@as(usize, 123), initialized.struct_size);
    const invalid = [_]api.PdfFeatures{
        .{ .struct_size = 0 },
        .{ .abi_version = 99 },
        .{ .object_streams = @fromBackingInt(@intCast(99)) },
        .{ .encryption = @fromBackingInt(@intCast(99)) },
        .{ .printing = @fromBackingInt(@intCast(99)) },
        .{ .allow_copy = 2 },
        .{ .allow_copy = 0 },
        .{ .allow_modify = 0 },
        .{ .printing = .none },
        .{ .encrypt_metadata = 0 },
        .{ .user_password = "unused-test-password" },
        .{ .encryption = .aes_256 },
        .{ .encryption = .aes_256, .user_password = "", .owner_password = "test-owner" },
        .{ .encryption = .aes_256, .user_password = "same-test-password", .owner_password = "same-test-password" },
        .{ .encryption = .aes_256, .user_password = "\xff", .owner_password = "test-owner" },
        .{ .encryption = .aes_256, .user_password = "test\nreader", .owner_password = "test-owner" },
        .{ .encryption = .aes_256, .user_password = "test-\xc3\xa9", .owner_password = "test-owner" },
        .{ .encryption = .aes_256, .user_password = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef" ++ "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef", .owner_password = "test-owner" },
    };
    defer file_io.deleteFileAbsolute(input_path) catch {};
    try file_io.writeFileAbsolute(input_path, "<p>FeatureValidation</p>");
    for (invalid) |features| {
        api.renderTrustedWithPdfFeaturesForTesting(input_uri, null, &features);
        const size = api.zhtml2pdf_base64_content_size();
        api.zhtml2pdf_base64_content_free();
        try std.testing.expectEqual(@as(c_int, 0), size);
    }
    const aes: api.PdfFeatures = .{ .encryption = .aes_256, .user_password = "test-reader", .owner_password = "test-owner" };
    for ([_]api.fast_options.PdfVersion{ .v1_4, .v1_5, .v1_6 }) |version| {
        const options: api.FastRendererOptions = .{ .pdf_version = version };
        api.renderTrustedWithPdfFeaturesForTesting(input_uri, &options, &aes);
        const size = api.zhtml2pdf_base64_content_size();
        api.zhtml2pdf_base64_content_free();
        try std.testing.expectEqual(@as(c_int, 0), size);
    }
    const pdf14: api.FastRendererOptions = .{ .pdf_version = .v1_4 };
    const generate: api.PdfFeatures = .{ .object_streams = .generate };
    api.renderTrustedWithPdfFeaturesForTesting(input_uri, &pdf14, &generate);
    const size = api.zhtml2pdf_base64_content_size();
    api.zhtml2pdf_base64_content_free();
    try std.testing.expectEqual(@as(c_int, 0), size);
    defer file_io.deleteFileAbsolute(variant_path) catch {};
    const html = "<p>FeatureValidation</p>";
    try std.testing.expectEqual(@as(c_int, 1), zhtml2pdf_test_pdf_features_from_c(html, html.len, variant_path));
    const pdf = try file_io.readFileAlloc(std.testing.allocator, variant_path, 64 * 1024 * 1024);
    defer std.testing.allocator.free(pdf);
    try std.testing.expect(std.mem.startsWith(u8, pdf, "%PDF-2.0"));
    try std.testing.expect(std.mem.indexOf(u8, pdf, "/ObjStm") != null);
    const recovery = try renderFastPdfWithOptions("<p>FeatureRecovery</p>", null);
    defer std.testing.allocator.free(recovery);
    try std.testing.expectEqualSlices(u8, baseline[0..8], recovery[0..8]);
    try std.testing.expect(std.mem.indexOf(u8, recovery, "/Encrypt") == null);
}

fn renderOptionsPreview(html: []const u8, options: *const api.FastRendererOptions, comptime slug: []const u8) ![]u8 {
    const pdf = try renderFastPdfWithOptions(html, options);
    errdefer std.testing.allocator.free(pdf);
    try writePdfPreview(pdf, "preview-options-" ++ slug ++ ".pdf", .native);
    return pdf;
}

fn optionsPreviewBbox(comptime slug: []const u8) ![]u8 {
    const bbox = try pdfBbox(native_preview_root ++ "preview-options-" ++ slug ++ ".pdf");
    errdefer std.testing.allocator.free(bbox);
    try std.testing.expectEqual(@as(usize, 2), std.mem.count(u8, bbox, "<page "));
    for ([_][]const u8{ "Marker", "Typography", "SWATCH", "OPTIONS-SECOND", "OPTIONS-END" }) |word| _ = try pdfWord(bbox, word);
    try expectWordsWithinPages(bbox);
    return bbox;
}

const paper_preview_cases = [_]struct {
    slug: []const u8,
    width_mm: f64,
    height_mm: f64,
    left_mm: f64 = 12.7,
    top_mm: f64 = 12.7,
    options: api.FastRendererOptions,
}{
    .{ .slug = "paper-default", .width_mm = 210, .height_mm = 297, .options = .{} },
    .{ .slug = "paper-a4-portrait", .width_mm = 210, .height_mm = 297, .options = .{ .paper = .a4, .orientation = .portrait } },
    .{ .slug = "paper-a4-landscape", .width_mm = 297, .height_mm = 210, .options = .{ .paper = .a4, .orientation = .landscape } },
    .{ .slug = "paper-a5", .width_mm = 148, .height_mm = 210, .options = .{ .paper = .a5 } },
    .{ .slug = "paper-letter", .width_mm = 215.9, .height_mm = 279.4, .options = .{ .paper = .letter } },
    .{ .slug = "paper-legal", .width_mm = 215.9, .height_mm = 355.6, .options = .{ .paper = .legal } },
    .{ .slug = "paper-custom", .width_mm = 140, .height_mm = 210, .options = .{ .paper = .custom, .page_width_mm = 140, .page_height_mm = 210 } },
    .{ .slug = "margins-narrow", .width_mm = 210, .height_mm = 297, .left_mm = 6, .top_mm = 6, .options = .{ .margin_top_mm = 6, .margin_right_mm = 6, .margin_bottom_mm = 6, .margin_left_mm = 6 } },
    .{ .slug = "margins-wide-asymmetric", .width_mm = 210, .height_mm = 297, .left_mm = 30, .top_mm = 28, .options = .{ .margin_top_mm = 28, .margin_right_mm = 18, .margin_bottom_mm = 24, .margin_left_mm = 30 } },
};

test "fast renderer options previews compare paper orientation and margins" {
    const logo = try dataImage("image/png", @embedFile("fixtures/document-logo.png"));
    defer std.testing.allocator.free(logo);
    inline for (paper_preview_cases) |case| {
        const html = try optionsShowcaseHtml(case.slug, logo);
        defer std.testing.allocator.free(html);
        const pdf = try renderOptionsPreview(html, &case.options, case.slug);
        defer std.testing.allocator.free(pdf);
        const bbox = try optionsPreviewBbox(case.slug);
        defer std.testing.allocator.free(bbox);
        var cursor: usize = 0;
        while (std.mem.indexOfPos(u8, bbox, cursor, "<page ")) |start| {
            const end = std.mem.indexOfPos(u8, bbox, start, "</page>") orelse return error.InvalidPdfBbox;
            try std.testing.expectApproxEqAbs(case.width_mm * 72 / 25.4, try bboxAttribute(bbox[start..end], "width"), 0.1);
            try std.testing.expectApproxEqAbs(case.height_mm * 72 / 25.4, try bboxAttribute(bbox[start..end], "height"), 0.1);
            cursor = end + "</page>".len;
        }
        const marker = try pdfWord(bbox, "Marker");
        try std.testing.expectApproxEqAbs(case.left_mm * 72 / 25.4, marker.x, 0.1);
        try std.testing.expect(marker.y >= case.top_mm * 72 / 25.4);
        try std.testing.expect(marker.y < case.top_mm * 72 / 25.4 + 5);
    }
}

const font_preview_cases = [_]struct { slug: []const u8, options: api.FastRendererOptions }{
    .{ .slug = "font-serif", .options = .{ .font_family = "DejaVu Serif", .line_height = 1.2 } },
    .{ .slug = "font-sans", .options = .{ .font_family = "DejaVu Sans", .line_height = 1.2 } },
    .{ .slug = "font-monospace", .options = .{ .font_family = "DejaVu Sans Mono", .line_height = 1.2 } },
    .{ .slug = "font-large-spacious", .options = .{ .font_family = "DejaVu Sans", .font_size_pt = 18, .line_height = 1.8 } },
};

test "fast renderer options previews compare font families sizes and line spacing" {
    const logo = try dataImage("image/png", @embedFile("fixtures/document-logo.png"));
    defer std.testing.allocator.free(logo);
    inline for (font_preview_cases) |case| {
        const html = try optionsShowcaseHtml(case.slug, logo);
        defer std.testing.allocator.free(html);
        const pdf = try renderOptionsPreview(html, &case.options, case.slug);
        defer std.testing.allocator.free(pdf);
        const bbox = try optionsPreviewBbox(case.slug);
        defer std.testing.allocator.free(bbox);
        const first = try pdfWord(bbox, "LineOne");
        const second = try pdfWord(bbox, "LineTwo");
        try std.testing.expectApproxEqAbs(case.options.font_size_pt * case.options.line_height, second.y - first.y, 0.1);
        if (comptime std.mem.eql(u8, case.slug, "font-monospace")) {
            try std.testing.expectApproxEqAbs((try pdfWord(bbox, "iiii")).width, (try pdfWord(bbox, "WWWW")).width, 0.1);
        } else {
            try std.testing.expect((try pdfWord(bbox, "WWWW")).width > (try pdfWord(bbox, "iiii")).width * 2);
        }
        if (case.options.font_size_pt == 18) try std.testing.expect(first.height > 20);
    }
}

const color_preview_cases = [_]struct {
    slug: []const u8,
    page_color: [3]u8,
    swatch_color: [3]u8,
    options: api.FastRendererOptions,
}{
    .{ .slug = "color-cream", .page_color = .{ 240, 241, 242 }, .swatch_color = .{ 237, 247, 245 }, .options = .{ .page_background = .{ 240.0 / 255.0, 241.0 / 255.0, 242.0 / 255.0, 1 }, .text_color = .{ 0.07, 0.13, 0.2, 1 } } },
    .{ .slug = "color-no-css-backgrounds", .page_color = .{ 240, 241, 242 }, .swatch_color = .{ 240, 241, 242 }, .options = .{ .page_background = .{ 240.0 / 255.0, 241.0 / 255.0, 242.0 / 255.0, 1 }, .print_backgrounds = 0 } },
    .{ .slug = "color-alpha", .page_color = .{ 230, 230, 255 }, .swatch_color = .{ 237, 247, 245 }, .options = .{ .page_background = .{ 0, 0, 1, 0.1 }, .text_color = .{ 0, 0, 0.4, 0.7 } } },
    .{ .slug = "color-dark-override", .page_color = .{ 15, 26, 46 }, .swatch_color = .{ 38, 59, 82 }, .options = .{ .page_background = .{ 15.0 / 255.0, 26.0 / 255.0, 46.0 / 255.0, 1 }, .text_color = .{ 1, 1, 1, 1 }, .css_override = ".swatch, th {background:#263b52;} td {border-bottom:1pt solid #526579;} h1,h2 {color:#8fe0ce;}" } },
};

test "fast renderer options previews compare page colors alpha CSS backgrounds and overrides" {
    const logo = try dataImage("image/png", @embedFile("fixtures/document-logo.png"));
    defer std.testing.allocator.free(logo);
    inline for (color_preview_cases) |case| {
        const html = try optionsShowcaseHtml(case.slug, logo);
        defer std.testing.allocator.free(html);
        const pdf = try renderOptionsPreview(html, &case.options, case.slug);
        defer std.testing.allocator.free(pdf);
        const bbox = try optionsPreviewBbox(case.slug);
        defer std.testing.allocator.free(bbox);
        const path = native_preview_root ++ "preview-options-" ++ case.slug ++ ".pdf";
        for (1..3) |page| try expectPdfPageColor(path, page, 5, 5, case.page_color);
        const swatch = try pdfWord(bbox, "SWATCH");
        try expectPdfColor(path, swatch.x - 4, swatch.y + swatch.height / 2, case.swatch_color);
    }
}

const furniture_preview_cases = .{ .{ "furniture-on", @as(c_uint, 1) }, .{ "furniture-off", @as(c_uint, 0) } };

fn brandedPreviewHtml() ![]u8 {
    const logo = try dataImage("image/png", @embedFile("fixtures/document-logo.png"));
    defer std.testing.allocator.free(logo);
    const image = try std.fmt.allocPrint(std.testing.allocator, "src=\"{s}\"", .{logo});
    defer std.testing.allocator.free(image);
    return std.mem.replaceOwned(u8, std.testing.allocator, @embedFile("fixtures/branded-report.html"), "src=\"document-logo.png\"", image);
}

test "fast renderer options previews compare repeated PNG headers and footers enabled and disabled" {
    const html = try brandedPreviewHtml();
    defer std.testing.allocator.free(html);
    inline for (furniture_preview_cases) |case| {
        const options: api.FastRendererOptions = .{ .print_fixed_elements = case[1] };
        const pdf = try renderOptionsPreview(html, &options, case[0]);
        defer std.testing.allocator.free(pdf);
        const bbox = try pdfBbox(native_preview_root ++ "preview-options-" ++ case[0] ++ ".pdf");
        defer std.testing.allocator.free(bbox);
        try std.testing.expectEqual(@as(usize, 4), std.mem.count(u8, bbox, "<page "));
        try expectWordsWithinPages(bbox);
        var cursor: usize = 0;
        while (std.mem.indexOfPos(u8, bbox, cursor, "<page ")) |start| {
            const end = std.mem.indexOfPos(u8, bbox, start, "</page>") orelse return error.InvalidPdfBbox;
            const page = bbox[start..end];
            for ([_][]const u8{ ">BRANDED-HEADER</word>", ">BRANDED-FOOTER</word>", ">ZHTML2PDF</word>" }) |label| {
                try std.testing.expectEqual(@as(usize, case[1]), std.mem.count(u8, page, label));
            }
            cursor = end + "</page>".len;
        }
        for (1..37) |index| {
            const label = try std.fmt.allocPrint(std.testing.allocator, "WORK-{d:0>2}", .{index});
            defer std.testing.allocator.free(label);
            _ = try pdfWord(bbox, label);
        }
        _ = try pdfWord(bbox, "BRANDED-END");
    }
}

const output_preview_cases = [_]struct {
    slug: []const u8,
    options: api.FastRendererOptions,
    version: []const u8,
    optimized: []const u8,
}{
    .{ .slug = "output-compressed-pdf14", .version = "1.4", .optimized = "no", .options = .{ .pdf_version = .v1_4, .compression = .compress, .title = "Configured preview", .author = "Preview team", .subject = "Output settings", .keywords = "PDF, preview", .creator = "Document service", .creation_date = "2020-01-02T04:04:05+01:00", .modification_date = "2020-01-03T03:04:05Z" } },
    .{ .slug = "output-uncompressed-no-dates", .version = "1.5", .optimized = "no", .options = .{ .pdf_version = .v1_5, .compression = .uncompressed, .include_dates = 0 } },
    .{ .slug = "output-linearized-embedded-only", .version = "1.5", .optimized = "yes", .options = .{ .pdf_version = .v1_5, .compression = .compress, .linearize = 1, .allow_local_images = 0, .max_image_bytes = 4 * 1024, .max_total_image_bytes = 8 * 1024, .max_image_pixels = 25600, .max_total_image_pixels = 25600, .max_image_dimension = 240 } },
};

test "fast renderer options previews compare PDF encoding metadata and embedded image budgets" {
    const logo = try dataImage("image/png", @embedFile("fixtures/document-logo.png"));
    defer std.testing.allocator.free(logo);
    const html = try optionsShowcaseHtml("Output encoding comparison", logo);
    defer std.testing.allocator.free(html);
    var compressed_size: usize = 0;
    var reference_marker: ?PdfWord = null;
    inline for (output_preview_cases) |case| {
        const pdf = try renderOptionsPreview(html, &case.options, case.slug);
        defer std.testing.allocator.free(pdf);
        const bbox = try optionsPreviewBbox(case.slug);
        defer std.testing.allocator.free(bbox);
        const marker = try pdfWord(bbox, "Marker");
        if (reference_marker) |reference| {
            try std.testing.expectApproxEqAbs(reference.x, marker.x, 0.001);
            try std.testing.expectApproxEqAbs(reference.y, marker.y, 0.001);
            try std.testing.expectApproxEqAbs(reference.width, marker.width, 0.001);
            try std.testing.expectApproxEqAbs(reference.height, marker.height, 0.001);
        }
        reference_marker = marker;
        if (case.options.compression == .uncompressed) {
            try std.testing.expect(pdf.len > compressed_size * 2);
        } else if (case.options.linearize == 0) {
            compressed_size = pdf.len;
        }
        const info = try runTool(.{ .argv = &.{ "pdfinfo", "-rawdates", native_preview_root ++ "preview-options-" ++ case.slug ++ ".pdf" } });
        defer std.testing.allocator.free(info.stdout);
        defer std.testing.allocator.free(info.stderr);
        try std.testing.expect(info.term.success());
        try std.testing.expectEqualStrings(case.version, try pdfInfoField(info.stdout, "PDF version"));
        try std.testing.expectEqualStrings(case.optimized, try pdfInfoField(info.stdout, "Optimized"));
        try std.testing.expectEqualStrings("zhtml2pdf", try pdfInfoField(info.stdout, "Producer"));
        try std.testing.expectEqualStrings(if (case.options.title) |title| std.mem.span(title) else "Native PDF options showcase", try pdfInfoField(info.stdout, "Title"));
        if (case.options.include_dates == 0) {
            try std.testing.expect(std.mem.indexOf(u8, info.stdout, "CreationDate:") == null);
            try std.testing.expect(std.mem.indexOf(u8, info.stdout, "ModDate:") == null);
        } else if (case.options.creation_date != null) {
            try std.testing.expectEqualStrings("20200102030405Z", try pdfInfoField(info.stdout, "CreationDate"));
            try std.testing.expectEqualStrings("20200103030405Z", try pdfInfoField(info.stdout, "ModDate"));
            try std.testing.expectEqualStrings("Preview team", try pdfInfoField(info.stdout, "Author"));
            try std.testing.expectEqualStrings("Output settings", try pdfInfoField(info.stdout, "Subject"));
            try std.testing.expectEqualStrings("PDF, preview", try pdfInfoField(info.stdout, "Keywords"));
            try std.testing.expectEqualStrings("Document service", try pdfInfoField(info.stdout, "Creator"));
        }
    }
}

fn compareOptionsPreview(comptime slug: []const u8, options: api.FastRendererOptions, html: []const u8, branded: bool) ![]u8 {
    const native_pdf = try renderOptionsPreview(html, &options, slug);
    defer std.testing.allocator.free(native_pdf);
    const dimensions: [2]f64 = switch (options.paper) {
        .auto, .a4 => .{ 210, 297 },
        .a5 => .{ 148, 210 },
        .letter => .{ 215.9, 279.4 },
        .legal => .{ 215.9, 355.6 },
        .custom => .{ options.page_width_mm, options.page_height_mm },
        else => return error.InvalidPreviewPaper,
    };
    const landscape = options.orientation == .landscape or (options.paper == .custom and options.orientation == .auto and dimensions[0] > dimensions[1]);
    const orientation = if (landscape) "landscape" else "portrait";
    const paper = switch (options.paper) {
        .auto, .a4 => "A4",
        .a5 => "A5",
        .letter => "Letter",
        .legal => "Legal",
        .custom => "Custom",
        else => return error.InvalidPreviewPaper,
    };
    const margins: [4]f64 = .{
        if (options.margin_top_mm >= 0) options.margin_top_mm else if (branded) 32 else 12.7,
        if (options.margin_right_mm >= 0) options.margin_right_mm else if (branded) 16 else 12.7,
        if (options.margin_bottom_mm >= 0) options.margin_bottom_mm else if (branded) 24 else 12.7,
        if (options.margin_left_mm >= 0) options.margin_left_mm else if (branded) 16 else 12.7,
    };
    const settings = try std.fmt.allocPrintSentinel(std.testing.allocator, "[Page Setup]\nPPDName={s}\nDisplayName={s}\nWidth={d}\nHeight={d}\nMarginTop={d}\nMarginRight={d}\nMarginBottom={d}\nMarginLeft={d}\nOrientation={s}\n[Print Settings]\norientation={s}\nresolution=300\nresolution-x=300\nresolution-y=300\npaper-width={d}\npaper-height={d}\n", .{ paper, paper, dimensions[0], dimensions[1], margins[0], margins[1], margins[2], margins[3], orientation, orientation, dimensions[0], dimensions[1] }, 0);
    defer std.testing.allocator.free(settings);
    const line_height = if (options.line_height == 0) try std.testing.allocator.dupe(u8, "normal") else try std.fmt.allocPrint(std.testing.allocator, "{d}", .{options.line_height});
    defer std.testing.allocator.free(line_height);
    const css = try std.fmt.allocPrint(std.testing.allocator, "<style>html {{font-family:\"{s}\";font-size:{d}pt;line-height:{s};color:rgba({d},{d},{d},{d});background:rgba({d},{d},{d},{d});-webkit-print-color-adjust:exact;}} {s} {s} {s}</style></head>", .{
        if (options.font_family) |font| std.mem.span(font) else "serif",
        options.font_size_pt,
        line_height,
        options.text_color[0] * 255,
        options.text_color[1] * 255,
        options.text_color[2] * 255,
        options.text_color[3],
        options.page_background[0] * 255,
        options.page_background[1] * 255,
        options.page_background[2] * 255,
        options.page_background[3],
        if (options.css_override) |override| std.mem.span(override) else "",
        if (options.print_backgrounds == 0) ".swatch, th {background:none!important;}" else "",
        if (options.print_fixed_elements == 0) "header, footer {display:none!important;}" else "",
    });
    defer std.testing.allocator.free(css);
    const webkit_html = try std.mem.replaceOwned(u8, std.testing.allocator, html, "</head>", css);
    defer std.testing.allocator.free(webkit_html);
    try file_io.writeFileAbsolute(input_path, webkit_html);
    defer file_io.deleteFileAbsolute(input_path) catch {};
    api.zhtml2pdf(input_uri, settings, null);
    const webkit_pdf = try takePdf();
    defer std.testing.allocator.free(webkit_pdf);
    try writePdfPreview(webkit_pdf, "preview-options-" ++ slug ++ ".pdf", .webkit);
    const native_bbox = try pdfBbox(native_preview_root ++ "preview-options-" ++ slug ++ ".pdf");
    defer std.testing.allocator.free(native_bbox);
    const webkit_bbox = try pdfBbox(webkit_preview_root ++ "preview-options-" ++ slug ++ ".pdf");
    defer std.testing.allocator.free(webkit_bbox);
    try expectWordsWithinPages(native_bbox);
    try expectWordsWithinPages(webkit_bbox);
    const anchors: []const []const u8 = if (branded) &.{ "BRANDED-COVER", "WORK-01", "WORK-36", "BRANDED-END" } else &.{ "Marker", "Typography", "SWATCH", "OPTIONS-SECOND", "OPTIONS-END" };
    var position_delta: f64 = 0;
    var width_delta: f64 = 0;
    for (anchors) |anchor| {
        const native = try pdfWord(native_bbox, anchor);
        const webkit = try pdfWord(webkit_bbox, anchor);
        position_delta = @max(position_delta, @max(@abs(native.x - webkit.x), @abs(native.y - webkit.y)));
        width_delta = @max(width_delta, @abs(native.width - webkit.width));
    }
    if (branded) {
        for (1..37) |index| {
            const label = try std.fmt.allocPrint(std.testing.allocator, "WORK-{d:0>2}", .{index});
            defer std.testing.allocator.free(label);
            _ = try pdfWord(webkit_bbox, label);
        }
    }
    const native_page = native_bbox[(std.mem.indexOf(u8, native_bbox, "<page ") orelse return error.InvalidPdfBbox)..];
    const webkit_page = webkit_bbox[(std.mem.indexOf(u8, webkit_bbox, "<page ") orelse return error.InvalidPdfBbox)..];
    for ([_][]const u8{ "width", "height" }) |attribute| {
        const native = if (std.mem.eql(u8, attribute, "width")) try bboxAttribute(native_page, "width") else try bboxAttribute(native_page, "height");
        const webkit = if (std.mem.eql(u8, attribute, "width")) try bboxAttribute(webkit_page, "width") else try bboxAttribute(webkit_page, "height");
        try std.testing.expectApproxEqAbs(@round(native), webkit, 0.1);
    }
    const native_pages = std.mem.count(u8, native_bbox, "<page ");
    const webkit_pages = std.mem.count(u8, webkit_bbox, "<page ");
    const native_headers = std.mem.count(u8, native_bbox, ">BRANDED-HEADER</word>");
    const webkit_headers = std.mem.count(u8, webkit_bbox, ">BRANDED-HEADER</word>");
    std.log.debug("options comparison: {s}: pages {d}/{d}, anchor position delta {d:.2} pt, width delta {d:.2} pt, headers {d}/{d}", .{ slug, native_pages, webkit_pages, position_delta, width_delta, native_headers, webkit_headers });
    return std.fmt.allocPrint(std.testing.allocator, "<option value=\"{s}\" data-summary=\"Pages (native/WebKit): {d}/{d}. Maximum anchor position delta: {d:.2} pt; width delta: {d:.2} pt. Repeated headers: {d}/{d}.\">{s}</option>\n", .{ slug, native_pages, webkit_pages, position_delta, width_delta, native_headers, webkit_headers, slug });
}

test "compares options previews with WebKit and writes a visual comparison index" {
    api.init_zhtml2pdf();
    defer api.deinit_zhtml2pdf();
    const logo = try dataImage("image/png", @embedFile("fixtures/document-logo.png"));
    defer std.testing.allocator.free(logo);
    var entries: std.ArrayList(u8) = .empty;
    defer entries.deinit(std.testing.allocator);
    inline for (.{ paper_preview_cases, font_preview_cases, color_preview_cases, output_preview_cases }) |group| {
        inline for (group) |case| {
            const label = if (comptime std.mem.startsWith(u8, case.slug, "output-")) "Output encoding comparison" else case.slug;
            const html = try optionsShowcaseHtml(label, logo);
            defer std.testing.allocator.free(html);
            const entry = try compareOptionsPreview(case.slug, case.options, html, false);
            defer std.testing.allocator.free(entry);
            try entries.appendSlice(std.testing.allocator, entry);
        }
    }
    const branded = try brandedPreviewHtml();
    defer std.testing.allocator.free(branded);
    inline for (furniture_preview_cases) |case| {
        const entry = try compareOptionsPreview(case[0], .{ .print_fixed_elements = case[1] }, branded, true);
        defer std.testing.allocator.free(entry);
        try entries.appendSlice(std.testing.allocator, entry);
    }
    const index = try previewIndex(entries.items);
    defer std.testing.allocator.free(index);
    try file_io.writeFileAbsolute(preview_root ++ "index.html", index);
    try std.testing.expectEqual(@as(usize, 22) + language_fixtures.len, std.mem.count(u8, index, "<option "));
}

fn variantDocument(css: []const u8, body: []const u8) ![]u8 {
    return std.mem.concat(std.testing.allocator, u8, &.{
        "<!doctype html><html><head><meta charset=\"utf-8\"><style>@page { size: A4; margin: 18pt; } body { font: 12px \"DejaVu Sans\"; margin: 0; } ",
        css,
        "</style></head><body>",
        body,
        "</body></html>",
    });
}

fn renderVariant(html: []const u8, css: ?[*:0]const u8) ![]u8 {
    const pdf = try renderFastPdf(html, css);
    defer std.testing.allocator.free(pdf);
    try file_io.writeFileAbsolute(variant_path, pdf);
    return pdfBbox(variant_path);
}

fn expectWordsWithinPages(xml: []const u8) !void {
    var cursor: usize = 0;
    while (std.mem.indexOfPos(u8, xml, cursor, "<page ")) |start| {
        const end = std.mem.indexOfPos(u8, xml, start, "</page>") orelse return error.InvalidPdfBbox;
        const page = xml[start..end];
        const width = try bboxAttribute(page, "width");
        const height = try bboxAttribute(page, "height");
        var word_cursor: usize = 0;
        while (std.mem.indexOfPos(u8, page, word_cursor, "<word ")) |word_start| {
            const word_end = std.mem.indexOfScalarPos(u8, page, word_start, '>') orelse return error.InvalidPdfBbox;
            const attributes = page[word_start..word_end];
            try std.testing.expect(try bboxAttribute(attributes, "xMin") >= -0.5);
            try std.testing.expect(try bboxAttribute(attributes, "yMin") >= -0.5);
            try std.testing.expect(try bboxAttribute(attributes, "xMax") <= width + 0.5);
            try std.testing.expect(try bboxAttribute(attributes, "yMax") <= height + 0.5);
            word_cursor = word_end + 1;
        }
        cursor = end + "</page>".len;
    }
}

fn dataImage(mime: []const u8, bytes: []const u8) ![]u8 {
    const encoded = try std.testing.allocator.alloc(u8, std.base64.standard.Encoder.calcSize(bytes.len));
    defer std.testing.allocator.free(encoded);
    _ = std.base64.standard.Encoder.encode(encoded, bytes);
    return std.mem.concat(std.testing.allocator, u8, &.{ "data:", mime, ";base64,", encoded });
}

fn temporaryPath(tmp: *const std.testing.TmpDir, name: []const u8) ![]u8 {
    const cwd = try std.process.currentPathAlloc(std.testing.io, std.testing.allocator);
    defer std.testing.allocator.free(cwd);
    return std.fs.path.join(std.testing.allocator, &.{ cwd, ".zig-cache", "tmp", &tmp.sub_path, name });
}

fn makeRaster(path: []const u8, landscape: bool) !void {
    const surface = c.cairo_image_surface_create(c.CAIRO_FORMAT_RGB24, if (landscape) 900 else 120, if (landscape) 200 else 60) orelse return error.CairoSurfaceCreationFailed;
    defer c.cairo_surface_destroy(surface);
    const cr = c.cairo_create(surface) orelse return error.CairoContextCreationFailed;
    defer c.cairo_destroy(cr);
    if (landscape) {
        c.cairo_set_source_rgb(cr, 0.85, 0.94, 0.95);
        c.cairo_paint(cr);
        c.cairo_set_source_rgb(cr, 0.95, 0.73, 0.39);
        c.cairo_arc(cr, 720, 45, 30, 0, 2 * std.math.pi);
        c.cairo_fill(cr);
        c.cairo_set_source_rgb(cr, 0.55, 0.72, 0.74);
        c.cairo_move_to(cr, 0, 200);
        c.cairo_line_to(cr, 160, 50);
        c.cairo_line_to(cr, 330, 175);
        c.cairo_line_to(cr, 505, 20);
        c.cairo_line_to(cr, 740, 175);
        c.cairo_line_to(cr, 900, 75);
        c.cairo_line_to(cr, 900, 200);
        c.cairo_close_path(cr);
        c.cairo_fill(cr);
        c.cairo_set_source_rgb(cr, 0.19, 0.48, 0.51);
        c.cairo_move_to(cr, 0, 200);
        c.cairo_line_to(cr, 215, 100);
        c.cairo_line_to(cr, 410, 200);
        c.cairo_line_to(cr, 690, 80);
        c.cairo_line_to(cr, 900, 200);
        c.cairo_close_path(cr);
        c.cairo_fill(cr);
    } else {
        c.cairo_set_source_rgb(cr, 1, 0, 0);
        c.cairo_paint(cr);
        c.cairo_set_source_rgb(cr, 0, 1, 0);
        c.cairo_rectangle(cr, 60, 0, 60, 60);
        c.cairo_fill(cr);
    }
    const terminated = try std.fmt.allocPrintSentinel(std.testing.allocator, "{s}", .{path}, 0);
    defer std.testing.allocator.free(terminated);
    try std.testing.expect(c.cairo_surface_write_to_png(surface, terminated) == c.CAIRO_STATUS_SUCCESS);
}

test "fast renderer draws PNG JPEG and SVG in block and inline flows" {
    const caller_font_map = c.pango_cairo_font_map_get_default() orelse return error.PangoFontMapCreationFailed;
    _ = c.g_object_ref(caller_font_map);
    defer c.g_object_unref(caller_font_map);
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const png_path = try temporaryPath(&tmp, "picture.png");
    defer std.testing.allocator.free(png_path);
    try makeRaster(png_path, false);
    const spaced_path = try temporaryPath(&tmp, "space picture.png");
    defer std.testing.allocator.free(spaced_path);
    try makeRaster(spaced_path, false);
    const png = try file_io.readFileAlloc(std.testing.allocator, png_path, 1024 * 1024);
    defer std.testing.allocator.free(png);
    const png_uri = try dataImage("image/png", png);
    defer std.testing.allocator.free(png_uri);
    const jpeg_path = try temporaryPath(&tmp, "picture.jpg");
    defer std.testing.allocator.free(jpeg_path);
    const png_z = try std.fmt.allocPrintSentinel(std.testing.allocator, "{s}", .{png_path}, 0);
    defer std.testing.allocator.free(png_z);
    const jpeg_z = try std.fmt.allocPrintSentinel(std.testing.allocator, "{s}", .{jpeg_path}, 0);
    defer std.testing.allocator.free(jpeg_z);
    const raster = c.gdk_pixbuf_new_from_file(png_z, null) orelse return error.ImageDecodeFailed;
    defer c.g_object_unref(raster);
    try std.testing.expect(c.gdk_pixbuf_savev(raster, jpeg_z, "jpeg", null, null, null) != 0);
    const jpeg = try file_io.readFileAlloc(std.testing.allocator, jpeg_path, 1024 * 1024);
    defer std.testing.allocator.free(jpeg);
    const jpeg_uri = try dataImage("image/jpeg", jpeg);
    defer std.testing.allocator.free(jpeg_uri);
    const svg = "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"120\" height=\"60\" viewBox=\"0 0 120 60\"><rect width=\"60\" height=\"60\" fill=\"red\"/><rect x=\"60\" width=\"60\" height=\"60\" fill=\"#00ff00\"/></svg>";
    const svg_uri = try dataImage("image/svg+xml", svg);
    defer std.testing.allocator.free(svg_uri);
    const input = try temporaryPath(&tmp, "input.html");
    defer std.testing.allocator.free(input);
    defer file_io.deleteFileAbsolute(variant_path) catch {};
    for ([_][]const u8{ png_uri, jpeg_uri, svg_uri, "picture.png", "picture.jpg", " picture.png ", "space%20picture.png" }) |src| {
        for ([_]bool{ false, true }) |inline_flow| {
            const body = try std.mem.concat(std.testing.allocator, u8, &.{
                if (inline_flow) "Before <img style=\"width:80px;height:40px\" src=\"" else "<div>Before</div><img style=\"display:block;width:80px;height:40px\" src=\"",
                src,
                if (inline_flow) "\"> After" else "\"><div>After</div>",
            });
            defer std.testing.allocator.free(body);
            const html = try variantDocument("", body);
            defer std.testing.allocator.free(html);
            const pdf = try renderFastPdfAt(html, input, null);
            defer std.testing.allocator.free(pdf);
            try std.testing.expectEqual(caller_font_map, c.pango_cairo_font_map_get_default());
            try file_io.writeFileAbsolute(variant_path, pdf);
            const bbox = try pdfBbox(variant_path);
            defer std.testing.allocator.free(bbox);
            const before = try pdfWord(bbox, "Before");
            const after = try pdfWord(bbox, "After");
            if (inline_flow) {
                try std.testing.expectApproxEqAbs(before.y, after.y, 0.1);
                try std.testing.expect(after.x - before.x > before.width + 60);
                try expectPdfColor(variant_path, after.x - 50, after.y + after.height / 2, .{ 255, 0, 0 });
                try expectPdfColor(variant_path, after.x - 20, after.y + after.height / 2, .{ 0, 255, 0 });
            } else {
                try std.testing.expect(after.y - before.y > 40);
                try expectPdfColor(variant_path, 33, after.y - 15, .{ 255, 0, 0 });
                try expectPdfColor(variant_path, 63, after.y - 15, .{ 0, 255, 0 });
            }
            try expectWordsWithinPages(bbox);
        }
    }
    const fits = [_]struct { css: []const u8, x: f64, y: f64, color: [3]u8, center_x: f64 = 30, center_y: f64 = 45 }{
        .{ .css = "img {display:block;width:60pt;height:60pt;object-fit:fill;}", .x = 30, .y = 22, .color = .{ 255, 0, 0 } },
        .{ .css = "img {display:block;width:60pt;height:60pt;object-fit:contain;}", .x = 30, .y = 30, .color = .{ 255, 255, 255 } },
        .{ .css = "img {display:block;width:60pt;height:60pt;object-fit:cover;}", .x = 30, .y = 22, .color = .{ 255, 0, 0 } },
        .{ .css = "img {display:block;width:60pt;height:60pt;object-fit:none;}", .x = 30, .y = 30, .color = .{ 255, 0, 0 } },
        .{ .css = "img {display:block;width:200pt;height:120pt;object-fit:scale-down;}", .x = 30, .y = 78, .color = .{ 255, 255, 255 }, .center_x = 80, .center_y = 78 },
        .{ .css = "img {display:block;width:200pt;height:120pt;object-fit:contain;}", .x = 30, .y = 78, .color = .{ 255, 0, 0 }, .center_x = 80, .center_y = 78 },
    };
    for (fits) |fit| {
        const body = try std.mem.concat(std.testing.allocator, u8, &.{ "<img src=\"", png_uri, "\"><div>After</div>" });
        defer std.testing.allocator.free(body);
        const html = try variantDocument(fit.css, body);
        defer std.testing.allocator.free(html);
        const pdf = try renderFastPdfAt(html, input, null);
        defer std.testing.allocator.free(pdf);
        try file_io.writeFileAbsolute(variant_path, pdf);
        try expectPdfColor(variant_path, fit.x, fit.y, fit.color);
        try expectPdfColor(variant_path, fit.center_x, fit.center_y, .{ 255, 0, 0 });
    }
}

test "fast renderer sizes inline SVG and preserves image aspect ratios" {
    defer file_io.deleteFileAbsolute(variant_path) catch {};
    const svg = "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"120\" height=\"60\" viewBox=\"0 0 120 60\"><rect width=\"120\" height=\"60\" fill=\"#123\"/></svg>";
    const cases = [_]struct { css: []const u8, image: []const u8, expected_height: f64 }{
        .{ .css = "svg {display:block;width:80px;height:auto;}", .image = svg, .expected_height = 30 },
        .{ .css = "svg {display:block;width:160px;max-width:60pt;height:auto;}", .image = svg, .expected_height = 30 },
        .{ .css = "svg {display:block;height:80px;width:auto;}", .image = svg, .expected_height = 60 },
    };
    for (cases) |case| {
        const body = try std.mem.concat(std.testing.allocator, u8, &.{ "<div>Before</div>", case.image, "<div>After</div>" });
        defer std.testing.allocator.free(body);
        const html = try variantDocument(case.css, body);
        defer std.testing.allocator.free(html);
        const bbox = try renderVariant(html, null);
        defer std.testing.allocator.free(bbox);
        const before = try pdfWord(bbox, "Before");
        const after = try pdfWord(bbox, "After");
        try std.testing.expectApproxEqAbs(case.expected_height + before.height, after.y - before.y, 0.1);
        try expectPdfColor(variant_path, 25, after.y - 5, .{ 17, 34, 51 });
    }
    const html = try variantDocument("svg {display:block;width:80px;height:80px;object-fit:contain;}", "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"120\" height=\"60\"><rect width=\"120\" height=\"60\" fill=\"#123\"/></svg><div>After</div>");
    defer std.testing.allocator.free(html);
    const bbox = try renderVariant(html, null);
    defer std.testing.allocator.free(bbox);
    try expectPdfColor(variant_path, 30, 22, .{ 255, 255, 255 });
    try expectPdfColor(variant_path, 30, 45, .{ 17, 34, 51 });
    try expectPdfColor(variant_path, 30, 73, .{ 255, 255, 255 });
    const plain = try variantDocument("", "Before <svg width=\"80\" height=\"40\"><rect width=\"80\" height=\"40\" fill=\"red\"/></svg> After");
    defer std.testing.allocator.free(plain);
    const plain_bbox = try renderVariant(plain, null);
    defer std.testing.allocator.free(plain_bbox);
    const plain_after = try pdfWord(plain_bbox, "After");
    const spaced = try variantDocument("svg {margin:4px 8px;}", "Before <svg width=\"80\" height=\"40\"><rect width=\"80\" height=\"40\" fill=\"red\"/></svg> After");
    defer std.testing.allocator.free(spaced);
    const spaced_bbox = try renderVariant(spaced, null);
    defer std.testing.allocator.free(spaced_bbox);
    const spaced_after = try pdfWord(spaced_bbox, "After");
    try std.testing.expectApproxEqAbs(12, spaced_after.x - plain_after.x, 0.1);
    try std.testing.expectApproxEqAbs(6, spaced_after.y - plain_after.y, 0.1);
}

test "fast renderer preserves SVG marker and filter names through HTML parsing" {
    defer file_io.deleteFileAbsolute(variant_path) catch {};
    const html = try variantDocument("svg {display:block;}", "<svg width=\"180\" height=\"60\" viewBox=\"0 0 180 60\"><defs><marker id=\"arrow\" markerWidth=\"10\" markerHeight=\"10\" refX=\"10\" refY=\"5\" markerUnits=\"userSpaceOnUse\" orient=\"auto\"><path d=\"M0 0 L10 5 L0 10 Z\" fill=\"red\"/></marker><filter id=\"shift\" filterUnits=\"userSpaceOnUse\" x=\"0\" y=\"0\" width=\"180\" height=\"60\"><feOffset dx=\"10\" dy=\"0\"/></filter></defs><rect x=\"20\" y=\"10\" width=\"30\" height=\"20\" fill=\"blue\" filter=\"url(#shift)\"/><path d=\"M10 45 H140\" stroke=\"red\" stroke-width=\"2\" marker-end=\"url(#arrow)\"/></svg><div>After</div>");
    defer std.testing.allocator.free(html);
    const bbox = try renderVariant(html, null);
    defer std.testing.allocator.free(bbox);
    try expectPdfColor(variant_path, 117, 49, .{ 255, 0, 0 });
    try expectPdfColor(variant_path, 48, 33, .{ 0, 0, 255 });
    try expectPdfColor(variant_path, 36, 33, .{ 255, 255, 255 });
}

test "fast renderer rejects unsafe corrupt and oversized images" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const input = try temporaryPath(&tmp, "input.html");
    defer std.testing.allocator.free(input);
    const outside = "/tmp/zhtml2pdf-restricted-test.png";
    defer file_io.deleteFileAbsolute(outside) catch {};
    try makeRaster(outside, false);
    try tmp.dir.symLink(std.testing.io, outside, "outside-link.png", .{});
    const oversized_path = try temporaryPath(&tmp, "oversized.png");
    defer std.testing.allocator.free(oversized_path);
    const oversized_z = try std.fmt.allocPrintSentinel(std.testing.allocator, "{s}", .{oversized_path}, 0);
    defer std.testing.allocator.free(oversized_z);
    const oversized = c.cairo_image_surface_create(c.CAIRO_FORMAT_A8, 4097, 4097) orelse return error.CairoSurfaceCreationFailed;
    defer c.cairo_surface_destroy(oversized);
    try std.testing.expect(c.cairo_surface_write_to_png(oversized, oversized_z) == c.CAIRO_STATUS_SUCCESS);
    const invalid = [_][]const u8{
        "https://example.invalid/a.png", "file://remote.invalid/tmp/a.png",                                                                              "file:///tmp/zhtml2pdf-restricted-test.png",
        "missing.png",                   "data:text/plain;base64,SGVsbG8=",                                                                              "data:image/png;base64,SGVsbG8=",
        "data:image/png;base64,@@@@",    "data:image/svg+xml,%3Csvg%20xmlns='http://www.w3.org/2000/svg'%20width='50000'%20height='50000'%3E%3C/svg%3E", "outside-link.png",
        "oversized.png",
    };
    for (invalid) |source| {
        const body = try std.mem.concat(std.testing.allocator, u8, &.{ "<img src=\"", source, "\">" });
        defer std.testing.allocator.free(body);
        const html = try variantDocument("", body);
        defer std.testing.allocator.free(html);
        try file_io.writeFileAbsolute(input, html);
        const terminated = try std.fmt.allocPrintSentinel(std.testing.allocator, "{s}", .{input}, 0);
        defer std.testing.allocator.free(terminated);
        const uri = c.g_filename_to_uri(terminated, null, null) orelse return error.InvalidInputPath;
        defer c.g_free(uri);
        api.renderTrustedForTesting(uri, null);
        try std.testing.expectEqual(@as(c_int, 0), api.zhtml2pdf_base64_content_size());
        api.zhtml2pdf_base64_content_free();
        const recovery = try renderFastPdf("<p>Recovery</p>", null);
        std.testing.allocator.free(recovery);
    }
    const bytes = try std.testing.allocator.alloc(u8, 8 * 1024 * 1024);
    defer std.testing.allocator.free(bytes);
    @memset(bytes, 0);
    const source = try dataImage("image/png", bytes);
    defer std.testing.allocator.free(source);
    const html = try std.mem.concat(std.testing.allocator, u8, &.{ "<img src=\"", source, "\">" });
    defer std.testing.allocator.free(html);
    try file_io.writeFileAbsolute(input_path, html);
    defer file_io.deleteFileAbsolute(input_path) catch {};
    api.renderTrustedForTesting(input_uri, null);
    try std.testing.expectEqual(@as(c_int, 0), api.zhtml2pdf_base64_content_size());
    api.zhtml2pdf_base64_content_free();
}

test "fast renderer composes document typography print styles and decorations" {
    defer file_io.deleteFileAbsolute(variant_path) catch {};
    const html = try variantDocument(
        "pre {font:12px/1.5 monospace;margin:0;} .panel {padding:10pt;background:rgba(255,0,0,0.5);border-radius:10pt;} .print {background:white;} @media screen {.print {display:none;}} @media print {.print {background:#123 !important;}} #strong {background:red;} .important {background:#123 !important;} [data-label=\" #a.b] c \"] {background:#123;} #priority {background:#123;} [data-label=\"x#y.z\"] {background:red;}",
        "<pre>One\n  Two\n    Three</pre><ol start=\"3\"><li>ItemOne</li><li value=\"8\">ItemTwo</li></ol><div class=\"panel\">Panel</div><div class=\"print\">Print</div><div id=\"strong\" class=\"important\" style=\"background:white\">Priority</div><div data-label=\" #a.b] c \">Attribute</div><div id=\"priority\" data-label=\"x#y.z\">Specificity</div><p>H<sub>2</sub>O and x<sup>2</sup></p>",
    );
    defer std.testing.allocator.free(html);
    const bbox = try renderVariant(html, null);
    defer std.testing.allocator.free(bbox);
    const one = try pdfWord(bbox, "One");
    const two = try pdfWord(bbox, "Two");
    const three = try pdfWord(bbox, "Three");
    try std.testing.expectApproxEqAbs(two.x - one.x, three.x - two.x, 0.1);
    try std.testing.expect(two.x - one.x > 10);
    try std.testing.expectApproxEqAbs(13.5, two.y - one.y, 0.1);
    _ = try pdfWord(bbox, "3.");
    _ = try pdfWord(bbox, "8.");
    for ([_][]const u8{ "Print", "Priority", "Attribute", "Specificity" }) |label| {
        const word = try pdfWord(bbox, label);
        try expectPdfColor(variant_path, word.x + word.width + 5, word.y + word.height / 2, .{ 17, 34, 51 });
    }
    const panel = try pdfWord(bbox, "Panel");
    try expectPdfColor(variant_path, panel.x + panel.width + 5, panel.y + panel.height / 2, .{ 255, 127, 127 });
    try expectPdfColor(variant_path, 18, panel.y - 10, .{ 255, 255, 255 });
    try expectWordsWithinPages(bbox);
    const decorated = try variantDocument(".gradient {width:120pt;height:40pt;border-radius:10pt;background:linear-gradient(90deg,#123,#456);} .border {width:120pt;padding:8pt;border:4pt solid #123;border-radius:12pt;}", "<div class=\"gradient\"></div><div class=\"border\">Marker</div>");
    defer std.testing.allocator.free(decorated);
    const decorated_bbox = try renderVariant(decorated, null);
    defer std.testing.allocator.free(decorated_bbox);
    try expectPdfColor(variant_path, 38, 38, .{ 26, 43, 60 });
    try expectPdfColor(variant_path, 118, 38, .{ 60, 77, 94 });
    try expectPdfColor(variant_path, 18, 18, .{ 255, 255, 255 });
    const marker = try pdfWord(decorated_bbox, "Marker");
    try expectPdfColor(variant_path, 19, marker.y - 11, .{ 255, 255, 255 });
    try expectPdfColor(variant_path, 20, marker.y + marker.height / 2, .{ 17, 34, 51 });
}

test "fast renderer keeps merged row groups with repeated headers or rejects oversized spans" {
    defer file_io.deleteFileAbsolute(variant_path) catch {};
    defer file_io.deleteFileAbsolute(input_path) catch {};
    const css = ".lead {height:700pt;} table {width:240pt;border-collapse:collapse;} td,th {padding:5pt;border:1pt solid #aaa;} td {height:60pt;}";
    const html = try variantDocument(css, "<div class=\"lead\">Lead</div><table><thead><tr><th colspan=\"2\">Header</th></tr></thead><tbody><tr><td rowspan=\"2\">Merged</td><td>Alpha</td></tr><tr><td>Beta</td></tr></tbody></table><div>After</div>");
    defer std.testing.allocator.free(html);
    const bbox = try renderVariant(html, null);
    defer std.testing.allocator.free(bbox);
    try std.testing.expectEqual(@as(usize, 2), std.mem.count(u8, bbox, "<page "));
    try std.testing.expectEqual(@as(usize, 2), std.mem.count(u8, bbox, ">Header</word>"));
    const second = bbox[(std.mem.lastIndexOf(u8, bbox, "<page ") orelse return error.InvalidPdfBbox)..];
    for ([_][]const u8{ "Merged", "Alpha", "Beta", "After" }) |word| _ = try pdfWord(second, word);
    try expectWordsWithinPages(bbox);
    const invalid = [_][]const u8{
        "<table><tr><td colspan=\"257\">Invalid</td></tr></table>",
        "<table><tr><td rowspan=\"2\" style=\"height:900pt\">TooTall</td><td>A</td></tr><tr><td>B</td></tr></table>",
        "<table><thead><tr><th colspan=\"2\" style=\"height:100pt\">Header</th></tr></thead><tbody><tr><td rowspan=\"2\">Merged</td><td style=\"height:350pt\">A</td></tr><tr><td style=\"height:350pt\">B</td></tr></tbody></table>",
    };
    for (invalid) |body| {
        const document = try variantDocument(css, body);
        defer std.testing.allocator.free(document);
        try file_io.writeFileAbsolute(input_path, document);
        api.renderTrustedForTesting(input_uri, null);
        try std.testing.expectEqual(@as(c_int, 0), api.zhtml2pdf_base64_content_size());
        api.zhtml2pdf_base64_content_free();
        const recovery = try renderFastPdf("<p>Recovery</p>", null);
        std.testing.allocator.free(recovery);
    }
}

test "fast renderer handles merged table cells captions and selector variants" {
    defer file_io.deleteFileAbsolute(variant_path) catch {};
    const html = try variantDocument(
        "table {width:240pt;border-collapse:collapse;} caption {padding:3pt;} td,th {padding:5pt;border:1pt solid #aaa;} td[data-state=\"ok\"] {background:#123;} tr:nth-child(2n + 1) td:first-child {font-weight:bold;}",
        "<table><caption>Caption</caption><thead><tr><th rowspan=\"2\">Group</th><th colspan=\"2\">Years</th></tr><tr><th>Earlier</th><th>Later</th></tr></thead><tbody><tr><td rowspan=\"2\">Shared</td><td>Alpha</td><td data-state=\"ok\">Beta</td></tr><tr><td>Gamma</td><td>Delta</td></tr><tr><td colspan=\"3\">Combined</td></tr></tbody></table><div>After</div>",
    );
    defer std.testing.allocator.free(html);
    const bbox = try renderVariant(html, null);
    defer std.testing.allocator.free(bbox);
    const group = try pdfWord(bbox, "Group");
    const earlier = try pdfWord(bbox, "Earlier");
    const later = try pdfWord(bbox, "Later");
    try std.testing.expect(group.x < earlier.x);
    try std.testing.expect(later.x > earlier.x + 50);
    const alpha = try pdfWord(bbox, "Alpha");
    const gamma = try pdfWord(bbox, "Gamma");
    const shared = try pdfWord(bbox, "Shared");
    try std.testing.expectApproxEqAbs(alpha.x, gamma.x, 0.1);
    try std.testing.expect(shared.y > alpha.y and shared.y < gamma.y);
    const beta = try pdfWord(bbox, "Beta");
    try expectPdfColor(variant_path, beta.x - 3, beta.y + beta.height / 2, .{ 17, 34, 51 });
    try std.testing.expect((try pdfWord(bbox, "Caption")).y < (try pdfWord(bbox, "Years")).y);
    try std.testing.expect((try pdfWord(bbox, "After")).y > (try pdfWord(bbox, "Combined")).y);
    try expectWordsWithinPages(bbox);
}

test "fast renderer mirrors RTL table columns including merged cells and nested LTR tables" {
    defer file_io.deleteFileAbsolute(variant_path) catch {};
    const cases = [_]struct { container: []const u8, table: []const u8, rtl: bool }{
        .{ .container = "", .table = "", .rtl = false },
        .{ .container = "", .table = "dir='rtl'", .rtl = true },
        .{ .container = "dir='rtl'", .table = "", .rtl = true },
        .{ .container = "style='direction:rtl'", .table = "", .rtl = true },
        .{ .container = "dir='rtl'", .table = "dir='ltr'", .rtl = false },
        .{ .container = "", .table = "dir='ltr' style='direction:rtl'", .rtl = true },
        .{ .container = "dir='rtl'", .table = "style='direction:ltr'", .rtl = false },
    };
    for (cases) |case| {
        const body = try std.fmt.allocPrint(std.testing.allocator,
            \\<div {s}><table {s}><caption>Caption</caption>
            \\<thead><tr><th rowspan="2" style="width:45pt">First</th><th colspan="2">Group</th></tr>
            \\<tr><th style="width:70pt">Second</th><th style="width:110pt">Third</th></tr></thead>
            \\<tbody><tr dir="ltr"><td rowspan="2" dir="ltr">Shared</td><td>Alpha</td><td>Beta</td></tr>
            \\<tr><td>Gamma</td><td>Delta</td></tr><tr><td colspan="3">Combined</td></tr>
            \\<tr><td colspan="3"><table dir="ltr"><tr><td>InnerFirst</td><td>InnerLast</td></tr></table></td></tr>
            \\</tbody></table></div>
        , .{ case.container, case.table });
        defer std.testing.allocator.free(body);
        const html = try variantDocument("table {width:300pt;border-collapse:collapse;} table table {width:180pt;} td,th {padding:5pt;border:1pt solid #aaa;text-align:left;}", body);
        defer std.testing.allocator.free(html);
        const bbox = try renderVariant(html, null);
        defer std.testing.allocator.free(bbox);
        const first = try pdfWord(bbox, "First");
        const second = try pdfWord(bbox, "Second");
        const third = try pdfWord(bbox, "Third");
        const alpha = try pdfWord(bbox, "Alpha");
        const beta = try pdfWord(bbox, "Beta");
        try std.testing.expect(if (case.rtl) first.x > second.x and second.x > third.x else first.x < second.x and second.x < third.x);
        try std.testing.expectApproxEqAbs(first.x, (try pdfWord(bbox, "Shared")).x, 0.1);
        try std.testing.expectApproxEqAbs(second.x, alpha.x, 0.1);
        try std.testing.expectApproxEqAbs(third.x, beta.x, 0.1);
        try std.testing.expectApproxEqAbs(alpha.x, (try pdfWord(bbox, "Gamma")).x, 0.1);
        try std.testing.expectApproxEqAbs(beta.x, (try pdfWord(bbox, "Delta")).x, 0.1);
        try std.testing.expectApproxEqAbs(if (case.rtl) third.x else second.x, (try pdfWord(bbox, "Group")).x, 0.1);
        try std.testing.expectApproxEqAbs(if (case.rtl) third.x else first.x, (try pdfWord(bbox, "Combined")).x, 0.1);
        try std.testing.expect((try pdfWord(bbox, "InnerFirst")).x < (try pdfWord(bbox, "InnerLast")).x);
        try std.testing.expect((try pdfWord(bbox, "Caption")).y < first.y);
        try expectWordsWithinPages(bbox);
    }
}

test "fast renderer respects document paper presets and custom dimensions" {
    defer file_io.deleteFileAbsolute(variant_path) catch {};
    const html = try variantDocument("", "<div>Paper</div>");
    defer std.testing.allocator.free(html);
    const cases = [_]struct { css: [:0]const u8, width_mm: f64, height_mm: f64 }{
        .{ .css = "@page {size:A5;}", .width_mm = 148, .height_mm = 210 },
        .{ .css = "@page {size:A5 landscape;}", .width_mm = 210, .height_mm = 148 },
        .{ .css = "@page {size:Letter;}", .width_mm = 215.9, .height_mm = 279.4 },
        .{ .css = "@page {size:Legal;}", .width_mm = 215.9, .height_mm = 355.6 },
        .{ .css = "@page {size:120mm 180mm;}", .width_mm = 120, .height_mm = 180 },
    };
    for (cases) |case| {
        const bbox = try renderVariant(html, case.css.ptr);
        defer std.testing.allocator.free(bbox);
        const page = bbox[(std.mem.indexOf(u8, bbox, "<page ") orelse return error.InvalidPdfBbox)..];
        try std.testing.expectEqual(@as(usize, 1), std.mem.count(u8, bbox, "<page "));
        try std.testing.expectApproxEqAbs(case.width_mm * 72 / 25.4, try bboxAttribute(page, "width"), 0.1);
        try std.testing.expectApproxEqAbs(case.height_mm * 72 / 25.4, try bboxAttribute(page, "height"), 0.1);
        _ = try pdfWord(bbox, "Paper");
        try expectWordsWithinPages(bbox);
    }
}

test "fast renderer repeats PNG logo headers and footers on every document page" {
    const html = @embedFile("fixtures/branded-report.html");
    const cwd = try std.process.currentPathAlloc(std.testing.io, std.testing.allocator);
    defer std.testing.allocator.free(cwd);
    const input = try std.fs.path.join(std.testing.allocator, &.{ cwd, "tests", "fixtures", ".branded-preview-input.html" });
    defer std.testing.allocator.free(input);
    const pdf = try renderFastPdfAt(html, input, null);
    defer std.testing.allocator.free(pdf);
    try writePdfPreview(pdf, "preview-branded-report.pdf", .native);
    const path = native_preview_root ++ "preview-branded-report.pdf";
    const bbox = try pdfBbox(path);
    defer std.testing.allocator.free(bbox);
    const content_top = 32.0 * 72 / 25.4;
    const content_bottom = 273.0 * 72 / 25.4;
    try std.testing.expectEqual(@as(usize, 4), std.mem.count(u8, bbox, "<page "));
    for ([_][]const u8{ "BRANDED-COVER", "BRANDED-END" }) |word| _ = try pdfWord(bbox, word);
    for (1..37) |index| {
        const label = try std.fmt.allocPrint(std.testing.allocator, "WORK-{d:0>2}", .{index});
        defer std.testing.allocator.free(label);
        const word = try pdfWord(bbox, label);
        try std.testing.expect(word.y >= content_top);
        try std.testing.expect(word.y + word.height <= content_bottom);
    }
    var cursor: usize = 0;
    var header_y: ?f64 = null;
    var footer_y: ?f64 = null;
    var page_index: usize = 0;
    while (std.mem.indexOfPos(u8, bbox, cursor, "<page ")) |start| {
        const end = std.mem.indexOfPos(u8, bbox, start, "</page>") orelse return error.InvalidPdfBbox;
        const page = bbox[start..end];
        page_index += 1;
        const header = try pdfWord(page, "BRANDED-HEADER");
        const footer = try pdfWord(page, "BRANDED-FOOTER");
        _ = try pdfWord(page, "ZHTML2PDF");
        try std.testing.expectEqual(@as(usize, 1), std.mem.count(u8, page, ">BRANDED-HEADER</word>"));
        try std.testing.expectEqual(@as(usize, 1), std.mem.count(u8, page, ">BRANDED-FOOTER</word>"));
        try std.testing.expect(header.y + header.height < content_top);
        try std.testing.expect(footer.y > content_bottom);
        if (header_y) |y| try std.testing.expectApproxEqAbs(y, header.y, 0.1);
        if (footer_y) |y| try std.testing.expectApproxEqAbs(y, footer.y, 0.1);
        header_y = header.y;
        footer_y = footer.y;
        var words = std.mem.splitSequence(u8, page, "<word ");
        _ = words.next();
        while (words.next()) |word| {
            const y = try bboxAttribute(word, "yMin");
            const bottom = try bboxAttribute(word, "yMax");
            if (y >= content_top) {
                try std.testing.expect(bottom <= content_bottom or y >= footer.y - 0.1);
            }
        }
        try expectPdfPageColor(path, page_index, 49, 34, .{ 15, 118, 110 });
        cursor = end + "</page>".len;
    }
    try expectWordsWithinPages(bbox);
    const images = try runTool(.{ .argv = &.{ "pdfimages", "-list", path } });
    defer std.testing.allocator.free(images.stdout);
    defer std.testing.allocator.free(images.stderr);
    try std.testing.expect(images.term.success());
    var image_pages: [4]bool = @splat(false);
    var lines = std.mem.splitScalar(u8, images.stdout, '\n');
    while (lines.next()) |line| {
        var fields = std.mem.tokenizeAny(u8, line, " \t\r");
        const page_number = std.fmt.parseInt(usize, fields.next() orelse continue, 10) catch continue;
        _ = fields.next() orelse continue;
        if (!std.mem.eql(u8, fields.next() orelse continue, "image")) continue;
        try std.testing.expect(page_number >= 1 and page_number <= image_pages.len);
        try std.testing.expectEqualStrings("160", fields.next() orelse return error.MissingPdfImage);
        try std.testing.expectEqualStrings("160", fields.next() orelse return error.MissingPdfImage);
        image_pages[page_number - 1] = true;
    }
    for (image_pages) |present| try std.testing.expect(present);
}

fn expectPageCounters(bbox: []const u8, pages: usize) !void {
    try std.testing.expectEqual(pages, std.mem.count(u8, bbox, "<page "));
    var cursor: usize = 0;
    for (1..pages + 1) |index| {
        const start = std.mem.indexOfPos(u8, bbox, cursor, "<page ") orelse return error.MissingPdfPage;
        const end = std.mem.indexOfPos(u8, bbox, start, "</page>") orelse return error.InvalidPdfBbox;
        const page = bbox[start..end];
        const current = try std.fmt.allocPrint(std.testing.allocator, ">{d}</word>", .{index});
        defer std.testing.allocator.free(current);
        const total = try std.fmt.allocPrint(std.testing.allocator, ">{d}</word>", .{pages});
        defer std.testing.allocator.free(total);
        try std.testing.expectEqual(@as(usize, if (index == pages) 4 else 2), std.mem.count(u8, page, current));
        try std.testing.expectEqual(@as(usize, if (index == pages) 4 else 2), std.mem.count(u8, page, total));
        cursor = end + "</page>".len;
    }
    try expectWordsWithinPages(bbox);
}

const counter_furniture =
    "<header>Header <span class=\"page-number\"></span> of <strong><span class=\"label page-count\"></span></strong></header>" ++
    "<footer>Footer <span class=\"label page-number\"></span> of <span class=\"page-count\"></span></footer>";
const counter_css = "@page {margin:36pt;} header {position:fixed;top:-24pt;} footer {position:fixed;bottom:-24pt;}";

fn writeCounterPreview(pdf: []const u8, slug: []const u8) !void {
    const name = try std.fmt.allocPrint(std.testing.allocator, "page-counters/{s}.pdf", .{slug});
    defer std.testing.allocator.free(name);
    try writePdfPreview(pdf, name, .native);
}

fn renderCounterPreview(html: []const u8, slug: []const u8) ![]u8 {
    const pdf = try renderFastPdf(html, null);
    defer std.testing.allocator.free(pdf);
    try writeCounterPreview(pdf, slug);
    try file_io.writeFileAbsolute(variant_path, pdf);
    return pdfBbox(variant_path);
}

fn checkFurniturePreview(html: []const u8, slug: []const u8, single: bool) !void {
    const bbox = try renderCounterPreview(html, slug);
    defer std.testing.allocator.free(bbox);
    const pages = std.mem.count(u8, bbox, "<page ");
    if (single) {
        try std.testing.expectEqual(@as(usize, 1), pages);
    } else {
        try std.testing.expect(pages >= 3);
    }
    const first_end = std.mem.indexOf(u8, bbox, "</page>") orelse return error.InvalidPdfBbox;
    const last_start = std.mem.lastIndexOf(u8, bbox, "<page ") orelse return error.MissingPdfPage;
    try std.testing.expect(std.mem.indexOf(u8, bbox[0..first_end], ">NORTHSTAR</word>") != null);
    try std.testing.expect(std.mem.indexOf(u8, bbox[first_end..], ">NORTHSTAR</word>") == null);
    try std.testing.expect(std.mem.indexOf(u8, bbox[0..last_start], ">POUFNE</word>") == null);
    try std.testing.expect(std.mem.indexOf(u8, bbox[last_start..], ">POUFNE</word>") != null);
    try expectWordsWithinPages(bbox);
}

test "fast renderer page furniture professional report previews" {
    defer file_io.deleteFileAbsolute(variant_path) catch {};
    for ([_]struct { header_class: []const u8, footer_class: []const u8, first: bool, last: bool, slug: []const u8 }{
        .{ .header_class = "", .footer_class = "", .first = false, .last = false, .slug = "furniture-report-all" },
        .{ .header_class = "header-first-page", .footer_class = "", .first = true, .last = false, .slug = "furniture-report-first" },
        .{ .header_class = "", .footer_class = "footer-last-page", .first = false, .last = true, .slug = "furniture-report-last" },
        .{ .header_class = "header-first-page", .footer_class = "footer-last-page", .first = true, .last = true, .slug = "furniture-report-first-last" },
    }) |case| {
        const header = try std.mem.replaceOwned(u8, std.testing.allocator, @embedFile("fixtures/page-furniture-report.html"), "{{HEADER_CLASS}}", case.header_class);
        defer std.testing.allocator.free(header);
        const html = try std.mem.replaceOwned(u8, std.testing.allocator, header, "{{FOOTER_CLASS}}", case.footer_class);
        defer std.testing.allocator.free(html);
        const bbox = try renderCounterPreview(html, case.slug);
        defer std.testing.allocator.free(bbox);
        try std.testing.expectEqual(@as(usize, 3), std.mem.count(u8, bbox, "<page "));
        var cursor: usize = 0;
        for (1..4) |index| {
            const start = std.mem.indexOfPos(u8, bbox, cursor, "<page ") orelse return error.MissingPdfPage;
            const end = std.mem.indexOfPos(u8, bbox, start, "</page>") orelse return error.InvalidPdfBbox;
            const page = bbox[start..end];
            const header_present = !case.first or index == 1;
            const footer_present = !case.last or index == 3;
            try std.testing.expectEqual(header_present, std.mem.indexOf(u8, page, ">NORTHSTAR</word>") != null);
            try std.testing.expectEqual(footer_present, std.mem.indexOf(u8, page, ">POUFNE</word>") != null);
            if (footer_present) {
                const current = try std.fmt.allocPrint(std.testing.allocator, ">{d}</word>", .{index});
                defer std.testing.allocator.free(current);
                try std.testing.expect(std.mem.indexOf(u8, page, current) != null);
                try std.testing.expect(std.mem.indexOf(u8, page, ">3</word>") != null);
            }
            cursor = end + "</page>".len;
        }
        try expectWordsWithinPages(bbox);
        if (case.first and case.last) {
            try file_io.writeFileAbsolute(native_preview_root ++ "page-counters/furniture-report-first-last.html", html);
        }
    }
    try file_io.writeFileAbsolute(preview_root ++ "page-counters.html", @embedFile("fixtures/page-counter-previews.html"));
}

test "fast renderer limits fixed headers and footers to first and last pages" {
    defer file_io.deleteFileAbsolute(variant_path) catch {};
    const body =
        "<div>FirstBody</div><div style=\"break-before:page\">MiddleBody</div>" ++
        "<div style=\"break-before:page\">LastBody</div>";
    for ([_]struct { header_class: []const u8, footer_class: []const u8, first: bool, last: bool, slug: []const u8 }{
        .{ .header_class = "", .footer_class = "", .first = false, .last = false, .slug = "furniture-all" },
        .{ .header_class = "header-first-page", .footer_class = "", .first = true, .last = false, .slug = "furniture-first" },
        .{ .header_class = "", .footer_class = "footer-last-page", .first = false, .last = true, .slug = "furniture-last" },
        .{ .header_class = "other header-first-page", .footer_class = "footer-last-page other", .first = true, .last = true, .slug = "furniture-first-last" },
    }) |case| {
        const content = try std.fmt.allocPrint(std.testing.allocator, "<header class=\"{s}\">FirstHeader</header>" ++
            "<footer class=\"{s}\">LastFooter <span class=\"page-number\"></span> of <span class=\"page-count\"></span></footer>" ++
            "<div class=\"header-first-page footer-last-page\" style=\"position:fixed;top:-12pt\">OtherFixed</div>" ++ body, .{ case.header_class, case.footer_class });
        defer std.testing.allocator.free(content);
        const html = try variantDocument(counter_css, content);
        defer std.testing.allocator.free(html);
        const bbox = try renderCounterPreview(html, case.slug);
        defer std.testing.allocator.free(bbox);
        try std.testing.expectEqual(@as(usize, 3), std.mem.count(u8, bbox, "<page "));
        var cursor: usize = 0;
        for (1..4) |index| {
            const start = std.mem.indexOfPos(u8, bbox, cursor, "<page ") orelse return error.MissingPdfPage;
            const end = std.mem.indexOfPos(u8, bbox, start, "</page>") orelse return error.InvalidPdfBbox;
            const page = bbox[start..end];
            const header_present = !case.first or index == 1;
            const footer_present = !case.last or index == 3;
            try std.testing.expectEqual(header_present, std.mem.indexOf(u8, page, ">FirstHeader</word>") != null);
            try std.testing.expectEqual(footer_present, std.mem.indexOf(u8, page, ">LastFooter</word>") != null);
            try std.testing.expect(std.mem.indexOf(u8, page, ">OtherFixed</word>") != null);
            if (footer_present) {
                const current = try std.fmt.allocPrint(std.testing.allocator, ">{d}</word>", .{index});
                defer std.testing.allocator.free(current);
                try std.testing.expect(std.mem.indexOf(u8, page, current) != null);
                try std.testing.expect(std.mem.indexOf(u8, page, ">3</word>") != null);
            }
            cursor = end + "</page>".len;
        }
        try expectWordsWithinPages(bbox);
        if (case.first and case.last) {
            const result = try supervised(html, worker_policy);
            defer api.zhtml2pdf_result_free(result);
            try std.testing.expectEqual(api.RenderStatus.ok, result.status);
            try file_io.writeFileAbsolute(variant_path, result.pdf);
            const worker_bbox = try pdfBbox(variant_path);
            defer std.testing.allocator.free(worker_bbox);
            const second = std.mem.indexOfPos(u8, worker_bbox, (std.mem.indexOf(u8, worker_bbox, "</page>") orelse return error.InvalidPdfBbox) + 7, "<page ") orelse return error.MissingPdfPage;
            const third = std.mem.indexOfPos(u8, worker_bbox, second + 6, "<page ") orelse return error.MissingPdfPage;
            try std.testing.expect(std.mem.indexOf(u8, worker_bbox[0..second], ">FirstHeader</word>") != null);
            try std.testing.expect(std.mem.indexOf(u8, worker_bbox[second..], ">FirstHeader</word>") == null);
            try std.testing.expect(std.mem.indexOf(u8, worker_bbox[0..third], ">LastFooter</word>") == null);
            try std.testing.expect(std.mem.indexOf(u8, worker_bbox[third..], ">LastFooter</word>") != null);
        }
    }

    const single = try variantDocument(counter_css, "<header class=\"header-first-page\">FirstHeader</header>" ++
        "<footer class=\"footer-last-page\">LastFooter</footer><p>OnlyPage</p>");
    defer std.testing.allocator.free(single);
    const single_bbox = try renderCounterPreview(single, "furniture-single");
    defer std.testing.allocator.free(single_bbox);
    try std.testing.expectEqual(@as(usize, 1), std.mem.count(u8, single_bbox, "<page "));
    _ = try pdfWord(single_bbox, "FirstHeader");
    _ = try pdfWord(single_bbox, "LastFooter");
    const options: api.FastRendererOptions = .{ .print_fixed_elements = 0 };
    const disabled = try renderFastPdfWithOptions(single, &options);
    defer std.testing.allocator.free(disabled);
    try file_io.writeFileAbsolute(variant_path, disabled);
    const disabled_bbox = try pdfBbox(variant_path);
    defer std.testing.allocator.free(disabled_bbox);
    try std.testing.expect(std.mem.indexOf(u8, disabled_bbox, "FirstHeader") == null);
    try std.testing.expect(std.mem.indexOf(u8, disabled_bbox, "LastFooter") == null);
    try checkFurniturePreview(@embedFile("fixtures/page-furniture-single.html"), "furniture-single", true);
    try file_io.writeFileAbsolute(preview_root ++ "page-counters.html", @embedFile("fixtures/page-counter-previews.html"));
}

test "fast renderer limits furniture without counters during automatic pagination" {
    defer file_io.deleteFileAbsolute(variant_path) catch {};
    var body: std.ArrayList(u8) = .empty;
    defer body.deinit(std.testing.allocator);
    try body.appendSlice(std.testing.allocator, "<header class=\"header-first-page\">FirstHeader</header>" ++
        "<footer class=\"footer-last-page\">LastFooter</footer><p>");
    for (0..100) |_| try body.appendSlice(std.testing.allocator, "Line<br>");
    try body.appendSlice(std.testing.allocator, "</p>");
    const html = try variantDocument(counter_css ++ "p {line-height:18pt;margin:0;}", body.items);
    defer std.testing.allocator.free(html);
    const bbox = try renderCounterPreview(html, "furniture-automatic");
    defer std.testing.allocator.free(bbox);
    const pages = std.mem.count(u8, bbox, "<page ");
    try std.testing.expect(pages >= 3);
    const first_end = std.mem.indexOf(u8, bbox, "</page>") orelse return error.InvalidPdfBbox;
    const last_start = std.mem.lastIndexOf(u8, bbox, "<page ") orelse return error.MissingPdfPage;
    try std.testing.expect(std.mem.indexOf(u8, bbox[0..first_end], ">FirstHeader</word>") != null);
    try std.testing.expect(std.mem.indexOf(u8, bbox[first_end..], ">FirstHeader</word>") == null);
    try std.testing.expect(std.mem.indexOf(u8, bbox[0..last_start], ">LastFooter</word>") == null);
    try std.testing.expect(std.mem.indexOf(u8, bbox[last_start..], ">LastFooter</word>") != null);
    try checkFurniturePreview(@embedFile("fixtures/page-furniture-automatic.html"), "furniture-automatic", false);
}

test "fast renderer page counters repeat only in headers and footers across double-digit pages" {
    defer file_io.deleteFileAbsolute(variant_path) catch {};
    var body: std.ArrayList(u8) = .empty;
    defer body.deinit(std.testing.allocator);
    try body.appendSlice(std.testing.allocator, counter_furniture ++
        "<div><span class=\"page-number\">OutsideNumber</span> <span class=\"page-count\">OutsideCount</span></div>" ++
        "<div style=\"position:fixed;top:-12pt\"><span class=\"page-count\">OutsideFixed</span></div>" ++
        "<footer style=\"display:none\"><span class=\"page-count\">HiddenCounter</span></footer>");
    for (0..11) |_| try body.appendSlice(std.testing.allocator, "<div style=\"break-before:page;break-after:page\">PageBody</div>");
    const html = try variantDocument(counter_css, body.items);
    defer std.testing.allocator.free(html);
    const bbox = try renderCounterPreview(html, "double-digit");
    defer std.testing.allocator.free(bbox);
    try expectPageCounters(bbox, 12);
    _ = try pdfWord(bbox, "OutsideNumber");
    _ = try pdfWord(bbox, "OutsideCount");
    try std.testing.expectEqual(@as(usize, 12), std.mem.count(u8, bbox, ">OutsideFixed</word>"));
    try std.testing.expect(std.mem.indexOf(u8, bbox, "HiddenCounter") == null);
    const options: api.FastRendererOptions = .{ .print_fixed_elements = 0 };
    const disabled = try renderFastPdfWithOptions(html, &options);
    defer std.testing.allocator.free(disabled);
    try writeCounterPreview(disabled, "disabled");
    try file_io.writeFileAbsolute(variant_path, disabled);
    const disabled_bbox = try pdfBbox(variant_path);
    defer std.testing.allocator.free(disabled_bbox);
    try std.testing.expectEqual(@as(usize, 12), std.mem.count(u8, disabled_bbox, "<page "));
    _ = try pdfWord(disabled_bbox, "OutsideNumber");
    _ = try pdfWord(disabled_bbox, "OutsideCount");
    try std.testing.expect(std.mem.indexOf(u8, disabled_bbox, ">Header</word>") == null);
    try std.testing.expect(std.mem.indexOf(u8, disabled_bbox, ">Footer</word>") == null);
    try file_io.writeFileAbsolute(preview_root ++ "page-counters.html", @embedFile("fixtures/page-counter-previews.html"));
}

test "fast renderer page counters count single pages and automatic text and table pagination" {
    defer file_io.deleteFileAbsolute(variant_path) catch {};
    for ([_]bool{ false, true }) |table| {
        var body: std.ArrayList(u8) = .empty;
        defer body.deinit(std.testing.allocator);
        try body.appendSlice(std.testing.allocator, counter_furniture);
        try body.appendSlice(std.testing.allocator, if (table) "<table><thead><tr><th>TableHeader</th></tr></thead><tbody>" else "<p>");
        for (0..100) |_| try body.appendSlice(std.testing.allocator, if (table) "<tr><td>Row</td></tr>" else "Line<br>");
        try body.appendSlice(std.testing.allocator, if (table) "</tbody></table>" else "</p>");
        const html = try variantDocument(counter_css ++ "p {line-height:18pt;margin:0;} td,th {padding:6pt;}", body.items);
        defer std.testing.allocator.free(html);
        const bbox = try renderCounterPreview(html, if (table) "table" else "text");
        defer std.testing.allocator.free(bbox);
        const pages = std.mem.count(u8, bbox, "<page ");
        try std.testing.expect(pages >= 3);
        try expectPageCounters(bbox, pages);
        if (table) try std.testing.expectEqual(pages, std.mem.count(u8, bbox, ">TableHeader</word>"));
    }
    const single = try variantDocument(counter_css, counter_furniture ++ "<div>SinglePage</div>");
    defer std.testing.allocator.free(single);
    const bbox = try renderCounterPreview(single, "single");
    defer std.testing.allocator.free(bbox);
    try expectPageCounters(bbox, 1);

    for ([_][]const u8{
        "<header class=\"page-number\" style=\"padding:3pt\">ReplaceHeader</header><div>Body</div><footer class=\"page-number\">ReplaceFooter</footer>",
        "<header class=\"page-count\" style=\"padding:3pt\">ReplaceHeader</header><div>Body</div><footer class=\"page-count\">ReplaceFooter</footer>",
    }, [_][]const u8{ "ordinary-number", "ordinary-total" }) |body, slug| {
        const html = try variantDocument("", body);
        defer std.testing.allocator.free(html);
        const ordinary = try renderCounterPreview(html, slug);
        defer std.testing.allocator.free(ordinary);
        try std.testing.expectEqual(@as(usize, 1), std.mem.count(u8, ordinary, "<page "));
        try std.testing.expectEqual(@as(usize, 2), std.mem.count(u8, ordinary, ">1</word>"));
        try std.testing.expect(std.mem.indexOf(u8, ordinary, "Replace") == null);
    }
}

test "fast renderer page counters preserve supervised page budgets" {
    const html = try variantDocument(counter_css, counter_furniture ++ "<div>First</div><div style=\"break-before:page\">Second</div>");
    defer std.testing.allocator.free(html);
    var policy = worker_policy;
    policy.max_pages = 1;
    const rejected = try supervised(html, policy);
    defer api.zhtml2pdf_result_free(rejected);
    try std.testing.expectEqual(api.RenderStatus.resource_limit, rejected.status);
    try std.testing.expectEqual(@as(usize, 0), rejected.pdf.len);
    policy.max_pages = 2;
    const accepted = try supervised(html, policy);
    defer api.zhtml2pdf_result_free(accepted);
    try std.testing.expectEqual(api.RenderStatus.ok, accepted.status);
    try writeCounterPreview(accepted.pdf, "worker-budget");
    defer file_io.deleteFileAbsolute(variant_path) catch {};
    try file_io.writeFileAbsolute(variant_path, accepted.pdf);
    const bbox = try pdfBbox(variant_path);
    defer std.testing.allocator.free(bbox);
    try expectPageCounters(bbox, 2);
}

test "fast renderer page counters render a complete report from populated HTML" {
    defer file_io.deleteFileAbsolute(variant_path) catch {};
    const logo = try dataImage("image/png", @embedFile("fixtures/document-logo.png"));
    defer std.testing.allocator.free(logo);
    const branded = try std.mem.replaceOwned(u8, std.testing.allocator, @embedFile("fixtures/page-counter-report.html"), "{{LOGO}}", logo);
    defer std.testing.allocator.free(branded);
    var rows: std.ArrayList(u8) = .empty;
    defer rows.deinit(std.testing.allocator);
    for (1..37) |index| {
        const row = try std.fmt.allocPrint(std.testing.allocator, "<tr><td>WORK-{d:0>2}</td><td>{s}</td><td>{s}</td><td class=\"amount\">{d}.00</td></tr>", .{ index, if (index <= 18) "Implementacja" else if (index <= 30) "Kontrola jakości" else "Przekazanie", if (index <= 18) "Gotowe" else if (index <= 30) "Weryfikacja" else "Plan", 1200 + index * 75 });
        defer std.testing.allocator.free(row);
        try rows.appendSlice(std.testing.allocator, row);
    }
    const populated = try std.mem.replaceOwned(u8, std.testing.allocator, branded, "{{ROWS}}", rows.items);
    defer std.testing.allocator.free(populated);
    const draft = try renderVariant(populated, null);
    defer std.testing.allocator.free(draft);
    const pages = std.mem.count(u8, draft, "<page ");
    try std.testing.expectEqual(@as(usize, 4), pages);
    const total = try std.fmt.allocPrint(std.testing.allocator, "{d}", .{pages});
    defer std.testing.allocator.free(total);
    const total_span = try std.fmt.allocPrint(std.testing.allocator, ">{s}</span>", .{total});
    defer std.testing.allocator.free(total_span);
    const with_total = try std.mem.replaceOwned(u8, std.testing.allocator, populated, ">TOTAL</span>", total_span);
    defer std.testing.allocator.free(with_total);
    const html = try std.mem.replaceOwned(u8, std.testing.allocator, with_total, ">CURRENT</span>", ">1</span>");
    defer std.testing.allocator.free(html);
    try std.testing.expect(std.mem.indexOf(u8, html, ">CURRENT</span>") == null);
    try std.testing.expect(std.mem.indexOf(u8, html, ">TOTAL</span>") == null);
    const bbox = try renderCounterPreview(html, "report");
    defer std.testing.allocator.free(bbox);
    try file_io.writeFileAbsolute(native_preview_root ++ "page-counters/report.html", html);
    try std.testing.expectEqual(pages, std.mem.count(u8, bbox, "<page "));
    for ([_][]const u8{ "COUNTER-COVER", "COUNTER-REGISTER", "COUNTER-END" }) |word| _ = try pdfWord(bbox, word);
    for (1..37) |index| {
        const word = try std.fmt.allocPrint(std.testing.allocator, ">WORK-{d:0>2}</word>", .{index});
        defer std.testing.allocator.free(word);
        try std.testing.expectEqual(@as(usize, 1), std.mem.count(u8, bbox, word));
    }
    var cursor: usize = 0;
    for (1..pages + 1) |index| {
        const start = std.mem.indexOfPos(u8, bbox, cursor, "<page ") orelse return error.MissingPdfPage;
        const end = std.mem.indexOfPos(u8, bbox, start, "</page>") orelse return error.InvalidPdfBbox;
        const page = bbox[start..end];
        const number = try std.fmt.allocPrint(std.testing.allocator, ">{d}/{d}</word>", .{ index, pages });
        defer std.testing.allocator.free(number);
        try std.testing.expectEqual(@as(usize, 2), std.mem.count(u8, page, number));
        _ = try pdfWord(page, "COUNTER-HEADER");
        _ = try pdfWord(page, "COUNTER-FOOTER");
        cursor = end + "</page>".len;
    }
    try expectWordsWithinPages(bbox);
}

test "fast renderer rejects fixed page furniture overlapping content or paper edges" {
    defer file_io.deleteFileAbsolute(input_path) catch {};
    const cases = [_][]const u8{
        "header {position:fixed;top:0;}",
        "header {position:fixed;top:-100pt;}",
        "header {position:fixed;}",
        "header {position:fixed;top:-15pt;bottom:0;}",
        "header {position:fixed;top:-15pt;height:1pt;}",
    };
    for (cases) |css| {
        const html = try variantDocument(css, "<header><div>Header<br>Overflow</div></header><div>Body</div>");
        defer std.testing.allocator.free(html);
        try file_io.writeFileAbsolute(input_path, html);
        api.renderTrustedForTesting(input_uri, null);
        try std.testing.expectEqual(@as(c_int, 0), api.zhtml2pdf_base64_content_size());
        api.zhtml2pdf_base64_content_free();
        const recovered = try renderFastPdf("<p>Recovery</p>", null);
        std.testing.allocator.free(recovered);
    }
}

const DocumentFixture = struct {
    slug: []const u8,
    html: []const u8,
    pages: usize,
    landscape: bool = false,
    width_mm: f64 = 210,
    height_mm: f64 = 297,
    margin_mm: usize,
    anchors: []const []const u8,
};
const document_fixtures = [_]DocumentFixture{
    .{ .slug = "annual-report", .html = @embedFile("fixtures/annual-report.html"), .pages = 3, .margin_mm = 12, .anchors = &.{ "Raport", "ANNUAL-COVER", "ANNUAL-FINANCE", "ANNUAL-END" } },
    .{ .slug = "research-paper", .html = @embedFile("fixtures/research-paper.html"), .pages = 2, .margin_mm = 14, .anchors = &.{ "RESEARCH-01", "RESEARCH-PAGE1", "RESEARCH-END", "return" } },
    .{ .slug = "technical-guide", .html = @embedFile("fixtures/technical-guide.html"), .pages = 3, .margin_mm = 12, .anchors = &.{ "TECH-GUIDE", "TECH-OVERVIEW", "TECH-API", "TECH-END" } },
    .{ .slug = "product-brochure", .html = @embedFile("fixtures/product-brochure.html"), .pages = 2, .margin_mm = 10, .landscape = true, .anchors = &.{ "BROCHURE-2026", "BROCHURE-COVER", "BROCHURE-END" } },
    .{ .slug = "project-proposal", .html = @embedFile("fixtures/project-proposal.html"), .pages = 2, .margin_mm = 12, .width_mm = 215.9, .height_mm = 279.4, .anchors = &.{ "PROPOSAL-01", "PROPOSAL-PLAN", "PROPOSAL-END" } },
    .{ .slug = "operations-dashboard", .html = @embedFile("fixtures/operations-dashboard.html"), .pages = 1, .margin_mm = 9, .landscape = true, .anchors = &.{ "OPS-DASHBOARD", "OPS-END", "GOTOWE" } },
};

const LanguageFixture = struct {
    slug: []const u8,
    label: []const u8,
    lang: []const u8,
    font: []const u8,
    pdf_font: []const u8,
    rtl: bool = false,
    heading: []const u8,
    sample: []const u8,
    paragraph: []const u8,
    webkit_extraction: ?struct { heading: []const u8, sample: []const u8 } = null,
};

const language_fixtures = [_]LanguageFixture{
    .{
        .slug = "arabic",
        .label = "Arabic (RTL)",
        .lang = "ar",
        .font = "Noto Naskh Arabic",
        .pdf_font = "NotoNaskhArabic",
        .rtl = true,
        .heading = "تقرير باللغة العربية",
        .sample = "مرحبا بالعالم",
        .paragraph = "هذا تقرير عربي لاختبار اتجاه النص من اليمين إلى اليسار. نتحقق من اتصال الحروف والتفاف الأسطر والأرقام. مرجع التقرير DOC-2026 والمبلغ 12345.",
    },
    .{
        .slug = "chinese",
        .label = "Chinese (Simplified)",
        .lang = "zh-CN",
        .font = "Noto Sans CJK SC",
        .pdf_font = "NotoSansCJKsc",
        .heading = "中文文档排版报告",
        .sample = "中文排版测试",
        .paragraph = "这份中文文档用于检查汉字显示、段落换行、标点符号和表格布局。我们比较两个渲染器的字体与页面内容，确保文字没有丢失。文档编号 DOC-2026，金额为 12345。",
    },
    .{
        .slug = "japanese",
        .label = "Japanese",
        .lang = "ja",
        .font = "Noto Sans CJK JP",
        .pdf_font = "NotoSansCJKjp",
        .heading = "日本語文書の表示確認",
        .sample = "日本語の文章",
        .paragraph = "この文書では漢字、ひらがな、カタカナと句読点の表示を確認します。段落の折り返しや表の配置を比較して、文章が欠けていないことを確かめます。文書番号は DOC-2026、金額は 12345 です。",
    },
    .{
        .slug = "korean",
        .label = "Korean",
        .lang = "ko",
        .font = "Noto Sans CJK KR",
        .pdf_font = "NotoSansCJKkr",
        .heading = "한국어 문서 표시 확인",
        .sample = "한국어 문서",
        .paragraph = "이 문서는 한글 글꼴과 문단 줄바꿈을 확인하기 위한 보고서입니다. 표의 정렬과 페이지 구성을 비교하여 글자가 빠지지 않았는지 검사합니다. 문서 번호는 DOC-2026이며 금액은 12345입니다.",
    },
    .{
        .slug = "hebrew",
        .label = "Hebrew (RTL)",
        .lang = "he",
        .font = "Noto Sans Hebrew",
        .pdf_font = "NotoSansHebrew",
        .rtl = true,
        .heading = "דוח בדיקת מסמך בעברית",
        .sample = "שלום עולם",
        .paragraph = "זהו מסמך בעברית לבדיקת כתיבה מימין לשמאל, שבירת שורות וסידור טבלאות. אנו משווים את הגופנים ואת תוכן העמודים כדי לוודא שכל הטקסט נשמר. מספר המסמך הוא DOC-2026 והסכום הוא 12345.",
    },
    .{
        .slug = "hindi",
        .label = "Hindi (Devanagari)",
        .lang = "hi",
        .font = "Noto Sans Devanagari",
        .pdf_font = "NotoSansDevanagari",
        .heading = "हिन्दी दस्तावेज़ की जाँच",
        .sample = "नमस्ते दुनिया",
        .paragraph = "यह दस्तावेज़ देवनागरी अक्षरों, संयुक्त अक्षरों और पंक्तियों के विन्यास की जाँच करता है। हम तालिका और पृष्ठ की सामग्री की तुलना करते हैं ताकि कोई शब्द छूट न जाए। दस्तावेज़ संख्या DOC-2026 है और राशि 12345 है।",
        // WebKit paints these clusters but omits their characters in PDF text extraction.
        .webkit_extraction = .{ .heading = "ह द द तावेज़ क जाँच", .sample = "नम ते नया" },
    },
    .{
        .slug = "thai",
        .label = "Thai",
        .lang = "th",
        .font = "Noto Sans Thai",
        .pdf_font = "NotoSansThai",
        .heading = "รายงานตรวจสอบเอกสารภาษาไทย",
        .sample = "ภาษาไทย",
        .paragraph = "เอกสารนี้ใช้ตรวจสอบตัวอักษรไทย สระ วรรณยุกต์ และการตัดบรรทัด เราเปรียบเทียบแบบอักษรและตารางเพื่อให้แน่ใจว่าข้อความแสดงครบถ้วน หมายเลขเอกสารคือ DOC-2026 และจำนวนเงินคือ 12345",
    },
    .{
        .slug = "georgian",
        .label = "Georgian",
        .lang = "ka",
        .font = "Noto Sans Georgian",
        .pdf_font = "NotoSansGeorgian",
        .heading = "ქართული დოკუმენტის შემოწმება",
        .sample = "ქართული ენა",
        .paragraph = "ეს დოკუმენტი ამოწმებს ქართული ასოების ჩვენებას, ტექსტის გადატანას და ცხრილის განლაგებას. ვადარებთ შრიფტებსა და გვერდების შინაარსს, რათა არცერთი სიტყვა არ დაიკარგოს. დოკუმენტის ნომერია DOC-2026 და თანხაა 12345.",
    },
};

fn previewIndex(options: []const u8) ![]u8 {
    var languages: std.ArrayList(u8) = .empty;
    defer languages.deinit(std.testing.allocator);
    for (language_fixtures) |fixture| {
        const entry = try std.fmt.allocPrint(std.testing.allocator, "<option value=\"language-{s}\" data-file=\"preview-language-{s}.pdf\" data-summary=\"{s}: 2 pages per backend; {s}; native strict glyph checks; font {s}.{s}\">{s}</option>\n", .{ fixture.slug, fixture.slug, fixture.label, if (fixture.rtl) "RTL with mixed Latin/numbers" else "LTR", fixture.font, if (fixture.webkit_extraction != null) " Known WebKit limitation: PDF text extraction loses some Devanagari cluster characters; inspect the rendered PDF too." else "", fixture.label });
        defer std.testing.allocator.free(entry);
        try languages.appendSlice(std.testing.allocator, entry);
    }
    const template = try std.mem.replaceOwned(u8, std.testing.allocator, @embedFile("fixtures/preview-index.html"), "{{OPTIONS}}", options);
    defer std.testing.allocator.free(template);
    return std.mem.replaceOwned(u8, std.testing.allocator, template, "{{LANGUAGES}}", languages.items);
}

fn languageHtml(fixture: LanguageFixture) ![]u8 {
    var html = try std.testing.allocator.dupe(u8, @embedFile("fixtures/language-report.html"));
    errdefer std.testing.allocator.free(html);
    const probes = if (fixture.rtl)
        "<p class='probe' dir='ltr' style='direction:ltr;text-align:start;'>LTRProbe</p>" ++
            "<p class='probe' dir='rtl' style='direction:rtl;text-align:start;'>RTLProbe</p>"
    else
        "";
    for ([_][2][]const u8{
        .{ "{{LANG}}", fixture.lang },     .{ "{{DIRECTION}}", if (fixture.rtl) "rtl" else "ltr" },
        .{ "{{LABEL}}", fixture.label },   .{ "{{FONT}}", fixture.font },
        .{ "{{SLUG}}", fixture.slug },     .{ "{{HEADING}}", fixture.heading },
        .{ "{{SAMPLE}}", fixture.sample }, .{ "{{PARAGRAPH}}", fixture.paragraph },
        .{ "{{PROBES}}", probes },
    }) |replacement| {
        const replaced = try std.mem.replaceOwned(u8, std.testing.allocator, html, replacement[0], replacement[1]);
        std.testing.allocator.free(html);
        html = replaced;
    }
    return html;
}

fn normalizedPdfText(text: []const u8) ![]u8 {
    var result: std.ArrayList(u8) = .empty;
    errdefer result.deinit(std.testing.allocator);
    // PDF text may use Arabic presentation forms and inserted bidi controls.
    const compatible = c.g_utf8_normalize(text.ptr, @intCast(text.len), c.G_NORMALIZE_ALL_COMPOSE) orelse return error.InvalidPdfUnicode;
    defer c.g_free(compatible);
    var iterator = (try std.unicode.Utf8View.init(std.mem.span(compatible))).iterator();
    while (iterator.nextCodepointSlice()) |bytes| {
        const codepoint = try std.unicode.utf8Decode(bytes);
        if (codepoint <= 0x7f and std.ascii.isWhitespace(@intCast(codepoint))) continue;
        if ((codepoint >= 0x202a and codepoint <= 0x202e) or (codepoint >= 0x2066 and codepoint <= 0x2069)) continue;
        try result.appendSlice(std.testing.allocator, bytes);
    }
    return result.toOwnedSlice(std.testing.allocator);
}

fn checkLanguagePdf(path: []const u8, fixture: LanguageFixture, backend: PreviewBackend) !void {
    const first = try std.fmt.allocPrint(std.testing.allocator, "LANG-{s}-START", .{fixture.slug});
    defer std.testing.allocator.free(first);
    const last = try std.fmt.allocPrint(std.testing.allocator, "LANG-{s}-END", .{fixture.slug});
    defer std.testing.allocator.free(last);
    try checkDocument(path, .{ .slug = fixture.slug, .html = "", .pages = 2, .margin_mm = 18, .anchors = &.{ first, last, "DOC-2026", "12345" } }, switch (backend) {
        .native => .native,
        .webkit => .webkit,
    });
    const text = try runTool(.{ .argv = &.{ "pdftotext", "-layout", path, "-" } });
    defer std.testing.allocator.free(text.stdout);
    defer std.testing.allocator.free(text.stderr);
    try std.testing.expect(text.term.success());
    const expected = try normalizedPdfText(fixture.sample);
    defer std.testing.allocator.free(expected);
    const heading = try normalizedPdfText(fixture.heading);
    defer std.testing.allocator.free(heading);
    var pages = std.mem.splitScalar(u8, text.stdout, '\x0c');
    for (0..2) |page| {
        const contents = pages.next() orelse return error.MissingPdfPageText;
        const normalized = try normalizedPdfText(contents);
        defer std.testing.allocator.free(normalized);
        var complete = std.mem.indexOf(u8, normalized, expected) != null and std.mem.indexOf(u8, normalized, heading) != null;
        if (!complete and backend == .webkit) {
            if (fixture.webkit_extraction) |known| {
                const known_sample = try normalizedPdfText(known.sample);
                defer std.testing.allocator.free(known_sample);
                const known_heading = try normalizedPdfText(known.heading);
                defer std.testing.allocator.free(known_heading);
                complete = std.mem.indexOf(u8, normalized, known_sample) != null and std.mem.indexOf(u8, normalized, known_heading) != null;
                if (complete) std.log.warn("webkit/{s}/page{d}: confirmed known PDF text-extraction loss in Devanagari clusters; native checks still require the complete source text", .{ fixture.slug, page + 1 });
            }
        }
        if (!complete) std.log.warn("{s}/{s}/page{d}: missing script text: {s}", .{ @tagName(backend), fixture.slug, page + 1, contents });
        try std.testing.expect(complete);
    }
    const fonts = try runTool(.{ .argv = &.{ "pdffonts", path } });
    defer std.testing.allocator.free(fonts.stdout);
    defer std.testing.allocator.free(fonts.stderr);
    try std.testing.expect(fonts.term.success());
    if (std.ascii.findIgnoreCase(fonts.stdout, fixture.pdf_font) == null) std.log.warn("{s}/{s}: unexpected fonts: {s}", .{ @tagName(backend), fixture.slug, fonts.stdout });
    try std.testing.expect(std.ascii.findIgnoreCase(fonts.stdout, fixture.pdf_font) != null);
    if (fixture.rtl) {
        const bbox = try pdfBbox(path);
        defer std.testing.allocator.free(bbox);
        const left = try pdfWord(bbox, "LTRProbe");
        const right = try pdfWord(bbox, "RTLProbe");
        try std.testing.expect(right.x > left.x + 100);
        const page = bbox[(std.mem.indexOf(u8, bbox, "<page ") orelse return error.InvalidPdfBbox)..];
        try std.testing.expect((try pdfWord(bbox, "Reference")).x < (try bboxAttribute(page, "width")) / 2);
    }
}

fn renderWebkitDocument(html: []const u8, fixture: DocumentFixture, name: []const u8) !void {
    try file_io.writeFileAbsolute(input_path, html);
    defer file_io.deleteFileAbsolute(input_path) catch {};
    const orientation = if (fixture.landscape) "landscape" else "portrait";
    const letter = fixture.width_mm == 215.9;
    const paper = if (letter) "Letter" else "A4";
    const settings = try std.fmt.allocPrintSentinel(std.testing.allocator, "[Page Setup]\nPPDName={s}\nDisplayName={s}\nWidth={d}\nHeight={d}\nMarginTop={d}\nMarginBottom={d}\nMarginLeft={d}\nMarginRight={d}\nOrientation={s}\n[Print Settings]\norientation={s}\nresolution=300\npaper-format={s}\npaper-width={d}\npaper-height={d}\n", .{ paper, paper, fixture.width_mm, fixture.height_mm, fixture.margin_mm, fixture.margin_mm, fixture.margin_mm, fixture.margin_mm, orientation, orientation, if (letter) "na_letter" else "iso_a4", fixture.width_mm, fixture.height_mm }, 0);
    defer std.testing.allocator.free(settings);
    api.zhtml2pdf(input_uri, settings, null);
    const pdf = try takePdf();
    defer std.testing.allocator.free(pdf);
    try writePdfPreview(pdf, name, .webkit);
}

fn documentHtml(fixture: DocumentFixture) ![]u8 {
    if (std.mem.indexOf(u8, fixture.html, "{{RASTER}}") == null) return std.testing.allocator.dupe(u8, fixture.html);
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try temporaryPath(&tmp, "landscape.png");
    defer std.testing.allocator.free(path);
    try makeRaster(path, true);
    const bytes = try file_io.readFileAlloc(std.testing.allocator, path, 1024 * 1024);
    defer std.testing.allocator.free(bytes);
    const source = try dataImage("image/png", bytes);
    defer std.testing.allocator.free(source);
    return std.mem.replaceOwned(u8, std.testing.allocator, fixture.html, "{{RASTER}}", source);
}

fn checkDocument(path: []const u8, fixture: DocumentFixture, backend: enum { native, webkit }) !void {
    const bbox = try pdfBbox(path);
    defer std.testing.allocator.free(bbox);
    try std.testing.expectEqual(fixture.pages, std.mem.count(u8, bbox, "<page "));
    for (fixture.anchors) |word| _ = try pdfWord(bbox, word);
    try expectWordsWithinPages(bbox);
    const page = bbox[(std.mem.indexOf(u8, bbox, "<page ") orelse return error.InvalidPdfBbox)..];
    const width = (if (fixture.landscape) fixture.height_mm else fixture.width_mm) * 72 / 25.4;
    const height = (if (fixture.landscape) fixture.width_mm else fixture.height_mm) * 72 / 25.4;
    // GTK rounds the physical paper size to whole PDF points.
    try std.testing.expectApproxEqAbs(if (backend == .webkit) @round(width) else width, try bboxAttribute(page, "width"), 0.1);
    try std.testing.expectApproxEqAbs(if (backend == .webkit) @round(height) else height, try bboxAttribute(page, "height"), 0.1);
    const info = try runTool(.{ .argv = &.{ "pdfinfo", path } });
    defer std.testing.allocator.free(info.stdout);
    defer std.testing.allocator.free(info.stderr);
    try std.testing.expect(info.term.success());
    try std.testing.expectEqualStrings("zhtml2pdf", try pdfInfoField(info.stdout, "Producer"));
    try std.testing.expect((try pdfInfoField(info.stdout, "Title")).len > 0);
    if (std.mem.eql(u8, fixture.slug, "product-brochure")) {
        const images = try runTool(.{ .argv = &.{ "pdfimages", "-list", path } });
        defer std.testing.allocator.free(images.stdout);
        defer std.testing.allocator.free(images.stderr);
        try std.testing.expect(images.term.success());
        try std.testing.expect(std.mem.indexOf(u8, images.stdout, " image ") != null);
    }
}

test "fast renderer writes advanced document previews with verified content and pages" {
    for (document_fixtures) |fixture| {
        std.log.debug("advanced document: {s}", .{fixture.slug});
        const html = try documentHtml(fixture);
        defer std.testing.allocator.free(html);
        const name = try std.fmt.allocPrint(std.testing.allocator, "preview-{s}.pdf", .{fixture.slug});
        defer std.testing.allocator.free(name);
        try renderFastPreview(html, name);
        const path = try std.fs.path.join(std.testing.allocator, &.{ native_preview_root, name });
        defer std.testing.allocator.free(path);
        try checkDocument(path, fixture, .native);
    }
}

test "compares advanced document previews with WebKit" {
    api.init_zhtml2pdf();
    defer api.deinit_zhtml2pdf();
    for (document_fixtures) |fixture| {
        const html = try documentHtml(fixture);
        defer std.testing.allocator.free(html);
        const name = try std.fmt.allocPrint(std.testing.allocator, "preview-{s}.pdf", .{fixture.slug});
        defer std.testing.allocator.free(name);
        try renderWebkitDocument(html, fixture, name);
        const path = try std.fs.path.join(std.testing.allocator, &.{ webkit_preview_root, name });
        defer std.testing.allocator.free(path);
        try checkDocument(path, fixture, .webkit);
    }
}

test "fast renderer writes language previews with strict glyph and RTL checks" {
    for (language_fixtures) |fixture| {
        std.log.debug("native language: {s}", .{fixture.label});
        const html = try languageHtml(fixture);
        defer std.testing.allocator.free(html);
        var policy = worker_policy;
        policy.strict_fonts = 1;
        policy.strict_css = 1;
        policy.max_pages = 2;
        const result = try supervised(html, policy);
        defer api.zhtml2pdf_result_free(result);
        if (result.status != .ok) std.log.warn("{s}: {s}: {s}", .{ fixture.slug, @tagName(result.status), result.message });
        try std.testing.expectEqual(api.RenderStatus.ok, result.status);
        try std.testing.expect(std.mem.indexOf(u8, result.message, "missing_glyphs=0") != null);
        const name = try std.fmt.allocPrint(std.testing.allocator, "preview-language-{s}.pdf", .{fixture.slug});
        defer std.testing.allocator.free(name);
        try writePdfPreview(result.pdf, name, .native);
        const path = try std.fs.path.join(std.testing.allocator, &.{ native_preview_root, name });
        defer std.testing.allocator.free(path);
        try checkLanguagePdf(path, fixture, .native);
    }
}

test "compares language previews with WebKit and verifies script fonts and RTL" {
    api.init_zhtml2pdf();
    defer api.deinit_zhtml2pdf();
    for (language_fixtures) |fixture| {
        std.log.debug("WebKit language: {s}", .{fixture.label});
        const html = try languageHtml(fixture);
        defer std.testing.allocator.free(html);
        const name = try std.fmt.allocPrint(std.testing.allocator, "preview-language-{s}.pdf", .{fixture.slug});
        defer std.testing.allocator.free(name);
        try renderWebkitDocument(html, .{ .slug = fixture.slug, .html = html, .pages = 2, .margin_mm = 18, .anchors = &.{} }, name);
        const path = try std.fs.path.join(std.testing.allocator, &.{ webkit_preview_root, name });
        defer std.testing.allocator.free(path);
        try checkLanguagePdf(path, fixture, .webkit);
    }
    const index = try previewIndex("");
    defer std.testing.allocator.free(index);
    try file_io.writeFileAbsolute(preview_root ++ "languages.html", index);
    try std.testing.expectEqual(language_fixtures.len, std.mem.count(u8, index, "<option "));
}

test "fast renderer preserves content across HTML and Unicode variants" {
    defer file_io.deleteFileAbsolute(variant_path) catch {};
    const cases = [_]struct {
        name: []const u8,
        body: []const u8,
        expected: []const []const u8,
    }{
        .{ .name = "bare text", .body = "Bare text", .expected = &.{ "Bare", "text" } },
        .{ .name = "inline adjacency", .body = "One<span>Two</span> <b>Three</b>", .expected = &.{ "OneTwo", "Three" } },
        .{ .name = "line breaks", .body = "First<br>Second<br><em>Third</em>", .expected = &.{ "First", "Second", "Third" } },
        .{ .name = "nested mixed blocks", .body = "<div>Before<section><p>Middle <strong>Bold</strong></p></section>After</div>", .expected = &.{ "Before", "Middle", "Bold", "After" } },
        .{ .name = "whitespace and entities", .body = "  Alpha \n\t Beta &lt; &#169; Gamma&nbsp;Delta ", .expected = &.{ "Alpha", "Beta", "Gamma", "Delta", "©" } },
        .{ .name = "Polish", .body = "<p>Zażółć gęślą jaźń</p>", .expected = &.{ "Zażółć", "gęślą", "jaźń" } },
        .{ .name = "Greek and Cyrillic", .body = "<p>Ελληνικά Привет</p>", .expected = &.{ "Ελληνικά", "Привет" } },
        .{ .name = "lists", .body = "<ul><li>ItemOne</li><li>ItemTwo</li></ul><ol><li>ItemThree</li></ol>", .expected = &.{ "ItemOne", "ItemTwo", "ItemThree" } },
        .{ .name = "recoverable HTML", .body = "<p>Recovered <b>Bold <div>Tail", .expected = &.{ "Recovered", "Bold", "Tail" } },
    };
    for (cases) |case| {
        std.log.debug("variant: content: {s}", .{case.name});
        const html = try variantDocument("", case.body);
        defer std.testing.allocator.free(html);
        const bbox = try renderVariant(html, null);
        defer std.testing.allocator.free(bbox);
        for (case.expected) |word| _ = try pdfWord(bbox, word);
        try expectWordsWithinPages(bbox);
    }
}

test "fast renderer excludes hidden content and external resources" {
    defer file_io.deleteFileAbsolute(variant_path) catch {};
    const html = try variantDocument(
        ".hidden { display: none; }",
        "<script>SECRET_SCRIPT</script><div class=\"hidden\">SECRET_BLOCK <b>SECRET_CHILD</b></div><p>Visible<span class=\"hidden\">SECRET_INLINE</span></p><link rel=\"stylesheet\" href=\"file:///tmp/missing.css\"><img class=\"hidden\" src=\"https://example.invalid/image.png\"><iframe src=\"file:///tmp/missing.html\"></iframe><div>Tail</div>",
    );
    defer std.testing.allocator.free(html);
    const bbox = try renderVariant(html, null);
    defer std.testing.allocator.free(bbox);
    _ = try pdfWord(bbox, "Visible");
    _ = try pdfWord(bbox, "Tail");
    try std.testing.expect(std.mem.indexOf(u8, bbox, "SECRET_") == null);
    try expectWordsWithinPages(bbox);
}

test "fast renderer resolves selector specificity ancestry and inline styles" {
    defer file_io.deleteFileAbsolute(variant_path) catch {};
    const cases = [_]struct {
        name: []const u8,
        css: []const u8,
        body: []const u8 = "<section class=\"parent\"><div class=\"box selected\" id=\"target\">Marker</div></section>",
        color: [3]u8,
    }{
        .{ .name = "class over element", .css = ".box {background:#123;} div {background:white;}", .color = .{ 17, 34, 51 } },
        .{ .name = "id over class", .css = "#target {background:#123;} .box {background:white;}", .color = .{ 17, 34, 51 } },
        .{ .name = "source order", .css = ".box {background:red;} .box {background:#123;}", .color = .{ 17, 34, 51 } },
        .{ .name = "compound classes", .css = "div.box.selected {background:#123;}", .color = .{ 17, 34, 51 } },
        .{ .name = "descendant", .css = ".parent .box {background:#123;}", .color = .{ 17, 34, 51 } },
        .{ .name = "direct child", .css = ".parent > .box {background:#123;}", .color = .{ 17, 34, 51 } },
        .{ .name = "nonmatching ancestor", .css = ".other .box {background:#123;}", .color = .{ 255, 255, 255 } },
        .{ .name = "nonmatching direct child", .css = ".parent > .box {background:#123;}", .body = "<section class=\"parent\"><article><div class=\"box\">Marker</div></article></section>", .color = .{ 255, 255, 255 } },
        .{ .name = "inline over id", .css = "#target {background:red;}", .body = "<div id=\"target\" style=\"background:#123\">Marker</div>", .color = .{ 17, 34, 51 } },
        .{ .name = "comment before selector", .css = "/* ignored rule { color: red; } */ .box {background:#123;}", .color = .{ 17, 34, 51 } },
    };
    for (cases) |case| {
        std.log.debug("variant: selector: {s}", .{case.name});
        const html = try variantDocument(case.css, case.body);
        defer std.testing.allocator.free(html);
        const bbox = try renderVariant(html, null);
        defer std.testing.allocator.free(bbox);
        const word = try pdfWord(bbox, "Marker");
        try expectPdfColor(variant_path, word.x + word.width + 5, word.y + word.height / 2, case.color);
    }
    const html = try variantDocument(".box {font-size: 9pt;}", "<div class=\"box\">Marker</div>");
    defer std.testing.allocator.free(html);
    const bbox = try renderVariant(html, ".box { font-size: 18pt; }");
    defer std.testing.allocator.free(bbox);
    try std.testing.expect((try pdfWord(bbox, "Marker")).height > 20);
}

test "fast renderer applies nth-child rules only to matching rows" {
    defer file_io.deleteFileAbsolute(variant_path) catch {};
    const cases = [_]struct { selector: []const u8, colored: []const usize }{
        .{ .selector = "tr:nth-child(odd)", .colored = &.{ 1, 3 } },
        .{ .selector = "tr:nth-child(even)", .colored = &.{2} },
        .{ .selector = "tr:nth-child(3)", .colored = &.{3} },
    };
    for (cases) |case| {
        const css = try std.mem.concat(std.testing.allocator, u8, &.{
            "table {width:100%;} td {padding:5pt;} ", case.selector, " {background:#123;}",
        });
        defer std.testing.allocator.free(css);
        const html = try variantDocument(css, "<table><tbody>\n<!-- not a row --><tr><td>RowOne</td></tr>\n<tr><td>RowTwo</td></tr><tr><td>RowThree</td></tr></tbody></table>");
        defer std.testing.allocator.free(html);
        const bbox = try renderVariant(html, null);
        defer std.testing.allocator.free(bbox);
        for ([_][]const u8{ "RowOne", "RowTwo", "RowThree" }, 1..) |label, index| {
            const word = try pdfWord(bbox, label);
            try expectPdfColor(variant_path, word.x - 3, word.y + word.height / 2, if (std.mem.indexOfScalar(usize, case.colored, index) != null) .{ 17, 34, 51 } else .{ 255, 255, 255 });
        }
    }
}

test "fast renderer converts length units and margin padding shorthands" {
    defer file_io.deleteFileAbsolute(variant_path) catch {};
    const cases = [_]struct { css: []const u8, x: f64, border_end: ?f64 = null }{
        .{ .css = ".box {margin-left:16px;}", .x = 30 },
        .{ .css = ".box {margin-left:12pt;}", .x = 30 },
        .{ .css = ".box {margin-left:25.4mm;}", .x = 90 },
        .{ .css = ".box {margin-left:2.54cm;}", .x = 90 },
        .{ .css = ".box {margin-left:1in;}", .x = 90 },
        .{ .css = ".box {font-size:12pt;margin-left:2em;}", .x = 42 },
        .{ .css = ".box {margin:4pt; padding:2pt;}", .x = 24 },
        .{ .css = ".box {margin:4pt 8pt; padding:2pt 3pt;}", .x = 29 },
        .{ .css = ".box {margin:4pt 8pt 12pt; padding:2pt 3pt 5pt;}", .x = 29 },
        .{ .css = ".box {margin:4pt 8pt 12pt 16pt; padding:2pt 3pt 5pt 7pt;}", .x = 41 },
        .{ .css = ".box {margin:12px;padding:4px;} .box div {margin:0;padding:0;}", .x = 30 },
        .{ .css = ".box {width:100pt;padding:5pt;border:2pt solid #123;box-sizing:border-box;}", .x = 25, .border_end = 118 },
        .{ .css = ".box {width:100pt;padding:5pt;border:2pt solid #123;}", .x = 25, .border_end = 132 },
    };
    for (cases) |case| {
        const html = try variantDocument(case.css, "<section class=\"box\"><div>Marker</div></section>");
        defer std.testing.allocator.free(html);
        const bbox = try renderVariant(html, null);
        defer std.testing.allocator.free(bbox);
        const marker = try pdfWord(bbox, "Marker");
        try std.testing.expectApproxEqAbs(case.x, marker.x, 0.1);
        if (case.border_end) |end| {
            try expectPdfColor(variant_path, end - 1, marker.y + marker.height / 2, .{ 17, 34, 51 });
            try expectPdfColor(variant_path, end + 1, marker.y + marker.height / 2, .{ 255, 255, 255 });
        }
    }
}

test "fast renderer handles font shorthands percentages and invalid sizes" {
    defer file_io.deleteFileAbsolute(variant_path) catch {};
    const cases = [_]struct { name: []const u8, css: []const u8, height_ratio: f64, line_gap: f64 }{
        .{ .name = "compact shorthand", .css = ".box {font:16px/1.5 \"DejaVu Sans\";}", .height_ratio = 1, .line_gap = 18 },
        .{ .name = "space before slash", .css = ".box {font:16px /1.5 \"DejaVu Sans\";}", .height_ratio = 1, .line_gap = 18 },
        .{ .name = "spaces around slash", .css = ".box {font:16px / 1.5 \"DejaVu Sans\";}", .height_ratio = 1, .line_gap = 18 },
        .{ .name = "relative font size", .css = ".box {font-size:200%;line-height:1.5;}", .height_ratio = 1.5, .line_gap = 27 },
        .{ .name = "percentage line height", .css = ".box {font-size:12pt;line-height:150%;}", .height_ratio = 1, .line_gap = 18 },
        .{ .name = "absolute line height", .css = ".box {font-size:12pt;line-height:24pt;}", .height_ratio = 1, .line_gap = 24 },
        .{ .name = "inherited absolute line height", .css = "body {line-height:18pt;} .box {font-size:24pt;}", .height_ratio = 2, .line_gap = 18 },
        .{ .name = "negative font size ignored", .css = ".box {font-size:12pt;font-size:-10px;line-height:1.5;}", .height_ratio = 1, .line_gap = 18 },
    };
    for (cases) |case| {
        std.log.debug("variant: font: {s}", .{case.name});
        const css = try std.mem.concat(std.testing.allocator, u8, &.{ ".reference {font-size:12pt;} ", case.css });
        defer std.testing.allocator.free(css);
        const html = try variantDocument(
            css,
            "<div class=\"reference\">Reference</div><div class=\"box\">First<br>Second</div>",
        );
        defer std.testing.allocator.free(html);
        const bbox = try renderVariant(html, null);
        defer std.testing.allocator.free(bbox);
        const first = try pdfWord(bbox, "First");
        const second = try pdfWord(bbox, "Second");
        const reference = try pdfWord(bbox, "Reference");
        try std.testing.expectApproxEqAbs(case.height_ratio, first.height / reference.height, 0.02);
        try std.testing.expectApproxEqAbs(case.line_gap, second.y - first.y, 0.1);
        try expectWordsWithinPages(bbox);
    }
}

test "fast renderer lays out grids flex and auto margins" {
    defer file_io.deleteFileAbsolute(variant_path) catch {};
    const cases = [_]struct { name: []const u8, css: []const u8, body: []const u8, gap: f64 }{
        .{ .name = "two-column grid", .css = ".columns {display:grid;grid-template-columns:1fr 1fr;gap:12pt;}", .body = "<div class=\"columns\"><div>Left</div><div>Right</div></div>", .gap = (559.28 + 12) / 2.0 },
        .{ .name = "three-column grid", .css = ".columns {display:grid;grid-template-columns:1fr 1fr 1fr;gap:12pt;}", .body = "<div class=\"columns\"><div>Left</div><div>Middle</div><div>Right</div><div>Nextrow</div></div>", .gap = (559.28 + 12) * 2 / 3.0 },
        .{ .name = "flex gap", .css = ".columns {display:flex;gap:12pt;}", .body = "<div class=\"columns\"><div>Left</div><div>Right</div></div>", .gap = (559.28 + 12) / 2.0 },
    };
    for (cases) |case| {
        const html = try variantDocument(case.css, case.body);
        defer std.testing.allocator.free(html);
        const bbox = try renderVariant(html, null);
        defer std.testing.allocator.free(bbox);
        const left = try pdfWord(bbox, "Left");
        const right = try pdfWord(bbox, "Right");
        try std.testing.expectApproxEqAbs(left.y, right.y, 0.1);
        try std.testing.expectApproxEqAbs(case.gap, right.x - left.x, 0.1);
        if (std.mem.eql(u8, case.name, "three-column grid")) {
            const next = try pdfWord(bbox, "Nextrow");
            try std.testing.expectApproxEqAbs(left.x, next.x, 0.1);
            try std.testing.expect(next.y > left.y + 12);
        }
    }
    const html = try variantDocument(
        ".center {width:100pt;margin:0 auto;} .right {width:100pt;margin-left:auto;} .half {width:50%;margin-left:auto;}",
        "<div class=\"center\">Center</div><div class=\"right\">Right</div><div class=\"half\">Half</div>",
    );
    defer std.testing.allocator.free(html);
    const bbox = try renderVariant(html, null);
    defer std.testing.allocator.free(bbox);
    try std.testing.expectApproxEqAbs(18 + (559.28 - 100) / 2.0, (try pdfWord(bbox, "Center")).x, 0.1);
    try std.testing.expectApproxEqAbs(18 + 559.28 - 100, (try pdfWord(bbox, "Right")).x, 0.1);
    try std.testing.expectApproxEqAbs(18 + 559.28 / 2.0, (try pdfWord(bbox, "Half")).x, 0.1);
}

test "fast renderer keeps empty and wrapped table cells aligned" {
    defer file_io.deleteFileAbsolute(variant_path) catch {};
    const html = try variantDocument(
        "table {width:120pt;border-collapse:collapse;} td {padding:3pt;} .number {white-space:nowrap;text-align:right;}",
        "<table><tr><td></td><td>Second</td><td>Third</td></tr><tr><td>Alpha Beta Gamma Delta</td><td></td><td class=\"number\">123.45</td></tr><tr><td>Last</td><td>Middle</td></tr></table><div>After</div>",
    );
    defer std.testing.allocator.free(html);
    const bbox = try renderVariant(html, null);
    defer std.testing.allocator.free(bbox);
    const second = try pdfWord(bbox, "Second");
    const third = try pdfWord(bbox, "Third");
    try std.testing.expectApproxEqAbs(second.y, third.y, 0.1);
    try std.testing.expect(third.x > second.x);
    const alpha = try pdfWord(bbox, "Alpha");
    const delta = try pdfWord(bbox, "Delta");
    try std.testing.expect(delta.y > alpha.y);
    try std.testing.expect((try pdfWord(bbox, "Last")).y > delta.y);
    try std.testing.expect((try pdfWord(bbox, "After")).y > (try pdfWord(bbox, "Middle")).y);
    _ = try pdfWord(bbox, "123.45");
    try expectWordsWithinPages(bbox);
}

test "fast renderer paginates long text and repeats table headers" {
    defer file_io.deleteFileAbsolute(variant_path) catch {};
    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(std.testing.allocator);
    try text.appendSlice(std.testing.allocator, "<p>");
    for (0..100) |index| {
        const line = try std.fmt.allocPrint(std.testing.allocator, "Line{d:0>3}<br>", .{index});
        defer std.testing.allocator.free(line);
        try text.appendSlice(std.testing.allocator, line);
    }
    try text.appendSlice(std.testing.allocator, "</p>");
    const html = try variantDocument("p {line-height:18pt;margin:0;}", text.items);
    defer std.testing.allocator.free(html);
    const bbox = try renderVariant(html, null);
    defer std.testing.allocator.free(bbox);
    try std.testing.expectEqual(@as(usize, 3), std.mem.count(u8, bbox, "<page "));
    for (0..100) |index| {
        const label = try std.fmt.allocPrint(std.testing.allocator, "Line{d:0>3}", .{index});
        defer std.testing.allocator.free(label);
        _ = try pdfWord(bbox, label);
    }
    try expectWordsWithinPages(bbox);

    text.clearRetainingCapacity();
    try text.appendSlice(std.testing.allocator, "<table><thead><tr><th>Header</th></tr></thead><tbody>");
    for (0..100) |index| {
        const row = try std.fmt.allocPrint(std.testing.allocator, "<tr><td>Row{d:0>3}</td></tr>", .{index});
        defer std.testing.allocator.free(row);
        try text.appendSlice(std.testing.allocator, row);
    }
    try text.appendSlice(std.testing.allocator, "</tbody></table>");
    const table_html = try variantDocument("table {width:100%;} th,td {padding:6pt;}", text.items);
    defer std.testing.allocator.free(table_html);
    const table_bbox = try renderVariant(table_html, null);
    defer std.testing.allocator.free(table_bbox);
    const pages = std.mem.count(u8, table_bbox, "<page ");
    try std.testing.expect(pages >= 3);
    try std.testing.expectEqual(pages, std.mem.count(u8, table_bbox, ">Header</word>"));
    for (0..100) |index| {
        const label = try std.fmt.allocPrint(std.testing.allocator, "Row{d:0>3}", .{index});
        defer std.testing.allocator.free(label);
        try std.testing.expectEqual(@as(usize, 1), std.mem.count(u8, table_bbox, label));
        _ = try pdfWord(table_bbox, label);
    }
    try expectWordsWithinPages(table_bbox);
}

test "fast renderer avoids blank pages around explicit page breaks" {
    defer file_io.deleteFileAbsolute(variant_path) catch {};
    const cases = [_]struct { body: []const u8, pages: usize, css: []const u8 = "" }{
        .{ .body = "<div style=\"break-before:page\">First</div>", .pages = 1 },
        .{ .body = "<div style=\"break-before:page\">First</div>", .pages = 1, .css = "body {background:#eee;}" },
        .{ .body = "<div style=\"break-after:page\">Last</div>", .pages = 1 },
        .{ .body = "<div style=\"break-after:page\">First</div><div style=\"break-before:page\">Second</div>", .pages = 2 },
    };
    for (cases) |case| {
        const html = try variantDocument(case.css, case.body);
        defer std.testing.allocator.free(html);
        const bbox = try renderVariant(html, null);
        defer std.testing.allocator.free(bbox);
        try std.testing.expectEqual(case.pages, std.mem.count(u8, bbox, "<page "));
        try expectWordsWithinPages(bbox);
    }
}

test "fast renderer rejects invalid input and remains reusable" {
    defer file_io.deleteFileAbsolute(input_path) catch {};
    const invalid = [_]?[*:0]const u8{
        null,                                             "https://example.invalid/input", "data:text/html,Hello", "file://remote.invalid/tmp/zhtml2pdf-integration-input.html",
        "file:///tmp/zhtml2pdf-nonexistent-variant.html", "file:///tmp/%ZZ.html",
    };
    for (invalid) |uri| {
        try file_io.writeFileAbsolute(input_path, "<p>Must not render</p>");
        api.renderTrustedForTesting(uri, null);
        try std.testing.expectEqual(@as(c_int, 0), api.zhtml2pdf_base64_content_size());
        try std.testing.expect(api.zhtml2pdf_base64_content() == null);
        try std.testing.expectEqual(@as(c.gboolean, 0), api.zhtml2pdf_is_converting());
        api.zhtml2pdf_base64_content_free();
        const pdf = try renderFastPdf("<p>Recovery</p>", null);
        std.testing.allocator.free(pdf);
    }
    for ([_][]const u8{ "", " \t\n" }) |html| {
        try file_io.writeFileAbsolute(input_path, html);
        api.renderTrustedForTesting(input_uri, null);
        try std.testing.expectEqual(@as(c_int, 0), api.zhtml2pdf_base64_content_size());
        api.zhtml2pdf_base64_content_free();
    }
    const path = "/tmp/zhtml2pdf input with space.html";
    defer file_io.deleteFileAbsolute(path) catch {};
    try file_io.writeFileAbsolute(path, "<p>EncodedPath</p>");
    api.renderTrustedForTesting("file:///tmp/zhtml2pdf%20input%20with%20space.html", null);
    try std.testing.expect(api.zhtml2pdf_base64_content_size() > 0);
    api.zhtml2pdf_base64_content_free();
    api.renderTrustedForTesting("file://localhost/tmp/zhtml2pdf%20input%20with%20space.html", null);
    try std.testing.expect(api.zhtml2pdf_base64_content_size() > 0);
    api.zhtml2pdf_base64_content_free();
}

test "fast renderer rejects files at and above its input limit" {
    const limit = 32 * 1024 * 1024;
    const html = try std.testing.allocator.alloc(u8, limit + 1);
    defer std.testing.allocator.free(html);
    @memset(html, ' ');
    defer file_io.deleteFileAbsolute(input_path) catch {};
    for ([_]usize{ limit, limit + 1 }) |size| {
        try file_io.writeFileAbsolute(input_path, html[0..size]);
        api.renderTrustedForTesting(input_uri, null);
        try std.testing.expectEqual(@as(c_int, 0), api.zhtml2pdf_base64_content_size());
        try std.testing.expect(api.zhtml2pdf_base64_content() == null);
        api.zhtml2pdf_base64_content_free();
    }
    const pdf = try renderFastPdf("<p>Recovery</p>", null);
    std.testing.allocator.free(pdf);
}

test "fast renderer rejects extreme CSS geometry without crashing" {
    const cases = [_][]const u8{
        "body {font-size:999999999999px;}",
        "body {width:999999999999px;}",
        "body {line-height:999999999999;}",
        "body {letter-spacing:999999999999px;}",
        "@page {margin:999999999999px;}",
        "@page {margin:500pt;}",
        "@page {margin:-10pt;}",
    };
    defer file_io.deleteFileAbsolute(input_path) catch {};
    for (cases) |css| {
        const html = try variantDocument(css, "Marker");
        defer std.testing.allocator.free(html);
        try file_io.writeFileAbsolute(input_path, html);
        api.renderTrustedForTesting(input_uri, null);
        try std.testing.expectEqual(@as(c_int, 0), api.zhtml2pdf_base64_content_size());
        try std.testing.expectEqual(@as(c.gboolean, 0), api.zhtml2pdf_is_converting());
        api.zhtml2pdf_base64_content_free();
        const pdf = try renderFastPdf("<p>Recovery</p>", null);
        std.testing.allocator.free(pdf);
    }
}

test "fast renderer preserves empty documents and resets PDF metadata" {
    defer file_io.deleteFileAbsolute(variant_path) catch {};
    const cases = [_]struct { html: []const u8, title: ?[]const u8 }{
        .{ .html = "<html><head><meta charset=\"utf-8\"><title>  First &amp;\n Łódź  </title></head><body></body></html>", .title = "First & Łódź" },
        .{ .html = "<html><head><title>Second</title></head><body></body></html>", .title = "Second" },
        .{ .html = "<html><head></head><body></body></html>", .title = null },
    };
    for (cases) |case| {
        const bbox = try renderVariant(case.html, null);
        defer std.testing.allocator.free(bbox);
        try std.testing.expectEqual(@as(usize, 1), std.mem.count(u8, bbox, "<page "));
        try std.testing.expectEqual(@as(usize, 0), std.mem.count(u8, bbox, "<word "));
        const info = try runTool(.{ .argv = &.{ "pdfinfo", variant_path } });
        defer std.testing.allocator.free(info.stdout);
        defer std.testing.allocator.free(info.stderr);
        try std.testing.expect(info.term.success());
        try std.testing.expectEqualStrings("zhtml2pdf", try pdfInfoField(info.stdout, "Producer"));
        try std.testing.expectEqualStrings(try pdfInfoField(info.stdout, "CreationDate"), try pdfInfoField(info.stdout, "ModDate"));
        if (case.title) |title| {
            try std.testing.expectEqualStrings(title, try pdfInfoField(info.stdout, "Title"));
        } else {
            try std.testing.expectError(error.MissingPdfMetadata, pdfInfoField(info.stdout, "Title"));
        }
    }
}

test "fast renderer cancels active work and can render again" {
    var body: std.ArrayList(u8) = .empty;
    defer body.deinit(std.testing.allocator);
    for (0..2000) |_| try body.appendSlice(std.testing.allocator, "<p>Cancellation workload</p>");
    const html = try variantDocument("", body.items);
    defer std.testing.allocator.free(html);
    try file_io.writeFileAbsolute(input_path, html);
    defer file_io.deleteFileAbsolute(input_path) catch {};
    var finished: std.atomic.Value(bool) = .init(false);
    var result_size: std.atomic.Value(c_int) = .init(-1);
    const worker = try std.Thread.spawn(.{}, struct {
        fn run(done: *std.atomic.Value(bool), size: *std.atomic.Value(c_int)) void {
            defer done.store(true, .release);
            defer api.zhtml2pdf_base64_content_free();
            api.renderTrustedForTesting(input_uri, null);
            size.store(api.zhtml2pdf_base64_content_size(), .release);
        }
    }.run, .{ &finished, &result_size });
    const deadline = c.g_get_monotonic_time() + 5_000_000;
    while (api.zhtml2pdf_is_converting() == 0 and !finished.load(.acquire) and c.g_get_monotonic_time() < deadline) {
        std.Thread.yield() catch {};
    }
    const was_active = api.zhtml2pdf_is_converting();
    api.zhtml2pdf_cancel();
    worker.join();
    try std.testing.expectEqual(@as(c.gboolean, 1), was_active);
    try std.testing.expectEqual(@as(c_int, 0), result_size.load(.acquire));
    try std.testing.expectEqual(@as(c.gboolean, 0), api.zhtml2pdf_is_converting());
    const pdf = try renderFastPdf("<p>After cancellation</p>", null);
    std.testing.allocator.free(pdf);
}

test "fast renderer serializes repeated conversions without a GTK loop" {
    try file_io.writeFileAbsolute(input_path, "<p>Concurrent render</p>");
    defer file_io.deleteFileAbsolute(input_path) catch {};
    const Worker = struct {
        fn run(success: *std.atomic.Value(usize)) void {
            for (0..8) |_| {
                api.renderTrustedForTesting(input_uri, null);
                defer api.zhtml2pdf_base64_content_free();
                const size = api.zhtml2pdf_base64_content_size();
                if (size <= 0) return;
                const ptr = api.zhtml2pdf_base64_content() orelse return;
                const encoded = ptr[0..@intCast(size)];
                const length = std.base64.standard.Decoder.calcSizeForSlice(encoded) catch return;
                const decoded = std.heap.page_allocator.alloc(u8, length) catch return;
                defer std.heap.page_allocator.free(decoded);
                std.base64.standard.Decoder.decode(decoded, encoded) catch return;
                if (!std.mem.startsWith(u8, decoded, "%PDF-")) return;
                _ = success.fetchAdd(1, .acq_rel);
            }
        }
    };
    var successful: std.atomic.Value(usize) = .init(0);
    var threads: [4]std.Thread = undefined;
    var spawned: usize = 0;
    defer for (threads[0..spawned]) |thread| thread.join();
    for (&threads) |*thread| {
        thread.* = try std.Thread.spawn(.{}, Worker.run, .{&successful});
        spawned += 1;
    }
    for (threads) |thread| thread.join();
    spawned = 0;
    try std.testing.expectEqual(@as(usize, 32), successful.load(.acquire));
    api.zhtml2pdf_base64_content_free();
    api.zhtml2pdf_base64_content_free();
    const pdf = try renderFastPdf("<p>After threads</p>", null);
    std.testing.allocator.free(pdf);
}

test "compares static box geometry against WebKit" {
    const html =
        \\<!doctype html><html><head><meta charset="utf-8"><style>
        \\@page { size: A4; margin: 6.35mm; }
        \\body { font: 12px/1.5 "DejaVu Sans"; margin: 0; }
        \\h1 { font-size: 18px; margin: 0; }
        \\.columns { display: grid; grid-template-columns: 1fr 1fr; gap: 10mm; margin: 5mm 0; }
        \\table { border-collapse: collapse; width: 100%; }
        \\td { padding: 2mm; border-bottom: 1px solid #cbd5e1; }
        \\#bill .total > td { font-weight: bold; }
        \\footer { margin-top: 5mm; }
        \\.next { break-before: page; }
        \\</style></head><body><div id="bill"><h1>Bill</h1><strong>ABC123</strong>
        \\<section class="columns"><div>Seller<br>AddressA</div><div>Buyer<br>AddressB</div></section>
        \\<table><tr><td>Alpha</td><td>100.00</td></tr><tr class="total"><td>Total</td><td>200.00</td></tr></table>
        \\<footer>Footer <strong>Bold</strong><br>End</footer></div><div class="next">Nextpage</div></body></html>
    ;
    try renderFastPreview(html, "preview-compatibility-fast.pdf");
    defer std.Io.Dir.cwd().deleteFile(std.testing.io, native_preview_root ++ "preview-compatibility-fast.pdf") catch {};
    const fast = try pdfBbox(native_preview_root ++ "preview-compatibility-fast.pdf");
    defer std.testing.allocator.free(fast);
    api.init_zhtml2pdf();
    defer api.deinit_zhtml2pdf();
    try file_io.writeFileAbsolute(input_path, html);
    defer file_io.deleteFileAbsolute(input_path) catch {};
    api.zhtml2pdf(input_uri, null, null);
    defer api.zhtml2pdf_base64_content_free();
    const size = api.zhtml2pdf_base64_content_size();
    try std.testing.expect(size > 0);
    const encoded = (api.zhtml2pdf_base64_content() orelse return error.MissingPdfContent)[0..@intCast(size)];
    const decoded = try std.testing.allocator.alloc(u8, try std.base64.standard.Decoder.calcSizeForSlice(encoded));
    defer std.testing.allocator.free(decoded);
    try std.base64.standard.Decoder.decode(decoded, encoded);
    const path = "/tmp/zhtml2pdf-compatibility-webkit.pdf";
    try file_io.writeFileAbsolute(path, decoded);
    defer file_io.deleteFileAbsolute(path) catch {};
    const webkit = try pdfBbox(path);
    defer std.testing.allocator.free(webkit);
    for ([_][]const u8{ "Bill", "ABC123", "Seller", "AddressA", "Buyer", "AddressB", "Alpha", "100.00", "Total", "200.00", "Footer", "Bold", "End", "Nextpage" }) |word| {
        const actual = try pdfWord(fast, word);
        const expected = try pdfWord(webkit, word);
        std.log.debug("compatibility: {s}: delta x={d:.2}, y={d:.2}, width={d:.2}, height={d:.2} pt", .{
            word, actual.x - expected.x, actual.y - expected.y, actual.width - expected.width, actual.height - expected.height,
        });
        try std.testing.expectApproxEqAbs(expected.x, actual.x, 3);
        try std.testing.expectApproxEqAbs(expected.y, actual.y, 3);
        try std.testing.expectApproxEqAbs(expected.width, actual.width, 3);
        try std.testing.expectApproxEqAbs(expected.height, actual.height, 1);
    }
}

test "fast renderer converts static HTML and CSS to a PDF" {
    try file_io.writeFileAbsolute(
        input_path,
        "<!doctype html><html><head><meta charset=\"utf-8\"><title>  Podgląd \n PDF &amp; CSS  </title><style>@page { size: A4 landscape; margin: 12mm; } body { font: 12pt Sans; } h1 { color: #246; } table { width: 100%; } th { background-color: #334155; color: white; } td { padding: 4px; } .page-break { break-before: page; }</style></head><body><h1>Fast renderer</h1><p>Static HTML and CSS.</p><table><thead><tr><th>Service</th><th>Price</th></tr></thead><tbody><tr><td>Conversion</td><td>42.00</td></tr></tbody></table><div class=\"page-break\">Second page</div></body></html>",
    );
    defer file_io.deleteFileAbsolute(input_path) catch {};

    api.renderTrustedForTesting(input_uri, "p { font-weight: bold; }");
    defer api.zhtml2pdf_base64_content_free();

    const encoded_size = api.zhtml2pdf_base64_content_size();
    try std.testing.expect(encoded_size > 4);
    const encoded_ptr = api.zhtml2pdf_base64_content() orelse return error.MissingPdfContent;
    const encoded = encoded_ptr[0..@intCast(encoded_size)];
    const decoded_size = try std.base64.standard.Decoder.calcSizeForSlice(encoded);
    const decoded = try std.testing.allocator.alloc(u8, decoded_size);
    defer std.testing.allocator.free(decoded);
    try std.base64.standard.Decoder.decode(decoded, encoded);
    try std.testing.expectEqualStrings("%PDF-", decoded[0..5]);

    const pdf_path = "/tmp/zhtml2pdf-fast-renderer.pdf";
    try file_io.writeFileAbsolute(pdf_path, decoded);
    defer file_io.deleteFileAbsolute(pdf_path) catch {};
    const text = try runTool(.{
        .argv = &.{ "pdftotext", pdf_path, "-" },
    });
    defer std.testing.allocator.free(text.stdout);
    defer std.testing.allocator.free(text.stderr);
    try std.testing.expect(text.term.success());
    try std.testing.expect(std.mem.indexOf(u8, text.stdout, "Fast renderer") != null);
    try std.testing.expect(std.mem.indexOf(u8, text.stdout, "Static HTML and CSS") != null);
    try std.testing.expect(std.mem.indexOf(u8, text.stdout, "Conversion") != null);
    try std.testing.expect(std.mem.indexOf(u8, text.stdout, "42.00") != null);
    try std.testing.expect(std.mem.indexOf(u8, text.stdout, "Second page") != null);
    const info = try runTool(.{
        .argv = &.{ "pdfinfo", pdf_path },
    });
    defer std.testing.allocator.free(info.stdout);
    defer std.testing.allocator.free(info.stderr);
    try std.testing.expect(info.term.success());
    try std.testing.expectEqualStrings("Podgląd PDF & CSS", try pdfInfoField(info.stdout, "Title"));
    const creation_date = try pdfInfoField(info.stdout, "CreationDate");
    try std.testing.expect(creation_date.len > 0);
    try std.testing.expectEqualStrings(creation_date, try pdfInfoField(info.stdout, "ModDate"));
    try std.testing.expectEqualStrings("zhtml2pdf", try pdfInfoField(info.stdout, "Producer"));
    try std.testing.expect(std.mem.indexOf(u8, info.stdout, "841.89 x 595.28") != null);
    try std.testing.expect(std.mem.indexOf(u8, info.stdout, "Pages:           2") != null);
}

test "fast renderer writes PDF previews for invoice fixtures" {
    const fixtures = .{
        .{ .name = "preview-invoice-standard.pdf", .html = standard_invoice },
        .{ .name = "preview-invoice-modern.pdf", .html = modern_invoice },
        .{ .name = "preview-invoice-multipage.pdf", .html = multipage_invoice },
    };

    inline for (fixtures) |fixture| {
        reportProgress("rendering fixture preview: " ++ fixture.name);
        try renderFastPreview(fixture.html, fixture.name);
    }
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
        output_name: []const u8,
        orientation: []const u8,
        margin_mm: usize,
        expected_text: []const u8,
        min_pages: usize,
    }{
        .{
            .html = standard_invoice,
            .pdf_path = "/tmp/zhtml2pdf-standard.pdf",
            .output_name = "preview-invoice-standard.pdf",
            .orientation = "portrait",
            .margin_mm = 14,
            .expected_text = "FV/2026/001",
            .min_pages = 1,
        },
        .{
            .html = multipage_invoice,
            .pdf_path = "/tmp/zhtml2pdf-multipage.pdf",
            .output_name = "preview-invoice-multipage.pdf",
            .orientation = "landscape",
            .margin_mm = 12,
            .expected_text = "Dokumentacja techniczna",
            .min_pages = 2,
        },
        .{
            .html = modern_invoice,
            .pdf_path = "/tmp/zhtml2pdf-modern.pdf",
            .output_name = "preview-invoice-modern.pdf",
            .orientation = "portrait",
            .margin_mm = 0,
            .expected_text = "30 073,50",
            .min_pages = 1,
        },
    };

    api.init_zhtml2pdf();
    defer api.deinit_zhtml2pdf();

    for (cases) |case| {
        std.log.debug("rendering {s}", .{case.pdf_path});
        try file_io.writeFileAbsolute(input_path, case.html);
        defer file_io.deleteFileAbsolute(input_path) catch {};

        reportProgress("starting invoice HTML-to-PDF conversion");
        const settings_ini = try std.fmt.allocPrintSentinel(
            std.testing.allocator,
            "[Page Setup]\nPPDName=A4\nDisplayName=A4\nWidth=210\nHeight=297\nMarginTop={d}\nMarginBottom={d}\nMarginLeft={d}\nMarginRight={d}\nOrientation={s}\n[Print Settings]\norientation={s}\nresolution=300\npaper-format=iso_a4\npaper-width=210\npaper-height=297\n",
            .{ case.margin_mm, case.margin_mm, case.margin_mm, case.margin_mm, case.orientation, case.orientation },
            0,
        );
        defer std.testing.allocator.free(settings_ini);
        api.zhtml2pdf(input_uri, settings_ini, null);
        reportProgress("invoice HTML-to-PDF conversion returned");
        const encoded_size = api.zhtml2pdf_base64_content_size();
        try std.testing.expect(encoded_size > 1_000);

        const encoded_ptr = api.zhtml2pdf_base64_content() orelse return error.MissingPdfContent;
        const encoded = encoded_ptr[0..@intCast(encoded_size)];
        const decoded_size = try std.base64.standard.Decoder.calcSizeForSlice(encoded);
        const decoded = try std.testing.allocator.alloc(u8, decoded_size);
        defer std.testing.allocator.free(decoded);
        try std.base64.standard.Decoder.decode(decoded, encoded);
        try file_io.writeFileAbsolute(case.pdf_path, decoded);
        try writePdfPreview(decoded, case.output_name, .webkit);
        api.zhtml2pdf_base64_content_free();
        const fast_path = try std.fs.path.join(std.testing.allocator, &.{ native_preview_root, case.output_name });
        defer std.testing.allocator.free(fast_path);
        const fast_bbox = try pdfBbox(fast_path);
        defer std.testing.allocator.free(fast_bbox);
        const webkit_bbox = try pdfBbox(case.pdf_path);
        defer std.testing.allocator.free(webkit_bbox);
        try std.testing.expectEqual(
            std.mem.count(u8, webkit_bbox, "<page "),
            std.mem.count(u8, fast_bbox, "<page "),
        );
        const fast_page = fast_bbox[(std.mem.indexOf(u8, fast_bbox, "<page ") orelse return error.InvalidPdfBbox)..];
        const webkit_page = webkit_bbox[(std.mem.indexOf(u8, webkit_bbox, "<page ") orelse return error.InvalidPdfBbox)..];
        try std.testing.expectApproxEqAbs(try bboxAttribute(webkit_page, "width"), try bboxAttribute(fast_page, "width"), 0.5);
        try std.testing.expectApproxEqAbs(try bboxAttribute(webkit_page, "height"), try bboxAttribute(fast_page, "height"), 0.5);
        if (std.mem.eql(u8, case.orientation, "landscape")) {
            _ = try pdfWord(fast_bbox, "40");
            const row = try pdfWord(fast_bbox, "Analiza");
            try expectPdfColor(fast_path, row.x - 2, row.y + row.height / 2, .{ 0xf1, 0xf5, 0xf9 });
        } else if (case.margin_mm == 0) {
            for ([_][]const u8{ "FAKTURA", "FV/12/2026", "Studio", "Nowoczesny", "30", "Prosimy" }) |word| {
                _ = try pdfWord(fast_bbox, word);
                _ = try pdfWord(webkit_bbox, word);
            }
            try expectPdfColor(fast_path, 20, 20, .{ 0x0f, 0x76, 0x6e });
            try expectPdfColor(case.pdf_path, 20, 20, .{ 0x0f, 0x76, 0x6e });
        } else {
            for ([_][]const u8{ "FV/2026/001", "Przykładowa", "Odbiorca", "Implementacja", "Dziękujemy" }) |word| {
                _ = try pdfWord(fast_bbox, word);
                _ = try pdfWord(webkit_bbox, word);
            }
            const seller = try pdfWord(fast_bbox, "Sprzedawca");
            const buyer = try pdfWord(fast_bbox, "Nabywca");
            try std.testing.expectApproxEqAbs(seller.y, buyer.y, 0.1);
            try std.testing.expect(buyer.x - seller.x > 200);
            const heading = try pdfWord(fast_bbox, "Usługa");
            try expectPdfColor(fast_path, heading.x - 3, heading.y + heading.height / 2, .{ 0xe8, 0xee, 0xfc });
        }
        const preview_path = try std.fmt.allocPrint(
            std.testing.allocator,
            "{s}-preview",
            .{case.pdf_path[0 .. case.pdf_path.len - 4]},
        );
        defer std.testing.allocator.free(preview_path);

        reportProgress("running pdfinfo");
        const info = try runTool(.{
            .argv = &.{ "pdfinfo", case.pdf_path },
        });
        reportProgress("pdfinfo returned");
        defer std.testing.allocator.free(info.stdout);
        defer std.testing.allocator.free(info.stderr);
        try std.testing.expect(info.term.success());
        const fast_info = try runTool(.{
            .argv = &.{ "pdfinfo", fast_path },
        });
        defer std.testing.allocator.free(fast_info.stdout);
        defer std.testing.allocator.free(fast_info.stderr);
        try std.testing.expect(fast_info.term.success());
        try std.testing.expectEqualStrings("zhtml2pdf", try pdfInfoField(info.stdout, "Producer"));
        try std.testing.expectEqualStrings("zhtml2pdf", try pdfInfoField(fast_info.stdout, "Producer"));
        try std.testing.expectEqualStrings(
            try pdfInfoField(info.stdout, "Title"),
            try pdfInfoField(fast_info.stdout, "Title"),
        );
        try std.testing.expectEqualStrings(
            try pdfInfoField(fast_info.stdout, "CreationDate"),
            try pdfInfoField(fast_info.stdout, "ModDate"),
        );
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
        const text = try runTool(.{
            .argv = &.{ "pdftotext", case.pdf_path, "-" },
        });
        reportProgress("pdftotext returned");
        defer std.testing.allocator.free(text.stdout);
        defer std.testing.allocator.free(text.stderr);
        try std.testing.expect(text.term.success());
        try std.testing.expect(std.mem.indexOf(u8, text.stdout, case.expected_text) != null);
        try std.testing.expect(info.stdout.len < 32 * 1024);

        reportProgress("running pdftoppm");
        const preview = try runTool(.{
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
