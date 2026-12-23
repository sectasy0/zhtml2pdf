import contextlib
import gzip
import io
import json
import pathlib
import tempfile
import types
import unittest
import shutil
import subprocess
import sys
from unittest import mock

import production_quality as quality
import reporting
import validate_conformance


class VisualRegressionTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = pathlib.Path(temporary.name)
        previews = self.root / "tests/previews/native"
        previews.mkdir(parents=True)
        (previews / "preview-test.pdf").write_bytes(b"%PDF-")
        baseline = self.root / "tests/baselines"
        baseline.mkdir(parents=True)
        self.header = b"P6\n1000 1\n255\n"
        self.pixels = bytes(3000)
        (baseline / "preview-test-1.ppm.gz").write_bytes(gzip.compress(self.header + self.pixels))
        (baseline / "manifest.json").write_text(json.dumps({
            "environment": {}, "documents": {"preview-test.pdf": 1},
        }))
        self.args = types.SimpleNamespace(update=False, channel_tolerance=2, max_changed_fraction=.001, json=False, mode="visual")

    def visual(self, pixels, pages=1):
        def output(command, **kwargs):
            return f"Pages: {pages}\n" if command[0] == "pdfinfo" else self.header + pixels
        with mock.patch.object(quality, "ROOT", self.root), \
                mock.patch.object(quality, "environment", return_value={}), \
                mock.patch.object(quality.subprocess, "check_output", side_effect=output), \
                contextlib.redirect_stdout(io.StringIO()):
            quality.visual(self.args)

    def test_ppm_preserves_whitespace_valued_binary_pixels(self):
        self.assertEqual(quality.ppm(b"P6\n1 1\n255\n\n \r"), (1, 1, b"\n \r"))

    def test_channel_tolerance_and_exact_fraction_boundary(self):
        for value in (2, 3):
            with self.subTest(value=value):
                self.visual(bytes([value]) + self.pixels[1:])

    def test_exceeding_fraction_fails_and_saves_both_rasters(self):
        actual = b"\x03\x00\x00\x03" + self.pixels[4:]
        with self.assertRaisesRegex(RuntimeError, "threshold exceeded"):
            self.visual(actual)
        folder = self.root / "tests/previews/regression"
        self.assertEqual((folder / "preview-test-1-actual.ppm").read_bytes(), self.header + actual)
        self.assertEqual((folder / "preview-test-1-expected.ppm").read_bytes(), self.header + self.pixels)

    def test_changed_page_count_fails(self):
        with self.assertRaisesRegex(RuntimeError, "page count changed"):
            self.visual(self.pixels, pages=2)


class EnvironmentTests(unittest.TestCase):
    def test_environment_reports_lexbor_version(self):
        with mock.patch.object(
            quality.subprocess, "check_output",
            side_effect=["libcairo2=1\nlibqpdf29t64=2\n", "3.0.1\n"],
        ), mock.patch.object(pathlib.Path, "rglob", return_value=[]):
            current = quality.environment()
        self.assertEqual(
            ["lexbor=3.0.1", "libcairo2=1", "libqpdf29t64=2"],
            current["packages"],
        )


class ConformanceValidationTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.pdf = pathlib.Path(temporary.name) / "sample.pdf"
        self.pdf.write_bytes(b"%PDF-")

    def test_requires_matching_compliant_report_and_success_exit(self):
        report = '<report><jobs><job><validationReport profileName="PDF/A-2b validation profile" isCompliant="true"/></job></jobs></report>'
        with mock.patch.object(validate_conformance.subprocess, "run", return_value=subprocess.CompletedProcess([], 0, report, "")) as run, contextlib.redirect_stdout(io.StringIO()):
            validate_conformance.validate("verapdf", "2b", self.pdf)
        self.assertIn("2b", run.call_args.args[0])
        for code, output in (
            (1, report),
            (0, report.replace('isCompliant="true"', 'isCompliant="false"')),
            (0, report.replace("PDF/A-2b", "PDF/UA-1")),
            (0, "<report/>"),
            (0, "not XML"),
        ):
            with self.subTest(code=code, output=output), \
                    mock.patch.object(validate_conformance.subprocess, "run", return_value=subprocess.CompletedProcess([], code, output, "")), \
                    self.assertRaises(RuntimeError):
                validate_conformance.validate("verapdf", "2b", self.pdf)

    def test_missing_validator_is_an_error(self):
        with mock.patch.object(validate_conformance.subprocess, "run", side_effect=FileNotFoundError), \
                self.assertRaisesRegex(RuntimeError, "executable not found"):
            validate_conformance.validate("missing-verapdf", "ua1", self.pdf)

    def test_pdfx_accepts_success_and_reports_warnings(self):
        report = {
            "schema": 1, "level": "PDF/X-4", "ok": True, "verdict": "pass", "structure": "sound",
            "checks": [
                {"id": name, "status": "pass"} for name in (
                    "x4.identity.version-value", "x4.output-intent.profile-class-prtr",
                    "x4.pdf-reference.conforms",
                )
            ],
            "findings": [{"severity": "warning", "message": "confirm RGB conversion"}],
        }
        stderr = io.StringIO()
        completed = subprocess.CompletedProcess([], 0, json.dumps([report]), "")
        with mock.patch.object(validate_conformance.subprocess, "run", return_value=completed) as run, \
                contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(stderr):
            validate_conformance.validate_pdfx("proof-pdf", self.pdf)
        self.assertIn("confirm RGB conversion", stderr.getvalue())
        self.assertEqual(run.call_args.args[0], [
            "proof-pdf", "verify", "--no-config", "--pdfx", "x4", "--json", str(self.pdf),
        ])

        invalid = [
            (1, [report]), (0, []), (0, [report, report]), (0, "invalid"),
            (0, [{**report, "schema": True}]), (0, [{**report, "level": "PDF/A-2b"}]),
            (0, [{**report, "ok": False}]), (0, [{**report, "verdict": "fail"}]),
            (0, [{**report, "structure": "damaged"}]), (0, [{**report, "checks": []}]),
            (0, [{**report, "checks": report["checks"] + [report["checks"][0]]}]),
            (0, [{**report, "findings": [{"severity": "error", "message": "bad profile"}]}]),
            (0, [{**report, "findings": [{"severity": "unknown"}]}]),
        ]
        for code, value in invalid:
            with self.subTest(value=value, code=code), \
                    mock.patch.object(validate_conformance.subprocess, "run",
                                      return_value=subprocess.CompletedProcess([], code, json.dumps(value), "")), \
                    self.assertRaises(RuntimeError):
                validate_conformance.validate_pdfx("proof-pdf", self.pdf)
        with mock.patch.object(validate_conformance.subprocess, "run",
                               return_value=subprocess.CompletedProcess([], 0, "{invalid", "")), \
                self.assertRaisesRegex(RuntimeError, "invalid proof-pdf report"):
            validate_conformance.validate_pdfx("proof-pdf", self.pdf)

    def test_pdfx_missing_validator_and_timeout_are_errors(self):
        for error, message in (
            (FileNotFoundError(), "executable not found"),
            (subprocess.TimeoutExpired("proof-pdf", 120), "timed out"),
        ):
            with self.subTest(message=message), \
                    mock.patch.object(validate_conformance.subprocess, "run", side_effect=error), \
                    self.assertRaisesRegex(RuntimeError, message):
                validate_conformance.validate_pdfx("proof-pdf", self.pdf)


