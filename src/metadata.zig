const std = @import("std");
const c = @import("c");
const PdfWriteOptions = @import("stencil.zig").PdfWriteOptions;
const Conformance = @import("stencil.zig").Conformance;
const preflight = @import("preflight.zig");
const stencil = @import("stencil.zig");
const srgb_profile = @embedFile("srgb.icc");

pub const Warnings = struct {
    count: usize = 0,
    first: [1024]u8 = undefined,
    first_len: usize = 0,
    first_truncated: bool = false,
};

pub fn setProducer(allocator: std.mem.Allocator, input: []const u8) ![]u8 {
    return finalize(allocator, input, .{}, null);
}

pub fn finalize(allocator: std.mem.Allocator, input: []const u8, options: PdfWriteOptions, warnings: ?*Warnings) ![]u8 {
    try options.features.validate(options.version);
    try preflight.validateFeatures(options);
    var pdf: c.qpdf_data = c.qpdf_init();
    if (pdf == null) return error.PdfMetadataInitializationFailed;
    defer c.qpdf_cleanup(&pdf);
    c.qpdf_silence_errors(pdf);
    c.qpdf_set_suppress_warnings(pdf, 1);
    defer reportWarnings(pdf, warnings);

    _ = c.qpdf_read_memory(pdf, "zhtml2pdf output", @ptrCast(input.ptr), input.len, null);
    try checkError(pdf);
    const trailer = c.qpdf_get_trailer(pdf);
    try checkError(pdf);
    const info = c.qpdf_oh_get_key(pdf, trailer, "/Info");
    try checkError(pdf);
    const is_dictionary = c.qpdf_oh_is_dictionary(pdf, info);
    try checkError(pdf);
    if (is_dictionary == 0) {
        std.log.err("zhtml2pdf: generated PDF has no document information dictionary", .{});
        return error.MissingPdfMetadata;
    }
    const producer = c.qpdf_oh_new_string(pdf, "zhtml2pdf");
    try checkError(pdf);
    c.qpdf_oh_replace_key(pdf, info, "/Producer", producer);
    try checkError(pdf);
    if (!options.include_dates) {
        c.qpdf_oh_remove_key(pdf, info, "/CreationDate");
        try checkError(pdf);
        c.qpdf_oh_remove_key(pdf, info, "/ModDate");
        try checkError(pdf);
    }
    if (needsPdfUa(options.features.conformance)) {
        try addPdfUaMetadata(pdf, info, options.language);
        try addPdfUaStructure(pdf, options.image_alternatives, options.table_cell_spans);
    }
    if (needsPdfA(options.features.conformance)) {
        try addPdfAConformance(allocator, pdf);
    }
    if (options.form_fields.len != 0) {
        try preflight.validateFormFields(options.form_fields);
        try addAcroForm(allocator, pdf, options.form_fields);
    }
    if (options.features.conformance != .none) {
        try addConformanceXmp(allocator, pdf, info, options.features.conformance, options.include_dates);
        try addExplicitCidMaps(allocator, pdf);
    }

    _ = c.qpdf_init_write_memory(pdf);
    try checkError(pdf);
    if (options.features.conformance != .none) {
        c.qpdf_set_newline_before_endstream(pdf, 1);
        try checkError(pdf);
    }
    c.qpdf_set_stream_data_mode(pdf, switch (options.compression) {
        .preserve => c.qpdf_s_preserve,
        .compress => c.qpdf_s_compress,
        .uncompressed => c.qpdf_s_uncompress,
        else => return error.InvalidRendererOptions,
    });
    try checkError(pdf);
    c.qpdf_set_object_stream_mode(pdf, switch (options.features.object_streams) {
        .preserve => c.qpdf_o_preserve,
        .disable => c.qpdf_o_disable,
        .generate => c.qpdf_o_generate,
        else => return error.InvalidRendererOptions,
    });
    try checkError(pdf);
    if (options.features.encryption == .aes_256) {
        c.qpdf_set_r6_encryption_parameters2(
            pdf,
            options.features.user_password.?,
            options.features.owner_password.?,
            1,
            @intCast(options.features.allow_copy),
            @intCast(options.features.allow_modify),
            @intCast(options.features.allow_modify),
            @intCast(options.features.allow_modify),
            @intCast(options.features.allow_modify),
            switch (options.features.printing) {
                .full => c.qpdf_r3p_full,
                .low_resolution => c.qpdf_r3p_low,
                .none => c.qpdf_r3p_none,
                else => return error.InvalidRendererOptions,
            },
            @intCast(options.features.encrypt_metadata),
        );
        try checkError(pdf);
    }
    c.qpdf_set_linearization(pdf, @intFromBool(options.linearize));
    try checkError(pdf);
    switch (options.version) {
        .auto => if (options.features.conformance != .none) {
            c.qpdf_force_pdf_version(pdf, if (needsPdfX(options.features.conformance)) "1.6" else "1.7");
        } else {
            if (options.features.encryption == .aes_256) c.qpdf_force_pdf_version(pdf, "2.0");
        },
        .v1_4 => c.qpdf_force_pdf_version(pdf, "1.4"),
        .v1_5 => c.qpdf_force_pdf_version(pdf, "1.5"),
        .v1_6 => c.qpdf_force_pdf_version(pdf, "1.6"),
        .v1_7 => {
            if (options.features.encryption == .aes_256) {
                c.qpdf_force_pdf_version_and_extension(pdf, "1.7", 8);
            } else c.qpdf_force_pdf_version(pdf, "1.7");
        },
        .v2_0 => c.qpdf_force_pdf_version(pdf, "2.0"),
        else => return error.InvalidRendererOptions,
    }
    try checkError(pdf);
    try preflight.validateFinalPdf(pdf, options.features.conformance);
    _ = c.qpdf_write(pdf);
    try checkError(pdf);
    const size = c.qpdf_get_buffer_length(pdf);
    try checkError(pdf);
    const output = c.qpdf_get_buffer(pdf);
    try checkError(pdf);
    if (output == null or size == 0) return error.EmptyPdfMetadataOutput;
    return allocator.dupe(u8, output[0..size]);
}

fn checkError(pdf: c.qpdf_data) !void {
    if (c.qpdf_has_error(pdf) == 0) return;
    const err = c.qpdf_get_error(pdf);
    const message = c.qpdf_get_error_full_text(pdf, err);
    if (message != null) std.log.err("zhtml2pdf: PDF metadata update failed: {s}", .{std.mem.span(message)});
    return error.PdfMetadataUpdateFailed;
}

