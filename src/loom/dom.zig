const std = @import("std");
const c = @import("c");

pub fn tagEquals(node: ?*c.xmlNode, tag: []const u8) bool {
    const value = node orelse return false;
    return value.type == c.XML_ELEMENT_NODE and std.mem.eql(u8, nodeTag(value), tag);
}

pub fn hasClass(node: *c.xmlNode, expected: []const u8) bool {
    const raw = c.xmlGetProp(node, "class") orelse return false;
    defer freeXMLMemory(raw);
    var classes = std.mem.tokenizeAny(u8, cString(raw), " \t\r\n");
    while (classes.next()) |class| {
        if (std.mem.eql(u8, class, expected)) return true;
    }
    return false;
}

pub fn nodeTag(node: *c.xmlNode) []const u8 {
    return if (node.name != null) cString(node.name) else "";
}

pub fn cString(value: anytype) []const u8 {
    return std.mem.span(@as([*:0]const u8, @ptrCast(value)));
}

pub fn freeXMLMemory(value: anytype) void {
    if (c.xmlFree) |free| free(@ptrCast(value));
}
