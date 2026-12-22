const std = @import("std");
const c = @import("c");
const dom = @import("dom.zig");
const syntax = @import("css_syntax.zig");
const tagEquals = dom.tagEquals;
const nodeTag = dom.nodeTag;
const cString = dom.cString;
const freeGLibMemory = dom.freeGLibMemory;

fn trim(text: []const u8) []const u8 {
    return std.mem.trim(u8, text, " \t\r\n");
}

pub fn selectorMatchesPseudo(node: *dom.Node, selector_text: []const u8, pseudo: []const u8) bool {
    const selector = trim(selector_text);
    const suffix = if (std.mem.eql(u8, pseudo, "before")) "::before" else "::after";
    if (!std.mem.endsWith(u8, selector, suffix)) return false;
    const base = trim(selector[0 .. selector.len - suffix.len]);
    return base.len > 0 and selectorMatches(node, base);
}

pub fn supportedSelector(selector: []const u8) bool {
    if (selector.len == 0) return false;
    var cursor: usize = 0;
    while (cursor < selector.len) : (cursor += 1) {
        if (selector[cursor] == '[') {
            cursor = (syntax.findTopLevel(selector, cursor + 1, ']') catch return false) orelse return false;
            continue;
        }
        if (selector[cursor] == '\\') {
            if (cursor + 1 == selector.len) return false;
            cursor += 1;
            continue;
        }
        if (selector[cursor] != ':') continue;
        if (cursor + 1 < selector.len and selector[cursor + 1] == ':') {
            const pseudo = selector[cursor + 2 ..];
            if (!pseudoElementPrefix(pseudo)) return false;
            cursor += 1;
            continue;
        }
        const tail = selector[cursor + 1 ..];
        inline for (.{ "first-child", "last-child", "first-of-type", "last-of-type", "nth-child(", "nth-of-type(" }) |name| {
            if (std.mem.startsWith(u8, tail, name)) {
                if (std.mem.endsWith(u8, name, "(")) {
                    const close = std.mem.indexOfScalarPos(u8, selector, cursor + 1 + name.len, ')') orelse return false;
                    if (!nthExpressionSupported(trim(selector[cursor + 1 + name.len .. close]))) return false;
                    cursor = close;
                } else if (tail.len > name.len and isSelectorName(tail[name.len])) {
                    return false;
                } else cursor += name.len - 1;
                break;
            }
        } else if (std.mem.startsWith(u8, tail, "not(")) {
            const close = std.mem.indexOfScalarPos(u8, selector, cursor + 5, ')') orelse return false;
            const inner = trim(selector[cursor + 5 .. close]);
            if (inner.len == 0 or std.mem.indexOfAny(u8, inner, " >+~") != null or !supportedSelector(inner)) return false;
            cursor = close;
        } else return false;
    }
    return balancedSelector(selector);
}

fn pseudoElementPrefix(text: []const u8) bool {
    inline for (.{ "before", "after" }) |name| {
        if (std.mem.startsWith(u8, text, name) and (text.len == name.len or !isSelectorName(text[name.len]))) return true;
    }
    return false;
}

fn isSelectorName(byte: u8) bool {
    return std.ascii.isAlphanumeric(byte) or byte == '-' or byte == '_';
}

fn balancedSelector(selector: []const u8) bool {
    return (syntax.findTopLevel(selector, 0, 0) catch return false) == null;
}

fn nthExpressionSupported(expression: []const u8) bool {
    if (expression.len == 0) return false;
    for (expression) |byte| {
        if (!std.ascii.isAlphanumeric(byte) and byte != '+' and byte != '-') return false;
    }
    return true;
}

pub fn selectorSpecificity(selector: []const u8) usize {
    var result: usize = 0;
    var depth: usize = 0;
    var quote: u8 = 0;
    var type_start = true;
    for (selector) |byte| {
        if (quote != 0) {
            if (byte == quote) quote = 0;
            continue;
        }
        if (byte == '"' or byte == '\'') {
            quote = byte;
        } else if (depth > 0) {
            if (byte == '[' or byte == '(') depth += 1;
            if (byte == ']' or byte == ')') depth -= 1;
        } else if (byte == '[' or byte == '(') {
            if (byte == '[') result += 100;
            depth = 1;
            type_start = false;
        } else if (byte == '#') {
            result += 10000;
            type_start = false;
        } else if (byte == '.' or byte == ':') {
            result += 100;
            type_start = false;
        } else if (std.ascii.isWhitespace(byte) or byte == '>') {
            type_start = true;
        } else {
            if (type_start and std.ascii.isAlphabetic(byte)) result += 1;
            type_start = false;
        }
    }
    return result;
}

