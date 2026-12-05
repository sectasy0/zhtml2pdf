const std = @import("std");
const base64 = @import("base64.zig");
pub const file_io = @import("file_io.zig");
const temporary = @import("temporary.zig");
const c = @import("c");

const default_conversion_timeout_ms: u32 = 60_000;

const Context = extern struct {
    operation: ?*c.WebKitPrintOperation,
    finished: *std.atomic.Value(bool),
    timed_out: *bool,
    failed: bool,
    print_started: bool,
    cancellation_epoch: u64,
    initial_uri: [*:0]const u8,
};

const Conversion = struct {
    input: [*:0]const u8,
    settings_ini: ?[*:0]const u8,
    css_override: ?[*:0]const u8,
};

var initialized_directly: std.atomic.Value(bool) = .init(false);
var initialized_thread: std.atomic.Value(std.Thread.Id) = .init(0);
var initialized_count: usize = 0;
var loop_thread: ?std.Thread = null;
var background_loop_ready: std.atomic.Value(bool) = .init(false);
var background_loop_stop: std.atomic.Value(bool) = .init(false);
var conversion_lock: std.atomic.Value(bool) = .init(false);
var result_reserved: std.atomic.Value(bool) = .init(false);
var pdf_content: ?[]u8 = null;
var cancellation_epoch: std.atomic.Value(u64) = .init(0);
var active_conversion: std.atomic.Value(bool) = .init(false);
var conversion_timeout_ms: std.atomic.Value(u32) = .init(default_conversion_timeout_ms);

pub export fn init_zhtml2pdf() callconv(.c) void {
    lockConversion();
    defer unlockConversion();
    if (initialized_directly.load(.acquire)) {
        initialized_count += 1;
        return;
    }
    if (c.gtk_init_check(null, null) == 0) {
        std.log.err("zhtml2pdf: GTK initialization failed", .{});
        initialized_directly.store(false, .release);
        return;
    }
    initialized_directly.store(true, .release);
    initialized_thread.store(std.Thread.getCurrentId(), .release);
    initialized_count = 1;
}

pub export fn deinit_zhtml2pdf() callconv(.c) void {
    zhtml2pdf_base64_content_free();
    lockConversion();
    defer unlockConversion();
    if (initialized_count == 0) {
        std.log.warn("zhtml2pdf: deinit called without a matching init", .{});
        return;
    }
    initialized_count -= 1;
    if (initialized_count == 0) {
        initialized_directly.store(false, .release);
        initialized_thread.store(0, .release);
    }
}

pub export fn init_loop_zhtml2pdf() callconv(.c) void {
    lockConversion();
    defer unlockConversion();
    if (loop_thread != null) return;

    background_loop_stop.store(false, .release);
    loop_thread = std.Thread.spawn(.{}, eventLoop, .{}) catch |err| {
        std.log.err("zhtml2pdf: unable to create event loop thread: {s}", .{@errorName(err)});
        return;
    };

    while (!background_loop_ready.load(.acquire)) {
        std.Thread.yield() catch {};
    }
}

pub export fn deinit_loop_zhtml2pdf() callconv(.c) void {
    zhtml2pdf_base64_content_free();
    lockConversion();
    defer unlockConversion();

    background_loop_stop.store(true, .release);
    c.g_main_context_wakeup(c.g_main_context_default());
    if (loop_thread) |*thread| {
        thread.join();
    }

    loop_thread = null;
}

