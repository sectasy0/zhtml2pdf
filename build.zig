const std = @import("std");

const native_packages = [_][]const u8{ "libxml-2.0", "pangocairo", "pangoft2", "cairo", "libqpdf", "librsvg-2.0", "gtk+-3.0", "fontconfig" };

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const enable_webkit = b.option(bool, "webkit", "Include the legacy WebKit comparison C API (not for production)") orelse false;
    const test_verbose = b.option(bool, "test-verbose", "Show detailed test progress and renderer diagnostics") orelse false;
    const test_runner: std.Build.Step.Compile.TestRunner = .{ .path = b.path("tests/test_runner.zig"), .mode = .simple };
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
            .root_source_file = b.path("tests/base64.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{
                .name = "source",
                .module = b.createModule(.{ .root_source_file = b.path("src/base64.zig"), .target = target, .optimize = optimize }),
            }},
        }),
    });
    const run_tests = b.addRunArtifact(tests);
    const io_tests = b.addTest(.{
        .test_runner = test_runner,
        .root_module = b.createModule(.{
            .root_source_file = b.path("tests/file_io.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{
                .name = "source",
                .module = b.createModule(.{ .root_source_file = b.path("src/file_io.zig"), .target = target, .optimize = optimize }),
            }},
        }),
    });
    const run_io_tests = b.addRunArtifact(io_tests);
    const temporary_tests = b.addTest(.{
        .test_runner = test_runner,
        .root_module = b.createModule(.{
            .root_source_file = b.path("tests/temporary.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{
                .name = "source",
                .module = b.createModule(.{ .root_source_file = b.path("src/temporary.zig"), .target = target, .optimize = optimize }),
            }},
        }),
    });
    const run_temporary_tests = b.addRunArtifact(temporary_tests);
    const css_syntax_tests = b.addTest(.{
        .test_runner = test_runner,
        .root_module = b.createModule(.{
            .root_source_file = b.path("tests/css_syntax.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{
                .name = "source",
                .module = b.createModule(.{ .root_source_file = b.path("src/loom/css_syntax.zig"), .target = target, .optimize = optimize }),
            }},
        }),
    });
    const run_css_syntax_tests = b.addRunArtifact(css_syntax_tests);
    const media_tests = b.addTest(.{
        .test_runner = test_runner,
        .root_module = b.createModule(.{
            .root_source_file = b.path("tests/media.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{
                .name = "source",
                .module = b.createModule(.{ .root_source_file = b.path("src/loom/media.zig"), .target = target, .optimize = optimize }),
            }},
        }),
    });
    const run_media_tests = b.addRunArtifact(media_tests);
    for ([_]*std.Build.Step.Run{ run_tests, run_io_tests, run_temporary_tests, run_css_syntax_tests, run_media_tests }) |run| {
        run.stdio = .inherit;
        if (test_verbose) run.addArg("--verbose");
    }
    run_io_tests.step.dependOn(&run_tests.step);
    run_temporary_tests.step.dependOn(&run_io_tests.step);
    run_css_syntax_tests.step.dependOn(&run_temporary_tests.step);
    run_media_tests.step.dependOn(&run_css_syntax_tests.step);

    const test_step = b.step("test", "Run unit tests");
    test_step.dependOn(&run_tests.step);
    test_step.dependOn(&run_io_tests.step);
    test_step.dependOn(&run_temporary_tests.step);
    test_step.dependOn(&run_css_syntax_tests.step);
    test_step.dependOn(&run_media_tests.step);
    if (target.result.os.tag == .windows) {
        const empty_c = b.addWriteFiles().add("empty_c.zig", "");
        const sentinel_test_module = b.createModule(.{
            .root_source_file = b.path("tests/sentinel.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{
                .name = "source",
                .module = b.createModule(.{
                    .root_source_file = b.path("src/sentinel.zig"),
                    .target = target,
                    .optimize = optimize,
                    .imports = &.{.{ .name = "c", .module = b.createModule(.{ .root_source_file = empty_c }) }},
                }),
            }},
        });
        const sentinel_test = b.addTest(.{ .root_module = sentinel_test_module });
        const run_sentinel_test = b.addRunArtifact(sentinel_test);
        run_sentinel_test.stdio = .inherit;
        test_step.dependOn(&run_sentinel_test.step);

        const environment_module = b.createModule(.{
            .target = target,
            .optimize = optimize,
            .link_libc = true,
        });
        environment_module.addCSourceFile(.{
            .file = b.path("tests/appcontainer_environment.c"),
            .flags = &.{"-std=c11"},
        });
        for ([_][]const u8{ "userenv", "advapi32", "psapi" }) |library|
            environment_module.linkSystemLibrary(library, .{ .use_pkg_config = .no });
        const environment_test = b.addExecutable(.{ .name = "appcontainer-environment-test", .root_module = environment_module });
        const run_environment_test = b.addRunArtifact(environment_test);
        run_environment_test.stdio = .inherit;
        test_step.dependOn(&run_environment_test.step);
    }

    const native_cflags = if (target.result.os.tag == .windows) pkgConfigCflags(b, &native_packages) else null;
    const webkit_cflags = if (target.result.os.tag == .windows) pkgConfigCflags(b, &.{webkit_package}) else null;
    const native_bindings = b.addTranslateC(.{
        .root_source_file = b.path("src/native.h"),
        .target = target,
        .optimize = optimize,
    });
    configureTranslation(native_bindings, native_cflags, &native_packages);
    const image_test_module = b.createModule(.{
        .root_source_file = b.path("tests/images.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .imports = &.{.{
            .name = "source",
            .module = b.createModule(.{
                .root_source_file = b.path("src/images.zig"),
                .target = target,
                .optimize = optimize,
                .link_libc = true,
                .imports = &.{.{ .name = "c", .module = native_bindings.createModule() }},
            }),
        }},
    });
    for (native_packages) |package| {
        image_test_module.linkSystemLibrary(package, .{ .use_pkg_config = .yes });
    }
    const image_tests = b.addTest(.{ .test_runner = test_runner, .root_module = image_test_module });
    const run_image_tests = b.addRunArtifact(image_tests);
    run_image_tests.stdio = .inherit;
    if (test_verbose) run_image_tests.addArg("--verbose");
    run_image_tests.step.dependOn(&run_media_tests.step);
    test_step.dependOn(&run_image_tests.step);
    const worker_module = b.createModule(.{
        .root_source_file = b.path("src/worker.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .imports = &.{.{ .name = "c", .module = native_bindings.createModule() }},
    });
    for (native_packages) |package| {
        worker_module.linkSystemLibrary(package, .{ .use_pkg_config = .yes });
    }
    const worker = b.addExecutable(.{ .name = "zhtml2pdf", .root_module = worker_module });
    addNativeCompatibilitySource(b, worker_module, target);
    b.installArtifact(worker);
    b.step("zhtml2pdf", "Build and install the browser-free isolated native renderer")
        .dependOn(&b.addInstallArtifact(worker, .{}).step);
    const embedded_worker_files = b.addWriteFiles();
    _ = embedded_worker_files.addCopyFile(
        worker.getEmittedBin(),
        if (target.result.os.tag == .windows) "zhtml2pdf.exe" else "zhtml2pdf",
    );
    const embedded_worker_source = embedded_worker_files.add(
        "embedded_worker.zig",
        if (target.result.os.tag == .windows)
            "pub const bytes = @embedFile(\"zhtml2pdf.exe\");\n"
        else
            "pub const bytes = @embedFile(\"zhtml2pdf\");\n",
    );

    const production_modules = rendererModules(b, target, optimize, sanitize_thread, enable_webkit, webkit_package, native_cflags, webkit_cflags);
    const lib_module = production_modules.api;
    lib_module.addAnonymousImport("embedded_worker", .{
        .root_source_file = embedded_worker_source,
        .target = target,
        .optimize = optimize,
    });
    const library = b.addLibrary(.{
        .name = "zhtml2pdf",
        .root_module = lib_module,
        .linkage = .dynamic,
    });
    library.step.dependOn(&embedded_worker_files.step);
    b.installArtifact(library);
    b.installFile("zhtml2pdf.h", "include/zhtml2pdf.h");
    const prism_module = b.createModule(.{
        .root_source_file = b.path("src/prism.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .sanitize_thread = sanitize_thread,
        .imports = &.{.{ .name = "c", .module = native_bindings.createModule() }},
    });
    for (native_packages) |package| {
        prism_module.linkSystemLibrary(package, .{ .use_pkg_config = .yes });
    }
    const prism = b.addExecutable(.{ .name = "zhtml2pdf-prism", .root_module = prism_module });
    addNativeCompatibilitySource(b, prism_module, target);
    prism.rdynamic = sanitize_thread;
    if (tsan_library_path) |path| {
        prism_module.addLibraryPath(.{ .cwd_relative = path });
        prism_module.addRPath(.{ .cwd_relative = path });
        inline for (.{ "glib-2.0", "gobject-2.0", "gio-2.0", "gmodule-2.0", "fontconfig", "pango-1.0", "pangocairo-1.0", "pangoft2-1.0", "harfbuzz" }) |package|
            prism_module.linkSystemLibrary(package, .{ .use_pkg_config = .no, .needed = true });
    }
    b.step("prism", "Build Prism, an explicitly UNSANDBOXED worker for native memory/race instrumentation")
        .dependOn(&b.addInstallArtifact(prism, .{}).step);

    // Comparison tests opt in independently of the installed production library.
    const comparison_modules = rendererModules(b, target, optimize, sanitize_thread, true, webkit_package, native_cflags, webkit_cflags);
    comparison_modules.api.addAnonymousImport("embedded_worker", .{
        .root_source_file = embedded_worker_source,
        .target = target,
        .optimize = optimize,
    });
    const integration_module = b.createModule(.{
        .root_source_file = b.path("tests/integration.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .sanitize_thread = sanitize_thread,
        .imports = &.{
            .{ .name = "zhtml2pdf", .module = comparison_modules.api },
            .{ .name = "c", .module = comparison_modules.c },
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
    integration_tests.step.dependOn(&embedded_worker_files.step);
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
    if (target.result.os.tag == .linux or target.result.os.tag == .macos)
        b.installArtifact(probe);
    run_integration_tests.step.dependOn(&b.addInstallArtifact(probe, .{}).step);
    run_integration_tests.stdio = .inherit;

    const integration_step = b.step(
        "integration-test",
        "Run the WebKitGTK HTML-to-PDF integration test (runtime requires native host libraries)",
    );
    if (target.result.os.tag == .linux) {
        integration_step.dependOn(&run_integration_tests.step);
    } else {
        integration_step.dependOn(&integration_tests.step);
    }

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
    if (target.result.os.tag == .linux) valgrind_step.dependOn(&valgrind.step);
    const memory_tests = b.addTest(.{ .test_runner = test_runner, .root_module = integration_module, .filters = &.{"production worker"} });
    const memory_check = b.addSystemCommand(&.{
        "valgrind", "--error-exitcode=99", "--leak-check=full", "--show-leak-kinds=definite",
    });
    memory_check.addArtifactArg(memory_tests);
    if (test_verbose) memory_check.addArg("--verbose");
    memory_check.step.dependOn(b.getInstallStep());
    memory_check.step.dependOn(&b.addInstallArtifact(probe, .{}).step);
    const production_valgrind_step = b.step("production-valgrind", "Check all supervised API memory paths, including deadlines and cancellation");
    if (target.result.os.tag == .linux) production_valgrind_step.dependOn(&memory_check.step);
}

fn rendererModules(
    b: *std.Build,
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.OptimizeMode,
    sanitize_thread: bool,
    webkit: bool,
    webkit_package: []const u8,
    native_cflags: ?PkgConfigCflags,
    webkit_cflags: ?PkgConfigCflags,
) struct { api: *std.Build.Module, c: *std.Build.Module } {
    const bindings = b.addTranslateC(.{
        .root_source_file = b.path(if (webkit) "src/c.h" else "src/native.h"),
        .target = target,
        .optimize = optimize,
    });
    const c_module = bindings.createModule();
    const options = b.addOptions();
    options.addOption(bool, "webkit", webkit);
    const api = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .sanitize_thread = sanitize_thread,
        .imports = &.{.{ .name = "c", .module = c_module }},
    });
    api.addOptions("build_options", options);
    addNativeCompatibilitySource(b, api, target);
    configureTranslation(bindings, native_cflags, &native_packages);
    for (native_packages) |package| {
        api.linkSystemLibrary(package, .{ .use_pkg_config = .yes });
    }
    if (webkit) {
        configureTranslation(bindings, webkit_cflags, &.{webkit_package});
        api.linkSystemLibrary(webkit_package, .{ .use_pkg_config = .yes });
    }
    return .{ .api = api, .c = c_module };
}

const PkgConfigCflags = struct {
    args: []const []const u8,
    failure: ?*std.Build.Step = null,
};

fn pkgConfigCflags(b: *std.Build, packages: []const []const u8) PkgConfigCflags {
    const exe = std.zig.PkgConfig.exe(&b.graph.environ_map);
    const argv = b.graph.arena.alloc([]const u8, packages.len + 2) catch @panic("OOM");
    argv[0] = exe;
    argv[1] = "--cflags";
    @memcpy(argv[2..], packages);
    const result = b.runFallible(argv, .{ .stderr_behavior = .ignore });
    const output = switch (result) {
        .success => |stdout| stdout,
        else => {
            const check = b.addSystemCommand(argv);
            const failure = b.addFail("pkg-config failed while configuring translate-c; retry the build");
            failure.step.dependOn(&check.step);
            return .{ .args = &.{}, .failure = &failure.step };
        },
    };
    const parsed = std.zig.PkgConfig.parse(b.graph.arena, output) catch
        @panic("invalid pkg-config cflags output");
    return .{ .args = parsed.cflags };
}

fn configureTranslation(bindings: *std.Build.Step.TranslateC, cflags: ?PkgConfigCflags, packages: []const []const u8) void {
    if (cflags) |flags| {
        // translate-c must not receive the COFF import libraries from pkg-config.
        bindings.addCFlags(flags.args);
        if (flags.failure) |failure| bindings.step.dependOn(failure);
    } else {
        for (packages) |package| bindings.linkSystemLibrary(package, .{ .use_pkg_config = .yes });
    }
}

fn addNativeCompatibilitySource(b: *std.Build, module: *std.Build.Module, target: std.Build.ResolvedTarget) void {
    if (target.result.os.tag == .linux) return;
    const generated = b.addWriteFiles();
    const source = generated.add(
        "native_compat.c",
        "#define ZHTML2PDF_COMPAT_IMPLEMENTATION 1\n#include \"native.h\"\n",
    );
    module.addIncludePath(b.path("src"));
    module.addCSourceFile(.{
        .file = source,
        .flags = &.{"-std=c11"},
    });
    if (target.result.os.tag == .windows) {
        module.addCSourceFile(.{
            .file = b.path("src/appcontainer.c"),
            .flags = &.{ "-std=c11", "-D_WIN32_WINNT=0x0A00" },
        });
        module.linkSystemLibrary("userenv", .{ .use_pkg_config = .no });
        module.linkSystemLibrary("advapi32", .{ .use_pkg_config = .no });
        module.linkSystemLibrary("psapi", .{ .use_pkg_config = .no });
    }
}
