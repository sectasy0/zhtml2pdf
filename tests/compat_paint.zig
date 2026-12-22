const std = @import("std");
const api = @import("zhtml2pdf");

const policy: api.RenderPolicy = .{ .worker_path = "./zig-out/bin/zhtml2pdf", .strict_css = 1 };
const path = "compat-paint-result.pdf";

fn render(html: []const u8) !*api.RenderResult {
    var result: ?*api.RenderResult = null;
    const status = api.zhtml2pdf_render(null, html.ptr, html.len, null, null, &policy, &result);
    const output = result orelse return error.MissingRenderResult;
    errdefer api.zhtml2pdf_result_free(output);
    try std.testing.expectEqual(status, output.status);
    return output;
}

fn inspect(html: []const u8, raster: bool) ![]u8 {
    return inspectPage(html, raster, 1);
}

fn inspectPage(html: []const u8, raster: bool, page: usize) ![]u8 {
    const result = try render(html);
    defer api.zhtml2pdf_result_free(result);
    if (result.status != .ok) std.log.warn("paint compatibility render: {s}", .{result.message});
    try std.testing.expectEqual(api.RenderStatus.ok, result.status);
    const cwd = try std.process.currentPathAlloc(std.testing.io, std.testing.allocator);
    defer std.testing.allocator.free(cwd);
    const absolute = try std.fs.path.join(std.testing.allocator, &.{ cwd, path });
    defer std.testing.allocator.free(absolute);
    try api.file_io.writeFileAbsolute(absolute, result.pdf);
    defer std.Io.Dir.cwd().deleteFile(std.testing.io, path) catch {};
    const page_number = try std.fmt.allocPrint(std.testing.allocator, "{d}", .{page});
    defer std.testing.allocator.free(page_number);
    const args = if (raster)
        &[_][]const u8{ "pdftoppm", "-r", "72", "-f", page_number, "-l", page_number, "-singlefile", absolute }
    else
        &[_][]const u8{ "pdftotext", "-layout", absolute, "-" };
    const output = try std.process.run(std.testing.allocator, std.testing.io, .{ .argv = args });
    defer std.testing.allocator.free(output.stderr);
    errdefer std.testing.allocator.free(output.stdout);
    try std.testing.expect(output.term.success());
    return output.stdout;
}

fn pixel(ppm: []const u8, x: usize, y: usize) ![3]u8 {
    var cursor: usize = 0;
    var words: [4][]const u8 = undefined;
    for (&words) |*word| {
        while (cursor < ppm.len and std.ascii.isWhitespace(ppm[cursor])) cursor += 1;
        const start = cursor;
        while (cursor < ppm.len and !std.ascii.isWhitespace(ppm[cursor])) cursor += 1;
        if (start == cursor) return error.InvalidPpm;
        word.* = ppm[start..cursor];
    }
    if (!std.mem.eql(u8, words[0], "P6") or !std.mem.eql(u8, words[3], "255")) return error.InvalidPpm;
    const width = try std.fmt.parseInt(usize, words[1], 10);
    const height = try std.fmt.parseInt(usize, words[2], 10);
    if (x >= width or y >= height or cursor >= ppm.len) return error.InvalidPpm;
    cursor += 1;
    const offset = cursor + (y * width + x) * 3;
    if (offset + 3 > ppm.len) return error.InvalidPpm;
    return .{ ppm[offset], ppm[offset + 1], ppm[offset + 2] };
}

fn dataSvg(color: []const u8) ![]u8 {
    const svg = try std.fmt.allocPrint(std.testing.allocator, "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"8\" height=\"8\"><rect width=\"8\" height=\"8\" fill=\"{s}\"/></svg>", .{color});
    defer std.testing.allocator.free(svg);
    const encoded = try std.testing.allocator.alloc(u8, std.base64.standard.Encoder.calcSize(svg.len));
    defer std.testing.allocator.free(encoded);
    _ = std.base64.standard.Encoder.encode(encoded, svg);
    return std.mem.concat(std.testing.allocator, u8, &.{ "data:image/svg+xml;base64,", encoded });
}

test "compatibility paints multiple sized repeated backgrounds in layer order" {
    const red = try dataSvg("red");
    defer std.testing.allocator.free(red);
    const blue = try dataSvg("blue");
    defer std.testing.allocator.free(blue);
    const html = try std.fmt.allocPrint(std.testing.allocator, "<style>@page{{size:120pt 120pt;margin:0}}body{{margin:0}}div{{width:40pt;height:40pt;background-image:url('{s}'),url('{s}');background-size:10pt 10pt,40pt 40pt;background-repeat:repeat-x,no-repeat}}</style><div></div>", .{ red, blue });
    defer std.testing.allocator.free(html);
    const ppm = try inspect(html, true);
    defer std.testing.allocator.free(ppm);
    const first = try pixel(ppm, 5, 5);
    const repeated = try pixel(ppm, 15, 5);
    const underneath = try pixel(ppm, 5, 15);
    try std.testing.expect(first[0] > 200 and first[2] < 40);
    try std.testing.expect(repeated[0] > 200 and repeated[2] < 40);
    try std.testing.expect(underneath[2] > 200 and underneath[0] < 40);
}

test "compatibility stretches auto grid tracks after fractional sizing" {
    const ppm = try inspect("<style>@page{size:240pt 100pt;margin:0}body{margin:0}.grid{display:grid;width:200pt;grid-template-columns:.25fr auto;gap:3pt}.red{height:20pt;background:red}</style><div class='grid'><div></div><div class='red'></div></div>", true);
    defer std.testing.allocator.free(ppm);
    const before = try pixel(ppm, 20, 10);
    const stretched = try pixel(ppm, 190, 10);
    try std.testing.expect(before[0] > 240 and before[1] > 240 and before[2] > 240);
    try std.testing.expect(stretched[0] > 200 and stretched[1] < 40 and stretched[2] < 40);
}

test "compatibility applies 2d transform and origin" {
    const ppm = try inspect("<style>@page{size:120pt 120pt;margin:0}body{margin:0}div{width:10pt;height:10pt;background:red;transform:translate(20pt,0) scale(2);transform-origin:0 0}</style><div></div>", true);
    defer std.testing.allocator.free(ppm);
    const before = try pixel(ppm, 5, 5);
    const moved = try pixel(ppm, 25, 5);
    try std.testing.expect(before[0] > 240 and before[1] > 240);
    try std.testing.expect(moved[0] > 200 and moved[1] < 40);
}

test "compatibility applies skew and paints zero scale invisibly" {
    const ppm = try inspect("<style>@page{size:120pt 120pt;margin:0}body{margin:0}div{width:10pt;height:10pt}.skew{background:red;transform:skewX(45deg);transform-origin:0 0}.zero{background:red;transform:scale(0)}.after{background:blue}</style><div class='skew'></div><div class='zero'></div><div class='after'></div>", true);
    defer std.testing.allocator.free(ppm);
    const skewed = try pixel(ppm, 15, 8);
    const invisible = try pixel(ppm, 5, 15);
    const after = try pixel(ppm, 5, 25);
    try std.testing.expect(skewed[0] > 200 and skewed[1] < 40);
    try std.testing.expect(invisible[0] > 240 and invisible[1] > 240 and invisible[2] > 240);
    try std.testing.expect(after[2] > 200 and after[0] < 40);
}

test "compatibility projects 3d rotation without perspective" {
    const ppm = try inspect("<style>@page{size:120pt 120pt;margin:0}body{margin:0}div{width:40pt;height:40pt;transform-origin:0 0}.x{background:red;transform:rotateX(60deg)}.y{background:blue;transform:translate3d(20pt,0,0) rotateY(60deg)}</style><div class='x'></div><div class='y'></div>", true);
    defer std.testing.allocator.free(ppm);
    const red = try pixel(ppm, 10, 10);
    const red_outside = try pixel(ppm, 10, 30);
    const blue = try pixel(ppm, 25, 50);
    const blue_outside = try pixel(ppm, 45, 50);
    try std.testing.expect(red[0] > 200 and red[1] < 40);
    try std.testing.expect(red_outside[0] > 240 and red_outside[1] > 240);
    try std.testing.expect(blue[2] > 200 and blue[0] < 40);
    try std.testing.expect(blue_outside[0] > 240 and blue_outside[2] > 240);
}

test "compatibility composes 3d rotations and translations before projection" {
    const ppm = try inspect("<style>@page{size:120pt 120pt;margin:0}body{margin:0}div{width:40pt;height:40pt;transform-origin:0 0}.combined{background:red;transform:rotateY(60deg) rotateX(60deg) translate(10pt,0)}.identity{background:blue;transform:rotateX(90deg) rotateX(-90deg)}.depth{background:blue;transform:rotate3d(0,2,0,60deg) scaleZ(2) translate3d(0,0,20pt)}</style><div class='combined'></div><div class='identity'></div><div class='depth'></div>", true);
    defer std.testing.allocator.free(ppm);
    const inside = try pixel(ppm, 25, 10);
    const outside = try pixel(ppm, 10, 10);
    const identity = try pixel(ppm, 35, 70);
    const depth = try pixel(ppm, 38, 90);
    const before_depth = try pixel(ppm, 25, 90);
    try std.testing.expect(inside[0] > 200 and inside[1] < 40);
    try std.testing.expect(outside[0] > 240 and outside[1] > 240);
    try std.testing.expect(identity[2] > 200 and identity[0] < 40);
    try std.testing.expect(depth[2] > 200 and depth[0] < 40);
    try std.testing.expect(before_depth[0] > 240 and before_depth[2] > 240);
}