pub export fn zhtml2pdf(
    input: ?[*:0]const u8,
    settings_ini: ?[*:0]const u8,
    css_override: ?[*:0]const u8,
) callconv(.c) void {
    if (input == null) {
        std.log.err("zhtml2pdf: input cannot be null", .{});
        return;
    }
    if (!temporary.isSupportedUri(std.mem.span(input.?))) {
        std.log.warn("zhtml2pdf: unsupported input URI scheme", .{});
        return;
    }

    lockConversion();
    active_conversion.store(true, .release);
    const conversion_epoch = cancellation_epoch.load(.acquire);
    var keep_lock = false;
    defer {
        active_conversion.store(false, .release);
        if (!keep_lock) unlockConversion();
    }

    var conversion = Conversion{
        .input = input.?,
        .settings_ini = settings_ini,
        .css_override = css_override,
    };

    const direct_init = initialized_directly.load(.acquire) and
        initialized_thread.load(.acquire) == std.Thread.getCurrentId();
    if (!direct_init and c.g_main_context_default() != null) {
        var threaded = std.Io.Threaded.init(std.mem.Allocator.failing, .{});
        defer threaded.deinit();
        var mutex: std.Io.Mutex = .init;
        var condition: std.Io.Condition = .init;
        var finished = false;

        var request = ScheduledConversion{
            .conversion = conversion,
            .io = threaded.io(),
            .mutex = &mutex,
            .condition = &condition,
            .finished = &finished,
            .converted = false,
            .cancellation_epoch = conversion_epoch,
        };
        if (c.g_idle_add_full(c.G_PRIORITY_DEFAULT, scheduledConversion, &request, null) == 0) {
            std.log.err("zhtml2pdf: unable to schedule conversion", .{});
            return;
        }

        mutex.lockUncancelable(request.io);
        while (!finished) condition.waitUncancelable(request.io, &mutex);
        mutex.unlock(request.io);
        keep_lock = request.converted;
        return;
    }

    keep_lock = convert(&conversion, conversion_epoch);
}

pub export fn zhtml2pdf_cancel() callconv(.c) void {
    _ = cancellation_epoch.fetchAdd(1, .acq_rel);
    c.g_main_context_wakeup(c.g_main_context_default());
}

pub export fn zhtml2pdf_is_converting() callconv(.c) c.gboolean {
    return if (active_conversion.load(.acquire)) 1 else 0;
}

pub export fn zhtml2pdf_set_timeout_ms(timeout_ms: u32) callconv(.c) void {
    conversion_timeout_ms.store(@max(1, @min(timeout_ms, 3_600_000)), .release);
}

pub export fn zhtml2pdf_base64_content() callconv(.c) ?[*]u8 {
    if (!result_reserved.load(.acquire)) return null;
    return if (pdf_content) |content| content.ptr else null;
}

pub export fn zhtml2pdf_base64_content_size() callconv(.c) c_int {
    if (!result_reserved.load(.acquire)) return 0;
    if (pdf_content) |content| {
        if (content.len > std.math.maxInt(c_int)) return 0;
        return @intCast(content.len);
    }
    return 0;
}

pub export fn zhtml2pdf_base64_content_free() callconv(.c) void {
    if (result_reserved.swap(false, .acq_rel)) {
        clearPdfContent();
        unlockConversion();
    } else clearPdfContent();
}

fn clearPdfContent() void {
    if (pdf_content) |content| {
        std.heap.page_allocator.free(content);
        pdf_content = null;
    }
}

fn eventLoop() void {
    _ = c.gtk_init_check(null, null);
    background_loop_ready.store(true, .release);
    while (!background_loop_stop.load(.acquire)) {
        _ = c.g_main_context_iteration(null, 1);
    }
    background_loop_ready.store(false, .release);
}

const ScheduledConversion = struct {
    conversion: Conversion,
    io: std.Io,
    mutex: *std.Io.Mutex,
    condition: *std.Io.Condition,
    finished: *bool,
    converted: bool,
    cancellation_epoch: u64,
};

fn scheduledConversion(user_data: ?*anyopaque) callconv(.c) c.gboolean {
    const request: *ScheduledConversion = @ptrCast(@alignCast(user_data));
    request.converted = convert(&request.conversion, request.cancellation_epoch);

    request.mutex.lockUncancelable(request.io);
    request.finished.* = true;
    request.condition.signal(request.io);
    request.mutex.unlock(request.io);
    return c.G_SOURCE_REMOVE;
}

