# Go binding

Requires Go with cgo enabled, a C compiler and the native
[Linux library/worker](../README.md#runtime-requirements).
The binding dynamically loads the library; no link-time native library path is needed.

```go
converter, err := zhtml2pdf.NewWithWorker(
    "/opt/zhtml2pdf/lib/libzhtml2pdf.so", "/opt/zhtml2pdf/bin/zhtml2pdf")
if err != nil {
    return err
}
html, err := os.ReadFile("report.html")
if err == nil {
    var pdf []byte
    pdf, err = converter.Convert(string(html))
    if err == nil {
        err = os.WriteFile("report.pdf", pdf, 0600)
    }
}
closeErr := converter.Close()
if err != nil {
    return err
}
return closeErr
```

`Convert` now takes HTML and returns `([]byte, error)`, not a Base64 string.
`SetTimeout(5000)` configures milliseconds. `Cancel()` can interrupt rendering
from another goroutine and returns an error; recreate after cancellation.
Native failures are `*RenderError` with `Status` and `Message`.
See [migration and page-counter templates](../README.md).
