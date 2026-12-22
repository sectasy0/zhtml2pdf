const std = @import("std");
const media = @import("source");
const Viewport = media.Viewport;
const matchPrint = media.matchPrint;

test "print media lists handle modifiers and case" {
    for ([_][]const u8{ "print", "ALL", "screen, PRINT", "not screen", "only print", "not speech" }) |query| {
        const result = try matchPrint(query, null);
        try std.testing.expect(result.matches);
        try std.testing.expect(!result.unsupported);
    }
    for ([_][]const u8{ "screen", "speech", "not print", "not all", "only screen" }) |query| {
        const result = try matchPrint(query, null);
        try std.testing.expect(!result.matches);
        try std.testing.expect(!result.unsupported);
    }
}

test "unsupported media conditions are not treated as matching" {
    for ([_][]const u8{ "", "not", "print and (prefers-contrast: more)", "(orientation: sideways)", "not (unknown-feature)" }) |query| {
        const result = try matchPrint(query, .{ .width = 300, .height = 400 });
        try std.testing.expect(!result.matches);
        try std.testing.expect(result.unsupported);
    }
    const mixed = try matchPrint("print, screen and (unknown-feature)", .{ .width = 300, .height = 400 });
    try std.testing.expect(mixed.matches);
    try std.testing.expect(mixed.unsupported);
}

test "print media hover features use a noninteractive output profile" {
    for ([_][]const u8{ "(hover:none)", "(ANY-HOVER: NONE)", "not (hover)", "not (any-hover:hover)" }) |query| {
        const result = try matchPrint(query, null);
        try std.testing.expect(result.matches);
        try std.testing.expect(!result.unsupported);
    }
    for ([_][]const u8{ "(hover)", "(any-hover)", "(hover:hover)", "(any-hover:hover)" }) |query| {
        const result = try matchPrint(query, null);
        try std.testing.expect(!result.matches);
        try std.testing.expect(!result.unsupported);
    }
    for ([_][]const u8{ "(hover:coarse)", "(min-hover:none)", "(hover >= 0)" }) |query| {
        const result = try matchPrint(query, null);
        try std.testing.expect(result.unsupported);
    }
}

test "print media preferences use deterministic document defaults" {
    for ([_][]const u8{
        "(prefers-color-scheme:light)",
        "(PREFERS-COLOR-SCHEME: LIGHT)",
        "not (prefers-color-scheme:dark)",
        "(prefers-reduced-motion:reduce)",
        "not (prefers-reduced-motion:no-preference)",
    }) |query| {
        const result = try matchPrint(query, null);
        try std.testing.expect(result.matches);
        try std.testing.expect(!result.unsupported);
    }
    for ([_][]const u8{
        "(prefers-color-scheme:dark)",
        "(prefers-reduced-motion:no-preference)",
    }) |query| {
        const result = try matchPrint(query, null);
        try std.testing.expect(!result.matches);
        try std.testing.expect(!result.unsupported);
    }
    for ([_][]const u8{
        "(prefers-color-scheme: no-preference)",
        "(prefers-reduced-motion: more)",
        "(min-prefers-reduced-motion: reduce)",
    }) |query| {
        const result = try matchPrint(query, null);
        try std.testing.expect(!result.matches);
        try std.testing.expect(result.unsupported);
    }
}

test "print media color and monochrome features use a color output device" {
    for ([_][]const u8{ "(color)", "(color:8)", "(min-color:8)", "(color >= 8)", "(monochrome:0)", "(max-monochrome:0)", "(color-index:0)" }) |query| {
        const result = try matchPrint(query, null);
        try std.testing.expect(result.matches);
        try std.testing.expect(!result.unsupported);
    }
    for ([_][]const u8{ "(color:0)", "(color > 8)", "(monochrome)", "(min-monochrome:1)", "(color-index)" }) |query| {
        const result = try matchPrint(query, null);
        try std.testing.expect(!result.matches);
        try std.testing.expect(!result.unsupported);
    }
    for ([_][]const u8{ "(color:-1)", "(monochrome:1.5)", "(color:1px)" }) |query| {
        const result = try matchPrint(query, null);
        try std.testing.expect(!result.matches);
        try std.testing.expect(result.unsupported);
    }
}

test "print media grid feature reports a non-grid device" {
    for ([_][]const u8{ "(grid:0)", "(GRID: 0)", "not (grid)" }) |query| {
        const result = try matchPrint(query, null);
        try std.testing.expect(result.matches);
        try std.testing.expect(!result.unsupported);
    }
    for ([_][]const u8{ "(grid:1)", "(grid)" }) |query| {
        const result = try matchPrint(query, null);
        try std.testing.expect(!result.matches);
        try std.testing.expect(!result.unsupported);
    }
    for ([_][]const u8{ "(grid:2)", "(grid:-1)", "(grid:0.0)", "(min-grid:0)", "(grid >= 0)" }) |query| {
        const result = try matchPrint(query, null);
        try std.testing.expect(!result.matches);
        try std.testing.expect(result.unsupported);
    }
}

test "print media resolution supports CSS resolution units and ranges" {
    for ([_][]const u8{ "(resolution)", "(resolution:300dpi)", "(min-resolution:100dpcm)", "(resolution >= 3dppx)", "(resolution > 3x)" }) |query| {
        const result = try matchPrint(query, null);
        try std.testing.expect(result.matches);
        try std.testing.expect(!result.unsupported);
    }
    for ([_][]const u8{ "(resolution:96dpi)", "(resolution > 300dpi)", "(min-resolution:4dppx)" }) |query| {
        const result = try matchPrint(query, null);
        try std.testing.expect(!result.matches);
        try std.testing.expect(!result.unsupported);
    }
    for ([_][]const u8{ "(resolution:300)", "(resolution:-1dpi)", "(resolution:1px)" }) |query| {
        const result = try matchPrint(query, null);
        try std.testing.expect(!result.matches);
        try std.testing.expect(result.unsupported);
    }
}

