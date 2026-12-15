const std = @import("std");
const c = @import("c");
const stencil = @import("stencil.zig");
const file_io = @import("file_io.zig");
const local_stylesheets = @import("loom/local_stylesheets.zig");
const base64 = @import("base64.zig");

pub const Status = enum(c_int) {
    ok = 0,
    invalid_request = 1,
    busy = 2,
    timeout = 3,
    cancelled = 4,
    sandbox_unavailable = 5,
    resource_limit = 6,
    unsupported = 7,
    render_failed = 8,
    worker_failed = 9,
    internal_error = 10,
    _,
};

pub const Policy = extern struct {
    struct_size: usize = @sizeOf(Policy),
    abi_version: c_uint = 1,
    timeout_ms: c_uint = 60_000,
    max_memory_bytes: usize = 2 * 1024 * 1024 * 1024,
    max_output_bytes: usize = 64 * 1024 * 1024,
    max_nodes: usize = 100_000,
    max_depth: usize = 128,
    max_pages: usize = 1000,
    strict_css: c_uint = 0,
    strict_fonts: c_uint = 0,
    require_sandbox: c_uint = 1,
    worker_path: ?[*:0]const u8 = null,

    pub fn validate(self: Policy) !void {
        if (self.struct_size != @sizeOf(Policy) or self.abi_version != 1 or
            self.timeout_ms == 0 or self.timeout_ms > 3_600_000 or
            self.max_memory_bytes < 64 * 1024 * 1024 or self.max_memory_bytes > 8 * 1024 * 1024 * 1024 or
            self.max_output_bytes < 1024 or self.max_output_bytes > 256 * 1024 * 1024 or
            self.max_nodes == 0 or self.max_nodes > 1_000_000 or self.max_depth == 0 or self.max_depth > 256 or
            self.max_pages == 0 or self.max_pages > 10_000 or self.strict_css > 1 or self.strict_fonts > 1 or self.require_sandbox != 1)
            return error.InvalidRendererOptions;
    }
};

pub const Result = struct {
    status: Status = .internal_error,
    pdf: []u8 = &.{},
    message: [:0]u8,
    duration_ms: u64 = 0,
    peak_rss_bytes: usize = 0,

    fn setMessage(self: *Result, message: []const u8) !void {
        const copy = try std.heap.page_allocator.dupeSentinel(u8, message, 0);
        std.heap.page_allocator.free(self.message);
        self.message = copy;
    }

    pub fn deinit(self: *Result) void {
        const allocator = std.heap.page_allocator;
        if (self.pdf.len != 0) allocator.free(self.pdf);
        allocator.free(self.message);
        allocator.destroy(self);
    }
};

pub const Wire = struct {
    html: []const u8,
    stylesheets: []const Stylesheet = &.{},
    resources: []const WireResource = &.{},
    options: std.json.Value,
    features: std.json.Value,
    policy: std.json.Value,
};

pub const Stylesheet = struct {
    name: []const u8,
    css: []const u8,
};

pub const Resource = struct {
    name: []const u8,
    media_type: []const u8,
    bytes: []const u8,
};

pub const WireResource = struct {
    name: []const u8,
    media_type: []const u8,
    base64: []const u8,
};

fn validMimeToken(value: []const u8) bool {
    if (value.len == 0) return false;
    for (value) |byte| {
        if (!(std.ascii.isAlphanumeric(byte) or std.mem.indexOfScalar(u8, "!#$%&'*+-.^_`|~", byte) != null))
            return false;
    }
    return true;
}

pub fn validMediaType(media_type: []const u8) bool {
    if (media_type.len == 0 or media_type.len > 1024 or std.mem.indexOfScalar(u8, media_type, 0) != null) return false;
    const slash = std.mem.indexOfScalar(u8, media_type, '/') orelse return false;
    return slash != 0 and slash + 1 < media_type.len and
        std.mem.indexOfScalarPos(u8, media_type, slash + 1, '/') == null and
        validMimeToken(media_type[0..slash]) and validMimeToken(media_type[slash + 1 ..]);
}

pub fn isImageMediaType(media_type: []const u8) bool {
    return std.ascii.startsWithIgnoreCase(media_type, "image/");
}

pub fn isFontMediaType(media_type: []const u8) bool {
    return std.ascii.startsWithIgnoreCase(media_type, "font/") or
        std.ascii.startsWithIgnoreCase(media_type, "application/font-") or
        std.ascii.eqlIgnoreCase(media_type, "application/vnd.ms-fontobject");
}

