const image_io = @import("../images.zig");

pub const Color = struct {
    red: f64 = 0,
    green: f64 = 0,
    blue: f64 = 0,
    alpha: f64 = 1,
};

pub const Gradient = struct {
    angle: f64 = 180,
    colors: [8]Color = undefined,
    count: usize = 0,
};

pub const BackgroundImage = struct {
    source: []const u8,
    x: Length = .{ .value = 0, .percent = true },
    y: Length = .{ .value = 0, .percent = true },
    repeat: BackgroundRepeat = .none,
    size: BackgroundSize = .{},
};

pub const BackgroundRepeat = enum { repeat, none, x, y };
pub const BackgroundSize = struct {
    mode: enum { explicit, contain, cover } = .explicit,
    x: ?Length = null,
    y: ?Length = null,
};
pub const BackgroundPosition = struct {
    x: Length = .{ .value = 0, .percent = true },
    y: Length = .{ .value = 0, .percent = true },
};

pub const Transform = struct {
    pub const Operation = struct {
        kind: enum { translate, scale, rotate, rotate_x, rotate_y, rotate_axis, matrix, matrix_3d },
        x: Length = .{ .value = 0 },
        y: Length = .{ .value = 0 },
        z: f64 = 0,
        values: [16]f64 = @splat(0),
    };
    ops: [16]Operation = undefined,
    count: usize = 0,
    collapsed: bool = false,
    spatial: bool = false,
    linear: [4]f64 = .{ 1, 0, 0, 1 },
};

pub fn rotationMatrix(op: Transform.Operation) [3][3]f64 {
    const axis: [3]f64 = switch (op.kind) {
        .rotate => .{ 0, 0, 1 },
        .rotate_x => .{ 1, 0, 0 },
        .rotate_y => .{ 0, 1, 0 },
        .rotate_axis => .{ op.values[0], op.values[1], op.values[2] },
        else => unreachable,
    };
    const angle = if (op.kind == .rotate_axis) op.values[3] else op.values[0];
    const cosine = @cos(angle);
    const sine = @sin(angle);
    const t = 1 - cosine;
    const x = axis[0];
    const y = axis[1];
    const z = axis[2];
    return .{
        .{ cosine + x * x * t, x * y * t - z * sine, x * z * t + y * sine },
        .{ y * x * t + z * sine, cosine + y * y * t, y * z * t - x * sine },
        .{ z * x * t - y * sine, z * y * t + x * sine, cosine + z * z * t },
    };
}

pub const Edges = struct {
    top: f64 = 0,
    right: f64 = 0,
    bottom: f64 = 0,
    left: f64 = 0,

    pub fn horizontal(self: Edges) f64 {
        return self.left + self.right;
    }

    pub fn vertical(self: Edges) f64 {
        return self.top + self.bottom;
    }
};

pub const Border = struct {
    width: f64 = 0,
    color: Color = .{},
    double: bool = false,
};

pub const Borders = struct {
    top: Border = .{},
    right: Border = .{},
    bottom: Border = .{},
    left: Border = .{},

    pub fn horizontal(self: Borders) f64 {
        return self.left.width + self.right.width;
    }

    pub fn vertical(self: Borders) f64 {
        return self.top.width + self.bottom.width;
    }
};

pub const Length = struct {
    value: f64,
    percent: bool = false,

    pub fn resolve(self: Length, available: f64) f64 {
        return if (self.percent) available * self.value / 100 else self.value;
    }
};

pub const GridTrack = struct {
    size: ?Length = null,
    fit_content: ?Length = null,
    fraction: f64 = 0,
    fractional: bool = false,
    minimum_auto: bool = false,
    minimum: Length = .{ .value = 0 },
    bounded: bool = false,
    intrinsic: enum { none, min_content, max_content } = .none,
};

pub const ItemAlignment = enum { stretch, start, end, center, baseline };
pub const GridLine = union(enum) {
    from_start: usize,
    from_end: usize,
    named: struct { name: []const u8, occurrence: ?i32 = null },
};
pub const GridEdge = union(enum) {
    auto,
    line: GridLine,
    span: usize,
    named_span: struct { name: []const u8, count: usize },
};
pub const GridPlacement = struct { start: GridEdge = .auto, end: GridEdge = .auto };

