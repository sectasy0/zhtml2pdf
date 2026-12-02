import ctypes

class ZHtml2Pdf:

    class ManagedBuffer:
        def __init__(self, size):
            self.size = size
            self.buffer = ctypes.create_string_buffer(size)

        def __del__(self):
            del self.buffer

        def get_buffer(self):
            return self.buffer

        def to_bytes(self):
            return bytes(self.buffer)


    def __init__(self, lib_path='libzhtml2pdf.so'):
        self._closed = True
        self.lib = ctypes.CDLL(lib_path)
        self.lib.init_zhtml2pdf.argtypes = []
        self.lib.init_zhtml2pdf.restype = None
        self.lib.deinit_zhtml2pdf.argtypes = []
        self.lib.deinit_zhtml2pdf.restype = None
        self.lib.zhtml2pdf.argtypes = [ctypes.c_char_p, ctypes.c_char_p, ctypes.c_char_p]
        self.lib.zhtml2pdf.restype = None
        self.lib.zhtml2pdf_base64_content.argtypes = []
        self.lib.zhtml2pdf_base64_content.restype = ctypes.POINTER(ctypes.c_ubyte)
        self.lib.zhtml2pdf_base64_content_size.argtypes = []
        self.lib.zhtml2pdf_base64_content_size.restype = ctypes.c_int
        self.lib.zhtml2pdf_base64_content_free.argtypes = []
        self.lib.zhtml2pdf_base64_content_free.restype = None
        self.lib.zhtml2pdf_cancel.argtypes = []
        self.lib.zhtml2pdf_cancel.restype = None
        self.lib.zhtml2pdf_set_timeout_ms.argtypes = [ctypes.c_uint32]
        self.lib.zhtml2pdf_set_timeout_ms.restype = None
        self.lib.init_zhtml2pdf()
        self._closed = False

    def __del__(self):
        self.close()

    def close(self):
        if not self._closed:
            self._closed = True
            self.lib.deinit_zhtml2pdf()

    def __enter__(self):
        return self

    def __exit__(self, exc_type, exc_value, traceback):
        self.close()

    def cancel(self):
        self.lib.zhtml2pdf_cancel()

    def set_timeout_ms(self, timeout_ms):
        if timeout_ms <= 0:
            raise ValueError("timeout_ms must be positive")
        self.lib.zhtml2pdf_set_timeout_ms(timeout_ms)

    @staticmethod
    def _as_c_string(value):
        if value is None:
            return None
        return value.encode('utf-8')

    def convert(self, input_file, settings_ini=None, css_override=None):
        if self._closed:
            raise RuntimeError("converter is closed")
        self.lib.zhtml2pdf(
            self._as_c_string(input_file),
            self._as_c_string(settings_ini),
            self._as_c_string(css_override),
        )
        content_size = self.lib.zhtml2pdf_base64_content_size()
        if content_size <= 0:
            raise RuntimeError("HTML to PDF conversion failed")

        try:
            content_ptr = self.lib.zhtml2pdf_base64_content()
            if not content_ptr:
                raise RuntimeError("HTML to PDF conversion returned no data")
            managed_buffer = self.ManagedBuffer(content_size)
            ctypes.memmove(managed_buffer.get_buffer(), content_ptr, content_size)
            return managed_buffer.to_bytes()
        finally:
            self.lib.zhtml2pdf_base64_content_free()
