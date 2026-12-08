const std = @import("std");
const maestro = @import("maestro.zig");
const c = @import("c");
const file_io = @import("file_io.zig");
const image_io = @import("images.zig");
const stencil = @import("stencil.zig");

const allocator = std.heap.page_allocator;
const pango_scale: f64 = @floatFromInt(c.PANGO_SCALE);

const Color = struct {
    red: f64 = 0,
    green: f64 = 0,
    blue: f64 = 0,
    alpha: f64 = 1,
};

const Gradient = struct {
    angle: f64 = 180,
    colors: [8]Color = undefined,
    count: usize = 0,
};

const Edges = struct {
    top: f64 = 0,
    right: f64 = 0,
    bottom: f64 = 0,
    left: f64 = 0,

    fn horizontal(self: Edges) f64 {
        return self.left + self.right;
    }

    fn vertical(self: Edges) f64 {
        return self.top + self.bottom;
    }
};

const Border = struct {
    width: f64 = 0,
    color: Color = .{},
    double: bool = false,
};

const Borders = struct {
    top: Border = .{},
    right: Border = .{},
    bottom: Border = .{},
    left: Border = .{},

    fn horizontal(self: Borders) f64 {
        return self.left.width + self.right.width;
    }

    fn vertical(self: Borders) f64 {
        return self.top.width + self.bottom.width;
    }
};

const Length = struct {
    value: f64,
    percent: bool = false,

    fn resolve(self: Length, available: f64) f64 {
        return if (self.percent) available * self.value / 100 else self.value;
    }
};

const Style = struct {
    font_family: []const u8 = "serif",
    font_size: f64 = 12,
    line_height: f64 = 0,
    line_height_points: ?f64 = null,
    letter_spacing: f64 = 0,
    color: Color = .{},
    alignment: enum { left, center, right, start, end } = .start,
    direction: enum { auto, ltr, rtl } = .auto,
    bold: bool = false,
    italic: bool = false,
    uppercase: bool = false,
    nowrap: bool = false,
    preserve_whitespace: bool = false,
    underline: bool = false,
    strikethrough: bool = false,
    rise: f64 = 0,
    background: ?Color = null,
    gradient: ?Gradient = null,
    radius: f64 = 0,
    margin: Edges = .{},
    padding: Edges = .{},
    border: Borders = .{},
    auto_left: bool = false,
    auto_right: bool = false,
    width: ?Length = null,
    height: ?Length = null,
    width_auto: bool = false,
    height_auto: bool = false,
    min_width: ?Length = null,
    max_width: ?Length = null,
    min_height: ?Length = null,
    object_fit: image_io.Fit = .fill,
    vertical_alignment: enum { top, middle, bottom } = .middle,
    border_box: bool = false,
    border_collapse: bool = false,
    display: enum { block, inline_flow, flex, grid, none } = .block,
    gap: f64 = 0,
    columns: usize = 1,
    space_between: bool = false,
    float_right: bool = false,
    page_break_before: bool = false,
    page_break_after: bool = false,
    fixed: bool = false,
    top: ?Length = null,
    bottom: ?Length = null,
    left: ?Length = null,

    fn inherited(self: Style) Style {
        return .{
            .font_family = self.font_family,
            .font_size = self.font_size,
            .line_height = self.line_height,
            .line_height_points = self.line_height_points,
            .letter_spacing = self.letter_spacing,
            .color = self.color,
            .alignment = self.alignment,
            .direction = self.direction,
            .bold = self.bold,
            .italic = self.italic,
            .uppercase = self.uppercase,
            .nowrap = self.nowrap,
            .preserve_whitespace = self.preserve_whitespace,
            .underline = self.underline,
            .strikethrough = self.strikethrough,
            .rise = self.rise,
            .border_collapse = self.border_collapse,
        };
    }
};

const Page = struct {
    width: f64 = 595.28,
    height: f64 = 841.89,
    margin: Edges = .{ .top = 36, .right = 36, .bottom = 36, .left = 36 },
};

const Rule = struct {
    selector: []const u8,
    declarations: []const u8,
    specificity: usize,
    order: usize,
};

const Box = struct {
    style: Style,
    kind: enum { block, text, table, row } = .block,
    children: std.ArrayList(*Box) = .empty,
    layout: ?*c.PangoLayout = null,
    x: f64 = 0,
    y: f64 = 0,
    width: f64 = 0,
    height: f64 = 0,
    header: bool = false,
    image: ?*PlacedImage = null,
    marker: ?*c.PangoLayout = null,
    pagination_height: f64 = 0,
    caption: ?*Box = null,
    page_template: ?PageTemplate = null,
    page_visibility: enum { all, first, last } = .all,
};

const PlacedImage = struct {
    source: *image_io.Image,
    style: Style,
    width: f64,
    height: f64,
};

const PageCounterKind = enum { current, total };

const PageTemplate = struct {
    node: *c.xmlNode,
    parent: Style,
    available: f64,
    forced_width: ?f64,
};

const InlineText = struct {
    text: std.ArrayList(u8) = .empty,
    attrs: *c.PangoAttrList,
    pending_space: bool = false,
    available_width: f64 = 0,
};

