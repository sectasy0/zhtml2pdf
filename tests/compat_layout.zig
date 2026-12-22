const std = @import("std");
const api = @import("zhtml2pdf");

fn render(body: []const u8) ![]u8 {
    const html = try std.fmt.allocPrint(std.testing.allocator,
        \\<html><head><style>@page{{size:300pt 400pt;margin:0}}body{{margin:0;font:10pt serif;line-height:12pt}}p{{margin:0}}</style></head><body>{s}</body></html>
    , .{body});
    defer std.testing.allocator.free(html);
    const policy: api.RenderPolicy = .{ .worker_path = "./zig-out/bin/zhtml2pdf", .strict_css = 1 };
    var output: ?*api.RenderResult = null;
    const status = api.zhtml2pdf_render(null, html.ptr, html.len, null, null, &policy, &output);
    defer api.zhtml2pdf_result_free(output);
    if (status != .ok) {
        if (output) |result| std.log.warn("layout compatibility: {s}", .{result.message});
        return error.RenderFailed;
    }
    const result = output orelse return error.MissingRenderResult;
    const job = try api.maestro.Job.init(std.testing.allocator);
    defer job.deinit();
    const path = try job.path("layout.pdf");
    defer std.testing.allocator.free(path);
    try api.file_io.writeFileAbsolute(path, result.pdf);
    const process = try std.process.run(std.testing.allocator, std.testing.io, .{ .argv = &.{ "pdftotext", "-bbox", path, "-" } });
    defer std.testing.allocator.free(process.stderr);
    errdefer std.testing.allocator.free(process.stdout);
    if (!process.term.success()) return error.TextExtractionFailed;
    return process.stdout;
}

fn coordinate(bbox: []const u8, text: []const u8, attribute: []const u8) !f64 {
    const needle = try std.fmt.allocPrint(std.testing.allocator, ">{s}</word>", .{text});
    defer std.testing.allocator.free(needle);
    const end = std.mem.indexOf(u8, bbox, needle) orelse {
        std.log.warn("missing {s} in layout PDF: {s}", .{ text, bbox });
        return error.WordNotFound;
    };
    const start = std.mem.lastIndexOf(u8, bbox[0..end], "<word ") orelse return error.WordNotFound;
    const attributes = bbox[start..end];
    const key = try std.fmt.allocPrint(std.testing.allocator, "{s}=\"", .{attribute});
    defer std.testing.allocator.free(key);
    const value_start = (std.mem.indexOf(u8, attributes, key) orelse return error.AttributeNotFound) + key.len;
    const value_end = std.mem.indexOfScalarPos(u8, attributes, value_start, '"') orelse return error.AttributeNotFound;
    return std.fmt.parseFloat(f64, attributes[value_start..value_end]);
}

test "layout compatibility floats wrap individual lines and clear both sides" {
    const bbox = try render(
        \\<div style="width:180pt"><div style="float:left;width:60pt;height:36pt">Float</div><p>Lineone<br>Linetwo<br>Linethree<br>Linefour</p><p style="clear:both">Cleared</p></div>
    );
    defer std.testing.allocator.free(bbox);
    try std.testing.expectApproxEqAbs(@as(f64, 60), try coordinate(bbox, "Lineone", "xMin"), 0.1);
    try std.testing.expectApproxEqAbs(@as(f64, 60), try coordinate(bbox, "Linethree", "xMin"), 0.1);
    try std.testing.expectApproxEqAbs(@as(f64, 0), try coordinate(bbox, "Linefour", "xMin"), 0.1);
    try std.testing.expect((try coordinate(bbox, "Cleared", "yMin")) > (try coordinate(bbox, "Linefour", "yMin")));
}