class ReportingTests(unittest.TestCase):
    def test_command_failure_keeps_diagnostics_and_exit_code(self):
        stream = io.StringIO()
        code = reporting.run_command("example", [
            sys.executable, "-c", "import sys; print('details', file=sys.stderr); sys.exit(3)",
        ], stream)
        self.assertEqual(code, 3)
        self.assertIn("[DIAG] example: details", stream.getvalue())
        self.assertIn("[SUMMARY] example: FAIL", stream.getvalue())
        self.assertNotIn("[PASS]", stream.getvalue())

    def test_unittest_subtest_failure_is_not_reported_as_pass(self):
        class Example(unittest.TestCase):
            def runTest(self):
                with self.subTest(case="bad"):
                    self.fail("expected diagnostic")
        stream = io.StringIO()
        result = reporting.TestRunner(stream=stream, verbosity=0).run(unittest.TestSuite([Example()]))
        self.assertFalse(result.wasSuccessful())
        self.assertIn("expected diagnostic", stream.getvalue())
        self.assertIn("passed=0 failed=1 skipped=0 total=1", stream.getvalue())
        self.assertNotIn("[PASS]", stream.getvalue())

    def test_json_report_has_no_terminal_labels(self):
        stream = io.StringIO()
        with contextlib.redirect_stdout(stream):
            quality.output_report(types.SimpleNamespace(json=True, mode="visual"), {"documents": 1, "pages": 2, "changed": []})
        self.assertEqual(json.loads(stream.getvalue()), {"documents": 1, "pages": 2, "changed": []})


@unittest.skipUnless(shutil.which("zig"), "Zig is required for test-runner regression checks")
class ZigRunnerTests(unittest.TestCase):
    def compile_runner(self, folder, source):
        path = pathlib.Path(folder)
        (path / "cases.zig").write_text(source)
        binary = path / "cases"
        result = subprocess.run([
            "zig", "test", str(path / "cases.zig"), "--test-no-exec",
            "--test-runner", str(quality.ROOT / "tests/test_runner.zig"), f"-femit-bin={binary}",
        ], text=True, capture_output=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        return binary

    def test_pass_skip_and_optional_progress(self):
        with tempfile.TemporaryDirectory() as folder:
            binary = self.compile_runner(folder, '''
const std = @import("std");
test "pass" {}
test "skip" { return error.SkipZigTest; }
test "progress" {
    std.log.debug("inner-progress", .{});
    std.log.warn("repeated-warning", .{});
    std.log.warn("repeated-warning", .{});
}
''')
            quiet = subprocess.run([str(binary)], text=True, capture_output=True)
            self.assertEqual(quiet.returncode, 0, quiet.stderr)
            self.assertIn("passed=2 failed=0 skipped=1 total=3", quiet.stderr)
            self.assertNotIn("inner-progress", quiet.stderr)
            self.assertIn("repeated 1 additional times", quiet.stderr)
            verbose = subprocess.run([str(binary), "--verbose"], text=True, capture_output=True)
            self.assertEqual(verbose.returncode, 0, verbose.stderr)
            self.assertIn("[INFO] default: inner-progress", verbose.stderr)
            self.assertNotIn("repeated 1 additional times", verbose.stderr)

    def test_errors_logs_and_leaks_fail_without_false_passes(self):
        with tempfile.TemporaryDirectory() as folder:
            binary = self.compile_runner(folder, '''
const std = @import("std");
test "failure" { return error.ExampleFailure; }
test "logged error" { std.log.err("example-log-error", .{}); }
test "leak" { _ = try std.testing.allocator.alloc(u8, 1); }
''')
            result = subprocess.run([str(binary)], text=True, capture_output=True)
            self.assertNotEqual(result.returncode, 0)
            for diagnostic in ("ExampleFailure", "example-log-error", "leaked allocations"):
                self.assertIn(diagnostic, result.stderr)
            self.assertIn("passed=0 failed=3 skipped=0 total=3", result.stderr)
            self.assertNotIn("[PASS]", result.stderr)


if __name__ == "__main__":
    unittest.main(testRunner=reporting.TestRunner, verbosity=0)
