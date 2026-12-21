import ctypes
import sys
import math
import threading
import weakref
import json
from enum import IntEnum


class Paper(IntEnum):
    AUTO, A4, A5, LETTER, LEGAL, CUSTOM = range(6)


class Orientation(IntEnum):
    AUTO, PORTRAIT, LANDSCAPE = range(3)


class PdfVersion(IntEnum):
    AUTO, V1_4, V1_5, V1_6, V1_7, V2_0 = range(6)
    PDF_1_4, PDF_1_5, PDF_1_6, PDF_1_7, PDF_2_0 = range(1, 6)


class Compression(IntEnum):
    PRESERVE, COMPRESS, UNCOMPRESSED = range(3)


class ObjectStreams(IntEnum):
    PRESERVE, DISABLE, GENERATE = range(3)


class Encryption(IntEnum):
    NONE, AES_256 = range(2)


class Printing(IntEnum):
    FULL, LOW_RESOLUTION, NONE = range(3)

class Conformance(IntEnum):
    NONE, PDFA_2B, PDFUA_1, PDFA_2B_PDFUA_1, PDFX_4 = range(5)


_UNSET = object()
_OPTION_FIELDS = (
    "paper orientation page_width_mm page_height_mm margin_top_mm margin_right_mm "
    "margin_bottom_mm margin_left_mm font_family font_size_pt line_height text_color "
    "page_background print_backgrounds print_fixed_elements css_override title author "
    "subject keywords creator creation_date modification_date include_dates pdf_version "
    "compression linearize max_input_bytes max_image_bytes max_total_image_bytes "
    "max_image_pixels max_total_image_pixels max_image_dimension allow_local_images "
    "allow_data_images"
).split()
_FEATURE_FIELDS = (
    "object_streams encryption user_password owner_password allow_copy allow_modify "
    "printing encrypt_metadata conformance"
).split()
_POLICY_FIELDS = (
    "timeout_ms max_memory_bytes max_output_bytes max_nodes max_depth max_pages "
    "strict_css strict_fonts require_sandbox worker_path"
).split()


class _Configuration:
    _public_fields = ()

    def __init__(self, **values):
        unknown = set(values) - set(self._public_fields)
        if unknown:
            raise TypeError("unexpected configuration field: {}".format(sorted(unknown)[0]))
        for name in self._public_fields:
            setattr(self, name, values.get(name, _UNSET))

    def __setattr__(self, name, value):
        if name in self._public_fields or name == "_values":
            object.__setattr__(self, name, value)
            return
        raise AttributeError(name)

    def _overrides(self):
        return {name: getattr(self, name) for name in self._public_fields
                if getattr(self, name) is not _UNSET}


class PdfOptions(_Configuration):
    """Selected native PDF options; omitted fields retain native defaults."""

    _public_fields = _OPTION_FIELDS


class PdfFeatures(_Configuration):
    """Selected native PDF features; omitted fields retain native defaults."""

    _public_fields = _FEATURE_FIELDS


class RenderPolicy(_Configuration):
    """Selected render policy fields; omitted fields retain converter defaults."""

    _public_fields = _POLICY_FIELDS


class LocalStylesheet:
    __slots__ = ("name", "css")

    def __init__(self, name, css):
        self.name = name
        self.css = css


class Resource:
    __slots__ = ("name", "media_type", "data")

    def __init__(self, name, media_type, data):
        self.name = name
        self.media_type = media_type
        self.data = data

    @property
    def bytes(self):
        return self.data


LocalResource = Resource


