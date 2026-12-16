# Rust binding

Requires Cargo and the native [library](../README.md#runtime-requirements).
The library starts its worker code without requiring an external executable.
The binding dynamically loads the library with `libloading`.
`Converter::new()` and `Converter::open()` use host-specific defaults;
`open_with_worker` preserves an explicitly supplied custom path.

```rust
let converter = zhtml2pdf::Converter::open_with_worker(
    "/opt/zhtml2pdf/lib/libzhtml2pdf.so",
    Some("/opt/zhtml2pdf/bin/zhtml2pdf"),
)?;
converter.set_timeout(5000)?;
let html = std::fs::read_to_string("report.html").map_err(|error| error.to_string())?;
let pdf = converter.convert(&html)?;
std::fs::write("report.pdf", pdf).map_err(|error| error.to_string())?;
converter.close()?;
```

`convert` now returns `Result<Vec<u8>, String>` containing raw PDF bytes.
Errors retain native status/diagnostics. `cancel()` can interrupt rendering
from another thread; recreate after cancellation. `Drop` releases the task;
explicit `close()` also reports cleanup errors.

`PdfOptions`, `PdfFeatures`, and `RenderPolicy` cover every field in the native
structures. Always start from ABI-initialized values:

```rust
let mut options = converter.default_pdf_options()?;
options.paper = zhtml2pdf::Paper::A4;
options.title = "Annual report".into();
let features = converter.default_pdf_features()?;
let policy = converter.default_render_policy()?;

let settings = zhtml2pdf::ConversionSettings {
    options: Some(options),
    features: Some(features),
    policy: Some(policy),
    stylesheets: vec![zhtml2pdf::Stylesheet {
        name: "css/report.css".into(),
        css: css_snapshot,
    }],
    resources: vec![zhtml2pdf::Resource {
        name: "assets/logo.png".into(),
        media_type: "image/png".into(),
        data: logo_png,
    }],
};
let pdf = converter.convert_with_settings(&html, &settings)?;
```

`None` selects a native default for that options/features/policy component.
`convert_with_options` takes borrowed components directly and
`convert_with_stylesheets` adds named in-memory snapshots. `struct_size` and
`abi_version` are ABI fields, so do not construct these structures from zero
values. An explicit settings policy owns its timeout; legacy `convert` keeps
using `set_timeout`.
Resource names must be canonical relative URL paths and MIME types must use
`token/token` syntax. At most 256 resources/stylesheets, 96 MiB of resource
data, and the native image/font budgets are accepted.

See [migration and page-counter templates](../README.md).
