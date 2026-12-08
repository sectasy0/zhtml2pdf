# PHP binding

Requires PHP 8.1+ with the FFI extension enabled and the native
[Linux library/worker](../README.md#runtime-requirements).

```php
<?php
require 'bindings/php/src/zhtml2pdf.php';

$converter = new Converter(
    default_zhtml2pdf_library('/opt/zhtml2pdf/lib/libzhtml2pdf.so'),
    '/opt/zhtml2pdf/bin/zhtml2pdf'
);
try {
    $converter->setTimeoutMs(5000);
    $html = file_get_contents('report.html');
    if ($html === false) throw new RuntimeException('Cannot read report.html');
    $pdf = $converter->convert($html); // binary string, not Base64
    if (file_put_contents('report.pdf', $pdf) !== strlen($pdf)) {
        throw new RuntimeException('Cannot write report.pdf');
    }
} finally {
    $converter->close();
}
```

`cancel()` is per task and sticky; recreate the converter afterward.
Rendering is synchronous. `RenderException::$status` exposes the C status.
See [migration and page-counter templates](../README.md).