class _NativePdfOptions(ctypes.Structure):
    _fields_ = [
        ("struct_size", ctypes.c_size_t), ("abi_version", ctypes.c_uint),
        ("paper", ctypes.c_int), ("orientation", ctypes.c_int),
        ("page_width_mm", ctypes.c_double), ("page_height_mm", ctypes.c_double),
        ("margin_top_mm", ctypes.c_double), ("margin_right_mm", ctypes.c_double),
        ("margin_bottom_mm", ctypes.c_double), ("margin_left_mm", ctypes.c_double),
        ("font_family", ctypes.c_char_p), ("font_size_pt", ctypes.c_double),
        ("line_height", ctypes.c_double), ("text_color", ctypes.c_double * 4),
        ("page_background", ctypes.c_double * 4), ("print_backgrounds", ctypes.c_uint),
        ("print_fixed_elements", ctypes.c_uint), ("css_override", ctypes.c_char_p),
        ("title", ctypes.c_char_p), ("author", ctypes.c_char_p),
        ("subject", ctypes.c_char_p), ("keywords", ctypes.c_char_p),
        ("creator", ctypes.c_char_p), ("creation_date", ctypes.c_char_p),
        ("modification_date", ctypes.c_char_p), ("include_dates", ctypes.c_uint),
        ("pdf_version", ctypes.c_int), ("compression", ctypes.c_int),
        ("linearize", ctypes.c_uint), ("max_input_bytes", ctypes.c_size_t),
        ("max_image_bytes", ctypes.c_size_t), ("max_total_image_bytes", ctypes.c_size_t),
        ("max_image_pixels", ctypes.c_size_t), ("max_total_image_pixels", ctypes.c_size_t),
        ("max_image_dimension", ctypes.c_uint), ("allow_local_images", ctypes.c_uint),
        ("allow_data_images", ctypes.c_uint),
    ]


class _NativePdfFeatures(ctypes.Structure):
    _fields_ = [
        ("struct_size", ctypes.c_size_t), ("abi_version", ctypes.c_uint),
        ("object_streams", ctypes.c_int), ("encryption", ctypes.c_int),
        ("user_password", ctypes.c_char_p), ("owner_password", ctypes.c_char_p),
        ("allow_copy", ctypes.c_uint), ("allow_modify", ctypes.c_uint),
        ("printing", ctypes.c_int), ("encrypt_metadata", ctypes.c_uint),
        ("conformance", ctypes.c_int),
    ]


class _NativeRenderPolicy(ctypes.Structure):
    _fields_ = [
        ("struct_size", ctypes.c_size_t), ("abi_version", ctypes.c_uint),
        ("timeout_ms", ctypes.c_uint), ("max_memory_bytes", ctypes.c_size_t),
        ("max_output_bytes", ctypes.c_size_t), ("max_nodes", ctypes.c_size_t),
        ("max_depth", ctypes.c_size_t), ("max_pages", ctypes.c_size_t),
        ("strict_css", ctypes.c_uint), ("strict_fonts", ctypes.c_uint),
        ("require_sandbox", ctypes.c_uint), ("worker_path", ctypes.c_char_p),
    ]


class _NativeLocalStylesheet(ctypes.Structure):
    _fields_ = [
        ("name", ctypes.c_char_p), ("css", ctypes.c_void_p),
        ("css_size", ctypes.c_size_t),
    ]


class _NativeResource(ctypes.Structure):
    _fields_ = [
        ("name", ctypes.c_char_p), ("media_type", ctypes.c_char_p),
        ("bytes", ctypes.c_void_p), ("byte_size", ctypes.c_size_t),
    ]


class RenderError(RuntimeError):
    def __init__(self, status, message):
        self.status = status
        super().__init__(f"HTML to PDF conversion failed (status {status}): {message}")


def _mapping_values(value, expected, label):
    if value is None:
        return {}
    if isinstance(value, expected):
        return value._overrides()
    if isinstance(value, dict):
        unknown = set(value) - set(expected._public_fields)
        if unknown:
            raise TypeError("{} contains unknown field: {}".format(label, sorted(unknown)[0]))
        return dict(value)
    raise TypeError("{} must be {} or a mapping".format(label, expected.__name__))


def _enum_value(value, enum_type, field):
    if isinstance(value, bool):
        raise ValueError("{} must be a {} value".format(field, enum_type.__name__))
    try:
        return int(enum_type(int(value)))
    except (TypeError, ValueError, OverflowError):
        raise ValueError("{} must be a valid {} value".format(field, enum_type.__name__))


