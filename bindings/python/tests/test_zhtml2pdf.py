import ctypes
import importlib.util
import os
from pathlib import Path
import threading
from types import SimpleNamespace
import unittest
import uuid
import weakref
from unittest.mock import patch


MODULE_PATH = Path(__file__).parents[1] / "src" / "zhtml2pdf.py"
SPEC = importlib.util.spec_from_file_location("zhtml2pdf", MODULE_PATH)
MODULE = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(MODULE)
PDF = b"%PDF-\0\xff"


class FakeFunction:
    def __init__(self, implementation):
        self.implementation = implementation

    def __call__(self, *args):
        return self.implementation(*args)


class FakeLibrary:
    def __init__(self):
        self.free_calls = self.close_calls = self.render_calls = 0
        self.options_init_calls = self.features_init_calls = self.policy_init_calls = 0
        self.status = 0
        self.null_result = False
        self.output = ctypes.create_string_buffer(PDF)
        self.cancelled = threading.Event()
        self.zhtml2pdf_pdf_options_init = FakeFunction(self._options_init)
        self.zhtml2pdf_pdf_features_init = FakeFunction(self._features_init)
        self.zhtml2pdf_render_policy_init = FakeFunction(self._policy_init)
        self.zhtml2pdf_task_create = FakeFunction(lambda: 77)
        self.zhtml2pdf_task_free = FakeFunction(self._close)
        self.zhtml2pdf_task_cancel = FakeFunction(self._cancel)
        self.zhtml2pdf_render = FakeFunction(self._render)
        self.zhtml2pdf_render_with_stylesheets = FakeFunction(self._render_stylesheets)
        self.zhtml2pdf_render_with_resources = FakeFunction(self._render_resources)
        self.zhtml2pdf_preflight = FakeFunction(self._preflight)
        self.zhtml2pdf_preflight_with_resources = FakeFunction(self._preflight_resources)
        self.zhtml2pdf_result_pdf = FakeFunction(lambda _: ctypes.addressof(self.output))
        self.zhtml2pdf_result_pdf_size = FakeFunction(lambda _: len(PDF))
        self.zhtml2pdf_result_message = FakeFunction(lambda _: b"worker diagnostic")
        self.zhtml2pdf_preflight_json = FakeFunction(
            lambda _: b'{"schema_version":1,"ok":true,"status":"ok","pages":1,"unsupported_css":0,"missing_glyphs":0,"form_fields":0,"issues":[]}')
        self.zhtml2pdf_result_free = FakeFunction(self._free)

    def _options_init(self, pointer):
        self.options_init_calls += 1
        item = ctypes.cast(pointer, ctypes.POINTER(MODULE._NativePdfOptions)).contents
        item.struct_size = ctypes.sizeof(item)
        item.abi_version = 1
        item.page_width_mm, item.page_height_mm = 210, 297
        item.margin_top_mm = item.margin_right_mm = -1
        item.margin_bottom_mm = item.margin_left_mm = -1
        item.font_size_pt, item.text_color[:] = 10, (0, 0, 0, 1)
        item.page_background[:] = (1, 1, 1, 0)
        item.print_backgrounds = item.print_fixed_elements = 1
        item.include_dates = item.allow_local_images = item.allow_data_images = 1
        item.max_input_bytes = 32 * 1024 * 1024
        item.max_image_bytes = 8 * 1024 * 1024
        item.max_total_image_bytes = item.max_total_image_pixels = 32 * 1024 * 1024
        item.max_image_pixels = 16 * 1024 * 1024
        item.max_image_dimension = 32768

    def _features_init(self, pointer, size):
        self.features_init_calls += 1
        item = ctypes.cast(pointer, ctypes.POINTER(MODULE._NativePdfFeatures)).contents
        item.struct_size, item.abi_version = size, 1
        item.allow_copy = item.allow_modify = item.encrypt_metadata = 1

    def _policy_init(self, pointer, size):
        self.policy_init_calls += 1
        item = ctypes.cast(pointer, ctypes.POINTER(MODULE._NativeRenderPolicy)).contents
        item.struct_size, item.abi_version = size, 1
        item.timeout_ms = 60000
        item.max_memory_bytes = 2 * 1024 * 1024 * 1024
        item.max_output_bytes = 64 * 1024 * 1024
        item.max_nodes, item.max_depth, item.max_pages = 100000, 128, 1000
        item.require_sandbox = 1
        return 0

    def _render_common(self, task, data, size, options, features, policy, result):
        self.render_calls += 1
        self.html = ctypes.string_at(data, size)
        self.options = self._snapshot(
            ctypes.cast(options, ctypes.POINTER(MODULE._NativePdfOptions)).contents,
            MODULE._NativePdfOptions) if options else None
        self.features = self._snapshot(
            ctypes.cast(features, ctypes.POINTER(MODULE._NativePdfFeatures)).contents,
            MODULE._NativePdfFeatures) if features else None
        self.policy = self._snapshot(
            ctypes.cast(policy, ctypes.POINTER(MODULE._NativeRenderPolicy)).contents,
            MODULE._NativeRenderPolicy)
        ctypes.cast(result, ctypes.POINTER(ctypes.c_void_p))[0] = None if self.null_result else 1234
        return self.status

    @staticmethod
    def _snapshot(item, structure):
        values = {}
        for name, field_type in structure._fields_:
            value = getattr(item, name)
            if field_type is ctypes.c_char_p and value is not None:
                value = bytes(value)
            elif hasattr(value, "__len__") and name in ("text_color", "page_background"):
                value = list(value)
            values[name] = value
        return SimpleNamespace(**values)

    def _render(self, *args):
        self.with_stylesheets = False
        return self._render_common(*args)

    def _render_stylesheets(self, task, data, size, sheets, count, options, features, policy, result):
        self.with_stylesheets = True
        self.stylesheets = {}
        for index in range(count):
            sheet = sheets[index]
            self.stylesheets[sheet.name.decode()] = ctypes.string_at(sheet.css, sheet.css_size)
        return self._render_common(task, data, size, options, features, policy, result)

    def _render_resources(self, task, data, size, sheets, sheet_count, resources,
                          resource_count, options, features, policy, result):
        self.with_resources = True
        self.stylesheets = {}
        for index in range(sheet_count):
            sheet = sheets[index]
            self.stylesheets[sheet.name.decode()] = ctypes.string_at(sheet.css, sheet.css_size)
        self.resources = {}
        for index in range(resource_count):
            resource = resources[index]
            self.resources[resource.name.decode()] = (
                resource.media_type.decode(),
                ctypes.string_at(resource.bytes, resource.byte_size))
        return self._render_common(task, data, size, options, features, policy, result)

    def _preflight(self, *args):
        self.with_stylesheets = False
        return self._render_common(*args)

    def _preflight_resources(self, task, data, size, sheets, sheet_count, resources,
                             resource_count, options, features, policy, result):
        return self._render_resources(task, data, size, sheets, sheet_count, resources,
                                      resource_count, options, features, policy, result)

    def _cancel(self, task):
        self.cancelled.set()
        return 0

    def _free(self, result):
        self.free_calls += 1
        ctypes.memset(self.output, 0, len(PDF))

    def _close(self, task):
        self.close_calls += 1
        return 0


