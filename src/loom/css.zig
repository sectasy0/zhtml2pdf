const std = @import("std");
const c = @import("c");
const image_io = @import("../images.zig");
const syntax = @import("css_syntax.zig");
const model = @import("style.zig");
const Color = model.Color;
const Gradient = model.Gradient;
const BackgroundImage = model.BackgroundImage;
const BackgroundRepeat = model.BackgroundRepeat;
const BackgroundSize = model.BackgroundSize;
const BackgroundPosition = model.BackgroundPosition;
const Transform = model.Transform;
const Edges = model.Edges;
const Border = model.Border;
const Length = model.Length;
const GridTrack = model.GridTrack;
const ItemAlignment = model.ItemAlignment;
const GridPlacement = model.GridPlacement;
const Style = model.Style;
const Page = model.Page;

fn trim(text: []const u8) []const u8 {
    return std.mem.trim(u8, text, " \t\r\n");
}

fn isIdentifier(value: []const u8) bool {
    if (value.len == 0 or value.len > 64 or (!std.ascii.isAlphabetic(value[0]) and value[0] != '-')) return false;
    for (value[1..]) |byte|
        if (!std.ascii.isAlphanumeric(byte) and byte != '-' and byte != '_') return false;
    return true;
}

pub fn supportedDeclaration(pair: Declaration, page: bool) bool {
    if (!page) {
        var probe: Style = .{};
        if (applyLayoutDeclaration(&probe, pair)) |valid| return valid;
    }
    const name = pair.name;
    const value = pair.value;
    if (page) {
        if (std.mem.eql(u8, name, "-loom-print-profile"))
            return std.mem.eql(u8, value, "native") or std.mem.eql(u8, value, "wkhtmltopdf");
        inline for (.{ "size", "margin", "margin-top", "margin-right", "margin-bottom", "margin-left" }) |property| {
            if (std.mem.eql(u8, name, property)) return true;
        }
        return false;
    }
    const keywords = .{
        .{ "position", "static", "relative", "absolute", "fixed" },              .{ "display", "block", "inline", "inline-block", "none", "flex", "grid" },
        .{ "float", "none", "right" },                                           .{ "justify-content", "normal", "start", "flex-start", "space-between" },
        .{ "white-space", "normal", "nowrap", "pre", "pre-wrap" },               .{ "text-transform", "none", "uppercase" },
        .{ "text-align", "left", "right", "center", "start", "end", "justify" }, .{ "box-sizing", "content-box", "border-box" },
        .{ "object-fit", "fill", "contain", "cover", "none", "scale-down" },     .{ "vertical-align", "top", "middle", "bottom" },
        .{ "border-collapse", "collapse", "separate" },                          .{ "direction", "ltr", "rtl" },
        .{ "font-style", "normal", "italic" },                                   .{ "list-style-position", "inside", "outside" },
    };
    inline for (keywords) |entry| {
        if (std.mem.eql(u8, name, entry[0])) {
            inline for (entry, 0..) |keyword, index| {
                if (index != 0 and std.mem.eql(u8, value, keyword)) return true;
            }
            return false;
        }
    }
    if (std.mem.eql(u8, name, "background"))
        return std.mem.eql(u8, value, "none") or parseColor(value) != null or parseGradient(value) != null or parseBackgroundLayers(value, true) != null;
    if (std.mem.eql(u8, name, "background-color")) return parseColor(value) != null;
    if (std.mem.eql(u8, name, "background-image")) return parseBackgroundLayers(value, false) != null;
    if (std.mem.eql(u8, name, "background-size")) return parseBackgroundSizes(value, 12) != null;
    if (std.mem.eql(u8, name, "background-repeat")) return parseBackgroundRepeats(value) != null;
    if (std.mem.eql(u8, name, "background-position")) return parseBackgroundPositions(value, 12) != null;
    if (std.mem.eql(u8, name, "opacity")) return parseOpacity(value) != null;
    if (std.mem.eql(u8, name, "isolation"))
        return std.mem.eql(u8, value, "auto") or std.mem.eql(u8, value, "isolate");
    if (std.mem.eql(u8, name, "transform")) return parseTransform(value, 12) != null;
    if (std.mem.eql(u8, name, "transform-origin")) return parseTransformOrigin(value, 12) != null;
    if (std.mem.eql(u8, name, "break-inside") or std.mem.eql(u8, name, "page-break-inside"))
        return std.mem.eql(u8, value, "auto") or std.mem.eql(u8, value, "avoid") or
            (std.mem.eql(u8, name, "break-inside") and std.mem.eql(u8, value, "avoid-page"));
    if (std.mem.eql(u8, name, "widows") or std.mem.eql(u8, name, "orphans")) {
        const count = std.fmt.parseInt(u16, value, 10) catch return false;
        return count > 0;
    }
    if (std.mem.eql(u8, name, "z-index"))
        return std.mem.eql(u8, value, "auto") or (std.fmt.parseInt(i32, value, 10) catch return false) >= std.math.minInt(i32);
    if (std.mem.eql(u8, name, "grid-template-columns")) {
        var words = std.mem.tokenizeAny(u8, value, " \t");
        var count: usize = 0;
        while (words.next()) |word| {
            if (!std.mem.eql(u8, word, "1fr")) return false;
            count += 1;
        }
        return count > 0;
    }
    inline for (.{
        "font",            "font-size",            "font-family", "font-weight",   "font-style",        "line-height",       "letter-spacing",   "direction",
        "text-decoration", "text-decoration-line", "color",       "border-radius", "margin",            "margin-top",        "margin-right",     "margin-bottom",
        "margin-left",     "padding",              "padding-top", "padding-right", "padding-bottom",    "padding-left",      "border",           "border-top",
        "border-right",    "border-bottom",        "border-left", "width",         "height",            "min-width",         "max-width",        "min-height",
        "top",             "bottom",               "left",        "right",         "gap",               "page-break-before", "page-break-after", "break-before",
        "break-after",     "border-spacing",       "content",     "counter-reset", "counter-increment", "page",              "string-set",       "column-count",
        "column-width",    "column-gap",
    }) |property| {
        if (std.mem.eql(u8, name, property)) return true;
    }
    return false;
}

fn parseOpacity(value: []const u8) ?f64 {
    const percent = std.mem.endsWith(u8, value, "%");
    const number = if (percent) value[0 .. value.len - 1] else value;
    if (number.len == 0 or std.ascii.isWhitespace(number[number.len - 1])) return null;
    const parsed = std.fmt.parseFloat(f64, number) catch return null;
    if (!std.math.isFinite(parsed)) return null;
    return std.math.clamp(if (percent) parsed / 100 else parsed, 0, 1);
}

fn parseAlignment(value: []const u8) ?ItemAlignment {
    if (std.mem.eql(u8, value, "stretch")) return .stretch;
    if (std.mem.eql(u8, value, "start") or std.mem.eql(u8, value, "flex-start")) return .start;
    if (std.mem.eql(u8, value, "end") or std.mem.eql(u8, value, "flex-end")) return .end;
    if (std.mem.eql(u8, value, "center")) return .center;
    if (std.mem.eql(u8, value, "baseline")) return .baseline;
    return null;
}

fn parseGridPlacement(value: []const u8) ?GridPlacement {
    var parts = std.mem.splitScalar(u8, value, '/');
    const start = parseGridEdge(trim(parts.next() orelse return null)) orelse return null;
    const end = if (parts.next()) |raw_end| parseGridEdge(trim(raw_end)) orelse return null else implicitGridEdge(start);
    if (parts.next() != null) return null;
    return .{ .start = start, .end = end };
}

fn implicitGridEdge(edge: model.GridEdge) model.GridEdge {
    return switch (edge) {
        .line => |line| switch (line) {
            .named => |named| if (named.occurrence == null) edge else .auto,
            else => .auto,
        },
        else => .auto,
    };
}

fn gridName(value: []const u8) bool {
    if (value.len == 0 or std.ascii.isDigit(value[0]) or
        std.mem.eql(u8, value, "auto") or std.mem.eql(u8, value, "span") or
        std.mem.eql(u8, value, "inherit") or std.mem.eql(u8, value, "initial") or
        std.mem.eql(u8, value, "unset") or std.mem.eql(u8, value, "revert")) return false;
    if (value[0] == '-' and (value.len == 1 or std.ascii.isDigit(value[1]))) return false;
    for (value) |char| if (!std.ascii.isAlphanumeric(char) and char != '-' and char != '_') return false;
    return true;
}

fn parseGridEdge(value: []const u8) ?model.GridEdge {
    if (std.mem.eql(u8, value, "auto")) return .auto;
    var tokens = std.mem.tokenizeAny(u8, value, " \t\r\n");
    var span_keyword = false;
    var span_count: ?usize = null;
    var span_name: ?[]const u8 = null;
    var valid_span = true;
    var token_count: usize = 0;
    var span_index: usize = 0;
    while (tokens.next()) |token| {
        if (std.mem.eql(u8, token, "span")) {
            if (span_keyword) return null;
            span_keyword = true;
            span_index = token_count;
        } else if (std.fmt.parseInt(usize, token, 10)) |number| {
            if (span_count != null or number == 0 or number > 4096) valid_span = false;
            span_count = number;
        } else |_| {
            if (span_name != null or !gridName(token)) valid_span = false;
            span_name = token;
        }
        token_count += 1;
    }
    if (span_keyword) {
        if (!valid_span or (span_count == null and span_name == null) or
            (token_count == 3 and span_index == 1)) return null;
        if (span_name) |name| return .{ .named_span = .{ .name = name, .count = span_count orelse 1 } };
        return .{ .span = span_count.? };
    }
    if (parseGridLine(value)) |line| return .{ .line = line };
    var words = std.mem.tokenizeAny(u8, value, " \t\r\n");
    const first = words.next() orelse return null;
    const second = words.next();
    if (words.next() != null) return null;
    if (second) |other| {
        const name = if (gridName(first)) first else if (gridName(other)) other else return null;
        const number = if (std.mem.eql(u8, name, first)) other else first;
        const occurrence = std.fmt.parseInt(i32, number, 10) catch return null;
        if (occurrence == 0 or occurrence < -4096 or occurrence > 4096) return null;
        return .{ .line = .{ .named = .{ .name = name, .occurrence = occurrence } } };
    }
    if (gridName(first)) return .{ .line = .{ .named = .{ .name = first } } };
    return null;
}

