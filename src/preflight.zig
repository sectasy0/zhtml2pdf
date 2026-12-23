const std = @import("std");
const c = @import("c");
const stencil = @import("stencil.zig");

pub const Code = enum {
    unsupported_pdf_version,
    encryption_forbidden,
    missing_structure_tree,
    missing_output_intent,
    invalid_page_box,
    missing_form_name,
    invalid_form_geometry,
    duplicate_form_name,
    interactive_forms_forbidden,
    pdfx_dates_required,
    pdfx_color_workflow_unavailable,
    unsupported_image_label_reference,
    unsupported_svg_title,
    pdf_metadata_warning,
};

pub const Severity = enum { warning, @"error" };

pub const Issue = struct {
    code: Code,
    severity: Severity,
    page: ?usize = null,
    field: ?[]const u8 = null,

    pub fn message(self: Issue) []const u8 {
        return switch (self.code) {
            .unsupported_pdf_version => "conformance profile requires a compatible PDF version",
            .encryption_forbidden => "conformance profile does not allow encryption",
            .missing_structure_tree => "tagged PDF structure tree is missing",
            .missing_output_intent => "conformance output intent is missing",
            .invalid_page_box => "page media or trim box is invalid",
            .missing_form_name => "form control requires a name",
            .invalid_form_geometry => "form control geometry is invalid",
            .duplicate_form_name => "form controls share a name but have incompatible types",
            .interactive_forms_forbidden => "conformance profile does not allow interactive forms",
            .pdfx_dates_required => "PDF/X-4 requires creation, modification and metadata dates",
            .pdfx_color_workflow_unavailable => "PDF/X-4 requires a validated printer color workflow that is not available",
            .unsupported_image_label_reference => "complex PDF/UA image aria-labelledby reference is not supported",
            .unsupported_svg_title => "complex PDF/UA SVG title is not supported",
            .pdf_metadata_warning => "PDF finalizer reported warnings",
        };
    }
};

pub const Report = struct {
    issues: std.ArrayList(Issue) = .empty,

    pub fn add(self: *Report, allocator: std.mem.Allocator, issue: Issue) !void {
        try self.issues.append(allocator, issue);
    }

    pub fn check(self: Report) !void {
        for (self.issues.items) |issue| {
            if (issue.severity == .@"error") {
                if (issue.field) |field|
                    std.log.warn("zhtml2pdf preflight: {s}: {s} (page {d})", .{ @tagName(issue.code), field, issue.page orelse 0 })
                else if (issue.page) |page|
                    std.log.warn("zhtml2pdf preflight: {s} (page {d})", .{ @tagName(issue.code), page })
                else
                    std.log.warn("zhtml2pdf preflight: {s}", .{@tagName(issue.code)});
                return switch (issue.code) {
                    .unsupported_pdf_version => error.InvalidRendererOptions,
                    .encryption_forbidden => error.InvalidRendererOptions,
                    .missing_structure_tree => error.PdfUaStructureMissing,
                    .missing_output_intent => error.PdfOutputIntentMissing,
                    .invalid_page_box => error.PdfPageBoxInvalid,
                    .missing_form_name => error.InvalidFormField,
                    .invalid_form_geometry => error.InvalidFormField,
                    .duplicate_form_name => error.InvalidFormField,
                    .interactive_forms_forbidden => error.InvalidRendererOptions,
                    .pdfx_dates_required => error.PdfXDatesRequired,
                    .pdfx_color_workflow_unavailable => error.PdfXColorWorkflowUnavailable,
                    .unsupported_image_label_reference => error.UnsupportedPdfUaLabelledBy,
                    .unsupported_svg_title => error.UnsupportedPdfUaSvgTitle,
                    .pdf_metadata_warning => error.PdfMetadataUpdateFailed,
                };
            }
        }
    }

    pub fn deinit(self: *Report, allocator: std.mem.Allocator) void {
        self.issues.deinit(allocator);
    }
};

pub const PublicIssue = struct {
    code: []const u8,
    severity: []const u8,
    message: []const u8,
    page: ?usize = null,
    field: ?[]const u8 = null,
};

pub const PublicReport = struct {
    schema_version: u8 = 1,
    ok: bool,
    status: []const u8,
    pages: usize = 0,
    unsupported_css: usize = 0,
    missing_glyphs: usize = 0,
    form_fields: usize = 0,
    issues: []const PublicIssue = &.{},
};

pub fn publicIssue(allocator: std.mem.Allocator, issue: Issue) !PublicIssue {
    return .{
        .code = try allocator.dupe(u8, @tagName(issue.code)),
        .severity = try allocator.dupe(u8, @tagName(issue.severity)),
        .message = try allocator.dupe(u8, issue.message()),
        .page = issue.page,
        .field = if (issue.field) |field| try allocator.dupe(u8, field) else null,
    };
}

pub fn publicReportJson(
    allocator: std.mem.Allocator,
    ok: bool,
    status: []const u8,
    pages: usize,
    unsupported_css: usize,
    missing_glyphs: usize,
    form_fields: usize,
    issues: []const PublicIssue,
) ![]u8 {
    return std.json.Stringify.valueAlloc(allocator, PublicReport{
        .ok = ok,
        .status = status,
        .pages = pages,
        .unsupported_css = unsupported_css,
        .missing_glyphs = missing_glyphs,
        .form_fields = form_fields,
        .issues = issues,
    }, .{});
}

