# Node.js binding

Run `npm ci --prefix bindings/nodejs` to install Koffi.
Koffi replaces `ffi-napi`, which does not build with current Node.js releases.
The native renderer requires the [shared library](../README.md#runtime-requirements);
it starts the worker code without an external executable path.
Omitted paths follow the host OS: `.so` on Linux, `.dylib` on macOS, and `.dll`
on Windows.

```javascript
const fs = require('node:fs');
const { Converter, PdfOptions, PdfVersion, Resource } = require('./zhtml2pdf');

async function main() {
  const converter = new Converter({
    libraryPath: '/opt/zhtml2pdf/lib/libzhtml2pdf.so',
  });
  try {
    converter.setTimeoutMs(5000);
    const html = fs.readFileSync('report.html', 'utf8');
    const pdf = await converter.convertAsync(html, {
      options: new PdfOptions({
        title: 'Quarterly report',
        pdf_version: PdfVersion.V2_0,
      }),
      stylesheets: { 'css/report.css': 'p { color: #333 }' },
      resources: [new Resource(
        'images/logo.png', 'image/png', fs.readFileSync('logo.png')
      )],
    });
    fs.writeFileSync('report.pdf', pdf);
  } finally {
    converter.close();
  }
}
main().catch(error => { console.error(error); process.exitCode = 1; });
```

Both `convert(html)` and `convertAsync(html)` accept a string or Buffer and
return raw PDF Buffers (the latter through a Promise). Use `convertAsync` when
cancellation from the event loop is needed. Call `cancel()` and await the
pending Promise before closing; cancellation requires a fresh converter for
subsequent renders. `RenderError.status` exposes the C status.

Both conversion methods also accept `{ options, features, policy, stylesheets, resources }`
as a second argument. A `PdfOptions` object or plain options object is accepted
directly. `PdfOptions`, `PdfFeatures`, and `RenderPolicy` expose every native
field; omitted values retain native initializer defaults. For convenience,
plain objects may replace the typed classes. `LocalStylesheet` entries,
`[name, css]` pairs, `Map`, or object maps may supply stylesheet snapshots.
Names are unique canonical relative paths (maximum 256 snapshots/16 MiB).
`Resource` (also exported as `LocalResource`) accepts a name, MIME type, and
Buffer/typed-array data. `[name, media_type, data]` entries, `Map`, and object
maps are also accepted. Resource names are canonical relative paths; MIME text
must use `token/token` syntax. At most 256 resources and 96 MiB total are
accepted, with binary-safe buffers retained through synchronous and asynchronous
native calls. Native image/font budgets remain authoritative.

`Paper`, `Orientation`, `PdfVersion`, `Compression`, `ObjectStreams`,
`Encryption`, and `Printing` export the numeric C enum values. UTF-8, NUL use
in C strings, numeric ranges, flags, password rules, and basic object shape are
validated before native calls. Borrowed buffers remain alive for asynchronous
calls as well.

The constructor now accepts an options object rather than a library directly.
See [migration and page-counter templates](../README.md).
