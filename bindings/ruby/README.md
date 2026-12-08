# Ruby binding

Requires Ruby 2.6+, the `ffi` gem (`gem install ffi`), and the native
[Linux library/worker](../README.md#runtime-requirements).

```ruby
require 'zhtml2pdf'

converter = ZHtml2Pdf::Converter.new(
  ZHtml2Pdf.native('/opt/zhtml2pdf/lib/libzhtml2pdf.so'),
  worker_path: '/opt/zhtml2pdf/bin/zhtml2pdf'
)
begin
  converter.timeout_ms = 5000
  html = File.read('report.html', encoding: 'UTF-8')
  File.binwrite('report.pdf', converter.convert(html))
ensure
  converter.close
end
```

`convert` returns a binary String, not Base64. The native call releases the GVL,
so another thread can call `cancel`. Close explicitly; cancellation is sticky
and requires a fresh converter. `RenderError#status` exposes the C status.
See [migration and page-counter templates](../README.md).