pub fn validateFeatures(options: stencil.PdfWriteOptions) !void {
    var report: Report = .{};
    defer report.deinit(std.heap.page_allocator);

    const conformance = options.features.conformance;
    if (conformance == .pdfx_4 and !options.include_dates) try report.add(std.heap.page_allocator, .{
        .code = .pdfx_dates_required,
        .severity = .@"error",
    });
    if (conformance != .none and options.version != .auto) {
        const compatible = switch (conformance) {
            .pdfx_4 => options.version == .v1_6,
            else => options.version == .v1_7,
        };

        if (!compatible) try report.add(std.heap.page_allocator, .{
            .code = .unsupported_pdf_version,
            .severity = .@"error",
        });
    }
    if ((conformance == .pdfa_2b or conformance == .pdfa_2b_pdfua_1 or conformance == .pdfx_4) and
        options.features.encryption != .none)
    {
        try report.add(std.heap.page_allocator, .{
            .code = .encryption_forbidden,
            .severity = .@"error",
        });
    }
    if (conformance != .none and options.form_fields.len != 0)
        try report.add(std.heap.page_allocator, .{
            .code = .interactive_forms_forbidden,
            .severity = .@"error",
        });
    if (conformance == .pdfx_4) try report.add(std.heap.page_allocator, .{
        .code = .pdfx_color_workflow_unavailable,
        .severity = .@"error",
    });

    try report.check();
}

pub fn validateFormFields(fields: []const stencil.PdfFormField) !void {
    var report: Report = .{};
    defer report.deinit(std.heap.page_allocator);

    var names = std.StringHashMap(stencil.PdfFormKind).init(std.heap.page_allocator);
    defer names.deinit();
    for (fields) |field| {
        if (field.name.len == 0) try report.add(std.heap.page_allocator, .{
            .code = .missing_form_name,
            .severity = .@"error",
        });
        if (!std.math.isFinite(field.rect[0]) or !std.math.isFinite(field.rect[1]) or
            !std.math.isFinite(field.rect[2]) or !std.math.isFinite(field.rect[3]) or
            field.rect[2] <= field.rect[0] or field.rect[3] <= field.rect[1])
        {
            try report.add(std.heap.page_allocator, .{
                .code = .invalid_form_geometry,
                .severity = .@"error",
                .page = field.page + 1,
                .field = field.name,
            });
        }
        if (names.get(field.name)) |kind| {
            if (kind != field.kind or (field.kind != .radio and kind == field.kind))
                try report.add(std.heap.page_allocator, .{
                    .code = .duplicate_form_name,
                    .severity = .@"error",
                    .page = field.page + 1,
                    .field = field.name,
                });
        } else try names.put(field.name, field.kind);
    }

    try report.check();
}

pub fn validateFinalPdf(pdf: c.qpdf_data, conformance: stencil.Conformance) !void {
    var report: Report = .{};
    defer report.deinit(std.heap.page_allocator);
    const root = c.qpdf_get_root(pdf);

    if (needsOutputIntent(conformance)) {
        const intents = c.qpdf_oh_get_key(pdf, root, "/OutputIntents");
        if (c.qpdf_oh_is_array(pdf, intents) == 0 or c.qpdf_oh_get_array_n_items(pdf, intents) == 0)
            try report.add(std.heap.page_allocator, .{ .code = .missing_output_intent, .severity = .@"error" });
    }
    if (needsStructure(conformance) and
        c.qpdf_oh_is_dictionary(pdf, c.qpdf_oh_get_key(pdf, root, "/StructTreeRoot")) == 0)
    {
        try report.add(std.heap.page_allocator, .{ .code = .missing_structure_tree, .severity = .@"error" });
    }

    if (conformance == .pdfx_4) {
        const pages = c.qpdf_get_num_pages(pdf);
        for (0..@intCast(pages)) |index| {
            const page = c.qpdf_get_page_n(pdf, index);
            const media = c.qpdf_oh_get_key(pdf, page, "/MediaBox");
            const trim = c.qpdf_oh_get_key(pdf, page, "/TrimBox");
            if (c.qpdf_oh_is_array(pdf, media) == 0 or c.qpdf_oh_is_array(pdf, trim) == 0 or
                c.qpdf_oh_get_array_n_items(pdf, media) != 4 or c.qpdf_oh_get_array_n_items(pdf, trim) != 4)
            {
                try report.add(std.heap.page_allocator, .{
                    .code = .invalid_page_box,
                    .severity = .@"error",
                    .page = index + 1,
                });
            }
        }
    }
    try report.check();
}

pub fn needsOutputIntent(conformance: stencil.Conformance) bool {
    return conformance == .pdfa_2b or conformance == .pdfa_2b_pdfua_1 or conformance == .pdfx_4;
}

pub fn needsStructure(conformance: stencil.Conformance) bool {
    return conformance == .pdfua_1 or conformance == .pdfa_2b_pdfua_1;
}
