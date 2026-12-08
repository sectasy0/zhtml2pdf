const std = @import("std");
const builtin = @import("builtin");

pub const std_options: std.Options = .{ .logFn = log, .log_level = .debug };
var logged_errors: std.atomic.Value(usize) = .init(0);
var log_lock: std.atomic.Value(bool) = .init(false);
var verbose_output = false;
var warning_buffer: [4096]u8 = undefined;
var warning_length: usize = 0;
var warning_repeats: usize = 0;

pub fn main(init: std.process.Init.Minimal) void {
    @disableInstrumentation();
    var argument_buffer: [8192]u8 = undefined;
    var arguments = std.heap.FixedBufferAllocator.init(&argument_buffer);
    const args = init.args.toSlice(arguments.allocator()) catch @panic("Cannot read test arguments");
    var verbose = false;
    for (args[1..]) |arg| {
        if (std.mem.eql(u8, arg, "--verbose")) {
            verbose = true;
        } else if (std.mem.startsWith(u8, arg, "--seed=")) {
            std.testing.random_seed = std.fmt.parseUnsigned(u32, arg["--seed=".len..], 0) catch @panic("Invalid test seed");
        } else {
            std.debug.print("[FAIL] runner: unknown argument {s}\n", .{arg});
            std.process.exit(1);
        }
    }
    verbose_output = verbose;

    var passed: usize = 0;
    var failed: usize = 0;
    var skipped: usize = 0;
    for (builtin.test_functions, 0..) |test_fn, index| {
        std.testing.allocator_instance = .init(std.heap.page_allocator, .{
            .canary = 0xc3a701ba,
            .check_write_after_free = true,
        });
        std.testing.io_instance = .init(std.testing.allocator, .{
            .argv0 = .init(init.args),
            .environ = init.environ,
        });
        std.testing.environ = init.environ;
        std.testing.log_level = if (verbose) .debug else .warn;
        logged_errors.store(0, .release);
        std.debug.print("[RUN] {d}/{d} {s}\n", .{ index + 1, builtin.test_functions.len, test_fn.name });

        var outcome: enum { pass, fail, skip } = .pass;
        test_fn.func() catch |err| {
            if (err == error.SkipZigTest) {
                outcome = .skip;
            } else {
                outcome = .fail;
                std.debug.print("[FAIL] {s}: {t}\n", .{ test_fn.name, err });
                if (@errorReturnTrace()) |trace| std.debug.dumpErrorReturnTrace(trace);
            }
        };
        std.testing.io_instance.deinit();
        const leaks = std.testing.allocator_instance.deinit();
        flushWarnings();
        if (leaks != 0) {
            outcome = .fail;
            std.debug.print("[FAIL] {s}: {d} leaked allocations\n", .{ test_fn.name, leaks });
        }
        const errors = logged_errors.load(.acquire);
        if (errors != 0) {
            outcome = .fail;
            std.debug.print("[FAIL] {s}: {d} logged errors\n", .{ test_fn.name, errors });
        }
        switch (outcome) {
            .pass => {
                passed += 1;
                std.debug.print("[PASS] {s}\n", .{test_fn.name});
            },
            .skip => {
                skipped += 1;
                std.debug.print("[SKIP] {s}\n", .{test_fn.name});
            },
            .fail => failed += 1,
        }
    }
    const suite = if (builtin.test_functions.len == 0) "tests" else std.mem.sliceTo(builtin.test_functions[0].name, '.');
    std.debug.print("[SUMMARY] {s}: passed={d} failed={d} skipped={d} total={d}\n", .{
        suite, passed, failed, skipped, builtin.test_functions.len,
    });
    if (failed != 0) std.process.exit(1);
}

fn log(comptime level: std.log.Level, comptime scope: @EnumLiteral(), comptime format: []const u8, args: anytype) void {
    @disableInstrumentation();
    if (level == .err) _ = logged_errors.fetchAdd(1, .monotonic);
    if (@backingInt(level) > @backingInt(std.testing.log_level)) return;
    const tag = switch (level) {
        .err => "FAIL",
        .warn => "WARN",
        .info, .debug => "INFO",
    };
    while (log_lock.swap(true, .acquire)) std.atomic.spinLoopHint();
    defer log_lock.store(false, .release);
    if (level == .warn and !verbose_output) {
        var buffer: [4096]u8 = undefined;
        const message = std.fmt.bufPrint(&buffer, "[" ++ tag ++ "] " ++ @tagName(scope) ++ ": " ++ format, args) catch {
            flushWarningsLocked();
            std.debug.print("[" ++ tag ++ "] " ++ @tagName(scope) ++ ": " ++ format ++ "\n", args);
            return;
        };
        if (warning_length != 0 and std.mem.eql(u8, warning_buffer[0..warning_length], message)) {
            warning_repeats += 1;
            return;
        }
        flushWarningsLocked();
        @memcpy(warning_buffer[0..message.len], message);
        warning_length = message.len;
        std.debug.print("{s}\n", .{message});
    } else {
        flushWarningsLocked();
        std.debug.print("[" ++ tag ++ "] " ++ @tagName(scope) ++ ": " ++ format ++ "\n", args);
    }
}

fn flushWarnings() void {
    while (log_lock.swap(true, .acquire)) std.atomic.spinLoopHint();
    defer log_lock.store(false, .release);
    flushWarningsLocked();
}

fn flushWarningsLocked() void {
    if (warning_repeats != 0) {
        std.debug.print("{s} (repeated {d} additional times)\n", .{ warning_buffer[0..warning_length], warning_repeats });
    }
    warning_length = 0;
    warning_repeats = 0;
}