fn convert(params: *const Conversion, conversion_epoch: u64) bool {
    if (isCancelled(conversion_epoch)) return false;

    clearPdfContent();
    const output = temporary.TemporaryPdf.init(std.heap.page_allocator) catch |err| {
        std.log.err("zhtml2pdf: unable to create temporary PDF: {s}", .{@errorName(err)});
        return false;
    };
    defer output.cleanup();

    const settings = c.gtk_print_settings_new() orelse {
        std.log.err("zhtml2pdf: unable to create print settings", .{});
        return false;
    };
    defer c.g_object_unref(settings);

    c.gtk_print_settings_set_printer(settings, "Print to File");
    c.gtk_print_settings_set(settings, c.GTK_PRINT_SETTINGS_OUTPUT_FILE_FORMAT, "pdf");
    c.gtk_print_settings_set_quality(settings, c.GTK_PRINT_QUALITY_HIGH);
    c.gtk_print_settings_set_resolution(settings, 320);
    c.gtk_print_settings_set_page_set(settings, c.GTK_PAGE_SET_ALL);
    c.gtk_print_settings_set_orientation(settings, c.GTK_PAGE_ORIENTATION_PORTRAIT);
    c.gtk_print_settings_set_paper_width(settings, 500, c.GTK_UNIT_MM);

    const page_setup = c.gtk_page_setup_new() orelse {
        std.log.err("zhtml2pdf: unable to create page setup", .{});
        return false;
    };
    defer c.g_object_unref(page_setup);
    c.gtk_page_setup_set_orientation(page_setup, c.GTK_PAGE_ORIENTATION_PORTRAIT);

    if (params.settings_ini) |settings_ini| {
        const key_file = c.g_key_file_new() orelse {
            std.log.err("zhtml2pdf: unable to create settings key file", .{});
            return false;
        };
        defer c.g_key_file_free(key_file);

        var error_ptr: ?*c.GError = null;
        if (c.g_key_file_load_from_data(
            key_file,
            settings_ini,
            std.math.maxInt(c.gsize),
            c.G_KEY_FILE_NONE,
            &error_ptr,
        ) == 0) {
            reportError("invalid print settings", error_ptr);
            return false;
        }
        _ = c.gtk_page_setup_load_key_file(page_setup, key_file, null, &error_ptr);
        if (error_ptr != null) {
            reportError("unable to load page setup", error_ptr);
            return false;
        }
        _ = c.gtk_print_settings_load_key_file(settings, key_file, null, &error_ptr);
        if (error_ptr != null) {
            reportError("unable to load print settings", error_ptr);
            return false;
        }
    }

    c.gtk_print_settings_set(settings, c.GTK_PRINT_SETTINGS_OUTPUT_URI, output.uri.ptr);

    const web_context = c.webkit_web_context_new_ephemeral() orelse {
        std.log.err("zhtml2pdf: unable to create WebKit context", .{});
        return false;
    };
    defer c.g_object_unref(web_context);
    c.webkit_web_context_set_cache_model(web_context, c.WEBKIT_CACHE_MODEL_DOCUMENT_VIEWER);
    const proxy_settings = c.webkit_network_proxy_settings_new("http://127.0.0.1:9", null);
    if (proxy_settings == null) {
        std.log.err("zhtml2pdf: unable to configure network isolation", .{});
        return false;
    }
    defer c.webkit_network_proxy_settings_free(proxy_settings);
    c.webkit_web_context_set_network_proxy_settings(
        web_context,
        c.WEBKIT_NETWORK_PROXY_MODE_CUSTOM,
        proxy_settings,
    );

    const web_view_widget = c.webkit_web_view_new_with_context(web_context) orelse {
        std.log.err("zhtml2pdf: unable to create WebKit view", .{});
        return false;
    };
    const web_view: ?*c.WebKitWebView = @ptrCast(web_view_widget);
    _ = c.g_object_ref_sink(web_view_widget);
    defer c.g_object_unref(web_view_widget);

    const offscreen_window = c.gtk_offscreen_window_new() orelse {
        std.log.err("zhtml2pdf: unable to create offscreen window", .{});
        return false;
    };
    defer {
        c.gtk_widget_destroy(offscreen_window);
    }

    c.gtk_container_add(@ptrCast(offscreen_window), web_view_widget);
    c.gtk_window_set_default_size(@ptrCast(offscreen_window), 1024, 768);
    c.gtk_widget_show_all(offscreen_window);

    const view_settings = c.webkit_web_view_get_settings(web_view);
    c.webkit_settings_set_enable_javascript(view_settings, 0);
    c.webkit_settings_set_enable_page_cache(view_settings, 0);
    c.webkit_settings_set_enable_html5_database(view_settings, 0);
    c.webkit_settings_set_enable_html5_local_storage(view_settings, 0);
    c.webkit_settings_set_enable_offline_web_application_cache(view_settings, 0);
    c.webkit_settings_set_allow_file_access_from_file_urls(view_settings, 0);
    c.webkit_settings_set_allow_universal_access_from_file_urls(view_settings, 0);

    if (params.css_override) |css_override| {
        const manager = c.webkit_web_view_get_user_content_manager(web_view);
        const stylesheet = c.webkit_user_style_sheet_new(
            css_override,
            c.WEBKIT_USER_CONTENT_INJECT_ALL_FRAMES,
            c.WEBKIT_USER_STYLE_LEVEL_USER,
            null,
            null,
        ) orelse {
            std.log.err("zhtml2pdf: unable to create CSS override", .{});
            return false;
        };
        c.webkit_user_content_manager_add_style_sheet(manager, stylesheet);
        c.webkit_user_style_sheet_unref(stylesheet);
    }

    const operation = c.webkit_print_operation_new(web_view) orelse {
        std.log.err("zhtml2pdf: unable to create print operation", .{});
        return false;
    };
    defer c.g_object_unref(operation);
    c.webkit_print_operation_set_print_settings(operation, settings);
    c.webkit_print_operation_set_page_setup(operation, page_setup);

    var finished = std.atomic.Value(bool).init(false);
    var timed_out = false;
    var context = Context{
        .operation = operation,
        .finished = &finished,
        .timed_out = &timed_out,
        .failed = false,
        .print_started = false,
        .cancellation_epoch = conversion_epoch,
        .initial_uri = params.input,
    };
    const print_handler = c.g_signal_connect_data(@ptrCast(operation), "finished", @ptrCast(&printFinished), &context, null, 0);
    const load_changed_handler = c.g_signal_connect_data(@ptrCast(web_view), "load-changed", @ptrCast(&loadChanged), &context, null, 0);
    const load_failed_handler = c.g_signal_connect_data(@ptrCast(web_view), "load-failed", @ptrCast(&loadFailed), &context, null, 0);
    const policy_handler = c.g_signal_connect_data(@ptrCast(web_view), "decide-policy", @ptrCast(&decidePolicy), &context, null, 0);

    const timeout_ms = conversion_timeout_ms.load(.acquire);
    const timeout_id = c.g_timeout_add(timeout_ms, conversionTimeout, &context);
    if (timeout_id == 0) {
        std.log.err("zhtml2pdf: unable to schedule conversion timeout", .{});
        return false;
    }

    if (isCancelled(conversion_epoch)) {
        _ = c.g_source_remove(timeout_id);
        return false;
    }

    c.webkit_web_view_load_uri(web_view, params.input);
    while (!finished.load(.acquire)) {
        if (isCancelled(conversion_epoch)) {
            context.failed = true;
            c.webkit_web_view_stop_loading(web_view);
            std.log.info("zhtml2pdf: conversion cancelled", .{});
            break;
        }
        _ = c.g_main_context_iteration(null, 1);
    }
    if (!timed_out) _ = c.g_source_remove(timeout_id);
    c.g_signal_handler_disconnect(@ptrCast(operation), print_handler);
    c.g_signal_handler_disconnect(@ptrCast(web_view), load_changed_handler);
    c.g_signal_handler_disconnect(@ptrCast(web_view), load_failed_handler);
    c.g_signal_handler_disconnect(@ptrCast(web_view), policy_handler);
    if (context.failed or timed_out) return false;
    return readPdf(output.path);
}

