const std = @import("std");
const css_syntax = @import("source");

test "top-level splitting respects strings, escapes, nesting and comments" {
    var parts: css_syntax.Split = .{ .text = "a[data-x='x,y'], :not(.x), fn(';,}', [x,y]), z\\,q/*,*/", .delimiter = ',' };
    for ([_][]const u8{ "a[data-x='x,y']", " :not(.x)", " fn(';,}', [x,y])", " z\\,q/*,*/" }) |expected|
        try std.testing.expectEqualStrings(expected, (try parts.next()).?);
    try std.testing.expect((try parts.next()) == null);
}

test "malformed and excessively nested syntax is rejected" {
    try std.testing.expectError(error.InvalidCssSyntax, css_syntax.findTopLevel("'unfinished", 0, ','));
    try std.testing.expectError(error.InvalidCssSyntax, css_syntax.findTopLevel("([)]", 0, ','));
    try std.testing.expectError(error.InvalidCssSyntax, css_syntax.findTopLevel("/* unfinished", 0, ','));
    const nested: [129]u8 = @splat('(');
    try std.testing.expectError(error.ResourceLimit, css_syntax.findTopLevel(&nested, 0, ','));
}

test "comments inside strings are preserved" {
    const text = try css_syntax.stripComments(std.testing.allocator, "a/*remove*/b \"/*keep*/\" 'escaped\\'/*keep*/' url(data:text/css,/*keep*/)");
    defer std.testing.allocator.free(text);
    try std.testing.expectEqualStrings("ab \"/*keep*/\" 'escaped\\'/*keep*/' url(data:text/css,/*keep*/)", text);
    const url = "url(data:text/css,/*,;*/);x";
    try std.testing.expectEqual(std.mem.lastIndexOfScalar(u8, url, 'x'), try css_syntax.findTopLevel(url, 0, 'x'));
}
