const std = @import("std");
const syntax = @import("css_syntax.zig");

pub const Result = struct {
    matches: bool = false,
    unsupported: bool = false,
};

pub const Viewport = struct { width: f64, height: f64 };

pub fn matchPrint(text: []const u8, viewport: ?Viewport) syntax.Error!Result {
    var result: Result = .{};
    var queries: syntax.Split = .{ .text = text, .delimiter = ',' };
    while (try queries.next()) |query| {
        const matched = try matchQuery(query, viewport);
        if (matched) |value| {
            result.matches = result.matches or value;
        } else {
            result.unsupported = true;
        }
    }
    return result;
}

fn matchQuery(raw: []const u8, viewport: ?Viewport) syntax.Error!?bool {
    const query = std.mem.trim(u8, raw, " \t\r\n\x0c");
    if (query.len == 0) return null;
    var cursor: usize = 0;
    var negate = false;
    var only = false;
    var first = word(query, &cursor);
    if (std.ascii.eqlIgnoreCase(first, "not") or std.ascii.eqlIgnoreCase(first, "only")) {
        negate = std.ascii.eqlIgnoreCase(first, "not");
        only = !negate;
        first = word(query, &cursor);
    }
    var matched: bool = undefined;
    if (first.len != 0) {
        if (!isMediaType(first)) return null;
        matched = std.ascii.eqlIgnoreCase(first, "print") or std.ascii.eqlIgnoreCase(first, "all");
        skipSpace(query, &cursor);
        if (cursor != query.len) {
            if (!std.ascii.eqlIgnoreCase(word(query, &cursor), "and")) return null;
            const condition = (try matchCondition(query[cursor..], viewport, false, 0)) orelse return null;
            matched = matched and condition;
        }
    } else {
        if (only) return null;
        if (negate) {
            const term = (try matchConditionTerm(query, &cursor, viewport, 0)) orelse return null;
            skipSpace(query, &cursor);
            if (cursor != query.len) return null;
            return !term;
        }
        matched = (try matchCondition(query[cursor..], viewport, true, 0)) orelse return null;
    }
    return matched != negate;
}

fn matchCondition(raw: []const u8, viewport: ?Viewport, allow_or: bool, depth: usize) syntax.Error!?bool {
    if (depth >= 128) return error.ResourceLimit;
    const text = std.mem.trim(u8, raw, " \t\r\n\x0c");
    var cursor: usize = 0;
    const initial = word(text, &cursor);
    const negate = std.ascii.eqlIgnoreCase(initial, "not");
    if (!negate) {
        if (initial.len != 0) return null;
        cursor = 0;
    }
    var matched = (try matchConditionTerm(text, &cursor, viewport, depth)) orelse return null;
    if (negate) matched = !matched;
    var conjunction: ?bool = null;
    while (true) {
        skipSpace(text, &cursor);
        if (cursor == text.len) return matched;
        if (negate) return null;
        const operator = word(text, &cursor);
        const is_and = if (std.ascii.eqlIgnoreCase(operator, "and"))
            true
        else if (allow_or and std.ascii.eqlIgnoreCase(operator, "or"))
            false
        else
            return null;
        if (conjunction != null and conjunction.? != is_and) return null;
        conjunction = is_and;
        const next = (try matchConditionTerm(text, &cursor, viewport, depth)) orelse return null;
        matched = if (is_and) matched and next else matched or next;
    }
}

fn matchConditionTerm(text: []const u8, cursor: *usize, viewport: ?Viewport, depth: usize) syntax.Error!?bool {
    skipSpace(text, cursor);
    if (cursor.* == text.len or text[cursor.*] != '(') return null;
    const close = (try syntax.findTopLevel(text, cursor.* + 1, ')')) orelse return null;
    const inner = std.mem.trim(u8, text[cursor.* + 1 .. close], " \t\r\n\x0c");
    cursor.* = close + 1;
    if (matchFeature(inner, viewport)) |feature| return feature;
    return try matchCondition(inner, viewport, true, depth + 1);
}

fn skipSpace(text: []const u8, cursor: *usize) void {
    while (cursor.* < text.len and std.ascii.isWhitespace(text[cursor.*])) cursor.* += 1;
}

