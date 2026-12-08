const std = @import("std");
const c = @import("c");
const PdfWriteOptions = @import("stencil.zig").PdfWriteOptions;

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
        .auto => {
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

fn reportWarnings(pdf: c.qpdf_data) void {
    while (c.qpdf_more_warnings(pdf) != 0) {
        const warning = c.qpdf_next_warning(pdf);
        const message = c.qpdf_get_error_full_text(pdf, warning);
        if (message != null) std.log.warn("zhtml2pdf: PDF metadata warning: {s}", .{std.mem.span(message)});
    }
}
