# Python binding

Install with `python3 -m pip install ./bindings/python`. Requires Python 3.6+
and the native [Linux library/worker](../README.md#runtime-requirements).
No third-party runtime dependencies are required.

```python
from pathlib import Path
from zhtml2pdf import ZHtml2Pdf

html = Path("report.html").read_text(encoding="utf-8")
with ZHtml2Pdf("/opt/zhtml2pdf/lib/libzhtml2pdf.so",
              worker_path="/opt/zhtml2pdf/bin/zhtml2pdf") as converter:
    converter.set_timeout_ms(5000)
    pdf = converter.convert(html)  # str or bytes-like HTML -> bytes
    Path("report.pdf").write_bytes(pdf)
```

Use `cancel()` from another thread to cancel an active conversion.
`RenderError.status` exposes the C status. Recreate after cancellation.
See [migration and page-counter templates](../README.md).