const std = @import("std");
const build_options = @import("build_options");
const embedded_worker = @import("embedded_worker");
const base64 = @import("base64.zig");
pub const file_io = @import("file_io.zig");
pub const images = @import("images.zig");
pub const barcodes = @import("barcodes.zig");
const temporary = @import("temporary.zig");
const loom = @import("loom/loom.zig");
const webkit = @import("webkit.zig");
const metadata = @import("metadata.zig");
pub const fast_options = @import("stencil.zig");
pub const FastRendererOptions = fast_options.Options;
pub const PdfFeatures = fast_options.PdfFeatures;
pub const PdfFeaturesV1 = fast_options.PdfFeaturesV1;
pub const maestro = @import("maestro.zig");
pub const production = maestro;
pub const RenderPolicy = maestro.Policy;
pub const RenderStatus = maestro.Status;
pub const RenderResult = maestro.Result;
pub const LocalStylesheet = extern struct {
    name: ?[*:0]const u8,
    css: ?[*]const u8,
    css_size: usize,
};
pub const Resource = extern struct {
    name: ?[*:0]const u8,
    media_type: ?[*:0]const u8,
    bytes: ?[*]const u8,
    byte_size: usize,
};
pub const RenderTask = struct {
    cancelled: std.atomic.Value(bool) = .init(false),
    in_use: std.atomic.Value(bool) = .init(false),
};

pub export fn zhtml2pdf_render_policy_init(policy: ?*RenderPolicy, size: usize) callconv(.c) RenderStatus {
    if (policy == null or size != @sizeOf(RenderPolicy)) return .invalid_request;
    policy.?.* = .{};
    return .ok;
}

pub export fn zhtml2pdf_task_create() callconv(.c) ?*RenderTask {
    const task = std.heap.page_allocator.create(RenderTask) catch |err| {
        std.log.err("zhtml2pdf: task allocation failed: {s}", .{@errorName(err)});
        return null;
    };
    task.* = .{};
    return task;
}

pub export fn zhtml2pdf_task_cancel(task: ?*RenderTask) callconv(.c) RenderStatus {
    const value = task orelse return .invalid_request;
    value.cancelled.store(true, .release);
    return .ok;
}

pub export fn zhtml2pdf_task_free(task: ?*RenderTask) callconv(.c) RenderStatus {
    const value = task orelse return .invalid_request;
    if (value.in_use.load(.acquire)) return .busy;
    std.heap.page_allocator.destroy(value);
    return .ok;
}

pub export fn zhtml2pdf_render(
    task: ?*RenderTask,
    html: ?[*]const u8,
    html_size: usize,
    options: ?*const FastRendererOptions,
    features: ?*const PdfFeatures,
    policy: ?*const RenderPolicy,
    output: ?*?*RenderResult,
) callconv(.c) RenderStatus {
    return renderWithResources(task, html, html_size, &.{}, &.{}, options, features, policy, output);
}

pub export fn zhtml2pdf_preflight(
    task: ?*RenderTask,
    html: ?[*]const u8,
    html_size: usize,
    options: ?*const FastRendererOptions,
    features: ?*const PdfFeatures,
    policy: ?*const RenderPolicy,
    output: ?*?*RenderResult,
) callconv(.c) RenderStatus {
    return preflightWithResources(task, html, html_size, &.{}, &.{}, options, features, policy, output);
}

pub export fn zhtml2pdf_render_with_stylesheets(
    task: ?*RenderTask,
    html: ?[*]const u8,
    html_size: usize,
    sheets: ?[*]const LocalStylesheet,
    sheet_count: usize,
    options: ?*const FastRendererOptions,
    features: ?*const PdfFeatures,
    policy: ?*const RenderPolicy,
    output: ?*?*RenderResult,
) callconv(.c) RenderStatus {
    if (sheet_count > 256 or (sheet_count != 0 and sheets == null)) {
        if (output) |destination| destination.* = null;
        return .invalid_request;
    }
    var resources: [256]maestro.Stylesheet = undefined;
    for (0..sheet_count) |i| {
        const sheet = sheets.?[i];
        const name = sheet.name orelse {
            if (output) |destination| destination.* = null;
            return .invalid_request;
        };
        if (sheet.css_size > 16 * 1024 * 1024 or (sheet.css == null and sheet.css_size != 0)) {
            if (output) |destination| destination.* = null;
            return .invalid_request;
        }
        resources[i] = .{ .name = std.mem.span(name), .css = if (sheet.css) |css| css[0..sheet.css_size] else "" };
    }
    return renderWithResources(task, html, html_size, resources[0..sheet_count], &.{}, options, features, policy, output);
}