fn word(text: []const u8, cursor: *usize) []const u8 {
    skipSpace(text, cursor);
    const start = cursor.*;
    while (cursor.* < text.len and (std.ascii.isAlphanumeric(text[cursor.*]) or text[cursor.*] == '-' or text[cursor.*] == '_')) cursor.* += 1;
    return text[start..cursor.*];
}

fn matchFeature(raw: []const u8, viewport: ?Viewport) ?bool {
    const colon = std.mem.indexOfScalar(u8, raw, ':') orelse return matchRange(raw, viewport);
    const name = std.mem.trim(u8, raw[0..colon], " \t\r\n\x0c");
    const value = std.mem.trim(u8, raw[colon + 1 ..], " \t\r\n\x0c");
    if (isHoverFeature(name)) {
        if (std.ascii.eqlIgnoreCase(value, "none")) return true;
        if (std.ascii.eqlIgnoreCase(value, "hover")) return false;
        return null;
    }
    if (std.ascii.eqlIgnoreCase(name, "grid")) {
        const grid = std.fmt.parseInt(u32, value, 10) catch return null;
        if (grid > 1) return null;
        return grid == 0;
    }
    if (std.ascii.eqlIgnoreCase(name, "orientation")) {
        const dimensions = viewport orelse return null;
        if (std.ascii.eqlIgnoreCase(value, "portrait")) return dimensions.height >= dimensions.width;
        if (std.ascii.eqlIgnoreCase(value, "landscape")) return dimensions.width > dimensions.height;
        return null;
    }
    var comparison: enum { equal, min, max } = .equal;
    var feature_name = name;
    if (name.len >= 4 and std.ascii.eqlIgnoreCase(name[0..4], "min-")) {
        comparison = .min;
        feature_name = name[4..];
    } else if (name.len >= 4 and std.ascii.eqlIgnoreCase(name[0..4], "max-")) {
        comparison = .max;
        feature_name = name[4..];
    }
    const feature = numericFeature(feature_name, viewport) orelse return null;
    const threshold = featureValue(feature.kind, value) orelse return null;
    return switch (comparison) {
        .equal => feature.actual == threshold,
        .min => feature.actual >= threshold,
        .max => feature.actual <= threshold,
    };
}

const FeatureKind = enum { length, ratio, integer, resolution };
const NumericFeature = struct {
    kind: FeatureKind,
    actual: f64,
};

fn numericFeature(name: []const u8, viewport: ?Viewport) ?NumericFeature {
    if (std.ascii.eqlIgnoreCase(name, "color")) return .{ .kind = .integer, .actual = 8 };
    if (std.ascii.eqlIgnoreCase(name, "monochrome")) return .{ .kind = .integer, .actual = 0 };
    if (std.ascii.eqlIgnoreCase(name, "color-index")) return .{ .kind = .integer, .actual = 0 };
    if (std.ascii.eqlIgnoreCase(name, "resolution")) return .{ .kind = .resolution, .actual = 300 };
    const dimensions = viewport orelse return null;
    if (std.ascii.eqlIgnoreCase(name, "width")) return .{ .kind = .length, .actual = dimensions.width };
    if (std.ascii.eqlIgnoreCase(name, "height")) return .{ .kind = .length, .actual = dimensions.height };
    if (std.ascii.eqlIgnoreCase(name, "aspect-ratio")) return .{ .kind = .ratio, .actual = dimensions.width / dimensions.height };
    return null;
}