pub const Style = struct {
    font_family: []const u8 = "serif",
    font_size: f64 = 10,
    line_height: f64 = 0,
    line_height_points: ?f64 = null,
    letter_spacing: f64 = 0,
    color: Color = .{},
    alignment: enum { left, center, right, start, end, justify } = .start,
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
    background_images: [8]?BackgroundImage = @splat(null),
    background_count: usize = 0,
    background_sizes: [8]BackgroundSize = @splat(.{}),
    background_repeats: [8]BackgroundRepeat = @splat(.repeat),
    background_positions: [8]BackgroundPosition = @splat(.{}),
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
    border_spacing_x: f64 = 1.5,
    border_spacing_y: f64 = 1.5,
    list_inside: bool = false,
    display: enum { block, inline_flow, inline_block, flex, grid, none } = .block,
    gap: f64 = 0,
    columns: usize = 1,
    multi_column_count: usize = 1,
    multi_column_width: ?Length = null,
    multi_column_gap: f64 = 12,
    page_name: ?[]const u8 = null,
    running_name: ?[]const u8 = null,
    string_name: ?[]const u8 = null,
    grid_columns_explicit: bool = false,
    space_between: bool = false,
    float_right: bool = false,
    float_left: bool = false,
    clear: enum { none, left, right, both } = .none,
    flex_direction: enum { row, row_reverse, column, column_reverse } = .row,
    flex_wrap: enum { nowrap, wrap, wrap_reverse } = .nowrap,
    flex_grow: f64 = 0,
    flex_shrink: f64 = 1,
    flex_basis: ?Length = null,
    justify: enum { normal, stretch, start, end, center, space_between, space_around, space_evenly } = .normal,
    align_items: ItemAlignment = .stretch,
    align_content: enum { stretch, start, end, center, space_between, space_around, space_evenly } = .stretch,
    align_self: ?ItemAlignment = null,
    justify_items: ItemAlignment = .stretch,
    justify_self: ?ItemAlignment = null,
    order: i32 = 0,
    row_gap: ?f64 = null,
    column_gap: ?f64 = null,
    grid_tracks: [32]GridTrack = @splat(.{ .fraction = 1, .fractional = true, .minimum_auto = true }),
    grid_rows: [32]GridTrack = @splat(.{}),
    grid_row_count: usize = 0,
    grid_auto_columns: [32]GridTrack = @splat(.{}),
    grid_auto_column_count: usize = 1,
    grid_auto_rows: [32]GridTrack = @splat(.{}),
    grid_auto_row_count: usize = 1,
    grid_areas: ?[]const u8 = null,
    grid_column_template: ?[]const u8 = null,
    grid_row_template: ?[]const u8 = null,
    grid_column: GridPlacement = .{},
    grid_row: GridPlacement = .{},
    grid_flow_column: bool = false,
    grid_dense: bool = false,
    page_break_before: bool = false,
    page_break_after: bool = false,
    page_break_inside_avoid: bool = false,
    widows: usize = 2,
    orphans: usize = 2,
    z_index: i32 = 0,
    z_index_set: bool = false,
    z_index_declared: bool = false,
    opacity: f64 = 1,
    isolation: bool = false,
    transform: Transform = .{},
    transform_origin_x: Length = .{ .value = 50, .percent = true },
    transform_origin_y: Length = .{ .value = 50, .percent = true },
    transform_origin_z: f64 = 0,
    position: enum { static, relative, absolute, fixed } = .static,
    top: ?Length = null,
    bottom: ?Length = null,
    left: ?Length = null,
    right: ?Length = null,
    footnote: bool = false,

    pub fn inherited(self: Style) Style {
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
            .border_spacing_x = self.border_spacing_x,
            .border_spacing_y = self.border_spacing_y,
            .list_inside = self.list_inside,
            .widows = self.widows,
            .orphans = self.orphans,
        };
    }
};

pub const Page = struct {
    width: f64 = 595.28,
    height: f64 = 841.89,
    margin: Edges = .{
        .top = 36,
        .right = 36,
        .bottom = 36,
        .left = 36,
    },
    print_profile: enum { native, wkhtmltopdf } = .native,
    name: ?[]const u8 = null,
};