pub export fn zhtml2pdf_render_with_resources(
    task: ?*RenderTask,
    html: ?[*]const u8,
    html_size: usize,
    sheets: ?[*]const LocalStylesheet,
    sheet_count: usize,
    resources: ?[*]const Resource,
    resource_count: usize,
    options: ?*const FastRendererOptions,
    features: ?*const PdfFeatures,
    policy: ?*const RenderPolicy,
    output: ?*?*RenderResult,
) callconv(.c) RenderStatus {
    if (sheet_count > 256 or resource_count > 256 or
        (sheet_count != 0 and sheets == null) or (resource_count != 0 and resources == null))
    {
        if (output) |destination| destination.* = null;
        return .invalid_request;
    }
    var native_sheets: [256]maestro.Stylesheet = undefined;
    for (0..sheet_count) |i| {
        const sheet = sheets.?[i];
        const name = sheet.name orelse {
            if (output) |destination| destination.* = null;
            return .invalid_request;
        };
        if (sheet.css_size > 16 * 1024 * 1024 or (sheet.css == null and sheet.css_size != 0)) {
            if (output) |destination| destination.* = null;
            return .invalid_request;
        }
        native_sheets[i] = .{ .name = std.mem.span(name), .css = if (sheet.css) |css| css[0..sheet.css_size] else "" };
    }
    var native_resources: [256]maestro.Resource = undefined;
    for (0..resource_count) |i| {
        const resource = resources.?[i];
        const name = resource.name orelse {
            if (output) |destination| destination.* = null;
            return .invalid_request;
        };
        const media_type = resource.media_type orelse {
            if (output) |destination| destination.* = null;
            return .invalid_request;
        };
        if (resource.bytes == null and resource.byte_size != 0) {
            if (output) |destination| destination.* = null;
            return .invalid_request;
        }
        native_resources[i] = .{
            .name = std.mem.span(name),
            .media_type = std.mem.span(media_type),
            .bytes = if (resource.bytes) |bytes| bytes[0..resource.byte_size] else "",
        };
    }
    return renderWithResources(task, html, html_size, native_sheets[0..sheet_count], native_resources[0..resource_count], options, features, policy, output);
}

pub export fn zhtml2pdf_preflight_with_resources(
    task: ?*RenderTask,
    html: ?[*]const u8,
    html_size: usize,
    sheets: ?[*]const LocalStylesheet,
    sheet_count: usize,
    resources: ?[*]const Resource,
    resource_count: usize,
    options: ?*const FastRendererOptions,
    features: ?*const PdfFeatures,
    policy: ?*const RenderPolicy,
    output: ?*?*RenderResult,
) callconv(.c) RenderStatus {
    if (sheet_count > 256 or resource_count > 256 or
        (sheet_count != 0 and sheets == null) or (resource_count != 0 and resources == null))
    {
        if (output) |destination| destination.* = null;
        return .invalid_request;
    }
    var native_sheets: [256]maestro.Stylesheet = undefined;
    for (0..sheet_count) |i| {
        const sheet = sheets.?[i];
        const name = sheet.name orelse return .invalid_request;
        if (sheet.css_size > 16 * 1024 * 1024 or (sheet.css == null and sheet.css_size != 0)) return .invalid_request;
        native_sheets[i] = .{ .name = std.mem.span(name), .css = if (sheet.css) |css| css[0..sheet.css_size] else "" };
    }
    var native_resources: [256]maestro.Resource = undefined;
    for (0..resource_count) |i| {
        const resource = resources.?[i];
        const name = resource.name orelse return .invalid_request;
        const media_type = resource.media_type orelse return .invalid_request;
        if (resource.bytes == null and resource.byte_size != 0) return .invalid_request;
        native_resources[i] = .{
            .name = std.mem.span(name),
            .media_type = std.mem.span(media_type),
            .bytes = if (resource.bytes) |bytes| bytes[0..resource.byte_size] else "",
        };
    }
    return preflightWithResources(task, html, html_size, native_sheets[0..sheet_count], native_resources[0..resource_count], options, features, policy, output);
}