test "layout compatibility flex wrapping growth shrinking alignment and order" {
    const bbox = try render(
        \\<div style="display:flex;flex-wrap:wrap;width:160pt;gap:10pt"><div style="width:70pt;height:20pt;flex:none">Wrapone</div><div style="width:70pt;height:20pt;flex:none">Wraptwo</div><div style="width:70pt;height:20pt;flex:none">Wrapthree</div></div>
        \\<div style="display:flex;width:240pt"><div style="flex:1;min-width:0">Growone</div><div style="flex:2;min-width:0">Growtwo</div></div>
        \\<div style="display:flex;width:100pt"><div style="width:80pt;min-width:0">SmallA</div><div style="width:80pt;min-width:0">SmallB</div></div>
        \\<div style="display:flex;width:200pt;height:60pt;align-items:center;justify-content:center"><div style="width:40pt;height:20pt;order:2">Orderedlast</div><div style="width:40pt;height:20pt;order:1">Orderedfirst</div></div>
        \\<div style="display:flex;width:200pt"><div style="width:40pt;order:0">Equalfirst</div><div style="width:40pt;order:-1">Earlier</div><div style="width:40pt;order:0">Equalsecond</div><div style="width:40pt;order:1">Later</div></div>
    );
    defer std.testing.allocator.free(bbox);
    try std.testing.expectApproxEqAbs(@as(f64, 80), try coordinate(bbox, "Wraptwo", "xMin"), 0.1);
    try std.testing.expectApproxEqAbs(@as(f64, 0), try coordinate(bbox, "Wrapthree", "xMin"), 0.1);
    try std.testing.expect((try coordinate(bbox, "Wrapthree", "yMin")) > (try coordinate(bbox, "Wrapone", "yMin")) + 20);
    try std.testing.expectApproxEqAbs(@as(f64, 80), try coordinate(bbox, "Growtwo", "xMin"), 0.1);
    try std.testing.expectApproxEqAbs(@as(f64, 50), try coordinate(bbox, "SmallB", "xMin"), 0.1);
    try std.testing.expectApproxEqAbs(@as(f64, 60), try coordinate(bbox, "Orderedfirst", "xMin"), 0.1);
    try std.testing.expectApproxEqAbs(@as(f64, 100), try coordinate(bbox, "Orderedlast", "xMin"), 0.1);
    try std.testing.expectApproxEqAbs(@as(f64, 0), try coordinate(bbox, "Earlier", "xMin"), 0.1);
    try std.testing.expectApproxEqAbs(@as(f64, 40), try coordinate(bbox, "Equalfirst", "xMin"), 0.1);
    try std.testing.expectApproxEqAbs(@as(f64, 80), try coordinate(bbox, "Equalsecond", "xMin"), 0.1);
    try std.testing.expectApproxEqAbs(@as(f64, 120), try coordinate(bbox, "Later", "xMin"), 0.1);
}

test "layout compatibility grid distributes definite-height rows and handles an empty grid" {
    const bbox = try render(
        \\<div style="display:grid"></div>
        \\<div style="display:grid;height:120pt;grid-template-rows:auto auto"><div>AutoFirst</div><div>AutoSecond</div></div>
        \\<div style="display:grid;height:120pt;grid-template-rows:20pt 20pt;align-content:center"><div>CenterFirst</div><div>CenterSecond</div></div>
        \\<div style="display:grid;height:120pt;grid-template-rows:20pt 20pt;align-content:space-between"><div>BetweenFirst</div><div>BetweenSecond</div></div>
    );
    defer std.testing.allocator.free(bbox);
    try std.testing.expectApproxEqAbs(@as(f64, 60), (try coordinate(bbox, "AutoSecond", "yMin")) - (try coordinate(bbox, "AutoFirst", "yMin")), 0.1);
    try std.testing.expectApproxEqAbs(@as(f64, 160), (try coordinate(bbox, "CenterFirst", "yMin")) - (try coordinate(bbox, "AutoFirst", "yMin")), 0.1);
    try std.testing.expectApproxEqAbs(@as(f64, 20), (try coordinate(bbox, "CenterSecond", "yMin")) - (try coordinate(bbox, "CenterFirst", "yMin")), 0.1);
    try std.testing.expectApproxEqAbs(@as(f64, 100), (try coordinate(bbox, "BetweenSecond", "yMin")) - (try coordinate(bbox, "BetweenFirst", "yMin")), 0.1);
}

