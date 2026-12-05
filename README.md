# zhtml2pdf

`zhtml2pdf` is a Zig library for converting a local HTML file to PDF with
WebKitGTK. It exports a C ABI, so the existing Node.js, PHP, Python, and Ruby
FFI bindings continue to work.

The conversion result is returned as Base64-encoded PDF data. JavaScript is
disabled by default, and printing can be customized with GTK print settings.

Bindings are available for Python, Node.js, PHP, Ruby, Go, Rust, Java, and C#.

Each binding has an independent CI job and test target:

```sh
make binding-test-python
make binding-test-node
make binding-test-php
make binding-test-ruby
make binding-test-go
make binding-test-rust
make binding-test-java
make binding-test-dotnet
```

## Requirements

- Zig 0.17.1 or newer
- GTK 3
- WebKitGTK 4.0
- `pkg-config`

WebKitGTK is a Linux port and is not available on macOS through Homebrew.
On macOS, unit tests can still be run with `zig build test`; build the shared
library and run the integration test on Linux or in a Linux container.

## Build

```sh
zig build -Doptimize=ReleaseSafe
```

This installs:

- `zig-out/lib/libzhtml2pdf.so`
- `zig-out/include/zhtml2pdf.h`

The Makefile is a convenience wrapper:

```sh
make
make test
```

Make the shared library discoverable when using an FFI binding:

```sh
export LD_LIBRARY_PATH="$PWD/zig-out/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
```

## C API

Include [zhtml2pdf.h](zhtml2pdf.h).

```c
init_zhtml2pdf();
zhtml2pdf("file:///path/to/document.html", settings_ini, css_override);

const unsigned char *encoded = zhtml2pdf_base64_content();
int encoded_size = zhtml2pdf_base64_content_size();

/* Always consume and release the result before another conversion. */
zhtml2pdf_base64_content_free();
deinit_zhtml2pdf();
```

`settings_ini` and `css_override` may be `NULL`. Only `file://` input URIs are
accepted; network schemes are rejected to prevent SSRF. `settings_ini` contains GTK
`[Print Settings]` and `[Page Setup]` key-file data. `css_override` is CSS
source injected at the user style level.

For a non-GTK application, initialize with `init_zhtml2pdf()` before converting
on the same thread. Multithreaded applications must use the dedicated GLib loop:

```c
init_loop_zhtml2pdf();
/* conversions */
deinit_loop_zhtml2pdf();
```

## Development

[![CI](https://github.com/gnudles/wkgtkprinter/actions/workflows/ci.yml/badge.svg)](https://github.com/gnudles/wkgtkprinter/actions/workflows/ci.yml)

```sh
zig build test
```

Unit tests do not require WebKitGTK. Building the shared library does require
the system WebKitGTK development package.

## Safety model

- Concurrent conversions are serialized.
- Successful output stays reserved until `zhtml2pdf_base64_content_free()`.
- Every conversion uses a random `/tmp/zhtml2pdf-*.pdf` file.
- Loading and printing time out after 60 seconds.
- Network URLs and outbound WebKit requests are blocked.
- Secondary `file://`, `data:`, and network resource requests are blocked;
  only the requested top-level HTML file may be loaded.
- Active work can be cancelled with `zhtml2pdf_cancel()`.
- The timeout can be adjusted with `zhtml2pdf_set_timeout_ms()`.

Run the WebKitGTK end-to-end conversion test with:

```sh
zig build integration-test
```

This test requires WebKitGTK and a GTK display backend. On a headless host, use
the Docker test image below, which runs the Broadway backend without Xvfb.

```sh
docker build -f Dockerfile.test -t zhtml2pdf-test .
docker run --rm zhtml2pdf-test
```

The image includes Zig 0.17.1, WebKitGTK 4.1, the GTK Broadway backend, and
Poppler utilities.
Mount the repository instead of using the source copied into the image to test
unbuilt local changes:

```sh
docker run --rm \
  --user "$(id -u):$(id -g)" \
  --env HOME=/tmp \
  --volume "$PWD:/workspace" \
  zhtml2pdf-test
```

The integration suite includes three realistic invoice fixtures: standard A4,
multi-page landscape with repeated table headers, and a modern Polish-language
layout. It validates page count, rendered text extraction, and PDF integrity
using `pdfinfo` and `pdftotext`.

Memory and concurrency diagnostics are available through:

```sh
make integration-valgrind
make integration-tsan
```

Zig 0.17 does not provide AddressSanitizer instrumentation for Zig code.
Valgrind performs the memory/error instrumentation; ThreadSanitizer covers the
race-sensitive Zig paths.