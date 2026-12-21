const std = @import("std");
const c = @import("c");

const VecRect = extern struct {
    x: f32,
    y: f32,
    height: f32,
    width: f32,
    colour: c_int,
    next: ?*VecRect,
};
const VecHexagon = extern struct {
    x: f32,
    y: f32,
    diameter: f32,
    rotation: c_int,
    next: ?*VecHexagon,
};
const VecString = extern struct {
    x: f32,
    y: f32,
    fsize: f32,
    width: f32,
    length: c_int,
    rotation: c_int,
    halign: c_int,
    text: ?[*]u8,
    next: ?*VecString,
};
const VecCircle = extern struct {
    x: f32,
    y: f32,
    diameter: f32,
    width: f32,
    colour: c_int,
    next: ?*VecCircle,
};
const Vector = extern struct {
    width: f32,
    height: f32,
    rectangles: ?*VecRect,
    hexagons: ?*VecHexagon,
    strings: ?*VecString,
    circles: ?*VecCircle,
};
const StructApp = extern struct {
    index: c_int,
    count: c_int,
    id: [32]u8,
};
const Segment = extern struct {
    source: ?[*]u8,
    length: c_int,
    eci: c_int,
};
const SymbolOld = extern struct {
    symbology: c_int,
    height: f32,
    scale: f32,
    whitespace_width: c_int,
    whitespace_height: c_int,
    border_width: c_int,
    output_options: c_int,
    fgcolour: [16]u8,
    bgcolour: [16]u8,
    fgcolor: ?[*]u8,
    bgcolor: ?[*]u8,
    outfile: [256]u8,
    primary: [128]u8,
    option_1: c_int,
    option_2: c_int,
    option_3: c_int,
    show_hrt: c_int,
    input_mode: c_int,
    eci: c_int,
    dpmm: f32,
    dot_size: f32,
    text_gap: f32,
    guard_descent: f32,
    structapp: StructApp,
    warn_level: c_int,
    debug: c_int,
    text: [200]u8,
    rows: c_int,
    width: c_int,
    encoded_data: [200][144]u8,
    row_height: [200]f32,
    errtxt: [100]u8,
    bitmap: ?[*]u8,
    bitmap_width: c_int,
    bitmap_height: c_int,
    alphamap: ?[*]u8,
    vector: ?*Vector,
};
const Symbol214 = extern struct {
    symbology: c_int,
    height: f32,
    scale: f32,
    whitespace_width: c_int,
    whitespace_height: c_int,
    border_width: c_int,
    output_options: c_int,
    fgcolour: [16]u8,
    bgcolour: [16]u8,
    fgcolor: ?[*]u8,
    bgcolor: ?[*]u8,
    outfile: [256]u8,
    primary: [128]u8,
    option_1: c_int,
    option_2: c_int,
    option_3: c_int,
    show_hrt: c_int,
    input_mode: c_int,
    eci: c_int,
    dpmm: f32,
    dot_size: f32,
    text_gap: f32,
    guard_descent: f32,
    structapp: StructApp,
    warn_level: c_int,
    debug: c_int,
    text: [256]u8,
    rows: c_int,
    width: c_int,
    encoded_data: [200][144]u8,
    row_height: [200]f32,
    errtxt: [100]u8,
    bitmap: ?[*]u8,
    bitmap_width: c_int,
    bitmap_height: c_int,
    alphamap: ?[*]u8,
    vector: ?*Vector,
    memfile: ?[*]u8,
    memfile_size: c_int,
};
const Symbol215 = extern struct {
    prefix: [@offsetOf(Symbol214, "text")]u8,
    text: [256]u8,
    text_length: c_int,
    rows: c_int,
    width: c_int,
    encoded_data: [200][144]u8,
    row_height: [200]f32,
    errtxt: [100]u8,
    bitmap: ?[*]u8,
    bitmap_width: c_int,
    bitmap_height: c_int,
    alphamap: ?[*]u8,
    vector: ?*Vector,
    memfile: ?[*]u8,
    memfile_size: c_int,
};
const SymbolNew = extern struct {
    symbology: c_int,
    height: f32,
    scale: f32,
    whitespace_width: c_int,
    whitespace_height: c_int,
    border_width: c_int,
    output_options: c_int,
    fgcolour: [16]u8,
    bgcolour: [16]u8,
    fgcolor: ?[*]u8,
    bgcolor: ?[*]u8,
    outfile: [256]u8,
    primary: [128]u8,
    option_1: c_int,
    option_2: c_int,
    option_3: c_int,
    show_hrt: c_int,
    input_mode: c_int,
    eci: c_int,
    dpmm: f32,
    dot_size: f32,
    text_gap: f32,
    guard_descent: f32,
    structapp: StructApp,
    warn_level: c_int,
    debug: c_int,
    text: [256]u8,
    text_length: c_int,
    rows: c_int,
    width: c_int,
    errtxt: [160]u8,
    bitmap: ?[*]u8,
    bitmap_width: c_int,
    bitmap_height: c_int,
    alphamap: ?[*]u8,
    vector: ?*Vector,
    memfile: ?[*]u8,
    memfile_size: c_int,
    content_segs: ?*Segment,
    content_seg_count: c_int,
    encoded_data: [200][144]u8,
    row_height: [200]f32,
};