test "layout compatibility grid distributes columns according to justify-content" {
    const bbox = try render(
        \\<div style="display:grid;width:200pt;grid-template-columns:40pt 40pt;justify-content:center"><div>A</div><div>B</div></div>
        \\<div style="display:grid;width:200pt;grid-template-columns:40pt 40pt;justify-content:space-between"><div>C</div><div>D</div></div>
        \\<div style="display:grid;width:200pt;grid-template-columns:auto auto;justify-content:start"><div style="width:30pt"></div><div style="width:30pt">E</div></div>
        \\<div style="display:grid;width:200pt;grid-template-columns:auto auto;justify-content:stretch"><div style="width:30pt"></div><div style="width:30pt">F</div></div>
    );
    defer std.testing.allocator.free(bbox);
    try std.testing.expectApproxEqAbs(@as(f64, 60), try coordinate(bbox, "A", "xMin"), 0.1);
    try std.testing.expectApproxEqAbs(@as(f64, 100), try coordinate(bbox, "B", "xMin"), 0.1);
    try std.testing.expectApproxEqAbs(@as(f64, 160), try coordinate(bbox, "D", "xMin"), 0.1);
    try std.testing.expectApproxEqAbs(@as(f64, 30), try coordinate(bbox, "E", "xMin"), 0.1);
    try std.testing.expectApproxEqAbs(@as(f64, 100), try coordinate(bbox, "F", "xMin"), 0.1);
}

test "layout compatibility fit-content grid columns respect caps and automatic minimums" {
    const bbox = try render(
        \\<div style="display:grid;width:200pt;grid-template-columns:fit-content(60pt) 1fr"><div>Alpha Beta Gamma</div><div>AfterCap</div></div>
        \\<div style="display:grid;width:200pt;grid-template-columns:fit-content(25%) 1fr"><div>Alpha Beta Gamma</div><div>AfterPercent</div></div>
        \\<div style="display:grid;width:200pt;grid-template-columns:fit-content(5pt) 1fr;column-gap:10pt"><div>Unbreakableword</div><div>AfterMinimum</div></div>
    );
    defer std.testing.allocator.free(bbox);
    try std.testing.expectApproxEqAbs(@as(f64, 60), try coordinate(bbox, "AfterCap", "xMin"), 0.1);
    try std.testing.expectApproxEqAbs(@as(f64, 50), try coordinate(bbox, "AfterPercent", "xMin"), 0.1);
    const minimum_start = try coordinate(bbox, "Unbreakableword", "xMin");
    const minimum_end = try coordinate(bbox, "Unbreakableword", "xMax");
    const next_start = try coordinate(bbox, "AfterMinimum", "xMin");
    try std.testing.expect(minimum_end - minimum_start > 5);
    try std.testing.expectApproxEqAbs(@as(f64, 10), next_start - minimum_end, 0.5);
}

test "layout compatibility grid reserves definite cells before auto placement" {
    const bbox = try render(
        \\<div style="display:grid;width:100pt;grid-template-columns:50pt 50pt;grid-auto-rows:20pt"><div>A</div><div style="grid-column:1;grid-row:1">B</div><div>C</div></div>
        \\<div style="display:grid;width:100pt;grid-template-columns:50pt 50pt;grid-auto-rows:20pt"><div>D</div><div style="grid-row:1">E</div></div>
    );
    defer std.testing.allocator.free(bbox);
    try std.testing.expectApproxEqAbs(@as(f64, 50), try coordinate(bbox, "A", "xMin"), 0.1);
    try std.testing.expectApproxEqAbs(@as(f64, 0), try coordinate(bbox, "B", "xMin"), 0.1);
    try std.testing.expectApproxEqAbs(@as(f64, 20), (try coordinate(bbox, "C", "yMin")) - (try coordinate(bbox, "B", "yMin")), 0.1);
    try std.testing.expectApproxEqAbs(@as(f64, 50), try coordinate(bbox, "D", "xMin"), 0.1);
    try std.testing.expectApproxEqAbs(@as(f64, 0), try coordinate(bbox, "E", "xMin"), 0.1);
}

test "layout compatibility grid creates implicit columns for placement and column flow" {
    const bbox = try render(
        \\<div style="display:grid;width:200pt;grid-template-columns:40pt;grid-auto-columns:30pt"><div style="grid-column:4">Far</div><div>First</div><div>Second</div></div>
        \\<div style="display:grid;width:200pt;grid-template-columns:40pt;grid-auto-columns:30pt;grid-auto-flow:column;grid-template-rows:20pt 20pt"><div>A</div><div>B</div><div>C</div><div>D</div><div>E</div></div>
        \\<div style="display:grid;width:200pt;grid-template-columns:40pt;grid-auto-columns:minmax(0,.25fr) 30pt"><div style="grid-column:2">X1</div><div style="grid-column:3">X2</div><div style="grid-column:4">X3</div></div>
    );
    defer std.testing.allocator.free(bbox);
    try std.testing.expectApproxEqAbs(@as(f64, 100), try coordinate(bbox, "Far", "xMin"), 0.1);
    try std.testing.expectApproxEqAbs(@as(f64, 0), try coordinate(bbox, "First", "xMin"), 0.1);
    try std.testing.expectApproxEqAbs(@as(f64, 40), try coordinate(bbox, "Second", "xMin"), 0.1);
    try std.testing.expectApproxEqAbs(@as(f64, 40), try coordinate(bbox, "C", "xMin"), 0.1);
    try std.testing.expectApproxEqAbs(@as(f64, 70), try coordinate(bbox, "E", "xMin"), 0.1);
    try std.testing.expectApproxEqAbs(@as(f64, 40), try coordinate(bbox, "X1", "xMin"), 0.1);
    try std.testing.expectApproxEqAbs(@as(f64, 72.5), try coordinate(bbox, "X2", "xMin"), 0.1);
    try std.testing.expectApproxEqAbs(@as(f64, 102.5), try coordinate(bbox, "X3", "xMin"), 0.1);
}