const Renderer = struct {
    arena: std.heap.ArenaAllocator,
    rules: std.ArrayList(Rule) = .empty,
    layouts: std.ArrayList(*c.PangoLayout) = .empty,
    page: Page = .{},
    surface: *c.cairo_surface_t,
    context: *c.cairo_t,
    font_map: ?*c.PangoFontMap = null,
    page_offset: f64 = 0,
    page_has_content: bool = false,
    pending_page_break: bool = false,
    images: ?image_io.Images = null,
    paint_error: ?anyerror = null,
    fixed_boxes: std.ArrayList(*Box) = .empty,
    painting_fixed: bool = false,
    needs_page_count: bool = false,
    total_pages: usize = 1,
    counting_pages: bool = false,
    refreshing_page_template: bool = false,
    settings: stencil.Options,
    policy: ?maestro.Policy = null,
    diagnostics: Diagnostics = .{},
    boxes: usize = 0,
    css_depth: usize = 0,

    fn init(output_path: [*:0]const u8, settings: stencil.Options) !Renderer {
        var arena = std.heap.ArenaAllocator.init(allocator);
        errdefer arena.deinit();
        const surface = c.cairo_pdf_surface_create(output_path, 595.28, 841.89) orelse
            return error.CairoSurfaceCreationFailed;
        errdefer c.cairo_surface_destroy(surface);
        switch (settings.pdf_version) {
            .auto => {},
            .v1_4 => c.cairo_pdf_surface_restrict_to_version(surface, c.CAIRO_PDF_VERSION_1_4),
            .v1_5, .v1_6, .v1_7, .v2_0 => c.cairo_pdf_surface_restrict_to_version(surface, c.CAIRO_PDF_VERSION_1_5),
            else => return error.InvalidRendererOptions,
        }
        if (c.cairo_surface_status(surface) != c.CAIRO_STATUS_SUCCESS) return error.CairoSurfaceCreationFailed;
        const context = c.cairo_create(surface) orelse return error.CairoContextCreationFailed;
        errdefer c.cairo_destroy(context);
        if (c.cairo_status(context) != c.CAIRO_STATUS_SUCCESS) return error.CairoContextCreationFailed;
        const options = c.cairo_font_options_create() orelse return error.CairoFontOptionsCreationFailed;
        defer c.cairo_font_options_destroy(options);
        c.cairo_font_options_set_hint_metrics(options, c.CAIRO_HINT_METRICS_OFF);
        c.cairo_set_font_options(context, options);
        return .{ .arena = arena, .surface = surface, .context = context, .settings = settings };
    }

    fn deinit(self: *Renderer) void {
        for (self.layouts.items) |layout| c.g_object_unref(@ptrCast(layout));
        if (self.images) |*images| images.deinit();
        c.cairo_destroy(self.context);
        c.cairo_surface_destroy(self.surface);
        // In-flight Pango jobs retain the map until they can safely finalize it.
        if (self.font_map) |font_map| c.g_object_unref(font_map);
        self.arena.deinit();
    }

    fn finish(self: *Renderer) !void {
        try self.paintFixedBoxes(true);
        c.cairo_show_page(self.context);
        c.cairo_surface_finish(self.surface);
        if (c.cairo_status(self.context) != c.CAIRO_STATUS_SUCCESS or
            c.cairo_surface_status(self.surface) != c.CAIRO_STATUS_SUCCESS)
        {
            return error.PdfRenderingFailed;
        }
    }

    fn setMetadata(self: *Renderer, doc: *c.xmlDoc) !void {
        const root = c.xmlDocGetRootElement(doc) orelse return error.EmptyHtmlDocument;
        if (findTag(root, "head")) |head| {
            if (findTag(head, "title")) |title| {
                const raw = c.xmlNodeGetContent(title) orelse return error.HtmlTitleReadFailed;
                defer freeXMLMemory(raw);
                var normalized: std.ArrayList(u8) = .empty;
                var words = std.mem.tokenizeAny(u8, cString(raw), " \t\r\n\x0c");
                while (words.next()) |word| {
                    if (normalized.items.len > 0) try normalized.append(self.arena.allocator(), ' ');
                    try normalized.appendSlice(self.arena.allocator(), word);
                }
                if (normalized.items.len > 0) {
                    try normalized.append(self.arena.allocator(), 0);
                    c.cairo_pdf_surface_set_metadata(self.surface, c.CAIRO_PDF_METADATA_TITLE, normalized.items.ptr);
                }
            }
        }
        const metadata = [_]struct { kind: c.cairo_pdf_metadata_t, value: ?[*:0]const u8 }{
            .{ .kind = c.CAIRO_PDF_METADATA_TITLE, .value = self.settings.title },
            .{ .kind = c.CAIRO_PDF_METADATA_AUTHOR, .value = self.settings.author },
            .{ .kind = c.CAIRO_PDF_METADATA_SUBJECT, .value = self.settings.subject },
            .{ .kind = c.CAIRO_PDF_METADATA_KEYWORDS, .value = self.settings.keywords },
            .{ .kind = c.CAIRO_PDF_METADATA_CREATOR, .value = self.settings.creator },
        };
        for (metadata) |item| {
            if (item.value) |value| c.cairo_pdf_surface_set_metadata(self.surface, item.kind, value);
        }
        if (self.settings.include_dates != 0) {
            const now = c.g_date_time_new_now_utc() orelse return error.MetadataDateCreationFailed;
            defer c.g_date_time_unref(now);
            const date = c.g_date_time_format(now, "%Y-%m-%dT%H:%M:%SZ") orelse return error.MetadataDateFormatFailed;
            defer c.g_free(date);
            try self.setDateMetadata(c.CAIRO_PDF_METADATA_CREATE_DATE, self.settings.creation_date, date);
            try self.setDateMetadata(c.CAIRO_PDF_METADATA_MOD_DATE, self.settings.modification_date, date);
        }
        if (c.cairo_surface_status(self.surface) != c.CAIRO_STATUS_SUCCESS) return error.PdfMetadataFailed;
    }

    fn setDateMetadata(self: *Renderer, kind: c.cairo_pdf_metadata_t, provided: ?[*:0]const u8, fallback: [*:0]const u8) !void {
        const value = provided orelse {
            c.cairo_pdf_surface_set_metadata(self.surface, kind, fallback);
            return;
        };
        const timezone = c.g_time_zone_new_utc() orelse return error.MetadataDateCreationFailed;
        defer c.g_time_zone_unref(timezone);
        const date = c.g_date_time_new_from_iso8601(value, timezone) orelse return error.InvalidRendererOptions;
        defer c.g_date_time_unref(date);
        const utc = c.g_date_time_to_utc(date) orelse return error.MetadataDateCreationFailed;
        defer c.g_date_time_unref(utc);
        const normalized = c.g_date_time_format(utc, "%Y-%m-%dT%H:%M:%SZ") orelse return error.MetadataDateFormatFailed;
        defer c.g_free(normalized);
        c.cairo_pdf_surface_set_metadata(self.surface, kind, normalized);
    }

    fn addStylesheet(self: *Renderer, css: []const u8) !void {
        if (self.policy) |policy| {
            if (self.css_depth >= policy.max_depth) return error.ResourceLimit;
        }
        self.css_depth += 1;
        defer self.css_depth -= 1;
        var clean: std.ArrayList(u8) = .empty;
        var index: usize = 0;
        while (index < css.len) {
            if (std.mem.startsWith(u8, css[index..], "/*")) {
                const end = std.mem.indexOfPos(u8, css, index + 2, "*/") orelse {
                    try self.unsupported("unterminated CSS comment");
                    break;
                };
                index = end + 2;
            } else {
                try clean.append(self.arena.allocator(), css[index]);
                index += 1;
            }
        }
        var cursor: usize = 0;
        while (std.mem.indexOfPos(u8, clean.items, cursor, "{")) |open| {
            const close = cssBlockEnd(clean.items, open) orelse {
                try self.unsupported("unclosed CSS block");
                break;
            };
            const selector = trim(clean.items[cursor..open]);
            const declarations = trim(clean.items[open + 1 .. close]);
            if (std.mem.eql(u8, selector, "@page")) {
                try self.checkDeclarations(declarations, true);
                applyPageDeclarations(&self.page, declarations);
            } else if (std.mem.startsWith(u8, selector, "@media")) {
                const media = trim(selector["@media".len..]);
                if (std.mem.eql(u8, media, "print") or std.mem.eql(u8, media, "all")) {
                    try self.addStylesheet(declarations);
                } else if (!std.mem.eql(u8, media, "screen")) try self.unsupported(selector);
            } else if (!std.mem.startsWith(u8, selector, "@")) {
                try self.checkDeclarations(declarations, false);
                var selectors = std.mem.splitScalar(u8, selector, ',');
                while (selectors.next()) |item| {
                    const value = trim(item);
                    if (value.len == 0) continue;
                    if (!supportedSelector(value)) try self.unsupported(value);
                    if (self.policy) |policy| {
                        if (self.rules.items.len >= policy.max_nodes) return error.ResourceLimit;
                    }
                    try self.rules.append(self.arena.allocator(), .{
                        .selector = value,
                        .declarations = declarations,
                        .specificity = selectorSpecificity(value),
                        .order = self.rules.items.len,
                    });
                }
            } else try self.unsupported(selector);
            cursor = close + 1;
        }
        if (trim(clean.items[cursor..]).len != 0) try self.unsupported("malformed stylesheet");
    }

    fn unsupported(self: *Renderer, feature: []const u8) !void {
        if (self.policy == null) return;
        self.diagnostics.unsupported_css += 1;
        const remaining = self.diagnostics.details.len - self.diagnostics.details_len;
        const size = @min(feature.len, remaining);
        @memcpy(self.diagnostics.details[self.diagnostics.details_len..][0..size], feature[0..size]);
        self.diagnostics.details_len += size;
        if (self.diagnostics.details_len < self.diagnostics.details.len) {
            self.diagnostics.details[self.diagnostics.details_len] = ';';
            self.diagnostics.details_len += 1;
        }
        if (self.policy.?.strict_css != 0) {
            std.log.warn("unsupported CSS: {s}", .{feature});
            return error.UnsupportedCss;
        }
    }

    fn checkDeclarations(self: *Renderer, declarations: []const u8, page: bool) !void {
        if (self.policy == null) return;
        var parsed = std.mem.splitScalar(u8, declarations, ';');
        while (parsed.next()) |text| {
            if (trim(text).len == 0) continue;
            const pair = splitDeclaration(text) orelse {
                try self.unsupported("malformed declaration");
                continue;
            };
            if (!supportedDeclaration(pair, page)) try self.unsupported(pair.name);
        }
    }

    fn collectStyles(self: *Renderer, nodes: ?*c.xmlNode) anyerror!void {
        var current = nodes;
        while (current) |node| : (current = node.next) {
            if (tagEquals(node, "style")) {
                const raw = c.xmlNodeGetContent(node) orelse continue;
                defer freeXMLMemory(raw);
                try self.addStylesheet(cString(raw));
            } else if (node.children != null and !tagEquals(node, "svg")) {
                try self.collectStyles(node.children);
            }
        }
    }

    fn styleFor(self: *Renderer, node: *c.xmlNode, parent: Style) !Style {
        var style = parent.inherited();
        const tag = nodeTag(node);
        const direction = c.xmlGetProp(node, "dir");
        defer if (direction != null) freeXMLMemory(direction);
        if (direction != null) {
            if (std.ascii.eqlIgnoreCase(cString(direction), "rtl")) style.direction = .rtl;
            if (std.ascii.eqlIgnoreCase(cString(direction), "ltr")) style.direction = .ltr;
        }
        if (isInlineTag(tag)) style.display = .inline_flow;
        if (tagEquals(node, "body")) style.margin = .{ .top = 6, .right = 6, .bottom = 6, .left = 6 };
        if (tagEquals(node, "strong") or tagEquals(node, "b") or tagEquals(node, "th")) style.bold = true;
        if (tagEquals(node, "em") or tagEquals(node, "i")) style.italic = true;
        if (tagEquals(node, "th")) style.alignment = .center;
        if (tagEquals(node, "caption")) style.alignment = .center;
        if (tagEquals(node, "pre") or tagEquals(node, "code") or tagEquals(node, "kbd") or tagEquals(node, "samp")) style.font_family = "monospace";
        if (tagEquals(node, "pre")) {
            style.nowrap = true;
            style.preserve_whitespace = true;
            style.margin.top = style.font_size;
            style.margin.bottom = style.font_size;
        }
        if (tagEquals(node, "ul") or tagEquals(node, "ol")) {
            style.padding.left = 30;
            style.margin.top = style.font_size;
            style.margin.bottom = style.font_size;
        }
        if (tagEquals(node, "figure")) style.margin = .{ .top = style.font_size, .bottom = style.font_size, .left = 30, .right = 30 };
        if (tagEquals(node, "hr")) {
            style.border.top.width = 0.75;
            style.margin.top = style.font_size / 2;
            style.margin.bottom = style.font_size / 2;
        }
        if (tagEquals(node, "sub") or tagEquals(node, "sup")) {
            style.font_size *= 0.83;
            style.rise += parent.font_size * if (tagEquals(node, "sup")) @as(f64, 0.4) else -0.2;
        }
        if (tagEquals(node, "u")) style.underline = true;
        if (tagEquals(node, "s") or tagEquals(node, "del")) style.strikethrough = true;
        if (tag.len == 2 and tag[0] == 'h' and tag[1] >= '1' and tag[1] <= '6') {
            const factors = [_]f64{ 2, 1.5, 1.17, 1, 0.83, 0.67 };
            const margins = [_]f64{ 0.67, 0.83, 1, 1.33, 1.67, 2.33 };
            const heading = tag[1] - '1';
            style.font_size *= factors[heading];
            style.bold = true;
            style.margin.top = style.font_size * margins[heading];
            style.margin.bottom = style.margin.top;
        } else if (tagEquals(node, "p")) {
            style.margin.top = style.font_size;
            style.margin.bottom = style.font_size;
        }
        if (isHiddenTag(tag)) style.display = .none;
        const raw = c.xmlGetProp(node, "style");
        defer if (raw != null) freeXMLMemory(raw);
        if (raw != null) try self.checkDeclarations(cString(raw), false);
        for ([_]bool{ false, true }) |important| {
            for (self.rules.items) |rule| {
                if (selectorMatches(node, rule.selector)) applyDeclarations(&style, rule.declarations, parent.font_size, important);
            }
            if (raw != null) applyDeclarations(&style, cString(raw), parent.font_size, important);
        }
        if (isCell(node) and style.border_collapse) {
            style.border.top.width /= 2;
            style.border.right.width /= 2;
            style.border.bottom.width /= 2;
            style.border.left.width /= 2;
        }
        try validateStyle(style);
        return style;
    }

    fn newBox(self: *Renderer, style: Style) !*Box {
        if (self.policy) |policy| {
            if (self.boxes >= policy.max_nodes) return error.ResourceLimit;
        }
        self.boxes += 1;
        const box = try self.arena.allocator().create(Box);
        box.* = .{ .style = style };
        return box;
    }

    fn newInline(self: *Renderer) !InlineText {
        _ = self;
        return .{ .attrs = c.pango_attr_list_new() orelse return error.PangoAttributeCreationFailed };
    }

    fn appendInline(self: *Renderer, text: *InlineText, node: *c.xmlNode, parent: Style) anyerror!void {
        if (node.type == c.XML_TEXT_NODE or node.type == c.XML_CDATA_SECTION_NODE) {
            const upper = if (parent.uppercase and node.content != null) c.g_utf8_strup(node.content, -1) else null;
            defer c.g_free(upper);
            if (parent.uppercase and node.content != null and upper == null) return error.OutOfMemory;
            const content = if (upper != null) cString(upper) else if (node.content != null) cString(node.content) else "";
            const start = text.text.items.len;
            if (parent.preserve_whitespace) {
                for (content) |byte| try text.text.append(self.arena.allocator(), byte);
                text.pending_space = false;
                try self.addTextAttributes(text, parent, start, text.text.items.len);
                return;
            }
            for (content) |byte| {
                if (std.ascii.isWhitespace(byte)) {
                    text.pending_space = text.text.items.len > 0 and text.text.items[text.text.items.len - 1] != '\n';
                } else {
                    if (text.pending_space) try text.text.append(self.arena.allocator(), ' ');
                    try text.text.append(self.arena.allocator(), if (parent.uppercase) std.ascii.toUpper(byte) else byte);
                    text.pending_space = false;
                }
            }
            try self.addTextAttributes(text, parent, start, text.text.items.len);
            return;
        }
        if (node.type != c.XML_ELEMENT_NODE) return;
        const style = try self.styleFor(node, parent);
        if (style.display == .none) return;
        if (tagEquals(node, "img") or tagEquals(node, "svg")) {
            const image = try self.placeImage(node, style, text.available_width);
            if (text.pending_space) try text.text.append(self.arena.allocator(), ' ');
            text.pending_space = false;
            const start = text.text.items.len;
            try text.text.appendSlice(self.arena.allocator(), "\xef\xbf\xbc");
            const height = @max(0, image.height + style.margin.vertical());
            const rectangle: c.PangoRectangle = .{ .x = 0, .y = -(try pangoUnits(height)), .width = try pangoUnits(@max(0, image.width + style.margin.horizontal())), .height = try pangoUnits(height) };
            const attr: *c.PangoAttribute = @ptrCast(c.pango_attr_shape_new_with_data(&rectangle, &rectangle, image, null, null) orelse return error.PangoAttributeCreationFailed);
            attr.start_index = @intCast(start);
            attr.end_index = @intCast(text.text.items.len);
            c.pango_attr_list_insert(text.attrs, attr);
            return;
        }
        if (tagEquals(node, "br")) {
            try text.text.append(self.arena.allocator(), '\n');
            text.pending_space = false;
            return;
        }
        if (style.float_right) {
            try text.text.append(self.arena.allocator(), '\t');
            text.pending_space = false;
        }
        var child: ?*c.xmlNode = node.children;
        while (child) |item| : (child = item.next) try self.appendInline(text, item, style);
    }

    fn addTextAttributes(self: *Renderer, text: *InlineText, style: Style, start: usize, end: usize) !void {
        if (start == end) return;
        const family = try self.arena.allocator().allocSentinel(u8, style.font_family.len, 0);
        @memcpy(family, style.font_family);
        const attrs = [_]?*c.PangoAttribute{
            c.pango_attr_family_new(family),
            c.pango_attr_size_new_absolute(try pangoUnits(style.font_size)),
            c.pango_attr_weight_new(if (style.bold) c.PANGO_WEIGHT_BOLD else c.PANGO_WEIGHT_NORMAL),
            c.pango_attr_style_new(if (style.italic) c.PANGO_STYLE_ITALIC else c.PANGO_STYLE_NORMAL),
            c.pango_attr_underline_new(if (style.underline) c.PANGO_UNDERLINE_SINGLE else c.PANGO_UNDERLINE_NONE),
            c.pango_attr_strikethrough_new(if (style.strikethrough) 1 else 0),
            c.pango_attr_rise_new(try pangoUnits(style.rise)),
            c.pango_attr_foreground_new(
                @intFromFloat(style.color.red * 65535),
                @intFromFloat(style.color.green * 65535),
                @intFromFloat(style.color.blue * 65535),
            ),
            c.pango_attr_foreground_alpha_new(@intFromFloat(style.color.alpha * 65535)),
            c.pango_attr_letter_spacing_new(try pangoUnits(style.letter_spacing)),
            if (style.line_height_points != null or style.line_height > 0)
                c.pango_attr_line_height_new_absolute(try pangoUnits(style.line_height_points orelse style.font_size * style.line_height))
            else
                c.pango_attr_line_height_new(1),
        };
        var transferred: usize = 0;
        defer for (attrs[transferred..]) |attr| {
            if (attr) |value| c.pango_attribute_destroy(value);
        };
        for (attrs) |maybe_attr| {
            const attr = maybe_attr orelse return error.PangoAttributeCreationFailed;
            attr.start_index = @intCast(start);
            attr.end_index = @intCast(end);
            c.pango_attr_list_insert(text.attrs, attr);
            transferred += 1;
        }
    }

    fn getFontMap(self: *Renderer) !*c.PangoFontMap {
        if (self.font_map) |font_map| return font_map;
        const font_map = c.pango_cairo_font_map_new_for_font_type(c.CAIRO_FONT_TYPE_FT) orelse
            return error.PangoFontMapCreationFailed;
        self.font_map = font_map;
        return font_map;
    }

    fn createLayout(self: *Renderer, text: InlineText, style: Style, width: f64) !*c.PangoLayout {
        const font_map = try self.getFontMap();
        const context = c.pango_font_map_create_context(font_map) orelse return error.PangoContextCreationFailed;
        defer c.g_object_unref(context);
        c.pango_cairo_update_context(self.context, context);
        const layout = c.pango_layout_new(context) orelse return error.PangoLayoutCreationFailed;
        errdefer c.g_object_unref(@ptrCast(layout));
        const direction: c.PangoDirection = switch (style.direction) {
            .ltr => c.PANGO_DIRECTION_LTR,
            .rtl => c.PANGO_DIRECTION_RTL,
            .auto => c.pango_find_base_dir(text.text.items.ptr, @intCast(text.text.items.len)),
        };
        c.pango_context_set_base_dir(context, direction);
        c.pango_layout_set_auto_dir(layout, 0);
        c.pango_cairo_context_set_resolution(context, 72);
        c.pango_context_set_round_glyph_positions(context, 0);
        c.pango_cairo_context_set_shape_renderer(context, &paintInlineImage, self, null);
        const description = c.pango_font_description_new() orelse return error.PangoFontCreationFailed;
        defer c.pango_font_description_free(description);
        const family = try self.arena.allocator().allocSentinel(u8, style.font_family.len, 0);
        @memcpy(family, style.font_family);
        c.pango_font_description_set_family(description, family);
        c.pango_font_description_set_absolute_size(description, style.font_size * pango_scale);
        c.pango_font_description_set_weight(description, if (style.bold) c.PANGO_WEIGHT_BOLD else c.PANGO_WEIGHT_NORMAL);
        c.pango_font_description_set_style(description, if (style.italic) c.PANGO_STYLE_ITALIC else c.PANGO_STYLE_NORMAL);
        c.pango_layout_set_font_description(layout, description);
        c.pango_layout_set_width(layout, if (width < 0 or style.nowrap) -1 else try pangoUnits(@max(1, width)));
        c.pango_layout_set_wrap(layout, c.PANGO_WRAP_WORD);
        c.pango_layout_set_alignment(layout, switch (style.alignment) {
            .left => c.PANGO_ALIGN_LEFT,
            .center => c.PANGO_ALIGN_CENTER,
            .right => c.PANGO_ALIGN_RIGHT,
            .start => if (direction == c.PANGO_DIRECTION_RTL) c.PANGO_ALIGN_RIGHT else c.PANGO_ALIGN_LEFT,
            .end => if (direction == c.PANGO_DIRECTION_RTL) c.PANGO_ALIGN_LEFT else c.PANGO_ALIGN_RIGHT,
        });
        c.pango_layout_set_text(layout, text.text.items.ptr, @intCast(text.text.items.len));
        c.pango_layout_set_attributes(layout, text.attrs);
        if (width > 0) {
            const tabs = c.pango_tab_array_new(1, 0) orelse return error.PangoTabCreationFailed;
            defer c.pango_tab_array_free(tabs);
            c.pango_tab_array_set_tab(tabs, 0, c.PANGO_TAB_RIGHT, try pangoUnits(width));
            c.pango_layout_set_tabs(layout, tabs);
        }
        const missing: usize = @intCast(c.pango_layout_get_unknown_glyphs_count(layout));
        self.diagnostics.missing_glyphs += missing;
        if (missing != 0 and self.policy != null and self.policy.?.strict_fonts != 0) return error.MissingGlyphs;
        try self.layouts.append(self.arena.allocator(), layout);
        return layout;
    }

    fn flushInline(self: *Renderer, box: *Box, text: *InlineText, width: f64, y: *f64, previous_margin: *f64) !void {
        if (text.text.items.len == 0) return;
        y.* += previous_margin.*;
        previous_margin.* = 0;
        const child = try self.newBox(box.style.inherited());
        child.kind = .text;
        child.layout = try self.createLayout(text.*, child.style, width);
        child.width = width;
        child.height = layoutSize(child.layout.?).height;
        child.y = y.*;
        y.* += child.height;
        try box.children.append(self.arena.allocator(), child);
        const replacement = try self.newInline();
        c.pango_attr_list_unref(text.attrs);
        text.* = replacement;
        text.available_width = width;
    }

    fn layoutNode(self: *Renderer, node: *c.xmlNode, parent: Style, available: f64, forced_width: ?f64) anyerror!*Box {
        const style = try self.styleFor(node, parent);
        const box = try self.newBox(style);
        if (style.display == .none) return box;
        if (tagEquals(node, "header") or tagEquals(node, "footer")) {
            if (try self.substitutePageCounters(node, parent) and !self.refreshing_page_template) {
                box.page_template = .{ .node = node, .parent = parent, .available = available, .forced_width = forced_width };
            }
        }
        const extra = style.padding.horizontal() + style.border.horizontal();
        const outer_available = @max(1, available - style.margin.horizontal());
        box.width = if (forced_width) |width|
            width
        else if (style.width) |width|
            width.resolve(available) + (if (style.border_box) @as(f64, 0) else extra)
        else
            outer_available;
        box.width = @max(extra + 1, box.width);
        if (style.min_width) |width| box.width = @max(box.width, width.resolve(available) + if (style.border_box) @as(f64, 0) else extra);
        if (style.max_width) |width| box.width = @max(extra + 1, @min(box.width, width.resolve(available) + if (style.border_box) @as(f64, 0) else extra));
        const content_width = @max(1, box.width - extra);
        const left = style.padding.left + style.border.left.width;
        const top = style.padding.top + style.border.top.width;
        if (tagEquals(node, "img") or tagEquals(node, "svg")) {
            box.image = try self.placeImage(node, style, available);
            box.width = box.image.?.width;
            box.height = box.image.?.height;
            return box;
        } else if (tagEquals(node, "table")) {
            try self.layoutTable(box, node, content_width);
        } else if (style.display == .flex or style.display == .grid) {
            try self.layoutColumns(box, node, content_width);
        } else {
            var y: f64 = 0;
            var previous_margin: f64 = 0;
            var text = try self.newInline();
            text.available_width = content_width;
            defer c.pango_attr_list_unref(text.attrs);
            var child: ?*c.xmlNode = node.children;
            while (child) |item| : (child = item.next) {
                const child_style = if (item.type == c.XML_ELEMENT_NODE) try self.styleFor(item, style) else style.inherited();
                if (item.type == c.XML_ELEMENT_NODE and child_style.display == .none) continue;
                if (tagEquals(node, "body") and item.type == c.XML_ELEMENT_NODE and child_style.fixed) {
                    if (self.settings.print_fixed_elements == 0) continue;
                    if ((child_style.top == null) == (child_style.bottom == null) or child_style.page_break_before or child_style.page_break_after) return error.InvalidCssGeometry;
                    const fixed_box = try self.layoutNode(item, style, self.page.width - self.page.margin.horizontal(), null);
                    if (tagEquals(item, "header") and hasClass(item, "header-first-page")) {
                        fixed_box.page_visibility = .first;
                    } else if (tagEquals(item, "footer") and hasClass(item, "footer-last-page")) {
                        fixed_box.page_visibility = .last;
                    }
                    try self.fixed_boxes.append(self.arena.allocator(), fixed_box);
                    continue;
                }
                if (item.type != c.XML_ELEMENT_NODE or child_style.display == .inline_flow) {
                    try self.appendInline(&text, item, style);
                } else {
                    try self.flushInline(box, &text, content_width, &y, &previous_margin);
                    const child_box = try self.layoutNode(item, style, content_width, null);
                    y += @max(previous_margin, child_box.style.margin.top);
                    child_box.y = y;
                    const spare = @max(0, content_width - child_box.width - child_box.style.margin.horizontal());
                    child_box.x = child_box.style.margin.left + if (child_box.style.auto_left)
                        spare / (if (child_box.style.auto_right) @as(f64, 2) else 1)
                    else
                        0;
                    y += child_box.height;
                    previous_margin = child_box.style.margin.bottom;
                    try box.children.append(self.arena.allocator(), child_box);
                }
            }
            try self.flushInline(box, &text, content_width, &y, &previous_margin);
            box.height = y + previous_margin;
        }
        for (box.children.items) |child| {
            child.x += left;
            child.y += top;
        }
        if (box.caption) |caption| {
            caption.x += left;
            caption.y += top;
        }
        box.height += style.padding.vertical() + style.border.vertical();
        if (style.height) |height| box.height = @max(style.padding.vertical() + style.border.vertical(), height.resolve(self.page.height - self.page.margin.vertical()) + if (style.border_box) @as(f64, 0) else style.padding.vertical() + style.border.vertical());
        if (style.min_height) |height| box.height = @max(box.height, height.resolve(self.page.height - self.page.margin.vertical()));
        if (tagEquals(node, "li")) {
            var text = try self.newInline();
            defer c.pango_attr_list_unref(text.attrs);
            const label = if (tagEquals(node.parent, "ol"))
                try std.fmt.allocPrint(self.arena.allocator(), "{d}.", .{listIndex(node)})
            else
                "\xe2\x80\xa2";
            try text.text.appendSlice(self.arena.allocator(), label);
            try self.addTextAttributes(&text, style, 0, label.len);
            var marker_style = style.inherited();
            marker_style.alignment = .right;
            box.marker = try self.createLayout(text, marker_style, 24);
        }
        return box;
    }

    fn substitutePageCounters(self: *Renderer, node: *c.xmlNode, parent: Style) anyerror!bool {
        if (node.type != c.XML_ELEMENT_NODE) return false;
        const style = try self.styleFor(node, parent);
        if (style.display == .none) return false;
        if (pageCounterKind(node)) |kind| {
            if (kind == .total) self.needs_page_count = true;
            var buffer: [21]u8 = undefined;
            const value = try std.fmt.bufPrintSentinel(&buffer, "{d}", .{if (kind == .total) self.total_pages else self.diagnostics.pages}, 0);
            const text = c.xmlNewText(value.ptr) orelse return error.OutOfMemory;
            if (node.children) |children| {
                node.children = null;
                node.last = null;
                c.xmlFreeNodeList(children);
            }
            if (c.xmlAddChild(node, text) == null) {
                c.xmlFreeNode(text);
                return error.HtmlCounterSubstitutionFailed;
            }
            return true;
        }
        var found = false;
        var child: ?*c.xmlNode = node.children;
        while (child) |item| : (child = item.next) {
            if (try self.substitutePageCounters(item, style)) found = true;
        }
        return found;
    }

    fn placeImage(self: *Renderer, node: *c.xmlNode, style: Style, available: f64) !*PlacedImage {
        var source: *image_io.Image = undefined;
        if (tagEquals(node, "svg")) {
            const clone = c.xmlCopyNode(node, 1) orelse return error.OutOfMemory;
            defer c.xmlFreeNode(clone);
            try normalizeSvg(clone);
            const buffer = c.xmlBufferCreate() orelse return error.OutOfMemory;
            defer c.xmlBufferFree(buffer);
            if (c.xmlNodeDump(buffer, node.doc, clone, 0, 0) < 0) return error.InvalidImageSource;
            const content = c.xmlBufferContent(buffer);
            const bytes = content[0..@intCast(c.xmlBufferLength(buffer))];
            source = try self.images.?.loadBytes(bytes, bytes);
        } else {
            const raw = c.xmlGetProp(node, "src") orelse return error.InvalidImageSource;
            defer freeXMLMemory(raw);
            source = try self.images.?.load(cString(raw));
        }
        const extra_x = style.padding.horizontal() + style.border.horizontal();
        const extra_y = style.padding.vertical() + style.border.vertical();
        const specified_width = if (style.width_auto) null else style.width orelse imageAttribute(node, "width");
        const specified_height = if (style.height_auto) null else style.height orelse imageAttribute(node, "height");
        var width = if (specified_width) |value| @max(0, value.resolve(available) - if (style.border_box) extra_x else 0) else source.width;
        var height = if (specified_height) |value| @max(0, value.resolve(self.page.height - self.page.margin.vertical()) - if (style.border_box) extra_y else 0) else source.height;
        if (specified_width != null and specified_height == null) height = source.height * width / source.width;
        if (specified_height != null and specified_width == null) width = source.width * height / source.height;
        const before = width;
        if (style.min_width) |value| width = @max(width, value.resolve(available));
        if (style.max_width) |value| width = @min(width, value.resolve(available));
        if (specified_height == null and before > 0) height *= width / before;
        if (style.min_height) |value| height = @max(height, value.resolve(self.page.height - self.page.margin.vertical()));
        _ = try pangoUnits(width + extra_x);
        _ = try pangoUnits(height + extra_y);
        if (width < 0 or height < 0) return error.InvalidImageDimensions;
        const image = try self.arena.allocator().create(PlacedImage);
        image.* = .{ .source = source, .style = style, .width = width + extra_x, .height = height + extra_y };
        return image;
    }

    fn intrinsicWidth(self: *Renderer, node: *c.xmlNode, parent: Style) anyerror!f64 {
        const style = try self.styleFor(node, parent);
        var text = try self.newInline();
        text.available_width = self.page.width - self.page.margin.horizontal();
        defer c.pango_attr_list_unref(text.attrs);
        var width: f64 = 0;
        var child: ?*c.xmlNode = node.children;
        while (child) |item| : (child = item.next) {
            if (item.type == c.XML_ELEMENT_NODE and !isInlineTag(nodeTag(item))) {
                if (text.text.items.len > 0) {
                    width = @max(width, layoutSize(try self.createLayout(text, style, -1)).width);
                    const replacement = try self.newInline();
                    c.pango_attr_list_unref(text.attrs);
                    text = replacement;
                }
                width = @max(width, try self.intrinsicWidth(item, style));
            } else try self.appendInline(&text, item, style);
        }
        if (text.text.items.len > 0) width = @max(width, layoutSize(try self.createLayout(text, style, -1)).width);
        return width + style.padding.horizontal() + style.border.horizontal();
    }

    fn layoutColumns(self: *Renderer, box: *Box, node: *c.xmlNode, width: f64) !void {
        var nodes: std.ArrayList(*c.xmlNode) = .empty;
        var child: ?*c.xmlNode = node.children;
        while (child) |item| : (child = item.next) {
            if (item.type == c.XML_ELEMENT_NODE and (try self.styleFor(item, box.style)).display != .none) {
                try nodes.append(self.arena.allocator(), item);
            }
        }
        if (nodes.items.len == 0) return;
        const count = if (box.style.display == .grid) @min(box.style.columns, nodes.items.len) else nodes.items.len;
        const column_width = @max(1, (width - box.style.gap * @as(f64, @floatFromInt(count - 1))) / @as(f64, @floatFromInt(count)));
        var x: f64 = 0;
        var y: f64 = 0;
        var row_height: f64 = 0;
        for (nodes.items, 0..) |item, index| {
            if (index > 0 and index % count == 0) {
                y += row_height + box.style.gap;
                x = 0;
                row_height = 0;
            }
            const allocation = if (box.style.space_between)
                @min(width, try self.intrinsicWidth(item, box.style))
            else
                column_width;
            const child_box = try self.layoutNode(item, box.style, allocation, allocation);
            child_box.x = if (box.style.space_between and index == nodes.items.len - 1)
                width - child_box.width
            else
                x;
            child_box.y = y + child_box.style.margin.top;
            row_height = @max(row_height, child_box.height + child_box.style.margin.vertical());
            x += allocation + box.style.gap;
            try box.children.append(self.arena.allocator(), child_box);
        }
        box.height = y + row_height;
    }

    fn layoutTable(self: *Renderer, box: *Box, node: *c.xmlNode, width: f64) !void {
        box.kind = .table;
        var rows: std.ArrayList(*c.xmlNode) = .empty;
        try collectRows(self.arena.allocator(), node.children, &rows);
        const Cell = struct { node: *c.xmlNode, row: usize, column: usize, columns: usize, rows: usize, box: ?*Box = null };
        var cells: std.ArrayList(Cell) = .empty;
        var occupied: [256]usize = @splat(0);
        var count: usize = 0;
        for (rows.items, 0..) |row, row_index| {
            const row_style = try self.rowStyle(row, node, box.style);
            if (row_style.display == .none) continue;
            var child: ?*c.xmlNode = row.children;
            var column: usize = 0;
            while (child) |cell| : (child = cell.next) {
                if (!isCell(cell) or (try self.styleFor(cell, row_style)).display == .none) continue;
                const columns = try tableSpan(cell, "colspan", false);
                const requested_rows = try tableSpan(cell, "rowspan", true);
                var remaining: usize = 1;
                while ((requested_rows == 0 or remaining < requested_rows) and row_index + remaining < rows.items.len and rows.items[row_index + remaining].parent == row.parent) : (remaining += 1) {}
                const span_rows = if (requested_rows == 0) remaining else @min(requested_rows, remaining);
                while (true) {
                    if (column + columns > occupied.len) return error.InvalidTableSpan;
                    var free = true;
                    for (occupied[column .. column + columns]) |until| {
                        if (until > row_index) free = false;
                    }
                    if (free) break;
                    column += 1;
                }
                for (occupied[column .. column + columns]) |*until| until.* = row_index + span_rows;
                try cells.append(self.arena.allocator(), .{ .node = cell, .row = row_index, .column = column, .columns = columns, .rows = span_rows });
                column += columns;
                count = @max(count, column);
            }
        }
        if (count == 0) return;
        const minimum = try self.arena.allocator().alloc(f64, count);
        const maximum = try self.arena.allocator().alloc(f64, count);
        @memset(minimum, 1);
        @memset(maximum, 1);
        for (cells.items) |cell| {
            const row_style = try self.rowStyle(rows.items[cell.row], node, box.style);
            const style = try self.styleFor(cell.node, row_style);
            const extra = style.padding.horizontal() + style.border.horizontal();
            var text = try self.newInline();
            text.available_width = width;
            defer c.pango_attr_list_unref(text.attrs);
            var item: ?*c.xmlNode = cell.node.children;
            while (item) |inline_node| : (item = inline_node.next) try self.appendInline(&text, inline_node, style);
            var max = layoutSize(try self.createLayout(text, style, -1)).width + extra;
            var min = if (style.nowrap) max else layoutSize(try self.createLayout(text, style, 1)).width + extra;
            if (style.width) |specified| {
                min = @max(min, specified.resolve(width) + extra);
                max = @max(max, min);
            }
            var min_sum: f64 = 0;
            var max_sum: f64 = 0;
            for (minimum[cell.column .. cell.column + cell.columns], maximum[cell.column .. cell.column + cell.columns]) |a, b| {
                min_sum += a;
                max_sum += b;
            }
            for (minimum[cell.column .. cell.column + cell.columns], maximum[cell.column .. cell.column + cell.columns]) |*a, *b| {
                a.* += @max(0, min - min_sum) / @as(f64, @floatFromInt(cell.columns));
                b.* += @max(0, max - max_sum) / @as(f64, @floatFromInt(cell.columns));
            }
        }
        var min_total: f64 = 0;
        var max_total: f64 = 0;
        for (minimum, maximum) |min, max| {
            min_total += min;
            max_total += max;
        }
        const widths = try self.arena.allocator().alloc(f64, count);
        for (widths, minimum, maximum) |*result, min, max| {
            result.* = if (width >= max_total)
                max * width / max_total
            else if (width >= min_total and max_total > min_total)
                min + (max - min) * (width - min_total) / (max_total - min_total)
            else
                min;
        }
        for (rows.items) |row| {
            const row_style = try self.rowStyle(row, node, box.style);
            const row_box = try self.newBox(row_style);
            row_box.kind = .row;
            row_box.width = width;
            row_box.header = tagEquals(row.parent, "thead");
            try box.children.append(self.arena.allocator(), row_box);
        }
        for (cells.items) |*cell| {
            var cell_width: f64 = 0;
            var x: f64 = 0;
            for (widths[0..cell.column]) |part| x += part;
            for (widths[cell.column .. cell.column + cell.columns]) |part| cell_width += part;
            if (box.style.direction == .rtl) x = width - x - cell_width;
            const row_box = box.children.items[cell.row];
            const cell_box = try self.layoutNode(cell.node, row_box.style, cell_width, cell_width);
            cell_box.x = x;
            cell.box = cell_box;
            if (cell.rows == 1) row_box.height = @max(row_box.height, cell_box.height);
            try row_box.children.append(self.arena.allocator(), cell_box);
        }
        for (cells.items) |cell| {
            var span_height: f64 = 0;
            for (box.children.items[cell.row .. cell.row + cell.rows]) |row| span_height += row.height;
            if (cell.box.?.height > span_height) {
                const extra = (cell.box.?.height - span_height) / @as(f64, @floatFromInt(cell.rows));
                for (box.children.items[cell.row .. cell.row + cell.rows]) |row| row.height += extra;
            }
        }
        var y: f64 = 0;
        var child: ?*c.xmlNode = node.children;
        while (child) |item| : (child = item.next) {
            if (tagEquals(item, "caption")) {
                const caption = try self.layoutNode(item, box.style, width, width);
                caption.y = caption.style.margin.top;
                y = caption.height + caption.style.margin.vertical();
                box.caption = caption;
                break;
            }
        }
        for (box.children.items) |row| {
            row.y = y;
            y += row.height;
        }
        for (cells.items) |cell| {
            var span_height: f64 = 0;
            for (box.children.items[cell.row .. cell.row + cell.rows]) |row| span_height += row.height;
            const cell_box = cell.box.?;
            const spare = @max(0, span_height - cell_box.height);
            const offset = switch (cell_box.style.vertical_alignment) {
                .top => 0,
                .middle => spare / 2,
                .bottom => spare,
            };
            for (cell_box.children.items) |text_box| text_box.y += offset;
            cell_box.height = span_height;
            if (cell.rows > 1) {
                if (span_height > self.page.height - self.page.margin.vertical()) return error.TableSpanTooTall;
                box.children.items[cell.row].pagination_height = @max(box.children.items[cell.row].pagination_height, span_height);
            }
        }
        const span_ends = try self.arena.allocator().alloc(usize, rows.items.len);
        for (span_ends, 0..) |*end, index| end.* = index + 1;
        for (cells.items) |cell| span_ends[cell.row] = @max(span_ends[cell.row], cell.row + cell.rows);
        var header_height: f64 = 0;
        for (box.children.items) |row| {
            if (!row.header) break;
            header_height += row.height;
        }
        var group: usize = 0;
        while (group < span_ends.len) {
            var end = span_ends[group];
            var index = group;
            while (index < end) : (index += 1) end = @max(end, span_ends[index]);
            if (end > group + 1) {
                var height: f64 = 0;
                for (box.children.items[group..end]) |row| height += row.height;
                const reserved = if (box.children.items[group].header) 0 else header_height;
                if (height + reserved > self.page.height - self.page.margin.vertical()) return error.TableSpanTooTall;
                box.children.items[group].pagination_height = height;
            }
            group = end;
        }
        box.height = y;
    }

    fn rowStyle(self: *Renderer, row: *c.xmlNode, table: *c.xmlNode, parent: Style) !Style {
        const group: ?*c.xmlNode = row.parent;
        return self.styleFor(row, if (group != table and group != null)
            try self.styleFor(group.?, parent)
        else
            parent);
    }

    fn renderDocument(self: *Renderer, doc: *c.xmlDoc) !void {
        self.applyPageOptions();
        try validatePage(self.page);
        std.mem.sort(Rule, self.rules.items, {}, ruleLessThan);
        const root = c.xmlDocGetRootElement(doc) orelse return error.EmptyHtmlDocument;
        const body = findTag(root, "body") orelse root;
        const base_style: Style = .{
            .font_family = if (self.settings.font_family) |family| firstFont(std.mem.span(family)) else "serif",
            .font_size = self.settings.font_size_pt,
            .line_height = self.settings.line_height,
            .color = rgbaColor(self.settings.text_color),
        };
        try validateStyle(base_style);
        var box = try self.layoutNode(body, base_style, self.page.width - self.page.margin.horizontal(), null);
        if (self.needs_page_count) {
            var stable = false;
            for (0..4) |_| {
                const expected_pages = self.total_pages;
                try self.countPages(box, self.page.margin.left + box.style.margin.left, self.page.margin.top + box.style.margin.top);
                if (self.total_pages == expected_pages) {
                    stable = true;
                    break;
                }
                self.fixed_boxes.clearRetainingCapacity();
                self.boxes = 0;
                box = try self.layoutNode(body, base_style, self.page.width - self.page.margin.horizontal(), null);
            }
            if (!stable) return error.UnstablePagination;
        }
        c.cairo_pdf_surface_set_size(self.surface, self.page.width, self.page.height);
        self.paintPageBackground();
        try self.paintBox(box, self.page.margin.left + box.style.margin.left, self.page.margin.top + box.style.margin.top, false);
    }

    fn countPages(self: *Renderer, box: *Box, x: f64, y: f64) !void {
        // Reuse the exact pagination path without emitting pages into the PDF.
        const surface = c.cairo_image_surface_create(c.CAIRO_FORMAT_ARGB32, 1, 1) orelse return error.CairoSurfaceCreationFailed;
        defer c.cairo_surface_destroy(surface);
        if (c.cairo_surface_status(surface) != c.CAIRO_STATUS_SUCCESS) return error.CairoSurfaceCreationFailed;
        const context = c.cairo_create(surface) orelse return error.CairoContextCreationFailed;
        defer c.cairo_destroy(context);
        if (c.cairo_status(context) != c.CAIRO_STATUS_SUCCESS) return error.CairoContextCreationFailed;
        const pdf_context = self.context;
        self.context = context;
        self.counting_pages = true;
        defer {
            self.context = pdf_context;
            self.page_offset = 0;
            self.page_has_content = false;
            self.pending_page_break = false;
            self.diagnostics.pages = 1;
            self.counting_pages = false;
        }
        try self.paintBox(box, x, y, false);
        try self.paintFixedBoxes(true);
        if (c.cairo_status(context) != c.CAIRO_STATUS_SUCCESS) return error.PdfRenderingFailed;
        self.total_pages = self.diagnostics.pages;
    }

    fn applyPageOptions(self: *Renderer) void {
        const landscape = self.page.width > self.page.height;
        const dimensions: [2]f64 = switch (self.settings.paper) {
            .auto => .{ self.page.width, self.page.height },
            .a4 => .{ 595.28, 841.89 },
            .a5 => .{ 419.53, 595.28 },
            .letter => .{ 612, 792 },
            .legal => .{ 612, 1008 },
            .custom => .{ self.settings.page_width_mm * 72 / 25.4, self.settings.page_height_mm * 72 / 25.4 },
            else => unreachable,
        };
        self.page.width = dimensions[0];
        self.page.height = dimensions[1];
        const swap = switch (self.settings.orientation) {
            .auto => self.settings.paper != .auto and self.settings.paper != .custom and landscape,
            .portrait => self.page.width > self.page.height,
            .landscape => self.page.width < self.page.height,
            else => unreachable,
        };
        if (swap) std.mem.swap(f64, &self.page.width, &self.page.height);
        const margins = [_]struct { value: f64, target: *f64 }{
            .{ .value = self.settings.margin_top_mm, .target = &self.page.margin.top },
            .{ .value = self.settings.margin_right_mm, .target = &self.page.margin.right },
            .{ .value = self.settings.margin_bottom_mm, .target = &self.page.margin.bottom },
            .{ .value = self.settings.margin_left_mm, .target = &self.page.margin.left },
        };
        for (margins) |margin| {
            if (margin.value >= 0) margin.target.* = margin.value * 72 / 25.4;
        }
    }

    fn paintPageBackground(self: *Renderer) void {
        if (self.settings.page_background[3] == 0) return;
        c.cairo_save(self.context);
        defer c.cairo_restore(self.context);
        setColor(self.context, rgbaColor(self.settings.page_background));
        c.cairo_paint(self.context);
    }

    fn paintFixedBoxes(self: *Renderer, last_page: bool) !void {
        if (self.fixed_boxes.items.len == 0) return;
        const offset = self.page_offset;
        const had_content = self.page_has_content;
        self.page_offset = 0;
        self.painting_fixed = true;
        c.cairo_save(self.context);
        defer {
            c.cairo_restore(self.context);
            self.page_offset = offset;
            self.page_has_content = had_content;
            self.painting_fixed = false;
        }
        const width = self.page.width - self.page.margin.horizontal();
        const height = self.page.height - self.page.margin.vertical();
        for (self.fixed_boxes.items) |box| {
            if (box.page_visibility == .first and self.diagnostics.pages != 1) continue;
            if (box.page_visibility == .last and !last_page) continue;
            if (box.page_template != null and !self.counting_pages) {
                try self.paintPageTemplate(box, 0, 0, true);
                continue;
            }
            const x = self.page.margin.left + (if (box.style.left) |left| left.resolve(width) else 0) + box.style.margin.left;
            const y = if (box.style.top) |top|
                self.page.margin.top + top.resolve(height) + box.style.margin.top
            else
                self.page.height - self.page.margin.bottom - box.style.bottom.?.resolve(height) - box.height - box.style.margin.bottom;
            try self.paintBox(box, x, y, false);
        }
    }

    fn paintPageTemplate(self: *Renderer, original: *Box, x: f64, document_y: f64, fixed_position: bool) !void {
        const source = original.page_template.?;
        var template: Renderer = .{
            .arena = std.heap.ArenaAllocator.init(allocator),
            .surface = self.surface,
            .context = self.context,
            .font_map = self.font_map,
            .settings = self.settings,
            .page = self.page,
            .rules = self.rules,
            .images = self.images,
            .policy = self.policy,
            .total_pages = self.total_pages,
            .diagnostics = .{ .pages = self.diagnostics.pages },
            .refreshing_page_template = true,
        };
        defer {
            // Keep document caches; page layouts are short-lived.
            self.images = template.images;
            self.font_map = template.font_map;
            for (template.layouts.items) |layout| c.g_object_unref(@ptrCast(layout));
            template.arena.deinit();
        }
        const box = try template.layoutNode(source.node, source.parent, source.available, source.forced_width);
        const width = self.page.width - self.page.margin.horizontal();
        const height = self.page.height - self.page.margin.vertical();
        const page_x = if (fixed_position)
            self.page.margin.left + (if (box.style.left) |left| left.resolve(width) else 0) + box.style.margin.left
        else
            x;
        const page_y = if (!fixed_position)
            document_y
        else if (box.style.top) |top|
            self.page.margin.top + top.resolve(height) + box.style.margin.top
        else
            self.page.height - self.page.margin.bottom - box.style.bottom.?.resolve(height) - box.height - box.style.margin.bottom;
        try self.paintBox(box, page_x, page_y, false);
        if (template.paint_error) |err| return err;
    }

    fn nextPageAt(self: *Renderer, document_y: f64) !void {
        if (self.page_has_content) {
            if (self.policy) |policy| {
                if (self.diagnostics.pages >= policy.max_pages) return error.ResourceLimit;
            }
            try self.paintFixedBoxes(false);
            c.cairo_show_page(self.context);
            self.diagnostics.pages += 1;
            self.paintPageBackground();
        }
        self.page_has_content = false;
        self.pending_page_break = false;
        self.page_offset = document_y - self.page.margin.top;
    }

    fn paintBox(self: *Renderer, box: *Box, x: f64, document_y: f64, paginate: bool) anyerror!void {
        if (box.style.display == .none) return;
        const bottom = self.page.height - self.page.margin.bottom;
        if (!self.painting_fixed and (self.pending_page_break or box.style.page_break_before)) {
            if (self.page_has_content) try self.nextPageAt(document_y);
            self.pending_page_break = false;
        }
        if (!self.painting_fixed and paginate and box.kind != .table and box.height <= bottom - self.page.margin.top and
            document_y - self.page_offset + box.height > bottom)
        {
            try self.nextPageAt(document_y);
        }
        if (box.page_template != null and !self.counting_pages) {
            try self.paintPageTemplate(box, x, document_y, false);
            return;
        }
        const y = document_y - self.page_offset;
        if (self.painting_fixed and
            (x < 0 or x + box.width > self.page.width or y < 0 or y + box.height > self.page.height or
                (y < bottom and y + box.height > self.page.margin.top)))
            return error.InvalidCssGeometry;
        if (self.settings.print_backgrounds != 0) {
            if (box.style.gradient) |gradient| {
                const radians = gradient.angle * std.math.pi / 180;
                const dx = @sin(radians);
                const dy = -@cos(radians);
                const length = @abs(box.width * dx) + @abs(box.height * dy);
                const pattern = c.cairo_pattern_create_linear(x + box.width / 2 - dx * length / 2, y + box.height / 2 - dy * length / 2, x + box.width / 2 + dx * length / 2, y + box.height / 2 + dy * length / 2) orelse return error.PdfRenderingFailed;
                defer c.cairo_pattern_destroy(pattern);
                for (gradient.colors[0..gradient.count], 0..) |color, index| c.cairo_pattern_add_color_stop_rgba(pattern, @as(f64, @floatFromInt(index)) / @as(f64, @floatFromInt(gradient.count - 1)), color.red, color.green, color.blue, color.alpha);
                if (c.cairo_pattern_status(pattern) != c.CAIRO_STATUS_SUCCESS) return error.PdfRenderingFailed;
                c.cairo_set_source(self.context, pattern);
                roundedRectangle(self.context, x, y, box.width, box.height, box.style.radius);
                c.cairo_fill(self.context);
            } else if (box.style.background) |color| {
                setColor(self.context, color);
                roundedRectangle(self.context, x, y, box.width, box.height, box.style.radius);
                c.cairo_fill(self.context);
            }
        }
        if (box.marker) |marker| {
            c.cairo_move_to(self.context, x - 30, y);
            c.pango_cairo_show_layout(self.context, marker);
            self.page_has_content = true;
        }
        if (box.image) |image| {
            try drawPlacedImage(self, image, self.context, x, y);
            if (image.width > 0 and image.height > 0) self.page_has_content = true;
        } else if (box.layout) |layout| {
            const size = layoutSize(layout);
            const offset = if (box.style.nowrap and box.style.alignment == .right)
                @max(0, box.width - size.width)
            else if (box.style.nowrap and box.style.alignment == .center)
                @max(0, (box.width - size.width) / 2)
            else
                0;
            const iter = c.pango_layout_get_iter(layout) orelse return error.PangoLayoutIterationFailed;
            defer c.pango_layout_iter_free(iter);
            while (true) {
                var logical: c.PangoRectangle = undefined;
                c.pango_layout_iter_get_line_extents(iter, null, &logical);
                const line_y = document_y + @as(f64, @floatFromInt(logical.y)) / pango_scale;
                const line_height = @as(f64, @floatFromInt(logical.height)) / pango_scale;
                if (!self.painting_fixed and line_y - self.page_offset + line_height > bottom) try self.nextPageAt(line_y);
                const baseline = @as(f64, @floatFromInt(c.pango_layout_iter_get_baseline(iter))) / pango_scale;
                const line = c.pango_layout_iter_get_line_readonly(iter) orelse return error.PangoLayoutIterationFailed;
                c.cairo_move_to(self.context, x + offset + @as(f64, @floatFromInt(logical.x)) / pango_scale, document_y - self.page_offset + baseline);
                c.pango_cairo_show_layout_line(self.context, line);
                if (self.paint_error) |err| return err;
                if (c.pango_layout_line_get_length(line) > 0) self.page_has_content = true;
                if (c.pango_layout_iter_next_line(iter) == 0) break;
            }
        } else if (box.kind == .table) {
            if (box.caption) |caption| try self.paintBox(caption, x + caption.x, document_y + caption.y, true);
            for (box.children.items) |row| {
                const row_y = document_y + row.y;
                if (!self.painting_fixed and row_y - self.page_offset + @max(row.height, row.pagination_height) > bottom) {
                    try self.nextPageAt(row_y);
                    for (box.children.items) |header| {
                        if (!header.header or header == row) break;
                        try self.paintBox(header, x + header.x, row_y, false);
                        self.page_offset -= header.height;
                    }
                }
                try self.paintBox(row, x + row.x, row_y, false);
            }
        } else {
            for (box.children.items) |child| {
                try self.paintBox(child, x + child.x, document_y + child.y, box.kind != .row);
            }
        }
        self.paintBorders(box, x, document_y - self.page_offset);
        if (self.settings.print_backgrounds != 0 and (box.style.background != null or box.style.gradient != null) and box.height > 0) self.page_has_content = true;
        if (!self.painting_fixed and box.style.page_break_after) self.pending_page_break = true;
    }

    fn paintBorders(self: *Renderer, box: *Box, x: f64, y: f64) void {
        const border = box.style.border.top;
        if (box.style.radius > 0 and border.width > 0 and
            std.meta.eql(border, box.style.border.bottom) and
            std.meta.eql(border, box.style.border.left) and
            std.meta.eql(border, box.style.border.right))
        {
            self.page_has_content = true;
            setColor(self.context, border.color);
            c.cairo_set_line_width(self.context, border.width / @as(f64, if (border.double) 3 else 1));
            const count: usize = if (border.double) 2 else 1;
            for (0..count) |index| {
                const inset = border.width * if (border.double)
                    (@as(f64, @floatFromInt(index)) * 2 / 3 + 1.0 / 6.0)
                else
                    0.5;
                roundedRectangle(self.context, x + inset, y + inset, @max(0, box.width - 2 * inset), @max(0, box.height - 2 * inset), @max(0, box.style.radius - inset));
                c.cairo_stroke(self.context);
            }
            return;
        }
        self.paintBorder(box.style.border.top, x, y, x + box.width, y, 1);
        self.paintBorder(box.style.border.bottom, x, y + box.height, x + box.width, y + box.height, -1);
        self.paintBorder(box.style.border.left, x, y, x, y + box.height, 1);
        self.paintBorder(box.style.border.right, x + box.width, y, x + box.width, y + box.height, -1);
    }

    fn paintBorder(self: *Renderer, border: Border, x1: f64, y1: f64, x2: f64, y2: f64, direction: f64) void {
        if (border.width <= 0) return;
        self.page_has_content = true;
        setColor(self.context, border.color);
        const count: usize = if (border.double) 2 else 1;
        c.cairo_set_line_width(self.context, border.width / @as(f64, if (border.double) 3 else 1));
        for (0..count) |index| {
            const offset = direction * border.width * if (border.double)
                (@as(f64, @floatFromInt(index)) * 2 / 3 + 1.0 / 6.0)
            else
                0.5;
            const dx = if (x1 == x2) offset else 0;
            const dy = if (y1 == y2) offset else 0;
            c.cairo_move_to(self.context, x1 + dx, y1 + dy);
            c.cairo_line_to(self.context, x2 + dx, y2 + dy);
            c.cairo_stroke(self.context);
        }
    }
};

