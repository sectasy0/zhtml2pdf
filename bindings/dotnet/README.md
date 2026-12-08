# C# binding

Requires .NET 8+ and the native [Linux library/worker](../README.md#runtime-requirements).
No additional managed runtime package is needed.

```csharp
using var converter = new ZHtml2Pdf.Converter(
    "/opt/zhtml2pdf/lib/libzhtml2pdf.so", "/opt/zhtml2pdf/bin/zhtml2pdf");
converter.SetTimeout(5000);
string html = File.ReadAllText("report.html");
byte[] pdf = converter.Convert(html);
File.WriteAllBytes("report.pdf", pdf);
```

`Convert` now returns raw `byte[]`, not Base64 text.
`Cancel()` can interrupt a render from another thread; recreate after
cancellation. `RenderException.Status` exposes the C status.
See [migration and page-counter templates](../README.md).