test "layout compatibility grid sizes implicit row tracks" {
    const bbox = try render(
        \\<div style="display:grid;width:160pt;height:200pt;grid-template-rows:40pt;grid-auto-rows:minmax(0,.25fr) 30pt"><div>RowA</div><div>RowB</div><div>RowC</div><div>RowD</div></div>
        \\<div style="display:grid;width:160pt;height:80pt;grid-auto-rows:minmax(0,1fr)"><div style="height:100pt">TallItem</div><div>FollowingRow</div></div>
        \\<div style="display:grid;width:160pt;height:80pt;grid-auto-rows:minmax(1pt,2pt)"><div style="grid-row:1">Near</div><div style="grid-row:40">Far</div></div>
    );
    defer std.testing.allocator.free(bbox);
    const top = try coordinate(bbox, "RowA", "yMin");
    try std.testing.expectApproxEqAbs(@as(f64, 40), (try coordinate(bbox, "RowB", "yMin")) - top, 0.1);
    try std.testing.expectApproxEqAbs(@as(f64, 72.5), (try coordinate(bbox, "RowC", "yMin")) - top, 0.1);
    try std.testing.expectApproxEqAbs(@as(f64, 102.5), (try coordinate(bbox, "RowD", "yMin")) - top, 0.1);
    try std.testing.expectApproxEqAbs(@as(f64, 40), (try coordinate(bbox, "FollowingRow", "yMin")) - (try coordinate(bbox, "TallItem", "yMin")), 0.1);
    try std.testing.expectApproxEqAbs(@as(f64, 78), (try coordinate(bbox, "Far", "yMin")) - (try coordinate(bbox, "Near", "yMin")), 0.1);
}

test "layout compatibility grid resolves negative lines and spans from the end" {
    const bbox = try render(
        \\<div style="display:grid;width:160pt;grid-template-columns:40pt 50pt 60pt;grid-template-rows:20pt 30pt 40pt"><div style="grid-column:-2 / -1;grid-row:-2 / -1">Last</div><div style="grid-column:span 2 / -2;grid-row:1">Span</div><div style="grid-column:auto / -1;grid-row:2">End</div></div>
    );
    defer std.testing.allocator.free(bbox);
    try std.testing.expectApproxEqAbs(@as(f64, 90), try coordinate(bbox, "Last", "xMin"), 0.1);
    try std.testing.expectApproxEqAbs(@as(f64, 0), try coordinate(bbox, "Span", "xMin"), 0.1);
    try std.testing.expectApproxEqAbs(@as(f64, 90), try coordinate(bbox, "End", "xMin"), 0.1);
    try std.testing.expectApproxEqAbs(@as(f64, 50), (try coordinate(bbox, "Last", "yMin")) - (try coordinate(bbox, "Span", "yMin")), 0.1);
    try std.testing.expectApproxEqAbs(@as(f64, 20), (try coordinate(bbox, "End", "yMin")) - (try coordinate(bbox, "Span", "yMin")), 0.1);
}

