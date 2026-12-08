const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const test_verbose = b.option(bool, "test-verbose", "Show detailed test progress and renderer diagnostics") orelse false;
    const test_runner: std.Build.Step.Compile.TestRunner = .{ .path = b.path("src/test_runner.zig"), .mode = .simple };
    const sanitize_thread = b.option(
        bool,
        "sanitize-thread",
        "Enable ThreadSanitizer for the Zig core",
    ) orelse false;
    const tsan_library_path = b.option([]const u8, "tsan-library-path", "Instrumented native library directory for TSan executables");
    if (tsan_library_path != null and !sanitize_thread)
        @panic("tsan-library-path requires sanitize-thread=true");
    const webkit_package = b.option(
        []const u8,
        "webkit-package",
        "pkg-config package for WebKitGTK (webkit2gtk-4.0 or webkit2gtk-4.1)",
    ) orelse "webkit2gtk-4.0";

    const tests = b.addTest(.{
        .test_runner = test_runner,
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/base64.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    const run_tests = b.addRunArtifact(tests);
    const io_tests = b.addTest(.{
        .test_runner = test_runner,
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/file_io.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    const run_io_tests = b.addRunArtifact(io_tests);
    const temporary_tests = b.addTest(.{
        .test_runner = test_runner,
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/temporary.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    const run_temporary_tests = b.addRunArtifact(temporary_tests);
    for ([_]*std.Build.Step.Run{ run_tests, run_io_tests, run_temporary_tests }) |run| {
        run.stdio = .inherit;
        if (test_verbose) run.addArg("--verbose");
    }
    run_io_tests.step.dependOn(&run_tests.step);
    run_temporary_tests.step.dependOn(&run_io_tests.step);

    const test_step = b.step("test", "Run unit tests");
    test_step.dependOn(&run_tests.step);
    test_step.dependOn(&run_io_tests.step);
    test_step.dependOn(&run_temporary_tests.step);

    if (target.result.os.tag == .macos or target.result.os.tag == .windows) {
        const unsupported = "WebKitGTK builds are not available on this platform. Run 'zig build' and 'zig build integration-test' on Linux.";
        b.getInstallStep().dependOn(&b.addFail(unsupported).step);
        b.step("integration-test", "Requires WebKitGTK on Linux")
            .dependOn(&b.addFail(unsupported).step);
        return;
    }

    const c_bindings = b.addTranslateC(.{
        .root_source_file = b.path("src/c.h"),
        .target = target,
        .optimize = optimize,
    });
    c_bindings.linkSystemLibrary(webkit_package, .{
        .use_pkg_config = .yes,
    });
    c_bindings.linkSystemLibrary("libxml-2.0", .{ .use_pkg_config = .yes });
    c_bindings.linkSystemLibrary("pangocairo", .{ .use_pkg_config = .yes });
    c_bindings.linkSystemLibrary("cairo", .{ .use_pkg_config = .yes });
    c_bindings.linkSystemLibrary("libqpdf", .{ .use_pkg_config = .yes });
    c_bindings.linkSystemLibrary("librsvg-2.0", .{ .use_pkg_config = .yes });

    const c_module = c_bindings.createModule();
    const lib_module = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .sanitize_thread = sanitize_thread,
        .imports = &.{
            .{ .name = "c", .module = c_module },
        },
    });
    lib_module.linkSystemLibrary(webkit_package, .{
        .use_pkg_config = .yes,
    });
    lib_module.linkSystemLibrary("libxml-2.0", .{ .use_pkg_config = .yes });
    lib_module.linkSystemLibrary("pangocairo", .{ .use_pkg_config = .yes });
    lib_module.linkSystemLibrary("cairo", .{ .use_pkg_config = .yes });
    lib_module.linkSystemLibrary("libqpdf", .{ .use_pkg_config = .yes });
    lib_module.linkSystemLibrary("librsvg-2.0", .{ .use_pkg_config = .yes });

    const library = b.addLibrary(.{
        .name = "zhtml2pdf",
        .root_module = lib_module,
        .linkage = .dynamic,
    });
    b.installArtifact(library);
    b.installFile("zhtml2pdf.h", "include/zhtml2pdf.h");

    const native_bindings = b.addTranslateC(.{
        .root_source_file = b.path("src/native.h"),
        .target = target,
        .optimize = optimize,
    });
    inline for (.{ "libxml-2.0", "pangocairo", "cairo", "libqpdf", "librsvg-2.0", "gtk+-3.0", "fontconfig" }) |package| {
        native_bindings.linkSystemLibrary(package, .{ .use_pkg_config = .yes });
    }
    const worker_module = b.createModule(.{
        .root_source_file = b.path("src/worker.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .imports = &.{.{ .name = "c", .module = native_bindings.createModule() }},
    });
    inline for (.{ "libxml-2.0", "pangocairo", "cairo", "libqpdf", "librsvg-2.0", "gtk+-3.0", "fontconfig" }) |package| {
        worker_module.linkSystemLibrary(package, .{ .use_pkg_config = .yes });
    }
    const worker = b.addExecutable(.{ .name = "zhtml2pdf", .root_module = worker_module });
    b.installArtifact(worker);
    b.step("zhtml2pdf", "Build and install the browser-free isolated native renderer")
        .dependOn(&b.addInstallArtifact(worker, .{}).step);
    const prism_module = b.createModule(.{
        .root_source_file = b.path("src/prism.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .sanitize_thread = sanitize_thread,
        .imports = &.{.{ .name = "c", .module = native_bindings.createModule() }},
    });
    inline for (.{ "libxml-2.0", "pangocairo", "cairo", "libqpdf", "librsvg-2.0", "gtk+-3.0", "fontconfig" }) |package| {
        prism_module.linkSystemLibrary(package, .{ .use_pkg_config = .yes });
    }
    const prism = b.addExecutable(.{ .name = "zhtml2pdf-prism", .root_module = prism_module });
    prism.rdynamic = sanitize_thread;
    if (tsan_library_path) |path| {
        prism_module.addLibraryPath(.{ .cwd_relative = path });
        prism_module.addRPath(.{ .cwd_relative = path });
        inline for (.{ "glib-2.0", "gobject-2.0", "gio-2.0", "gmodule-2.0", "fontconfig", "pango-1.0", "pangocairo-1.0", "pangoft2-1.0", "harfbuzz" }) |package|
            prism_module.linkSystemLibrary(package, .{ .use_pkg_config = .no, .needed = true });
    }
    b.step("prism", "Build Prism, an explicitly UNSANDBOXED worker for native memory/race instrumentation")
        .dependOn(&b.addInstallArtifact(prism, .{}).step);

    const integration_module = b.createModule(.{
        .root_source_file = b.path("tests/integration.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .sanitize_thread = sanitize_thread,
        .imports = &.{
            .{ .name = "zhtml2pdf", .module = lib_module },
            .{ .name = "c", .module = c_module },
        },
    });
    integration_module.linkSystemLibrary(webkit_package, .{
        .use_pkg_config = .yes,
    });
    integration_module.addIncludePath(b.path("."));
    integration_module.addCSourceFile(.{
        .file = b.path("tests/options.c"),
        .flags = &.{ "-std=c11", "-Wall", "-Wextra", "-Werror" },
    });
    const integration_tests = b.addTest(.{
        .test_runner = test_runner,
        .root_module = integration_module,
        .filters = if (b.option([]const u8, "integration-test-filter", "Run only integration tests whose names contain this text")) |filter| &.{filter} else &.{},
    });
    integration_tests.rdynamic = sanitize_thread;
    if (tsan_library_path) |path| {
        integration_module.addLibraryPath(.{ .cwd_relative = path });
        integration_module.addRPath(.{ .cwd_relative = path });
        inline for (.{ "glib-2.0", "gobject-2.0", "gio-2.0", "gmodule-2.0", "fontconfig", "pango-1.0", "pangocairo-1.0", "pangoft2-1.0", "harfbuzz" }) |package|
            integration_module.linkSystemLibrary(package, .{ .use_pkg_config = .no, .needed = true });
    }
    const run_integration_tests = b.addRunArtifact(integration_tests);
    if (test_verbose) run_integration_tests.addArg("--verbose");
    run_integration_tests.step.dependOn(b.getInstallStep());
    const probe_bindings = native_bindings.createModule();
    const sentinel_module = b.createModule(.{
        .root_source_file = b.path("src/sentinel.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .imports = &.{.{ .name = "c", .module = probe_bindings }},
    });
    const probe_module = b.createModule(.{
        .root_source_file = b.path("tests/security_probe.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .imports = &.{
            .{ .name = "c", .module = probe_bindings },
            .{ .name = "sentinel", .module = sentinel_module },
        },
    });
    const probe = b.addExecutable(.{ .name = "zhtml2pdf-security-probe", .root_module = probe_module });
    run_integration_tests.step.dependOn(&b.addInstallArtifact(probe, .{}).step);
    run_integration_tests.stdio = .inherit;

    const integration_step = b.step(
        "integration-test",
        "Run the WebKitGTK HTML-to-PDF integration test",
    );
    integration_step.dependOn(&run_integration_tests.step);

    const valgrind = b.addSystemCommand(&.{
        "valgrind",
        "--error-exitcode=99",
        "--leak-check=full",
        "--show-leak-kinds=definite",
    });
    valgrind.addArtifactArg(integration_tests);
    if (test_verbose) valgrind.addArg("--verbose");
    valgrind.step.dependOn(b.getInstallStep());
    valgrind.step.dependOn(&b.addInstallArtifact(probe, .{}).step);
    const valgrind_step = b.step(
        "integration-valgrind",
        "Run WebKitGTK integration tests under Valgrind",
    );
    valgrind_step.dependOn(&valgrind.step);
    const memory_tests = b.addTest(.{ .test_runner = test_runner, .root_module = integration_module, .filters = &.{"production worker"} });
    const memory_check = b.addSystemCommand(&.{
        "valgrind", "--error-exitcode=99", "--leak-check=full", "--show-leak-kinds=definite",
    });
    memory_check.addArtifactArg(memory_tests);
    if (test_verbose) memory_check.addArg("--verbose");
    memory_check.step.dependOn(b.getInstallStep());
    memory_check.step.dependOn(&b.addInstallArtifact(probe, .{}).step);
    b.step("production-valgrind", "Check all supervised API memory paths, including deadlines and cancellation")
        .dependOn(&memory_check.step);
}