def _integer(value, field, minimum, maximum):
    if not isinstance(value, int) or isinstance(value, bool) or not minimum <= value <= maximum:
        raise ValueError("{} must be an integer in {}..{}".format(field, minimum, maximum))
    return value


def _number(value, field, minimum=None, maximum=None, exclude=None):
    if isinstance(value, bool) or not isinstance(value, (int, float)):
        raise ValueError("{} must be a number".format(field))
    result = float(value)
    if not math.isfinite(result) or (minimum is not None and result < minimum) or \
            (maximum is not None and result > maximum) or (exclude is not None and result == exclude):
        raise ValueError("{} is out of range".format(field))
    return result


def _flag(value, field):
    return _integer(value, field, 0, 1)


def _text(value, field, keep):
    if not isinstance(value, str) and value is not None:
        raise TypeError("{} must be a string or None".format(field))
    if value is None:
        return None
    try:
        encoded = value.encode("utf-8")
    except UnicodeEncodeError as error:
        raise ValueError("{} must be valid UTF-8".format(field)) from error
    if b"\0" in encoded:
        raise ValueError("{} contains a NUL byte".format(field))
    buffer = ctypes.create_string_buffer(encoded + b"\0")
    keep.append(buffer)
    return ctypes.cast(buffer, ctypes.c_char_p)