pub const GridAreas = struct {
    pub const Area = struct {
        name: []const u8,
        left: usize,
        right: usize,
        top: usize,
        bottom: usize,
        cells: usize,
    };
    areas: [32]Area = undefined,
    count: usize = 0,
    columns: usize = 0,
    rows: usize = 0,
};

pub fn parseGridAreas(value: []const u8) ?GridAreas {
    var result: GridAreas = .{};
    if (std.mem.eql(u8, value, "none")) return result;
    var cursor: usize = 0;
    while (cursor < value.len) {
        while (cursor < value.len and std.ascii.isWhitespace(value[cursor])) : (cursor += 1) {}
        if (cursor == value.len) break;
        const quote = value[cursor];
        if (quote != '\'' and quote != '"') return null;
        cursor += 1;
        var col: usize = 0;
        while (cursor < value.len and value[cursor] != quote) {
            if (std.ascii.isWhitespace(value[cursor])) {
                cursor += 1;
                continue;
            }
            const start = cursor;
            if (value[cursor] == '.') {
                while (cursor < value.len and value[cursor] == '.') : (cursor += 1) {}
            } else {
                while (cursor < value.len and (std.ascii.isAlphanumeric(value[cursor]) or value[cursor] == '-' or value[cursor] == '_')) : (cursor += 1) {}
                if (!gridName(value[start..cursor])) return null;
                const name = value[start..cursor];
                var index: usize = 0;
                while (index < result.count and !std.mem.eql(u8, result.areas[index].name, name)) : (index += 1) {}
                if (index == result.count) {
                    if (index == result.areas.len) return null;
                    result.areas[index] = .{ .name = name, .left = col, .right = col + 1, .top = result.rows, .bottom = result.rows + 1, .cells = 0 };
                    result.count += 1;
                }
                const area = &result.areas[index];
                area.left = @min(area.left, col);
                area.right = @max(area.right, col + 1);
                area.bottom = result.rows + 1;
                area.cells += 1;
            }
            col += 1;
            if (col > 32) return null;
        }
        if (cursor == value.len or col == 0 or (result.rows != 0 and col != result.columns)) return null;
        result.columns = col;
        result.rows += 1;
        if (result.rows > 4096) return null;
        cursor += 1;
    }
    if (result.rows == 0) return null;
    for (result.areas[0..result.count]) |area| {
        if (area.cells != (area.right - area.left) * (area.bottom - area.top)) return null;
    }
    return result;
}

fn parseGridLine(value: []const u8) ?model.GridLine {
    const number = std.fmt.parseInt(i32, value, 10) catch return null;
    if (number == 0 or number < -4097 or number > 4097) return null;
    return if (number > 0) .{ .from_start = @intCast(number - 1) } else .{ .from_end = @intCast(-number) };
}

pub const GridLineNames = struct {
    pub const Entry = struct { name: []const u8, line: usize };
    entries: [256]Entry = undefined,
    count: usize = 0,
};

pub fn parseGridTracks(value: []const u8, font_size: f64, tracks: *[32]GridTrack, count: *usize, depth: usize, names: ?*GridLineNames, allow_names: bool) bool {
    if (depth > 4) return false;
    const initial_count = count.*;
    var index: usize = 0;
    while (index < value.len) {
        while (index < value.len and std.ascii.isWhitespace(value[index])) : (index += 1) {}
        if (index == value.len) break;
        if (value[index] == '[') {
            if (!allow_names) return false;
            const close = std.mem.indexOfScalarPos(u8, value, index + 1, ']') orelse return false;
            var line_names = std.mem.tokenizeAny(u8, value[index + 1 .. close], " \t\r\n");
            while (line_names.next()) |name| {
                if (!gridName(name)) return false;
                if (names) |entries| {
                    if (entries.count == entries.entries.len) return false;
                    entries.entries[entries.count] = .{ .name = name, .line = count.* };
                    entries.count += 1;
                }
            }
            index = close + 1;
            continue;
        }
        const start = index;
        var parentheses: usize = 0;
        while (index < value.len) : (index += 1) {
            if (value[index] == '(') parentheses += 1;
            if (value[index] == ')') {
                if (parentheses == 0) return false;
                parentheses -= 1;
            }
            if (parentheses == 0 and (std.ascii.isWhitespace(value[index]) or value[index] == '[')) break;
        }
        if (parentheses != 0) return false;
        var token = value[start..index];
        if (std.mem.startsWith(u8, token, "repeat(") and std.mem.endsWith(u8, token, ")")) {
            const inner = token[7 .. token.len - 1];
            const comma = std.mem.indexOfScalar(u8, inner, ',') orelse return false;
            const repetitions = std.fmt.parseInt(usize, trim(inner[0..comma]), 10) catch return false;
            if (repetitions == 0 or repetitions > 32) return false;
            for (0..repetitions) |_| if (!parseGridTracks(trim(inner[comma + 1 ..]), font_size, tracks, count, depth + 1, names, allow_names)) return false;
            continue;
        }
        if (count.* == tracks.len) return false;
        var track: GridTrack = .{};
        var minmax = false;
        if (std.mem.startsWith(u8, token, "minmax(") and std.mem.endsWith(u8, token, ")")) {
            minmax = true;
            const inner = token[7 .. token.len - 1];
            const comma = std.mem.indexOfScalar(u8, inner, ',') orelse return false;
            const minimum = trim(inner[0..comma]);
            if (std.mem.eql(u8, minimum, "auto")) {
                track.minimum_auto = true;
            } else {
                track.minimum = parseLength(minimum, font_size) orelse return false;
                if (!std.math.isFinite(track.minimum.value) or track.minimum.value < 0) return false;
            }
            token = trim(inner[comma + 1 ..]);
        }
        if (!minmax and std.mem.startsWith(u8, token, "fit-content(") and std.mem.endsWith(u8, token, ")")) {
            const argument = parseLength(token["fit-content(".len .. token.len - 1], font_size) orelse return false;
            if (!std.math.isFinite(argument.value) or argument.value < 0) return false;
            track.fit_content = argument;
            track.minimum_auto = true;
            track.intrinsic = .max_content;
        } else if (!minmax and std.mem.eql(u8, token, "min-content")) {
            track.intrinsic = .min_content;
        } else if (!minmax and std.mem.eql(u8, token, "max-content")) {
            track.intrinsic = .max_content;
        } else if (std.mem.endsWith(u8, token, "fr")) {
            track.fraction = std.fmt.parseFloat(f64, token[0 .. token.len - 2]) catch return false;
            if (!std.math.isFinite(track.fraction) or track.fraction < 0) return false;
            track.fractional = true;
            track.minimum_auto = track.minimum_auto or !minmax;
        } else if (!std.mem.eql(u8, token, "auto")) {
            track.size = parseLength(token, font_size) orelse return false;
            if (!std.math.isFinite(track.size.?.value) or track.size.?.value < 0) return false;
            track.bounded = minmax;
        }
        if (minmax and track.minimum_auto and !track.fractional) return false;
        tracks[count.*] = track;
        count.* += 1;
    }
    return count.* > initial_count;
}

fn applyLayoutDeclaration(style: *Style, pair: Declaration) ?bool {
    var candidate = style.*;
    const valid = applyLayoutDeclarationInner(&candidate, pair) orelse return null;
    if (valid) style.* = candidate;
    return valid;
}