pub fn renderFileToPdf(input_uri: [*:0]const u8, options: stencil.Options, output_path: [*:0]const u8) !void {
    _ = try renderFileToPdfWithPolicy(input_uri, options, output_path, null);
}

pub const Diagnostics = struct {
    pages: usize = 1,
    unsupported_css: usize = 0,
    missing_glyphs: usize = 0,
    details: [4096]u8 = @splat(0),
    details_len: usize = 0,
};

pub fn renderFileToPdfWithPolicy(input_uri: [*:0]const u8, options: stencil.Options, output_path: [*:0]const u8, policy: ?maestro.Policy) !Diagnostics {
    try options.validate();
    var glib_error: ?*c.GError = null;
    var hostname: [*c]u8 = null;
    defer c.g_free(hostname);
    const path = c.g_filename_from_uri(input_uri, &hostname, &glib_error) orelse {
        if (glib_error) |err| {
            defer c.g_error_free(err);
            std.log.warn("zhtml2pdf-fast: unable to decode file URI: {s}", .{cString(err.message)});
        }
        return error.InvalidFileUri;
    };
    defer c.g_free(path);
    if (hostname != null and cString(hostname).len > 0 and !std.ascii.eqlIgnoreCase(cString(hostname), "localhost")) return error.NonLocalFileUri;
    const html = try file_io.readFileAlloc(allocator, cString(path), options.max_input_bytes);
    defer allocator.free(html);
    const doc = c.htmlReadMemory(html.ptr, @intCast(html.len), input_uri, if (policy != null) "UTF-8" else null, c.HTML_PARSE_NONET | c.HTML_PARSE_NOERROR | c.HTML_PARSE_NOWARNING | c.HTML_PARSE_RECOVER) orelse return error.HtmlParseFailed;
    defer c.xmlFreeDoc(doc);
    const typed_doc: *c.xmlDoc = @ptrCast(doc);
    if (policy) |limits| try checkDocument(typed_doc.children, limits);
    var renderer = try Renderer.init(output_path, options);
    defer renderer.deinit();
    renderer.policy = policy;
    renderer.images = try image_io.Images.init(renderer.arena.allocator(), input_uri, cString(path), options.imageLimits());
    try renderer.setMetadata(typed_doc);
    try renderer.collectStyles(typed_doc.children);
    if (options.css_override) |css| try renderer.addStylesheet(std.mem.span(css));
    try renderer.renderDocument(typed_doc);
    try renderer.finish();
    return renderer.diagnostics;
}

