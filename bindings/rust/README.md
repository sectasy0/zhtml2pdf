# Rust binding

Requires Cargo and the native [Linux library/worker](../README.md#runtime-requirements).
The binding dynamically loads the library with `libloading`.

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
See [migration and page-counter templates](../README.md).