test "compatibility projects arbitrary axis rotation as the equivalent affine matrix" {
    const rotated = try inspect("<style>@page{size:120pt 120pt;margin:0}body{margin:0}div{width:40pt;height:40pt;background:red;transform-origin:0 0;transform:translate(20pt,0) rotate3d(1,1,1,60deg)}</style><div></div>", true);
    defer std.testing.allocator.free(rotated);
    const affine = try inspect("<style>@page{size:120pt 120pt;margin:0}body{margin:0}div{width:40pt;height:40pt;background:red;transform-origin:0 0;transform:translate(20pt,0) matrix(.666666667,.666666667,-.333333333,.666666667,0,0)}</style><div></div>", true);
    defer std.testing.allocator.free(affine);
    for ([_][2]usize{ .{ 20, 20 }, .{ 25, 30 }, .{ 10, 5 }, .{ 40, 10 }, .{ 40, 45 } }) |point|
        try std.testing.expectEqual(try pixel(affine, point[0], point[1]), try pixel(rotated, point[0], point[1]));
}

test "compatibility composes affine matrix3d with depth translations" {
    const matrix = try inspect("<style>@page{size:120pt 120pt;margin:0}body{margin:0}div{width:40pt;height:40pt;background:red;transform-origin:0 0;transform:matrix3d(.5,0,-.866025403784,0,0,1,0,0,.866025403784,0,.5,0,20,0,0,1) translateZ(20px)}</style><div></div>", true);
    defer std.testing.allocator.free(matrix);
    const functions = try inspect("<style>@page{size:120pt 120pt;margin:0}body{margin:0}div{width:40pt;height:40pt;background:red;transform-origin:0 0;transform:translate(20px,0) rotateY(60deg) translateZ(20px)}</style><div></div>", true);
    defer std.testing.allocator.free(functions);
    for ([_][2]usize{ .{ 20, 10 }, .{ 30, 10 }, .{ 40, 20 }, .{ 50, 20 }, .{ 60, 10 } }) |point|
        try std.testing.expectEqual(try pixel(functions, point[0], point[1]), try pixel(matrix, point[0], point[1]));
}

test "compatibility hides singular affine matrix3d" {
    const ppm = try inspect("<style>@page{size:120pt 120pt;margin:0}body{margin:0}div{width:20pt;height:20pt}.zero{background:red;transform:matrix3d(1,0,0,0,0,1,0,0,0,0,0,0,0,0,0,1)}.after{background:blue}</style><div class='zero'></div><div class='after'></div>", true);
    defer std.testing.allocator.free(ppm);
    const hidden = try pixel(ppm, 10, 10);
    const after = try pixel(ppm, 10, 30);
    try std.testing.expect(hidden[0] > 240 and hidden[1] > 240 and hidden[2] > 240);
    try std.testing.expect(after[0] < 40 and after[1] < 40 and after[2] > 200);
}

test "compatibility applies 3d transform origin depth" {
    const origin = try inspect("<style>@page{size:120pt 120pt;margin:0}body{margin:0}div{margin-left:40pt;width:40pt;height:40pt;background:red;transform-origin:top left 20pt;transform:rotateY(60deg)}</style><div></div>", true);
    defer std.testing.allocator.free(origin);
    const translated = try inspect("<style>@page{size:120pt 120pt;margin:0}body{margin:0}div{margin-left:40pt;width:40pt;height:40pt;background:red;transform-origin:0 0;transform:rotateY(60deg) translateZ(-20pt)}</style><div></div>", true);
    defer std.testing.allocator.free(translated);
    for ([_][2]usize{ .{ 15, 10 }, .{ 25, 10 }, .{ 35, 20 }, .{ 50, 20 } }) |point|
        try std.testing.expectEqual(try pixel(translated, point[0], point[1]), try pixel(origin, point[0], point[1]));
    const inside = try pixel(origin, 30, 10);
    try std.testing.expect(inside[0] > 200 and inside[1] < 40);
}

test "compatibility positions fixed descendants relative to transformed containing blocks" {
    const image = try inspect("<style>@page{size:120pt 120pt;margin:0}body{margin:0}.container{transform:translate(10pt,10pt);width:40pt;height:40pt;background:red}.fixed{position:fixed;top:5pt;left:5pt;width:10pt;height:10pt;background:blue;z-index:2}</style><div class='container'><div class='fixed'></div></div>", true);
    defer std.testing.allocator.free(image);
    const fixed = try pixel(image, 17, 17);
    const old_viewport_position = try pixel(image, 7, 7);
    const container = try pixel(image, 12, 12);
    try std.testing.expect(fixed[2] > 200 and fixed[0] < 40);
    try std.testing.expect(old_viewport_position[0] > 240 and old_viewport_position[2] > 240);
    try std.testing.expect(container[0] > 200 and container[2] < 40);
}

test "compatibility fragments transformed stacking items across pages" {
    const html = "<style>@page{size:120pt 60pt;margin:0}body{margin:0}.base{height:20pt;background:white}.transformed{position:relative;z-index:1;top:30pt;width:20pt;height:30pt;background:blue;transform:translateX(20pt)}.flow{margin-left:80pt;font-size:10pt;line-height:10pt}</style><div class='base'></div><div class='transformed'></div><div class='flow'>Line1<br>Line2<br>Line3<br>Line4</div>";
    const first_page = try inspectPage(html, true, 1);
    defer std.testing.allocator.free(first_page);
    const transformed = try pixel(first_page, 25, 55);
    try std.testing.expect(transformed[2] > 200 and transformed[0] < 40);
    const second_page = try inspectPage(html, true, 2);
    defer std.testing.allocator.free(second_page);
    const fragment = try pixel(second_page, 25, 5);
    try std.testing.expect(fragment[2] > 200 and fragment[0] < 40);
}

test "compatibility reports transformed blocks exceeding a page without buffered replay" {
    const result = try render("<style>@page{size:120pt 60pt;margin:0}body{margin:0}div{height:70pt;transform:rotate(1deg)}</style><div></div>");
    defer api.zhtml2pdf_result_free(result);
    try std.testing.expectEqual(api.RenderStatus.unsupported, result.status);
    try std.testing.expect(std.mem.indexOf(u8, result.message, "transformed box exceeds a page") != null);
}

test "compatibility replays ordinary z-index blocks across page fragments" {
    const html = "<style>@page{size:120pt 60pt;margin:0}body{margin:0}.base{height:20pt;background:white}.stack{position:relative;z-index:1;top:30pt;width:20pt;height:30pt;background:blue}.flow{margin-left:80pt;font-size:10pt;line-height:10pt}</style><div class='base'></div><div class='stack'></div><div class='flow'>Line1<br>Line2<br>Line3<br>Line4</div>";
    for (1..3) |page| {
        const image = try inspectPage(html, true, page);
        defer std.testing.allocator.free(image);
        const fragment = try pixel(image, 10, if (page == 1) 55 else 5);
        try std.testing.expect(fragment[2] > 200 and fragment[0] < 40);
    }
}

test "compatibility fragments absolute positioned text across recorded pages" {
    const text = try inspect("<style>@page{size:120pt 60pt;margin:0}body{margin:0}.flow{margin-left:80pt;font-size:10pt;line-height:10pt}.positioned{position:absolute;top:0;left:0;z-index:2;width:60pt;font-size:10pt;line-height:10pt}</style><div class='flow'>Flow1<br>Flow2<br>Flow3<br>Flow4<br>Flow5<br>Flow6<br>Flow7<br>Flow8<br>Flow9<br>Flow10<br>Flow11<br>Flow12</div><div class='positioned'>Positioned1<br>Positioned2<br>Positioned3<br>Positioned4<br>Positioned5<br>Positioned6<br>Positioned7<br>Positioned8<br>Positioned9<br>Positioned10<br>Positioned11<br>Positioned12</div>", false);
    defer std.testing.allocator.free(text);
    const first_end = std.mem.indexOfScalar(u8, text, 12) orelse return error.MissingPageBreak;
    const first_page = text[0..first_end];
    try std.testing.expect(std.mem.indexOf(u8, first_page, "Positioned1") != null);
    try std.testing.expect(std.mem.indexOf(u8, first_page, "Positioned6") != null);
    try std.testing.expect(std.mem.indexOf(u8, first_page, "Positioned7") == null);
    const second_page = text[first_end + 1 ..];
    try std.testing.expect(std.mem.indexOf(u8, second_page, "Positioned7") != null);
    try std.testing.expect(std.mem.indexOf(u8, second_page, "Positioned12") != null);
}

test "compatibility permits single-page opacity and isolation in a fragmented document" {
    const html = "<style>@page{size:120pt 60pt;margin:0}body{margin:0}.base{height:20pt;background:white}.opacity{width:10pt;height:10pt;background:blue;opacity:.5}.isolation{width:10pt;height:10pt;background:green;isolation:isolate}.flow{height:100pt}.break{height:1pt;page-break-before:always}</style><div class='base'></div><div class='opacity'></div><div class='isolation'></div><div class='flow'><div class='break'></div></div>";
    const first_page = try inspectPage(html, true, 1);
    defer std.testing.allocator.free(first_page);
    const opacity = try pixel(first_page, 5, 25);
    try std.testing.expect(opacity[2] > 200 and opacity[0] > 100 and opacity[0] < 180);
    const isolated = try pixel(first_page, 5, 35);
    try std.testing.expect(isolated[1] > 100 and isolated[0] < 100 and isolated[2] < 100);
    const second_page = try inspectPage(html, true, 2);
    defer std.testing.allocator.free(second_page);
    const empty = try pixel(second_page, 5, 25);
    try std.testing.expect(empty[0] > 240 and empty[2] > 240);
}

