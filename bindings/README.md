# Language bindings

All eight bindings use `zhtml2pdf_render`: the supervised, isolated **Loom**
renderer. They do not initialize GTK, start WebKit, or use the shared Base64
buffer.

## Migration from the WebKit bindings

- Pass **HTML content**, not a `file://` URI. Read a template and populate its
  application values before calling `convert`.
- `convert(html)` accepts one document and returns **raw PDF bytes**. Remove
  Base64 decoding and write the result in binary mode.
- The old positional INI/settings/CSS arguments are replaced by language-native
  options, PDF features and render-policy objects. Each wrapper starts with the
  C ABI's initialized defaults before applying selected overrides.
- Stylesheets can be placed in the HTML or supplied as named in-memory
  snapshots. Binary images and fonts can be supplied as named resource snapshots.
  `<link>`, `@import`, `<img src>`, CSS `url(...)` and local `@font-face`
  references resolve from these snapshots without granting the worker filesystem
  access.
- Explicitly close/dispose the converter. Python context managers, Java
  try-with-resources, .NET `using`, and Rust `Drop` also release resources.
- Cancellation is per converter, not global. **Cancellation is sticky**:
  recreate the converter to render again after `cancel`.

Native failures include the numeric C status and worker diagnostic when
available. Results are copied before native memory is freed, including cleanup
on errors; null/empty successful results are wrapper errors. No sandbox failure
causes a browser or in-process fallback.

## Runtime requirements

Binding defaults use the host library name:

| Host | Library |
| --- | --- |
| Linux | `libzhtml2pdf.so` |
| macOS | `libzhtml2pdf.dylib` |
| Windows | `zhtml2pdf.dll` |

The production library contains its matching worker image. The library
materializes that image in a private job directory and starts it as an isolated
child. Applications deploy only the shared library plus its ordinary system
runtime dependencies.
An explicit worker path remains available for controlled packaging/diagnostics.
On Linux, run as a **non-root user** with Landlock ABI 3+, seccomp,
pidfds, and `close_range` (normally Linux 6.2+). macOS uses Seatbelt; Windows
uses a mandatory Job Object and runs each worker in an AppContainer with no
capabilities.
No display server is required.
See [build requirements](../README.md#requirements) and
[deployment](../docs/deployment.md).

Configure an override worker path using trusted application configuration only,
never document/user-controlled input.
All wrappers expose PDF options, PDF features, local stylesheet snapshots,
binary resource snapshots and every render-policy field; see each language's
README for its idiomatic request type. Resources carry a canonical relative
name, MIME type and binary byte buffer. Timeout setters accept
**1..3,600,000 milliseconds**; omitted policy
limits use native defaults, including mandatory isolation. The library admits
at most four workers; an exhausted admission budget reports status 2 (`BUSY`).

Every wrapper also exposes `preflight`, accepting the same settings, stylesheet
snapshots and resources as conversion. It returns a versioned report with
`ok`, render `status`, page/CSS/font/form counts and structured issues without
retaining PDF bytes.

PDF/A-2b, PDF/UA-1 and PDF/X-4 are selected with the `conformance` field on PDF features
and the language-native `Conformance`/equivalent enum. PDF/A and PDF/X forbid
encryption. PDF/X-4 is currently unavailable pending a printer color workflow;
PDF/A/PDF/UA use PDF 1.7/AUTO.
Conformance profiles reject interactive AcroForm controls; use ordinary output
for fillable documents.
PDF/UA requires `<html lang>`, a document title and nonempty `alt` text for
informative images; decorative images may use `alt=""`.

Each converter serializes renders. Python, Ruby, Go, Rust, Java and .NET allow
another thread to cancel a running render; closing waits for the render to
finish. In Node.js use `convertAsync` to keep the event loop available for
`cancel`, and await its settlement before `close` (active close reports `BUSY`).
PHP offers synchronous rendering and per-task cancellation; it does not add an
asynchronous execution mechanism.

## HTML templates and page counters

Fill business placeholders first, then pass the resulting HTML to the binding:

```html
<!doctype html>
<html>
<head><style>
body { font-family: sans-serif; }
header { position: fixed; top: -24pt; left: 0; }
footer { position: fixed; bottom: -24pt; left: 0; }
</style></head>
<body>
<header>Project: Example report</header>
<h1>Prepared report</h1>
<p>The application has already substituted its values here.</p>
<footer>
  Page <span class="page-number"></span> of <span class="page-count"></span>
  Copy <span class="page-number"></span> / <span class="page-count"></span>
</footer>
</body>
</html>
```

The renderer substitutes current/total page values into header/footer HTML
before layout for each page. Fixed headers/footers repeat on every page; reserve
sufficient page margins for them. All counter occurrences are populated. These special
classes work **only inside `<header>` or `<footer>`**, not in body content.
See the [rendering guide](../docs/rendering.md) for the supported HTML/CSS
profile, embedded images, tables and pagination.

## Resource bundle example

The caller reads trusted assets and passes their bytes explicitly. The binding
never opens a document URL in the worker:

```text
stylesheets:
  assets/report.css

resources:
  assets/logo.png        image/png
  assets/fonts/report.ttf font/ttf
```

CSS may then use `url(./logo.png)` or `url(./fonts/report.ttf)` while remaining
inside the in-memory snapshot namespace. Missing, duplicate, traversal, invalid
MIME and over-budget entries fail before or during rendering according to
language-native error handling. Remote URLs are not fetched.

## Installation and examples

- [Python](python/README.md): `bytes`
- [Node.js](nodejs/README.md): `Buffer`, synchronous or Promise-based rendering
- [PHP](php/README.md): binary `string`
- [Ruby](ruby/README.md): binary `String`
- [Go](go/README.md): `[]byte`
- [Rust](rust/README.md): `Vec<u8>`
- [Java](java/README.md): `byte[]`
- [.NET](dotnet/README.md): `byte[]`

The [binding test guide](../docs/contributing.md#binding-tests) covers portable
wrapper tests and real native/ABI tests for all eight languages.

## Barcodes and QR codes

Barcode payloads are ordinary HTML boxes; wrappers do not need a separate API:

```html
<div class="barcode barcode-code128" data-value="INV-2026-001" style="width:180pt;height:48pt"></div>
<div
  class="barcode barcode-qr"
  data-value="https://example.com/report"
  data-ecc="m"
  data-alt="QR code to the report"
  style="width:96pt;height:96pt">
</div>
```

The native renderer draws every symbology supported by Zint, including linear,
postal, GS1, QR/MicroQR, Data Matrix, PDF417/MicroPDF417, Aztec, MaxiCode and
DataBar variants. Numeric Zint IDs are accepted with `data-symbology="<id>"` or
`barcode-id-<id>`. See [the rendering guide](../docs/rendering.md#barcode-and-qr-elements)
for class aliases and `data-*` options.