extern "zint" fn ZBarcode_Create() ?*anyopaque;
extern "zint" fn ZBarcode_Delete(?*anyopaque) void;
extern "zint" fn ZBarcode_Encode_and_Buffer_Vector(?*anyopaque, [*]const u8, c_int, c_int) c_int;
extern "zint" fn ZBarcode_Encode_and_Buffer(?*anyopaque, [*]const u8, c_int, c_int) c_int;
extern "zint" fn ZBarcode_ValidID(c_int) c_int;
extern "zint" fn ZBarcode_Version() c_int;

const Alias = struct { name: []const u8, id: c_int };
const aliases = [_]Alias{
    .{ .name = "code11", .id = 1 },
    .{ .name = "c25standard", .id = 2 },
    .{ .name = "code25", .id = 2 },
    .{ .name = "c25matrix", .id = 2 },
    .{ .name = "c25inter", .id = 3 },
    .{ .name = "itf", .id = 3 },
    .{ .name = "c25iata", .id = 4 },
    .{ .name = "c25logic", .id = 6 },
    .{ .name = "c25ind", .id = 7 },
    .{ .name = "code39", .id = 8 },
    .{ .name = "excode39", .id = 9 },
    .{ .name = "extended-code39", .id = 9 },
    .{ .name = "ean8", .id = 10 },
    .{ .name = "ean2", .id = 11 },
    .{ .name = "ean5", .id = 12 },
    .{ .name = "ean13", .id = 15 },
    .{ .name = "gs1-128", .id = 16 },
    .{ .name = "ean128", .id = 16 },
    .{ .name = "codabar", .id = 18 },
    .{ .name = "code128", .id = 20 },
    .{ .name = "dpleit", .id = 21 },
    .{ .name = "dpident", .id = 22 },
    .{ .name = "code16k", .id = 23 },
    .{ .name = "code49", .id = 24 },
    .{ .name = "code93", .id = 25 },
    .{ .name = "flat", .id = 28 },
    .{ .name = "dbar-omn", .id = 29 },
    .{ .name = "databar-omnidirectional", .id = 29 },
    .{ .name = "dbar-ltd", .id = 30 },
    .{ .name = "dbar-exp", .id = 31 },
    .{ .name = "telepen", .id = 32 },
    .{ .name = "upca", .id = 34 },
    .{ .name = "upce", .id = 37 },
    .{ .name = "postnet", .id = 40 },
    .{ .name = "msi", .id = 47 },
    .{ .name = "msi-plessey", .id = 47 },
    .{ .name = "fim", .id = 49 },
    .{ .name = "logmars", .id = 50 },
    .{ .name = "pharmacode", .id = 51 },
    .{ .name = "pzn", .id = 52 },
    .{ .name = "pharmacode2", .id = 53 },
    .{ .name = "cepnet", .id = 54 },
    .{ .name = "pdf417", .id = 55 },
    .{ .name = "pdf417-compact", .id = 56 },
    .{ .name = "maxicode", .id = 57 },
    .{ .name = "qr", .id = 58 },
    .{ .name = "qrcode", .id = 58 },
    .{ .name = "code128ab", .id = 60 },
    .{ .name = "code128b", .id = 60 },
    .{ .name = "auspost", .id = 63 },
    .{ .name = "ausreply", .id = 66 },
    .{ .name = "ausroute", .id = 67 },
    .{ .name = "ausredirect", .id = 68 },
    .{ .name = "isbn", .id = 69 },
    .{ .name = "rm4scc", .id = 70 },
    .{ .name = "datamatrix", .id = 71 },
    .{ .name = "ean14", .id = 72 },
    .{ .name = "vin", .id = 73 },
    .{ .name = "codablockf", .id = 74 },
    .{ .name = "nve18", .id = 75 },
    .{ .name = "japanpost", .id = 76 },
    .{ .name = "koreapost", .id = 77 },
    .{ .name = "dbar-stacked", .id = 79 },
    .{ .name = "dbar-omni-stacked", .id = 80 },
    .{ .name = "dbar-expanded-stacked", .id = 81 },
    .{ .name = "planet", .id = 82 },
    .{ .name = "micropdf417", .id = 84 },
    .{ .name = "usps-imail", .id = 85 },
    .{ .name = "plessey", .id = 86 },
    .{ .name = "telepen-num", .id = 87 },
    .{ .name = "itf14", .id = 89 },
    .{ .name = "kix", .id = 90 },
    .{ .name = "aztec", .id = 92 },
    .{ .name = "daft", .id = 93 },
    .{ .name = "dpd", .id = 96 },
    .{ .name = "microqr", .id = 97 },
    .{ .name = "hibc128", .id = 98 },
    .{ .name = "hibc39", .id = 99 },
    .{ .name = "hibc-datamatrix", .id = 102 },
    .{ .name = "hibc-qr", .id = 104 },
    .{ .name = "hibc-pdf417", .id = 106 },
    .{ .name = "hibc-micropdf417", .id = 108 },
    .{ .name = "hibc-codablockf", .id = 110 },
    .{ .name = "hibc-aztec", .id = 112 },
    .{ .name = "dotcode", .id = 115 },
    .{ .name = "hanxin", .id = 116 },
    .{ .name = "mailmark2d", .id = 119 },
    .{ .name = "upu-s10", .id = 120 },
    .{ .name = "mailmark", .id = 121 },
    .{ .name = "azrune", .id = 128 },
    .{ .name = "code32", .id = 129 },
    .{ .name = "gs1-128-cc", .id = 131 },
    .{ .name = "channel", .id = 140 },
    .{ .name = "codeone", .id = 141 },
    .{ .name = "gridmatrix", .id = 142 },
    .{ .name = "upnqr", .id = 143 },
    .{ .name = "ultracode", .id = 144 },
    .{ .name = "rmqr", .id = 145 },
    .{ .name = "bc412", .id = 146 },
    .{ .name = "dxfilmedge", .id = 147 },
};