fn renderWithResources(
    task: ?*RenderTask,
    html: ?[*]const u8,
    html_size: usize,
    stylesheets: []const maestro.Stylesheet,
    resources: []const maestro.Resource,
    options: ?*const FastRendererOptions,
    features: ?*const PdfFeatures,
    policy: ?*const RenderPolicy,
    output: ?*?*RenderResult,
) RenderStatus {
    return executeWithResources(false, task, html, html_size, stylesheets, resources, options, features, policy, output);
}

fn preflightWithResources(
    task: ?*RenderTask,
    html: ?[*]const u8,
    html_size: usize,
    stylesheets: []const maestro.Stylesheet,
    resources: []const maestro.Resource,
    options: ?*const FastRendererOptions,
    features: ?*const PdfFeatures,
    policy: ?*const RenderPolicy,
    output: ?*?*RenderResult,
) RenderStatus {
    return executeWithResources(true, task, html, html_size, stylesheets, resources, options, features, policy, output);
}

fn executeWithResources(
    preflight_only: bool,
    task: ?*RenderTask,
    html: ?[*]const u8,
    html_size: usize,
    stylesheets: []const maestro.Stylesheet,
    resources: []const maestro.Resource,
    options: ?*const FastRendererOptions,
    features: ?*const PdfFeatures,
    policy: ?*const RenderPolicy,
    output: ?*?*RenderResult,
) RenderStatus {
    const destination = output orelse return .invalid_request;
    destination.* = null;
    if (html == null or html_size == 0 or html_size >= 32 * 1024 * 1024) return .invalid_request;
    if (options) |value| {
        if (value.struct_size != @sizeOf(FastRendererOptions) or value.abi_version != 1) return .invalid_request;
    }
    if (features) |value| {
        _ = fast_options.normalizePdfFeatures(value) catch return .invalid_request;
    }
    if (policy) |value| {
        if (value.struct_size != @sizeOf(RenderPolicy) or value.abi_version != 1) return .invalid_request;
    }
    if (task) |value| {
        if (value.in_use.swap(true, .acq_rel)) return .busy;
    }
    defer if (task) |value| value.in_use.store(false, .release);
    const native_options: FastRendererOptions = if (options) |value| value.* else .{};
    const native_features: PdfFeatures = if (features) |value| fast_options.normalizePdfFeatures(value) catch unreachable else .{};
    const native_policy: RenderPolicy = if (policy) |value| value.* else .{};
    const cancellation = if (task) |value| &value.cancelled else null;
    const result = (if (preflight_only)
        maestro.preflight(html.?[0..html_size], stylesheets, resources, native_options, native_features, native_policy, cancellation, embedded_worker.bytes)
    else
        maestro.render(html.?[0..html_size], stylesheets, resources, native_options, native_features, native_policy, cancellation, embedded_worker.bytes)) catch |err| {
        std.log.warn("zhtml2pdf: supervised rendering failed: {s}", .{@errorName(err)});
        return switch (err) {
            error.InvalidRendererOptions => .invalid_request,
            error.ResourceLimit => .resource_limit,
            else => .internal_error,
        };
    };
    destination.* = result;
    return result.status;
}

pub export fn zhtml2pdf_result_pdf(result: ?*const RenderResult) callconv(.c) ?[*]const u8 {
    const value = result orelse return null;
    return if (value.status == .ok and value.pdf.len != 0) value.pdf.ptr else null;
}

pub export fn zhtml2pdf_result_pdf_size(result: ?*const RenderResult) callconv(.c) usize {
    return if (result) |value| value.pdf.len else 0;
}

pub export fn zhtml2pdf_result_message(result: ?*const RenderResult) callconv(.c) ?[*:0]const u8 {
    return if (result) |value| value.message.ptr else null;
}

pub export fn zhtml2pdf_preflight_json(result: ?*const RenderResult) callconv(.c) ?[*:0]const u8 {
    const value = result orelse return null;
    return if (value.message.len != 0 and value.message[0] == '{') value.message.ptr else null;
}

pub export fn zhtml2pdf_result_duration_ms(result: ?*const RenderResult) callconv(.c) u64 {
    return if (result) |value| value.duration_ms else 0;
}

pub export fn zhtml2pdf_result_peak_rss(result: ?*const RenderResult) callconv(.c) usize {
    return if (result) |value| value.peak_rss_bytes else 0;
}

