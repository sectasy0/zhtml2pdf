# zhtml2pdf

**The era of needing a fucking web browser to print a PDF has ENDED!**

**A native HTML-to-PDF renderer for documents, written in zig with a C API.**

Use it for invoices, reports, proposals, technical documents and other printable
HTML templates. The native engine, **Loom**, handles document layout, text,
tables, images and pagination without starting a browser or a GUI.
It implements a document-oriented HTML/CSS profile, not the entire web platform.
JavaScript is not executed.

The native renderer also supports barcode and QR elements, AcroForm controls,
and PDF/A-2b and PDF/UA-1 structural output. PDF/X-4 requests are currently
rejected pending a printer color workflow. Public preflight returns a versioned
JSON report without retaining PDF bytes. Conformance modes share one preflight
path and intentionally reject incompatible options such as encryption or
interactive forms.

## Licensing

zhtml2pdf is available under the GNU Affero General Public License v3.0 only
(AGPL-3.0-only); see [LICENSE](LICENSE). A separate commercial license is
available for users who need terms that do not meet the AGPL requirements.
Contact [pmarkiewicz0@icloud.com](mailto:pmarkiewicz0@icloud.com) to discuss it.

The AGPL permits commercial use subject to its terms, so a separate commercial
license is not required solely because you charge for software or services
that use this project.

## Requirements

- **Linux (x86_64 or aarch64), macOS, and Windows** can build and run the
  supervised renderer with matching native dependencies. Linux provides the
  strongest containment (Landlock, seccomp and pidfds). macOS uses Seatbelt
  plus POSIX resource limits. Windows uses Job Objects and process supervision,
  and starts inside an AppContainer with no capabilities. The AppContainer
  receives write access only to the private job directory; dependency modules
  and runtime data are read/execute-only.
- **Zig 0.17.1** and a C compiler for your application.
- **pkg-config**, Lexbor 3.0.1, Pango/PangoCairo, Cairo, GdkPixbuf/GTK 3, Fontconfig,
  librsvg, QPDF and Zint, including development headers when building.
- Fonts covering the scripts used in your documents.
- On Linux, the native C API requires a non-root worker, Landlock ABI 3+,
  seccomp, pidfds and `close_range` (normally Linux 6.2+). macOS runs the
  Seatbelt-confined non-root worker. Windows rejects elevated workers unless
  its trusted launcher identifies an elevated GitHub Actions AppContainer, and
  assigns every worker to a mandatory Job Object.

### Linux (Ubuntu 24.04)

```sh
sudo apt-get update
sudo apt-get install --yes build-essential cmake pkg-config \
  cmake libgtk-3-dev librsvg2-dev libqpdf-dev \
  libzint-dev \
  fonts-dejavu-core fonts-noto-core fonts-noto-cjk fonts-urw-base35 fonts-droid-fallback
sudo sh tests/install_lexbor.sh /usr/local
sudo ldconfig
zig build -Doptimize=ReleaseSafe -Dcpu=baseline
```

Install Zig separately. The install output includes the public header and the
self-contained shared library under `zig-out/lib`. A standalone worker remains
under `zig-out/bin` for explicit override and diagnostics; normal bindings do
not need to locate or package it. The library starts the worker image embedded
in itself as an isolated child process on every supported operating system.

### macOS

For portable unit and binding tests, install Zig 0.17.1 and the language
toolchains you use. Native dependency development uses Homebrew:

```sh
brew install pkgconf gtk+3 lexbor librsvg qpdf pango cairo fontconfig zint
```

Build with the same `zig build` command used on Linux. The binding default names
are `libzhtml2pdf.dylib` and `zhtml2pdf`. The worker is confined by Seatbelt;
address-space limiting is not enforced because macOS rejects `RLIMIT_AS`, while
CPU, output-file, open-descriptor and core-dump limits remain active.

### Windows

Install Zig 0.17.1 and the desired language toolchains. For UCRT64 native
dependency development with MSYS2, use:

```sh
pacman -S --needed mingw-w64-ucrt-x86_64-pkgconf \
  mingw-w64-ucrt-x86_64-cmake mingw-w64-ucrt-x86_64-ninja \
  mingw-w64-ucrt-x86_64-gtk3 \
  mingw-w64-ucrt-x86_64-librsvg mingw-w64-ucrt-x86_64-qpdf \
  mingw-w64-ucrt-x86_64-pango mingw-w64-ucrt-x86_64-cairo \
  mingw-w64-ucrt-x86_64-fontconfig \
  mingw-w64-ucrt-x86_64-zint
```