pub const Spec = struct {
    symbology: c_int,
    value: []const u8,
    primary: []const u8 = "",
    ecc: c_int = 0,
    option_1: c_int = 0,
    option_2: c_int = 0,
    option_3: c_int = 0,
    eci: c_int = 0,
    input_mode: c_int = 1,
    show_hrt: bool = true,
    quiet_zone: bool = true,
    whitespace_width: c_int = 0,
    whitespace_height: c_int = 0,
    border_width: c_int = 0,
    rotation: c_int = 0,
};

pub fn symbologyFromName(name: []const u8) ?c_int {
    var lower: [64]u8 = undefined;
    if (name.len >= lower.len) return null;

    for (name, 0..) |byte, index| lower[index] = std.ascii.toLower(byte);

    const normalized = lower[0..name.len];
    for (aliases) |alias| {
        if (std.mem.eql(u8, alias.name, normalized)) {
            return alias.id;
        }
    }

    if (std.mem.startsWith(u8, normalized, "id-")) {
        const id = std.fmt.parseInt(c_int, normalized[3..], 10) catch return null;
        return if (ZBarcode_ValidID(id) != 0) id else null;
    }

    const id = std.fmt.parseInt(c_int, normalized, 10) catch return null;
    return if (ZBarcode_ValidID(id) != 0) id else null;
}