test "compatibility fragments opacity stacking items across pages" {
    const html = "<style>@page{size:120pt 60pt;margin:0}body{margin:0}.base{height:20pt;background:white}.opacity{position:relative;z-index:1;top:30pt;width:20pt;height:30pt;background:blue;opacity:.5}.flow{margin-left:80pt;font-size:10pt;line-height:10pt}</style><div class='base'></div><div class='opacity'></div><div class='flow'>Line1<br>Line2<br>Line3<br>Line4</div>";
    for (1..3) |page| {
        const image = try inspectPage(html, true, page);
        defer std.testing.allocator.free(image);
        const fragment = try pixel(image, 5, if (page == 1) 55 else 5);
        try std.testing.expect(fragment[2] > 200 and fragment[0] > 100 and fragment[0] < 180);
        try std.testing.expect(fragment[1] > 100 and fragment[1] < 180);
    }
}

test "compatibility fragments tall opacity stacking contexts across pages" {
    const html = "<style>@page{size:120pt 60pt;margin:0}body{margin:0}.base{height:20pt;background:white}.opacity{position:relative;z-index:1;top:30pt;width:20pt;height:70pt;background:blue;opacity:.5}.flow{margin-left:80pt;font-size:10pt;line-height:10pt}</style><div class='base'></div><div class='opacity'></div><div class='flow'>Line1<br>Line2<br>Line3<br>Line4<br>Line5<br>Line6<br>Line7<br>Line8<br>Line9<br>Line10<br>Line11<br>Line12</div>";
    for (1..3) |page| {
        const image = try inspectPage(html, true, page);
        defer std.testing.allocator.free(image);
        const fragment = try pixel(image, 5, if (page == 1) 55 else 5);
        try std.testing.expect(fragment[2] > 200 and fragment[0] > 100 and fragment[0] < 180);
        try std.testing.expect(fragment[1] > 100 and fragment[1] < 180);
    }
}

test "compatibility fragments isolated stacking items across pages" {
    const html = "<style>@page{size:120pt 60pt;margin:0}body{margin:0}.base{height:20pt;background:white}.isolation{position:relative;z-index:1;top:30pt;width:20pt;height:30pt;background:green;isolation:isolate}.flow{margin-left:80pt;font-size:10pt;line-height:10pt}</style><div class='base'></div><div class='isolation'></div><div class='flow'>Line1<br>Line2<br>Line3<br>Line4</div>";
    for (1..3) |page| {
        const image = try inspectPage(html, true, page);
        defer std.testing.allocator.free(image);
        const fragment = try pixel(image, 5, if (page == 1) 55 else 5);
        try std.testing.expect(fragment[1] > 100 and fragment[0] < 100 and fragment[2] < 100);
    }
}

test "compatibility fragments tall isolated stacking contexts across pages" {
    const html = "<style>@page{size:120pt 60pt;margin:0}body{margin:0}.base{height:20pt;background:white}.isolation{position:relative;z-index:1;top:30pt;width:20pt;height:70pt;background:green;isolation:isolate}.flow{margin-left:80pt;font-size:10pt;line-height:10pt}</style><div class='base'></div><div class='isolation'></div><div class='flow'>Line1<br>Line2<br>Line3<br>Line4<br>Line5<br>Line6<br>Line7<br>Line8<br>Line9<br>Line10<br>Line11<br>Line12</div>";
    for (1..3) |page| {
        const image = try inspectPage(html, true, page);
        defer std.testing.allocator.free(image);
        const fragment = try pixel(image, 5, if (page == 1) 55 else 5);
        try std.testing.expect(fragment[1] > 100 and fragment[0] < 100 and fragment[2] < 100);
    }
}

test "compatibility reports opacity and isolation arrangements it cannot paint" {
    for ([_][]const u8{
        "<style>@page{size:120pt 60pt;margin:0}body{margin:0}.group{height:70pt;opacity:.5}</style><div class='group'></div>",
        "<style>@page{size:120pt 60pt;margin:0}html{opacity:.5}body{margin:0}.flow{height:100pt}</style><div class='flow'></div>",
        "<div style='opacity:nan'>text</div>",
        "<div style='isolation:invalid'>text</div>",
        "<style>@page{size:120pt 60pt;margin:0}body{margin:0}.host{width:20pt}.layer{position:relative;z-index:1}</style><div class='host'><span class='layer'>This inline stacking item is too wide</span></div>",
    }) |html| {
        const result = try render(html);
        defer api.zhtml2pdf_result_free(result);
        try std.testing.expectEqual(api.RenderStatus.unsupported, result.status);
    }
}

test "compatibility stacks fixed opacity and isolation contexts without explicit z-index" {
    const html = "<style>@page{size:120pt 120pt;margin:0}body{margin:0}.flow{height:80pt}.fixed{position:fixed;top:10pt;left:10pt;width:20pt;height:20pt;background:blue;opacity:.5}.positive{position:absolute;top:10pt;left:10pt;width:5pt;height:5pt;background:red;z-index:1}.isolated{position:fixed;top:40pt;left:10pt;width:20pt;height:20pt;background:green;isolation:isolate}</style><div class='flow'></div><div class='fixed'></div><div class='isolated'></div><div class='positive'></div>";
    const image = try inspectPage(html, true, 1);
    defer std.testing.allocator.free(image);
    const translucent = try pixel(image, 25, 25);
    try std.testing.expect(translucent[0] > 80 and translucent[0] < 190 and translucent[1] > 80 and translucent[1] < 190 and translucent[2] > 200);
    const positive = try pixel(image, 12, 12);
    try std.testing.expect(positive[0] > 200 and positive[1] < 40 and positive[2] < 40);
    const isolated = try pixel(image, 15, 45);
    try std.testing.expect(isolated[1] > 100 and isolated[0] < 100 and isolated[2] < 100);
}

test "compatibility composites root opacity as one stacking context" {
    const image = try inspect("<style>@page{size:120pt 120pt;margin:0}html{opacity:.5}body{margin:0}.base{width:30pt;height:30pt;background:red}.overlay{position:absolute;top:0;left:0;width:10pt;height:10pt;background:blue;z-index:1}.fixed{position:fixed;top:10pt;left:40pt;width:10pt;height:10pt;background:green}</style><div class='base'></div><div class='overlay'></div><div class='fixed'></div>", true);
    defer std.testing.allocator.free(image);
    const overlap = try pixel(image, 5, 5);
    const base = try pixel(image, 15, 15);
    const fixed = try pixel(image, 45, 15);
    try std.testing.expect(overlap[0] > 100 and overlap[0] < 160 and overlap[1] > 100 and overlap[1] < 160 and overlap[2] > 220);
    try std.testing.expect(base[0] > 240 and base[1] > 100 and base[1] < 160 and base[2] > 100 and base[2] < 160);
    try std.testing.expect(fixed[0] > 100 and fixed[0] < 160 and fixed[1] > 170 and fixed[2] > 100 and fixed[2] < 160);
}

test "compatibility replays positive stacking items across page fragments" {
    const html = "<style>@page{size:120pt 60pt;margin:0}body{margin:0}.flow{height:70pt;background:red}.break{page-break-before:always}.outer{position:relative;z-index:1;height:1pt}.layer{position:absolute;top:10pt;left:10pt;z-index:2;width:20pt;height:20pt;background:rgba(0,0,255,.5)}.layer2{position:absolute;top:75pt;left:10pt;z-index:2;width:20pt;height:20pt;background:rgba(0,0,255,.5)}</style><div class='outer'><div class='layer'></div><div class='layer2'></div></div><div class='flow'></div><div class='break'></div>";
    const first_page = try inspectPage(html, true, 1);
    defer std.testing.allocator.free(first_page);
    const second_page = try inspectPage(html, true, 2);
    defer std.testing.allocator.free(second_page);
    var blue_pixels: usize = 0;
    for (0..120) |x| {
        for (0..60) |y| {
            const sample = try pixel(second_page, x, y);
            if (sample[2] > 200 and sample[0] < 40) blue_pixels += 1;
        }
    }
    std.debug.print("blue pixels page2: {d}\n", .{blue_pixels});
    const overlay = try pixel(first_page, 15, 15);
    try std.testing.expect(overlay[0] > 80 and overlay[0] < 180 and overlay[2] > 80 and overlay[2] < 180);
    const next_page_overlay = try pixel(second_page, 15, 10);
    try std.testing.expect(next_page_overlay[0] > 80 and next_page_overlay[0] < 180);
    try std.testing.expect(next_page_overlay[2] > 220);
}

test "compatibility paints root negative stacking items across page fragments" {
    const html = "<style>@page{size:120pt 60pt;margin:0}body{margin:0}.flow{height:70pt;background:red}.break{page-break-before:always}.layer{position:absolute;top:10pt;left:10pt;z-index:-1;width:20pt;height:20pt;background:blue}.layer2{position:absolute;top:75pt;left:10pt;z-index:-1;width:20pt;height:20pt;background:blue}</style><div class='flow'></div><div class='break'></div><div class='layer'></div><div class='layer2'></div>";
    const first_page = try inspectPage(html, true, 1);
    defer std.testing.allocator.free(first_page);
    const second_page = try inspectPage(html, true, 2);
    defer std.testing.allocator.free(second_page);
    const under_content = try pixel(first_page, 15, 15);
    try std.testing.expect(under_content[0] > 200 and under_content[2] < 40);
    const later_page = try pixel(second_page, 15, 10);
    try std.testing.expect(later_page[2] > 200 and later_page[0] < 40);
}

