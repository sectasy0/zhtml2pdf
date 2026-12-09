# Ruby binding

Requires Ruby 2.6+, Zig 0.17.1, the `ffi` gem, and the Linux development
dependencies listed in the [build requirements](../../README.md#requirements).
The gem compiles its native library and worker when installed.

```ruby
require 'zhtml2pdf'

converter = ZHtml2Pdf::Converter.new(
  ZHtml2Pdf.native,
  worker_path: ZHtml2Pdf.native_worker_path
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

Build the platform-independent gem from the repository root's Zig sources:

```sh
cd bindings/ruby
rake package
gem install zhtml2pdf-0.0.1.gem
```

Gem installation compiles the library and worker for the current Linux
architecture. It requires Zig 0.17.1, a C toolchain, `pkg-config`, and the
native development packages used by the project build. `ZIG` selects a
non-default Zig executable; `ZHTML2PDF_WEBKIT_PACKAGE` can select
`webkit2gtk-4.0` or `webkit2gtk-4.1`. The compiled files are installed in the
gem's native extension directory; `ZHtml2Pdf.native` and
`ZHtml2Pdf.native_worker_path` locate them automatically. The host still needs
the renderer's runtime libraries, fonts, and Linux isolation features described
in the [runtime requirements](../README.md#runtime-requirements).

## License

This gem is available under AGPL-3.0-only; see the included `LICENSE` file.
A separate commercial license is available for users who need terms that do
not meet the AGPL requirements. Contact
[pmarkiewicz0@icloud.com](mailto:pmarkiewicz0@icloud.com) to discuss it.
Commercial use is permitted under the AGPL when its terms are followed; a
commercial license is not required solely because you charge for software or
services using this gem.

## Rails

Rails applications can use `render_pdf` from controllers. The native library
and worker are bundled by compiling them during gem installation; only the
render timeout needs optional configuration:

```ruby
# config/initializers/zhtml2pdf.rb
Rails.application.config.x.zhtml2pdf.timeout_ms = 5000
```

The gem registers the PDF MIME type and installs its controller integration
when loaded by Rails. A controller can respond to both HTML and PDF requests:

```ruby
def show
  respond_to do |format|
    format.html
    format.pdf { render_pdf(template: 'reports/show', filename: 'report.pdf') }
  end
end
```

`render_pdf` renders the HTML template even when the request format is `.pdf`.
It accepts Rails `render_to_string` options such as `locals:` and `layout:`,
plus `filename:`, `disposition:` (`inline` by default), and `status:`. It
creates and closes a converter for each response. Set `library_path` or
`worker_path` in `config.x.zhtml2pdf` only to override the packaged files.