pub fn parseEcc(value: []const u8) ?c_int {
    if (std.ascii.eqlIgnoreCase(value, "l") or std.mem.eql(u8, value, "1")) return 1;
    if (std.ascii.eqlIgnoreCase(value, "m") or std.mem.eql(u8, value, "2")) return 2;
    if (std.ascii.eqlIgnoreCase(value, "q") or std.mem.eql(u8, value, "3")) return 3;
    if (std.ascii.eqlIgnoreCase(value, "h") or std.mem.eql(u8, value, "4")) return 4;
    return null;
}

pub fn isMatrix(symbology: c_int) bool {
    return switch (symbology) {
        55, 56, 57, 58, 71, 74, 79, 80, 81, 84, 92, 97, 102, 104, 106, 108, 110, 112, 115, 116, 119, 128, 130, 131, 132, 133, 134, 135, 136, 137, 138, 139, 141, 142, 143, 144, 145 => true,
        else => false,
    };
}

const Size = struct {
    width: f64,
    height: f64,
};

pub fn defaultSize(symbology: c_int) Size {
    if (isMatrix(symbology)) {
        return .{
            .width = 96,
            .height = switch (symbology) {
                55, 56, 84 => 72,
                else => 96,
            },
        };
    }

    return .{ .width = 180, .height = 48 };
}

