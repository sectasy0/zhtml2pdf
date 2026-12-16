# Go binding

Requires Go with cgo enabled, a C compiler and the native
[library](../README.md#runtime-requirements).
The binding dynamically loads the library; no link-time native library path is needed.
`DefaultLibraryPath()` selects the host's `.so`, `.dylib`, or `.dll`. The library
contains the worker code, so normal construction requires no external
executable.

```go
converter, err := zhtml2pdf.New("/opt/zhtml2pdf/lib/libzhtml2pdf.so")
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

All native PDF options, PDF features, and render-policy fields are available as
`PDFOptions`, `PDFFeatures`, and `RenderPolicy`. Obtain ABI-correct values from
the native initializer before changing them:

```go
options, err := converter.DefaultPDFOptions()
if err != nil {
    return err
}
options.Paper = zhtml2pdf.PaperA4
options.Title = "Annual report"

features, err := converter.DefaultPDFFeatures()
if err != nil {
    return err
}
policy, err := converter.DefaultRenderPolicy()
if err != nil {
    return err
}
pdf, err := converter.ConvertWithSettings(reportHTML, zhtml2pdf.ConversionSettings{
    Options:  &options,
    Features: &features,
    Policy:   &policy,
    Stylesheets: []zhtml2pdf.Stylesheet{{
        Name: "css/report.css",
        CSS:  cssSnapshot,
    }},
    Resources: []zhtml2pdf.Resource{{
        Name: "assets/logo.png", MediaType: "image/png", Data: logoPNG,
    }},
})
```

The convenience `ConvertWithOptions` takes the four settings arguments
directly, and `ConvertWithStylesheets` supplies named in-memory CSS snapshots
while retaining native defaults. A nil options/features/policy pointer means
the native default. Do not construct these structures with zero values; the
`StructSize` and `ABIVersion` fields are part of the ABI snapshot. A settings
policy overrides the timeout; the original `Convert` path continues to use
`SetTimeout`.
Resource names must be canonical relative URL paths and MIME types must use
`token/token` syntax. At most 256 resources/stylesheets, 96 MiB of resource
data, and the native image/font budgets are accepted.

See [migration and page-counter templates](../README.md).