fn applyLayoutDeclarationInner(style: *Style, pair: Declaration) ?bool {
    const name = pair.name;
    const value = pair.value;
    if (std.mem.eql(u8, name, "float")) {
        if (!std.mem.eql(u8, value, "left") and !std.mem.eql(u8, value, "right") and
            !std.mem.eql(u8, value, "none") and !std.mem.eql(u8, value, "footnote")) return false;
        style.float_left = std.mem.eql(u8, value, "left");
        style.float_right = std.mem.eql(u8, value, "right");
        style.footnote = std.mem.eql(u8, value, "footnote");
    } else if (std.mem.eql(u8, name, "clear")) {
        style.clear = std.meta.stringToEnum(@FieldType(Style, "clear"), value) orelse return false;
    } else if (std.mem.eql(u8, name, "flex-direction")) {
        style.flex_direction = if (std.mem.eql(u8, value, "row")) .row else if (std.mem.eql(u8, value, "row-reverse")) .row_reverse else if (std.mem.eql(u8, value, "column")) .column else if (std.mem.eql(u8, value, "column-reverse")) .column_reverse else return false;
    } else if (std.mem.eql(u8, name, "flex-wrap")) {
        style.flex_wrap = if (std.mem.eql(u8, value, "nowrap")) .nowrap else if (std.mem.eql(u8, value, "wrap")) .wrap else if (std.mem.eql(u8, value, "wrap-reverse")) .wrap_reverse else return false;
    } else if (std.mem.eql(u8, name, "flex-flow")) {
        var words = std.mem.tokenizeAny(u8, value, " \t\r\n");
        var seen = false;
        while (words.next()) |word| {
            const key = if (std.mem.eql(u8, word, "nowrap") or std.mem.startsWith(u8, word, "wrap")) "flex-wrap" else "flex-direction";
            if (!(applyLayoutDeclaration(style, .{ .name = key, .value = word }) orelse false)) return false;
            seen = true;
        }
        if (!seen) return false;
    } else if (std.mem.eql(u8, name, "flex-grow") or std.mem.eql(u8, name, "flex-shrink")) {
        const number = std.fmt.parseFloat(f64, value) catch return false;
        if (!std.math.isFinite(number) or number < 0 or number > 1_000_000) return false;
        if (std.mem.eql(u8, name, "flex-grow")) style.flex_grow = number else style.flex_shrink = number;
    } else if (std.mem.eql(u8, name, "flex-basis")) {
        const basis = if (std.mem.eql(u8, value, "auto")) null else parseLength(value, style.font_size) orelse return false;
        if (basis != null and basis.?.value < 0) return false;
        style.flex_basis = basis;
    } else if (std.mem.eql(u8, name, "column-count")) {
        const count = std.fmt.parseInt(usize, value, 10) catch return false;
        if (count == 0 or count > 12) return false;
        style.multi_column_count = count;
    } else if (std.mem.eql(u8, name, "column-width")) {
        style.multi_column_width = parseLength(value, style.font_size) orelse return false;
    } else if (std.mem.eql(u8, name, "column-gap")) {
        const gap = parseLength(value, style.font_size) orelse return false;
        style.multi_column_gap = @max(0, gap.value);
        style.column_gap = @max(0, gap.value);
    } else if (std.mem.eql(u8, name, "page")) {
        if (std.mem.eql(u8, value, "auto")) style.page_name = null else if (isIdentifier(value)) style.page_name = value else return false;
    } else if (std.mem.eql(u8, name, "position") and std.mem.startsWith(u8, value, "running(")) {
        const close = std.mem.indexOfScalar(u8, value, ')') orelse return false;
        const running_name = trim(value["running(".len..close]);
        if (!isIdentifier(running_name)) return false;
        style.running_name = running_name;
        style.position = .absolute;
    } else if (std.mem.eql(u8, name, "flex")) {
        if (std.mem.eql(u8, value, "none")) {
            style.flex_grow = 0;
            style.flex_shrink = 0;
            style.flex_basis = null;
        } else if (std.mem.eql(u8, value, "auto") or std.mem.eql(u8, value, "initial")) {
            style.flex_grow = if (std.mem.eql(u8, value, "auto")) 1 else 0;
            style.flex_shrink = 1;
            style.flex_basis = null;
        } else {
            var words = std.mem.tokenizeAny(u8, value, " \t\r\n");
            const grow = words.next() orelse return false;
            if (!(applyLayoutDeclaration(style, .{ .name = "flex-grow", .value = grow }) orelse false)) return false;
            style.flex_shrink = 1;
            style.flex_basis = .{ .value = 0 };
            if (words.next()) |second| {
                if (std.fmt.parseFloat(f64, second)) |_| {
                    if (!(applyLayoutDeclaration(style, .{ .name = "flex-shrink", .value = second }) orelse false)) return false;
                    if (words.next()) |basis| if (!(applyLayoutDeclaration(style, .{ .name = "flex-basis", .value = basis }) orelse false)) return false;
                } else |_| {
                    if (!(applyLayoutDeclaration(style, .{ .name = "flex-basis", .value = second }) orelse false)) return false;
                }
            }
            if (words.next() != null) return false;
        }
    } else if (std.mem.eql(u8, name, "justify-content")) {
        style.justify = if (std.mem.eql(u8, value, "normal")) .normal else if (std.mem.eql(u8, value, "stretch")) .stretch else if (std.mem.eql(u8, value, "start") or std.mem.eql(u8, value, "flex-start")) .start else if (std.mem.eql(u8, value, "end") or std.mem.eql(u8, value, "flex-end")) .end else if (std.mem.eql(u8, value, "center")) .center else if (std.mem.eql(u8, value, "space-between")) .space_between else if (std.mem.eql(u8, value, "space-around")) .space_around else if (std.mem.eql(u8, value, "space-evenly")) .space_evenly else return false;
        style.space_between = style.justify == .space_between;
    } else if (std.mem.eql(u8, name, "align-content")) {
        style.align_content = if (std.mem.eql(u8, value, "stretch") or std.mem.eql(u8, value, "normal")) .stretch else if (std.mem.eql(u8, value, "start") or std.mem.eql(u8, value, "flex-start")) .start else if (std.mem.eql(u8, value, "end") or std.mem.eql(u8, value, "flex-end")) .end else if (std.mem.eql(u8, value, "center")) .center else if (std.mem.eql(u8, value, "space-between")) .space_between else if (std.mem.eql(u8, value, "space-around")) .space_around else if (std.mem.eql(u8, value, "space-evenly")) .space_evenly else return false;
    } else if (std.mem.eql(u8, name, "align-items") or std.mem.eql(u8, name, "align-self") or std.mem.eql(u8, name, "justify-items") or std.mem.eql(u8, name, "justify-self")) {
        const self = std.mem.endsWith(u8, name, "-self");
        const alignment: ?ItemAlignment = if (self and std.mem.eql(u8, value, "auto")) null else parseAlignment(value) orelse return false;
        if (std.mem.startsWith(u8, name, "align")) {
            if (self) style.align_self = alignment else style.align_items = alignment.?;
        } else {
            if (self) style.justify_self = alignment else style.justify_items = alignment.?;
        }
    } else if (std.mem.eql(u8, name, "order")) {
        style.order = std.fmt.parseInt(i32, value, 10) catch return false;
    } else if (std.mem.eql(u8, name, "gap") or std.mem.eql(u8, name, "row-gap") or std.mem.eql(u8, name, "column-gap")) {
        var words = std.mem.tokenizeAny(u8, value, " \t\r\n");
        const first = parseLength(words.next() orelse return false, style.font_size) orelse return false;
        if (first.percent or first.value < 0) return false;
        if (std.mem.eql(u8, name, "gap")) {
            const second = if (words.next()) |word| parseLength(word, style.font_size) orelse return false else first;
            if (second.percent or second.value < 0 or words.next() != null) return false;
            style.gap = first.value;
            style.row_gap = first.value;
            style.column_gap = second.value;
        } else {
            if (words.next() != null) return false;
            if (std.mem.eql(u8, name, "row-gap")) style.row_gap = first.value else style.column_gap = first.value;
        }
    } else if (std.mem.eql(u8, name, "grid-template-columns") or std.mem.eql(u8, name, "grid-template-rows")) {
        var tracks: [32]GridTrack = @splat(.{});
        var count: usize = 0;
        var names: GridLineNames = .{};
        if (!std.mem.eql(u8, value, "none") and !parseGridTracks(value, style.font_size, &tracks, &count, 0, &names, true)) return false;
        if (std.mem.eql(u8, name, "grid-template-columns")) {
            style.grid_tracks = tracks;
            style.columns = count;
            style.grid_columns_explicit = true;
            style.grid_column_template = if (names.count > 0) value else null;
        } else {
            for (tracks[0..count]) |track| if (track.intrinsic != .none) return false;
            style.grid_rows = tracks;
            style.grid_row_count = count;
            style.grid_row_template = if (names.count > 0) value else null;
        }
    } else if (std.mem.eql(u8, name, "grid-template-areas")) {
        _ = parseGridAreas(value) orelse return false;
        style.grid_areas = if (std.mem.eql(u8, value, "none")) null else value;
    } else if (std.mem.eql(u8, name, "grid-column") or std.mem.eql(u8, name, "grid-row")) {
        const placement = parseGridPlacement(value) orelse return false;
        if (std.mem.eql(u8, name, "grid-column")) style.grid_column = placement else style.grid_row = placement;
    } else if (std.mem.eql(u8, name, "grid-area")) {
        var edges: [4]model.GridEdge = @splat(.auto);
        var parts = std.mem.splitScalar(u8, value, '/');
        var count: usize = 0;
        while (parts.next()) |part| {
            if (count == edges.len) return false;
            edges[count] = parseGridEdge(trim(part)) orelse return false;
            count += 1;
        }
        if (count < 2) edges[1] = implicitGridEdge(edges[0]);
        if (count < 3) edges[2] = implicitGridEdge(edges[0]);
        if (count < 4) edges[3] = implicitGridEdge(edges[1]);
        style.grid_row = .{ .start = edges[0], .end = edges[2] };
        style.grid_column = .{ .start = edges[1], .end = edges[3] };
    } else if (std.mem.eql(u8, name, "grid-column-start") or std.mem.eql(u8, name, "grid-column-end") or
        std.mem.eql(u8, name, "grid-row-start") or std.mem.eql(u8, name, "grid-row-end"))
    {
        const edge = parseGridEdge(value) orelse return false;
        const placement = if (std.mem.startsWith(u8, name, "grid-column-")) &style.grid_column else &style.grid_row;
        if (std.mem.endsWith(u8, name, "-start")) placement.start = edge else placement.end = edge;
    } else if (std.mem.eql(u8, name, "grid-auto-rows") or std.mem.eql(u8, name, "grid-auto-columns")) {
        var tracks: [32]GridTrack = @splat(.{});
        var count: usize = 0;
        if (std.mem.indexOf(u8, value, "repeat(") != null or !parseGridTracks(value, style.font_size, &tracks, &count, 0, null, false)) return false;
        if (std.mem.eql(u8, name, "grid-auto-rows")) {
            for (tracks[0..count]) |track| if (track.intrinsic != .none) return false;
            style.grid_auto_rows = tracks;
            style.grid_auto_row_count = count;
        } else {
            for (tracks[0..count]) |track| if (track.fit_content != null) return false;
            style.grid_auto_columns = tracks;
            style.grid_auto_column_count = count;
        }
    } else if (std.mem.eql(u8, name, "grid-auto-flow")) {
        style.grid_flow_column = false;
        style.grid_dense = false;
        var words = std.mem.tokenizeAny(u8, value, " \t\r\n");
        var seen = false;
        while (words.next()) |word| {
            if (std.mem.eql(u8, word, "column")) style.grid_flow_column = true else if (std.mem.eql(u8, word, "dense")) style.grid_dense = true else if (!std.mem.eql(u8, word, "row")) return false;
            seen = true;
        }
        if (!seen) return false;
    } else return null;
    return true;
}