test "compatibility paints nested negative items in replayed stacking contexts" {
    const html = "<style>@page{size:120pt 60pt;margin:0}body{margin:0}.flow{height:70pt;background:red}.break{page-break-before:always}.outer{position:relative;z-index:1;height:1pt}.layer{position:absolute;top:10pt;left:10pt;z-index:-1;width:20pt;height:20pt;background:blue}</style><div class='outer'><div class='layer'></div></div><div class='flow'></div><div class='break'></div>";
    const first_page = try inspectPage(html, true, 1);
    defer std.testing.allocator.free(first_page);
    const pixel_first = try pixel(first_page, 15, 15);
    try std.testing.expect(pixel_first[2] > 200 and pixel_first[0] < 40);
    const second_page = try inspectPage(html, true, 2);
    defer std.testing.allocator.free(second_page);
    const pixel_second = try pixel(second_page, 15, 15);
    try std.testing.expect(pixel_second[0] > 240 and pixel_second[1] > 240 and pixel_second[2] > 240);
}

test "compatibility replays negative items inside fragmented normal-flow blocks" {
    const html = "<style>@page{size:120pt 60pt;margin:0}body{margin:0}.base{height:20pt;background:red}.flow{height:70pt;background:red}.break{page-break-before:always}.layer{position:relative;z-index:-1;width:20pt;height:20pt;background:blue}.first{top:10pt}.later{top:75pt}</style><div class='base'></div><div class='flow'><div class='layer first'></div><div class='layer later'></div></div><div class='break'></div>";
    const first_page = try inspectPage(html, true, 1);
    defer std.testing.allocator.free(first_page);
    const first_layer = try pixel(first_page, 15, 35);
    try std.testing.expect(first_layer[0] > 200 and first_layer[2] < 40);
    const second_page = try inspectPage(html, true, 2);
    defer std.testing.allocator.free(second_page);
    const later_layer = try pixel(second_page, 15, 30);
    try std.testing.expect(later_layer[2] > 200 and later_layer[0] < 40);
}

test "compatibility fragments negative-owner backgrounds at inner page breaks" {
    const html = "<style>@page{size:120pt 60pt;margin:0}body{margin:0}.flow{height:100pt;background:red}.layer{position:relative;z-index:-1;top:30pt;left:10pt;width:20pt;height:20pt;background:blue}.break{height:1pt;page-break-before:always}</style><div class='flow'><div class='layer'></div><div class='break'></div></div>";
    const second_page = try inspectPage(html, true, 2);
    defer std.testing.allocator.free(second_page);
    const layer = try pixel(second_page, 15, 15);
    try std.testing.expect(layer[0] > 200 and layer[2] < 40);
    const owner_background = try pixel(second_page, 50, 15);
    try std.testing.expect(owner_background[0] > 200 and owner_background[2] < 40);
}

test "compatibility replays normal-flow backgrounds and borders across page fragments" {
    const html = "<style>@page{size:120pt 60pt;margin:0}body{margin:0}.owner{height:100pt;background:red;border:2pt solid blue}.layer{position:relative;z-index:1;width:5pt;height:5pt;background:green}.text{font-size:10pt;line-height:10pt}</style><div class='owner'><div class='layer'></div><div class='text'>Line1<br>Line2<br>Line3<br>Line4<br>Line5<br>Line6<br>Line7<br>Line8<br>Line9<br>Line10</div></div>";
    for (1..3) |page| {
        const image = try inspectPage(html, true, page);
        defer std.testing.allocator.free(image);
        const background = try pixel(image, 50, 10);
        try std.testing.expect(background[0] > 200 and background[2] < 40);
        const border = try pixel(image, 1, 10);
        try std.testing.expect(border[2] > 200 and border[0] < 40);
    }
}

test "compatibility replays negative descendants across inner page breaks" {
    const html = "<style>@page{size:120pt 60pt;margin:0}body{margin:0}.base{height:20pt;background:red}.flow{height:100pt}.layer{position:relative;z-index:-1;top:30pt;left:10pt;width:20pt;height:20pt;background:blue}.break{height:1pt;page-break-before:always}</style><div class='base'></div><div class='flow'><div class='layer'></div><div class='break'></div></div>";
    const second_page = try inspectPage(html, true, 2);
    defer std.testing.allocator.free(second_page);
    const layer = try pixel(second_page, 15, 15);
    try std.testing.expect(layer[2] > 200 and layer[0] < 40);
}

test "compatibility replays borders around negative owners across inner page breaks" {
    const html = "<style>@page{size:120pt 60pt;margin:0}body{margin:0}.flow{height:100pt;border:2pt solid red}.layer{position:relative;z-index:-1;top:30pt;left:10pt;width:20pt;height:20pt;background:blue}.break{height:1pt;page-break-before:always}</style><div class='flow'><div class='layer'></div><div class='break'></div></div>";
    const second_page = try inspectPage(html, true, 2);
    defer std.testing.allocator.free(second_page);
    const border = try pixel(second_page, 1, 15);
    try std.testing.expect(border[0] > 200 and border[2] < 40);
    const layer = try pixel(second_page, 15, 15);
    try std.testing.expect(layer[2] > 200 and layer[0] < 40);
    const empty_area = try pixel(second_page, 50, 15);
    try std.testing.expect(empty_area[0] > 240 and empty_area[2] > 240);
}

test "compatibility replays root negative items over root backgrounds across pages" {
    const html = "<style>@page{size:120pt 60pt;margin:0}body{margin:0;background:red}.layer{position:relative;z-index:-1;top:50pt;left:10pt;width:20pt;height:20pt;background:blue}.base{height:20pt;background:white}.flow{height:100pt}.break{height:1pt;page-break-before:always}</style><div class='layer'></div><div class='base'></div><div class='flow'><div class='break'></div></div>";
    const second_page = try inspectPage(html, true, 2);
    defer std.testing.allocator.free(second_page);
    const layer = try pixel(second_page, 15, 15);
    try std.testing.expect(layer[2] > 200 and layer[0] < 40);
    const root_background = try pixel(second_page, 50, 15);
    try std.testing.expect(root_background[0] > 200 and root_background[2] < 40);
}

test "compatibility reports unsupported fixed stacking arrangements" {
    for ([_][]const u8{
        "<div style='position:relative;z-index:1'><div style='position:fixed;top:0;z-index:1'>x</div></div>",
        "<div style='opacity:.5'><div style='position:fixed;top:0;z-index:1'>x</div></div>",
        "<span><span style='position:fixed;top:0;z-index:1'>x</span></span>",
    }) |html| {
        const result = try render(html);
        defer api.zhtml2pdf_result_free(result);
        if (result.status != .unsupported) std.debug.print("unexpected fixed stacking status for {s}: {s}\n", .{ html, result.message });
        try std.testing.expectEqual(api.RenderStatus.unsupported, result.status);
    }
}

test "compatibility supports transformed fixed stacking with oversized flow" {
    const html = "<style>@page{size:120pt 60pt;margin:0}body{margin:0}.container{transform:translate(1pt,0);height:10pt}.flow{height:100pt}</style><div class='container'><div style='position:fixed;top:0;left:0;z-index:1'>FixedMarker</div></div><div class='flow'></div>";
    const text = try inspect(html, false);
    defer std.testing.allocator.free(text);
    try std.testing.expectEqual(@as(usize, 1), std.mem.count(u8, text, "FixedMarker"));
}

test "compatibility paints fixed page furniture on every recorded page" {
    const html = "<style>@page{size:120pt 60pt;margin:10pt}body{margin:0}.flow{height:50pt;background:red}.break{height:1pt;page-break-before:always}.fixed{position:fixed;top:-8pt;left:0;width:20pt;height:8pt;background:blue}</style><div class='flow'></div><div class='break'></div><div class='fixed'></div>";
    for (1..3) |page| {
        const image = try inspectPage(html, true, page);
        defer std.testing.allocator.free(image);
        const fixed = try pixel(image, 15, 5);
        try std.testing.expect(fixed[2] > 200 and fixed[0] < 40);
    }
}

test "compatibility repeats fixed z-index stacking items on recorded pages" {
    const html = "<style>@page{size:120pt 60pt;margin:0}body{margin:0}.content{height:100pt;background:red;font-size:10pt;line-height:10pt}.fixed{position:fixed;top:5pt;left:5pt;z-index:2;width:20pt;height:10pt;background:blue}</style><div class='content'>Line1<br>Line2<br>Line3<br>Line4<br>Line5<br>Line6<br>Line7<br>Line8<br>Line9<br>Line10</div><div class='fixed'></div>";
    for (1..3) |page| {
        const image = try inspectPage(html, true, page);
        defer std.testing.allocator.free(image);
        const fixed = try pixel(image, 10, 10);
        try std.testing.expect(fixed[2] > 200 and fixed[0] < 40);
    }
}