fn checkDocument(nodes: ?*c.xmlNode, policy: maestro.Policy) !void {
    var stack: [257]?*c.xmlNode = @splat(null);
    stack[0] = nodes;
    var depth: usize = 0;
    var count: usize = 0;
    while (true) {
        if (stack[depth]) |node| {
            count += 1;
            if (count > policy.max_nodes or depth > policy.max_depth) return error.ResourceLimit;
            stack[depth] = node.next;
            if (node.children != null) {
                if (depth >= policy.max_depth) return error.ResourceLimit;
                depth += 1;
                stack[depth] = node.children;
            }
        } else {
            if (depth == 0) break;
            depth -= 1;
        }
    }
}

fn supportedSelector(selector: []const u8) bool {
    if (std.mem.indexOfAny(u8, selector, "+~") != null or std.mem.indexOf(u8, selector, "::") != null) return false;
    var cursor: usize = 0;
    while (std.mem.indexOfScalarPos(u8, selector, cursor, ':')) |start| {
        const tail = selector[start + 1 ..];
        var found = false;
        inline for (.{ "first-child", "last-child", "nth-child(" }) |name| {
            if (std.mem.startsWith(u8, tail, name)) found = true;
        }
        if (!found) return false;
        cursor = start + 1;
    }
    return true;
}

