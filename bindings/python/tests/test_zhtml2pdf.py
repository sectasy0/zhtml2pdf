import ctypes
import importlib.util
import os
from pathlib import Path
import threading
import unittest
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
        self.free_calls = self.close_calls = 0
        self.status = 0
        self.null_result = False
        self.output = ctypes.create_string_buffer(PDF)
        self.cancelled = threading.Event()
        self.zhtml2pdf_render_policy_init = FakeFunction(self._init)
        self.zhtml2pdf_task_create = FakeFunction(lambda: 77)
        self.zhtml2pdf_task_free = FakeFunction(self._close)
        self.zhtml2pdf_task_cancel = FakeFunction(self._cancel)
        self.zhtml2pdf_render = FakeFunction(self._render)
        self.zhtml2pdf_result_pdf = FakeFunction(lambda _: ctypes.addressof(self.output))
        self.zhtml2pdf_result_pdf_size = FakeFunction(lambda _: len(PDF))
        self.zhtml2pdf_result_message = FakeFunction(lambda _: b"worker diagnostic")
        self.zhtml2pdf_result_free = FakeFunction(self._free)

    def _init(self, pointer, size):
        policy = ctypes.cast(pointer, ctypes.POINTER(MODULE.RenderPolicy)).contents
        policy.struct_size = size
        policy.abi_version = 1
        policy.require_sandbox = 1
        return 0

    def _render(self, task, data, size, options, features, policy, result):
        self.html = ctypes.string_at(data, size)
        self.policy = ctypes.cast(policy, ctypes.POINTER(MODULE.RenderPolicy)).contents
        ctypes.cast(result, ctypes.POINTER(ctypes.c_void_p))[0] = None if self.null_result else 1234
        return self.status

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

    def test_utf8_html_span_policy_and_binary_copy(self):
        html = "<p>Żółć\0after NUL</p>"
        self.converter.set_timeout_ms(250)
        output = self.converter.convert(html)
        self.assertEqual(PDF, output)
        self.assertEqual(html.encode("utf-8"), self.library.html)
        self.assertEqual(1, self.library.free_calls)
        self.assertEqual(1, self.library.policy.require_sandbox)
        self.assertEqual(b"/tmp/worker", self.library.policy.worker_path)
        self.assertEqual(250, self.library.policy.timeout_ms)

    def test_native_failure_preserves_status_and_frees_result(self):
        self.library.status = 5
        with self.assertRaisesRegex(MODULE.RenderError, "worker diagnostic") as error:
            self.converter.convert("<p>Error</p>")
        self.assertEqual(5, error.exception.status)
        self.assertEqual(1, self.library.free_calls)

    def test_null_and_empty_results_are_not_success(self):
        self.library.null_result = True
        with self.assertRaisesRegex(RuntimeError, "no result"):
            self.converter.convert("<p>Null</p>")
        self.library.status = 2
        with self.assertRaisesRegex(MODULE.RenderError, "no diagnostic result"):
            self.converter.convert("<p>Busy</p>")
        self.assertEqual(0, self.library.free_calls)
        self.library.null_result = False
        self.library.status = 0
        self.library.zhtml2pdf_result_pdf_size.implementation = lambda _: 0
        with self.assertRaisesRegex(RuntimeError, "no PDF data"):
            self.converter.convert("<p>Empty</p>")
        self.assertEqual(1, self.library.free_calls)

    def test_cancellation_does_not_wait_for_render_lock(self):
        entered = threading.Event()
        original = self.library.zhtml2pdf_render.implementation
        errors = []

        def render(*args):
            entered.set()
            if not self.library.cancelled.wait(2):
                raise RuntimeError("cancellation blocked behind render")
            self.library.status = 4
            return original(*args)

        def convert():
            try:
                self.converter.convert("<p>Cancel</p>")
            except MODULE.RenderError as error:
                errors.append(error.status)

        self.library.zhtml2pdf_render.implementation = render
        thread = threading.Thread(target=convert)
        thread.start()
        self.assertTrue(entered.wait(2))
        self.converter.cancel()
        thread.join(2)
        self.assertFalse(thread.is_alive())
        self.assertEqual([4], errors)

    def test_close_and_invalid_arguments(self):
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

    def test_garbage_collection_releases_an_unclosed_task(self):
        converter = MODULE.ZHtml2Pdf()
        reference = weakref.ref(converter)
        del converter
        self.assertIsNone(reference())
        self.assertEqual(1, self.library.close_calls)


@unittest.skipUnless(os.environ.get("ZHTML2PDF_LIBRARY"), "native Linux library not configured")
class NativeRendererTests(unittest.TestCase):
    def test_page_counter_document_and_sticky_cancellation(self):
        html = Path(os.environ["ZHTML2PDF_FIXTURE"]).read_text(encoding="utf-8")
        with MODULE.ZHtml2Pdf(os.environ["ZHTML2PDF_LIBRARY"], os.environ["ZHTML2PDF_WORKER"]) as converter:
            pdf = converter.convert(html)
            self.assertTrue(pdf.startswith(b"%PDF-"))
            (Path(os.environ["ZHTML2PDF_OUTPUT"]) / "python.pdf").write_bytes(pdf)
            converter.cancel()
            with self.assertRaises(MODULE.RenderError) as error:
                converter.convert(html)
            self.assertEqual(4, error.exception.status)


if __name__ == "__main__":
    unittest.main()