pub export fn zhtml2pdf_result_free(result: ?*RenderResult) callconv(.c) void {
    if (result) |value| value.deinit();
}

pub export fn zhtml2pdf_worker_stats(output: ?*maestro.Stats, size: usize) callconv(.c) RenderStatus {
    if (output == null or size != @sizeOf(maestro.Stats)) return .invalid_request;
    output.?.* = maestro.stats();
    return .ok;
}

var conversion_lock: std.atomic.Value(bool) = .init(false);
var result_reserved: std.atomic.Value(bool) = .init(false);
var pdf_content: ?[]u8 = null;
var cancellation_epoch: std.atomic.Value(u64) = .init(0);
var active_conversion: std.atomic.Value(bool) = .init(false);
var conversion_timeout_ms: std.atomic.Value(u32) = .init(60_000);

pub fn init_zhtml2pdf() callconv(.c) void {
    lockConversion();
    defer unlockConversion();
    webkit.init();
}

pub fn deinit_zhtml2pdf() callconv(.c) void {
    zhtml2pdf_base64_content_free();
    lockConversion();
    defer unlockConversion();
    webkit.deinit();
}

pub fn init_loop_zhtml2pdf() callconv(.c) void {
    lockConversion();
    defer unlockConversion();
    webkit.initLoop();
}

pub fn deinit_loop_zhtml2pdf() callconv(.c) void {
    zhtml2pdf_base64_content_free();
    lockConversion();
    defer unlockConversion();
    webkit.deinitLoop();
}

pub fn zhtml2pdf(
    input: ?[*:0]const u8,
    settings_ini: ?[*:0]const u8,
    css_override: ?[*:0]const u8,
) callconv(.c) void {
    if (input == null) {
        std.log.err("zhtml2pdf: input cannot be null", .{});
        return;
    }
    if (!temporary.isSupportedUri(std.mem.span(input.?))) {
        std.log.warn("zhtml2pdf: unsupported input URI scheme", .{});
        return;
    }

    lockConversion();
    const conversion_epoch = cancellation_epoch.load(.acquire);
    active_conversion.store(true, .release);
    var keep_lock = false;
    defer {
        active_conversion.store(false, .release);
        if (!keep_lock) unlockConversion();
    }

    clearPdfContent();
    const output = temporary.TemporaryPdf.init(std.heap.page_allocator) catch |err| {
        std.log.err("zhtml2pdf: unable to create temporary PDF: {s}", .{@errorName(err)});
        return;
    };
    defer output.cleanup();

    if (!webkit.renderFileToPdf(.{
        .input = input.?,
        .settings_ini = settings_ini,
        .css_override = css_override,
        .output_uri = output.uri.ptr,
    }, .{
        .epoch = &cancellation_epoch,
        .expected_epoch = conversion_epoch,
        .timeout_ms = &conversion_timeout_ms,
    })) return;
    keep_lock = readPdf(output.path, .{});
}

pub fn renderTrustedForTesting(
    input: ?[*:0]const u8,
    css_override: ?[*:0]const u8,
) callconv(.c) void {
    if (!@import("builtin").is_test) @compileError("Direct native rendering is test-only; use zhtml2pdf_render");
    const options: FastRendererOptions = .{ .css_override = css_override };
    renderTrustedWithOptionsForTesting(input, &options);
}

pub export fn zhtml2pdf_pdf_options_init(options: ?*FastRendererOptions) callconv(.c) void {
    const value = options orelse {
        std.log.warn("zhtml2pdf-fast: options cannot be null", .{});
        return;
    };
    value.* = .{};
}

pub fn renderTrustedWithOptionsForTesting(
    input: ?[*:0]const u8,
    options: ?*const FastRendererOptions,
) callconv(.c) void {
    renderTrustedWithPdfFeaturesForTesting(input, options, null);
}

pub export fn zhtml2pdf_pdf_features_init(features: ?*PdfFeatures, struct_size: usize) callconv(.c) void {
    const value = features orelse {
        std.log.warn("zhtml2pdf-fast: PDF features cannot be null", .{});
        return;
    };
    if (struct_size == @sizeOf(fast_options.PdfFeaturesV1)) {
        const legacy: *fast_options.PdfFeaturesV1 = @ptrCast(value);
        legacy.* = .{};
        return;
    }
    if (struct_size != @sizeOf(PdfFeatures)) {
        std.log.warn("zhtml2pdf-fast: incompatible PDF features size", .{});
        return;
    }
    value.* = .{};
}