test "layout compatibility grid line longhands override shorthands" {
    const bbox = try render(
        \\<div style="display:grid;width:200pt;grid-template-columns:40pt 50pt 60pt 30pt;grid-template-rows:20pt 30pt 40pt"><div style="grid-column:1 / span 2;grid-column-start:2;grid-column-end:4;grid-row-start:1">Alpha</div><div style="grid-column-start:1;grid-row-start:span 2;grid-row-end:4">Beta</div><div style="grid-column-start:span 2;grid-column-end:-1;grid-row-start:2">Gamma</div></div>
    );
    defer std.testing.allocator.free(bbox);
    try std.testing.expectApproxEqAbs(@as(f64, 40), try coordinate(bbox, "Alpha", "xMin"), 0.1);
    try std.testing.expectApproxEqAbs(@as(f64, 0), try coordinate(bbox, "Beta", "xMin"), 0.1);
    try std.testing.expectApproxEqAbs(@as(f64, 90), try coordinate(bbox, "Gamma", "xMin"), 0.1);
    try std.testing.expectApproxEqAbs(@as(f64, 20), (try coordinate(bbox, "Beta", "yMin")) - (try coordinate(bbox, "Alpha", "yMin")), 0.1);
}

test "layout compatibility grid area shorthand and none template" {
    const bbox = try render(
        \\<div style="display:grid;width:200pt;grid-template-columns:40pt 50pt 60pt;grid-template-rows:20pt 30pt 40pt"><div style="grid-area:2 / 2 / span 2 / span 2">Alpha</div><div style="grid-area:3 / 1">Beta</div><div style="grid-area:2 / 1 / 3 / 2;grid-area:1 / 3">Gamma</div></div>
        \\<div style="display:grid;width:180pt;grid-template-columns:20pt 20pt;grid-template-columns:none;grid-auto-columns:30pt;grid-template-rows:40pt;grid-template-rows:none;grid-auto-rows:25pt"><div style="grid-area:1 / 2">Delta</div><div style="grid-area:2 / 1">Epsilon</div></div>
    );
    defer std.testing.allocator.free(bbox);
    try std.testing.expectApproxEqAbs(@as(f64, 40), try coordinate(bbox, "Alpha", "xMin"), 0.1);
    try std.testing.expectApproxEqAbs(@as(f64, 0), try coordinate(bbox, "Beta", "xMin"), 0.1);
    try std.testing.expectApproxEqAbs(@as(f64, 90), try coordinate(bbox, "Gamma", "xMin"), 0.1);
    try std.testing.expectApproxEqAbs(@as(f64, 30), try coordinate(bbox, "Delta", "xMin"), 0.1);
    try std.testing.expectApproxEqAbs(@as(f64, 25), (try coordinate(bbox, "Epsilon", "yMin")) - (try coordinate(bbox, "Delta", "yMin")), 0.1);
}

test "layout compatibility grid named areas" {
    const bbox = try render(
        \\<div style="display:grid;width:160pt;grid-template-columns:40pt 50pt 60pt;grid-template-rows:20pt 30pt 40pt;grid-template-areas:'head head head' 'side main main' 'side foot foot'"><div style="grid-area:head">Header</div><div style="grid-area:side">Sidebar</div><div style="grid-area:main">Main</div><div style="grid-column:foot-start / foot-end;grid-row:foot">Footer</div></div>
        \\<div style="display:grid;width:160pt;height:80pt;grid-template-areas:'one two' 'one two';grid-auto-columns:30pt;grid-auto-rows:20pt"><div style="grid-area:one">First</div><div style="grid-area:two">Second</div></div>
    );
    defer std.testing.allocator.free(bbox);
    try std.testing.expectApproxEqAbs(@as(f64, 40), try coordinate(bbox, "Main", "xMin"), 0.1);
    try std.testing.expectApproxEqAbs(@as(f64, 40), try coordinate(bbox, "Footer", "xMin"), 0.1);
    try std.testing.expectApproxEqAbs(@as(f64, 50), (try coordinate(bbox, "Footer", "yMin")) - (try coordinate(bbox, "Header", "yMin")), 0.1);
    try std.testing.expectApproxEqAbs(@as(f64, 30), try coordinate(bbox, "Second", "xMin"), 0.1);
}