test "compatibility clips tall fixed z-index stacking items on every page" {
    const html = "<style>@page{size:120pt 60pt;margin:0}body{margin:0}.content{font-size:10pt;line-height:10pt}.fixed{position:fixed;top:0;left:5pt;z-index:2;width:20pt;height:70pt;background:blue}</style><div class='content'>Line1<br>Line2<br>Line3<br>Line4<br>Line5<br>Line6<br>Line7<br>Line8<br>Line9<br>Line10<br>Line11<br>Line12</div><div class='fixed'></div>";
    for (1..3) |page| {
        const image = try inspectPage(html, true, page);
        defer std.testing.allocator.free(image);
        const fixed = try pixel(image, 10, 55);
        try std.testing.expect(fixed[2] > 200 and fixed[0] < 40);
    }
}

test "compatibility honors fixed first and last page stacking visibility" {
    const first_html = "<style>@page{size:120pt 60pt;margin:0}body{margin:0}.content{font-size:10pt;line-height:10pt}.fixed{position:fixed;top:5pt;left:5pt;z-index:2;width:20pt;height:10pt;background:blue}</style><div class='content'>Line1<br>Line2<br>Line3<br>Line4<br>Line5<br>Line6<br>Line7<br>Line8<br>Line9<br>Line10</div><header class='fixed header-first-page'></header>";
    const first_page = try inspectPage(first_html, true, 1);
    defer std.testing.allocator.free(first_page);
    const first_visible = try pixel(first_page, 10, 10);
    try std.testing.expect(first_visible[2] > 200 and first_visible[0] < 40);
    const second_page = try inspectPage(first_html, true, 2);
    defer std.testing.allocator.free(second_page);
    const first_hidden = try pixel(second_page, 10, 10);
    try std.testing.expect(first_hidden[0] > 240 and first_hidden[2] > 240);

    const last_html = "<style>@page{size:120pt 60pt;margin:0}body{margin:0}.content{font-size:10pt;line-height:10pt}.fixed{position:fixed;bottom:5pt;left:5pt;z-index:2;width:20pt;height:10pt;background:blue}</style><div class='content'>Line1<br>Line2<br>Line3<br>Line4<br>Line5<br>Line6<br>Line7<br>Line8<br>Line9<br>Line10</div><footer class='fixed footer-last-page'></footer>";
    const first_page_last = try inspectPage(last_html, true, 1);
    defer std.testing.allocator.free(first_page_last);
    const last_hidden = try pixel(first_page_last, 10, 50);
    try std.testing.expect(last_hidden[0] > 240 and last_hidden[2] > 240);
    const second_page_last = try inspectPage(last_html, true, 2);
    defer std.testing.allocator.free(second_page_last);
    const last_visible = try pixel(second_page_last, 10, 50);
    try std.testing.expect(last_visible[2] > 200 and last_visible[0] < 40);
}

test "compatibility ignores hidden fixed stacking descendants" {
    const result = try render("<div style='display:none'><div style='position:fixed;top:0;z-index:1'>Hidden</div></div><div>Visible</div>");
    defer api.zhtml2pdf_result_free(result);
    try std.testing.expectEqual(api.RenderStatus.ok, result.status);
}

test "compatibility substitutes counters in single-page fixed stacking" {
    const text = try inspect("<html><head><style>@page{size:120pt 120pt;margin:0}body{margin:0}header{position:fixed;top:25pt;z-index:1}</style></head><body><header>Page <span class='page-number'>8</span> of <span class='page-count'>9</span></header><div>Body</div></body></html>", false);
    defer std.testing.allocator.free(text);
    if (std.mem.indexOf(u8, text, "Page 1 of 1") == null) std.log.warn("extracted single-page counter text: {s}", .{text});
    try std.testing.expect(std.mem.indexOf(u8, text, "Page 1 of 1") != null);
    try std.testing.expect(std.mem.indexOf(u8, text, "Body") != null);
}

test "compatibility preserves fixed page counters with buffered stacking" {
    const text = try inspect("<html><head><style>@page{size:120pt 60pt;margin:10pt 0 0}body{margin:0}header{position:fixed;top:-8pt;left:0;z-index:1;width:100pt;height:8pt;font-size:6pt;line-height:8pt}.stack{position:relative;z-index:1;height:10pt}.flow{font-size:10pt;line-height:10pt}</style></head><body><div class='stack'>Stack</div><div class='flow'>Line1<br>Line2<br>Line3<br>Line4<br>Line5<br>Line6<br>Line7<br>Line8<br>Line9<br>Line10</div><header>Page <span class='page-number'>8</span> of <span class='page-count'>9</span></header></body></html>", false);
    defer std.testing.allocator.free(text);
    try std.testing.expect(std.mem.indexOf(u8, text, "Page 1 of 3") != null);
    try std.testing.expect(std.mem.indexOf(u8, text, "Page 2 of 3") != null);
    try std.testing.expect(std.mem.indexOf(u8, text, "Page 3 of 3") != null);
}

test "compatibility stacks positioned children by z-index" {
    const ppm = try inspect("<style>@page{size:120pt 120pt;margin:0}body{margin:0}.box{position:relative;width:40pt;height:40pt}.box div{position:absolute;top:0;left:0;width:40pt;height:40pt}.red{background:red;z-index:2}.blue{background:blue;z-index:1}</style><div class='box'><div class='red'></div><div class='blue'></div></div>", true);
    defer std.testing.allocator.free(ppm);
    const top = try pixel(ppm, 10, 10);
    try std.testing.expect(top[0] > 200 and top[2] < 40);
}

test "compatibility stacks static grid and flex items with z-index" {
    const ppm = try inspect("<style>@page{size:120pt 120pt;margin:0}body{margin:0}.grid,.flex{position:relative;z-index:0;width:40pt;height:40pt}.grid{display:grid;grid-template-columns:40pt;grid-template-rows:40pt}.grid>div{grid-column:1;grid-row:1}.flex{display:flex}.flex .back{margin-left:-40pt}div.item{width:40pt;height:40pt}.front{background:red;z-index:2}.back{background:blue;z-index:1}</style><div class='grid'><div class='item front'></div><div class='item back'></div></div><div class='flex'><div class='item front'></div><div class='item back'></div></div>", true);
    defer std.testing.allocator.free(ppm);
    for ([_]usize{ 10, 50 }) |y| {
        const top = try pixel(ppm, 10, y);
        try std.testing.expect(top[0] > 200 and top[2] < 40);
    }
}

test "compatibility reports unsupported grid item stacking arrangements" {
    for ([_][]const u8{
        "<div style='position:relative'><div style='display:grid'><div style='z-index:1'>x</div></div></div>",
        "<style>@page{size:120pt 60pt;margin:0}body{margin:0;height:60pt}.before{height:40pt}.parent{position:relative;z-index:0;height:50pt}.grid{display:grid;height:10pt}.item{z-index:1;height:10pt;background:red}</style><div class='before'></div><div class='parent'><div class='grid'><div class='item'></div></div></div>",
    }) |html| {
        const result = try render(html);
        defer api.zhtml2pdf_result_free(result);
        try std.testing.expectEqual(api.RenderStatus.unsupported, result.status);
    }
}

test "compatibility paints grid and flex item stacking across page fragments" {
    const htmls = [_][]const u8{
        "<style>@page{size:120pt 60pt;margin:0}body{margin:0}.base{height:20pt;background:white}.host{position:relative;z-index:0;top:30pt;width:40pt;height:30pt;background:yellow;display:grid;grid-template-columns:20pt;grid-template-rows:30pt}.item{grid-column:1;grid-row:1;width:20pt;height:30pt;background:blue;z-index:1}.flow{margin-left:80pt;font-size:10pt;line-height:10pt}</style><div class='base'></div><div class='host'><div class='item'></div></div><div class='flow'>Line1<br>Line2<br>Line3<br>Line4</div>",
        "<style>@page{size:120pt 60pt;margin:0}body{margin:0}.base{height:20pt;background:white}.host{position:relative;z-index:0;top:30pt;width:40pt;height:30pt;background:yellow;display:flex}.item{width:20pt;height:30pt;background:blue;z-index:1}.flow{margin-left:80pt;font-size:10pt;line-height:10pt}</style><div class='base'></div><div class='host'><div class='item'></div></div><div class='flow'>Line1<br>Line2<br>Line3<br>Line4</div>",
    };
    for (htmls) |html| {
        for (1..3) |page| {
            const image = try inspectPage(html, true, page);
            defer std.testing.allocator.free(image);
            const background = try pixel(image, 30, if (page == 1) 55 else 5);
            try std.testing.expect(background[0] > 200 and background[1] > 200 and background[2] < 40);
            const item = try pixel(image, 10, if (page == 1) 55 else 5);
            try std.testing.expect(item[2] > 200 and item[0] < 40);
        }
    }
}

