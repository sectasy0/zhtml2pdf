const std = @import("std");
comptime {
    _ = @import("compat_paint.zig");
    _ = @import("images.zig");
}
const api = @import("zhtml2pdf");
const c = @import("c");
const file_io = api.file_io;

comptime {
    _ = @import("compat_layout.zig");
}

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

const worker_policy: api.RenderPolicy = .{};

test "job cleanup removes nested worker cache files" {
    const job = try api.maestro.Job.init(std.testing.allocator);
    const directory = try std.testing.allocator.dupe(u8, job.directory);
    defer std.testing.allocator.free(directory);
    const cache = try job.path(".cache/fontconfig");
    defer std.testing.allocator.free(cache);
    const cached_file = try job.path(".cache/fontconfig/cache");
    defer std.testing.allocator.free(cached_file);
    try std.Io.Dir.cwd().createDirPath(std.testing.io, cache);
    try file_io.writeFileAbsolute(cached_file, "cached");
    job.deinit();
    try std.testing.expectError(error.FileNotFound, std.Io.Dir.accessAbsolute(std.testing.io, directory, .{}));
}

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

fn supervisedWithFeatures(html: []const u8, options: ?*const api.FastRendererOptions, features: *const api.PdfFeatures, resources: []const api.Resource, policy: api.RenderPolicy) !*api.RenderResult {
    var result: ?*api.RenderResult = null;
    const status = api.zhtml2pdf_render_with_resources(
        null,
        html.ptr,
        html.len,
        null,
        0,
        if (resources.len == 0) null else resources.ptr,
        resources.len,
        options,
        features,
        &policy,
        &result,
    );
    const value = result orelse {
        std.log.warn("supervised feature call returned {s} without a result", .{@tagName(status)});
        return error.MissingRenderResult;
    };
    errdefer api.zhtml2pdf_result_free(value);
    try std.testing.expectEqual(status, value.status);
    return value;
}