fn supportedDeclaration(pair: Declaration, page: bool) bool {
    const name = pair.name;
    const value = pair.value;
    if (page) {
        inline for (.{ "size", "margin", "margin-top", "margin-right", "margin-bottom", "margin-left" }) |property| {
            if (std.mem.eql(u8, name, property)) return true;
        }
        return false;
    }
    const keywords = .{
        .{ "position", "static", "fixed" },                                  .{ "display", "block", "inline", "none", "flex", "grid" },
        .{ "float", "none", "right" },                                       .{ "justify-content", "normal", "start", "flex-start", "space-between" },
        .{ "white-space", "normal", "nowrap", "pre", "pre-wrap" },           .{ "text-transform", "none", "uppercase" },
        .{ "text-align", "left", "right", "center", "start", "end" },        .{ "box-sizing", "content-box", "border-box" },
        .{ "object-fit", "fill", "contain", "cover", "none", "scale-down" }, .{ "vertical-align", "top", "middle", "bottom" },
        .{ "border-collapse", "collapse", "separate" },                      .{ "direction", "ltr", "rtl" },
        .{ "font-style", "normal", "italic" },
    };
    inline for (keywords) |entry| {
        if (std.mem.eql(u8, name, entry[0])) {
            inline for (entry, 0..) |keyword, index| {
                if (index != 0 and std.mem.eql(u8, value, keyword)) return true;
            }
            return false;
        }
    }
    if (std.mem.eql(u8, name, "background") or std.mem.eql(u8, name, "background-color"))
        return parseColor(value) != null or parseGradient(value) != null;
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
        "font",            "font-size",            "font-family", "font-weight",   "font-style",        "line-height",      "letter-spacing", "direction",
        "text-decoration", "text-decoration-line", "color",       "border-radius", "margin",            "margin-top",       "margin-right",   "margin-bottom",
        "margin-left",     "padding",              "padding-top", "padding-right", "padding-bottom",    "padding-left",     "border",         "border-top",
        "border-right",    "border-bottom",        "border-left", "width",         "height",            "min-width",        "max-width",      "min-height",
        "top",             "bottom",               "left",        "gap",           "page-break-before", "page-break-after", "break-before",   "break-after",
    }) |property| {
        if (std.mem.eql(u8, name, property)) return true;
    }
    return false;
}

