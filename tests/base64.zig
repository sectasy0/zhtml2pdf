const std = @import("std");
const base64 = @import("source");

test "encodes RFC 4648 vectors" {
    const cases = [_]struct {
        input: []const u8,
        expected: []const u8,
    }{
        .{ .input = "", .expected = "" },
        .{ .input = "f", .expected = "Zg==" },
        .{ .input = "fo", .expected = "Zm8=" },
        .{ .input = "foo", .expected = "Zm9v" },
        .{ .input = "foob", .expected = "Zm9vYg==" },
        .{ .input = "fooba", .expected = "Zm9vYmE=" },
        .{ .input = "foobar", .expected = "Zm9vYmFy" },
    };

    for (cases) |case| {
        var output: [16]u8 = undefined;
        try std.testing.expectEqualStrings(case.expected, base64.encode(case.input, &output));
    }
}

test "encodes binary input" {
    const input = [_]u8{ 0xfb, 0xef, 0xff };
    var output: [4]u8 = undefined;
    try std.testing.expectEqualStrings("++//", base64.encode(&input, &output));
}

test "encoded length matches output for every remainder" {
    const cases = [_]struct {
        length: usize,
        encoded: usize,
    }{
        .{ .length = 0, .encoded = 0 },
        .{ .length = 1, .encoded = 4 },
        .{ .length = 2, .encoded = 4 },
        .{ .length = 3, .encoded = 4 },
        .{ .length = 4, .encoded = 8 },
        .{ .length = 1024, .encoded = 1368 },
    };

    for (cases) |case|
        try std.testing.expectEqual(case.encoded, base64.encodedLen(case.length));
}

test "encodes all zero bytes with correct padding" {
    const input = [_]u8{ 0, 0, 0, 0, 0 };
    var output: [8]u8 = undefined;
    try std.testing.expectEqualStrings("AAAAAAA=", base64.encode(&input, &output));
}