class ZHtml2Pdf:
    @staticmethod
    def default_library_path():
        if sys.platform == "win32":
            return "zhtml2pdf.dll"
        if sys.platform == "darwin":
            return "libzhtml2pdf.dylib"
        return "libzhtml2pdf.so"

    @staticmethod
    def default_worker_path():
        return "zhtml2pdf.exe" if sys.platform == "win32" else "zhtml2pdf"

    def __init__(self, lib_path=None, worker_path=None):
        self._closed = True
        self._task = None
        self._lock = threading.Lock()
        self._task_lock = threading.Lock()
        self.lib = ctypes.CDLL(lib_path or self.default_library_path())
        signatures = {
            "zhtml2pdf_pdf_options_init": ([ctypes.POINTER(_NativePdfOptions)], None),
            "zhtml2pdf_pdf_features_init":
                ([ctypes.POINTER(_NativePdfFeatures), ctypes.c_size_t], None),
            "zhtml2pdf_render_policy_init":
                ([ctypes.POINTER(_NativeRenderPolicy), ctypes.c_size_t], ctypes.c_int),
            "zhtml2pdf_task_create": ([], ctypes.c_void_p),
            "zhtml2pdf_task_cancel": ([ctypes.c_void_p], ctypes.c_int),
            "zhtml2pdf_task_free": ([ctypes.c_void_p], ctypes.c_int),
            "zhtml2pdf_render": (
                [ctypes.c_void_p, ctypes.c_void_p, ctypes.c_size_t,
                 ctypes.POINTER(_NativePdfOptions), ctypes.POINTER(_NativePdfFeatures),
                 ctypes.POINTER(_NativeRenderPolicy), ctypes.POINTER(ctypes.c_void_p)],
                ctypes.c_int),
            "zhtml2pdf_render_with_stylesheets": (
                [ctypes.c_void_p, ctypes.c_void_p, ctypes.c_size_t,
                 ctypes.POINTER(_NativeLocalStylesheet), ctypes.c_size_t,
                 ctypes.POINTER(_NativePdfOptions), ctypes.POINTER(_NativePdfFeatures),
                 ctypes.POINTER(_NativeRenderPolicy), ctypes.POINTER(ctypes.c_void_p)],
                ctypes.c_int),
            "zhtml2pdf_render_with_resources": (
                [ctypes.c_void_p, ctypes.c_void_p, ctypes.c_size_t,
                 ctypes.POINTER(_NativeLocalStylesheet), ctypes.c_size_t,
                 ctypes.POINTER(_NativeResource), ctypes.c_size_t,
                 ctypes.POINTER(_NativePdfOptions), ctypes.POINTER(_NativePdfFeatures),
                 ctypes.POINTER(_NativeRenderPolicy), ctypes.POINTER(ctypes.c_void_p)],
                ctypes.c_int),
            "zhtml2pdf_preflight": (
                [ctypes.c_void_p, ctypes.c_void_p, ctypes.c_size_t,
                 ctypes.POINTER(_NativePdfOptions), ctypes.POINTER(_NativePdfFeatures),
                 ctypes.POINTER(_NativeRenderPolicy), ctypes.POINTER(ctypes.c_void_p)],
                ctypes.c_int),
            "zhtml2pdf_preflight_with_resources": (
                [ctypes.c_void_p, ctypes.c_void_p, ctypes.c_size_t,
                 ctypes.POINTER(_NativeLocalStylesheet), ctypes.c_size_t,
                 ctypes.POINTER(_NativeResource), ctypes.c_size_t,
                 ctypes.POINTER(_NativePdfOptions), ctypes.POINTER(_NativePdfFeatures),
                 ctypes.POINTER(_NativeRenderPolicy), ctypes.POINTER(ctypes.c_void_p)],
                ctypes.c_int),
            "zhtml2pdf_result_pdf": ([ctypes.c_void_p], ctypes.c_void_p),
            "zhtml2pdf_result_pdf_size": ([ctypes.c_void_p], ctypes.c_size_t),
            "zhtml2pdf_result_message": ([ctypes.c_void_p], ctypes.c_char_p),
            "zhtml2pdf_preflight_json": ([ctypes.c_void_p], ctypes.c_char_p),
            "zhtml2pdf_result_free": ([ctypes.c_void_p], None),
        }
        for name, (args, result) in signatures.items():
            function = getattr(self.lib, name)
            function.argtypes = args
            function.restype = result
        self._policy = _NativeRenderPolicy()
        status = self.lib.zhtml2pdf_render_policy_init(
            ctypes.byref(self._policy), ctypes.sizeof(_NativeRenderPolicy))
        if status != 0:
            raise RenderError(status, "incompatible render policy ABI")
        self._worker_keep = []
        self._worker_path = self._c_text(worker_path, "worker_path", self._worker_keep)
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

    @staticmethod
    def _c_text(value, field, keep):
        pointer = _text(value, field, keep)
        return pointer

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
        timeout_ms = _integer(timeout_ms, "timeout_ms", 1, 3_600_000)
        with self._lock:
            if self._closed:
                raise RuntimeError("converter is closed")
            self._policy.timeout_ms = timeout_ms

    def _options(self, config, keep):
        if config is None:
            return None
        values = _mapping_values(config, PdfOptions, "options")
        native = _NativePdfOptions()
        self.lib.zhtml2pdf_pdf_options_init(ctypes.byref(native))
        enum_fields = {"paper": Paper, "orientation": Orientation,
                       "pdf_version": PdfVersion, "compression": Compression}
        flag_fields = {"print_backgrounds", "print_fixed_elements", "include_dates",
                       "linearize", "allow_local_images", "allow_data_images"}
        string_fields = {"font_family", "css_override", "title", "author", "subject",
                         "keywords", "creator", "creation_date", "modification_date"}
        for field, value in values.items():
            if field in enum_fields:
                value = _enum_value(value, enum_fields[field], field)
            elif field in flag_fields:
                value = _flag(value, field)
            elif field in string_fields:
                value = _text(value, field, keep)
            elif field in {"text_color", "page_background"}:
                if not isinstance(value, (tuple, list)) or len(value) != 4:
                    raise TypeError("{} must contain four components".format(field))
                value = (ctypes.c_double * 4)(
                    *[_number(component, field, 0, 1) for component in value])
            elif field in {"page_width_mm", "page_height_mm", "font_size_pt"}:
                value = _number(value, field, 0.1 if field == "font_size_pt" else 0)
                if value == 0:
                    raise ValueError("{} must be positive".format(field))
            elif field in {"margin_top_mm", "margin_right_mm", "margin_bottom_mm", "margin_left_mm"}:
                value = _number(value, field, -1)
                if value < 0 and value != -1:
                    raise ValueError("{} must be -1 or nonnegative".format(field))
            elif field == "line_height":
                value = _number(value, field, 0)
            else:
                limits = {
                    "max_input_bytes": 32 * 1024 * 1024,
                    "max_image_bytes": 8 * 1024 * 1024,
                    "max_total_image_bytes": 32 * 1024 * 1024,
                    "max_image_pixels": 16 * 1024 * 1024,
                    "max_total_image_pixels": 32 * 1024 * 1024,
                    "max_image_dimension": 32768,
                }
                value = _integer(value, field, 1, limits[field])
            setattr(native, field, value)
        if native.font_family:
            try:
                family = ctypes.string_at(native.font_family).decode("utf-8")
            except UnicodeDecodeError:
                raise ValueError("font_family must be valid UTF-8")
            if not family.strip():
                raise ValueError("font_family must not be blank")
        if not native.include_dates and (native.creation_date or native.modification_date):
            raise ValueError("dates cannot be specified when include_dates is disabled")
        return native

    def _features(self, config, options, keep):
        if config is None:
            return None
        values = _mapping_values(config, PdfFeatures, "features")
        native = _NativePdfFeatures()
        self.lib.zhtml2pdf_pdf_features_init(ctypes.byref(native), ctypes.sizeof(_NativePdfFeatures))
        enum_fields = {"object_streams": ObjectStreams, "encryption": Encryption,
                       "printing": Printing, "conformance": Conformance}
        password_fields = {"user_password", "owner_password"}
        flag_fields = {"allow_copy", "allow_modify", "encrypt_metadata"}
        for field, value in values.items():
            if field in enum_fields:
                value = _enum_value(value, enum_fields[field], field)
            elif field in flag_fields:
                value = _flag(value, field)
            elif field in password_fields:
                value = _text(value, field, keep)
                if value is not None:
                    password = ctypes.string_at(value)
                    if not 1 <= len(password) <= 127 or any(byte < 32 or byte > 126 for byte in password):
                        raise ValueError("{} must be 1..127 printable ASCII bytes".format(field))
            setattr(native, field, value)
        version = options.pdf_version if options is not None else PdfVersion.AUTO
        if native.object_streams == ObjectStreams.GENERATE and version == PdfVersion.V1_4:
            raise ValueError("generated object streams require PDF 1.5 or newer")
        if native.encryption == Encryption.NONE:
            if native.user_password or native.owner_password or not native.allow_copy or \
                    not native.allow_modify or native.printing != Printing.FULL or not native.encrypt_metadata:
                raise ValueError("encryption settings require AES-256 encryption")
        else:
            if version not in (PdfVersion.AUTO, PdfVersion.V1_7, PdfVersion.V2_0):
                raise ValueError("AES-256 encryption requires PDF 1.7 or 2.0")
            if not native.user_password or not native.owner_password:
                raise ValueError("AES-256 encryption requires both passwords")
            if ctypes.string_at(native.user_password) == ctypes.string_at(native.owner_password):
                raise ValueError("user and owner passwords must differ")
        if native.conformance != Conformance.NONE:
            compatible = (PdfVersion.AUTO, PdfVersion.V1_6) if native.conformance == Conformance.PDFX_4 \
                else (PdfVersion.AUTO, PdfVersion.V1_7)
            if version not in compatible:
                raise ValueError("conformance profile requires a compatible PDF version")
            if native.conformance in (Conformance.PDFA_2B, Conformance.PDFA_2B_PDFUA_1,
                                      Conformance.PDFX_4) and \
                    native.encryption != Encryption.NONE:
                raise ValueError("PDF/A and PDF/X do not allow encryption")
        return native

    def _per_call_policy(self, config, keep):
        if config is None:
            return ctypes.byref(self._policy), None
        values = _mapping_values(config, RenderPolicy, "policy")
        native = _NativeRenderPolicy()
        status = self.lib.zhtml2pdf_render_policy_init(
            ctypes.byref(native), ctypes.sizeof(_NativeRenderPolicy))
        if status != 0:
            raise RenderError(status, "incompatible render policy ABI")
        for field in ("timeout_ms", "max_memory_bytes", "max_output_bytes", "max_nodes",
                      "max_depth", "max_pages", "strict_css", "strict_fonts",
                      "require_sandbox"):
            setattr(native, field, getattr(self._policy, field))
        native.worker_path = self._worker_path
        ranges = {
            "timeout_ms": (1, 3_600_000),
            "max_memory_bytes": (64 * 1024 * 1024, 8 * 1024 * 1024 * 1024),
            "max_output_bytes": (1024, 256 * 1024 * 1024),
            "max_nodes": (1, 1_000_000), "max_depth": (1, 256), "max_pages": (1, 10_000),
            "strict_css": (0, 1), "strict_fonts": (0, 1), "require_sandbox": (1, 1),
        }
        for field, value in values.items():
            if field == "worker_path":
                value = _text(value, field, keep)
            else:
                value = _integer(value, field, *ranges[field])
            setattr(native, field, value)
        return ctypes.byref(native), native

    @staticmethod
    def _stylesheets(stylesheets, keep):
        if stylesheets is None:
            return None, 0, ()
        if isinstance(stylesheets, dict):
            items = [(name, css) for name, css in stylesheets.items()]
        elif isinstance(stylesheets, (list, tuple)):
            items = [(item.name, item.css) if isinstance(item, LocalStylesheet) else item
                     for item in stylesheets]
        else:
            raise TypeError("stylesheets must be a mapping or sequence of LocalStylesheet values")
        if len(items) > 256:
            raise ValueError("at most 256 stylesheets are allowed")
        if sum(len(css.encode("utf-8") if isinstance(css, str) else bytes(css))
               for _, css in items if isinstance(css, (str, bytes, bytearray, memoryview))) > 16 * 1024 * 1024:
            raise ValueError("stylesheet snapshots exceed 16 MiB")
        native = (_NativeLocalStylesheet * len(items))() if items else None
        keepers = []
        names = set()
        for index, item in enumerate(items):
            if not isinstance(item, (tuple, list)) or len(item) != 2:
                raise TypeError("each stylesheet must be a (name, css) pair")
            name, css = item
            if not isinstance(name, str):
                raise TypeError("stylesheet name must be a string")
            try:
                encoded_name = name.encode("utf-8")
            except UnicodeEncodeError as error:
                raise ValueError("stylesheet name must be valid UTF-8") from error
            if not encoded_name or b"\0" in encoded_name or name.startswith("/") or \
                    "?" in name or "#" in name or "\\" in name or \
                    any(part in ("", ".", "..") for part in name.split("/")):
                raise ValueError("stylesheet name must be a canonical relative path")
            if name in names:
                raise ValueError("stylesheet names must be unique")
            names.add(name)
            if not isinstance(css, (str, bytes, bytearray, memoryview)):
                raise TypeError("stylesheet css must be a string or bytes-like object")
            try:
                css_bytes = css.encode("utf-8") if isinstance(css, str) else bytes(css)
                css_bytes.decode("utf-8")
            except (UnicodeError, UnicodeDecodeError) as error:
                raise ValueError("stylesheet css must be valid UTF-8") from error
            name_buffer = ctypes.create_string_buffer(encoded_name + b"\0")
            css_buffer = ctypes.create_string_buffer(css_bytes, max(1, len(css_bytes)))
            keepers.extend((name_buffer, css_buffer))
            native[index].name = ctypes.cast(name_buffer, ctypes.c_char_p)
            native[index].css = ctypes.cast(css_buffer, ctypes.c_void_p)
            native[index].css_size = len(css_bytes)
        keep.extend(keepers)
        return native, len(items), native

    @staticmethod
    def _resources(resources, options, keep):
        if resources is None:
            return None, 0, ()
        if isinstance(resources, dict):
            items = []
            for name, value in resources.items():
                if isinstance(value, Resource):
                    items.append(value)
                elif isinstance(value, (tuple, list)) and len(value) == 2:
                    items.append((name, value[0], value[1]))
                else:
                    raise TypeError("each resource mapping value must be a Resource or (media_type, data) pair")
        elif isinstance(resources, (list, tuple)):
            items = [(item.name, item.media_type, item.data)
                     if isinstance(item, Resource) else item for item in resources]
        else:
            raise TypeError("resources must be a mapping or sequence of Resource values")
        if len(items) > 256:
            raise ValueError("at most 256 resources are allowed")
        native = (_NativeResource * len(items))() if items else None
        keepers = []
        names = set()
        total = image_total = font_total = font_count = 0
        max_image = options.max_image_bytes if options is not None else 8 * 1024 * 1024
        max_total_image = options.max_total_image_bytes if options is not None else 32 * 1024 * 1024
        mime_token = b"!#$%&'*+-.^_`|~"
        for index, item in enumerate(items):
            if not isinstance(item, (tuple, list)) or len(item) != 3:
                raise TypeError("each resource must be a (name, media_type, data) tuple")
            name, media_type, data = item
            if not isinstance(name, str):
                raise TypeError("resource name must be a string")
            if not isinstance(media_type, str):
                raise TypeError("resource media_type must be a string")
            try:
                encoded_name = name.encode("utf-8")
                encoded_type = media_type.encode("ascii")
            except UnicodeEncodeError as error:
                raise ValueError("resource name or media_type is invalid") from error
            if not encoded_name or len(encoded_name) > 4096 or b"\0" in encoded_name or \
                    name.startswith("/") or any(char in name for char in ":\\?#") or \
                    any(part in ("", ".", "..") for part in name.split("/")):
                raise ValueError("resource name must be a canonical relative path")
            if name in names:
                raise ValueError("resource names must be unique")
            names.add(name)
            slash = encoded_type.find(b"/")
            valid_token = lambda token: token and all(
                65 <= byte <= 90 or 97 <= byte <= 122 or 48 <= byte <= 57 or byte in mime_token
                for byte in token)
            if len(encoded_type) > 1024 or slash <= 0 or slash != encoded_type.rfind(b"/") or \
                    slash + 1 == len(encoded_type) or not valid_token(encoded_type[:slash]) or \
                    not valid_token(encoded_type[slash + 1:]):
                raise ValueError("resource media_type must be a token/token MIME type")
            if not isinstance(data, (bytes, bytearray, memoryview)):
                raise TypeError("resource data must be a bytes-like object")
            data_bytes = bytes(data)
            total += len(data_bytes)
            if total > 96 * 1024 * 1024:
                raise ValueError("resource snapshots exceed 96 MiB")
            lower_type = encoded_type.lower()
            if lower_type.startswith(b"image/"):
                if not data_bytes or len(data_bytes) >= max_image:
                    raise ValueError("image resource exceeds image limits or is empty")
                image_total += len(data_bytes)
                if image_total > max_total_image:
                    raise ValueError("image resources exceed max_total_image_bytes")
            elif lower_type.startswith(b"font/") or lower_type.startswith(b"application/font-") or \
                    lower_type == b"application/vnd.ms-fontobject":
                if not data_bytes or len(data_bytes) > 16 * 1024 * 1024:
                    raise ValueError("font resource exceeds 16 MiB or is empty")
                font_total += len(data_bytes)
                font_count += 1
                if font_total > 64 * 1024 * 1024 or font_count > 32:
                    raise ValueError("font resources exceed font budgets")
            name_buffer = ctypes.create_string_buffer(encoded_name + b"\0")
            type_buffer = ctypes.create_string_buffer(encoded_type + b"\0")
            data_buffer = ctypes.create_string_buffer(data_bytes, max(1, len(data_bytes)))
            keepers.extend((name_buffer, type_buffer, data_buffer))
            native[index].name = ctypes.cast(name_buffer, ctypes.c_char_p)
            native[index].media_type = ctypes.cast(type_buffer, ctypes.c_char_p)
            native[index].bytes = ctypes.cast(data_buffer, ctypes.c_void_p)
            native[index].byte_size = len(data_bytes)
        keep.extend(keepers)
        return native, len(items), native

    def convert(self, html, options=None, features=None, policy=None, stylesheets=None,
                resources=None):
        return self._execute(False, html, options, features, policy, stylesheets, resources)

    def preflight(self, html, options=None, features=None, policy=None, stylesheets=None,
                  resources=None):
        return json.loads(self._execute(
            True, html, options, features, policy, stylesheets, resources))

    def _execute(self, preflight, html, options=None, features=None, policy=None,
                 stylesheets=None, resources=None):
        if not isinstance(html, (str, bytes, bytearray, memoryview)):
            raise TypeError("html must be a string or bytes-like object")
        try:
            data = html.encode("utf-8") if isinstance(html, str) else bytes(html)
            data.decode("utf-8")
        except UnicodeError as error:
            raise ValueError("html must be valid UTF-8") from error
        if not data:
            raise ValueError("html must not be empty")
        keep = []
        options_native = self._options(options, keep)
        features_native = self._features(features, options_native, keep)
        policy_pointer, policy_native = self._per_call_policy(policy, keep)
        sheets, sheet_count, sheets_native = self._stylesheets(stylesheets, keep)
        resources_native, resource_count, resources_holder = self._resources(
            resources, options_native, keep)
        max_input = options_native.max_input_bytes if options_native is not None else 32 * 1024 * 1024
        if len(data) >= max_input:
            raise ValueError("html is too large for max_input_bytes")
        with self._lock:
            if self._closed:
                raise RuntimeError("converter is closed")
            result = ctypes.c_void_p()
            try:
                if preflight and (resource_count or sheet_count):
                    status = self.lib.zhtml2pdf_preflight_with_resources(
                        self._task, data, len(data), sheets, sheet_count,
                        resources_native, resource_count,
                        ctypes.byref(options_native) if options_native is not None else None,
                        ctypes.byref(features_native) if features_native is not None else None,
                        policy_pointer, ctypes.byref(result))
                elif resource_count:
                    status = self.lib.zhtml2pdf_render_with_resources(
                        self._task, data, len(data), sheets, sheet_count,
                        resources_native, resource_count,
                        ctypes.byref(options_native) if options_native is not None else None,
                        ctypes.byref(features_native) if features_native is not None else None,
                        policy_pointer, ctypes.byref(result))
                elif sheet_count:
                    status = self.lib.zhtml2pdf_render_with_stylesheets(
                        self._task, data, len(data), sheets, sheet_count,
                        ctypes.byref(options_native) if options_native is not None else None,
                        ctypes.byref(features_native) if features_native is not None else None,
                        policy_pointer, ctypes.byref(result))
                elif preflight:
                    status = self.lib.zhtml2pdf_preflight(
                        self._task, data, len(data),
                        ctypes.byref(options_native) if options_native is not None else None,
                        ctypes.byref(features_native) if features_native is not None else None,
                        policy_pointer, ctypes.byref(result))
                else:
                    status = self.lib.zhtml2pdf_render(
                        self._task, data, len(data),
                        ctypes.byref(options_native) if options_native is not None else None,
                        ctypes.byref(features_native) if features_native is not None else None,
                        policy_pointer, ctypes.byref(result))
                if status != 0 and not preflight:
                    message = self.lib.zhtml2pdf_result_message(result) if result.value else None
                    raise RenderError(status, message.decode("utf-8") if message else "no diagnostic result")
                if not result.value:
                    raise RuntimeError("HTML to PDF conversion returned no result")
                if preflight:
                    report = self.lib.zhtml2pdf_preflight_json(result)
                    if not report:
                        raise RuntimeError("preflight returned no JSON report")
                    return report.decode("utf-8")
                size = self.lib.zhtml2pdf_result_pdf_size(result)
                pointer = self.lib.zhtml2pdf_result_pdf(result)
                if not pointer or size == 0:
                    raise RuntimeError("HTML to PDF conversion returned no PDF data")
                return ctypes.string_at(pointer, size)
            finally:
                # References remain local (and alive) until the native call has returned.
                _ = (keep, policy_native, sheets_native, resources_holder, data)
                if result.value:
                    self.lib.zhtml2pdf_result_free(result)
