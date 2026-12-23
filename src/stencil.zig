const std = @import("std");

pub const Paper = enum(c_int) { auto = 0, a4 = 1, a5 = 2, letter = 3, legal = 4, custom = 5, _ };
pub const Orientation = enum(c_int) { auto = 0, portrait = 1, landscape = 2, _ };
pub const PdfVersion = enum(c_int) { auto = 0, v1_4 = 1, v1_5 = 2, v1_6 = 3, v1_7 = 4, v2_0 = 5, _ };
pub const Compression = enum(c_int) { preserve = 0, compress = 1, uncompressed = 2, _ };
pub const ObjectStreams = enum(c_int) { preserve = 0, disable = 1, generate = 2, _ };
pub const Encryption = enum(c_int) { none = 0, aes_256 = 1, _ };
pub const Printing = enum(c_int) { full = 0, low_resolution = 1, none = 2, _ };
pub const Conformance = enum(c_int) { none = 0, pdfa_2b = 1, pdfua_1 = 2, pdfa_2b_pdfua_1 = 3, pdfx_4 = 4, _ };

pub const PdfFeaturesV1 = extern struct {
    struct_size: usize = @sizeOf(PdfFeaturesV1),
    abi_version: c_uint = 1,
    object_streams: ObjectStreams = .preserve,
    encryption: Encryption = .none,
    user_password: ?[*:0]const u8 = null,
    owner_password: ?[*:0]const u8 = null,
    allow_copy: c_uint = 1,
    allow_modify: c_uint = 1,
    printing: Printing = .full,
    encrypt_metadata: c_uint = 1,
};

pub const PdfFeatures = extern struct {
    struct_size: usize = @sizeOf(PdfFeatures),
    abi_version: c_uint = 1,
    object_streams: ObjectStreams = .preserve,
    encryption: Encryption = .none,
    user_password: ?[*:0]const u8 = null,
    owner_password: ?[*:0]const u8 = null,
    allow_copy: c_uint = 1,
    allow_modify: c_uint = 1,
    printing: Printing = .full,
    encrypt_metadata: c_uint = 1,
    conformance: Conformance = .none,

    pub fn validate(self: PdfFeatures, version: PdfVersion) !void {
        if (self.struct_size != @sizeOf(PdfFeatures) or self.abi_version != 1) return error.InvalidRendererOptions;
        switch (self.object_streams) {
            .preserve, .disable, .generate => {},
            else => return error.InvalidRendererOptions,
        }
        switch (self.encryption) {
            .none, .aes_256 => {},
            else => return error.InvalidRendererOptions,
        }
        switch (self.printing) {
            .full, .low_resolution, .none => {},
            else => return error.InvalidRendererOptions,
        }
        switch (self.conformance) {
            .none, .pdfa_2b, .pdfua_1, .pdfa_2b_pdfua_1, .pdfx_4 => {},
            else => return error.InvalidRendererOptions,
        }
        for ([_]c_uint{ self.allow_copy, self.allow_modify, self.encrypt_metadata }) |flag| {
            if (flag > 1) return error.InvalidRendererOptions;
        }
        if (self.object_streams == .generate and version == .v1_4) return error.InvalidRendererOptions;
        if (self.conformance != .none) {
            const version_ok = if (self.conformance == .pdfx_4)
                version == .auto or version == .v1_6
            else
                version == .auto or version == .v1_7;
            if (!version_ok) return error.InvalidRendererOptions;
            if (self.conformance == .pdfa_2b or self.conformance == .pdfa_2b_pdfua_1 or self.conformance == .pdfx_4) {
                if (self.encryption != .none) return error.InvalidRendererOptions;
            }
        }
        if (self.encryption == .none) {
            if (self.user_password != null or self.owner_password != null or self.allow_copy != 1 or self.allow_modify != 1 or self.printing != .full or self.encrypt_metadata != 1) return error.InvalidRendererOptions;
        } else {
            switch (version) {
                .auto, .v1_7, .v2_0 => {},
                else => return error.InvalidRendererOptions,
            }
            const user = std.mem.span(self.user_password orelse return error.InvalidRendererOptions);
            const owner = std.mem.span(self.owner_password orelse return error.InvalidRendererOptions);
            for ([_][]const u8{ user, owner }) |password| {
                if (password.len == 0 or password.len > 127 or !std.unicode.utf8ValidateSlice(password)) return error.InvalidRendererOptions;
                for (password) |byte| {
                    if (byte < 0x20 or byte > 0x7e) return error.InvalidRendererOptions;
                }
            }
            if (std.mem.eql(u8, user, owner)) return error.InvalidRendererOptions;
        }
    }
};