pub const Declaration = struct { name: []const u8, value: []const u8, important: bool = false };

pub const CssDeclarations = struct {
    text: []const u8,
    cursor: usize = 0,

    pub fn next(self: *CssDeclarations) syntax.Error!?[]const u8 {
        if (self.cursor >= self.text.len) return null;
        const start = self.cursor;
        if (try syntax.findTopLevel(self.text, start, ';')) |end| {
            self.cursor = end + 1;
            return self.text[start..end];
        }
        self.cursor = self.text.len;
        return self.text[start..];
    }
};

pub fn splitDeclaration(text: []const u8) syntax.Error!?Declaration {
    const colon = (try syntax.findTopLevel(text, 0, ':')) orelse return null;
    var value = trim(text[colon + 1 ..]);
    var important = false;
    var cursor: usize = 0;
    while (try syntax.findTopLevel(value, cursor, '!')) |bang| {
        if (std.ascii.eqlIgnoreCase(trim(value[bang + 1 ..]), "important")) {
            value = trim(value[0..bang]);
            important = true;
            break;
        }
        cursor = bang + 1;
    }
    return .{ .name = trim(text[0..colon]), .value = value, .important = important };
}

pub fn applyPageDeclarations(page: *Page, declarations: []const u8) syntax.Error!void {
    var parsed: CssDeclarations = .{ .text = declarations };
    while (try parsed.next()) |item| {
        const pair = (try splitDeclaration(item)) orelse continue;
        if (std.mem.eql(u8, pair.name, "-loom-print-profile")) {
            if (std.mem.eql(u8, pair.value, "wkhtmltopdf")) page.print_profile = .wkhtmltopdf;
            if (std.mem.eql(u8, pair.value, "native")) page.print_profile = .native;
        } else if (std.mem.eql(u8, pair.name, "size")) {
            if (std.mem.indexOf(u8, pair.value, "A4") != null) {
                page.width = 595.28;
                page.height = 841.89;
            } else if (std.mem.indexOf(u8, pair.value, "A5") != null) {
                page.width = 419.53;
                page.height = 595.28;
            } else if (std.mem.indexOf(u8, pair.value, "Letter") != null) {
                page.width = 612;
                page.height = 792;
            } else if (std.mem.indexOf(u8, pair.value, "Legal") != null) {
                page.width = 612;
                page.height = 1008;
            } else {
                var dimensions = std.mem.tokenizeAny(u8, pair.value, " \t");
                const first = dimensions.next() orelse continue;
                if (parseLength(first, 12)) |width| {
                    const second = dimensions.next() orelse first;
                    if (parseLength(second, 12)) |height| {
                        if (!width.percent and !height.percent and width.value > 0 and height.value > 0) {
                            page.width = width.value;
                            page.height = height.value;
                        }
                    }
                }
            }
            if (std.mem.indexOf(u8, pair.value, "landscape") != null) {
                const width = @min(page.width, page.height);
                page.width = @max(page.width, page.height);
                page.height = width;
            } else if (std.mem.indexOf(u8, pair.value, "portrait") != null) {
                const height = @max(page.width, page.height);
                page.width = @min(page.width, page.height);
                page.height = height;
            }
        } else if (std.mem.eql(u8, pair.name, "margin")) {
            if (parseEdges(pair.value, 12)) |edges| page.margin = edges;
        } else applyEdge(&page.margin, "margin-", pair, 12);
    }
}