fn needsPdfA(conformance: Conformance) bool {
    return conformance == .pdfa_2b or conformance == .pdfa_2b_pdfua_1;
}

fn needsPdfUa(conformance: Conformance) bool {
    return conformance == .pdfua_1 or conformance == .pdfa_2b_pdfua_1;
}

fn needsPdfX(conformance: Conformance) bool {
    return conformance == .pdfx_4;
}

fn addExplicitCidMaps(allocator: std.mem.Allocator, pdf: c.qpdf_data) !void {
    var pending: std.ArrayList(c.qpdf_oh) = .empty;
    defer pending.deinit(allocator);
    var visited: std.AutoHashMapUnmanaged(u64, void) = .empty;
    defer visited.deinit(allocator);

    const page_count = c.qpdf_get_num_pages(pdf);
    try checkError(pdf);
    for (0..@intCast(page_count)) |page_index| {
        const page = c.qpdf_get_page_n(pdf, @intCast(page_index));
        try pending.append(allocator, c.qpdf_oh_get_key(pdf, page, "/Resources"));
    }

    while (pending.pop()) |resources| {
        if (c.qpdf_oh_is_dictionary(pdf, resources) == 0) continue;
        const fonts = c.qpdf_oh_get_key(pdf, resources, "/Font");
        if (c.qpdf_oh_is_dictionary(pdf, fonts) != 0) {
            c.qpdf_oh_begin_dict_key_iter(pdf, fonts);
            while (c.qpdf_oh_dict_more_keys(pdf) != 0) {
                const key = c.qpdf_oh_dict_next_key(pdf) orelse return error.PdfMetadataUpdateFailed;
                const font = c.qpdf_oh_get_key(pdf, fonts, key);
                const descendants = c.qpdf_oh_get_key_if_dict(pdf, font, "/DescendantFonts");
                if (c.qpdf_oh_is_array(pdf, descendants) != 0) {
                    const count = c.qpdf_oh_get_array_n_items(pdf, descendants);
                    for (0..@intCast(count)) |index| {
                        const descendant = c.qpdf_oh_get_array_item(pdf, descendants, @intCast(index));
                        const subtype = c.qpdf_oh_get_key_if_dict(pdf, descendant, "/Subtype");
                        if (c.qpdf_oh_is_name_and_equals(pdf, subtype, "/CIDFontType2") != 0 and
                            c.qpdf_oh_has_key(pdf, descendant, "/CIDToGIDMap") == 0)
                        {
                            replaceKeyName(pdf, descendant, "/CIDToGIDMap", "/Identity");
                        }
                    }
                }
                try enqueueObjectResources(allocator, pdf, font, &pending, &visited);
            }
        }
        for ([_][*:0]const u8{ "/XObject", "/Pattern" }) |key| {
            const objects = c.qpdf_oh_get_key(pdf, resources, key);
            if (c.qpdf_oh_is_dictionary(pdf, objects) == 0) continue;
            c.qpdf_oh_begin_dict_key_iter(pdf, objects);
            while (c.qpdf_oh_dict_more_keys(pdf) != 0) {
                const object_key = c.qpdf_oh_dict_next_key(pdf) orelse return error.PdfMetadataUpdateFailed;
                const object = c.qpdf_oh_get_key(pdf, objects, object_key);
                try enqueueObjectResources(allocator, pdf, object, &pending, &visited);
            }
        }
        try checkError(pdf);
    }
}

fn enqueueObjectResources(
    allocator: std.mem.Allocator,
    pdf: c.qpdf_data,
    object: c.qpdf_oh,
    pending: *std.ArrayList(c.qpdf_oh),
    visited: *std.AutoHashMapUnmanaged(u64, void),
) !void {
    const object_id = c.qpdf_oh_get_object_id(pdf, object);
    if (object_id > 0) {
        const generation = c.qpdf_oh_get_generation(pdf, object);
        const id = (@as(u64, @intCast(object_id)) << 32) | @as(u64, @intCast(generation));
        const entry = try visited.getOrPut(allocator, id);
        if (entry.found_existing) return;
    }
    const dict = if (c.qpdf_oh_is_stream(pdf, object) != 0) c.qpdf_oh_get_dict(pdf, object) else object;
    if (c.qpdf_oh_is_dictionary(pdf, dict) != 0) {
        const resources = c.qpdf_oh_get_key(pdf, dict, "/Resources");
        if (c.qpdf_oh_is_dictionary(pdf, resources) != 0) try pending.append(allocator, resources);
    }
}

fn addPdfUaMetadata(pdf: c.qpdf_data, info: c.qpdf_oh, language: []const u8) !void {
    const root = c.qpdf_get_root(pdf);
    try checkError(pdf);
    const structure = c.qpdf_oh_get_key(pdf, root, "/StructTreeRoot");
    try checkError(pdf);
    if (c.qpdf_oh_is_dictionary(pdf, structure) == 0)
        return error.PdfUaStructureMissing;

    const title = c.qpdf_oh_get_key(pdf, info, "/Title");
    try checkError(pdf);
    const title_text = if (c.qpdf_oh_is_string(pdf, title) != 0)
        c.qpdf_oh_get_utf8_value(pdf, title)
    else
        null;
    const title_missing = if (title_text) |text|
        std.mem.trim(u8, std.mem.span(text), " \t\r\n").len == 0
    else
        true;
    if (title_missing) {
        const fallback = c.qpdf_oh_new_unicode_string(pdf, "Untitled document");
        c.qpdf_oh_replace_key(pdf, info, "/Title", fallback);
        try checkError(pdf);
    }

    const mark_info = c.qpdf_oh_new_dictionary(pdf);
    replaceKeyBool(pdf, mark_info, "/Marked", true);
    c.qpdf_oh_replace_key(pdf, root, "/MarkInfo", mark_info);
    var language_z: [36:0]u8 = undefined;
    const normalized = normalizedLanguage(language);
    @memcpy(language_z[0..normalized.len], normalized);
    language_z[normalized.len] = 0;
    c.qpdf_oh_replace_key(pdf, root, "/Lang", c.qpdf_oh_new_string(pdf, &language_z));
    try checkError(pdf);
    const viewer_preferences = c.qpdf_oh_new_dictionary(pdf);
    replaceKeyBool(pdf, viewer_preferences, "/DisplayDocTitle", true);
    c.qpdf_oh_replace_key(pdf, root, "/ViewerPreferences", viewer_preferences);
    const page_count = c.qpdf_get_num_pages(pdf);
    for (0..@intCast(page_count)) |page_index|
        replaceKeyName(pdf, c.qpdf_get_page_n(pdf, page_index), "/Tabs", "/S");
    try checkError(pdf);
}

