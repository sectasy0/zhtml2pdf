const std = @import("std");
const api = @import("zhtml2pdf");
const c = @import("c");

const worker_policy: api.RenderPolicy = .{ .worker_path = "./zig-out/bin/zhtml2pdf" };

fn render(html: []const u8, strict_css: bool) !*api.RenderResult {
    return renderWithOptions(html, strict_css, null);
}

fn renderWithOptions(html: []const u8, strict_css: bool, options: ?*const api.FastRendererOptions) !*api.RenderResult {
    var policy = worker_policy;
    policy.strict_css = @intFromBool(strict_css);
    var result: ?*api.RenderResult = null;
    const status = api.zhtml2pdf_render(null, html.ptr, html.len, options, null, &policy, &result);
    const value = result orelse return error.MissingRenderResult;
    errdefer api.zhtml2pdf_result_free(value);
    try std.testing.expectEqual(status, value.status);
    return value;
}

fn runTool(options: std.process.RunOptions) !std.process.RunResult {
    if (!@import("builtin").sanitize_thread)
        return std.process.run(std.testing.allocator, std.testing.io, options);
    var environment = try std.testing.environ.createMap(std.testing.allocator);
    defer environment.deinit();
    _ = environment.swapRemove("LD_LIBRARY_PATH");
    var child_options = options;
    child_options.environ_map = &environment;
    return std.process.run(std.testing.allocator, std.testing.io, child_options);
}

fn inspectPdf(pdf: []const u8, tool: []const u8, before_path: []const []const u8, after_path: []const []const u8) !std.process.RunResult {
    const cwd = try std.process.currentPathAlloc(std.testing.io, std.testing.allocator);
    defer std.testing.allocator.free(cwd);
    const relative_path = try std.fmt.allocPrint(std.testing.allocator, "tests/.compatibility-inspect-{d}.pdf", .{@as(u64, @intCast(c.getpid()))});
    defer std.testing.allocator.free(relative_path);
    const path = try std.fs.path.join(std.testing.allocator, &.{ cwd, relative_path });
    defer std.testing.allocator.free(path);
    defer api.file_io.deleteFileAbsolute(path) catch {};
    try api.file_io.writeFileAbsolute(path, pdf);

    var arguments: std.ArrayList([]const u8) = .empty;
    defer arguments.deinit(std.testing.allocator);
    try arguments.append(std.testing.allocator, tool);
    try arguments.appendSlice(std.testing.allocator, before_path);
    try arguments.append(std.testing.allocator, path);
    try arguments.appendSlice(std.testing.allocator, after_path);
    const result = try runTool(.{ .argv = arguments.items });
    if (!result.term.success()) {
        std.testing.allocator.free(result.stdout);
        std.testing.allocator.free(result.stderr);
        return error.PdfInspectionFailed;
    }
    return result;
}

fn normalizeWhitespace(text: []const u8) ![]u8 {
    var normalized: std.ArrayList(u8) = .empty;
    var words = std.mem.tokenizeAny(u8, text, " \t\r\n\x0c");
    while (words.next()) |word| {
        if (normalized.items.len > 0) try normalized.append(std.testing.allocator, ' ');
        try normalized.appendSlice(std.testing.allocator, word);
    }
    return normalized.toOwnedSlice(std.testing.allocator);
}

fn firstLineXMax(xml: []const u8) !f64 {
    const start = std.mem.indexOf(u8, xml, "<line ") orelse return error.NoBoundingBoxLines;
    const end = std.mem.indexOfScalarPos(u8, xml, start, '>') orelse return error.MalformedBoundingBoxXml;
    const line = xml[start..end];
    const attribute = std.mem.indexOf(u8, line, "xMax=\"") orelse return error.MissingBoundingBox;
    const value_start = attribute + "xMax=\"".len;
    const value_end = std.mem.indexOfScalarPos(u8, line, value_start, '"') orelse return error.MalformedBoundingBoxXml;
    return std.fmt.parseFloat(f64, line[value_start..value_end]) catch return error.MalformedBoundingBoxXml;
}

fn boundingLineCount(xml: []const u8) usize {
    var count: usize = 0;
    var cursor: usize = 0;
    while (std.mem.indexOfPos(u8, xml, cursor, "<line ")) |index| {
        count += 1;
        cursor = index + "<line ".len;
    }
    return count;
}

fn inspectPdfOutlines(reader: c.qpdf_data, outline: c.qpdf_oh, overview: *bool, details: *bool, count: *usize) !void {
    var current = outline;
    while (c.qpdf_oh_is_null(reader, current) == 0) {
        const title = c.qpdf_oh_get_utf8_value(reader, c.qpdf_oh_get_key(reader, current, "/Title"));
        try std.testing.expect(title != null);
        overview.* = overview.* or std.mem.eql(u8, std.mem.span(title.?), "Overview");
        details.* = details.* or std.mem.eql(u8, std.mem.span(title.?), "Details");
        count.* += 1;
        try std.testing.expect(count.* <= 6);
        const child = c.qpdf_oh_get_key(reader, current, "/First");
        try inspectPdfOutlines(reader, child, overview, details, count);
        current = c.qpdf_oh_get_key(reader, current, "/Next");
    }
}

fn inspectPdfNavigation(pdf: []const u8) !void {
    var reader = c.qpdf_init();
    try std.testing.expect(reader != null);
    defer c.qpdf_cleanup(&reader);
    c.qpdf_silence_errors(reader);
    try std.testing.expectEqual(@as(c_int, 0), c.qpdf_read_memory(reader, "navigation-test", @ptrCast(pdf.ptr), pdf.len, null));

    const trailer = c.qpdf_get_trailer(reader);
    const root = c.qpdf_oh_get_key(reader, trailer, "/Root");
    const outlines = c.qpdf_oh_get_key(reader, root, "/Outlines");
    const outline = c.qpdf_oh_get_key(reader, outlines, "/First");
    var outline_count: usize = 0;
    var overview = false;
    var details = false;
    try inspectPdfOutlines(reader, outline, &overview, &details, &outline_count);
    try std.testing.expect(overview);
    try std.testing.expect(details);

    var external_links: usize = 0;
    var internal_links: usize = 0;
    for (0..@intCast(c.qpdf_get_num_pages(reader))) |index| {
        const page = c.qpdf_get_page_n(reader, index);
        const annotations = c.qpdf_oh_get_key(reader, page, "/Annots");
        if (c.qpdf_oh_is_array(reader, annotations) == 0) continue;
        const annotation_count: usize = @intCast(c.qpdf_oh_get_array_n_items(reader, annotations));
        for (0..annotation_count) |annotation_index| {
            const annotation = c.qpdf_oh_get_array_item(reader, annotations, @intCast(annotation_index));
            const subtype = c.qpdf_oh_get_key(reader, annotation, "/Subtype");
            if (c.qpdf_oh_is_name_and_equals(reader, subtype, "/Link") == 0) continue;
            const destination = c.qpdf_oh_get_key(reader, annotation, "/Dest");
            if (c.qpdf_oh_is_null(reader, destination) == 0) internal_links += 1;
            const action = c.qpdf_oh_get_key(reader, annotation, "/A");
            if (c.qpdf_oh_is_dictionary(reader, action) == 0) continue;
            const uri = c.qpdf_oh_get_key(reader, action, "/URI");
            if (c.qpdf_oh_is_null(reader, uri) == 0) external_links += 1;
        }
    }
    try std.testing.expect(external_links > 0);
    try std.testing.expect(internal_links > 0);
}