test "layout compatibility grid named lines and implicit names" {
    const bbox = try render(
        \\<div style="display:grid;width:160pt;grid-template-columns:[start left] 40pt repeat(2,[part] 50pt) [finish];grid-template-rows:[top] 20pt [middle] 30pt [bottom]"><div style="grid-column:part / finish;grid-row:top">Alpha</div><div style="grid-column:start / part;grid-row:middle / bottom">Beta</div><div style="grid-column:part 2 / finish;grid-row:middle">Gamma</div></div>
        \\<div style="display:grid;width:160pt;grid-template-columns:[start] 40pt repeat(2,[part] 50pt) [finish]"><div style="grid-column:part -1">Last</div></div>
        \\<div style="display:grid;width:160pt;grid-template-columns:30pt;grid-auto-columns:20pt;grid-auto-rows:20pt"><div style="grid-column:missing">Delta</div><div>Anchor</div></div>
    );
    defer std.testing.allocator.free(bbox);
    try std.testing.expectApproxEqAbs(@as(f64, 40), try coordinate(bbox, "Alpha", "xMin"), 0.1);
    try std.testing.expectApproxEqAbs(@as(f64, 0), try coordinate(bbox, "Beta", "xMin"), 0.1);
    try std.testing.expectApproxEqAbs(@as(f64, 90), try coordinate(bbox, "Gamma", "xMin"), 0.1);
    try std.testing.expectApproxEqAbs(@as(f64, 90), try coordinate(bbox, "Last", "xMin"), 0.1);
    try std.testing.expectApproxEqAbs(@as(f64, 50), try coordinate(bbox, "Delta", "xMin"), 0.1);
    try std.testing.expectApproxEqAbs(@as(f64, 0), try coordinate(bbox, "Anchor", "xMin"), 0.1);
}

test "layout compatibility grid intrinsic columns in strict mode" {
    const bbox = try render(
        \\<div style="display:grid;width:300pt;grid-template-columns:min-content max-content 40pt;justify-content:start;column-gap:5pt"><div>Short Longword</div><div>One Two Three</div><div>End</div></div>
    );
    defer std.testing.allocator.free(bbox);
    try std.testing.expectApproxEqAbs(@as(f64, 5), (try coordinate(bbox, "One", "xMin")) - (try coordinate(bbox, "Longword", "xMax")), 0.1);
    try std.testing.expectApproxEqAbs(@as(f64, 5), (try coordinate(bbox, "End", "xMin")) - (try coordinate(bbox, "Three", "xMax")), 0.1);
}

test "layout compatibility grid spanning intrinsic and fixed columns" {
    const bbox = try render(
        \\<div style="display:grid;width:300pt;grid-template-columns:min-content 40pt 20pt;justify-content:start;column-gap:5pt"><div style="grid-column:1 / 3">Tiny Longlonglongword</div><div>Probe</div></div>
        \\<div style="display:grid;width:300pt;grid-template-columns:40pt max-content 20pt;justify-content:start;column-gap:5pt"><div style="grid-column:1 / 3">Alpha Beta Gamma Delta</div><div>End</div></div>
    );
    defer std.testing.allocator.free(bbox);
    try std.testing.expectApproxEqAbs(@as(f64, 5), (try coordinate(bbox, "Probe", "xMin")) - (try coordinate(bbox, "Longlonglongword", "xMax")), 0.1);
    try std.testing.expectApproxEqAbs(@as(f64, 5), (try coordinate(bbox, "End", "xMin")) - (try coordinate(bbox, "Delta", "xMax")), 0.1);
}

test "layout compatibility grid spanning multiple intrinsic columns" {
    const bbox = try render(
        \\<div style="display:grid;width:300pt;grid-template-columns:min-content min-content 20pt;justify-content:start;column-gap:5pt"><div style="grid-column:1 / 3">Tiny Longlonglongword</div><div>Probe</div></div>
        \\<div style="display:grid;width:300pt;grid-template-columns:max-content max-content 20pt;justify-content:start;column-gap:5pt"><div style="grid-column:1 / 3">Alpha Beta Gamma Delta</div><div>End</div></div>
    );
    defer std.testing.allocator.free(bbox);
    try std.testing.expectApproxEqAbs(@as(f64, 5), (try coordinate(bbox, "Probe", "xMin")) - (try coordinate(bbox, "Longlonglongword", "xMax")), 0.1);
    try std.testing.expectApproxEqAbs(@as(f64, 5), (try coordinate(bbox, "End", "xMin")) - (try coordinate(bbox, "Delta", "xMax")), 0.1);
}

