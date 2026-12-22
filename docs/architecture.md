# Architecture

[README](../README.md) | [C API](c-api.md) | [Contributing](contributing.md)

## Design

zhtml2pdf separates document layout, PDF finalization and process supervision.
**Loom is the native renderer**, not a browser wrapper. It parses HTML5 with
Lexbor, shapes text with Pango, and paints PDF pages with Cairo. GdkPixbuf and
librsvg provide image decoding; QPDF finalizes the generated document.

The default public C API exposes supervised rendering. A comparison build
(`-Dwebkit=true`) additionally exposes the legacy route:

```text
Supervised HTML byte span
  C API -> Maestro -> private job + embedded worker image -> worker process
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
| [main.zig](../src/main.zig) | Native C exports and ABI guards. The production library embeds the matching worker artifact. WebKit's legacy exports and shared result/lock/cancellation state are compiled only in comparison builds; native task/result handles remain independent. Direct native regression helpers are test-only. |
| [loom/loom.zig](../src/loom/loom.zig) | Render orchestration, stylesheet collection and cascade order, document layout, text shaping, pagination and painting. Owns per-render state and policy diagnostics. |
| [loom/style.zig](../src/loom/style.zig) | Internal computed style, page, geometry and decoration value types, including inheritance and length resolution. |
| [loom/css.zig](../src/loom/css.zig) | CSS declaration iteration, validation and application, including page settings and supported value parsers. |
| [loom/css_syntax.zig](../src/loom/css_syntax.zig) | Shared bounded CSS delimiter scanning, splitting and comment removal; independent of the renderer and native libraries. |
| [loom/local_stylesheets.zig](../src/loom/local_stylesheets.zig) | Resolves local stylesheet snapshot names and relative imports without accessing the filesystem. |
| [loom/media.zig](../src/loom/media.zig) | Print media-type and page-geometry query matching and unsupported-query detection. |
| [loom/selectors.zig](../src/loom/selectors.zig) | Selector validation, specificity and DOM matching, including pseudo-elements. Does not own the DOM or apply declarations. |
| [loom/dom.zig](../src/loom/dom.zig) | Shared Lexbor parsing, DOM, attribute, text, cloning, serialization and memory helpers used by Loom and the selector engine. |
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
| [test_runner.zig](../tests/test_runner.zig) | Shared Zig test output and per-test allocator/I/O lifecycle. Reports passes, skips, failures, logged errors and leaks; not part of the rendering API. |
| [native.h](../src/native.h) | System declarations translated for the native worker, Prism, Sentinel and sandbox probe, without WebKit headers. |
| [c.h](../src/c.h) | System declarations for opt-in WebKit comparison builds and integration tests. Default builds use native.h instead. |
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

### Loom's internal boundaries

The render operation owns the document; Loom orchestrates the pipeline and owns
the arena, images, font configuration and Cairo/Pango resources. The CSS module
parses and applies declarations to the shared style model; Loom controls cascade
ordering and diagnostics. The selector module only inspects Lexbor nodes and
returns match results and specificity. Shared DOM helpers copy text and
attributes into GLib-owned memory where longer lifetimes are required.
CSS and style strings can reference stylesheet or arena memory and must not
outlive the render operation. These modules are internal Zig implementation
details, not new public C or binding APIs.

An initial stylesheet pass collects page geometry independent of viewport media
conditions; page size declarations within viewport-dependent
queries cannot change that geometry. Explicit paper options still take priority.
CSS scanning shares quote, escape and nesting handling across stylesheet rules,
selector lists, declarations, gradients and background layers. It bounds nesting
to 128 levels. Invalid scanned syntax fails explicitly, while unsupported CSS
features continue to follow the rendering policy's diagnostics.

Layout, fragmentation and painting still share Loom's renderer state; the
split does not claim that those stages are independent or change their order.
The current stacking pass is limited to single-page contexts and selected
positioned descendants, plus buffered multi-page replay for positive and
zero-level positioned stacking items in eligible documents. Negative-level
root items and negative descendants of replayed stacking items or transparent
normal-flow owners are replayed behind in-flow content. Backgrounds and
borders on decorated normal-flow owners replay with their page fragments,
including negative stacking owners and root backgrounds. Transformed stacking
items are replayed across pages, including when taller than a printable page;
eligible positioned opacity/isolation contexts can span pages and are
composited per page. Root-element opacity is composited as one group for
single-page documents; paginated root-opacity documents remain unsupported.
Eligible fixed `z-index` items are replayed at the same viewport position on
each buffered page and clipped at page edges, even when taller than a page.
Fixed opacity/isolation contexts without an explicit `z-index` join the root
stacking order at the auto level.
Direct fixed children of transformed blocks use that block as their containing
block. In buffered multi-page documents, the child is painted only on the page
containing its transformed owner; nested transformed ancestors and general
positioned-element fragmentation remain unsupported.
Fixed page-counter furniture, including z-indexed fixed stacking items, is
refreshed for each buffered page.
`page-break-before` and `page-break-after` are honored on positive and negative
stacking items in normal flow. `page-break-inside: avoid` keeps positive and
negative normal-flow stacking items together when they fit on a page. Text
layouts in positive and negative normal-flow items are fragmented across
buffered pages with their widow/orphan constraints. Oversized avoid items
remain unsupported.
Break controls on absolutely positioned and fixed boxes are ignored.
Tall absolute-positioned text boxes are replayed and clipped across buffered
pages. Normal-flow break controls inside replayed stacking boxes are scheduled
before replay.
Fixed page furniture without `z-index` repeats on buffered
pages when it fits in the page margins. Z-indexed fixed boxes replay at the
same viewport position on every buffered page, clipped at page edges, when
root stacking is enabled. This includes nested fixed descendants whose
intervening ancestors do not create stacking contexts.
Other supported cases include transformed and opacity/isolation boxes,
grid/flex items, single-line isolated inline items, and simple multi-line
relative inline text with explicit `z-index` and start/left alignment; inline
opacity/isolation is allowed when the fragments have no nested inline stacking.
Unsupported item-stacking cases are rejected rather than silently painted in
DOM order. General positioned-element fragmentation and nested or isolated
fragmented inline stacking contexts remain unsupported.
The supervised worker and its resource and isolation boundaries remain intact.

## Worker lifecycle and IPC

Maestro creates a private `0700` directory for each admitted job. Its request
contains HTML, explicit local stylesheet snapshots, binary resource snapshots,
options, PDF features and policy as JSON. Resource bytes are Base64-encoded only
for this private IPC representation and decoded in the worker. Snapshots are
supplied by the caller and do not grant the worker access to caller files.
This is an **internal protocol**, not a stable public integration API.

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

The default library and worker do not link WebKitGTK or JavaScriptCore.
`-Dwebkit=true` restores transitional comparison C exports and their dependency.
Integration tests use a separate comparison-enabled module, leaving the installed
library native-only. Removing the comparison backend entirely is a later step.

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