fn loadChanged(_: ?*c.WebKitWebView, load_event: c.WebKitLoadEvent, user_data: ?*anyopaque) callconv(.c) void {
    if (load_event != c.WEBKIT_LOAD_FINISHED) return;
    const context: *Context = @ptrCast(@alignCast(user_data));
    if (context.print_started) return;
    context.print_started = true;
    c.webkit_print_operation_print(context.operation);
}

fn printFinished(_: ?*c.WebKitPrintOperation, user_data: ?*anyopaque) callconv(.c) void {
    const context: *Context = @ptrCast(@alignCast(user_data));
    context.finished.store(true, .release);
}

fn conversionTimeout(user_data: ?*anyopaque) callconv(.c) c.gboolean {
    const context: *Context = @ptrCast(@alignCast(user_data));
    context.failed = true;
    context.timed_out.* = true;
    context.finished.store(true, .release);
    std.log.warn("zhtml2pdf: conversion timed out after {d} ms", .{conversion_timeout_ms.load(.acquire)});
    return c.G_SOURCE_REMOVE;
}

fn loadFailed(
    _: ?*c.WebKitWebView,
    _: c.WebKitLoadEvent,
    uri: ?[*:0]const u8,
    glib_error: ?*c.GError,
    user_data: ?*anyopaque,
) callconv(.c) void {
    if (glib_error) |error_value| {
        std.log.err(
            "zhtml2pdf: unable to load {s}: {s}",
            .{ spanCString(uri), spanCString(error_value.message) },
        );
    } else {
        std.log.err("zhtml2pdf: unable to load {s}", .{spanCString(uri)});
    }

    const context: *Context = @ptrCast(@alignCast(user_data));
    context.failed = true;
    context.finished.store(true, .release);
}