pub fn normalizePdfFeatures(value: *const PdfFeatures) !PdfFeatures {
    if (value.abi_version != 1) return error.InvalidRendererOptions;
    if (value.struct_size == @sizeOf(PdfFeatures)) return value.*;
    if (value.struct_size != @sizeOf(PdfFeaturesV1)) return error.InvalidRendererOptions;
    const legacy: *const PdfFeaturesV1 = @ptrCast(value);
    return .{
        .object_streams = legacy.object_streams,
        .encryption = legacy.encryption,
        .user_password = legacy.user_password,
        .owner_password = legacy.owner_password,
        .allow_copy = legacy.allow_copy,
        .allow_modify = legacy.allow_modify,
        .printing = legacy.printing,
        .encrypt_metadata = legacy.encrypt_metadata,
    };
}

pub const ImageLimits = struct {
    bytes: usize,
    total_bytes: usize,
    pixels: usize,
    total_pixels: usize,
    dimension: c_uint,
    allow_local: bool,
    allow_data: bool,
};

pub const PdfWriteOptions = struct {
    version: PdfVersion = .auto,
    compression: Compression = .preserve,
    linearize: bool = false,
    include_dates: bool = true,
    features: PdfFeatures = .{},
    language: []const u8 = "en",
    image_alternatives: []const []const u8 = &.{},
    table_cell_spans: []const PdfTableCellSpan = &.{},
    form_fields: []const PdfFormField = &.{},
};

pub const PdfTableCellSpan = struct {
    columns: usize = 1,
    rows: usize = 1,
    scope: enum { none, row, column } = .none,
};

pub const PdfFormKind = enum { text, checkbox, radio, choice };

pub const PdfFormField = struct {
    kind: PdfFormKind,
    page: usize,
    rect: [4]f64,
    name: []const u8,
    value: []const u8,
    options: []const []const u8 = &.{},
    checked: bool = false,
    multiline: bool = false,
    readonly: bool = false,
    required: bool = false,
};

