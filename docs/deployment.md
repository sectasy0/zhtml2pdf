# Isolation and deployment

[README](../README.md) | [C API](c-api.md) | [Contributing](contributing.md)

## Choosing a route

All public native rendering uses `zhtml2pdf_render()` with independent results,
worker supervision and mandatory isolation. WebKit is the only other public
rendering route, retained temporarily for comparison, not production or fallback.
Containment limits the consequences of native failures; it does not prove that
all libraries or arbitrary documents are safe.

## Worker requirements

- Linux with **Landlock ABI 3+** (normally Linux 6.2+), seccomp, pidfds and
  `close_range`; the kernel/container must permit installing restrictions.
- A **non-root** worker and a trusted executable path.
- Writable private job storage and the system libraries/fonts needed by Loom.

Isolation failures are explicit. There is no automatic unsandboxed or WebKit
fallback. `require_sandbox=0` is rejected; the flag must remain 1.
Never configure Prism as the production worker.

The Linux guarantees below do not transfer unchanged to the other operating
systems. macOS uses a self-installed Seatbelt policy, closes inherited
descriptors, and enforces CPU/file/descriptor limits; it does not enforce
`RLIMIT_AS`. Windows rejects elevated workers and assigns each worker to an
AppContainer token with no capabilities and a Job Object with memory, CPU,
lifetime and one-process limits. The trusted launcher permits an elevated token
only when it is running on GitHub Actions and still creates the no-capability
AppContainer. Its package SID receives read/execute
access to the loaded native dependency modules and their runtime package root,
and full access only to the private job directory. With no networking
capabilities, the worker cannot establish network connections. The package
profile is stable so dependency ACL entries do not accumulate per render.
When runtime dependencies are outside the loaded modules' package roots, set
`ZHTML2PDF_WINDOWS_RUNTIME_ROOT` in the parent to their trusted absolute package
root before rendering. The worker SID receives inheritable read/execute access
to that entire directory tree; do not point it at secrets or unrelated data.
The directory must include both runtime DLLs and any supporting data they need,
and its DLL directory must also be on `PATH`. Previously granted access is not
revoked when this variable changes.

## Default policy

Initialize with `zhtml2pdf_render_policy_init(&policy, sizeof(policy))`.

| Field | Default |
| --- | --- |
| `timeout_ms` | 60000 |
| `max_memory_bytes` | 2 GiB virtual address space on Linux and process memory on Windows; policy/input limits only on macOS |
| `max_output_bytes` | 64 MiB file/final-output budget |
| `max_nodes` | 100000; DOM/layout-box/CSS-rule checks |
| `max_depth` | 128; DOM and nested stylesheet checks |
| `max_pages` | 1000 |
| `strict_css`, `strict_fonts` | 0; diagnostics without strict rejection |
| `require_sandbox` | 1; cannot be disabled |
| `worker_path` | null executable-name lookup (`zhtml2pdf`); bindings use `zhtml2pdf.exe` on Windows |

OS CPU, file-size, open-file and core-dump limits supplement renderer checks.
On Linux, workers raise the soft stack limit to at least 32 MiB for bounded
recursive layout; a lower hard stack limit causes `RESOURCE_LIMIT`.
The hard deadline covers worker execution, not all caller validation, allocation
or filesystem I/O. It is not an end-to-end real-time service guarantee.

Four workers can run per library instance. Additional calls return `BUSY`.
Use a bounded application queue, measure queue latency separately, and avoid
unbounded retries. Result buffers remain application-owned until freed and
therefore also contribute to application memory consumption.

## Containment

On Linux and macOS, Sentinel closes inherited non-stdio descriptors before
document rendering. The Windows supervisor instead starts the worker with
handle inheritance disabled, so the worker must not close handles created by
its own runtime. The internal `ZHTML2PDF_INTERNAL_NO_INHERITED_HANDLES` marker
is valid only for a trusted launcher that has disabled handle inheritance;
custom launchers must not set it otherwise. Landlock permits private-job writes and approved font,
font-configuration, shared MIME database and native-library reads; unrelated paths and other jobs are
denied. Seccomp blocks networking, new executable launches, non-thread process
creation and selected cross-process/bypass operations. Native threads remain
allowed. On Windows, the AppContainer SID is part of the process token and
creation fails explicitly if AppContainer launch is unavailable. The worker
rechecks that its token is non-elevated and `TokenIsAppContainer` before joining
the mandatory Job Object. On GitHub Actions, the trusted launcher sets an
internal marker that allows the runner's inherited elevation state after the
AppContainer check; the marker cannot bypass AppContainer or Job Object setup.
AppContainer launch failures include the failed setup stage and its Windows
error code in the render diagnostic. If a Windows worker exits before reporting,
the diagnostic includes its full 32-bit process exit code.
If the Windows CI Python smoke test fails, the subsequent DLL diagnostic inspects
the worker's static imports and probes their runtime DLLs in an AppContainer.
It logs file-access and `LoadLibrary` error codes; error 126 may refer to a
transitive dependency, and dynamic loads are not covered. The probe launches a
separate process and may not reproduce every detail of the original failure.
It also prints the worker's Windows Application Error event if one is available.

The worker receives a minimal environment. On Windows, the parent must provide
`SystemRoot` and `LOCALAPPDATA`; Windows redirects the latter to the AppContainer
profile. Its credential-bearing request JSON
is removed before rendering. HTML input and explicitly supplied stylesheet,
image and font resources are snapshotted. Local image files are disabled; use
data images, inline SVG or the in-memory resource bundle API.