pub fn selectorMatches(node: *dom.Node, text: []const u8) bool {
    const selector = trim(text);
    var pseudo_cursor: usize = 0;
    while (syntax.findTopLevel(selector, pseudo_cursor, ':') catch return false) |position| {
        if (position + 1 < selector.len and selector[position + 1] == ':') return false;
        pseudo_cursor = position + 1;
    }
    var boundary: ?usize = null;
    var combinator: u8 = ' ';
    var depth: usize = 0;
    var quote: u8 = 0;
    for (selector, 0..) |byte, index| {
        if (quote != 0) {
            if (byte == quote) quote = 0;
        } else if (byte == '"' or byte == '\'') {
            quote = byte;
        } else if (byte == '[' or byte == '(') {
            depth += 1;
        } else if ((byte == ']' or byte == ')') and depth > 0) {
            depth -= 1;
        } else if (depth == 0 and (byte == '>' or byte == '+' or byte == '~')) {
            boundary = index;
            combinator = byte;
        } else if (depth == 0 and std.ascii.isWhitespace(byte)) {
            var before = index;
            while (before > 0 and std.ascii.isWhitespace(selector[before - 1])) before -= 1;
            var after = index + 1;
            while (after < selector.len and std.ascii.isWhitespace(selector[after])) after += 1;
            if (before == 0 or after == selector.len) continue;
            if (selector[before - 1] == '>' or selector[before - 1] == '+' or selector[before - 1] == '~') continue;
            if (selector[after] == '>' or selector[after] == '+' or selector[after] == '~') continue;
            boundary = index;
            combinator = ' ';
        }
    }
    const split = boundary orelse return simpleSelectorMatches(node, selector);
    const prefix = trim(selector[0..split]);
    var right_start = split + 1;
    if (combinator == '>' or combinator == '+' or combinator == '~') {
        while (right_start < selector.len and std.ascii.isWhitespace(selector[right_start])) right_start += 1;
    }
    const right = trim(selector[right_start..]);
    if (!simpleSelectorMatches(node, right)) return false;
    return switch (combinator) {
        '>' => if (node.parent) |parent| selectorMatches(parent, prefix) else false,
        '+' => if (previousElement(node)) |sibling| selectorMatches(sibling, prefix) else false,
        '~' => blk: {
            var sibling = previousElement(node);
            while (sibling) |value| : (sibling = previousElement(value)) {
                if (selectorMatches(value, prefix)) break :blk true;
            }
            break :blk false;
        },
        else => blk: {
            var parent: ?*dom.Node = node.parent;
            while (parent) |value| : (parent = value.parent) {
                if (value.type == c.LXB_DOM_NODE_TYPE_ELEMENT and selectorMatches(value, prefix)) break :blk true;
            }
            break :blk false;
        },
    };
}