test "compatibility writes PDF links and heading outlines" {
    const html =
        \\<style>@page { size: 300pt 300pt; margin: 36pt }
        \\.fixed { position: fixed; top: 4pt; left: 36pt; z-index: 1 }
        \\#details { page-break-before: always }</style>
        \\<header class="fixed">Report</header>
        \\<h1 id="overview">Overview</h1>
        \\<p>See <a href="https://example.com/report?q=1">the report</a>
        \\and <a href="#details">details</a>.
        \\<a href="javascript:alert(1)">Unsafe action</a></p>
        \\<h2 id="details">Details</h2>
    ;
    const result = try render(html, true);
    defer api.zhtml2pdf_result_free(result);
    try std.testing.expectEqual(api.RenderStatus.ok, result.status);
    try inspectPdfNavigation(result.pdf);
    const urls = try inspectPdf(result.pdf, "pdfinfo", &.{"-url"}, &.{});
    defer std.testing.allocator.free(urls.stdout);
    defer std.testing.allocator.free(urls.stderr);
    try std.testing.expect(std.mem.indexOf(u8, urls.stdout, "https://example.com/report?q=1") != null);
    try std.testing.expect(std.mem.indexOf(u8, urls.stdout, "javascript:") == null);
    const text = try inspectPdf(result.pdf, "pdftotext", &.{"-layout"}, &.{"-"});
    defer std.testing.allocator.free(text.stdout);
    defer std.testing.allocator.free(text.stderr);
    try std.testing.expect(std.mem.indexOf(u8, text.stdout, "Overview") != null);
    try std.testing.expect(std.mem.indexOf(u8, text.stdout, "Details") != null);
}

test "compatibility parses HTML5 named references and implicit table closures" {
    const html =
        \\<style>@page { size: 300pt 300pt; margin: 20pt }</style>
        \\<table><tr><td>&NotEqualTilde;<td>HTML5Second<tr><td>HTML5Third
    ;
    const result = try render(html, true);
    defer api.zhtml2pdf_result_free(result);
    try std.testing.expectEqual(api.RenderStatus.ok, result.status);
    const extracted = try inspectPdf(result.pdf, "pdftotext", &.{"-layout"}, &.{"-"});
    defer std.testing.allocator.free(extracted.stdout);
    defer std.testing.allocator.free(extracted.stderr);
    const text = try normalizeWhitespace(extracted.stdout);
    defer std.testing.allocator.free(text);
    try std.testing.expect(std.mem.indexOf(u8, text, "≂") != null);
    try std.testing.expect(std.mem.indexOf(u8, text, "HTML5Second") != null);
    try std.testing.expect(std.mem.indexOf(u8, text, "HTML5Third") != null);
}

test "compatibility generates a linked table of contents with stable page numbers" {
    const html =
        \\<style>@page { size: 300pt 300pt; margin: 36pt }
        \\table { width:100% } .toc-page-number { font-weight:bold }</style>
        \\<div class="table-of-contents"><p>Replaced</p></div>
        \\<h1 id="start">Introduction</h1>
        \\<p>Introductory text.</p>
        \\<div style="height:260pt"></div>
        \\<h2 id="target">Target section</h2>
        \\<p>Target body.</p>
    ;
    const result = try render(html, true);
    defer api.zhtml2pdf_result_free(result);
    try std.testing.expectEqual(api.RenderStatus.ok, result.status);
    const extracted = try inspectPdf(result.pdf, "pdftotext", &.{"-layout"}, &.{"-"});
    defer std.testing.allocator.free(extracted.stdout);
    defer std.testing.allocator.free(extracted.stderr);
    try std.testing.expect(std.mem.indexOf(u8, extracted.stdout, "Replaced") == null);
    const text = try normalizeWhitespace(extracted.stdout);
    defer std.testing.allocator.free(text);
    try std.testing.expect(std.mem.indexOf(u8, text, "Introduction") != null);
    try std.testing.expect(std.mem.indexOf(u8, text, "Target section") != null);
    try std.testing.expect(std.mem.indexOf(u8, text, "Target section … 2") != null);
}

test "compatibility honors valueless table of contents attributes" {
    const html =
        \\<style>@page { size: 300pt 300pt; margin: 20pt }</style>
        \\<div data-toc></div>
        \\<h1>IncludedHeading</h1>
        \\<h2 data-toc-exclude>ValuelessExcluded</h2>
        \\<h2 data-toc-exclude="">QuotedEmptyExcluded</h2>
    ;
    const result = try render(html, true);
    defer api.zhtml2pdf_result_free(result);
    try std.testing.expectEqual(api.RenderStatus.ok, result.status);
    const extracted = try inspectPdf(result.pdf, "pdftotext", &.{"-layout"}, &.{"-"});
    defer std.testing.allocator.free(extracted.stdout);
    defer std.testing.allocator.free(extracted.stderr);
    try std.testing.expectEqual(@as(usize, 2), std.mem.count(u8, extracted.stdout, "IncludedHeading"));
    try std.testing.expectEqual(@as(usize, 1), std.mem.count(u8, extracted.stdout, "ValuelessExcluded"));
    try std.testing.expectEqual(@as(usize, 1), std.mem.count(u8, extracted.stdout, "QuotedEmptyExcluded"));
}