test "compatibility honors page breaks before and after positive stacking items" {
    const html = "<style>@page{size:120pt 60pt;margin:0}body{margin:0}.before{height:50pt;background:red}.stack{position:relative;z-index:1;width:20pt;height:20pt;background:blue;page-break-before:always}.after{font-size:10pt;line-height:10pt}</style><div class='before'></div><div class='stack'></div><div class='after'>Line1<br>Line2<br>Line3</div>";
    const first_page = try inspectPage(html, true, 1);
    defer std.testing.allocator.free(first_page);
    const first_page_bottom = try pixel(first_page, 10, 55);
    try std.testing.expect(first_page_bottom[0] > 240 and first_page_bottom[2] > 240);
    const second_page = try inspectPage(html, true, 2);
    defer std.testing.allocator.free(second_page);
    const second_page_top = try pixel(second_page, 10, 5);
    try std.testing.expect(second_page_top[2] > 200 and second_page_top[0] < 40);

    const after_html = "<style>@page{size:120pt 60pt;margin:0}body{margin:0}.before{height:10pt;width:20pt;background:yellow}.stack{position:relative;z-index:1;width:20pt;height:10pt;background:blue;page-break-after:always}.after{width:20pt;height:50pt;background:red}</style><div class='before'></div><div class='stack'></div><div class='after'></div>";
    const after_first_page = try inspectPage(after_html, true, 1);
    defer std.testing.allocator.free(after_first_page);
    const stacked_page_pixel = try pixel(after_first_page, 10, 15);
    try std.testing.expect(stacked_page_pixel[2] > 200 and stacked_page_pixel[0] < 40);
    const after_second_page = try inspectPage(after_html, true, 2);
    defer std.testing.allocator.free(after_second_page);
    const flow_page_pixel = try pixel(after_second_page, 10, 15);
    try std.testing.expect(flow_page_pixel[0] > 200 and flow_page_pixel[1] < 40);
}

test "compatibility honors page breaks before and after negative stacking items" {
    const text = try inspect("<style>@page{size:120pt 60pt;margin:0}body,div{margin:0}.before{height:50pt}.stack{position:relative;z-index:-1;page-break-before:always;page-break-after:always;font-size:10pt;line-height:10pt}.after{font-size:10pt;line-height:10pt}</style><div class='before'>BeforeBreak</div><div class='stack'>NegativeStack</div><div class='after'>AfterBreak</div>", false);
    defer std.testing.allocator.free(text);
    const first_end = std.mem.indexOfScalar(u8, text, 12) orelse return error.MissingPageBreak;
    const second_start = first_end + 1;
    const second_end = second_start + (std.mem.indexOfScalar(u8, text[second_start..], 12) orelse return error.MissingPageBreak);
    try std.testing.expect(std.mem.indexOf(u8, text[0..first_end], "BeforeBreak") != null);
    try std.testing.expect(std.mem.indexOf(u8, text[0..first_end], "NegativeStack") == null);
    try std.testing.expect(std.mem.indexOf(u8, text[second_start..second_end], "NegativeStack") != null);
    try std.testing.expect(std.mem.indexOf(u8, text[second_start..second_end], "AfterBreak") == null);
    try std.testing.expect(std.mem.indexOf(u8, text[second_end..], "AfterBreak") != null);
}

test "compatibility applies page breaks inside a replayed stacking context" {
    const text = try inspect("<html><head><style>@page{size:120pt 60pt;margin:10pt 0 0}body,div{margin:0}header{position:fixed;top:-8pt;left:0;width:100pt;height:8pt;font-size:6pt;line-height:8pt}.before{height:50pt}.outer{position:relative;z-index:1}.inner{position:relative;z-index:2;page-break-before:always;page-break-after:always;font-size:10pt;line-height:10pt}.after{font-size:10pt;line-height:10pt}</style></head><body><header>Page <span class='page-number'>1</span> of <span class='page-count'>1</span></header><div class='before'>BeforeNested</div><div class='outer'><div class='inner'>NestedStack</div></div><div class='after'>AfterNested</div></body></html>", false);
    defer std.testing.allocator.free(text);
    const first_end = std.mem.indexOfScalar(u8, text, 12) orelse return error.MissingPageBreak;
    const second_start = first_end + 1;
    const second_end = second_start + (std.mem.indexOfScalar(u8, text[second_start..], 12) orelse return error.MissingPageBreak);
    try std.testing.expect(std.mem.indexOf(u8, text[0..first_end], "BeforeNested") != null);
    try std.testing.expect(std.mem.indexOf(u8, text[0..first_end], "NestedStack") == null);
    try std.testing.expect(std.mem.indexOf(u8, text[0..first_end], "Page 1 of 3") != null);
    try std.testing.expect(std.mem.indexOf(u8, text[second_start..second_end], "NestedStack") != null);
    try std.testing.expect(std.mem.indexOf(u8, text[second_start..second_end], "Page 2 of 3") != null);
    try std.testing.expect(std.mem.indexOf(u8, text[second_end..], "AfterNested") != null);
    try std.testing.expect(std.mem.indexOf(u8, text[second_end..], "Page 3 of 3") != null);
}

test "compatibility fragments normal-flow descendants across replayed stacking pages" {
    const text = try inspect("<style>@page{size:120pt 60pt;margin:0}body,div{margin:0}.before{height:50pt}.outer{position:relative;z-index:1}.inner{height:20pt;page-break-before:always;font-size:10pt;line-height:10pt}</style><div class='before'>BeforeFlow</div><div class='outer'><div class='inner'>NestedFlow</div></div>", false);
    defer std.testing.allocator.free(text);
    const first_end = std.mem.indexOfScalar(u8, text, 12) orelse return error.MissingPageBreak;
    try std.testing.expect(std.mem.indexOf(u8, text[0..first_end], "BeforeFlow") != null);
    try std.testing.expect(std.mem.indexOf(u8, text[0..first_end], "NestedFlow") == null);
    try std.testing.expect(std.mem.indexOf(u8, text[first_end + 1 ..], "NestedFlow") != null);
}

test "compatibility keeps nested stacking descendants together when requested" {
    const text = try inspect("<style>@page{size:120pt 60pt;margin:0}body,div{margin:0}.before{height:50pt}.outer{position:relative;z-index:1}.inner{height:20pt;page-break-inside:avoid;font-size:10pt;line-height:10pt}</style><div class='before'>BeforeKeep</div><div class='outer'><div class='inner'>NestedKeep</div></div>", false);
    defer std.testing.allocator.free(text);
    const first_end = std.mem.indexOfScalar(u8, text, 12) orelse return error.MissingPageBreak;
    try std.testing.expect(std.mem.indexOf(u8, text[0..first_end], "BeforeKeep") != null);
    try std.testing.expect(std.mem.indexOf(u8, text[0..first_end], "NestedKeep") == null);
    try std.testing.expect(std.mem.indexOf(u8, text[first_end + 1 ..], "NestedKeep") != null);
}

test "compatibility preserves widow and orphan constraints in nested stacking text" {
    const text = try inspect("<style>@page{size:120pt 60pt;margin:0}body,div{margin:0}.before{height:40pt}.outer{position:relative;z-index:1}.inner{font-size:10pt;line-height:10pt;widows:3;orphans:3}</style><div class='before'>BeforeText</div><div class='outer'><div class='inner'>LineOne<br>LineTwo<br>LineThree<br>LineFour<br>LineFive<br>LineSix<br>LineSeven</div></div>", false);
    defer std.testing.allocator.free(text);
    const first_end = std.mem.indexOfScalar(u8, text, 12) orelse return error.MissingPageBreak;
    const second_start = first_end + 1;
    const second_end = second_start + (std.mem.indexOfScalar(u8, text[second_start..], 12) orelse return error.MissingPageBreak);
    try std.testing.expect(std.mem.indexOf(u8, text[0..first_end], "BeforeText") != null);
    try std.testing.expect(std.mem.indexOf(u8, text[0..first_end], "LineOne") == null);
    try std.testing.expect(std.mem.indexOf(u8, text[second_start..second_end], "LineOne") != null);
    try std.testing.expect(std.mem.indexOf(u8, text[second_start..second_end], "LineFour") != null);
    try std.testing.expect(std.mem.indexOf(u8, text[second_start..second_end], "LineFive") == null);
    try std.testing.expect(std.mem.indexOf(u8, text[second_end..], "LineFive") != null);
    try std.testing.expect(std.mem.indexOf(u8, text[second_end..], "LineSeven") != null);
}

test "compatibility keeps positive stacking items together with page-break-inside avoid" {
    const html = "<style>@page{size:120pt 60pt;margin:0}body{margin:0}.before{height:50pt;width:20pt;background:yellow}.stack{position:relative;z-index:1;width:20pt;height:20pt;background:blue;page-break-inside:avoid}.after{height:50pt;width:20pt;background:red}</style><div class='before'></div><div class='stack'></div><div class='after'></div>";
    const first_page = try inspectPage(html, true, 1);
    defer std.testing.allocator.free(first_page);
    const first_page_bottom = try pixel(first_page, 10, 55);
    try std.testing.expect(first_page_bottom[0] > 200 and first_page_bottom[1] > 200);
    const second_page = try inspectPage(html, true, 2);
    defer std.testing.allocator.free(second_page);
    const second_page_top = try pixel(second_page, 10, 5);
    try std.testing.expect(second_page_top[2] > 200 and second_page_top[0] < 40);
}

test "compatibility keeps negative stacking items together with page-break-inside avoid" {
    const text = try inspect("<style>@page{size:120pt 60pt;margin:0}body,div{margin:0}.before{height:50pt}.stack{position:relative;z-index:-1;height:20pt;page-break-inside:avoid;font-size:10pt;line-height:10pt}</style><div class='before'>Before</div><div class='stack'>NegativeStack</div>", false);
    defer std.testing.allocator.free(text);
    const first_end = std.mem.indexOfScalar(u8, text, 12) orelse return error.MissingPageBreak;
    try std.testing.expect(std.mem.indexOf(u8, text[0..first_end], "Before") != null);
    try std.testing.expect(std.mem.indexOf(u8, text[0..first_end], "NegativeStack") == null);
    try std.testing.expect(std.mem.indexOf(u8, text[first_end + 1 ..], "NegativeStack") != null);
}

