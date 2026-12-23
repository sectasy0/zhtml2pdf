const std = @import("std");
const maestro = @import("../maestro.zig");
const c = @import("c");
const file_io = @import("../file_io.zig");
const barcodes = @import("../barcodes.zig");
const local_stylesheets = @import("local_stylesheets.zig");
const image_io = @import("../images.zig");
const stencil = @import("../stencil.zig");
const style_model = @import("style.zig");
const css_parser = @import("css.zig");
const css_syntax = @import("css_syntax.zig");
const media_query = @import("media.zig");
const selector_engine = @import("selectors.zig");
const dom = @import("dom.zig");

const Color = style_model.Color;
const Gradient = style_model.Gradient;
const BackgroundImage = style_model.BackgroundImage;
const BackgroundRepeat = style_model.BackgroundRepeat;
const BackgroundSize = style_model.BackgroundSize;
const BackgroundPosition = style_model.BackgroundPosition;
const Transform = style_model.Transform;
const Edges = style_model.Edges;
const Border = style_model.Border;
const Borders = style_model.Borders;
const Length = style_model.Length;
const GridTrack = style_model.GridTrack;
const ItemAlignment = style_model.ItemAlignment;
const GridPlacement = style_model.GridPlacement;
const Style = style_model.Style;
const Page = style_model.Page;
const CssDeclarations = css_parser.CssDeclarations;
const splitDeclaration = css_parser.splitDeclaration;
const supportedDeclaration = css_parser.supportedDeclaration;
const applyPageDeclarations = css_parser.applyPageDeclarations;
const applyDeclarations = css_parser.applyDeclarations;
const fontList = css_parser.fontList;
const parseLength = css_parser.parseLength;
const cssBlockEnd = css_parser.cssBlockEnd;
const selectorMatchesPseudo = selector_engine.selectorMatchesPseudo;
const supportedSelector = selector_engine.supportedSelector;
const selectorSpecificity = selector_engine.selectorSpecificity;
const selectorMatches = selector_engine.selectorMatches;
const tagEquals = dom.tagEquals;
const hasClass = dom.hasClass;
const nodeTag = dom.nodeTag;
const cString = dom.cString;
const freeGLibMemory = dom.freeGLibMemory;

const allocator = std.heap.page_allocator;
const pango_scale: f64 = @floatFromInt(c.PANGO_SCALE);
extern "c" fn memfd_create(name: [*:0]const u8, flags: c_uint) c_int;
extern "c" fn pango_fc_font_map_set_config(font_map: *anyopaque, config: *c.FcConfig) void;

const FloatArea = struct { left: f64, right: f64, top: f64, bottom: f64, side: enum { left, right } };

const Rule = struct {
    selector: []const u8,
    declarations: []const u8,
    specificity: usize,
    order: usize,
};

const FormControl = struct {
    kind: stencil.PdfFormKind,
    name: []const u8,
    value: []const u8,
    options: []const []const u8 = &.{},
    checked: bool = false,
    multiline: bool = false,
    readonly: bool = false,
    required: bool = false,
};

const GeneratedContent = struct { text: []const u8, style: Style };

const GeneratedPair = struct {
    before: ?GeneratedContent = null,
    after: ?GeneratedContent = null,
};

const CounterRestore = struct {
    name: []const u8,
    old_value: ?i64,
};

const Box = struct {
    style: Style,
    kind: enum { block, text, table, row } = .block,
    children: std.ArrayList(*Box) = .empty,
    layout: ?*c.PangoLayout = null,
    x: f64 = 0,
    y: f64 = 0,
    width: f64 = 0,
    preferred_width: f64 = 0,
    height: f64 = 0,
    header: bool = false,
    image: ?*PlacedImage = null,
    marker: ?*c.PangoLayout = null,
    table_cell_span: stencil.PdfTableCellSpan = .{},
    pagination_height: f64 = 0,
    caption: ?*Box = null,
    page_template: ?PageTemplate = null,
    page_visibility: enum { all, first, last } = .all,
    first_stacking_page: ?usize = null,
    last_stacking_page: ?usize = null,
    stacking_line_pages: std.ArrayList(usize) = .empty,
    stacking_text_pagination_processed: bool = false,
    flow_break_processed: bool = false,
    flow_break_after_processed: bool = false,
    flow_break_inside_processed: bool = false,
    inline_fragment_line: ?usize = null,
    absolute_nodes: std.ArrayList(AbsoluteNode) = .empty,
    positioned_children: std.ArrayList(*Box) = .empty,
    nested_stacking_children: std.ArrayList(StackingChild) = .empty,
    nested_stacking_owner: ?*Box = null,
    requires_stacking_owner: bool = false,
    auto_stacking_child: bool = false,
    nested_stacking_active: bool = false,
    has_inline_stacking: bool = false,
    document_order: usize = 0,
    source_node: ?*dom.Node = null,
    barcode: ?barcodes.Spec = null,
    form: ?FormControl = null,
    footnote_index: usize = 0,
    page_scope: bool = false,
    navigation_runs: []const NavigationRun = &.{},
    background_images: [8]?*image_io.Image = @splat(null),
};

const StackingChild = struct { box: *Box, x: f64, y: f64 };

fn nestedStackingActive(box: *const Box) bool {
    return if (box.nested_stacking_owner) |owner| owner.nested_stacking_active else false;
}

fn paintFootnotes(self: *Renderer, include_deferred: bool) !void {
    _ = include_deferred;
    if (self.page_footnotes.items.len == 0) return;
    var total_height: f64 = 0;
    for (self.page_footnotes.items) |note| total_height += note.height + 3;
    const left = self.page.margin.left;
    var y = self.page.height - self.page.margin.bottom - total_height;
    c.cairo_save(self.context);
    defer c.cairo_restore(self.context);
    c.cairo_set_source_rgba(self.context, 0.15, 0.25, 0.3, 0.35);
    c.cairo_set_line_width(self.context, 0.5);
    c.cairo_move_to(self.context, left, y - 4);
    c.cairo_line_to(self.context, left + 90, y - 4);
    c.cairo_stroke(self.context);
    for (self.page_footnotes.items) |note| {
        const had_content = self.page_has_content;
        self.painting_footnote = true;
        self.page_has_content = false;
        try self.paintBox(note, left, y + self.page_offset, false);
        self.painting_footnote = false;
        self.page_has_content = had_content;
        y += note.height + 3;
    }
    self.page_footnotes.clearRetainingCapacity();
}

fn isGridOrFlexStackingItem(parent: *const Box, child: *const Box) bool {
    return (parent.style.display == .grid or parent.style.display == .flex) and
        child.style.position == .static and child.style.z_index_set;
}

fn isDirectStackingChild(parent: *const Box, child: *const Box) bool {
    return child.auto_stacking_child or (child.style.position == .relative and child.style.z_index_set) or
        isGridOrFlexStackingItem(parent, child);
}

fn stackingZIndex(box: *const Box) i32 {
    return if (box.auto_stacking_child) 0 else box.style.z_index;
}

fn isolatesStacking(style: Style) bool {
    return style.opacity < 1 or style.isolation;
}

fn fixedNeedsRootStacking(style: Style) bool {
    return style.z_index_declared or isolatesStacking(style);
}

fn canOwnStacking(style: Style) bool {
    return style.position == .static or style.position == .fixed or style.z_index_set or
        style.transform.count > 0 or isolatesStacking(style);
}

fn hasUnsupportedStackingItemDescendant(box: *const Box, allow_auto_relative: bool) bool {
    for (box.children.items) |child| {
        if (child.style.transform.count > 0 and
            (child.style.position == .static or child.style.position == .relative) and
            !isGridOrFlexStackingItem(box, child))
        {
            if (hasUnsupportedStackingItemDescendant(child, true)) return true;
            continue;
        }
        if ((child.style.position != .static and
            !(child.style.position == .relative and (child.style.z_index_set or
                allow_auto_relative))) or
            child.style.transform.count > 0 or isGridOrFlexStackingItem(box, child) or
            hasUnsupportedStackingItemDescendant(child, allow_auto_relative)) return true;
    }
    return false;
}

fn hasPositionedOrTransformedDescendant(box: *const Box) bool {
    if (box.absolute_nodes.items.len != 0) return true;
    for (box.children.items) |child| {
        if (child.style.position != .static or child.style.transform.count > 0 or isolatesStacking(child.style) or
            isGridOrFlexStackingItem(box, child) or hasPositionedOrTransformedDescendant(child)) return true;
    }
    return false;
}

fn hasNegativeStackingItem(box: *const Box) bool {
    for (box.positioned_children.items) |child| {
        if (stackingZIndex(child) < 0 or hasNegativeStackingItem(child)) return true;
    }
    for (box.nested_stacking_children.items) |child| {
        if (stackingZIndex(child.box) < 0 or hasNegativeStackingItem(child.box)) return true;
    }
    for (box.children.items) |child| {
        if (isDirectStackingChild(box, child) and stackingZIndex(child) < 0) return true;
        if (hasNegativeStackingItem(child)) return true;
    }
    return false;
}

fn hasTextLayout(box: *const Box) bool {
    if (box.layout != null) return true;
    for (box.children.items) |child| {
        if (hasTextLayout(child)) return true;
    }
    return false;
}

fn hasNegativeStackingText(box: *const Box) bool {
    for (box.positioned_children.items) |child| {
        if (stackingZIndex(child) < 0 and hasTextLayout(child)) return true;
        if (hasNegativeStackingText(child)) return true;
    }
    for (box.nested_stacking_children.items) |child| {
        if (stackingZIndex(child.box) < 0 and hasTextLayout(child.box)) return true;
        if (hasNegativeStackingText(child.box)) return true;
    }
    for (box.children.items) |child| {
        if (isDirectStackingChild(box, child) and stackingZIndex(child) < 0 and hasTextLayout(child)) return true;
        if (hasNegativeStackingText(child)) return true;
    }
    return false;
}

fn hasDescendantPageFragmentationControls(box: *const Box) bool {
    for (box.positioned_children.items) |child| {
        if (child.style.position != .absolute and child.style.position != .fixed and
            ((child.style.page_break_before and !child.flow_break_processed) or
                (child.style.page_break_after and !child.flow_break_after_processed) or
                (child.style.page_break_inside_avoid and !child.flow_break_inside_processed) or
                hasDescendantPageFragmentationControls(child))) return true;
    }
    for (box.nested_stacking_children.items) |child| {
        if (child.box.style.position != .absolute and child.box.style.position != .fixed and
            ((child.box.style.page_break_before and !child.box.flow_break_processed) or
                (child.box.style.page_break_after and !child.box.flow_break_after_processed) or
                (child.box.style.page_break_inside_avoid and !child.box.flow_break_inside_processed) or
                hasDescendantPageFragmentationControls(child.box))) return true;
    }
    for (box.children.items) |child| {
        if ((child.style.page_break_before and !child.flow_break_processed) or
            (child.style.page_break_after and !child.flow_break_after_processed) or
            (child.style.page_break_inside_avoid and !child.flow_break_inside_processed) or
            hasDescendantPageFragmentationControls(child)) return true;
    }
    return false;
}

const AbsoluteNode = struct {
    node: *dom.Node,
    parent: Style,
    y: f64,
};

const OuterContaining = struct { box: *Box, stacking_root: *Box, x: f64, y: f64 };

const InlineObject = union(enum) {
    image: *PlacedImage,
    box: struct { value: *Box, baseline: f64 },
    footnote: *Box,
};

const InlineStackingPaint = struct {
    box: *Box,
    x: f64,
    line_baseline: f64,
    box_baseline: f64,
};

const PlacedImage = struct {
    source: *image_io.Image,
    source_node: ?*dom.Node = null,
    style: Style,
    width: f64,
    height: f64,
};

const PendingInlineImage = struct { image: *PlacedImage, x: f64, y: f64 };

const PageCounterKind = enum { current, total };

const PageTemplate = struct {
    node: *dom.Node,
    parent: Style,
    available: f64,
    forced_width: ?f64,
};

const NavigationRun = struct {
    start: usize,
    end: usize,
    href: ?[:0]const u8 = null,
    destination: ?[:0]const u8 = null,
};

const PdfNavigationRecord = struct {
    page: usize,
    x: f64,
    y: f64,
    width: f64,
    height: f64,
    href: ?[:0]const u8 = null,
    destination: ?[:0]const u8 = null,
};

const PdfOutline = struct {
    level: usize,
    title: [:0]const u8,
    destination: [:0]const u8,
    order: usize,
};

const MarginBox = struct {
    slot: []const u8,
    declarations: []const u8,
};

const PageRule = struct {
    name: ?[]const u8 = null,
    pseudo: ?[]const u8 = null,
    declarations: []const u8 = "",
    margin_boxes: std.ArrayList(MarginBox) = .empty,
};

const InlineText = struct {
    text: std.ArrayList(u8) = .empty,
    attrs: *c.PangoAttrList,
    pending_space: bool = false,
    available_width: f64 = 0,
    intrinsic: bool = false,
    justify_last_line: bool = false,
    has_inline_stacking: bool = false,
    runs: std.ArrayList(struct { start: usize, end: usize, style: Style }) = .empty,
    navigation_runs: std.ArrayList(NavigationRun) = .empty,
};

const LineGeometry = struct { x: f64, y: f64, baseline: f64, height: f64 };
const LayoutGeometry = struct { lines: []LineGeometry, width: f64, height: f64 };

const PageRecording = struct {
    surface: *c.cairo_surface_t,
    context: *c.cairo_t,
    offset: f64,
};

const ActiveFragmentOwner = struct {
    box: *Box,
    x: f64,
    document_y: f64,
};