const StructureContext = struct {
    alternatives: []const []const u8,
    spans: []const stencil.PdfTableCellSpan,
    alternative_index: usize = 0,
    cell_index: usize = 0,
    note_count: usize = 0,
    note_names: c.qpdf_oh,
    existing_ids: bool = false,
};

fn addPdfUaStructure(
    pdf: c.qpdf_data,
    alternatives: []const []const u8,
    spans: []const stencil.PdfTableCellSpan,
) !void {
    const root = c.qpdf_get_root(pdf);
    const structure = c.qpdf_oh_get_key(pdf, root, "/StructTreeRoot");
    var context: StructureContext = .{
        .alternatives = alternatives,
        .spans = spans,
        .note_names = c.qpdf_oh_new_array(pdf),
    };
    try visitStructure(pdf, structure, &context);
    if (context.alternative_index != alternatives.len) {
        std.log.err("PDF/UA mapped {d} of {d} image alternatives", .{ context.alternative_index, alternatives.len });
        return error.PdfUaAlternativeMismatch;
    }
    if (context.cell_index != spans.len) {
        std.log.err("PDF/UA mapped {d} of {d} table cells", .{ context.cell_index, spans.len });
        return error.PdfUaTableMismatch;
    }
    if (context.note_count != 0) {
        if (context.existing_ids or c.qpdf_oh_has_key(pdf, structure, "/IDTree") != 0)
            return error.PdfUaExistingStructureIds;
        const id_tree = c.qpdf_oh_new_dictionary(pdf);
        c.qpdf_oh_replace_key(pdf, id_tree, "/Names", context.note_names);
        c.qpdf_oh_replace_key(pdf, structure, "/IDTree", c.qpdf_make_indirect_object(pdf, id_tree));
    }
    try checkError(pdf);
}

fn visitStructure(pdf: c.qpdf_data, object: c.qpdf_oh, context: *StructureContext) !void {
    if (c.qpdf_oh_is_array(pdf, object) != 0) {
        const count = c.qpdf_oh_get_array_n_items(pdf, object);
        for (0..@intCast(count)) |item|
            try visitStructure(pdf, c.qpdf_oh_get_array_item(pdf, object, @intCast(item)), context);
        return;
    }
    if (c.qpdf_oh_is_dictionary(pdf, object) == 0) return;
    const role = c.qpdf_oh_get_key(pdf, object, "/S");
    context.existing_ids = context.existing_ids or c.qpdf_oh_has_key(pdf, object, "/ID") != 0;
    const is_figure = c.qpdf_oh_is_name_and_equals(pdf, role, "/Figure") != 0;
    const is_cell = c.qpdf_oh_is_name_and_equals(pdf, role, "/TH") != 0 or
        c.qpdf_oh_is_name_and_equals(pdf, role, "/TD") != 0;
    if (is_cell) {
        if (context.cell_index >= context.spans.len) return error.PdfUaTableMismatch;
        const span = context.spans[context.cell_index];
        context.cell_index += 1;
        if (span.columns > 1 or span.rows > 1 or span.scope != .none) {
            if (c.qpdf_oh_has_key(pdf, object, "/A") != 0) return error.PdfUaTableAttributesConflict;
            const attributes = c.qpdf_oh_new_dictionary(pdf);
            replaceKeyName(pdf, attributes, "/O", "/Table");
            if (span.columns > 1) c.qpdf_oh_replace_key(pdf, attributes, "/ColSpan", c.qpdf_oh_new_integer(pdf, @intCast(span.columns)));
            if (span.rows > 1) c.qpdf_oh_replace_key(pdf, attributes, "/RowSpan", c.qpdf_oh_new_integer(pdf, @intCast(span.rows)));
            switch (span.scope) {
                .none => {},
                .row => replaceKeyName(pdf, attributes, "/Scope", "/Row"),
                .column => replaceKeyName(pdf, attributes, "/Scope", "/Column"),
            }
            c.qpdf_oh_replace_key(pdf, object, "/A", attributes);
        }
    }
    if (c.qpdf_oh_is_name_and_equals(pdf, role, "/Note") != 0) {
        if (c.qpdf_oh_get_object_id(pdf, object) <= 0) return error.PdfUaInvalidNote;
        context.note_count += 1;
        var buffer: [64]u8 = undefined;
        const id = try std.fmt.bufPrintSentinel(&buffer, "zhtml2pdf-note-{x:0>16}", .{context.note_count}, 0);
        const value = c.qpdf_oh_new_string(pdf, id.ptr);
        c.qpdf_oh_replace_key(pdf, object, "/ID", value);
        c.qpdf_oh_append_item(pdf, context.note_names, value);
        c.qpdf_oh_append_item(pdf, context.note_names, object);
    }
    const kids = c.qpdf_oh_get_key(pdf, object, "/K");
    if (is_figure) {
        if (c.qpdf_oh_is_null(pdf, kids) != 0 or
            (c.qpdf_oh_is_array(pdf, kids) != 0 and c.qpdf_oh_get_array_n_items(pdf, kids) == 0))
            return error.UnsupportedPdfUaFigure;
        if (context.alternative_index >= context.alternatives.len) return error.PdfUaAlternativeMismatch;
        const alternative = try std.heap.page_allocator.dupeSentinel(u8, context.alternatives[context.alternative_index], 0);
        defer std.heap.page_allocator.free(alternative);
        c.qpdf_oh_replace_key(pdf, object, "/Alt", c.qpdf_oh_new_unicode_string(pdf, alternative.ptr));
        try checkError(pdf);
        context.alternative_index += 1;
    }
    try visitStructure(pdf, kids, context);
}

