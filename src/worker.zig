const std = @import("std");
const c = @import("c");
const maestro = @import("maestro.zig");
const stencil = @import("stencil.zig");
const loom = @import("loom/loom.zig");
const metadata = @import("metadata.zig");
const file_io = @import("file_io.zig");
const sentinel = @import("sentinel.zig");
const preflight = @import("preflight.zig");

pub const std_options: std.Options = .{ .logFn = captureLog };
var log_buffer: [4096]u8 = @splat(0);
var log_length: usize = 0;
var log_lock: std.atomic.Value(bool) = .init(false);

fn captureLog(comptime _: std.log.Level, comptime _: @EnumLiteral(), comptime format: []const u8, args: anytype) void {
    while (log_lock.swap(true, .acquire)) std.atomic.spinLoopHint();
    defer log_lock.store(false, .release);
    const line = std.fmt.bufPrint(log_buffer[log_length..], format, args) catch {
        const marker = "diagnostics truncated";
        @memcpy(log_buffer[log_buffer.len - marker.len ..], marker);
        log_length = log_buffer.len;
        return;
    };
    log_length += line.len;
    if (log_length < log_buffer.len) {
        log_buffer[log_length] = '\n';
        log_length += 1;
    }
}

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len != 2) return error.InvalidWorkerArguments;

    try report(init.arena.allocator(), args[1]);
}

pub fn report(allocator: std.mem.Allocator, directory: [:0]const u8) !void {
    const report_path = try std.fs.path.joinZ(allocator, &.{ directory, "report.json" });
    const outcome = run(allocator, directory, true) catch |err| blk: {
        const status: maestro.Status = switch (err) {
            error.SandboxUnavailable => .sandbox_unavailable,
            error.ResourceLimit, error.ImageTooLarge, error.StreamTooLong, error.OutOfMemory => .resource_limit,
            error.UnsupportedCss, error.UnsupportedArtifactNavigation, error.UnsupportedPdfUaListStacking, error.UnsupportedPdfUaTableHeaders, error.UnsupportedPdfUaInsideList, error.UnsupportedPdfUaOpacity, error.UnsupportedPdfUaFigure, error.UnsupportedPdfUaLabelledBy, error.UnsupportedPdfUaSvgTitle, error.PdfXColorWorkflowUnavailable, error.InvalidCssSyntax, error.MissingGlyphs, error.MissingBarcodeAlternativeText => .unsupported,
            error.InvalidRendererOptions, error.PdfXDatesRequired, error.InvalidBarcodeOptions, error.InvalidBarcodeData, error.MissingBarcodeData, error.InvalidFormField => .invalid_request,
            error.BarcodeAllocationFailed => .resource_limit,
            else => .render_failed,
        };
        const issue: preflight.Issue = .{
            .code = switch (err) {
                error.InvalidFormField => .missing_form_name,
                error.PdfUaStructureMissing, error.MissingImageAlternativeText => .missing_structure_tree,
                error.PdfOutputIntentMissing => .missing_output_intent,
                error.PdfPageBoxInvalid => .invalid_page_box,
                error.PdfXDatesRequired => .pdfx_dates_required,
                error.PdfXColorWorkflowUnavailable => .pdfx_color_workflow_unavailable,
                error.UnsupportedPdfUaLabelledBy => .unsupported_image_label_reference,
                error.UnsupportedPdfUaSvgTitle => .unsupported_svg_title,
                else => .unsupported_pdf_version,
            },
            .severity = .@"error",
        };
        const marker = try std.fs.path.joinZ(allocator, &.{ directory, "preflight.json" });
        defer allocator.free(marker);
        const is_preflight = if (file_io.readFileAlloc(allocator, marker, 2)) |value| marker_blk: {
            allocator.free(value);
            break :marker_blk true;
        } else |_| false;
        const message = if (is_preflight) report_blk: {
            const public_issue = try preflight.publicIssue(allocator, issue);
            break :report_blk try preflight.publicReportJson(
                allocator,
                false,
                @tagName(status),
                0,
                0,
                0,
                0,
                &.{public_issue},
            );
        } else try std.fmt.allocPrint(allocator, "{s}: {s}", .{
            @errorName(err),
            log_buffer[0..log_length],
        });
        break :blk maestro.Report{
            .status = status,
            .message = message,
        };
    };

    const json = try std.json.Stringify.valueAlloc(allocator, outcome, .{});
    file_io.writeFileAbsolute(report_path, json) catch |err| {
        const name = @errorName(err);
        _ = c.write(2, name.ptr, @intCast(name.len));
        _ = c.write(2, "\n", 1);
        return err;
    };
}