pub fn renderTrustedWithPdfFeaturesForTesting(
    input: ?[*:0]const u8,
    options: ?*const FastRendererOptions,
    features: ?*const PdfFeatures,
) callconv(.c) void {
    if (!@import("builtin").is_test) @compileError("Direct native rendering is test-only; use zhtml2pdf_render");
    if (input == null) {
        std.log.warn("zhtml2pdf-fast: input cannot be null", .{});
        return;
    }
    if (!temporary.isSupportedUri(std.mem.span(input.?))) {
        std.log.warn("zhtml2pdf-fast: unsupported input URI scheme", .{});
        return;
    }
    if (options) |value| {
        if (value.struct_size != @sizeOf(FastRendererOptions) or value.abi_version != 1) {
            std.log.warn("zhtml2pdf-fast: incompatible options size or ABI version", .{});
            return;
        }
    }
    const settings: FastRendererOptions = if (options) |value| value.* else .{};
    if (features) |value| {
        _ = fast_options.normalizePdfFeatures(value) catch {
            std.log.warn("zhtml2pdf-fast: incompatible PDF features size or ABI version", .{});
            return;
        };
    }
    const pdf_features: PdfFeatures = if (features) |value| fast_options.normalizePdfFeatures(value) catch |err| {
        std.log.warn("zhtml2pdf-fast: rejected PDF features: {s}", .{@errorName(err)});
        return;
    } else .{};
    pdf_features.validate(settings.pdf_version) catch |err| {
        std.log.warn("zhtml2pdf-fast: rejected PDF features: {s}", .{@errorName(err)});
        return;
    };

    lockConversion();
    const conversion_epoch = cancellation_epoch.load(.acquire);
    active_conversion.store(true, .release);
    var keep_lock = false;
    defer {
        active_conversion.store(false, .release);
        if (!keep_lock) unlockConversion();
    }

    clearPdfContent();
    const output = temporary.TemporaryPdf.init(std.heap.page_allocator) catch |err| {
        std.log.err("zhtml2pdf-fast: unable to create temporary PDF: {s}", .{@errorName(err)});
        return;
    };
    defer output.cleanup();

    if (isCancelled(conversion_epoch)) return;
    const diagnostics = loom.renderFileToPdfWithPolicyAndConformance(
        input.?,
        settings,
        output.path,
        null,
        &.{},
        &.{},
        pdf_features.conformance,
    ) catch |err| {
        switch (err) {
            error.InvalidFileUri,
            error.NonLocalFileUri,
            error.FileNotFound,
            error.StreamTooLong,
            error.HtmlParseFailed,
            error.EmptyHtmlDocument,
            error.InvalidCssGeometry,
            error.InvalidPageGeometry,
            error.InvalidImageSource,
            error.InvalidImageDimensions,
            error.ImageDecodeFailed,
            error.ImageTooLarge,
            error.MissingImageAlternativeText,
            error.UnsupportedArtifactNavigation,
            error.UnsupportedPdfUaListStacking,
            error.UnsupportedPdfUaTableHeaders,
            error.UnsupportedPdfUaInsideList,
            error.UnsupportedPdfUaOpacity,
            error.UnsupportedPdfUaFigure,
            error.UnsupportedPdfUaLabelledBy,
            error.UnsupportedPdfUaSvgTitle,
            error.ImageOutsideDocumentDirectory,
            error.InvalidTableSpan,
            error.TableSpanTooTall,
            error.InvalidRendererOptions,
            error.InvalidFormField,
            => std.log.warn("zhtml2pdf-fast: rejected input: {s}", .{@errorName(err)}),
            else => std.log.err("zhtml2pdf-fast: unable to render PDF: {s}", .{@errorName(err)}),
        }
        return;
    };
    defer diagnostics.deinit();
    if (isCancelled(conversion_epoch)) return;
    var write_options = settings.pdfWriteOptions();
    write_options.features = pdf_features;
    write_options.language = diagnostics.language[0..diagnostics.language_len];
    write_options.form_fields = diagnostics.form_fields;
    if (pdf_features.conformance == .pdfua_1 or pdf_features.conformance == .pdfa_2b_pdfua_1) {
        write_options.image_alternatives = diagnostics.image_alternatives;
        write_options.table_cell_spans = diagnostics.table_cell_spans;
        keep_lock = readPdf(output.path, write_options);
        return;
    }
    keep_lock = readPdf(output.path, write_options);
}