fn addPdfAConformance(_: std.mem.Allocator, pdf: c.qpdf_data) !void {
    const root = c.qpdf_get_root(pdf);
    const profile = c.qpdf_oh_new_stream(pdf);
    const profile_dict = c.qpdf_oh_get_dict(pdf, profile);
    c.qpdf_oh_replace_key(pdf, profile_dict, "/N", c.qpdf_oh_new_integer(pdf, 3));
    c.qpdf_oh_replace_stream_data(
        pdf,
        profile,
        srgb_profile.ptr,
        srgb_profile.len,
        c.qpdf_oh_new_null(pdf),
        c.qpdf_oh_new_null(pdf),
    );
    try checkError(pdf);

    const intent = c.qpdf_oh_new_dictionary(pdf);
    replaceKeyName(pdf, intent, "/Type", "/OutputIntent");
    replaceKeyName(pdf, intent, "/S", "/GTS_PDFA1");
    replaceKeyString(pdf, intent, "/OutputConditionIdentifier", "sRGB IEC61966-2.1");
    replaceKeyString(pdf, intent, "/Info", "sRGB IEC61966-2.1");
    c.qpdf_oh_replace_key(pdf, intent, "/DestOutputProfile", profile);
    const intents = c.qpdf_oh_new_array(pdf);
    c.qpdf_oh_append_item(pdf, intents, intent);
    c.qpdf_oh_replace_key(pdf, root, "/OutputIntents", intents);
    try checkError(pdf);
}

fn addAcroForm(allocator: std.mem.Allocator, pdf: c.qpdf_data, fields: []const stencil.PdfFormField) !void {
    const root = c.qpdf_get_root(pdf);
    const form = c.qpdf_oh_new_dictionary(pdf);
    const field_list = c.qpdf_oh_new_array(pdf);

    var groups = std.StringHashMap(c.qpdf_oh).init(allocator);
    defer groups.deinit();

    for (fields) |field| {
        if (field.page >= @as(usize, @intCast(c.qpdf_get_num_pages(pdf)))) {
            return error.InvalidFormField;
        }

        const page = c.qpdf_get_page_n(pdf, @intCast(field.page));
        const annotation = c.qpdf_oh_new_dictionary(pdf);
        replaceKeyName(pdf, annotation, "/Type", "/Annot");
        replaceKeyName(pdf, annotation, "/Subtype", "/Widget");

        c.qpdf_oh_replace_key(pdf, annotation, "/Rect", newRectangle(pdf, field.rect));
        c.qpdf_oh_replace_key(pdf, annotation, "/P", page);
        c.qpdf_oh_replace_key(pdf, annotation, "/F", c.qpdf_oh_new_integer(pdf, 28));

        try configureWidget(allocator, pdf, annotation, field.name);

        const readonly_flag: c_int = if (field.readonly) 1 else 0;
        const required_flag: c_int = if (field.required) 2 else 0;
        const type_flags: c_int = if (field.multiline)
            4096
        else if (field.kind == .choice)
            131072
        else
            0;
        const flags = readonly_flag | required_flag | type_flags;

        if (field.kind == .radio) {
            var group = groups.get(field.name);
            if (group == null) {
                const parent = c.qpdf_make_indirect_object(pdf, c.qpdf_oh_new_dictionary(pdf));
                replaceKeyName(pdf, parent, "/FT", "/Btn");
                replaceKeyInteger(pdf, parent, "/Ff", 32768 | flags);
                replaceKeyString(pdf, parent, "/DA", "/Helv 9 Tf 0 g");

                try replaceKeyUnicodeString(allocator, pdf, parent, "/T", field.name);
                try replaceKeyUnicodeString(allocator, pdf, parent, "/TU", field.name);

                c.qpdf_oh_replace_key(pdf, parent, "/Kids", c.qpdf_oh_new_array(pdf));
                c.qpdf_oh_replace_key(pdf, parent, "/V", c.qpdf_oh_new_name(pdf, "/Off"));
                c.qpdf_oh_append_item(pdf, field_list, parent);

                try groups.put(field.name, parent);
                group = parent;
            }

            const parent = group.?;
            c.qpdf_oh_replace_key(pdf, annotation, "/Parent", parent);
            replaceKeyString(pdf, annotation, "/DA", "/Helv 9 Tf 0 g");
            var state_buffer: [40:0]u8 = undefined;
            const formatted_state = try std.fmt.bufPrint(
                &state_buffer,
                "/R{x}",
                .{std.hash.Wyhash.hash(0, field.value)},
            );

            state_buffer[formatted_state.len] = 0;
            const state: [:0]const u8 = state_buffer[0..formatted_state.len :0];
            try addButtonAppearance(allocator, pdf, annotation, field.rect, state, true);

            c.qpdf_oh_replace_key(pdf, annotation, "/AS", c.qpdf_oh_new_name(pdf, if (field.checked) state.ptr else "/Off"));

            if (field.checked) c.qpdf_oh_replace_key(pdf, parent, "/V", c.qpdf_oh_new_name(pdf, state.ptr));
            const widget = c.qpdf_make_indirect_object(pdf, annotation);
            c.qpdf_oh_append_item(pdf, c.qpdf_oh_get_key(pdf, parent, "/Kids"), widget);
            appendPageAnnotation(pdf, page, widget);

            continue;
        }

        replaceKeyName(pdf, annotation, "/FT", switch (field.kind) {
            .text => "/Tx",
            .choice => "/Ch",
            .checkbox, .radio => "/Btn",
        });

        replaceKeyInteger(pdf, annotation, "/Ff", flags);
        try replaceKeyUnicodeString(allocator, pdf, annotation, "/T", field.name);

        if (field.kind == .text or field.kind == .choice) {
            try replaceKeyUnicodeString(allocator, pdf, annotation, "/V", field.value);
            try replaceKeyUnicodeString(allocator, pdf, annotation, "/DV", field.value);
            replaceKeyString(pdf, annotation, "/DA", "/Helv 9 Tf 0 g");
            replaceKeyString(pdf, annotation, "/DS", "font: 9pt Helvetica; text-align: left;");

            if (field.kind == .choice) {
                if (field.options.len == 0) return error.InvalidFormField;

                const options = c.qpdf_oh_new_array(pdf);
                for (field.options) |option| {
                    const sentinel = try allocator.dupeSentinel(u8, option, 0);
                    defer allocator.free(sentinel);

                    c.qpdf_oh_append_item(
                        pdf,
                        options,
                        c.qpdf_oh_new_unicode_string(pdf, sentinel.ptr),
                    );
                }
                c.qpdf_oh_replace_key(pdf, annotation, "/Opt", options);
            }

            try addTextAppearance(allocator, pdf, annotation, field.rect, field.value, field.kind == .choice);
        } else {
            replaceKeyName(pdf, annotation, "/V", if (field.checked) "/Yes" else "/Off");
            replaceKeyName(pdf, annotation, "/DV", if (field.checked) "/Yes" else "/Off");
            replaceKeyName(pdf, annotation, "/AS", if (field.checked) "/Yes" else "/Off");
            try addButtonAppearance(allocator, pdf, annotation, field.rect, "/Yes", false);
        }
        const widget = c.qpdf_make_indirect_object(pdf, annotation);
        c.qpdf_oh_append_item(pdf, field_list, widget);
        appendPageAnnotation(pdf, page, widget);
    }

    c.qpdf_oh_replace_key(pdf, form, "/Fields", field_list);
    replaceKeyBool(pdf, form, "/NeedAppearances", false);
    const resources = c.qpdf_oh_new_dictionary(pdf);
    const fonts = c.qpdf_oh_new_dictionary(pdf);
    const helvetica = c.qpdf_oh_new_dictionary(pdf);
    replaceKeyName(pdf, helvetica, "/Type", "/Font");
    replaceKeyName(pdf, helvetica, "/Subtype", "/Type1");
    replaceKeyName(pdf, helvetica, "/BaseFont", "/Helvetica");
    replaceKeyName(pdf, helvetica, "/Encoding", "/WinAnsiEncoding");
    c.qpdf_oh_replace_key(pdf, fonts, "/Helv", helvetica);
    c.qpdf_oh_replace_key(pdf, resources, "/Font", fonts);
    c.qpdf_oh_replace_key(pdf, form, "/DR", resources);
    c.qpdf_oh_replace_key(pdf, root, "/AcroForm", c.qpdf_make_indirect_object(pdf, form));
    try checkError(pdf);
}