const Renderer = struct {
    arena: std.heap.ArenaAllocator,
    rules: std.ArrayList(Rule) = .empty,
    page_rules: std.ArrayList(PageRule) = .empty,
    running_elements: std.StringHashMapUnmanaged(*dom.Node) = .empty,
    named_strings: std.StringHashMapUnmanaged([]const u8) = .empty,
    page_footnotes: std.ArrayList(*Box) = .empty,
    deferred_footnotes: std.ArrayList(*Box) = .empty,
    footnote_count: usize = 0,
    layouts: std.ArrayList(*c.PangoLayout) = .empty,
    page: Page = .{},
    output_page: Page = .{},
    print_scale: f64 = 1,
    surface: *c.cairo_surface_t,
    context: *c.cairo_t,
    output_context: ?*c.cairo_t = null,
    page_recordings: std.ArrayList(PageRecording) = .empty,
    recording_enabled: bool = false,
    recording_page_index: ?usize = null,
    root_stacking_box: ?*Box = null,
    root_opacity: f64 = 1,
    active_fragment_owners: std.ArrayList(ActiveFragmentOwner) = .empty,
    font_map: ?*c.PangoFontMap = null,
    font_config: ?*c.FcConfig = null,
    font_descriptors: std.ArrayList(c_int) = .empty,
    embedded_font_bytes: usize = 0,
    font_families: std.StringHashMapUnmanaged([:0]const u8) = .empty,
    font_aliases: std.StringHashMapUnmanaged([]const u8) = .empty,
    generated_pairs: std.AutoHashMapUnmanaged(*dom.Node, GeneratedPair) = .empty,
    generated_styles: std.AutoHashMapUnmanaged(*dom.Node, Style) = .empty,
    page_offset: f64 = 0,
    page_has_content: bool = false,
    pending_page_break: bool = false,
    document_order: std.AutoHashMapUnmanaged(*dom.Node, usize) = .empty,
    images: ?image_io.Images = null,
    paint_error: ?anyerror = null,
    fixed_boxes: std.ArrayList(*Box) = .empty,
    inline_stacking: std.ArrayList(InlineStackingPaint) = .empty,
    integrated_fixed: bool = false,
    nested_fixed_present: bool = false,
    painting_fixed: bool = false,
    painting_inline: bool = false,
    painting_footnote: bool = false,
    collecting_inline: bool = false,
    painting_inline_image_callback: bool = false,
    pending_inline_images: std.ArrayList(PendingInlineImage) = .empty,
    transform_depth: usize = 0,
    stacking_depth: usize = 0,
    needs_page_count: bool = false,
    total_pages: usize = 1,
    counting_pages: bool = false,
    refreshing_page_template: bool = false,
    settings: stencil.Options,
    tagged_pdf: bool = false,
    artifact_depth: usize = 0,
    image_alternatives: std.ArrayList([]u8) = .empty,
    image_label_targets: std.StringHashMapUnmanaged(*dom.Node) = .empty,
    table_cell_spans: std.ArrayList(stencil.PdfTableCellSpan) = .empty,
    form_fields: std.ArrayList(stencil.PdfFormField) = .empty,
    policy: ?maestro.Policy = null,
    diagnostics: Diagnostics = .{},
    boxes: usize = 0,
    css_depth: usize = 0,
    css_bytes: usize = 0,
    preparing_media: bool = false,
    media_dependent: bool = false,
    media_viewport: ?media_query.Viewport = null,
    stylesheets: []const maestro.Stylesheet = &.{},
    resources: []const maestro.Resource = &.{},
    stylesheet_base: []const u8 = "",
    navigation_records: std.ArrayList(PdfNavigationRecord) = .empty,
    outlines: std.ArrayList(PdfOutline) = .empty,
    outlined_nodes: std.AutoHashMapUnmanaged(*dom.Node, void) = .empty,
    emitted_destinations: std.StringHashMapUnmanaged(void) = .empty,
    destination_pages: std.StringHashMapUnmanaged(usize) = .empty,

    fn init(output_path: [*:0]const u8, settings: stencil.Options, tagged_pdf: bool) !Renderer {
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
        return .{ .arena = arena, .surface = surface, .context = context, .settings = settings, .tagged_pdf = tagged_pdf };
    }

    fn deinit(self: *Renderer) void {
        for (self.layouts.items) |layout| c.g_object_unref(@ptrCast(layout));
        for (self.image_alternatives.items) |alternative| std.heap.page_allocator.free(alternative);
        self.image_alternatives.deinit(std.heap.page_allocator);
        self.table_cell_spans.deinit(std.heap.page_allocator);
        if (self.images) |*images| images.deinit();
        if (self.output_context) |output_context| {
            c.cairo_destroy(output_context);
        } else {
            c.cairo_destroy(self.context);
        }
        for (self.page_recordings.items) |page| {
            c.cairo_destroy(page.context);
            c.cairo_surface_destroy(page.surface);
        }
        c.cairo_surface_destroy(self.surface);
        // In-flight Pango jobs retain the map until they can safely finalize it.
        if (self.font_map) |font_map| c.g_object_unref(font_map);
        if (self.font_config) |config| c.FcConfigDestroy(config);
        for (self.font_descriptors.items) |descriptor| _ = c.close(descriptor);
        self.arena.deinit();
    }

    fn finish(self: *Renderer) !void {
        try self.paintFixedBoxes(true);
        try paintFootnotes(self, true);
        try self.paintMarginBoxes(true);
        if (!self.tagged_pdf) try self.addPdfOutlines();
        if (self.recording_enabled) {
            const output_context = self.output_context orelse return error.PdfRenderingFailed;
            for (self.page_recordings.items, 0..) |page, page_index| {
                c.cairo_set_source_surface(output_context, page.surface, 0, 0);
                c.cairo_paint(output_context);
                try self.paintRecordedNavigation(page_index);
                c.cairo_show_page(output_context);
                if (c.cairo_status(page.context) != c.CAIRO_STATUS_SUCCESS) return error.PdfPageRecordingFailed;
                if (c.cairo_status(output_context) != c.CAIRO_STATUS_SUCCESS) return error.PdfOutputReplayFailed;
            }
            self.context = output_context;
            self.recording_enabled = false;
        } else {
            c.cairo_show_page(self.context);
        }
        c.cairo_surface_finish(self.surface);
        if (c.cairo_status(self.context) != c.CAIRO_STATUS_SUCCESS) return error.PdfContextFinalizationFailed;
        if (c.cairo_surface_status(self.surface) != c.CAIRO_STATUS_SUCCESS) {
            if (c.cairo_surface_status(self.surface) == c.CAIRO_STATUS_TAG_ERROR)
                return error.PdfTagNestingFailed;
            return error.PdfSurfaceFinalizationFailed;
        }
    }

    fn addPdfOutlines(self: *Renderer) !void {
        if (self.outlines.items.len == 0) return;
        var parents = [_]c_int{
            @intCast(c.CAIRO_PDF_OUTLINE_ROOT),
            @intCast(c.CAIRO_PDF_OUTLINE_ROOT),
            @intCast(c.CAIRO_PDF_OUTLINE_ROOT),
            @intCast(c.CAIRO_PDF_OUTLINE_ROOT),
            @intCast(c.CAIRO_PDF_OUTLINE_ROOT),
            @intCast(c.CAIRO_PDF_OUTLINE_ROOT),
        };
        std.mem.sort(PdfOutline, self.outlines.items, {}, struct {
            fn less(_: void, left: PdfOutline, right: PdfOutline) bool {
                return left.order < right.order;
            }
        }.less);
        for (self.outlines.items) |outline| {
            const attributes = try self.tagAttribute("dest", outline.destination);
            const parent_level = if (outline.level > 0) outline.level - 1 else 0;
            const parent = parents[parent_level];
            const id = c.cairo_pdf_surface_add_outline(
                self.surface,
                parent,
                outline.title.ptr,
                attributes.ptr,
                0,
            );
            parents[outline.level] = id;
            for (outline.level + 1..parents.len) |level| parents[level] = id;
            if (c.cairo_surface_status(self.surface) != c.CAIRO_STATUS_SUCCESS)
                return error.PdfNavigationFailed;
        }
    }

    fn paintRecordedNavigation(self: *Renderer, page_index: usize) !void {
        const context = self.output_context orelse return;
        for (self.navigation_records.items) |record| {
            if (record.page != page_index) continue;
            c.cairo_save(context);
            defer c.cairo_restore(context);
            c.cairo_new_path(context);
            c.cairo_rectangle(
                context,
                record.x * self.print_scale,
                record.y * self.print_scale,
                @max(0.01, record.width * self.print_scale),
                @max(0.01, record.height * self.print_scale),
            );
            try self.beginNavigationTags(context, record.destination, record.href);
            c.cairo_set_source_rgba(context, 0, 0, 0, 0);
            c.cairo_fill(context);
            self.endNavigationTags(context, record.destination, record.href);
        }
        if (c.cairo_status(context) != c.CAIRO_STATUS_SUCCESS) return error.PdfNavigationFailed;
    }

    fn beginNavigationTags(
        self: *Renderer,
        context: *c.cairo_t,
        destination: ?[:0]const u8,
        href: ?[:0]const u8,
    ) !void {
        if (destination) |name| {
            const attribute = try self.tagAttribute("name", name);
            c.cairo_tag_begin(context, c.CAIRO_TAG_DEST, attribute.ptr);
        }
        if (href) |uri| {
            if (self.pdfLinkAttribute(uri)) |attribute| {
                c.cairo_tag_begin(context, c.CAIRO_TAG_LINK, attribute.ptr);
            } else |_| {}
        }
    }

    fn endNavigationTags(
        self: *Renderer,
        context: *c.cairo_t,
        destination: ?[:0]const u8,
        href: ?[:0]const u8,
    ) void {
        _ = self;
        if (href) |value| {
            if (validPdfLink(value)) c.cairo_tag_end(context, c.CAIRO_TAG_LINK);
        }
        if (destination != null) c.cairo_tag_end(context, c.CAIRO_TAG_DEST);
    }

    fn validPdfLink(href: []const u8) bool {
        return (href.len > 1 and href[0] == '#') or
            startsWithIgnoreCase(href, "https://") or
            startsWithIgnoreCase(href, "http://") or
            startsWithIgnoreCase(href, "mailto:") or
            startsWithIgnoreCase(href, "tel:");
    }

    const SemanticTag = struct {
        name: [:0]const u8,
        attributes: ?[:0]const u8 = null,
    };

    fn documentLanguage(value: []const u8) []const u8 {
        if (value.len < 2 or value.len > 35 or !std.ascii.isAlphabetic(value[0])) return "en";
        var primary_len: usize = 0;
        while (primary_len < value.len and std.ascii.isAlphabetic(value[primary_len])) : (primary_len += 1) {}
        if (primary_len < 2 or primary_len > 8) return "en";
        var cursor = primary_len;
        while (cursor < value.len) {
            if (value[cursor] != '-') return "en";
            cursor += 1;
            const start = cursor;
            while (cursor < value.len and std.ascii.isAlphanumeric(value[cursor])) : (cursor += 1) {}
            const length = cursor - start;
            if (length < 1 or length > 8) return "en";
        }
        return value;
    }

    fn semanticTag(self: *Renderer, box: *const Box) !?SemanticTag {
        const node = box.source_node orelse return null;
        if (node.type != c.LXB_DOM_NODE_TYPE_ELEMENT) return null;
        if (isAriaHidden(node)) return .{ .name = "Artifact" };
        const tag = nodeTag(node);
        if (box.barcode) |spec| {
            _ = spec;
            if (dom.getAttribute(node, "role")) |raw_role| {
                defer freeGLibMemory(raw_role);
                if (std.ascii.eqlIgnoreCase(cString(raw_role), "presentation") or std.ascii.eqlIgnoreCase(cString(raw_role), "none"))
                    return .{ .name = "Artifact" };
            }
            const alt = dom.getAttribute(node, "data-alt") orelse return error.MissingBarcodeAlternativeText;
            defer freeGLibMemory(alt);
            if (cString(alt).len == 0) return .{ .name = "Artifact" };
            try self.image_alternatives.append(
                std.heap.page_allocator,
                try std.heap.page_allocator.dupe(u8, cString(alt)),
            );
            return .{
                .name = "Figure",
                .attributes = try self.structureAttribute("alt", cString(alt)),
            };
        }
        if (dom.getAttribute(node, "role")) |raw_role| {
            defer freeGLibMemory(raw_role);
            const role = cString(raw_role);
            if (std.ascii.eqlIgnoreCase(role, "presentation") or std.ascii.eqlIgnoreCase(role, "none"))
                return .{ .name = "Artifact" };
            if (std.ascii.eqlIgnoreCase(role, "list")) return .{ .name = "L" };
            if (std.ascii.eqlIgnoreCase(role, "listitem")) return .{ .name = "LI" };
            if (std.ascii.eqlIgnoreCase(role, "note")) return .{ .name = "Note" };
            if (std.ascii.eqlIgnoreCase(role, "main") or std.ascii.eqlIgnoreCase(role, "region"))
                return .{ .name = "Sect" };
            if (std.ascii.eqlIgnoreCase(role, "article")) return .{ .name = "Art" };
        }
        if (box.style.position == .fixed and (tagEquals(node, "header") or tagEquals(node, "footer")))
            return .{ .name = "Artifact" };
        if (tagEquals(node, "img") or tagEquals(node, "svg")) return null;
        const name: [:0]const u8 = if (tagEquals(node, "h1")) "H1" else if (tagEquals(node, "h2")) "H2" else if (tagEquals(node, "h3")) "H3" else if (tagEquals(node, "h4")) "H4" else if (tagEquals(node, "h5")) "H5" else if (tagEquals(node, "h6")) "H6" else if (tagEquals(node, "p")) "P" else if (tagEquals(node, "ul") or tagEquals(node, "ol")) "L" else if (tagEquals(node, "li")) "LI" else if (tagEquals(node, "table")) "Table" else if (tagEquals(node, "thead")) "THead" else if (tagEquals(node, "tbody")) "TBody" else if (tagEquals(node, "tfoot")) "TFoot" else if (tagEquals(node, "tr")) "TR" else if (tagEquals(node, "th")) "TH" else if (tagEquals(node, "td")) "TD" else if (tagEquals(node, "caption") or tagEquals(node, "figcaption")) "Caption" else if (tagEquals(node, "figure")) "Sect" else if (tagEquals(node, "blockquote")) "BlockQuote" else if (tagEquals(node, "pre") or tagEquals(node, "code")) "Code" else if (tagEquals(node, "article")) "Art" else if (tagEquals(node, "nav")) "Sect" else if (tagEquals(node, "section") or tagEquals(node, "aside")) "Sect" else if (tag.len != 0 and (box.style.display == .inline_flow or box.style.display == .inline_block or box.kind == .text)) "Span" else "Div";
        return .{ .name = name };
    }

    fn imageSemanticTag(self: *Renderer, node: *dom.Node) !SemanticTag {
        const alt = (try imageAlternative(self, node)) orelse return .{ .name = "Artifact" };
        defer freeGLibMemory(alt);
        const owned = try std.heap.page_allocator.dupe(u8, cString(alt));
        errdefer std.heap.page_allocator.free(owned);
        try self.image_alternatives.append(std.heap.page_allocator, owned);
        return .{ .name = "Figure" };
    }

    fn pdfLinkAttribute(self: *Renderer, href: [:0]const u8) ![:0]const u8 {
        if (href.len > 0 and href[0] == '#') {
            if (href.len == 1) return error.InvalidNavigationTarget;
            const target = try self.navigationName(href[1..]);
            return self.tagAttribute("dest", target);
        }
        const allowed = startsWithIgnoreCase(href, "https://") or
            startsWithIgnoreCase(href, "http://") or
            startsWithIgnoreCase(href, "mailto:") or
            startsWithIgnoreCase(href, "tel:");
        if (!allowed) return error.InvalidNavigationTarget;
        return self.tagAttribute("uri", href);
    }

    fn tagAttribute(self: *Renderer, name: []const u8, value: []const u8) ![:0]const u8 {
        var result: std.ArrayList(u8) = .empty;
        try result.appendSlice(self.arena.allocator(), name);
        try result.appendSlice(self.arena.allocator(), "='");
        for (value) |byte| {
            switch (byte) {
                '&' => try result.appendSlice(self.arena.allocator(), "%26"),
                '\'' => try result.appendSlice(self.arena.allocator(), "%27"),
                '<' => try result.appendSlice(self.arena.allocator(), "%3C"),
                '>' => try result.appendSlice(self.arena.allocator(), "%3E"),
                0, '\n', '\r' => {},
                else => try result.append(self.arena.allocator(), byte),
            }
        }
        try result.append(self.arena.allocator(), '\'');
        return result.toOwnedSliceSentinel(self.arena.allocator(), 0);
    }

    fn structureAttribute(self: *Renderer, name: []const u8, value: []const u8) ![:0]const u8 {
        var result: std.ArrayList(u8) = .empty;
        try result.appendSlice(self.arena.allocator(), name);
        try result.appendSlice(self.arena.allocator(), "='");
        for (value) |byte| {
            switch (byte) {
                '\\', '\'' => try result.append(self.arena.allocator(), '\\'),
                0, '\n', '\r' => {},
                else => {},
            }
            if (byte != 0 and byte != '\n' and byte != '\r')
                try result.append(self.arena.allocator(), byte);
        }
        try result.append(self.arena.allocator(), '\'');
        return result.toOwnedSliceSentinel(self.arena.allocator(), 0);
    }

    fn navigationName(self: *Renderer, value: []const u8) ![:0]const u8 {
        const hex = "0123456789abcdef";
        var result = try self.arena.allocator().alloc(u8, 8 + value.len * 2);
        @memcpy(result[0..8], "loom-nav");
        var cursor: usize = 8;
        for (value) |byte| {
            result[cursor] = hex[byte >> 4];
            result[cursor + 1] = hex[byte & 0x0f];
            cursor += 2;
        }
        const sentinelled = try self.arena.allocator().realloc(result, result.len + 1);
        sentinelled[result.len] = 0;
        return sentinelled[0..result.len :0];
    }

    fn setMetadata(self: *Renderer, doc: *dom.Document) !void {
        const root = dom.root(doc) orelse return error.EmptyHtmlDocument;
        if (findTag(root, "head")) |head| {
            if (findTag(head, "title")) |title| {
                const raw = dom.textContent(title) orelse return error.HtmlTitleReadFailed;
                defer freeGLibMemory(raw);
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

    fn addStylesheet(self: *Renderer, css: []const u8) anyerror!void {
        if (self.policy) |policy| {
            if (self.css_depth >= policy.max_depth) return error.ResourceLimit;
        }
        self.css_bytes = std.math.add(usize, self.css_bytes, css.len) catch return error.ResourceLimit;
        if (self.css_bytes > 16 * 1024 * 1024) return error.ResourceLimit;
        self.css_depth += 1;
        defer self.css_depth -= 1;
        const clean = try css_syntax.stripComments(self.arena.allocator(), css);
        const without_imports = try self.processCssImports(clean);
        var cursor: usize = 0;
        while (try css_syntax.findTopLevel(without_imports, cursor, '{')) |open| {
            const close = (try cssBlockEnd(without_imports, open)) orelse {
                try self.unsupported("unclosed CSS block");
                break;
            };
            const selector = trim(without_imports[cursor..open]);
            const declarations = trim(without_imports[open + 1 .. close]);
            if (std.mem.eql(u8, selector, "@page") or std.mem.startsWith(u8, selector, "@page ")) {
                if (!self.preparing_media and std.mem.indexOfScalar(u8, declarations, '{') == null)
                    try self.checkDeclarations(declarations, true);
                const width = self.page.width;
                const height = self.page.height;
                if (std.mem.eql(u8, selector, "@page")) try applyPageDeclarations(&self.page, declarations);
                if (!self.preparing_media) try self.addPageRule(selector, declarations);
                if (self.media_dependent) {
                    self.page.width = width;
                    self.page.height = height;
                }
            } else if (std.mem.eql(u8, selector, "@font-face")) {
                if (!self.preparing_media) try self.addFontFace(declarations);
            } else if (std.mem.startsWith(u8, selector, "@media") and
                selector.len > "@media".len and (std.ascii.isWhitespace(selector["@media".len]) or selector["@media".len] == '('))
            {
                const media = trim(selector["@media".len..]);
                if (try self.matchesPrintMedia(media)) {
                    try self.addMediaStylesheet(declarations, media);
                }
            } else if (!std.mem.startsWith(u8, selector, "@")) {
                if (self.preparing_media) {
                    cursor = close + 1;
                    continue;
                }
                try self.checkDeclarations(declarations, false);
                const rebased_declarations = try self.rebaseCssUrls(declarations);
                var selectors: css_syntax.Split = .{ .text = selector, .delimiter = ',' };
                while (try selectors.next()) |item| {
                    const value = trim(item);
                    if (value.len == 0) continue;
                    if (!supportedSelector(value)) try self.unsupported(value);
                    if (self.policy) |policy| {
                        if (self.rules.items.len >= policy.max_nodes) return error.ResourceLimit;
                    }
                    try self.rules.append(self.arena.allocator(), .{
                        .selector = value,
                        .declarations = rebased_declarations,
                        .specificity = selectorSpecificity(value),
                        .order = self.rules.items.len,
                    });
                }
            } else try self.unsupported(selector);
            cursor = close + 1;
        }
        if (trim(without_imports[cursor..]).len != 0) try self.unsupported("malformed stylesheet");
    }

    fn rebaseCssUrls(self: *Renderer, declarations: []const u8) ![]const u8 {
        if (self.stylesheet_base.len == 0) return declarations;
        var output: std.ArrayList(u8) = .empty;
        var cursor: usize = 0;
        var changed = false;
        while (indexOfUrlFunction(declarations[cursor..])) |relative_start| {
            const start = cursor + relative_start;
            const close = (try css_syntax.findTopLevel(declarations, start + 4, ')')) orelse break;
            const raw = trimQuotes(trim(declarations[start + 4 .. close]));
            const append_end = if (try local_stylesheets.resolve(self.arena.allocator(), self.stylesheet_base, raw)) |name| blk: {
                defer self.arena.allocator().free(name);
                try output.appendSlice(self.arena.allocator(), declarations[cursor..start]);
                try output.appendSlice(self.arena.allocator(), "url(");
                try output.appendSlice(self.arena.allocator(), name);
                try output.append(self.arena.allocator(), ')');
                changed = true;
                break :blk close + 1;
            } else blk: {
                try output.appendSlice(self.arena.allocator(), declarations[cursor .. close + 1]);
                break :blk close + 1;
            };
            cursor = append_end;
        }
        if (!changed) return declarations;
        try output.appendSlice(self.arena.allocator(), declarations[cursor..]);
        return output.items;
    }

    fn indexOfUrlFunction(value: []const u8) ?usize {
        if (value.len < 4) return null;
        for (0..value.len - 3) |index| {
            if (std.ascii.eqlIgnoreCase(value[index .. index + 4], "url(")) return index;
        }
        return null;
    }

    fn matchesPrintMedia(self: *Renderer, media: []const u8) !bool {
        const result = try media_query.matchPrint(media, self.media_viewport);
        if (result.unsupported and !self.preparing_media) try self.unsupported(media);
        return result.matches;
    }

    fn addMediaStylesheet(self: *Renderer, stylesheet: []const u8, media: []const u8) !void {
        const previous = self.media_dependent;
        self.media_dependent = previous or (media.len != 0 and (try media_query.matchPrint(media, null)).unsupported);
        defer self.media_dependent = previous;
        try self.addStylesheet(stylesheet);
    }

    fn processCssImports(self: *Renderer, css: []const u8) ![]const u8 {
        var retained: std.ArrayList(u8) = .empty;
        var cursor: usize = 0;
        var copied: usize = 0;
        var depth: usize = 0;
        var quote: u8 = 0;
        while (cursor < css.len) : (cursor += 1) {
            const byte = css[cursor];
            if (byte == '\\' and cursor + 1 < css.len) {
                cursor += 1;
                continue;
            }
            if (quote != 0) {
                if (byte == quote) quote = 0;
                continue;
            }
            if (byte == '"' or byte == '\'') {
                quote = byte;
                continue;
            }
            if (byte == '{') {
                depth += 1;
                continue;
            }
            if (byte == '}' and depth > 0) {
                depth -= 1;
                continue;
            }
            if (depth != 0 or !std.mem.startsWith(u8, css[cursor..], "@import")) continue;
            const boundary = cursor + "@import".len;
            if (boundary < css.len and !std.ascii.isWhitespace(css[boundary]) and css[boundary] != 'u') continue;
            var end = boundary;
            var parens: usize = 0;
            var import_quote: u8 = 0;
            while (end < css.len) : (end += 1) {
                const current = css[end];
                if (current == '\\' and end + 1 < css.len) {
                    end += 1;
                } else if (import_quote != 0) {
                    if (current == import_quote) import_quote = 0;
                } else if (current == '"' or current == '\'') {
                    import_quote = current;
                } else if (current == '(') {
                    parens += 1;
                } else if (current == ')' and parens > 0) {
                    parens -= 1;
                } else if (current == ';' and parens == 0) break;
            }
            if (end == css.len) {
                try self.unsupported("malformed @import");
                break;
            }
            try retained.appendSlice(self.arena.allocator(), css[copied..cursor]);
            try self.loadEmbeddedImport(trim(css[boundary..end]));
            cursor = end;
            copied = end + 1;
        }
        try retained.appendSlice(self.arena.allocator(), css[copied..]);
        return retained.items;
    }

    fn loadEmbeddedImport(self: *Renderer, statement: []const u8) !void {
        var value = trim(statement);
        var suffix: []const u8 = "";
        if (std.mem.startsWith(u8, value, "url(")) {
            const close = (try css_syntax.findTopLevel(value, 4, ')')) orelse {
                try self.unsupported("malformed @import");
                return;
            };
            suffix = trim(value[close + 1 ..]);
            value = trim(value[4..close]);
            if (value.len >= 2 and (value[0] == '"' or value[0] == '\'') and value[value.len - 1] == value[0])
                value = value[1 .. value.len - 1];
        } else if (value.len > 0 and (value[0] == '"' or value[0] == '\'')) {
            const quote = value[0];
            var end: usize = 1;
            while (end < value.len and value[end] != quote) : (end += 1) {
                if (value[end] == '\\' and end + 1 < value.len) end += 1;
            }
            if (end == value.len) {
                try self.unsupported("malformed @import");
                return;
            }
            suffix = trim(value[end + 1 ..]);
            value = value[1..end];
        }
        if (suffix.len != 0 and !try self.matchesPrintMedia(suffix)) return;
        if (!dataUriMediaMatches(value, "text/css")) {
            if (isNetworkStylesheetUri(value)) {
                if (self.preparing_media) return;
                try self.ignoreNetworkStylesheet("network CSS @import ignored");
                return;
            }
            if (try self.loadLocalStylesheet(value, suffix)) return;
            if (self.preparing_media) return;
            try self.unsupported("external CSS @import references are blocked");
            return error.UnsupportedCss;
        }
        const decoded = decodeDataUri(self.arena.allocator(), value, "text/css") catch {
            if (self.preparing_media) return;
            try self.unsupported("malformed embedded CSS @import data URI");
            return error.UnsupportedCss;
        };
        try self.addMediaStylesheet(decoded, suffix);
    }

    fn loadLocalStylesheet(self: *Renderer, reference: []const u8, media: []const u8) !bool {
        const name = (try local_stylesheets.resolve(self.arena.allocator(), self.stylesheet_base, reference)) orelse return false;
        for (self.stylesheets) |sheet| {
            if (!std.mem.eql(u8, name, sheet.name)) continue;
            const previous = self.stylesheet_base;
            self.stylesheet_base = if (std.mem.lastIndexOfScalar(u8, name, '/')) |slash| name[0..slash] else "";
            defer self.stylesheet_base = previous;
            try self.addMediaStylesheet(sheet.css, media);
            return true;
        }
        return false;
    }

    fn addFontFace(self: *Renderer, declarations: []const u8) !void {
        var family: ?[]const u8 = null;
        var source: ?[]const u8 = null;
        var parsed: CssDeclarations = .{ .text = declarations };
        while (try parsed.next()) |item| {
            const pair = (try splitDeclaration(item)) orelse continue;
            if (std.mem.eql(u8, pair.name, "font-family")) family = trimQuotes(trim(pair.value));
            if (std.mem.eql(u8, pair.name, "src")) source = pair.value;
        }
        const font_family = family orelse {
            try self.unsupported("invalid @font-face missing font-family");
            return;
        };
        const src = source orelse {
            try self.unsupported("invalid @font-face missing src");
            return;
        };
        const url_start = std.mem.indexOf(u8, src, "url(") orelse {
            try self.unsupported("@font-face src must use a data URI");
            return error.UnsupportedCss;
        };
        const url_end = std.mem.indexOfScalarPos(u8, src, url_start + 4, ')') orelse {
            try self.unsupported("malformed @font-face src");
            return error.UnsupportedCss;
        };
        const uri = trimQuotes(trim(src[url_start + 4 .. url_end]));
        var font_data: []const u8 = undefined;
        if (!std.mem.startsWith(u8, uri, "data:")) {
            if (isNetworkStylesheetUri(uri)) {
                try self.ignoreNetworkStylesheet("network @font-face ignored");
                return;
            }
            const name = (try local_stylesheets.resolve(self.arena.allocator(), self.stylesheet_base, uri)) orelse {
                try self.unsupported("external @font-face URLs are blocked");
                return error.UnsupportedCss;
            };
            defer self.arena.allocator().free(name);
            var found: ?*const maestro.Resource = null;
            for (self.resources) |*resource| {
                if (std.mem.eql(u8, resource.name, name)) {
                    found = resource;
                    break;
                }
            }

            const resource = found orelse {
                try self.unsupported("local @font-face resource is not supplied");
                return error.UnsupportedCss;
            };
            if (!maestro.isFontMediaType(resource.media_type)) {
                try self.unsupported("local @font-face resource has a non-font media type");
                return error.UnsupportedCss;
            }
            font_data = resource.bytes;
        } else {
            const comma = std.mem.indexOfScalar(u8, uri, ',') orelse {
                try self.unsupported("malformed @font-face data URI");
                return error.UnsupportedCss;
            };
            const header = uri[5..comma];
            const media_end = std.mem.indexOfScalar(u8, header, ';') orelse header.len;
            const media = header[0..media_end];
            font_data = decodeDataUri(self.arena.allocator(), uri, media) catch {
                try self.unsupported("malformed embedded @font-face data URI");
                return error.UnsupportedCss;
            };
        }
        if (font_data.len == 0 or font_data.len > 16 * 1024 * 1024 or self.embedded_font_bytes > 64 * 1024 * 1024 - font_data.len) {
            try self.unsupported("@font-face exceeds embedded font size limits");
            return error.ResourceLimit;
        }
        if (self.font_descriptors.items.len >= 32) return error.ResourceLimit;
        const config = try self.getFontConfig();
        const descriptor = try createMemoryFont(font_data);
        errdefer _ = c.close(descriptor);
        const path = try std.fmt.allocPrintSentinel(self.arena.allocator(), "/proc/self/fd/{d}", .{descriptor}, 0);
        if (c.FcConfigAppFontAddFile(config, path.ptr) == 0) {
            try self.unsupported("embedded @font-face is not a supported font asset");
            return error.UnsupportedCss;
        }
        var face_count: c_int = 0;
        const face = c.FcFreeTypeQuery(path.ptr, 0, null, &face_count) orelse {
            try self.unsupported("embedded @font-face metadata is unreadable");
            return error.UnsupportedCss;
        };
        defer c.FcPatternDestroy(face);
        var actual_name: [*c]c.FcChar8 = null;
        if (c.FcPatternGetString(face, "family", 0, &actual_name) != c.FcResultMatch or actual_name == null) {
            try self.unsupported("embedded @font-face has no family name");
            return error.UnsupportedCss;
        }
        const alias_key = try normalizedFontFamily(self.arena.allocator(), font_family);
        try self.font_aliases.put(self.arena.allocator(), alias_key, self.arena.allocator().dupe(u8, std.mem.span(actual_name)) catch return error.OutOfMemory);
        try self.font_descriptors.append(self.arena.allocator(), descriptor);
        self.embedded_font_bytes += font_data.len;
        if (c.FcConfigBuildFonts(config) == 0) return error.FontConfigBuildFailed;
        if (self.font_map) |font_map| pango_fc_font_map_set_config(font_map, config);
    }

    fn addPageRule(self: *Renderer, selector: []const u8, block: []const u8) !void {
        if (std.mem.indexOf(u8, block, "counter(pages)") != null) self.needs_page_count = true;
        var rule: PageRule = .{};
        if (selector.len > "@page".len) {
            var tokens = std.mem.tokenizeAny(u8, selector["@page".len..], " \t\r\n");
            while (tokens.next()) |token| {
                if (token[0] == ':') rule.pseudo = try self.arena.allocator().dupe(u8, token) else if (rule.name == null) rule.name = try self.arena.allocator().dupe(u8, token);
            }
        }
        var cursor: usize = 0;
        while (try css_syntax.findTopLevel(block, cursor, '{')) |open| {
            const close = (try cssBlockEnd(block, open)) orelse break;
            const raw_selector = trim(block[cursor..open]);
            const semicolon = if (std.mem.lastIndexOfScalar(u8, raw_selector, ';')) |index| index + 1 else 0;
            const nested_selector = trim(raw_selector[semicolon..]);
            if (nested_selector.len > 1 and nested_selector[0] == '@') {
                try self.checkDeclarations(trim(block[open + 1 .. close]), false);
                try rule.margin_boxes.append(self.arena.allocator(), .{
                    .slot = try self.arena.allocator().dupe(u8, nested_selector[1..]),
                    .declarations = try self.arena.allocator().dupe(u8, trim(block[open + 1 .. close])),
                });
            }
            cursor = close + 1;
        }
        var declarations: std.ArrayList(u8) = .empty;
        cursor = 0;
        while (try css_syntax.findTopLevel(block, cursor, '{')) |open| {
            const close = (try cssBlockEnd(block, open)) orelse break;
            try declarations.appendSlice(self.arena.allocator(), trim(block[cursor..open]));
            cursor = close + 1;
        }
        try declarations.appendSlice(self.arena.allocator(), trim(block[cursor..]));
        rule.declarations = try declarations.toOwnedSlice(self.arena.allocator());
        try self.page_rules.append(self.arena.allocator(), rule);
    }

    fn rejectExternalStylesheet(self: *Renderer) !void {
        try self.unsupported("external stylesheet URLs are blocked");
    }

    fn ignoreNetworkStylesheet(self: *Renderer, feature: []const u8) !void {
        if (self.policy == null and !self.preparing_media) std.log.warn("{s}", .{feature});
        try self.unsupported(feature);
    }

    fn unsupported(self: *Renderer, feature: []const u8) !void {
        if (self.preparing_media) return;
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
        var parsed: CssDeclarations = .{ .text = declarations };
        while (try parsed.next()) |text| {
            if (trim(text).len == 0) continue;
            const pair = (try splitDeclaration(text)) orelse {
                try self.unsupported("malformed declaration");
                continue;
            };
            if (!supportedDeclaration(pair, page)) try self.unsupported(pair.name);
        }
    }

    fn collectStyles(self: *Renderer, nodes: ?*dom.Node) anyerror!void {
        var current = nodes;
        while (current) |node| : (current = node.next) {
            const is_style = tagEquals(node, "style");
            const is_link = tagEquals(node, "link") and hasRelStylesheet(node);
            var dependent = self.media_dependent;
            if (is_style or is_link) {
                if (dom.getAttribute(node, "media")) |media| {
                    defer freeGLibMemory(media);
                    const value = trim(cString(media));
                    if (value.len != 0 and !try self.matchesPrintMedia(value)) continue;
                    dependent = dependent or (try media_query.matchPrint(value, null)).unsupported;
                }
            }
            const previous = self.media_dependent;
            self.media_dependent = dependent;
            defer self.media_dependent = previous;
            if (is_style) {
                const raw = dom.textContent(node) orelse continue;
                defer freeGLibMemory(raw);
                try self.addStylesheet(cString(raw));
            } else if (is_link) {
                const raw = dom.getAttribute(node, "href") orelse {
                    try self.unsupported("stylesheet link missing href");
                    continue;
                };
                defer freeGLibMemory(raw);
                const href = trim(cString(raw));
                if (!dataUriMediaMatches(href, "text/css")) {
                    if (isNetworkStylesheetUri(href)) {
                        if (self.preparing_media) continue;
                        try self.ignoreNetworkStylesheet("network stylesheet ignored");
                        continue;
                    }
                    if (try self.loadLocalStylesheet(href, "")) continue;
                    if (self.preparing_media) continue;
                    if (std.mem.startsWith(u8, href, "data:")) {
                        try self.unsupported("embedded stylesheet must use data:text/css");
                        return error.UnsupportedCss;
                    }
                    try self.rejectExternalStylesheet();
                    return error.UnsupportedCss;
                }
                const decoded = decodeDataUri(self.arena.allocator(), href, "text/css") catch {
                    if (self.preparing_media) continue;
                    try self.unsupported("malformed embedded stylesheet data URI");
                    return error.UnsupportedCss;
                };
                try self.addStylesheet(decoded);
            } else if (node.first_child != null and !tagEquals(node, "svg")) {
                try self.collectStyles(node.first_child);
            }
        }
    }

    fn collectGeneratedContent(self: *Renderer, nodes: ?*dom.Node) !void {
        var counters: std.StringHashMapUnmanaged(i64) = .empty;
        var counter_stacks: std.StringHashMapUnmanaged(std.ArrayList(i64)) = .empty;
        defer {
            var values = counter_stacks.valueIterator();
            while (values.next()) |stack| stack.deinit(self.arena.allocator());
        }
        try self.collectGeneratedNodes(nodes, .{}, &counters, &counter_stacks, 0);
        try self.injectGeneratedNodes(nodes);
    }

    fn collectPagedMedia(self: *Renderer, nodes: ?*dom.Node, parent: Style) !void {
        var current = nodes;
        while (current) |node| : (current = node.next) {
            if (node.type != c.LXB_DOM_NODE_TYPE_ELEMENT) continue;
            const style = try self.styleFor(node, parent);
            if (style.running_name) |name|
                try self.running_elements.put(
                    self.arena.allocator(),
                    try self.arena.allocator().dupe(u8, name),
                    node,
                );
            if (style.string_name) |name| {
                if (dom.textContent(node)) |raw| {
                    defer freeGLibMemory(raw);
                    try self.named_strings.put(
                        self.arena.allocator(),
                        try self.arena.allocator().dupe(u8, name),
                        try self.arena.allocator().dupe(u8, trim(cString(raw))),
                    );
                }
            }
            try self.collectPagedMedia(node.first_child, style);
        }
    }

    fn collectGeneratedNodes(
        self: *Renderer,
        nodes: ?*dom.Node,
        parent: Style,
        counters: *std.StringHashMapUnmanaged(i64),
        counter_stacks: *std.StringHashMapUnmanaged(std.ArrayList(i64)),
        depth: usize,
    ) anyerror!void {
        if (self.policy) |policy| if (depth > policy.max_depth) return error.ResourceLimit;
        var current = nodes;
        while (current) |node| : (current = node.next) {
            if (node.type != c.LXB_DOM_NODE_TYPE_ELEMENT) continue;
            const style = try self.styleFor(node, parent);
            const resets = try self.applyCounterReset(node, counters, counter_stacks);
            defer {
                for (resets) |restore| {
                    if (counter_stacks.getPtr(restore.name)) |stack| {
                        _ = stack.pop();
                    }
                    if (restore.old_value) |value| {
                        counters.put(self.arena.allocator(), restore.name, value) catch {};
                    } else {
                        _ = counters.remove(restore.name);
                    }
                }
            }
            try self.applyCounterIncrement(node, counters, counter_stacks);
            var pair: GeneratedPair = .{};
            pair.before = try self.generatedPseudo(node, style, "before", counters, counter_stacks);
            try self.collectGeneratedNodes(node.first_child, style, counters, counter_stacks, depth + 1);
            pair.after = try self.generatedPseudo(node, style, "after", counters, counter_stacks);
            if (pair.before != null or pair.after != null) {
                if (self.policy) |policy| if (depth >= policy.max_depth) return error.ResourceLimit;
                try self.generated_pairs.put(self.arena.allocator(), node, pair);
            }
        }
    }

    fn applyCounterReset(
        self: *Renderer,
        node: *dom.Node,
        counters: *std.StringHashMapUnmanaged(i64),
        counter_stacks: *std.StringHashMapUnmanaged(std.ArrayList(i64)),
    ) ![]CounterRestore {
        const value = (try self.cascadedProperty(node, "counter-reset", null)) orelse return &.{};
        if (std.mem.eql(u8, trim(value), "none")) return &.{};
        var restores: std.ArrayList(CounterRestore) = .empty;
        var tokens = std.mem.tokenizeAny(u8, value, " \t\r\n");
        var words: std.ArrayList([]const u8) = .empty;
        while (tokens.next()) |word| try words.append(self.arena.allocator(), word);
        var index: usize = 0;
        while (index < words.items.len) {
            const name = words.items[index];
            index += 1;
            if (!validCounterName(name)) {
                try self.unsupported("unsupported counter-reset syntax");
                return restores.items;
            }
            var initial: i64 = 0;
            if (index < words.items.len) {
                if (std.fmt.parseInt(i64, words.items[index], 10)) |number| {
                    initial = number;
                    index += 1;
                } else |_| {}
            }
            try restores.append(self.arena.allocator(), .{ .name = name, .old_value = counters.get(name) });
            try counters.put(self.arena.allocator(), try self.arena.allocator().dupe(u8, name), initial);
            const stored_name = try self.arena.allocator().dupe(u8, name);
            const entry = try counter_stacks.getOrPut(self.arena.allocator(), stored_name);
            if (!entry.found_existing) entry.value_ptr.* = .empty;
            try entry.value_ptr.append(self.arena.allocator(), initial);
        }
        return restores.items;
    }

    fn applyCounterIncrement(
        self: *Renderer,
        node: *dom.Node,
        counters: *std.StringHashMapUnmanaged(i64),
        counter_stacks: *std.StringHashMapUnmanaged(std.ArrayList(i64)),
    ) !void {
        const value = (try self.cascadedProperty(node, "counter-increment", null)) orelse return;
        if (std.mem.eql(u8, trim(value), "none")) return;
        var tokens = std.mem.tokenizeAny(u8, value, " \t\r\n");
        var words: std.ArrayList([]const u8) = .empty;
        while (tokens.next()) |word| try words.append(self.arena.allocator(), word);
        var index: usize = 0;
        while (index < words.items.len) {
            const name = words.items[index];
            index += 1;
            if (!validCounterName(name)) {
                try self.unsupported("unsupported counter-increment syntax");
                return;
            }
            var amount: i64 = 1;
            if (index < words.items.len) {
                if (std.fmt.parseInt(i64, words.items[index], 10)) |number| {
                    amount = number;
                    index += 1;
                } else |_| {}
            }
            const previous = counters.get(name) orelse 0;
            const next = std.math.add(i64, previous, amount) catch return error.ResourceLimit;
            try counters.put(self.arena.allocator(), try self.arena.allocator().dupe(u8, name), next);
            if (counter_stacks.getPtr(name)) |stack| {
                if (stack.items.len != 0) stack.items[stack.items.len - 1] = next;
            }
        }
    }

    fn generatedPseudo(
        self: *Renderer,
        node: *dom.Node,
        base: Style,
        pseudo: []const u8,
        counters: *std.StringHashMapUnmanaged(i64),
        counter_stacks: *std.StringHashMapUnmanaged(std.ArrayList(i64)),
    ) !?GeneratedContent {
        var matched = false;
        var pseudo_style = base.inherited();
        pseudo_style.display = .inline_flow;
        for ([_]bool{ false, true }) |important| {
            for (self.rules.items) |rule| {
                if (!selectorMatchesPseudo(node, rule.selector, pseudo)) continue;
                matched = true;
                try applyDeclarations(&pseudo_style, rule.declarations, base.font_size, important, true);
                try applyDeclarations(&pseudo_style, rule.declarations, base.font_size, important, false);
            }
        }
        if (!matched) return null;
        const raw = (try self.cascadedProperty(node, "content", pseudo)) orelse return null;
        const expanded = try self.expandGeneratedContent(node, raw, counters, counter_stacks);
        if (expanded.len == 0) return null;
        return .{ .text = expanded, .style = pseudo_style };
    }

    fn expandGeneratedContent(
        self: *Renderer,
        node: *dom.Node,
        value: []const u8,
        counters: *std.StringHashMapUnmanaged(i64),
        counter_stacks: *std.StringHashMapUnmanaged(std.ArrayList(i64)),
    ) ![]const u8 {
        const source = trim(value);
        if (std.mem.eql(u8, source, "none") or std.mem.eql(u8, source, "normal")) return "";
        var result: std.ArrayList(u8) = .empty;
        var cursor: usize = 0;
        while (cursor < source.len) {
            while (cursor < source.len and std.ascii.isWhitespace(source[cursor])) cursor += 1;
            if (cursor >= source.len) break;
            if (source[cursor] == '"' or source[cursor] == '\'') {
                const quote = source[cursor];
                cursor += 1;
                while (cursor < source.len and source[cursor] != quote) : (cursor += 1) {
                    if (source[cursor] == '\\' and cursor + 1 < source.len) cursor += 1;
                    try result.append(self.arena.allocator(), source[cursor]);
                }
                if (cursor >= source.len) {
                    try self.unsupported("unterminated generated content string");
                    return result.items;
                }
                cursor += 1;
                continue;
            }
            const open = std.mem.indexOfScalarPos(u8, source, cursor, '(') orelse {
                try self.unsupported("unsupported generated content token");
                return result.items;
            };
            const close = std.mem.indexOfScalarPos(u8, source, open + 1, ')') orelse {
                try self.unsupported("malformed generated content function");
                return result.items;
            };
            const function = trim(source[cursor..open]);
            const argument = trim(source[open + 1 .. close]);
            if (std.mem.eql(u8, function, "attr")) {
                const key = c.g_strndup(argument.ptr, argument.len) orelse return error.OutOfMemory;
                defer c.g_free(key);
                if (dom.getAttribute(node, key)) |attribute| {
                    defer freeGLibMemory(attribute);
                    try result.appendSlice(self.arena.allocator(), cString(attribute));
                }
            } else if (std.mem.eql(u8, function, "counter")) {
                var name = argument;
                if (std.mem.indexOfScalar(u8, name, ',')) |comma| name = trim(name[0..comma]);
                if (!validCounterName(name)) {
                    try self.unsupported("unsupported counter() syntax");
                    return result.items;
                }
                try result.appendSlice(self.arena.allocator(), try std.fmt.allocPrint(self.arena.allocator(), "{d}", .{counters.get(name) orelse 0}));
            } else if (std.mem.eql(u8, function, "counters")) {
                var parts = std.mem.splitScalar(u8, argument, ',');
                const name = trim(parts.next() orelse "");
                const raw_separator = parts.next() orelse "\".\"";
                if (!validCounterName(name)) {
                    try self.unsupported("unsupported counters() syntax");
                    return result.items;
                }
                const separator = trim(raw_separator);
                const separator_text = if (separator.len >= 2 and (separator[0] == '"' or separator[0] == '\''))
                    separator[1 .. separator.len - 1]
                else
                    ".";
                if (counter_stacks.get(name)) |stack| {
                    for (stack.items, 0..) |counter_value, index| {
                        if (index != 0) try result.appendSlice(self.arena.allocator(), separator_text);
                        try result.appendSlice(self.arena.allocator(), try std.fmt.allocPrint(self.arena.allocator(), "{d}", .{counter_value}));
                    }
                } else try result.append(self.arena.allocator(), '0');
            } else {
                try self.unsupported("unsupported generated content function");
                return result.items;
            }
            cursor = close + 1;
        }
        return result.items;
    }

    fn cascadedProperty(self: *Renderer, node: *dom.Node, name: []const u8, pseudo: ?[]const u8) !?[]const u8 {
        var selected: ?[]const u8 = null;
        var best_important = false;
        var best_specificity: usize = 0;
        var best_order: usize = 0;
        for (self.rules.items) |rule| {
            const matches = if (pseudo) |kind|
                selectorMatchesPseudo(node, rule.selector, kind)
            else
                selectorMatches(node, rule.selector);
            if (!matches) continue;
            const important_value = try cascadedDeclarationValue(rule.declarations, name, true);
            const value = important_value orelse (try cascadedDeclarationValue(rule.declarations, name, false)) orelse continue;
            const important = important_value != null;
            if (selected == null or (important and !best_important) or
                (important == best_important and (rule.specificity > best_specificity or
                    (rule.specificity == best_specificity and rule.order >= best_order))))
            {
                selected = value;
                best_important = important;
                best_specificity = rule.specificity;
                best_order = rule.order;
            }
        }
        if (pseudo != null) return selected;
        const inline_raw = dom.getAttribute(node, "style") orelse return selected;
        defer freeGLibMemory(inline_raw);
        const inline_css = try css_syntax.stripComments(self.arena.allocator(), cString(inline_raw));
        const inline_important = try cascadedDeclarationValue(inline_css, name, true);
        const inline_value = inline_important orelse (try cascadedDeclarationValue(inline_css, name, false));
        if (inline_value) |value| {
            if (!best_important or inline_important != null) return value;
        }
        return selected;
    }

    fn injectGeneratedNodes(self: *Renderer, nodes: ?*dom.Node) !void {
        var current = nodes;
        while (current) |node| : (current = node.next) {
            if (node.type != c.LXB_DOM_NODE_TYPE_ELEMENT) continue;
            try self.injectGeneratedNodes(node.first_child);
            const pair = self.generated_pairs.get(node) orelse continue;
            if (pair.before) |generated| try self.insertGeneratedNode(node, generated, true);
            if (pair.after) |generated| try self.insertGeneratedNode(node, generated, false);
        }
    }

    fn insertGeneratedNode(self: *Renderer, parent: *dom.Node, generated: GeneratedContent, before: bool) !void {
        const pseudo = dom.createElementFor(parent, "loom-generated") orelse return error.GeneratedContentAllocationFailed;
        errdefer dom.destroyNode(pseudo);
        const text_node = dom.createTextFor(pseudo, generated.text) orelse return error.GeneratedContentAllocationFailed;
        if (dom.appendChild(pseudo, text_node) == null) return error.GeneratedContentAllocationFailed;
        if (before and parent.first_child != null) {
            if (dom.insertBefore(parent.first_child, pseudo) == null) return error.GeneratedContentInsertionFailed;
        } else if (dom.appendChild(parent, pseudo) == null) return error.GeneratedContentInsertionFailed;
        try self.generated_styles.put(self.arena.allocator(), pseudo, generated.style);
    }

    fn styleFor(self: *Renderer, node: *dom.Node, parent: Style) !Style {
        if (self.generated_styles.get(node)) |pseudo_style| return pseudo_style;
        var style = parent.inherited();
        const tag = nodeTag(node);
        const direction = dom.getAttribute(node, "dir");
        defer if (direction != null) freeGLibMemory(direction);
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
        if (isCell(node)) style.padding = .{ .top = 0.75, .right = 0.75, .bottom = 0.75, .left = 0.75 };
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
            if (self.page.print_profile == .wkhtmltopdf) {
                const dark: Border = .{ .width = 0.75, .color = .{ .red = 154.0 / 255.0, .green = 154.0 / 255.0, .blue = 154.0 / 255.0 } };
                const light: Border = .{ .width = 0.75, .color = .{ .red = 238.0 / 255.0, .green = 238.0 / 255.0, .blue = 238.0 / 255.0 } };
                style.border = .{ .top = dark, .left = dark, .bottom = light, .right = light };
            }
            style.margin.top = style.font_size / 2;
            style.margin.bottom = style.font_size / 2;
        }
        if (tagEquals(node, "sub") or tagEquals(node, "sup")) {
            style.font_size *= 0.83;
            style.rise += parent.font_size * if (tagEquals(node, "sup")) @as(f64, 0.4) else -0.2;
        }
        if (tagEquals(node, "small")) style.font_size *= if (self.page.print_profile == .wkhtmltopdf) @as(f64, 5.0 / 6.0) else 0.83;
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
        const raw = dom.getAttribute(node, "style");
        defer if (raw != null) freeGLibMemory(raw);
        const inline_css = if (raw != null) try css_syntax.stripComments(self.arena.allocator(), cString(raw)) else null;
        if (inline_css) |css| try self.checkDeclarations(css, false);
        for ([_]bool{ true, false }) |fonts_only| {
            if (!fonts_only) {
                if (self.page.print_profile == .wkhtmltopdf) style.font_size = @max(0.75, @floor(style.font_size / 0.75) * 0.75);
                if (tag.len == 2 and tag[0] == 'h' and tag[1] >= '1' and tag[1] <= '6') {
                    const margins = [_]f64{ 0.67, 0.83, 1, 1.33, 1.67, 2.33 };
                    style.margin.top = style.font_size * margins[tag[1] - '1'];
                    style.margin.bottom = style.margin.top;
                } else if (tagEquals(node, "p") or tagEquals(node, "pre") or tagEquals(node, "ul") or tagEquals(node, "ol")) {
                    style.margin.top = style.font_size;
                    style.margin.bottom = style.font_size;
                }
            }
            for ([_]bool{ false, true }) |important| {
                for (self.rules.items) |rule| {
                    if (selectorMatches(node, rule.selector)) try applyDeclarations(&style, rule.declarations, parent.font_size, important, fonts_only);
                }
                if (inline_css) |css| try applyDeclarations(&style, css, parent.font_size, important, fonts_only);
            }
        }
        if (self.page.print_profile == .wkhtmltopdf) {
            inline for (.{ "margin", "padding" }) |field| {
                inline for (.{ "top", "right", "bottom", "left" }) |edge| {
                    const value = &@field(@field(style, field), edge);
                    value.* = @trunc(value.* / 0.75) * 0.75;
                }
            }
        }
        if (isCell(node) and style.border_collapse) {
            style.border.top.width /= 2;
            style.border.right.width /= 2;
            style.border.bottom.width /= 2;
            style.border.left.width /= 2;
        }
        try validateStyle(style);
        if (self.tagged_pdf and style.display != .none and style.opacity < 1)
            return error.UnsupportedPdfUaOpacity;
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

    fn appendNavigationRun(self: *Renderer, text: *InlineText, node: *dom.Node, start: usize, end: usize) !void {
        if (start == end) return;
        var href: ?[:0]const u8 = null;
        var destination: ?[:0]const u8 = null;
        var heading_level: ?usize = null;
        var current: ?*dom.Node = node;
        while (current) |element| : (current = element.parent) {
            if (element.type != c.LXB_DOM_NODE_TYPE_ELEMENT) continue;
            if (href == null and tagEquals(element, "a")) {
                if (dom.getAttribute(element, "href")) |raw| {
                    defer freeGLibMemory(raw);
                    const value = trim(cString(raw));
                    if (validPdfLink(value)) {
                        href = try self.arena.allocator().dupeSentinel(u8, value, 0);
                    }
                }
            }
            if (destination == null) {
                const tag = nodeTag(element);
                const heading = tag.len == 2 and tag[0] == 'h' and tag[1] >= '1' and tag[1] <= '6';
                if (!heading or try self.navigationContextSafe(element)) {
                    if (dom.getAttribute(element, "id")) |raw| {
                        defer freeGLibMemory(raw);
                        const value = trim(cString(raw));
                        if (value.len > 0) destination = try self.navigationName(value);
                    }
                }
            }
            const tag = nodeTag(element);
            if (heading_level == null and tag.len == 2 and tag[0] == 'h' and tag[1] >= '1' and tag[1] <= '6') {
                heading_level = tag[1] - '1';
                if (try self.navigationContextSafe(element) and destination == null) {
                    try self.indexDocumentOrder(element);
                    destination = try std.fmt.allocPrintSentinel(
                        self.arena.allocator(),
                        "loom-heading-{d}",
                        .{self.document_order.get(element) orelse 0},
                        0,
                    );
                }
                if (destination != null and try self.navigationContextSafe(element))
                    try self.registerOutline(element, destination.?, heading_level.?);
            }
        }
        if (href == null and destination == null) return;
        if (self.tagged_pdf and isAriaHidden(node)) return error.UnsupportedArtifactNavigation;
        try text.navigation_runs.append(self.arena.allocator(), .{
            .start = start,
            .end = end,
            .href = href,
            .destination = destination,
        });
    }

    fn navigationContextSafe(self: *Renderer, heading: *dom.Node) !bool {
        var current: ?*dom.Node = heading;
        while (current) |node| : (current = node.parent) {
            if (node.type != c.LXB_DOM_NODE_TYPE_ELEMENT or tagEquals(node, "body")) continue;
            const style = try self.styleFor(node, .{});
            if (style.position != .static or style.transform.count > 0 or isolatesStacking(style))
                return false;
        }
        return true;
    }

    fn registerOutline(self: *Renderer, node: *dom.Node, destination: [:0]const u8, level: usize) !void {
        if (self.outlined_nodes.contains(node)) return;
        const raw = dom.textContent(node) orelse return;
        defer freeGLibMemory(raw);
        var title: std.ArrayList(u8) = .empty;
        var words = std.mem.tokenizeAny(u8, cString(raw), " \t\r\n\x0c");
        while (words.next()) |word| {
            if (title.items.len > 0) try title.append(self.arena.allocator(), ' ');
            try title.appendSlice(self.arena.allocator(), word);
        }
        if (title.items.len == 0) return;
        try self.indexDocumentOrder(node);
        try self.outlines.append(self.arena.allocator(), .{
            .level = level,
            .title = try title.toOwnedSliceSentinel(self.arena.allocator(), 0),
            .destination = destination,
            .order = self.document_order.get(node) orelse 0,
        });
        try self.outlined_nodes.put(self.arena.allocator(), node, {});
    }

    fn expandTableOfContents(self: *Renderer, doc: *dom.Document) !bool {
        const root = dom.root(doc) orelse return error.EmptyHtmlDocument;
        var containers: std.ArrayList(*dom.Node) = .empty;
        try collectTocContainers(root, &containers, self.arena.allocator());
        if (containers.items.len == 0) return false;
        var headings: std.ArrayList(*dom.Node) = .empty;
        try collectTocHeadings(root, &headings, self.arena.allocator());
        if (headings.items.len == 0) return false;
        for (containers.items) |container| {
            if (container.first_child) |children| {
                dom.destroyNodes(children);
            }
            const list = dom.newChild(container, "ol") orelse return error.OutOfMemory;
            _ = dom.setAttribute(list, "class", "toc-list");
            var order: usize = 0;
            for (headings.items) |heading| {
                const tag = nodeTag(heading);
                if (tag.len != 2 or tag[0] != 'h' or tag[1] < '1' or tag[1] > '6') continue;
                var raw_id = dom.getAttribute(heading, "id");
                if (raw_id == null) {
                    try self.indexDocumentOrder(heading);
                    var suffix = self.document_order.get(heading) orelse order;
                    var generated: [:0]u8 = undefined;
                    while (true) {
                        generated = try std.fmt.allocPrintSentinel(
                            self.arena.allocator(),
                            "zhtml2pdf-toc-{d}",
                            .{suffix},
                            0,
                        );
                        if (!documentHasId(dom.documentFromNode(heading), generated)) break;
                        suffix += 1;
                    }
                    if (dom.setAttribute(heading, "id", generated.ptr) == null) return error.OutOfMemory;
                    raw_id = dom.getAttribute(heading, "id") orelse return error.OutOfMemory;
                }
                const raw_id_value = raw_id orelse return error.OutOfMemory;
                defer freeGLibMemory(raw_id_value);
                const id = cString(raw_id_value);
                const title = dom.textContent(heading) orelse return error.OutOfMemory;
                defer freeGLibMemory(title);
                const entry = dom.newChild(list, "li") orelse return error.OutOfMemory;
                const class_name = try std.fmt.allocPrintSentinel(
                    self.arena.allocator(),
                    "toc-entry toc-level-{d}",
                    .{tag[1] - '0'},
                    0,
                );
                _ = dom.setAttribute(entry, "class", class_name.ptr);
                const link = dom.newChild(entry, "a") orelse return error.OutOfMemory;
                const href = try std.fmt.allocPrintSentinel(self.arena.allocator(), "#{s}", .{id}, 0);
                _ = dom.setAttribute(link, "href", href.ptr);
                if (dom.appendChild(link, dom.createTextFor(link, cString(title)) orelse return error.OutOfMemory) == null)
                    return error.HtmlTableOfContentsFailed;
                const separator = dom.createTextFor(entry, "\u{00a0}\u{2026}\u{00a0}") orelse return error.OutOfMemory;
                if (dom.appendChild(entry, separator) == null) return error.HtmlTableOfContentsFailed;
                const page = dom.newChild(entry, "span") orelse return error.OutOfMemory;
                _ = dom.setAttribute(page, "class", "toc-page-number");
                _ = dom.setAttribute(page, "data-toc-target", raw_id_value);
                if (dom.appendChild(page, dom.createTextFor(page, "1") orelse return error.OutOfMemory) == null)
                    return error.HtmlTableOfContentsFailed;
                order += 1;
            }
            const generated = dom.textContent(container) orelse return error.HtmlTableOfContentsFailed;
            defer freeGLibMemory(generated);
            if (cString(generated).len == 0 and headings.items.len > 0)
                return error.HtmlTableOfContentsFailed;
        }
        self.needs_page_count = true;
        return true;
    }

    fn updateTableOfContents(self: *Renderer, doc: *dom.Document) !bool {
        const root = dom.root(doc) orelse return error.EmptyHtmlDocument;
        return self.updateTocPageNumbers(root);
    }

    fn updateTocPageNumbers(self: *Renderer, nodes: ?*dom.Node) !bool {
        var changed = false;
        var current = nodes;
        while (current) |node| : (current = node.next) {
            if (node.type == c.LXB_DOM_NODE_TYPE_ELEMENT and tagEquals(node, "span")) {
                if (dom.getAttribute(node, "data-toc-target")) |raw| {
                    defer freeGLibMemory(raw);
                    const destination = try self.navigationName(cString(raw));
                    const page = self.destination_pages.get(destination) orelse 1;
                    var buffer: [21]u8 = undefined;
                    const expected = try std.fmt.bufPrintSentinel(&buffer, "{d}", .{page}, 0);
                    const actual = dom.textContent(node);
                    const differs = if (actual) |content|
                        !std.mem.eql(u8, cString(content), expected)
                    else
                        true;
                    if (actual) |content| freeGLibMemory(content);
                    if (differs) {
                        if (node.first_child) |children| {
                            dom.destroyNodes(children);
                        }
                        const text = dom.createTextFor(node, expected) orelse return error.OutOfMemory;
                        if (dom.appendChild(node, text) == null)
                            return error.HtmlTableOfContentsFailed;
                        changed = true;
                    }
                }
            }
            if (node.first_child != null and try self.updateTocPageNumbers(node.first_child)) changed = true;
        }
        return changed;
    }

    fn appendInline(self: *Renderer, text: *InlineText, node: *dom.Node, parent: Style) anyerror!void {
        if (node.type == c.LXB_DOM_NODE_TYPE_TEXT or node.type == c.LXB_DOM_NODE_TYPE_CDATA_SECTION) {
            const content = dom.nodeText(node);
            const upper = if (parent.uppercase) c.g_utf8_strup(content.ptr, @intCast(content.len)) else null;
            defer c.g_free(upper);
            if (parent.uppercase and upper == null) return error.OutOfMemory;
            const rendered = if (upper != null) cString(upper) else content;
            const start = text.text.items.len;
            if (parent.preserve_whitespace) {
                for (rendered) |byte| try text.text.append(self.arena.allocator(), byte);
                text.pending_space = false;
                try self.addTextAttributes(text, parent, start, text.text.items.len);
                try self.appendNavigationRun(text, node, start, text.text.items.len);
                return;
            }
            for (rendered) |byte| {
                if (std.ascii.isWhitespace(byte)) {
                    text.pending_space = text.text.items.len > 0 and text.text.items[text.text.items.len - 1] != '\n';
                } else {
                    if (text.pending_space) try text.text.append(self.arena.allocator(), ' ');
                    try text.text.append(self.arena.allocator(), if (parent.uppercase) std.ascii.toUpper(byte) else byte);
                    text.pending_space = false;
                }
            }
            try self.addTextAttributes(text, parent, start, text.text.items.len);
            try self.appendNavigationRun(text, node, start, text.text.items.len);
            return;
        }
        if (node.type != c.LXB_DOM_NODE_TYPE_ELEMENT) return;
        const style = try self.styleFor(node, parent);
        if (style.display == .none) return;
        if (style.footnote) {
            for (self.deferred_footnotes.items) |existing| {
                if (existing.source_node == node) {
                    try self.appendInlineObject(text, .{ .footnote = existing }, 12, 8, 7);
                    return;
                }
            }
            const note = try self.layoutNode(node, parent, text.available_width, null);
            note.footnote_index = self.footnote_count + 1;
            self.footnote_count += 1;
            try self.deferred_footnotes.append(self.arena.allocator(), note);
            try self.appendInlineObject(text, .{ .footnote = note }, 12, 8, 7);
            return;
        }
        try self.validateFixedStackingParent(node, style);
        if (style.display == .inline_flow and
            (style.opacity < 1 or style.isolation or style.position == .relative))
        {
            const available_width = @max(1, text.available_width);
            if (try self.intrinsicWidth(node, parent, true) > available_width) {
                std.log.warn("unsupported CSS: positioned inline stacking item exceeds its line width", .{});
                return error.UnsupportedCss;
            }
            const width = @min(available_width, @max(1, try self.intrinsicWidth(node, parent, false)));
            const box = try self.layoutNode(node, parent, width, width);
            try self.indexDocumentOrder(node);
            box.document_order = self.document_order.get(node) orelse 0;
            if (box.children.items.len == 1 and box.children.items[0].kind == .text and
                box.children.items[0].layout != null and
                c.pango_layout_get_line_count(box.children.items[0].layout.?) > 1)
            {
                try self.appendInlineStackingFragments(text, box);
                return;
            }
            if (box.children.items.len > 1 or (box.children.items.len == 1 and
                (box.children.items[0].kind != .text or box.children.items[0].layout == null or
                    c.pango_layout_get_line_count(box.children.items[0].layout.?) != 1)))
            {
                std.log.warn("unsupported CSS: positioned inline stacking item must fit in one text line", .{});
                return error.UnsupportedCss;
            }
            try self.positionDescendants(box, box, 0, 0, true);
            const baseline = (try boxBaseline(box)) orelse (box.height + style.margin.bottom);
            try self.appendInlineObject(text, .{ .box = .{ .value = box, .baseline = baseline } }, @max(0, width + style.margin.horizontal()), @max(0, box.height + style.margin.vertical()), baseline + style.margin.top);
            return;
        }
        if (style.display == .inline_block) {
            const box = try self.layoutNode(node, parent, text.available_width, null);
            try self.positionDescendants(box, box, 0, 0, true);
            const baseline = (try boxBaseline(box)) orelse (box.height + style.margin.bottom);
            const width = if (text.intrinsic and box.preferred_width > 0) box.preferred_width else box.width;
            try self.appendInlineObject(text, .{ .box = .{ .value = box, .baseline = baseline } }, @max(0, width + style.margin.horizontal()), @max(0, box.height + style.margin.vertical()), baseline + style.margin.top);
            return;
        }
        if (tagEquals(node, "img") or tagEquals(node, "svg")) {
            const image = try self.placeImage(node, style, text.available_width);
            const height = @max(0, image.height + style.margin.vertical());
            try self.appendInlineObject(text, .{ .image = image }, @max(0, image.width + style.margin.horizontal()), height, height);
            return;
        }
        if (tagEquals(node, "br")) {
            if (self.page.print_profile == .wkhtmltopdf and text.pending_space) try text.text.append(self.arena.allocator(), ' ');
            try text.text.append(self.arena.allocator(), '\n');
            text.pending_space = false;
            return;
        }
        if (style.float_right) {
            try text.text.append(self.arena.allocator(), '\t');
            text.pending_space = false;
        }
        var child: ?*dom.Node = node.first_child;
        while (child) |item| : (child = item.next) try self.appendInline(text, item, style);
    }

    fn appendInlineObject(self: *Renderer, text: *InlineText, object: InlineObject, width: f64, height: f64, baseline: f64) !void {
        if (text.pending_space) try text.text.append(self.arena.allocator(), ' ');
        text.pending_space = false;
        const start = text.text.items.len;
        try text.text.appendSlice(self.arena.allocator(), "\xef\xbf\xbc");
        const stored = try self.arena.allocator().create(InlineObject);
        stored.* = object;
        switch (object) {
            .box => |inline_box| {
                if (inline_box.value.style.position == .relative and inline_box.value.style.z_index_set)
                    text.has_inline_stacking = true;
            },
            .image => {},
            .footnote => {},
        }
        const rectangle: c.PangoRectangle = .{ .x = 0, .y = -(try pangoUnits(baseline)), .width = try pangoUnits(width), .height = try pangoUnits(height) };
        var ink = rectangle;
        switch (object) {
            .image => |image| {
                ink.x = try pangoUnits(image.style.margin.left);
                ink.y = -(try pangoUnits(image.height + image.style.margin.bottom));
                ink.width = try pangoUnits(image.width);
                ink.height = try pangoUnits(image.height);
            },
            .box => |value| {
                ink.x = try pangoUnits(value.value.style.margin.left);
                ink.y = -(try pangoUnits(value.baseline));
                ink.width = try pangoUnits(value.value.width);
                ink.height = try pangoUnits(value.value.height);
            },
            .footnote => {
                ink.x = 0;
                ink.y = -try pangoUnits(height);
                ink.width = try pangoUnits(width);
                ink.height = try pangoUnits(height);
            },
        }
        const attr: *c.PangoAttribute = @ptrCast(c.pango_attr_shape_new_with_data(&ink, &rectangle, stored, null, null) orelse return error.PangoAttributeCreationFailed);
        attr.start_index = @intCast(start);
        attr.end_index = @intCast(text.text.items.len);
        c.pango_attr_list_insert(text.attrs, attr);
    }

    fn appendInlineStackingFragments(self: *Renderer, text: *InlineText, source: *Box) !void {
        const style = source.style;
        if (style.position != .relative or !style.z_index_set or
            style.transform.count > 0 or style.margin.horizontal() != 0 or style.margin.vertical() != 0 or
            style.padding.horizontal() != 0 or style.padding.vertical() != 0 or
            style.border.horizontal() != 0 or style.border.vertical() != 0 or
            (style.alignment != .left and style.alignment != .start))
        {
            std.log.warn("unsupported CSS: fragmented inline stacking requires relative z-index, start/left alignment, and no margin, padding, border or transform", .{});
            return error.UnsupportedCss;
        }
        const child = source.children.items[0];
        if (child.has_inline_stacking) {
            std.log.warn("unsupported CSS: nested fragmented inline stacking contexts", .{});
            return error.UnsupportedCss;
        }
        const layout = child.layout orelse return error.InvalidInlineLayout;
        const line_count: usize = @intCast(c.pango_layout_get_line_count(layout));
        if (line_count < 2) return error.InvalidInlineLayout;
        const iter = c.pango_layout_get_iter(layout) orelse return error.PangoLayoutIterationFailed;
        defer c.pango_layout_iter_free(iter);
        for (0..line_count) |line_index| {
            var logical: c.PangoRectangle = undefined;
            c.pango_layout_iter_get_line_extents(iter, null, &logical);
            const line_x = @as(f64, @floatFromInt(logical.x)) / pango_scale;
            const line_y = @as(f64, @floatFromInt(logical.y)) / pango_scale;
            const line_width = @as(f64, @floatFromInt(logical.width)) / pango_scale;
            const line_height = @as(f64, @floatFromInt(logical.height)) / pango_scale;
            const baseline = @as(f64, @floatFromInt(c.pango_layout_iter_get_baseline(iter))) / pango_scale - line_y;
            const fragment = try self.newBox(style);
            fragment.width = line_width;
            fragment.height = line_height;
            fragment.document_order = source.document_order;
            fragment.source_node = source.source_node;
            const fragment_text = try self.arena.allocator().create(Box);
            fragment_text.* = child.*;
            fragment_text.x = -line_x;
            fragment_text.y = -line_y;
            fragment_text.inline_fragment_line = line_index;
            fragment_text.stacking_line_pages = .empty;
            try fragment.children.append(self.arena.allocator(), fragment_text);
            try self.appendInlineObject(text, .{ .box = .{ .value = fragment, .baseline = baseline } }, line_width, line_height, baseline);
            if (line_index + 1 < line_count) {
                try text.text.append(self.arena.allocator(), '\n');
                text.pending_space = false;
                if (c.pango_layout_iter_next_line(iter) == 0) return error.PangoLayoutIterationFailed;
            }
        }
    }

    fn addTextAttributes(self: *Renderer, text: *InlineText, style: Style, start: usize, end: usize) !void {
        if (start == end) return;
        if (self.page.print_profile == .wkhtmltopdf) try text.runs.append(self.arena.allocator(), .{ .start = start, .end = end, .style = style });
        const family = try self.fontFamilies(style.font_family);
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
        if (self.page.print_profile == .wkhtmltopdf) {
            const attr = c.pango_attr_font_features_new("kern=0,liga=0,clig=0") orelse return error.PangoAttributeCreationFailed;
            attr.*.start_index = @intCast(start);
            attr.*.end_index = @intCast(end);
            c.pango_attr_list_insert(text.attrs, attr);
        }
    }

    fn fontFamilies(self: *Renderer, list: []const u8) ![:0]const u8 {
        if (self.font_families.get(list)) |families| return families;
        var result: std.ArrayList(u8) = .empty;
        var families = std.mem.splitScalar(u8, list, ',');
        while (families.next()) |item| {
            const family = std.mem.trim(u8, item, " \t\r\n\"'");
            if (family.len == 0) continue;
            if (result.items.len > 0) try result.append(self.arena.allocator(), ',');
            const alias = try normalizedFontFamily(self.arena.allocator(), family);
            const resolved = if (std.ascii.eqlIgnoreCase(family, "Arial") or
                std.ascii.eqlIgnoreCase(family, "Helvetica"))
                "Nimbus Sans"
            else
                self.font_aliases.get(alias) orelse family;
            try result.appendSlice(self.arena.allocator(), resolved);
        }
        if (result.items.len == 0) try result.appendSlice(self.arena.allocator(), "serif");
        const normalized = try result.toOwnedSliceSentinel(self.arena.allocator(), 0);
        if (self.page.print_profile != .wkhtmltopdf) return normalized;
        const pattern = c.FcNameParse(normalized.ptr) orelse return error.FontMatchFailed;
        defer c.FcPatternDestroy(pattern);
        const font_config = self.font_config;
        const config = if (font_config) |value| value else null;
        if (c.FcConfigSubstitute(config, pattern, c.FcMatchPattern) == 0) return error.FontMatchFailed;
        c.FcDefaultSubstitute(pattern);
        var status: c.FcResult = undefined;
        const matched = c.FcFontMatch(config, pattern, &status) orelse return error.FontMatchFailed;
        defer c.FcPatternDestroy(matched);
        var name: [*c]c.FcChar8 = null;
        if (c.FcPatternGetString(matched, "family", 0, &name) != c.FcResultMatch or name == null) return error.FontMatchFailed;
        const resolved = try std.fmt.allocPrintSentinel(self.arena.allocator(), "{s},{s},Droid Sans Fallback", .{ std.mem.span(name), normalized }, 0);
        try self.font_families.put(self.arena.allocator(), try self.arena.allocator().dupe(u8, list), resolved);
        return resolved;
    }

    fn getFontMap(self: *Renderer) !*c.PangoFontMap {
        if (self.font_map) |font_map| {
            if (self.font_config) |config| pango_fc_font_map_set_config(font_map, config);
            return font_map;
        }
        const font_map = c.pango_cairo_font_map_new_for_font_type(c.CAIRO_FONT_TYPE_FT) orelse
            return error.PangoFontMapCreationFailed;
        self.font_map = font_map;
        if (self.font_config) |config| pango_fc_font_map_set_config(font_map, config);
        return font_map;
    }

    fn getFontConfig(self: *Renderer) !*c.FcConfig {
        if (self.font_config) |config| return config;
        const config = c.FcInitLoadConfig() orelse return error.FontConfigCreationFailed;
        self.font_config = config;
        return config;
    }

    fn fontDescription(self: *Renderer, style: Style) !*c.PangoFontDescription {
        const description = c.pango_font_description_new() orelse return error.PangoFontCreationFailed;
        errdefer c.pango_font_description_free(description);
        c.pango_font_description_set_family(description, try self.fontFamilies(style.font_family));
        c.pango_font_description_set_absolute_size(description, style.font_size * pango_scale);
        c.pango_font_description_set_weight(description, if (style.bold) c.PANGO_WEIGHT_BOLD else c.PANGO_WEIGHT_NORMAL);
        c.pango_font_description_set_style(description, if (style.italic) c.PANGO_STYLE_ITALIC else c.PANGO_STYLE_NORMAL);
        return description;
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
        const description = try self.fontDescription(style);
        defer c.pango_font_description_free(description);
        c.pango_layout_set_font_description(layout, description);
        c.pango_layout_set_width(layout, if (width < 0 or style.nowrap) -1 else try pangoUnits(@max(1, width)));
        c.pango_layout_set_wrap(layout, c.PANGO_WRAP_WORD);
        c.pango_layout_set_alignment(layout, switch (style.alignment) {
            .left => c.PANGO_ALIGN_LEFT,
            .center => c.PANGO_ALIGN_CENTER,
            .right => c.PANGO_ALIGN_RIGHT,
            .start => if (direction == c.PANGO_DIRECTION_RTL) c.PANGO_ALIGN_RIGHT else c.PANGO_ALIGN_LEFT,
            .end => if (direction == c.PANGO_DIRECTION_RTL) c.PANGO_ALIGN_LEFT else c.PANGO_ALIGN_RIGHT,
            .justify => if (direction == c.PANGO_DIRECTION_RTL) c.PANGO_ALIGN_RIGHT else c.PANGO_ALIGN_LEFT,
        });
        c.pango_layout_set_justify(layout, if (style.alignment == .justify) 1 else 0);
        c.pango_layout_set_text(layout, text.text.items.ptr, @intCast(text.text.items.len));
        c.pango_layout_set_justify_last_line(layout, @intFromBool(text.justify_last_line));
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
        if (self.page.print_profile == .wkhtmltopdf) try self.recordPrintMetrics(layout, text, style, context, description);
        return layout;
    }

    fn printFontMetrics(font: *c.PangoFont, style: Style) !struct { ascent: f64, descent: f64 } {
        const metrics = c.pango_font_get_metrics(font, null) orelse return error.PangoFontCreationFailed;
        defer c.pango_font_metrics_unref(metrics);
        const unit = pango_scale * 0.75;
        const ascent = @ceil(@as(f64, @floatFromInt(c.pango_font_metrics_get_ascent(metrics))) / unit);
        const descent = @ceil(@as(f64, @floatFromInt(c.pango_font_metrics_get_descent(metrics))) / unit);
        const natural = @max(ascent + descent, @round(@as(f64, @floatFromInt(c.pango_font_metrics_get_height(metrics))) / unit));
        const height = if (style.line_height_points) |points|
            @trunc(points / 0.75)
        else if (style.line_height > 0)
            @trunc(style.font_size * style.line_height / 0.75)
        else
            natural;
        const baseline = @floor(ascent + (height - ascent - descent) / 2);
        return .{ .ascent = baseline * 0.75 + style.rise, .descent = (height - baseline) * 0.75 - style.rise };
    }

    fn recordPrintMetrics(self: *Renderer, layout: *c.PangoLayout, text: InlineText, style: Style, context: *c.PangoContext, description: *c.PangoFontDescription) !void {
        // Keep unrounded wrapping widths separate from Qt's integer inline advances.
        var logical_width: c_int = 0;
        var logical_height: c_int = 0;
        c.pango_layout_get_size(layout, &logical_width, &logical_height);
        const font = c.pango_context_load_font(context, description) orelse return error.PangoFontCreationFailed;
        defer c.g_object_unref(font);
        const strut = try printFontMetrics(font, style);
        var lines: std.ArrayList(LineGeometry) = .empty;
        const iter = c.pango_layout_get_iter(layout) orelse return error.PangoLayoutIterationFailed;
        defer c.pango_layout_iter_free(iter);
        var y: f64 = 0;
        var ascent = strut.ascent;
        var descent = strut.descent;
        var line_width: f64 = 0;
        var current = c.pango_layout_iter_get_line_readonly(iter);
        var line_rect: c.PangoRectangle = undefined;
        c.pango_layout_iter_get_line_extents(iter, null, &line_rect);
        while (true) {
            const run = c.pango_layout_iter_get_run(iter);
            if (run != null) {
                const item = run.*.item.*;
                var run_style = style;
                for (text.runs.items) |range| {
                    if (item.offset >= range.start and item.offset < range.end) {
                        run_style = range.style;
                        break;
                    }
                }
                var shape: ?*c.PangoAttrShape = null;
                var attrs = item.analysis.extra_attrs;
                while (attrs != null) : (attrs = attrs.*.next) {
                    const attr: *c.PangoAttribute = @ptrCast(@alignCast(attrs.*.data));
                    if (attr.klass.*.type == c.PANGO_ATTR_SHAPE) shape = @ptrCast(@alignCast(attr));
                }
                if (shape) |object| {
                    ascent = @max(ascent, -@as(f64, @floatFromInt(object.logical_rect.y)) / pango_scale);
                    descent = @max(descent, @as(f64, @floatFromInt(object.logical_rect.y + object.logical_rect.height)) / pango_scale);
                } else if (item.analysis.font != null) {
                    const run_description = try self.fontDescription(run_style);
                    defer c.pango_font_description_free(run_description);
                    const requested_font = c.pango_context_load_font(context, run_description) orelse return error.PangoFontCreationFailed;
                    defer c.g_object_unref(requested_font);
                    const metrics = try printFontMetrics(requested_font, run_style);
                    ascent = @max(ascent, metrics.ascent);
                    descent = @max(descent, metrics.descent);
                    try quantizePrintAdvances(run, text.text.items, run_style);
                }
                line_width += @as(f64, @floatFromInt(c.pango_glyph_string_get_width(run.*.glyphs))) / pango_scale;
            }
            const more = c.pango_layout_iter_next_run(iter) != 0;
            const next = if (more) c.pango_layout_iter_get_line_readonly(iter) else null;
            if (!more or next != current) {
                const height = @ceil((ascent + descent) / 0.75) * 0.75;
                const layout_width = c.pango_layout_get_width(layout);
                const line_x = if (c.pango_layout_get_alignment(layout) == c.PANGO_ALIGN_RIGHT and layout_width >= 0)
                    @max(0, @as(f64, @floatFromInt(layout_width)) / pango_scale - line_width)
                else
                    @as(f64, @floatFromInt(line_rect.x)) / pango_scale;
                try lines.append(self.arena.allocator(), .{ .x = line_x, .y = y, .baseline = y + ascent, .height = height });
                y += height;
                ascent = strut.ascent;
                descent = strut.descent;
                line_width = 0;
                current = next;
                if (more) c.pango_layout_iter_get_line_extents(iter, null, &line_rect);
            }
            if (!more) break;
        }
        const geometry = try self.arena.allocator().create(LayoutGeometry);
        geometry.* = .{ .lines = try lines.toOwnedSlice(self.arena.allocator()), .width = @as(f64, @floatFromInt(logical_width)) / pango_scale, .height = y };
        c.g_object_set_data(@ptrCast(@alignCast(layout)), "loom-print-metrics", geometry);
    }

    fn quantizePrintAdvances(run: *c.PangoGlyphItem, text: []const u8, style: Style) !void {
        const glyphs = run.glyphs;
        if (glyphs.*.num_glyphs == 0) return;
        const infos: [*]c.zhtml2pdf_pango_glyph_info = @ptrCast(@alignCast(glyphs.*.glyphs.?));
        const clusters: [*]c_int = @ptrCast(glyphs.*.log_clusters.?);
        const unit = pango_scale * 0.75;
        var word: f64 = 0;
        var measured: f64 = 0;
        var painted: i64 = 0;
        const spacing = try pangoUnits(style.letter_spacing);
        var leading_end: usize = @intCast(run.item.*.offset);
        const snap_leading = (leading_end >= 2 and std.mem.eql(u8, text[leading_end - 2 .. leading_end], "\xc2\xa0")) or
            (leading_end >= 3 and std.mem.eql(u8, text[leading_end - 3 .. leading_end], "\xef\xbf\xbc"));
        const run_end = leading_end + @as(usize, @intCast(run.item.*.length));
        while (leading_end < run_end and std.ascii.isWhitespace(text[leading_end])) : (leading_end += 1) {}
        for (0..@intCast(glyphs.*.num_glyphs)) |index| {
            const glyph = &infos[index].geometry;
            // Qt paints 26.6 advances but measures words and spaces in whole CSS pixels.
            glyph.*.width = std.math.cast(c_int, @divFloor(@as(i64, glyph.*.width) - spacing, 12) * 12 + spacing) orelse return error.LayoutTooLarge;
            const offset: usize = @intCast(run.item.*.offset + clusters[index]);
            if (snap_leading and offset < leading_end) glyph.*.width = try pangoUnits(@round(@as(f64, @floatFromInt(glyph.*.width)) / unit) * 0.75);
            painted += glyph.*.width;
            const space = offset < text.len and (std.ascii.isWhitespace(text[offset]) or std.mem.startsWith(u8, text[offset..], "\xc2\xa0"));
            const advance = @as(f64, @floatFromInt(glyph.*.width)) / unit;
            if (space) {
                measured += @round(word) + @round(advance);
                word = 0;
            } else word += advance;
        }
        measured += @round(word);
        const last = &infos[@intCast(glyphs.*.num_glyphs - 1)].geometry.width;
        last.* = std.math.cast(c_int, @as(i64, last.*) + try pangoUnits(measured * 0.75) - painted) orelse return error.LayoutTooLarge;
    }

    fn flushInline(self: *Renderer, box: *Box, text: *InlineText, width: f64, y: *f64, previous_margin: *f64) !void {
        if (text.text.items.len == 0) return;
        y.* += previous_margin.*;
        previous_margin.* = 0;
        const child = try self.newBox(box.style.inherited());
        child.kind = .text;
        child.has_inline_stacking = text.has_inline_stacking;
        child.navigation_runs = try self.arena.allocator().dupe(NavigationRun, text.navigation_runs.items);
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

    fn flushFlowInline(self: *Renderer, box: *Box, text: *InlineText, width: f64, y: *f64, previous_margin: *f64, floats: []const FloatArea) !void {
        if (floats.len == 0) return self.flushInline(box, text, width, y, previous_margin);
        if (text.text.items.len == 0) return;
        y.* += previous_margin.*;
        previous_margin.* = 0;
        var consumed: usize = 0;
        while (consumed < text.text.items.len) {
            var bounds = floatBounds(floats, y.*, width);
            while (bounds.right <= bounds.left and bounds.next_bottom != null) {
                y.* = bounds.next_bottom.?;
                bounds = floatBounds(floats, y.*, width);
            }
            const remaining = try self.inlineSlice(text.*, consumed, text.text.items.len);
            defer c.pango_attr_list_unref(remaining.attrs);
            const available = @max(1, bounds.right - bounds.left);
            const layout = try self.createLayout(remaining, box.style, available);
            if (bounds.next_bottom == null) {
                const child = try self.newBox(box.style.inherited());
                child.kind = .text;
                child.has_inline_stacking = remaining.has_inline_stacking;
                child.navigation_runs = try self.arena.allocator().dupe(NavigationRun, remaining.navigation_runs.items);
                child.layout = layout;
                child.x = bounds.left;
                child.y = y.*;
                child.width = available;
                child.height = layoutSize(layout).height;
                try box.children.append(self.arena.allocator(), child);
                y.* += child.height;
                break;
            }
            const line = c.pango_layout_get_line_readonly(layout, 0) orelse return error.PangoLayoutIterationFailed;
            var length: usize = @intCast(c.pango_layout_line_get_length(line));
            const rest = text.text.items[consumed..];
            var advance = length;
            if (advance < rest.len and rest[advance] == '\n') advance += 1;
            if (advance == 0) return error.PangoLayoutIterationFailed;
            while (length > 0 and (rest[length - 1] == '\r' or rest[length - 1] == '\n')) length -= 1;
            var fragment = try self.inlineSlice(text.*, consumed, consumed + length);
            fragment.justify_last_line = advance < rest.len and (advance == 0 or rest[advance - 1] != '\n');
            defer c.pango_attr_list_unref(fragment.attrs);
            const child = try self.newBox(box.style.inherited());
            child.kind = .text;
            child.has_inline_stacking = fragment.has_inline_stacking;
            child.navigation_runs = try self.arena.allocator().dupe(NavigationRun, fragment.navigation_runs.items);
            child.layout = try self.createLayout(fragment, child.style, available);
            child.x = bounds.left;
            child.y = y.*;
            child.width = available;
            child.height = layoutSize(child.layout.?).height;
            try box.children.append(self.arena.allocator(), child);
            y.* += child.height;
            consumed += advance;
            if (!box.style.preserve_whitespace)
                while (consumed < text.text.items.len and text.text.items[consumed] == ' ') : (consumed += 1) {};
        }
        c.pango_attr_list_unref(text.attrs);
        text.* = try self.newInline();
        text.available_width = width;
    }

    fn inlineSlice(self: *Renderer, text: InlineText, start: usize, end: usize) !InlineText {
        var result = text;
        result.text = .empty;
        result.text.items = text.text.items[start..end];
        result.text.capacity = end - start;
        result.attrs = c.pango_attr_list_copy(text.attrs) orelse return error.OutOfMemory;
        errdefer c.pango_attr_list_unref(result.attrs);
        if (start != 0) c.pango_attr_list_update(result.attrs, 0, @intCast(start), 0);
        result.runs = .empty;
        for (text.runs.items) |run| {
            if (run.end <= start or run.start >= end) continue;
            try result.runs.append(self.arena.allocator(), .{
                .start = @max(start, run.start) - start,
                .end = @min(end, run.end) - start,
                .style = run.style,
            });
        }
        result.navigation_runs = .empty;
        for (text.navigation_runs.items) |run| {
            if (run.end <= start or run.start >= end) continue;
            try result.navigation_runs.append(self.arena.allocator(), .{
                .start = @max(start, run.start) - start,
                .end = @min(end, run.end) - start,
                .href = run.href,
                .destination = run.destination,
            });
        }
        return result;
    }

    fn layoutNode(self: *Renderer, node: *dom.Node, parent: Style, available: f64, forced_width: ?f64) anyerror!*Box {
        return self.layoutFlowNode(node, parent, available, forced_width, &.{});
    }

    fn layoutFlowNode(self: *Renderer, node: *dom.Node, parent: Style, available: f64, forced_width: ?f64, exclusions: []const FloatArea) anyerror!*Box {
        const style = try self.styleFor(node, parent);
        const box = try self.newBox(style);
        box.source_node = node;
        box.page_scope = node.parent != null and tagEquals(node.parent.?, "body");
        if (style.running_name) |name| {
            try self.running_elements.put(self.arena.allocator(), try self.arena.allocator().dupe(u8, name), node);
            return box;
        }
        if (style.string_name) |name| {
            const raw = dom.textContent(node) orelse null;
            if (raw) |value| {
                defer freeGLibMemory(value);
                try self.named_strings.put(
                    self.arena.allocator(),
                    try self.arena.allocator().dupe(u8, name),
                    try self.arena.allocator().dupe(u8, trim(cString(value))),
                );
            }
        }
        if (style.display == .none) return box;
        if (self.tagged_pdf and tagEquals(node, "li") and style.list_inside)
            return error.UnsupportedPdfUaInsideList;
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
        else if (style.display == .inline_block or style.position == .absolute or style.float_left or style.float_right)
            @min(outer_available, try self.intrinsicWidth(node, parent, false))
        else
            outer_available;
        box.width = @max(extra + 1, box.width);
        if (self.page.print_profile == .wkhtmltopdf and style.display == .inline_block and style.width == null) {
            box.preferred_width = @ceil(box.width / 0.75) * 0.75;
            const minimum = @ceil((try self.intrinsicWidth(node, parent, true)) / 0.75) * 0.75;
            const preferred = if (style.position == .absolute) @ceil(box.width / 0.75) * 0.75 else @floor(box.width / 0.75) * 0.75;
            box.width = @max(minimum, preferred);
        }
        if (style.min_width) |width| box.width = @max(box.width, width.resolve(available) + if (style.border_box) @as(f64, 0) else extra);
        if (style.max_width) |width| box.width = @max(extra + 1, @min(box.width, width.resolve(available) + if (style.border_box) @as(f64, 0) else extra));
        const content_width = @max(1, box.width - extra);
        const left = style.padding.left + style.border.left.width;
        const top = style.padding.top + style.border.top.width;
        const extra_y = style.padding.vertical() + style.border.vertical();
        if (try parseBarcode(self, node)) |barcode| {
            const defaults = barcodes.defaultSize(barcode.symbology);
            const barcode_width = if (style.width) |width| width.resolve(available) else defaults.width + extra;
            const barcode_height = if (style.height) |height| height.resolve(defaults.height) else defaults.height + extra_y;
            box.width = @max(extra + 1, barcode_width);
            box.height = @max(extra_y + 1, barcode_height);
            box.barcode = barcode;
            return box;
        }
        if (try parseFormControl(self, node)) |form| {
            const width = if (style.width) |value| value.resolve(available) else 180 + extra;
            const height = if (style.height) |value| value.resolve(28) else if (form.multiline) 72 + extra_y else 24 + extra_y;
            box.width = @max(extra + 1, width);
            box.height = @max(extra_y + 1, height);
            box.form = form;
            return box;
        }
        if (tagEquals(node, "img") or tagEquals(node, "svg")) {
            box.image = try self.placeImage(node, style, available);
            box.width = box.image.?.width;
            box.height = box.image.?.height;
            return box;
        } else if (tagEquals(node, "table")) {
            try self.layoutTable(box, node, content_width);
        } else if (style.display == .flex or style.display == .grid) {
            try self.layoutColumns(box, node, content_width);
        } else if (style.multi_column_count > 1 or style.multi_column_width != null) {
            try self.layoutMultiColumns(box, node, style, content_width);
        } else {
            var y: f64 = 0;
            var previous_margin: f64 = 0;
            var floats: std.ArrayList(FloatArea) = .empty;
            for (exclusions) |area| {
                var local = area;
                local.left -= left;
                local.right -= left;
                local.top -= top;
                local.bottom -= top;
                try floats.append(self.arena.allocator(), local);
            }
            var text = try self.newInline();
            text.available_width = content_width;
            defer c.pango_attr_list_unref(text.attrs);
            if (tagEquals(node, "li") and style.list_inside) {
                try text.text.appendSlice(self.arena.allocator(), try self.listLabel(node));
                try text.text.append(self.arena.allocator(), ' ');
                try self.addTextAttributes(&text, style, 0, text.text.items.len);
            }
            var child: ?*dom.Node = node.first_child;
            while (child) |item| : (child = item.next) {
                const child_style = if (item.type == c.LXB_DOM_NODE_TYPE_ELEMENT) try self.styleFor(item, style) else style.inherited();
                if (item.type == c.LXB_DOM_NODE_TYPE_ELEMENT and child_style.display == .none) continue;
                if (item.type == c.LXB_DOM_NODE_TYPE_ELEMENT) try self.validateFixedStackingParent(item, child_style);
                if (item.type == c.LXB_DOM_NODE_TYPE_ELEMENT) {
                    if (child_style.running_name) |name| {
                        try self.running_elements.put(
                            self.arena.allocator(),
                            try self.arena.allocator().dupe(u8, name),
                            item,
                        );
                        continue;
                    }
                }
                if (item.type == c.LXB_DOM_NODE_TYPE_ELEMENT and child_style.footnote) {
                    const note = try self.layoutFlowNode(item, style, content_width, null, &.{});
                    self.footnote_count += 1;
                    note.footnote_index = self.footnote_count;
                    try box.children.append(self.arena.allocator(), note);
                    const marker = try std.fmt.allocPrint(self.arena.allocator(), "[{d}]", .{self.footnote_count});
                    try text.text.appendSlice(self.arena.allocator(), marker);
                    try self.addTextAttributes(&text, style, text.text.items.len - marker.len, text.text.items.len);
                    continue;
                }
                if (item.type == c.LXB_DOM_NODE_TYPE_ELEMENT and child_style.position == .absolute) {
                    try box.absolute_nodes.append(self.arena.allocator(), .{ .node = item, .parent = style, .y = y });
                    continue;
                }
                if (item.type == c.LXB_DOM_NODE_TYPE_ELEMENT and child_style.position == .fixed) {
                    if (style.transform.count > 0 and style.display != .inline_flow) {
                        try box.absolute_nodes.append(self.arena.allocator(), .{
                            .node = item,
                            .parent = style,
                            .y = y,
                        });
                    } else {
                        try self.collectFixedBox(item, node, style, child_style);
                    }
                    continue;
                }
                if (item.type == c.LXB_DOM_NODE_TYPE_ELEMENT and (child_style.float_left or child_style.float_right)) {
                    try self.flushFlowInline(box, &text, content_width, &y, &previous_margin, floats.items);
                    var float_y = y + previous_margin;
                    for (floats.items) |area| float_y = @max(float_y, area.top);
                    clearFloats(floats.items, child_style, &float_y);
                    const float_box = try self.layoutNode(item, style, content_width, null);
                    const outer_width = float_box.width + float_box.style.margin.horizontal();
                    var bounds = floatBounds(floats.items, float_y, content_width);
                    while (outer_width > bounds.right - bounds.left and bounds.next_bottom != null) {
                        float_y = bounds.next_bottom.?;
                        bounds = floatBounds(floats.items, float_y, content_width);
                    }
                    const outer_x = if (child_style.float_right) @max(bounds.left, bounds.right - outer_width) else bounds.left;
                    float_box.x = outer_x + float_box.style.margin.left;
                    float_box.y = float_y + float_box.style.margin.top;
                    try floats.append(self.arena.allocator(), .{
                        .left = outer_x,
                        .right = outer_x + outer_width,
                        .top = float_y,
                        .bottom = float_y + @max(0, float_box.height + float_box.style.margin.vertical()),
                        .side = if (child_style.float_right) .right else .left,
                    });
                    try box.children.append(self.arena.allocator(), float_box);
                    continue;
                }
                if (item.type != c.LXB_DOM_NODE_TYPE_ELEMENT or child_style.display == .inline_flow or child_style.display == .inline_block) {
                    try self.appendInline(&text, item, style);
                } else {
                    try self.flushFlowInline(box, &text, content_width, &y, &previous_margin, floats.items);
                    clearFloats(floats.items, child_style, &y);
                    const estimated_y = y + @max(previous_margin, child_style.margin.top);
                    var child_exclusions: std.ArrayList(FloatArea) = .empty;
                    for (floats.items) |area| {
                        if (area.bottom <= estimated_y) continue;
                        var local = area;
                        local.left -= child_style.margin.left;
                        local.right -= child_style.margin.left;
                        local.top -= estimated_y;
                        local.bottom -= estimated_y;
                        try child_exclusions.append(self.arena.allocator(), local);
                    }
                    const child_box = try self.layoutFlowNode(item, style, content_width, null, child_exclusions.items);
                    const collapse = self.page.print_profile == .wkhtmltopdf and style.display == .block and
                        style.position != .absolute and style.position != .fixed and !isCell(node);
                    if (collapse and box.children.items.len == 0 and y == 0 and top == 0) {
                        box.style.margin.top = collapseMargins(box.style.margin.top, child_box.style.margin.top);
                    } else {
                        y += if (self.page.print_profile == .wkhtmltopdf)
                            collapseMargins(previous_margin, child_box.style.margin.top)
                        else
                            @max(previous_margin, child_box.style.margin.top);
                    }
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
            try self.flushFlowInline(box, &text, content_width, &y, &previous_margin, floats.items);
            if (self.page.print_profile == .wkhtmltopdf and style.display == .block and
                style.position != .absolute and style.position != .fixed and !isCell(node) and
                style.padding.bottom + style.border.bottom.width == 0 and style.height == null and style.min_height == null)
            {
                box.style.margin.bottom = collapseMargins(box.style.margin.bottom, previous_margin);
                box.height = y;
            } else box.height = y + previous_margin;
            // A formatting context contains its floats; ordinary blocks allow them to protrude.
            if (tagEquals(node, "body") or isCell(node) or style.display == .inline_block or
                style.float_left or style.float_right or style.position == .absolute or style.position == .fixed)
                for (floats.items) |area| {
                    box.height = @max(box.height, area.bottom);
                };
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
        if (tagEquals(node, "li") and !style.list_inside) {
            var text = try self.newInline();
            defer c.pango_attr_list_unref(text.attrs);
            const label = try self.listLabel(node);
            try text.text.appendSlice(self.arena.allocator(), label);
            try self.addTextAttributes(&text, style, 0, label.len);
            var marker_style = style.inherited();
            marker_style.alignment = .right;
            box.marker = try self.createLayout(text, marker_style, 24);
        }
        for (style.background_images[0..style.background_count], 0..) |maybe_background, index| {
            if (maybe_background) |background| box.background_images[index] = try self.images.?.load(background.source);
        }
        return box;
    }

    fn listLabel(self: *Renderer, node: *dom.Node) ![]const u8 {
        return if (tagEquals(node.parent, "ol"))
            try std.fmt.allocPrint(self.arena.allocator(), "{d}.", .{listIndex(node)})
        else
            "\xe2\x80\xa2";
    }

    fn positionDescendants(self: *Renderer, box: *Box, containing: *Box, origin_x: f64, origin_y: f64, hoist_static: bool) anyerror!void {
        return self.positionDescendantsWithContaining(box, containing, origin_x, origin_y, hoist_static, null);
    }

    fn positionDescendantsWithContaining(self: *Renderer, box: *Box, containing: *Box, origin_x: f64, origin_y: f64, hoist_static: bool, outer: ?OuterContaining) anyerror!void {
        const positioned = box == containing or box.style.position != .static or box.style.transform.count > 0;
        const container = if (positioned) box else containing;
        const dx = if (positioned) 0 else origin_x;
        const dy = if (positioned) 0 else origin_y;
        const may_hoist = if (positioned) true else hoist_static and box.style.transform.count == 0 and box.kind == .block;
        const owner_can_hoist = box != container and may_hoist and
            (self.recording_enabled or container.height <= self.page.height - self.page.margin.vertical()) and
            canOwnStacking(container.style);
        const accessible_context = owner_can_hoist or (box == container and
            (canOwnStacking(box.style) or (outer != null and
                (box.style.position == .absolute or box.style.position == .relative))));
        for (box.children.items) |child| {
            const auto_relative_owner = child.style.position == .relative and
                !child.style.z_index_set and child.style.transform.count == 0 and !isolatesStacking(child.style) and
                hasPositionedOrTransformedDescendant(child) and accessible_context;
            const transformed_owner = child.style.transform.count > 0 and
                !isGridOrFlexStackingItem(box, child) and
                (child.style.position == .static or (child.style.position == .relative and !child.style.z_index_set)) and
                accessible_context;
            const isolated_owner = isolatesStacking(child.style) and child.style.transform.count == 0 and
                !isGridOrFlexStackingItem(box, child) and
                (child.style.position == .static or (child.style.position == .relative and !child.style.z_index_set));
            if (isolated_owner and !accessible_context) {
                std.log.warn("unsupported CSS: isolation requires an accessible stacking context", .{});
                return error.UnsupportedCss;
            }
            const static_isolated_context = isolatesStacking(child.style) and child.style.position == .static and child.style.transform.count == 0;
            if (static_isolated_context and hasUnsupportedStackingItemDescendant(child, true)) {
                std.log.warn("unsupported CSS: isolated context has unsupported descendants", .{});
                return error.UnsupportedCss;
            }
            if (isGridOrFlexStackingItem(box, child)) {
                const container_is_context = box.style.position == .fixed or box.style.transform.count > 0 or isolatesStacking(box.style) or
                    (box.style.position != .static and box.style.z_index_set) or
                    (box == container and box.style.position == .static);
                if ((!container_is_context and !owner_can_hoist) or hasUnsupportedStackingItemDescendant(child, true)) {
                    std.log.warn("unsupported CSS: grid or flex item stacking requires an accessible stacking context and supported descendants", .{});
                    return error.UnsupportedCss;
                }
            }
            if (outer != null and child.style.position == .relative and !child.style.z_index_set) {
                if (!owner_can_hoist and !(box == container and
                    (box == outer.?.stacking_root or box.style.position == .absolute or box.style.position == .relative or canOwnStacking(box.style))))
                {
                    std.log.warn("unsupported CSS: relative auto z-index descendant has no accessible stacking context", .{});
                    return error.UnsupportedCss;
                }
                child.auto_stacking_child = true;
            }
            if (auto_relative_owner) child.auto_stacking_child = true;
            if (transformed_owner) child.auto_stacking_child = true;
            if (isolated_owner) child.auto_stacking_child = true;
            if (isDirectStackingChild(box, child)) {
                if (child.source_node) |node| {
                    try self.indexDocumentOrder(node);
                    child.document_order = self.document_order.get(node) orelse 0;
                }
                if (owner_can_hoist and
                    (child.style.position == .relative or child.auto_stacking_child or
                        (isGridOrFlexStackingItem(box, child) and box.style.transform.count == 0)))
                {
                    child.nested_stacking_owner = container;
                    if (isGridOrFlexStackingItem(box, child) or child.auto_stacking_child) child.requires_stacking_owner = true;
                    try container.nested_stacking_children.append(self.arena.allocator(), .{ .box = child, .x = dx + child.x, .y = dy + child.y });
                }
            }
            if (isGridOrFlexStackingItem(box, child) or static_isolated_context)
                try self.positionDescendantsWithContaining(child, child, 0, 0, true, .{
                    .box = if (child.style.transform.count > 0) child else if (box.style.transform.count > 0) box else if (outer != null and container == outer.?.stacking_root) outer.?.box else container,
                    .stacking_root = child,
                    .x = if (child.style.transform.count > 0) 0 else if (box.style.transform.count > 0) child.x else dx + child.x + if (outer != null and container == outer.?.stacking_root) outer.?.x else @as(f64, 0),
                    .y = if (child.style.transform.count > 0) 0 else if (box.style.transform.count > 0) child.y else dy + child.y + if (outer != null and container == outer.?.stacking_root) outer.?.y else @as(f64, 0),
                })
            else
                try self.positionDescendantsWithContaining(child, container, dx + child.x, dy + child.y, may_hoist, outer);
            if (auto_relative_owner) {
                const relative_x = if (child.style.left) |left| left.resolve(child.width) else if (child.style.right) |right| -right.resolve(child.width) else 0;
                const relative_y = if (child.style.top) |top| top.resolve(child.height) else if (child.style.bottom) |bottom| -bottom.resolve(child.height) else 0;
                try self.promoteAutoPositionedDescendants(container, child, dx + child.x + relative_x, dy + child.y + relative_y);
            }
        }
        for (box.absolute_nodes.items) |pending| {
            const outside = if (outer) |value| if (container == value.stacking_root) value else null else null;
            const containing_box = if (outside) |value| value.box else container;
            const offset_x = if (outside) |value| value.x else 0;
            const offset_y = if (outside) |value| value.y else 0;
            const width = @max(1, containing_box.width - containing_box.style.border.horizontal());
            const height = @max(0, containing_box.height - containing_box.style.border.vertical());
            const style = try self.styleFor(pending.node, pending.parent);
            const forced_width = if (style.width == null and style.left != null and style.right != null)
                @max(1, width - style.left.?.resolve(width) - style.right.?.resolve(width) - style.margin.horizontal())
            else
                null;
            const child = try self.layoutNode(pending.node, pending.parent, width, forced_width);
            try self.indexDocumentOrder(pending.node);
            child.document_order = self.document_order.get(pending.node) orelse 0;
            child.x = containing_box.style.border.left.width - offset_x + if (style.left) |left|
                left.resolve(width) + style.margin.left
            else if (style.right) |right|
                width - right.resolve(width) - child.width - style.margin.right
            else
                dx + offset_x + box.style.padding.left + style.margin.left;
            child.y = containing_box.style.border.top.width - offset_y + if (style.top) |top|
                top.resolve(height) + style.margin.top
            else if (style.bottom) |bottom|
                height - bottom.resolve(height) - child.height - style.margin.bottom
            else
                dy + offset_y + box.style.padding.top + pending.y + style.margin.top;
            try self.positionDescendantsWithContaining(child, child, 0, 0, true, outer);
            if (!style.z_index_set and style.transform.count == 0 and !isolatesStacking(style) and
                (outer != null or container.style.position == .fixed or (container.style.position != .static and container.style.z_index_set) or isolatesStacking(container.style)))
                try self.promoteAutoPositionedDescendants(container, child, child.x, child.y);
            try container.positioned_children.append(self.arena.allocator(), child);
        }
    }

    fn promoteAutoPositionedDescendants(self: *Renderer, owner: *Box, box: *Box, x: f64, y: f64) !void {
        if (hasUnsupportedStackingItemDescendant(box, true) or
            (box.height > self.page.height - self.page.margin.vertical() and hasPositionedOrTransformedDescendant(box)))
        {
            std.log.warn("unsupported CSS: auto z-index absolute descendant cannot promote its stacking children", .{});
            return error.UnsupportedCss;
        }
        for (box.positioned_children.items) |child| {
            if (!child.style.z_index_set and child.style.transform.count == 0 and
                !isolatesStacking(child.style) and hasPositionedOrTransformedDescendant(child))
                try self.promoteAutoPositionedDescendants(owner, child, x + child.x, y + child.y);
            child.nested_stacking_owner = owner;
            child.requires_stacking_owner = true;
            try owner.nested_stacking_children.append(self.arena.allocator(), .{ .box = child, .x = x + child.x, .y = y + child.y });
        }
        for (box.nested_stacking_children.items) |nested| {
            nested.box.nested_stacking_owner = owner;
            nested.box.requires_stacking_owner = true;
            try owner.nested_stacking_children.append(self.arena.allocator(), .{ .box = nested.box, .x = x + nested.x, .y = y + nested.y });
        }
        box.nested_stacking_children.clearRetainingCapacity();
        for (box.children.items) |child| {
            if (child.nested_stacking_owner != null) continue;
            const auto_relative = child.style.position == .relative and !child.style.z_index_set and
                child.style.transform.count == 0 and !isolatesStacking(child.style);
            if (!auto_relative and !isDirectStackingChild(box, child)) continue;
            if (auto_relative) {
                if (child.source_node) |node| {
                    try self.indexDocumentOrder(node);
                    child.document_order = self.document_order.get(node) orelse 0;
                }
                child.auto_stacking_child = true;
                if (hasPositionedOrTransformedDescendant(child)) {
                    const relative_x = if (child.style.left) |left| left.resolve(child.width) else if (child.style.right) |right| -right.resolve(child.width) else 0;
                    const relative_y = if (child.style.top) |top| top.resolve(child.height) else if (child.style.bottom) |bottom| -bottom.resolve(child.height) else 0;
                    try self.promoteAutoPositionedDescendants(owner, child, x + child.x + relative_x, y + child.y + relative_y);
                }
            }
            child.nested_stacking_owner = owner;
            child.requires_stacking_owner = true;
            try owner.nested_stacking_children.append(self.arena.allocator(), .{ .box = child, .x = x + child.x, .y = y + child.y });
        }
    }

    fn indexDocumentOrder(self: *Renderer, node: *dom.Node) !void {
        if (self.document_order.count() != 0) return;
        const root = dom.root(dom.documentFromNode(node)) orelse return error.EmptyHtmlDocument;
        var current: ?*dom.Node = root;
        var index: usize = 0;
        while (current) |item| {
            try self.document_order.put(self.arena.allocator(), item, index);
            index += 1;
            if (item.first_child) |child| {
                current = child;
                continue;
            }
            var cursor = item;
            while (cursor != root and cursor.next == null) cursor = cursor.parent orelse return error.EmptyHtmlDocument;
            current = if (cursor == root) null else cursor.next;
        }
    }

    fn indexImageLabelTargets(self: *Renderer, root: *dom.Node) !void {
        var current: ?*dom.Node = root;
        while (current) |item| {
            if (item.type == c.LXB_DOM_NODE_TYPE_ELEMENT) {
                if (dom.getAttribute(item, "id")) |id| {
                    defer freeGLibMemory(id);
                    if (cString(id).len != 0) {
                        const entry = try self.image_label_targets.getOrPut(self.arena.allocator(), cString(id));
                        if (!entry.found_existing) {
                            entry.key_ptr.* = try self.arena.allocator().dupe(u8, cString(id));
                            entry.value_ptr.* = item;
                        }
                    }
                }
            }
            if (item.first_child) |child| {
                current = child;
                continue;
            }
            var cursor = item;
            while (cursor != root and cursor.next == null) cursor = cursor.parent orelse return error.EmptyHtmlDocument;
            current = if (cursor == root) null else cursor.next;
        }
    }

    fn substitutePageCounters(self: *Renderer, node: *dom.Node, parent: Style) anyerror!bool {
        if (node.type != c.LXB_DOM_NODE_TYPE_ELEMENT) return false;
        const style = try self.styleFor(node, parent);
        if (style.display == .none) return false;
        if (pageCounterKind(node)) |kind| {
            if (kind == .total) self.needs_page_count = true;
            var buffer: [21]u8 = undefined;
            const value = try std.fmt.bufPrintSentinel(&buffer, "{d}", .{if (kind == .total) self.total_pages else self.diagnostics.pages}, 0);
            const text = dom.createTextFor(node, value) orelse return error.OutOfMemory;
            if (node.first_child) |children| {
                dom.destroyNodes(children);
            }
            if (dom.appendChild(node, text) == null) {
                dom.destroyNode(text);
                return error.HtmlCounterSubstitutionFailed;
            }
            return true;
        }
        var found = false;
        var child: ?*dom.Node = node.first_child;
        while (child) |item| : (child = item.next) {
            if (try self.substitutePageCounters(item, style)) found = true;
        }
        return found;
    }

    fn placeImage(self: *Renderer, node: *dom.Node, style: Style, available: f64) !*PlacedImage {
        var source: *image_io.Image = undefined;
        if (tagEquals(node, "svg")) {
            const bytes = try dom.serializeSvg(self.arena.allocator(), node);
            defer self.arena.allocator().free(bytes);
            source = try self.images.?.loadBytes(bytes, bytes);
        } else {
            const raw = dom.getAttribute(node, "src") orelse return error.InvalidImageSource;
            defer freeGLibMemory(raw);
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
        if (self.page.print_profile == .wkhtmltopdf) {
            width = @trunc(width / 0.75) * 0.75;
            height = @trunc(height / 0.75) * 0.75;
        }
        _ = try pangoUnits(width + extra_x);
        _ = try pangoUnits(height + extra_y);
        if (width < 0 or height < 0) return error.InvalidImageDimensions;
        const image = try self.arena.allocator().create(PlacedImage);
        image.* = .{ .source = source, .source_node = node, .style = style, .width = width + extra_x, .height = height + extra_y };
        return image;
    }

    fn intrinsicWidth(self: *Renderer, node: *dom.Node, parent: Style, minimum: bool) anyerror!f64 {
        if (node.type == c.LXB_DOM_NODE_TYPE_TEXT or node.type == c.LXB_DOM_NODE_TYPE_CDATA_SECTION) {
            var inline_text = try self.newInline();
            defer c.pango_attr_list_unref(inline_text.attrs);
            try self.appendInline(&inline_text, node, parent);
            const size = layoutSize(try self.createLayout(inline_text, parent, if (minimum) 1 else -1));
            return if (minimum) size.measured_width else size.width;
        }
        const style = try self.styleFor(node, parent);
        if (style.display == .none) return 0;
        if (tagEquals(node, "img") or tagEquals(node, "svg")) return (try self.placeImage(node, style, self.page.width - self.page.margin.horizontal())).width;
        var text = try self.newInline();
        text.intrinsic = true;
        text.available_width = if (minimum) 1 else self.page.width - self.page.margin.horizontal();
        defer c.pango_attr_list_unref(text.attrs);
        var width: f64 = 0;
        var child: ?*dom.Node = node.first_child;
        while (child) |item| : (child = item.next) {
            if (item.type == c.LXB_DOM_NODE_TYPE_ELEMENT) {
                const child_style = try self.styleFor(item, style);
                if (child_style.display == .none or child_style.position == .absolute or child_style.position == .fixed) continue;
            }
            if (item.type == c.LXB_DOM_NODE_TYPE_ELEMENT and !isInlineTag(nodeTag(item))) {
                if (text.text.items.len > 0) {
                    const size = layoutSize(try self.createLayout(text, style, if (minimum) 1 else -1));
                    width = @max(width, if (minimum) size.measured_width else size.width);
                    const replacement = try self.newInline();
                    c.pango_attr_list_unref(text.attrs);
                    text = replacement;
                }
                width = @max(width, try self.intrinsicWidth(item, style, minimum));
            } else try self.appendInline(&text, item, style);
        }
        if (text.text.items.len > 0) {
            const size = layoutSize(try self.createLayout(text, style, if (minimum) 1 else -1));
            width = @max(width, if (minimum) size.measured_width else size.width);
        }
        const extra = style.padding.horizontal() + style.border.horizontal();
        width += extra;
        if (style.width) |specified| {
            if (!specified.percent) width = specified.value + if (style.border_box) @as(f64, 0) else extra;
        }
        if (style.min_width) |specified| {
            if (!specified.percent) width = @max(width, specified.value + if (style.border_box) @as(f64, 0) else extra);
        }
        if (style.max_width) |specified| {
            if (!specified.percent) width = @min(width, specified.value + if (style.border_box) @as(f64, 0) else extra);
        }
        return @max(extra, width);
    }

    fn layoutColumns(self: *Renderer, box: *Box, node: *dom.Node, width: f64) !void {
        const Item = struct { node: *dom.Node, style: Style, index: usize };
        var nodes: std.ArrayList(Item) = .empty;
        var child: ?*dom.Node = node.first_child;
        while (child) |item| : (child = item.next) {
            if (item.type == c.LXB_DOM_NODE_TYPE_ELEMENT) {
                const style = try self.styleFor(item, box.style);
                if (style.display == .none) continue;
                try self.validateFixedStackingParent(item, style);
                if (style.position == .absolute) {
                    try box.absolute_nodes.append(self.arena.allocator(), .{ .node = item, .parent = box.style, .y = 0 });
                    continue;
                }

                if (style.position == .fixed) {
                    if (box.style.transform.count > 0 and box.style.display != .inline_flow) {
                        try box.absolute_nodes.append(self.arena.allocator(), .{
                            .node = item,
                            .parent = box.style,
                            .y = 0,
                        });
                    } else {
                        try self.collectFixedBox(item, node, box.style, style);
                    }
                    continue;
                }
                try nodes.append(self.arena.allocator(), .{ .node = item, .style = style, .index = nodes.items.len });
            } else if (item.type == c.LXB_DOM_NODE_TYPE_TEXT and trim(dom.nodeText(item)).len != 0) {
                try nodes.append(self.arena.allocator(), .{ .node = item, .style = box.style.inherited(), .index = nodes.items.len });
            }
        }
        if (nodes.items.len == 0) return;
        // The unique source index preserves equal-order items without a large stable-sort stack buffer.
        std.mem.sortUnstable(Item, nodes.items, {}, struct {
            fn less(_: void, a: Item, b: Item) bool {
                return if (a.style.order == b.style.order) a.index < b.index else a.style.order < b.style.order;
            }
        }.less);
        if (box.style.display == .grid)
            return self.layoutGrid(box, nodes.items, width);
        return self.layoutFlex(box, nodes.items, width);
    }

    fn layoutMultiColumns(self: *Renderer, box: *Box, node: *dom.Node, style: Style, width: f64) !void {
        const count = if (style.multi_column_width) |column_width|
            @max(@as(usize, 1), @as(usize, @intFromFloat(@floor(width / @max(1, column_width.resolve(width) + style.multi_column_gap)))))
        else
            style.multi_column_count;
        const bounded_count = @min(@max(@as(usize, 1), count), 12);
        const gap = style.multi_column_gap;
        const column_width = @max(1, (width - gap * @as(f64, @floatFromInt(bounded_count - 1))) / @as(f64, @floatFromInt(bounded_count)));
        var children: std.ArrayList(*Box) = .empty;
        defer children.deinit(self.arena.allocator());
        var child: ?*dom.Node = node.first_child;
        var total_height: f64 = 0;
        while (child) |item| : (child = item.next) {
            if (item.type != c.LXB_DOM_NODE_TYPE_ELEMENT) continue;
            const child_style = try self.styleFor(item, style);
            if (child_style.display == .none) continue;
            const rendered = try self.layoutFlowNode(item, style, column_width, null, &.{});
            total_height += rendered.height + rendered.style.margin.vertical();
            try children.append(self.arena.allocator(), rendered);
        }
        const target = total_height / @as(f64, @floatFromInt(bounded_count));
        var column: usize = 0;
        var y: f64 = 0;
        var max_y: f64 = 0;
        for (children.items) |rendered| {
            const required = rendered.height + rendered.style.margin.vertical();
            if (column + 1 < bounded_count and y > 0 and y + required > target * 1.08) {
                column += 1;
                y = 0;
            }
            rendered.x = @as(f64, @floatFromInt(column)) * (column_width + gap) + rendered.style.margin.left;
            rendered.y = y + rendered.style.margin.top;
            y += required;
            max_y = @max(max_y, y);
            try box.children.append(self.arena.allocator(), rendered);
        }
        box.height = max_y + box.style.padding.vertical() + box.style.border.vertical();
    }

    fn layoutItem(self: *Renderer, node: *dom.Node, parent: Style, width: f64) !*Box {
        if (node.type == c.LXB_DOM_NODE_TYPE_ELEMENT) return self.layoutNode(node, parent, width, width);
        const box = try self.newBox(parent.inherited());
        var text = try self.newInline();
        defer c.pango_attr_list_unref(text.attrs);
        try self.appendInline(&text, node, parent);
        box.kind = .text;
        box.navigation_runs = try self.arena.allocator().dupe(NavigationRun, text.navigation_runs.items);
        box.layout = try self.createLayout(text, box.style, width);
        box.width = width;
        box.height = layoutSize(box.layout.?).height;
        return box;
    }

    fn layoutFlex(self: *Renderer, box: *Box, items: anytype, width: f64) !void {
        const column = box.style.flex_direction == .column or box.style.flex_direction == .column_reverse;
        const reverse = (box.style.flex_direction == .row_reverse or box.style.flex_direction == .column_reverse) !=
            (!column and box.style.direction == .rtl);
        const main_gap = if (column) box.style.row_gap orelse box.style.gap else box.style.column_gap orelse box.style.gap;
        const cross_gap = if (column) box.style.column_gap orelse box.style.gap else box.style.row_gap orelse box.style.gap;
        const main_limit = if (column)
            (if (box.style.height) |height| @max(0, height.resolve(self.page.height - self.page.margin.vertical()) -
                if (box.style.border_box) box.style.padding.vertical() + box.style.border.vertical() else @as(f64, 0)) else std.math.inf(f64))
        else
            width;
        const FlexItem = struct { basis: f64, size: f64, minimum: f64, maximum: f64, margin: f64, frozen: bool = false, box: ?*Box = null };
        const sizes = try self.arena.allocator().alloc(FlexItem, items.len);
        for (items, 0..) |item, i| {
            const style = item.style;
            const extra = if (column) style.padding.vertical() + style.border.vertical() else style.padding.horizontal() + style.border.horizontal();
            const natural = if (column) blk: {
                const initial = try self.layoutItem(item.node, box.style, @max(1, flexCrossWidth(style, width)));
                break :blk initial.height;
            } else try self.intrinsicWidth(item.node, box.style, false);
            const dimension = if (column) style.height else style.width;
            const reference = if (std.math.isFinite(main_limit)) main_limit else natural;
            const basis = if (style.flex_basis) |basis| basis.resolve(reference) + (if (style.border_box) @as(f64, 0) else extra) else if (dimension) |value| value.resolve(reference) + (if (style.border_box) @as(f64, 0) else extra) else natural;
            const minimum_length = if (column) style.min_height else style.min_width;
            const minimum = if (minimum_length) |value| @max(extra, value.resolve(reference) + (if (style.border_box) @as(f64, 0) else extra)) else if (column) extra else @max(extra, try self.intrinsicWidth(item.node, box.style, true));
            const maximum = if (!column and style.max_width != null) @max(minimum, style.max_width.?.resolve(width) + (if (style.border_box) @as(f64, 0) else extra)) else std.math.inf(f64);
            sizes[i] = .{ .basis = @max(extra, basis), .size = std.math.clamp(basis, minimum, maximum), .minimum = minimum, .maximum = maximum, .margin = if (column) style.margin.vertical() else style.margin.horizontal() };
        }
        var start: usize = 0;
        var cross: f64 = 0;
        const FlexLine = struct { first: usize, last: usize };
        var lines: std.ArrayList(FlexLine) = .empty;
        while (start < items.len) {
            var end = start;
            var hypothetical: f64 = 0;
            while (end < items.len) : (end += 1) {
                const next = hypothetical + sizes[end].size + sizes[end].margin + (if (end == start) @as(f64, 0) else main_gap);
                if (end > start and box.style.flex_wrap != .nowrap and next > main_limit) break;
                hypothetical = next;
            }
            const count = end - start;
            const limit = if (std.math.isFinite(main_limit)) main_limit else hypothetical;
            for (0..count + 1) |_| {
                var used = main_gap * @as(f64, @floatFromInt(count - 1));
                for (sizes[start..end]) |size| used += size.size + size.margin;
                const free = limit - used;
                var weight: f64 = 0;
                for (sizes[start..end], items[start..end]) |size, item| {
                    if (!size.frozen) weight += if (free >= 0) item.style.flex_grow else item.style.flex_shrink * size.basis;
                }
                if (@abs(free) < 0.0001 or weight == 0) break;
                var clamped = false;
                for (sizes[start..end], items[start..end]) |*size, item| {
                    if (size.frozen) continue;
                    const factor = if (free >= 0) item.style.flex_grow else item.style.flex_shrink * size.basis;
                    const proposed = size.size + free * factor / weight;
                    size.size = std.math.clamp(proposed, size.minimum, size.maximum);
                    if (size.size != proposed) {
                        size.frozen = true;
                        clamped = true;
                    }
                }
                if (!clamped) break;
            }
            var used = main_gap * @as(f64, @floatFromInt(count - 1));
            var cross_size: f64 = 0;
            var baseline: f64 = 0;
            for (sizes[start..end], items[start..end]) |*size, item| {
                used += size.size + size.margin;
                size.box = try self.layoutItem(item.node, box.style, if (column) @max(1, flexCrossWidth(item.style, width)) else size.size);
                if (column) size.box.?.height = size.size;
                cross_size = @max(cross_size, if (column) size.box.?.width + item.style.margin.horizontal() else size.box.?.height + item.style.margin.vertical());
                if (!column and (item.style.align_self orelse box.style.align_items) == .baseline)
                    baseline = @max(baseline, (try boxBaseline(size.box.?)) orelse size.box.?.height);
            }
            if (box.style.flex_wrap == .nowrap) {
                if (column) {
                    cross_size = width;
                } else if (box.style.height) |height| {
                    cross_size = @max(cross_size, height.resolve(self.page.height - self.page.margin.vertical()) - if (box.style.border_box) box.style.padding.vertical() + box.style.border.vertical() else @as(f64, 0));
                }
            }
            const spare = @max(0, limit - used);
            const spacing = distributedSpace(box.style, spare, count);
            var main = spacing.offset;
            const first_child = box.children.items.len;
            for (sizes[start..end], items[start..end]) |size, item| {
                const child = size.box.?;
                const alignment = item.style.align_self orelse box.style.align_items;
                const cross_margin = if (column) item.style.margin.horizontal() else item.style.margin.vertical();
                if (alignment == .stretch and (if (column) item.style.width == null else item.style.height == null)) {
                    if (column) child.width = @max(1, cross_size - cross_margin) else child.height = @max(0, cross_size - cross_margin);
                }
                const child_cross = if (column) child.width else child.height;
                const offset = switch (alignment) {
                    .end => @max(0, cross_size - child_cross - cross_margin),
                    .center => @max(0, (cross_size - child_cross - cross_margin) / 2),
                    .baseline => if (column) @as(f64, 0) else baseline - ((try boxBaseline(child)) orelse child.height),
                    else => 0,
                };
                const position = if (reverse) limit - main - size.size - size.margin else main;
                child.x = (if (column) cross + offset else position) + item.style.margin.left;
                child.y = (if (column) position else cross + offset) + item.style.margin.top;
                try box.children.append(self.arena.allocator(), child);
                main += size.size + size.margin + main_gap + spacing.gap;
            }
            try lines.append(self.arena.allocator(), .{ .first = first_child, .last = box.children.items.len });
            cross += cross_size + cross_gap;
            start = end;
        }
        var cross_total = @max(0, cross - cross_gap);
        const definite_cross: ?f64 = if (column) width else if (box.style.height) |height| @max(0, height.resolve(self.page.height - self.page.margin.vertical()) -
            if (box.style.border_box) box.style.padding.vertical() + box.style.border.vertical() else @as(f64, 0)) else null;
        if (box.style.flex_wrap != .nowrap and definite_cross != null and definite_cross.? > cross_total) {
            const spare = definite_cross.? - cross_total;
            const n: f64 = @floatFromInt(lines.items.len);
            const stretch = if (box.style.align_content == .stretch) spare / n else @as(f64, 0);
            const extra_gap = switch (box.style.align_content) {
                .space_between => if (n > 1) spare / (n - 1) else @as(f64, 0),
                .space_around => spare / n,
                .space_evenly => spare / (n + 1),
                else => 0,
            };
            const initial = switch (box.style.align_content) {
                .end => spare,
                .center => spare / 2,
                .space_around => extra_gap / 2,
                .space_evenly => extra_gap,
                else => 0,
            };
            for (lines.items, 0..) |line, index| {
                const shift = initial + @as(f64, @floatFromInt(index)) * (extra_gap + stretch);
                for (box.children.items[line.first..line.last]) |child| {
                    if (column) child.x += shift else child.y += shift;
                    const alignment = child.style.align_self orelse box.style.align_items;
                    if (alignment == .stretch and (if (column) child.style.width == null else child.style.height == null)) {
                        if (column) child.width += stretch else child.height += stretch;
                    } else {
                        const adjustment = alignmentOffset(alignment, stretch);
                        if (column) child.x += adjustment else child.y += adjustment;
                    }
                }
            }
            cross_total = definite_cross.?;
        }
        if (box.style.flex_wrap == .wrap_reverse) {
            for (box.children.items) |child| {
                if (column) child.x = cross_total - child.x - child.width else child.y = cross_total - child.y - child.height;
            }
        }
        box.height = if (column) (if (std.math.isFinite(main_limit)) main_limit else blk: {
            var height: f64 = 0;
            for (box.children.items) |child| height = @max(height, child.y + child.height + child.style.margin.bottom);
            break :blk height;
        }) else cross_total;
    }

    fn layoutGrid(self: *Renderer, box: *Box, items: anytype, width: f64) !void {
        const areas = if (box.style.grid_areas) |value| css_parser.parseGridAreas(value) orelse return error.UnsupportedCss else css_parser.GridAreas{};
        var column_names: css_parser.GridLineNames = .{};
        var row_names: css_parser.GridLineNames = .{};
        for ([_]struct { source: ?[]const u8, names: *css_parser.GridLineNames }{
            .{ .source = box.style.grid_column_template, .names = &column_names },
            .{ .source = box.style.grid_row_template, .names = &row_names },
        }) |template| {
            if (template.source) |source| {
                var parsed_tracks: [32]GridTrack = undefined;
                var parsed_count: usize = 0;
                if (!css_parser.parseGridTracks(source, box.style.font_size, &parsed_tracks, &parsed_count, 0, template.names, true)) {
                    std.log.err("invalid stored grid track template", .{});
                    return error.UnsupportedCss;
                }
            }
        }
        const specified_columns = if (box.style.grid_columns_explicit) box.style.columns else 0;
        const explicit_columns = @max(specified_columns, areas.columns);
        const explicit_rows = @max(box.style.grid_row_count, areas.rows);
        var count: usize = @max(1, explicit_columns);
        const column_gap = box.style.column_gap orelse box.style.gap;
        const row_gap = box.style.row_gap orelse box.style.gap;
        const GridItem = struct { column: usize, row: usize, columns: usize, rows: usize, box: ?*Box = null };
        const placements = try self.arena.allocator().alloc(GridItem, items.len);
        var occupancy: std.ArrayList(u32) = .empty;
        var cursor: usize = 0;
        var flow_rows = @max(1, explicit_rows);
        var major_count: usize = 1;
        for (items) |item| {
            const column = try resolveGridPlacement(item.style.grid_column, explicit_columns, &areas, &column_names, false);
            const row = try resolveGridPlacement(item.style.grid_row, explicit_rows, &areas, &row_names, true);
            count = @max(count, (column.start orelse 0) + column.span);
            if ((row.start orelse 0) + row.span > 4096) return error.ResourceLimit;
            if (box.style.grid_flow_column) flow_rows = @max(flow_rows, (row.start orelse 0) + row.span);
            const major = if (box.style.grid_flow_column) column.start else row.start;
            if (major) |index| major_count = @max(major_count, index + 1);
        }
        if (count > 32 or flow_rows > 4096) return error.ResourceLimit;
        const major_cursors = try self.arena.allocator().alloc(usize, major_count);
        @memset(major_cursors, 0);
        for (0..3) |phase| for (items, 0..) |item, i| {
            const column = try resolveGridPlacement(item.style.grid_column, explicit_columns, &areas, &column_names, false);
            const row_placement = try resolveGridPlacement(item.style.grid_row, explicit_rows, &areas, &row_names, true);
            const definite = column.start != null and row_placement.start != null;
            const major = if (box.style.grid_flow_column) column.start else row_placement.start;
            const phase_for_item: usize = if (definite) 0 else if (major != null) 1 else 2;
            if (phase != phase_for_item) continue;
            const span = column.span;
            const row_span = row_placement.span;
            if (row_span > 4096) return error.ResourceLimit;
            var cell = if (box.style.grid_dense) @as(usize, 0) else cursor;
            if (phase == 1) {
                const index = major.?;
                const minor_cursor = if (box.style.grid_dense) 0 else major_cursors[index];
                cell = index * (if (box.style.grid_flow_column) flow_rows else count) + minor_cursor;
            } else if (phase == 2 and !box.style.grid_dense) {
                if (box.style.grid_flow_column) {
                    if (row_placement.start) |fixed_row| {
                        const col = cursor / flow_rows + @as(usize, if (fixed_row < cursor % flow_rows) 1 else 0);
                        cell = col * flow_rows + fixed_row;
                    }
                } else if (column.start) |fixed_col| {
                    const row = cursor / count + @as(usize, if (fixed_col < cursor % count) 1 else 0);
                    cell = row * count + fixed_col;
                }
            }
            var placed = false;
            const cell_limit = if (box.style.grid_flow_column) flow_rows * 32 else 4096 * count;
            while (cell < cell_limit) : (cell += 1) {
                var row = if (box.style.grid_flow_column) cell % flow_rows else cell / count;
                var col = if (box.style.grid_flow_column) cell / flow_rows else cell % count;
                if (column.start) |specified| col = specified;
                if (row_placement.start) |specified| row = specified;
                if (box.style.grid_flow_column and col + span > count and column.start == null) {
                    if (col + span > 32) break;
                    count = col + span;
                }
                if (col + span > count or row + row_span > 4096 or
                    (box.style.grid_flow_column and row + row_span > flow_rows)) continue;
                while (occupancy.items.len < row + row_span) try occupancy.append(self.arena.allocator(), 0);
                const mask: u32 = if (span == 32) std.math.maxInt(u32) else (@as(u32, 1) << @as(u5, @intCast(span))) - 1;
                const shifted = mask << @as(u5, @intCast(col));
                var free = true;
                for (occupancy.items[row .. row + row_span]) |occupied| {
                    if (occupied & shifted != 0) free = false;
                }
                if (!free and (column.start == null or row_placement.start == null)) continue;
                for (occupancy.items[row .. row + row_span]) |*occupied| occupied.* |= shifted;
                placements[i] = .{ .column = col, .row = row, .columns = span, .rows = row_span };
                if (phase == 1) {
                    major_cursors[major.?] = if (box.style.grid_flow_column) row + row_span else col + span;
                } else if (phase == 2) {
                    cursor = if (box.style.grid_flow_column)
                        col * flow_rows + row + row_span
                    else
                        row * count + col + span;
                }
                placed = true;
                break;
            }
            if (!placed) return error.ResourceLimit;
        };
        var tracks: [32]GridTrack = @splat(.{});
        for (tracks[0..count], 0..) |*track, index| {
            track.* = if (index < specified_columns)
                box.style.grid_tracks[index]
            else
                box.style.grid_auto_columns[(index - specified_columns) % box.style.grid_auto_column_count];
        }
        var widths: [32]f64 = @splat(0);
        var intrinsic_limits: [32]f64 = @splat(std.math.inf(f64));
        var autos: usize = 0;
        for (tracks[0..count], 0..) |track, i| {
            widths[i] = @max(track.minimum.resolve(width), if (track.size != null and !track.bounded) track.size.?.resolve(width) else @as(f64, 0));
            if (track.size == null and !track.fractional and track.intrinsic == .none) autos += 1;
        }
        for (placements, items) |placement, item| {
            if (placement.columns != 1) continue;
            const track = tracks[placement.column];
            if (track.size == null and (!track.fractional or track.minimum_auto)) {
                if (track.fit_content) |limit| {
                    const minimum = if (item.style.width == null and item.style.min_width != null)
                        @max(0, item.style.min_width.?.resolve(width) + if (item.style.border_box) @as(f64, 0) else item.style.padding.horizontal() + item.style.border.horizontal())
                    else
                        try self.intrinsicWidth(item.node, box.style, true);
                    const margin = item.style.margin.horizontal();
                    const minimum_track = minimum + margin;
                    const maximum_track = (try self.intrinsicWidth(item.node, box.style, false)) + margin;
                    const fit_size = @max(minimum_track, @min(limit.resolve(width), maximum_track));
                    widths[placement.column] = @max(widths[placement.column], fit_size);
                    intrinsic_limits[placement.column] = widths[placement.column];
                } else {
                    const intrinsic = if (track.minimum_auto and item.style.width == null and item.style.min_width != null)
                        @max(0, item.style.min_width.?.resolve(width) + if (item.style.border_box) @as(f64, 0) else item.style.padding.horizontal() + item.style.border.horizontal())
                    else
                        try self.intrinsicWidth(item.node, box.style, track.fractional or track.intrinsic == .min_content);
                    widths[placement.column] = @max(widths[placement.column], intrinsic + item.style.margin.horizontal());
                    if (track.intrinsic != .none) intrinsic_limits[placement.column] = widths[placement.column];
                }
            }
        }
        for (placements) |placement| {
            if (placement.columns == 1) continue;
            for (tracks[placement.column .. placement.column + placement.columns]) |track| {
                if (track.fit_content != null) {
                    std.log.warn("unsupported CSS: spanning grid items across fit-content tracks", .{});
                    return error.UnsupportedCss;
                }
            }
        }
        var max_intrinsic_span: usize = 1;
        for (placements) |placement| {
            if (placement.columns == 1) continue;
            for (tracks[placement.column .. placement.column + placement.columns]) |track| {
                if (track.intrinsic != .none) {
                    max_intrinsic_span = @max(max_intrinsic_span, placement.columns);
                    break;
                }
            }
        }
        for (2..max_intrinsic_span + 1) |span| {
            var planned: [32]f64 = @splat(0);
            for (placements, items) |placement, item| {
                if (placement.columns != span) continue;
                var intrinsic_kind: @FieldType(GridTrack, "intrinsic") = .none;
                var intrinsic_count: usize = 0;
                var used = column_gap * @as(f64, @floatFromInt(span - 1));
                var other_fixed = true;
                for (tracks[placement.column .. placement.column + span], placement.column..) |track, column| {
                    used += widths[column];
                    if (track.intrinsic != .none) {
                        if (intrinsic_kind != .none and intrinsic_kind != track.intrinsic) {
                            std.log.warn("unsupported CSS: spanning mixed intrinsic grid tracks", .{});
                            return error.UnsupportedCss;
                        }
                        intrinsic_kind = track.intrinsic;
                        intrinsic_count += 1;
                    } else if (track.size == null or track.fractional or track.bounded) {
                        other_fixed = false;
                    }
                }
                if (intrinsic_count == 0) continue;
                if (!other_fixed) {
                    std.log.warn("unsupported CSS: spanning intrinsic and flexible grid tracks", .{});
                    return error.UnsupportedCss;
                }
                const contribution = try self.intrinsicWidth(item.node, box.style, intrinsic_kind == .min_content);
                var remaining = @max(0, contribution + item.style.margin.horizontal() - used);
                var additions: [32]f64 = @splat(0);
                var active: [32]bool = @splat(false);
                var active_count: usize = 0;
                for (tracks[placement.column .. placement.column + span], placement.column..) |track, column| {
                    if (track.intrinsic != .none and intrinsic_limits[column] > widths[column]) {
                        active[column] = true;
                        active_count += 1;
                    }
                }
                while (remaining > 0 and active_count > 0) {
                    const share = remaining / @as(f64, @floatFromInt(active_count));
                    var distributed: f64 = 0;
                    for (tracks[placement.column .. placement.column + span], placement.column..) |_, column| {
                        if (!active[column]) continue;
                        const capacity = intrinsic_limits[column] - widths[column] - additions[column];
                        const addition = @min(share, capacity);
                        additions[column] += addition;
                        distributed += addition;
                        if (capacity <= share) {
                            active[column] = false;
                            active_count -= 1;
                        }
                    }
                    if (distributed <= 0) break;
                    remaining = @max(0, remaining - distributed);
                }
                const overflow = remaining / @as(f64, @floatFromInt(intrinsic_count));
                for (tracks[placement.column .. placement.column + span], placement.column..) |track, column| {
                    if (track.intrinsic != .none) planned[column] = @max(planned[column], additions[column] + overflow);
                }
            }
            for (widths[0..count], planned[0..count], intrinsic_limits[0..count]) |*track_width, growth, *limit| {
                track_width.* += growth;
                limit.* = @max(limit.*, track_width.*);
            }
        }
        const column_gaps = column_gap * @as(f64, @floatFromInt(count - 1));
        growBoundedTracks(tracks[0..count], widths[0..count], width, column_gaps);
        _ = try sizeFlexibleTracks(tracks[0..count], widths[0..count], width, column_gaps);
        if (autos > 0 and (box.style.justify == .normal or box.style.justify == .stretch)) {
            var fixed = column_gaps;
            for (widths[0..count]) |value| fixed += value;
            const remaining = @max(0, width - fixed);
            for (tracks[0..count], 0..) |track, i| {
                if (track.size == null and !track.fractional and track.intrinsic == .none) widths[i] += remaining / @as(f64, @floatFromInt(autos));
            }
        }
        var used_columns = column_gaps;
        for (widths[0..count]) |value| used_columns += value;
        const remaining_columns = width - used_columns;
        const spacing = distributedSpace(box.style, @max(0, remaining_columns), count);
        const column_offset = switch (box.style.justify) {
            .end => remaining_columns,
            .center => remaining_columns / 2,
            else => spacing.offset,
        };
        const distributed_column_gap = column_gap + spacing.gap;
        const row_count = @max(occupancy.items.len, explicit_rows);
        const heights = try self.arena.allocator().alloc(f64, row_count);
        @memset(heights, 0);
        const row_tracks = try self.arena.allocator().alloc(GridTrack, row_count);
        for (row_tracks, 0..) |*track, row| {
            track.* = if (row < box.style.grid_row_count)
                box.style.grid_rows[row]
            else
                box.style.grid_auto_rows[(row - box.style.grid_row_count) % box.style.grid_auto_row_count];
        }
        const container_height = if (box.style.height) |height| @max(0, height.resolve(self.page.height - self.page.margin.vertical()) -
            if (box.style.border_box) box.style.padding.vertical() + box.style.border.vertical() else @as(f64, 0)) else @as(f64, 0);
        for (heights, 0..) |*height, row| {
            const track = row_tracks[row];
            height.* = @max(track.minimum.resolve(container_height), if (track.size != null and !track.bounded) track.size.?.resolve(container_height) else @as(f64, 0));
        }
        for (placements, items) |*placement, item| {
            var allocation = distributed_column_gap * @as(f64, @floatFromInt(placement.columns - 1));
            for (widths[placement.column .. placement.column + placement.columns]) |value| allocation += value;
            const alignment = item.style.justify_self orelse box.style.justify_items;
            const used = if (item.style.width) |specified| @min(allocation, specified.resolve(width) + if (item.style.border_box) @as(f64, 0) else item.style.padding.horizontal() + item.style.border.horizontal()) else if (alignment == .stretch) allocation - item.style.margin.horizontal() else @min(allocation, try self.intrinsicWidth(item.node, box.style, false));
            placement.box = try self.layoutItem(item.node, box.style, @max(1, used));
            const needed = @max(0, placement.box.?.height + item.style.margin.vertical() - row_gap * @as(f64, @floatFromInt(placement.rows - 1)));
            var current: f64 = 0;
            for (heights[placement.row .. placement.row + placement.rows]) |height| current += height;
            var growable: usize = 0;
            for (placement.row..placement.row + placement.rows) |row| {
                const track = row_tracks[row];
                if ((track.size == null or track.bounded) and !(box.style.height != null and placement.rows == 1 and track.fractional and !track.minimum_auto)) growable += 1;
            }
            if (needed > current) for (heights[placement.row .. placement.row + placement.rows], placement.row..) |*height, row| {
                const track = row_tracks[row];
                if ((track.size != null and !track.bounded) or (box.style.height != null and placement.rows == 1 and track.fractional and !track.minimum_auto)) continue;
                height.* += (needed - current) / @as(f64, @floatFromInt(growable));
                if (track.bounded) height.* = @min(height.*, @max(track.minimum.resolve(container_height), track.size.?.resolve(container_height)));
            };
        }
        var row_offset: f64 = 0;
        var distributed_row_gap = row_gap;
        if (box.style.height != null and row_count > 0) {
            growBoundedTracks(row_tracks, heights, container_height, row_gap * @as(f64, @floatFromInt(row_count - 1)));
            _ = try sizeFlexibleTracks(row_tracks, heights, container_height, row_gap * @as(f64, @floatFromInt(row_count - 1)));
            var used = row_gap * @as(f64, @floatFromInt(row_count - 1));
            for (heights) |height| used += height;
            const remaining = container_height - used;
            const spare = @max(0, remaining);
            if (box.style.align_content == .stretch) {
                var auto_count: usize = 0;
                for (0..row_count) |row| {
                    const track = row_tracks[row];
                    if (track.size == null and !track.fractional) auto_count += 1;
                }
                if (auto_count > 0) {
                    const share = spare / @as(f64, @floatFromInt(auto_count));
                    for (heights, 0..) |*height, row| {
                        const track = row_tracks[row];
                        if (track.size == null and !track.fractional) height.* += share;
                    }
                }
            } else {
                const n: f64 = @floatFromInt(row_count);
                const extra_gap: f64 = switch (box.style.align_content) {
                    .space_between => if (row_count > 1) spare / (n - 1) else 0,
                    .space_around => spare / n,
                    .space_evenly => spare / (n + 1),
                    else => 0,
                };
                row_offset = switch (box.style.align_content) {
                    .end => remaining,
                    .center => remaining / 2,
                    .space_around => extra_gap / 2,
                    .space_evenly => extra_gap,
                    else => 0,
                };
                distributed_row_gap += extra_gap;
            }
        }
        for (placements, items) |placement, item| {
            const child = placement.box.?;
            var x: f64 = column_offset;
            var y: f64 = row_offset;
            var allocated_width = distributed_column_gap * @as(f64, @floatFromInt(placement.columns - 1));
            var allocated_height = distributed_row_gap * @as(f64, @floatFromInt(placement.rows - 1));
            for (widths[0..placement.column]) |value| x += value + distributed_column_gap;
            for (heights[0..placement.row]) |value| y += value + distributed_row_gap;
            for (widths[placement.column .. placement.column + placement.columns]) |value| allocated_width += value;
            for (heights[placement.row .. placement.row + placement.rows]) |value| allocated_height += value;
            const horizontal = item.style.justify_self orelse box.style.justify_items;
            const vertical = item.style.align_self orelse box.style.align_items;
            if (vertical == .stretch and item.style.height == null) child.height = @max(0, allocated_height - item.style.margin.vertical());
            child.x = x + item.style.margin.left + alignmentOffset(horizontal, allocated_width - child.width - item.style.margin.horizontal());
            child.y = y + item.style.margin.top + alignmentOffset(vertical, allocated_height - child.height - item.style.margin.vertical());
            if (box.style.direction == .rtl) child.x = width - child.x - child.width;
            try box.children.append(self.arena.allocator(), child);
        }
        box.height = distributed_row_gap * @as(f64, @floatFromInt(@max(1, row_count) - 1));
        for (heights) |height| box.height += height;
    }

    fn layoutTable(self: *Renderer, box: *Box, node: *dom.Node, width: f64) !void {
        box.kind = .table;
        var rows: std.ArrayList(*dom.Node) = .empty;
        try collectRows(self.arena.allocator(), node.first_child, &rows);
        const Cell = struct { node: *dom.Node, row: usize, column: usize, columns: usize, rows: usize, box: ?*Box = null };
        var cells: std.ArrayList(Cell) = .empty;
        var occupied: [256]usize = @splat(0);
        var count: usize = 0;
        for (rows.items, 0..) |row, row_index| {
            const row_style = try self.rowStyle(row, node, box.style);
            if (row_style.display == .none) continue;
            var child: ?*dom.Node = row.first_child;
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
        const spacing_x = if (box.style.border_collapse) 0 else box.style.border_spacing_x;
        const spacing_y = if (box.style.border_collapse) 0 else box.style.border_spacing_y;
        const columns_width = @max(1, width - spacing_x * @as(f64, @floatFromInt(count + 1)));
        const minimum = try self.arena.allocator().alloc(f64, count);
        const maximum = try self.arena.allocator().alloc(f64, count);
        const percentages = try self.arena.allocator().alloc(f64, count);
        const fixed_widths = try self.arena.allocator().alloc(f64, count);
        @memset(minimum, 1);
        @memset(maximum, 1);
        @memset(percentages, 0);
        @memset(fixed_widths, 0);
        var has_percentages = false;
        var direct_percentages: [256]bool = @splat(false);
        const legacy = self.page.print_profile == .wkhtmltopdf;
        for (0..@as(usize, if (legacy) 2 else 1)) |pass| {
            for (cells.items) |cell| {
                if (legacy and (cell.columns > 1) != (pass == 1)) continue;
                const row_style = try self.rowStyle(rows.items[cell.row], node, box.style);
                const style = try self.styleFor(cell.node, row_style);
                const extra = style.padding.horizontal() + style.border.horizontal();
                var text = try self.newInline();
                text.intrinsic = true;
                text.available_width = width;
                defer c.pango_attr_list_unref(text.attrs);
                var item: ?*dom.Node = cell.node.first_child;
                while (item) |inline_node| : (item = inline_node.next) try self.appendInline(&text, inline_node, style);
                var max = layoutSize(try self.createLayout(text, style, -1)).measured_width + extra;
                var min = if (style.nowrap) max else layoutSize(try self.createLayout(text, style, 1)).measured_width + extra;
                if (style.width) |specified| {
                    const specified_extra = if (style.border_box) 0 else extra;
                    if (!specified.percent) min = @max(min, specified.value + specified_extra);
                    if (!specified.percent and cell.columns == 1) fixed_widths[cell.column] = @max(fixed_widths[cell.column], min);
                    if (!specified.percent or !legacy) max = @max(max, @max(min, specified.resolve(columns_width) + specified_extra));
                    if (specified.percent and cell.columns == 1 and specified.value > 0) {
                        percentages[cell.column] = @max(percentages[cell.column], specified.value);
                        direct_percentages[cell.column] = true;
                        has_percentages = true;
                    }
                }
                var min_sum: f64 = 0;
                var max_sum: f64 = 0;
                for (minimum[cell.column .. cell.column + cell.columns], maximum[cell.column .. cell.column + cell.columns]) |a, b| {
                    min_sum += a;
                    max_sum += b;
                }
                for (minimum[cell.column .. cell.column + cell.columns], maximum[cell.column .. cell.column + cell.columns]) |*a, *b| {
                    const fraction = if (legacy and max_sum > 0) b.* / max_sum else 1 / @as(f64, @floatFromInt(cell.columns));
                    a.* += @max(0, min - min_sum) * fraction;
                    b.* += @max(0, max - max_sum) * fraction;
                }
            }
        }
        if (legacy) {
            for (cells.items) |cell| {
                if (cell.columns == 1) continue;
                const style = try self.styleFor(cell.node, try self.rowStyle(rows.items[cell.row], node, box.style));
                const specified = style.width orelse continue;
                if (!specified.percent or specified.value <= 0) continue;
                var existing: f64 = 0;
                var flexible: f64 = 0;
                for (percentages[cell.column .. cell.column + cell.columns], maximum[cell.column .. cell.column + cell.columns]) |percent, max| {
                    existing += percent;
                    if (percent == 0) flexible += max;
                }
                if (specified.value <= existing or flexible <= 0) continue;
                for (percentages[cell.column .. cell.column + cell.columns], maximum[cell.column .. cell.column + cell.columns]) |*percent, max| {
                    if (percent.* == 0) percent.* = (specified.value - existing) * max / flexible;
                }
                has_percentages = true;
            }
            var total: f64 = 0;
            var all_percentages = true;
            for (percentages) |percent| {
                total += percent;
                if (percent == 0) all_percentages = false;
            }
            if (all_percentages and total > 0 and total < 100) {
                for (percentages) |*percent| percent.* *= 100 / total;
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
            result.* = if (columns_width >= max_total)
                max * columns_width / max_total
            else if (columns_width >= min_total and max_total > min_total)
                min + (max - min) * (columns_width - min_total) / (max_total - min_total)
            else
                min;
        }
        if (legacy and !has_percentages and columns_width >= max_total) {
            var fixed_total: f64 = 0;
            var flexible_max: f64 = 0;
            for (fixed_widths, maximum) |fixed, max| {
                if (fixed > 0) fixed_total += fixed else flexible_max += max;
            }
            if (fixed_total > 0 and flexible_max > 0) {
                for (widths, fixed_widths, maximum) |*result, fixed, max| {
                    result.* = if (fixed > 0) fixed else max * (columns_width - fixed_total) / flexible_max;
                }
            } else if (fixed_total == 0 and flexible_max > 0) {
                var remaining = columns_width - max_total;
                for (widths, maximum) |*result, max| {
                    const growth = @floor(remaining * max / flexible_max / 0.75) * 0.75;
                    result.* = max + growth;
                    remaining -= growth;
                    flexible_max -= max;
                }
            }
        }
        if (has_percentages and min_total <= columns_width) {
            var remaining = columns_width - min_total;
            var flexible_max: f64 = 0;
            var flexible_min: f64 = 0;
            for (widths, minimum, maximum, percentages, 0..) |*result, min, max, percent, index| {
                result.* = min;
                if (percent > 0) {
                    const preferred = columns_width * percent / 100;
                    const resolved = if (legacy and direct_percentages[index]) @round(preferred / 0.75) * 0.75 else preferred;
                    const growth = @max(0, @min(resolved - min, remaining));
                    result.* += growth;
                    remaining -= growth;
                } else {
                    flexible_min += min;
                    flexible_max += max;
                }
            }
            if (flexible_min > 0) {
                for (widths, minimum, maximum, percentages) |*result, min, max, percent| {
                    if (percent != 0) continue;
                    result.* += remaining * if (flexible_max > flexible_min)
                        (max - min) / (flexible_max - flexible_min)
                    else
                        min / flexible_min;
                }
            } else if (remaining > 0) widths[widths.len - 1] += remaining;
        }
        if (legacy) {
            var remainder: f64 = 0;
            for (widths) |*column| {
                const rounded = @floor(column.* / 0.75) * 0.75;
                remainder += column.* - rounded;
                column.* = rounded;
            }
            widths[widths.len - 1] += remainder;
        }
        for (rows.items) |row| {
            const row_style = try self.rowStyle(row, node, box.style);
            const row_box = try self.newBox(row_style);
            row_box.kind = .row;
            if (self.tagged_pdf) row_box.source_node = row;
            row_box.width = width;
            row_box.header = tagEquals(row.parent, "thead");
            try box.children.append(self.arena.allocator(), row_box);
        }
        for (cells.items) |*cell| {
            var cell_width = spacing_x * @as(f64, @floatFromInt(cell.columns - 1));
            var x = spacing_x * @as(f64, @floatFromInt(cell.column + 1));
            for (widths[0..cell.column]) |part| x += part;
            for (widths[cell.column .. cell.column + cell.columns]) |part| cell_width += part;
            if (box.style.direction == .rtl) x = width - x - cell_width;
            const row_box = box.children.items[cell.row];
            const cell_box = try self.layoutNode(cell.node, row_box.style, cell_width, cell_width);
            cell_box.x = x;
            cell_box.table_cell_span = .{ .columns = cell.columns, .rows = cell.rows };
            if (self.tagged_pdf) {
                if (dom.getAttribute(cell.node, "headers")) |headers| {
                    freeGLibMemory(headers);
                    return error.UnsupportedPdfUaTableHeaders;
                }
            }
            if (self.tagged_pdf and tagEquals(cell.node, "th")) {
                if (dom.getAttribute(cell.node, "scope")) |raw_scope| {
                    defer freeGLibMemory(raw_scope);
                    const scope = cString(raw_scope);
                    if (std.ascii.eqlIgnoreCase(scope, "row")) {
                        cell_box.table_cell_span.scope = .row;
                    } else if (std.ascii.eqlIgnoreCase(scope, "col")) {
                        cell_box.table_cell_span.scope = .column;
                    } else {
                        return error.UnsupportedPdfUaTableHeaders;
                    }
                } else if (tagEquals(rows.items[cell.row].parent, "thead") or cell.row == 0) {
                    cell_box.table_cell_span.scope = .column;
                } else if (cell.column == 0) {
                    cell_box.table_cell_span.scope = .row;
                } else {
                    return error.UnsupportedPdfUaTableHeaders;
                }
            }
            cell.box = cell_box;
            if (cell.rows == 1) row_box.height = @max(row_box.height, cell_box.height);
            try row_box.children.append(self.arena.allocator(), cell_box);
        }
        for (cells.items) |cell| {
            var span_height = spacing_y * @as(f64, @floatFromInt(cell.rows - 1));
            for (box.children.items[cell.row .. cell.row + cell.rows]) |row| span_height += row.height;
            if (cell.box.?.height > span_height) {
                const extra = (cell.box.?.height - span_height) / @as(f64, @floatFromInt(cell.rows));
                for (box.children.items[cell.row .. cell.row + cell.rows]) |row| row.height += extra;
            }
        }
        var y: f64 = spacing_y;
        var child: ?*dom.Node = node.first_child;
        while (child) |item| : (child = item.next) {
            if (tagEquals(item, "caption")) {
                const caption = try self.layoutNode(item, box.style, width, width);
                caption.y = caption.style.margin.top;
                y += caption.height + caption.style.margin.vertical();
                box.caption = caption;
                break;
            }
        }
        for (box.children.items) |row| {
            row.y = y;
            y += row.height + spacing_y;
        }
        for (cells.items) |cell| {
            var span_height = spacing_y * @as(f64, @floatFromInt(cell.rows - 1));
            for (box.children.items[cell.row .. cell.row + cell.rows]) |row| span_height += row.height;
            const cell_box = cell.box.?;
            const spare = @max(0, span_height - cell_box.height);
            var offset = switch (cell_box.style.vertical_alignment) {
                .top => 0,
                .middle => spare / 2,
                .bottom => spare,
            };
            if (legacy) offset = @floor(offset / 0.75) * 0.75;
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
            header_height += row.height + spacing_y;
        }
        var group: usize = 0;
        while (group < span_ends.len) {
            var end = span_ends[group];
            var index = group;
            while (index < end) : (index += 1) end = @max(end, span_ends[index]);
            if (end > group + 1) {
                var height: f64 = spacing_y * @as(f64, @floatFromInt(end - group - 1));
                for (box.children.items[group..end]) |row| height += row.height;
                const reserved = if (box.children.items[group].header) 0 else header_height;
                if (height + reserved > self.page.height - self.page.margin.vertical()) return error.TableSpanTooTall;
                box.children.items[group].pagination_height = height;
            }
            group = end;
        }
        box.height = y;
    }

    fn rowStyle(self: *Renderer, row: *dom.Node, table: *dom.Node, parent: Style) !Style {
        const group: ?*dom.Node = row.parent;
        return self.styleFor(row, if (group != table and group != null)
            try self.styleFor(group.?, parent)
        else
            parent);
    }

    fn renderDocument(self: *Renderer, doc: *dom.Document) !void {
        self.applyPageOptions();
        try validatePage(self.page);
        self.output_page = self.page;
        if (self.page.print_profile == .wkhtmltopdf) {
            self.output_page.width = @round(self.page.width);
            self.output_page.height = @round(self.page.height);
            inline for (.{ "top", "right", "bottom", "left" }) |edge| {
                @field(self.output_page.margin, edge) = @round(@field(self.page.margin, edge) / 0.75) * 0.75;
            }
            try validatePage(self.output_page);
            try self.setPrintViewport(@floor(self.printablePixels()[0] * 1.25));
        }
        std.mem.sort(Rule, self.rules.items, {}, ruleLessThan);
        const root = dom.root(doc) orelse return error.EmptyHtmlDocument;
        const body = findTag(root, "body") orelse root;
        const base_style: Style = .{
            .font_family = if (self.settings.font_family) |family| fontList(std.mem.span(family)) else "serif",
            .font_size = self.settings.font_size_pt,
            .line_height = self.settings.line_height,
            .color = rgbaColor(self.settings.text_color),
        };
        try validateStyle(base_style);
        const inherited_style = if (body == root) base_style else try self.styleFor(root, base_style);
        self.root_opacity = inherited_style.opacity;
        var box = try self.layoutNode(body, inherited_style, self.page.width - self.page.margin.horizontal(), null);
        const provisional_root_top = if (self.page.print_profile == .wkhtmltopdf) @as(f64, 0) else box.style.margin.top;
        const provisional_root_y = self.page.margin.top + provisional_root_top;
        try self.configurePageRecording(box, provisional_root_y);
        if (self.root_opacity < 1 and
            (self.recording_enabled or box.height + provisional_root_y > self.page.height - self.page.margin.bottom or
                self.needs_page_count or hasDescendantPageFragmentationControls(box)))
        {
            std.log.warn("unsupported CSS: root opacity requires a single page without fragmentation controls", .{});
            return error.UnsupportedCss;
        }
        try self.positionDescendants(box, box, 0, 0, true);
        for (self.fixed_boxes.items) |fixed| try self.positionDescendants(fixed, fixed, 0, 0, true);
        if (self.page.print_profile == .wkhtmltopdf) {
            const viewport = (self.page.width - self.page.margin.horizontal()) / 0.75;
            const overflow = @ceil(contentRight(box, box.style.margin.left) / 0.75);
            if (overflow > viewport) {
                try self.setPrintViewport(@min(overflow, self.printablePixels()[0] * 2));
                self.fixed_boxes.clearRetainingCapacity();
                self.boxes = 0;
                box = try self.layoutNode(body, inherited_style, self.page.width - self.page.margin.horizontal(), null);
                const root_top = if (self.page.print_profile == .wkhtmltopdf) @as(f64, 0) else box.style.margin.top;
                try self.configurePageRecording(box, self.page.margin.top + root_top);
                try self.positionDescendants(box, box, 0, 0, true);
                for (self.fixed_boxes.items) |fixed| try self.positionDescendants(fixed, fixed, 0, 0, true);
            }
        }
        const root_top = if (self.page.print_profile == .wkhtmltopdf) @as(f64, 0) else box.style.margin.top;
        const root_x = self.page.margin.left + box.style.margin.left;
        const root_y = self.page.margin.top + root_top;
        try self.integrateFixedStacking(box, inherited_style, root_x, root_y);
        if (self.root_opacity < 1 and self.fixed_boxes.items.len > 0 and !self.integrated_fixed) {
            std.log.warn("unsupported CSS: root opacity requires fixed elements to join root stacking", .{});
            return error.UnsupportedCss;
        }
        if (self.needs_page_count) {
            var stable = false;
            for (0..4) |_| {
                const expected_pages = self.total_pages;
                try self.countPages(box, self.page.margin.left + box.style.margin.left, self.page.margin.top + root_top);
                const toc_changed = try self.updateTableOfContents(doc);
                if (self.total_pages == expected_pages and !toc_changed) {
                    stable = true;
                    break;
                }
                self.fixed_boxes.clearRetainingCapacity();
                self.boxes = 0;
                box = try self.layoutNode(body, inherited_style, self.page.width - self.page.margin.horizontal(), null);
                try self.positionDescendants(box, box, 0, 0, true);
                for (self.fixed_boxes.items) |fixed| try self.positionDescendants(fixed, fixed, 0, 0, true);
                try self.integrateFixedStacking(box, inherited_style, root_x, root_y);
            }
            if (!stable) return error.UnstablePagination;
        } else if (self.recording_enabled and hasNegativeStackingText(box)) {
            try self.countPages(box, root_x, root_y);
        }
        c.cairo_pdf_surface_set_size(self.surface, self.output_page.width, self.output_page.height);
        self.root_stacking_box = box;
        if (self.recording_enabled) {
            self.output_context = self.context;
            try self.startPageRecording(0);
        } else {
            c.cairo_scale(self.context, self.print_scale, self.print_scale);
        }
        if (self.tagged_pdf and !self.counting_pages) {
            const language_raw = dom.getAttribute(root, "lang");
            defer if (language_raw != null) freeGLibMemory(language_raw);
            const language = if (language_raw) |value| documentLanguage(cString(value)) else "en";
            const attributes = try self.tagAttribute("lang", language);
            c.cairo_tag_begin(self.context, "Document", attributes.ptr);
            defer c.cairo_tag_end(self.context, "Document");
        }
        self.paintPageBackground();
        if (self.root_opacity < 1) c.cairo_push_group(self.context);
        try self.paintBox(box, root_x, root_y, false);
        if (self.root_opacity < 1) {
            c.cairo_pop_group_to_source(self.context);
            c.cairo_paint_with_alpha(self.context, self.root_opacity);
        }
    }

    fn configurePageRecording(self: *Renderer, box: *Box, root_y: f64) !void {
        const bottom = self.page.height - self.page.margin.bottom;
        var fixed_stacking = false;
        for (self.fixed_boxes.items) |fixed| fixed_stacking = fixed_stacking or fixedNeedsRootStacking(fixed.style);
        self.recording_enabled = box.height + root_y > bottom and
            (hasPositionedOrTransformedDescendant(box) or fixed_stacking);
    }

    fn startPageRecording(self: *Renderer, offset: f64) !void {
        const surface = c.cairo_recording_surface_create(c.CAIRO_CONTENT_COLOR_ALPHA, null) orelse
            return error.CairoSurfaceCreationFailed;
        errdefer c.cairo_surface_destroy(surface);
        if (c.cairo_surface_status(surface) != c.CAIRO_STATUS_SUCCESS) return error.CairoSurfaceCreationFailed;
        const context = c.cairo_create(surface) orelse return error.CairoContextCreationFailed;
        errdefer c.cairo_destroy(context);
        if (c.cairo_status(context) != c.CAIRO_STATUS_SUCCESS) return error.CairoContextCreationFailed;
        if (self.output_context) |output_context| {
            const options = c.cairo_font_options_create() orelse return error.CairoFontOptionsCreationFailed;
            defer c.cairo_font_options_destroy(options);
            c.cairo_get_font_options(output_context, options);
            c.cairo_set_font_options(context, options);
        }
        c.cairo_scale(context, self.print_scale, self.print_scale);
        try self.page_recordings.append(self.arena.allocator(), .{
            .surface = surface,
            .context = context,
            .offset = offset,
        });
        self.context = context;
    }

    fn integrateFixedStacking(self: *Renderer, box: *Box, root_style: Style, root_x: f64, root_y: f64) !void {
        var needed = (self.root_opacity < 1 and self.fixed_boxes.items.len > 0) or self.nested_fixed_present;
        for (self.fixed_boxes.items) |fixed| needed = needed or fixedNeedsRootStacking(fixed.style);
        if (!needed) return;
        if (box.style.position != .static or box.style.transform.count > 0 or
            isolatesStacking(box.style) or root_style.transform.count > 0 or root_style.isolation)
        {
            std.log.warn("unsupported CSS: fixed z-index requires an untransformed single-page root", .{});
            return error.UnsupportedCss;
        }
        const width = self.page.width - self.page.margin.horizontal();
        const height = self.page.height - self.page.margin.vertical();
        for (self.fixed_boxes.items) |fixed| {
            const node = fixed.source_node orelse return error.InvalidCssGeometry;
            if (fixed.style.right != null and fixed.style.left != null and fixed.style.width == null and
                !fixedNeedsRootStacking(fixed.style) and tagEquals(node.parent, "body"))
            {
                std.log.warn("unsupported CSS: fixed z-index with stretched width", .{});
                return error.UnsupportedCss;
            }
            try self.indexDocumentOrder(node);
            fixed.document_order = self.document_order.get(node) orelse return error.InvalidCssGeometry;
            var auto_left: f64 = 0;
            if (fixed.style.left != null and fixed.style.right != null and fixed.style.width != null) {
                if (root_style.direction == .rtl or box.style.direction == .rtl) {
                    std.log.warn("unsupported CSS: fixed z-index with over-constrained RTL offsets", .{});
                    return error.UnsupportedCss;
                }
                const remaining = width - fixed.style.left.?.resolve(width) - fixed.style.right.?.resolve(width) -
                    fixed.width - fixed.style.margin.horizontal();
                if (fixed.style.auto_left)
                    auto_left = if (fixed.style.auto_right) @max(0, remaining) / 2 else remaining;
            }
            fixed.x = self.page.margin.left + (if (fixed.style.left) |left|
                left.resolve(width) + fixed.style.margin.left + auto_left
            else if (fixed.style.right) |right|
                width - right.resolve(width) - fixed.width - fixed.style.margin.right
            else
                fixed.style.margin.left) - root_x;
            fixed.y = (if (fixed.style.top) |top|
                self.page.margin.top + top.resolve(height) + fixed.style.margin.top
            else
                self.page.height - self.page.margin.bottom - fixed.style.bottom.?.resolve(height) - fixed.height - fixed.style.margin.bottom) - root_y;
            try box.positioned_children.append(self.arena.allocator(), fixed);
        }
        self.integrated_fixed = true;
    }

    fn validateFixedStackingParent(self: *Renderer, node: *dom.Node, style: Style) !void {
        if (style.position != .fixed or node.parent == null or tagEquals(node.parent, "body")) return;
        var ancestor: ?*dom.Node = node.parent;
        while (ancestor) |current| : (ancestor = current.parent) {
            if (tagEquals(current, "body")) return;
            const ancestor_style = try self.styleFor(current, .{});
            if (current == node.parent and ancestor_style.transform.count > 0 and
                ancestor_style.display != .inline_flow and ancestor_style.position != .fixed) return;
            if (ancestor_style.display == .inline_flow or ancestor_style.position == .fixed or
                ancestor_style.transform.count > 0 or isolatesStacking(ancestor_style) or
                (ancestor_style.position != .static and ancestor_style.z_index_set))
            {
                std.log.warn("unsupported CSS: nested fixed stacking requires no intervening stacking context or inline ancestor", .{});
                return error.UnsupportedCss;
            }
        }
        std.log.warn("unsupported CSS: nested fixed positioning requires a body ancestor", .{});
        return error.UnsupportedCss;
    }

    fn collectFixedBox(self: *Renderer, node: *dom.Node, parent: *dom.Node, parent_style: Style, style: Style) !void {
        if (self.settings.print_fixed_elements == 0) return;
        if ((style.top == null) == (style.bottom == null)) return error.InvalidCssGeometry;
        const available_width = self.page.width - self.page.margin.horizontal();
        const fixed_width = if ((fixedNeedsRootStacking(style) or !tagEquals(parent, "body")) and
            style.width == null and style.left != null and style.right != null)
            @max(1, available_width - style.left.?.resolve(available_width) - style.right.?.resolve(available_width) - style.margin.horizontal())
        else
            null;
        const fixed_box = try self.layoutNode(node, parent_style, available_width, fixed_width);
        if (tagEquals(node, "header") and hasClass(node, "header-first-page")) {
            fixed_box.page_visibility = .first;
        } else if (tagEquals(node, "footer") and hasClass(node, "footer-last-page")) {
            fixed_box.page_visibility = .last;
        }
        try self.fixed_boxes.append(self.arena.allocator(), fixed_box);
        if (!tagEquals(parent, "body")) self.nested_fixed_present = true;
    }

    fn printablePixels(self: *Renderer) [2]f64 {
        return .{
            @round(self.output_page.width / 0.75) - self.output_page.margin.horizontal() / 0.75,
            @round(self.output_page.height / 0.75) - self.output_page.margin.vertical() / 0.75,
        };
    }

    fn setPrintViewport(self: *Renderer, width: f64) !void {
        const pixels = self.printablePixels();
        if (pixels[0] < 1 or pixels[1] < 1 or width < 1) return error.InvalidPageGeometry;
        self.print_scale = pixels[0] / width;
        self.page.width = self.output_page.width / self.print_scale;
        self.page.height = self.output_page.height / self.print_scale;
        self.page.margin.left = self.output_page.margin.left / self.print_scale;
        self.page.margin.top = self.output_page.margin.top / self.print_scale;
        self.page.margin.right = self.page.width - self.page.margin.left - width * 0.75;
        self.page.margin.bottom = self.page.height - self.page.margin.top - @floor(width * pixels[1] / pixels[0]) * 0.75;
        try validatePage(self.page);
    }

    fn countPages(self: *Renderer, box: *Box, x: f64, y: f64) !void {
        // Reuse the exact pagination path without emitting pages into the PDF.
        self.destination_pages.clearRetainingCapacity();
        const surface = c.cairo_image_surface_create(c.CAIRO_FORMAT_ARGB32, 1, 1) orelse return error.CairoSurfaceCreationFailed;
        defer c.cairo_surface_destroy(surface);
        if (c.cairo_surface_status(surface) != c.CAIRO_STATUS_SUCCESS) return error.CairoSurfaceCreationFailed;
        const context = c.cairo_create(surface) orelse return error.CairoContextCreationFailed;
        defer c.cairo_destroy(context);
        if (c.cairo_status(context) != c.CAIRO_STATUS_SUCCESS) return error.CairoContextCreationFailed;
        const pdf_context = self.context;
        const recording_count = self.page_recordings.items.len;
        self.context = context;
        self.counting_pages = true;
        defer {
            self.context = pdf_context;
            while (self.page_recordings.items.len > recording_count) {
                const page = self.page_recordings.pop().?;
                c.cairo_destroy(page.context);
                c.cairo_surface_destroy(page.surface);
            }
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
        if (self.integrated_fixed or self.fixed_boxes.items.len == 0) return;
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

    fn paintMarginBoxes(self: *Renderer, last_page: bool) !void {
        if (self.page.margin.horizontal() == 0 and self.page.margin.vertical() == 0) return;
        const named_rule = if (self.page.name) |name| blk: {
            var found = false;
            for (self.page_rules.items) |rule| if (rule.name) |rule_name| {
                if (std.mem.eql(u8, rule_name, name)) found = true;
            };
            break :blk found;
        } else false;
        for (self.page_rules.items) |rule| {
            if (named_rule and rule.name == null) continue;
            if (rule.name != null and !self.pageNameMatches(rule.name.?)) continue;
            if (rule.pseudo) |pseudo| {
                if (std.mem.eql(u8, pseudo, ":first") and self.diagnostics.pages != 1) continue;
                if (std.mem.eql(u8, pseudo, ":last") and !last_page) continue;
                if (std.mem.eql(u8, pseudo, ":left") and self.diagnostics.pages % 2 != 0) continue;
                if (std.mem.eql(u8, pseudo, ":right") and self.diagnostics.pages % 2 == 0) continue;
                if (std.mem.eql(u8, pseudo, ":blank")) continue;
            }
            for (rule.margin_boxes.items) |margin| try self.paintMarginBox(margin);
        }
    }

    fn pageNameMatches(self: *Renderer, name: []const u8) bool {
        const current = self.page.name orelse return false;
        return std.mem.eql(u8, current, name);
    }

    fn paintMarginBox(self: *Renderer, margin: MarginBox) !void {
        var style = self.settingsBodyStyle();
        try applyDeclarations(&style, margin.declarations, style.font_size, false, false);
        const geometry = marginBoxRect(self.page, margin.slot) orelse return;
        const content = try self.pageMarginContent(margin.declarations);
        if (content.len == 0) return;
        var text = try self.newInline();
        defer c.pango_attr_list_unref(text.attrs);
        try text.text.appendSlice(self.arena.allocator(), content);
        try self.addTextAttributes(&text, style, 0, content.len);
        const layout = try self.createLayout(text, style, geometry[2]);
        const measured = layoutSize(layout);
        const y = geometry[1] + (geometry[3] - measured.height) / 2;
        c.cairo_save(self.context);
        defer c.cairo_restore(self.context);
        c.cairo_set_source_rgba(self.context, style.color.red, style.color.green, style.color.blue, style.color.alpha);
        c.cairo_move_to(self.context, geometry[0], y);
        c.pango_cairo_show_layout(self.context, layout);
    }

    fn settingsBodyStyle(self: *Renderer) Style {
        return .{
            .font_family = if (self.settings.font_family) |family| std.mem.span(family) else "serif",
            .font_size = self.settings.font_size_pt,
            .line_height = self.settings.line_height,
            .color = rgbaColor(self.settings.text_color),
        };
    }

    fn pageMarginContent(self: *Renderer, declarations: []const u8) ![]const u8 {
        var declarations_split = css_syntax.Split{ .text = declarations, .delimiter = ';' };
        while (try declarations_split.next()) |raw| {
            const colon = std.mem.indexOfScalar(u8, raw, ':') orelse continue;
            const name = trim(raw[0..colon]);
            if (!std.mem.eql(u8, name, "content")) continue;
            return self.expandPageGeneratedContent(trim(raw[colon + 1 ..]));
        }
        return "";
    }

    fn expandPageGeneratedContent(self: *Renderer, source: []const u8) ![]const u8 {
        var result: std.ArrayList(u8) = .empty;
        var cursor: usize = 0;
        while (cursor < source.len) {
            if (source[cursor] == '"' or source[cursor] == '\'') {
                const quote = source[cursor];
                cursor += 1;
                const end = std.mem.indexOfScalarPos(u8, source, cursor, quote) orelse break;
                try result.appendSlice(self.arena.allocator(), source[cursor..end]);
                cursor = end + 1;
                continue;
            }
            var open = cursor;
            while (open < source.len and std.ascii.isAlphanumeric(source[open])) : (open += 1) {}
            if (open == cursor or open >= source.len or source[open] != '(') {
                try result.append(self.arena.allocator(), source[cursor]);
                cursor += 1;
                continue;
            }
            const close = std.mem.indexOfScalarPos(u8, source, open + 1, ')') orelse break;
            const function = trim(source[cursor..open]);
            const argument = trim(source[open + 1 .. close]);
            if (std.mem.eql(u8, function, "counter")) {
                if (std.mem.eql(u8, argument, "page")) {
                    try result.appendSlice(self.arena.allocator(), try std.fmt.allocPrint(self.arena.allocator(), "{d}", .{self.diagnostics.pages}));
                } else if (std.mem.eql(u8, argument, "pages")) {
                    try result.appendSlice(self.arena.allocator(), try std.fmt.allocPrint(self.arena.allocator(), "{d}", .{self.total_pages}));
                }
            } else if (std.mem.eql(u8, function, "string")) {
                if (self.named_strings.get(argument)) |value| try result.appendSlice(self.arena.allocator(), value);
            } else if (std.mem.eql(u8, function, "element")) {
                if (self.running_elements.get(argument)) |node| {
                    if (dom.textContent(node)) |raw| {
                        defer freeGLibMemory(raw);
                        try result.appendSlice(self.arena.allocator(), trim(cString(raw)));
                    }
                }
            }
            cursor = close + 1;
        }
        return result.items;
    }

    fn paintPageTemplate(self: *Renderer, original: *Box, x: f64, document_y: f64, fixed_position: bool) !void {
        const source = original.page_template.?;
        var template: Renderer = .{
            .arena = std.heap.ArenaAllocator.init(allocator),
            .surface = self.surface,
            .context = self.context,
            .font_map = self.font_map,
            .font_config = self.font_config,
            .font_aliases = self.font_aliases,
            .generated_styles = self.generated_styles,
            .settings = self.settings,
            .page = self.page,
            .rules = self.rules,
            .images = self.images,
            .policy = self.policy,
            .total_pages = self.total_pages,
            .diagnostics = .{ .pages = if (self.recording_page_index) |index| index + 1 else self.diagnostics.pages },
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
        try template.positionDescendants(box, box, 0, 0, true);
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
        try self.paintBox(box, page_x, page_y + (if (fixed_position) self.page_offset else 0), false);
        if (template.paint_error) |err| return err;
    }

    fn nextPageAt(self: *Renderer, document_y: f64) !void {
        if (self.transform_depth > 0 or self.stacking_depth > 0) {
            std.log.warn("unsupported CSS: a transformed or z-indexed box crosses a page break", .{});
            return error.UnsupportedCss;
        }
        var new_page = false;
        if (self.page_has_content) {
            if (self.policy) |policy| {
                if (self.diagnostics.pages >= policy.max_pages) return error.ResourceLimit;
            }
            try self.paintFixedBoxes(false);
            if (!self.counting_pages) {
                try paintFootnotes(self, false);
                try self.paintMarginBoxes(false);
            }
            if (!self.recording_enabled) c.cairo_show_page(self.context);
            self.diagnostics.pages += 1;
            new_page = true;
        }
        self.page_has_content = false;
        self.pending_page_break = false;
        self.page_offset = document_y - self.page.margin.top;
        if (self.recording_enabled) {
            if (new_page) {
                try self.startPageRecording(self.page_offset);
                self.paintPageBackground();
                if (self.active_fragment_owners.items.len > 0) {
                    const previous_index = self.recording_page_index;
                    self.recording_page_index = self.page_recordings.items.len - 1;
                    defer self.recording_page_index = previous_index;
                    for (self.active_fragment_owners.items) |owner| {
                        try self.paintBoxBackground(owner.box, owner.x, owner.document_y - self.page_offset);
                        self.paintBorders(owner.box, owner.x, owner.document_y - self.page_offset);
                        try self.paintPositionedChildren(owner.box, owner.x, owner.document_y, true);
                    }
                }
            } else if (self.page_recordings.items.len > 0) {
                self.page_recordings.items[self.page_recordings.items.len - 1].offset = self.page_offset;
            }
        } else if (new_page) {
            self.paintPageBackground();
        }
    }

    fn paintTextLine(
        self: *Renderer,
        box: *Box,
        layout: *c.PangoLayout,
        line: *c.PangoLayoutLine,
        origin_x: f64,
        paint_x: f64,
        paint_y: f64,
        line_top: f64,
        line_height: f64,
    ) !void {
        if (box.navigation_runs.len == 0) {
            c.cairo_move_to(self.context, paint_x, paint_y);
            c.pango_cairo_show_layout_line(self.context, line);
            try self.paintPendingInlineImages();
            return;
        }
        const start: usize = @intCast(c.pango_layout_line_get_start_index(line));
        const end = start + @as(usize, @intCast(c.pango_layout_line_get_length(line)));
        var cursor = start;
        for (box.navigation_runs) |run| {
            if (run.end <= cursor or run.start >= end) continue;
            const run_start = @max(cursor, run.start);
            const run_end = @min(end, run.end);
            if (run_start > cursor) try self.paintTextSegment(
                layout,
                line,
                cursor,
                run_start,
                origin_x,
                paint_x,
                paint_y,
                line_top,
                line_height,
                null,
                null,
            );
            if (run_end > run_start) try self.paintTextSegment(
                layout,
                line,
                run_start,
                run_end,
                origin_x,
                paint_x,
                paint_y,
                line_top,
                line_height,
                run.href,
                run.destination,
            );
            cursor = run_end;
            if (cursor >= end) break;
        }
        if (cursor < end) try self.paintTextSegment(
            layout,
            line,
            cursor,
            end,
            origin_x,
            paint_x,
            paint_y,
            line_top,
            line_height,
            null,
            null,
        );
    }

    fn paintTextSegment(
        self: *Renderer,
        layout: *c.PangoLayout,
        line: *c.PangoLayoutLine,
        start: usize,
        end: usize,
        origin_x: f64,
        paint_x: f64,
        paint_y: f64,
        line_top: f64,
        line_height: f64,
        href: ?[:0]const u8,
        destination: ?[:0]const u8,
    ) !void {
        if (!self.counting_pages and self.artifact_depth != 0 and
            (destination != null or (href != null and validPdfLink(href.?))))
            return error.UnsupportedArtifactNavigation;
        const line_start: usize = @intCast(c.pango_layout_line_get_start_index(line));
        const line_end = line_start + @as(usize, @intCast(c.pango_layout_line_get_length(line)));
        var first: c.PangoRectangle = undefined;
        var last: c.PangoRectangle = undefined;
        c.pango_layout_index_to_pos(layout, @intCast(start), &first);
        c.pango_layout_index_to_pos(layout, @intCast(end), &last);
        const first_x = origin_x + @as(f64, @floatFromInt(first.x)) / pango_scale;
        const last_x = origin_x + @as(f64, @floatFromInt(last.x)) / pango_scale;
        const left = @min(first_x, last_x);
        const width = @max(0.01, @abs(last_x - first_x));
        if (self.counting_pages) {
            if (destination) |name| {
                const page = @max(@as(usize, 1), self.diagnostics.pages);
                if (!self.destination_pages.contains(name))
                    try self.destination_pages.put(self.arena.allocator(), name, page);
            }
        }
        const active_destination = if (destination) |name| blk: {
            if (self.counting_pages or self.emitted_destinations.contains(name)) break :blk null;
            try self.emitted_destinations.put(self.arena.allocator(), name, {});
            break :blk name;
        } else null;
        if (self.recording_enabled and !self.counting_pages and self.recording_page_index == null and
            (href != null or active_destination != null))
        {
            try self.navigation_records.append(self.arena.allocator(), .{
                .page = self.diagnostics.pages - 1,
                .x = left,
                .y = line_top,
                .width = width,
                .height = @max(0.01, line_height),
                .href = href,
                .destination = active_destination,
            });
        }
        if (start == line_start and end == line_end) {
            c.cairo_save(self.context);
            defer c.cairo_restore(self.context);
            if (!self.recording_enabled and !self.counting_pages) {
                if (active_destination) |destination_name| {
                    try self.paintPdfDestination(
                        self.context,
                        destination_name,
                        left,
                        line_top,
                        width,
                        line_height,
                    );
                }
                try self.beginNavigationTags(self.context, null, href);
            }
            c.cairo_move_to(self.context, paint_x, paint_y);
            c.pango_cairo_show_layout_line(self.context, line);
            try self.paintPendingInlineImages();
            if (!self.recording_enabled and !self.counting_pages) {
                self.endNavigationTags(self.context, null, href);
            }
            return;
        }
        c.cairo_save(self.context);
        defer c.cairo_restore(self.context);
        c.cairo_new_path(self.context);
        c.cairo_rectangle(self.context, left, line_top, width, @max(0.01, line_height));
        c.cairo_clip(self.context);
        if (!self.recording_enabled and !self.counting_pages) {
            if (active_destination) |destination_name| {
                try self.paintPdfDestination(self.context, destination_name, left, line_top, width, line_height);
            }
            try self.beginNavigationTags(self.context, null, href);
        }
        c.cairo_move_to(self.context, paint_x, paint_y);
        c.pango_cairo_show_layout_line(self.context, line);
        try self.paintPendingInlineImages();
        if (!self.recording_enabled and !self.counting_pages) {
            self.endNavigationTags(self.context, null, href);
        }
    }

    fn paintPendingInlineImages(self: *Renderer) !void {
        for (self.pending_inline_images.items) |pending|
            try self.paintPendingInlineImage(pending);
        self.pending_inline_images.clearRetainingCapacity();
    }

    fn paintPendingInlineImage(self: *Renderer, pending: PendingInlineImage) !void {
        if (self.artifact_depth != 0) {
            self.painting_inline_image_callback = true;
            defer self.painting_inline_image_callback = false;
            try drawPlacedImage(self, pending.image, self.context, pending.x, pending.y);
            paintAccessibilityMarker(self.context, pending.x, pending.y);
            return;
        }
        const tag = try self.imageSemanticTag(pending.image.source_node.?);
        c.cairo_tag_begin(self.context, tag.name.ptr, null);
        defer c.cairo_tag_end(self.context, tag.name.ptr);
        self.painting_inline_image_callback = true;
        defer self.painting_inline_image_callback = false;
        try drawPlacedImage(self, pending.image, self.context, pending.x, pending.y);
        paintAccessibilityMarker(self.context, pending.x, pending.y);
    }

    fn paintPdfDestination(
        self: *Renderer,
        context: *c.cairo_t,
        name: [:0]const u8,
        x: f64,
        y: f64,
        width: f64,
        height: f64,
    ) !void {
        c.cairo_save(context);
        defer c.cairo_restore(context);
        c.cairo_new_path(context);
        c.cairo_rectangle(context, x, y, @max(0.01, width), @max(0.01, height));
        const attribute = try self.tagAttribute("name", name);
        c.cairo_tag_begin(context, c.CAIRO_TAG_DEST, attribute.ptr);
        c.cairo_set_source_rgba(context, 0, 0, 0, 0);
        c.cairo_fill(context);
        c.cairo_tag_end(context, c.CAIRO_TAG_DEST);
    }

    fn recordFormField(self: *Renderer, box: *Box, form: FormControl, x: f64, y: f64) !void {
        if (self.counting_pages) return;
        if (!std.math.isFinite(x) or !std.math.isFinite(y) or
            !std.math.isFinite(box.width) or !std.math.isFinite(box.height) or
            box.width <= 0 or box.height <= 0)
            return error.InvalidFormField;
        const page = if (self.recording_page_index) |index| index else self.diagnostics.pages - 1;
        const left = (x + box.style.border.left.width) * self.print_scale;
        const right = (x + box.width - box.style.border.right.width) * self.print_scale;
        const top = self.output_page.height - (y + box.style.border.top.width) * self.print_scale;
        const bottom = self.output_page.height - (y + box.height - box.style.border.bottom.width) * self.print_scale;
        if (right <= left or top <= bottom) return error.InvalidFormField;
        try self.form_fields.append(self.arena.allocator(), .{
            .kind = form.kind,
            .page = page,
            .rect = .{ left, bottom, right, top },
            .name = form.name,
            .value = form.value,
            .options = form.options,
            .checked = form.checked,
            .multiline = form.multiline,
            .readonly = form.readonly,
            .required = form.required,
        });
    }

    fn paintBox(self: *Renderer, box: *Box, original_x: f64, original_y: f64, paginate: bool) anyerror!void {
        if (box.style.display == .none) return;
        if (box.style.footnote and !self.painting_footnote) {
            try self.page_footnotes.append(self.arena.allocator(), box);
            return;
        }
        const x = original_x + if (box.style.position == .relative) (if (box.style.left) |left| left.resolve(box.width) else if (box.style.right) |right| -right.resolve(box.width) else @as(f64, 0)) else @as(f64, 0);
        const document_y = original_y + if (box.style.position == .relative) (if (box.style.top) |top| top.resolve(box.height) else if (box.style.bottom) |lower| -lower.resolve(box.height) else @as(f64, 0)) else @as(f64, 0);
        if (self.painting_inline) {
            if (self.recording_page_index) |page_index| {
                if (box.first_stacking_page) |first_page| {
                    if (page_index < first_page) return;
                }
                if (box.last_stacking_page) |last_page| {
                    if (page_index > last_page) return;
                }
            }
        }
        const bottom = self.page.height - self.page.margin.bottom;
        if (!self.painting_fixed and !self.painting_inline and (self.pending_page_break or box.style.page_break_before)) {
            if (self.page_has_content) try self.nextPageAt(document_y);
            self.pending_page_break = false;
        }
        if (box.page_scope and !self.counting_pages) self.page.name = box.style.page_name;
        const atomic = box.image != null or box.form != null or box.style.display == .inline_block;
        if (!self.painting_fixed and !self.painting_inline and (box.style.page_break_inside_avoid or (paginate and atomic)) and
            box.height <= bottom - self.page.margin.top and
            document_y - self.page_offset + box.height > bottom)
        {
            try self.nextPageAt(document_y);
        }
        const replaying_stacking_fragment = self.recording_enabled and self.page_recordings.items.len > 1 and
            self.painting_inline and self.recording_page_index != null and
            (box.style.position != .static or box.style.z_index_set or box.style.transform.count > 0);
        if (box.style.transform.count > 0 and !self.painting_fixed) {
            if (box.height > bottom - self.page.margin.top and !replaying_stacking_fragment) {
                std.log.warn("unsupported CSS: transformed box exceeds a page", .{});
                return error.UnsupportedCss;
            }
            if (!self.painting_inline and document_y - self.page_offset + box.height > bottom) try self.nextPageAt(document_y);
        }
        if (isolatesStacking(box.style) and !self.painting_fixed and !replaying_stacking_fragment and
            (box.height > bottom - self.page.margin.top or
                (!self.painting_inline and
                    (document_y - self.page_offset < self.page.margin.top or document_y - self.page_offset + box.height > bottom))))
        {
            std.log.warn("unsupported CSS: isolated context crosses a page break", .{});
            return error.UnsupportedCss;
        }
        if (box.page_template != null and !self.counting_pages) {
            try self.paintPageTemplate(box, x, document_y, box.style.position == .fixed);
            return;
        }
        if (box.style.transform.collapsed) {
            if (!self.painting_fixed and !self.painting_inline and box.style.page_break_after) self.pending_page_break = true;
            return;
        }
        const y = document_y - self.page_offset;
        box.nested_stacking_active = box.kind == .block and
            (self.recording_enabled or self.painting_fixed or self.painting_inline or
                (y >= self.page.margin.top and y + box.height <= bottom));
        defer box.nested_stacking_active = false;
        for (box.children.items) |child| {
            if (child.requires_stacking_owner and !nestedStackingActive(child)) {
                std.log.warn("unsupported CSS: a stacking owner crosses a page break", .{});
                return error.UnsupportedCss;
            }
            if (!self.recording_enabled and !nestedStackingActive(child) and isDirectStackingChild(box, child) and
                (box.kind != .block or (!self.painting_fixed and !self.painting_inline and
                    (y < self.page.margin.top or y + box.height > bottom))))
            {
                if (child.style.transform.count > 0 and child.height > bottom - self.page.margin.top) {
                    std.log.warn("unsupported CSS: transformed box exceeds a page", .{});
                    return error.UnsupportedCss;
                }
                std.log.warn("unsupported CSS: relative z-index requires a single-page block", .{});
                return error.UnsupportedCss;
            }
        }
        for (box.positioned_children.items) |child| {
            if (child.requires_stacking_owner and !nestedStackingActive(child)) {
                std.log.warn("unsupported CSS: a stacking owner crosses a page break", .{});
                return error.UnsupportedCss;
            }
        }
        if (self.painting_fixed and
            (x < 0 or x + box.width > self.page.width or y < 0 or y + box.height > self.page.height or
                (y < bottom and y + box.height > self.page.margin.top)))
            return error.InvalidCssGeometry;
        if (box.style.transform.count > 0) {
            var current: c.cairo_matrix_t = undefined;
            c.cairo_get_matrix(self.context, &current);
            const m = box.style.transform.linear;
            const combined = [4]f64{
                current.xx * m[0] + current.xy * m[1],
                current.yx * m[0] + current.yy * m[1],
                current.xx * m[2] + current.xy * m[3],
                current.yx * m[2] + current.yy * m[3],
            };
            const det = combined[0] * combined[3] - combined[1] * combined[2];
            for (combined) |entry| {
                if (!std.math.isFinite(entry) or @abs(entry) > 1000000) return unsupportedTransformGeometry();
            }
            if (!std.math.isFinite(det) or @abs(det) < 0.000000000001) return unsupportedTransformGeometry();
            if (@abs(box.style.transform_origin_x.resolve(box.width)) > 100000000 or @abs(box.style.transform_origin_y.resolve(box.height)) > 100000000) return unsupportedTransformGeometry();
            for (box.style.transform.ops[0..box.style.transform.count]) |op| {
                if (op.kind == .translate and (@abs(op.x.resolve(box.width)) > 100000000 or @abs(op.y.resolve(box.height)) > 100000000)) return unsupportedTransformGeometry();
            }
            const spatial_translation = if (box.style.transform.spatial)
                try spatialTranslation(box.style.transform, box.width, box.height, box.style.transform_origin_z)
            else
                [2]f64{ 0, 0 };
            c.cairo_save(self.context);
            self.transform_depth += 1;
            const origin_x = x + box.style.transform_origin_x.resolve(box.width);
            const origin_y = y + box.style.transform_origin_y.resolve(box.height);
            c.cairo_translate(self.context, origin_x, origin_y);
            if (box.style.transform.spatial) {
                var matrix: c.cairo_matrix_t = .{
                    .xx = m[0],
                    .yx = m[1],
                    .xy = m[2],
                    .yy = m[3],
                    .x0 = spatial_translation[0],
                    .y0 = spatial_translation[1],
                };
                c.cairo_transform(self.context, &matrix);
            } else {
                for (box.style.transform.ops[0..box.style.transform.count]) |op| {
                    switch (op.kind) {
                        .translate => c.cairo_translate(self.context, op.x.resolve(box.width), op.y.resolve(box.height)),
                        .scale => c.cairo_scale(self.context, op.values[0], op.values[1]),
                        .rotate => c.cairo_rotate(self.context, op.values[0]),
                        .rotate_x, .rotate_y, .rotate_axis, .matrix_3d => unreachable,
                        .matrix => {
                            var matrix: c.cairo_matrix_t = .{
                                .xx = op.values[0],
                                .yx = op.values[1],
                                .xy = op.values[2],
                                .yy = op.values[3],
                                .x0 = op.values[4] * 0.75,
                                .y0 = op.values[5] * 0.75,
                            };
                            c.cairo_transform(self.context, &matrix);
                        },
                    }
                }
            }
            c.cairo_translate(self.context, -origin_x, -origin_y);
        }
        defer if (box.style.transform.count > 0) {
            self.transform_depth -= 1;
            c.cairo_restore(self.context);
        };
        if (box.style.opacity < 1) {
            c.cairo_push_group(self.context);
            self.stacking_depth += 1;
        }
        defer if (box.style.opacity < 1) {
            self.stacking_depth -= 1;
            c.cairo_pop_group_to_source(self.context);
            c.cairo_paint_with_alpha(self.context, box.style.opacity);
        };
        const semantic_tag = if (self.tagged_pdf and !self.counting_pages and self.artifact_depth == 0) try self.semanticTag(box) else null;
        if (semantic_tag) |tag| {
            if (std.mem.eql(u8, tag.name, "TH") or std.mem.eql(u8, tag.name, "TD"))
                try self.table_cell_spans.append(std.heap.page_allocator, box.table_cell_span);
            c.cairo_tag_begin(self.context, tag.name.ptr, if (tag.attributes) |attributes| attributes.ptr else null);
            if (std.mem.eql(u8, tag.name, "Artifact")) self.artifact_depth += 1;
        }
        defer if (semantic_tag) |tag| {
            if (std.mem.eql(u8, tag.name, "Artifact")) self.artifact_depth -= 1;
            c.cairo_tag_end(self.context, tag.name.ptr);
        };
        try self.paintBoxBackground(box, x, y);
        if (box.nested_stacking_active) self.paintBorders(box, x, y);
        if (box.form) |form| try self.recordFormField(box, form, x, y);
        const fragment_owner_len = self.active_fragment_owners.items.len;
        defer self.active_fragment_owners.items.len = fragment_owner_len;
        const border = box.style.border;
        const has_border = border.top.width > 0 or border.right.width > 0 or
            border.bottom.width > 0 or border.left.width > 0;
        const has_background = self.settings.print_backgrounds != 0 and
            (box.style.background != null or box.style.gradient != null or box.style.background_count > 0);
        if (self.recording_enabled and !self.painting_inline and box.kind == .block and
            (hasNegativeStackingItem(box) or has_background or has_border))
        {
            try self.active_fragment_owners.append(self.arena.allocator(), .{
                .box = box,
                .x = x,
                .document_y = document_y,
            });
        }
        const list_item = if (semantic_tag) |tag| std.mem.eql(u8, tag.name, "LI") else false;
        if (list_item and box.marker != null and hasNegativeStackingItem(box))
            return error.UnsupportedPdfUaListStacking;
        var list_body_open = false;
        defer if (list_body_open) c.cairo_tag_end(self.context, "LBody");
        if (list_item and box.marker == null) {
            c.cairo_tag_begin(self.context, "LBody", null);
            list_body_open = true;
        }
        try self.paintPositionedChildren(box, x, document_y, true);
        if (box.marker) |marker| {
            if (list_item) c.cairo_tag_begin(self.context, "Lbl", null);
            c.cairo_move_to(self.context, x - 30, y);
            c.pango_cairo_show_layout(self.context, marker);
            if (list_item) c.cairo_tag_end(self.context, "Lbl");
            self.page_has_content = true;
        }
        if (list_item and !list_body_open) {
            c.cairo_tag_begin(self.context, "LBody", null);
            list_body_open = true;
        }
        if (box.barcode) |barcode| {
            const content_width = @max(1, box.width - box.style.padding.horizontal() - box.style.border.horizontal());
            const content_height = @max(1, box.height - box.style.padding.vertical() - box.style.border.vertical());
            try barcodes.draw(
                self.context,
                barcode,
                x + box.style.padding.left + box.style.border.left.width,
                y + box.style.padding.top + box.style.border.top.width,
                content_width,
                content_height,
                .{ box.style.color.red, box.style.color.green, box.style.color.blue, box.style.color.alpha },
            );
            if (self.tagged_pdf and !self.counting_pages and (self.artifact_depth != 0 or semantic_tag != null))
                paintAccessibilityMarker(self.context, x + @min(content_width / 2, 1), y + @min(content_height / 2, 1));
            self.page_has_content = true;
        } else if (box.form != null and box.form.?.kind != .text) {
            self.page_has_content = true;
        } else if (box.image) |image| {
            if (self.tagged_pdf and !self.counting_pages and self.artifact_depth == 0 and image.source_node != null) {
                const tag = try self.imageSemanticTag(image.source_node.?);
                c.cairo_tag_begin(self.context, tag.name.ptr, null);
                defer c.cairo_tag_end(self.context, tag.name.ptr);
                try drawPlacedImage(self, image, self.context, x, y);
                paintAccessibilityMarker(self.context, x + @min(image.width / 2, 1), y + @min(image.height / 2, 1));
            } else {
                try drawPlacedImage(self, image, self.context, x, y);
                if (self.tagged_pdf and !self.counting_pages and self.artifact_depth != 0)
                    paintAccessibilityMarker(self.context, x + @min(image.width / 2, 1), y + @min(image.height / 2, 1));
            }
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
            var line_index: usize = 0;
            var fragment_start: usize = 0;
            var fragment_end: usize = std.math.maxInt(usize);
            const line_count: usize = @intCast(c.pango_layout_get_line_count(layout));
            while (true) {
                var logical: c.PangoRectangle = undefined;
                c.pango_layout_iter_get_line_extents(iter, null, &logical);
                const geometry = layoutGeometry(layout);
                const line_y = document_y + if (geometry) |value| value.lines[line_index].y else @as(f64, @floatFromInt(logical.y)) / pango_scale;
                const line_height = if (geometry) |value| value.lines[line_index].height else @as(f64, @floatFromInt(logical.height)) / pango_scale;
                if (box.inline_fragment_line) |fragment_line| {
                    if (line_index != fragment_line) {
                        if (c.pango_layout_iter_next_line(iter) == 0) break;
                        line_index += 1;
                        continue;
                    }
                }
                if (!self.painting_fixed and !self.painting_inline and (box.style.widows > 0 or box.style.orphans > 0)) {
                    if (line_index == fragment_end) {
                        try self.nextPageAt(line_y);
                        fragment_start = line_index;
                    }
                    if (line_index == fragment_start) {
                        var fit = try fittingLines(iter, geometry, line_index, document_y - self.page_offset, bottom);
                        const remaining = line_count - line_index;
                        if (fit < remaining and self.page_has_content and
                            (fit < box.style.orphans or
                                (remaining - fit < box.style.widows and remaining < box.style.widows + box.style.orphans)))
                        {
                            try self.nextPageAt(line_y);
                            fit = try fittingLines(iter, geometry, line_index, document_y - self.page_offset, bottom);
                        }
                        if (fit < remaining and remaining - fit < box.style.widows and remaining > box.style.widows) {
                            const reduced = remaining - box.style.widows;
                            if (reduced >= box.style.orphans and reduced > 0) fit = @min(fit, reduced);
                        }
                        fragment_end = if (fit > 0) line_index + fit else std.math.maxInt(usize);
                    }
                }
                if (!self.painting_fixed and !self.painting_inline and line_y - self.page_offset + line_height > bottom) try self.nextPageAt(line_y);
                if (self.painting_inline) {
                    if (self.recording_page_index) |page_index| {
                        if (box.stacking_line_pages.items.len == line_count and
                            box.stacking_line_pages.items[line_index] != page_index)
                        {
                            if (c.pango_layout_iter_next_line(iter) == 0) break;
                            line_index += 1;
                            continue;
                        }
                    }
                }
                const baseline = if (geometry) |value| value.lines[line_index].baseline else @as(f64, @floatFromInt(c.pango_layout_iter_get_baseline(iter))) / pango_scale;
                const line = c.pango_layout_iter_get_line_readonly(iter) orelse return error.PangoLayoutIterationFailed;
                const line_x = if (geometry) |value| value.lines[line_index].x else @as(f64, @floatFromInt(logical.x)) / pango_scale;
                const paint_x = x + offset + line_x;
                const paint_y = document_y - self.page_offset + baseline;
                if (box.has_inline_stacking) {
                    self.inline_stacking.clearRetainingCapacity();
                    c.cairo_push_group(self.context);
                    self.collecting_inline = true;
                    c.cairo_move_to(self.context, paint_x, paint_y);
                    c.pango_cairo_show_layout_line(self.context, line);
                    self.collecting_inline = false;
                    const discarded = c.cairo_pop_group(self.context) orelse return error.PdfRenderingFailed;
                    c.cairo_pattern_destroy(discarded);
                    if (self.paint_error) |err| return err;
                    std.mem.sort(InlineStackingPaint, self.inline_stacking.items, {}, struct {
                        fn less(_: void, a: InlineStackingPaint, b: InlineStackingPaint) bool {
                            if (a.box.style.z_index != b.box.style.z_index)
                                return a.box.style.z_index < b.box.style.z_index;
                            return a.box.document_order < b.box.document_order;
                        }
                    }.less);
                    for (self.inline_stacking.items) |item| {
                        if (item.box.style.z_index >= 0) break;
                        try self.paintInlineStackingItem(item);
                    }
                }
                try self.paintTextLine(
                    box,
                    layout,
                    line,
                    x + offset,
                    paint_x,
                    paint_y,
                    line_y - self.page_offset,
                    line_height,
                );
                if (self.paint_error) |err| return err;
                if (box.has_inline_stacking) {
                    for (self.inline_stacking.items) |item| {
                        if (item.box.style.z_index < 0) continue;
                        try self.paintInlineStackingItem(item);
                    }
                }
                if (c.pango_layout_line_get_length(line) > 0) self.page_has_content = true;
                if (c.pango_layout_iter_next_line(iter) == 0) break;
                line_index += 1;
            }
        } else if (box.kind == .table) {
            if (box.caption) |caption| try self.paintBox(caption, x + caption.x, document_y + caption.y, true);
            for (box.children.items) |row| {
                const row_y = document_y + row.y;
                if (!self.painting_fixed and !self.painting_inline and row_y - self.page_offset + @max(row.height, row.pagination_height) > bottom) {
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
                if (nestedStackingActive(child)) continue;
                if (isDirectStackingChild(box, child)) {
                    if (!self.painting_fixed and !self.painting_inline) {
                        const child_document_y = document_y + child.y;
                        if (child.style.page_break_inside_avoid) {
                            if (child.height > self.page.height - self.page.margin.vertical()) {
                                std.log.warn("unsupported CSS: page-break-inside: avoid on an oversized stacking item", .{});
                                return error.UnsupportedCss;
                            }
                            if (child_document_y - self.page_offset + child.height > bottom) {
                                if (!self.recording_enabled) {
                                    std.log.warn("unsupported CSS: page-break-inside: avoid requires buffered stacking", .{});
                                    return error.UnsupportedCss;
                                }
                                try self.nextPageAt(child_document_y);
                                if (!self.counting_pages and self.page_recordings.items.len > 0) {
                                    child.first_stacking_page = self.page_recordings.items.len - 1;
                                }
                            }
                            child.flow_break_inside_processed = true;
                        }
                        if (self.pending_page_break or child.style.page_break_before) {
                            child.flow_break_processed = true;
                            if (self.page_has_content) try self.nextPageAt(child_document_y);
                            self.pending_page_break = false;
                            if (self.recording_enabled and !self.counting_pages and self.page_recordings.items.len > 0) {
                                child.first_stacking_page = self.page_recordings.items.len - 1;
                            }
                        }
                        if (child.style.page_break_after) {
                            if (!self.recording_enabled) {
                                std.log.warn("unsupported CSS: page-break-after on an unbuffered stacking item", .{});
                                return error.UnsupportedCss;
                            }
                            child.flow_break_after_processed = true;
                        }
                        const negative_text_needs_pagination = stackingZIndex(child) < 0 and
                            !child.stacking_text_pagination_processed and hasTextLayout(child);
                        const can_paginate_negative = !self.painting_inline and self.recording_page_index == null;
                        if (self.recording_enabled and (stackingZIndex(child) >= 0 or
                            (negative_text_needs_pagination and can_paginate_negative)))
                        {
                            try self.paginateStackingText(child, child_document_y);
                        }
                        if (child.flow_break_after_processed) {
                            if (!self.counting_pages and self.page_recordings.items.len > 0) {
                                child.last_stacking_page = self.page_recordings.items.len - 1;
                            }
                            self.page_has_content = true;
                            try self.nextPageAt(child_document_y + child.height);
                        }
                    }
                    continue;
                }
                try self.paintBox(child, x + child.x, document_y + child.y, box.kind != .row);
            }
        }
        if (!box.nested_stacking_active) self.paintBorders(box, x, document_y - self.page_offset);
        try self.paintPositionedChildren(box, x, document_y, false);
        const is_root = if (self.root_stacking_box) |root| root == box else false;
        if (!is_root and self.settings.print_backgrounds != 0 and box.height > 0) {
            if (box.style.background != null or box.style.gradient != null) self.page_has_content = true;
            for (box.background_images[0..box.style.background_count]) |image| {
                if (image != null) self.page_has_content = true;
            }
        }
        if (!self.painting_fixed and !self.painting_inline and box.style.page_break_after) self.pending_page_break = true;
    }

    fn fittingLines(iter: *c.PangoLayoutIter, geometry: ?*LayoutGeometry, first: usize, y: f64, bottom: f64) !usize {
        const scan = c.pango_layout_iter_copy(iter) orelse return error.PangoLayoutIterationFailed;
        defer c.pango_layout_iter_free(scan);
        var count: usize = 0;
        while (true) {
            var logical: c.PangoRectangle = undefined;
            c.pango_layout_iter_get_line_extents(scan, null, &logical);
            const top = if (geometry) |g| g.lines[first + count].y else @as(f64, @floatFromInt(logical.y)) / pango_scale;
            const height = if (geometry) |g| g.lines[first + count].height else @as(f64, @floatFromInt(logical.height)) / pango_scale;
            if (y + top + height > bottom) break;
            count += 1;
            if (c.pango_layout_iter_next_line(scan) == 0) break;
        }
        return count;
    }

    fn currentFragmentPage(self: *Renderer) !usize {
        if (self.counting_pages) {
            if (self.diagnostics.pages == 0) return error.PdfRenderingFailed;
            return self.diagnostics.pages - 1;
        }
        if (self.page_recordings.items.len == 0) return error.PdfRenderingFailed;
        return self.page_recordings.items.len - 1;
    }

    fn paginateStackingText(self: *Renderer, box: *Box, document_y: f64) !void {
        box.stacking_text_pagination_processed = true;
        defer box.stacking_text_pagination_processed = false;
        if (box.layout) |layout| try self.paginateTextLayout(box, layout, document_y);
        for (box.children.items) |child| {
            const child_document_y = document_y + child.y;
            if (child.style.page_break_inside_avoid) {
                if (child.height > self.page.height - self.page.margin.vertical()) {
                    std.log.warn("unsupported CSS: page-break-inside: avoid on an oversized nested stacking item", .{});
                    return error.UnsupportedCss;
                }
                if (child_document_y - self.page_offset + child.height > self.page.height - self.page.margin.bottom) {
                    try self.nextPageAt(child_document_y);
                    child.first_stacking_page = try self.currentFragmentPage();
                }
                child.flow_break_inside_processed = true;
            }
            if (self.pending_page_break or child.style.page_break_before) {
                child.flow_break_processed = true;
                if (self.page_has_content) try self.nextPageAt(child_document_y);
                self.pending_page_break = false;
                child.first_stacking_page = try self.currentFragmentPage();
            }
            try self.paginateStackingText(child, document_y + child.y);
            if (child.style.page_break_after) {
                child.flow_break_after_processed = true;
                child.last_stacking_page = try self.currentFragmentPage();
                self.page_has_content = true;
                try self.nextPageAt(child_document_y + child.height);
            }
        }
    }

    fn paginateTextLayout(self: *Renderer, box: *Box, layout: *c.PangoLayout, document_y: f64) !void {
        const iter = c.pango_layout_get_iter(layout) orelse return error.PangoLayoutIterationFailed;
        defer c.pango_layout_iter_free(iter);
        const geometry = layoutGeometry(layout);
        const line_count: usize = @intCast(c.pango_layout_get_line_count(layout));
        box.stacking_line_pages.clearRetainingCapacity();
        if (line_count == 0) return;
        var line_index: usize = 0;
        var fragment_start: usize = 0;
        var fragment_end: usize = std.math.maxInt(usize);
        const bottom = self.page.height - self.page.margin.bottom;
        while (true) {
            var logical: c.PangoRectangle = undefined;
            c.pango_layout_iter_get_line_extents(iter, null, &logical);
            const line_y = document_y + if (geometry) |value| value.lines[line_index].y else @as(f64, @floatFromInt(logical.y)) / pango_scale;
            const line_height = if (geometry) |value| value.lines[line_index].height else @as(f64, @floatFromInt(logical.height)) / pango_scale;
            if (box.style.widows > 0 or box.style.orphans > 0) {
                if (line_index == fragment_end) {
                    try self.nextPageAt(line_y);
                    fragment_start = line_index;
                }
                if (line_index == fragment_start) {
                    var fit = try fittingLines(iter, geometry, line_index, document_y - self.page_offset, bottom);
                    const remaining = line_count - line_index;
                    if (fit < remaining and self.page_has_content and
                        (fit < box.style.orphans or
                            (remaining - fit < box.style.widows and remaining < box.style.widows + box.style.orphans)))
                    {
                        try self.nextPageAt(line_y);
                        fit = try fittingLines(iter, geometry, line_index, document_y - self.page_offset, bottom);
                    }
                    if (fit < remaining and remaining - fit < box.style.widows and remaining > box.style.widows) {
                        const reduced = remaining - box.style.widows;
                        if (reduced >= box.style.orphans and reduced > 0) fit = @min(fit, reduced);
                    }
                    fragment_end = if (fit > 0) line_index + fit else std.math.maxInt(usize);
                }
            }
            if (line_y - self.page_offset + line_height > bottom) try self.nextPageAt(line_y);
            const line = c.pango_layout_iter_get_line_readonly(iter) orelse return error.PangoLayoutIterationFailed;
            if (c.pango_layout_line_get_length(line) > 0) self.page_has_content = true;
            const page_index = try self.currentFragmentPage();
            try box.stacking_line_pages.append(self.arena.allocator(), page_index);
            if (c.pango_layout_iter_next_line(iter) == 0) break;
            line_index += 1;
        }
    }

    fn paintInlineStackingItem(self: *Renderer, item: InlineStackingPaint) !void {
        const was_inline = self.painting_inline;
        self.painting_inline = true;
        defer self.painting_inline = was_inline;
        const box = item.box;
        try self.paintBox(
            box,
            item.x + box.style.margin.left,
            item.line_baseline - item.box_baseline + self.page_offset,
            false,
        );
    }

    fn paintBackgroundImage(self: *Renderer, box: *Box, image: *image_io.Image, layer: usize, x: f64, y: f64) !void {
        const area_width = @max(0, box.width - box.style.border.horizontal());
        const area_height = @max(0, box.height - box.style.border.vertical());
        if (area_width == 0 or area_height == 0 or image.width <= 0 or image.height <= 0) return;
        const size = box.style.background_sizes[layer];
        var width = image.width;
        var height = image.height;
        if (size.mode != .explicit) {
            const sx = area_width / image.width;
            const sy = area_height / image.height;
            const scale = if (size.mode == .contain) @min(sx, sy) else @max(sx, sy);
            width *= scale;
            height *= scale;
        } else {
            if (size.x) |length| width = length.resolve(area_width);
            if (size.y) |length| height = length.resolve(area_height);
            if (size.x == null and size.y != null) width = image.width * height / image.height;
            if (size.y == null and size.x != null) height = image.height * width / image.width;
        }
        if (!std.math.isFinite(width) or !std.math.isFinite(height) or width <= 0 or height <= 0) return;
        const position = box.style.background_positions[layer];
        const left = x + box.style.border.left.width;
        const top = y + box.style.border.top.width;
        var start_x = left + position.x.resolve(area_width - width);
        var start_y = top + position.y.resolve(area_height - height);
        const repeat = box.style.background_repeats[layer];
        const repeat_x = repeat == .repeat or repeat == .x;
        const repeat_y = repeat == .repeat or repeat == .y;
        if (repeat_x) start_x += @floor((x - start_x) / width) * width;
        if (repeat_y) start_y += @floor((y - start_y) / height) * height;
        const cols = if (repeat_x) @ceil((x + box.width - start_x) / width) else 1;
        const rows = if (repeat_y) @ceil((y + box.height - start_y) / height) else 1;
        if (!std.math.isFinite(cols) or !std.math.isFinite(rows) or cols < 0 or rows < 0 or cols * rows > 4096) return error.ResourceLimit;
        c.cairo_save(self.context);
        defer c.cairo_restore(self.context);
        roundedRectangle(self.context, x, y, box.width, box.height, box.style.radius);
        c.cairo_clip(self.context);
        var placed: PlacedImage = .{ .source = image, .style = .{}, .width = width, .height = height };
        for (0..@as(usize, @intFromFloat(rows))) |row| {
            for (0..@as(usize, @intFromFloat(cols))) |col| {
                try drawPlacedImage(self, &placed, self.context, start_x + @as(f64, @floatFromInt(col)) * width, start_y + @as(f64, @floatFromInt(row)) * height);
            }
        }
    }

    fn paintBoxBackground(self: *Renderer, box: *Box, x: f64, y: f64) !void {
        if (self.settings.print_backgrounds == 0) return;
        var has_background = box.style.background != null or box.style.gradient != null;
        for (box.background_images[0..box.style.background_count]) |image|
            has_background = has_background or image != null;
        if (!has_background) return;
        if (box.style.background) |color| {
            setColor(self.context, color);
            roundedRectangle(self.context, x, y, box.width, box.height, box.style.radius);
            c.cairo_fill(self.context);
        }
        if (box.style.gradient) |gradient| {
            const radians = gradient.angle * std.math.pi / 180;
            const dx = @sin(radians);
            const dy = -@cos(radians);
            const length = @abs(box.width * dx) + @abs(box.height * dy);
            const pattern = c.cairo_pattern_create_linear(
                x + box.width / 2 - dx * length / 2,
                y + box.height / 2 - dy * length / 2,
                x + box.width / 2 + dx * length / 2,
                y + box.height / 2 + dy * length / 2,
            ) orelse return error.PdfRenderingFailed;
            defer c.cairo_pattern_destroy(pattern);
            for (gradient.colors[0..gradient.count], 0..) |color, index| {
                c.cairo_pattern_add_color_stop_rgba(
                    pattern,
                    @as(f64, @floatFromInt(index)) / @as(f64, @floatFromInt(gradient.count - 1)),
                    color.red,
                    color.green,
                    color.blue,
                    color.alpha,
                );
            }
            if (c.cairo_pattern_status(pattern) != c.CAIRO_STATUS_SUCCESS) return error.PdfRenderingFailed;
            c.cairo_set_source(self.context, pattern);
            roundedRectangle(self.context, x, y, box.width, box.height, box.style.radius);
            c.cairo_fill(self.context);
        }
        var layer = box.style.background_count;
        while (layer > 0) {
            layer -= 1;
            if (box.background_images[layer]) |image| try self.paintBackgroundImage(box, image, layer, x, y);
        }
        const is_root = if (self.root_stacking_box) |root| root == box else false;
        if (box.height > 0 and has_background and !is_root) {
            self.page_has_content = true;
        }
    }

    fn paintPositionedChildren(self: *Renderer, box: *Box, x: f64, document_y: f64, negative: bool) anyerror!void {
        const Entry = struct { box: *Box, index: usize, relative: bool, x: f64, y: f64 };
        var count: usize = if (box.nested_stacking_active) box.nested_stacking_children.items.len else 0;
        for (box.positioned_children.items) |child| {
            if (!nestedStackingActive(child)) count += 1;
        }
        for (box.children.items) |child| {
            if (!nestedStackingActive(child) and isDirectStackingChild(box, child)) count += 1;
        }
        if (count == 0) return;
        const entries = try allocator.alloc(Entry, count);
        defer allocator.free(entries);
        var index: usize = 0;
        for (box.positioned_children.items) |child| {
            if (nestedStackingActive(child)) continue;
            entries[index] = .{ .box = child, .index = index, .relative = false, .x = child.x, .y = child.y };
            index += 1;
        }
        if (box.nested_stacking_active) for (box.nested_stacking_children.items) |child| {
            entries[index] = .{ .box = child.box, .index = index, .relative = child.box.style.position != .absolute, .x = child.x, .y = child.y };
            index += 1;
        };
        for (box.children.items) |child| {
            if (nestedStackingActive(child) or !isDirectStackingChild(box, child)) continue;
            entries[index] = .{ .box = child, .index = index, .relative = true, .x = child.x, .y = child.y };
            index += 1;
        }
        std.mem.sort(Entry, entries, {}, struct {
            fn less(_: void, a: Entry, b: Entry) bool {
                if (stackingZIndex(a.box) != stackingZIndex(b.box)) return stackingZIndex(a.box) < stackingZIndex(b.box);
                if (a.box.document_order != b.box.document_order) return a.box.document_order < b.box.document_order;
                return a.index < b.index;
            }
        }.less);
        for (entries) |entry| {
            if ((stackingZIndex(entry.box) < 0) != negative) continue;
            const is_direct_flow_item = entry.relative and isDirectStackingChild(box, entry.box);
            if (negative and is_direct_flow_item) {
                if (self.pending_page_break or
                    (entry.box.style.page_break_before and !entry.box.flow_break_processed)) continue;
                if (entry.box.style.page_break_inside_avoid and !entry.box.flow_break_inside_processed) {
                    const item_y = document_y + entry.y - self.page_offset;
                    const bottom = self.page.height - self.page.margin.bottom;
                    if (item_y + entry.box.height > bottom) continue;
                    entry.box.flow_break_inside_processed = true;
                }
            }
            if (entry.relative and entry.box.style.position != .absolute and entry.box.style.position != .fixed and
                ((entry.box.style.page_break_after and !entry.box.flow_break_after_processed and
                    !(negative and is_direct_flow_item)) or
                    (entry.box.style.page_break_before and !entry.box.flow_break_processed)))
            {
                std.log.warn("unsupported CSS: page-break controls on an unprocessed in-flow stacking item", .{});
                return error.UnsupportedCss;
            }
            if (self.recording_enabled) {
                const fixed_to_transform = box.style.transform.count > 0 and entry.box.style.position == .fixed;
                if (fixed_to_transform and
                    !self.counting_pages and entry.box.first_stacking_page == null and entry.box.last_stacking_page == null)
                {
                    const page_index = if (self.recording_page_index) |page_index|
                        page_index
                    else if (self.page_recordings.items.len > 0)
                        self.page_recordings.items.len - 1
                    else
                        return error.PdfRenderingFailed;
                    entry.box.first_stacking_page = page_index;
                    entry.box.last_stacking_page = page_index;
                }
                try self.paintStackingEntryOnPages(entry.box, x + entry.x, document_y + entry.y, fixed_to_transform);
                continue;
            }
            const was_inline = self.painting_inline;
            if (entry.relative) {
                self.stacking_depth += 1;
            } else {
                self.painting_inline = true;
            }
            defer {
                if (entry.relative) self.stacking_depth -= 1;
                self.painting_inline = was_inline;
            }
            try self.paintBox(entry.box, x + entry.x, document_y + entry.y, false);
        }
    }

    fn paintStackingEntryOnPages(self: *Renderer, box: *Box, x: f64, document_y: f64, fixed_to_transform: bool) !void {
        const out_of_flow = box.style.position == .absolute or box.style.position == .fixed;
        if ((!out_of_flow and box.style.page_break_inside_avoid and !box.flow_break_inside_processed) or
            ((box.style.widows != 2 or box.style.orphans != 2) and
                !hasTextLayout(box)) or
            hasDescendantPageFragmentationControls(box))
        {
            std.log.warn("unsupported CSS: page-break controls inside a fragmented stacking item", .{});
            return error.UnsupportedCss;
        }
        const saved_context = self.context;
        const saved_offset = self.page_offset;
        const saved_page_has_content = self.page_has_content;
        const saved_painting_inline = self.painting_inline;
        const saved_painting_fixed = self.painting_fixed;
        const saved_page_index = self.recording_page_index;
        defer {
            self.context = saved_context;
            self.page_offset = saved_offset;
            self.page_has_content = saved_page_has_content;
            self.painting_inline = saved_painting_inline;
            self.painting_fixed = saved_painting_fixed;
            self.recording_page_index = saved_page_index;
        }
        const stacking_start = box.first_stacking_page orelse 0;
        if (saved_page_index) |page_index| {
            if (page_index < stacking_start) return;
        }
        const first_index = saved_page_index orelse stacking_start;
        if (first_index >= self.page_recordings.items.len) return;
        var end_index = if (saved_page_index == null) self.page_recordings.items.len else first_index + 1;
        if (!self.counting_pages) {
            if (box.last_stacking_page) |last_page| end_index = @min(end_index, last_page + 1);
        }
        if (first_index >= end_index) return;
        for (first_index..end_index) |page_index| {
            if (box.style.position == .fixed and
                ((box.page_visibility == .first and page_index != 0) or
                    (box.page_visibility == .last and page_index + 1 != self.page_recordings.items.len))) continue;
            const page = self.page_recordings.items[page_index];
            self.context = page.context;
            self.page_offset = page.offset;
            self.page_has_content = false;
            self.painting_inline = true;
            self.painting_fixed = saved_painting_fixed;
            self.recording_page_index = page_index;
            try self.paintBox(box, x, if (box.style.position == .fixed and !fixed_to_transform) page.offset + document_y else document_y, false);
        }
    }

    fn paintBorders(self: *Renderer, box: *Box, x: f64, y: f64) void {
        const borders = box.style.border;
        if (borders.top.width <= 0 and borders.bottom.width <= 0 and
            borders.left.width <= 0 and borders.right.width <= 0) return;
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

fn startsWithIgnoreCase(value: []const u8, prefix: []const u8) bool {
    return value.len >= prefix.len and std.ascii.eqlIgnoreCase(value[0..prefix.len], prefix);
}

fn collectTocContainers(
    nodes: ?*dom.Node,
    result: *std.ArrayList(*dom.Node),
    alloc: std.mem.Allocator,
) anyerror!void {
    var current = nodes;
    while (current) |node| : (current = node.next) {
        if (node.type == c.LXB_DOM_NODE_TYPE_ELEMENT and !tagEquals(node, "nav") and
            (hasClass(node, "toc") or hasClass(node, "table-of-contents") or hasAttribute(node, "data-toc")))
        {
            try result.append(alloc, node);
            continue;
        }
        try collectTocContainers(node.first_child, result, alloc);
    }
}

fn hasAttribute(node: *dom.Node, name: [*:0]const u8) bool {
    const value = dom.getAttribute(node, name) orelse return false;
    freeGLibMemory(value);
    return true;
}

fn documentHasId(doc: ?*dom.Document, expected: []const u8) bool {
    const typed = doc orelse return false;
    const root = dom.root(typed) orelse return false;
    var current: ?*dom.Node = root;
    while (current) |node| {
        if (node.type == c.LXB_DOM_NODE_TYPE_ELEMENT) {
            if (dom.getAttribute(node, "id")) |raw| {
                defer freeGLibMemory(raw);
                if (std.mem.eql(u8, cString(raw), expected)) return true;
            }
        }
        if (node.first_child) |child| {
            current = child;
            continue;
        }
        var cursor = node;
        while (cursor != root and cursor.next == null) cursor = cursor.parent orelse return false;
        current = if (cursor == root) null else cursor.next;
    }
    return false;
}

fn collectTocHeadings(
    nodes: ?*dom.Node,
    result: *std.ArrayList(*dom.Node),
    alloc: std.mem.Allocator,
) anyerror!void {
    var current = nodes;
    while (current) |node| : (current = node.next) {
        if (node.type != c.LXB_DOM_NODE_TYPE_ELEMENT) continue;
        if (hasClass(node, "toc") or hasClass(node, "table-of-contents")) continue;
        if (hasAttribute(node, "data-toc-exclude")) continue;
        const tag = nodeTag(node);
        if (tag.len == 2 and tag[0] == 'h' and tag[1] >= '1' and tag[1] <= '6') {
            try result.append(alloc, node);
        }
        try collectTocHeadings(node.first_child, result, alloc);
    }
}

pub fn renderFileToPdf(input_uri: [*:0]const u8, options: stencil.Options, output_path: [*:0]const u8) !void {
    _ = try renderFileToPdfWithPolicy(input_uri, options, output_path, null, &.{}, &.{});
}

pub const Diagnostics = struct {
    pages: usize = 1,
    unsupported_css: usize = 0,
    missing_glyphs: usize = 0,
    language: [64]u8 = @splat(0),
    language_len: usize = 0,
    details: [4096]u8 = @splat(0),
    details_len: usize = 0,
    image_alternatives: [][]u8 = &.{},
    table_cell_spans: []stencil.PdfTableCellSpan = &.{},
    form_fields: []stencil.PdfFormField = &.{},

    pub fn deinit(self: Diagnostics) void {
        for (self.image_alternatives) |alternative| std.heap.page_allocator.free(alternative);
        std.heap.page_allocator.free(self.image_alternatives);
        std.heap.page_allocator.free(self.table_cell_spans);
        for (self.form_fields) |field| {
            std.heap.page_allocator.free(field.name);
            std.heap.page_allocator.free(field.value);
            for (field.options) |option| std.heap.page_allocator.free(option);
            std.heap.page_allocator.free(field.options);
        }
        std.heap.page_allocator.free(self.form_fields);
    }
};

pub fn renderFileToPdfWithPolicy(input_uri: [*:0]const u8, options: stencil.Options, output_path: [*:0]const u8, policy: ?maestro.Policy, stylesheets: []const maestro.Stylesheet, resources: []const maestro.Resource) !Diagnostics {
    return renderFileToPdfWithPolicyAndConformance(input_uri, options, output_path, policy, stylesheets, resources, .none);
}

pub fn renderFileToPdfWithPolicyAndConformance(input_uri: [*:0]const u8, options: stencil.Options, output_path: [*:0]const u8, policy: ?maestro.Policy, stylesheets: []const maestro.Stylesheet, resources: []const maestro.Resource, conformance: stencil.Conformance) !Diagnostics {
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
    if (std.mem.trim(u8, html, " \t\n\r\x0c").len == 0) return error.EmptyHtmlDocument;
    const doc = dom.parse(html) orelse return error.HtmlParseFailed;
    defer dom.destroy(doc);
    const root = dom.root(doc) orelse return error.EmptyHtmlDocument;
    if (policy) |limits| try checkDocument(root.first_child, limits);
    var renderer = try Renderer.init(output_path, options, conformance == .pdfua_1 or conformance == .pdfa_2b_pdfua_1);
    defer renderer.deinit();
    errdefer if (renderer.diagnostics.details_len != 0) {
        std.log.warn("CSS diagnostics: {s}", .{renderer.diagnostics.details[0..renderer.diagnostics.details_len]});
    };
    renderer.policy = policy;
    renderer.stylesheets = stylesheets;
    renderer.resources = resources;
    _ = try renderer.expandTableOfContents(doc);
    renderer.images = try image_io.Images.init(renderer.arena.allocator(), input_uri, cString(path), options.imageLimits(), resources);
    try renderer.setMetadata(doc);
    renderer.preparing_media = true;
    try renderer.collectStyles(root.first_child);
    if (options.css_override) |css| try renderer.addStylesheet(std.mem.span(css));
    renderer.applyPageOptions();
    try validatePage(renderer.page);
    renderer.media_viewport = .{ .width = renderer.page.width, .height = renderer.page.height };
    renderer.page = .{};
    renderer.css_bytes = 0;
    renderer.preparing_media = false;
    try renderer.collectStyles(root.first_child);
    if (options.css_override) |css| try renderer.addStylesheet(std.mem.span(css));
    std.mem.sort(Rule, renderer.rules.items, {}, ruleLessThan);
    try renderer.collectPagedMedia(root.first_child, .{});
    try renderer.collectGeneratedContent(root.first_child);
    if (renderer.tagged_pdf) {
        try renderer.indexImageLabelTargets(root);
        try validatePdfUaImages(&renderer, root.first_child);
    }
    try renderer.renderDocument(doc);
    try renderer.finish();
    const language_raw = dom.getAttribute(root, "lang");
    defer if (language_raw != null) freeGLibMemory(language_raw);
    const language = if (language_raw) |value| std.mem.span(value) else "en";
    renderer.diagnostics.language_len = @min(language.len, renderer.diagnostics.language.len);
    @memcpy(renderer.diagnostics.language[0..renderer.diagnostics.language_len], language[0..renderer.diagnostics.language_len]);
    renderer.diagnostics.image_alternatives = try renderer.image_alternatives.toOwnedSlice(std.heap.page_allocator);
    errdefer {
        for (renderer.diagnostics.image_alternatives) |alternative| std.heap.page_allocator.free(alternative);
        std.heap.page_allocator.free(renderer.diagnostics.image_alternatives);
    }
    renderer.diagnostics.table_cell_spans = try renderer.table_cell_spans.toOwnedSlice(std.heap.page_allocator);
    errdefer std.heap.page_allocator.free(renderer.diagnostics.table_cell_spans);
    renderer.diagnostics.form_fields = try ownFormFields(renderer.form_fields.items);
    return renderer.diagnostics;
}

fn ownFormFields(fields: []const stencil.PdfFormField) ![]stencil.PdfFormField {
    const owned = try std.heap.page_allocator.alloc(stencil.PdfFormField, fields.len);
    var initialized: usize = 0;
    errdefer {
        for (owned[0..initialized]) |field| {
            std.heap.page_allocator.free(field.name);
            std.heap.page_allocator.free(field.value);
            std.heap.page_allocator.free(field.options);
        }
        std.heap.page_allocator.free(owned);
    }
    for (fields, 0..) |field, index| {
        const options = try std.heap.page_allocator.alloc([]const u8, field.options.len);
        errdefer std.heap.page_allocator.free(options);
        var copied_options: usize = 0;
        errdefer for (options[0..copied_options]) |option| std.heap.page_allocator.free(option);
        for (field.options, 0..) |option, option_index| {
            options[option_index] = try std.heap.page_allocator.dupe(u8, option);
            copied_options += 1;
        }
        owned[index] = field;
        owned[index].name = try std.heap.page_allocator.dupe(u8, field.name);
        errdefer std.heap.page_allocator.free(owned[index].name);
        owned[index].value = try std.heap.page_allocator.dupe(u8, field.value);
        owned[index].options = options;
        initialized += 1;
    }
    return owned;
}

fn validatePdfUaImages(renderer: *Renderer, node_list: ?*dom.Node) !void {
    var current = node_list;
    while (current) |node| : (current = node.next) {
        if (node.type == c.LXB_DOM_NODE_TYPE_ELEMENT and isAriaHidden(node)) continue;
        if (node.type == c.LXB_DOM_NODE_TYPE_ELEMENT and barcodeSymbology(node) != null) {
            if (dom.getAttribute(node, "role")) |role| {
                defer freeGLibMemory(role);
                if (std.ascii.eqlIgnoreCase(cString(role), "presentation") or std.ascii.eqlIgnoreCase(cString(role), "none"))
                    continue;
            }
            const alt = dom.getAttribute(node, "data-alt") orelse return error.MissingBarcodeAlternativeText;
            defer freeGLibMemory(alt);
            if (std.mem.trim(u8, cString(alt), " \t\r\n").len == 0)
                return error.MissingBarcodeAlternativeText;
        }
        if (node.type == c.LXB_DOM_NODE_TYPE_ELEMENT and (tagEquals(node, "img") or tagEquals(node, "svg"))) {
            if (try imageAlternative(renderer, node)) |alt| freeGLibMemory(alt) else continue;
            if (tagEquals(node, "svg")) continue;
        }
        try validatePdfUaImages(renderer, node.first_child);
    }
}

fn imageAlternative(renderer: *Renderer, node: *dom.Node) !?[*:0]u8 {
    if (isAriaHidden(node)) return null;
    if (dom.getAttribute(node, "role")) |role| {
        defer freeGLibMemory(role);
        if (std.ascii.eqlIgnoreCase(cString(role), "presentation") or std.ascii.eqlIgnoreCase(cString(role), "none"))
            return null;
    }
    if (dom.getAttribute(node, "aria-labelledby")) |references| {
        defer freeGLibMemory(references);
        if (try imageReferencedName(renderer, node, cString(references))) |name| return name;
    }
    if (try imageOwnName(renderer, node)) |name| return name;
    if (tagEquals(node, "img")) {
        const alt = dom.getAttribute(node, "alt") orelse return error.MissingImageAlternativeText;
        defer freeGLibMemory(alt);
        if (cString(alt).len == 0) {
            const label = dom.getAttribute(node, "aria-label");
            defer if (label != null) freeGLibMemory(label);
            const references = dom.getAttribute(node, "aria-labelledby");
            defer if (references != null) freeGLibMemory(references);
            if (label == null and references == null) return null;
        }
    }
    return error.MissingImageAlternativeText;
}

fn imageOwnName(renderer: *Renderer, node: *dom.Node) !?[*:0]u8 {
    if (dom.getAttribute(node, "aria-label")) |label| {
        if (std.mem.trim(u8, cString(label), " \t\r\n\x0c").len != 0) return label;
        freeGLibMemory(label);
    }
    if (tagEquals(node, "svg")) {
        var name: ImageLabelName = .{};
        defer name.bytes.deinit(allocator);
        try name.visitNode();
        const found = appendImageLabelSvgTitle(renderer, node, 0, &name) catch |err| switch (err) {
            error.UnsupportedPdfUaLabelledBy => return error.UnsupportedPdfUaSvgTitle,
            else => return err,
        };
        if (!found or name.bytes.items.len == 0) return null;
        return c.g_strndup(name.bytes.items.ptr, name.bytes.items.len) orelse error.OutOfMemory;
    }
    const alt = dom.getAttribute(node, "alt") orelse return null;
    if (std.mem.trim(u8, cString(alt), " \t\r\n\x0c").len == 0) {
        freeGLibMemory(alt);
        return null;
    }
    return alt;
}

const ImageLabelName = struct {
    bytes: std.ArrayList(u8) = .empty,
    pending_space: bool = false,
    nodes: usize = 0,

    fn visitNode(self: *ImageLabelName) !void {
        self.nodes += 1;
        if (self.nodes > 32768) return error.ResourceLimit;
    }

    fn append(self: *ImageLabelName, value: []const u8) !void {
        for (value) |byte| {
            if (std.mem.indexOfScalar(u8, " \t\r\n\x0c", byte) != null) {
                self.pending_space = true;
                continue;
            }
            const separator: usize = @intFromBool(self.pending_space and self.bytes.items.len != 0);
            if (self.bytes.items.len + separator + 1 > 16 * 1024) return error.ResourceLimit;
            if (separator != 0) try self.bytes.append(allocator, ' ');
            try self.bytes.append(allocator, byte);
            self.pending_space = false;
        }
    }
};

fn supportedImageLabelDisplay(value: []const u8) bool {
    return std.mem.eql(u8, value, "none") or std.mem.eql(u8, value, "block") or
        std.mem.eql(u8, value, "inline") or std.mem.eql(u8, value, "inline-block") or
        std.mem.eql(u8, value, "flex") or std.mem.eql(u8, value, "grid");
}

fn imageLabelDisplay(renderer: *Renderer, node: *dom.Node) !@FieldType(Style, "display") {
    if (try renderer.cascadedProperty(node, "visibility", null) != null)
        return error.UnsupportedPdfUaLabelledBy;
    if (try renderer.cascadedProperty(node, "display", null)) |value| {
        if (!supportedImageLabelDisplay(value)) return error.UnsupportedPdfUaLabelledBy;
    }
    return (try renderer.styleFor(node, .{})).display;
}

fn validateImageLabelPseudo(renderer: *Renderer, node: *dom.Node) !void {
    if (renderer.generated_styles.contains(node)) return;
    for ([_][]const u8{ "before", "after" }) |pseudo| {
        const raw = (try renderer.cascadedProperty(node, "content", pseudo)) orelse continue;
        const value = trim(raw);
        if (std.mem.eql(u8, value, "none") or std.mem.eql(u8, value, "normal")) continue;
        if (try renderer.cascadedProperty(node, "visibility", pseudo) != null)
            return error.UnsupportedPdfUaLabelledBy;
        if (try renderer.cascadedProperty(node, "display", pseudo)) |display| {
            if (!supportedImageLabelDisplay(display)) return error.UnsupportedPdfUaLabelledBy;
        }
        if (value.len < 2 or (value[0] != '\'' and value[0] != '"') or
            value[value.len - 1] != value[0] or
            std.mem.indexOfScalar(u8, value[1 .. value.len - 1], value[0]) != null or
            std.mem.indexOfScalar(u8, value[1 .. value.len - 1], '\\') != null)
            return error.UnsupportedPdfUaLabelledBy;
    }
}

fn imageLabelHidden(renderer: *Renderer, node: *dom.Node) !bool {
    var current: ?*dom.Node = node;
    var hidden = isAriaHidden(node);
    var depth: usize = 0;
    while (current) |item| : (current = item.parent) {
        depth += 1;
        if (depth > 128) return error.ResourceLimit;
        if (item.type != c.LXB_DOM_NODE_TYPE_ELEMENT) continue;
        if (hasAttribute(item, "hidden")) hidden = true;
        if (try imageLabelDisplay(renderer, item) == .none) hidden = true;
    }
    return hidden;
}

fn appendImageLabel(renderer: *Renderer, node: *dom.Node, include_hidden: bool, depth: usize, name: *ImageLabelName) anyerror!void {
    if (depth > 128) return error.ResourceLimit;
    try name.visitNode();
    if (node.type == c.LXB_DOM_NODE_TYPE_TEXT or node.type == c.LXB_DOM_NODE_TYPE_CDATA_SECTION) {
        try name.append(dom.nodeText(node));
        return;
    }
    if (node.type != c.LXB_DOM_NODE_TYPE_ELEMENT) return;
    const display = if (hasAttribute(node, "hidden")) .none else try imageLabelDisplay(renderer, node);
    const separated = depth != 0 and (display != .inline_flow or tagEquals(node, "br"));
    if (depth != 0 and !include_hidden and (display == .none or isAriaHidden(node))) {
        if (separated) name.pending_space = true;
        return;
    }
    try validateImageLabelPseudo(renderer, node);
    try rejectImageLabelOverrides(node);
    if (tagEquals(node, "img")) {
        const alt = dom.getAttribute(node, "alt") orelse return error.UnsupportedPdfUaLabelledBy;
        defer freeGLibMemory(alt);
        if (separated) name.pending_space = true;
        try name.append(cString(alt));
        if (separated) name.pending_space = true;
        return;
    }
    if (tagEquals(node, "svg")) {
        if (separated) name.pending_space = true;
        if (!try appendImageLabelSvgTitle(renderer, node, depth, name))
            return error.UnsupportedPdfUaLabelledBy;
        if (separated) name.pending_space = true;
        return;
    }
    if (tagEquals(node, "input") or
        tagEquals(node, "textarea") or tagEquals(node, "select") or tagEquals(node, "option") or tagEquals(node, "button") or
        tagEquals(node, "meter") or tagEquals(node, "progress") or tagEquals(node, "output") or
        tagEquals(node, "object") or tagEquals(node, "iframe") or tagEquals(node, "canvas") or
        tagEquals(node, "math") or tagEquals(node, "audio") or tagEquals(node, "video") or
        tagEquals(node, "script") or tagEquals(node, "style") or tagEquals(node, "template") or
        tagEquals(node, "noscript"))
        return error.UnsupportedPdfUaLabelledBy;
    if (separated) name.pending_space = true;
    var child: ?*dom.Node = node.first_child;
    while (child) |item| : (child = item.next)
        try appendImageLabel(renderer, item, include_hidden, depth + 1, name);
    if (separated) name.pending_space = true;
}

fn rejectImageLabelOverrides(node: *dom.Node) !void {
    for ([_][*:0]const u8{ "aria-label", "aria-labelledby", "role" }) |attribute| {
        if (dom.getAttribute(node, attribute)) |value| {
            defer freeGLibMemory(value);
            if (std.mem.trim(u8, cString(value), " \t\r\n\x0c").len != 0)
                return error.UnsupportedPdfUaLabelledBy;
        }
    }
}

fn appendImageLabelSvgTitle(renderer: *Renderer, svg: *dom.Node, depth: usize, name: *ImageLabelName) !bool {
    var child: ?*dom.Node = svg.first_child;
    while (child) |item| : (child = item.next) {
        if (depth + 1 > 128) return error.ResourceLimit;
        try name.visitNode();
        if (item.type != c.LXB_DOM_NODE_TYPE_ELEMENT or !tagEquals(item, "title")) continue;
        try rejectImageLabelOverrides(item);
        for ([_][]const u8{ "before", "after" }) |pseudo| {
            if (try renderer.cascadedProperty(item, "content", pseudo)) |raw| {
                const content = trim(raw);
                if (!std.mem.eql(u8, content, "none") and !std.mem.eql(u8, content, "normal"))
                    return error.UnsupportedPdfUaLabelledBy;
            }
        }
        var title_child: ?*dom.Node = item.first_child;
        while (title_child) |part| : (title_child = part.next) {
            if (depth + 2 > 128) return error.ResourceLimit;
            try name.visitNode();
            if (part.type == c.LXB_DOM_NODE_TYPE_TEXT or part.type == c.LXB_DOM_NODE_TYPE_CDATA_SECTION) {
                try name.append(dom.nodeText(part));
            } else if (part.type != c.LXB_DOM_NODE_TYPE_COMMENT) {
                return error.UnsupportedPdfUaLabelledBy;
            }
        }
        return true;
    }
    return false;
}

fn imageReferencedName(renderer: *Renderer, node: *dom.Node, references: []const u8) !?[*:0]u8 {
    const max_references = 32;
    var seen: [max_references]*dom.Node = undefined;
    var seen_count: usize = 0;
    var count: usize = 0;
    var name: ImageLabelName = .{};
    defer name.bytes.deinit(allocator);
    var ids = std.mem.tokenizeAny(u8, references, " \t\r\n\x0c");
    while (ids.next()) |id| {
        count += 1;
        if (count > max_references) return error.UnsupportedPdfUaLabelledBy;
        const target = renderer.image_label_targets.get(id) orelse continue;
        if (std.mem.indexOfScalar(*dom.Node, seen[0..seen_count], target) != null) continue;
        seen[seen_count] = target;
        seen_count += 1;
        if (name.bytes.items.len != 0) name.pending_space = true;
        if (target == node) {
            const content = (try imageOwnName(renderer, node)) orelse continue;
            defer freeGLibMemory(content);
            try name.append(cString(content));
        } else {
            try appendImageLabel(renderer, target, try imageLabelHidden(renderer, target), 0, &name);
        }
    }
    if (name.bytes.items.len == 0) return null;
    return c.g_strndup(name.bytes.items.ptr, name.bytes.items.len) orelse error.OutOfMemory;
}

fn isAriaHidden(node: *dom.Node) bool {
    var current: ?*dom.Node = node;
    while (current) |item| : (current = item.parent) {
        if (dom.getAttribute(item, "aria-hidden")) |hidden| {
            defer freeGLibMemory(hidden);
            if (std.ascii.eqlIgnoreCase(cString(hidden), "true") or std.mem.eql(u8, cString(hidden), "1"))
                return true;
        }
    }
    return false;
}

fn barcodeSymbology(node: *dom.Node) ?c_int {
    const explicit = dom.getAttribute(node, "data-symbology");
    defer if (explicit != null) freeGLibMemory(explicit);
    if (explicit) |value| if (barcodes.symbologyFromName(cString(value))) |id| return id;
    const explicit_type = dom.getAttribute(node, "data-type");
    defer if (explicit_type != null) freeGLibMemory(explicit_type);
    if (explicit_type) |value| if (barcodes.symbologyFromName(cString(value))) |id| return id;
    const class = dom.getAttribute(node, "class") orelse return null;
    defer freeGLibMemory(class);
    var tokens = std.mem.tokenizeAny(u8, cString(class), " \t\r\n");
    var barcode_marker = false;
    while (tokens.next()) |token| {
        if (std.mem.eql(u8, token, "barcode")) barcode_marker = true;
        if (std.mem.startsWith(u8, token, "barcode-"))
            if (barcodes.symbologyFromName(token["barcode-".len..])) |id| return id;
    }
    return if (barcode_marker) null else null;
}

fn hasBarcodeClass(node: *dom.Node) bool {
    const class = dom.getAttribute(node, "class") orelse return false;
    defer freeGLibMemory(class);
    var tokens = std.mem.tokenizeAny(u8, cString(class), " \t\r\n");
    while (tokens.next()) |token| {
        if (std.mem.eql(u8, token, "barcode") or std.mem.startsWith(u8, token, "barcode-"))
            return true;
    }
    return false;
}

fn parseIntAttribute(node: *dom.Node, name: [*:0]const u8, fallback: c_int) !c_int {
    const raw = dom.getAttribute(node, name) orelse return fallback;
    defer freeGLibMemory(raw);
    return std.fmt.parseInt(c_int, cString(raw), 10) catch return error.InvalidBarcodeOptions;
}

fn parseBoolAttribute(node: *dom.Node, name: [*:0]const u8, fallback: bool) bool {
    const raw = dom.getAttribute(node, name) orelse return fallback;
    defer freeGLibMemory(raw);
    const value = cString(raw);
    return if (std.ascii.eqlIgnoreCase(value, "false") or std.mem.eql(u8, value, "0")) false else if (std.ascii.eqlIgnoreCase(value, "true") or std.mem.eql(u8, value, "1")) true else fallback;
}

fn parseBarcode(self: *Renderer, node: *dom.Node) !?barcodes.Spec {
    const symbology = barcodeSymbology(node) orelse {
        const explicit = dom.getAttribute(node, "data-symbology") orelse dom.getAttribute(node, "data-type");
        defer if (explicit != null) freeGLibMemory(explicit);
        if (explicit != null or hasBarcodeClass(node)) return error.InvalidBarcodeOptions;
        return null;
    };
    const arena_allocator = self.arena.allocator();
    const attribute_value = dom.getAttribute(node, "data-value");
    const raw_value = attribute_value orelse dom.textContent(node) orelse return error.MissingBarcodeData;
    defer freeGLibMemory(raw_value);
    const value = if (attribute_value != null) cString(raw_value) else std.mem.trim(u8, cString(raw_value), " \t\r\n");
    if (value.len == 0 or value.len > 65535) return error.InvalidBarcodeData;
    const primary_raw = dom.getAttribute(node, "data-primary");
    defer if (primary_raw != null) freeGLibMemory(primary_raw);
    const ecc_raw = dom.getAttribute(node, "data-ecc");
    defer if (ecc_raw != null) freeGLibMemory(ecc_raw);
    const gs1_raw = dom.getAttribute(node, "data-gs1");
    defer if (gs1_raw != null) freeGLibMemory(gs1_raw);
    const spec: barcodes.Spec = .{
        .symbology = symbology,
        .value = try arena_allocator.dupe(u8, value),
        .primary = if (primary_raw) |raw| try arena_allocator.dupe(u8, cString(raw)) else "",
        .ecc = if (ecc_raw) |raw| barcodes.parseEcc(cString(raw)) orelse try parseIntAttribute(node, "data-ecc", 0) else 0,
        .option_1 = try parseIntAttribute(node, "data-option-1", 0),
        .option_2 = try parseIntAttribute(node, "data-option-2", 0),
        .option_3 = try parseIntAttribute(node, "data-option-3", 0),
        .eci = try parseIntAttribute(node, "data-eci", 0),
        .input_mode = if (gs1_raw != null and parseBoolAttribute(node, "data-gs1", false)) 2 else 1,
        .show_hrt = parseBoolAttribute(node, "data-hrt", true),
        .quiet_zone = parseBoolAttribute(node, "data-quiet-zone", true),
        .whitespace_width = try parseIntAttribute(node, "data-whitespace-width", 0),
        .whitespace_height = try parseIntAttribute(node, "data-whitespace-height", 0),
        .border_width = try parseIntAttribute(node, "data-border-width", 0),
        .rotation = try parseIntAttribute(node, "data-rotate", 0),
    };
    return spec;
}

fn parseFormControl(self: *Renderer, node: *dom.Node) !?FormControl {
    const is_input = tagEquals(node, "input");
    const is_textarea = tagEquals(node, "textarea");
    const is_select = tagEquals(node, "select");
    if (!is_input and !is_textarea and !is_select) return null;

    const type_raw = dom.getAttribute(node, "type");
    defer if (type_raw != null) freeGLibMemory(type_raw);
    const input_type = if (type_raw) |value| cString(value) else "text";
    const kind: stencil.PdfFormKind = if (std.ascii.eqlIgnoreCase(input_type, "checkbox"))
        .checkbox
    else if (std.ascii.eqlIgnoreCase(input_type, "radio"))
        .radio
    else if (is_select)
        .choice
    else if (!is_textarea and (std.ascii.eqlIgnoreCase(input_type, "button") or
        std.ascii.eqlIgnoreCase(input_type, "submit") or
        std.ascii.eqlIgnoreCase(input_type, "reset") or
        std.ascii.eqlIgnoreCase(input_type, "image") or
        std.ascii.eqlIgnoreCase(input_type, "hidden") or
        std.ascii.eqlIgnoreCase(input_type, "file")))
        return null
    else
        .text;

    const name_raw = dom.getAttribute(node, "name") orelse return error.InvalidFormField;
    defer freeGLibMemory(name_raw);
    const name = std.mem.trim(u8, cString(name_raw), " \t\r\n");
    if (name.len == 0) return error.InvalidFormField;

    const value_raw = dom.getAttribute(node, "value");
    defer if (value_raw != null) freeGLibMemory(value_raw);
    const content = if (is_textarea) dom.textContent(node) else null;
    defer if (content != null) freeGLibMemory(content);
    const value = if (value_raw) |raw|
        cString(raw)
    else if (content) |raw|
        cString(raw)
    else if (kind == .radio or kind == .checkbox)
        "Yes"
    else
        "";

    var options: std.ArrayList([]const u8) = .empty;
    var selected_value: []const u8 = "";
    if (is_select) {
        var child: ?*dom.Node = node.first_child;
        while (child) |option| : (child = option.next) {
            if (option.type != c.LXB_DOM_NODE_TYPE_ELEMENT or !tagEquals(option, "option")) continue;
            const option_content = dom.textContent(option) orelse continue;
            defer freeGLibMemory(option_content);
            const option_value_raw = dom.getAttribute(option, "value");
            defer if (option_value_raw != null) freeGLibMemory(option_value_raw);
            const option_value = if (option_value_raw) |raw| cString(raw) else std.mem.trim(u8, cString(option_content), " \t\r\n");
            try options.append(self.arena.allocator(), try self.arena.allocator().dupe(u8, option_value));
            if (hasAttribute(option, "selected") or selected_value.len == 0)
                selected_value = options.items[options.items.len - 1];
        }
        if (options.items.len == 0) return error.InvalidFormField;
    }
    return .{
        .kind = kind,
        .name = try self.arena.allocator().dupe(u8, name),
        .value = try self.arena.allocator().dupe(u8, if (kind == .choice) selected_value else value),
        .options = try options.toOwnedSlice(self.arena.allocator()),
        .checked = hasAttribute(node, "checked"),
        .multiline = is_textarea,
        .readonly = hasAttribute(node, "readonly") or hasAttribute(node, "disabled"),
        .required = hasAttribute(node, "required"),
    };
}

fn checkDocument(nodes: ?*dom.Node, policy: maestro.Policy) !void {
    const max_layout_depth = @min(policy.max_depth, @as(usize, 64));
    var stack: [257]?*dom.Node = @splat(null);
    stack[0] = nodes;
    var depth: usize = 0;
    var count: usize = 0;
    while (true) {
        if (stack[depth]) |node| {
            count += 1;
            if (count > policy.max_nodes or depth > max_layout_depth) return error.ResourceLimit;
            stack[depth] = node.next;
            if (node.first_child != null) {
                if (depth >= max_layout_depth) return error.ResourceLimit;
                depth += 1;
                stack[depth] = node.first_child;
            }
        } else {
            if (depth == 0) break;
            depth -= 1;
        }
    }
}

fn hasRelStylesheet(node: *dom.Node) bool {
    const raw = dom.getAttribute(node, "rel") orelse return false;
    defer freeGLibMemory(raw);
    var tokens = std.mem.tokenizeAny(u8, cString(raw), " \t\r\n");
    while (tokens.next()) |token| {
        if (std.ascii.eqlIgnoreCase(token, "stylesheet")) return true;
    }
    return false;
}

fn validCounterName(name: []const u8) bool {
    if (name.len == 0) return false;
    for (name) |byte| {
        if (!std.ascii.isAlphanumeric(byte) and byte != '-' and byte != '_') return false;
    }
    return true;
}

fn cascadedDeclarationValue(declarations: []const u8, name: []const u8, important: bool) !?[]const u8 {
    var parsed: CssDeclarations = .{ .text = declarations };
    var result: ?[]const u8 = null;
    while (try parsed.next()) |item| {
        const pair = (try splitDeclaration(item)) orelse continue;
        if (pair.important == important and std.mem.eql(u8, pair.name, name)) result = pair.value;
    }
    return result;
}

fn trimQuotes(value: []const u8) []const u8 {
    if (value.len >= 2 and (value[0] == '"' or value[0] == '\'') and value[value.len - 1] == value[0])
        return value[1 .. value.len - 1];
    return value;
}

fn normalizedFontFamily(arena: std.mem.Allocator, name: []const u8) ![]const u8 {
    const normalized = try arena.dupe(u8, trimQuotes(trim(name)));
    for (normalized) |*byte| byte.* = std.ascii.toLower(byte.*);
    return normalized;
}

fn isNetworkStylesheetUri(uri: []const u8) bool {
    if (std.mem.startsWith(u8, uri, "//")) return true;
    for ([_][]const u8{ "http://", "https://", "ftp://", "ws://", "wss://" }) |scheme| {
        if (uri.len >= scheme.len and std.ascii.eqlIgnoreCase(uri[0..scheme.len], scheme)) return true;
    }
    return false;
}

fn dataUriMediaMatches(uri: []const u8, expected: []const u8) bool {
    if (!std.mem.startsWith(u8, uri, "data:")) return false;
    const comma = std.mem.indexOfScalar(u8, uri, ',') orelse return false;
    const metadata = uri[5..comma];
    const semicolon = std.mem.indexOfScalar(u8, metadata, ';') orelse metadata.len;
    return std.ascii.eqlIgnoreCase(metadata[0..semicolon], expected);
}

fn decodeDataUri(arena: std.mem.Allocator, uri: []const u8, expected_media: []const u8) ![]const u8 {
    if (!std.mem.startsWith(u8, uri, "data:")) return error.InvalidDataUri;
    const comma = std.mem.indexOfScalar(u8, uri, ',') orelse return error.InvalidDataUri;
    const metadata = uri[5..comma];
    const semicolon = std.mem.indexOfScalar(u8, metadata, ';') orelse metadata.len;
    const media = metadata[0..semicolon];
    if (!std.ascii.eqlIgnoreCase(media, expected_media)) return error.InvalidDataUriMediaType;
    const base64 = std.mem.indexOf(u8, metadata, ";base64") != null;
    const encoded = uri[comma + 1 ..];
    var decoded: std.ArrayList(u8) = .empty;
    var index: usize = 0;
    while (index < encoded.len) : (index += 1) {
        if (encoded[index] != '%') {
            try decoded.append(arena, encoded[index]);
            continue;
        }
        if (index + 2 >= encoded.len) return error.InvalidDataUri;
        const high = std.fmt.charToDigit(encoded[index + 1], 16) catch return error.InvalidDataUri;
        const low = std.fmt.charToDigit(encoded[index + 2], 16) catch return error.InvalidDataUri;
        try decoded.append(arena, @as(u8, @intCast(high * 16 + low)));
        index += 2;
    }
    if (!base64) return decoded.items;
    if (decoded.items.len % 4 != 0) return error.InvalidDataUri;
    var binary: std.ArrayList(u8) = .empty;
    var cursor: usize = 0;
    while (cursor < decoded.items.len) : (cursor += 4) {
        const chunk = decoded.items[cursor..][0..4];
        var values: [4]u8 = undefined;
        var padding: usize = 0;
        for (chunk, 0..) |byte, offset| {
            if (byte == '=') {
                padding += 1;
                values[offset] = 0;
                if (offset < 2) return error.InvalidDataUri;
            } else {
                if (padding != 0) return error.InvalidDataUri;
                values[offset] = base64Value(byte) orelse return error.InvalidDataUri;
            }
        }
        if (padding > 2 or (padding != 0 and cursor + 4 != decoded.items.len)) return error.InvalidDataUri;
        const bits: u24 = (@as(u24, values[0]) << 18) | (@as(u24, values[1]) << 12) | (@as(u24, values[2]) << 6) | values[3];
        try binary.append(arena, @intCast((bits >> 16) & 0xff));
        if (padding < 2) try binary.append(arena, @intCast((bits >> 8) & 0xff));
        if (padding == 0) try binary.append(arena, @intCast(bits & 0xff));
    }
    return binary.items;
}

fn base64Value(byte: u8) ?u8 {
    if (byte >= 'A' and byte <= 'Z') return byte - 'A';
    if (byte >= 'a' and byte <= 'z') return byte - 'a' + 26;
    if (byte >= '0' and byte <= '9') return byte - '0' + 52;
    if (byte == '+') return 62;
    if (byte == '/') return 63;
    return null;
}

fn createMemoryFont(bytes: []const u8) !c_int {
    const descriptor = memfd_create("zhtml2pdf-font", 1);
    if (descriptor < 0) return error.EmbeddedFontStorageFailed;
    errdefer _ = c.close(descriptor);
    var offset: usize = 0;
    while (offset < bytes.len) {
        const chunk: c_uint = @intCast(@min(bytes.len - offset, std.math.maxInt(c_int)));
        const written = c.write(descriptor, bytes.ptr + offset, chunk);
        if (written <= 0) return error.EmbeddedFontStorageFailed;
        offset += @intCast(written);
    }
    return descriptor;
}

fn rgbaColor(value: [4]f64) Color {
    return .{ .red = value[0], .green = value[1], .blue = value[2], .alpha = value[3] };
}

fn layoutSize(layout: *c.PangoLayout) struct { width: f64, measured_width: f64, height: f64 } {
    var logical: c.PangoRectangle = undefined;
    c.pango_layout_get_extents(layout, null, &logical);
    return .{
        .width = if (layoutGeometry(layout)) |geometry| geometry.width else @as(f64, @floatFromInt(logical.width)) / pango_scale,
        .measured_width = @as(f64, @floatFromInt(logical.width)) / pango_scale,
        .height = if (layoutGeometry(layout)) |geometry| geometry.height else @as(f64, @floatFromInt(logical.height)) / pango_scale,
    };
}

fn layoutGeometry(layout: *c.PangoLayout) ?*LayoutGeometry {
    return @ptrCast(@alignCast(c.g_object_get_data(@ptrCast(@alignCast(layout)), "loom-print-metrics")));
}

fn contentRight(box: *const Box, x: f64) f64 {
    var right = x + box.width;
    if (box.layout) |layout| {
        var ink: c.PangoRectangle = undefined;
        c.pango_layout_get_extents(layout, &ink, null);
        right = @max(right, x + @as(f64, @floatFromInt(ink.x + ink.width)) / pango_scale);
    }
    for (box.children.items) |child| right = @max(right, contentRight(child, x + child.x));
    for (box.positioned_children.items) |child| right = @max(right, contentRight(child, x + child.x));
    return right;
}

fn flexCrossWidth(style: Style, width: f64) f64 {
    return if (style.width) |specified| specified.resolve(width) + (if (style.border_box) @as(f64, 0) else style.padding.horizontal() + style.border.horizontal()) else width - style.margin.horizontal();
}

fn namedGridLines(name: []const u8, suffix: []const u8, areas: *const css_parser.GridAreas, names: *const css_parser.GridLineNames, rows: bool, output: *[320]usize) usize {
    var count: usize = 0;
    for (names.entries[0..names.count]) |entry| {
        if (entry.name.len == name.len + suffix.len and std.mem.startsWith(u8, entry.name, name) and std.mem.endsWith(u8, entry.name, suffix)) {
            output[count] = entry.line;
            count += 1;
        }
    }
    for (areas.areas[0..areas.count]) |area| {
        for ([_]struct { suffix: []const u8, line: usize }{
            .{ .suffix = "-start", .line = if (rows) area.top else area.left },
            .{ .suffix = "-end", .line = if (rows) area.bottom else area.right },
        }) |edge| {
            if (area.name.len + edge.suffix.len != name.len + suffix.len) continue;
            if (std.mem.startsWith(u8, name, area.name)) {
                const remaining = name[area.name.len..];
                if (remaining.len + suffix.len == edge.suffix.len and std.mem.startsWith(u8, edge.suffix, remaining) and std.mem.endsWith(u8, edge.suffix, suffix)) {
                    output[count] = edge.line;
                    count += 1;
                }
            } else if (std.mem.eql(u8, name, area.name) and std.mem.eql(u8, suffix, edge.suffix)) {
                output[count] = edge.line;
                count += 1;
            }
        }
    }
    std.mem.sort(usize, output[0..count], {}, std.sort.asc(usize));
    var unique: usize = 0;
    for (output[0..count]) |position| {
        if (unique == 0 or output[unique - 1] != position) {
            output[unique] = position;
            unique += 1;
        }
    }
    return unique;
}

fn resolveGridLine(line: style_model.GridLine, tracks: usize, areas: *const css_parser.GridAreas, names: *const css_parser.GridLineNames, rows: bool, end: bool) !usize {
    return switch (line) {
        .from_start => |index| index,
        .from_end => |distance| if (distance <= tracks + 1) tracks + 1 - distance else error.InvalidCssGeometry,
        .named => |named| blk: {
            var positions: [320]usize = undefined;
            if (named.occurrence == null) {
                const preferred = namedGridLines(named.name, if (end) "-end" else "-start", areas, names, rows, &positions);
                if (preferred > 0) break :blk positions[0];
            }
            const count = namedGridLines(named.name, "", areas, names, rows, &positions);
            const occurrence = named.occurrence orelse 1;
            if (occurrence > 0) {
                const index: usize = @intCast(occurrence - 1);
                break :blk if (index < count) positions[index] else tracks + 1 + index - count;
            }
            const distance: usize = @intCast(-occurrence);
            if (distance > count) return error.InvalidCssGeometry;
            break :blk positions[count - distance];
        },
    };
}

fn resolveNamedGridSpan(anchor: usize, named: @FieldType(style_model.GridEdge, "named_span"), tracks: usize, areas: *const css_parser.GridAreas, names: *const css_parser.GridLineNames, rows: bool, forward: bool) !usize {
    var positions: [320]usize = undefined;
    const count = namedGridLines(named.name, "", areas, names, rows, &positions);
    var remaining = named.count;
    if (forward) {
        for (positions[0..count]) |position| {
            if (position <= anchor) continue;
            remaining -= 1;
            if (remaining == 0) return position;
        }
        return @max(anchor, tracks) + remaining;
    }
    var index = count;
    while (index > 0) {
        index -= 1;
        const position = positions[index];
        if (position >= anchor) continue;
        remaining -= 1;
        if (remaining == 0) return position;
    }
    return error.InvalidCssGeometry;
}

fn resolveGridPlacement(placement: GridPlacement, tracks: usize, areas: *const css_parser.GridAreas, names: *const css_parser.GridLineNames, rows: bool) !struct { start: ?usize, span: usize } {
    const start: ?usize = switch (placement.start) {
        .line => |line| try resolveGridLine(line, tracks, areas, names, rows, false),
        else => null,
    };
    const end: ?usize = switch (placement.end) {
        .line => |line| try resolveGridLine(line, tracks, areas, names, rows, true),
        else => null,
    };
    const span = switch (placement.start) {
        .span => |length| length,
        .named_span => 1,
        else => switch (placement.end) {
            .span => |length| length,
            else => 1,
        },
    };
    if (start) |first| {
        if (end) |last| {
            const lower = @min(first, last);
            return .{ .start = lower, .span = @max(1, @max(first, last) - lower) };
        }
        if (placement.end == .named_span) {
            const last = try resolveNamedGridSpan(first, placement.end.named_span, tracks, areas, names, rows, true);
            return .{ .start = first, .span = last - first };
        }
        return .{ .start = first, .span = span };
    }
    if (end) |last| {
        if (placement.start == .named_span) {
            const first = try resolveNamedGridSpan(last, placement.start.named_span, tracks, areas, names, rows, false);
            return .{ .start = first, .span = last - first };
        }
        if (last < span) return error.InvalidCssGeometry;
        return .{ .start = last - span, .span = span };
    }
    return .{ .start = null, .span = span };
}

fn growBoundedTracks(tracks: []const GridTrack, sizes: []f64, available: f64, gaps: f64) void {
    var used = gaps;
    for (sizes) |size| used += size;
    var remaining = @max(0, available - used);
    var active: [4096]bool = @splat(false);
    var active_count: usize = 0;
    for (tracks, 0..) |track, i| {
        if (track.bounded and sizes[i] < @max(track.minimum.resolve(available), track.size.?.resolve(available))) {
            active[i] = true;
            active_count += 1;
        }
    }
    while (active_count > 0 and remaining > 0) {
        const share = remaining / @as(f64, @floatFromInt(active_count));
        var distributed: f64 = 0;
        for (tracks, 0..) |track, i| {
            if (!active[i]) continue;
            const capacity = @max(track.minimum.resolve(available), track.size.?.resolve(available)) - sizes[i];
            const addition = @min(capacity, share);
            sizes[i] += addition;
            distributed += addition;
            if (capacity <= share) {
                active[i] = false;
                active_count -= 1;
            }
        }
        if (distributed <= 0) break;
        remaining = @max(0, remaining - distributed);
    }
}

fn sizeFlexibleTracks(tracks: []const GridTrack, sizes: []f64, available: f64, gaps: f64) !bool {
    var fixed = gaps;
    var factors: f64 = 0;
    var frozen: [4096]bool = @splat(false);
    for (sizes, 0..) |size, i| {
        if (i < tracks.len and tracks[i].fraction > 0) {
            factors += tracks[i].fraction;
        } else {
            fixed += size;
        }
    }
    if (!std.math.isFinite(factors)) return error.InvalidCssGeometry;
    if (factors == 0) return false;
    while (true) {
        const fraction_size = @max(0, available - fixed) / @max(1, factors);
        var froze_track = false;
        for (tracks, 0..) |track, i| {
            if (track.fraction == 0 or frozen[i]) continue;
            if (sizes[i] > fraction_size * track.fraction) {
                frozen[i] = true;
                fixed += sizes[i];
                froze_track = true;
            }
        }
        if (!froze_track) {
            for (tracks, 0..) |track, i| {
                if (track.fraction > 0 and !frozen[i]) sizes[i] = fraction_size * track.fraction;
            }
            return true;
        }
        factors = 0;
        for (tracks, 0..) |track, i| {
            if (!frozen[i]) factors += track.fraction;
        }
    }
}

fn alignmentOffset(alignment: ItemAlignment, spare: f64) f64 {
    return @max(0, spare) * switch (alignment) {
        .end => @as(f64, 1),
        .center => @as(f64, 0.5),
        else => @as(f64, 0),
    };
}

fn distributedSpace(style: Style, spare: f64, count: usize) struct { offset: f64, gap: f64 } {
    const n: f64 = @floatFromInt(count);
    return switch (style.justify) {
        .end => .{ .offset = spare, .gap = 0 },
        .center => .{ .offset = spare / 2, .gap = 0 },
        .space_between => .{ .offset = 0, .gap = if (count > 1) spare / (n - 1) else 0 },
        .space_around => .{ .offset = spare / (2 * n), .gap = spare / n },
        .space_evenly => .{ .offset = spare / (n + 1), .gap = spare / (n + 1) },
        .normal, .stretch, .start => .{ .offset = 0, .gap = 0 },
    };
}

fn floatBounds(floats: []const FloatArea, y: f64, width: f64) struct { left: f64, right: f64, next_bottom: ?f64 } {
    var left: f64 = 0;
    var right = width;
    var next: ?f64 = null;
    for (floats) |area| {
        if (area.top > y or area.bottom <= y) continue;
        if (area.side == .left) left = @max(left, area.right) else right = @min(right, area.left);
        next = if (next) |value| @min(value, area.bottom) else area.bottom;
    }
    return .{ .left = left, .right = right, .next_bottom = next };
}

fn clearFloats(floats: []const FloatArea, style: Style, y: *f64) void {
    for (floats) |area| {
        if (style.clear == .both or (style.clear == .left and area.side == .left) or
            (style.clear == .right and area.side == .right))
            y.* = @max(y.*, area.bottom);
    }
}

fn collapseMargins(first: f64, second: f64) f64 {
    return @max(0, @max(first, second)) + @min(0, @min(first, second));
}

fn ruleLessThan(_: void, a: Rule, b: Rule) bool {
    return if (a.specificity == b.specificity) a.order < b.order else a.specificity < b.specificity;
}

fn collectRows(arena: std.mem.Allocator, nodes: ?*dom.Node, rows: *std.ArrayList(*dom.Node)) anyerror!void {
    var current = nodes;
    while (current) |node| : (current = node.next) {
        if (tagEquals(node, "tr")) {
            try rows.append(arena, node);
        } else if (!tagEquals(node, "table") and node.first_child != null) {
            try collectRows(arena, node.first_child, rows);
        }
    }
}

fn isCell(node: *dom.Node) bool {
    return tagEquals(node, "td") or tagEquals(node, "th");
}

fn findTag(node: *dom.Node, tag: []const u8) ?*dom.Node {
    if (tagEquals(node, tag)) return node;
    var child: ?*dom.Node = node.first_child;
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

fn pageCounterKind(node: *dom.Node) ?PageCounterKind {
    const kind: PageCounterKind = if (hasClass(node, "page-count"))
        .total
    else if (hasClass(node, "page-number"))
        .current
    else
        return null;
    var ancestor: ?*dom.Node = node;
    while (ancestor) |item| : (ancestor = item.parent) {
        if (tagEquals(item, "header") or tagEquals(item, "footer")) return kind;
    }
    return null;
}

fn spatialTranslation(transform: Transform, width: f64, height: f64, origin_z: f64) ![2]f64 {
    var position = [3]f64{ 0, 0, -origin_z };
    var index = transform.count;
    while (index > 0) {
        index -= 1;
        const op = transform.ops[index];
        switch (op.kind) {
            .translate => {
                position[0] += op.x.resolve(width);
                position[1] += op.y.resolve(height);
                position[2] += op.z;
            },
            .scale => {
                position[0] *= op.values[0];
                position[1] *= op.values[1];
                position[2] *= op.values[2];
            },
            .matrix => {
                position = .{
                    op.values[0] * position[0] + op.values[2] * position[1] + op.values[4] * 0.75,
                    op.values[1] * position[0] + op.values[3] * position[1] + op.values[5] * 0.75,
                    position[2],
                };
            },
            .matrix_3d => {
                var transformed = [3]f64{ 0, 0, 0 };
                for (0..3) |row| {
                    transformed[row] = op.values[12 + row] * 0.75;
                    for (0..3) |column| transformed[row] += op.values[column * 4 + row] * position[column];
                }
                position = transformed;
            },
            .rotate, .rotate_x, .rotate_y, .rotate_axis => {
                const matrix = style_model.rotationMatrix(op);
                var rotated = [3]f64{ 0, 0, 0 };
                for (0..3) |row| for (0..3) |col| {
                    rotated[row] += matrix[row][col] * position[col];
                };
                position = rotated;
            },
        }
        for (position) |value| {
            if (!std.math.isFinite(value) or @abs(value) > 100000000) return unsupportedTransformGeometry();
        }
    }
    return .{ position[0], position[1] };
}

fn pangoUnits(points: f64) !c_int {
    const units = points * pango_scale;
    if (!std.math.isFinite(units) or @abs(units) > @as(f64, @floatFromInt(std.math.maxInt(c_int)))) return error.InvalidCssGeometry;
    return @intFromFloat(units);
}

fn validateStyle(style: Style) !void {
    if (style.flex_basis) |basis| _ = try pangoUnits(basis.value);
    if (style.row_gap) |gap| _ = try pangoUnits(gap);
    if (style.column_gap) |gap| _ = try pangoUnits(gap);
    for ([_][]const GridTrack{
        style.grid_tracks[0..style.columns],
        style.grid_rows[0..style.grid_row_count],
        style.grid_auto_columns[0..style.grid_auto_column_count],
        style.grid_auto_rows[0..style.grid_auto_row_count],
    }) |tracks| {
        for (tracks) |track| {
            if (track.size) |size| _ = try pangoUnits(size.value);
            _ = try pangoUnits(track.minimum.value);
        }
    }
    _ = try pangoUnits(style.font_size);
    _ = try pangoUnits(style.line_height_points orelse style.font_size * style.line_height);
    _ = try pangoUnits(style.letter_spacing);
    _ = try pangoUnits(style.border_spacing_x);
    _ = try pangoUnits(style.border_spacing_y);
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

fn trim(text: []const u8) []const u8 {
    return std.mem.trim(u8, text, " \t\r\n");
}

fn marginBoxRect(page: Page, slot: []const u8) ?[4]f64 {
    const left = page.margin.left;
    const right = page.width - page.margin.right;
    const top = page.margin.top;
    const bottom = page.height - page.margin.bottom;
    const third = (right - left) / 3;
    if (std.mem.eql(u8, slot, "top-left-corner"))
        return .{ 0, 0, left, top };
    if (std.mem.eql(u8, slot, "top-left"))
        return .{ left, 0, third, top };
    if (std.mem.eql(u8, slot, "top-center"))
        return .{ left + third, 0, third, top };
    if (std.mem.eql(u8, slot, "top-right"))
        return .{ left + third * 2, 0, third, top };
    if (std.mem.eql(u8, slot, "top-right-corner"))
        return .{ right, 0, page.margin.right, top };
    if (std.mem.eql(u8, slot, "bottom-left-corner"))
        return .{ 0, bottom, left, page.margin.bottom };
    if (std.mem.eql(u8, slot, "bottom-left"))
        return .{ left, bottom, third, page.margin.bottom };
    if (std.mem.eql(u8, slot, "bottom-center"))
        return .{ left + third, bottom, third, page.margin.bottom };
    if (std.mem.eql(u8, slot, "bottom-right"))
        return .{ left + third * 2, bottom, third, page.margin.bottom };
    if (std.mem.eql(u8, slot, "bottom-right-corner"))
        return .{ right, bottom, page.margin.right, page.margin.bottom };
    if (std.mem.eql(u8, slot, "left-top"))
        return .{ 0, top, left, (bottom - top) / 2 };
    if (std.mem.eql(u8, slot, "left-middle"))
        return .{ 0, top + (bottom - top) / 3, left, (bottom - top) / 3 };
    if (std.mem.eql(u8, slot, "left-bottom"))
        return .{ 0, top + (bottom - top) / 2, left, (bottom - top) / 2 };
    if (std.mem.eql(u8, slot, "right-top"))
        return .{ right, top, page.margin.right, (bottom - top) / 2 };
    if (std.mem.eql(u8, slot, "right-middle"))
        return .{ right, top + (bottom - top) / 3, page.margin.right, (bottom - top) / 3 };
    if (std.mem.eql(u8, slot, "right-bottom"))
        return .{ right, top + (bottom - top) / 2, page.margin.right, (bottom - top) / 2 };
    return null;
}

fn setColor(context: *c.cairo_t, color: Color) void {
    c.cairo_set_source_rgba(context, color.red, color.green, color.blue, color.alpha);
}

fn unsupportedTransformGeometry() error{UnsupportedCss} {
    std.log.warn("unsupported CSS: transform produces unsafe or near-singular geometry", .{});
    return error.UnsupportedCss;
}

fn boxBaseline(box: *const Box) anyerror!?f64 {
    if (box.layout) |layout| {
        if (layoutGeometry(layout)) |geometry| return geometry.lines[geometry.lines.len - 1].baseline;
        const iter = c.pango_layout_get_iter(layout) orelse return error.PangoLayoutIterationFailed;
        defer c.pango_layout_iter_free(iter);
        while (c.pango_layout_iter_next_line(iter) != 0) {}
        return @as(f64, @floatFromInt(c.pango_layout_iter_get_baseline(iter))) / pango_scale;
    }
    var index = box.children.items.len;
    while (index > 0) {
        index -= 1;
        const child = box.children.items[index];
        if (try boxBaseline(child)) |baseline| return child.y + baseline;
    }
    return null;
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
    _ = renderer;
    c.cairo_save(cr);
    defer c.cairo_restore(cr);
    roundedRectangle(cr, x, y, image.width, image.height, image.style.radius);
    c.cairo_clip(cr);
    try image.source.draw(cr, x + image.style.padding.left + image.style.border.left.width, y + image.style.padding.top + image.style.border.top.width, image.width - image.style.padding.horizontal() - image.style.border.horizontal(), image.height - image.style.padding.vertical() - image.style.border.vertical(), image.style.object_fit);
}

fn paintAccessibilityMarker(cr: *c.cairo_t, x: f64, y: f64) void {
    c.cairo_save(cr);
    c.cairo_set_source_rgba(cr, 0, 0, 0, 1);
    c.cairo_select_font_face(cr, "sans-serif", c.CAIRO_FONT_SLANT_NORMAL, c.CAIRO_FONT_WEIGHT_NORMAL);
    c.cairo_set_font_size(cr, 0.01);
    // Cairo emits a marked-content range only after a glyph operation.
    const glyph: c.cairo_glyph_t = .{ .index = 0, .x = x, .y = y };
    const cluster: c.cairo_text_cluster_t = .{ .num_bytes = 0, .num_glyphs = 1 };
    c.cairo_show_text_glyphs(cr, "", 0, &glyph, 1, &cluster, 1, 0);
    c.cairo_restore(cr);
}

fn paintInlineImage(cr: ?*c.cairo_t, attr: ?*c.PangoAttrShape, do_path: c.gboolean, data: ?*anyopaque) callconv(.c) void {
    const renderer: *Renderer = @ptrCast(@alignCast(data));
    const object: *InlineObject = @ptrCast(@alignCast(attr.?.data));
    var x: f64 = 0;
    var y: f64 = 0;
    c.cairo_get_current_point(cr, &x, &y);
    if (do_path == 0 and renderer.collecting_inline) {
        switch (object.*) {
            .box => |inline_box| {
                if (inline_box.value.style.position == .relative and inline_box.value.style.z_index_set) {
                    renderer.inline_stacking.append(renderer.arena.allocator(), .{
                        .box = inline_box.value,
                        .x = x,
                        .line_baseline = y,
                        .box_baseline = inline_box.baseline,
                    }) catch |err| {
                        renderer.paint_error = err;
                    };
                }
            },
            .image => {},
            .footnote => {},
        }
        return;
    }
    switch (object.*) {
        .image => |image| {
            if (do_path != 0) {
                c.cairo_rectangle(cr, x + image.style.margin.left, y - image.height - image.style.margin.bottom, image.width, image.height);
                return;
            }
            const image_x = x + image.style.margin.left;
            const image_y = y - image.height - image.style.margin.bottom;
            if (renderer.tagged_pdf and !renderer.counting_pages and image.source_node != null) {
                renderer.pending_inline_images.append(renderer.arena.allocator(), .{
                    .image = image,
                    .x = image_x,
                    .y = image_y,
                }) catch |err| {
                    renderer.paint_error = err;
                    return;
                };
                return;
            }
            const previous_callback = renderer.painting_inline_image_callback;
            renderer.painting_inline_image_callback = true;
            defer renderer.painting_inline_image_callback = previous_callback;
            drawPlacedImage(renderer, image, cr.?, image_x, image_y) catch |err| {
                renderer.paint_error = err;
            };
        },
        .box => |inline_box| {
            const box = inline_box.value;
            const top = y - inline_box.baseline;
            if (do_path != 0) {
                c.cairo_rectangle(cr, x + box.style.margin.left, top, box.width, box.height);
                return;
            }
            if (box.style.position == .relative and box.style.z_index_set) return;
            c.cairo_save(cr);
            defer c.cairo_restore(cr);
            const was_inline = renderer.painting_inline;
            renderer.painting_inline = true;
            defer renderer.painting_inline = was_inline;
            renderer.paintBox(box, x + box.style.margin.left, top + renderer.page_offset, false) catch |err| {
                renderer.paint_error = err;
            };
        },
        .footnote => |note| {
            if (do_path != 0) {
                c.cairo_rectangle(cr, x, y - 8, 12, 8);
                return;
            }
            if (!renderer.counting_pages) {
                renderer.page_footnotes.append(renderer.arena.allocator(), note) catch |err| {
                    renderer.paint_error = err;
                    return;
                };
                var number: [16]u8 = undefined;
                const label = std.fmt.bufPrint(&number, "[{d}]", .{note.footnote_index}) catch return;
                c.cairo_save(cr);
                defer c.cairo_restore(cr);
                c.cairo_select_font_face(cr, "sans-serif", c.CAIRO_FONT_SLANT_NORMAL, c.CAIRO_FONT_WEIGHT_NORMAL);
                c.cairo_set_font_size(cr, 7);
                c.cairo_move_to(cr, x, y - 1);
                const terminated = renderer.arena.allocator().dupeSentinel(u8, label, 0) catch return;
                c.cairo_show_text(cr, terminated.ptr);
            }
        },
    }
}

fn imageAttribute(node: *dom.Node, name: [*:0]const u8) ?Length {
    const raw = dom.getAttribute(node, name) orelse return null;
    defer freeGLibMemory(raw);
    const value = std.fmt.parseFloat(f64, cString(raw)) catch return null;
    if (!std.math.isFinite(value) or value < 0) return null;
    return .{ .value = value * 0.75 };
}

fn tableSpan(node: *dom.Node, name: [*:0]const u8, allow_zero: bool) !usize {
    const raw = dom.getAttribute(node, name) orelse return 1;
    defer freeGLibMemory(raw);
    const value = std.fmt.parseInt(usize, cString(raw), 10) catch return error.InvalidTableSpan;
    if ((!allow_zero and value == 0) or value > 256) return error.InvalidTableSpan;
    return value;
}

fn listIndex(node: *dom.Node) i64 {
    var index: i64 = 1;
    const parent_node: ?*dom.Node = node.parent;
    if (parent_node) |parent| {
        if (dom.getAttribute(parent, "start")) |raw| {
            defer freeGLibMemory(raw);
            index = std.fmt.parseInt(i32, cString(raw), 10) catch 1;
        }
        var child: ?*dom.Node = parent.first_child;
        while (child) |item| : (child = item.next) {
            if (!tagEquals(item, "li")) continue;
            if (dom.getAttribute(item, "value")) |raw| {
                defer freeGLibMemory(raw);
                index = std.fmt.parseInt(i32, cString(raw), 10) catch index;
            }
            if (item == node) return index;
            index += 1;
        }
    }
    return index;
}