fn rgbaColor(value: [4]f64) Color {
    return .{ .red = value[0], .green = value[1], .blue = value[2], .alpha = value[3] };
}

fn layoutSize(layout: *c.PangoLayout) struct { width: f64, height: f64 } {
    var logical: c.PangoRectangle = undefined;
    c.pango_layout_get_extents(layout, null, &logical);
    return .{
        .width = @as(f64, @floatFromInt(logical.width)) / pango_scale,
        .height = @as(f64, @floatFromInt(logical.height)) / pango_scale,
    };
}

fn ruleLessThan(_: void, a: Rule, b: Rule) bool {
    return if (a.specificity == b.specificity) a.order < b.order else a.specificity < b.specificity;
}

fn collectRows(arena: std.mem.Allocator, nodes: ?*c.xmlNode, rows: *std.ArrayList(*c.xmlNode)) anyerror!void {
    var current = nodes;
    while (current) |node| : (current = node.next) {
        if (tagEquals(node, "tr")) {
            try rows.append(arena, node);
        } else if (!tagEquals(node, "table") and node.children != null) {
            try collectRows(arena, node.children, rows);
        }
    }
}

fn isCell(node: *c.xmlNode) bool {
    return tagEquals(node, "td") or tagEquals(node, "th");
}

fn findTag(node: *c.xmlNode, tag: []const u8) ?*c.xmlNode {
    if (tagEquals(node, tag)) return node;
    var child: ?*c.xmlNode = node.children;
    while (child) |item| : (child = item.next) {
        if (findTag(item, tag)) |found| return found;
    }
    return null;
}