pub fn draw(context: *c.cairo_t, spec: Spec, x: f64, y: f64, width: f64, height: f64, color: [4]f64) !void {
    if (spec.value.len == 0 or spec.value.len > 65535) {
        return error.InvalidBarcodeData;
    }

    const symbol = ZBarcode_Create() orelse {
        return error.BarcodeAllocationFailed;
    };

    defer ZBarcode_Delete(symbol);
    if (ZBarcode_Version() >= 21600) {
        try configureSymbol(@ptrCast(@alignCast(symbol)), spec);
    } else if (ZBarcode_Version() >= 21400) {
        try configureOldSymbol(@ptrCast(@alignCast(symbol)), spec);
    } else {
        try configureOldSymbol(@ptrCast(@alignCast(symbol)), spec);
    }

    const status = ZBarcode_Encode_and_Buffer_Vector(
        symbol,
        spec.value.ptr,
        @intCast(spec.value.len),
        spec.rotation,
    );
    if (status >= 5) {
        const errtxt = symbolErrorText(symbol);
        std.log.warn(
            "zhtml2pdf: barcode encoding failed (Zint {d}, symbology {d}, status {d}): {s}",
            .{ ZBarcode_Version(), spec.symbology, status, errtxt },
        );

        return switch (status) {
            5, 7 => error.InvalidBarcodeData,
            11 => error.OutOfMemory,
            else => error.InvalidBarcodeOptions,
        };
    }

    const vector_opt = symbolVector(symbol);
    const vector = vector_opt orelse return drawRasterFallback(context, symbol, spec, x, y, width, height);

    if (vector.width <= 0 or vector.height <= 0) {
        return drawRasterFallback(context, symbol, spec, x, y, width, height);
    }

    const x_scale = width / vector.width;
    const y_scale = height / vector.height;

    c.cairo_save(context);
    defer c.cairo_restore(context);

    c.cairo_translate(context, x, y);
    c.cairo_scale(context, x_scale, y_scale);
    c.cairo_set_source_rgba(context, 1, 1, 1, 1);
    c.cairo_rectangle(context, 0, 0, vector.width, vector.height);
    c.cairo_fill(context);
    c.cairo_set_source_rgba(context, color[0], color[1], color[2], color[3]);

    var rect = vector.rectangles;
    while (rect) |item| : (rect = item.next) {
        if (item.colour == 8) {
            c.cairo_set_source_rgba(context, 1, 1, 1, 1);
        } else {
            c.cairo_set_source_rgba(
                context,
                color[0],
                color[1],
                color[2],
                color[3],
            );
        }

        c.cairo_rectangle(context, item.x, item.y, item.width, item.height);
        c.cairo_fill(context);
    }

    var hexagon = vector.hexagons;
    while (hexagon) |item| : (hexagon = item.next) {
        c.cairo_new_path(context);

        const radius = item.diameter / 2;
        for (0..6) |index| {
            const angle = std.math.pi / 3.0 * @as(f64, @floatFromInt(index)) + @as(f64, @floatFromInt(item.rotation)) * std.math.pi / 180.0;
            const px = item.x + radius * @cos(angle);
            const py = item.y + radius * @sin(angle);

            if (index == 0) {
                c.cairo_move_to(context, px, py);
            } else {
                c.cairo_line_to(context, px, py);
            }
        }

        c.cairo_close_path(context);
        c.cairo_fill(context);
    }

    var circle = vector.circles;
    while (circle) |item| : (circle = item.next) {
        c.cairo_arc(context, item.x, item.y, item.diameter / 2, 0, std.math.tau);
        if (item.width > 0) {
            c.cairo_set_line_width(context, item.width);
            c.cairo_stroke(context);
        } else c.cairo_fill(context);
    }

    var string = vector.strings;
    while (string) |item| : (string = item.next) {
        const text = item.text orelse continue;

        var extents: c.cairo_text_extents_t = undefined;
        c.cairo_save(context);
        c.cairo_select_font_face(
            context,
            "sans-serif",
            c.CAIRO_FONT_SLANT_NORMAL,
            c.CAIRO_FONT_WEIGHT_NORMAL,
        );
        c.cairo_set_font_size(context, item.fsize);
        c.cairo_text_extents(context, text, &extents);

        const offset: f64 = switch (item.halign) {
            1 => 0,
            2 => extents.width,
            else => extents.width / 2,
        };

        c.cairo_move_to(context, item.x - offset, item.y);
        c.cairo_show_text(context, text);
        c.cairo_restore(context);
    }
}

const BitmapView = struct { data: ?[*]u8, width: c_int, height: c_int };

fn symbolErrorText(symbol: *anyopaque) []const u8 {
    return switch (ZBarcode_Version()) {
        21600...std.math.maxInt(c_int) => std.mem.sliceTo(
            &@as(*SymbolNew, @ptrCast(@alignCast(symbol))).errtxt,
            0,
        ),
        21500...21599 => std.mem.sliceTo(
            &@as(*Symbol215, @ptrCast(@alignCast(symbol))).errtxt,
            0,
        ),
        21400...21499 => std.mem.sliceTo(
            &@as(*Symbol214, @ptrCast(@alignCast(symbol))).errtxt,
            0,
        ),
        else => std.mem.sliceTo(
            &@as(*SymbolOld, @ptrCast(@alignCast(symbol))).errtxt,
            0,
        ),
    };
}

fn symbolVector(symbol: *anyopaque) ?*Vector {
    return switch (ZBarcode_Version()) {
        21600...std.math.maxInt(c_int) => @as(*SymbolNew, @ptrCast(@alignCast(symbol))).vector,
        21500...21599 => @as(*Symbol215, @ptrCast(@alignCast(symbol))).vector,
        21400...21499 => @as(*Symbol214, @ptrCast(@alignCast(symbol))).vector,
        else => @as(*SymbolOld, @ptrCast(@alignCast(symbol))).vector,
    };
}