pub fn applyDeclarations(style: *Style, declarations: []const u8, parent_font_size: f64, important: bool, fonts_only: bool) syntax.Error!void {
    var parsed: CssDeclarations = .{ .text = declarations };
    while (try parsed.next()) |item| {
        const pair = (try splitDeclaration(item)) orelse continue;
        if (pair.important != important) continue;
        const name = pair.name;
        const value = pair.value;
        const font_property = std.mem.eql(u8, name, "font") or std.mem.startsWith(u8, name, "font-");
        if (font_property != fonts_only) {
            if (!fonts_only and std.mem.eql(u8, name, "font")) {
                var candidate = style.*;
                applyFontShorthand(&candidate, value, parent_font_size);
                style.line_height = candidate.line_height;
                style.line_height_points = candidate.line_height_points;
            }
            continue;
        }
        if (!fonts_only and applyLayoutDeclaration(style, pair) != null) continue;
        if (std.mem.eql(u8, name, "font-size")) {
            if (parseLength(value, parent_font_size)) |size| {
                const points = size.resolve(parent_font_size);
                if (points >= 0) style.font_size = @max(0.1, points);
            }
        } else if (std.mem.eql(u8, name, "font-family")) {
            style.font_family = fontList(value);
        } else if (std.mem.eql(u8, name, "font")) {
            applyFontShorthand(style, value, parent_font_size);
        } else if (std.mem.eql(u8, name, "font-weight")) {
            style.bold = std.mem.eql(u8, value, "bold") or (std.fmt.parseInt(u16, value, 10) catch 400) >= 600;
        } else if (std.mem.eql(u8, name, "font-style")) {
            style.italic = std.mem.eql(u8, value, "italic");
        } else if (std.mem.eql(u8, name, "line-height")) {
            applyLineHeight(style, value);
        } else if (std.mem.eql(u8, name, "list-style-position")) {
            style.list_inside = std.mem.eql(u8, value, "inside");
        } else if (std.mem.eql(u8, name, "letter-spacing")) {
            if (parseLength(value, style.font_size)) |size| style.letter_spacing = size.value;
        } else if (std.mem.eql(u8, name, "text-transform")) {
            style.uppercase = std.mem.eql(u8, value, "uppercase");
        } else if (std.mem.eql(u8, name, "white-space")) {
            style.nowrap = std.mem.eql(u8, value, "nowrap") or std.mem.eql(u8, value, "pre");
            style.preserve_whitespace = std.mem.eql(u8, value, "pre") or std.mem.eql(u8, value, "pre-wrap");
        } else if (std.mem.eql(u8, name, "text-decoration") or std.mem.eql(u8, name, "text-decoration-line")) {
            style.underline = std.mem.indexOf(u8, value, "underline") != null;
            style.strikethrough = std.mem.indexOf(u8, value, "line-through") != null;
        } else if (std.mem.eql(u8, name, "color")) {
            if (parseColor(value)) |color| style.color = color;
        } else if (std.mem.eql(u8, name, "transform")) {
            if (parseTransform(value, style.font_size)) |transform| style.transform = transform;
        } else if (std.mem.eql(u8, name, "transform-origin")) {
            if (parseTransformOrigin(value, style.font_size)) |origin| {
                style.transform_origin_x = origin.x;
                style.transform_origin_y = origin.y;
                style.transform_origin_z = origin.z;
            }
        } else if (std.mem.eql(u8, name, "background")) {
            if (!supportedDeclaration(.{ .name = name, .value = value }, false)) continue;
            style.background_images = @splat(null);
            style.background_count = 0;
            style.background_sizes = @splat(.{});
            style.background_repeats = @splat(.repeat);
            style.background_positions = @splat(.{});
            if (parseBackgroundLayers(value, true)) |layers| {
                style.background_images = layers.images;
                style.background_count = layers.count;
                for (layers.images[0..layers.count], 0..) |maybe_image, index| {
                    if (maybe_image) |image| {
                        style.background_repeats[index] = image.repeat;
                        style.background_positions[index] = .{ .x = image.x, .y = image.y };
                    }
                }
            }
            style.gradient = parseGradient(value);
            style.background = if (style.gradient == null) parseColor(value) else null;
        } else if (std.mem.eql(u8, name, "background-color")) {
            if (parseColor(value)) |color| style.background = color;
        } else if (std.mem.eql(u8, name, "background-image")) {
            if (parseBackgroundLayers(value, false)) |layers| {
                style.background_images = layers.images;
                style.background_count = layers.count;
                style.gradient = null;
            }
        } else if (std.mem.eql(u8, name, "background-size")) {
            if (parseBackgroundSizes(value, style.font_size)) |sizes| style.background_sizes = sizes;
        } else if (std.mem.eql(u8, name, "background-repeat")) {
            if (parseBackgroundRepeats(value)) |repeats| style.background_repeats = repeats;
        } else if (std.mem.eql(u8, name, "background-position")) {
            if (parseBackgroundPositions(value, style.font_size)) |positions| style.background_positions = positions;
        } else if (std.mem.eql(u8, name, "border-radius")) {
            if (parseLength(value, style.font_size)) |radius| style.radius = @max(0, radius.value);
        } else if (std.mem.eql(u8, name, "text-align")) {
            style.alignment = if (std.mem.eql(u8, value, "right")) .right else if (std.mem.eql(u8, value, "center")) .center else if (std.mem.eql(u8, value, "start")) .start else if (std.mem.eql(u8, value, "end")) .end else if (std.mem.eql(u8, value, "justify")) .justify else .left;
        } else if (std.mem.eql(u8, name, "direction")) {
            style.direction = if (std.mem.eql(u8, value, "rtl")) .rtl else if (std.mem.eql(u8, value, "ltr")) .ltr else .auto;
        } else if (std.mem.eql(u8, name, "margin")) {
            if (parseEdges(value, style.font_size)) |edges| style.margin = edges;
            var words = std.mem.tokenizeAny(u8, value, " \t");
            var values: [4][]const u8 = .{ "", "", "", "" };
            var count: usize = 0;
            while (words.next()) |word| {
                if (count == 4) break;
                values[count] = word;
                count += 1;
            }
            style.auto_left = count > 0 and std.mem.eql(u8, values[if (count == 4) 3 else if (count >= 2) 1 else 0], "auto");
            style.auto_right = count > 0 and std.mem.eql(u8, values[if (count >= 2) 1 else 0], "auto");
        } else if (std.mem.startsWith(u8, name, "margin-")) {
            applyEdge(&style.margin, "margin-", pair, style.font_size);
            if (std.mem.eql(u8, name, "margin-left")) style.auto_left = std.mem.eql(u8, value, "auto");
            if (std.mem.eql(u8, name, "margin-right")) style.auto_right = std.mem.eql(u8, value, "auto");
        } else if (std.mem.eql(u8, name, "padding")) {
            if (parseEdges(value, style.font_size)) |edges| style.padding = edges;
        } else if (std.mem.startsWith(u8, name, "padding-")) {
            applyEdge(&style.padding, "padding-", pair, style.font_size);
        } else if (std.mem.eql(u8, name, "border") or std.mem.eql(u8, name, "border-top") or
            std.mem.eql(u8, name, "border-right") or std.mem.eql(u8, name, "border-bottom") or
            std.mem.eql(u8, name, "border-left"))
        {
            if (parseBorder(value, style.font_size, style.color)) |border| {
                if (std.mem.eql(u8, name, "border")) {
                    style.border = .{ .top = border, .right = border, .bottom = border, .left = border };
                } else if (std.mem.eql(u8, name, "border-top")) {
                    style.border.top = border;
                } else if (std.mem.eql(u8, name, "border-right")) {
                    style.border.right = border;
                } else if (std.mem.eql(u8, name, "border-bottom")) {
                    style.border.bottom = border;
                } else if (std.mem.eql(u8, name, "border-left")) {
                    style.border.left = border;
                }
            }
        } else if (std.mem.eql(u8, name, "width")) {
            style.width = parseLength(value, style.font_size);
            style.width_auto = std.mem.eql(u8, value, "auto");
        } else if (std.mem.eql(u8, name, "height")) {
            style.height = parseLength(value, style.font_size);
            style.height_auto = std.mem.eql(u8, value, "auto");
        } else if (std.mem.eql(u8, name, "min-width")) {
            style.min_width = parseLength(value, style.font_size);
        } else if (std.mem.eql(u8, name, "max-width")) {
            style.max_width = parseLength(value, style.font_size);
        } else if (std.mem.eql(u8, name, "min-height")) {
            style.min_height = parseLength(value, style.font_size);
        } else if (std.mem.eql(u8, name, "vertical-align")) {
            style.vertical_alignment = if (std.mem.eql(u8, value, "top")) .top else if (std.mem.eql(u8, value, "bottom")) .bottom else .middle;
        } else if (std.mem.eql(u8, name, "object-fit")) {
            inline for (.{ image_io.Fit.fill, image_io.Fit.contain, image_io.Fit.cover, image_io.Fit.none, image_io.Fit.scale_down }) |fit| {
                const keyword = if (fit == .scale_down) "scale-down" else @tagName(fit);
                if (std.mem.eql(u8, value, keyword)) style.object_fit = fit;
            }
        } else if (std.mem.eql(u8, name, "box-sizing")) {
            style.border_box = std.mem.eql(u8, value, "border-box");
        } else if (std.mem.eql(u8, name, "position")) {
            if (std.mem.startsWith(u8, value, "running(")) {
                const end = std.mem.indexOfScalar(u8, value, ')') orelse continue;
                const running_name = trim(value["running(".len..end]);
                if (isIdentifier(running_name)) style.running_name = running_name;
                style.position = .absolute;
            } else style.position = if (std.mem.eql(u8, value, "absolute")) .absolute else if (std.mem.eql(u8, value, "relative")) .relative else if (std.mem.eql(u8, value, "fixed")) .fixed else .static;
        } else if (std.mem.eql(u8, name, "top")) {
            style.top = parseLength(value, style.font_size);
        } else if (std.mem.eql(u8, name, "bottom")) {
            style.bottom = parseLength(value, style.font_size);
        } else if (std.mem.eql(u8, name, "left")) {
            style.left = parseLength(value, style.font_size);
        } else if (std.mem.eql(u8, name, "right")) {
            style.right = parseLength(value, style.font_size);
        } else if (std.mem.eql(u8, name, "border-collapse")) {
            style.border_collapse = std.mem.eql(u8, value, "collapse");
        } else if (std.mem.eql(u8, name, "border-spacing")) {
            var values = std.mem.tokenizeAny(u8, value, " \t\r\n");
            const first = parseLength(values.next() orelse continue, style.font_size) orelse continue;
            const second = if (values.next()) |token| parseLength(token, style.font_size) orelse continue else first;
            if (values.next() == null and !first.percent and !second.percent and first.value >= 0 and second.value >= 0) {
                style.border_spacing_x = first.value;
                style.border_spacing_y = second.value;
            }
        } else if (std.mem.eql(u8, name, "display")) {
            style.display = if (std.mem.eql(u8, value, "flex")) .flex else if (std.mem.eql(u8, value, "grid")) .grid else if (std.mem.eql(u8, value, "none")) .none else if (std.mem.eql(u8, value, "inline")) .inline_flow else if (std.mem.eql(u8, value, "inline-block")) .inline_block else .block;
        } else if (std.mem.eql(u8, name, "page")) {
            if (std.mem.eql(u8, value, "auto")) {
                style.page_name = null;
            } else if (isIdentifier(value)) style.page_name = value;
        } else if (std.mem.eql(u8, name, "column-count")) {
            if (std.fmt.parseInt(usize, value, 10)) |count| {
                if (count >= 1 and count <= 12) style.multi_column_count = count;
            } else |_| {}
        } else if (std.mem.eql(u8, name, "column-width")) {
            style.multi_column_width = parseLength(value, style.font_size);
        } else if (std.mem.eql(u8, name, "column-gap")) {
            if (parseLength(value, style.font_size)) |gap| style.multi_column_gap = @max(0, gap.value);
        } else if (std.mem.eql(u8, name, "grid-template-columns")) {
            var words = std.mem.tokenizeAny(u8, value, " \t");
            var count: usize = 0;
            while (words.next() != null) count += 1;
            style.columns = @max(1, count);
        } else if (std.mem.eql(u8, name, "gap")) {
            if (parseLength(value, style.font_size)) |size| style.gap = @max(0, size.value);
        } else if (std.mem.eql(u8, name, "justify-content")) {
            style.space_between = std.mem.eql(u8, value, "space-between");
        } else if (std.mem.eql(u8, name, "float")) {
            if (std.mem.eql(u8, value, "footnote")) {
                style.footnote = true;
                style.float_right = false;
            } else style.float_right = std.mem.eql(u8, value, "right");
        } else if (std.mem.eql(u8, name, "string-set")) {
            const end = std.mem.indexOfAny(u8, value, " \t\r\n") orelse value.len;
            const string_name = trim(value[0..end]);
            if (isIdentifier(string_name)) style.string_name = string_name;
        } else if (std.mem.eql(u8, name, "page-break-before") or std.mem.eql(u8, name, "break-before")) {
            style.page_break_before = std.mem.eql(u8, value, "always") or std.mem.eql(u8, value, "page");
        } else if (std.mem.eql(u8, name, "page-break-after") or std.mem.eql(u8, name, "break-after")) {
            style.page_break_after = std.mem.eql(u8, value, "always") or std.mem.eql(u8, value, "page");
        } else if (std.mem.eql(u8, name, "break-inside") or std.mem.eql(u8, name, "page-break-inside")) {
            if (supportedDeclaration(.{ .name = name, .value = value }, false))
                style.page_break_inside_avoid = std.mem.eql(u8, value, "avoid") or std.mem.eql(u8, value, "avoid-page");
        } else if (std.mem.eql(u8, name, "widows")) {
            const count = std.fmt.parseInt(u16, value, 10) catch 0;
            if (count > 0) style.widows = count;
        } else if (std.mem.eql(u8, name, "orphans")) {
            const count = std.fmt.parseInt(u16, value, 10) catch 0;
            if (count > 0) style.orphans = count;
        } else if (std.mem.eql(u8, name, "opacity")) {
            if (parseOpacity(value)) |opacity| style.opacity = opacity;
        } else if (std.mem.eql(u8, name, "isolation")) {
            if (std.mem.eql(u8, value, "isolate")) {
                style.isolation = true;
            } else if (std.mem.eql(u8, value, "auto")) {
                style.isolation = false;
            }
        } else if (std.mem.eql(u8, name, "z-index")) {
            if (std.mem.eql(u8, value, "auto")) {
                style.z_index = 0;
                style.z_index_set = false;
                style.z_index_declared = true;
            } else if (std.fmt.parseInt(i32, value, 10)) |index| {
                style.z_index = index;
                style.z_index_set = true;
                style.z_index_declared = true;
            } else |_| {}
        }
    }
}