pub fn zhtml2pdf_cancel() callconv(.c) void {
    _ = cancellation_epoch.fetchAdd(1, .acq_rel);
    webkit.wakeup();
}

pub fn zhtml2pdf_is_converting() callconv(.c) c_int {
    return if (active_conversion.load(.acquire)) 1 else 0;
}

pub fn zhtml2pdf_set_timeout_ms(timeout_ms: u32) callconv(.c) void {
    conversion_timeout_ms.store(@max(1, @min(timeout_ms, 3_600_000)), .release);
}

pub fn zhtml2pdf_base64_content() callconv(.c) ?[*]u8 {
    if (!result_reserved.load(.acquire)) return null;
    return if (pdf_content) |content| content.ptr else null;
}

pub fn zhtml2pdf_base64_content_size() callconv(.c) c_int {
    if (!result_reserved.load(.acquire)) return 0;
    if (pdf_content) |content| {
        if (content.len > std.math.maxInt(c_int)) return 0;
        return @intCast(content.len);
    }
    return 0;
}

pub fn zhtml2pdf_base64_content_free() callconv(.c) void {
    if (result_reserved.swap(false, .acq_rel)) {
        clearPdfContent();
        unlockConversion();
    } else clearPdfContent();
}

fn clearPdfContent() void {
    if (pdf_content) |content| {
        std.heap.page_allocator.free(content);
        pdf_content = null;
    }
}

fn readPdf(path: []const u8, options: fast_options.PdfWriteOptions) bool {
    const raw = file_io.readFileAlloc(std.heap.page_allocator, path, 1 << 30) catch |err| {
        std.log.err("zhtml2pdf: unable to read generated PDF: {s}", .{@errorName(err)});
        return false;
    };
    defer std.heap.page_allocator.free(raw);
    const pdf = metadata.finalize(std.heap.page_allocator, raw, options, null) catch |err| {
        if (err == error.PdfXDatesRequired or err == error.PdfXColorWorkflowUnavailable)
            std.log.warn("zhtml2pdf: rejected PDF options: {s}", .{@errorName(err)})
        else
            std.log.err("zhtml2pdf: unable to finalize PDF: {s}", .{@errorName(err)});
        return false;
    };
    defer std.heap.page_allocator.free(pdf);
    const encoded = std.heap.page_allocator.alloc(u8, base64.encodedLen(pdf.len)) catch |err| {
        std.log.err("zhtml2pdf: unable to allocate Base64 output: {s}", .{@errorName(err)});
        return false;
    };
    _ = base64.encode(pdf, encoded);
    clearPdfContent();
    pdf_content = encoded;
    result_reserved.store(true, .release);
    return true;
}

fn lockConversion() void {
    while (conversion_lock.cmpxchgWeak(false, true, .acquire, .monotonic) != null) {
        std.Thread.yield() catch {};
    }
}

fn isCancelled(expected_epoch: u64) bool {
    return cancellation_epoch.load(.acquire) != expected_epoch;
}

fn unlockConversion() void {
    conversion_lock.store(false, .release);
}

comptime {
    if (build_options.webkit) {
        @export(&init_zhtml2pdf, .{ .name = "init_zhtml2pdf" });
        @export(&deinit_zhtml2pdf, .{ .name = "deinit_zhtml2pdf" });
        @export(&init_loop_zhtml2pdf, .{ .name = "init_loop_zhtml2pdf" });
        @export(&deinit_loop_zhtml2pdf, .{ .name = "deinit_loop_zhtml2pdf" });
        @export(&zhtml2pdf, .{ .name = "zhtml2pdf" });
        @export(&zhtml2pdf_cancel, .{ .name = "zhtml2pdf_cancel" });
        @export(&zhtml2pdf_is_converting, .{ .name = "zhtml2pdf_is_converting" });
        @export(&zhtml2pdf_set_timeout_ms, .{ .name = "zhtml2pdf_set_timeout_ms" });
        @export(&zhtml2pdf_base64_content, .{ .name = "zhtml2pdf_base64_content" });
        @export(&zhtml2pdf_base64_content_size, .{ .name = "zhtml2pdf_base64_content_size" });
        @export(&zhtml2pdf_base64_content_free, .{ .name = "zhtml2pdf_base64_content_free" });
    }
}
