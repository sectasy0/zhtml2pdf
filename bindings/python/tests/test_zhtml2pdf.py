import ctypes
import importlib.util
from pathlib import Path
import unittest
from unittest.mock import patch


MODULE_PATH = Path(__file__).parents[1] / "src" / "zhtml2pdf.py"
SPEC = importlib.util.spec_from_file_location("zhtml2pdf", MODULE_PATH)
MODULE = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(MODULE)


class FakeFunction:
    def __init__(self, implementation):
        self.implementation = implementation
        self.argtypes = None
        self.restype = None

    def __call__(self, *args):
        return self.implementation(*args)


class FakeLibrary:
    def __init__(self):
        self.free_called = False
        self.conversion_args = None
        self.deinit_calls = 0
        self.timeout_ms = None
        self.output = ctypes.create_string_buffer(b"UERG")
        self.output_pointer = ctypes.cast(
            self.output, ctypes.POINTER(ctypes.c_ubyte)
        )

        self.init_zhtml2pdf = FakeFunction(lambda: None)
        self.deinit_zhtml2pdf = FakeFunction(self._deinit)
        self.zhtml2pdf = FakeFunction(
            lambda *args: setattr(self, "conversion_args", args)
        )
        self.zhtml2pdf_base64_content = FakeFunction(
            lambda: self.output_pointer
        )
        self.zhtml2pdf_base64_content_size = FakeFunction(lambda: 4)
        self.zhtml2pdf_base64_content_free = FakeFunction(
            lambda: setattr(self, "free_called", True)
        )
        self.zhtml2pdf_cancel = FakeFunction(lambda: None)
        self.zhtml2pdf_set_timeout_ms = FakeFunction(
            lambda value: setattr(self, "timeout_ms", value)
        )

    def _deinit(self):
        self.deinit_calls += 1


class ZHtml2PdfTests(unittest.TestCase):
    def setUp(self):
        self.library = FakeLibrary()
        self.cdll = patch.object(
            MODULE.ctypes, "CDLL", return_value=self.library
        )
        self.cdll.start()
        self.addCleanup(self.cdll.stop)
        self.converter = MODULE.ZHtml2Pdf()

    def test_optional_settings_are_passed_as_null(self):
        self.assertEqual(b"UERG", self.converter.convert("file:///input.html"))
        self.assertEqual(
            (b"file:///input.html", None, None),
            self.library.conversion_args,
        )
        self.assertTrue(self.library.free_called)

    def test_settings_are_encoded_as_utf8(self):
        self.converter.convert(
            "file:///wejście.html", "[Print Settings]", "body {}"
        )
        self.assertEqual(
            (
                "file:///wejście.html".encode("utf-8"),
                b"[Print Settings]",
                b"body {}",
            ),
            self.library.conversion_args,
        )

    def test_empty_conversion_result_is_reported(self):
        self.library.zhtml2pdf_base64_content_size.implementation = lambda: 0
        with self.assertRaisesRegex(RuntimeError, "conversion failed"):
            self.converter.convert("file:///input.html")

    def test_close_is_idempotent_and_blocks_conversion(self):
        self.converter.close()
        self.converter.close()
        self.assertEqual(1, self.library.deinit_calls)
        with self.assertRaisesRegex(RuntimeError, "closed"):
            self.converter.convert("file:///input.html")

    def test_timeout_configuration_is_forwarded(self):
        self.converter.set_timeout_ms(250)
        self.assertEqual(250, self.library.timeout_ms)
        with self.assertRaises(ValueError):
            self.converter.set_timeout_ms(0)


if __name__ == "__main__":
    unittest.main()