test "print media features compare page geometry and combine conditions" {
    const page: Viewport = .{ .width = 300, .height = 400 };
    for ([_][]const u8{ "(width: 400px)", "print and (min-width: 300pt) and (orientation: portrait)", "not screen and (max-height: 500pt)" }) |query| {
        const result = try matchPrint(query, page);
        try std.testing.expect(result.matches);
        try std.testing.expect(!result.unsupported);
    }

    for ([_][]const u8{ "(min-width: 401px)", "(orientation: landscape)", "not print and (min-width: 300pt)" }) |query| {
        const result = try matchPrint(query, page);
        try std.testing.expect(!result.matches);
        try std.testing.expect(!result.unsupported);
    }
}

test "print media ranges and aspect ratios use CSS comparison semantics" {
    const page: Viewport = .{ .width = 300, .height = 400 };
    for ([_][]const u8{ "(width)", "(orientation)", "(width >= 400px)", "(299pt < width <= 300pt)", "(300pt >= width > 200pt)", "(aspect-ratio: 3/4)", "(min-aspect-ratio: .75)" }) |query| {
        const result = try matchPrint(query, page);
        try std.testing.expect(result.matches);
        try std.testing.expect(!result.unsupported);
    }

    for ([_][]const u8{ "(width > 300pt)", "(300pt < width <= 400pt)", "(aspect-ratio > 3/4)" }) |query| {
        const result = try matchPrint(query, page);
        try std.testing.expect(!result.matches);
        try std.testing.expect(!result.unsupported);
    }
    for ([_][]const u8{ "(1px < width > 2px)", "(width == 300pt)", "(aspect-ratio: 1/0)", "(min-width >= 1px)" }) |query| {
        const result = try matchPrint(query, page);
        try std.testing.expect(!result.matches);
        try std.testing.expect(result.unsupported);
    }
}

test "print media logical conditions support nesting without mixing operators" {
    const page: Viewport = .{ .width = 300, .height = 400 };
    for ([_][]const u8{
        "(width < 200pt) or (orientation: portrait)",
        "print and ((width > 200pt) or (height < 100pt))",
        "(width > 200pt) and (not (orientation: landscape))",
        "not ((width < 200pt) or (height < 100pt))",
    }) |query| {
        const result = try matchPrint(query, page);
        try std.testing.expect(result.matches);
        try std.testing.expect(!result.unsupported);
    }

    for ([_][]const u8{
        "print and (width > 200pt) or (height > 200pt)",
        "(width > 200pt) and (height > 200pt) or (orientation: portrait)",
        "not (width > 200pt) and (height > 200pt)",
    }) |query| {
        const result = try matchPrint(query, page);
        try std.testing.expect(!result.matches);
        try std.testing.expect(result.unsupported);
    }
}

test "print media supports calculated dimensions and absolute CSS units" {
    const page: Viewport = .{ .width = 300, .height = 400 };
    for ([_][]const u8{
        "(min-width:calc(20pc + 60pt))",
        "(width >= calc(100pt * 3))",
        "(max-height:calc((800pt - 40pt) / 2 + 20pt))",
        "(min-width:100q)",
        "(resolution:calc(150dpi * 2))",
        "(resolution:calc(1.5e2dpi * 2))",
        "(min-width:1e2pt)",
        "(min-width:1em)",
    }) |query| {
        const result = try matchPrint(query, page);
        try std.testing.expect(result.matches);
        try std.testing.expect(!result.unsupported);
    }

    for ([_][]const u8{
        "(width > calc(100pt * 3))",
        "(max-width:100q)",
    }) |query| {
        const result = try matchPrint(query, page);
        try std.testing.expect(!result.matches);
        try std.testing.expect(!result.unsupported);
    }
    for ([_][]const u8{
        "(width:calc(10pt * 2pt))",
        "(width:calc(10pt / 0))",
        "(width:calc(10pt + 2dpi))",
        "(width:calc(10pt+20pt))",
        "(width:calc(1pt) + 299pt)",
        "(width:calc(1e309pt))",
    }) |query| {
        const result = try matchPrint(query, page);
        try std.testing.expect(result.unsupported);
    }
}

test "print media supports nested comparison math" {
    const page: Viewport = .{ .width = 300, .height = 400 };
    for ([_][]const u8{
        "(width:min(300pt, 400pt))",
        "(width:max(200pt, 300pt))",
        "(width:clamp(200pt, 300pt, 400pt))",
        "(width:clamp(300pt, 100pt, 200pt))",
        "(width:calc(max(100pt, 200pt) + min(200pt, 100pt)))",
        "(min-resolution:max(1dppx, 200dpi))",
    }) |query| {
        const result = try matchPrint(query, page);
        try std.testing.expect(result.matches);
        try std.testing.expect(!result.unsupported);
    }
    for ([_][]const u8{
        "(width:min(301pt, 400pt))",
        "(width:clamp(100pt, 200pt, 400pt))",
    }) |query| {
        const result = try matchPrint(query, page);
        try std.testing.expect(!result.matches);
        try std.testing.expect(!result.unsupported);
    }
    for ([_][]const u8{
        "(width:min())",
        "(width:min(100pt,))",
        "(width:max(100pt, 2dpi))",
        "(width:clamp(100pt, 200pt))",
        "(width:clamp(100pt, 200pt, 300pt, 400pt))",
        "(width:min(100pt) + 200pt)",
    }) |query| {
        const result = try matchPrint(query, page);
        try std.testing.expect(result.unsupported);
    }
}