fn simpleSelectorMatches(node: *dom.Node, selector: []const u8) bool {
    if (selector.len == 0 or node.type != c.LXB_DOM_NODE_TYPE_ELEMENT) return false;
    var index: usize = 0;
    if (selector[0] == '*') {
        index = 1;
    } else if (selector[0] != '.' and selector[0] != '#' and selector[0] != ':' and selector[0] != '[') {
        while (index < selector.len and selector[index] != '.' and selector[index] != '#' and selector[index] != ':' and selector[index] != '[') : (index += 1) {}
        if (!std.mem.eql(u8, nodeTag(node), selector[0..index])) return false;
    }
    while (index < selector.len) {
        const kind = selector[index];
        index += 1;
        const start = index;
        if (kind == '[') {
            var end = start;
            var quote: u8 = 0;
            while (end < selector.len) : (end += 1) {
                const byte = selector[end];
                if (quote != 0) {
                    if (byte == quote) quote = 0;
                } else if (byte == '"' or byte == '\'') {
                    quote = byte;
                } else if (byte == ']') break;
            }
            if (end == selector.len) return false;
            const expression = trim(selector[start..end]);
            const equal = std.mem.indexOfScalar(u8, expression, '=') orelse expression.len;
            const name = trim(expression[0..equal]);
            const key = c.g_strndup(name.ptr, name.len) orelse return false;
            defer c.g_free(key);
            const raw = dom.getAttribute(node, key) orelse return false;
            defer freeGLibMemory(raw);
            if (equal < expression.len) {
                var value = trim(expression[equal + 1 ..]);
                if (value.len >= 2 and (value[0] == '"' or value[0] == '\'') and value[value.len - 1] == value[0]) value = value[1 .. value.len - 1];
                if (!std.mem.eql(u8, cString(raw), value)) return false;
            }
            index = end + 1;
            continue;
        }
        if (kind == ':') {
            const pseudo = selector[start..];
            if (std.mem.startsWith(u8, pseudo, "nth-child(") or std.mem.startsWith(u8, pseudo, "nth-of-type(")) {
                const by_type = std.mem.startsWith(u8, pseudo, "nth-of-type(");
                const prefix = if (by_type) "nth-of-type(" else "nth-child(";
                const end = std.mem.indexOfScalarPos(u8, selector, start, ')') orelse return false;
                const position = if (by_type) elementTypeIndex(node, false) else elementIndex(node, false);
                if (!nthMatches(position, selector[start + prefix.len .. end])) return false;
                index = end + 1;
            } else {
                while (index < selector.len and (std.ascii.isAlphabetic(selector[index]) or selector[index] == '-')) : (index += 1) {}
                const name = selector[start..index];
                if (std.mem.eql(u8, name, "first-child")) {
                    if (elementIndex(node, false) != 1) return false;
                } else if (std.mem.eql(u8, name, "last-child")) {
                    if (elementIndex(node, true) != 1) return false;
                } else if (std.mem.eql(u8, name, "first-of-type")) {
                    if (elementTypeIndex(node, false) != 1) return false;
                } else if (std.mem.eql(u8, name, "last-of-type")) {
                    if (elementTypeIndex(node, true) != 1) return false;
                } else if (std.mem.startsWith(u8, name, "not")) {
                    const open = index;
                    if (open >= selector.len or selector[open] != '(') return false;
                    const close = std.mem.indexOfScalarPos(u8, selector, open + 1, ')') orelse return false;
                    if (simpleSelectorMatches(node, trim(selector[open + 1 .. close]))) return false;
                    index = close + 1;
                } else return false;
            }
            continue;
        }
        while (index < selector.len and selector[index] != '.' and selector[index] != '#' and selector[index] != ':' and selector[index] != '[') : (index += 1) {}
        const name = selector[start..index];
        if (kind == '.') {
            const value = dom.getAttribute(node, "class") orelse return false;
            defer freeGLibMemory(value);
            var classes = std.mem.tokenizeAny(u8, cString(value), " \t\r\n");
            var matched = false;
            while (classes.next()) |item| {
                if (std.mem.eql(u8, item, name)) matched = true;
            }

            if (!matched) return false;
        } else if (kind == '#') {
            const value = dom.getAttribute(node, "id") orelse return false;
            defer freeGLibMemory(value);
            if (!std.mem.eql(u8, cString(value), name)) return false;
        } else return false;
    }
    return true;
}

fn elementIndex(node: *dom.Node, from_end: bool) i64 {
    var position: i64 = 1;
    var sibling: ?*dom.Node = if (from_end) node.next else node.prev;
    while (sibling) |item| : (sibling = if (from_end) item.next else item.prev) {
        if (item.type == c.LXB_DOM_NODE_TYPE_ELEMENT and !tagEquals(item, "loom-generated")) position += 1;
    }
    return position;
}

fn elementTypeIndex(node: *dom.Node, from_end: bool) i64 {
    var position: i64 = 1;
    var sibling: ?*dom.Node = if (from_end) node.next else node.prev;
    while (sibling) |item| : (sibling = if (from_end) item.next else item.prev) {
        if (item.type == c.LXB_DOM_NODE_TYPE_ELEMENT and !tagEquals(item, "loom-generated") and std.ascii.eqlIgnoreCase(nodeTag(item), nodeTag(node))) position += 1;
    }
    return position;
}

fn previousElement(node: *dom.Node) ?*dom.Node {
    var sibling: ?*dom.Node = node.prev;
    while (sibling) |value| : (sibling = value.prev) {
        if (value.type == c.LXB_DOM_NODE_TYPE_ELEMENT and !tagEquals(value, "loom-generated")) return value;
    }
    return null;
}

fn nthMatches(position: i64, expression: []const u8) bool {
    var buffer: [128]u8 = undefined;
    var length: usize = 0;
    for (expression) |byte| {
        if (std.ascii.isWhitespace(byte)) continue;
        if (length == buffer.len) return false;
        buffer[length] = byte;
        length += 1;
    }
    const pattern = buffer[0..length];
    if (std.mem.eql(u8, pattern, "even")) return @mod(position, 2) == 0;
    if (std.mem.eql(u8, pattern, "odd")) return @mod(position, 2) == 1;
    const n = std.mem.indexOfScalar(u8, pattern, 'n') orelse return position == (std.fmt.parseInt(i32, pattern, 10) catch return false);
    const a: i64 = if (n == 0 or std.mem.eql(u8, pattern[0..n], "+")) 1 else if (std.mem.eql(u8, pattern[0..n], "-")) -1 else std.fmt.parseInt(i32, pattern[0..n], 10) catch return false;
    const b: i64 = if (n + 1 == pattern.len) 0 else std.fmt.parseInt(i32, pattern[n + 1 ..], 10) catch return false;
    const difference = position - b;
    return if (a == 0) difference == 0 else @rem(difference, a) == 0 and @divTrunc(difference, a) >= 0;
}