test "compatibility embedded stylesheet link and import alter extracted content" {
    const html =
        \\<link rel="stylesheet" href="data:text/css,%23link-hidden%7Bdisplay%3Anone%7D">
        \\<style>@import url("data:text/css,%23import-hidden%7Bdisplay%3Anone%7D");</style>
        \\<p id="link-hidden">Link stylesheet should hide this.</p>
        \\<p id="import-hidden">Imported stylesheet should hide this.</p>
        \\<p>Embedded stylesheets are loaded.</p>
    ;
    const result = try render(html, true);
    defer api.zhtml2pdf_result_free(result);
    try std.testing.expectEqual(api.RenderStatus.ok, result.status);
    const extracted = try inspectPdf(result.pdf, "pdftotext", &.{"-layout"}, &.{"-"});
    defer std.testing.allocator.free(extracted.stdout);
    defer std.testing.allocator.free(extracted.stderr);
    const text = try normalizeWhitespace(extracted.stdout);
    defer std.testing.allocator.free(text);
    try std.testing.expect(std.mem.indexOf(u8, text, "Embedded stylesheets are loaded.") != null);
    try std.testing.expect(std.mem.indexOf(u8, text, "Link stylesheet should hide this.") == null);
    try std.testing.expect(std.mem.indexOf(u8, text, "Imported stylesheet should hide this.") == null);
}

test "compatibility loads explicitly supplied local stylesheets and relative imports" {
    const html =
        \\<link rel="stylesheet" href="/css/main.css">
        \\<p id="first">HiddenFirst</p><p id="second">HiddenSecond</p><p>VisibleLocal</p>
    ;
    const main_css = "@import '../shared.css'; @page {size:300pt 400pt;margin:0} #first {display:none}";
    const shared_css = "#second {display:none}";
    const sheets = [_]api.LocalStylesheet{
        .{ .name = "css/main.css", .css = main_css.ptr, .css_size = main_css.len },
        .{ .name = "shared.css", .css = shared_css.ptr, .css_size = shared_css.len },
    };
    var result: ?*api.RenderResult = null;
    const status = api.zhtml2pdf_render_with_stylesheets(null, html.ptr, html.len, &sheets, sheets.len, null, null, &worker_policy, &result);
    const rendered = result orelse return error.MissingRenderResult;
    defer api.zhtml2pdf_result_free(rendered);
    if (rendered.status != .ok) std.log.warn("local stylesheet render: {s}", .{rendered.message});
    try std.testing.expectEqual(api.RenderStatus.ok, status);
    const extracted = try inspectPdf(rendered.pdf, "pdftotext", &.{"-layout"}, &.{"-"});
    defer std.testing.allocator.free(extracted.stdout);
    defer std.testing.allocator.free(extracted.stderr);
    try std.testing.expect(std.mem.indexOf(u8, extracted.stdout, "Hidden") == null);
    try std.testing.expect(std.mem.indexOf(u8, extracted.stdout, "VisibleLocal") != null);
    const info = try inspectPdf(rendered.pdf, "pdfinfo", &.{}, &.{});
    defer std.testing.allocator.free(info.stdout);
    defer std.testing.allocator.free(info.stderr);
    try std.testing.expect(std.mem.indexOf(u8, info.stdout, "300 x 400 pts") != null);
}

test "compatibility local stylesheet snapshots reject duplicate and unsafe names" {
    const html = "<p>Visible</p>";
    for ([_][:0]const u8{ "../outside.css", "/absolute.css", "https://example.invalid/a.css", "a/../b.css" }) |name| {
        const sheet = api.LocalStylesheet{ .name = name.ptr, .css = null, .css_size = 0 };
        var result: ?*api.RenderResult = null;
        try std.testing.expectEqual(api.RenderStatus.invalid_request, api.zhtml2pdf_render_with_stylesheets(null, html.ptr, html.len, @ptrCast(&sheet), 1, null, null, &worker_policy, &result));
        try std.testing.expect(result == null);
    }
    const sheet = api.LocalStylesheet{ .name = "same.css", .css = null, .css_size = 0 };
    const sheets = [_]api.LocalStylesheet{ sheet, sheet };
    var result: ?*api.RenderResult = null;
    try std.testing.expectEqual(api.RenderStatus.invalid_request, api.zhtml2pdf_render_with_stylesheets(null, html.ptr, html.len, &sheets, sheets.len, null, null, &worker_policy, &result));
    try std.testing.expect(result == null);
}

test "compatibility local imports cannot escape the supplied namespace" {
    const html = "<link rel='stylesheet' href='../secret.css'><p>Visible</p>";
    const css = "p{display:none}";
    const sheet = api.LocalStylesheet{ .name = "secret.css", .css = css.ptr, .css_size = css.len };
    var result: ?*api.RenderResult = null;
    const status = api.zhtml2pdf_render_with_stylesheets(null, html.ptr, html.len, @ptrCast(&sheet), 1, null, null, &worker_policy, &result);
    const rendered = result orelse return error.MissingRenderResult;
    defer api.zhtml2pdf_result_free(rendered);
    try std.testing.expectEqual(api.RenderStatus.unsupported, status);
}

test "compatibility local imports retain media-dependent page sizing rules" {
    const html = "<style>@import 'conditional.css' (min-width:400px);@page{size:300pt 400pt;margin:0}</style><p id='hidden'>Hidden</p><p>Visible</p>";
    const css = "@page{size:100pt 100pt}#hidden{display:none}";
    const sheet = api.LocalStylesheet{ .name = "conditional.css", .css = css.ptr, .css_size = css.len };
    var result: ?*api.RenderResult = null;
    const status = api.zhtml2pdf_render_with_stylesheets(null, html.ptr, html.len, @ptrCast(&sheet), 1, null, null, &worker_policy, &result);
    const rendered = result orelse return error.MissingRenderResult;
    defer api.zhtml2pdf_result_free(rendered);
    try std.testing.expectEqual(api.RenderStatus.ok, status);
    const text = try inspectPdf(rendered.pdf, "pdftotext", &.{"-layout"}, &.{"-"});
    defer std.testing.allocator.free(text.stdout);
    defer std.testing.allocator.free(text.stderr);
    try std.testing.expect(std.mem.indexOf(u8, text.stdout, "Hidden") == null);
    try std.testing.expect(std.mem.indexOf(u8, text.stdout, "Visible") != null);
    const info = try inspectPdf(rendered.pdf, "pdfinfo", &.{}, &.{});
    defer std.testing.allocator.free(info.stdout);
    defer std.testing.allocator.free(info.stderr);
    try std.testing.expect(std.mem.indexOf(u8, info.stdout, "300 x 400 pts") != null);
}