pub fn run(allocator: std.mem.Allocator, directory: [:0]const u8, enforce_isolation: bool) !maestro.Report {
    if (enforce_isolation) {
        if (sentinel.prepareWorkerHandles() != 0) return error.SandboxUnavailable;
        if (sentinel.zhtml2pdf_worker_limits(
            8 * 1024 * 1024 * 1024,
            256 * 1024 * 1024,
            3600,
        ) != 0) return error.ResourceLimit;
    }
    const request_path = try std.fs.path.joinZ(allocator, &.{ directory, "request.json" });
    const bytes = try file_io.readFileAlloc(allocator, request_path, 192 * 1024 * 1024);
    try file_io.deleteFileAbsolute(request_path);

    const parsed = try std.json.parseFromSlice(maestro.Wire, allocator, bytes, .{ .allocate = .alloc_always });
    const request = parsed.value;
    if (request.preflight) {
        const marker = try std.fs.path.joinZ(allocator, &.{ directory, "preflight.json" });
        try file_io.writeFileAbsolute(marker, "1");
    }

    var options = try maestro.decode(stencil.Options, allocator, request.options);
    const features = try maestro.decode(stencil.PdfFeatures, allocator, request.features);
    const policy = try maestro.decode(maestro.Policy, allocator, request.policy);
    try options.validate();
    try features.validate(options.pdf_version);
    try policy.validate();
    if (request.html.len == 0 or request.html.len >= options.max_input_bytes) return error.InvalidRendererOptions;
    if (request.resources.len > 256) return error.InvalidRendererOptions;

    const resources = try allocator.alloc(maestro.Resource, request.resources.len);
    for (request.resources, 0..) |resource, index| {
        if (resource.base64.len > 128 * 1024 * 1024) return error.InvalidRendererOptions;

        const decoded_size = std.base64.standard.Decoder.calcSizeForSlice(resource.base64) catch return error.InvalidRendererOptions;
        const decoded = try allocator.alloc(u8, decoded_size);

        std.base64.standard.Decoder.decode(decoded, resource.base64) catch return error.InvalidRendererOptions;
        resources[index] = .{
            .name = resource.name,
            .media_type = resource.media_type,
            .bytes = decoded,
        };
    }

    try maestro.validateResources(allocator, resources, options);
    if (enforce_isolation and sentinel.zhtml2pdf_worker_limits(policy.max_memory_bytes, policy.max_output_bytes, (policy.timeout_ms + 999) / 1000 + 1) != 0)
        return error.ResourceLimit;
    if (enforce_isolation and (c.geteuid() == 0 or sentinel.zhtml2pdf_worker_isolate(directory.ptr) != 0))
        return error.SandboxUnavailable;

    var feature_options = options.pdfWriteOptions();
    feature_options.features = features;
    try preflight.validateFeatures(feature_options);

    // The snapshot has no caller-controlled filesystem resources.
    options.allow_local_images = 0;
    const input_path = try std.fs.path.joinZ(allocator, &.{ directory, "input.html" });
    try file_io.writeFileAbsolute(input_path, request.html);

    const uri = c.g_filename_to_uri(input_path.ptr, null, null) orelse return error.InvalidFileUri;
    defer c.g_free(uri);
    const raw_path = try std.fs.path.joinZ(allocator, &.{ directory, "raw.pdf" });
    const diagnostics = try loom.renderFileToPdfWithPolicyAndConformance(uri, options, raw_path, policy, request.stylesheets, resources, features.conformance);

    defer diagnostics.deinit();
    const raw = try file_io.readFileAlloc(allocator, raw_path, policy.max_output_bytes + 1);
    var write_options = options.pdfWriteOptions();
    write_options.features = features;
    write_options.language = diagnostics.language[0..diagnostics.language_len];
    write_options.image_alternatives = diagnostics.image_alternatives;
    write_options.table_cell_spans = diagnostics.table_cell_spans;
    write_options.form_fields = diagnostics.form_fields;

    var metadata_warnings: metadata.Warnings = .{};
    const pdf = try metadata.finalize(allocator, raw, write_options, &metadata_warnings);
    if (pdf.len > policy.max_output_bytes) return error.ResourceLimit;

    if (!request.preflight) {
        const output = try std.fs.path.joinZ(allocator, &.{ directory, "output.pdf" });
        try file_io.writeFileAbsolute(output, pdf);
    }

    const warning_detail = if (metadata_warnings.count != 0)
        try std.fmt.allocPrint(allocator, "PDF finalizer reported {d} warning(s); first: {s}{s}", .{
            metadata_warnings.count,
            if (metadata_warnings.first_len != 0) metadata_warnings.first[0..metadata_warnings.first_len] else "not available",
            if (metadata_warnings.first_truncated) " (truncated)" else "",
        })
    else
        null;
    const diagnostic_message = if (request.preflight) blk: {
        var warning_issue: [1]preflight.PublicIssue = undefined;
        const issues: []const preflight.PublicIssue = if (warning_detail) |detail| issues_blk: {
            warning_issue[0] = .{
                .code = @tagName(preflight.Code.pdf_metadata_warning),
                .severity = "warning",
                .message = detail,
            };
            break :issues_blk &warning_issue;
        } else &.{};
        break :blk try preflight.publicReportJson(
            allocator,
            true,
            @tagName(maestro.Status.ok),
            diagnostics.pages,
            diagnostics.unsupported_css,
            diagnostics.missing_glyphs,
            diagnostics.form_fields.len,
            issues,
        );
    } else blk: {
        const metrics = try std.fmt.allocPrint(
            allocator,
            "pages={d}; form_fields={d}; unsupported_css={d}; missing_glyphs={d}; omitted={s}",
            .{ diagnostics.pages, diagnostics.form_fields.len, diagnostics.unsupported_css, diagnostics.missing_glyphs, diagnostics.details[0..diagnostics.details_len] },
        );
        if (warning_detail) |detail|
            break :blk try std.fmt.allocPrint(allocator, "{s}; {s}", .{ metrics, detail });
        break :blk metrics;
    };

    return .{
        .status = .ok,
        .message = diagnostic_message,
    };
}
