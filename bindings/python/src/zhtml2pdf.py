import ctypes
import threading
import weakref


class RenderPolicy(ctypes.Structure):
    _fields_ = [
        ("struct_size", ctypes.c_size_t),
        ("abi_version", ctypes.c_uint),
        ("timeout_ms", ctypes.c_uint),
        ("max_memory_bytes", ctypes.c_size_t),
        ("max_output_bytes", ctypes.c_size_t),
        ("max_nodes", ctypes.c_size_t),
        ("max_depth", ctypes.c_size_t),
        ("max_pages", ctypes.c_size_t),
        ("strict_css", ctypes.c_uint),
        ("strict_fonts", ctypes.c_uint),
        ("require_sandbox", ctypes.c_uint),
        ("worker_path", ctypes.c_char_p),
    ]


class RenderError(RuntimeError):
    def __init__(self, status, message):
        self.status = status
        super().__init__(f"HTML to PDF conversion failed (status {status}): {message}")


class ZHtml2Pdf:
    def __init__(self, lib_path="libzhtml2pdf.so", worker_path=None):
        self._closed = True
        self._task = None
        self._lock = threading.Lock()
        self._task_lock = threading.Lock()
        self.lib = ctypes.CDLL(lib_path)
        signatures = {
            "zhtml2pdf_render_policy_init": ([ctypes.POINTER(RenderPolicy), ctypes.c_size_t], ctypes.c_int),
            "zhtml2pdf_task_create": ([], ctypes.c_void_p),
            "zhtml2pdf_task_cancel": ([ctypes.c_void_p], ctypes.c_int),
            "zhtml2pdf_task_free": ([ctypes.c_void_p], ctypes.c_int),
            "zhtml2pdf_render": ([ctypes.c_void_p, ctypes.c_void_p, ctypes.c_size_t, ctypes.c_void_p,
                                 ctypes.c_void_p, ctypes.POINTER(RenderPolicy),
                                 ctypes.POINTER(ctypes.c_void_p)], ctypes.c_int),
            "zhtml2pdf_result_pdf": ([ctypes.c_void_p], ctypes.c_void_p),
            "zhtml2pdf_result_pdf_size": ([ctypes.c_void_p], ctypes.c_size_t),
            "zhtml2pdf_result_message": ([ctypes.c_void_p], ctypes.c_char_p),
            "zhtml2pdf_result_free": ([ctypes.c_void_p], None),
        }
        for name, (args, result) in signatures.items():
            function = getattr(self.lib, name)
            function.argtypes = args
            function.restype = result
        self._policy = RenderPolicy()
        status = self.lib.zhtml2pdf_render_policy_init(ctypes.byref(self._policy), ctypes.sizeof(RenderPolicy))
        if status != 0:
            raise RenderError(status, "incompatible render policy ABI")
        self._worker_path = worker_path.encode("utf-8") if worker_path is not None else None
        if self._worker_path is not None and b"\0" in self._worker_path:
            raise ValueError("worker_path contains a NUL byte")
        self._policy.worker_path = self._worker_path
        self._task = self.lib.zhtml2pdf_task_create()
        if not self._task:
            raise RuntimeError("could not allocate render task")
        self._closed = False
        self._finalizer = weakref.finalize(self, self._release_task, self.lib, self._task)

    @staticmethod
    def _release_task(library, task):
        status = library.zhtml2pdf_task_free(task)
        if status != 0:
            raise RenderError(status, "could not free render task")

    def close(self):
        with self._lock, self._task_lock:
            if not self._closed:
                status = self.lib.zhtml2pdf_task_free(self._task)
                if status != 0:
                    raise RenderError(status, "could not free render task")
                self._finalizer.detach()
                self._task = None
                self._closed = True

    def __enter__(self):
        return self

    def __exit__(self, exc_type, exc_value, traceback):
        self.close()

    def cancel(self):
        with self._task_lock:
            if self._closed:
                raise RuntimeError("converter is closed")
            status = self.lib.zhtml2pdf_task_cancel(self._task)
            if status != 0:
                raise RenderError(status, "could not cancel render task")

    def set_timeout_ms(self, timeout_ms):
        if not isinstance(timeout_ms, int) or isinstance(timeout_ms, bool) or not 0 < timeout_ms <= 3_600_000:
            raise ValueError("timeout_ms must be an integer in 1..3600000")
        with self._lock:
            if self._closed:
                raise RuntimeError("converter is closed")
            self._policy.timeout_ms = timeout_ms

    def convert(self, html):
        if not isinstance(html, (str, bytes, bytearray, memoryview)):
            raise TypeError("html must be a string or bytes-like object")
        data = html.encode("utf-8") if isinstance(html, str) else bytes(html)
        with self._lock:
            if self._closed:
                raise RuntimeError("converter is closed")
            result = ctypes.c_void_p()
            try:
                status = self.lib.zhtml2pdf_render(
                    self._task, data, len(data), None, None, ctypes.byref(self._policy), ctypes.byref(result)
                )
                if status != 0:
                    message = self.lib.zhtml2pdf_result_message(result) if result.value else None
                    raise RenderError(status, message.decode("utf-8") if message else "no diagnostic result")
                if not result.value:
                    raise RuntimeError("HTML to PDF conversion returned no result")
                size = self.lib.zhtml2pdf_result_pdf_size(result)
                pointer = self.lib.zhtml2pdf_result_pdf(result)
                if not pointer or size == 0:
                    raise RuntimeError("HTML to PDF conversion returned no PDF data")
                return ctypes.string_at(pointer, size)
            finally:
                if result.value:
                    self.lib.zhtml2pdf_result_free(result)
