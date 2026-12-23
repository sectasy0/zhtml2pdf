# Contributing and testing

[README](../README.md) | [Architecture](architecture.md) | [Deployment](deployment.md)

## Development setup

Use Zig 0.17.1. Renderer builds/tests require Linux and the native development
packages listed in [README requirements](../README.md#requirements).
For contributor tools on Ubuntu, also install:

```sh
sudo apt-get install --yes python3 poppler-utils valgrind libgtk-3-bin
```

Portable Zig unit tests can run on macOS/Windows. Use Docker for renderer tests:

```sh
docker build --target test -t zhtml2pdf-test .
```

The single [Dockerfile](../Dockerfile) shares the pinned base and Zig toolchain.
Its default/final target is `test`; the separate `zhtml2pdf` target produces the
browser-free runtime described in [deployment](deployment.md#standalone-image).

Run commands from the repository root. The image uses a non-root user, required
by the mandatory native sandbox. Bind-mount the checkout to retain builds/previews and test
current sources instead of an older image copy.
If a Linux checkout is not writable by the container UID, add
`--user "$(id -u):$(id -g)" -e HOME=/tmp`, using a non-root host user.
Do not run preview-writing test suites concurrently against the same checkout.

## Formatting and unit tests

```sh
zig fmt --check build.zig src tests
zig build test
git diff --check
```

`zig fmt build.zig src tests` applies formatting.
Unit targets cover Base64, file I/O, temporary-path/URI helpers and shared CSS
syntax scanning without native renderer dependencies.

The Python quality/reporting tests use the standard library. Their runner
regression cases also use Zig; these cases are explicitly skipped if Zig is absent:

```sh
python3 tests/test_production_quality.py
```

## Test output

All Zig tests use the shared [test runner](test_runner.zig):

```text
[RUN] 1/7 integration.test.production worker returns independent PDFs and a real C ABI
[PASS] integration.test.production worker returns independent PDFs and a real C ABI
[SUMMARY] integration: passed=7 failed=0 skipped=0 total=7
```

Python tests and quality checks use the same `RUN`, `PASS`, `FAIL`, `SKIP` and
`SUMMARY` tags. Warnings remain visible as `WARN`; subprocess diagnostics and
tracebacks are retained. Errors, logged Zig errors and allocator leaks still fail
the command. Unit suites run sequentially so their output does not interleave.
Consecutive identical Zig warnings are grouped with a repetition count.
Verbose mode prints every warning separately.

Detailed progress is off by default. Enable it with:

```sh
zig build integration-test -Dtest-verbose=true -Dwebkit-package=webkit2gtk-4.1
make test ZIG_TEST_FLAGS=-Dtest-verbose=true
```

Make test targets use [reporting.py](../tests/reporting.py) to label output from
external runtimes and preserve their exit codes. They require Python 3.
`make test` runs both portable Zig units and Python quality/reporting checks.
The Docker default uses the same reporting without compiler `--verbose` noise.

Quality checks print human-readable metrics by default. For automation, use
`--json`; stdout contains the original JSON report shape and status/diagnostics
go to stderr. `manifest` always prints JSON.

```sh
python3 tests/production_quality.py soak --samples 1000 --json > soak.json
```

## Native renderer and worker tests

No display, Broadway or Xvfb is needed. An invalid GTK backend helps catch
accidental GUI initialization.

```sh
docker run --rm -v "$PWD:/workspace" -e GDK_BACKEND=invalid \
  --entrypoint sh zhtml2pdf-test -c '
    set -eu
    zig build integration-test -Dwebkit-package=webkit2gtk-4.1 \
      -Dintegration-test-filter="fast renderer"
    zig build integration-test -Dwebkit-package=webkit2gtk-4.1 \
      -Dintegration-test-filter="PDF features"
    zig build integration-test -Dwebkit-package=webkit2gtk-4.1 \
      -Dintegration-test-filter="production worker"
  '
```

On Linux with dependencies installed, the inner `zig build` commands can run
directly. `-Dintegration-test-filter` selects test names, not modules.
Keep these selector strings consistent with the build/CI configuration.
The `fast renderer` group uses internal, test-only Loom helpers for detailed
layout regressions; it does not expose another C rendering route. C options and
PDF-feature ABI checks render through the same isolated API as applications.

Tests inspect actual PDFs using extracted text, word coordinates, page sizes,
counts, sampled colors, metadata and password rejection. Worker cases also
cover limits/recovery, strict diagnostics, Unicode, actual inherited descriptor
closure, deadlines, active cancellation, independent results and C ABI usage.
Worker cases also verify that disabling the sandbox is rejected without a PDF.

The `wkhtmltopdf` test selector covers the opt-in legacy print profile, including
overflow-dependent scaling, rounded page geometry, automatic pagination and page
counters. Its claim-form fixture is synthetic and contains no customer data.
Reference coordinates come from patched-Qt wkhtmltopdf 0.12.6.1, not WebKitGTK.
Qt is an offline comparison oracle only and is not required by the test suite or
the production image. Keep the original/native fixture assertions as well, so
compatibility changes cannot silently change the default print profile.

The `compatibility` selector covers float exclusion, flex/grid placement,
generated text, embedded CSS/fonts, justification, fragmentation, transforms,
background layers and positioned painting order. These tests inspect text
coordinates and raster pixels, including explicit failures for blocked resources.
This group also compares flex/grid coordinates with WebKitGTK and therefore
requires Broadway, like the full suite below.

## Transitional comparison suite

WebKitGTK exists **only for comparison during migration** and is planned for
removal. It is not the recommended application renderer. CI runs its functional
integration and comparison tests normally, but Valgrind and TSan checks target
only the native renderer and supervisor. The current integration test
executable still links WebKitGTK, even when running only native tests.
The installed library and worker do not. To explicitly build the legacy shared
library, use `zig build -Dwebkit=true -Dwebkit-package=webkit2gtk-4.1`;
C callers must define `ZHTML2PDF_ENABLE_WEBKIT` to expose legacy declarations.
The full current suite includes these comparisons:

```sh
docker run --rm -v "$PWD:/workspace" zhtml2pdf-test
```

The image runs unit/integration tests and starts Broadway automatically.
It does not use Xvfb. Without a mount it tests the source copied at image build
time and discards generated previews when the container exits.

For a local Linux comparison run:

```sh
broadwayd :5 &
server=$!
trap 'kill "$server" 2>/dev/null || true' EXIT
export GDK_BACKEND=broadway BROADWAY_DISPLAY=:5
zig build integration-test -Dwebkit-package=webkit2gtk-4.1
```

## PDF previews and visual regression

Previews are generated under `tests/previews/`:

- `native/`: own-renderer invoices, advanced documents, option/feature variants,
  repeated PNG logos, Unicode examples, and focused layout, painting, pagination
  and PDF-navigation feature previews;
- `webkit/`: transitional reference output;
- `index.html`: dark, editorial print catalogue and side-by-side comparison gallery.
- `languages.html`: focused Arabic/Hebrew RTL, Chinese, Japanese, Korean, Hindi,
  Thai and Georgian comparison gallery (also selectable from `index.html`).
- `page-counters.html`: native current/total-page counter test gallery, with PDFs
  in `native/page-counters/`. Includes 12 pages, automatic text/table pagination,
  disabled furniture, non-fixed headers/footers and supervised worker limits.
  A four-page project report includes populated source HTML,
  a PNG logo, vector chart, KPI cards, 36 budget rows and recommendations.
  Four three-page project-report variants show repeated furniture, first-page
  headers, last-page footers and both restrictions together. The gallery links
  to the populated HTML for the combined variant, which is selected by default.
  A one-page executive brief and an automatically paginated handover plan
  demonstrate the first-page header and last-page footer without counters.
  These functional previews are separate from the approved pixel-baseline corpus.
- `index.html`: the showcase catalog includes annual reports, research papers,
  technical guides, product brochures, proposals, operations dashboards,
  standard/modern/multipage invoices, claim forms, branded reports, page-counter
  reports, first/last-page furniture and Unicode output. Focused documents also
  cover extended layout, painting/stacking, board-style pagination and a
  native-only navigation report with active links, hierarchical bookmarks and a
  generated, paginated table of contents. Native-only entries hide the WebKit
  pane rather than attempting a nonexistent comparison.
- `native/preview-claim-form.pdf` and `webkit/preview-claim-form.pdf`:
  a synthetic claim form with absolute legends, percentage-width tables,
  inline checkbox backgrounds, small text and a signature. The fixture contains
  no production customer data. Its geometry checks cover the implemented
  positioning/inline behavior, not pixel parity with legacy Qt wkhtmltopdf.
- `native/preview-claim-form-qt.pdf`: the same anonymous fixture with the
  opt-in legacy print profile. Qt reference anchors are checked to 0.01 pt
  vertically; percentage-column positions allow up to 0.65 pt horizontally
  (approximately one legacy CSS pixel). This is not a pixel-identical baseline.

Regenerate the focused layout, painting and pagination feature PDFs on Linux
with the GTK/Broadway environment above:

```sh
zig build integration-test -Dwebkit-package=webkit2gtk-4.1 \
  -Dintegration-test-filter="feature previews"
```

The test writes Native and WebKit PDFs and verifies supported CSS in strict
mode, key document content, page counts and first/last-page counters.
The focused set also emits
`preview-feature-conformance.pdf`, a native-only PDF/A-2b specimen. Its test
checks QPDF validity, XMP identification, the embedded ICC output intent and
embedded fonts. A separate PDF/A-2b + PDF/UA-1 version of the same structured
document is written to
`tests/previews/native/conformance/preview-feature-conformance-ua.pdf` by the
PDF/UA structured-preview test. It is not part of the visual baseline corpus
and currently fails independent PDF/UA validation. The separate image specimen
tests tagged structure, language, page tab order and alternative text.
WebKit does not generate these files.

Regenerate the claim-form pair with `-Dintegration-test-filter="claim form"`
using the GTK/Broadway environment above. The Docker images include
`fonts-urw-base35` so Arial can resolve to Nimbus Sans, and
`fonts-droid-fallback` for the legacy CJK fallback. Applications must install the same fonts as their reference
environment; missing fonts can change wrapping and pagination.

Regenerate the page-counter previews on Linux with:

```sh
zig build integration-test -Dwebkit-package=webkit2gtk-4.1 \
  -Dintegration-test-filter="page counters"
zig build integration-test -Dwebkit-package=webkit2gtk-4.1 \
  -Dintegration-test-filter="page furniture"
zig build integration-test -Dwebkit-package=webkit2gtk-4.1 \
  -Dintegration-test-filter="limits "
```

The language corpus contains two pages per language for each backend, with
paragraph wrapping, tables, mixed Latin references/numbers and explicit page
breaks. Tests check native `strict_fonts=1`, actual script text, embedded Noto
font names, page bounds/counts and RTL anchor placement. The two backends need
not produce pixel-identical text shaping or geometry.
Script text is checked on each page after Unicode compatibility normalization
and removal of PDF-inserted bidi controls/spacing; missing letters are not filled in.
The comparison-only WebKit Hindi PDF paints the Devanagari clusters, but
`pdftotext` loses some of their characters. Its test accepts only the complete
source text or the explicitly recorded sample/heading extraction, with a visible
warning for the latter. Loom must always preserve the complete sample/heading.
The gallery also flags this limitation. Both backends mirror RTL table columns;
tests cover inherited/overridden table direction, merged cells and nested LTR
tables, separately from RTL text shaping/alignment. These comparisons are not
a claim of complete browser-layout parity.

To regenerate just these language pairs:

```sh
docker run --rm -v "$PWD:/workspace" --entrypoint sh zhtml2pdf-test -c '
  set -eu
  broadwayd :5 &
  server=$!
  trap '\''kill "$server" 2>/dev/null || true'\'' EXIT
  export GDK_BACKEND=broadway BROADWAY_DISPLAY=:5
  zig build integration-test -Dwebkit-package=webkit2gtk-4.1 \
    -Dintegration-test-filter="language previews"
'
```

Open `tests/previews/languages.html` after the run. The full suite refreshes the
main gallery too. `fonts-noto-core` provides the non-CJK script families;
`fonts-noto-cjk` supplies the SC/JP/KR font faces. Both are installed by the test
image. Adding a language expands the native visual corpus and requires reviewed
new baselines, not deletion or silent approval of existing references.

Generated previews are ignored; pixel references in
[tests/baselines/](../tests/baselines/) are versioned.
Encrypted feature previews use public demo passwords `test-only-reader` and
`test-only-owner`. Never use them for real documents.

After generating the complete corpus, run:

```sh
docker run --rm -v "$PWD:/workspace" --entrypoint python3 \
  zhtml2pdf-test tests/production_quality.py visual
```

Every native preview page is checked, including page counts and corpus membership.
Defaults allow at most 0.1% changed pixels beyond a per-channel tolerance of 2.
Failures save expected/actual rasters under `tests/previews/regression/`.
Package/font/configuration hashes must match the baseline environment.

Environment/corpus drift fails rather than silently approving output.
Review the PDFs before explicitly running `visual --update` in the approved
environment and committing the updated baselines/manifest. WebKit comparison
is not pixel parity and must not replace own-renderer regression checks.

### Independent PDF profile validation

Install the [veraPDF CLI](https://docs.verapdf.org/install/) separately and
generate the integration previews first. Validate both profiles explicitly for
the combined image specimen:

```sh
python3 tests/validate_conformance.py \
  --pdfa tests/previews/native/preview-feature-conformance.pdf \
  --pdfa tests/previews/native/preview-feature-conformance-image.pdf \
  --pdfua tests/previews/native/preview-feature-conformance-image.pdf \
  --pdfua tests/previews/native/conformance/preview-feature-image-labelledby.pdf \
  --pdfua tests/previews/native/conformance/preview-feature-image-self-labelledby.pdf \
  --pdfua tests/previews/native/conformance/preview-feature-image-nested-labelledby.pdf \
  --pdfua tests/previews/native/conformance/preview-feature-image-embedded-alt.pdf \
  --pdfua tests/previews/native/conformance/preview-feature-image-embedded-svg-title.pdf \
  --pdfua tests/previews/native/conformance/preview-feature-hidden-graphics.pdf \
  --pdfua tests/previews/native/conformance/preview-feature-svg-title.pdf
```

The representative structured specimen can also be checked with `--pdfua
tests/previews/native/conformance/preview-feature-conformance-ua.pdf`; this
check currently fails because some drawing operations are not tagged.
Use `--validator /path/to/verapdf` if the executable is not on `PATH`.
Missing tools, missing files, failed checks and malformed reports fail the
command. These are sample-specific machine checks, not certification or a
substitute for reading-order and assistive-technology review. veraPDF does not
validate PDF/X-4. For a separate, experimental check, install
[`proof-pdf`](https://github.com/release-art/proofpress) 0.5.0 in an isolated
environment and use the same runner:

```sh
python3 tests/validate_conformance.py --pdfx path/to/sample.pdf
```

Use `--pdfx-validator /path/to/proof-pdf` if needed. Warnings are printed even
when the validator passes; review them with the printer. The runner requires
the expected PDF/X-4 report and rejects errors and incomplete results.
The tool is alpha software; its result is not certification or a substitute
for the printer's preflight. PDF/X-4 generation is currently disabled because
its previous output failed this check, as described in
[Rendering](rendering.md#pdfx-4).
Complex PDF/UA output still has known gaps described in
[Rendering](rendering.md#pdfa-2b-and-pdfua-1).

## Mutation and soak workloads

These exercise the supervised C API and require the installed library (the
worker is embedded). Generate the corpus first; workload warmup verifies its
fixtures.

```sh
docker run --rm -v "$PWD:/workspace" --entrypoint sh zhtml2pdf-test -c '
  set -eu
  zig build -Doptimize=ReleaseSafe -Dcpu=baseline -Dwebkit-package=webkit2gtk-4.1
  python3 tests/production_quality.py fuzz --samples 1000 --seed 2026
  python3 tests/production_quality.py soak --samples 10000
'
```

Fuzzing uses reproducible mutations and retains unexpected cases under
`tests/previews/fuzz-failures/`. Expected input/profile/resource rejections are
not counted as crashes.
Soak accepts only successful renders and enforces a parent-RSS growth budget.
Submission and timing storage are bounded; reports include throughput, p95/p99
and peak worker RSS.

For a longer run, use `soak --duration-seconds 7200`.
Record results on your deployment hardware; tooling for a two-hour run is not
evidence that one has already passed. `manifest` prints the package/font hashes.

## Memory and race diagnostics

Required supervisor checks:

```sh
docker run --rm -v "$PWD:/workspace" --entrypoint sh zhtml2pdf-test -c '
  set -eu
  GDK_BACKEND=invalid zig build integration-test -Dwebkit-package=webkit2gtk-4.1 \
    -Dsanitize-thread=true -Dintegration-test-filter="production worker"
  zig build production-valgrind -Dcpu=baseline -Dwebkit-package=webkit2gtk-4.1
'
```

Use the test image's checksum-pinned Valgrind 3.28 with the local
`pidfd_send_signal` wrapper and `glibctls` ownership patches. Upstream 3.28 still lacks that syscall wrapper;
an unpatched version cannot verify worker termination on ARM64.
On Linux, install it with `sudo sh tests/install_valgrind.sh` after installing
`build-essential bzip2 curl libc6-dbg patch`. The debug symbols are needed for
Valgrind's dynamic-linker interception, especially on ARM64.
The patch forwards the real kernel syscall;
it does not replace pidfds or weaken worker isolation.
The `glibctls` heuristic validates glibc's DTV capacity, header and every module's
data/allocation-base pair. It recognizes owned TLS buffers referenced after their
allocation header, including joined threads' cached stacks. Installer regressions
require live TLS to be clean and genuine orphan/malformed-pointer cases to retain
exit code 99; no leak kinds or errors are suppressed.
`production-valgrind` now runs all seven worker tests, including deadlines,
cancellation, sandbox probes and admission limits. Keep `-Dcpu=baseline`.
Zig 0.17 does not provide ASan instrumentation for Zig code.

Prism checks native-library behavior without the production isolation/limits:

```sh
docker run --rm -v "$PWD:/workspace" --entrypoint sh zhtml2pdf-test -c '
  set -eu
  zig build prism -Dcpu=baseline -Dwebkit-package=webkit2gtk-4.1
  python3 tests/production_quality.py memory
'
```

**Prism is unsandboxed: use trusted synthetic fixtures only.**
It is neither installed by a normal build nor selected as a fallback.
The strict annual/Unicode Prism fixtures and all 48 native TSan cases pass in the
rebuilt diagnostic image. Broader WebKit verification remains a
[separate gate](deployment.md#remaining-diagnostic-gate); native results do not
certify unpatched production dependencies.
The `native-diagnostics` image rebuilds librsvg with Rust 1.85, applies the
GTK print-memory and pixman ARM64 stack fixes, and provides TSan-instrumented
GLib/Fontconfig/Pango/HarfBuzz at `/opt/native-tsan/lib`:

```sh
docker build --target native-diagnostics -t zhtml2pdf-native-diagnostics .
docker run --rm --entrypoint sh zhtml2pdf-native-diagnostics -c '
  GDK_BACKEND=invalid zig build integration-test -Dcpu=baseline -Dwebkit-package=webkit2gtk-4.1 \
    -Dsanitize-thread=true -Dtsan-library-path=/opt/native-tsan/lib \
    -Dintegration-test-filter="fast renderer"
'
```

The `native-diagnostic-toolchain` stage caches dependency builds separately from
the project sources. Cantarell is installed for upstream Pango tests and removed
afterward so the image retains the approved visual baseline's font environment.
Run deadline-sensitive suites without competing dependency compiler workloads.

The separate `webkit-diagnostics` stage builds the instrumented WebKit stack and
its helpers with the experimental browser patches. The equivalent local build
passed all 66 browser-inclusive integration tests under TSan twice; a fresh build
of this Docker stage has not yet been verified. This is a long, resource-intensive
build and does not imply the complete WebKit Memcheck gate is clean.

Instrumented tests export their TSan runtime for these shared libraries.
`tsan-library-path` sets executable-local library search paths, not a process
environment inherited by WebKit helpers. Direct dependency entries retain the
instrumented libraries even when only a transitive dependency uses them.
It requires `sanitize-thread=true` and does not change the production worker.
External PDF inspection tools run without `LD_LIBRARY_PATH` in TSan builds;
they are uninstrumented processes, not part of the renderer's race check.
Do not export this dependency path globally or use it for production workers.
The generic `integration-valgrind`/`integration-tsan` Make targets cover the
broader suite and can encounter native/tool limitations; use the focused targets
above for supervisor verification.

The diagnostic Cargo wrapper disables optimization only for `regex-syntax`.
Its safe counted-repetition parser reproduces Memcheck's undefined-value report
in a standalone Rust program at optimization levels 1 and 3, but not at level 0.
The optimized ARM64 conditional select can choose between equal, defined values
using flags from an unused enum payload; Memcheck propagates those flags' taint.
This diagnostic profile avoids that instrumentation artifact without suppressing
memory errors. It does not certify the optimized dependency build as clean.
Pango font maps own and join their private workers before destroying caches.
Queued jobs retain their patterns/configuration without deferring final map
disposal onto detached workers. Prism does not destroy
Cairo/Fontconfig process-global caches while those jobs may still be running.
Mutable Fontconfig patterns and interned Pango languages retain allocation-base
pointers; immutable serialized font caches retain their existing offset format.
The librsvg/regex maps use their existing ordered-map implementations, with a
locked local Cargo dependency so the build actually consumes the patched source.
Dependency worker-lifetime regressions run under both strict Memcheck and TSan.

## Binding tests

[Makefile](../Makefile) defines independent wrapper tests:

| Runtime/toolchain | Target |
| --- | --- |
| Python | `make binding-test-python` |
| Node.js | `make binding-test-node` |
| PHP | `make binding-test-php` |
| Ruby | `make binding-test-ruby` |
| Go | `make binding-test-go` |
| Rust/Cargo | `make binding-test-rust` |
| Java/Maven | `make binding-test-java` |
| .NET SDK | `make binding-test-dotnet` |

On Linux, macOS, or Windows, run all fake-backend suites together with:

```sh
make binding-test-fake
```

The equivalent direct command is
`python bindings/tests/test_native.py --fake`. It does not load a native
library, create the worker, or validate sandbox behavior. CI runs this portable path plus `zig build test` on macOS and Windows, then
builds native artifacts and smoke-tests the real Python binding. macOS also
runs the confinement probe.

Install only the toolchain/dependencies needed for the selected wrapper, following
its documentation under [bindings/](../bindings/).
Wrapper tests do not replace actual native PDF/ABI checks.

For Node.js, install the locked dependencies first:
`npm ci --prefix bindings/nodejs`. Ruby requires the `ffi` gem. Java tests
resolve JNA/JUnit through Maven; Rust tests resolve `libloading` through Cargo.

On a supported host with all eight toolchains, run:

```sh
npm ci --prefix bindings/nodejs
make binding-test-native ZIG_TEST_FLAGS=-Dwebkit-package=webkit2gtk-4.1
```

This builds the current library and runs every binding suite against it.
The standalone worker exists for explicit overrides, but is not required by the
runner. [The native runner](../bindings/tests/test_native.py) verifies raw PDF
bytes, preserved UTF-8 text, sticky task cancellation and a two-page
[shared HTML fixture](../bindings/tests/page-counters.html). `pdftotext` checks
current/total counters in the header and both footer occurrences on each page.
It requires Poppler utilities and never disables worker isolation.

For two-stage/container builds, `.NET` tests can be built separately with
`dotnet build bindings/dotnet/ZHtml2Pdf.Tests -o /path/to/tests`. Then pass
`--dotnet-dll /path/to/tests/ZHtml2Pdf.Tests.dll` to the native runner; it runs
the compiled tests using the runtime without SDK initialization. Actual rendering must run as a non-root user on Linux/macOS and as a
non-elevated no-capability AppContainer on Windows. GitHub Actions permits the
elevated runner token because the trusted launcher still creates that
no-capability AppContainer.

Individual suites enable their native cases when `ZHTML2PDF_LIBRARY`,
`ZHTML2PDF_FIXTURE` and `ZHTML2PDF_OUTPUT` point to the library, fixture and
writable output directory. `ZHTML2PDF_WORKER` is optional and exists only for
testing an explicit standalone-worker override. Without the required variables
the portable wrapper cases still run; the native runner always configures them.
See [binding migration and examples](../bindings/README.md).

Portable fake-backend execution is intentionally not equivalent to native
rendering. Linux remains responsible for the full WebKit comparison and
Landlock/seccomp diagnostics. macOS CI performs a real render and Seatbelt
probe; Windows CI performs a real render with AppContainer and Job Object
supervision.

## Changes and CI

Keep changes scoped, preserve C struct sizes/exported behavior, and add focused
tests for introduced/fixed behavior. Reuse existing fixtures/helpers.
Update the appropriate guide when changing options, ownership or supported CSS.

[CI](../.github/workflows/ci.yml) checks formatting, units, native PDFs, WebKit
functional comparisons, worker supervision, mutation/soak workloads, visual
baselines and bindings. Valgrind and TSan run only the native renderer and
supervisor tests, not the WebKit suite. Direct native dependency diagnostics run
separately on manual dispatch and remain unsuppressed failures pending investigation.