test "compatibility ignores page-break controls on out-of-flow boxes" {
    const text = try inspect("<html><head><style>@page{size:120pt 60pt;margin:10pt 0 0}body{margin:0}.flow{font-size:10pt;line-height:10pt}.abs{position:absolute;top:10pt;left:0;z-index:2;page-break-before:always;page-break-after:always;page-break-inside:avoid;font-size:10pt;line-height:10pt}.fixed{position:fixed;top:-8pt;left:0;width:100pt;height:8pt;page-break-before:always;page-break-after:always;page-break-inside:avoid;font-size:6pt;line-height:8pt}</style></head><body><div class='flow'>Line1<br>Line2<br>Line3<br>Line4<br>Line5<br>Line6<br>Line7<br>Line8<br>Line9<br>Line10</div><div class='abs'>Absolute</div><header class='fixed'>Fixed</header></body></html>", false);
    defer std.testing.allocator.free(text);
    const first_end = std.mem.indexOfScalar(u8, text, 12) orelse return error.MissingPageBreak;
    try std.testing.expect(std.mem.indexOf(u8, text[0..first_end], "Absolute") != null);
    try std.testing.expect(std.mem.indexOf(u8, text[0..first_end], "Fixed") != null);
    try std.testing.expect(std.mem.indexOf(u8, text[first_end + 1 ..], "Line10") != null);
    try std.testing.expectEqual(@as(usize, 2), std.mem.count(u8, text, "\x0c"));
}

test "compatibility paints nested negative z-index behind in-flow content" {
    const ppm = try inspect("<style>@page{size:120pt 120pt;margin:0}body{margin:0}.parent{position:relative;width:40pt;height:40pt}.back{position:absolute;top:0;left:0;width:40pt;height:40pt;background:red;z-index:-1}.front{width:20pt;height:40pt;background:blue}</style><div class='parent'><div><div class='back'></div><div class='front'></div></div></div>", true);
    defer std.testing.allocator.free(ppm);
    const overlap = try pixel(ppm, 10, 10);
    const uncovered = try pixel(ppm, 30, 10);
    try std.testing.expect(overlap[2] > 200 and overlap[0] < 40);
    try std.testing.expect(uncovered[0] > 200 and uncovered[2] < 40);
}

test "compatibility orders relative and absolute z-index together" {
    const ppm = try inspect("<style>@page{size:120pt 120pt;margin:0}body{margin:0}.parent{position:relative;width:40pt;height:40pt}.front{position:relative;z-index:2;width:40pt;height:40pt;background:red}.back{position:absolute;top:0;left:0;z-index:1;width:40pt;height:40pt;background:blue}</style><div class='parent'><div class='front'></div><div class='back'></div></div>", true);
    defer std.testing.allocator.free(ppm);
    const overlap = try pixel(ppm, 10, 10);
    try std.testing.expect(overlap[0] > 200 and overlap[2] < 40);
}

test "compatibility fragments multi-line relative inline stacking" {
    const html = "<style>@page{size:120pt 120pt;margin:0}body{margin:0}.host{width:55pt;font-size:10pt;line-height:10pt}.layer{position:relative;z-index:2;background:blue;color:white;font-size:10pt;line-height:10pt}</style><div class='host'>Before <span class='layer'>InlineOne InlineTwo</span> After</div>";
    const text = try inspect(html, false);
    defer std.testing.allocator.free(text);
    try std.testing.expect(std.mem.indexOf(u8, text, "Before") != null);
    try std.testing.expect(std.mem.indexOf(u8, text, "InlineOne") != null);
    try std.testing.expect(std.mem.indexOf(u8, text, "InlineTwo") != null);
    try std.testing.expect(std.mem.indexOf(u8, text, "After") != null);
    const image = try inspectPage(html, true, 1);
    defer std.testing.allocator.free(image);
    var blue_pixels: usize = 0;
    for (0..120) |y| {
        for (0..120) |x| {
            const color = try pixel(image, x, y);
            if (color[2] > 200 and color[0] < 40 and color[1] < 40) blue_pixels += 1;
        }
    }
    try std.testing.expect(blue_pixels > 200);
}

test "compatibility rejects centered multi-line inline stacking" {
    const result = try render("<style>@page{size:120pt 120pt;margin:0}body{margin:0}.host{width:55pt;font-size:10pt;line-height:10pt;text-align:center}.layer{position:relative;z-index:2;background:blue;font-size:10pt;line-height:10pt}</style><div class='host'>Before <span class='layer'>InlineOne InlineTwo</span> After</div>");
    defer api.zhtml2pdf_result_free(result);
    try std.testing.expect(result.status != .ok);
}

test "compatibility composites opacity on multi-line inline stacking fragments" {
    const image = try inspectPage("<style>@page{size:120pt 120pt;margin:0}body{margin:0}.host{width:55pt;font-size:10pt;line-height:10pt}.layer{position:relative;z-index:2;background:blue;color:white;font-size:10pt;line-height:10pt;opacity:.5}</style><div class='host'>Before <span class='layer'>InlineOne InlineTwo</span> After</div>", true, 1);
    defer std.testing.allocator.free(image);
    var translucent_blue_pixels: usize = 0;
    for (0..120) |y| {
        for (0..120) |x| {
            const color = try pixel(image, x, y);
            if (color[0] > 80 and color[0] < 190 and color[1] > 80 and color[1] < 190 and color[2] > 200)
                translucent_blue_pixels += 1;
        }
    }
    try std.testing.expect(translucent_blue_pixels > 200);
}

test "compatibility fragments relative inline stacking across recorded pages" {
    const text = try inspect("<style>@page{size:120pt 60pt;margin:0}body{margin:0}.host{width:55pt;font-size:10pt;line-height:10pt}.layer{position:relative;z-index:2;background:blue;color:white;font-size:10pt;line-height:10pt}</style><div class='host'><span class='layer'>Inline1<br>Inline2<br>Inline3<br>Inline4<br>Inline5<br>Inline6<br>Inline7<br>Inline8<br>Inline9<br>Inline10<br>Inline11<br>Inline12</span></div>", false);
    defer std.testing.allocator.free(text);
    const first_end = std.mem.indexOfScalar(u8, text, 12) orelse return error.MissingPageBreak;
    const first_page = text[0..first_end];
    try std.testing.expect(std.mem.indexOf(u8, first_page, "Inline1") != null);
    try std.testing.expect(std.mem.indexOf(u8, first_page, "Inline6") != null);
    try std.testing.expect(std.mem.indexOf(u8, first_page, "Inline7") == null);
    const second_page = text[first_end + 1 ..];
    try std.testing.expect(std.mem.indexOf(u8, second_page, "Inline7") != null);
    try std.testing.expect(std.mem.indexOf(u8, second_page, "Inline12") != null);
}

test "compatibility stacks relative descendants through static blocks" {
    const ppm = try inspect("<style>@page{size:120pt 120pt;margin:0}body{margin:0}.parent{position:relative;z-index:0;width:40pt;height:40pt}.nested{position:relative;z-index:2;width:40pt;height:40pt;background:red}.sibling{position:absolute;top:0;left:0;z-index:1;width:40pt;height:40pt;background:blue}</style><div class='parent'><div><div class='nested'></div></div><div class='sibling'></div></div>", true);
    defer std.testing.allocator.free(ppm);
    const overlap = try pixel(ppm, 10, 10);
    try std.testing.expect(overlap[0] > 200 and overlap[2] < 40);
}

test "compatibility keeps single-page nested stacking inside a multipage document" {
    const text = try inspect("<style>@page{size:120pt 60pt;margin:0}body,p{margin:0}.wrapper{height:20pt}.nested{position:relative;z-index:1}.later{height:50pt;font-size:10pt;line-height:10pt;widows:1;orphans:1}</style><div class='wrapper'><div class='nested'>First</div></div><p class='later'>Next<br>Third<br>Fourth<br>Fifth<br>Sixth</p>", false);
    defer std.testing.allocator.free(text);
    try std.testing.expect(std.mem.indexOf(u8, text, "First") != null);
    try std.testing.expect(std.mem.count(u8, text, "\x0c") >= 2);
}

test "compatibility fragments auto blocks but keeps avoid blocks together" {
    const automatic = try inspect("<style>@page{size:120pt 60pt;margin:0}body,p{margin:0}div{height:40pt}section{break-inside:auto;font-size:10pt;line-height:10pt;widows:1;orphans:1}</style><div>Before</div><section><p>KeepOne<br>KeepTwo<br>KeepThree</p></section>", false);
    defer std.testing.allocator.free(automatic);
    const auto_end = std.mem.indexOfScalar(u8, automatic, 12) orelse return error.MissingPageBreak;
    try std.testing.expect(std.mem.indexOf(u8, automatic[0..auto_end], "KeepOne") != null);
    try std.testing.expect(std.mem.indexOf(u8, automatic[auto_end..], "KeepThree") != null);

    const text = try inspect("<style>@page{size:120pt 60pt;margin:0}body,p{margin:0}div{height:40pt}.keep{break-inside:avoid;font-size:10pt;line-height:10pt;widows:1;orphans:1}</style><div>Before</div><section class='keep'><p>KeepOne<br>KeepTwo<br>KeepThree</p></section>", false);
    defer std.testing.allocator.free(text);
    const end = std.mem.indexOfScalar(u8, text, 12) orelse return error.MissingPageBreak;
    try std.testing.expect(std.mem.indexOf(u8, text[0..end], "Before") != null);
    try std.testing.expect(std.mem.indexOf(u8, text[0..end], "KeepOne") == null);
    try std.testing.expect(std.mem.indexOf(u8, text[end..], "KeepOne") != null);
    try std.testing.expect(std.mem.indexOf(u8, text[end..], "KeepThree") != null);
}