fn addConformanceXmp(allocator: std.mem.Allocator, pdf: c.qpdf_data, info: c.qpdf_oh, conformance: Conformance, include_dates: bool) !void {
    const title_owned = try infoStringAlloc(allocator, pdf, info, "/Title");
    defer if (title_owned) |value| allocator.free(value);
    const author = try infoStringAlloc(allocator, pdf, info, "/Author");
    defer if (author) |value| allocator.free(value);
    const subject = try infoStringAlloc(allocator, pdf, info, "/Subject");
    defer if (subject) |value| allocator.free(value);
    const keywords = try infoStringAlloc(allocator, pdf, info, "/Keywords");
    defer if (keywords) |value| allocator.free(value);
    const creator = try infoStringAlloc(allocator, pdf, info, "/Creator");
    defer if (creator) |value| allocator.free(value);
    const creation_date = try infoStringAlloc(allocator, pdf, info, "/CreationDate");
    defer if (creation_date) |value| allocator.free(value);
    const modification_date = try infoStringAlloc(allocator, pdf, info, "/ModDate");
    defer if (modification_date) |value| allocator.free(value);
    const title = if (title_owned) |value| value else "Untitled document";
    var xml = std.ArrayList(u8).empty;
    defer xml.deinit(allocator);
    try xml.appendSlice(allocator, "<?xpacket begin=\"\xef\xbb\xbf\" id=\"W5M0MpCehiHzreSzNTczkc9d\"?>" ++
        "<x:xmpmeta xmlns:x=\"adobe:ns:meta/\"><rdf:RDF xmlns:rdf=\"http://www.w3.org/1999/02/22-rdf-syntax-ns#\">" ++
        "<rdf:Description rdf:about=\"\" xmlns:dc=\"http://purl.org/dc/elements/1.1/\" xmlns:pdf=\"http://ns.adobe.com/pdf/1.3/\"" ++
        " xmlns:xmp=\"http://ns.adobe.com/xap/1.0/\"" ++
        " xmlns:pdfaid=\"http://www.aiim.org/pdfa/ns/id/\" xmlns:pdfuaid=\"http://www.aiim.org/pdfua/ns/id/\"" ++
        " xmlns:pdfxid=\"http://www.npes.org/pdfx/ns/id/\" " ++
        "pdf:Producer=\"zhtml2pdf\" dc:format=\"application/pdf\">");
    try xml.appendSlice(allocator, "<dc:title><rdf:Alt><rdf:li xml:lang=\"x-default\">");
    try appendXmlEscaped(&xml, allocator, title);
    try xml.appendSlice(allocator, "</rdf:li></rdf:Alt></dc:title>");
    if (author) |value| {
        try xml.appendSlice(allocator, "<dc:creator><rdf:Seq><rdf:li>");
        try appendXmlEscaped(&xml, allocator, value);
        try xml.appendSlice(allocator, "</rdf:li></rdf:Seq></dc:creator>");
    }
    if (subject) |value| {
        try xml.appendSlice(allocator, "<dc:description><rdf:Alt><rdf:li xml:lang=\"x-default\">");
        try appendXmlEscaped(&xml, allocator, value);
        try xml.appendSlice(allocator, "</rdf:li></rdf:Alt></dc:description>");
    }
    if (keywords) |value| {
        try xml.appendSlice(allocator, "<pdf:Keywords>");
        try appendXmlEscaped(&xml, allocator, value);
        try xml.appendSlice(allocator, "</pdf:Keywords>");
    }
    if (creator) |value| {
        try xml.appendSlice(allocator, "<xmp:CreatorTool>");
        try appendXmlEscaped(&xml, allocator, value);
        try xml.appendSlice(allocator, "</xmp:CreatorTool>");
    } else if (needsPdfX(conformance)) {
        try xml.appendSlice(allocator, "<xmp:CreatorTool>zhtml2pdf</xmp:CreatorTool>");
    }
    if (creation_date) |value| try appendXmpDate(&xml, allocator, "CreateDate", value);
    if (modification_date) |value| try appendXmpDate(&xml, allocator, "ModifyDate", value);
    if (needsPdfA(conformance))
        try xml.appendSlice(allocator, "<pdfaid:part>2</pdfaid:part><pdfaid:conformance>B</pdfaid:conformance>");
    if (needsPdfUa(conformance))
        try xml.appendSlice(allocator, "<pdfuaid:part>1</pdfuaid:part>");
    if (needsPdfX(conformance)) {
        try xml.appendSlice(allocator, "<pdf:Trapped>False</pdf:Trapped><pdfxid:GTS_PDFXVersion>PDF/X-4</pdfxid:GTS_PDFXVersion>");
        var threaded = std.Io.Threaded.init(std.mem.Allocator.failing, .{});
        defer threaded.deinit();
        var id: [16]u8 = undefined;
        try threaded.io().randomSecure(&id);
        id[6] = (id[6] & 0x0f) | 0x40;
        id[8] = (id[8] & 0x3f) | 0x80;
        try xml.appendSlice(allocator, "<xmpMM:DocumentID xmlns:xmpMM=\"http://ns.adobe.com/xap/1.0/mm/\">uuid:");
        const hex = "0123456789abcdef";
        for (id, 0..) |byte, index| {
            if (index == 4 or index == 6 or index == 8 or index == 10) try xml.append(allocator, '-');
            try xml.append(allocator, hex[byte >> 4]);
            try xml.append(allocator, hex[byte & 0x0f]);
        }
        try xml.appendSlice(allocator, "</xmpMM:DocumentID><xmpMM:VersionID xmlns:xmpMM=\"http://ns.adobe.com/xap/1.0/mm/\">1</xmpMM:VersionID><xmpMM:RenditionClass xmlns:xmpMM=\"http://ns.adobe.com/xap/1.0/mm/\">default</xmpMM:RenditionClass>");
        if (include_dates) {
            const now = c.g_date_time_new_now_utc() orelse return error.MetadataDateCreationFailed;
            defer c.g_date_time_unref(now);
            const date = c.g_date_time_format(now, "%Y-%m-%dT%H:%M:%SZ") orelse return error.MetadataDateFormatFailed;
            defer c.g_free(date);
            try xml.appendSlice(allocator, "<xmp:MetadataDate>");
            try xml.appendSlice(allocator, std.mem.span(date));
            try xml.appendSlice(allocator, "</xmp:MetadataDate>");
        }
    }
    try xml.appendSlice(allocator, "</rdf:Description>");
    if (needsPdfA(conformance) and needsPdfUa(conformance)) {
        try xml.appendSlice(allocator,
            \\<rdf:Description rdf:about="" xmlns:pdfaExtension="http://www.aiim.org/pdfa/ns/extension/" xmlns:pdfaSchema="http://www.aiim.org/pdfa/ns/schema#" xmlns:pdfaProperty="http://www.aiim.org/pdfa/ns/property#">
            \\<pdfaExtension:schemas><rdf:Bag><rdf:li rdf:parseType="Resource">
            \\<pdfaSchema:schema>PDF/UA Universal Accessibility Schema</pdfaSchema:schema>
            \\<pdfaSchema:namespaceURI>http://www.aiim.org/pdfua/ns/id/</pdfaSchema:namespaceURI>
            \\<pdfaSchema:prefix>pdfuaid</pdfaSchema:prefix>
            \\<pdfaSchema:property><rdf:Seq><rdf:li rdf:parseType="Resource">
            \\<pdfaProperty:name>part</pdfaProperty:name>
            \\<pdfaProperty:valueType>Integer</pdfaProperty:valueType>
            \\<pdfaProperty:category>internal</pdfaProperty:category>
            \\<pdfaProperty:description>PDF/UA version identifier</pdfaProperty:description>
            \\</rdf:li></rdf:Seq></pdfaSchema:property></rdf:li></rdf:Bag></pdfaExtension:schemas></rdf:Description>
        );
    }
    try xml.appendSlice(allocator, "</rdf:RDF></x:xmpmeta><?xpacket end=\"w\"?>");

    const metadata = c.qpdf_oh_new_stream(pdf);
    const dict = c.qpdf_oh_get_dict(pdf, metadata);
    replaceKeyName(pdf, dict, "/Type", "/Metadata");
    replaceKeyName(pdf, dict, "/Subtype", "/XML");
    c.qpdf_oh_replace_stream_data(
        pdf,
        metadata,
        xml.items.ptr,
        xml.items.len,
        c.qpdf_oh_new_null(pdf),
        c.qpdf_oh_new_null(pdf),
    );
    c.qpdf_oh_replace_key(pdf, c.qpdf_get_root(pdf), "/Metadata", metadata);
    try checkError(pdf);
}