class ZHtml2PdfTests(unittest.TestCase):
    def setUp(self):
        self.library = FakeLibrary()
        cdll = patch.object(MODULE.ctypes, "CDLL", return_value=self.library)
        cdll.start()
        self.addCleanup(cdll.stop)
        self.converter = MODULE.ZHtml2Pdf(worker_path="/tmp/worker")
        self.addCleanup(self.converter.close)

    def test_preflight_returns_report_without_pdf_bytes(self):
        report = self.converter.preflight("<p>Document</p>")
        self.assertEqual(1, report["schema_version"])
        self.assertTrue(report["ok"])
        self.assertEqual("ok", report["status"])

    def test_basic_render_preserves_utf8_span_and_policy(self):
        html = "<p>Żółć\0after NUL</p>"
        self.converter.set_timeout_ms(250)
        self.assertEqual(PDF, self.converter.convert(html))
        self.assertEqual(html.encode(), self.library.html)
        self.assertEqual(250, self.library.policy.timeout_ms)
        self.assertEqual(b"/tmp/worker", self.library.policy.worker_path)
        self.assertIsNone(self.library.options)
        self.assertEqual(1, self.library.free_calls)

    def test_transfers_all_configuration_structs_from_native_defaults(self):
        options = MODULE.PdfOptions(
            paper=MODULE.Paper.CUSTOM, orientation=MODULE.Orientation.LANDSCAPE,
            page_width_mm=200, page_height_mm=100, margin_top_mm=3,
            margin_right_mm=4, margin_bottom_mm=5, margin_left_mm=6,
            font_family="Sans", font_size_pt=11, line_height=1.3,
            text_color=(.1, .2, .3, 1), page_background=(1, 1, 1, 0),
            print_backgrounds=0, print_fixed_elements=0, css_override="p{color:red}",
            title="T", author="A", subject="S", keywords="K", creator="C",
            creation_date="D1", modification_date="D2", include_dates=1,
            pdf_version=MODULE.PdfVersion.V2_0, compression=MODULE.Compression.COMPRESS,
            linearize=1, max_input_bytes=1000, max_image_bytes=1001,
            max_total_image_bytes=1002, max_image_pixels=1003,
            max_total_image_pixels=1004, max_image_dimension=1005,
            allow_local_images=0, allow_data_images=0)
        features = MODULE.PdfFeatures(
            object_streams=MODULE.ObjectStreams.GENERATE,
            encryption=MODULE.Encryption.AES_256, user_password="user",
            owner_password="owner", allow_copy=0, allow_modify=0,
            printing=MODULE.Printing.NONE, encrypt_metadata=0)
        policy = MODULE.RenderPolicy(
            timeout_ms=321, max_memory_bytes=64 * 1024 * 1024,
            max_output_bytes=1024, max_nodes=2, max_depth=3, max_pages=4,
            strict_css=1, strict_fonts=1, require_sandbox=1, worker_path="/other/worker")
        self.converter.convert("<p/>", options=options, features=features, policy=policy)
        self.assertEqual(200, self.library.options.page_width_mm)
        self.assertEqual((1, .1, .2, .3), (self.library.options.text_color[3],
                                          self.library.options.text_color[0],
                                          self.library.options.text_color[1],
                                          self.library.options.text_color[2]))
        self.assertEqual(b"Sans", self.library.options.font_family)
        self.assertEqual(MODULE.PdfVersion.V2_0, self.library.options.pdf_version)
        self.assertEqual(b"user", self.library.features.user_password)
        self.assertEqual(MODULE.Printing.NONE, self.library.features.printing)
        self.assertEqual(321, self.library.policy.timeout_ms)
        self.assertEqual(b"/other/worker", self.library.policy.worker_path)
        self.assertEqual(1, self.library.options_init_calls)
        self.assertEqual(1, self.library.features_init_calls)
        self.assertEqual(2, self.library.policy_init_calls)

    def test_empty_typed_configs_keep_native_defaults(self):
        self.converter.convert("<p/>", MODULE.PdfOptions(), MODULE.PdfFeatures(), MODULE.RenderPolicy())
        self.assertEqual(10, self.library.options.font_size_pt)
        self.assertEqual(1, self.library.features.allow_copy)
        self.assertEqual(60000, self.library.policy.timeout_ms)

    def test_named_stylesheet_snapshots_are_copied_and_retained_for_call(self):
        css = "p { color: red } /* Ż */"
        result = self.converter.convert(
            "<p/>", stylesheets={"css/site.css": css, "empty.css": b""})
        self.assertEqual(PDF, result)
        self.assertEqual({"css/site.css": css.encode(), "empty.css": b""},
                         self.library.stylesheets)
        self.assertTrue(self.library.with_stylesheets)

    def test_binary_resource_snapshots_and_old_api_without_resources(self):
        resource = MODULE.LocalResource(
            "assets/logo.bin", "application/octet-stream", b"\0\xffresource")
        self.assertEqual(PDF, self.converter.convert(
            "<p/>", stylesheets={"site.css": "p{}"}, resources=[resource]))
        self.assertTrue(self.library.with_resources)
        self.assertEqual(
            {"assets/logo.bin": ("application/octet-stream", b"\0\xffresource")},
            self.library.resources)
        self.assertFalse(hasattr(self.library, "with_stylesheets"))
        self.converter.convert("<p/>")
        self.assertFalse(self.library.with_stylesheets)

    def test_invalid_resource_snapshots_fail_before_native_call(self):
        invalid = [
            {"../escape.png": ("image/png", b"x")},
            {"a//b": ("image/png", b"x")},
            {"logo.png": ("image", b"x")},
            {"logo.png": ("image/png\0x", b"x")},
            {"empty.png": ("image/png", b"")},
            [("logo.png", "font/ttf", b"x")] * 33,
        ]
        for resources in invalid:
            with self.subTest(resources=resources):
                with self.assertRaises((TypeError, ValueError)):
                    self.converter.convert("<p/>", resources=resources)
        self.assertEqual(0, self.library.render_calls)

    def test_failing_render_preserves_status_and_frees_result(self):
        self.library.status = 5
        with self.assertRaisesRegex(MODULE.RenderError, "worker diagnostic") as error:
            self.converter.convert("<p>Error</p>")
        self.assertEqual(5, error.exception.status)
        self.assertEqual(1, self.library.free_calls)

    def test_validates_before_native_call(self):
        invalid = [
            dict(options={"paper": 99}),
            dict(features={"allow_copy": 2}),
            dict(policy={"require_sandbox": 0}),
            dict(options={"title": "bad\0title"}),
            dict(options={"max_input_bytes": 0}),
            dict(stylesheets={"../bad.css": "p{}"}),
            dict(resources={"bad/name?": ("image/png", b"x")}),
        ]
        for arguments in invalid:
            with self.assertRaises((TypeError, ValueError)):
                self.converter.convert("<p/>", **arguments)
        self.assertEqual(0, self.library.render_calls)

    def test_cancellation_does_not_wait_for_render_lock(self):
        entered = threading.Event()
        original = self.library.zhtml2pdf_render.implementation

        def render(*args):
            entered.set()
            self.assertTrue(self.library.cancelled.wait(2), "cancellation blocked behind render")
            self.library.status = 4
            return original(*args)

        statuses = []
        self.library.zhtml2pdf_render.implementation = render
        thread = threading.Thread(target=lambda: self._capture_status(statuses))
        thread.start()
        self.assertTrue(entered.wait(2))
        self.converter.cancel()
        thread.join(2)
        self.assertFalse(thread.is_alive())
        self.assertEqual([4], statuses)

    def _capture_status(self, statuses):
        try:
            self.converter.convert("<p>Cancel</p>")
        except MODULE.RenderError as error:
            statuses.append(error.status)

    def test_close_invalid_arguments_and_finalization(self):
        for timeout in (0, -1, 3600001, True, 1.5):
            with self.assertRaises(ValueError):
                self.converter.set_timeout_ms(timeout)
        with self.assertRaises(TypeError):
            self.converter.convert(3)
        self.converter.close()
        self.converter.close()
        self.assertEqual(1, self.library.close_calls)
        with self.assertRaisesRegex(RuntimeError, "closed"):
            self.converter.convert("<p>Closed</p>")
        with self.assertRaisesRegex(RuntimeError, "closed"):
            self.converter.cancel()
        converter = MODULE.ZHtml2Pdf()
        reference = weakref.ref(converter)
        del converter
        self.assertIsNone(reference())
        self.assertEqual(2, self.library.close_calls)