fn applyEdge(edges: *Edges, prefix: []const u8, pair: Declaration, font_size: f64) void {
    if (!std.mem.startsWith(u8, pair.name, prefix)) return;
    const length = if (std.mem.eql(u8, pair.value, "auto")) Length{ .value = 0 } else parseLength(pair.value, font_size) orelse return;
    const side = pair.name[prefix.len..];
    if (std.mem.eql(u8, side, "top")) edges.top = length.value;
    if (std.mem.eql(u8, side, "right")) edges.right = length.value;
    if (std.mem.eql(u8, side, "bottom")) edges.bottom = length.value;
    if (std.mem.eql(u8, side, "left")) edges.left = length.value;
}

fn parseEdges(value: []const u8, font_size: f64) ?Edges {
    var words = std.mem.tokenizeAny(u8, value, " \t");
    var lengths: [4]f64 = .{ 0, 0, 0, 0 };
    var count: usize = 0;
    while (words.next()) |word| {
        if (count == 4) return null;
        lengths[count] = if (std.mem.eql(u8, word, "auto")) 0 else (parseLength(word, font_size) orelse return null).value;
        count += 1;
    }
    if (count == 0) return null;
    return .{
        .top = lengths[0],
        .right = lengths[if (count >= 2) 1 else 0],
        .bottom = lengths[if (count >= 3) 2 else 0],
        .left = lengths[if (count == 4) 3 else if (count >= 2) 1 else 0],
    };
}

fn parseBorder(value: []const u8, font_size: f64, color: Color) ?Border {
    if (std.mem.eql(u8, value, "none") or std.mem.eql(u8, value, "0")) return .{};
    var border = Border{ .color = color };
    var words = std.mem.tokenizeAny(u8, value, " \t");
    var found = false;
    while (words.next()) |word| {
        if (parseLength(word, font_size)) |length| {
            border.width = @max(0, length.value);
            found = true;
        } else if (parseColor(word)) |parsed| {
            border.color = parsed;
        } else if (std.mem.eql(u8, word, "double")) border.double = true;
    }
    return if (found) border else null;
}

fn applyFontShorthand(style: *Style, value: []const u8, parent_font_size: f64) void {
    var candidate = style.*;
    candidate.bold = false;
    candidate.italic = false;
    candidate.line_height = 0;
    candidate.line_height_points = null;
    var words = std.mem.tokenizeAny(u8, value, " \t");
    while (words.next()) |word| {
        const slash = std.mem.indexOfScalar(u8, word, '/') orelse word.len;
        if (parseLength(word[0..slash], parent_font_size)) |size| {
            const points = size.resolve(parent_font_size);
            if (points < 0) return;
            candidate.font_size = @max(0.1, points);
            var remainder = trim(value[words.index..]);
            if (slash < word.len or std.mem.startsWith(u8, remainder, "/")) {
                remainder = if (slash < word.len)
                    trim(value[words.index - word.len + slash + 1 ..])
                else
                    trim(remainder[1..]);
                var height_words = std.mem.tokenizeAny(u8, remainder, " \t");
                const height = height_words.next() orelse return;
                applyLineHeight(&candidate, height);
                remainder = trim(remainder[height_words.index..]);
            }
            if (remainder.len == 0) return;
            candidate.font_family = fontList(remainder);
            style.* = candidate;
            return;
        }
        if (std.mem.eql(u8, word, "bold")) candidate.bold = true;
        if (std.mem.eql(u8, word, "italic")) candidate.italic = true;
    }
}

fn applyLineHeight(style: *Style, value: []const u8) void {
    if (std.mem.eql(u8, value, "normal")) {
        style.line_height = 0;
        style.line_height_points = null;
    } else if (std.fmt.parseFloat(f64, value)) |ratio| {
        if (std.math.isFinite(ratio) and ratio > 0) {
            style.line_height = ratio;
            style.line_height_points = null;
        }
    } else |_| {
        if (parseLength(value, style.font_size)) |length| {
            const points = length.resolve(style.font_size);
            if (points > 0) {
                style.line_height = 0;
                style.line_height_points = points;
            }
        }
    }
}

pub fn fontList(list: []const u8) []const u8 {
    const name = trim(list);
    return if (name.len == 0) "serif" else name;
}

pub fn parseLength(text: []const u8, font_size: f64) ?Length {
    const value = trim(text);
    var end: usize = 0;
    while (end < value.len and (std.ascii.isDigit(value[end]) or value[end] == '.' or value[end] == '-' or value[end] == '+')) : (end += 1) {}
    if (end == 0) return null;
    const amount = std.fmt.parseFloat(f64, value[0..end]) catch return null;
    if (!std.math.isFinite(amount)) return null;
    const unit = trim(value[end..]);
    if (std.mem.eql(u8, unit, "%")) return .{ .value = amount, .percent = true };
    const factor: f64 = if (std.mem.eql(u8, unit, "px")) 0.75 else if (std.mem.eql(u8, unit, "pt")) 1 else if (std.mem.eql(u8, unit, "mm")) 72.0 / 25.4 else if (std.mem.eql(u8, unit, "cm")) 72.0 / 2.54 else if (std.mem.eql(u8, unit, "in")) 72 else if (std.mem.eql(u8, unit, "em")) font_size else if (unit.len == 0 and amount == 0) 1 else return null;
    return .{ .value = amount * factor };
}

fn parseColor(text: []const u8) ?Color {
    const value = trim(text);
    if (value.len > 0 and value.len < 256) {
        var buffer: [256]u8 = undefined;
        @memcpy(buffer[0..value.len], value);
        buffer[value.len] = 0;
        var parsed: c.GdkRGBA = undefined;
        if (c.gdk_rgba_parse(&parsed, &buffer) != 0) return .{ .red = parsed.red, .green = parsed.green, .blue = parsed.blue, .alpha = parsed.alpha };
    }
    if (std.mem.eql(u8, value, "black")) return .{};
    if (std.mem.eql(u8, value, "white")) return .{ .red = 1, .green = 1, .blue = 1 };
    if (std.mem.eql(u8, value, "red")) return .{ .red = 1 };
    if (value.len == 4 and value[0] == '#') {
        return .{
            .red = @as(f64, @floatFromInt(std.fmt.charToDigit(value[1], 16) catch return null)) / 15,
            .green = @as(f64, @floatFromInt(std.fmt.charToDigit(value[2], 16) catch return null)) / 15,
            .blue = @as(f64, @floatFromInt(std.fmt.charToDigit(value[3], 16) catch return null)) / 15,
        };
    }
    if (value.len == 7 and value[0] == '#') {
        return .{
            .red = @as(f64, @floatFromInt(std.fmt.parseInt(u8, value[1..3], 16) catch return null)) / 255,
            .green = @as(f64, @floatFromInt(std.fmt.parseInt(u8, value[3..5], 16) catch return null)) / 255,
            .blue = @as(f64, @floatFromInt(std.fmt.parseInt(u8, value[5..7], 16) catch return null)) / 255,
        };
    }
    return null;
}

pub fn cssBlockEnd(css: []const u8, open: usize) syntax.Error!?usize {
    return syntax.findTopLevel(css, open + 1, '}');
}

fn parseGradient(value: []const u8) ?Gradient {
    if (!std.mem.startsWith(u8, value, "linear-gradient(") or !std.mem.endsWith(u8, value, ")")) return null;
    var result: Gradient = .{};
    const contents = value["linear-gradient(".len .. value.len - 1];
    var parts: syntax.Split = .{ .text = contents, .delimiter = ',' };
    while (parts.next() catch return null) |raw| {
        const part = trim(raw);
        if (result.count == 0 and std.mem.endsWith(u8, part, "deg")) {
            result.angle = std.fmt.parseFloat(f64, part[0 .. part.len - 3]) catch return null;
            if (!std.math.isFinite(result.angle)) return null;
        } else if (result.count == 0 and std.mem.eql(u8, part, "to right")) {
            result.angle = 90;
        } else {
            if (result.count == result.colors.len) return null;
            result.colors[result.count] = parseColor(part) orelse return null;
            result.count += 1;
        }
    }
    return if (result.count >= 2) result else null;
}

const Position = struct { x: Length, y: Length };

fn parsePositionTokens(first: []const u8, second: ?[]const u8, font_size: f64) ?Position {
    const x = positionLength(first, font_size) orelse return null;
    if (second) |part| {
        const vertical_first = std.mem.eql(u8, first, "top") or std.mem.eql(u8, first, "bottom");
        const horizontal_second = std.mem.eql(u8, part, "left") or std.mem.eql(u8, part, "right");
        if (vertical_first or horizontal_second) {
            if (!(vertical_first or std.mem.eql(u8, first, "center")) or
                !(horizontal_second or std.mem.eql(u8, part, "center"))) return null;
            return .{ .x = positionLength(part, font_size) orelse return null, .y = x };
        }
        return .{ .x = x, .y = positionLength(part, font_size) orelse return null };
    }
    if (std.mem.eql(u8, first, "top") or std.mem.eql(u8, first, "bottom"))
        return .{ .x = .{ .value = 50, .percent = true }, .y = x };
    return .{ .x = x, .y = .{ .value = 50, .percent = true } };
}

fn parsePosition(value: []const u8, font_size: f64) ?Position {
    var tokens = std.mem.tokenizeAny(u8, value, " \t\r\n");
    const first = tokens.next() orelse return null;
    const second = tokens.next();
    if (tokens.next() != null) return null;
    return parsePositionTokens(first, second, font_size);
}

