const std = @import("std");
const c = @import("c");
const PdfWriteOptions = @import("stencil.zig").PdfWriteOptions;
const Conformance = @import("stencil.zig").Conformance;
const srgb_profile = @embedFile("srgb.icc");

pub fn setProducer(allocator: std.mem.Allocator, input: []const u8) ![]u8 {
    return finalize(allocator, input, .{});
}

pub fn finalize(allocator: std.mem.Allocator, input: []const u8, options: PdfWriteOptions) ![]u8 {
    try options.features.validate(options.version);
    var pdf: c.qpdf_data = c.qpdf_init();
    if (pdf == null) return error.PdfMetadataInitializationFailed;
    defer c.qpdf_cleanup(&pdf);
    c.qpdf_silence_errors(pdf);
    c.qpdf_set_suppress_warnings(pdf, 1);
    defer reportWarnings(pdf);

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
        try addFigureAlternatives(pdf, options.image_alternatives);
    }
    if (needsPdfA(options.features.conformance)) {
        try addPdfAConformance(allocator, pdf);
    }
    if (options.features.conformance != .none) {
        try addConformanceXmp(allocator, pdf, info, options.features.conformance);
    }

    _ = c.qpdf_init_write_memory(pdf);
    try checkError(pdf);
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
            c.qpdf_force_pdf_version(pdf, "1.7");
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

fn addFigureAlternatives(pdf: c.qpdf_data, alternatives: []const []const u8) !void {
    var index: usize = 0;
    const root = c.qpdf_get_root(pdf);
    try visitStructure(pdf, c.qpdf_oh_get_key(pdf, root, "/StructTreeRoot"), alternatives, &index);
    if (index != alternatives.len) {
        std.log.err("PDF/UA mapped {d} of {d} image alternatives", .{ index, alternatives.len });
        return error.PdfUaAlternativeMismatch;
    }
}

fn visitStructure(pdf: c.qpdf_data, object: c.qpdf_oh, alternatives: []const []const u8, index: *usize) !void {
    if (c.qpdf_oh_is_array(pdf, object) != 0) {
        const count = c.qpdf_oh_get_array_n_items(pdf, object);
        for (0..@intCast(count)) |item|
            try visitStructure(pdf, c.qpdf_oh_get_array_item(pdf, object, @intCast(item)), alternatives, index);
        return;
    }
    if (c.qpdf_oh_is_dictionary(pdf, object) == 0) return;
    const role = c.qpdf_oh_get_key(pdf, object, "/S");
    const is_figure = c.qpdf_oh_is_name(pdf, role) != 0 and
        std.mem.eql(u8, std.mem.span(c.qpdf_oh_get_name(pdf, role)), "/Figure");
    const kids = c.qpdf_oh_get_key(pdf, object, "/K");
    if (is_figure and c.qpdf_oh_is_integer(pdf, kids) != 0) {
        if (index.* >= alternatives.len) return error.PdfUaAlternativeMismatch;
        const alternative = try std.heap.page_allocator.dupeSentinel(u8, alternatives[index.*], 0);
        defer std.heap.page_allocator.free(alternative);
        c.qpdf_oh_replace_key(pdf, object, "/Alt", c.qpdf_oh_new_unicode_string(pdf, alternative.ptr));
        try checkError(pdf);
        index.* += 1;
        return;
    }
    try visitStructure(pdf, kids, alternatives, index);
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

fn addConformanceXmp(allocator: std.mem.Allocator, pdf: c.qpdf_data, info: c.qpdf_oh, conformance: Conformance) !void {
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
        " xmlns:pdfaid=\"http://www.aiim.org/pdfa/ns/id/\" xmlns:pdfuaid=\"http://www.aiim.org/pdfua/ns/id/\" " ++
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
    }
    if (creation_date) |value| try appendXmpDate(&xml, allocator, "CreateDate", value);
    if (modification_date) |value| try appendXmpDate(&xml, allocator, "ModifyDate", value);
    if (needsPdfA(conformance))
        try xml.appendSlice(allocator, "<pdfaid:part>2</pdfaid:part><pdfaid:conformance>B</pdfaid:conformance>");
    if (needsPdfUa(conformance))
        try xml.appendSlice(allocator, "<pdfuaid:part>1</pdfuaid:part>");
    try xml.appendSlice(allocator, "</rdf:Description></rdf:RDF></x:xmpmeta><?xpacket end=\"w\"?>");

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

fn reportWarnings(pdf: c.qpdf_data) void {
    while (c.qpdf_more_warnings(pdf) != 0) {
        const warning = c.qpdf_next_warning(pdf);
        const message = c.qpdf_get_error_full_text(pdf, warning);
        if (message != null) std.log.warn("zhtml2pdf: PDF metadata warning: {s}", .{std.mem.span(message)});
    }
}
