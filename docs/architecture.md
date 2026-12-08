# Architecture

[README](../README.md) | [C API](c-api.md) | [Contributing](contributing.md)

## Design

zhtml2pdf separates document layout, PDF finalization and process supervision.
**Loom is the native renderer**, not a browser wrapper. It parses HTML with
libxml2, shapes text with Pango, and paints PDF pages with Cairo. GdkPixbuf and
librsvg provide image decoding; QPDF finalizes the generated document.

The public C API has two rendering routes:

```text
Supervised HTML byte span
  C API -> Maestro -> private job -> worker process
                                  -> Sentinel limits/isolation
                                  -> Loom -> Cairo PDF -> QPDF
         <- independent raw PDF, status, diagnostics and metrics

WebKit comparison document URI
  C API -> shared-result lock -> WebKitGTK printing -> QPDF -> Base64 result
```

Native rendering always follows the supervised route. WebKit is comparison-only
and never an automatic fallback. Direct Loom regression helpers exist only in
test builds, are not exported to C, and cannot be used by production callers.

## Modules

| Module | Responsibility |
| --- | --- |
| [main.zig](../src/main.zig) | Two public C rendering exports and ABI guards. Owns WebKit's shared result/lock/cancellation state; exposes independent native task/result handles. Direct native regression helpers are test-only. |
| [loom.zig](../src/loom.zig) | HTML parsing, the supported CSS cascade, document layout, text shaping, tables, images, pagination and repeated page furniture. Paints pages and records policy diagnostics. |
| [stencil.zig](../src/stencil.zig) | Default render options, page/typography/image settings, PDF feature structs and validation. Keeps optional PDF features separate to preserve the existing options ABI. |
| [images.zig](../src/images.zig) | Image-source resolution, embedded data decoding, confined local paths, image budgets, raster decoding and SVG handles. Owns loaded image resources. |
| [metadata.zig](../src/metadata.zig) | QPDF finalization: sets `Producer` to `zhtml2pdf`, handles date removal, PDF versions, compression, object streams, linearization and AES-256/R6. |
| [maestro.zig](../src/maestro.zig) | Policy validation, private jobs, bounded worker admission, process spawning, deadline/cancellation supervision, result loading and aggregate metrics. Uses pidfds for owned-child signalling and reaps workers. |
| [worker.zig](../src/worker.zig) | Single-job native executable. Reads the request, removes its credential-bearing JSON file, applies limits/isolation, renders and writes the raw PDF and report. Local image files are disabled in this route. |
| [sentinel.zig](../src/sentinel.zig) | Linux containment: inherited descriptor closure, resource limits, Landlock filesystem rules and seccomp syscall restrictions. Imported directly by the worker and Zig sandbox probe. |
| [prism.zig](../src/prism.zig) | Explicitly unsandboxed developer diagnostic executable. Runs the native path under memory/race tools and clears Pango/Cairo/Fontconfig caches at process shutdown. Never used as a production fallback. |
| [temporary.zig](../src/temporary.zig) | Unique temporary PDF paths, cleanup and URI checks for WebKit comparisons and internal regression tests. It is not the worker sandbox. |
| [file_io.zig](../src/file_io.zig) | Bounded file reads, writes and deletion through Zig I/O. |
| [base64.zig](../src/base64.zig) | Base64 sizing and encoding for the shared-result API. |
| [test_runner.zig](../src/test_runner.zig) | Shared Zig test output and per-test allocator/I/O lifecycle. Reports passes, skips, failures, logged errors and leaks; not part of the rendering API. |
| [native.h](../src/native.h) | System declarations translated for the native worker, Prism, Sentinel and sandbox probe, without WebKit headers. |
| [c.h](../src/c.h) | System declarations for the current combined shared library, including the temporary comparison backend. |
| [webkit.zig](../src/webkit.zig) | Transitional WebKitGTK comparison renderer and its GTK/GLib lifecycle. Not the recommended application renderer; planned for removal. |

The source of the public interface is [zhtml2pdf.h](../zhtml2pdf.h).
Removing direct native rendering exports intentionally changes the available
C entry points; options structs retain their existing layouts.
Zig callers use `api.maestro`; `api.production` remains a compatibility alias.
Renaming a module does not change exported C function names or struct layouts.

## Native rendering stages

1. Validate the document URI/options and read the input within its byte budget.
2. Parse the HTML tree, metadata and supported styles. In the supervised path,
   inspect DOM depth/node counts before recursive layout work.
3. Resolve inherited styles, shape text and calculate document boxes.
4. Place content on pages, paginate text/tables and paint repeated headers/footers.
5. Paint text, vectors and decoded images onto a Cairo PDF surface.
6. Finalize with QPDF and return either encoded or raw bytes according to the API.

Styles, decoded resources and layouts belong to their render operation.
The native engine does not initialize GTK or execute JavaScript.
Font fallback and shaping depend on the installed native libraries and fonts.
See [the supported profile](rendering.md) rather than assuming browser behavior.

## Worker lifecycle and IPC

Maestro creates a private `0700` directory for each admitted job. Its request
contains HTML, options, PDF features and policy as JSON. This is an **internal
protocol**, not a stable public integration API.

The worker starts with a minimal environment and no inherited non-stdio file
descriptors. It removes `request.json` before document processing, since PDF
passwords may be present. After installing the requested policy, it writes:

- `input.html`: the private HTML snapshot;
- `raw.pdf`: Cairo's intermediate document;
- `output.pdf`: the finalized PDF;
- `report.json`: status and bounded diagnostics.

The parent bounds report/PDF reads, collects timing/RSS, and cleans the known
job files and directory. A waiter thread owns reaping; deadline/cancellation
signals target the child through a pidfd, avoiding PID-reuse races.

There are at most four active workers per library instance. Excess requests
return `BUSY`; there is no unbounded internal queue or automatic retry.
The application owns backpressure and overall service resource limits.

## Build boundaries

[build.zig](../build.zig) produces the shared library, public header and normal
renderer by default. The `zhtml2pdf` target builds only the standalone native renderer;
`prism` builds the diagnostic executable explicitly.
The [Zig sandbox probe](../tests/security_probe.zig) imports Sentinel directly
and verifies descriptor closure and denied filesystem/network/process operations.

The combined library still links WebKitGTK because the transitional comparison
C exports remain present. This does **not** mean native calls initialize or use
WebKit. Removing that dependency is a future migration, not a completed change.

The single [Dockerfile](../Dockerfile) shares its pinned native runtime base and
Zig toolchain across targets. `test` is the default target with WebKit comparison
and quality tools; `zhtml2pdf` copies only the built native executable into the
runtime base, without WebKit or build/test tooling.

## Repository layout

- [src/](../src/): implementation and native declaration boundaries.
- [tests/integration.zig](../tests/integration.zig): actual PDF/ABI/policy checks.
- [tests/fixtures/](../tests/fixtures/): document, typography and image fixtures.
- [tests/baselines/](../tests/baselines/): versioned pixel references and manifest.
- [tests/production_quality.py](../tests/production_quality.py): corpus workloads,
  visual regression, mutation/soak metrics and Prism memory diagnostics.
- [tests/reporting.py](../tests/reporting.py): common terminal status/diagnostic
  formatting for Python checks and external test suites.
- [bindings/](../bindings/): language wrappers with their own tests/documentation;
  do not assume every wrapper exposes the newer supervised API.
- [docs/](./): user, contributor and operational documentation.

Security boundaries and remaining diagnostic gates are described in
[deployment](deployment.md); architecture alone is not a production certification.