test "compatibility keeps orphans with their paragraph" {
    const text = try inspect("<style>@page{size:120pt 60pt;margin:0}body,p{margin:0}div{height:40pt}p{font-size:10pt;line-height:10pt;orphans:3}</style><div>Before</div><p>LineOne<br>LineTwo<br>LineThree<br>LineFour<br>LineFive<br>LineSix<br>LineSeven</p>", false);
    defer std.testing.allocator.free(text);
    const end = std.mem.indexOfScalar(u8, text, 12) orelse return error.MissingPageBreak;
    try std.testing.expect(std.mem.indexOf(u8, text[0..end], "Before") != null);
    try std.testing.expect(std.mem.indexOf(u8, text[0..end], "LineOne") == null);
    try std.testing.expect(std.mem.indexOf(u8, text[end..], "LineOne") != null);
    try std.testing.expect(std.mem.indexOf(u8, text[end..], "LineFive") != null);
}

test "compatibility keeps widows on following page" {
    const text = try inspect("<style>@page{size:120pt 60pt;margin:0}body,p{margin:0}div{height:30pt}p{font-size:10pt;line-height:10pt;orphans:2;widows:5}</style><div>Start</div><p>LineOne<br>LineTwo<br>LineThree<br>LineFour<br>LineFive<br>LineSix<br>LineSeven</p>", false);
    defer std.testing.allocator.free(text);
    const end = std.mem.indexOfScalar(u8, text, 12) orelse return error.MissingPageBreak;
    try std.testing.expect(std.mem.indexOf(u8, text[0..end], "LineTwo") != null);
    try std.testing.expect(std.mem.indexOf(u8, text[0..end], "LineThree") == null);
    try std.testing.expect(std.mem.indexOf(u8, text[end..], "LineSeven") != null);
}

test "compatibility fragments positive stacking text with widow and orphan constraints" {
    const text = try inspect("<style>@page{size:120pt 60pt;margin:0}body,div{margin:0}.before{height:40pt}.stack{position:relative;z-index:1;font-size:10pt;line-height:10pt;widows:3;orphans:3}</style><div class='before'>Before</div><div class='stack'>LineOne<br>LineTwo<br>LineThree<br>LineFour<br>LineFive<br>LineSix<br>LineSeven</div>", false);
    defer std.testing.allocator.free(text);
    const first_end = std.mem.indexOfScalar(u8, text, 12) orelse return error.MissingPageBreak;
    const second_start = first_end + 1;
    const second_end = second_start + (std.mem.indexOfScalar(u8, text[second_start..], 12) orelse return error.MissingPageBreak);
    try std.testing.expect(std.mem.indexOf(u8, text[0..first_end], "Before") != null);
    try std.testing.expect(std.mem.indexOf(u8, text[0..first_end], "LineOne") == null);
    try std.testing.expect(std.mem.indexOf(u8, text[second_start..second_end], "LineOne") != null);
    try std.testing.expect(std.mem.indexOf(u8, text[second_start..second_end], "LineFour") != null);
    try std.testing.expect(std.mem.indexOf(u8, text[second_start..second_end], "LineFive") == null);
    try std.testing.expect(std.mem.indexOf(u8, text[second_end..], "LineFive") != null);
    try std.testing.expect(std.mem.indexOf(u8, text[second_end..], "LineSeven") != null);
}

test "compatibility fragments negative stacking text from a page boundary" {
    const text = try inspect("<style>@page{size:120pt 60pt;margin:0}body,div{margin:0}.stack{position:relative;z-index:-1;font-size:10pt;line-height:10pt}</style><div class='stack'>LineOne<br>LineTwo<br>LineThree<br>LineFour<br>LineFive<br>LineSix<br>LineSeven<br>LineEight<br>LineNine<br>LineTen</div>", false);
    defer std.testing.allocator.free(text);
    const first_end = std.mem.indexOfScalar(u8, text, 12) orelse return error.MissingPageBreak;
    try std.testing.expect(std.mem.indexOf(u8, text[0..first_end], "LineOne") != null);
    try std.testing.expect(std.mem.indexOf(u8, text[0..first_end], "LineSix") != null);
    try std.testing.expect(std.mem.indexOf(u8, text[0..first_end], "LineSeven") == null);
    try std.testing.expect(std.mem.indexOf(u8, text[first_end + 1 ..], "LineSeven") != null);
    try std.testing.expect(std.mem.indexOf(u8, text[first_end + 1 ..], "LineTen") != null);
}

test "compatibility honors custom widow constraints in negative stacking text" {
    const text = try inspect("<style>@page{size:120pt 60pt;margin:0}body,div{margin:0}.stack{position:relative;z-index:-1;font-size:10pt;line-height:10pt;widows:3;orphans:2}</style><div class='stack'>LineOne<br>LineTwo<br>LineThree<br>LineFour<br>LineFive<br>LineSix<br>LineSeven<br>LineEight</div>", false);
    defer std.testing.allocator.free(text);
    const first_end = std.mem.indexOfScalar(u8, text, 12) orelse return error.MissingPageBreak;
    try std.testing.expect(std.mem.indexOf(u8, text[0..first_end], "LineFive") != null);
    try std.testing.expect(std.mem.indexOf(u8, text[0..first_end], "LineSix") == null);
    try std.testing.expect(std.mem.indexOf(u8, text[first_end + 1 ..], "LineSix") != null);
    try std.testing.expect(std.mem.indexOf(u8, text[first_end + 1 ..], "LineEight") != null);
}

test "compatibility fragments negative stacking text after preceding flow content" {
    const text = try inspect("<style>@page{size:120pt 60pt;margin:0}body,div{margin:0}.lead,.stack{font-size:10pt;line-height:10pt}.stack{position:relative;z-index:-1}</style><div class='lead'>LeadOne<br>LeadTwo<br>LeadThree</div><div class='stack'>StackOne<br>StackTwo<br>StackThree<br>StackFour<br>StackFive<br>StackSix<br>StackSeven<br>StackEight</div>", false);
    defer std.testing.allocator.free(text);
    const first_end = std.mem.indexOfScalar(u8, text, 12) orelse return error.MissingPageBreak;
    const first_page = text[0..first_end];
    try std.testing.expect(std.mem.indexOf(u8, first_page, "LeadThree") != null);
    try std.testing.expect(std.mem.indexOf(u8, first_page, "StackOne") != null);
    try std.testing.expect(std.mem.indexOf(u8, first_page, "StackThree") != null);
    try std.testing.expect(std.mem.indexOf(u8, first_page, "StackFour") == null);
    const second_end = std.mem.indexOfScalar(u8, text[first_end + 1 ..], 12) orelse return error.MissingPageBreak;
    const second_page = text[first_end + 1 .. first_end + 1 + second_end];
    try std.testing.expect(std.mem.indexOf(u8, second_page, "StackFour") != null);
    try std.testing.expect(std.mem.indexOf(u8, second_page, "StackEight") != null);
    try std.testing.expect(std.mem.indexOfScalar(u8, text[first_end + second_end + 2 ..], 12) == null);
}

test "compatibility replays tall transformed stacking items across pages" {
    const html = "<style>@page{size:120pt 60pt;margin:0}body{margin:0}.spacer{height:50pt}.flow{margin-left:80pt;font-size:10pt;line-height:10pt}.transformed{position:absolute;top:0;left:0;z-index:1;width:30pt;height:100pt;background:blue;transform:translateX(10pt)}</style><div class='spacer'></div><div class='flow'>Line1<br>Line2<br>Line3<br>Line4<br>Line5<br>Line6<br>Line7<br>Line8<br>Line9<br>Line10<br>Line11<br>Line12</div><div class='transformed'></div>";
    const first_page = try inspectPage(html, true, 1);
    defer std.testing.allocator.free(first_page);
    const first_fragment = try pixel(first_page, 15, 55);
    try std.testing.expect(first_fragment[2] > 200 and first_fragment[0] < 40);
    const second_page = try inspectPage(html, true, 2);
    defer std.testing.allocator.free(second_page);
    const second_fragment = try pixel(second_page, 15, 5);
    try std.testing.expect(second_fragment[2] > 200 and second_fragment[0] < 40);
}

test "compatibility rejects unsupported graphics forms" {
    for ([_][]const u8{
        "<div style='transform:perspective(200px) rotateY(30deg)'>x</div>",
        "<div style='transform:matrix3d(1,0,0,0,0,1,0,0,0,0,1,-.002,0,0,0,1)'>x</div>",
        "<div style='transform-origin:0 0 10%;transform:rotateY(30deg)'>x</div>",
        "<div style='transform:skewX(90deg)'>x</div>",
        "<div style='transform:scale(0.00000001)'>x</div>",
        "<div style='background-repeat:space'>x</div>",
        "<div style='background-size:calc(10px + 1px)'>x</div>",
    }) |html| {
        const result = try render(html);
        defer api.zhtml2pdf_result_free(result);
        try std.testing.expectEqual(api.RenderStatus.unsupported, result.status);
    }
}
