const std = @import("std");
const c = @import("c");

pub const Node = c.lxb_dom_node_t;
pub const Document = c.lxb_html_document_t;

pub fn parse(source: []const u8) ?*Document {
    const document = c.lxb_html_document_create() orelse return null;
    if (c.lxb_html_document_parse(document, source.ptr, source.len) != c.LXB_STATUS_OK) {
        _ = c.lxb_html_document_destroy(document);
        return null;
    }
    return document;
}

pub fn destroy(document: *Document) void {
    _ = c.lxb_html_document_destroy(document);
}

pub fn root(document: *Document) ?*Node {
    const element = document.dom_document.element orelse return null;
    return @ptrCast(element);
}

pub fn documentFromNode(node: *Node) *Document {
    return @ptrCast(node.owner_document);
}

pub fn tagEquals(node: ?*Node, tag: []const u8) bool {
    const value = node orelse return false;
    return value.type == c.LXB_DOM_NODE_TYPE_ELEMENT and std.mem.eql(u8, nodeTag(value), tag);
}

pub fn getAttribute(node: *Node, name: [*:0]const u8) ?[*:0]u8 {
    if (node.type != c.LXB_DOM_NODE_TYPE_ELEMENT) return null;
    var length: usize = 0;
    const value = c.lxb_dom_element_get_attribute(
        @ptrCast(node),
        name,
        std.mem.len(name),
        &length,
    ) orelse return null;
    return c.g_strndup(@ptrCast(value), length);
}

pub fn createElement(document: *c.lxb_dom_document_t, name: [*:0]const u8) ?*Node {
    const element = c.lxb_dom_document_create_element(document, name, std.mem.len(name), null) orelse return null;
    return @ptrCast(element);
}

pub fn createText(document: *c.lxb_dom_document_t, text: []const u8) ?*Node {
    const node = c.lxb_dom_document_create_text_node(document, text.ptr, text.len) orelse return null;
    return @ptrCast(@alignCast(node));
}

pub fn createElementFor(parent: *Node, name: [*:0]const u8) ?*Node {
    return createElement(parent.owner_document, name);
}

pub fn createTextFor(parent: *Node, text: []const u8) ?*Node {
    return createText(parent.owner_document, text);
}

pub fn appendChild(parent: *Node, child: *Node) ?*Node {
    return if (c.lxb_dom_node_append_child(parent, child) == c.LXB_DOM_EXCEPTION_OK) child else null;
}

pub fn insertBefore(sibling: *Node, node: *Node) ?*Node {
    if (sibling.parent == null) return null;
    c.lxb_dom_node_insert_before(sibling, node);
    return node;
}

pub fn newChild(parent: *Node, name: [*:0]const u8) ?*Node {
    const child = createElement(parent.owner_document, name) orelse return null;
    return appendChild(parent, child);
}

pub fn setAttribute(node: *Node, name: [*:0]const u8, value: [*:0]const u8) ?*c.lxb_dom_attr_t {
    if (node.type != c.LXB_DOM_NODE_TYPE_ELEMENT) return null;
    return c.lxb_dom_element_set_attribute(
        @ptrCast(node),
        name,
        std.mem.len(name),
        value,
        std.mem.len(value),
    );
}

pub fn removeAttribute(node: *Node, name: [*:0]const u8) bool {
    return node.type == c.LXB_DOM_NODE_TYPE_ELEMENT and
        c.lxb_dom_element_remove_attribute(@ptrCast(node), name, std.mem.len(name)) == c.LXB_STATUS_OK;
}

pub fn destroyNode(node: ?*Node) void {
    if (node) |value| _ = c.lxb_dom_node_destroy(value);
}

pub fn destroyNodes(nodes: ?*Node) void {
    var node = nodes;
    while (node) |value| {
        const next = value.next;
        _ = c.lxb_dom_node_destroy(value);
        node = next;
    }
}

pub fn clone(node: *Node) ?*Node {
    return c.lxb_dom_node_clone(node, true);
}

pub fn serialize(node: *Node) ?[*:0]u8 {
    var serialized: c.lexbor_str_t = .{ .data = null, .length = 0 };
    if (c.lxb_html_serialize_str(node, &serialized) != c.LXB_STATUS_OK) return null;
    return c.g_strndup(@ptrCast(serialized.data), serialized.length);
}

pub fn hasClass(node: *Node, expected: []const u8) bool {
    const raw = getAttribute(node, "class") orelse return false;
    defer freeGLibMemory(raw);
    var classes = std.mem.tokenizeAny(u8, cString(raw), " \t\r\n");
    while (classes.next()) |class| {
        if (std.mem.eql(u8, class, expected)) return true;
    }
    return false;
}

pub fn nodeTag(node: *Node) []const u8 {
    if (node.type != c.LXB_DOM_NODE_TYPE_ELEMENT) return "";
    var length: usize = 0;
    const name = c.lxb_dom_element_local_name(@ptrCast(node), &length) orelse return "";
    return @as([*]const u8, @ptrCast(name))[0..length];
}

pub fn nodeText(node: *Node) []const u8 {
    if (node.type != c.LXB_DOM_NODE_TYPE_TEXT and node.type != c.LXB_DOM_NODE_TYPE_CDATA_SECTION) return "";
    const character_data: *c.lxb_dom_character_data_t = @ptrCast(node);
    const text = character_data.data;
    if (text.data == null) return "";
    return text.data[0..text.length];
}

pub fn textContent(node: *Node) ?[*:0]u8 {
    var length: usize = 0;
    const text = c.lxb_dom_node_text_content(node, &length) orelse return c.g_strdup("");
    return c.g_strndup(@ptrCast(text), length);
}

pub fn cString(value: anytype) []const u8 {
    return std.mem.span(@as([*:0]const u8, @ptrCast(value)));
}

pub fn freeGLibMemory(value: anytype) void {
    c.g_free(@ptrCast(value));
}