fn symbolBitmap(symbol: *anyopaque) BitmapView {
    return switch (ZBarcode_Version()) {
        21600...std.math.maxInt(c_int) => b: {
            const typed: *SymbolNew = @ptrCast(@alignCast(symbol));
            break :b .{ .data = typed.bitmap, .width = typed.bitmap_width, .height = typed.bitmap_height };
        },
        21500...21599 => b: {
            const typed: *Symbol215 = @ptrCast(@alignCast(symbol));
            break :b .{ .data = typed.bitmap, .width = typed.bitmap_width, .height = typed.bitmap_height };
        },
        21400...21499 => b: {
            const typed: *Symbol214 = @ptrCast(@alignCast(symbol));
            break :b .{ .data = typed.bitmap, .width = typed.bitmap_width, .height = typed.bitmap_height };
        },
        else => b: {
            const typed: *SymbolOld = @ptrCast(@alignCast(symbol));
            break :b .{ .data = typed.bitmap, .width = typed.bitmap_width, .height = typed.bitmap_height };
        },
    };
}

fn drawRasterFallback(context: *c.cairo_t, symbol: *anyopaque, spec: Spec, x: f64, y: f64, width: f64, height: f64) !void {
    std.log.warn("zhtml2pdf: using raster barcode fallback (Zint {d}, symbology {d})", .{
        ZBarcode_Version(),
        spec.symbology,
    });
    const status = ZBarcode_Encode_and_Buffer(symbol, spec.value.ptr, @intCast(spec.value.len), spec.rotation);
    if (status >= 5) return error.BarcodeVectorUnavailable;
    const bitmap = symbolBitmap(symbol);
    if (bitmap.data == null or bitmap.width <= 0 or bitmap.height <= 0) {
        std.log.warn("zhtml2pdf: barcode has no vector or raster output (Zint {d}, symbology {d})", .{
            ZBarcode_Version(),
            spec.symbology,
        });
        return error.BarcodeVectorUnavailable;
    }
    const source_width: usize = @intCast(bitmap.width);
    const source_height: usize = @intCast(bitmap.height);
    const source = bitmap.data.?[0 .. source_width * source_height * 3];
    const stride_value = c.cairo_format_stride_for_width(c.CAIRO_FORMAT_RGB24, bitmap.width);
    if (stride_value <= 0) return error.BarcodeAllocationFailed;
    const stride: usize = @intCast(stride_value);
    const pixels = try std.heap.page_allocator.alloc(u8, stride * source_height);
    defer std.heap.page_allocator.free(pixels);
    @memset(pixels, 0);
    for (0..source_height) |row| {
        for (0..source_width) |column| {
            const src = (row * source_width + column) * 3;
            const dst = row * stride + column * 4;
            pixels[dst + 0] = source[src + 2];
            pixels[dst + 1] = source[src + 1];
            pixels[dst + 2] = source[src + 0];
        }
    }
    const surface = c.cairo_image_surface_create_for_data(pixels.ptr, c.CAIRO_FORMAT_RGB24, bitmap.width, bitmap.height, stride_value) orelse
        return error.BarcodeAllocationFailed;
    defer c.cairo_surface_destroy(surface);
    if (c.cairo_surface_status(surface) != c.CAIRO_STATUS_SUCCESS) return error.BarcodeVectorUnavailable;
    c.cairo_save(context);
    defer c.cairo_restore(context);
    c.cairo_translate(context, x, y);
    c.cairo_scale(
        context,
        width / @as(f64, @floatFromInt(bitmap.width)),
        height / @as(f64, @floatFromInt(bitmap.height)),
    );
    c.cairo_set_source_surface(context, surface, 0, 0);
    c.cairo_paint(context);
}

