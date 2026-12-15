const std = @import("std");

pub const Error = error{ InvalidCssSyntax, ResourceLimit };

fn unquotedUrlStart(text: []const u8, open: usize) bool {
    if (open < 3 or !std.ascii.eqlIgnoreCase(text[open - 3 .. open], "url")) return false;
    if (open > 3 and (std.ascii.isAlphanumeric(text[open - 4]) or text[open - 4] == '-' or text[open - 4] == '_')) return false;
    var next = open + 1;
    while (next < text.len and std.ascii.isWhitespace(text[next])) : (next += 1) {}
    return next < text.len and text[next] != '"' and text[next] != '\'';
}

pub fn findTopLevel(text: []const u8, start: usize, delimiter: u8) Error!?usize {
    var stack: [128]u8 = undefined;
    var depth: usize = 0;
    var url_depth: ?usize = null;
    var quote: u8 = 0;
    var index = start;
    while (index < text.len) {
        const byte = text[index];
        if (byte == '\\') {
            if (index + 1 == text.len) return error.InvalidCssSyntax;
            index += 2;
            continue;
        }
        if (quote != 0) {
            if (byte == quote) quote = 0;
        } else if (byte == '"' or byte == '\'') {
            quote = byte;
        } else if (url_depth == null and byte == '/' and index + 1 < text.len and text[index + 1] == '*') {
            const end = std.mem.indexOfPos(u8, text, index + 2, "*/") orelse return error.InvalidCssSyntax;
            index = end + 2;
            continue;
        } else if (depth == 0 and byte == delimiter) {
            return index;
        } else if (byte == '(' or byte == '[' or byte == '{') {
            if (depth == stack.len) return error.ResourceLimit;
            if (byte == '(' and url_depth == null and unquotedUrlStart(text, index)) url_depth = depth;
            stack[depth] = switch (byte) {
                '(' => ')',
                '[' => ']',
                else => '}',
            };
            depth += 1;
        } else if (byte == ')' or byte == ']' or byte == '}') {
            if (depth == 0 or stack[depth - 1] != byte) return error.InvalidCssSyntax;
            depth -= 1;
            if (url_depth != null and depth == url_depth.?) url_depth = null;
        }
        index += 1;
    }
    if (quote != 0 or depth != 0) return error.InvalidCssSyntax;
    return null;
}

pub const Split = struct {
    text: []const u8,
    delimiter: u8,
    cursor: usize = 0,
    finished: bool = false,

    pub fn next(self: *Split) Error!?[]const u8 {
        if (self.finished) return null;
        const start = self.cursor;
        if (try findTopLevel(self.text, start, self.delimiter)) |end| {
            self.cursor = end + 1;
            return self.text[start..end];
        }
        self.finished = true;
        return self.text[start..];
    }
};

pub fn stripComments(allocator: std.mem.Allocator, text: []const u8) (Error || std.mem.Allocator.Error)![]u8 {
    var result: std.ArrayList(u8) = .empty;
    errdefer result.deinit(allocator);
    var quote: u8 = 0;
    var unquoted_url = false;
    var index: usize = 0;
    while (index < text.len) {
        const byte = text[index];
        if (byte == '\\') {
            if (index + 1 == text.len) return error.InvalidCssSyntax;
            try result.appendSlice(allocator, text[index .. index + 2]);
            index += 2;
        } else if (!unquoted_url and quote == 0 and byte == '/' and index + 1 < text.len and text[index + 1] == '*') {
            index = (std.mem.indexOfPos(u8, text, index + 2, "*/") orelse return error.InvalidCssSyntax) + 2;
        } else {
            if (unquoted_url and byte == ')') {
                unquoted_url = false;
            } else if (!unquoted_url and quote == 0 and byte == '(' and unquotedUrlStart(text, index)) {
                unquoted_url = true;
            } else if (quote != 0 and byte == quote) {
                quote = 0;
            } else if (quote == 0 and (byte == '"' or byte == '\'')) {
                quote = byte;
            }
            try result.append(allocator, byte);
            index += 1;
        }
    }
    if (quote != 0) return error.InvalidCssSyntax;
    return result.toOwnedSlice(allocator);
}

test "top-level splitting respects strings, escapes, nesting and comments" {
    var parts: Split = .{ .text = "a[data-x='x,y'], :not(.x), fn(';,}', [x,y]), z\\,q/*,*/", .delimiter = ',' };
    for ([_][]const u8{ "a[data-x='x,y']", " :not(.x)", " fn(';,}', [x,y])", " z\\,q/*,*/" }) |expected|
        try std.testing.expectEqualStrings(expected, (try parts.next()).?);
    try std.testing.expect((try parts.next()) == null);
}

test "malformed and excessively nested syntax is rejected" {
    try std.testing.expectError(error.InvalidCssSyntax, findTopLevel("'unfinished", 0, ','));
    try std.testing.expectError(error.InvalidCssSyntax, findTopLevel("([)]", 0, ','));
    try std.testing.expectError(error.InvalidCssSyntax, findTopLevel("/* unfinished", 0, ','));
    const nested: [129]u8 = @splat('(');
    try std.testing.expectError(error.ResourceLimit, findTopLevel(&nested, 0, ','));
}

test "comments inside strings are preserved" {
    const text = try stripComments(std.testing.allocator, "a/*remove*/b \"/*keep*/\" 'escaped\\'/*keep*/' url(data:text/css,/*keep*/)");
    defer std.testing.allocator.free(text);
    try std.testing.expectEqualStrings("ab \"/*keep*/\" 'escaped\\'/*keep*/' url(data:text/css,/*keep*/)", text);
    const url = "url(data:text/css,/*,;*/);x";
    try std.testing.expectEqual(std.mem.lastIndexOfScalar(u8, url, 'x'), try findTopLevel(url, 0, 'x'));
}