test "layout compatibility grid fractional tracks spanning and explicit placement" {
    const bbox = try render(
        \\<div style="display:grid;width:200pt;grid-template-columns:40pt minmax(0,2fr) minmax(0,1fr);grid-template-rows:20pt 20pt;gap:5pt 10pt"><div style="grid-column:2 / span 2;grid-row:1">Spanning</div><div style="grid-column:1;grid-row:2">Secondrow</div><div style="grid-column:3;grid-row:2">Thirdcolumn</div></div>
        \\<div style="display:grid;width:180pt;grid-template-columns:repeat(3,minmax(0,1fr));gap:0"><div>RepA</div><div>RepB</div><div>RepC</div></div>
    );
    defer std.testing.allocator.free(bbox);
    try std.testing.expectApproxEqAbs(@as(f64, 50), try coordinate(bbox, "Spanning", "xMin"), 0.1);
    try std.testing.expectApproxEqAbs(@as(f64, 0), try coordinate(bbox, "Secondrow", "xMin"), 0.1);
    try std.testing.expectApproxEqAbs(@as(f64, 153.333333), try coordinate(bbox, "Thirdcolumn", "xMin"), 0.1);
    try std.testing.expectApproxEqAbs(@as(f64, 25), (try coordinate(bbox, "Secondrow", "yMin")) - (try coordinate(bbox, "Spanning", "yMin")), 0.1);
    try std.testing.expectApproxEqAbs(@as(f64, 120), try coordinate(bbox, "RepC", "xMin"), 0.1);
}

test "layout compatibility grid flexible tracks honor minima and fractional sums" {
    const bbox = try render(
        \\<div style="display:grid;width:200pt;grid-template-columns:minmax(70pt,1fr) 1fr"><div>Balanced</div><div>BalancedNext</div></div>
        \\<div style="display:grid;width:200pt;grid-template-columns:minmax(150pt,1fr) 1fr"><div>Minimum</div><div>MinimumNext</div></div>
        \\<div style="display:grid;width:200pt;grid-template-columns:minmax(0,.25fr) minmax(0,.25fr)"><div>Fraction</div><div>FractionNext</div></div>
    );
    defer std.testing.allocator.free(bbox);
    try std.testing.expectApproxEqAbs(@as(f64, 100), try coordinate(bbox, "BalancedNext", "xMin"), 0.1);
    try std.testing.expectApproxEqAbs(@as(f64, 150), try coordinate(bbox, "MinimumNext", "xMin"), 0.1);
    try std.testing.expectApproxEqAbs(@as(f64, 50), try coordinate(bbox, "FractionNext", "xMin"), 0.1);
}

test "layout compatibility grid automatic minmax minima match fractional tracks" {
    const bbox = try render(
        \\<div style="display:grid;width:200pt;grid-template-columns:minmax(auto,1fr) 1fr"><div style="width:140pt"></div><div>AutoMinimum</div></div>
        \\<div style="display:grid;width:200pt;grid-template-columns:minmax(auto,1fr) 1fr"><div style="min-width:0">VeryLongUnbreakableText</div><div>ZeroMinimum</div></div>
    );
    defer std.testing.allocator.free(bbox);
    try std.testing.expectApproxEqAbs(@as(f64, 140), try coordinate(bbox, "AutoMinimum", "xMin"), 0.1);
    try std.testing.expectApproxEqAbs(@as(f64, 100), try coordinate(bbox, "ZeroMinimum", "xMin"), 0.1);
}

test "layout compatibility grid flexible rows honor minima and fractional sums" {
    const bbox = try render(
        \\<div style="display:grid;width:100pt;height:120pt;grid-template-rows:minmax(42pt,1fr) 1fr"><div>BalancedRow</div><div>BalancedNextRow</div></div>
        \\<div style="display:grid;width:100pt;height:120pt;grid-template-rows:minmax(90pt,1fr) 1fr"><div>MinimumRow</div><div>MinimumNextRow</div></div>
        \\<div style="display:grid;width:100pt;height:120pt;grid-template-rows:.25fr .25fr"><div>FractionRow</div><div>FractionNextRow</div></div>
    );
    defer std.testing.allocator.free(bbox);
    try std.testing.expectApproxEqAbs(@as(f64, 60), (try coordinate(bbox, "BalancedNextRow", "yMin")) - (try coordinate(bbox, "BalancedRow", "yMin")), 0.1);
    try std.testing.expectApproxEqAbs(@as(f64, 90), (try coordinate(bbox, "MinimumNextRow", "yMin")) - (try coordinate(bbox, "MinimumRow", "yMin")), 0.1);
    try std.testing.expectApproxEqAbs(@as(f64, 30), (try coordinate(bbox, "FractionNextRow", "yMin")) - (try coordinate(bbox, "FractionRow", "yMin")), 0.1);
}