fn configureSymbol(symbol: *SymbolNew, spec: Spec) !void {
    try configureCommon(.{
        .encoding = .{
            .symbology = &symbol.symbology,
            .input_mode = &symbol.input_mode,
            .eci = &symbol.eci,
            .option_1 = &symbol.option_1,
            .option_2 = &symbol.option_2,
            .option_3 = &symbol.option_3,
        },
        .geometry = .{
            .whitespace_width = &symbol.whitespace_width,
            .whitespace_height = &symbol.whitespace_height,
            .border_width = &symbol.border_width,
            .scale = &symbol.scale,
            .height = &symbol.height,
        },
        .output = .{
            .show_hrt = &symbol.show_hrt,
            .output_options = &symbol.output_options,
            .fgcolour = &symbol.fgcolour,
            .bgcolour = &symbol.bgcolour,
        },
        .primary = &symbol.primary,
    }, spec);
}

fn configureOldSymbol(symbol: *SymbolOld, spec: Spec) !void {
    try configureCommon(.{
        .encoding = .{
            .symbology = &symbol.symbology,
            .input_mode = &symbol.input_mode,
            .eci = &symbol.eci,
            .option_1 = &symbol.option_1,
            .option_2 = &symbol.option_2,
            .option_3 = &symbol.option_3,
        },
        .geometry = .{
            .whitespace_width = &symbol.whitespace_width,
            .whitespace_height = &symbol.whitespace_height,
            .border_width = &symbol.border_width,
            .scale = &symbol.scale,
            .height = &symbol.height,
        },
        .output = .{
            .show_hrt = &symbol.show_hrt,
            .output_options = &symbol.output_options,
            .fgcolour = &symbol.fgcolour,
            .bgcolour = &symbol.bgcolour,
        },
        .primary = &symbol.primary,
    }, spec);
}

const SymbolTargets = struct {
    encoding: struct {
        symbology: *c_int,
        input_mode: *c_int,
        eci: *c_int,
        option_1: *c_int,
        option_2: *c_int,
        option_3: *c_int,
    },
    geometry: struct {
        whitespace_width: *c_int,
        whitespace_height: *c_int,
        border_width: *c_int,
        scale: *f32,
        height: *f32,
    },
    output: struct {
        show_hrt: *c_int,
        output_options: *c_int,
        fgcolour: *[16]u8,
        bgcolour: *[16]u8,
    },
    primary: *[128]u8,
};

fn configureCommon(targets: SymbolTargets, spec: Spec) !void {
    targets.encoding.symbology.* = spec.symbology;
    targets.encoding.input_mode.* = spec.input_mode;
    targets.encoding.eci.* = spec.eci;
    targets.encoding.option_1.* = if (spec.ecc != 0) spec.ecc else spec.option_1;
    targets.encoding.option_2.* = spec.option_2;
    targets.encoding.option_3.* = spec.option_3;

    targets.geometry.whitespace_width.* = spec.whitespace_width;
    targets.geometry.whitespace_height.* = spec.whitespace_height;
    targets.geometry.border_width.* = spec.border_width;
    targets.geometry.scale.* = 1;
    targets.geometry.height.* = 50;

    targets.output.show_hrt.* = @intFromBool(spec.show_hrt);
    targets.output.output_options.* = if (spec.quiet_zone) 0x0800 else 0x1000;
    @memcpy(targets.output.fgcolour.*[0..6], "000000");
    targets.output.fgcolour.*[6] = 0;
    @memcpy(targets.output.bgcolour.*[0..6], "FFFFFF");
    targets.output.bgcolour.*[6] = 0;

    if (spec.primary.len != 0) {
        if (spec.primary.len >= targets.primary.*.len) return error.InvalidBarcodeOptions;

        @memcpy(targets.primary.*[0..spec.primary.len], spec.primary);
        targets.primary.*[spec.primary.len] = 0;
    }
}