fn featureValue(kind: FeatureKind, text: []const u8) ?f64 {
    if (std.ascii.startsWithIgnoreCase(text, "calc(") or
        std.ascii.startsWithIgnoreCase(text, "min(") or
        std.ascii.startsWithIgnoreCase(text, "max(") or
        std.ascii.startsWithIgnoreCase(text, "clamp("))
    {
        var parser: Calculation = .{ .text = text };
        const result = parser.atom(0) orelse return null;
        parser.space();
        if (parser.cursor != text.len or !std.math.isFinite(result.value) or result.value < 0) return null;
        return switch (kind) {
            .length => if (result.kind == .length) result.value else null,
            .resolution => if (result.kind == .resolution) result.value else null,
            .integer => if (result.kind == .number and @floor(result.value) == result.value) result.value else null,
            .ratio => if (result.kind == .number) result.value else null,
        };
    }
    if (kind == .length) return parseLength(text);
    if (kind == .integer) {
        const value = std.fmt.parseInt(u32, text, 10) catch return null;
        return @floatFromInt(value);
    }
    if (kind == .resolution) return parseResolution(text);
    var parts = std.mem.splitScalar(u8, text, '/');
    const first = std.mem.trim(u8, parts.next() orelse return null, " \t\r\n\x0c");
    const numerator = std.fmt.parseFloat(f64, first) catch return null;
    const denominator = if (parts.next()) |second|
        std.fmt.parseFloat(f64, std.mem.trim(u8, second, " \t\r\n\x0c")) catch return null
    else
        1;
    if (parts.next() != null or !std.math.isFinite(numerator) or !std.math.isFinite(denominator) or numerator < 0 or denominator <= 0) return null;
    const result = numerator / denominator;
    return if (std.math.isFinite(result)) result else null;
}

const Calculation = struct {
    const Kind = enum { number, length, resolution };
    const Value = struct { value: f64, kind: Kind };
    text: []const u8,
    cursor: usize = 0,

    fn space(self: *Calculation) void {
        while (self.cursor < self.text.len and std.ascii.isWhitespace(self.text[self.cursor])) self.cursor += 1;
    }

    fn expression(self: *Calculation, depth: usize) ?Value {
        if (depth >= 64) return null;
        var left = self.product(depth + 1) orelse return null;
        while (true) {
            const before = self.cursor;
            self.space();
            if (self.cursor == self.text.len or (self.text[self.cursor] != '+' and self.text[self.cursor] != '-')) break;
            if (before == self.cursor) return null;
            const op = self.text[self.cursor];
            self.cursor += 1;
            const after = self.cursor;
            self.space();
            if (after == self.cursor) return null;
            const right = self.product(depth + 1) orelse return null;
            if (left.kind != right.kind) return null;
            left.value = if (op == '+') left.value + right.value else left.value - right.value;
            if (!std.math.isFinite(left.value)) return null;
        }
        return left;
    }

    fn product(self: *Calculation, depth: usize) ?Value {
        var left = self.atom(depth + 1) orelse return null;
        while (true) {
            const before = self.cursor;
            self.space();
            if (self.cursor == self.text.len or (self.text[self.cursor] != '*' and self.text[self.cursor] != '/')) {
                self.cursor = before;
                break;
            }
            const op = self.text[self.cursor];
            self.cursor += 1;
            const right = self.atom(depth + 1) orelse return null;
            if (op == '/') {
                if (right.kind != .number or right.value == 0) return null;
                left.value /= right.value;
            } else {
                if (left.kind != .number and right.kind != .number) return null;
                if (left.kind == .number) left.kind = right.kind;
                left.value *= right.value;
            }
            if (!std.math.isFinite(left.value)) return null;
        }
        return left;
    }

    fn atom(self: *Calculation, depth: usize) ?Value {
        if (depth >= 64) return null;
        self.space();
        if (self.cursor >= self.text.len) return null;
        if (std.ascii.startsWithIgnoreCase(self.text[self.cursor..], "calc(")) {
            self.cursor += 5;
            return self.group(depth + 1);
        }
        if (std.ascii.startsWithIgnoreCase(self.text[self.cursor..], "min(")) {
            self.cursor += 4;
            return self.comparison(.min, depth + 1);
        }
        if (std.ascii.startsWithIgnoreCase(self.text[self.cursor..], "max(")) {
            self.cursor += 4;
            return self.comparison(.max, depth + 1);
        }
        if (std.ascii.startsWithIgnoreCase(self.text[self.cursor..], "clamp(")) {
            self.cursor += 6;
            return self.comparison(.clamp, depth + 1);
        }
        if (self.text[self.cursor] == '(') {
            self.cursor += 1;
            return self.group(depth + 1);
        }
        const number = parseNumber(self.text, &self.cursor) orelse return null;
        const numeric_end = self.cursor;
        while (self.cursor < self.text.len and std.ascii.isAlphabetic(self.text[self.cursor])) self.cursor += 1;
        if (self.cursor == numeric_end) return .{ .value = number, .kind = .number };
        const unit = self.text[numeric_end..self.cursor];
        if (lengthFactor(unit)) |factor| return .{ .value = number * factor, .kind = .length };
        if (resolutionFactor(unit)) |factor| return .{ .value = number * factor, .kind = .resolution };
        return null;
    }

    fn group(self: *Calculation, depth: usize) ?Value {
        const value = self.expression(depth + 1) orelse return null;
        self.space();
        if (self.cursor >= self.text.len or self.text[self.cursor] != ')') return null;
        self.cursor += 1;
        return value;
    }

    fn comparison(self: *Calculation, op: enum { min, max, clamp }, depth: usize) ?Value {
        if (depth >= 64) return null;
        const first = self.expression(depth + 1) orelse return null;
        var result = first;
        var count: usize = 1;
        while (true) {
            self.space();
            if (self.cursor >= self.text.len) return null;
            if (self.text[self.cursor] == ')') {
                self.cursor += 1;
                if (op == .clamp and count != 3) return null;
                return result;
            }
            if (self.text[self.cursor] != ',' or (op == .clamp and count == 3)) return null;
            self.cursor += 1;
            const next = self.expression(depth + 1) orelse return null;
            if (next.kind != first.kind) return null;
            count += 1;
            result.value = switch (op) {
                .min => @min(result.value, next.value),
                .max => @max(result.value, next.value),
                .clamp => if (count == 2) next.value else @max(first.value, @min(result.value, next.value)),
            };
        }
    }
};