Treat HTML, PDF contents, passwords and potentially sensitive diagnostics as
application data. Do not log their contents indiscriminately.

## Standalone image

The `zhtml2pdf` target in the single [Dockerfile](../Dockerfile) builds a native,
browser-free worker:

```sh
docker build --target zhtml2pdf -t zhtml2pdf .
```

It builds only the worker, **not the shared C library or an HTTP service**.
The final image contains native runtime libraries/fonts, not WebKit, Zig or the
test tools. The `test` target uses the same base/toolchain for contributor tests.
Its job-directory/JSON argument is an internal protocol; applications should
normally use the public supervised C API.

Use a non-root UID, `--network=none`, `--cap-drop=ALL`,
`--security-opt=no-new-privileges`, a read-only root, private writable job
mount/tmpfs, and container CPU/RAM/PID/storage budgets. File limits are not a
whole-service disk budget. Do not mount secrets, application data directories or
the Docker socket. The application owns transport/authentication/backpressure.

The default shared library and standalone worker neither require nor link
WebKitGTK or JavaScriptCore. The legacy comparison C API is available only in an
explicit `-Dwebkit=true` build; do not enable it for production.

## Reproducibility and monitoring

Both targets share a pinned Ubuntu base digest and checksum-verified Zig toolchain.
Apt packages are not historical-snapshot pinned. Deploy the **built image by
immutable digest**, retain the package/font manifest and review dependency updates
through visual regression and canary rollout.

Monitor result duration/RSS, active capacity, busy/timeout/error counters and
application queue saturation. RSS is distinct from the address-space limit.
Run [soak workloads](contributing.md#mutation-and-soak-workloads) on deployment
hardware; synthetic corpus measurements do not define a universal SLA.

## Remaining diagnostic gate

Strict native memory fixtures, all 48 native TSan cases and the seven supervisor
memory tests pass in the rebuilt diagnostic image. Complete transitional WebKit
memory/race verification remains a separate gate:

- Loom owns and releases its font map per document instead of retaining a
  thread-default map. Pango joins its map-owned worker before destroying caches;
  queued jobs no longer move final map disposal onto detached workers.
  Layouts for page templates borrow the document's map.
  SVG drawing temporarily installs that map for librsvg and restores the
  embedding application's thread-default map afterward.
- Direct native TSan checks pass with instrumented GLib/Fontconfig/Pango/HarfBuzz.
  Atomic quark/language/script cache publication and a thread-local metric
  recursion guard fix observed upstream races. Stock,
  uninstrumented dependencies still produce reports; the diagnostic image is
  required to observe their synchronization.
- The diagnostic image fixes GTK's owned page-setup variant references and
  print-file stream reference, and pixman's ARM64 stores below the stack pointer.
  It also releases ATK's root/desktop fields when accessibility-bus initialization
  fails and keeps private GLdispatch list nodes at their allocation bases.
  NEON remains enabled. These dependency patches do not modify host libraries
  or certify an unpatched production dependency installation.
- Packaged librsvg's uninitialized-value reports reproduce in a standalone C
  program without Zig. Rebuilding the same SVG source with Rust 1.85 removes
  the property-builder reports. A separate optimized `regex_syntax` report
  reproduces in a standalone safe Rust parser; compiling only that dependency
  without optimization removes it from the annual-report diagnostic.
  These build changes are limited to the diagnostic image and do not certify
  optimized upstream libraries as clean.
- Mutable Fontconfig pattern elements and Pango language intern entries retain
  allocation-base pointers. Librsvg/regex registries use existing ordered maps
  through a locked local Cargo patch. Strict Prism checks now report zero
  definite, indirect and possible losses without unsafe global cache teardown.
- The supervisor parent and failed-exec fork children are clean after repairing
  GLdispatch's private intrusive-list ownership representation.
- The local Valgrind `glibctls` heuristic validates glibc DTV headers, capacities
  and module allocation bases. Live TLS ownership passes while real orphan and
  malformed-interior-pointer regressions still fail with exit code 99.
- Complete transitional WebKit memory verification is still outstanding. An
  ABI-matched, unoptimized JavaScriptCore build with stock WebKit reported 1,203
  Memcheck errors and 15,831 possibly lost bytes in a full 66-test run.
- Three WebKit source patches are retained separately from the
  native-diagnostics image: [webkit-print-lifetime.patch](../tests/webkit-print-lifetime.patch)
  avoids accessing a print operation after its completion callback deletes it,
  and [webkit-string-tail.patch](../tests/webkit-string-tail.patch) bounds ARM64
  SIMD string-tail reads. [webkit-refcount-order.patch](../tests/webkit-refcount-order.patch)
  makes the acquire operation explicit in the final strong-reference decrement.
  Together with atomic GLib source flags, these changes passed the full 66-test
  browser-inclusive TSan suite twice in the instrumented build. The string-tail
  regression passes strict Memcheck against patched JavaScriptCore and fails
  against the stock library. These patches are not applied to production libraries.

These checks are unsuppressed. The manual native-diagnostics CI job runs strict
native fixtures with origin tracking. Symbolized/instrumented dependency
verification is still required for the broader suite; passing functional tests is not blanket
production certification.