fn decidePolicy(
    _: ?*c.WebKitWebView,
    decision: ?*c.WebKitPolicyDecision,
    decision_type: c.WebKitPolicyDecisionType,
    user_data: ?*anyopaque,
) callconv(.c) c.gboolean {
    const context: *Context = @ptrCast(@alignCast(user_data));
    const uri = switch (decision_type) {
        c.WEBKIT_POLICY_DECISION_TYPE_RESPONSE => blk: {
            const response: *c.WebKitResponsePolicyDecision = @ptrCast(@alignCast(decision));
            const request = c.webkit_response_policy_decision_get_request(response) orelse {
                break :blk null;
            };
            break :blk c.webkit_uri_request_get_uri(request);
        },
        c.WEBKIT_POLICY_DECISION_TYPE_NAVIGATION_ACTION,
        c.WEBKIT_POLICY_DECISION_TYPE_NEW_WINDOW_ACTION,
        => blk: {
            const navigation: *c.WebKitNavigationPolicyDecision = @ptrCast(@alignCast(decision));
            const request = c.webkit_navigation_policy_decision_get_request(navigation) orelse {
                break :blk null;
            };
            break :blk c.webkit_uri_request_get_uri(request);
        },
        else => return 0,
    };

    if (uri == null or !temporary.isAllowedResource(std.mem.span(context.initial_uri), std.mem.span(uri.?))) {
        c.webkit_policy_decision_ignore(decision);
        return 1;
    }
    return 0;
}

fn readPdf(path: []const u8) bool {
    const raw = file_io.readFileAlloc(
        std.heap.page_allocator,
        path,
        1 << 30,
    ) catch |err| {
        std.log.err("zhtml2pdf: unable to read generated PDF: {s}", .{@errorName(err)});
        return false;
    };
    defer std.heap.page_allocator.free(raw);

    const encoded = std.heap.page_allocator.alloc(u8, base64.encodedLen(raw.len)) catch |err| {
        std.log.err("zhtml2pdf: unable to allocate Base64 output: {s}", .{@errorName(err)});
        return false;
    };
    _ = base64.encode(raw, encoded);

    clearPdfContent();
    pdf_content = encoded;
    result_reserved.store(true, .release);
    return true;
}

fn lockConversion() void {
    while (conversion_lock.cmpxchgWeak(false, true, .acquire, .monotonic) != null) {
        std.Thread.yield() catch {};
    }
}

fn isCancelled(expected_epoch: u64) bool {
    return cancellation_epoch.load(.acquire) != expected_epoch;
}

fn unlockConversion() void {
    conversion_lock.store(false, .release);
}

fn reportError(message: [*:0]const u8, error_ptr: ?*c.GError) void {
    defer {
        if (error_ptr) |glib_error| c.g_error_free(glib_error);
    }
    if (error_ptr) |glib_error| {
        std.log.err(
            "zhtml2pdf: {s}: {s}",
            .{ spanCString(message), spanCString(glib_error.message) },
        );
    } else {
        std.log.err("zhtml2pdf: {s}", .{std.mem.span(message)});
    }
}

fn spanCString(value: ?[*:0]const u8) []const u8 {
    return if (value) |text| std.mem.span(text) else "(unknown)";
}