fn isInlineTag(tag: []const u8) bool {
    inline for (.{ "a", "span", "strong", "b", "em", "i", "br", "small", "label", "code", "kbd", "samp", "sub", "sup", "u", "s", "del", "abbr", "cite", "time", "img", "svg" }) |name| {
        if (std.mem.eql(u8, tag, name)) return true;
    }
    return false;
}

fn isHiddenTag(tag: []const u8) bool {
    inline for (.{ "style", "script", "head", "meta", "title", "link" }) |name| {
        if (std.mem.eql(u8, tag, name)) return true;
    }
    return false;
}

fn tagEquals(node: ?*c.xmlNode, tag: []const u8) bool {
    const value = node orelse return false;
    return value.type == c.XML_ELEMENT_NODE and std.mem.eql(u8, nodeTag(value), tag);
}

fn hasClass(node: *c.xmlNode, expected: []const u8) bool {
    const raw = c.xmlGetProp(node, "class") orelse return false;
    defer freeXMLMemory(raw);
    var classes = std.mem.tokenizeAny(u8, cString(raw), " \t\r\n");
    while (classes.next()) |class| {
        if (std.mem.eql(u8, class, expected)) return true;
    }
    return false;
}

fn pageCounterKind(node: *c.xmlNode) ?PageCounterKind {
    const kind: PageCounterKind = if (hasClass(node, "page-count"))
        .total
    else if (hasClass(node, "page-number"))
        .current
    else
        return null;
    var ancestor: ?*c.xmlNode = node;
    while (ancestor) |item| : (ancestor = item.parent) {
        if (tagEquals(item, "header") or tagEquals(item, "footer")) return kind;
    }
    return null;
}

fn nodeTag(node: *c.xmlNode) []const u8 {
    return if (node.name != null) cString(node.name) else "";
}

fn selectorSpecificity(selector: []const u8) usize {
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

fn selectorMatches(node: *c.xmlNode, text: []const u8) bool {
    const selector = trim(text);
    var start: usize = 0;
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
        } else if (depth == 0 and (std.ascii.isWhitespace(byte) or byte == '>')) {
            start = index + 1;
        }
    }
    if (!simpleSelectorMatches(node, selector[start..])) return false;
    const prefix = trim(selector[0..start]);
    if (prefix.len == 0) return true;
    if (prefix[prefix.len - 1] == '>') {
        const parent = node.parent orelse return false;
        return selectorMatches(parent, prefix[0 .. prefix.len - 1]);
    }
    var parent: ?*c.xmlNode = node.parent;
    while (parent) |value| : (parent = value.parent) {
        if (value.type == c.XML_ELEMENT_NODE and selectorMatches(value, prefix)) return true;
    }
    return false;
}

fn simpleSelectorMatches(node: *c.xmlNode, selector: []const u8) bool {
    if (selector.len == 0 or node.type != c.XML_ELEMENT_NODE) return false;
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
            const raw = c.xmlGetProp(node, key) orelse return false;
            defer freeXMLMemory(raw);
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
            if (std.mem.startsWith(u8, pseudo, "nth-child(")) {
                const end = std.mem.indexOfScalarPos(u8, selector, start, ')') orelse return false;
                if (!nthMatches(elementIndex(node, false), selector[start + "nth-child(".len .. end])) return false;
                index = end + 1;
            } else {
                while (index < selector.len and (std.ascii.isAlphabetic(selector[index]) or selector[index] == '-')) : (index += 1) {}
                const name = selector[start..index];
                if (std.mem.eql(u8, name, "first-child")) {
                    if (elementIndex(node, false) != 1) return false;
                } else if (std.mem.eql(u8, name, "last-child")) {
                    if (elementIndex(node, true) != 1) return false;
                } else return false;
            }
            continue;
        }
        while (index < selector.len and selector[index] != '.' and selector[index] != '#' and selector[index] != ':' and selector[index] != '[') : (index += 1) {}
        const name = selector[start..index];
        if (kind == '.') {
            const value = c.xmlGetProp(node, "class") orelse return false;
            defer freeXMLMemory(value);
            var classes = std.mem.tokenizeAny(u8, cString(value), " \t\r\n");
            var matched = false;
            while (classes.next()) |item| {
                if (std.mem.eql(u8, item, name)) matched = true;
            }

            if (!matched) return false;
        } else if (kind == '#') {
            const value = c.xmlGetProp(node, "id") orelse return false;
            defer freeXMLMemory(value);
            if (!std.mem.eql(u8, cString(value), name)) return false;
        } else return false;
    }
    return true;
}