test "compatibility cyclic local stylesheet imports obey resource limits" {
    const html = "<link rel='stylesheet' href='a.css'><p>Visible</p>";
    const css = "@import 'a.css';";
    const sheet = api.LocalStylesheet{ .name = "a.css", .css = css.ptr, .css_size = css.len };
    var policy = worker_policy;
    policy.max_depth = 8;
    var result: ?*api.RenderResult = null;
    const status = api.zhtml2pdf_render_with_stylesheets(null, html.ptr, html.len, @ptrCast(&sheet), 1, null, null, &policy, &result);
    const rendered = result orelse return error.MissingRenderResult;
    defer api.zhtml2pdf_result_free(rendered);
    try std.testing.expectEqual(api.RenderStatus.resource_limit, status);
}

test "compatibility media types select stylesheet blocks links and imports for print" {
    const html =
        \\<link rel="stylesheet" media="screen" href="https://invalid.example/ignored.css">
        \\<link rel="stylesheet" media="only PRINT" href="data:text/css,%23linked%7Bdisplay%3Anone%7D">
        \\<style media="not print">#screenstyle { display:none }</style>
        \\<style media="screen, print">
        \\@import url("data:text/css,%23imported%7Bdisplay%3Anone%7D") not screen;
        \\@import "data:text/css,%23screenimport%7Bdisplay%3Anone%7D" screen;
        \\@media not screen { #block { display:none } }
        \\@media screen, only print { #list { display:none } }
        \\@media not print { #nonprint { display:none } }
        \\</style>
        \\<p id="linked">HiddenLink</p><p id="imported">HiddenImport</p>
        \\<p id="block">HiddenBlock</p><p id="list">HiddenList</p>
        \\<p id="screenstyle">VisibleStyle</p><p id="screenimport">VisibleImport</p>
        \\<p id="nonprint">VisibleBlock</p>
    ;
    const result = try render(html, true);
    defer api.zhtml2pdf_result_free(result);
    try std.testing.expectEqual(api.RenderStatus.ok, result.status);
    const extracted = try inspectPdf(result.pdf, "pdftotext", &.{"-layout"}, &.{"-"});
    defer std.testing.allocator.free(extracted.stdout);
    defer std.testing.allocator.free(extracted.stderr);
    const text = try normalizeWhitespace(extracted.stdout);
    defer std.testing.allocator.free(text);
    try std.testing.expect(std.mem.indexOf(u8, text, "Hidden") == null);
    for ([_][]const u8{ "VisibleStyle", "VisibleImport", "VisibleBlock" }) |visible|
        try std.testing.expect(std.mem.indexOf(u8, text, visible) != null);
}

test "compatibility unsupported media features fail in strict mode" {
    const result = try render("<style>@media print and (prefers-contrast: more) { p { display:none } }</style><p>Text</p>", true);
    defer api.zhtml2pdf_result_free(result);
    try std.testing.expectEqual(api.RenderStatus.unsupported, result.status);
}

test "compatibility print preference media features use deterministic defaults" {
    const html =
        \\<style>
        \\@media (prefers-color-scheme: light) { #light { display:none } }
        \\@media (prefers-color-scheme: dark) { #dark { display:none } }
        \\@media (prefers-reduced-motion: reduce) { #reduced { display:none } }
        \\@media (prefers-reduced-motion: no-preference) { #motion { display:none } }
        \\</style>
        \\<p id="light">HiddenLight</p><p id="dark">VisibleDark</p>
        \\<p id="reduced">HiddenReduced</p><p id="motion">VisibleMotion</p>
    ;
    const result = try render(html, true);
    defer api.zhtml2pdf_result_free(result);
    try std.testing.expectEqual(api.RenderStatus.ok, result.status);
    const extracted = try inspectPdf(result.pdf, "pdftotext", &.{"-layout"}, &.{"-"});
    defer std.testing.allocator.free(extracted.stdout);
    defer std.testing.allocator.free(extracted.stderr);
    try std.testing.expect(std.mem.indexOf(u8, extracted.stdout, "Hidden") == null);
    try std.testing.expect(std.mem.indexOf(u8, extracted.stdout, "VisibleDark") != null);
    try std.testing.expect(std.mem.indexOf(u8, extracted.stdout, "VisibleMotion") != null);
}

test "compatibility fixed child of a transformed block is scoped to its page" {
    const html =
        \\<style>
        \\@page { size:100pt 100pt; margin:0 }
        \\body { margin:0 }
        \\.before { height:90pt }
        \\.owner { page-break-before:always; width:40pt; height:20pt; transform:translate(0,0) }
        \\.fixed { position:fixed; top:5pt; left:5pt; z-index:2; width:80pt; height:12pt }
        \\.after { page-break-before:always; height:12pt }
        \\</style>
        \\<div class="before">FirstPage</div>
        \\<div class="owner">OwnerPage<div class="fixed">ScopedFixed</div></div>
        \\<div class="after">FollowingPages</div>
    ;
    const result = try render(html, true);
    defer api.zhtml2pdf_result_free(result);
    try std.testing.expectEqual(api.RenderStatus.ok, result.status);

    const first = try inspectPdf(result.pdf, "pdftotext", &.{ "-f", "1", "-l", "1", "-layout" }, &.{"-"});
    defer std.testing.allocator.free(first.stdout);
    defer std.testing.allocator.free(first.stderr);
    const second = try inspectPdf(result.pdf, "pdftotext", &.{ "-f", "2", "-l", "2", "-layout" }, &.{"-"});
    defer std.testing.allocator.free(second.stdout);
    defer std.testing.allocator.free(second.stderr);
    const third = try inspectPdf(result.pdf, "pdftotext", &.{ "-f", "3", "-l", "3", "-layout" }, &.{"-"});
    defer std.testing.allocator.free(third.stdout);
    defer std.testing.allocator.free(third.stderr);
    try std.testing.expect(std.mem.indexOf(u8, first.stdout, "FirstPage") != null);
    try std.testing.expect(std.mem.indexOf(u8, first.stdout, "ScopedFixed") == null);
    try std.testing.expect(std.mem.indexOf(u8, second.stdout, "ScopedFixed") != null);
    try std.testing.expect(std.mem.indexOf(u8, third.stdout, "ScopedFixed") == null);
}

test "compatibility accepts named grid spans and rejects invalid grammar" {
    const valid = try render(
        \\<div style="display:grid;grid-template-columns:[start] 20pt [stop] 20pt [stop];grid-template-rows:[r] 20pt [r] 20pt [r]"><div style="grid-column:start / span 2 stop;grid-row:span r / 3">Span</div></div>
    , true);
    defer api.zhtml2pdf_result_free(valid);
    try std.testing.expectEqual(api.RenderStatus.ok, valid.status);
    const invalid = try render(
        \\<div style="display:grid;grid-template-columns:20pt 20pt"><div style="grid-column:2 span line / 3">Invalid</div></div>
    , true);
    defer api.zhtml2pdf_result_free(invalid);
    try std.testing.expectEqual(api.RenderStatus.unsupported, invalid.status);
}

test "compatibility fit-content is limited to explicit nonspanning columns" {
    for ([_][]const u8{
        "<div style='display:grid;grid-template-rows:fit-content(20pt)'><div>x</div></div>",
        "<div style='display:grid;grid-auto-columns:fit-content(20pt)'><div>x</div></div>",
        "<div style='display:grid;grid-template-columns:fit-content(calc(20pt))'><div>x</div></div>",
        "<div style='display:grid;grid-template-columns:fit-content(-1pt)'><div>x</div></div>",
        "<div style='display:grid;grid-template-columns:fit-content(20pt) 20pt'><div style='grid-column:1 / 3'>x</div></div>",
    }) |html| {
        const result = try render(html, true);
        defer api.zhtml2pdf_result_free(result);
        try std.testing.expectEqual(api.RenderStatus.unsupported, result.status);
    }
}

test "compatibility grid rejects invalid areas" {
    const invalid = try render(
        \\<div style="display:grid;grid-template-areas:'a a' 'a b'"><div>Bad</div></div>
    , true);
    defer api.zhtml2pdf_result_free(invalid);
    try std.testing.expectEqual(api.RenderStatus.unsupported, invalid.status);
}

test "compatibility rejects spanning mixed intrinsic grid tracks" {
    const result = try render(
        \\<div style="display:grid;grid-template-columns:min-content max-content"><div style="grid-column:1 / 3">Spanning</div></div>
    , true);
    defer api.zhtml2pdf_result_free(result);
    try std.testing.expectEqual(api.RenderStatus.unsupported, result.status);
}

test "compatibility limits implicit grid columns" {
    const result = try render("<div style='display:grid;grid-template-columns:10pt'><div style='grid-column:33'>x</div></div>", true);
    defer api.zhtml2pdf_result_free(result);
    try std.testing.expectEqual(api.RenderStatus.resource_limit, result.status);
}

test "compatibility print media dimensions use the final page size" {
    const html =
        \\<style>
        \\@media print and (min-width:400px) and (orientation:portrait) { #matching { display:none } @page { size:100pt 100pt } }
        \\@media (max-width:399px) { #narrow { display:none } }
        \\@page { size:300pt 400pt; margin:0 }
        \\@media (min-width:400px) { @page { size:100pt 100pt } }
        \\</style>
        \\<style media="(min-height: 400pt)">#height { display:none }</style>
        \\<p id="matching">HiddenWidth</p><p id="height">HiddenHeight</p><p id="narrow">VisibleNarrow</p>
    ;
    const result = try render(html, true);
    defer api.zhtml2pdf_result_free(result);
    try std.testing.expectEqual(api.RenderStatus.ok, result.status);
    const extracted = try inspectPdf(result.pdf, "pdftotext", &.{"-layout"}, &.{"-"});
    defer std.testing.allocator.free(extracted.stdout);
    defer std.testing.allocator.free(extracted.stderr);
    try std.testing.expect(std.mem.indexOf(u8, extracted.stdout, "Hidden") == null);
    try std.testing.expect(std.mem.indexOf(u8, extracted.stdout, "VisibleNarrow") != null);
    const info = try inspectPdf(result.pdf, "pdfinfo", &.{}, &.{});
    defer std.testing.allocator.free(info.stdout);
    defer std.testing.allocator.free(info.stderr);
    try std.testing.expect(std.mem.indexOf(u8, info.stdout, "300 x 400 pts") != null);
}

test "compatibility media dimensions honor explicit paper options" {
    const options: api.FastRendererOptions = .{ .paper = .a5 };
    const html =
        \\<style>@page {size:300pt 400pt} @media (min-width:400pt) { #a5 {display:none} } @media (max-width:350pt) { #small {display:none} }</style>
        \\<p id="a5">HiddenA5</p><p id="small">VisibleSmall</p>
    ;
    const result = try renderWithOptions(html, true, &options);
    defer api.zhtml2pdf_result_free(result);
    try std.testing.expectEqual(api.RenderStatus.ok, result.status);
    const extracted = try inspectPdf(result.pdf, "pdftotext", &.{"-layout"}, &.{"-"});
    defer std.testing.allocator.free(extracted.stdout);
    defer std.testing.allocator.free(extracted.stderr);
    try std.testing.expect(std.mem.indexOf(u8, extracted.stdout, "HiddenA5") == null);
    try std.testing.expect(std.mem.indexOf(u8, extracted.stdout, "VisibleSmall") != null);
}

test "compatibility print media ranges and aspect ratios control CSS" {
    const html =
        \\<style>
        \\@page {size:300pt 400pt;margin:0}
        \\@media (299pt < width <= 300pt) and ((aspect-ratio:3/4) or (orientation:landscape)) { #matching {display:none} }
        \\@media (width > 300pt) { #outside {display:none} }
        \\</style><p id="matching">HiddenRange</p><p id="outside">VisibleOutside</p>
    ;
    const result = try render(html, true);
    defer api.zhtml2pdf_result_free(result);
    try std.testing.expectEqual(api.RenderStatus.ok, result.status);
    const extracted = try inspectPdf(result.pdf, "pdftotext", &.{"-layout"}, &.{"-"});
    defer std.testing.allocator.free(extracted.stdout);
    defer std.testing.allocator.free(extracted.stderr);
    try std.testing.expect(std.mem.indexOf(u8, extracted.stdout, "HiddenRange") == null);
    try std.testing.expect(std.mem.indexOf(u8, extracted.stdout, "VisibleOutside") != null);
}

test "compatibility calculated print media conditions work in strict mode" {
    const result = try render(
        \\<style>@page{size:300pt 400pt}@media (min-width:calc(20pc + 60pt)) and (max-height:calc(1e2pt * 4)) {#hidden{display:none}} @media (max-width:100q) {#visible{display:none}}</style><p id="hidden">HiddenCalculated</p><p id="visible">VisibleCalculated</p>
    , true);
    defer api.zhtml2pdf_result_free(result);
    try std.testing.expectEqual(api.RenderStatus.ok, result.status);
    const extracted = try inspectPdf(result.pdf, "pdftotext", &.{"-layout"}, &.{"-"});
    defer std.testing.allocator.free(extracted.stdout);
    defer std.testing.allocator.free(extracted.stderr);
    try std.testing.expect(std.mem.indexOf(u8, extracted.stdout, "HiddenCalculated") == null);
    try std.testing.expect(std.mem.indexOf(u8, extracted.stdout, "VisibleCalculated") != null);
}

test "compatibility comparison math in print media works in strict mode" {
    const result = try render(
        \\<style>@page{size:300pt 400pt}@media (min-width:calc(max(100pt, 200pt) + min(100pt, 150pt))) {#hidden{display:none}} @media (max-width:clamp(100pt, 200pt, 250pt)) {#visible{display:none}}</style><p id="hidden">HiddenMath</p><p id="visible">VisibleMath</p>
    , true);
    defer api.zhtml2pdf_result_free(result);
    try std.testing.expectEqual(api.RenderStatus.ok, result.status);
    const extracted = try inspectPdf(result.pdf, "pdftotext", &.{"-layout"}, &.{"-"});
    defer std.testing.allocator.free(extracted.stdout);
    defer std.testing.allocator.free(extracted.stderr);
    try std.testing.expect(std.mem.indexOf(u8, extracted.stdout, "HiddenMath") == null);
    try std.testing.expect(std.mem.indexOf(u8, extracted.stdout, "VisibleMath") != null);
}

test "compatibility print color media features control CSS in strict mode" {
    const html =
        \\<style>@media print and (color >= 8) and (monochrome:0) {#hidden{display:none}}
        \\@media (monochrome) {#visible{display:none}}</style>
        \\<p id="hidden">HiddenColor</p><p id="visible">VisibleColor</p>
    ;
    const result = try render(html, true);
    defer api.zhtml2pdf_result_free(result);
    try std.testing.expectEqual(api.RenderStatus.ok, result.status);
    const extracted = try inspectPdf(result.pdf, "pdftotext", &.{"-layout"}, &.{"-"});
    defer std.testing.allocator.free(extracted.stdout);
    defer std.testing.allocator.free(extracted.stderr);
    try std.testing.expect(std.mem.indexOf(u8, extracted.stdout, "HiddenColor") == null);
    try std.testing.expect(std.mem.indexOf(u8, extracted.stdout, "VisibleColor") != null);
}

test "compatibility hover media features work in strict mode" {
    const html =
        \\<style>@media print and (hover:none) and (any-hover:none) {#hidden{display:none}}
        \\@media (hover) {#visible{display:none}}</style>
        \\<p id="hidden">HiddenHover</p><p id="visible">VisibleHover</p>
    ;
    const result = try render(html, true);
    defer api.zhtml2pdf_result_free(result);
    try std.testing.expectEqual(api.RenderStatus.ok, result.status);
    const extracted = try inspectPdf(result.pdf, "pdftotext", &.{"-layout"}, &.{"-"});
    defer std.testing.allocator.free(extracted.stdout);
    defer std.testing.allocator.free(extracted.stderr);
    try std.testing.expect(std.mem.indexOf(u8, extracted.stdout, "HiddenHover") == null);
    try std.testing.expect(std.mem.indexOf(u8, extracted.stdout, "VisibleHover") != null);
}

test "compatibility grid media feature works in strict mode" {
    const html =
        \\<style>@media print and (grid:0) {#hidden{display:none}}
        \\@media (grid) {#visible{display:none}}</style>
        \\<p id="hidden">HiddenGrid</p><p id="visible">VisibleGrid</p>
    ;
    const result = try render(html, true);
    defer api.zhtml2pdf_result_free(result);
    try std.testing.expectEqual(api.RenderStatus.ok, result.status);
    const extracted = try inspectPdf(result.pdf, "pdftotext", &.{"-layout"}, &.{"-"});
    defer std.testing.allocator.free(extracted.stdout);
    defer std.testing.allocator.free(extracted.stderr);
    try std.testing.expect(std.mem.indexOf(u8, extracted.stdout, "HiddenGrid") == null);
    try std.testing.expect(std.mem.indexOf(u8, extracted.stdout, "VisibleGrid") != null);
}

test "compatibility color-dependent page size determines media viewport" {
    const html =
        \\<style media="(color:8)">@page{size:300pt 400pt;margin:0}</style>
        \\<style>@media (min-width:400px){#hidden{display:none}}</style>
        \\<p id="hidden">HiddenWidth</p><p>VisiblePage</p>
    ;
    const result = try render(html, true);
    defer api.zhtml2pdf_result_free(result);
    try std.testing.expectEqual(api.RenderStatus.ok, result.status);
    const extracted = try inspectPdf(result.pdf, "pdftotext", &.{"-layout"}, &.{"-"});
    defer std.testing.allocator.free(extracted.stdout);
    defer std.testing.allocator.free(extracted.stderr);
    try std.testing.expect(std.mem.indexOf(u8, extracted.stdout, "HiddenWidth") == null);
    try std.testing.expect(std.mem.indexOf(u8, extracted.stdout, "VisiblePage") != null);
    const info = try inspectPdf(result.pdf, "pdfinfo", &.{}, &.{});
    defer std.testing.allocator.free(info.stdout);
    defer std.testing.allocator.free(info.stderr);
    try std.testing.expect(std.mem.indexOf(u8, info.stdout, "300 x 400 pts") != null);
}

test "compatibility unquoted data URL retains comment-like content" {
    const result = try render(
        \\<style>@import url(data:text/css,p::before%7Bcontent:%22/*kept*/%22%7D);</style><p>Visible</p>
    , true);
    defer api.zhtml2pdf_result_free(result);
    try std.testing.expectEqual(api.RenderStatus.ok, result.status);
    const extracted = try inspectPdf(result.pdf, "pdftotext", &.{"-layout"}, &.{"-"});
    defer std.testing.allocator.free(extracted.stdout);
    defer std.testing.allocator.free(extracted.stderr);
    try std.testing.expect(std.mem.indexOf(u8, extracted.stdout, "/*kept*/") != null);
}

test "compatibility CSS syntax preserves quoted delimiters and splits selector lists" {
    const html =
        \\<style>
        \\p[data-value="a,b:c{d}"], .hidden, .priority { display:none }
        \\p::before { content:"/*literal*/; } "; }
        \\</style>
        \\<p data-value="a,b:c{d}">HiddenAttribute</p>
        \\<p class="hidden">HiddenClass</p>
        \\<p style="display:/* comment */none">HiddenInline</p>
        \\<p class="priority" style="display:block ! important">Visible</p>
    ;
    const result = try render(html, true);
    defer api.zhtml2pdf_result_free(result);
    try std.testing.expectEqual(api.RenderStatus.ok, result.status);
    const extracted = try inspectPdf(result.pdf, "pdftotext", &.{"-layout"}, &.{"-"});
    defer std.testing.allocator.free(extracted.stdout);
    defer std.testing.allocator.free(extracted.stderr);
    const text = try normalizeWhitespace(extracted.stdout);
    defer std.testing.allocator.free(text);
    try std.testing.expect(std.mem.indexOf(u8, text, "/*literal*/; } Visible") != null);
    try std.testing.expect(std.mem.indexOf(u8, text, "Hidden") == null);
}

test "compatibility inline counter declarations survive XML attribute cleanup" {
    const result = try render(
        \\<style>p::before { content:counter(item) " "; }</style>
        \\<div style="counter-reset:/*comment*/item 7"><p>Visible</p></div>
    , true);
    defer api.zhtml2pdf_result_free(result);
    try std.testing.expectEqual(api.RenderStatus.ok, result.status);
    const extracted = try inspectPdf(result.pdf, "pdftotext", &.{"-layout"}, &.{"-"});
    defer std.testing.allocator.free(extracted.stdout);
    defer std.testing.allocator.free(extracted.stderr);
    const text = try normalizeWhitespace(extracted.stdout);
    defer std.testing.allocator.free(text);
    try std.testing.expect(std.mem.indexOf(u8, text, "7 Visible") != null);
}

test "compatibility malformed CSS reports unsupported syntax" {
    const result = try render("<style>p { color: red; content: 'unterminated; }</style><p>Text</p>", true);
    defer api.zhtml2pdf_result_free(result);
    try std.testing.expectEqual(api.RenderStatus.unsupported, result.status);
    try std.testing.expect(std.mem.indexOf(u8, result.message, "InvalidCssSyntax") != null);
}

test "compatibility sibling and positional selectors match the intended elements" {
    const html =
        \\<style>
        \\div > span:first-of-type { display:none; }
        \\p:nth-of-type(2):not(.skip) + p { display:none; }
        \\p:nth-of-type(4):not(.skip) + p:last-of-type { display:none; }
        \\div > .marker ~ .later { display:none; }
        \\</style>
        \\<div>
        \\<span>HideFirstSpan</span>
        \\<p>KeepOne</p><p class="skip">KeepSkip</p><p>KeepFollowingSkip</p>
        \\<p class="trigger">FourthParagraph</p><p>HideLastParagraph</p>
        \\<span class="marker">Marker</span><span class="later">HideGeneralSibling</span>
        \\</div>
    ;
    const result = try render(html, true);
    defer api.zhtml2pdf_result_free(result);
    try std.testing.expectEqual(api.RenderStatus.ok, result.status);
    const extracted = try inspectPdf(result.pdf, "pdftotext", &.{"-layout"}, &.{"-"});
    defer std.testing.allocator.free(extracted.stdout);
    defer std.testing.allocator.free(extracted.stderr);
    const text = try normalizeWhitespace(extracted.stdout);
    defer std.testing.allocator.free(text);
    for ([_][]const u8{ "KeepOne", "KeepSkip", "KeepFollowingSkip", "FourthParagraph", "Marker" }) |visible| {
        if (std.mem.indexOf(u8, text, visible) == null)
            std.log.warn("missing {s} in selector output: {s}", .{ visible, text });
        try std.testing.expect(std.mem.indexOf(u8, text, visible) != null);
    }
    for ([_][]const u8{ "HideFirstSpan", "HideLastParagraph", "HideGeneralSibling" }) |hidden|
        try std.testing.expect(std.mem.indexOf(u8, text, hidden) == null);
}

test "compatibility justification expands wrapped line to its measure" {
    const html =
        \\<style>body{margin:0} p{margin:0;width:300px;text-align:justify}</style>
        \\<p>Justified text spreads the words across the complete available line when this paragraph wraps on its narrow measure and the final line remains naturally unexpanded.</p>
    ;
    const result = try render(html, true);
    defer api.zhtml2pdf_result_free(result);
    try std.testing.expectEqual(api.RenderStatus.ok, result.status);
    const bbox = try inspectPdf(result.pdf, "pdftotext", &.{"-bbox-layout"}, &.{"-"});
    defer std.testing.allocator.free(bbox.stdout);
    defer std.testing.allocator.free(bbox.stderr);
    try std.testing.expect(boundingLineCount(bbox.stdout) >= 2);
    try std.testing.expect(try firstLineXMax(bbox.stdout) > 255);
}

test "compatibility generated content extracts attributes and counters" {
    const html =
        \\<style>
        \\body { counter-reset: item; }
        \\p { counter-increment: item; }
        \\p::before { content: counter(item) " " attr(data-label) ": "; }
        \\p::after { content: " (end)"; }
        \\</style>
        \\<p data-label="Generated">Visible text</p>
    ;
    const result = try render(html, true);
    defer api.zhtml2pdf_result_free(result);
    try std.testing.expectEqual(api.RenderStatus.ok, result.status);
    const extracted = try inspectPdf(result.pdf, "pdftotext", &.{"-layout"}, &.{"-"});
    defer std.testing.allocator.free(extracted.stdout);
    defer std.testing.allocator.free(extracted.stderr);
    const text = try normalizeWhitespace(extracted.stdout);
    defer std.testing.allocator.free(text);
    try std.testing.expect(std.mem.indexOf(u8, text, "1 Generated: Visible text (end)") != null);
}

test "compatibility embedded DejaVu font is used and embedded in PDF" {
    const font = try api.file_io.readFileAlloc(std.testing.allocator, "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf", 8 * 1024 * 1024);
    defer std.testing.allocator.free(font);
    const encoded = try std.testing.allocator.alloc(u8, std.base64.standard.Encoder.calcSize(font.len));
    defer std.testing.allocator.free(encoded);
    _ = std.base64.standard.Encoder.encode(encoded, font);
    const html = try std.fmt.allocPrint(
        std.testing.allocator,
        "<style>@font-face{{font-family:EmbeddedDejaVu;src:url(data:font/ttf;base64,{s}) format('truetype');}} p{{font-family:EmbeddedDejaVu;font-size:18pt;}}</style><p>Embedded DejaVu Sans</p>",
        .{encoded},
    );
    defer std.testing.allocator.free(html);
    const result = try render(html, true);
    defer api.zhtml2pdf_result_free(result);
    try std.testing.expectEqual(api.RenderStatus.ok, result.status);
    const fonts = try inspectPdf(result.pdf, "pdffonts", &.{}, &.{});
    defer std.testing.allocator.free(fonts.stdout);
    defer std.testing.allocator.free(fonts.stderr);
    var entries = std.mem.splitScalar(u8, fonts.stdout, '\n');
    var found = false;
    while (entries.next()) |line| {
        if (std.mem.indexOf(u8, line, "DejaVuSans") == null) continue;
        var columns = std.mem.tokenizeAny(u8, line, " \t");
        _ = columns.next();
        _ = columns.next();
        _ = columns.next();
        if (columns.next()) |embedded| found = std.mem.eql(u8, embedded, "yes");
    }
    try std.testing.expect(found);
}

test "compatibility local font resource snapshot is embedded" {
    const font = try api.file_io.readFileAlloc(std.testing.allocator, "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf", 8 * 1024 * 1024);
    defer std.testing.allocator.free(font);
    const html = "<link rel='stylesheet' href='styles/fonts.css'><p>Snapshot DejaVu</p>";
    const css = "@font-face{font-family:SnapshotDejaVu;src:url('../fonts/dejavu.ttf') format('truetype')}p{font-family:SnapshotDejaVu;font-size:18pt}";
    const sheet = api.LocalStylesheet{ .name = "styles/fonts.css", .css = css.ptr, .css_size = css.len };
    const resource = api.Resource{ .name = "fonts/dejavu.ttf", .media_type = "font/ttf", .bytes = font.ptr, .byte_size = font.len };
    var result: ?*api.RenderResult = null;
    const status = api.zhtml2pdf_render_with_resources(null, html.ptr, html.len, @ptrCast(&sheet), 1, @ptrCast(&resource), 1, null, null, &worker_policy, &result);
    const rendered = result orelse return error.MissingRenderResult;
    defer api.zhtml2pdf_result_free(rendered);
    if (status != .ok) std.log.warn("snapshot font: {s}", .{rendered.message});
    try std.testing.expectEqual(api.RenderStatus.ok, status);
    const fonts = try inspectPdf(rendered.pdf, "pdffonts", &.{}, &.{});
    defer std.testing.allocator.free(fonts.stdout);
    defer std.testing.allocator.free(fonts.stderr);
    try std.testing.expect(std.mem.indexOf(u8, fonts.stdout, "DejaVuSans") != null);
}

test "compatibility ignores network stylesheets and fonts with diagnostics" {
    const html =
        \\<link rel="stylesheet" href="HTTPS://example.invalid/styles.css">
        \\<style>@import url("//example.invalid/import.css");
        \\@font-face { font-family: Remote; src: url(https://example.invalid/font.ttf); }
        \\#hidden { display:none }</style>
        \\<p id="hidden">Hidden by local CSS</p><p>Not fetched</p>
    ;
    const result = try render(html, false);
    defer api.zhtml2pdf_result_free(result);
    try std.testing.expectEqual(api.RenderStatus.ok, result.status);
    for ([_][]const u8{ "network stylesheet ignored", "network CSS @import ignored", "network @font-face ignored" }) |message|
        try std.testing.expect(std.mem.indexOf(u8, result.message, message) != null);
    const extracted = try inspectPdf(result.pdf, "pdftotext", &.{"-layout"}, &.{"-"});
    defer std.testing.allocator.free(extracted.stdout);
    defer std.testing.allocator.free(extracted.stderr);
    try std.testing.expect(std.mem.indexOf(u8, extracted.stdout, "Not fetched") != null);
    try std.testing.expect(std.mem.indexOf(u8, extracted.stdout, "Hidden by local CSS") == null);

    const strict = try render(html, true);
    defer api.zhtml2pdf_result_free(strict);
    try std.testing.expectEqual(api.RenderStatus.unsupported, strict.status);
}

test "compatibility caller-filesystem stylesheet and font-face references fail" {
    const local_stylesheet = try render(
        \\<link rel="stylesheet" href="file:///etc/passwd"><p>Not read</p>
    , false);
    defer api.zhtml2pdf_result_free(local_stylesheet);
    try std.testing.expectEqual(api.RenderStatus.unsupported, local_stylesheet.status);
    try std.testing.expect(std.mem.indexOf(u8, local_stylesheet.message, "external stylesheet URLs are blocked") != null);

    const font = try render(
        \\<style>@font-face { font-family: Local; src: url(file:///etc/passwd); }</style><p>Not read</p>
    , false);
    defer api.zhtml2pdf_result_free(font);
    try std.testing.expectEqual(api.RenderStatus.unsupported, font.status);
    try std.testing.expect(std.mem.indexOf(u8, font.message, "external @font-face URLs are blocked") != null);
}

test "compatibility invalid embedded font reports unsupported asset" {
    const result = try render(
        \\<style>@font-face { font-family: TestFace; src: url(data:font/ttf;base64,AA==); }</style><p>Font</p>
    , false);
    defer api.zhtml2pdf_result_free(result);
    try std.testing.expectEqual(api.RenderStatus.unsupported, result.status);
    try std.testing.expect(std.mem.indexOf(u8, result.message, "embedded @font-face") != null);
}