fn parseTransformOrigin(value: []const u8, font_size: f64) ?struct { x: Length, y: Length, z: f64 } {
    var tokens = std.mem.tokenizeAny(u8, value, " \t\r\n");
    const first = tokens.next() orelse return null;
    const second = tokens.next();
    const third = tokens.next();
    if (tokens.next() != null) return null;
    const position = parsePositionTokens(first, second, font_size) orelse return null;
    var z: f64 = 0;
    if (third) |part| {
        const depth = parseLength(part, font_size) orelse return null;
        if (depth.percent or !std.math.isFinite(depth.value) or @abs(depth.value) > 1000000) return null;
        z = depth.value;
    }
    return .{ .x = position.x, .y = position.y, .z = z };
}

fn positionLength(value: []const u8, font_size: f64) ?Length {
    if (std.mem.eql(u8, value, "center")) return .{ .value = 50, .percent = true };
    if (std.mem.eql(u8, value, "left") or std.mem.eql(u8, value, "top")) return .{ .value = 0, .percent = true };
    if (std.mem.eql(u8, value, "right") or std.mem.eql(u8, value, "bottom")) return .{ .value = 100, .percent = true };
    const length = parseLength(value, font_size) orelse return null;
    return if (@abs(length.value) <= 1000000) length else null;
}

fn parseTransformAngle(value: []const u8) ?f64 {
    if (std.mem.eql(u8, value, "0")) return 0;
    const units = [_]struct { suffix: []const u8, factor: f64 }{
        .{ .suffix = "deg", .factor = std.math.pi / 180.0 },
        .{ .suffix = "grad", .factor = std.math.pi / 200.0 },
        .{ .suffix = "rad", .factor = 1 },
        .{ .suffix = "turn", .factor = 2 * std.math.pi },
    };
    for (units) |unit| {
        if (!std.mem.endsWith(u8, value, unit.suffix)) continue;
        const number = std.fmt.parseFloat(f64, value[0 .. value.len - unit.suffix.len]) catch return null;
        const radians = number * unit.factor;
        return if (std.math.isFinite(radians) and @abs(radians) <= 1000000) radians else null;
    }
    return null;
}

fn parseTransform(value: []const u8, font_size: f64) ?Transform {
    var result: Transform = .{};
    var linear: [4]f64 = .{ 1, 0, 0, 1 };
    var remaining = trim(value);
    if (std.mem.eql(u8, remaining, "none")) return result;
    while (remaining.len > 0) {
        if (result.count == result.ops.len) return null;
        const open = std.mem.indexOfScalar(u8, remaining, '(') orelse return null;
        const close = std.mem.indexOfScalarPos(u8, remaining, open + 1, ')') orelse return null;
        const name = trim(remaining[0..open]);
        const args = trim(remaining[open + 1 .. close]);
        if (args.len == 0 or args[0] == ',' or args[args.len - 1] == ',' or std.mem.indexOf(u8, args, ",,") != null) return null;
        var tokens = std.mem.tokenizeAny(u8, args, " ,\t\r\n");
        var parts: [16][]const u8 = undefined;
        var n: usize = 0;
        while (tokens.next()) |token| {
            if (n == parts.len) return null;
            parts[n] = token;
            n += 1;
        }
        var op: Transform.Operation = .{ .kind = .translate };
        if (std.mem.eql(u8, name, "translate3d") or std.mem.eql(u8, name, "translateZ")) {
            result.spatial = true;
            if (std.mem.eql(u8, name, "translateZ")) {
                if (n != 1) return null;
                const z = parseLength(parts[0], font_size) orelse return null;
                if (z.percent or @abs(z.value) > 1000000) return null;
                op.z = z.value;
            } else {
                if (n != 3) return null;
                op.x = parseLength(parts[0], font_size) orelse return null;
                op.y = parseLength(parts[1], font_size) orelse return null;
                const z = parseLength(parts[2], font_size) orelse return null;
                if (z.percent or @abs(z.value) > 1000000 or @abs(op.x.value) > 1000000 or @abs(op.y.value) > 1000000) return null;
                op.z = z.value;
            }
        } else if (std.mem.eql(u8, name, "translate") or std.mem.eql(u8, name, "translateX") or std.mem.eql(u8, name, "translateY")) {
            if (n < 1 or n > (if (std.mem.eql(u8, name, "translate")) @as(usize, 2) else 1)) return null;
            const first = parseLength(parts[0], font_size) orelse return null;
            if (std.mem.eql(u8, name, "translateY")) op.y = first else op.x = first;
            if (n == 2) op.y = parseLength(parts[1], font_size) orelse return null;
            if (@abs(op.x.value) > 1000000 or @abs(op.y.value) > 1000000) return null;
        } else if (std.mem.eql(u8, name, "scale") or std.mem.eql(u8, name, "scaleX") or std.mem.eql(u8, name, "scaleY") or std.mem.eql(u8, name, "scaleZ") or std.mem.eql(u8, name, "scale3d")) {
            const is_3d = std.mem.eql(u8, name, "scale3d");
            const is_z = std.mem.eql(u8, name, "scaleZ");
            if (is_3d) {
                if (n != 3) return null;
            } else if (n < 1 or n > (if (std.mem.eql(u8, name, "scale")) @as(usize, 2) else 1)) return null;
            const first = std.fmt.parseFloat(f64, parts[0]) catch return null;
            op.kind = .scale;
            op.values[0] = if (std.mem.eql(u8, name, "scaleY") or is_z) 1 else first;
            op.values[1] = if (std.mem.eql(u8, name, "scaleX") or is_z) 1 else first;
            op.values[2] = if (is_z) first else 1;
            if (n >= 2) op.values[1] = std.fmt.parseFloat(f64, parts[1]) catch return null;
            if (is_3d) op.values[2] = std.fmt.parseFloat(f64, parts[2]) catch return null;
            if (is_z or is_3d) result.spatial = true;
            for (op.values[0..3]) |v| if (!std.math.isFinite(v) or (v != 0 and @abs(v) < 0.000001) or @abs(v) > 10000) {
                return null;
            };
            if (op.values[0] == 0 or op.values[1] == 0 or op.values[2] == 0) result.collapsed = true;
        } else if (std.mem.eql(u8, name, "rotateX") or std.mem.eql(u8, name, "rotateY")) {
            if (n != 1) return null;
            result.spatial = true;
            op.kind = if (std.mem.eql(u8, name, "rotateX")) .rotate_x else .rotate_y;
            op.values[0] = parseTransformAngle(parts[0]) orelse return null;
        } else if (std.mem.eql(u8, name, "rotate3d")) {
            if (n != 4) return null;
            result.spatial = true;
            op.kind = .rotate_axis;
            for (0..3) |i| {
                op.values[i] = std.fmt.parseFloat(f64, parts[i]) catch return null;
                if (!std.math.isFinite(op.values[i]) or @abs(op.values[i]) > 10000) return null;
            }
            const largest = @max(@abs(op.values[0]), @max(@abs(op.values[1]), @abs(op.values[2])));
            op.values[3] = parseTransformAngle(parts[3]) orelse return null;
            if (largest == 0) {
                op.values[0] = 1;
                op.values[3] = 0;
            } else {
                for (op.values[0..3]) |*component| component.* /= largest;
                const norm = @sqrt(op.values[0] * op.values[0] + op.values[1] * op.values[1] + op.values[2] * op.values[2]);
                for (op.values[0..3]) |*component| component.* /= norm;
            }
        } else if (std.mem.eql(u8, name, "rotate") or std.mem.eql(u8, name, "rotateZ")) {
            if (n != 1) return null;
            op.kind = .rotate;
            op.values[0] = parseTransformAngle(parts[0]) orelse return null;
        } else if (std.mem.eql(u8, name, "skew") or std.mem.eql(u8, name, "skewX") or std.mem.eql(u8, name, "skewY")) {
            if (n < 1 or n > (if (std.mem.eql(u8, name, "skew")) @as(usize, 2) else 1)) return null;
            const first = parseTransformAngle(parts[0]) orelse return null;
            const second = if (n == 2) parseTransformAngle(parts[1]) orelse return null else 0;
            op.kind = .matrix;
            op.values[0] = 1;
            op.values[3] = 1;
            op.values[1] = if (std.mem.eql(u8, name, "skewY")) @tan(first) else @tan(second);
            op.values[2] = if (std.mem.eql(u8, name, "skewY")) 0 else @tan(first);
            if (!std.math.isFinite(op.values[1]) or !std.math.isFinite(op.values[2]) or @abs(op.values[1]) > 10000 or @abs(op.values[2]) > 10000) return null;
        } else if (std.mem.eql(u8, name, "matrix")) {
            if (n != 6) return null;
            op.kind = .matrix;
            for (parts[0..6], 0..) |part, i| {
                op.values[i] = std.fmt.parseFloat(f64, part) catch return null;
                if (!std.math.isFinite(op.values[i]) or @abs(op.values[i]) > 10000) return null;
            }
        } else if (std.mem.eql(u8, name, "matrix3d")) {
            if (n != 16) return null;
            result.spatial = true;
            op.kind = .matrix_3d;
            for (parts, 0..) |part, i| {
                op.values[i] = std.fmt.parseFloat(f64, part) catch return null;
                if (!std.math.isFinite(op.values[i]) or @abs(op.values[i]) > 10000) return null;
            }
            if (op.values[3] != 0 or op.values[7] != 0 or op.values[11] != 0 or op.values[15] != 1) return null;
            const v = op.values;
            const determinant = v[0] * (v[5] * v[10] - v[9] * v[6]) -
                v[4] * (v[1] * v[10] - v[9] * v[2]) +
                v[8] * (v[1] * v[6] - v[5] * v[2]);
            if (!std.math.isFinite(determinant)) return null;
            if (determinant == 0) result.collapsed = true else if (@abs(determinant) < 0.000001) return null;
        } else return null;
        const m: [4]f64 = switch (op.kind) {
            .translate => .{ 1, 0, 0, 1 },
            .scale => .{ op.values[0], 0, 0, op.values[1] },
            .rotate => .{ @cos(op.values[0]), @sin(op.values[0]), -@sin(op.values[0]), @cos(op.values[0]) },
            .rotate_x, .rotate_y, .rotate_axis, .matrix_3d => .{ 1, 0, 0, 1 },
            .matrix => .{ op.values[0], op.values[1], op.values[2], op.values[3] },
        };
        const determinant = m[0] * m[3] - m[1] * m[2];
        if (determinant == 0) result.collapsed = true else if (@abs(determinant) < 0.000001) return null;
        linear = .{
            linear[0] * m[0] + linear[2] * m[1],
            linear[1] * m[0] + linear[3] * m[1],
            linear[0] * m[2] + linear[2] * m[3],
            linear[1] * m[2] + linear[3] * m[3],
        };
        for (linear) |entry| if (!std.math.isFinite(entry) or @abs(entry) > 10000) {
            return null;
        };
        const combined = linear[0] * linear[3] - linear[1] * linear[2];
        if (!result.collapsed and (!std.math.isFinite(combined) or @abs(combined) < 0.000001)) return null;
        result.ops[result.count] = op;
        result.count += 1;
        remaining = trim(remaining[close + 1 ..]);
    }
    result.linear = linear;
    if (result.spatial) {
        result.linear = spatialLinear(result.ops[0..result.count]) orelse return null;
        const det = result.linear[0] * result.linear[3] - result.linear[1] * result.linear[2];
        if (@abs(det) < 0.000000000001) result.collapsed = true else if (@abs(det) < 0.000001) return null;
    }
    return if (result.count > 0) result else null;
}