fn elementIndex(node: *c.xmlNode, from_end: bool) i64 {
    var position: i64 = 1;
    var sibling: ?*c.xmlNode = if (from_end) node.next else node.prev;
    while (sibling) |item| : (sibling = if (from_end) item.next else item.prev) {
        if (item.type == c.XML_ELEMENT_NODE) position += 1;
    }
    return position;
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

const Declaration = struct { name: []const u8, value: []const u8, important: bool = false };

fn splitDeclaration(text: []const u8) ?Declaration {
    const colon = std.mem.indexOfScalar(u8, text, ':') orelse return null;
    var value = trim(text[colon + 1 ..]);
    const important = value.len >= "!important".len and std.ascii.eqlIgnoreCase(value[value.len - "!important".len ..], "!important");
    if (important) value = trim(value[0 .. value.len - "!important".len]);
    return .{ .name = trim(text[0..colon]), .value = value, .important = important };
}

fn applyPageDeclarations(page: *Page, declarations: []const u8) void {
    var parsed = std.mem.splitScalar(u8, declarations, ';');
    while (parsed.next()) |item| {
        const pair = splitDeclaration(item) orelse continue;
        if (std.mem.eql(u8, pair.name, "size")) {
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

fn applyDeclarations(style: *Style, declarations: []const u8, parent_font_size: f64, important: bool) void {
    var parsed = std.mem.splitScalar(u8, declarations, ';');
    while (parsed.next()) |item| {
        const pair = splitDeclaration(item) orelse continue;
        if (pair.important != important) continue;
        const name = pair.name;
        const value = pair.value;
        if (std.mem.eql(u8, name, "font-size")) {
            if (parseLength(value, parent_font_size)) |size| {
                const points = size.resolve(parent_font_size);
                if (points >= 0) style.font_size = @max(0.1, points);
            }
        } else if (std.mem.eql(u8, name, "font-family")) {
            style.font_family = firstFont(value);
        } else if (std.mem.eql(u8, name, "font")) {
            applyFontShorthand(style, value, parent_font_size);
        } else if (std.mem.eql(u8, name, "font-weight")) {
            style.bold = std.mem.eql(u8, value, "bold") or (std.fmt.parseInt(u16, value, 10) catch 400) >= 600;
        } else if (std.mem.eql(u8, name, "font-style")) {
            style.italic = std.mem.eql(u8, value, "italic");
        } else if (std.mem.eql(u8, name, "line-height")) {
            applyLineHeight(style, value);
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
        } else if (std.mem.eql(u8, name, "background") or std.mem.eql(u8, name, "background-color")) {
            style.gradient = parseGradient(value);
            style.background = if (style.gradient == null) parseColor(value) else null;
        } else if (std.mem.eql(u8, name, "border-radius")) {
            if (parseLength(value, style.font_size)) |radius| style.radius = @max(0, radius.value);
        } else if (std.mem.eql(u8, name, "text-align")) {
            style.alignment = if (std.mem.eql(u8, value, "right")) .right else if (std.mem.eql(u8, value, "center")) .center else if (std.mem.eql(u8, value, "start")) .start else if (std.mem.eql(u8, value, "end")) .end else .left;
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
            style.fixed = std.mem.eql(u8, value, "fixed");
        } else if (std.mem.eql(u8, name, "top")) {
            style.top = parseLength(value, style.font_size);
        } else if (std.mem.eql(u8, name, "bottom")) {
            style.bottom = parseLength(value, style.font_size);
        } else if (std.mem.eql(u8, name, "left")) {
            style.left = parseLength(value, style.font_size);
        } else if (std.mem.eql(u8, name, "border-collapse")) {
            style.border_collapse = std.mem.eql(u8, value, "collapse");
        } else if (std.mem.eql(u8, name, "display")) {
            style.display = if (std.mem.eql(u8, value, "flex")) .flex else if (std.mem.eql(u8, value, "grid")) .grid else if (std.mem.eql(u8, value, "none")) .none else if (std.mem.eql(u8, value, "inline")) .inline_flow else .block;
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
            style.float_right = std.mem.eql(u8, value, "right");
        } else if (std.mem.eql(u8, name, "page-break-before") or std.mem.eql(u8, name, "break-before")) {
            style.page_break_before = std.mem.eql(u8, value, "always") or std.mem.eql(u8, value, "page");
        } else if (std.mem.eql(u8, name, "page-break-after") or std.mem.eql(u8, name, "break-after")) {
            style.page_break_after = std.mem.eql(u8, value, "always") or std.mem.eql(u8, value, "page");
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
            candidate.font_family = firstFont(remainder);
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

fn firstFont(list: []const u8) []const u8 {
    const comma = std.mem.indexOfScalar(u8, list, ',') orelse list.len;
    const name = std.mem.trim(u8, list[0..comma], " \t\r\n\"'");
    return if (name.len == 0) "serif" else name;
}

fn parseLength(text: []const u8, font_size: f64) ?Length {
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

fn pangoUnits(points: f64) !c_int {
    const units = points * pango_scale;
    if (!std.math.isFinite(units) or @abs(units) > @as(f64, @floatFromInt(std.math.maxInt(c_int)))) return error.InvalidCssGeometry;
    return @intFromFloat(units);
}

fn validateStyle(style: Style) !void {
    _ = try pangoUnits(style.font_size);
    _ = try pangoUnits(style.line_height_points orelse style.font_size * style.line_height);
    _ = try pangoUnits(style.letter_spacing);
    _ = try pangoUnits(style.gap);
    _ = try pangoUnits(style.rise);
    _ = try pangoUnits(style.radius);
    for ([_]?Length{ style.width, style.height, style.min_width, style.max_width, style.min_height }) |length| {
        if (length) |value| _ = try pangoUnits(value.value);
    }
    for ([_]f64{
        style.margin.top,       style.margin.right,       style.margin.bottom,       style.margin.left,
        style.padding.top,      style.padding.right,      style.padding.bottom,      style.padding.left,
        style.border.top.width, style.border.right.width, style.border.bottom.width, style.border.left.width,
    }) |points| _ = try pangoUnits(points);
}

fn validatePage(page: Page) !void {
    _ = try pangoUnits(page.width);
    _ = try pangoUnits(page.height);
    for ([_]f64{ page.margin.top, page.margin.right, page.margin.bottom, page.margin.left }) |margin| {
        _ = try pangoUnits(margin);
        if (margin < 0) return error.InvalidPageGeometry;
    }
    if (page.width - page.margin.horizontal() < 1 or page.height - page.margin.vertical() < 1) return error.InvalidPageGeometry;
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

fn trim(text: []const u8) []const u8 {
    return std.mem.trim(u8, text, " \t\r\n");
}

fn setColor(context: *c.cairo_t, color: Color) void {
    c.cairo_set_source_rgba(context, color.red, color.green, color.blue, color.alpha);
}

fn cssBlockEnd(css: []const u8, open: usize) ?usize {
    var depth: usize = 1;
    var quote: u8 = 0;
    var index = open + 1;
    while (index < css.len) : (index += 1) {
        const byte = css[index];
        if (byte == '\\') {
            index += 1;
        } else if (quote != 0) {
            if (byte == quote) quote = 0;
        } else if (byte == '"' or byte == '\'') {
            quote = byte;
        } else if (byte == '{') {
            depth += 1;
        } else if (byte == '}') {
            depth -= 1;
            if (depth == 0) return index;
        }
    }
    return null;
}

fn parseGradient(value: []const u8) ?Gradient {
    if (!std.mem.startsWith(u8, value, "linear-gradient(") or !std.mem.endsWith(u8, value, ")")) return null;
    var result: Gradient = .{};
    const contents = value["linear-gradient(".len .. value.len - 1];
    var start: usize = 0;
    var depth: usize = 0;
    for (contents, 0..) |byte, index| {
        if (byte == '(') depth += 1;
        if (byte == ')' and depth > 0) depth -= 1;
        if ((byte == ',' and depth == 0) or index == contents.len - 1) {
            const part = trim(contents[start..if (index == contents.len - 1) index + 1 else index]);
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
            start = index + 1;
        }
    }
    return if (result.count >= 2) result else null;
}

fn roundedRectangle(cr: *c.cairo_t, x: f64, y: f64, width: f64, height: f64, radius: f64) void {
    const r = @min(radius, @max(0, @min(width, height) / 2));
    if (r == 0) return c.cairo_rectangle(cr, x, y, width, height);
    c.cairo_new_sub_path(cr);
    c.cairo_arc(cr, x + width - r, y + r, r, -std.math.pi / 2.0, 0);
    c.cairo_arc(cr, x + width - r, y + height - r, r, 0, std.math.pi / 2.0);
    c.cairo_arc(cr, x + r, y + height - r, r, std.math.pi / 2.0, std.math.pi);
    c.cairo_arc(cr, x + r, y + r, r, std.math.pi, std.math.pi * 1.5);
    c.cairo_close_path(cr);
}

fn drawPlacedImage(renderer: *Renderer, image: *PlacedImage, cr: *c.cairo_t, x: f64, y: f64) !void {
    var previous_font_map: ?*c.PangoFontMap = null;
    if (image.source.svg != null) {
        const font_map = try renderer.getFontMap();
        previous_font_map = c.pango_cairo_font_map_get_default() orelse return error.PangoFontMapCreationFailed;
        _ = c.g_object_ref(previous_font_map.?);
        // librsvg uses the thread-default map for SVG text; keep its fonts document-owned.
        c.pango_cairo_font_map_set_default(@ptrCast(font_map));
    }
    defer if (previous_font_map) |font_map| {
        c.pango_cairo_font_map_set_default(@ptrCast(font_map));
        c.g_object_unref(font_map);
    };
    c.cairo_save(cr);
    defer c.cairo_restore(cr);
    roundedRectangle(cr, x, y, image.width, image.height, image.style.radius);
    c.cairo_clip(cr);
    try image.source.draw(cr, x + image.style.padding.left + image.style.border.left.width, y + image.style.padding.top + image.style.border.top.width, image.width - image.style.padding.horizontal() - image.style.border.horizontal(), image.height - image.style.padding.vertical() - image.style.border.vertical(), image.style.object_fit);
}

fn paintInlineImage(cr: ?*c.cairo_t, attr: ?*c.PangoAttrShape, do_path: c.gboolean, data: ?*anyopaque) callconv(.c) void {
    const renderer: *Renderer = @ptrCast(@alignCast(data));
    const image: *PlacedImage = @ptrCast(@alignCast(attr.?.data));
    var x: f64 = 0;
    var y: f64 = 0;
    c.cairo_get_current_point(cr, &x, &y);
    if (do_path != 0) {
        c.cairo_rectangle(cr, x + image.style.margin.left, y - image.height - image.style.margin.bottom, image.width, image.height);
        return;
    }
    drawPlacedImage(renderer, image, cr.?, x + image.style.margin.left, y - image.height - image.style.margin.bottom) catch |err| {
        renderer.paint_error = err;
    };
}

fn imageAttribute(node: *c.xmlNode, name: [*:0]const u8) ?Length {
    const raw = c.xmlGetProp(node, name) orelse return null;
    defer freeXMLMemory(raw);
    const value = std.fmt.parseFloat(f64, cString(raw)) catch return null;
    if (!std.math.isFinite(value) or value < 0) return null;
    return .{ .value = value * 0.75 };
}

fn tableSpan(node: *c.xmlNode, name: [*:0]const u8, allow_zero: bool) !usize {
    const raw = c.xmlGetProp(node, name) orelse return 1;
    defer freeXMLMemory(raw);
    const value = std.fmt.parseInt(usize, cString(raw), 10) catch return error.InvalidTableSpan;
    if ((!allow_zero and value == 0) or value > 256) return error.InvalidTableSpan;
    return value;
}

fn listIndex(node: *c.xmlNode) i64 {
    var index: i64 = 1;
    const parent_node: ?*c.xmlNode = node.parent;
    if (parent_node) |parent| {
        if (c.xmlGetProp(parent, "start")) |raw| {
            defer freeXMLMemory(raw);
            index = std.fmt.parseInt(i32, cString(raw), 10) catch 1;
        }
        var child: ?*c.xmlNode = parent.children;
        while (child) |item| : (child = item.next) {
            if (!tagEquals(item, "li")) continue;
            if (c.xmlGetProp(item, "value")) |raw| {
                defer freeXMLMemory(raw);
                index = std.fmt.parseInt(i32, cString(raw), 10) catch index;
            }
            if (item == node) return index;
            index += 1;
        }
    }
    return index;
}

fn normalizeSvg(node: *c.xmlNode) anyerror!void {
    inline for (.{
        .{ "lineargradient", "linearGradient" },           .{ "radialgradient", "radialGradient" }, .{ "clippath", "clipPath" }, .{ "textpath", "textPath" },
        .{ "fegaussianblur", "feGaussianBlur" },           .{ "fecolormatrix", "feColorMatrix" },   .{ "feoffset", "feOffset" }, .{ "feblend", "feBlend" },
        .{ "fecomposite", "feComposite" },                 .{ "feflood", "feFlood" },               .{ "femerge", "feMerge" },   .{ "femergenode", "feMergeNode" },
        .{ "fecomponenttransfer", "feComponentTransfer" }, .{ "fefuncr", "feFuncR" },               .{ "fefuncg", "feFuncG" },   .{ "fefuncb", "feFuncB" },
        .{ "fefunca", "feFuncA" },
    }) |names| {
        if (tagEquals(node, names[0])) c.xmlNodeSetName(node, names[1]);
    }
    inline for (.{
        .{ "viewbox", "viewBox" },           .{ "preserveaspectratio", "preserveAspectRatio" }, .{ "gradientunits", "gradientUnits" },       .{ "gradienttransform", "gradientTransform" },
        .{ "patternunits", "patternUnits" }, .{ "patterncontentunits", "patternContentUnits" }, .{ "patterntransform", "patternTransform" }, .{ "markerwidth", "markerWidth" },
        .{ "markerheight", "markerHeight" }, .{ "markerunits", "markerUnits" },                 .{ "refx", "refX" },                         .{ "refy", "refY" },
        .{ "filterunits", "filterUnits" },   .{ "primitiveunits", "primitiveUnits" },           .{ "stddeviation", "stdDeviation" },         .{ "clippathunits", "clipPathUnits" },
        .{ "maskunits", "maskUnits" },       .{ "maskcontentunits", "maskContentUnits" },       .{ "textlength", "textLength" },             .{ "lengthadjust", "lengthAdjust" },
    }) |names| {
        if (c.xmlGetProp(node, names[0])) |raw| {
            defer freeXMLMemory(raw);
            if (c.xmlSetProp(node, names[1], raw) == null) return error.OutOfMemory;
            _ = c.xmlUnsetProp(node, names[0]);
        }
    }
    var child: ?*c.xmlNode = node.children;
    while (child) |item| : (child = item.next) try normalizeSvg(item);
}

fn cString(value: anytype) []const u8 {
    return std.mem.span(@as([*:0]const u8, @ptrCast(value)));
}

fn freeXMLMemory(value: anytype) void {
    if (c.xmlFree) |free| free(@ptrCast(value));
}