@unittest.skipUnless(os.environ.get("ZHTML2PDF_LIBRARY"), "native Linux library not configured")
class NativeRendererTests(unittest.TestCase):
    @unittest.skipUnless(os.name == "nt" and os.environ.get("ZHTML2PDF_EXIT_WORKER"), "Windows exit-code fixture not configured")
    def test_windows_worker_reports_full_exit_code(self):
        with MODULE.ZHtml2Pdf(os.environ["ZHTML2PDF_LIBRARY"], os.environ["ZHTML2PDF_EXIT_WORKER"]) as converter:
            with self.assertRaises(MODULE.RenderError) as error:
                converter.convert("<p>Test</p>")
        self.assertEqual(9, error.exception.status)
        self.assertIn("Windows code 0xc0000135", str(error.exception))

    @unittest.skipUnless(os.name == "nt", "Windows AppContainer diagnostic")
    def test_windows_missing_worker_reports_launch_stage(self):
        missing_worker = str(Path(os.environ["ZHTML2PDF_OUTPUT"]) / f"missing-{uuid.uuid4()}.exe")
        with MODULE.ZHtml2Pdf(os.environ["ZHTML2PDF_LIBRARY"], missing_worker) as converter:
            with self.assertRaises(MODULE.RenderError) as error:
                converter.convert("<p>Test</p>")
        self.assertEqual(5, error.exception.status)
        self.assertRegex(str(error.exception), r"worker executable ACL \(Windows code [1-9][0-9]*\)")

    def test_page_counter_document_and_sticky_cancellation(self):
        html = Path(os.environ["ZHTML2PDF_FIXTURE"]).read_text(encoding="utf-8")
        with MODULE.ZHtml2Pdf(
            os.environ["ZHTML2PDF_LIBRARY"], os.environ.get("ZHTML2PDF_WORKER")
        ) as converter:
            pdf = converter.convert(html)
            self.assertTrue(pdf.startswith(b"%PDF-"))
            (Path(os.environ["ZHTML2PDF_OUTPUT"]) / "python.pdf").write_bytes(pdf)
            converter.cancel()
            with self.assertRaises(MODULE.RenderError) as error:
                converter.convert(html)
            self.assertEqual(4, error.exception.status)


if __name__ == "__main__":
    unittest.main()