fn parseResolution(text: []const u8) ?f64 {
    var end: usize = 0;
    const amount = parseNumber(text, &end) orelse return null;
    if (amount < 0) return null;
    const factor = resolutionFactor(text[end..]) orelse return null;
    const result = amount * factor;
    return if (std.math.isFinite(result)) result else null;
}

fn resolutionFactor(unit: []const u8) ?f64 {
    return if (std.ascii.eqlIgnoreCase(unit, "dpi")) 1 else if (std.ascii.eqlIgnoreCase(unit, "dpcm")) 2.54 else if (std.ascii.eqlIgnoreCase(unit, "dppx") or std.ascii.eqlIgnoreCase(unit, "x")) 96 else null;
}

fn parseNumber(text: []const u8, cursor: *usize) ?f64 {
    const start = cursor.*;
    if (cursor.* < text.len and (text[cursor.*] == '+' or text[cursor.*] == '-')) cursor.* += 1;
    var digits: usize = 0;
    while (cursor.* < text.len and std.ascii.isDigit(text[cursor.*])) : (cursor.* += 1) digits += 1;
    if (cursor.* < text.len and text[cursor.*] == '.') {
        cursor.* += 1;
        while (cursor.* < text.len and std.ascii.isDigit(text[cursor.*])) : (cursor.* += 1) digits += 1;
    }
    if (digits == 0) return null;
    if (cursor.* < text.len and (text[cursor.*] == 'e' or text[cursor.*] == 'E')) {
        var exponent = cursor.* + 1;
        if (exponent < text.len and (text[exponent] == '+' or text[exponent] == '-')) exponent += 1;
        const first_digit = exponent;
        while (exponent < text.len and std.ascii.isDigit(text[exponent])) exponent += 1;
        if (exponent != first_digit) cursor.* = exponent;
    }
    const number = std.fmt.parseFloat(f64, text[start..cursor.*]) catch return null;
    return if (std.math.isFinite(number)) number else null;
}

const Operator = enum { lt, le, eq, ge, gt };

fn compare(left: f64, op: Operator, right: f64) bool {
    return switch (op) {
        .lt => left < right,
        .le => left <= right,
        .eq => left == right,
        .ge => left >= right,
        .gt => left > right,
    };
}

fn readOperator(raw: []const u8, cursor: *usize) ?Operator {
    if (cursor.* >= raw.len) return null;
    const first = raw[cursor.*];
    if (first != '<' and first != '>' and first != '=') return null;
    cursor.* += 1;
    const equal = cursor.* < raw.len and raw[cursor.*] == '=';
    if (equal) cursor.* += 1;
    return switch (first) {
        '<' => if (equal) .le else .lt,
        '>' => if (equal) .ge else .gt,
        '=' => if (equal) null else .eq,
        else => unreachable,
    };
}

