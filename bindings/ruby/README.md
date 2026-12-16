# Ruby binding

Requires Ruby 2.6+, Zig 0.17.1, the `ffi` gem, and the Linux development
dependencies listed in the [build requirements](../../README.md#requirements).
The gem compiles and installs the host-specific library with worker code for
library-originated child processes.
macOS and Windows use the platform default library name. macOS uses
Seatbelt confinement; Windows combines AppContainer isolation with no
capabilities and mandatory Job Object supervision.

```ruby
require 'zhtml2pdf'

converter = ZHtml2Pdf::Converter.new(ZHtml2Pdf.native)
begin
  converter.timeout_ms = 5000
  html = File.read('report.html', encoding: 'UTF-8')
  options = ZHtml2Pdf::PdfOptions.new(
    paper: ZHtml2Pdf::Paper::A4,
    title: 'Annual report',
    print_backgrounds: true
  )
  features = ZHtml2Pdf::PdfFeatures.new(
    encryption: ZHtml2Pdf::Encryption::AES_256,
    user_password: 'reader-password',
    owner_password: 'owner-password'
  )
  File.binwrite('report.pdf', converter.convert(
    html,
    options: options,
    features: features,
    stylesheets: {
      'css/report.css' => File.read('css/report.css', encoding: 'UTF-8')
    },
    resources: [
      ZHtml2Pdf::LocalResource.new(
        'images/logo.png', 'image/png', File.binread('logo.png')
      )
    ]
  ))
ensure
  converter.close
end
```

`convert` returns a binary String, not Base64. The native call releases the GVL,
so another thread can call `cancel`. Close explicitly; cancellation is sticky
and requires a fresh converter. `RenderError#status` exposes the C status.
See [migration and page-counter templates](../README.md).

For local stylesheet links, pass explicitly read CSS snapshots:

```ruby
pdf = converter.convert(html, stylesheets: {
  'css/report.css' => File.read('css/report.css', encoding: 'UTF-8')
})
```

Provide imported stylesheets as separate entries; their names are relative to
the HTML document. The isolated worker cannot read caller files. Rails
`render_pdf` accepts the same `stylesheets:` hash and `resources:`.

Binary `LocalResource` (also `Resource`) values accept a name, MIME type, and
binary String; `[name, media_type, data]` arrays and name-to-`[media_type,
data]` Hashes are also accepted. Names must be unique canonical relative paths
and MIME types must use `token/token` syntax. At most 256 resources and 96 MiB
are accepted. Native image/font limits remain authoritative, while borrowed
buffers remain alive through the render call.

`PdfOptions`, `PdfFeatures`, and `RenderPolicy` are public FFI-typed
configuration objects; Hash settings with the same field names are also
accepted. They cover every C ABI field except the managed `struct_size` and
`abi_version` values. Each render begins with native defaults from
`zhtml2pdf_pdf_options_init()` and `zhtml2pdf_pdf_features_init()`, and each
policy begins with `zhtml2pdf_render_policy_init()`. Settings may be supplied
as converter defaults (`options:`, `features:`, `policy:`) or per `convert()`.
The old `timeout_ms=` setter remains available.

PDF options include all page, margin, font, color, printing, CSS, metadata,
PDF version/compression, and resource/image-limit fields. PDF features include
object streams, encryption/passwords, permissions, and metadata encryption.
Policy includes timeout, memory/output, node/depth/page limits, strict CSS/font
flags, sandbox requirement, and worker path. `require_sandbox` must remain
enabled. Passwords are distinct printable ASCII strings of 1..127 bytes and
are only valid with AES-256 encryption.

Stylesheet names and all borrowed C strings must not contain NUL. CSS contents
must also be NUL-free and valid UTF-8. At most 256 named snapshots and 16 MiB of
total CSS are accepted; individual names are limited to 4096 bytes. Buffers
remain owned by the binding until the native render returns.

For an existing wkhtmltopdf template, enable its print geometry in the HTML:

```html
<style>
  @page { size: A4; margin: 10mm; -loom-print-profile: wkhtmltopdf; }
</style>
```

This opt-in profile also applies to Rails `render_pdf`. It uses native Loom,
not a WebKit subprocess. Without it, native print geometry is unchanged.
Keep the original checkbox/background assets rather than replacing them with
text-box CSS workarounds. See the [print-profile reference](../../docs/rendering.md#legacy-wkhtmltopdf-print-profile)
for font dependencies, shrinking and compatibility limits.

Build the platform-independent gem from the repository root's Zig sources:

```sh
cd bindings/ruby
rake package
gem install zhtml2pdf-0.0.1.gem
```

Gem installation compiles the library and its worker support for the current
architecture. It requires Zig 0.17.1, a C toolchain, `pkg-config`, and the
native development packages used by the project build. `ZIG` selects a
non-default Zig executable. WebKitGTK is not required: gem installation explicitly
builds the native-only library. The compiled files are installed in the gem's
native extension directory; `ZHtml2Pdf.native` locates the library. The optional
`ZHtml2Pdf.native_worker_path` remains for explicit standalone-worker overrides.
The host still needs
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
plus `filename:`, `disposition:` (`inline` by default), `status:`, and the
`stylesheets:`, `pdf_options:`, `pdf_features:`, and `render_policy:` render
settings. It creates and closes a converter for each response. Set `library_path` or
`worker_path` in `config.x.zhtml2pdf` only to override the packaged files.