fn spatialLinear(ops: []const Transform.Operation) ?[4]f64 {
    var product = [3][3]f64{ .{ 1, 0, 0 }, .{ 0, 1, 0 }, .{ 0, 0, 1 } };
    for (ops) |op| {
        var m = [3][3]f64{ .{ 1, 0, 0 }, .{ 0, 1, 0 }, .{ 0, 0, 1 } };
        switch (op.kind) {
            .translate => {},
            .scale => {
                m[0][0] = op.values[0];
                m[1][1] = op.values[1];
                m[2][2] = op.values[2];
            },
            .matrix => {
                m[0][0] = op.values[0];
                m[1][0] = op.values[1];
                m[0][1] = op.values[2];
                m[1][1] = op.values[3];
            },
            .matrix_3d => {
                for (0..3) |row| for (0..3) |column| {
                    m[row][column] = op.values[column * 4 + row];
                };
            },
            .rotate, .rotate_x, .rotate_y, .rotate_axis => m = model.rotationMatrix(op),
        }
        var next: [3][3]f64 = @splat(@splat(0));
        for (0..3) |row| for (0..3) |col| {
            for (0..3) |k| next[row][col] += product[row][k] * m[k][col];
            if (!std.math.isFinite(next[row][col]) or @abs(next[row][col]) > 10000) return null;
        };
        product = next;
    }
    return .{ product[0][0], product[1][0], product[0][1], product[1][1] };
}

const CssLayers = struct { parts: [8][]const u8 = undefined, count: usize = 0 };

fn cssLayers(value: []const u8) ?CssLayers {
    var result: CssLayers = .{};
    var parts: syntax.Split = .{ .text = value, .delimiter = ',' };
    while (parts.next() catch return null) |raw| {
        if (result.count == result.parts.len) return null;
        const part = trim(raw);
        if (part.len == 0) return null;
        result.parts[result.count] = part;
        result.count += 1;
    }
    return result;
}

fn parseBackgroundLayers(value: []const u8, shorthand: bool) ?struct { images: [8]?BackgroundImage, count: usize } {
    const layers = cssLayers(value) orelse return null;
    var result: [8]?BackgroundImage = @splat(null);
    for (layers.parts[0..layers.count], 0..) |part, index| {
        if (std.mem.eql(u8, part, "none")) continue;
        if (!shorthand and !std.mem.endsWith(u8, part, ")")) return null;
        result[index] = parseBackgroundImage(part) orelse return null;
    }
    return .{ .images = result, .count = layers.count };
}

fn parseBackgroundSizes(value: []const u8, font_size: f64) ?[8]BackgroundSize {
    const layers = cssLayers(value) orelse return null;
    var result: [8]BackgroundSize = @splat(.{});
    for (layers.parts[0..layers.count], 0..) |part, index| {
        if (std.mem.eql(u8, part, "contain")) {
            result[index].mode = .contain;
        } else if (std.mem.eql(u8, part, "cover")) {
            result[index].mode = .cover;
        } else {
            var tokens = std.mem.tokenizeAny(u8, part, " \t\r\n");
            const first = tokens.next() orelse return null;
            const second = tokens.next();
            if (tokens.next() != null) return null;
            if (!std.mem.eql(u8, first, "auto")) {
                result[index].x = parseLength(first, font_size) orelse return null;
                if (result[index].x.?.value < 0 or result[index].x.?.value > 1000000) return null;
            }
            if (second) |s| if (!std.mem.eql(u8, s, "auto")) {
                result[index].y = parseLength(s, font_size) orelse return null;
                if (result[index].y.?.value < 0 or result[index].y.?.value > 1000000) return null;
            };
        }
    }
    for (layers.count..result.len) |index| result[index] = result[index % layers.count];
    return result;
}

fn parseBackgroundRepeats(value: []const u8) ?[8]BackgroundRepeat {
    const layers = cssLayers(value) orelse return null;
    var result: [8]BackgroundRepeat = @splat(.repeat);
    for (layers.parts[0..layers.count], 0..) |part, index| {
        result[index] = if (std.mem.eql(u8, part, "repeat")) .repeat else if (std.mem.eql(u8, part, "no-repeat")) .none else if (std.mem.eql(u8, part, "repeat-x")) .x else if (std.mem.eql(u8, part, "repeat-y")) .y else return null;
    }
    for (layers.count..result.len) |index| result[index] = result[index % layers.count];
    return result;
}

fn parseBackgroundPositions(value: []const u8, font_size: f64) ?[8]BackgroundPosition {
    const layers = cssLayers(value) orelse return null;
    var result: [8]BackgroundPosition = @splat(.{});
    for (layers.parts[0..layers.count], 0..) |part, index| {
        const position = parsePosition(part, font_size) orelse return null;
        if (@abs(position.x.value) > 1000000 or @abs(position.y.value) > 1000000) return null;
        result[index] = .{ .x = position.x, .y = position.y };
    }
    for (layers.count..result.len) |index| result[index] = result[index % layers.count];
    return result;
}

fn parseBackgroundImage(value: []const u8) ?BackgroundImage {
    if (!std.mem.startsWith(u8, value, "url(")) return null;
    var quote: u8 = 0;
    var end: usize = 4;
    while (end < value.len) : (end += 1) {
        const byte = value[end];
        if (byte == '\\') {
            end += 1;
        } else if (quote != 0) {
            if (byte == quote) quote = 0;
        } else if (byte == '"' or byte == '\'') {
            quote = byte;
        } else if (byte == ')') break;
    }
    if (end >= value.len) return null;
    var source = trim(value[4..end]);
    if (source.len >= 2 and (source[0] == '"' or source[0] == '\'') and source[source.len - 1] == source[0]) source = source[1 .. source.len - 1];
    if (source.len == 0) return null;
    var result: BackgroundImage = .{ .source = source, .repeat = .repeat };
    var tokens = std.mem.tokenizeAny(u8, value[end + 1 ..], " \t\r\n");
    var positions: usize = 0;
    var saw_repeat = false;
    while (tokens.next()) |token| {
        if (std.mem.eql(u8, token, "no-repeat") or std.mem.eql(u8, token, "repeat") or std.mem.eql(u8, token, "repeat-x") or std.mem.eql(u8, token, "repeat-y")) {
            if (saw_repeat) return null;
            saw_repeat = true;
            result.repeat = if (std.mem.eql(u8, token, "no-repeat")) .none else if (std.mem.eql(u8, token, "repeat-x")) .x else if (std.mem.eql(u8, token, "repeat-y")) .y else .repeat;
            continue;
        }
        const length: Length = if (std.mem.eql(u8, token, "center"))
            .{ .value = 50, .percent = true }
        else if (std.mem.eql(u8, token, "left") or std.mem.eql(u8, token, "top"))
            .{ .value = 0, .percent = true }
        else if (std.mem.eql(u8, token, "right") or std.mem.eql(u8, token, "bottom"))
            .{ .value = 100, .percent = true }
        else
            parseLength(token, 12) orelse return null;
        if (positions == 0) {
            if (std.mem.eql(u8, token, "top") or std.mem.eql(u8, token, "bottom")) {
                result.y = length;
                result.x = .{ .value = 50, .percent = true };
                positions = 2;
                continue;
            }
            result.x = length;
            result.y = .{ .value = 50, .percent = true };
        } else if (positions == 1) {
            result.y = length;
        } else return null;
        positions += 1;
    }
    return result;
}