fn supervisedResources(html: []const u8, stylesheets: []const api.LocalStylesheet, resources: []const api.Resource, options: ?*const api.FastRendererOptions, policy: api.RenderPolicy) !*api.RenderResult {
    var result: ?*api.RenderResult = null;
    const status = api.zhtml2pdf_render_with_resources(null, html.ptr, html.len, if (stylesheets.len == 0) null else stylesheets.ptr, stylesheets.len, if (resources.len == 0) null else resources.ptr, resources.len, options, null, &policy, &result);
    const value = result orelse {
        try std.testing.expectEqual(api.RenderStatus.invalid_request, status);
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

test "production worker renders embedded PNG images" {
    const image = try dataImage("image/png", @embedFile("fixtures/document-logo.png"));
    defer std.testing.allocator.free(image);
    const html = try std.fmt.allocPrint(std.testing.allocator, "<img src=\"{s}\">", .{image});
    defer std.testing.allocator.free(html);
    const result = try supervised(html, worker_policy);
    defer api.zhtml2pdf_result_free(result);
    if (result.status != .ok) std.log.warn("worker status={s}, diagnostic={s}", .{ @tagName(result.status), result.message });
    try std.testing.expectEqual(api.RenderStatus.ok, result.status);
    try std.testing.expect(std.mem.startsWith(u8, result.pdf, "%PDF-"));
}

test "production worker renders PNG and SVG resource snapshots including stylesheet-relative backgrounds" {
    const png = @embedFile("fixtures/document-logo.png");
    const svg = "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"8\" height=\"8\"><rect width=\"8\" height=\"8\" fill=\"red\"/></svg>";
    const css = "@page{margin:20pt}body{background-image:url('../assets/background.svg');min-height:40pt}";
    const html = "<link rel='stylesheet' href='styles/report.css'><img src='assets/document-logo.png'><p>Snapshot images</p>";
    const sheets = [_]api.LocalStylesheet{.{ .name = "styles/report.css", .css = css.ptr, .css_size = css.len }};
    const resources = [_]api.Resource{
        .{ .name = "assets/document-logo.png", .media_type = "image/png", .bytes = png.ptr, .byte_size = png.len },
        .{ .name = "assets/background.svg", .media_type = "image/svg+xml", .bytes = svg.ptr, .byte_size = svg.len },
    };
    const result = try supervisedResources(html, &sheets, &resources, null, worker_policy);
    defer api.zhtml2pdf_result_free(result);
    try std.testing.expectEqual(api.RenderStatus.ok, result.status);
    try std.testing.expect(std.mem.startsWith(u8, result.pdf, "%PDF-"));
}

test "production resource snapshots reject unsafe names MIME and limits" {
    const bytes = "not an image";
    const html = "<p>Resources</p>";
    const invalid = [_]api.Resource{
        .{ .name = "../escape.png", .media_type = "image/png", .bytes = bytes.ptr, .byte_size = bytes.len },
        .{ .name = "image.png", .media_type = "image", .bytes = bytes.ptr, .byte_size = bytes.len },
        .{ .name = "image.png", .media_type = "", .bytes = bytes.ptr, .byte_size = bytes.len },
    };
    for (invalid) |resource| {
        var result: ?*api.RenderResult = null;
        try std.testing.expectEqual(api.RenderStatus.invalid_request, api.zhtml2pdf_render_with_resources(null, html.ptr, html.len, null, 0, @ptrCast(&resource), 1, null, null, &worker_policy, &result));
        try std.testing.expect(result == null);
    }
    const duplicate = api.Resource{ .name = "same.png", .media_type = "image/png", .bytes = bytes.ptr, .byte_size = bytes.len };
    const duplicates = [_]api.Resource{ duplicate, duplicate };
    var result: ?*api.RenderResult = null;
    try std.testing.expectEqual(api.RenderStatus.invalid_request, api.zhtml2pdf_render_with_resources(null, html.ptr, html.len, null, 0, &duplicates, duplicates.len, null, null, &worker_policy, &result));
    try std.testing.expect(result == null);

    const options: api.FastRendererOptions = .{ .max_image_bytes = bytes.len };
    try std.testing.expectEqual(api.RenderStatus.resource_limit, api.zhtml2pdf_render_with_resources(null, html.ptr, html.len, null, 0, @ptrCast(&api.Resource{ .name = "large.png", .media_type = "image/png", .bytes = bytes.ptr, .byte_size = bytes.len }), 1, &options, null, &worker_policy, &result));
    try std.testing.expect(result == null);

    const tiny_svg = "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"10\" height=\"10\"><rect width=\"10\" height=\"10\"/></svg>";
    const data_svg = "data:image/svg+xml,%3Csvg%20xmlns='http://www.w3.org/2000/svg'%20width='10'%20height='10'/%3E";
    const mixed_html = try std.fmt.allocPrint(std.testing.allocator, "<img src='bundle.svg'><img src='{s}'>", .{data_svg});
    defer std.testing.allocator.free(mixed_html);
    const mixed_options: api.FastRendererOptions = .{ .max_total_image_bytes = tiny_svg.len };
    const mixed_resource = api.Resource{ .name = "bundle.svg", .media_type = "image/svg+xml", .bytes = tiny_svg.ptr, .byte_size = tiny_svg.len };
    try std.testing.expectEqual(api.RenderStatus.resource_limit, api.zhtml2pdf_render_with_resources(null, mixed_html.ptr, mixed_html.len, null, 0, @ptrCast(&mixed_resource), 1, &mixed_options, null, &worker_policy, &result));
    const mixed_result = result orelse return error.MissingRenderResult;
    defer api.zhtml2pdf_result_free(mixed_result);

    const resource = api.maestro.Resource{ .name = "bad\x00name.png", .media_type = "image/png", .bytes = bytes };
    try std.testing.expectError(error.InvalidRendererOptions, api.maestro.validateResources(std.testing.allocator, &.{resource}, .{}));
}

test "production resource snapshots report missing image resources" {
    var result: ?*api.RenderResult = null;
    const html = "<img src='missing.png'>";
    const status = api.zhtml2pdf_render_with_resources(null, html.ptr, html.len, null, 0, null, 0, null, null, &worker_policy, &result);
    const rendered = result orelse return error.MissingRenderResult;
    defer api.zhtml2pdf_result_free(rendered);
    try std.testing.expectEqual(api.RenderStatus.render_failed, status);
    try std.testing.expect(std.mem.indexOf(u8, rendered.message, "FileNotFound") != null);
}

test "production worker rejects deeply nested layout without crashing" {
    var html: std.ArrayList(u8) = .empty;
    defer html.deinit(std.testing.allocator);
    for (0..80) |_| try html.appendSlice(std.testing.allocator, "<div>");
    try html.appendSlice(std.testing.allocator, "<p>DeepLayout</p>");
    for (0..80) |_| try html.appendSlice(std.testing.allocator, "</div>");
    const result = try supervised(html.items, worker_policy);
    defer api.zhtml2pdf_result_free(result);
    try std.testing.expectEqual(api.RenderStatus.resource_limit, result.status);
}

test "production worker renders nested invoice flex and grid layouts" {
    var html: std.ArrayList(u8) = .empty;
    defer html.deinit(std.testing.allocator);
    for (0..54) |_| try html.appendSlice(std.testing.allocator, "<div>");
    try html.appendSlice(std.testing.allocator, modern_invoice);
    try html.appendSlice(std.testing.allocator, "</div>");
    const result = try supervised(html.items, worker_policy);
    defer api.zhtml2pdf_result_free(result);
    if (result.status != .ok) std.log.warn("nested invoice: {s}", .{result.message});
    try std.testing.expectEqual(api.RenderStatus.ok, result.status);
}

test "production worker handles a low inherited Linux stack limit" {
    if (@import("builtin").os.tag != .linux) return error.SkipZigTest;
    const job = try api.maestro.Job.init(std.testing.allocator);
    defer job.deinit();
    const script = try job.path("small-stack.sh");
    defer std.testing.allocator.free(script);
    try file_io.writeFileAbsolute(script, "#!/bin/sh\nulimit -S -s 2048 || exit 1\nexec \"$PWD/zig-out/bin/zhtml2pdf\" \"$@\"\n");
    try std.testing.expectEqual(@as(c_int, 0), c.chmod(script, 0o700));
    var policy = worker_policy;
    policy.worker_path = script.ptr;
    const result = try supervised(modern_invoice, policy);
    defer api.zhtml2pdf_result_free(result);
    if (result.status != .ok) std.log.warn("small-stack worker: {s}", .{result.message});
    try std.testing.expectEqual(api.RenderStatus.ok, result.status);

    try file_io.writeFileAbsolute(script, "#!/bin/sh\nulimit -s 2048 || exit 1\nexec \"$PWD/zig-out/bin/zhtml2pdf\" \"$@\"\n");
    const limited = try supervised(modern_invoice, policy);
    defer api.zhtml2pdf_result_free(limited);
    try std.testing.expectEqual(api.RenderStatus.resource_limit, limited.status);
}

test "production worker renders percent-encoded base64 images" {
    const image = try dataImage("image/png", @embedFile("fixtures/document-logo.png"));
    defer std.testing.allocator.free(image);
    const comma = std.mem.indexOfScalar(u8, image, ',').?;
    const escaped_plus = try std.mem.replaceOwned(u8, std.testing.allocator, image[comma + 1 ..], "+", "%2B");
    defer std.testing.allocator.free(escaped_plus);
    const escaped_slash = try std.mem.replaceOwned(u8, std.testing.allocator, escaped_plus, "/", "%2F");
    defer std.testing.allocator.free(escaped_slash);
    const escaped = try std.mem.replaceOwned(u8, std.testing.allocator, escaped_slash, "=", "%3D");
    defer std.testing.allocator.free(escaped);
    try std.testing.expect(std.mem.indexOfScalar(u8, escaped, '%') != null);
    const html = try std.fmt.allocPrint(std.testing.allocator, "<img src=\"data:image/png;base64,{s}\">", .{escaped});
    defer std.testing.allocator.free(html);
    const result = try supervised(html, worker_policy);
    defer api.zhtml2pdf_result_free(result);
    if (result.status != .ok) std.log.warn("worker status={s}, diagnostic={s}", .{ @tagName(result.status), result.message });
    try std.testing.expectEqual(api.RenderStatus.ok, result.status);
    try std.testing.expect(std.mem.startsWith(u8, result.pdf, "%PDF-"));

    const invalid = try supervised("<img src=\"data:image/png;base64,%ZZ\">", worker_policy);
    defer api.zhtml2pdf_result_free(invalid);
    try std.testing.expectEqual(api.RenderStatus.render_failed, invalid.status);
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
    const html = "<style>p { transform:perspective(200px) rotateX(30deg); position:absolute; }</style><p>Visible</p>";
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

test "production worker reports abnormal termination without a report" {
    const job = try api.maestro.Job.init(std.testing.allocator);
    defer job.deinit();
    const script = try job.path("crash.sh");
    defer std.testing.allocator.free(script);
    try file_io.writeFileAbsolute(script, "#!/bin/sh\nkill -SEGV $$\n");
    try std.testing.expectEqual(@as(c_int, 0), c.chmod(script, 0o700));
    var policy = worker_policy;
    policy.worker_path = script.ptr;
    const result = try supervised("<p>Crash</p>", policy);
    defer api.zhtml2pdf_result_free(result);
    try std.testing.expectEqual(api.RenderStatus.worker_failed, result.status);
    try std.testing.expect(std.mem.indexOf(u8, result.message, "SEGV") != null);
    try std.testing.expect(std.mem.indexOf(u8, result.message, "FileNotFound") != null);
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

fn renderWebkitPreview(html: []const u8, output_name: []const u8) !void {
    try file_io.writeFileAbsolute(input_path, html);
    defer file_io.deleteFileAbsolute(input_path) catch {};
    api.zhtml2pdf(input_uri, null, null);
    const pdf = try takePdf();
    defer std.testing.allocator.free(pdf);
    try writePdfPreview(pdf, output_name, .webkit);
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

fn firstFigureAlternative(allocator: std.mem.Allocator, pdf: c.qpdf_data, object: c.qpdf_oh) !?[]u8 {
    if (c.qpdf_oh_is_array(pdf, object) != 0) {
        for (0..@intCast(c.qpdf_oh_get_array_n_items(pdf, object))) |index| {
            if (try firstFigureAlternative(allocator, pdf, c.qpdf_oh_get_array_item(pdf, object, @intCast(index)))) |value|
                return value;
        }
        return null;
    }
    if (c.qpdf_oh_is_dictionary(pdf, object) == 0) return null;
    const role = c.qpdf_oh_get_key(pdf, object, "/S");
    const kids = c.qpdf_oh_get_key(pdf, object, "/K");
    if (c.qpdf_oh_is_name(pdf, role) != 0 and
        std.mem.eql(u8, std.mem.span(c.qpdf_oh_get_name(pdf, role)), "/Figure"))
    {
        try std.testing.expect(c.qpdf_oh_is_null(pdf, kids) == 0);
        const alt = c.qpdf_oh_get_utf8_value(pdf, c.qpdf_oh_get_key(pdf, object, "/Alt"));
        return if (alt != null) try allocator.dupe(u8, std.mem.span(alt.?)) else null;
    }
    return firstFigureAlternative(allocator, pdf, kids);
}

fn countCellsInRows(pdf: c.qpdf_data, object: c.qpdf_oh) !usize {
    if (c.qpdf_oh_is_array(pdf, object) != 0) {
        var count: usize = 0;
        for (0..@intCast(c.qpdf_oh_get_array_n_items(pdf, object))) |index|
            count += try countCellsInRows(pdf, c.qpdf_oh_get_array_item(pdf, object, @intCast(index)));
        return count;
    }
    if (c.qpdf_oh_is_dictionary(pdf, object) == 0) return 0;
    const role = c.qpdf_oh_get_key(pdf, object, "/S");
    const cell = c.qpdf_oh_is_name_and_equals(pdf, role, "/TH") != 0 or
        c.qpdf_oh_is_name_and_equals(pdf, role, "/TD") != 0;
    if (cell) {
        const parent = c.qpdf_oh_get_key(pdf, object, "/P");
        const parent_role = c.qpdf_oh_get_key(pdf, parent, "/S");
        try std.testing.expect(c.qpdf_oh_is_name_and_equals(pdf, parent_role, "/TR") != 0);
    }
    return @as(usize, @intFromBool(cell)) + try countCellsInRows(pdf, c.qpdf_oh_get_key(pdf, object, "/K"));
}

fn pdfInfoField(info: []const u8, comptime name: []const u8) ![]const u8 {
    var lines = std.mem.splitScalar(u8, info, '\n');
    while (lines.next()) |line| {
        if (std.mem.startsWith(u8, line, name ++ ":")) return std.mem.trim(u8, line[name.len + 1 ..], " \t\r");
    }
    return error.MissingPdfMetadata;
}

fn pdfDictionaryTokenCount(qdf: []const u8, token: []const u8) usize {
    var count: usize = 0;
    var cursor: usize = 0;
    while (std.mem.indexOfPos(u8, qdf, cursor, token)) |index| {
        cursor = index + token.len;
        if (cursor < qdf.len and std.ascii.isWhitespace(qdf[cursor])) count += 1;
    }
    return count;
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

test "fast renderer uses a compact default font size" {
    defer file_io.deleteFileAbsolute(variant_path) catch {};
    const html = "<!doctype html><html><head><meta charset=\"utf-8\"></head><body><p>DefaultTypography</p></body></html>";
    const default_pdf = try renderFastPdfWithOptions(html, null);
    defer std.testing.allocator.free(default_pdf);
    try file_io.writeFileAbsolute(variant_path, default_pdf);
    const default_bbox = try pdfBbox(variant_path);
    defer std.testing.allocator.free(default_bbox);
    const default_word = try pdfWord(default_bbox, "DefaultTypography");

    const ten_point_options: api.FastRendererOptions = .{ .font_size_pt = 10 };
    const ten_point_pdf = try renderFastPdfWithOptions(html, &ten_point_options);
    defer std.testing.allocator.free(ten_point_pdf);
    try file_io.writeFileAbsolute(variant_path, ten_point_pdf);
    const ten_point_bbox = try pdfBbox(variant_path);
    defer std.testing.allocator.free(ten_point_bbox);
    const ten_point_word = try pdfWord(ten_point_bbox, "DefaultTypography");
    try std.testing.expectApproxEqAbs(default_word.width, ten_point_word.width, 0.001);
    try std.testing.expectApproxEqAbs(default_word.height, ten_point_word.height, 0.001);

    const twelve_point_options: api.FastRendererOptions = .{ .font_size_pt = 12 };
    const twelve_point_pdf = try renderFastPdfWithOptions(html, &twelve_point_options);
    defer std.testing.allocator.free(twelve_point_pdf);
    try file_io.writeFileAbsolute(variant_path, twelve_point_pdf);
    const twelve_point_bbox = try pdfBbox(variant_path);
    defer std.testing.allocator.free(twelve_point_bbox);
    const twelve_point_word = try pdfWord(twelve_point_bbox, "DefaultTypography");
    try std.testing.expect(twelve_point_word.height > default_word.height);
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

test "fast renderer emits PDF/A-2b and PDF/UA-1 conformance structures" {
    const options: api.FastRendererOptions = .{ .title = "Accessible report", .pdf_version = .auto };
    const features: api.PdfFeatures = .{ .conformance = .pdfa_2b_pdfua_1 };
    const html =
        \\<html lang="pl"><head><title>Raport</title></head><body>
        \\<h1>Raport dostępny</h1><p>Treść dokumentu.</p>
        \\<img alt="Logo R&amp;D &lt;mark&gt;" src="data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' width='20' height='10'%3E%3Crect width='20' height='10'/%3E%3C/svg%3E"/>
        \\</body></html>
    ;
    const pdf = try renderFastPdfWithFeatures(html, &options, &features);
    defer std.testing.allocator.free(pdf);
    try writePdfPreview(pdf, "preview-feature-conformance-image.pdf", .native);
    try std.testing.expect(std.mem.startsWith(u8, pdf, "%PDF-1.7"));

    var reader = c.qpdf_init();
    try std.testing.expect(reader != null);
    defer c.qpdf_cleanup(&reader);
    c.qpdf_silence_errors(reader);
    try std.testing.expectEqual(@as(c_int, 0), c.qpdf_read_memory(reader, "conformance-test", @ptrCast(pdf.ptr), pdf.len, null));
    const trailer = c.qpdf_get_trailer(reader);
    const info = c.qpdf_oh_get_key(reader, trailer, "/Info");
    const document_title = try std.testing.allocator.dupe(u8, std.mem.span(c.qpdf_oh_get_utf8_value(reader, c.qpdf_oh_get_key(reader, info, "/Title")).?));
    defer std.testing.allocator.free(document_title);
    const root = c.qpdf_get_root(reader);
    const structure_root = c.qpdf_oh_get_key(reader, root, "/StructTreeRoot");
    try std.testing.expect(c.qpdf_oh_is_dictionary(reader, structure_root) != 0);
    try std.testing.expectEqualStrings("(pl)", std.mem.span(c.qpdf_oh_unparse(reader, c.qpdf_oh_get_key(reader, root, "/Lang"))));
    try std.testing.expectEqualStrings("/S", std.mem.span(c.qpdf_oh_get_name(reader, c.qpdf_oh_get_key(reader, c.qpdf_get_page_n(reader, 0), "/Tabs"))));
    const mark_info = c.qpdf_oh_get_key(reader, root, "/MarkInfo");
    try std.testing.expectEqual(@as(c_int, 1), c.qpdf_oh_get_bool_value(reader, c.qpdf_oh_get_key(reader, mark_info, "/Marked")));
    const intents = c.qpdf_oh_get_key(reader, root, "/OutputIntents");
    try std.testing.expectEqual(@as(c_int, 1), c.qpdf_oh_get_array_n_items(reader, intents));
    const intent = c.qpdf_oh_get_array_item(reader, intents, 0);
    try std.testing.expectEqualStrings("/GTS_PDFA1", std.mem.span(c.qpdf_oh_get_name(reader, c.qpdf_oh_get_key(reader, intent, "/S"))));
    const profile = c.qpdf_oh_get_key(reader, intent, "/DestOutputProfile");
    try std.testing.expect(c.qpdf_oh_is_stream(reader, profile) != 0);
    var icc_data: ?[*]u8 = null;
    var icc_len: usize = 0;
    try std.testing.expectEqual(
        @as(c_int, 0),
        c.qpdf_oh_get_stream_data(reader, profile, c.qpdf_dl_all, null, &icc_data, &icc_len),
    );
    defer c.free(icc_data);
    try std.testing.expect(icc_len >= 40 and std.mem.eql(u8, icc_data.?[36..40], "acsp"));
    const metadata = c.qpdf_oh_get_key(reader, root, "/Metadata");
    var xmp: ?[*]u8 = null;
    var xmp_len: usize = 0;
    var filtered: c.QPDF_BOOL = 0;
    try std.testing.expectEqual(
        @as(c_int, 0),
        c.qpdf_oh_get_stream_data(reader, metadata, c.qpdf_dl_all, &filtered, &xmp, &xmp_len),
    );
    defer c.free(xmp);
    const xml = xmp.?[0..xmp_len];
    try std.testing.expect(std.mem.indexOf(u8, xml, "pdfaid:part>2") != null);
    try std.testing.expect(std.mem.indexOf(u8, xml, "pdfaid:conformance>B") != null);
    try std.testing.expect(std.mem.indexOf(u8, xml, "pdfuaid:part>1") != null);
    try std.testing.expect(std.mem.indexOf(u8, xml, "<pdfaProperty:name>part</pdfaProperty:name>") != null);
    try std.testing.expect(std.mem.indexOf(u8, xml, "<pdfaSchema:namespaceURI>http://www.aiim.org/pdfua/ns/id/</pdfaSchema:namespaceURI>") != null);
    try std.testing.expect(std.mem.indexOf(u8, xml, document_title) != null);
    try std.testing.expect(c.qpdf_oh_is_null(reader, c.qpdf_oh_get_key(reader, trailer, "/Encrypt")) != 0);
    const font_pdf = "/tmp/zhtml2pdf-conformance-fonts.pdf";
    defer file_io.deleteFileAbsolute(font_pdf) catch {};
    try file_io.writeFileAbsolute(font_pdf, pdf);
    const fonts = try runTool(.{ .argv = &.{ "pdffonts", font_pdf } });
    defer std.testing.allocator.free(fonts.stdout);
    defer std.testing.allocator.free(fonts.stderr);
    try std.testing.expect(fonts.term.success());
    try std.testing.expect(std.mem.indexOf(u8, fonts.stdout, " no ") == null);
    const qdf = try runTool(.{ .argv = &.{ "qpdf", "--qdf", "--object-streams=disable", font_pdf, "-" } });
    defer std.testing.allocator.free(qdf.stdout);
    defer std.testing.allocator.free(qdf.stderr);
    try std.testing.expect(qdf.term.success());
    try std.testing.expect(std.mem.indexOf(u8, qdf.stdout, "/Alt") != null);
    try std.testing.expect(std.mem.indexOf(u8, qdf.stdout, "/CIDToGIDMap /Identity") != null);
    const alt = (try firstFigureAlternative(
        std.testing.allocator,
        reader,
        c.qpdf_oh_get_key(reader, root, "/StructTreeRoot"),
    )).?;
    defer std.testing.allocator.free(alt);
    try std.testing.expectEqualStrings("Logo R&D <mark>", alt);
    const check = try runTool(.{ .argv = &.{ "qpdf", "--check", font_pdf } });
    defer std.testing.allocator.free(check.stdout);
    defer std.testing.allocator.free(check.stderr);
    try std.testing.expect(check.term.success());
}

test "fast renderer emits AcroForm fields" {
    const form_html =
        \\<html lang="en"><head><title>Print order form</title>
        \\<style>input, textarea, select { display: inline-block; width: 160pt; height: 22pt; padding: 3pt; border: 1pt solid #777; } textarea { height: 48pt; }</style>
        \\</head><body><h1>Order</h1>
        \\<label>Reference <input name="reference" value="ORD-42" required></label>
        \\<label>Notes <textarea name="notes">Trim at 3 mm</textarea></label>
        \\<label><input type="checkbox" name="proof" checked> Approve proof</label>
        \\<label><input type="radio" name="finish" value="matte" checked> Matte</label>
        \\<label><input type="radio" name="finish" value="gloss"> Gloss</label>
        \\<label>Stock <select name="stock"><option selected>Uncoated</option><option>Coated</option></select></label>
        \\</body></html>
    ;
    const ordinary = try renderFastPdf(form_html, null);
    defer std.testing.allocator.free(ordinary);
    var form_reader = c.qpdf_init();
    try std.testing.expect(form_reader != null);
    defer c.qpdf_cleanup(&form_reader);
    c.qpdf_silence_errors(form_reader);
    try std.testing.expectEqual(@as(c_int, 0), c.qpdf_read_memory(form_reader, "form-test", @ptrCast(ordinary.ptr), ordinary.len, null));
    const form_root = c.qpdf_get_root(form_reader);
    const acro = c.qpdf_oh_get_key(form_reader, form_root, "/AcroForm");
    try std.testing.expect(c.qpdf_oh_is_dictionary(form_reader, acro) != 0);
    try std.testing.expectEqual(@as(c_int, 5), c.qpdf_oh_get_array_n_items(form_reader, c.qpdf_oh_get_key(form_reader, acro, "/Fields")));
    try std.testing.expectEqual(@as(c_int, 6), c.qpdf_oh_get_array_n_items(form_reader, c.qpdf_oh_get_key(form_reader, c.qpdf_get_page_n(form_reader, 0), "/Annots")));
    const form_path = "/tmp/zhtml2pdf-acroform.pdf";
    defer file_io.deleteFileAbsolute(form_path) catch {};
    try file_io.writeFileAbsolute(form_path, ordinary);
    const form_check = try runTool(.{ .argv = &.{ "qpdf", "--check", form_path } });
    defer std.testing.allocator.free(form_check.stdout);
    defer std.testing.allocator.free(form_check.stderr);
    try std.testing.expect(form_check.term.success());
}

test "PDF/X rejects unavailable color workflow in rendering and preflight" {
    const features: api.PdfFeatures = .{ .conformance = .pdfx_4 };
    const html = "<html><body>Print</body></html>";
    for ([_]api.FastRendererOptions{ .{}, .{ .pdf_version = .v1_6 } }) |options| {
        const result = try supervisedWithFeatures(html, &options, &features, &.{}, worker_policy);
        defer api.zhtml2pdf_result_free(result);
        try std.testing.expectEqual(api.RenderStatus.unsupported, result.status);
        try std.testing.expectEqual(@as(usize, 0), result.pdf.len);
        try std.testing.expect(std.mem.indexOf(u8, result.message, "PdfXColorWorkflowUnavailable") != null);
        try std.testing.expectError(error.RendererReturnedNoContent, renderFastPdfWithFeatures(html, &options, &features));

        const task = api.zhtml2pdf_task_create() orelse return error.TaskAllocationFailed;
        defer std.testing.expectEqual(api.RenderStatus.ok, api.zhtml2pdf_task_free(task)) catch unreachable;
        var report: ?*api.RenderResult = null;
        const status = api.zhtml2pdf_preflight(task, html.ptr, html.len, &options, &features, &worker_policy, &report);
        defer api.zhtml2pdf_result_free(report);
        try std.testing.expectEqual(api.RenderStatus.unsupported, status);
        const json = api.zhtml2pdf_preflight_json(report) orelse return error.MissingPreflightReport;
        const parsed = try std.json.parseFromSlice(std.json.Value, std.testing.allocator, std.mem.span(json), .{});
        defer parsed.deinit();
        try std.testing.expect(!parsed.value.object.get("ok").?.bool);
        const issues = parsed.value.object.get("issues").?.array.items;
        try std.testing.expectEqualStrings("pdfx_color_workflow_unavailable", issues[0].object.get("code").?.string);
        try std.testing.expect(std.mem.indexOf(u8, issues[0].object.get("message").?.string, "printer color workflow") != null);
    }
}

test "PDF/X remains unavailable when a profile resource is supplied" {
    const features: api.PdfFeatures = .{ .conformance = .pdfx_4 };
    const html = "<html><body>Print</body></html>";
    const resource = [_]api.Resource{.{
        .name = "zhtml2pdf/pdfx-output.icc",
        .media_type = "application/vnd.iccprofile",
        .bytes = "profile",
        .byte_size = 7,
    }};
    const result = try supervisedWithFeatures(html, null, &features, &resource, worker_policy);
    defer api.zhtml2pdf_result_free(result);
    try std.testing.expectEqual(api.RenderStatus.unsupported, result.status);
    try std.testing.expectEqual(@as(usize, 0), result.pdf.len);
    try std.testing.expect(std.mem.indexOf(u8, result.message, "PdfXColorWorkflowUnavailable") != null);
    var report: ?*api.RenderResult = null;
    const status = api.zhtml2pdf_preflight_with_resources(null, html.ptr, html.len, null, 0, &resource, resource.len, null, &features, &worker_policy, &report);
    defer api.zhtml2pdf_result_free(report);
    try std.testing.expectEqual(api.RenderStatus.unsupported, status);
    const json = api.zhtml2pdf_preflight_json(report) orelse return error.MissingPreflightReport;
    const parsed = try std.json.parseFromSlice(std.json.Value, std.testing.allocator, std.mem.span(json), .{});
    defer parsed.deinit();
    const issues = parsed.value.object.get("issues").?.array.items;
    try std.testing.expectEqualStrings("pdfx_color_workflow_unavailable", issues[0].object.get("code").?.string);
}

test "PDF/X rejects disabled dates in rendering and preflight" {
    const options: api.FastRendererOptions = .{ .include_dates = 0, .creator = "Studio & Press" };
    const features: api.PdfFeatures = .{ .conformance = .pdfx_4 };
    const html = "<html><body>Print</body></html>";
    const result = try supervisedWithFeatures(html, &options, &features, &.{}, worker_policy);
    defer api.zhtml2pdf_result_free(result);
    try std.testing.expectEqual(api.RenderStatus.invalid_request, result.status);
    try std.testing.expectEqual(@as(usize, 0), result.pdf.len);
    try std.testing.expect(std.mem.indexOf(u8, result.message, "PdfXDatesRequired") != null);

    const task = api.zhtml2pdf_task_create() orelse return error.TaskAllocationFailed;
    defer std.testing.expectEqual(api.RenderStatus.ok, api.zhtml2pdf_task_free(task)) catch unreachable;
    var report: ?*api.RenderResult = null;
    const status = api.zhtml2pdf_preflight(task, html.ptr, html.len, &options, &features, &worker_policy, &report);
    defer api.zhtml2pdf_result_free(report);
    try std.testing.expectEqual(api.RenderStatus.invalid_request, status);
    const json = api.zhtml2pdf_preflight_json(report) orelse return error.MissingPreflightReport;
    const parsed = try std.json.parseFromSlice(std.json.Value, std.testing.allocator, std.mem.span(json), .{});
    defer parsed.deinit();
    try std.testing.expect(!parsed.value.object.get("ok").?.bool);
    const issues = parsed.value.object.get("issues").?.array.items;
    try std.testing.expectEqualStrings("pdfx_dates_required", issues[0].object.get("code").?.string);
    try std.testing.expect(std.mem.indexOf(u8, issues[0].object.get("message").?.string, "dates") != null);

    try std.testing.expectError(error.RendererReturnedNoContent, renderFastPdfWithFeatures(html, &options, &features));
    const pdfa: api.PdfFeatures = .{ .conformance = .pdfa_2b };
    const direct = try renderFastPdfWithFeatures(html, &options, &pdfa);
    defer std.testing.allocator.free(direct);
    const ordinary = try supervisedWithFeatures(html, &options, &pdfa, &.{}, worker_policy);
    defer api.zhtml2pdf_result_free(ordinary);
    try std.testing.expectEqual(api.RenderStatus.ok, ordinary.status);
    var reader = c.qpdf_init();
    try std.testing.expect(reader != null);
    defer c.qpdf_cleanup(&reader);
    c.qpdf_silence_errors(reader);
    try std.testing.expectEqual(@as(c_int, 0), c.qpdf_read_memory(reader, "pdfa-no-dates", @ptrCast(ordinary.pdf.ptr), ordinary.pdf.len, null));
    const info = c.qpdf_oh_get_key(reader, c.qpdf_get_trailer(reader), "/Info");
    try std.testing.expect(c.qpdf_oh_is_null(reader, c.qpdf_oh_get_key(reader, info, "/CreationDate")) != 0);
    try std.testing.expect(c.qpdf_oh_is_null(reader, c.qpdf_oh_get_key(reader, info, "/ModDate")) != 0);
}

test "supervised renderer validates form controls through shared preflight" {
    const valid = try supervised(
        "<html><body><style>input { display:inline-block; width:120pt; height:24pt; }</style><input name=\"reference\" value=\"42\"></body></html>",
        worker_policy,
    );
    defer api.zhtml2pdf_result_free(valid);
    try std.testing.expectEqual(api.RenderStatus.ok, valid.status);
    try std.testing.expect(std.mem.indexOf(u8, valid.message, "form_fields=1") != null);

    const missing_name = try supervised("<input value=\"42\">", worker_policy);
    defer api.zhtml2pdf_result_free(missing_name);
    try std.testing.expectEqual(api.RenderStatus.invalid_request, missing_name.status);

    const features: api.PdfFeatures = .{ .conformance = .pdfa_2b };
    const incompatible = try supervisedWithFeatures(
        "<input name=\"reference\" value=\"42\">",
        null,
        &features,
        &.{},
        worker_policy,
    );
    defer api.zhtml2pdf_result_free(incompatible);
    try std.testing.expectEqual(api.RenderStatus.invalid_request, incompatible.status);
    try std.testing.expect(std.mem.indexOf(u8, incompatible.message, "InvalidRendererOptions") != null);
}

test "public C preflight returns versioned report without PDF bytes" {
    const task = api.zhtml2pdf_task_create() orelse return error.TaskAllocationFailed;
    defer std.testing.expectEqual(api.RenderStatus.ok, api.zhtml2pdf_task_free(task)) catch unreachable;
    var result: ?*api.RenderResult = null;
    const html = "<html><head><style>input { display:inline-block; width:120pt; height:24pt; }</style></head><body><input name=\"reference\" value=\"42\"></body></html>";
    const status = api.zhtml2pdf_preflight(
        task,
        html.ptr,
        html.len,
        null,
        null,
        &worker_policy,
        &result,
    );
    try std.testing.expectEqual(api.RenderStatus.ok, status);
    defer api.zhtml2pdf_result_free(result);
    try std.testing.expect(result != null);
    try std.testing.expectEqual(@as(usize, 0), api.zhtml2pdf_result_pdf_size(result));
    const json = api.zhtml2pdf_preflight_json(result) orelse return error.MissingPreflightReport;
    const report = try std.json.parseFromSlice(std.json.Value, std.testing.allocator, std.mem.span(json), .{});
    defer report.deinit();
    try std.testing.expectEqual(@as(i64, 1), report.value.object.get("schema_version").?.integer);
    try std.testing.expect(report.value.object.get("ok").?.bool);
    try std.testing.expectEqual(@as(i64, 1), report.value.object.get("pages").?.integer);
    try std.testing.expectEqual(@as(i64, 1), report.value.object.get("form_fields").?.integer);

    var invalid_result: ?*api.RenderResult = null;
    const invalid = "<input value=\"missing-name\">";
    const invalid_status = api.zhtml2pdf_preflight(
        task,
        invalid.ptr,
        invalid.len,
        null,
        null,
        &worker_policy,
        &invalid_result,
    );
    defer api.zhtml2pdf_result_free(invalid_result);
    try std.testing.expectEqual(api.RenderStatus.invalid_request, invalid_status);
    const invalid_json = api.zhtml2pdf_preflight_json(invalid_result) orelse return error.MissingPreflightReport;
    const invalid_report = try std.json.parseFromSlice(std.json.Value, std.testing.allocator, std.mem.span(invalid_json), .{});
    defer invalid_report.deinit();
    try std.testing.expect(!invalid_report.value.object.get("ok").?.bool);
    const issues = invalid_report.value.object.get("issues").?.array.items;
    try std.testing.expect(issues.len > 0);
    try std.testing.expectEqualStrings("error", issues[0].object.get("severity").?.string);
}

test "paged media fast renderer" {
    const pdf = try renderFastPdf(@embedFile("fixtures/feature-paged-media.html"), null);
    defer std.testing.allocator.free(pdf);
}

test "PDF/UA rejects informative images without alternative text" {
    const options: api.FastRendererOptions = .{};
    const features: api.PdfFeatures = .{ .conformance = .pdfua_1 };
    const pdf = renderFastPdfWithFeatures("<p>Document</p><img src=\"data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' width='1' height='1'/%3E\">", &options, &features) catch |err| {
        try std.testing.expectEqual(error.RendererReturnedNoContent, err);
        return;
    };
    defer std.testing.allocator.free(pdf);
    return error.TestUnexpectedResult;
}

test "PDF/UA resolves image labels and SVG titles" {
    const features: api.PdfFeatures = .{ .conformance = .pdfua_1 };
    const cases = [_]struct { html: []const u8, alternative: []const u8 }{
        .{
            .html = "<p>Before <img aria-label='Chart &amp; totals' alt='' src=\"data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' width='20' height='10'%3E%3Crect width='20' height='10'/%3E%3C/svg%3E\"> after</p>",
            .alternative = "Chart & totals",
        },
        .{
            .html = "<p>Before <img aria-label='Sales logo' src=\"data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' width='20' height='10'%3E%3Crect width='20' height='10'/%3E%3C/svg%3E\"> after</p>",
            .alternative = "Sales logo",
        },
        .{
            .html = "<p>Before <img aria-label='  ' alt='Fallback' src=\"data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' width='20' height='10'%3E%3Crect width='20' height='10'/%3E%3C/svg%3E\"> after</p>",
            .alternative = "Fallback",
        },
        .{
            .html = "<span id='first'>Quarterly</span><span id='second' style='display:none'>  revenue \n total </span><p>Before <img aria-labelledby='missing first first second' aria-label='Wrong name' alt='' src=\"data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' width='20' height='10'%3E%3Crect width='20' height='10'/%3E%3C/svg%3E\"> after</p>",
            .alternative = "Quarterly revenue total",
        },
        .{
            .html = "<p>Before <img aria-labelledby='missing' aria-label='Fallback label' src=\"data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' width='20' height='10'%3E%3Crect width='20' height='10'/%3E%3C/svg%3E\"> after</p>",
            .alternative = "Fallback label",
        },
        .{
            .html = "<span id='label'>First</span><span id='label'>Second</span><p>Before <img aria-labelledby='label' alt='Fallback' src=\"data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' width='20' height='10'%3E%3Crect width='20' height='10'/%3E%3C/svg%3E\"> after</p>",
            .alternative = "First",
        },
        .{
            .html = "<span id='label'>Once</span><p>Before <img aria-labelledby='" ++
                "label label label label label label label label " ++
                "label label label label label label label label " ++
                "label label label label label label label label " ++
                "label label label label label label label label' " ++
                "alt='Fallback' src=\"data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' width='20' height='10'%3E%3Crect width='20' height='10'/%3E%3C/svg%3E\"> after</p>",
            .alternative = "Once",
        },
        .{
            .html = "<span id='period'>annual revenue</span><p>Before <img id='chart' aria-labelledby='chart period chart' aria-label='Chart' alt='Wrong' src=\"data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' width='20' height='10'%3E%3Crect width='20' height='10'/%3E%3C/svg%3E\"> after</p>",
            .alternative = "Chart annual revenue",
        },
        .{
            .html = "<span id='label'>Total</span><p>Before <img id='chart' aria-labelledby='label chart' alt='  42  units ' src=\"data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' width='20' height='10'%3E%3Crect width='20' height='10'/%3E%3C/svg%3E\"> after</p>",
            .alternative = "Total 42 units",
        },
        .{
            .html = "<span id='label'>Named externally</span><p>Before <img id='chart' aria-labelledby='chart label' alt='' src=\"data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' width='20' height='10'%3E%3Crect width='20' height='10'/%3E%3C/svg%3E\"> after</p>",
            .alternative = "Named externally",
        },
        .{
            .html = "<p>Before <img id='chart' aria-labelledby='chart' alt='Own name' src=\"data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' width='20' height='10'%3E%3Crect width='20' height='10'/%3E%3C/svg%3E\"> after</p>",
            .alternative = "Own name",
        },
        .{
            .html = "<span id='period'>annual revenue</span><p>Before <svg id='chart' aria-labelledby='chart period' width='20' height='10'><title>Chart</title><rect width='20' height='10'/></svg> after</p>",
            .alternative = "Chart annual revenue",
        },
        .{
            .html = "<p id='label'>co<b>op</b>erate <em>annual</em> revenue</p><p>Before <img aria-labelledby='label' src=\"data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' width='20' height='10'%3E%3Crect width='20' height='10'/%3E%3C/svg%3E\"> after</p>",
            .alternative = "cooperate annual revenue",
        },
        .{
            .html = "<style>.skip{display:none}.block{display:block}</style><p id='label'>A<span class='skip'>Hidden</span><span class='block'>B</span>CD</p><p>Before <img aria-labelledby='label' src=\"data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' width='20' height='10'%3E%3Crect width='20' height='10'/%3E%3C/svg%3E\"> after</p>",
            .alternative = "A B CD",
        },
        .{
            .html = "<span id='label' style='display:none'>A<span aria-hidden='true' style='display:none'>B</span>C</span><p>Before <img aria-labelledby='label' src=\"data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' width='20' height='10'%3E%3Crect width='20' height='10'/%3E%3C/svg%3E\"> after</p>",
            .alternative = "A B C",
        },
        .{
            .html = "<p id='label'>First<br>Second<span hidden>Hidden</span>Third</p><p>Before <img aria-labelledby='label' src=\"data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' width='20' height='10'%3E%3Crect width='20' height='10'/%3E%3C/svg%3E\"> after</p>",
            .alternative = "First Second Third",
        },
        .{
            .html = "<style>#label::before{content:'Annual '}#label::after{content:' total'}</style><span id='label'>Revenue</span><p>Before <img aria-labelledby='label' src=\"data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' width='20' height='10'%3E%3Crect width='20' height='10'/%3E%3C/svg%3E\"> after</p>",
            .alternative = "Annual Revenue total",
        },
        .{
            .html = "<div class='table-of-contents'><span id='removed'>Old label</span></div><h1 id='heading'>Report</h1><p>Before <img aria-labelledby='removed heading' src=\"data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' width='20' height='10'%3E%3Crect width='20' height='10'/%3E%3C/svg%3E\"> after</p>",
            .alternative = "Report",
        },
        .{
            .html = "<p>Before <svg aria-label='Named chart' width='20' height='10'><title aria-label='Other name'>Other title</title><rect width='20' height='10'/></svg> after</p>",
            .alternative = "Named chart",
        },
        .{
            .html = "<p>Before <svg width='20' height='10'><title>  Annual \n revenue </title><rect width='20' height='10'/></svg> after</p>",
            .alternative = "Annual revenue",
        },
        .{
            .html = "<span id='label' style='display:none'>A<img alt='Sales'>B<img alt=''>C</span><p>Before <img aria-labelledby='label' src=\"data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' width='20' height='10'%3E%3Crect width='20' height='10'/%3E%3C/svg%3E\"> after</p>",
            .alternative = "ASalesBC",
        },
        .{
            .html = "<span id='label' style='display:none'>A<img style='display:block' alt='Count'>B</span><p>Before <img aria-labelledby='label' src=\"data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' width='20' height='10'%3E%3Crect width='20' height='10'/%3E%3C/svg%3E\"> after</p>",
            .alternative = "A Count B",
        },
        .{
            .html = "<img id='label' style='display:none' alt='Named source'><p>Before <img aria-labelledby='label' src=\"data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' width='20' height='10'%3E%3Crect width='20' height='10'/%3E%3C/svg%3E\"> after</p>",
            .alternative = "Named source",
        },
        .{
            .html = "<span id='label'>A<img style='display:none' alt='Ignored'>B</span><p>Before <img aria-labelledby='label' src=\"data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' width='20' height='10'%3E%3Crect width='20' height='10'/%3E%3C/svg%3E\"> after</p>",
            .alternative = "A B",
        },
        .{
            .html = "<span id='label' style='display:none'>A<img aria-hidden='true' alt='Hidden'>B</span><p>Before <img aria-labelledby='label' src=\"data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' width='20' height='10'%3E%3Crect width='20' height='10'/%3E%3C/svg%3E\"> after</p>",
            .alternative = "AHiddenB",
        },
        .{
            .html = "<span id='label'>A<img aria-hidden='true' alt='Hidden' src=\"data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' width='2' height='2'/%3E\">B</span><p>Before <img aria-labelledby='label' src=\"data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' width='20' height='10'%3E%3Crect width='20' height='10'/%3E%3C/svg%3E\"> after</p>",
            .alternative = "AB",
        },
        .{
            .html = "<span id='label' style='display:none'><img alt=''></span><p>Before <img aria-labelledby='label' alt='Fallback' src=\"data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' width='20' height='10'%3E%3Crect width='20' height='10'/%3E%3C/svg%3E\"> after</p>",
            .alternative = "Fallback",
        },
        .{
            .html = "<span id='label' style='display:none'>A<svg><title>Sales &amp; units</title><rect width='2' height='2'/></svg>B</span><p>Before <img aria-labelledby='label' src=\"data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' width='20' height='10'%3E%3Crect width='20' height='10'/%3E%3C/svg%3E\"> after</p>",
            .alternative = "ASales & unitsB",
        },
        .{
            .html = "<span id='label' style='display:none'>A<svg style='display:block'><title>Total</title></svg>B</span><p>Before <img aria-labelledby='label' src=\"data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' width='20' height='10'%3E%3Crect width='20' height='10'/%3E%3C/svg%3E\"> after</p>",
            .alternative = "A Total B",
        },
        .{
            .html = "<svg id='label' style='display:none'><title>Named SVG</title></svg><p>Before <img aria-labelledby='label' src=\"data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' width='20' height='10'%3E%3Crect width='20' height='10'/%3E%3C/svg%3E\"> after</p>",
            .alternative = "Named SVG",
        },
        .{
            .html = "<span id='label' style='display:none'>A<svg aria-hidden='true'><title> </title><title>Ignored</title></svg>B</span><p>Before <img aria-labelledby='label' src=\"data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' width='20' height='10'%3E%3Crect width='20' height='10'/%3E%3C/svg%3E\"> after</p>",
            .alternative = "A B",
        },
        .{
            .html = "<p>Before <svg aria-label=' ' width='20' height='10'><title>Revenue &amp; units</title><svg width='20' height='10'><rect width='20' height='10'/></svg></svg> after</p>",
            .alternative = "Revenue & units",
        },
    };
    for (cases, 0..) |item, index| {
        const result = try supervisedWithFeatures(item.html, null, &features, &.{}, worker_policy);
        defer api.zhtml2pdf_result_free(result);
        if (result.status != .ok) std.log.warn("PDF/UA image label case {d}: {s}", .{ index, result.message });
        try std.testing.expectEqual(api.RenderStatus.ok, result.status);
        if (index == 2)
            try writePdfPreview(result.pdf, "conformance/preview-feature-image-labelledby.pdf", .native);
        if (index == 7)
            try writePdfPreview(result.pdf, "conformance/preview-feature-image-self-labelledby.pdf", .native);
        if (index == 12)
            try writePdfPreview(result.pdf, "conformance/preview-feature-image-nested-labelledby.pdf", .native);
        if (std.mem.eql(u8, item.alternative, "A Count B"))
            try writePdfPreview(result.pdf, "conformance/preview-feature-image-embedded-alt.pdf", .native);
        if (std.mem.eql(u8, item.alternative, "A Total B"))
            try writePdfPreview(result.pdf, "conformance/preview-feature-image-embedded-svg-title.pdf", .native);
        if (index == cases.len - 1)
            try writePdfPreview(result.pdf, "conformance/preview-feature-svg-title.pdf", .native);
        if (index == 7 or index == 12 or std.mem.eql(u8, item.alternative, "A Count B") or std.mem.eql(u8, item.alternative, "A Total B")) {
            const task = api.zhtml2pdf_task_create() orelse return error.TaskAllocationFailed;
            defer std.testing.expectEqual(api.RenderStatus.ok, api.zhtml2pdf_task_free(task)) catch unreachable;
            var report: ?*api.RenderResult = null;
            const status = api.zhtml2pdf_preflight(task, item.html.ptr, item.html.len, null, &features, &worker_policy, &report);
            defer api.zhtml2pdf_result_free(report);
            try std.testing.expectEqual(api.RenderStatus.ok, status);
            const json = api.zhtml2pdf_preflight_json(report) orelse return error.MissingPreflightReport;
            const parsed = try std.json.parseFromSlice(std.json.Value, std.testing.allocator, std.mem.span(json), .{});
            defer parsed.deinit();
            try std.testing.expect(parsed.value.object.get("ok").?.bool);
        }
        var reader = c.qpdf_init();
        try std.testing.expect(reader != null);
        defer c.qpdf_cleanup(&reader);
        c.qpdf_silence_errors(reader);
        try std.testing.expectEqual(@as(c_int, 0), c.qpdf_read_memory(reader, "image-alternative", @ptrCast(result.pdf.ptr), result.pdf.len, null));
        const root = c.qpdf_get_root(reader);
        const alt = (try firstFigureAlternative(std.testing.allocator, reader, c.qpdf_oh_get_key(reader, root, "/StructTreeRoot"))) orelse
            return error.MissingImageAlternativeText;
        defer std.testing.allocator.free(alt);
        try std.testing.expectEqualStrings(item.alternative, alt);
    }

    for ([_][]const u8{
        "<img alt='  ' src=\"data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg'/%3E\">",
        "<img aria-labelledby='missing' src=\"data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg'/%3E\">",
        "<img id='self' aria-labelledby='self' src=\"data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg'/%3E\">",
        "<img id='self' aria-labelledby='self' alt='' src=\"data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg'/%3E\">",
        "<img aria-labelledby='missing' alt='' src=\"data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg'/%3E\">",
        "<img aria-label=' ' alt='' src=\"data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg'/%3E\">",
        "<svg aria-label=' ' width='20' height='10'><rect width='20' height='10'/></svg>",
        "<svg width='20' height='10'><title>  </title><rect width='20' height='10'/></svg>",
    }) |html| {
        const result = try supervisedWithFeatures(html, null, &features, &.{}, worker_policy);
        defer api.zhtml2pdf_result_free(result);
        try std.testing.expect(result.status != .ok);
        try std.testing.expect(std.mem.indexOf(u8, result.message, "MissingImageAlternativeText") != null);
    }

    const referenced = "<p id='label'><span aria-label='Actual label'>Text</span></p><p>Before <img aria-labelledby='label' aria-label='Wrong name' alt='Fallback' src=\"data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' width='20' height='10'%3E%3Crect width='20' height='10'/%3E%3C/svg%3E\"> after</p>";
    const unsupported = try supervisedWithFeatures(referenced, null, &features, &.{}, worker_policy);
    defer api.zhtml2pdf_result_free(unsupported);
    try std.testing.expectEqual(api.RenderStatus.unsupported, unsupported.status);
    try std.testing.expect(std.mem.indexOf(u8, unsupported.message, "UnsupportedPdfUaLabelledBy") != null);
    const task = api.zhtml2pdf_task_create() orelse return error.TaskAllocationFailed;
    defer std.testing.expectEqual(api.RenderStatus.ok, api.zhtml2pdf_task_free(task)) catch unreachable;
    var report: ?*api.RenderResult = null;
    const status = api.zhtml2pdf_preflight(task, referenced.ptr, referenced.len, null, &features, &worker_policy, &report);
    defer api.zhtml2pdf_result_free(report);
    try std.testing.expectEqual(api.RenderStatus.unsupported, status);
    const json = api.zhtml2pdf_preflight_json(report) orelse return error.MissingPreflightReport;
    const parsed = try std.json.parseFromSlice(std.json.Value, std.testing.allocator, std.mem.span(json), .{});
    defer parsed.deinit();
    const issues = parsed.value.object.get("issues").?.array.items;
    try std.testing.expectEqualStrings("unsupported_image_label_reference", issues[0].object.get("code").?.string);
    for ([_][]const u8{
        "<span id='label' aria-label='Named elsewhere'>Text</span><img aria-labelledby='label' alt='Fallback' src=\"data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg'/%3E\">",
        "<style>.label{visibility:hidden}</style><span id='label' class='label'>Text</span><img aria-labelledby='label' alt='Fallback' src=\"data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg'/%3E\">",
        "<style>#label::before{content:'Hidden';visibility:hidden}</style><span id='label'>Text</span><img aria-labelledby='label' alt='Fallback' src=\"data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg'/%3E\">",
        "<style>#label::before{content:attr(data-prefix)}</style><span id='label' data-prefix='Label'>Text</span><img aria-labelledby='label' alt='Fallback' src=\"data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg'/%3E\">",
        "<span id='label'>Value <span role='slider'>5</span></span><img aria-labelledby='label' alt='Fallback' src=\"data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg'/%3E\">",
        "<span id='label'>Value <input value='5'></span><img aria-labelledby='label' alt='Fallback' src=\"data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg'/%3E\">",
        "<span id='label'>Value <img aria-label='Other' alt='Wrong'></span><img aria-labelledby='label' alt='Fallback' src=\"data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg'/%3E\">",
        "<span id='label'>Value <img role='presentation' alt='Ignored'></span><img aria-labelledby='label' alt='Fallback' src=\"data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg'/%3E\">",
        "<span id='label'>Value <img aria-labelledby='other' alt='Wrong'></span><span id='other'>Name</span><img aria-labelledby='label' alt='Fallback' src=\"data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg'/%3E\">",
        "<span id='label' style='display:none'>Value <img aria-hidden='true' title='Unknown'></span><img aria-labelledby='label' alt='Fallback' src=\"data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg'/%3E\">",
        "<span id='label' style='display:none'>Value <svg aria-hidden='true'><text>Unknown</text></svg></span><img aria-labelledby='label' alt='Fallback' src=\"data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg'/%3E\">",
        "<span id='label'>Value <span style='display:contents'>5</span></span><img aria-labelledby='label' alt='Fallback' src=\"data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg'/%3E\">",
        "<span id='label' aria-labelledby='other'>Text</span><span id='other' aria-labelledby='label'>Other</span><img aria-labelledby='label' alt='Fallback' src=\"data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg'/%3E\">",
        "<span id='label'>Text</span><img aria-labelledby='" ++
            "label label label label label label label label " ++
            "label label label label label label label label " ++
            "label label label label label label label label " ++
            "label label label label label label label label label' " ++
            "alt='Fallback' src=\"data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg'/%3E\">",
        "<script id='label'>Text</script><img aria-labelledby='label' alt='Fallback' src=\"data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg'/%3E\">",
    }) |html| {
        const invalid = try supervisedWithFeatures(html, null, &features, &.{}, worker_policy);
        defer api.zhtml2pdf_result_free(invalid);
        try std.testing.expectEqual(api.RenderStatus.unsupported, invalid.status);
        try std.testing.expect(std.mem.indexOf(u8, invalid.message, "UnsupportedPdfUaLabelledBy") != null);
    }
    for ([_]usize{ 16 * 1024, 16 * 1024 + 1 }) |length| {
        const label = try std.testing.allocator.alloc(u8, length);
        defer std.testing.allocator.free(label);
        @memset(label, 'A');
        const html = try std.fmt.allocPrint(std.testing.allocator, "<span id='label' style='display:none'><b>{s}</b>{s}</span><p>Before <img aria-labelledby='label' src=\"data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' width='20' height='10'%3E%3Crect width='20' height='10'/%3E%3C/svg%3E\"> after</p>", .{ label[0 .. length / 2], label[length / 2 ..] });
        defer std.testing.allocator.free(html);
        const limited = try supervisedWithFeatures(html, null, &features, &.{}, worker_policy);
        defer api.zhtml2pdf_result_free(limited);
        if (length > 16 * 1024) {
            try std.testing.expectEqual(api.RenderStatus.resource_limit, limited.status);
        } else {
            try std.testing.expectEqual(api.RenderStatus.ok, limited.status);
            var reader = c.qpdf_init();
            try std.testing.expect(reader != null);
            defer c.qpdf_cleanup(&reader);
            c.qpdf_silence_errors(reader);
            try std.testing.expectEqual(@as(c_int, 0), c.qpdf_read_memory(reader, "long-image-alternative", @ptrCast(limited.pdf.ptr), limited.pdf.len, null));
            const structure = c.qpdf_oh_get_key(reader, c.qpdf_get_root(reader), "/StructTreeRoot");
            const alt = (try firstFigureAlternative(std.testing.allocator, reader, structure)) orelse return error.MissingImageAlternativeText;
            defer std.testing.allocator.free(alt);
            try std.testing.expectEqualStrings(label, alt);
        }
    }
    for ([_]usize{ 32766, 32767 }) |comment_count| {
        var html: std.ArrayList(u8) = .empty;
        defer html.deinit(std.testing.allocator);
        try html.appendSlice(std.testing.allocator, "<span id='label' style='display:none'>A");
        for (0..comment_count) |_| try html.appendSlice(std.testing.allocator, "<!---->");
        try html.appendSlice(std.testing.allocator, "</span><p>Before <img aria-labelledby='label' src=\"data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' width='20' height='10'%3E%3Crect width='20' height='10'/%3E%3C/svg%3E\"> after</p>");
        const limited = try supervisedWithFeatures(html.items, null, &features, &.{}, worker_policy);
        defer api.zhtml2pdf_result_free(limited);
        try std.testing.expectEqual(
            if (comment_count == 32766) api.RenderStatus.ok else api.RenderStatus.resource_limit,
            limited.status,
        );
    }
    const ordinary = try supervised(referenced, worker_policy);
    defer api.zhtml2pdf_result_free(ordinary);
    try std.testing.expectEqual(api.RenderStatus.ok, ordinary.status);
}

test "PDF/UA reports unsupported SVG title separately from label references" {
    const features: api.PdfFeatures = .{ .conformance = .pdfua_1 };
    const cases = [_][]const u8{
        "<svg width='20' height='10'><title aria-label='Named'>Raw</title><rect width='20' height='10'/></svg>",
        "<style>title::before{content:'pre'}</style><svg width='20' height='10'><title>Raw</title><rect width='20' height='10'/></svg>",
        "<svg id='chart' aria-labelledby='chart' width='20' height='10'><title>Complex <tspan>name</tspan></title><rect width='20' height='10'/></svg>",
        "<span id='label' style='display:none'>Value <svg><title>Complex <tspan>name</tspan></title></svg></span><img aria-labelledby='label' alt='Fallback' src=\"data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg'/%3E\">",
        "<span id='label' style='display:none'>Value <svg><title aria-label='Named'>Raw</title></svg></span><img aria-labelledby='label' alt='Fallback' src=\"data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg'/%3E\">",
        "<style>title::before{content:'pre'}</style><span id='label' style='display:none'>Value <svg><title>Raw</title></svg></span><img aria-labelledby='label' alt='Fallback' src=\"data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg'/%3E\">",
    };
    for (cases) |html| {
        const result = try supervisedWithFeatures(html, null, &features, &.{}, worker_policy);
        defer api.zhtml2pdf_result_free(result);
        try std.testing.expectEqual(api.RenderStatus.unsupported, result.status);
        try std.testing.expect(std.mem.indexOf(u8, result.message, "UnsupportedPdfUaSvgTitle") != null);

        const task = api.zhtml2pdf_task_create() orelse return error.TaskAllocationFailed;
        defer std.testing.expectEqual(api.RenderStatus.ok, api.zhtml2pdf_task_free(task)) catch unreachable;
        var report: ?*api.RenderResult = null;
        const status = api.zhtml2pdf_preflight(task, html.ptr, html.len, null, &features, &worker_policy, &report);
        defer api.zhtml2pdf_result_free(report);
        try std.testing.expectEqual(api.RenderStatus.unsupported, status);
        const json = api.zhtml2pdf_preflight_json(report) orelse return error.MissingPreflightReport;
        const parsed = try std.json.parseFromSlice(std.json.Value, std.testing.allocator, std.mem.span(json), .{});
        defer parsed.deinit();
        const issues = parsed.value.object.get("issues").?.array.items;
        try std.testing.expectEqualStrings("unsupported_svg_title", issues[0].object.get("code").?.string);
    }
}

test "PDF/UA bounds image alternatives embedded in image label references" {
    const features: api.PdfFeatures = .{ .conformance = .pdfua_1 };
    for ([_]usize{ 16 * 1024, 16 * 1024 + 1 }) |length| {
        const label = try std.testing.allocator.alloc(u8, length);
        defer std.testing.allocator.free(label);
        @memset(label, 'A');
        const html = try std.fmt.allocPrint(
            std.testing.allocator,
            "<span id='label' style='display:none'><img alt='{s}'></span><p>Before <img aria-labelledby='label' src=\"data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' width='20' height='10'%3E%3Crect width='20' height='10'/%3E%3C/svg%3E\"> after</p>",
            .{label},
        );
        defer std.testing.allocator.free(html);
        const result = try supervisedWithFeatures(html, null, &features, &.{}, worker_policy);
        defer api.zhtml2pdf_result_free(result);
        if (length > 16 * 1024) {
            try std.testing.expectEqual(api.RenderStatus.resource_limit, result.status);
        } else {
            try std.testing.expectEqual(api.RenderStatus.ok, result.status);
            var reader = c.qpdf_init();
            try std.testing.expect(reader != null);
            defer c.qpdf_cleanup(&reader);
            c.qpdf_silence_errors(reader);
            try std.testing.expectEqual(@as(c_int, 0), c.qpdf_read_memory(reader, "embedded-image-alternative", @ptrCast(result.pdf.ptr), result.pdf.len, null));
            const structure = c.qpdf_oh_get_key(reader, c.qpdf_get_root(reader), "/StructTreeRoot");
            const alt = (try firstFigureAlternative(std.testing.allocator, reader, structure)) orelse return error.MissingImageAlternativeText;
            defer std.testing.allocator.free(alt);
            try std.testing.expectEqualStrings(label, alt);
        }
    }
}

test "PDF/UA bounds SVG titles embedded in image label references" {
    const features: api.PdfFeatures = .{ .conformance = .pdfua_1 };
    for ([_]usize{ 16 * 1024, 16 * 1024 + 1 }) |length| {
        const label = try std.testing.allocator.alloc(u8, length);
        defer std.testing.allocator.free(label);
        @memset(label, 'A');
        const html = try std.fmt.allocPrint(std.testing.allocator, "<span id='label' style='display:none'><svg><title>{s}</title></svg></span><p>Before <img aria-labelledby='label' src=\"data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' width='20' height='10'%3E%3Crect width='20' height='10'/%3E%3C/svg%3E\"> after</p>", .{label});
        defer std.testing.allocator.free(html);
        const result = try supervisedWithFeatures(html, null, &features, &.{}, worker_policy);
        defer api.zhtml2pdf_result_free(result);
        if (length > 16 * 1024) {
            try std.testing.expectEqual(api.RenderStatus.resource_limit, result.status);
        } else {
            try std.testing.expectEqual(api.RenderStatus.ok, result.status);
            var reader = c.qpdf_init();
            try std.testing.expect(reader != null);
            defer c.qpdf_cleanup(&reader);
            c.qpdf_silence_errors(reader);
            try std.testing.expectEqual(@as(c_int, 0), c.qpdf_read_memory(reader, "embedded-svg-title", @ptrCast(result.pdf.ptr), result.pdf.len, null));
            const structure = c.qpdf_oh_get_key(reader, c.qpdf_get_root(reader), "/StructTreeRoot");
            const alt = (try firstFigureAlternative(std.testing.allocator, reader, structure)) orelse return error.MissingImageAlternativeText;
            defer std.testing.allocator.free(alt);
            try std.testing.expectEqualStrings(label, alt);
        }
    }
    for ([_]usize{ 32764, 32765 }) |comment_count| {
        var html: std.ArrayList(u8) = .empty;
        defer html.deinit(std.testing.allocator);
        try html.appendSlice(std.testing.allocator, "<span id='label' style='display:none'><svg>");
        for (0..comment_count) |_| try html.appendSlice(std.testing.allocator, "<!---->");
        try html.appendSlice(std.testing.allocator, "<title>A</title></svg></span><p>Before <img aria-labelledby='label' src=\"data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' width='20' height='10'%3E%3Crect width='20' height='10'/%3E%3C/svg%3E\"> after</p>");
        const result = try supervisedWithFeatures(html.items, null, &features, &.{}, worker_policy);
        defer api.zhtml2pdf_result_free(result);
        try std.testing.expectEqual(if (comment_count == 32764) api.RenderStatus.ok else api.RenderStatus.resource_limit, result.status);
    }
}

test "PDF/UA bounds direct SVG title names" {
    const features: api.PdfFeatures = .{ .conformance = .pdfua_1 };
    for ([_]usize{ 16 * 1024, 16 * 1024 + 1 }) |length| {
        const label = try std.testing.allocator.alloc(u8, length);
        defer std.testing.allocator.free(label);
        @memset(label, 'A');
        const html = try std.fmt.allocPrint(std.testing.allocator, "<svg width='20' height='10'><title>{s}</title><rect width='20' height='10'/></svg>", .{label});
        defer std.testing.allocator.free(html);
        const result = try supervisedWithFeatures(html, null, &features, &.{}, worker_policy);
        defer api.zhtml2pdf_result_free(result);
        try std.testing.expectEqual(if (length == 16 * 1024) api.RenderStatus.ok else api.RenderStatus.resource_limit, result.status);
        if (result.status == .ok) {
            var reader = c.qpdf_init();
            try std.testing.expect(reader != null);
            defer c.qpdf_cleanup(&reader);
            c.qpdf_silence_errors(reader);
            try std.testing.expectEqual(@as(c_int, 0), c.qpdf_read_memory(reader, "svg-title", @ptrCast(result.pdf.ptr), result.pdf.len, null));
            const structure = c.qpdf_oh_get_key(reader, c.qpdf_get_root(reader), "/StructTreeRoot");
            const alt = (try firstFigureAlternative(std.testing.allocator, reader, structure)) orelse return error.MissingImageAlternativeText;
            defer std.testing.allocator.free(alt);
            try std.testing.expectEqualStrings(label, alt);
        }
    }
}

test "PDF/UA treats aria-hidden images and barcodes as artifacts" {
    const features: api.PdfFeatures = .{ .conformance = .pdfua_1 };
    const html =
        \\<html lang="en"><head><title>Accessible report</title></head><body>
        \\<p>Visible content</p>
        \\<svg aria-hidden="true" width="12" height="12"><rect width="12" height="12"/></svg>
        \\<div aria-hidden="true"><svg aria-hidden="false" width="12" height="12"><rect width="12" height="12"/></svg></div>
        \\<div class="barcode barcode-qr" data-value="123" aria-hidden="true"></div>
        \\<svg aria-label="Sales chart" width="12" height="12"><rect width="12" height="12"/></svg>
        \\</body></html>
    ;
    const result = try supervisedWithFeatures(html, null, &features, &.{}, worker_policy);
    defer api.zhtml2pdf_result_free(result);
    if (result.status != .ok) std.log.warn("PDF/UA hidden graphics: {s}", .{result.message});
    try std.testing.expectEqual(api.RenderStatus.ok, result.status);
    try writePdfPreview(result.pdf, "conformance/preview-feature-hidden-graphics.pdf", .native);

    var reader = c.qpdf_init();
    try std.testing.expect(reader != null);
    defer c.qpdf_cleanup(&reader);
    c.qpdf_silence_errors(reader);
    try std.testing.expectEqual(@as(c_int, 0), c.qpdf_read_memory(reader, "hidden-graphics", @ptrCast(result.pdf.ptr), result.pdf.len, null));
    const structure = c.qpdf_oh_get_key(reader, c.qpdf_get_root(reader), "/StructTreeRoot");
    const alt = (try firstFigureAlternative(std.testing.allocator, reader, structure)).?;
    defer std.testing.allocator.free(alt);
    try std.testing.expectEqualStrings("Sales chart", alt);

    const path = native_preview_root ++ "conformance/preview-feature-hidden-graphics.pdf";
    const text = try runTool(.{ .argv = &.{ "pdftotext", path, "-" } });
    defer std.testing.allocator.free(text.stdout);
    defer std.testing.allocator.free(text.stderr);
    try std.testing.expect(text.term.success());
    try std.testing.expectEqualStrings("Visible content", std.mem.trim(u8, text.stdout, " \t\r\n\x0c"));
    const check = try runTool(.{ .argv = &.{ "qpdf", "--check", path } });
    defer std.testing.allocator.free(check.stdout);
    defer std.testing.allocator.free(check.stderr);
    try std.testing.expect(check.term.success());
    const qdf = try runTool(.{ .argv = &.{ "qpdf", "--qdf", "--object-streams=disable", path, "-" } });
    defer std.testing.allocator.free(qdf.stdout);
    defer std.testing.allocator.free(qdf.stderr);
    try std.testing.expect(qdf.term.success());
    try std.testing.expectEqual(@as(usize, 3), std.mem.count(u8, qdf.stdout, "/Artifact BMC"));
    const figure = std.mem.indexOf(u8, qdf.stdout, "/Figure << /MCID") orelse return error.MissingFigureContent;
    const end = std.mem.indexOfPos(u8, qdf.stdout, figure, "EMC") orelse return error.MissingFigureContent;
    try std.testing.expect(std.mem.indexOf(u8, qdf.stdout[figure..end], " f") != null);
}

test "PDF/UA reports PDF finalizer warnings in rendering and preflight" {
    const features: api.PdfFeatures = .{ .conformance = .pdfua_1 };
    const clean_html = "<html lang='en'><head><title>Report</title></head><body><p>Visible content</p></body></html>";
    const clean = try supervisedWithFeatures(clean_html, null, &features, &.{}, worker_policy);
    defer api.zhtml2pdf_result_free(clean);
    try std.testing.expectEqual(api.RenderStatus.ok, clean.status);
    try std.testing.expect(std.mem.indexOf(u8, clean.message, "PDF finalizer reported") == null);
    const html = "<html lang='en'><head><title>Report</title></head><body>" ++
        "<p>Visible content</p><svg aria-hidden='true' width='12' height='12'>" ++
        "<rect width='12' height='12'/></svg></body></html>";
    const result = try supervisedWithFeatures(html, null, &features, &.{}, worker_policy);
    defer api.zhtml2pdf_result_free(result);
    try std.testing.expectEqual(api.RenderStatus.ok, result.status);
    try std.testing.expect(std.mem.indexOf(u8, result.message, "PDF finalizer reported") != null);
    try std.testing.expect(std.mem.indexOf(u8, result.message, "file is damaged") != null);

    var report: ?*api.RenderResult = null;
    const status = api.zhtml2pdf_preflight(null, html.ptr, html.len, null, &features, &worker_policy, &report);
    defer api.zhtml2pdf_result_free(report);
    try std.testing.expectEqual(api.RenderStatus.ok, status);
    const json = api.zhtml2pdf_preflight_json(report) orelse return error.MissingPreflightReport;
    const parsed = try std.json.parseFromSlice(std.json.Value, std.testing.allocator, std.mem.span(json), .{});
    defer parsed.deinit();
    try std.testing.expect(parsed.value.object.get("ok").?.bool);
    const issues = parsed.value.object.get("issues").?.array.items;
    try std.testing.expectEqual(@as(usize, 1), issues.len);
    try std.testing.expectEqualStrings("pdf_metadata_warning", issues[0].object.get("code").?.string);
    try std.testing.expectEqualStrings("warning", issues[0].object.get("severity").?.string);
    try std.testing.expect(std.mem.indexOf(u8, issues[0].object.get("message").?.string, "file is damaged") != null);
}

test "PDF/UA requires structured content for block images and vector barcodes" {
    defer file_io.deleteFileAbsolute(variant_path) catch {};
    const features: api.PdfFeatures = .{ .conformance = .pdfua_1 };
    const cases = [_]struct { html: []const u8, alt: []const u8 }{
        .{ .html = "<svg style='display:block' width='12' height='12' aria-label='Chart'><rect width='12' height='12'/></svg>", .alt = "Chart" },
        .{ .html = "<div class='barcode barcode-qr' data-value='123' data-alt='QR code'></div>", .alt = "QR code" },
    };
    for (cases) |item| {
        const result = try supervisedWithFeatures(item.html, null, &features, &.{}, worker_policy);
        defer api.zhtml2pdf_result_free(result);
        if (result.status == .unsupported) {
            try std.testing.expect(std.mem.indexOf(u8, result.message, "UnsupportedPdfUaFigure") != null);
            continue;
        }
        if (result.status != .ok) std.log.warn("PDF/UA figure: {s}", .{result.message});
        try std.testing.expectEqual(api.RenderStatus.ok, result.status);
        var reader = c.qpdf_init();
        try std.testing.expect(reader != null);
        defer c.qpdf_cleanup(&reader);
        c.qpdf_silence_errors(reader);
        try std.testing.expectEqual(@as(c_int, 0), c.qpdf_read_memory(reader, "figure", @ptrCast(result.pdf.ptr), result.pdf.len, null));
        const structure = c.qpdf_oh_get_key(reader, c.qpdf_get_root(reader), "/StructTreeRoot");
        const alt = (try firstFigureAlternative(std.testing.allocator, reader, structure)) orelse return error.MissingFigureAlternative;
        defer std.testing.allocator.free(alt);
        try std.testing.expectEqualStrings(item.alt, alt);
        try file_io.writeFileAbsolute(variant_path, result.pdf);
        const text = try runTool(.{ .argv = &.{ "pdftotext", variant_path, "-" } });
        defer std.testing.allocator.free(text.stdout);
        defer std.testing.allocator.free(text.stderr);
        try std.testing.expect(text.term.success());
        try std.testing.expectEqualStrings("", std.mem.trim(u8, text.stdout, " \t\r\n\x0c"));
        const qdf = try runTool(.{ .argv = &.{ "qpdf", "--qdf", "--object-streams=disable", variant_path, "-" } });
        defer std.testing.allocator.free(qdf.stdout);
        defer std.testing.allocator.free(qdf.stderr);
        try std.testing.expect(qdf.term.success());
        const begin = std.mem.indexOf(u8, qdf.stdout, "/Figure << /MCID") orelse return error.MissingFigureContent;
        const end = std.mem.indexOfPos(u8, qdf.stdout, begin, "EMC") orelse return error.MissingFigureContent;
        const content = qdf.stdout[begin..end];
        try std.testing.expect(std.mem.indexOf(u8, content, " f") != null or std.mem.indexOf(u8, content, " Do") != null);
    }
}

test "PDF/UA reports navigation inside artifacts as unsupported" {
    const features: api.PdfFeatures = .{ .conformance = .pdfua_1 };
    const cases = [_][]const u8{
        "<html lang='en'><head><title>Hidden link</title></head><body><p>Visible content</p><div aria-hidden='true'><a href='https://example.com'>Hidden link</a></div></body></html>",
        "<html lang='en'><head><title>Hidden link</title><style>@page{size:120pt 100pt;margin:5pt}.long{height:200pt;position:relative}</style></head><body><div aria-hidden='true'><a href='https://example.com'>Hidden link</a></div><div class='long'>Visible content</div></body></html>",
        "<html lang='en'><head><title>Hidden link</title></head><body><p>Visible <a aria-hidden='true' href='https://example.com'>Hidden</a> text.</p></body></html>",
    };
    for (cases) |html| {
        const result = try supervisedWithFeatures(html, null, &features, &.{}, worker_policy);
        defer api.zhtml2pdf_result_free(result);
        if (result.status != .unsupported) std.log.warn("PDF/UA hidden navigation: {s}", .{result.message});
        try std.testing.expectEqual(api.RenderStatus.unsupported, result.status);
        try std.testing.expect(std.mem.indexOf(u8, result.message, "UnsupportedArtifactNavigation") != null);
    }
}

test "PDF/UA maps HTML and ARIA articles to PDF Art structure" {
    defer file_io.deleteFileAbsolute(variant_path) catch {};
    const features: api.PdfFeatures = .{ .conformance = .pdfua_1 };
    const html = "<html lang='en'><head><title>Articles</title></head><body><article><h1>First</h1><p>Content.</p></article><div role='article'><h2>Second</h2><p>More content.</p></div></body></html>";
    const result = try supervisedWithFeatures(html, null, &features, &.{}, worker_policy);
    defer api.zhtml2pdf_result_free(result);
    if (result.status != .ok) std.log.warn("PDF/UA articles: {s}", .{result.message});
    try std.testing.expectEqual(api.RenderStatus.ok, result.status);
    try file_io.writeFileAbsolute(variant_path, result.pdf);
    const qdf = try runTool(.{ .argv = &.{ "qpdf", "--qdf", "--object-streams=disable", variant_path, "-" } });
    defer std.testing.allocator.free(qdf.stdout);
    defer std.testing.allocator.free(qdf.stderr);
    try std.testing.expect(qdf.term.success());
    try std.testing.expectEqual(@as(usize, 2), std.mem.count(u8, qdf.stdout, "/S /Art\n"));
}

test "PDF/UA associates table cells with their rows" {
    const features: api.PdfFeatures = .{ .conformance = .pdfua_1 };
    const html = "<html lang='en'><head><title>Invoice</title></head><body><table><thead><tr><th>Item</th><th>Price</th></tr></thead><tbody><tr><td>Paper</td><td>12</td></tr></tbody></table></body></html>";
    const result = try supervisedWithFeatures(html, null, &features, &.{}, worker_policy);
    defer api.zhtml2pdf_result_free(result);
    if (result.status != .ok) std.log.warn("PDF/UA table: {s}", .{result.message});
    try std.testing.expectEqual(api.RenderStatus.ok, result.status);
    var reader = c.qpdf_init();
    try std.testing.expect(reader != null);
    defer c.qpdf_cleanup(&reader);
    c.qpdf_silence_errors(reader);
    try std.testing.expectEqual(@as(c_int, 0), c.qpdf_read_memory(reader, "table-structure", @ptrCast(result.pdf.ptr), result.pdf.len, null));
    const structure = c.qpdf_oh_get_key(reader, c.qpdf_get_root(reader), "/StructTreeRoot");
    try std.testing.expectEqual(@as(usize, 4), try countCellsInRows(reader, structure));
}

test "PDF/UA retains table cell spans in structure attributes" {
    defer file_io.deleteFileAbsolute(variant_path) catch {};
    const features: api.PdfFeatures = .{ .conformance = .pdfua_1 };
    const html = "<html lang='en'><head><title>Spans</title></head><body><table><tr><th>A</th><th>B</th><th>C</th></tr><tr><td rowspan='2'>One</td><td colspan='2'>Two</td></tr><tr><td>Three</td><td>Four</td></tr></table></body></html>";
    const result = try supervisedWithFeatures(html, null, &features, &.{}, worker_policy);
    defer api.zhtml2pdf_result_free(result);
    if (result.status != .ok) std.log.warn("PDF/UA spans: {s}", .{result.message});
    try std.testing.expectEqual(api.RenderStatus.ok, result.status);
    try file_io.writeFileAbsolute(variant_path, result.pdf);
    const qdf = try runTool(.{ .argv = &.{ "qpdf", "--qdf", "--object-streams=disable", variant_path, "-" } });
    defer std.testing.allocator.free(qdf.stdout);
    defer std.testing.allocator.free(qdf.stderr);
    try std.testing.expect(qdf.term.success());
    try std.testing.expect(std.mem.indexOf(u8, qdf.stdout, "/ColSpan 2") != null);
    try std.testing.expect(std.mem.indexOf(u8, qdf.stdout, "/RowSpan 2") != null);
    try std.testing.expectEqual(@as(usize, 3), std.mem.count(u8, qdf.stdout, "/Scope /Column"));
}

test "PDF/UA supports explicit table header scopes and rejects unsupported associations" {
    defer file_io.deleteFileAbsolute(variant_path) catch {};
    const features: api.PdfFeatures = .{ .conformance = .pdfua_1 };
    const html = "<html lang='en'><head><title>Headers</title></head><body><table><tr><th scope='col'>Name</th><th scope='col'>Value</th></tr><tr><th scope='row'>First</th><td>12</td></tr></table></body></html>";
    const result = try supervisedWithFeatures(html, null, &features, &.{}, worker_policy);
    defer api.zhtml2pdf_result_free(result);
    if (result.status != .ok) std.log.warn("PDF/UA header scopes: {s}", .{result.message});
    try std.testing.expectEqual(api.RenderStatus.ok, result.status);
    try file_io.writeFileAbsolute(variant_path, result.pdf);
    const qdf = try runTool(.{ .argv = &.{ "qpdf", "--qdf", "--object-streams=disable", variant_path, "-" } });
    defer std.testing.allocator.free(qdf.stdout);
    defer std.testing.allocator.free(qdf.stderr);
    try std.testing.expect(qdf.term.success());
    try std.testing.expectEqual(@as(usize, 2), std.mem.count(u8, qdf.stdout, "/Scope /Column"));
    try std.testing.expectEqual(@as(usize, 1), std.mem.count(u8, qdf.stdout, "/Scope /Row"));

    const unsupported = [_][]const u8{
        "<table><tr><th scope='colgroup'>Group</th></tr><tr><td>Value</td></tr></table>",
        "<table><tr><th id='h'>Header</th></tr><tr><td headers='h'>Value</td></tr></table>",
        "<table><tr><td>Value</td><td>Other</td></tr><tr><td>Value</td><th>Ambiguous</th></tr></table>",
    };
    for (unsupported) |input| {
        const rejected = try supervisedWithFeatures(input, null, &features, &.{}, worker_policy);
        defer api.zhtml2pdf_result_free(rejected);
        try std.testing.expectEqual(api.RenderStatus.unsupported, rejected.status);
        try std.testing.expect(std.mem.indexOf(u8, rejected.message, "UnsupportedPdfUaTableHeaders") != null);
    }
}

test "PDF/UA handles empty nested and paginated table cells" {
    const features: api.PdfFeatures = .{ .conformance = .pdfua_1 };
    const cases = [_][]const u8{
        "<table><tr><th>A</th><th>B</th></tr><tr><td></td><td>Value</td></tr></table>",
        "<table><tr><th>A</th><th>B</th></tr><tr><td>Outer<table><tr><th>Inner</th></tr><tr><td>Detail</td></tr></table></td><td>End</td></tr></table>",
        "<style>@page{size:200pt 160pt;margin:10pt}td,th{height:20pt}</style><table><thead><tr><th>A</th><th>B</th></tr></thead><tbody><tr><td rowspan='0'>First</td><td>One</td></tr><tr><td>Two</td></tr><tr><td>Three</td></tr></tbody><tbody><tr><td>Four</td><td>Five</td></tr><tr><td>Six</td><td>Seven</td></tr><tr><td>Eight</td><td>Nine</td></tr><tr><td>Ten</td><td>Eleven</td></tr></tbody></table>",
    };
    for (cases) |html| {
        const result = try supervisedWithFeatures(html, null, &features, &.{}, worker_policy);
        defer api.zhtml2pdf_result_free(result);
        if (result.status != .ok) std.log.warn("PDF/UA table edge case: {s}", .{result.message});
        try std.testing.expectEqual(api.RenderStatus.ok, result.status);
        var reader = c.qpdf_init();
        try std.testing.expect(reader != null);
        defer c.qpdf_cleanup(&reader);
        c.qpdf_silence_errors(reader);
        try std.testing.expectEqual(@as(c_int, 0), c.qpdf_read_memory(reader, "table-edge", @ptrCast(result.pdf.ptr), result.pdf.len, null));
        const structure = c.qpdf_oh_get_key(reader, c.qpdf_get_root(reader), "/StructTreeRoot");
        try std.testing.expect((try countCellsInRows(reader, structure)) >= 4);
    }
}

test "PDF/UA rejects unsupported inside markers and opacity without changing ordinary rendering" {
    const features: api.PdfFeatures = .{ .conformance = .pdfua_1 };
    const cases = [_]struct { html: []const u8, message: []const u8 }{
        .{ .html = "<ul style='list-style-position:inside'><li>First</li></ul>", .message = "UnsupportedPdfUaInsideList" },
        .{ .html = "<div style='opacity:.5'><p>Transparent text</p></div>", .message = "UnsupportedPdfUaOpacity" },
        .{ .html = "<html style='opacity:.5'><body><p>Transparent root</p></body></html>", .message = "UnsupportedPdfUaOpacity" },
    };
    for (cases) |item| {
        const rejected = try supervisedWithFeatures(item.html, null, &features, &.{}, worker_policy);
        defer api.zhtml2pdf_result_free(rejected);
        try std.testing.expectEqual(api.RenderStatus.unsupported, rejected.status);
        try std.testing.expect(std.mem.indexOf(u8, rejected.message, item.message) != null);
        const ordinary = try supervised(item.html, worker_policy);
        defer api.zhtml2pdf_result_free(ordinary);
        try std.testing.expectEqual(api.RenderStatus.ok, ordinary.status);
    }
}

test "PDF/UA structures list bodies labels and unique notes" {
    defer file_io.deleteFileAbsolute(variant_path) catch {};
    const features: api.PdfFeatures = .{ .conformance = .pdfua_1 };
    const html = "<html lang='en'><head><title>Lists and notes</title></head><body><h1>Report</h1><ul><li><p>First</p></li><li><p>Second</p></li></ul><div role='list'><article role='listitem'><h2>Third</h2><p>Details</p></article></div><aside role='note'>Note one</aside><aside role='note'>Note two</aside></body></html>";
    const result = try supervisedWithFeatures(html, null, &features, &.{}, worker_policy);
    defer api.zhtml2pdf_result_free(result);
    if (result.status != .ok) std.log.warn("PDF/UA lists and notes: {s}", .{result.message});
    try std.testing.expectEqual(api.RenderStatus.ok, result.status);
    try file_io.writeFileAbsolute(variant_path, result.pdf);
    const qdf = try runTool(.{ .argv = &.{ "qpdf", "--qdf", "--object-streams=disable", variant_path, "-" } });
    defer std.testing.allocator.free(qdf.stdout);
    defer std.testing.allocator.free(qdf.stderr);
    try std.testing.expect(qdf.term.success());
    try std.testing.expectEqual(@as(usize, 2), std.mem.count(u8, qdf.stdout, "/S /Lbl\n"));
    try std.testing.expectEqual(@as(usize, 3), std.mem.count(u8, qdf.stdout, "/S /LBody\n"));
    try std.testing.expect(std.mem.indexOf(u8, qdf.stdout, "/IDTree") != null);
    try std.testing.expect(std.mem.indexOf(u8, qdf.stdout, "/ID (zhtml2pdf-note-0000000000000001)") != null);
    try std.testing.expect(std.mem.indexOf(u8, qdf.stdout, "/ID (zhtml2pdf-note-0000000000000002)") != null);
}

test "PDF/UA renders the structured document preview" {
    const features: api.PdfFeatures = .{ .conformance = .pdfa_2b_pdfua_1 };
    const result = try supervisedWithFeatures(@embedFile("fixtures/feature-conformance.html"), null, &features, &.{}, worker_policy);
    defer api.zhtml2pdf_result_free(result);
    if (result.status != .ok) std.log.warn("PDF/UA structured preview: {s}", .{result.message});
    try std.testing.expectEqual(api.RenderStatus.ok, result.status);
    try writePdfPreview(result.pdf, "conformance/preview-feature-conformance-ua.pdf", .native);
    var reader = c.qpdf_init();
    try std.testing.expect(reader != null);
    defer c.qpdf_cleanup(&reader);
    c.qpdf_silence_errors(reader);
    try std.testing.expectEqual(@as(c_int, 0), c.qpdf_read_memory(reader, "structured-preview", @ptrCast(result.pdf.ptr), result.pdf.len, null));
    const structure = c.qpdf_oh_get_key(reader, c.qpdf_get_root(reader), "/StructTreeRoot");
    try std.testing.expect((try countCellsInRows(reader, structure)) > 0);
}

test "barcode elements reject invalid types and require PDF/UA alternative text" {
    try std.testing.expectEqual(@as(c_int, 58), api.barcodes.symbologyFromName("qr").?);
    try std.testing.expectEqual(@as(c_int, 20), api.barcodes.symbologyFromName("code128").?);
    try std.testing.expectEqual(@as(c_int, 71), api.barcodes.symbologyFromName("id-71").?);
    const significant_whitespace = try supervised(
        "<div class=\"barcode barcode-code39\" data-value=\" A \"></div>",
        worker_policy,
    );
    defer api.zhtml2pdf_result_free(significant_whitespace);
    try std.testing.expectEqual(api.RenderStatus.ok, significant_whitespace.status);

    const invalid_type = try supervised(
        "<div class=\"barcode barcode-not-real\" data-value=\"123\"></div>",
        worker_policy,
    );
    defer api.zhtml2pdf_result_free(invalid_type);
    try std.testing.expectEqual(api.RenderStatus.invalid_request, invalid_type.status);

    const features: api.PdfFeatures = .{ .conformance = .pdfua_1 };
    const no_alt = try supervisedWithFeatures(
        "<div class=\"barcode barcode-qr\" data-value=\"https://example.com\"></div>",
        null,
        &features,
        &.{},
        worker_policy,
    );
    defer api.zhtml2pdf_result_free(no_alt);
    try std.testing.expectEqual(api.RenderStatus.unsupported, no_alt.status);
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
    var legacy: api.PdfFeaturesV1 = undefined;
    api.zhtml2pdf_pdf_features_init(@ptrCast(&legacy), @sizeOf(api.PdfFeaturesV1));
    try std.testing.expectEqual(@as(usize, @sizeOf(api.PdfFeaturesV1)), legacy.struct_size);
    try std.testing.expectEqual(api.fast_options.Conformance.none, (try api.fast_options.normalizePdfFeatures(@ptrCast(&legacy))).conformance);
    try std.testing.expectEqual(@as(usize, @sizeOf(api.PdfFeaturesV1)), legacy.struct_size);
    const invalid = [_]api.PdfFeatures{
        .{ .struct_size = 0 },
        .{ .abi_version = 99 },
        .{ .object_streams = @fromBackingInt(@intCast(99)) },
        .{ .encryption = @fromBackingInt(@intCast(99)) },
        .{ .printing = @fromBackingInt(@intCast(99)) },
        .{ .conformance = @fromBackingInt(@intCast(99)) },
        .{ .conformance = .pdfa_2b, .encryption = .aes_256, .user_password = "reader", .owner_password = "owner" },
        .{ .conformance = .pdfx_4, .encryption = .aes_256, .user_password = "reader", .owner_password = "owner" },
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
    for ([_][]const u8{ "Marker", "Typography", "Small", "SWATCH", "OPTIONS-SECOND", "OPTIONS-END" }) |word| _ = try pdfWord(bbox, word);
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
        try std.testing.expect(marker.y + 0.01 >= case.top_mm * 72 / 25.4);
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
    try std.testing.expectEqual(@as(usize, 47) + language_fixtures.len, std.mem.count(u8, index, "<option "));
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

test "fast renderer serializes inline SVG as XML with HTML entities and xlink" {
    defer file_io.deleteFileAbsolute(variant_path) catch {};
    const html = try variantDocument("svg {display:block;}", "<svg width=\"80\" height=\"40\"><title>Alpha&nbsp;Beta &amp; Gamma</title><style>/* A &amp; B &lt; C */</style><defs><rect id=\"box\" width=\"80\" height=\"40\" fill=\"red\"/></defs><use xlink:href=\"#box\"/></svg><div>After</div>");
    defer std.testing.allocator.free(html);
    const bbox = try renderVariant(html, null);
    defer std.testing.allocator.free(bbox);
    _ = try pdfWord(bbox, "After");
    try expectPdfColor(variant_path, 30, 30, .{ 255, 0, 0 });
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

test "preview gallery catalogs the important document classes" {
    const c_abi = .{
        &api.zhtml2pdf_render_policy_init,
        &api.zhtml2pdf_render,
        &api.zhtml2pdf_render_with_stylesheets,
        &api.zhtml2pdf_render_with_resources,
        &api.zhtml2pdf_result_pdf,
        &api.zhtml2pdf_result_pdf_size,
        &api.zhtml2pdf_result_message,
        &api.zhtml2pdf_result_free,
        &api.zhtml2pdf_pdf_options_init,
        &api.zhtml2pdf_pdf_features_init,
    };
    std.mem.doNotOptimizeAway(c_abi);
    const index = try previewIndex("");
    defer std.testing.allocator.free(index);
    try std.testing.expectEqual(language_fixtures.len + 25, std.mem.count(u8, index, "<option "));
    for ([_][]const u8{
        "preview-feature-barcodes.pdf",
        "preview-feature-forms.pdf",
        "preview-feature-paged-media.pdf",
        "preview-feature-layout.pdf",
        "preview-feature-pagination.pdf",
        "preview-feature-navigation.pdf",
        "preview-feature-conformance.pdf",
        "preview-feature-conformance-image.pdf",
        "preview-annual-report.pdf",
        "preview-technical-guide.pdf",
        "preview-operations-dashboard.pdf",
        "preview-invoice-standard.pdf",
        "preview-invoice-modern.pdf",
        "preview-invoice-multipage.pdf",
        "preview-claim-form.pdf",
        "preview-claim-form-qt.pdf",
        "preview-branded-report.pdf",
        "page-counters/report.pdf",
        "page-counters/furniture-report-first-last.pdf",
        "page-counters/furniture-automatic.pdf",
        "preview-production-unicode.pdf",
    }) |filename| {
        if (std.mem.indexOf(u8, index, filename) == null) return error.ShowcaseCatalogMissingDocument;
    }
    try std.testing.expect(std.mem.indexOf(u8, index, "data-native-only=\"true\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, index, "addMissingSpecimens();") != null);
    try std.testing.expect(std.mem.indexOf(u8, index, "for (const option of selector.options)") != null);
    try std.testing.expect(std.mem.indexOf(u8, index, "class=\"api-section\" id=\"c-api\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, index, "zhtml2pdf_render_policy_init") != null);
    try std.testing.expect(std.mem.indexOf(u8, index, "{{OPTIONS}}") == null);
    try std.testing.expect(std.mem.indexOf(u8, index, "{{LANGUAGES}}") == null);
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

const VisualFeaturePreview = struct {
    name: []const u8,
    html: []const u8,
    markers: []const []const u8,
    min_pages: usize = 1,
    max_pages: usize = 1,
    conformance: bool = false,
    native_only: bool = false,
};

const visual_feature_previews = [_]VisualFeaturePreview{
    .{
        .name = "preview-feature-barcodes.pdf",
        .html = @embedFile("fixtures/feature-barcodes.html"),
        .markers = &.{ "Native barcode and QR catalogue.", "99 Zint symbologies", "Code128", "QR Code", "EAN Composite" },
        .max_pages = 7,
        .native_only = true,
    },
    .{
        .name = "preview-feature-forms.pdf",
        .html = @embedFile("fixtures/feature-forms.html"),
        .markers = &.{ "Fillable PDF, written as", "Print order request", "Selections survive PDF export.", "13 fields and 16 widget annotations" },
        .min_pages = 2,
        .max_pages = 2,
        .native_only = true,
    },
    .{
        .name = "preview-feature-paged-media.pdf",
        .html = @embedFile("fixtures/feature-paged-media.html"),
        .markers = &.{ "Pages become", "NORTHSTAR / PAGED MEDIA", "PAGED MEDIA / NATIVE LOOM", "PAGE 2 / 2", "Reliable running content", "Footnotes are collected", "1.1" },
        .min_pages = 2,
        .max_pages = 2,
        .native_only = true,
    },
    .{
        .name = "preview-feature-conformance.pdf",
        .html = @embedFile("fixtures/feature-conformance.html"),
        .markers = &.{ "Dokument trwały", "PDF/A-2b + PDF/UA-1", "Treść wizualna z opisami", "Kryteria pliku", "Przykłady semantycznych elementów", "Poziom pomocniczy" },
        .min_pages = 1,
        .max_pages = 1,
        .conformance = true,
    },
    .{
        .name = "preview-feature-layout.pdf",
        .html = @embedFile("fixtures/feature-layout.html"),
        .markers = &.{ "One document.", "Delivery priorities", "Quarterly service summary", "LAYOUT PREVIEW" },
        .min_pages = 2,
        .max_pages = 2,
    },
    .{
        .name = "preview-feature-painting.pdf",
        .html = @embedFile("fixtures/feature-painting.html"),
        .markers = &.{ "Surfaces, layers", "Operations", "Group opacity", "PAINTING PREVIEW" },
    },
    .{
        .name = "preview-feature-pagination.pdf",
        .html = @embedFile("fixtures/feature-pagination.html"),
        .markers = &.{ "Reliable delivery", "Consistent information across teams", "Board decisions requested", "Regional delivery transactions", "R-042", "Page 1 of 4", "Page 2 of 4", "Page 3 of 4", "Page 4 of 4" },
        .min_pages = 4,
        .max_pages = 4,
    },
    .{
        .name = "preview-feature-navigation.pdf",
        .html = @embedFile("fixtures/feature-navigation.html"),
        .markers = &.{ "A PDF that knows", "Contents", "External links", "Internal navigation", "Heading and destination hierarchy", "Navigation reference appendix", "Acceptance criteria", "Return to contents" },
        .min_pages = 7,
        .max_pages = 7,
    },
};

test "production worker writes focused layout painting and pagination feature previews" {
    for (visual_feature_previews) |fixture| {
        var policy = worker_policy;
        policy.strict_css = 1;
        const features: api.PdfFeatures = .{ .conformance = if (fixture.conformance) .pdfa_2b else .none };
        const result = if (fixture.conformance)
            try supervisedWithFeatures(fixture.html, null, &features, &.{}, policy)
        else
            try supervised(fixture.html, policy);
        defer api.zhtml2pdf_result_free(result);
        if (result.status != .ok) std.log.warn("{s} preview status={s}, diagnostic={s}", .{ fixture.name, @tagName(result.status), result.message });
        try std.testing.expectEqual(api.RenderStatus.ok, result.status);
        try writePdfPreview(result.pdf, fixture.name, .native);
        const path = try std.fs.path.join(std.testing.allocator, &.{ native_preview_root, fixture.name });
        defer std.testing.allocator.free(path);
        const info = try runTool(.{ .argv = &.{ "pdfinfo", path } });
        defer std.testing.allocator.free(info.stdout);
        defer std.testing.allocator.free(info.stderr);
        try std.testing.expect(info.term.success());
        const pages = try std.fmt.parseInt(usize, try pdfInfoField(info.stdout, "Pages"), 10);
        if (pages < fixture.min_pages or pages > fixture.max_pages)
            std.log.warn("{s} preview has {d} pages; expected {d} to {d}", .{ fixture.name, pages, fixture.min_pages, fixture.max_pages });
        try std.testing.expect(pages >= fixture.min_pages and pages <= fixture.max_pages);
        const text = try runTool(.{ .argv = &.{ "pdftotext", path, "-" } });
        defer std.testing.allocator.free(text.stdout);
        defer std.testing.allocator.free(text.stderr);
        try std.testing.expect(text.term.success());
        for (fixture.markers) |marker| {
            if (std.mem.indexOf(u8, text.stdout, marker) == null) {
                std.log.warn("{s} preview is missing text marker {s}", .{ fixture.name, marker });
                return error.FeaturePreviewMissingText;
            }
        }
        if (std.mem.eql(u8, fixture.name, "preview-feature-navigation.pdf")) {
            const urls = try runTool(.{ .argv = &.{ "pdfinfo", "-url", path } });
            defer std.testing.allocator.free(urls.stdout);
            defer std.testing.allocator.free(urls.stderr);
            try std.testing.expect(urls.term.success());
            try std.testing.expect(std.mem.indexOf(u8, urls.stdout, "https://example.com/zhtml2pdf/docs") != null);
            try std.testing.expect(std.mem.indexOf(u8, urls.stdout, "mailto:docs@example.com") != null);
            try std.testing.expect(std.mem.indexOf(u8, urls.stdout, "tel:+48001234567") != null);
            const qdf = try runTool(.{ .argv = &.{ "qpdf", "--qdf", "--object-streams=disable", path, "-" } });
            defer std.testing.allocator.free(qdf.stdout);
            defer std.testing.allocator.free(qdf.stderr);
            try std.testing.expect(qdf.term.success());
            try std.testing.expect(std.mem.count(u8, qdf.stdout, "/Subtype /Link") >= 60);
            try std.testing.expect(pdfDictionaryTokenCount(qdf.stdout, "/Dest") >= 60);
        }
        if (std.mem.eql(u8, fixture.name, "preview-feature-forms.pdf")) {
            const qdf = try runTool(.{ .argv = &.{ "qpdf", "--qdf", "--object-streams=disable", path, "-" } });
            defer std.testing.allocator.free(qdf.stdout);
            defer std.testing.allocator.free(qdf.stderr);
            try std.testing.expect(qdf.term.success());
            try std.testing.expect(std.mem.count(u8, qdf.stdout, "/Subtype /Widget") == 16);
            try std.testing.expect(std.mem.indexOf(u8, qdf.stdout, "/AcroForm") != null);
            try std.testing.expect(std.mem.indexOf(u8, qdf.stdout, "/Opt [") != null);
            try std.testing.expect(std.mem.count(u8, qdf.stdout, "/Ff 131072") == 1);
            try std.testing.expect(std.mem.indexOf(u8, qdf.stdout, "font: 9pt Helvetica") != null);
            try std.testing.expect(std.mem.count(u8, qdf.stdout, "/H /N") == 16);
            try std.testing.expect(std.mem.count(u8, qdf.stdout, "/F 28") == 16);
            try std.testing.expect(std.mem.indexOf(u8, qdf.stdout, "/NeedAppearances false") != null);
        }
        if (fixture.conformance) {
            const checked = try runTool(.{ .argv = &.{ "qpdf", "--check", path } });
            defer std.testing.allocator.free(checked.stdout);
            defer std.testing.allocator.free(checked.stderr);
            try std.testing.expect(checked.term.success());
            const qdf = try runTool(.{ .argv = &.{ "qpdf", "--qdf", "--object-streams=disable", path, "-" } });
            defer std.testing.allocator.free(qdf.stdout);
            defer std.testing.allocator.free(qdf.stderr);
            try std.testing.expect(qdf.term.success());
            for ([_][]const u8{
                "/GTS_PDFA1", "pdfaid:part>2", "pdfaid:conformance>B",
            }) |marker|
                try std.testing.expect(std.mem.indexOf(u8, qdf.stdout, marker) != null);
            const fonts = try runTool(.{ .argv = &.{ "pdffonts", path } });
            defer std.testing.allocator.free(fonts.stdout);
            defer std.testing.allocator.free(fonts.stderr);
            try std.testing.expect(fonts.term.success());
            try std.testing.expect(std.mem.indexOf(u8, fonts.stdout, " no ") == null);
        }
    }
}

test "WebKit writes focused layout painting and pagination feature previews" {
    api.init_zhtml2pdf();
    defer api.deinit_zhtml2pdf();
    for (visual_feature_previews) |fixture| {
        if (fixture.conformance or fixture.native_only) continue;
        try renderWebkitPreview(fixture.html, fixture.name);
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
    try std.testing.expectEqual(language_fixtures.len + 25, std.mem.count(u8, index, "<option "));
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

test "fast renderer follows HTML5 rules for semicolonless named entities" {
    defer file_io.deleteFileAbsolute(variant_path) catch {};
    const html = try variantDocument("", "Gamma&nbspDelta &copy2025 &euro100 &euro;100");
    defer std.testing.allocator.free(html);
    const bbox = try renderVariant(html, null);
    defer std.testing.allocator.free(bbox);
    _ = try pdfWord(bbox, "Gamma");
    _ = try pdfWord(bbox, "Delta");
    try std.testing.expect(std.mem.indexOf(u8, bbox, "nbsp") == null);
    try std.testing.expect(std.mem.indexOf(u8, bbox, "copy") == null);
    try std.testing.expect(std.mem.indexOf(u8, bbox, "euro100") != null);
    try std.testing.expect(std.mem.indexOf(u8, bbox, "©") != null);
    try std.testing.expect(std.mem.indexOf(u8, bbox, "€") != null);
}

test "fast renderer keeps escaped HTML entity text literal" {
    defer file_io.deleteFileAbsolute(variant_path) catch {};
    const html = try variantDocument("", "Literal &amp;nbsp; remains literal");
    defer std.testing.allocator.free(html);
    const bbox = try renderVariant(html, null);
    defer std.testing.allocator.free(bbox);
    try std.testing.expect(std.mem.indexOf(u8, bbox, "nbsp") != null);
}

test "fast renderer excludes hidden content and inactive resources" {
    defer file_io.deleteFileAbsolute(variant_path) catch {};
    const html = try variantDocument(
        ".hidden { display: none; }",
        "<script>SECRET_SCRIPT</script><div class=\"hidden\">SECRET_BLOCK <b>SECRET_CHILD</b></div><p>Visible<span class=\"hidden\">SECRET_INLINE</span></p><img class=\"hidden\" src=\"https://example.invalid/image.png\"><iframe src=\"file:///tmp/missing.html\"></iframe><div>Tail</div>",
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

test "fast renderer renders small elements smaller by default" {
    defer file_io.deleteFileAbsolute(variant_path) catch {};
    const html = try variantDocument(
        "",
        "<span>NormalSize</span> <small>SmallSize</small> <small style=\"font-size:12pt\">ExplicitSize</small>",
    );
    defer std.testing.allocator.free(html);
    const bbox = try renderVariant(html, null);
    defer std.testing.allocator.free(bbox);

    const normal = try pdfWord(bbox, "NormalSize");
    const small = try pdfWord(bbox, "SmallSize");
    const explicit = try pdfWord(bbox, "ExplicitSize");
    try std.testing.expect(small.height < normal.height);
    try std.testing.expect(small.width < normal.width);
    try std.testing.expect(explicit.height > normal.height);
}

test "fast renderer positions form legends outside normal flow" {
    defer file_io.deleteFileAbsolute(variant_path) catch {};
    const html = try variantDocument(
        ".box {position:relative;width:240pt;border:1pt solid black;padding:8pt;margin-top:12pt;} " ++
            ".box h2 {position:absolute;top:-8pt;left:8pt;font-size:9pt;margin:0;padding:0 3pt;background:white;}",
        "<div class=\"box\"><div><h2>Legend</h2></div><div>Content</div></div><div>Following</div>",
    );
    defer std.testing.allocator.free(html);
    const bbox = try renderVariant(html, null);
    defer std.testing.allocator.free(bbox);
    const legend = try pdfWord(bbox, "Legend");
    const content = try pdfWord(bbox, "Content");
    const following = try pdfWord(bbox, "Following");
    try std.testing.expectApproxEqAbs(content.x + 3, legend.x, 0.1);
    try std.testing.expectApproxEqAbs(16, content.y - legend.y, 0.1);
    try std.testing.expect(following.y - content.y < 24);
    try expectPdfColor(variant_path, legend.x - 2, 30, .{ 255, 255, 255 });
    try expectPdfColor(variant_path, 200, 30, .{ 0, 0, 0 });
}

test "fast renderer keeps padded checkbox labels inline and paints data backgrounds" {
    defer file_io.deleteFileAbsolute(variant_path) catch {};
    const html = try variantDocument(
        ".choice {display:inline-block;margin:3pt 1pt 7pt;padding:2pt 5pt 2pt 14pt;border:1pt solid black;" ++
            "background:url('data:image/svg+xml,%3Csvg xmlns=\"http://www.w3.org/2000/svg\" width=\"8\" height=\"8\"%3E%3Crect width=\"8\" height=\"8\" fill=\"%23ff0000\"/%3E%3C/svg%3E') 3pt center no-repeat;}",
        "<div>Before <span class=\"choice\"><div style=\"width:60pt\">First</div></span> <span class=\"choice\">Second</span> After</div>",
    );
    defer std.testing.allocator.free(html);
    const bbox = try renderVariant(html, null);
    defer std.testing.allocator.free(bbox);
    const before = try pdfWord(bbox, "Before");
    const first = try pdfWord(bbox, "First");
    const second = try pdfWord(bbox, "Second");
    const after = try pdfWord(bbox, "After");
    try std.testing.expectApproxEqAbs(before.y, first.y, 0.1);
    try std.testing.expectApproxEqAbs(first.y, second.y, 0.1);
    try std.testing.expectApproxEqAbs(second.y, after.y, 0.1);
    try std.testing.expect(before.x < first.x and first.x < second.x and second.x < after.x);
    try std.testing.expect(second.x - first.x > 80);
    try expectPdfColor(variant_path, first.x - 8, first.y + first.height / 2, .{ 255, 0, 0 });
    try expectPdfColor(variant_path, second.x - 8, second.y + second.height / 2, .{ 255, 0, 0 });
}

fn claimFormHtml() ![]u8 {
    const logo = try dataImage("image/png", @embedFile("fixtures/document-logo.png"));
    defer std.testing.allocator.free(logo);
    const unchecked = try dataImage("image/svg+xml", "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"12\" height=\"12\"><rect x=\"1\" y=\"1\" width=\"10\" height=\"10\" rx=\"1\" fill=\"white\" stroke=\"black\"/></svg>");
    defer std.testing.allocator.free(unchecked);
    const checked = try dataImage("image/svg+xml", "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"12\" height=\"12\"><rect x=\"1\" y=\"1\" width=\"10\" height=\"10\" rx=\"1\" fill=\"white\" stroke=\"black\"/><path d=\"M3 6L5 9L9 3\" fill=\"none\" stroke=\"black\"/></svg>");
    defer std.testing.allocator.free(checked);
    const with_logo = try std.mem.replaceOwned(u8, std.testing.allocator, @embedFile("fixtures/claim-form.html"), "{{LOGO}}", logo);
    defer std.testing.allocator.free(with_logo);
    const with_unchecked = try std.mem.replaceOwned(u8, std.testing.allocator, with_logo, "{{UNCHECKED}}", unchecked);
    defer std.testing.allocator.free(with_unchecked);
    return std.mem.replaceOwned(u8, std.testing.allocator, with_unchecked, "{{CHECKED}}", checked);
}

test "fast renderer renders claim form legends checkbox labels and signature" {
    const html = try claimFormHtml();
    defer std.testing.allocator.free(html);
    var policy = worker_policy;
    policy.strict_css = 1;
    policy.max_pages = 1;
    const result = try supervised(html, policy);
    defer api.zhtml2pdf_result_free(result);
    if (result.status != .ok) std.log.warn("claim form: {s}", .{result.message});
    try std.testing.expectEqual(api.RenderStatus.ok, result.status);
    try writePdfPreview(result.pdf, "preview-claim-form.pdf", .native);
    const bbox = try pdfBbox(native_preview_root ++ "preview-claim-form.pdf");
    defer std.testing.allocator.free(bbox);
    try std.testing.expectEqual(@as(usize, 1), std.mem.count(u8, bbox, "<page "));
    try expectWordsWithinPages(bbox);
    try std.testing.expect(std.mem.indexOf(u8, bbox, "nbsp") == null);
    const yes = try pdfWord(bbox, "Yes");
    const no = try pdfWord(bbox, "No");
    const client = try pdfWord(bbox, "Client");
    const workshop = try pdfWord(bbox, "Workshop");
    try std.testing.expectApproxEqAbs(yes.y, no.y, 0.1);
    try std.testing.expectApproxEqAbs(client.y, workshop.y, 0.1);
    try std.testing.expect((try pdfWord(bbox, "(EXAMPLE)")).height < workshop.height);
    try std.testing.expect((try pdfWord(bbox, "Customer")).y < (try pdfWord(bbox, "Payer")).y);
    const fonts = try runTool(.{ .argv = &.{ "pdffonts", native_preview_root ++ "preview-claim-form.pdf" } });
    defer std.testing.allocator.free(fonts.stdout);
    defer std.testing.allocator.free(fonts.stderr);
    try std.testing.expect(fonts.term.success());
    try std.testing.expect(std.mem.indexOf(u8, fonts.stdout, "NimbusSans") != null);
}

test "fast renderer matches wkhtmltopdf claim form print geometry" {
    const source = try claimFormHtml();
    defer std.testing.allocator.free(source);
    const html = try std.mem.replaceOwned(u8, std.testing.allocator, source, "@page {", "@page { -loom-print-profile:wkhtmltopdf;");
    defer std.testing.allocator.free(html);
    var policy = worker_policy;
    policy.strict_css = 1;
    policy.strict_fonts = 1;
    policy.max_pages = 1;
    const result = try supervised(html, policy);
    defer api.zhtml2pdf_result_free(result);
    if (result.status != .ok) std.log.warn("Qt claim form: {s}", .{result.message});
    try std.testing.expectEqual(api.RenderStatus.ok, result.status);
    try writePdfPreview(result.pdf, "preview-claim-form-qt.pdf", .native);
    const bbox = try pdfBbox(native_preview_root ++ "preview-claim-form-qt.pdf");
    defer std.testing.allocator.free(bbox);
    try std.testing.expectEqual(@as(usize, 1), std.mem.count(u8, bbox, "<page "));
    try expectWordsWithinPages(bbox);
    const anchors = [_]struct { word: []const u8, x: f64, y: f64, x_tolerance: f64 = 0.01 }{
        .{ .word = "Customer", .x = 42.776549, .y = 132.910945 },
        .{ .word = "Payer", .x = 41.586836, .y = 145.210787 },
        .{ .word = "Phone", .x = 339.609794, .y = 145.210787 },
        .{ .word = "Merchandise", .x = 42.776549, .y = 196.560559 },
        .{ .word = "Personally", .x = 190.895743, .y = 285.032927, .x_tolerance = 0.65 },
        .{ .word = "New", .x = 370.542316, .y = 296.930051, .x_tolerance = 0.65 },
        .{ .word = "Item", .x = 370.542316, .y = 305.258038, .x_tolerance = 0.65 },
        .{ .word = "Client", .x = 145.686672, .y = 355.225959 },
        .{ .word = "Workshop", .x = 189.706031, .y = 355.225959 },
        .{ .word = "(EXAMPLE)", .x = 229.561396, .y = 355.076055 },
        .{ .word = "Vehicle", .x = 42.776549, .y = 382.750550 },
        .{ .word = "Model:", .x = 168.291208, .y = 395.050392 },
        .{ .word = "Type:", .x = 300.349284, .y = 395.050392 },
        .{ .word = "Production", .x = 422.889662, .y = 395.050392 },
        .{ .word = "Incomplete", .x = 41.586836, .y = 445.018313 },
        .{ .word = "1.", .x = 33.258850, .y = 471.817774 },
        .{ .word = "3.", .x = 33.258850, .y = 502.750297 },
        .{ .word = "submitting", .x = 492.933980, .y = 551.800950 },
    };
    for (anchors) |anchor| {
        const word = try pdfWord(bbox, anchor.word);
        try std.testing.expectApproxEqAbs(anchor.x, word.x, anchor.x_tolerance);
        try std.testing.expectApproxEqAbs(anchor.y, word.y, 0.01);
    }
    try std.testing.expectApproxEqAbs((try pdfWord(bbox, "Customer")).y, (try pdfWord(bbox, "data")).y, 0.01);
    try std.testing.expectApproxEqAbs(6.840846, (try pdfWord(bbox, "(EXAMPLE)")).height, 0.01);
}

test "fast renderer reproduces wkhtmltopdf shrinking with and without image overflow" {
    defer file_io.deleteFileAbsolute(variant_path) catch {};
    const image = try dataImage("image/svg+xml", "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"200\" height=\"60\"><rect width=\"200\" height=\"60\" fill=\"red\"/></svg>");
    defer std.testing.allocator.free(image);
    for ([_]bool{ false, true }) |overflow| {
        const body = try std.fmt.allocPrint(std.testing.allocator,
            \\<div style="text-align:right"><img src="{s}" style="width:200px;height:60px;margin-right:{s}px"></div><div style="margin-left:100px">Anchor</div>
        , .{ image, if (overflow) "-8" else "0" });
        defer std.testing.allocator.free(body);
        const html = try variantDocument("@page {size:A4;margin:10mm;-loom-print-profile:wkhtmltopdf;} body {font:12px Arial;}", body);
        defer std.testing.allocator.free(html);
        const bbox = try renderVariant(html, null);
        defer std.testing.allocator.free(bbox);
        const scale: f64 = 717.0 / (if (overflow) @as(f64, 904) else 896);
        try std.testing.expectApproxEqAbs(28.5 + 75 * scale, (try pdfWord(bbox, "Anchor")).x, 0.01);
        try std.testing.expectApproxEqAbs(595, try bboxAttribute(bbox, "width"), 0.001);
        try std.testing.expectApproxEqAbs(842, try bboxAttribute(bbox, "height"), 0.001);
        try expectWordsWithinPages(bbox);
    }
}

test "fast renderer paginates wkhtmltopdf profile with page counters and rejects rounded tiny pages" {
    defer file_io.deleteFileAbsolute(variant_path) catch {};
    var body: std.ArrayList(u8) = .empty;
    defer body.deinit(std.testing.allocator);
    try body.appendSlice(std.testing.allocator, "<footer style=\"position:fixed;bottom:-16pt\">Page <span class=\"page-number\"></span> of <span class=\"page-count\"></span></footer><p>");
    for (0..18) |index| {
        const line = try std.fmt.allocPrint(std.testing.allocator, "Line{d:0>2}<br>", .{index});
        defer std.testing.allocator.free(line);
        try body.appendSlice(std.testing.allocator, line);
    }
    try body.appendSlice(std.testing.allocator, "</p>");
    const html = try variantDocument("@page {size:240pt 200pt;margin:18pt;-loom-print-profile:wkhtmltopdf;} body {font:12px Arial;} p {line-height:18px;margin:0;}", body.items);
    defer std.testing.allocator.free(html);
    const bbox = try renderVariant(html, null);
    defer std.testing.allocator.free(bbox);
    try std.testing.expectEqual(@as(usize, 2), std.mem.count(u8, bbox, "<page "));
    try std.testing.expectEqual(@as(usize, 2), std.mem.count(u8, bbox, ">Page</word>"));
    var pages = std.mem.splitSequence(u8, bbox, "<page ");
    _ = pages.next();
    var number: usize = 1;
    while (pages.next()) |page| : (number += 1) {
        const label = try std.fmt.allocPrint(std.testing.allocator, "{d}", .{number});
        defer std.testing.allocator.free(label);
        _ = try pdfWord(page, label);
        _ = try pdfWord(page, "2");
    }
    _ = try pdfWord(bbox, "Line00");
    _ = try pdfWord(bbox, "Line17");
    try expectWordsWithinPages(bbox);

    const rejected = try supervised("<style>@page {size:1.4pt 1.4pt;margin:0;-loom-print-profile:wkhtmltopdf;}</style><p>Tiny</p>", worker_policy);
    defer api.zhtml2pdf_result_free(rejected);
    try std.testing.expect(rejected.status != .ok);
    try std.testing.expectEqual(@as(usize, 0), rejected.pdf.len);
    try std.testing.expect(std.mem.indexOf(u8, rejected.message, "InvalidPageGeometry") != null);
}

test "compares claim form legends and inline label geometry with WebKit" {
    api.init_zhtml2pdf();
    defer api.deinit_zhtml2pdf();
    const html = try claimFormHtml();
    defer std.testing.allocator.free(html);
    try renderFastPreview(html, "preview-claim-form.pdf");
    try renderWebkitDocument(html, .{ .slug = "claim-form", .html = html, .pages = 1, .margin_mm = 10, .anchors = &.{} }, "preview-claim-form.pdf");
    const native = try pdfBbox(native_preview_root ++ "preview-claim-form.pdf");
    defer std.testing.allocator.free(native);
    const webkit = try pdfBbox(webkit_preview_root ++ "preview-claim-form.pdf");
    defer std.testing.allocator.free(webkit);
    try std.testing.expectEqual(@as(usize, 1), std.mem.count(u8, native, "<page "));
    try std.testing.expectEqual(@as(usize, 1), std.mem.count(u8, webkit, "<page "));
    for ([_][]const u8{ "Customer", "Merchandise", "Vehicle" }) |label| {
        const actual = try pdfWord(native, label);
        const expected = try pdfWord(webkit, label);
        try std.testing.expectApproxEqAbs(expected.x, actual.x, 1);
    }
    for ([_][]const u8{ native, webkit }) |bbox| {
        const client = try pdfWord(bbox, "Client");
        const workshop = try pdfWord(bbox, "Workshop");
        try std.testing.expectApproxEqAbs(client.y, workshop.y, 0.1);
        try std.testing.expect(client.x < workshop.x);
        try std.testing.expect((try pdfWord(bbox, "(EXAMPLE)")).height < workshop.height);
    }
}

test "fast renderer uses font family fallback lists and inside list markers" {
    defer file_io.deleteFileAbsolute(variant_path) catch {};
    var reference: ?PdfWord = null;
    for ([_][]const u8{ "\"DejaVu Sans\"", "\"Missing Claim Font\", \"DejaVu Sans\", serif" }) |family| {
        const css = try std.fmt.allocPrint(std.testing.allocator, "body {{font-family:{s};}} ol {{margin:0;padding:0;list-style-position:inside;}} li {{margin:0;}}", .{family});
        defer std.testing.allocator.free(css);
        const html = try variantDocument(css, "<ol><li>Marker</li></ol>");
        defer std.testing.allocator.free(html);
        const bbox = try renderVariant(html, null);
        defer std.testing.allocator.free(bbox);
        const marker = try pdfWord(bbox, "Marker");
        try std.testing.expectApproxEqAbs(18, (try pdfWord(bbox, "1.")).x, 0.1);
        if (reference) |expected| {
            try std.testing.expectApproxEqAbs(expected.width, marker.width, 0.01);
            try std.testing.expectApproxEqAbs(expected.height, marker.height, 0.01);
        } else reference = marker;
    }
}

test "fast renderer lays out grids flex and auto margins" {
    defer file_io.deleteFileAbsolute(variant_path) catch {};
    const cases = [_]struct { name: []const u8, css: []const u8, body: []const u8, gap: f64 }{
        .{ .name = "two-column grid", .css = ".columns {display:grid;grid-template-columns:1fr 1fr;gap:12pt;}", .body = "<div class=\"columns\"><div>Left</div><div>Right</div></div>", .gap = (559.28 + 12) / 2.0 },
        .{ .name = "three-column grid", .css = ".columns {display:grid;grid-template-columns:1fr 1fr 1fr;gap:12pt;}", .body = "<div class=\"columns\"><div>Left</div><div>Middle</div><div>Right</div><div>Nextrow</div></div>", .gap = (559.28 + 12) * 2 / 3.0 },
        .{ .name = "flex gap", .css = ".columns {display:flex;gap:12pt;} .columns>div {flex:1;min-width:0;}", .body = "<div class=\"columns\"><div>Left</div><div>Right</div></div>", .gap = (559.28 + 12) / 2.0 },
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

test "layout compatibility compares wrapped flex and fractional grid with WebKit" {
    const html =
        \\<!doctype html><html><head><style>@page{size:A4;margin:0}body{margin:0;font:10pt/12pt "DejaVu Sans"}
        \\.flex{display:flex;flex-wrap:wrap;width:160pt;gap:10pt}.flex>div{flex:none;width:70pt;height:20pt}
        \\.grid{display:grid;width:200pt;grid-template-columns:40pt 2fr 1fr;grid-template-rows:20pt 20pt;gap:5pt 10pt}
        \\</style></head><body><div class="flex"><div>Flexalpha</div><div>Flexsecond</div><div>Flexthird</div></div>
        \\<div class="grid"><div style="grid-column:2 / span 2;grid-row:1">Gridspan</div><div style="grid-column:1;grid-row:2">Gridnext</div><div style="grid-column:3;grid-row:2">Gridlast</div></div></body></html>
    ;
    const name = "preview-extended-layout.pdf";
    try renderFastPreview(html, name);
    const native = try pdfBbox(native_preview_root ++ name);
    defer std.testing.allocator.free(native);
    api.init_zhtml2pdf();
    defer api.deinit_zhtml2pdf();
    try renderWebkitDocument(html, .{ .slug = "layout-compatibility", .html = html, .pages = 1, .margin_mm = 0, .anchors = &.{} }, name);
    const reference = try pdfBbox(webkit_preview_root ++ name);
    defer std.testing.allocator.free(reference);
    for ([_][]const u8{ "Flexalpha", "Flexsecond", "Flexthird", "Gridspan", "Gridnext", "Gridlast" }) |word| {
        const actual = try pdfWord(native, word);
        const expected = try pdfWord(reference, word);
        // The legacy adapter forces 320 dpi over the fixture's 300 dpi settings.
        try std.testing.expectApproxEqAbs(expected.x * 300 / 320, actual.x, 0.1);
        try std.testing.expectApproxEqAbs(expected.y * 300 / 320, actual.y, 0.7);
    }
}

test "layout compatibility compares bounded grid tracks with WebKit" {
    const html =
        \\<!doctype html><html><head><style>@page{size:A4;margin:0}body{margin:0;font:10pt/12pt "DejaVu Sans"}
        \\</style></head><body>
        \\<div style="display:grid;width:80pt;grid-template-columns:minmax(40pt,100pt) minmax(0,1fr)"><div>A</div><div>TightNext</div></div>
        \\<div style="display:grid;width:150pt;grid-template-columns:minmax(40pt,100pt) minmax(80pt,100pt)"><div>B</div><div>SharedNext</div></div>
        \\<div style="display:grid;width:200pt;grid-template-columns:minmax(40pt,100pt) minmax(0,1fr)"><div>C</div><div>CappedNext</div></div>
        \\<div style="display:grid;width:100pt;height:80pt;grid-template-rows:minmax(30pt,100pt) 1fr"><div>TopRow</div><div>NextRow</div></div>
        \\<div style="display:grid;width:100pt;grid-template-rows:20pt 20pt"><div style="height:50pt">TallFirst</div><div>FixedSecond</div></div>
        \\<div style="display:grid;width:200pt;grid-template-columns:minmax(75%,1fr) 1fr"><div>PercentFirst</div><div>PercentNext</div></div>
        \\<div style="display:grid;width:100pt;height:120pt;grid-template-rows:minmax(75%,1fr) 1fr"><div>PercentRow</div><div>PercentNextRow</div></div>
        \\<div style="display:grid;width:200pt;grid-template-columns:0fr 1fr;gap:3pt"><div style="width:40pt">Zero</div><div>ZeroMinimumNext</div></div>
        \\<div style="display:grid;width:200pt;grid-template-columns:0fr 1fr;gap:3pt"><div style="width:40pt;min-width:0"></div><div>ZeroOverrideNext</div></div>
        \\<div style="display:grid;width:200pt;grid-template-columns:minmax(0,0fr) 1fr"><div></div><div>ZeroEmptyNext</div></div>
        \\<div style="display:grid;width:200pt;grid-template-columns:.25fr auto;gap:3pt"><div style="width:80pt"></div><div style="width:80pt">AutoFraction</div></div>
        \\<div style="display:grid;width:200pt;grid-template-columns:.25fr auto;gap:3pt"><div style="min-width:0">VeryLongUnbreakableText</div><div style="width:80pt">MinOverride</div></div>
        \\<div style="display:grid;width:200pt;grid-template-columns:minmax(auto,1fr) 1fr"><div style="width:140pt"></div><div>AutoMinNext</div></div>
        \\<div style="display:grid;width:200pt;grid-template-columns:minmax(auto,1fr) 1fr"><div style="min-width:0">VeryLongUnbreakableText</div><div>AutoMinZero</div></div>
        \\</body></html>
    ;
    const name = "preview-bounded-grid.pdf";
    defer std.Io.Dir.cwd().deleteFile(std.testing.io, native_preview_root ++ name) catch {};
    defer std.Io.Dir.cwd().deleteFile(std.testing.io, webkit_preview_root ++ name) catch {};
    try renderFastPreview(html, name);
    const native = try pdfBbox(native_preview_root ++ name);
    defer std.testing.allocator.free(native);
    api.init_zhtml2pdf();
    defer api.deinit_zhtml2pdf();
    try renderWebkitDocument(html, .{ .slug = "bounded-grid", .html = html, .pages = 1, .margin_mm = 0, .anchors = &.{} }, name);
    const reference = try pdfBbox(webkit_preview_root ++ name);
    defer std.testing.allocator.free(reference);
    for ([_][]const u8{ "TightNext", "SharedNext", "CappedNext", "TopRow", "NextRow", "TallFirst", "FixedSecond", "PercentNext", "PercentRow", "PercentNextRow", "ZeroMinimumNext", "ZeroOverrideNext", "ZeroEmptyNext", "AutoFraction", "MinOverride", "AutoMinNext", "AutoMinZero" }) |word| {
        const actual = try pdfWord(native, word);
        const expected = try pdfWord(reference, word);
        try std.testing.expectApproxEqAbs(expected.x * 300 / 320, actual.x, 0.3);
        try std.testing.expectApproxEqAbs(expected.y * 300 / 320, actual.y, 0.8);
    }
}

test "grid auto placement reserves definite cells before automatic items" {
    const html =
        \\<!doctype html><html><head><style>@page{size:A4;margin:0}body{margin:0;font:10pt/12pt "DejaVu Sans"}
        \\.grid{display:grid;width:100pt;grid-template-columns:50pt 50pt;grid-auto-rows:20pt}
        \\.column{grid-auto-flow:column;grid-template-rows:20pt 20pt}
        \\.dense{grid-auto-flow:row dense;grid-template-columns:30pt 30pt 30pt}
        \\</style></head><body>
        \\<div class="grid"><div>A</div><div style="grid-column:1;grid-row:1">B</div><div>C</div></div>
        \\<div class="grid"><div>D</div><div style="grid-row:1">E</div><div>F</div></div>
        \\<div class="grid column"><div>G</div><div style="grid-column:1;grid-row:1">H</div><div>I</div></div>
        \\<div class="grid dense"><div style="grid-column:span 2">J</div><div style="grid-column:span 2">K</div><div>L</div></div>
        \\</body></html>
    ;
    const name = "preview-grid-auto-placement.pdf";
    defer std.Io.Dir.cwd().deleteFile(std.testing.io, native_preview_root ++ name) catch {};
    defer std.Io.Dir.cwd().deleteFile(std.testing.io, webkit_preview_root ++ name) catch {};
    try renderFastPreview(html, name);
    const native = try pdfBbox(native_preview_root ++ name);
    defer std.testing.allocator.free(native);
    api.init_zhtml2pdf();
    defer api.deinit_zhtml2pdf();
    try renderWebkitDocument(html, .{ .slug = "grid-auto-placement", .html = html, .pages = 1, .margin_mm = 0, .anchors = &.{} }, name);
    const reference = try pdfBbox(webkit_preview_root ++ name);
    defer std.testing.allocator.free(reference);
    for ([_][]const u8{ "A", "B", "C", "D", "E", "F", "G", "H", "I", "J", "K", "L" }) |word| {
        const actual = try pdfWord(native, word);
        const expected = try pdfWord(reference, word);
        try std.testing.expectApproxEqAbs(expected.x * 300 / 320, actual.x, 0.4);
        try std.testing.expectApproxEqAbs(expected.y * 300 / 320, actual.y, 0.8);
    }
}

test "grid implicit columns match WebKit" {
    const html =
        \\<!doctype html><html><head><style>@page{size:A4;margin:0}body{margin:0;font:10pt/12pt "DejaVu Sans"}
        \\.grid{display:grid;width:200pt;grid-template-columns:40pt;grid-auto-columns:30pt}
        \\.column{grid-auto-flow:column;grid-template-rows:20pt 20pt}
        \\</style></head><body>
        \\<div class="grid"><div style="grid-column:4">Far</div><div>First</div><div>Second</div></div>
        \\<div class="grid column"><div>A</div><div>B</div><div>C</div><div>D</div><div>E</div></div>
        \\<div style="display:grid;width:200pt;grid-template-columns:40pt;grid-auto-columns:minmax(0,.25fr)"><div style="grid-column:2">FractionA</div><div style="grid-column:3">FractionB</div></div>
        \\<div style="display:grid;width:200pt;grid-template-columns:40pt;grid-auto-columns:minmax(0,.25fr) 30pt"><div style="grid-column:2">X1</div><div style="grid-column:3">X2</div><div style="grid-column:4">X3</div></div>
        \\</body></html>
    ;
    const name = "preview-grid-implicit-columns.pdf";
    defer std.Io.Dir.cwd().deleteFile(std.testing.io, native_preview_root ++ name) catch {};
    defer std.Io.Dir.cwd().deleteFile(std.testing.io, webkit_preview_root ++ name) catch {};
    try renderFastPreview(html, name);
    const native = try pdfBbox(native_preview_root ++ name);
    defer std.testing.allocator.free(native);
    api.init_zhtml2pdf();
    defer api.deinit_zhtml2pdf();
    try renderWebkitDocument(html, .{ .slug = "grid-implicit-columns", .html = html, .pages = 1, .margin_mm = 0, .anchors = &.{} }, name);
    const reference = try pdfBbox(webkit_preview_root ++ name);
    defer std.testing.allocator.free(reference);
    for ([_][]const u8{ "Far", "First", "Second", "A", "B", "C", "D", "E", "FractionA", "FractionB", "X1", "X2", "X3" }) |word| {
        const actual = try pdfWord(native, word);
        const expected = try pdfWord(reference, word);
        try std.testing.expectApproxEqAbs(expected.x * 300 / 320, actual.x, 0.4);
        try std.testing.expectApproxEqAbs(expected.y * 300 / 320, actual.y, 0.8);
    }
}

test "grid negative line placement matches WebKit" {
    const html =
        \\<!doctype html><html><head><style>@page{size:A4;margin:0}body{margin:0;font:10pt/12pt "DejaVu Sans"}
        \\.grid{display:grid;width:160pt;grid-template-columns:40pt 50pt 60pt;grid-template-rows:20pt 30pt 40pt}
        \\</style></head><body><div class="grid">
        \\<div style="grid-column:-2 / -1;grid-row:-2 / -1">Last</div>
        \\<div style="grid-column:span 2 / -2;grid-row:1">Span</div>
        \\<div style="grid-column:auto / -1;grid-row:2">End</div>
        \\</div><div class="grid">
        \\<div style="grid-column:-1 / -2;grid-row:1">Reversed</div>
        \\<div style="grid-column:2 / 2;grid-row:2">SameLine</div>
        \\</div></body></html>
    ;
    const name = "preview-grid-negative-lines.pdf";
    defer std.Io.Dir.cwd().deleteFile(std.testing.io, native_preview_root ++ name) catch {};
    defer std.Io.Dir.cwd().deleteFile(std.testing.io, webkit_preview_root ++ name) catch {};
    try renderFastPreview(html, name);
    const native = try pdfBbox(native_preview_root ++ name);
    defer std.testing.allocator.free(native);
    api.init_zhtml2pdf();
    defer api.deinit_zhtml2pdf();
    try renderWebkitDocument(html, .{ .slug = "grid-negative-lines", .html = html, .pages = 1, .margin_mm = 0, .anchors = &.{} }, name);
    const reference = try pdfBbox(webkit_preview_root ++ name);
    defer std.testing.allocator.free(reference);
    for ([_][]const u8{ "Last", "Span", "End", "Reversed", "SameLine" }) |word| {
        const actual = try pdfWord(native, word);
        const expected = try pdfWord(reference, word);
        try std.testing.expectApproxEqAbs(expected.x * 300 / 320, actual.x, 0.4);
        try std.testing.expectApproxEqAbs(expected.y * 300 / 320, actual.y, 0.8);
    }
}

test "grid column distribution matches WebKit" {
    const html =
        \\<!doctype html><html><head><style>@page{size:A4;margin:0}body{margin:0;font:10pt/12pt "DejaVu Sans"}
        \\.grid{display:grid;width:200pt;grid-template-columns:40pt 40pt}
        \\.center{justify-content:center}
        \\.between{justify-content:space-between;column-gap:10pt}
        \\.auto{grid-template-columns:auto auto;justify-content:start}
        \\.normal{grid-template-columns:auto auto}
        \\.stretch{grid-template-columns:auto auto;justify-content:stretch}
        \\.around{justify-content:space-around}
        \\.even{justify-content:space-evenly}
        \\.overflow{width:60pt;margin-left:30pt;justify-content:center}
        \\.rtl{direction:rtl;justify-content:end}
        \\</style></head><body>
        \\<div class="grid center"><div>CA</div><div>CB</div></div>
        \\<div class="grid between"><div>BA</div><div>BB</div></div>
        \\<div class="grid auto"><div style="width:30pt">AA</div><div style="width:30pt">AB</div></div>
        \\<div class="grid normal"><div style="width:30pt">NA</div><div style="width:30pt">NB</div></div>
        \\<div class="grid stretch"><div style="width:30pt">SA</div><div style="width:30pt">SB</div></div>
        \\<div class="grid around"><div>PA</div><div>PB</div></div>
        \\<div class="grid even"><div>EA</div><div>EB</div></div>
        \\<div class="grid overflow"><div>TA</div><div>TB</div></div>
        \\<div class="grid rtl"><div>RA</div><div>RB</div></div>
        \\</body></html>
    ;
    const name = "preview-grid-column-distribution.pdf";
    defer std.Io.Dir.cwd().deleteFile(std.testing.io, native_preview_root ++ name) catch {};
    defer std.Io.Dir.cwd().deleteFile(std.testing.io, webkit_preview_root ++ name) catch {};
    try renderFastPreview(html, name);
    const native = try pdfBbox(native_preview_root ++ name);
    defer std.testing.allocator.free(native);
    api.init_zhtml2pdf();
    defer api.deinit_zhtml2pdf();
    try renderWebkitDocument(html, .{ .slug = "grid-column-distribution", .html = html, .pages = 1, .margin_mm = 0, .anchors = &.{} }, name);
    const reference = try pdfBbox(webkit_preview_root ++ name);
    defer std.testing.allocator.free(reference);
    for ([_][]const u8{ "CA", "CB", "BA", "BB", "AA", "AB", "NA", "NB", "SA", "SB", "PA", "PB", "EA", "EB", "TA", "TB", "RA", "RB" }) |word| {
        const actual = try pdfWord(native, word);
        const expected = try pdfWord(reference, word);
        try std.testing.expectApproxEqAbs(expected.x * 300 / 320, actual.x, 0.4);
    }
}

test "grid row distribution matches WebKit" {
    const html =
        \\<!doctype html><html><head><style>@page{size:A4;margin:0}body{margin:0;font:10pt/12pt serif}
        \\.grid{display:grid;width:160pt;height:120pt;grid-template-columns:1fr}
        \\.auto{grid-template-rows:auto auto}
        \\.center{grid-template-rows:20pt 20pt;align-content:center}
        \\.between{grid-template-rows:20pt 20pt;align-content:space-between}
        \\.implicit{grid-template-rows:20pt}
        \\.around{height:60pt;grid-template-rows:10pt 10pt;align-content:space-around;row-gap:5pt}
        \\.even{height:60pt;grid-template-rows:10pt 10pt;align-content:space-evenly}
        \\.overflow{height:40pt;grid-template-rows:30pt 30pt;align-content:center}
        \\</style></head><body>
        \\<div class="grid auto"><div>AutoFirst</div><div>AutoSecond</div></div>
        \\<div class="grid center"><div>CenterFirst</div><div>CenterSecond</div></div>
        \\<div class="grid between"><div>BetweenFirst</div><div>BetweenSecond</div></div>
        \\<div class="grid implicit"><div>ImplicitFirst</div><div>ImplicitSecond</div></div>
        \\<div class="grid around"><div>AroundFirst</div><div>AroundSecond</div></div>
        \\<div class="grid even"><div>EvenFirst</div><div>EvenSecond</div></div>
        \\<div class="grid overflow"><div>TallAlpha</div><div>TallBeta</div></div>
        \\</body></html>
    ;
    const name = "preview-grid-row-distribution.pdf";
    defer std.Io.Dir.cwd().deleteFile(std.testing.io, native_preview_root ++ name) catch {};
    defer std.Io.Dir.cwd().deleteFile(std.testing.io, webkit_preview_root ++ name) catch {};
    try renderFastPreview(html, name);
    const native = try pdfBbox(native_preview_root ++ name);
    defer std.testing.allocator.free(native);
    api.init_zhtml2pdf();
    defer api.deinit_zhtml2pdf();
    try renderWebkitDocument(html, .{ .slug = "grid-row-distribution", .html = html, .pages = 1, .margin_mm = 0, .anchors = &.{} }, name);
    const reference = try pdfBbox(webkit_preview_root ++ name);
    defer std.testing.allocator.free(reference);
    for ([_][]const u8{ "AutoFirst", "AutoSecond", "CenterFirst", "CenterSecond", "BetweenFirst", "BetweenSecond", "ImplicitFirst", "ImplicitSecond", "AroundFirst", "AroundSecond", "EvenFirst", "EvenSecond", "TallAlpha", "TallBeta" }) |word| {
        const actual = try pdfWord(native, word);
        const expected = try pdfWord(reference, word);
        try std.testing.expectApproxEqAbs(expected.y * 300 / 320, actual.y, 0.8);
    }
}

test "grid implicit row sizing matches WebKit" {
    const html =
        \\<!doctype html><html><head><style>@page{size:A4;margin:0}body{margin:0;font:10pt/12pt serif}</style></head><body>
        \\<div style="display:grid;width:160pt;height:200pt;grid-template-rows:40pt;grid-auto-rows:minmax(0,.25fr) 30pt"><div>RowA</div><div>RowB</div><div>RowC</div><div>RowD</div></div>
        \\<div style="display:grid;width:160pt;height:80pt;grid-auto-rows:minmax(0,1fr)"><div style="height:100pt">TallItem</div><div>FollowingRow</div></div>
        \\<div style="display:grid;width:160pt;height:80pt;grid-auto-rows:minmax(1pt,2pt)"><div style="grid-row:1">Near</div><div style="grid-row:40">Far</div></div>
        \\</body></html>
    ;
    const name = "preview-grid-implicit-rows.pdf";
    defer std.Io.Dir.cwd().deleteFile(std.testing.io, native_preview_root ++ name) catch {};
    defer std.Io.Dir.cwd().deleteFile(std.testing.io, webkit_preview_root ++ name) catch {};
    try renderFastPreview(html, name);
    const native = try pdfBbox(native_preview_root ++ name);
    defer std.testing.allocator.free(native);
    api.init_zhtml2pdf();
    defer api.deinit_zhtml2pdf();
    try renderWebkitDocument(html, .{ .slug = "grid-implicit-rows", .html = html, .pages = 1, .margin_mm = 0, .anchors = &.{} }, name);
    const reference = try pdfBbox(webkit_preview_root ++ name);
    defer std.testing.allocator.free(reference);
    for ([_][]const u8{ "RowA", "RowB", "RowC", "RowD", "TallItem", "FollowingRow", "Near", "Far" }) |word| {
        const actual = try pdfWord(native, word);
        const expected = try pdfWord(reference, word);
        try std.testing.expectApproxEqAbs(expected.y * 300 / 320, actual.y, 0.8);
    }
}

test "grid line longhands match WebKit" {
    const html =
        \\<!doctype html><html><head><style>@page{size:A4;margin:0}body{margin:0;font:10pt/12pt serif}</style></head><body>
        \\<div style="display:grid;width:200pt;grid-template-columns:40pt 50pt 60pt 30pt;grid-template-rows:20pt 30pt 40pt">
        \\<div style="grid-column:1 / span 2;grid-column-start:2;grid-column-end:4;grid-row-start:1">Alpha</div>
        \\<div style="grid-column-start:1;grid-row-start:span 2;grid-row-end:4">Beta</div>
        \\<div style="grid-column-start:span 2;grid-column-end:-1;grid-row-start:2">Gamma</div>
        \\</div></body></html>
    ;
    const name = "preview-grid-line-longhands.pdf";
    defer std.Io.Dir.cwd().deleteFile(std.testing.io, native_preview_root ++ name) catch {};
    defer std.Io.Dir.cwd().deleteFile(std.testing.io, webkit_preview_root ++ name) catch {};
    try renderFastPreview(html, name);
    const native = try pdfBbox(native_preview_root ++ name);
    defer std.testing.allocator.free(native);
    api.init_zhtml2pdf();
    defer api.deinit_zhtml2pdf();
    try renderWebkitDocument(html, .{ .slug = "grid-line-longhands", .html = html, .pages = 1, .margin_mm = 0, .anchors = &.{} }, name);
    const reference = try pdfBbox(webkit_preview_root ++ name);
    defer std.testing.allocator.free(reference);
    for ([_][]const u8{ "Alpha", "Beta", "Gamma" }) |word| {
        const actual = try pdfWord(native, word);
        const expected = try pdfWord(reference, word);
        try std.testing.expectApproxEqAbs(expected.x * 300 / 320, actual.x, 0.4);
        try std.testing.expectApproxEqAbs(expected.y * 300 / 320, actual.y, 0.8);
    }
}

test "grid area and none template match WebKit" {
    const html =
        \\<!doctype html><html><head><style>@page{size:A4;margin:0}body{margin:0;font:10pt/12pt serif}</style></head><body>
        \\<div style="display:grid;width:200pt;grid-template-columns:40pt 50pt 60pt;grid-template-rows:20pt 30pt 40pt">
        \\<div style="grid-area:2 / 2 / span 2 / span 2">Alpha</div>
        \\<div style="grid-area:3 / 1">Beta</div>
        \\<div style="grid-area:2 / 1 / 3 / 2;grid-area:1 / 3">Gamma</div>
        \\</div>
        \\<div style="display:grid;width:180pt;grid-template-columns:20pt 20pt;grid-template-columns:none;grid-auto-columns:30pt;grid-template-rows:40pt;grid-template-rows:none;grid-auto-rows:25pt">
        \\<div style="grid-area:1 / 2">Delta</div><div style="grid-area:2 / 1">Epsilon</div></div></body></html>
    ;
    const name = "preview-grid-area-none.pdf";
    defer std.Io.Dir.cwd().deleteFile(std.testing.io, native_preview_root ++ name) catch {};
    defer std.Io.Dir.cwd().deleteFile(std.testing.io, webkit_preview_root ++ name) catch {};
    try renderFastPreview(html, name);
    const native = try pdfBbox(native_preview_root ++ name);
    defer std.testing.allocator.free(native);
    api.init_zhtml2pdf();
    defer api.deinit_zhtml2pdf();
    try renderWebkitDocument(html, .{ .slug = "grid-area-none", .html = html, .pages = 1, .margin_mm = 0, .anchors = &.{} }, name);
    const reference = try pdfBbox(webkit_preview_root ++ name);
    defer std.testing.allocator.free(reference);
    for ([_][]const u8{ "Alpha", "Beta", "Gamma", "Delta", "Epsilon" }) |word| {
        const actual = try pdfWord(native, word);
        const expected = try pdfWord(reference, word);
        try std.testing.expectApproxEqAbs(expected.x * 300 / 320, actual.x, 0.4);
        try std.testing.expectApproxEqAbs(expected.y * 300 / 320, actual.y, 0.8);
    }
}

test "grid named areas match WebKit" {
    const html =
        \\<!doctype html><html><head><style>@page{size:A4;margin:0}body{margin:0;font:10pt/12pt serif}</style></head><body>
        \\<div style="display:grid;width:160pt;grid-template-columns:40pt 50pt 60pt;grid-template-rows:20pt 30pt 40pt;grid-template-areas:'head head head' 'side main main' 'side foot foot'">
        \\<div style="grid-area:head">Header</div><div style="grid-area:side">Sidebar</div><div style="grid-area:main">Main</div><div style="grid-column:foot-start / foot-end;grid-row:foot">Footer</div></div>
        \\<div style="display:grid;width:160pt;height:80pt;grid-template-areas:'one two' 'one two';grid-auto-columns:30pt;grid-auto-rows:20pt"><div style="grid-area:one">First</div><div style="grid-area:two">Second</div></div>
        \\<div style="display:grid;width:160pt;grid-template-columns:20pt;grid-template-areas:'a b';grid-auto-columns:30pt 60pt"><div style="grid-area:a">OneX</div><div style="grid-area:b">TwoX</div><div style="grid-area:1 / 3">ThreeX</div></div>
        \\</body></html>
    ;
    const name = "preview-grid-named-areas.pdf";
    defer std.Io.Dir.cwd().deleteFile(std.testing.io, native_preview_root ++ name) catch {};
    defer std.Io.Dir.cwd().deleteFile(std.testing.io, webkit_preview_root ++ name) catch {};
    try renderFastPreview(html, name);
    const native = try pdfBbox(native_preview_root ++ name);
    defer std.testing.allocator.free(native);
    api.init_zhtml2pdf();
    defer api.deinit_zhtml2pdf();
    try renderWebkitDocument(html, .{ .slug = "grid-named-areas", .html = html, .pages = 1, .margin_mm = 0, .anchors = &.{} }, name);
    const reference = try pdfBbox(webkit_preview_root ++ name);
    defer std.testing.allocator.free(reference);
    for ([_][]const u8{ "Header", "Sidebar", "Main", "Footer", "First", "Second", "OneX", "TwoX", "ThreeX" }) |word| {
        const actual = try pdfWord(native, word);
        const expected = try pdfWord(reference, word);
        try std.testing.expectApproxEqAbs(expected.x * 300 / 320, actual.x, 0.6);
        try std.testing.expectApproxEqAbs(expected.y * 300 / 320, actual.y, 0.8);
    }
}

test "grid named lines and repeat match WebKit" {
    const html =
        \\<!doctype html><html><head><style>@page{size:A4;margin:0}body{margin:0;font:10pt/12pt serif}</style></head><body>
        \\<div style="display:grid;width:160pt;grid-template-columns:[start left] 40pt repeat(2,[part] 50pt) [finish];grid-template-rows:[top] 20pt [middle] 30pt [bottom]">
        \\<div style="grid-column:part / finish;grid-row:top">Alpha</div>
        \\<div style="grid-column:start / part;grid-row:middle / bottom">Beta</div>
        \\<div style="grid-column:part 2 / finish;grid-row:middle">Gamma</div></div>
        \\<div style="display:grid;width:160pt;grid-template-columns:[start] 40pt repeat(2,[part] 50pt) [finish]"><div style="grid-column:part -1">Last</div></div>
        \\<div style="display:grid;width:160pt;grid-template-columns:30pt;grid-auto-columns:20pt;grid-auto-rows:20pt"><div style="grid-column:missing">Delta</div><div>Anchor</div></div>
        \\</body></html>
    ;
    const name = "preview-grid-named-lines.pdf";
    defer std.Io.Dir.cwd().deleteFile(std.testing.io, native_preview_root ++ name) catch {};
    defer std.Io.Dir.cwd().deleteFile(std.testing.io, webkit_preview_root ++ name) catch {};
    try renderFastPreview(html, name);
    const native = try pdfBbox(native_preview_root ++ name);
    defer std.testing.allocator.free(native);
    api.init_zhtml2pdf();
    defer api.deinit_zhtml2pdf();
    try renderWebkitDocument(html, .{ .slug = "grid-named-lines", .html = html, .pages = 1, .margin_mm = 0, .anchors = &.{} }, name);
    const reference = try pdfBbox(webkit_preview_root ++ name);
    defer std.testing.allocator.free(reference);
    for ([_][]const u8{ "Alpha", "Beta", "Gamma", "Last", "Delta", "Anchor" }) |word| {
        const actual = try pdfWord(native, word);
        const expected = try pdfWord(reference, word);
        try std.testing.expectApproxEqAbs(expected.x * 300 / 320, actual.x, 0.6);
        try std.testing.expectApproxEqAbs(expected.y * 300 / 320, actual.y, 0.8);
    }
}

test "grid named spans match WebKit" {
    const html =
        \\<!doctype html><html><head><style>@page{size:A4;margin:0}body{margin:0;font:10pt/12pt monospace}
        \\.grid{display:grid;width:250pt;grid-template-columns:repeat(4,[n] 20pt) [n];grid-template-rows:repeat(6,20pt);grid-auto-columns:20pt;justify-content:start}
        \\.end{justify-self:end}</style></head><body><div class="grid">
        \\<div class="end" style="grid-row:1;grid-column:1 / span 2 n">Alpha</div>
        \\<div style="grid-row:2;grid-column:span n 2 / 4">Beta</div>
        \\<div class="end" style="grid-row:3;grid-column:3 / span 3 missing">Gamma</div>
        \\<div style="grid-row:4;grid-column:2 n span / 7">Delta</div>
        \\<div class="end" style="grid-row:5;grid-column:span 2 n">E</div>
        \\<div class="end" style="grid-row:6;grid-column:1 / n 2 span">Zeta</div>
        \\</div><div style="display:grid;width:80pt;grid-template-columns:40pt 40pt;grid-template-rows:repeat(4,[r] 20pt) [r]">
        \\<div style="grid-column:1;grid-row:span r 2 / 4">RowOne</div>
        \\<div style="grid-column:2;grid-row:2 / span r">RowTwo</div>
        \\</div></body></html>
    ;
    const name = "preview-grid-named-spans.pdf";
    defer std.Io.Dir.cwd().deleteFile(std.testing.io, native_preview_root ++ name) catch {};
    defer std.Io.Dir.cwd().deleteFile(std.testing.io, webkit_preview_root ++ name) catch {};
    try renderFastPreview(html, name);
    const native = try pdfBbox(native_preview_root ++ name);
    defer std.testing.allocator.free(native);
    api.init_zhtml2pdf();
    defer api.deinit_zhtml2pdf();
    try renderWebkitDocument(html, .{ .slug = "grid-named-spans", .html = html, .pages = 1, .margin_mm = 0, .anchors = &.{} }, name);
    const reference = try pdfBbox(webkit_preview_root ++ name);
    defer std.testing.allocator.free(reference);
    for ([_]struct { word: []const u8, end: bool }{
        .{ .word = "Alpha", .end = true },
        .{ .word = "Beta", .end = false },
        .{ .word = "Gamma", .end = true },
        .{ .word = "Delta", .end = false },
        .{ .word = "E", .end = true },
        .{ .word = "Zeta", .end = true },
    }) |marker| {
        const actual = try pdfWord(native, marker.word);
        const expected = try pdfWord(reference, marker.word);
        const actual_x = actual.x + if (marker.end) actual.width else @as(f64, 0);
        const expected_x = expected.x + if (marker.end) expected.width else @as(f64, 0);
        try std.testing.expectApproxEqAbs(expected_x * 300 / 320, actual_x, 1.0);
        try std.testing.expectApproxEqAbs(expected.y * 300 / 320, actual.y, 0.8);
    }
    for ([_][]const u8{ "RowOne", "RowTwo" }) |word| {
        const actual = try pdfWord(native, word);
        const expected = try pdfWord(reference, word);
        try std.testing.expectApproxEqAbs(expected.x * 300 / 320, actual.x, 0.8);
        try std.testing.expectApproxEqAbs(expected.y * 300 / 320, actual.y, 0.8);
    }
}

test "grid intrinsic column tracks match WebKit" {
    const html =
        \\<!doctype html><html><head><style>@page{size:A4;margin:0}body{margin:0;font:12pt/14pt monospace}</style></head><body>
        \\<div style="display:grid;width:300pt;grid-template-columns:min-content max-content 40pt;justify-content:start;column-gap:5pt">
        \\<div>Short Longword</div><div>One Two Three</div><div>End</div></div>
        \\<div style="display:grid;width:300pt;grid-template-columns:40pt;grid-auto-columns:min-content max-content;justify-content:start;column-gap:5pt">
        \\<div>A</div><div style="grid-column:2">Tiny Longer</div><div style="grid-column:3">Cat Dog</div><div style="grid-column:4">Last</div></div>
        \\</body></html>
    ;
    const name = "preview-grid-intrinsic-columns.pdf";
    defer std.Io.Dir.cwd().deleteFile(std.testing.io, native_preview_root ++ name) catch {};
    defer std.Io.Dir.cwd().deleteFile(std.testing.io, webkit_preview_root ++ name) catch {};
    try renderFastPreview(html, name);
    const native = try pdfBbox(native_preview_root ++ name);
    defer std.testing.allocator.free(native);
    api.init_zhtml2pdf();
    defer api.deinit_zhtml2pdf();
    try renderWebkitDocument(html, .{ .slug = "grid-intrinsic-columns", .html = html, .pages = 1, .margin_mm = 0, .anchors = &.{} }, name);
    const reference = try pdfBbox(webkit_preview_root ++ name);
    defer std.testing.allocator.free(reference);
    for ([_]struct { bbox: []const u8, gap: f64 }{
        .{ .bbox = native, .gap = 5 },
        .{ .bbox = reference, .gap = 5 * 320.0 / 300.0 },
    }) |output| {
        const short = try pdfWord(output.bbox, "Short");
        const longword = try pdfWord(output.bbox, "Longword");
        const one = try pdfWord(output.bbox, "One");
        const three = try pdfWord(output.bbox, "Three");
        const end = try pdfWord(output.bbox, "End");
        const tiny = try pdfWord(output.bbox, "Tiny");
        const longer = try pdfWord(output.bbox, "Longer");
        const cat = try pdfWord(output.bbox, "Cat");
        const dog = try pdfWord(output.bbox, "Dog");
        const last = try pdfWord(output.bbox, "Last");
        try std.testing.expectApproxEqAbs(short.x, longword.x, 0.2);
        try std.testing.expect(longword.y > short.y);
        try std.testing.expectApproxEqAbs(output.gap, one.x - longword.x - longword.width, 0.8);
        try std.testing.expectApproxEqAbs(output.gap, end.x - three.x - three.width, 0.8);
        try std.testing.expectApproxEqAbs(tiny.x, longer.x, 0.2);
        try std.testing.expectApproxEqAbs(output.gap, cat.x - longer.x - longer.width, 0.8);
        try std.testing.expectApproxEqAbs(output.gap, last.x - dog.x - dog.width, 0.8);
    }
}

test "grid spanning intrinsic and fixed columns matches WebKit" {
    const html =
        \\<!doctype html><html><head><style>@page{size:A4;margin:0}body{margin:0;font:12pt/14pt monospace}</style></head><body>
        \\<div style="display:grid;width:300pt;grid-template-columns:min-content 40pt 20pt;justify-content:start;column-gap:5pt"><div style="grid-column:1 / 3">Tiny Longlonglongword</div><div>Probe</div></div>
        \\<div style="display:grid;width:300pt;grid-template-columns:40pt max-content 20pt;justify-content:start;column-gap:5pt"><div style="grid-column:1 / 3">Alpha Beta Gamma Delta</div><div>End</div></div>
        \\</body></html>
    ;
    const name = "preview-grid-intrinsic-span.pdf";
    defer std.Io.Dir.cwd().deleteFile(std.testing.io, native_preview_root ++ name) catch {};
    defer std.Io.Dir.cwd().deleteFile(std.testing.io, webkit_preview_root ++ name) catch {};
    try renderFastPreview(html, name);
    const native = try pdfBbox(native_preview_root ++ name);
    defer std.testing.allocator.free(native);
    api.init_zhtml2pdf();
    defer api.deinit_zhtml2pdf();
    try renderWebkitDocument(html, .{ .slug = "grid-intrinsic-span", .html = html, .pages = 1, .margin_mm = 0, .anchors = &.{} }, name);
    const reference = try pdfBbox(webkit_preview_root ++ name);
    defer std.testing.allocator.free(reference);
    for ([_]struct { bbox: []const u8, gap: f64 }{
        .{ .bbox = native, .gap = 5 },
        .{ .bbox = reference, .gap = 5 * 320.0 / 300.0 },
    }) |output| {
        const longword = try pdfWord(output.bbox, "Longlonglongword");
        const probe = try pdfWord(output.bbox, "Probe");
        const delta = try pdfWord(output.bbox, "Delta");
        const end = try pdfWord(output.bbox, "End");
        try std.testing.expectApproxEqAbs(output.gap, probe.x - longword.x - longword.width, 0.8);
        try std.testing.expectApproxEqAbs(output.gap, end.x - delta.x - delta.width, 0.8);
    }
}

test "grid spanning multiple intrinsic columns matches WebKit" {
    const html =
        \\<!doctype html><html><head><style>@page{size:A4;margin:0}body{margin:0;font:12pt/14pt monospace}</style></head><body>
        \\<div style="display:grid;width:300pt;grid-template-columns:min-content min-content 20pt;justify-content:start;column-gap:5pt"><div style="grid-column:1 / 3">Tiny Longlonglongword</div><div>Probe</div></div>
        \\<div style="display:grid;width:300pt;grid-template-columns:max-content max-content 20pt;justify-content:start;column-gap:5pt"><div style="grid-column:1 / 3">Alpha Beta Gamma Delta</div><div>End</div></div>
        \\<div style="display:grid;width:300pt;grid-template-columns:min-content min-content 20pt;justify-content:start;column-gap:5pt"><div>A</div><div>BBBB</div><div style="grid-row:2;grid-column:1 / 3">Superlonglonglongword</div><div style="grid-row:2;grid-column:3">Stop</div></div>
        \\</body></html>
    ;
    const name = "preview-grid-multiple-intrinsic.pdf";
    defer std.Io.Dir.cwd().deleteFile(std.testing.io, native_preview_root ++ name) catch {};
    defer std.Io.Dir.cwd().deleteFile(std.testing.io, webkit_preview_root ++ name) catch {};
    try renderFastPreview(html, name);
    const native = try pdfBbox(native_preview_root ++ name);
    defer std.testing.allocator.free(native);
    api.init_zhtml2pdf();
    defer api.deinit_zhtml2pdf();
    try renderWebkitDocument(html, .{ .slug = "grid-multiple-intrinsic", .html = html, .pages = 1, .margin_mm = 0, .anchors = &.{} }, name);
    const reference = try pdfBbox(webkit_preview_root ++ name);
    defer std.testing.allocator.free(reference);
    for ([_]struct { bbox: []const u8, gap: f64 }{
        .{ .bbox = native, .gap = 5 },
        .{ .bbox = reference, .gap = 5 * 320.0 / 300.0 },
    }) |output| {
        const longword = try pdfWord(output.bbox, "Longlonglongword");
        const probe = try pdfWord(output.bbox, "Probe");
        const delta = try pdfWord(output.bbox, "Delta");
        const end = try pdfWord(output.bbox, "End");
        const first = try pdfWord(output.bbox, "A");
        const second = try pdfWord(output.bbox, "BBBB");
        const span_word = try pdfWord(output.bbox, "Superlonglonglongword");
        const stop = try pdfWord(output.bbox, "Stop");
        try std.testing.expectApproxEqAbs(output.gap, probe.x - longword.x - longword.width, 0.8);
        try std.testing.expectApproxEqAbs(output.gap, end.x - delta.x - delta.width, 0.8);
        const first_width = second.x - first.x - output.gap;
        const second_width = stop.x - second.x - output.gap;
        try std.testing.expectApproxEqAbs(first.width - second.width, first_width - second_width, 0.8);
        try std.testing.expectApproxEqAbs(output.gap, stop.x - span_word.x - span_word.width, 0.8);
    }
}

test "grid overlapping intrinsic spans match WebKit" {
    const html =
        \\<!doctype html><html><head><style>@page{size:A4;margin:0}body{margin:0;font:12pt/14pt monospace}</style></head><body>
        \\<div style="display:grid;width:300pt;grid-template-columns:min-content min-content min-content;justify-content:start;column-gap:5pt"><div style="grid-row:1;grid-column:1 / 3">Longlonglonglong</div><div style="grid-row:2;grid-column:2 / 4">Shortshort</div><div style="grid-row:3;grid-column:2">X</div><div style="grid-row:3;grid-column:3">Y</div></div>
        \\<div style="display:grid;width:300pt;grid-template-columns:min-content min-content min-content;justify-content:start;column-gap:5pt"><div style="grid-row:2;grid-column:2 / 4">Smallsmall</div><div style="grid-row:1;grid-column:1 / 3">LargeLargeLargeL</div><div style="grid-row:3;grid-column:2">Z</div><div style="grid-row:3;grid-column:3">W</div></div>
        \\</body></html>
    ;
    const name = "preview-grid-overlapping-intrinsic.pdf";
    defer std.Io.Dir.cwd().deleteFile(std.testing.io, native_preview_root ++ name) catch {};
    defer std.Io.Dir.cwd().deleteFile(std.testing.io, webkit_preview_root ++ name) catch {};
    try renderFastPreview(html, name);
    const native = try pdfBbox(native_preview_root ++ name);
    defer std.testing.allocator.free(native);
    api.init_zhtml2pdf();
    defer api.deinit_zhtml2pdf();
    try renderWebkitDocument(html, .{ .slug = "grid-overlapping-intrinsic", .html = html, .pages = 1, .margin_mm = 0, .anchors = &.{} }, name);
    const reference = try pdfBbox(webkit_preview_root ++ name);
    defer std.testing.allocator.free(reference);
    for ([_]struct { bbox: []const u8, gap: f64 }{
        .{ .bbox = native, .gap = 5 },
        .{ .bbox = reference, .gap = 5 * 320.0 / 300.0 },
    }) |output| {
        const longer = try pdfWord(output.bbox, "Longlonglonglong");
        const shorter = try pdfWord(output.bbox, "Shortshort");
        const x = try pdfWord(output.bbox, "X");
        const y = try pdfWord(output.bbox, "Y");
        const growth = (shorter.width - output.gap - x.width - y.width) / 2;
        try std.testing.expectApproxEqAbs(longer.width - x.width, x.x, 0.8);
        try std.testing.expectApproxEqAbs(x.x + x.width + growth + output.gap, y.x, 0.8);
        const z = try pdfWord(output.bbox, "Z");
        const w = try pdfWord(output.bbox, "W");
        try std.testing.expectApproxEqAbs(x.x, z.x, 0.2);
        try std.testing.expectApproxEqAbs(y.x, w.x, 0.2);
    }
}

test "grid overlapping intrinsic spans with unequal bases match WebKit" {
    const html =
        \\<!doctype html><html><head><style>@page{size:A4;margin:0}body{margin:0;font:12pt/14pt monospace} .grid{display:grid;width:500pt;justify-content:start;column-gap:5pt}</style></head><body>
        \\<div class="grid" style="grid-template-columns:repeat(4,min-content)"><div style="grid-row:1;grid-column:1 / 4">Longlonglonglonglonglong</div><div style="grid-row:2;grid-column:2 / 4">Shortshortshort</div><div style="grid-row:3;grid-column:1">A</div><div style="grid-row:3;grid-column:2">B</div><div style="grid-row:3;grid-column:3">CCCC</div><div style="grid-row:3;grid-column:4">D</div></div>
        \\<div class="grid" style="grid-template-columns:repeat(4,max-content)"><div style="grid-row:1;grid-column:1 / 3">Longlong longlong</div><div style="grid-row:2;grid-column:2 / 5">Shortshort shortshort</div><div style="grid-row:3;grid-column:1">E</div><div style="grid-row:3;grid-column:2">F</div><div style="grid-row:3;grid-column:3">GGGG</div><div style="grid-row:3;grid-column:4">H</div></div>
        \\</body></html>
    ;
    const name = "preview-grid-unequal-intrinsic.pdf";
    defer std.Io.Dir.cwd().deleteFile(std.testing.io, native_preview_root ++ name) catch {};
    defer std.Io.Dir.cwd().deleteFile(std.testing.io, webkit_preview_root ++ name) catch {};
    try renderFastPreview(html, name);
    const native = try pdfBbox(native_preview_root ++ name);
    defer std.testing.allocator.free(native);
    api.init_zhtml2pdf();
    defer api.deinit_zhtml2pdf();
    try renderWebkitDocument(html, .{ .slug = "grid-unequal-intrinsic", .html = html, .pages = 1, .margin_mm = 0, .anchors = &.{} }, name);
    const reference = try pdfBbox(webkit_preview_root ++ name);
    defer std.testing.allocator.free(reference);
    const actual_unit = ((try pdfWord(native, "Longlonglonglonglonglong")).width - (try pdfWord(native, "Shortshortshort")).width) / 9;
    const expected_unit = ((try pdfWord(reference, "Longlonglonglonglonglong")).width - (try pdfWord(reference, "Shortshortshort")).width) / 9;
    for ([_][4][]const u8{ .{ "A", "B", "CCCC", "D" }, .{ "E", "F", "GGGG", "H" } }) |markers| {
        for (markers, 0..) |marker, index| {
            const gaps: f64 = @floatFromInt(index);
            const actual = try pdfWord(native, marker);
            const expected = try pdfWord(reference, marker);
            try std.testing.expectApproxEqAbs(
                (expected.x - gaps * 5 * 320.0 / 300.0) / expected_unit,
                (actual.x - gaps * 5) / actual_unit,
                0.15,
            );
        }
    }
}

test "print media resolution and color index match WebKit" {
    const html =
        \\<!doctype html><html><head><style>@page{size:A4;margin:0}body{margin:0}p{display:none}
        \\@media (resolution:72dpi){#dpi72{display:block}}
        \\@media (resolution:96dpi){#dpi96{display:block}}
        \\@media (resolution:300dpi){#dpi300{display:block}}
        \\@media (resolution:600dpi){#dpi600{display:block}}
        \\@media (min-resolution:1dpi){#positive{display:block}}
        \\@media (min-resolution:100dpcm){#centimeters{display:block}}
        \\@media (min-resolution:3dppx){#pixels{display:block}}
        \\@media (color-index:0){#indexed{display:block}}
        \\@media (color-index){#indexedbool{display:block}}
        \\</style></head><body><p id="dpi72">Dpi72</p><p id="dpi96">Dpi96</p>
        \\<p id="dpi300">Dpi300</p><p id="dpi600">Dpi600</p><p id="positive">Positive</p>
        \\<p id="centimeters">Centimeters</p><p id="pixels">PixelRatio</p>
        \\<p id="indexed">NoPalette</p><p id="indexedbool">PalettePresent</p></body></html>
    ;
    const name = "preview-resolution.pdf";
    defer std.Io.Dir.cwd().deleteFile(std.testing.io, native_preview_root ++ name) catch {};
    defer std.Io.Dir.cwd().deleteFile(std.testing.io, webkit_preview_root ++ name) catch {};
    try renderFastPreview(html, name);
    const native = try pdfBbox(native_preview_root ++ name);
    defer std.testing.allocator.free(native);
    api.init_zhtml2pdf();
    defer api.deinit_zhtml2pdf();
    try renderWebkitDocument(html, .{ .slug = "resolution", .html = html, .pages = 1, .margin_mm = 0, .anchors = &.{} }, name);
    const reference = try pdfBbox(webkit_preview_root ++ name);
    defer std.testing.allocator.free(reference);
    for ([_][]const u8{ "Dpi300", "Positive", "Centimeters", "PixelRatio", "NoPalette" }) |word| {
        try std.testing.expect(std.mem.indexOf(u8, native, word) != null);
        try std.testing.expect(std.mem.indexOf(u8, reference, word) != null);
    }
    for ([_][]const u8{ "Dpi72", "Dpi96", "Dpi600", "PalettePresent" }) |word| {
        try std.testing.expect(std.mem.indexOf(u8, native, word) == null);
        try std.testing.expect(std.mem.indexOf(u8, reference, word) == null);
    }
}

test "calculated print media dimensions match WebKit" {
    const html =
        \\<!doctype html><html><head><style>@page{size:A4;margin:0}body{margin:0}p{display:none}
        \\@media (min-width:calc(10pc + 10pt)){#calc{display:block}}
        \\@media (min-width:100q){#quarter{display:block}}
        \\@media (max-width:100q){#narrow{display:block}}
        \\@media (min-width:calc(9999pt - 1pt)){#wide{display:block}}
        \\</style></head><body><p id="calc">Calculated</p><p id="quarter">QuarterUnit</p>
        \\<p id="narrow">TooNarrow</p><p id="wide">TooWide</p></body></html>
    ;
    const name = "preview-media-calculations.pdf";
    defer std.Io.Dir.cwd().deleteFile(std.testing.io, native_preview_root ++ name) catch {};
    defer std.Io.Dir.cwd().deleteFile(std.testing.io, webkit_preview_root ++ name) catch {};
    try renderFastPreview(html, name);
    const native = try pdfBbox(native_preview_root ++ name);
    defer std.testing.allocator.free(native);
    api.init_zhtml2pdf();
    defer api.deinit_zhtml2pdf();
    try renderWebkitDocument(html, .{ .slug = "media-calculations", .html = html, .pages = 1, .margin_mm = 0, .anchors = &.{} }, name);
    const reference = try pdfBbox(webkit_preview_root ++ name);
    defer std.testing.allocator.free(reference);
    for ([_][]const u8{ "Calculated", "QuarterUnit" }) |word| {
        try std.testing.expect(std.mem.indexOf(u8, native, word) != null);
        try std.testing.expect(std.mem.indexOf(u8, reference, word) != null);
    }
    for ([_][]const u8{ "TooNarrow", "TooWide" }) |word| {
        try std.testing.expect(std.mem.indexOf(u8, native, word) == null);
        try std.testing.expect(std.mem.indexOf(u8, reference, word) == null);
    }
}

test "comparison math print media dimensions match WebKit" {
    const html =
        \\<!doctype html><html><head><style>@page{size:A4;margin:0}body{margin:0}p{display:none}
        \\@media (min-width:max(50pt, 100pt)){#max{display:block}}
        \\@media (min-width:min(100pt, 9999pt)){#min{display:block}}
        \\@media (min-width:clamp(50pt, 100pt, 200pt)){#clamp{display:block}}
        \\@media (min-width:calc(max(100pt, 200pt) + min(50pt, 100pt))){#nested{display:block}}
        \\@media (min-width:clamp(9998pt, 1pt, 9999pt)){#wide{display:block}}
        \\</style></head><body><p id="max">MaxMath</p><p id="min">MinMath</p>
        \\<p id="clamp">ClampMath</p><p id="nested">NestedMath</p><p id="wide">TooWideMath</p></body></html>
    ;
    const name = "preview-media-comparison-math.pdf";
    defer std.Io.Dir.cwd().deleteFile(std.testing.io, native_preview_root ++ name) catch {};
    defer std.Io.Dir.cwd().deleteFile(std.testing.io, webkit_preview_root ++ name) catch {};
    try renderFastPreview(html, name);
    const native = try pdfBbox(native_preview_root ++ name);
    defer std.testing.allocator.free(native);
    api.init_zhtml2pdf();
    defer api.deinit_zhtml2pdf();
    try renderWebkitDocument(html, .{ .slug = "media-comparison-math", .html = html, .pages = 1, .margin_mm = 0, .anchors = &.{} }, name);
    const reference = try pdfBbox(webkit_preview_root ++ name);
    defer std.testing.allocator.free(reference);
    for ([_][]const u8{ "MaxMath", "MinMath", "ClampMath", "NestedMath" }) |word| {
        try std.testing.expect(std.mem.indexOf(u8, native, word) != null);
        try std.testing.expect(std.mem.indexOf(u8, reference, word) != null);
    }
    try std.testing.expect(std.mem.indexOf(u8, native, "TooWideMath") == null);
    try std.testing.expect(std.mem.indexOf(u8, reference, "TooWideMath") == null);
}

test "print hover media features match WebKit" {
    const html =
        \\<!doctype html><html><head><style>@page{size:A4;margin:0}body{margin:0}p{display:none}
        \\@media (hover:none){#none{display:block}}
        \\@media (any-hover:none){#anynone{display:block}}
        \\@media (hover:hover){#hover{display:block}}
        \\@media (any-hover:hover){#anyhover{display:block}}
        \\@media (hover){#boolean{display:block}}
        \\</style></head><body><p id="none">NoHover</p><p id="anynone">NoAnyHover</p>
        \\<p id="hover">HoverEnabled</p><p id="anyhover">AnyHoverEnabled</p>
        \\<p id="boolean">HoverBoolean</p></body></html>
    ;
    const name = "preview-hover-media.pdf";
    defer std.Io.Dir.cwd().deleteFile(std.testing.io, native_preview_root ++ name) catch {};
    defer std.Io.Dir.cwd().deleteFile(std.testing.io, webkit_preview_root ++ name) catch {};
    try renderFastPreview(html, name);
    const native = try pdfBbox(native_preview_root ++ name);
    defer std.testing.allocator.free(native);
    api.init_zhtml2pdf();
    defer api.deinit_zhtml2pdf();
    try renderWebkitDocument(html, .{ .slug = "hover-media", .html = html, .pages = 1, .margin_mm = 0, .anchors = &.{} }, name);
    const reference = try pdfBbox(webkit_preview_root ++ name);
    defer std.testing.allocator.free(reference);
    for ([_][]const u8{ "NoHover", "NoAnyHover" }) |word| {
        try std.testing.expect(std.mem.indexOf(u8, native, word) != null);
        try std.testing.expect(std.mem.indexOf(u8, reference, word) != null);
    }
    for ([_][]const u8{ "HoverEnabled", "AnyHoverEnabled", "HoverBoolean" }) |word| {
        try std.testing.expect(std.mem.indexOf(u8, native, word) == null);
        try std.testing.expect(std.mem.indexOf(u8, reference, word) == null);
    }
}

test "print grid media feature matches WebKit" {
    const html =
        \\<!doctype html><html><head><style>@page{size:A4;margin:0}body{margin:0}p{display:none}
        \\@media (grid:0){#bitmap{display:block}}
        \\@media (grid:1){#grid{display:block}}
        \\@media (grid){#boolean{display:block}}
        \\</style></head><body><p id="bitmap">BitmapDevice</p><p id="grid">GridDevice</p>
        \\<p id="boolean">GridBoolean</p></body></html>
    ;
    const name = "preview-grid-media.pdf";
    defer std.Io.Dir.cwd().deleteFile(std.testing.io, native_preview_root ++ name) catch {};
    defer std.Io.Dir.cwd().deleteFile(std.testing.io, webkit_preview_root ++ name) catch {};
    try renderFastPreview(html, name);
    const native = try pdfBbox(native_preview_root ++ name);
    defer std.testing.allocator.free(native);
    api.init_zhtml2pdf();
    defer api.deinit_zhtml2pdf();
    try renderWebkitDocument(html, .{ .slug = "grid-media", .html = html, .pages = 1, .margin_mm = 0, .anchors = &.{} }, name);
    const reference = try pdfBbox(webkit_preview_root ++ name);
    defer std.testing.allocator.free(reference);
    for ([_][]const u8{ "BitmapDevice", "GridDevice", "GridBoolean" }) |word| {
        try std.testing.expectEqual(std.mem.indexOf(u8, reference, word) != null, std.mem.indexOf(u8, native, word) != null);
    }
    try std.testing.expect(std.mem.indexOf(u8, reference, "BitmapDevice") != null);
}

test "print media color features match WebKit" {
    const html =
        \\<!doctype html><html><head><style>@page{size:A4;margin:0}body{margin:0}p{display:none}
        \\@media (color:8){#color{display:block}}
        \\@media (color:0){#nocolor{display:block}}
        \\@media (monochrome:0){#mono{display:block}}
        \\@media (monochrome){#monobool{display:block}}
        \\</style></head><body><p id="color">ColorEight</p><p id="nocolor">NoColor</p>
        \\<p id="mono">MonochromeZero</p><p id="monobool">MonochromeBoolean</p></body></html>
    ;
    const name = "preview-device-media.pdf";
    defer std.Io.Dir.cwd().deleteFile(std.testing.io, native_preview_root ++ name) catch {};
    defer std.Io.Dir.cwd().deleteFile(std.testing.io, webkit_preview_root ++ name) catch {};
    try renderFastPreview(html, name);
    const native = try pdfBbox(native_preview_root ++ name);
    defer std.testing.allocator.free(native);
    api.init_zhtml2pdf();
    defer api.deinit_zhtml2pdf();
    try renderWebkitDocument(html, .{ .slug = "device-media", .html = html, .pages = 1, .margin_mm = 0, .anchors = &.{} }, name);
    const reference = try pdfBbox(webkit_preview_root ++ name);
    defer std.testing.allocator.free(reference);
    for ([_][]const u8{ "ColorEight", "MonochromeZero" }) |word| {
        try std.testing.expect(std.mem.indexOf(u8, native, word) != null);
        try std.testing.expect(std.mem.indexOf(u8, reference, word) != null);
    }
    for ([_][]const u8{ "NoColor", "MonochromeBoolean" }) |word| {
        try std.testing.expect(std.mem.indexOf(u8, native, word) == null);
        try std.testing.expect(std.mem.indexOf(u8, reference, word) == null);
    }
}

test "paint compatibility compares flat 3d transforms with WebKit" {
    const html =
        \\<!doctype html><html><head><style>@page{size:A4;margin:0}body{margin:0}
        \\div{width:40pt;height:40pt;transform-origin:0 0}
        \\.combined{background:red;transform:rotateY(60deg) rotateX(60deg) translate(10pt,0)}
        \\.depth{background:blue;transform:rotate3d(0,2,0,60deg) scaleZ(2) translate3d(0,0,20pt)}
        \\.matrix{background:green;transform:matrix3d(.5,0,-.866025403784,0,0,1,0,0,.866025403784,0,.5,0,20,0,0,1) translateZ(20px)}
        \\</style></head><body><div class="combined"></div><div class="depth"></div><div class="matrix"></div></body></html>
    ;
    const name = "preview-flat-3d.pdf";
    defer std.Io.Dir.cwd().deleteFile(std.testing.io, native_preview_root ++ name) catch {};
    defer std.Io.Dir.cwd().deleteFile(std.testing.io, webkit_preview_root ++ name) catch {};
    try renderFastPreview(html, name);
    api.init_zhtml2pdf();
    defer api.deinit_zhtml2pdf();
    try renderWebkitDocument(html, .{ .slug = "flat-3d", .html = html, .pages = 1, .margin_mm = 0, .anchors = &.{} }, name);
    const samples = [_]struct { x: f64, y: f64, color: [3]u8 }{
        .{ .x = 25, .y = 10, .color = .{ 255, 0, 0 } },
        .{ .x = 10, .y = 10, .color = .{ 255, 255, 255 } },
        .{ .x = 38, .y = 50, .color = .{ 0, 0, 255 } },
        .{ .x = 25, .y = 50, .color = .{ 255, 255, 255 } },
        .{ .x = 35, .y = 90, .color = .{ 0, 128, 0 } },
        .{ .x = 20, .y = 90, .color = .{ 255, 255, 255 } },
    };
    for (samples) |sample| {
        try expectPdfColor(native_preview_root ++ name, sample.x, sample.y, sample.color);
        try expectPdfColor(webkit_preview_root ++ name, sample.x * 320 / 300, sample.y * 320 / 300, sample.color);
    }
}

test "nested relative stacking matches WebKit" {
    const html =
        \\<!doctype html><html><head><style>@page{size:A4;margin:0}body{margin:0}
        \\.parent{position:relative;z-index:0;width:40pt;height:40pt}
        \\.red{position:relative;z-index:2;width:40pt;height:40pt;background:red}
        \\.blue{position:absolute;top:0;left:0;z-index:1;width:40pt;height:40pt;background:blue}
        \\.negative{z-index:-1}.cover{width:20pt;height:40pt;background:blue}
        \\.isolate{transform:translate(0)}
        \\.tie{z-index:1}
        \\.offset{padding:5pt 0 0 10pt}.small{width:20pt;height:20pt}
        \\.relative{position:relative;left:10pt;width:20pt;height:40pt}
        \\.redabs{position:absolute;top:0;left:0;z-index:2;width:20pt;height:40pt;background:red}
        \\</style></head><body>
        \\<div class="parent"><div><div class="red"></div></div><div class="blue"></div></div>
        \\<div class="parent"><div class="cover"><div class="red negative"></div></div></div>
        \\<div class="parent"><div class="isolate"><div class="red"></div></div><div class="blue"></div></div>
        \\<div class="parent"><div class="blue"></div><div><div class="red tie"></div></div></div>
        \\<div class="parent"><div><div class="red tie"></div></div><div class="blue"></div></div>
        \\<div class="parent"><div class="offset"><div><div class="red small"></div></div></div><div class="blue"></div></div>
        \\<div class="parent"><div class="relative"><div class="red small"></div></div><div class="blue"></div></div>
        \\<div class="parent"><div class="relative"><div class="redabs"></div></div><div class="blue"></div></div>
        \\<div class="parent"><div class="relative" style="background:blue"><div class="red negative small"></div></div></div>
        \\<div class="parent"><div class="offset"><div class="relative"><div class="red small"></div></div></div><div class="blue"></div></div>
        \\</body></html>
    ;
    const name = "preview-nested-stacking.pdf";
    defer std.Io.Dir.cwd().deleteFile(std.testing.io, native_preview_root ++ name) catch {};
    defer std.Io.Dir.cwd().deleteFile(std.testing.io, webkit_preview_root ++ name) catch {};
    try renderFastPreview(html, name);
    api.init_zhtml2pdf();
    defer api.deinit_zhtml2pdf();
    try renderWebkitDocument(html, .{ .slug = "nested-stacking", .html = html, .pages = 1, .margin_mm = 0, .anchors = &.{} }, name);
    const samples = [_]struct { x: f64, y: f64, color: [3]u8 }{
        .{ .x = 10, .y = 10, .color = .{ 255, 0, 0 } },
        .{ .x = 10, .y = 50, .color = .{ 0, 0, 255 } },
        .{ .x = 30, .y = 50, .color = .{ 255, 0, 0 } },
        .{ .x = 10, .y = 90, .color = .{ 0, 0, 255 } },
        .{ .x = 10, .y = 130, .color = .{ 255, 0, 0 } },
        .{ .x = 10, .y = 170, .color = .{ 0, 0, 255 } },
        .{ .x = 5, .y = 210, .color = .{ 0, 0, 255 } },
        .{ .x = 15, .y = 210, .color = .{ 255, 0, 0 } },
        .{ .x = 5, .y = 250, .color = .{ 0, 0, 255 } },
        .{ .x = 15, .y = 250, .color = .{ 255, 0, 0 } },
        .{ .x = 5, .y = 290, .color = .{ 0, 0, 255 } },
        .{ .x = 15, .y = 290, .color = .{ 255, 0, 0 } },
        .{ .x = 15, .y = 330, .color = .{ 0, 0, 255 } },
        .{ .x = 5, .y = 370, .color = .{ 0, 0, 255 } },
        .{ .x = 25, .y = 370, .color = .{ 255, 0, 0 } },
    };
    for (samples) |sample| {
        try expectPdfColor(native_preview_root ++ name, sample.x, sample.y, sample.color);
        try expectPdfColor(webkit_preview_root ++ name, sample.x * 320 / 300, sample.y * 320 / 300, sample.color);
    }
}

test "fixed stacking on a single page matches WebKit" {
    const html =
        \\<!doctype html><html><head><style>@page{size:A4;margin:0}body{margin:0}
        \\.base{width:120pt;height:80pt;background:green}
        \\.fixed,.absolute{width:40pt;height:40pt;top:0;left:0}
        \\.fixed{position:fixed}.absolute{position:absolute}
        \\.red{background:red}.blue{background:blue}
        \\</style></head><body>
        \\<div class="base"></div>
        \\<div class="fixed red" style="z-index:2"></div><div class="absolute blue" style="z-index:1"></div>
        \\<div class="fixed red" style="left:40pt;z-index:-1"></div>
        \\<div class="fixed red" style="left:80pt;z-index:1"></div><div class="absolute blue" style="left:80pt;z-index:1"></div>
        \\<div class="absolute blue" style="top:40pt;z-index:1"></div><div class="fixed red" style="top:40pt;z-index:1"></div>
        \\<div class="fixed red" style="left:auto;right:10pt;top:40pt;z-index:1"></div>
        \\<div class="fixed red" style="width:auto;left:10pt;right:10pt;top:80pt;z-index:1"></div>
        \\<div class="fixed red" style="top:120pt;transform:translate(10pt,0);z-index:1"></div>
        \\<div class="fixed red" style="top:160pt;opacity:.5;z-index:1"></div>
        \\<div class="fixed red" style="top:200pt;left:10pt;right:10pt;margin-left:auto;margin-right:auto;z-index:1"></div>
        \\</body></html>
    ;
    const name = "preview-fixed-stacking.pdf";
    defer std.Io.Dir.cwd().deleteFile(std.testing.io, native_preview_root ++ name) catch {};
    defer std.Io.Dir.cwd().deleteFile(std.testing.io, webkit_preview_root ++ name) catch {};
    try renderFastPreview(html, name);
    api.init_zhtml2pdf();
    defer api.deinit_zhtml2pdf();
    try renderWebkitDocument(html, .{ .slug = "fixed-stacking", .html = html, .pages = 1, .margin_mm = 0, .anchors = &.{} }, name);
    for ([_]struct { x: f64, y: f64, color: [3]u8 }{
        .{ .x = 10, .y = 10, .color = .{ 255, 0, 0 } },
        .{ .x = 50, .y = 10, .color = .{ 0, 128, 0 } },
        .{ .x = 90, .y = 10, .color = .{ 0, 0, 255 } },
        .{ .x = 10, .y = 50, .color = .{ 255, 0, 0 } },
        .{ .x = 5, .y = 130, .color = .{ 255, 255, 255 } },
        .{ .x = 20, .y = 130, .color = .{ 255, 0, 0 } },
        .{ .x = 10, .y = 170, .color = .{ 255, 127, 127 } },
    }) |sample| {
        try expectPdfColor(native_preview_root ++ name, sample.x, sample.y, sample.color);
        try expectPdfColor(webkit_preview_root ++ name, sample.x * 320 / 300, sample.y * 320 / 300, sample.color);
    }
    try expectPdfColor(native_preview_root ++ name, 570, 50, .{ 255, 0, 0 });
    try expectPdfColor(webkit_preview_root ++ name, 568, 50 * 320 / 300, .{ 255, 0, 0 });
    try expectPdfColor(native_preview_root ++ name, 200, 90, .{ 255, 0, 0 });
    try expectPdfColor(webkit_preview_root ++ name, 200 * 320 / 300, 90 * 320 / 300, .{ 255, 0, 0 });
    try expectPdfColor(native_preview_root ++ name, 295, 210, .{ 255, 0, 0 });
    try expectPdfColor(webkit_preview_root ++ name, 295, 210 * 320 / 300, .{ 255, 0, 0 });
}

test "fixed descendants of transformed blocks match WebKit" {
    const html =
        \\<!doctype html><html><head><style>@page{size:A4;margin:0}body{margin:0}
        \\.container{transform:translate(10pt,10pt);width:40pt;height:40pt;background:red}
        \\.fixed{position:fixed;top:5pt;left:5pt;width:10pt;height:10pt;background:blue;z-index:2}
        \\</style></head><body><div class="container"><div class="fixed"></div></div></body></html>
    ;
    const name = "preview-fixed-transform-containing-block.pdf";
    defer std.Io.Dir.cwd().deleteFile(std.testing.io, native_preview_root ++ name) catch {};
    defer std.Io.Dir.cwd().deleteFile(std.testing.io, webkit_preview_root ++ name) catch {};
    try renderFastPreview(html, name);
    api.init_zhtml2pdf();
    defer api.deinit_zhtml2pdf();
    try renderWebkitDocument(html, .{
        .slug = "fixed-transform-containing-block",
        .html = html,
        .pages = 1,
        .margin_mm = 0,
        .anchors = &.{},
    }, name);
    for ([_]struct { x: f64, y: f64, color: [3]u8 }{
        .{ .x = 17, .y = 17, .color = .{ 0, 0, 255 } },
        .{ .x = 12, .y = 12, .color = .{ 255, 0, 0 } },
        .{ .x = 7, .y = 7, .color = .{ 255, 255, 255 } },
    }) |sample| {
        try expectPdfColor(native_preview_root ++ name, sample.x, sample.y, sample.color);
        try expectPdfColor(webkit_preview_root ++ name, sample.x * 320 / 300, sample.y * 320 / 300, sample.color);
    }
}

test "nested fixed elements join the root stacking context" {
    const html =
        \\<!doctype html><html><head><style>@page{size:A4;margin:0}body{margin:0}
        \\.wrapper{width:80pt;height:80pt}
        \\.flex{display:flex;width:80pt;height:80pt}
        \\.fixed,.absolute{position:absolute;width:40pt;height:40pt;top:0}
        \\.fixed{position:fixed;left:120pt}.absolute{left:120pt}
        \\.red{background:red}.blue{background:blue}
        \\</style></head><body>
        \\<div class="wrapper"><div class="fixed red" style="z-index:2"></div></div>
        \\<div class="absolute blue" style="z-index:1"></div>
        \\<div class="flex"><div class="fixed red" style="left:180pt;z-index:2"></div></div>
        \\<div class="absolute blue" style="left:180pt;z-index:1"></div>
        \\</body></html>
    ;
    const name = "preview-nested-fixed-stacking.pdf";
    defer std.Io.Dir.cwd().deleteFile(std.testing.io, native_preview_root ++ name) catch {};
    defer std.Io.Dir.cwd().deleteFile(std.testing.io, webkit_preview_root ++ name) catch {};
    try renderFastPreview(html, name);
    api.init_zhtml2pdf();
    defer api.deinit_zhtml2pdf();
    try renderWebkitDocument(html, .{ .slug = "nested-fixed-stacking", .html = html, .pages = 1, .margin_mm = 0, .anchors = &.{} }, name);
    try expectPdfColor(native_preview_root ++ name, 130, 10, .{ 255, 0, 0 });
    try expectPdfColor(webkit_preview_root ++ name, 130 * 320 / 300, 10 * 320 / 300, .{ 255, 0, 0 });
    try expectPdfColor(native_preview_root ++ name, 190, 10, .{ 255, 0, 0 });
    try expectPdfColor(webkit_preview_root ++ name, 190 * 320 / 300, 10 * 320 / 300, .{ 255, 0, 0 });
}

test "positioned inline stacking items match WebKit" {
    const html =
        \\<!doctype html><html><head><style>@page{size:A4;margin:0}body{margin:0}
        \\.host{font-size:10pt;line-height:10pt}
        \\.layer{padding:10pt}
        \\.red{position:relative;z-index:2;background:red}
        \\.blue{position:relative;z-index:1;left:-30pt;background:blue}
        \\</style></head><body><div class="host"><span class="red layer">R</span><span class="blue layer">B</span></div></body></html>
    ;
    const name = "preview-inline-stacking.pdf";
    defer std.Io.Dir.cwd().deleteFile(std.testing.io, native_preview_root ++ name) catch {};
    defer std.Io.Dir.cwd().deleteFile(std.testing.io, webkit_preview_root ++ name) catch {};
    try renderFastPreview(html, name);
    api.init_zhtml2pdf();
    defer api.deinit_zhtml2pdf();
    try renderWebkitDocument(html, .{ .slug = "inline-stacking", .html = html, .pages = 1, .margin_mm = 0, .anchors = &.{} }, name);
    try expectPdfColor(native_preview_root ++ name, 5, 10, .{ 255, 0, 0 });
    try expectPdfColor(webkit_preview_root ++ name, 5 * 320 / 300, 10 * 320 / 300, .{ 255, 0, 0 });
}

test "single-line inline opacity contexts match WebKit" {
    const html =
        \\<!doctype html><html><head><style>@page{size:A4;margin:0}body{margin:0}
        \\.host{width:100pt;height:40pt;background:blue;font-size:10pt;line-height:10pt}
        \\.layer{padding:10pt;background:red;opacity:.5}
        \\</style></head><body><div class="host"><span class="layer">O</span></div></body></html>
    ;
    const name = "preview-inline-opacity.pdf";
    defer std.Io.Dir.cwd().deleteFile(std.testing.io, native_preview_root ++ name) catch {};
    defer std.Io.Dir.cwd().deleteFile(std.testing.io, webkit_preview_root ++ name) catch {};
    try renderFastPreview(html, name);
    api.init_zhtml2pdf();
    defer api.deinit_zhtml2pdf();
    try renderWebkitDocument(html, .{ .slug = "inline-opacity", .html = html, .pages = 1, .margin_mm = 0, .anchors = &.{} }, name);
    try expectPdfColor(native_preview_root ++ name, 5, 10, .{ 127, 0, 127 });
    try expectPdfColor(webkit_preview_root ++ name, 5 * 320 / 300, 10 * 320 / 300, .{ 127, 0, 127 });
}

test "fixed auto z-index on a single page matches WebKit" {
    const html =
        \\<!doctype html><html><head><style>@page{size:A4;margin:0}body{margin:0}
        \\.blue{width:40pt;height:40pt;background:blue}
        \\.red{position:fixed;top:0;left:0;width:40pt;height:40pt;z-index:auto}
        \\.cover{position:absolute;top:0;left:0;width:40pt;height:40pt;z-index:1;background:blue}
        \\.auto{position:absolute;top:0;left:0;width:40pt;height:40pt}
        \\.inner{position:relative;z-index:100;width:40pt;height:40pt;background:red}
        \\</style></head><body><div class="blue"></div><div class="red"><div class="auto"><div class="inner"></div></div><div class="cover"></div></div></body></html>
    ;
    const name = "preview-fixed-auto-stacking.pdf";
    defer std.Io.Dir.cwd().deleteFile(std.testing.io, native_preview_root ++ name) catch {};
    defer std.Io.Dir.cwd().deleteFile(std.testing.io, webkit_preview_root ++ name) catch {};
    try renderFastPreview(html, name);
    api.init_zhtml2pdf();
    defer api.deinit_zhtml2pdf();
    try renderWebkitDocument(html, .{ .slug = "fixed-auto-stacking", .html = html, .pages = 1, .margin_mm = 0, .anchors = &.{} }, name);
    try expectPdfColor(native_preview_root ++ name, 10, 10, .{ 255, 0, 0 });
    try expectPdfColor(webkit_preview_root ++ name, 10 * 320 / 300, 10 * 320 / 300, .{ 255, 0, 0 });
}

test "stacking context borders precede positioned descendants" {
    const html =
        \\<!doctype html><html><head><style>@page{size:A4;margin:0}body{margin:0}
        \\.parent{position:relative;z-index:0;margin:20pt;width:40pt;height:40pt;border:10pt solid blue}
        \\.child{position:absolute;left:-10pt;top:-10pt;width:20pt;height:20pt;background:red}
        \\</style></head><body>
        \\<div class="parent"><div class="child" style="z-index:-1"></div></div>
        \\<div class="parent"><div class="child" style="z-index:1"></div></div>
        \\</body></html>
    ;
    const name = "preview-stacking-borders.pdf";
    defer std.Io.Dir.cwd().deleteFile(std.testing.io, native_preview_root ++ name) catch {};
    defer std.Io.Dir.cwd().deleteFile(std.testing.io, webkit_preview_root ++ name) catch {};
    try renderFastPreview(html, name);
    api.init_zhtml2pdf();
    defer api.deinit_zhtml2pdf();
    try renderWebkitDocument(html, .{ .slug = "stacking-borders", .html = html, .pages = 1, .margin_mm = 0, .anchors = &.{} }, name);
    for ([_]f64{ 25, 105 }) |y| {
        try expectPdfColor(webkit_preview_root ++ name, 25 * 320 / 300, y * 320 / 300, .{ 255, 0, 0 });
        try expectPdfColor(native_preview_root ++ name, 25, y, .{ 255, 0, 0 });
    }
}

test "positive stacking items replay across page fragments like WebKit" {
    const html =
        \\<!doctype html><html><head><style>@page{size:120pt 60pt;margin:0}body{margin:0}
        \\.outer{position:relative;z-index:1;height:1pt}
        \\.layer{position:absolute;top:10pt;left:10pt;z-index:2;width:20pt;height:20pt;background:blue}
        \\.negative{position:absolute;top:10pt;left:40pt;z-index:-1;width:20pt;height:20pt;background:green}
        \\.base{height:40pt;background:red}.flow{height:1pt}
        \\.break{page-break-before:always}
        \\.next{position:relative;z-index:2;width:20pt;height:20pt;background:green}
        \\</style></head><body>
        \\<div class="outer"><div class="layer"></div><div class="negative"></div></div>
        \\<div class="base"></div><div class="flow"></div><div class="break"></div><div class="next"></div>
        \\</body></html>
    ;
    const name = "preview-fragmented-stacking.pdf";
    defer std.Io.Dir.cwd().deleteFile(std.testing.io, native_preview_root ++ name) catch {};
    defer std.Io.Dir.cwd().deleteFile(std.testing.io, webkit_preview_root ++ name) catch {};
    try renderFastPreview(html, name);
    api.init_zhtml2pdf();
    defer api.deinit_zhtml2pdf();
    try renderWebkitDocument(html, .{ .slug = "fragmented-stacking", .html = html, .pages = 2, .margin_mm = 0, .anchors = &.{} }, name);
    try expectPdfPageColor(native_preview_root ++ name, 1, 15, 15, .{ 0, 0, 255 });
    try expectPdfPageColor(webkit_preview_root ++ name, 1, 15, 15, .{ 0, 0, 255 });
    try expectPdfPageColor(native_preview_root ++ name, 1, 50, 15, .{ 0, 128, 0 });
    try expectPdfPageColor(webkit_preview_root ++ name, 1, 50, 15, .{ 0, 128, 0 });
    try expectPdfPageColor(native_preview_root ++ name, 2, 10, 10, .{ 0, 128, 0 });
    try expectPdfPageColor(webkit_preview_root ++ name, 2, 10, 10, .{ 0, 128, 0 });
}

test "opacity and isolation stacking contexts match WebKit" {
    const html =
        \\<!doctype html><html><head><style>@page{size:A4;margin:0}body{margin:0}
        \\.parent{position:relative;z-index:0;width:40pt;height:40pt}
        \\.group{position:relative;opacity:.5;width:40pt;height:40pt;background:red}
        \\.blue,.red{position:absolute;top:0;left:0;width:20pt;height:40pt}
        \\.blue{background:blue;z-index:1}.red{background:red;z-index:100}
        \\.static{opacity:50%;width:40pt;height:40pt}
        \\</style></head><body>
        \\<div class="group"><div class="blue"></div></div>
        \\<div class="parent"><div class="static"><div class="red"></div></div><div class="blue"></div></div>
        \\<div class="parent"><div class="static" style="margin-left:10pt;width:20pt"><div class="red"></div></div></div>
        \\<div class="static"><div class="static" style="background:red"></div></div>
        \\<div class="parent"><div class="group" style="z-index:2"></div><div class="blue"></div></div>
        \\<div class="parent"><div class="static" style="z-index:-10;background:red"></div><div class="blue" style="z-index:-1"></div></div>
        \\<div class="parent"><div class="static" style="position:absolute;top:0;left:0"><div class="red"></div></div><div class="blue"></div></div>
        \\<div class="parent"><div class="static" style="opacity:1;isolation:isolate"><div class="red"></div></div><div class="blue"></div></div>
        \\<div class="parent"><div class="static" style="opacity:1;isolation:auto"><div class="red"></div></div><div class="blue"></div></div>
        \\<div class="parent"><div class="static" style="opacity:1;isolation:isolate;margin-left:10pt;width:20pt"><div class="red"></div></div></div>
        \\<div class="static" style="opacity:-1;background:red"></div>
        \\<div class="static" style="opacity:120%;background:red"></div>
        \\</body></html>
    ;
    const name = "preview-opacity-stacking.pdf";
    defer std.Io.Dir.cwd().deleteFile(std.testing.io, native_preview_root ++ name) catch {};
    defer std.Io.Dir.cwd().deleteFile(std.testing.io, webkit_preview_root ++ name) catch {};
    try renderFastPreview(html, name);
    api.init_zhtml2pdf();
    defer api.deinit_zhtml2pdf();
    try renderWebkitDocument(html, .{ .slug = "opacity-stacking", .html = html, .pages = 1, .margin_mm = 0, .anchors = &.{} }, name);
    for ([_]struct { x: f64, y: f64, color: [3]u8 }{
        .{ .x = 10, .y = 10, .color = .{ 127, 127, 255 } },
        .{ .x = 30, .y = 10, .color = .{ 255, 127, 127 } },
        .{ .x = 10, .y = 50, .color = .{ 0, 0, 255 } },
        .{ .x = 5, .y = 90, .color = .{ 255, 127, 127 } },
        .{ .x = 25, .y = 90, .color = .{ 255, 255, 255 } },
        .{ .x = 10, .y = 130, .color = .{ 255, 191, 191 } },
        .{ .x = 10, .y = 170, .color = .{ 127, 0, 127 } },
        .{ .x = 10, .y = 210, .color = .{ 127, 0, 127 } },
        .{ .x = 10, .y = 250, .color = .{ 0, 0, 255 } },
        .{ .x = 10, .y = 290, .color = .{ 0, 0, 255 } },
        .{ .x = 10, .y = 330, .color = .{ 255, 0, 0 } },
        .{ .x = 5, .y = 370, .color = .{ 255, 0, 0 } },
        .{ .x = 25, .y = 370, .color = .{ 255, 255, 255 } },
        .{ .x = 10, .y = 410, .color = .{ 255, 255, 255 } },
        .{ .x = 10, .y = 450, .color = .{ 255, 0, 0 } },
    }) |sample| {
        try expectPdfColor(native_preview_root ++ name, sample.x, sample.y, sample.color);
        try expectPdfColor(webkit_preview_root ++ name, sample.x * 320 / 300, sample.y * 320 / 300, sample.color);
    }
}

test "absolute auto stacking descendants match WebKit" {
    const html =
        \\<!doctype html><html><head><style>@page{size:A4;margin:0}body{margin:0}
        \\.parent{position:relative;z-index:0;width:40pt;height:40pt}
        \\.auto,.blue{position:absolute;top:0;left:0;width:40pt;height:40pt}
        \\.blue{background:blue;z-index:1}.red{position:relative;width:40pt;height:40pt;background:red;z-index:2}
        \\</style></head><body>
        \\<div class="parent"><div class="auto"><div class="red"></div></div><div class="blue"></div></div>
        \\<div class="parent"><div class="blue"></div><div class="auto"><div class="red" style="z-index:1"></div></div></div>
        \\<div class="parent"><div class="auto"><div class="red" style="z-index:1"></div></div><div class="blue"></div></div>
        \\<div class="parent"><div class="auto" style="background:blue"><div class="red" style="z-index:-1"></div></div></div>
        \\<div class="parent"><div class="auto" style="transform:translate(0)"><div class="red" style="z-index:100"></div></div><div class="blue"></div></div>
        \\<div class="parent"><div class="auto"><div class="auto"><div class="red" style="z-index:100"></div></div></div><div class="blue"></div></div>
        \\<div class="parent"><div class="auto"><div class="auto" style="transform:translate(0)"><div class="red" style="z-index:100"></div></div></div><div class="blue"></div></div>
        \\<div class="parent"><div class="auto" style="left:10pt"><div class="auto" style="left:10pt"><div class="red" style="z-index:100"></div></div></div><div class="blue"></div></div>
        \\</body></html>
    ;
    const name = "preview-absolute-auto-stacking.pdf";
    defer std.Io.Dir.cwd().deleteFile(std.testing.io, native_preview_root ++ name) catch {};
    defer std.Io.Dir.cwd().deleteFile(std.testing.io, webkit_preview_root ++ name) catch {};
    try renderFastPreview(html, name);
    api.init_zhtml2pdf();
    defer api.deinit_zhtml2pdf();
    try renderWebkitDocument(html, .{ .slug = "absolute-auto-stacking", .html = html, .pages = 1, .margin_mm = 0, .anchors = &.{} }, name);
    for ([_]struct { y: f64, color: [3]u8 }{
        .{ .y = 10, .color = .{ 255, 0, 0 } },
        .{ .y = 50, .color = .{ 255, 0, 0 } },
        .{ .y = 90, .color = .{ 0, 0, 255 } },
        .{ .y = 130, .color = .{ 0, 0, 255 } },
        .{ .y = 170, .color = .{ 0, 0, 255 } },
        .{ .y = 210, .color = .{ 255, 0, 0 } },
        .{ .y = 250, .color = .{ 0, 0, 255 } },
    }) |sample| {
        try expectPdfColor(native_preview_root ++ name, 10, sample.y, sample.color);
        try expectPdfColor(webkit_preview_root ++ name, 10 * 320 / 300, sample.y * 320 / 300, sample.color);
    }
    try expectPdfColor(native_preview_root ++ name, 10, 290, .{ 0, 0, 255 });
    try expectPdfColor(webkit_preview_root ++ name, 10 * 320 / 300, 290 * 320 / 300, .{ 0, 0, 255 });
    try expectPdfColor(native_preview_root ++ name, 25, 290, .{ 255, 0, 0 });
    try expectPdfColor(webkit_preview_root ++ name, 25 * 320 / 300, 290 * 320 / 300, .{ 255, 0, 0 });
}

test "transformed stacking contexts match WebKit" {
    const html =
        \\<!doctype html><html><head><style>@page{size:A4;margin:0}body{margin:0}
        \\.parent{position:relative;z-index:0;width:40pt;height:40pt}
        \\.blue{position:absolute;top:0;left:0;width:40pt;height:40pt;background:blue}
        \\.transformed{width:40pt;height:40pt;transform:translate(0);background:red}
        \\.redabs{position:absolute;top:0;left:0;width:20pt;height:40pt;z-index:1;background:red}
        \\</style></head><body>
        \\<div class="parent"><div class="blue"></div><div class="transformed"></div></div>
        \\<div class="parent"><div class="blue" style="z-index:1"></div><div class="transformed" style="z-index:100"></div></div>
        \\<div class="parent"><div class="blue"></div><div class="transformed" style="margin-left:10pt;width:20pt;transform:translate(10pt,0);background:transparent"><div class="redabs"></div></div></div>
        \\<div class="parent"><div class="blue" style="z-index:1"></div><div class="transformed" style="background:transparent"><div class="redabs" style="z-index:100"></div></div></div>
        \\<div class="parent"><div class="blue"></div><div class="transformed" style="z-index:-10"></div></div>
        \\</body></html>
    ;
    const name = "preview-transformed-stacking.pdf";
    defer std.Io.Dir.cwd().deleteFile(std.testing.io, native_preview_root ++ name) catch {};
    defer std.Io.Dir.cwd().deleteFile(std.testing.io, webkit_preview_root ++ name) catch {};
    try renderFastPreview(html, name);
    api.init_zhtml2pdf();
    defer api.deinit_zhtml2pdf();
    try renderWebkitDocument(html, .{ .slug = "transformed-stacking", .html = html, .pages = 1, .margin_mm = 0, .anchors = &.{} }, name);
    for ([_]struct { x: f64, y: f64, color: [3]u8 }{
        .{ .x = 10, .y = 10, .color = .{ 255, 0, 0 } },
        .{ .x = 10, .y = 50, .color = .{ 0, 0, 255 } },
        .{ .x = 5, .y = 90, .color = .{ 0, 0, 255 } },
        .{ .x = 25, .y = 90, .color = .{ 255, 0, 0 } },
        .{ .x = 10, .y = 130, .color = .{ 0, 0, 255 } },
        .{ .x = 10, .y = 170, .color = .{ 255, 0, 0 } },
    }) |sample| {
        try expectPdfColor(native_preview_root ++ name, sample.x, sample.y, sample.color);
        try expectPdfColor(webkit_preview_root ++ name, sample.x * 320 / 300, sample.y * 320 / 300, sample.color);
    }
}

test "grid and flex item stacking matches WebKit" {
    const html =
        \\<!doctype html><html><head><style>@page{size:A4;margin:0}body{margin:0}
        \\.grid{display:grid;position:relative;z-index:0;width:40pt;height:40pt;grid-template-columns:40pt;grid-template-rows:40pt}
        \\.grid>div{grid-column:1;grid-row:1;width:40pt;height:40pt}
        \\.red{background:red;z-index:2}.blue{background:blue;z-index:1}.under{z-index:-1}
        \\.plain{background:blue}.absolute{position:absolute;top:0;left:0;z-index:1}
        \\.parent{position:relative;z-index:0;width:40pt;height:40pt}.nested{position:static;z-index:auto}
        \\.flex{display:flex;position:relative;z-index:0;width:40pt;height:40pt}.flex>div{flex:0 0 40pt;height:40pt}.flex .blue{margin-left:-40pt}
        \\.redchild{position:relative;z-index:100;width:40pt;height:40pt;background:red}
        \\</style></head><body>
        \\<div class="grid"><div class="red"></div><div class="blue"></div></div>
        \\<div class="grid"><div class="red under"></div><div class="plain"></div></div>
        \\<div class="grid"><div class="red"></div><div class="absolute plain"></div></div>
        \\<div class="parent"><div class="grid nested"><div class="red"></div></div><div class="absolute plain" style="width:40pt;height:40pt"></div></div>
        \\<div class="flex"><div class="red"></div><div class="blue"></div></div>
        \\<div class="grid"><div style="z-index:2"><div class="redchild"></div></div><div class="blue" style="z-index:3"></div></div>
        \\<div class="grid"><div style="z-index:2"><div><div class="redchild"></div></div></div><div class="blue"></div></div>
        \\<div class="grid"><div style="z-index:2"><div class="redchild" style="z-index:-1"></div></div><div class="blue"></div></div>
        \\</body></html>
    ;
    const name = "preview-grid-stacking.pdf";
    defer std.Io.Dir.cwd().deleteFile(std.testing.io, native_preview_root ++ name) catch {};
    defer std.Io.Dir.cwd().deleteFile(std.testing.io, webkit_preview_root ++ name) catch {};
    try renderFastPreview(html, name);
    api.init_zhtml2pdf();
    defer api.deinit_zhtml2pdf();
    try renderWebkitDocument(html, .{ .slug = "grid-stacking", .html = html, .pages = 1, .margin_mm = 0, .anchors = &.{} }, name);
    for ([_]struct { y: f64, color: [3]u8 }{
        .{ .y = 10, .color = .{ 255, 0, 0 } },
        .{ .y = 50, .color = .{ 0, 0, 255 } },
        .{ .y = 90, .color = .{ 255, 0, 0 } },
        .{ .y = 130, .color = .{ 255, 0, 0 } },
        .{ .y = 170, .color = .{ 255, 0, 0 } },
        .{ .y = 210, .color = .{ 0, 0, 255 } },
        .{ .y = 250, .color = .{ 255, 0, 0 } },
        .{ .y = 290, .color = .{ 255, 0, 0 } },
    }) |sample| {
        try expectPdfColor(native_preview_root ++ name, 10, sample.y, sample.color);
        try expectPdfColor(webkit_preview_root ++ name, 10 * 320.0 / 300.0, sample.y * 320.0 / 300.0, sample.color);
    }
}

test "auto relative stacking inside absolute grid items matches WebKit" {
    const html =
        \\<!doctype html><html><head><style>@page{size:A4;margin:0}body{margin:0}
        \\.parent{position:relative;z-index:0;width:80pt;height:40pt}
        \\.grid{display:grid;margin-left:20pt;width:40pt;height:40pt;grid-template-columns:40pt;grid-template-rows:40pt}
        \\.item{z-index:2}.auto,.blue{position:absolute;top:0;left:0;width:40pt;height:40pt}
        \\.blue{background:blue;z-index:1}.rel{position:relative;left:10pt;width:20pt;height:40pt}
        \\.red{position:relative;z-index:100;width:20pt;height:40pt;background:red}
        \\</style></head><body>
        \\<div class="parent"><div class="grid"><div class="item"><div class="auto"><div class="rel"><div class="red"></div></div></div><div class="blue"></div></div></div></div>
        \\<div class="parent"><div class="grid"><div class="item"><div class="auto"><div class="rel" style="background:blue"><div class="red" style="z-index:-1"></div></div></div></div></div></div>
        \\<div class="parent"><div class="grid"><div class="item"><div class="auto"><div class="rel"><div class="rel" style="left:5pt"><div class="red"></div></div></div></div><div class="blue"></div></div></div></div>
        \\<div class="parent"><div class="grid"><div class="item"><div class="auto"><div class="rel"><div style="transform:translate(0);width:20pt;height:40pt"><div class="red"></div></div></div></div><div class="blue"></div></div></div></div>
        \\<div class="parent"><div class="grid"><div class="item"><div class="auto"><div class="rel"><div style="opacity:.5;width:20pt;height:40pt"><div class="red"></div></div></div></div><div class="blue"></div></div></div></div>
        \\<div class="parent"><div class="grid"><div class="item"><div class="auto"><div class="rel"><div style="transform:translate(0);width:20pt;height:40pt"><div class="red"></div></div></div></div><div class="blue" style="z-index:-1"></div></div></div></div>
        \\<div class="parent"><div class="grid"><div class="item"><div class="auto"><div class="rel"><div style="opacity:.5;width:20pt;height:40pt"><div class="red"></div></div></div></div><div class="blue" style="z-index:-1"></div></div></div></div>
        \\</body></html>
    ;
    const name = "preview-auto-relative-grid-stacking.pdf";
    defer std.Io.Dir.cwd().deleteFile(std.testing.io, native_preview_root ++ name) catch {};
    defer std.Io.Dir.cwd().deleteFile(std.testing.io, webkit_preview_root ++ name) catch {};
    try renderFastPreview(html, name);
    api.init_zhtml2pdf();
    defer api.deinit_zhtml2pdf();
    try renderWebkitDocument(html, .{ .slug = "auto-relative-grid-stacking", .html = html, .pages = 1, .margin_mm = 0, .anchors = &.{} }, name);
    for ([_]struct { x: f64, y: f64, color: [3]u8 }{
        .{ .x = 5, .y = 10, .color = .{ 0, 0, 255 } },
        .{ .x = 15, .y = 10, .color = .{ 255, 0, 0 } },
        .{ .x = 15, .y = 50, .color = .{ 0, 0, 255 } },
        .{ .x = 12, .y = 90, .color = .{ 0, 0, 255 } },
        .{ .x = 20, .y = 90, .color = .{ 255, 0, 0 } },
        .{ .x = 15, .y = 130, .color = .{ 0, 0, 255 } },
        .{ .x = 15, .y = 170, .color = .{ 0, 0, 255 } },
        .{ .x = 15, .y = 210, .color = .{ 255, 0, 0 } },
        .{ .x = 15, .y = 250, .color = .{ 127, 0, 127 } },
    }) |sample| {
        try expectPdfColor(native_preview_root ++ name, sample.x, sample.y, sample.color);
        try expectPdfColor(webkit_preview_root ++ name, sample.x * 320 / 300, sample.y * 320 / 300, sample.color);
    }
}

test "ordered grid and flex stacking matches WebKit" {
    const html =
        \\<!doctype html><html><head><style>@page{size:A4;margin:0}body{margin:0}
        \\.grid,.flex{position:relative;z-index:0;width:40pt;height:40pt}
        \\.grid{display:grid;grid-template-columns:40pt;grid-template-rows:40pt}
        \\.grid>div{grid-column:1;grid-row:1;width:40pt;height:40pt}
        \\.flex{display:flex}.flex>div{flex:0 0 40pt;height:40pt}
        \\.red{background:red;z-index:1;order:1}.blue{background:blue;z-index:1;order:-1}
        \\.flex .red{margin-left:-40pt}
        \\.absolute{position:absolute;top:0;left:0;order:-1}
        \\.inner{position:relative;z-index:1;width:40pt;height:40pt;background:red}
        \\</style></head><body>
        \\<div class="grid"><div class="red"></div><div class="blue"></div></div>
        \\<div class="flex"><div class="red"></div><div class="blue"></div></div>
        \\<div class="grid"><div class="red"></div><div class="blue" style="z-index:2"></div></div>
        \\<div class="grid"><div class="red"></div><div class="blue absolute"></div></div>
        \\<div class="grid"><div style="order:1"><div class="inner"></div></div><div class="blue"></div></div>
        \\<div class="grid"><div class="blue"></div><div class="red"></div></div>
        \\</body></html>
    ;
    const name = "preview-ordered-stacking.pdf";
    defer std.Io.Dir.cwd().deleteFile(std.testing.io, native_preview_root ++ name) catch {};
    defer std.Io.Dir.cwd().deleteFile(std.testing.io, webkit_preview_root ++ name) catch {};
    try renderFastPreview(html, name);
    api.init_zhtml2pdf();
    defer api.deinit_zhtml2pdf();
    try renderWebkitDocument(html, .{ .slug = "ordered-stacking", .html = html, .pages = 1, .margin_mm = 0, .anchors = &.{} }, name);
    for ([_]struct { y: f64, color: [3]u8 }{
        .{ .y = 10, .color = .{ 0, 0, 255 } },
        .{ .y = 50, .color = .{ 0, 0, 255 } },
        .{ .y = 90, .color = .{ 0, 0, 255 } },
        .{ .y = 130, .color = .{ 0, 0, 255 } },
        .{ .y = 170, .color = .{ 0, 0, 255 } },
        .{ .y = 210, .color = .{ 255, 0, 0 } },
    }) |sample| {
        try expectPdfColor(native_preview_root ++ name, 10, sample.y, sample.color);
        try expectPdfColor(webkit_preview_root ++ name, 10 * 320.0 / 300.0, sample.y * 320.0 / 300.0, sample.color);
    }
}

test "grid item absolute descendant stacking matches WebKit" {
    const html =
        \\<!doctype html><html><head><style>@page{size:A4;margin:0}body{margin:0}
        \\.parent{position:relative;z-index:0;width:80pt;height:40pt}
        \\.grid{display:grid;margin-left:20pt;width:40pt;height:40pt;grid-template-columns:40pt;grid-template-rows:40pt}
        \\.item{z-index:2}.red,.blue{position:absolute;width:20pt;height:40pt;top:0;left:0}
        \\.red{z-index:100;background:red}.blue{z-index:1;background:blue}.right{left:auto;right:0}.front{z-index:3}
        \\.anchor{position:relative;z-index:5;margin-left:5pt;width:20pt;height:40pt}.shift{transform:translate(10pt,0)}
        \\</style></head><body>
        \\<div class="parent"><div class="grid"><div class="item"><div class="red"></div></div></div><div class="blue"></div></div>
        \\<div class="parent"><div class="grid"><div class="item"><div class="red right"></div></div></div><div class="blue right"></div></div>
        \\<div class="parent"><div class="grid"><div class="item"><div class="red"></div></div></div><div class="blue front"></div></div>
        \\<div class="parent"><div class="grid"><div class="item"><div class="anchor"><div class="red"></div></div></div></div><div class="blue" style="left:25pt"></div></div>
        \\<div class="parent"><div class="grid"><div class="item shift"><div class="red"></div></div></div><div class="blue" style="left:30pt"></div></div>
        \\<div class="parent"><div class="grid"><div class="item"><div class="red" style="z-index:auto"></div></div></div><div class="blue"></div></div>
        \\<div class="parent"><div class="grid"><div class="item"><div class="red" style="z-index:auto;background:transparent"><div style="position:relative;z-index:100;width:20pt;height:40pt;background:red"></div></div><div class="blue"></div></div></div></div>
        \\<div class="parent"><div class="grid"><div class="item"><div class="blue" style="z-index:auto"><div style="position:relative;z-index:-1;width:20pt;height:40pt;background:red"></div></div></div></div></div>
        \\<div class="parent"><div class="grid"><div class="item"><div class="red" style="z-index:auto;background:transparent"><div class="red"></div></div><div class="blue"></div></div></div></div>
        \\<div class="parent"><div class="grid"><div class="item"><div class="blue" style="z-index:auto;left:20pt"></div><div style="position:relative;width:20pt;height:40pt;background:red"></div></div></div></div>
        \\<div class="parent"><div class="grid"><div class="item"><div class="anchor"><div class="red" style="z-index:auto;background:transparent"><div style="position:relative;z-index:100;width:20pt;height:40pt;background:red"></div></div><div class="blue"></div></div></div></div></div>
        \\<div class="parent"><div class="grid"><div class="item"><div class="red" style="z-index:auto;background:transparent"><div class="red" style="z-index:auto;background:transparent"><div style="position:relative;z-index:100;width:20pt;height:40pt;background:red"></div></div></div><div class="blue"></div></div></div></div>
        \\<div class="parent"><div class="grid"><div class="item"><div style="width:20pt;height:40pt;margin-left:5pt;transform:translate(5pt,0)"><div class="red"></div></div></div></div><div class="blue" style="left:30pt"></div></div>
        \\<div class="parent"><div class="grid"><div class="item"><div style="width:20pt;height:40pt;margin-left:5pt;transform:translate(5pt,0)"><div class="red"></div></div></div></div><div class="blue front" style="left:30pt"></div></div>
        \\<div class="parent"><div class="grid"><div class="item"><div style="width:20pt;height:40pt;margin-left:5pt;transform:translate(5pt,0)"><div class="red"></div></div><div class="blue" style="left:30pt"></div></div></div></div>
        \\<div class="parent"><div class="grid"><div class="item"><div style="position:relative;z-index:2;width:20pt;height:40pt;margin-left:5pt;transform:translate(5pt,0)"><div class="red"></div></div><div class="blue" style="left:30pt"></div></div></div></div>
        \\<div class="parent"><div class="grid"><div class="item"><div style="position:relative;left:10pt;width:20pt;height:40pt"><div style="position:relative;z-index:100;width:20pt;height:40pt;background:red"></div></div><div class="blue" style="left:30pt"></div></div></div></div>
        \\<div class="parent"><div class="grid"><div class="item"><div style="position:relative;left:10pt;width:20pt;height:40pt"><div class="red"></div></div><div class="blue" style="left:30pt"></div></div></div></div>
        \\<div class="parent"><div class="grid"><div class="item"><div style="position:relative;left:10pt;width:20pt;height:40pt;background:blue"><div style="position:relative;z-index:-1;width:20pt;height:40pt;background:red"></div></div></div></div></div>
        \\</body></html>
    ;
    const name = "preview-grid-absolute-stacking.pdf";
    defer std.Io.Dir.cwd().deleteFile(std.testing.io, native_preview_root ++ name) catch {};
    defer std.Io.Dir.cwd().deleteFile(std.testing.io, webkit_preview_root ++ name) catch {};
    try renderFastPreview(html, name);
    api.init_zhtml2pdf();
    defer api.deinit_zhtml2pdf();
    try renderWebkitDocument(html, .{ .slug = "grid-absolute-stacking", .html = html, .pages = 1, .margin_mm = 0, .anchors = &.{} }, name);
    for ([_]struct { x: f64, y: f64, color: [3]u8 }{
        .{ .x = 10, .y = 10, .color = .{ 255, 0, 0 } },
        .{ .x = 70, .y = 50, .color = .{ 255, 0, 0 } },
        .{ .x = 10, .y = 90, .color = .{ 0, 0, 255 } },
        .{ .x = 30, .y = 130, .color = .{ 255, 0, 0 } },
        .{ .x = 35, .y = 170, .color = .{ 255, 0, 0 } },
        .{ .x = 10, .y = 210, .color = .{ 255, 0, 0 } },
        .{ .x = 10, .y = 250, .color = .{ 255, 0, 0 } },
        .{ .x = 10, .y = 290, .color = .{ 0, 0, 255 } },
        .{ .x = 10, .y = 330, .color = .{ 255, 0, 0 } },
        .{ .x = 25, .y = 370, .color = .{ 255, 0, 0 } },
        .{ .x = 30, .y = 410, .color = .{ 255, 0, 0 } },
        .{ .x = 10, .y = 450, .color = .{ 255, 0, 0 } },
        .{ .x = 35, .y = 490, .color = .{ 255, 0, 0 } },
        .{ .x = 35, .y = 530, .color = .{ 0, 0, 255 } },
        .{ .x = 35, .y = 570, .color = .{ 0, 0, 255 } },
        .{ .x = 35, .y = 610, .color = .{ 255, 0, 0 } },
        .{ .x = 35, .y = 650, .color = .{ 255, 0, 0 } },
        .{ .x = 35, .y = 690, .color = .{ 255, 0, 0 } },
        .{ .x = 35, .y = 730, .color = .{ 0, 0, 255 } },
    }) |sample| {
        try expectPdfColor(native_preview_root ++ name, sample.x, sample.y, sample.color);
        try expectPdfColor(webkit_preview_root ++ name, sample.x * 320 / 300, sample.y * 320 / 300, sample.color);
    }
}

test "paint compatibility compares 3d transform origin with WebKit" {
    const html =
        \\<!doctype html><html><head><style>@page{size:A4;margin:0}body{margin:0}
        \\div{margin-left:40pt;width:40pt;height:40pt;background:red;transform-origin:top left 20pt;transform:rotateY(60deg)}
        \\</style></head><body><div></div></body></html>
    ;
    const name = "preview-3d-origin.pdf";
    defer std.Io.Dir.cwd().deleteFile(std.testing.io, native_preview_root ++ name) catch {};
    defer std.Io.Dir.cwd().deleteFile(std.testing.io, webkit_preview_root ++ name) catch {};
    try renderFastPreview(html, name);
    api.init_zhtml2pdf();
    defer api.deinit_zhtml2pdf();
    try renderWebkitDocument(html, .{ .slug = "3d-origin", .html = html, .pages = 1, .margin_mm = 0, .anchors = &.{} }, name);
    const samples = [_]struct { x: f64, y: f64, color: [3]u8 }{
        .{ .x = 30, .y = 10, .color = .{ 255, 0, 0 } },
        .{ .x = 15, .y = 10, .color = .{ 255, 255, 255 } },
        .{ .x = 50, .y = 10, .color = .{ 255, 255, 255 } },
    };
    for (samples) |sample| {
        try expectPdfColor(native_preview_root ++ name, sample.x, sample.y, sample.color);
        try expectPdfColor(webkit_preview_root ++ name, sample.x * 320 / 300, sample.y * 320 / 300, sample.color);
    }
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

comptime {
    _ = @import("compat_styles.zig");
}