test "layout compatibility grid minmax percentage minima use container dimensions" {
    const bbox = try render(
        \\<div style="display:grid;width:200pt;grid-template-columns:minmax(75%,1fr) 1fr"><div>PercentFirst</div><div>PercentNext</div></div>
        \\<div style="display:grid;width:200pt;grid-template-columns:minmax(50%,80pt) 1fr"><div>CappedFirst</div><div>CappedSecond</div></div>
        \\<div style="display:grid;width:100pt;height:120pt;grid-template-rows:minmax(75%,1fr) 1fr"><div>PercentRow</div><div>PercentNextRow</div></div>
    );
    defer std.testing.allocator.free(bbox);
    try std.testing.expectApproxEqAbs(@as(f64, 150), try coordinate(bbox, "PercentNext", "xMin"), 0.1);
    try std.testing.expectApproxEqAbs(@as(f64, 100), try coordinate(bbox, "CappedSecond", "xMin"), 0.1);
    try std.testing.expectApproxEqAbs(@as(f64, 90), (try coordinate(bbox, "PercentNextRow", "yMin")) - (try coordinate(bbox, "PercentRow", "yMin")), 0.1);
}

test "layout compatibility fixed grid rows do not expand for overflowing items" {
    const bbox = try render(
        \\<div style="display:grid;width:100pt;grid-template-rows:20pt 20pt"><div style="height:50pt">TallFirst</div><div>FixedSecond</div></div>
        \\<div style="display:grid;width:100pt;grid-template-rows:20pt auto"><div style="grid-column:1;grid-row:1 / span 2;height:60pt">SpanningTall</div><div style="grid-column:1;grid-row:2">AutoSecond</div></div>
    );
    defer std.testing.allocator.free(bbox);
    try std.testing.expectApproxEqAbs(@as(f64, 20), (try coordinate(bbox, "FixedSecond", "yMin")) - (try coordinate(bbox, "TallFirst", "yMin")), 0.1);
    try std.testing.expectApproxEqAbs(@as(f64, 20), (try coordinate(bbox, "AutoSecond", "yMin")) - (try coordinate(bbox, "SpanningTall", "yMin")), 0.1);
}

test "layout compatibility bounded grid tracks grow only within available space" {
    const bbox = try render(
        \\<div style="display:grid;width:80pt;grid-template-columns:minmax(40pt,100pt) minmax(0,1fr)"><div>A</div><div>TightNext</div></div>
        \\<div style="display:grid;width:150pt;grid-template-columns:minmax(40pt,100pt) minmax(80pt,100pt)"><div>B</div><div>SharedNext</div></div>
        \\<div style="display:grid;width:200pt;grid-template-columns:minmax(40pt,100pt) minmax(0,1fr)"><div>C</div><div>CappedNext</div></div>
        \\<div style="display:grid;width:100pt;height:80pt;grid-template-rows:minmax(30pt,100pt) 1fr"><div>TopRow</div><div>NextRow</div></div>
    );
    defer std.testing.allocator.free(bbox);
    try std.testing.expectApproxEqAbs(@as(f64, 80), try coordinate(bbox, "TightNext", "xMin"), 0.1);
    try std.testing.expectApproxEqAbs(@as(f64, 55), try coordinate(bbox, "SharedNext", "xMin"), 0.1);
    try std.testing.expectApproxEqAbs(@as(f64, 100), try coordinate(bbox, "CappedNext", "xMin"), 0.1);
    try std.testing.expectApproxEqAbs(@as(f64, 68), (try coordinate(bbox, "NextRow", "yMin")) - (try coordinate(bbox, "TopRow", "yMin")), 0.1);
}

test "layout compatibility column reversal and cross alignment" {
    const bbox = try render(
        \\<div style="display:flex;flex-direction:column-reverse;width:100pt;height:100pt;gap:10pt;align-items:center"><div style="width:30pt;height:20pt;flex:none">RevA</div><div style="width:30pt;height:20pt;flex:none">RevB</div></div>
    );
    defer std.testing.allocator.free(bbox);
    try std.testing.expectApproxEqAbs(@as(f64, 35), try coordinate(bbox, "RevA", "xMin"), 0.1);
    try std.testing.expectApproxEqAbs(@as(f64, 30), (try coordinate(bbox, "RevA", "yMin")) - (try coordinate(bbox, "RevB", "yMin")), 0.1);
    try std.testing.expect((try coordinate(bbox, "RevB", "yMin")) > 49);
}
