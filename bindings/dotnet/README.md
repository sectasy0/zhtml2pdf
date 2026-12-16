# C# binding

Requires .NET 8+ and the native [library](../README.md#runtime-requirements).
No additional managed runtime package is needed.
Omitted paths use `Converter.DefaultLibraryPath` and
Only `Converter.DefaultLibraryPath` is needed by default; the library starts
worker code directly. `DefaultWorkerPath` remains available for explicit
overrides.

```csharp
using var converter = new ZHtml2Pdf.Converter(
    "/opt/zhtml2pdf/lib/libzhtml2pdf.so", "/opt/zhtml2pdf/bin/zhtml2pdf");
converter.SetTimeout(5000);
string html = File.ReadAllText("report.html");
var options = new ZHtml2Pdf.PdfOptions
{
    Paper = ZHtml2Pdf.Paper.A4,
    Title = "Report",
    TextColor = [0, 0, 0, 1]
};
var features = new ZHtml2Pdf.PdfFeatures
{
    ObjectStreams = ZHtml2Pdf.ObjectStreams.Generate
};
byte[] pdf = converter.Convert(html,
    [new ZHtml2Pdf.Stylesheet("print.css", "body { font-family: sans-serif; }")],
    [new ZHtml2Pdf.Resource("assets/logo.png", "image/png", logoPng)],
    options, features);
File.WriteAllBytes("report.pdf", pdf);
```

`Convert` now returns raw `byte[]`, not Base64 text.
`Cancel()` can interrupt a render from another thread; recreate after
cancellation. `RenderException.Status` exposes the C status.
`PdfOptions`, `PdfFeatures`, and `RenderPolicy` expose every non-ABI option;
unset values retain defaults supplied by the native initializers.
`Stylesheet` snapshots its bytes and name. Managed strings and buffers remain
allocated until the native call returns; embedded NULs are rejected in C
strings. `Resource` provides immutable binary data with a MIME type; snapshot
names must be canonical relative URL paths.
At most 256 resources/stylesheets, 96 MiB of resource data, and the native
image/font budgets are accepted.
See [migration and page-counter templates](../README.md).

Run fake-backend and configured-native tests with:

```sh
dotnet run --project ZHtml2Pdf.Tests
```
