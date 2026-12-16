# PHP binding

Requires PHP 8.1+ with the FFI extension enabled and the native
[native library](../README.md#runtime-requirements).
`default_zhtml2pdf_library_path()` selects the host-specific
`.so`/`.dylib`/`.dll`. Worker code is started from the library and no executable
path is needed unless an explicit override is desired.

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
    $options = new PdfOptions([
        'paper' => ZHTML2PDF_PAPER_A4,
        'orientation' => ZHTML2PDF_ORIENTATION_PORTRAIT,
        'title' => 'Annual report',
        'print_backgrounds' => true,
    ]);
    $features = new PdfFeatures([
        'encryption' => ZHTML2PDF_ENCRYPTION_AES_256,
        'user_password' => 'reader-password',
        'owner_password' => 'owner-password',
    ]);
    $pdf = $converter->convert(
        $html,
        options: $options,
        features: $features,
        stylesheets: ['css/report.css' => file_get_contents('css/report.css')],
        resources: [new Resource(
            'images/logo.png', 'image/png', file_get_contents('logo.png')
        )]
    ); // binary string, not Base64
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

`PdfOptions`, `PdfFeatures`, and `RenderPolicy` are public typed configuration
objects (associative arrays are also accepted). They expose every corresponding
C ABI field except the managed `struct_size` and `abi_version` values. Options
and features start from `zhtml2pdf_pdf_options_init()` and
`zhtml2pdf_pdf_features_init()`; a policy starts from
`zhtml2pdf_render_policy_init()`. Pass settings in the constructor as defaults,
or to each `convert()` call to override them.

PDF option fields cover paper/orientation, dimensions and margins, font family,
font size/line height, RGBA text/page colors, fixed/background printing, CSS
override, PDF metadata and dates, version/compression/linearization, image/input
limits, and local/data-image flags. Feature fields cover object streams,
encryption/passwords, copy/modify/printing permissions, and metadata
encryption. Policy fields cover timeout, memory/output limits, node/depth/page
limits, strict CSS/fonts, sandbox requirement, and worker path. `require_sandbox`
must remain enabled. Passwords must be distinct, printable ASCII strings of
1..127 bytes and are only valid with AES-256 encryption.

Stylesheet keys are document-relative names and values are CSS byte strings.
At most 256 named sheets and 16 MiB of CSS are accepted. Names and borrowed C
strings must not contain NUL; stylesheet contents must also be NUL-free. The
worker receives snapshots and never reads caller files.

Binary resources use `LocalResource` (also available as `Resource`) or
`[name, media_type, data]` arrays; mapping names to `[media_type, data]` is
also supported. Data is a binary-safe PHP string retained for the call.
Names must be canonical relative paths, MIME text must use `token/token`
syntax, and at most 256 resources/96 MiB are accepted. Native image and font
budgets remain authoritative.