fn matchRange(raw: []const u8, viewport: ?Viewport) ?bool {
    const text = std.mem.trim(u8, raw, " \t\r\n\x0c");
    const first_op_index = std.mem.indexOfAny(u8, text, "<>=") orelse {
        if (std.ascii.eqlIgnoreCase(text, "orientation")) return if (viewport != null) true else null;
        if (std.ascii.eqlIgnoreCase(text, "grid")) return false;
        if (isHoverFeature(text)) return false;
        const feature = numericFeature(text, viewport) orelse return null;
        return feature.actual != 0;
    };
    const left = std.mem.trim(u8, text[0..first_op_index], " \t\r\n\x0c");
    var cursor = first_op_index;
    const first_op = readOperator(text, &cursor) orelse return null;
    const second_op_index = std.mem.indexOfAnyPos(u8, text, cursor, "<>=");
    const middle = std.mem.trim(u8, text[cursor .. second_op_index orelse text.len], " \t\r\n\x0c");
    if (second_op_index) |index| {
        cursor = index;
        const second_op = readOperator(text, &cursor) orelse return null;
        const right = std.mem.trim(u8, text[cursor..], " \t\r\n\x0c");
        if (!((first_op == .lt or first_op == .le) and (second_op == .lt or second_op == .le)) and
            !((first_op == .gt or first_op == .ge) and (second_op == .gt or second_op == .ge))) return null;
        const feature = numericFeature(middle, viewport) orelse return null;
        const lower = featureValue(feature.kind, left) orelse return null;
        const upper = featureValue(feature.kind, right) orelse return null;
        return compare(lower, first_op, feature.actual) and compare(feature.actual, second_op, upper);
    }
    if (numericFeature(left, viewport)) |feature| {
        const value = featureValue(feature.kind, middle) orelse return null;
        return compare(feature.actual, first_op, value);
    }
    const feature = numericFeature(middle, viewport) orelse return null;
    const value = featureValue(feature.kind, left) orelse return null;
    return compare(value, first_op, feature.actual);
}

fn isHoverFeature(name: []const u8) bool {
    return std.ascii.eqlIgnoreCase(name, "hover") or std.ascii.eqlIgnoreCase(name, "any-hover");
}

fn parseLength(text: []const u8) ?f64 {
    var end: usize = 0;
    const amount = parseNumber(text, &end) orelse return null;
    if (amount < 0) return null;
    const unit = text[end..];
    const factor = lengthFactor(unit) orelse if (unit.len == 0 and amount == 0) @as(f64, 1) else return null;
    const result = amount * factor;
    return if (std.math.isFinite(result)) result else null;
}

fn lengthFactor(unit: []const u8) ?f64 {
    return if (std.ascii.eqlIgnoreCase(unit, "px")) 0.75 else if (std.ascii.eqlIgnoreCase(unit, "pt")) 1 else if (std.ascii.eqlIgnoreCase(unit, "pc")) 12 else if (std.ascii.eqlIgnoreCase(unit, "mm")) 72.0 / 25.4 else if (std.ascii.eqlIgnoreCase(unit, "q")) 72.0 / 101.6 else if (std.ascii.eqlIgnoreCase(unit, "cm")) 72.0 / 2.54 else if (std.ascii.eqlIgnoreCase(unit, "in")) 72 else if (std.ascii.eqlIgnoreCase(unit, "em") or std.ascii.eqlIgnoreCase(unit, "rem")) 12 else null;
}
fn isMediaType(text: []const u8) bool {
    if (text.len == 0 or !std.ascii.isAlphabetic(text[0])) return false;
    for (text[1..]) |byte| {
        if (!std.ascii.isAlphanumeric(byte) and byte != '-' and byte != '_') return false;
    }
    return !std.ascii.eqlIgnoreCase(text, "not") and
        !std.ascii.eqlIgnoreCase(text, "only") and
        !std.ascii.eqlIgnoreCase(text, "and") and
        !std.ascii.eqlIgnoreCase(text, "or");
}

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