pub fn validateResources(allocator: std.mem.Allocator, resources: []const Resource, options: stencil.Options) !void {
    if (resources.len > 256) return error.InvalidRendererOptions;
    var image_bytes: usize = 0;
    var font_bytes: usize = 0;
    var font_count: usize = 0;
    var total_bytes: usize = 0;
    for (resources, 0..) |resource, index| {
        if (resource.name.len == 0 or resource.name.len > 4096 or
            !std.unicode.utf8ValidateSlice(resource.name) or
            std.mem.indexOfScalar(u8, resource.name, 0) != null or
            !validMediaType(resource.media_type))
            return error.InvalidRendererOptions;
        const canonical = (try local_stylesheets.resolve(allocator, "", resource.name)) orelse return error.InvalidRendererOptions;
        defer allocator.free(canonical);
        if (!std.mem.eql(u8, canonical, resource.name)) return error.InvalidRendererOptions;
        for (resources[0..index]) |earlier| {
            if (std.mem.eql(u8, earlier.name, resource.name)) return error.InvalidRendererOptions;
        }
        total_bytes = std.math.add(usize, total_bytes, resource.bytes.len) catch return error.ResourceLimit;
        if (total_bytes > 96 * 1024 * 1024) return error.ResourceLimit;
        if (isImageMediaType(resource.media_type)) {
            if (resource.bytes.len == 0 or resource.bytes.len >= options.max_image_bytes)
                return error.ResourceLimit;
            image_bytes = std.math.add(usize, image_bytes, resource.bytes.len) catch return error.ResourceLimit;
            if (image_bytes > options.max_total_image_bytes) return error.ResourceLimit;
        } else if (isFontMediaType(resource.media_type)) {
            if (resource.bytes.len == 0 or resource.bytes.len > 16 * 1024 * 1024)
                return error.ResourceLimit;
            font_bytes = std.math.add(usize, font_bytes, resource.bytes.len) catch return error.ResourceLimit;
            font_count += 1;
            if (font_bytes > 64 * 1024 * 1024 or font_count > 32) return error.ResourceLimit;
        }
    }
}

pub fn decode(comptime T: type, allocator: std.mem.Allocator, value: std.json.Value) !T {
    if (value != .object) return error.InvalidRendererOptions;
    var result: T = .{};
    inline for (@typeInfo(T).@"struct".field_names, @typeInfo(T).@"struct".field_types) |name, Field| {
        if (value.object.get(name)) |item| {
            if (Field == ?[*:0]const u8) {
                @field(result, name) = switch (item) {
                    .null => null,
                    .string => |text| (try allocator.dupeSentinel(u8, text, 0)).ptr,
                    else => return error.InvalidRendererOptions,
                };
            } else {
                const parsed = try std.json.parseFromValue(Field, allocator, item, .{});
                @field(result, name) = parsed.value;
                parsed.deinit();
            }
        }
    }
    return result;
}

pub const Job = struct {
    directory: [:0]u8,
    allocator: std.mem.Allocator,

    pub fn init(allocator: std.mem.Allocator) !Job {
        const template = try allocator.dupeSentinel(u8, "/tmp/zhtml2pdf-job-XXXXXX", 0);
        errdefer allocator.free(template);
        if (c.mkdtemp(template.ptr) == null) return error.TemporaryDirectoryFailed;
        return .{ .directory = template, .allocator = allocator };
    }

    pub fn path(self: Job, name: []const u8) ![:0]u8 {
        return std.fmt.allocPrintSentinel(self.allocator, "{s}/{s}", .{ self.directory, name }, 0);
    }

    pub fn deinit(self: Job) void {
        var threaded = std.Io.Threaded.init(std.mem.Allocator.failing, .{});
        defer threaded.deinit();
        std.Io.Dir.cwd().deleteTree(threaded.io(), self.directory) catch |err|
            std.log.err("zhtml2pdf: job cleanup failed: {s}", .{@errorName(err)});
        self.allocator.free(self.directory);
    }
};

pub const Report = struct { status: Status, message: []const u8 };
var active: std.atomic.Value(usize) = .init(0);
const max_workers = 4;
var submitted: std.atomic.Value(u64) = .init(0);
var completed: std.atomic.Value(u64) = .init(0);
var failures: std.atomic.Value(u64) = .init(0);
var timeouts: std.atomic.Value(u64) = .init(0);
var rejected: std.atomic.Value(u64) = .init(0);

pub const Stats = extern struct {
    active_workers: usize,
    capacity: usize,
    submitted: u64,
    completed: u64,
    failures: u64,
    timeouts: u64,
    rejected_busy: u64,
};