From an MSYS2 UCRT64 shell, install the pinned Lexbor build into UCRT64:

```sh
PATH=/ucrt64/bin:$PATH CMAKE_GENERATOR=Ninja sh tests/install_lexbor.sh /ucrt64
```

Then build Zig with
`-Dtarget=x86_64-windows-gnu`. The binding default names are `zhtml2pdf.dll`
and `zhtml2pdf.exe`. A mandatory Job Object limits worker lifetime, memory,
CPU and child creation. Windows also launches the worker in an AppContainer
without capabilities, adding filesystem write and network isolation while
allowing only read/execute access required by native dependencies.

**Transition note:** The default shared library and worker do not require or link
WebKitGTK or JavaScriptCore. Legacy WebKit C exports are omitted by default.
Comparison-only builds can opt in with `-Dwebkit=true -Dwebkit-package=webkit2gtk-4.1`
and the WebKitGTK development package. Integration tests enable their own
comparison backend without adding it to the installed native library.
No display, Broadway or Xvfb is needed for native rendering.

## Basic C API usage

Use **`zhtml2pdf_render()`** for all native rendering. It accepts UTF-8 HTML
bytes, runs Loom in a supervised, isolated worker, and returns an independently
owned **raw PDF**. No GTK initialization or Base64 decoding is needed.
Isolation is mandatory; it cannot be disabled or silently bypassed.

```c
#include <stdio.h>
#include "zhtml2pdf.h"

int main(void) {
    zhtml2pdf_render_policy policy;
    if (zhtml2pdf_render_policy_init(&policy, sizeof(policy)) != ZHTML2PDF_OK) {
      fprintf(stderr, "Incompatible render policy ABI\n");
      return 1;
    }

    const unsigned char html[] = "<h1>Native report</h1><p>Rendered by Loom.</p>";
    zhtml2pdf_render_result* result = NULL;
    zhtml2pdf_status status = zhtml2pdf_render(NULL, html, sizeof(html) - 1, NULL, NULL, &policy, &result);
    if (status != ZHTML2PDF_OK || result == NULL) {
      const char* message = zhtml2pdf_result_message(result);
      fprintf(stderr, "Render status %d: %s\n", (int)status, message != NULL ? message : "No diagnostic result");
      zhtml2pdf_result_free(result);
      return 1;
    }

    const unsigned char* pdf = zhtml2pdf_result_pdf(result);
    size_t size = zhtml2pdf_result_pdf_size(result);
    int ok = pdf != NULL && size > 0 && fwrite(pdf, 1, size, stdout) == size && fflush(stdout) == 0;
    zhtml2pdf_result_free(result);
    if (!ok) {
      fprintf(stderr, "Cannot write PDF\n");
      return 1;
    }

    return 0;
}
```

Save this as `example.c`, then compile and run on Linux:

```sh
cc -std=c11 -Izig-out/include example.c -Lzig-out/lib -lzhtml2pdf -o example
export LD_LIBRARY_PATH="$PWD/zig-out/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
./example > output.pdf
```

Results remain valid across other calls until `zhtml2pdf_result_free()`.
Embed images as data URIs or inline SVG, or pass named binary resource snapshots
through the [resource bundle API](docs/c-api.md#resource-bundle-snapshots).
The same in-memory bundle can provide local CSS backgrounds and `@font-face`
files without filesystem access in the worker. See the C API guide for
configuration, cancellation and the transitional WebKit comparison route.
There is no direct in-process native C rendering route.

The isolated path is the production-oriented API; outstanding native-library
[diagnostic gates](docs/deployment.md#remaining-diagnostic-gate) mean it is not
yet a blanket production certification.

## Documentation

- [Language bindings and migration to the native renderer](bindings/README.md)
- [C API and result ownership](docs/c-api.md)
- [Renderer capabilities and PDF options](docs/rendering.md)
- [Architecture and modules](docs/architecture.md)
- [Contributing, tests and previews](docs/contributing.md)
- [Isolation, deployment and operational limits](docs/deployment.md)
- [Roadmap to 1.0 production readiness](roadmap.md)