fn infoStringAlloc(allocator: std.mem.Allocator, pdf: c.qpdf_data, info: c.qpdf_oh, key: [*:0]const u8) !?[]u8 {
    const value = c.qpdf_oh_get_key(pdf, info, key);
    if (c.qpdf_oh_is_string(pdf, value) == 0) return null;
    const text = c.qpdf_oh_get_utf8_value(pdf, value);
    return if (text != null) try allocator.dupe(u8, std.mem.span(text.?)) else null;
}

fn appendXmpDate(output: *std.ArrayList(u8), allocator: std.mem.Allocator, key: []const u8, value: []const u8) !void {
    const date = if (std.mem.startsWith(u8, value, "D:")) value[2..] else value;
    if (date.len < 14) return;
    for (date[0..14]) |byte| if (!std.ascii.isDigit(byte)) return;
    try output.appendSlice(allocator, "<xmp:");
    try output.appendSlice(allocator, key);
    try output.appendSlice(allocator, ">");
    try output.appendSlice(allocator, date[0..4]);
    try output.append(allocator, '-');
    try output.appendSlice(allocator, date[4..6]);
    try output.append(allocator, '-');
    try output.appendSlice(allocator, date[6..8]);
    try output.append(allocator, 'T');
    try output.appendSlice(allocator, date[8..10]);
    try output.append(allocator, ':');
    try output.appendSlice(allocator, date[10..12]);
    try output.append(allocator, ':');
    try output.appendSlice(allocator, date[12..14]);
    if (date.len == 14) {
        try output.append(allocator, 'Z');
    } else if (date[14] == 'Z') {
        try output.append(allocator, 'Z');
    } else if (date.len >= 20 and (date[14] == '+' or date[14] == '-') and date[15] != '\'' and date[17] == '\'') {
        try output.append(allocator, date[14]);
        try output.appendSlice(allocator, date[15..17]);
        try output.append(allocator, ':');
        try output.appendSlice(allocator, date[18..20]);
    }
    try output.appendSlice(allocator, "</xmp:");
    try output.appendSlice(allocator, key);
    try output.append(allocator, '>');
}

