# Node.js binding

Run `npm ci --prefix bindings/nodejs` to install Koffi.
Koffi replaces `ffi-napi`, which does not build with current Node.js releases.
The native renderer still requires the [Linux library/worker](../README.md#runtime-requirements).

```javascript
const fs = require('node:fs');
const { Converter } = require('./zhtml2pdf');

async function main() {
  const converter = new Converter({
    libraryPath: '/opt/zhtml2pdf/lib/libzhtml2pdf.so',
    workerPath: '/opt/zhtml2pdf/bin/zhtml2pdf',
  });
  try {
    converter.setTimeoutMs(5000);
    const html = fs.readFileSync('report.html', 'utf8');
    const pdf = await converter.convertAsync(html);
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

The constructor now accepts an options object rather than a library directly.
See [migration and page-counter templates](../README.md).