pub const Options = extern struct {
    struct_size: usize = @sizeOf(Options),
    abi_version: c_uint = 1,
    paper: Paper = .auto,
    orientation: Orientation = .auto,
    page_width_mm: f64 = 210,
    page_height_mm: f64 = 297,
    margin_top_mm: f64 = -1,
    margin_right_mm: f64 = -1,
    margin_bottom_mm: f64 = -1,
    margin_left_mm: f64 = -1,
    font_family: ?[*:0]const u8 = null,
    font_size_pt: f64 = 10,
    line_height: f64 = 0,
    text_color: [4]f64 = .{ 0, 0, 0, 1 },
    page_background: [4]f64 = .{ 1, 1, 1, 0 },
    print_backgrounds: c_uint = 1,
    print_fixed_elements: c_uint = 1,
    css_override: ?[*:0]const u8 = null,
    title: ?[*:0]const u8 = null,
    author: ?[*:0]const u8 = null,
    subject: ?[*:0]const u8 = null,
    keywords: ?[*:0]const u8 = null,
    creator: ?[*:0]const u8 = null,
    creation_date: ?[*:0]const u8 = null,
    modification_date: ?[*:0]const u8 = null,
    include_dates: c_uint = 1,
    pdf_version: PdfVersion = .auto,
    compression: Compression = .preserve,
    linearize: c_uint = 0,
    max_input_bytes: usize = 32 * 1024 * 1024,
    max_image_bytes: usize = 8 * 1024 * 1024,
    max_total_image_bytes: usize = 32 * 1024 * 1024,
    max_image_pixels: usize = 16 * 1024 * 1024,
    max_total_image_pixels: usize = 32 * 1024 * 1024,
    max_image_dimension: c_uint = 32768,
    allow_local_images: c_uint = 1,
    allow_data_images: c_uint = 1,

    pub fn validate(self: Options) !void {
        if (self.struct_size != @sizeOf(Options) or self.abi_version != 1) return error.InvalidRendererOptions;
        switch (self.paper) {
            .auto, .a4, .a5, .letter, .legal, .custom => {},
            else => return error.InvalidRendererOptions,
        }
        switch (self.orientation) {
            .auto, .portrait, .landscape => {},
            else => return error.InvalidRendererOptions,
        }
        switch (self.pdf_version) {
            .auto, .v1_4, .v1_5, .v1_6, .v1_7, .v2_0 => {},
            else => return error.InvalidRendererOptions,
        }
        switch (self.compression) {
            .preserve, .compress, .uncompressed => {},
            else => return error.InvalidRendererOptions,
        }
        for ([_]f64{ self.page_width_mm, self.page_height_mm, self.font_size_pt }) |value| {
            if (!std.math.isFinite(value) or value <= 0) return error.InvalidRendererOptions;
        }
        if (self.font_size_pt < 0.1 or !std.math.isFinite(self.line_height) or self.line_height < 0) return error.InvalidRendererOptions;
        for ([_]f64{ self.margin_top_mm, self.margin_right_mm, self.margin_bottom_mm, self.margin_left_mm }) |value| {
            if (!std.math.isFinite(value) or (value < 0 and value != -1)) return error.InvalidRendererOptions;
        }
        for ([_][4]f64{ self.text_color, self.page_background }) |color| {
            for (color) |value| {
                if (!std.math.isFinite(value) or value < 0 or value > 1) return error.InvalidRendererOptions;
            }
        }
        for ([_]c_uint{ self.print_backgrounds, self.print_fixed_elements, self.include_dates, self.linearize, self.allow_local_images, self.allow_data_images }) |flag| {
            if (flag > 1) return error.InvalidRendererOptions;
        }
        const limits = [_][2]usize{
            .{ self.max_input_bytes, 32 * 1024 * 1024 },
            .{ self.max_image_bytes, 8 * 1024 * 1024 },
            .{ self.max_total_image_bytes, 32 * 1024 * 1024 },
            .{ self.max_image_pixels, 16 * 1024 * 1024 },
            .{ self.max_total_image_pixels, 32 * 1024 * 1024 },
            .{ self.max_image_dimension, 32768 },
        };
        for (limits) |limit| {
            if (limit[0] == 0 or limit[0] > limit[1]) return error.InvalidRendererOptions;
        }
        for ([_]?[*:0]const u8{ self.font_family, self.css_override, self.title, self.author, self.subject, self.keywords, self.creator, self.creation_date, self.modification_date }) |text| {
            if (text) |value| {
                if (!std.unicode.utf8ValidateSlice(std.mem.span(value))) return error.InvalidRendererOptions;
            }
        }
        if (self.font_family) |family| {
            if (std.mem.trim(u8, std.mem.span(family), " \t\r\n").len == 0) return error.InvalidRendererOptions;
        }
        if (self.include_dates == 0 and (self.creation_date != null or self.modification_date != null)) return error.InvalidRendererOptions;
    }

    pub fn imageLimits(self: Options) ImageLimits {
        return .{
            .bytes = self.max_image_bytes,
            .total_bytes = self.max_total_image_bytes,
            .pixels = self.max_image_pixels,
            .total_pixels = self.max_total_image_pixels,
            .dimension = self.max_image_dimension,
            .allow_local = self.allow_local_images != 0,
            .allow_data = self.allow_data_images != 0,
        };
    }

    pub fn pdfWriteOptions(self: Options) PdfWriteOptions {
        return .{ .version = self.pdf_version, .compression = self.compression, .linearize = self.linearize != 0, .include_dates = self.include_dates != 0 };
    }
};
