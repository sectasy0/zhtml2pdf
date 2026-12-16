# Python binding

Install with `python3 -m pip install ./bindings/python`. Requires Python 3.6+
and the native [library](../README.md#runtime-requirements).
No third-party runtime dependencies are required.
Omitted paths use `libzhtml2pdf.so`/`libzhtml2pdf.dylib`/`zhtml2pdf.dll`.
Worker code is started from the library; only an explicit worker override is
preserved separately.

```python
from pathlib import Path
from zhtml2pdf import LocalResource, PdfOptions, PdfVersion, ZHtml2Pdf

html = Path("report.html").read_text(encoding="utf-8")
with ZHtml2Pdf("/opt/zhtml2pdf/lib/libzhtml2pdf.so",
              worker_path="/opt/zhtml2pdf/bin/zhtml2pdf") as converter:
    converter.set_timeout_ms(5000)
    options = PdfOptions(title="Quarterly report", pdf_version=PdfVersion.V2_0)
    pdf = converter.convert(html, options=options,
                            stylesheets={"css/report.css": "p { color: #333 }"},
                            resources=[LocalResource(
                                "images/logo.png", "image/png",
                                Path("logo.png").read_bytes())])
    Path("report.pdf").write_bytes(pdf)
```

`PdfOptions`, `PdfFeatures`, and `RenderPolicy` expose every corresponding C
struct field while leaving omitted fields at native initializer defaults.
Keyword configurations may also be dictionaries. Pass configurations
per conversion with `convert(html, options=..., features=..., policy=...,
stylesheets=...)`. Stylesheets accept a name-to-CSS mapping or
`LocalStylesheet` pairs; CSS may be UTF-8 text or bytes-like data. Names must
be unique canonical relative paths. At most 256 snapshots and 16 MiB are
accepted.
Binary resource snapshots accept `Resource`/`LocalResource` values, triples,
or mappings from a name to `(media_type, data)`. Resource bytes remain binary
safe and are borrowed only for the duration of the native call. Resources need
unique canonical relative names and valid `token/token` MIME text. At most 256
resources and 96 MiB total are accepted; native image/font and aggregate
budgets remain authoritative.

Integer enums are exported as `Paper`, `Orientation`, `PdfVersion`,
`Compression`, `ObjectStreams`, `Encryption`, and `Printing`.
Strings, colors, flags, numeric ranges, password rules, stylesheet shape,
and UTF-8 are validated before entering native code. Borrowed string and CSS
buffers remain alive through the call.

Use `cancel()` from another thread to cancel an active conversion.
`RenderError.status` exposes the C status. Recreate after cancellation.
See [migration and page-counter templates](../README.md).