# Java binding

Requires Java 17+, Maven/JNA and the native
[Linux library/worker](../README.md#runtime-requirements).

```java
import io.github.gnudles.ZHtml2Pdf;
import java.nio.file.Files;
import java.nio.file.Path;

try (var converter = new ZHtml2Pdf(
        "/opt/zhtml2pdf/lib/libzhtml2pdf.so", "/opt/zhtml2pdf/bin/zhtml2pdf")) {
    converter.setTimeoutMs(5000);
    String html = Files.readString(Path.of("report.html"));
    byte[] pdf = converter.convert(html);
    Files.write(Path.of("report.pdf"), pdf);
}
```

`convert` now takes HTML and returns raw `byte[]`, not Base64 text.
`cancel()` can interrupt a render from another thread; recreate after
cancellation. `RenderException.status` exposes the C status.
JNA accepts an absolute library path or resolves its platform-specific name.
See [migration and page-counter templates](../README.md).
