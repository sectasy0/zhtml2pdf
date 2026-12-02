const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const sanitize_thread = b.option(
        bool,
        "sanitize-thread",
        "Enable ThreadSanitizer for the Zig core",
    ) orelse false;
    const webkit_package = b.option(
        []const u8,
        "webkit-package",
        "pkg-config package for WebKitGTK (webkit2gtk-4.0 or webkit2gtk-4.1)",
    ) orelse "webkit2gtk-4.0";

    const tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/base64.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    const run_tests = b.addRunArtifact(tests);
    const io_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/file_io.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    const run_io_tests = b.addRunArtifact(io_tests);
    const temporary_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/temporary.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    const run_temporary_tests = b.addRunArtifact(temporary_tests);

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

    const lib_module = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .sanitize_thread = sanitize_thread,
        .imports = &.{
            .{ .name = "c", .module = c_bindings.createModule() },
        },
    });
    lib_module.linkSystemLibrary(webkit_package, .{
        .use_pkg_config = .yes,
    });

    const library = b.addLibrary(.{
        .name = "zhtml2pdf",
        .root_module = lib_module,
        .linkage = .dynamic,
    });
    b.installArtifact(library);
    b.installFile("zhtml2pdf.h", "include/zhtml2pdf.h");

    const integration_module = b.createModule(.{
        .root_source_file = b.path("tests/integration.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .imports = &.{
            .{ .name = "zhtml2pdf", .module = lib_module },
            .{ .name = "file_io", .module = b.createModule(.{
                .root_source_file = b.path("src/file_io.zig"),
                .target = target,
                .optimize = optimize,
            }) },
        },
    });
    integration_module.linkSystemLibrary(webkit_package, .{
        .use_pkg_config = .yes,
    });
    const integration_tests = b.addTest(.{
        .root_module = integration_module,
    });
    const run_integration_tests = b.addRunArtifact(integration_tests);

    const integration_step = b.step(
        "integration-test",
        "Run the WebKitGTK HTML-to-PDF integration test",
    );
    integration_step.dependOn(&run_integration_tests.step);

    const valgrind = b.addSystemCommand(&.{
        "xvfb-run",
        "-a",
        "valgrind",
        "--error-exitcode=99",
        "--leak-check=full",
        "--show-leak-kinds=definite",
    });
    valgrind.addArtifactArg(integration_tests);
    const valgrind_step = b.step(
        "integration-valgrind",
        "Run WebKitGTK integration tests under Valgrind",
    );
    valgrind_step.dependOn(&valgrind.step);
}