fn normalizedLanguage(language: []const u8) []const u8 {
    if (language.len < 2 or language.len > 35 or !std.ascii.isAlphabetic(language[0])) return "en";
    var primary_len: usize = 0;
    while (primary_len < language.len and std.ascii.isAlphabetic(language[primary_len])) : (primary_len += 1) {}
    if (primary_len < 2 or primary_len > 8) return "en";
    var cursor = primary_len;
    while (cursor < language.len) {
        if (language[cursor] != '-') return "en";
        cursor += 1;
        const start = cursor;
        while (cursor < language.len and std.ascii.isAlphanumeric(language[cursor])) : (cursor += 1) {}
        const length = cursor - start;
        if (length < 1 or length > 8) return "en";
    }
    return language;
}

fn appendXmlEscaped(output: *std.ArrayList(u8), allocator: std.mem.Allocator, text: []const u8) !void {
    var iterator = (try std.unicode.Utf8View.init(text)).iterator();
    while (iterator.nextCodepointSlice()) |encoded| {
        const codepoint = try std.unicode.utf8Decode(encoded);
        if (codepoint != 0x9 and codepoint != 0xa and codepoint != 0xd and
            (codepoint < 0x20 or codepoint > 0xd7ff and codepoint < 0xe000 or
                codepoint > 0xfffd and codepoint < 0x10000 or
                codepoint == 0xfffe or codepoint == 0xffff))
            return error.InvalidRendererOptions;
        switch (codepoint) {
            '&' => try output.appendSlice(allocator, "&amp;"),
            '<' => try output.appendSlice(allocator, "&lt;"),
            '>' => try output.appendSlice(allocator, "&gt;"),
            '\"' => try output.appendSlice(allocator, "&quot;"),
            '\'' => try output.appendSlice(allocator, "&apos;"),
            else => try output.appendSlice(allocator, encoded),
        }
    }
}

fn replaceKeyName(pdf: c.qpdf_data, object: c.qpdf_oh, key: [*:0]const u8, name: [*:0]const u8) void {
    c.qpdf_oh_replace_key(pdf, object, key, c.qpdf_oh_new_name(pdf, name));
}

fn replaceKeyString(pdf: c.qpdf_data, object: c.qpdf_oh, key: [*:0]const u8, value: [*:0]const u8) void {
    c.qpdf_oh_replace_key(pdf, object, key, c.qpdf_oh_new_string(pdf, value));
}

fn replaceKeyBool(pdf: c.qpdf_data, object: c.qpdf_oh, key: [*:0]const u8, value: bool) void {
    c.qpdf_oh_replace_key(pdf, object, key, c.qpdf_oh_new_bool(pdf, @intFromBool(value)));
}

fn replaceKeyInteger(pdf: c.qpdf_data, object: c.qpdf_oh, key: [*:0]const u8, value: c_int) void {
    c.qpdf_oh_replace_key(pdf, object, key, c.qpdf_oh_new_integer(pdf, value));
}

fn replaceKeyUnicodeString(
    allocator: std.mem.Allocator,
    pdf: c.qpdf_data,
    object: c.qpdf_oh,
    key: [*:0]const u8,
    value: []const u8,
) !void {
    const sentinel = try allocator.dupeSentinel(u8, value, 0);
    defer allocator.free(sentinel);
    c.qpdf_oh_replace_key(pdf, object, key, c.qpdf_oh_new_unicode_string(pdf, sentinel.ptr));
}

fn configureWidget(
    allocator: std.mem.Allocator,
    pdf: c.qpdf_data,
    annotation: c.qpdf_oh,
    tooltip: []const u8,
) !void {
    replaceKeyName(pdf, annotation, "/H", "/N");
    c.qpdf_oh_replace_key(pdf, annotation, "/Q", c.qpdf_oh_new_integer(pdf, 0));
    const border = c.qpdf_oh_new_dictionary(pdf);
    c.qpdf_oh_replace_key(pdf, border, "/W", c.qpdf_oh_new_real_from_double(pdf, 0, 2));
    replaceKeyName(pdf, border, "/S", "/S");
    c.qpdf_oh_replace_key(pdf, annotation, "/BS", border);
    const appearance = c.qpdf_oh_new_dictionary(pdf);
    const background = c.qpdf_oh_new_array(pdf);
    inline for (.{ 1.0, 1.0, 1.0 }) |component|
        c.qpdf_oh_append_item(pdf, background, c.qpdf_oh_new_real_from_double(pdf, component, 2));
    c.qpdf_oh_replace_key(pdf, appearance, "/BG", background);
    c.qpdf_oh_replace_key(pdf, annotation, "/MK", appearance);
    try replaceKeyUnicodeString(allocator, pdf, annotation, "/TU", tooltip);
}

fn newRectangle(pdf: c.qpdf_data, rect: [4]f64) c.qpdf_oh {
    const array = c.qpdf_oh_new_array(pdf);
    for (rect) |value| c.qpdf_oh_append_item(pdf, array, c.qpdf_oh_new_real_from_double(pdf, value, 4));
    return array;
}

fn appendPageAnnotation(pdf: c.qpdf_data, page: c.qpdf_oh, annotation: c.qpdf_oh) void {
    var annotations = c.qpdf_oh_get_key(pdf, page, "/Annots");
    if (c.qpdf_oh_is_array(pdf, annotations) == 0) {
        annotations = c.qpdf_oh_new_array(pdf);
        c.qpdf_oh_replace_key(pdf, page, "/Annots", annotations);
    }
    c.qpdf_oh_append_item(pdf, annotations, annotation);
}

fn addButtonAppearance(
    allocator: std.mem.Allocator,
    pdf: c.qpdf_data,
    annotation: c.qpdf_oh,
    rect: [4]f64,
    active_state: [:0]const u8,
    radio: bool,
) !void {
    const width = rect[2] - rect[0];
    const height = rect[3] - rect[1];
    const size = @min(width, height);
    const x = (width - size) / 2;
    const y = (height - size) / 2;
    const off_data = try allocator.dupe(u8, "q Q");
    defer allocator.free(off_data);
    const on_data = if (radio)
        try std.fmt.allocPrint(
            allocator,
            "q 0.05 0.45 0.5 rg {d:.3} {d:.3} {d:.3} {d:.3} re f Q",
            .{
                x + size * 0.36, y + size * 0.36,
                size * 0.28,     size * 0.28,
            },
        )
    else
        try std.fmt.allocPrint(
            allocator,
            "q 0.05 0.45 0.5 RG 1.5 w {d:.3} {d:.3} m {d:.3} {d:.3} l {d:.3} {d:.3} l S Q",
            .{
                x + size * 0.2,
                y + size * 0.48,
                x + size * 0.42,
                y + size * 0.24,
                x + size * 0.8,
                y + size * 0.76,
            },
        );
    defer allocator.free(on_data);
    const off = c.qpdf_oh_new_stream(pdf);
    configureAppearanceStream(pdf, off, width, height, off_data);
    const on = c.qpdf_oh_new_stream(pdf);
    configureAppearanceStream(pdf, on, width, height, on_data);
    const states = c.qpdf_oh_new_dictionary(pdf);
    c.qpdf_oh_replace_key(pdf, states, "/Off", off);
    c.qpdf_oh_replace_key(pdf, states, active_state.ptr, on);
    const normal = c.qpdf_oh_new_dictionary(pdf);
    c.qpdf_oh_replace_key(pdf, normal, "/N", states);
    c.qpdf_oh_replace_key(pdf, annotation, "/AP", normal);
}

