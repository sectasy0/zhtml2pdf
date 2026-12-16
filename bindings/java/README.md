# Java binding

Requires Java 17+, Maven/JNA and the native
[library](../README.md#runtime-requirements).
`new ZHtml2Pdf()` uses the host-specific library extension. Worker code is
started from that library; the two-argument constructor only overrides worker
selection for controlled deployments.

```java
import io.github.gnudles.ZHtml2Pdf;
import java.nio.file.Files;
import java.nio.file.Path;

try (var converter = new ZHtml2Pdf("/opt/zhtml2pdf/lib/libzhtml2pdf.so")) {
    converter.setTimeoutMs(5000);
    String html = Files.readString(Path.of("report.html"));
    var options = new ZHtml2Pdf.PdfOptions();
    options.paper = ZHtml2Pdf.Paper.A4;
    options.title = "Report";
    options.withTextColor(0, 0, 0, 1);
    var features = new ZHtml2Pdf.PdfFeatures();
    features.objectStreams = ZHtml2Pdf.ObjectStreams.GENERATE;
    byte[] pdf = converter.convert(html,
        List.of(new ZHtml2Pdf.Stylesheet("print.css", "body { font-family: sans-serif; }")),
        List.of(new ZHtml2Pdf.Resource("assets/logo.png", "image/png", logoPng)),
        options, features, null);
    Files.write(Path.of("report.pdf"), pdf);
}
```

`convert` now takes HTML and returns raw `byte[]`, not Base64 text.
`cancel()` can interrupt a render from another thread; recreate after
cancellation. `RenderException.status` exposes the C status.
JNA accepts an absolute library path or resolves its platform-specific name.
`PdfOptions`, `PdfFeatures`, and `RenderPolicy` expose every non-ABI option;
unset values retain defaults supplied by the native initializers.
`Stylesheet` is an immutable name/content snapshot. CSS bytes and UTF-8 names
are kept alive for the duration of the native call; embedded NULs are rejected
in C strings. `Resource` similarly carries immutable binary bytes and a MIME
type. Snapshot names must be canonical relative URL paths.
At most 256 resources/stylesheets, 96 MiB of resource data, and the native
image/font budgets are accepted.
See [migration and page-counter templates](../README.md).

Run fake-backend and configured-native tests with:

```sh
mvn -q test
```