pub fn stats() Stats {
    return .{
        .active_workers = active.load(.acquire),
        .capacity = max_workers,
        .submitted = submitted.load(.acquire),
        .completed = completed.load(.acquire),
        .failures = failures.load(.acquire),
        .timeouts = timeouts.load(.acquire),
        .rejected_busy = rejected.load(.acquire),
    };
}

fn terminateWorker(pidfd: c_long) !void {
    if (c.syscall(c.SYS_pidfd_send_signal, pidfd, @as(c_int, c.SIGKILL), @as(?*anyopaque, null), @as(c_uint, 0)) != 0 and c.__errno_location()[0] != c.ESRCH)
        return error.WorkerTerminationFailed;
}

pub fn render(html: []const u8, stylesheets: []const Stylesheet, resources: []const Resource, options: stencil.Options, features: stencil.PdfFeatures, policy: Policy, cancel: ?*const std.atomic.Value(bool)) !*Result {
    const allocator = std.heap.page_allocator;
    try options.validate();
    try features.validate(options.pdf_version);
    try policy.validate();
    if (html.len == 0 or html.len >= options.max_input_bytes or !std.unicode.utf8ValidateSlice(html)) return error.InvalidRendererOptions;
    if (stylesheets.len > 256) return error.InvalidRendererOptions;
    var css_bytes: usize = 0;
    for (stylesheets, 0..) |sheet, i| {
        if (sheet.name.len == 0 or sheet.name.len > 4096 or sheet.css.len > 16 * 1024 * 1024 or
            !std.unicode.utf8ValidateSlice(sheet.name) or !std.unicode.utf8ValidateSlice(sheet.css) or
            std.mem.indexOfScalar(u8, sheet.name, 0) != null or std.mem.indexOfScalar(u8, sheet.css, 0) != null)
            return error.InvalidRendererOptions;
        css_bytes = std.math.add(usize, css_bytes, sheet.css.len) catch return error.InvalidRendererOptions;
        if (css_bytes > 16 * 1024 * 1024) return error.InvalidRendererOptions;
        const canonical = (try local_stylesheets.resolve(allocator, "", sheet.name)) orelse return error.InvalidRendererOptions;
        defer allocator.free(canonical);
        if (!std.mem.eql(u8, canonical, sheet.name)) return error.InvalidRendererOptions;
        for (stylesheets[0..i]) |earlier| if (std.mem.eql(u8, earlier.name, sheet.name)) return error.InvalidRendererOptions;
    }
    try validateResources(allocator, resources, options);
    inline for (@typeInfo(stencil.Options).@"struct".field_names, @typeInfo(stencil.Options).@"struct".field_types) |name, Field| {
        if (Field == ?[*:0]const u8) {
            if (@field(options, name)) |text| {
                if (std.mem.span(text).len > options.max_input_bytes) return error.InvalidRendererOptions;
            }
        }
    }
    const result = try allocator.create(Result);
    errdefer allocator.destroy(result);
    result.* = .{ .message = try allocator.dupeSentinel(u8, "worker not started", 0) };
    errdefer allocator.free(result.message);
    errdefer if (result.pdf.len != 0) allocator.free(result.pdf);
    _ = submitted.fetchAdd(1, .acq_rel);
    var current = active.load(.acquire);
    while (true) {
        if (current >= max_workers) {
            _ = rejected.fetchAdd(1, .acq_rel);
            result.status = .busy;
            try result.setMessage("worker capacity exhausted; retry through a bounded application queue");
            return result;
        }
        if (active.cmpxchgWeak(current, current + 1, .acq_rel, .acquire)) |observed| {
            current = observed;
        } else break;
    }
    defer _ = active.fetchSub(1, .acq_rel);
    var returned = false;
    defer {
        _ = completed.fetchAdd(1, .acq_rel);
        if (!returned or result.status != .ok) _ = failures.fetchAdd(1, .acq_rel);
        if (returned and result.status == .timeout) _ = timeouts.fetchAdd(1, .acq_rel);
    }
    const job = try Job.init(allocator);
    defer job.deinit();
    const request_path = try job.path("request.json");
    defer allocator.free(request_path);
    const wire_resources = try allocator.alloc(WireResource, resources.len);
    defer allocator.free(wire_resources);
    var encoded_resources: usize = 0;
    defer for (wire_resources[0..encoded_resources]) |resource| allocator.free(resource.base64);
    for (resources, 0..) |resource, index| {
        const encoded = try allocator.alloc(u8, base64.encodedLen(resource.bytes.len));
        wire_resources[index] = .{
            .name = resource.name,
            .media_type = resource.media_type,
            .base64 = base64.encode(resource.bytes, encoded),
        };
        encoded_resources += 1;
    }
    const request = try std.json.Stringify.valueAlloc(allocator, .{ .html = html, .stylesheets = stylesheets, .resources = wire_resources, .options = options, .features = features, .policy = policy }, .{});
    defer allocator.free(request);
    if (request.len > 192 * 1024 * 1024) return error.ResourceLimit;
    try file_io.writeFileAbsolute(request_path, request);
    var threaded = std.Io.Threaded.init(allocator, .{});
    defer threaded.deinit();
    const io = threaded.io();
    var environment = std.process.Environ.Map.init(allocator);
    defer environment.deinit();
    try environment.put("LANG", "C.UTF-8");
    try environment.put("HOME", job.directory);
    try environment.put("TMPDIR", job.directory);
    const worker = if (policy.worker_path) |path| std.mem.span(path) else "zhtml2pdf";
    var child = std.process.spawn(io, .{
        .argv = &.{ worker, job.directory },
        .expand_arg0 = .expand,
        .environ_map = &environment,
        .stdin = .ignore,
        .stdout = .ignore,
        .stderr = .ignore,
        .request_resource_usage_statistics = true,
    }) catch |err| {
        result.status = .worker_failed;
        try result.setMessage(@errorName(err));
        returned = true;
        return result;
    };
    defer child.kill(io);
    const pidfd = c.syscall(c.SYS_pidfd_open, child.id.?, @as(c_uint, 0));
    if (pidfd < 0) return error.ProcessSupervisionUnavailable;
    defer _ = c.close(@intCast(pidfd));
    var term: ?std.process.Child.Term = null;
    var wait_error: ?anyerror = null;
    var finished: std.atomic.Value(bool) = .init(false);
    var termination_failed = false;
    const Waiter = struct {
        fn run(process: *std.process.Child, context: std.Io, outcome: *?std.process.Child.Term, err: *?anyerror, done: *std.atomic.Value(bool)) void {
            outcome.* = process.wait(context) catch |failure| {
                err.* = failure;
                done.store(true, .release);
                return;
            };
            done.store(true, .release);
        }
    };
    const start = std.Io.Clock.awake.now(io);
    const waiter = try std.Thread.spawn(.{}, Waiter.run, .{ &child, io, &term, &wait_error, &finished });
    while (!finished.load(.acquire)) {
        const elapsed = start.durationTo(std.Io.Clock.awake.now(io)).toMilliseconds();
        if (elapsed >= policy.timeout_ms or (if (cancel) |flag| flag.load(.acquire) else false)) {
            result.status = if (elapsed >= policy.timeout_ms) .timeout else .cancelled;
            // The wait thread owns reaping; signal only this owned child.
            terminateWorker(pidfd) catch {
                termination_failed = true;
            };
            break;
        }
        std.Io.sleep(io, .fromMilliseconds(2), .awake) catch |err| {
            terminateWorker(pidfd) catch {
                termination_failed = true;
            };
            waiter.join();
            if (termination_failed) return error.WorkerTerminationFailed;
            return err;
        };
    }
    waiter.join();
    if (termination_failed) return error.WorkerTerminationFailed;
    result.duration_ms = @intCast(@max(0, start.durationTo(std.Io.Clock.awake.now(io)).toMilliseconds()));
    result.peak_rss_bytes = child.resource_usage_statistics.getMaxRss() orelse 0;
    if (result.status == .timeout or result.status == .cancelled) {
        try result.setMessage(@tagName(result.status));
        returned = true;
        return result;
    }
    if (wait_error) |err| return err;
    const report_path = try job.path("report.json");
    defer allocator.free(report_path);
    const raw_report = file_io.readFileAlloc(allocator, report_path, 64 * 1024) catch |err| {
        result.status = switch (term.?) {
            .signal => |signal| switch (signal) {
                .KILL, .XCPU, .XFSZ => .resource_limit,
                else => .worker_failed,
            },
            else => .worker_failed,
        };
        try result.setMessage(@errorName(err));
        returned = true;
        return result;
    };
    defer allocator.free(raw_report);
    const parsed = try std.json.parseFromSlice(Report, allocator, raw_report, .{});
    defer parsed.deinit();
    result.status = parsed.value.status;
    try result.setMessage(parsed.value.message);
    if (result.status == .ok) {
        if (!term.?.success()) return error.WorkerFailed;
        const pdf_path = try job.path("output.pdf");
        defer allocator.free(pdf_path);
        result.pdf = try file_io.readFileAlloc(allocator, pdf_path, policy.max_output_bytes + 1);
        if (!std.mem.startsWith(u8, result.pdf, "%PDF-")) return error.InvalidPdfContent;
    }
    returned = true;
    return result;
}