fn addTextAppearance(
    allocator: std.mem.Allocator,
    pdf: c.qpdf_data,
    annotation: c.qpdf_oh,
    rect: [4]f64,
    value: []const u8,
    dropdown: bool,
) !void {
    const width = rect[2] - rect[0];
    const height = rect[3] - rect[1];
    var escaped: std.ArrayList(u8) = .empty;
    defer escaped.deinit(allocator);
    var lines: std.ArrayList([]const u8) = .empty;
    defer lines.deinit(allocator);
    var start: usize = 0;
    for (value, 0..) |byte, index| if (byte == '\n') {
        try lines.append(allocator, value[start..index]);
        start = index + 1;
    };
    try lines.append(allocator, value[start..]);

    for (lines.items, 0..) |line, index| {
        if (index != 0) try escaped.appendSlice(allocator, " T* ");
        try escaped.append(allocator, '(');
        for (line) |byte| {
            if (byte == '\\' or byte == '(' or byte == ')') try escaped.append(allocator, '\\');
            if (byte >= 0x20 and byte <= 0x7e) {
                try escaped.append(allocator, byte);
            } else {
                try escaped.append(allocator, '?');
            }
        }
        try escaped.appendSlice(allocator, ") Tj");
    }
    const baseline = @max(5, height - 11);
    const base_data = try std.fmt.allocPrint(
        allocator,
        "q 0.1 0.2 0.25 rg BT /Helv 9 Tf 11 TL 1 0 0 1 5 {d:.3} Tm {s} ET Q",
        .{ baseline, escaped.items },
    );
    const data = if (dropdown) combine: {
        const arrow = try std.fmt.allocPrint(
            allocator,
            "q 0.35 0.48 0.55 RG 1.25 w {d:.3} {d:.3} m {d:.3} {d:.3} l {d:.3} {d:.3} l S Q",
            .{
                width - 13,
                height / 2 + 2,
                width - 9,
                height / 2 - 2,
                width - 5,
                height / 2 + 2,
            },
        );
        defer allocator.free(arrow);
        const combined = try std.mem.concat(allocator, u8, &.{ base_data, " ", arrow });
        allocator.free(base_data);
        break :combine combined;
    } else base_data;
    defer allocator.free(data);
    const stream = c.qpdf_oh_new_stream(pdf);
    configureAppearanceStream(pdf, stream, width, height, data);
    const dict = c.qpdf_oh_get_dict(pdf, stream);
    const resources = c.qpdf_oh_new_dictionary(pdf);
    const fonts = c.qpdf_oh_new_dictionary(pdf);
    const helvetica = c.qpdf_oh_new_dictionary(pdf);
    replaceKeyName(pdf, helvetica, "/Type", "/Font");
    replaceKeyName(pdf, helvetica, "/Subtype", "/Type1");
    replaceKeyName(pdf, helvetica, "/BaseFont", "/Helvetica");
    replaceKeyName(pdf, helvetica, "/Encoding", "/WinAnsiEncoding");
    c.qpdf_oh_replace_key(pdf, fonts, "/Helv", helvetica);
    c.qpdf_oh_replace_key(pdf, resources, "/Font", fonts);
    c.qpdf_oh_replace_key(pdf, dict, "/Resources", resources);
    const appearance = c.qpdf_oh_new_dictionary(pdf);
    c.qpdf_oh_replace_key(pdf, appearance, "/N", stream);
    c.qpdf_oh_replace_key(pdf, annotation, "/AP", appearance);
}

fn configureAppearanceStream(pdf: c.qpdf_data, stream: c.qpdf_oh, width: f64, height: f64, data: []const u8) void {
    const dict = c.qpdf_oh_get_dict(pdf, stream);
    replaceKeyName(pdf, dict, "/Type", "/XObject");
    replaceKeyName(pdf, dict, "/Subtype", "/Form");
    c.qpdf_oh_replace_key(pdf, dict, "/BBox", newRectangle(pdf, .{ 0, 0, width, height }));
    c.qpdf_oh_replace_stream_data(
        pdf,
        stream,
        @ptrCast(data.ptr),
        data.len,
        c.qpdf_oh_new_null(pdf),
        c.qpdf_oh_new_null(pdf),
    );
}

fn cloneArray(pdf: c.qpdf_data, source: c.qpdf_oh) c.qpdf_oh {
    const copy = c.qpdf_oh_new_array(pdf);
    const count = c.qpdf_oh_get_array_n_items(pdf, source);
    for (0..@intCast(count)) |index|
        c.qpdf_oh_append_item(pdf, copy, c.qpdf_oh_get_array_item(pdf, source, @intCast(index)));
    return copy;
}

fn reportWarnings(pdf: c.qpdf_data, warnings: ?*Warnings) void {
    while (c.qpdf_more_warnings(pdf) != 0) {
        const warning = c.qpdf_next_warning(pdf);
        const message = c.qpdf_get_error_full_text(pdf, warning);
        if (warnings) |output| {
            output.count += 1;
            if (output.count == 1 and message != null) {
                const text = std.mem.span(message);
                output.first_len = @min(text.len, output.first.len);
                output.first_truncated = text.len > output.first.len;
                for (text[0..output.first_len], 0..) |byte, index|
                    output.first[index] = if (byte >= 0x20 and byte <= 0x7e) byte else '?';
            }
        }
        if (message != null) std.log.warn("zhtml2pdf: PDF metadata warning: {s}", .{std.mem.span(message)});
    }
}
