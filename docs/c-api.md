# C API

[README](../README.md) | [Rendering options](rendering.md) | [Deployment](deployment.md)

The public interface is declared in [zhtml2pdf.h](../zhtml2pdf.h).
The default build exposes the native route. An optional comparison build adds
the legacy WebKit route:

| API | Input | Output | Intended use |
| --- | --- | --- | --- |
| `zhtml2pdf_render` | UTF-8 HTML byte span | Independently owned raw PDF | Supervised rendering, cancellation, policy limits and concurrent callers |
| `zhtml2pdf_render_with_stylesheets` | UTF-8 HTML and named CSS byte spans | Independently owned raw PDF | Supervised rendering with explicitly supplied local CSS |
| `zhtml2pdf_render_with_resources` | UTF-8 HTML, named CSS and named binary byte spans | Independently owned raw PDF | Supervised rendering with local stylesheets, images and fonts supplied in memory |
| `zhtml2pdf` | Local `file://` URI | Shared Base64 buffer | Transitional WebKit comparison only |

## Supervised rendering

`zhtml2pdf_render()` renders through the same Loom engine in an isolated worker.
The host must support the [required isolation mechanisms](deployment.md).
It returns raw PDF bytes, so **do not Base64-decode its result**.
Native calls need no GTK initialization. `require_sandbox` must be 1; disabling
isolation is rejected. Neither trusted templates nor a missing worker trigger
an in-process fallback.

Applications normally provide only the shared library. It contains the matching
worker image and starts it in an isolated child process using only a private
temporary executable file owned by the job.
`worker_path` may override that behavior for controlled deployments. Linux uses
Landlock/seccomp, macOS uses Seatbelt, and Windows uses AppContainer plus Job
Objects; their confinement guarantees are not equivalent.

The following complete example renders a small embedded HTML document:

```c
#include <stdio.h>
#include "zhtml2pdf.h"

int main(int argc, char** argv) {
    if (argc != 2) {
        fprintf(stderr, "Usage: %s output.pdf\n", argv[0]);
        return 1;
    }
    zhtml2pdf_render_policy policy;
    if (zhtml2pdf_render_policy_init(&policy, sizeof(policy)) != ZHTML2PDF_OK) {
        fprintf(stderr, "Incompatible render policy ABI\n");
        return 1;
    }
    policy.timeout_ms = 5000;
    const unsigned char html[] =
        "<html><head><title>Native report</title></head>"
        "<body><h1>Report</h1><p>Rendered by Loom.</p></body></html>";
    zhtml2pdf_render_result* result = NULL;
    zhtml2pdf_status status = zhtml2pdf_render(NULL, html, sizeof(html) - 1, NULL, NULL, &policy, &result);
    if (status != ZHTML2PDF_OK || result == NULL) {
        const char* message = zhtml2pdf_result_message(result);
        fprintf(stderr, "Render status %d: %s\n", (int)status, message != NULL ? message : "No diagnostic result");
        zhtml2pdf_result_free(result);
        return 1;
    }
    FILE* output = fopen(argv[1], "wb");
    if (output == NULL) {
        perror("Cannot open output");
        zhtml2pdf_result_free(result);
        return 1;
    }
    const unsigned char* pdf = zhtml2pdf_result_pdf(result);
    size_t size = zhtml2pdf_result_pdf_size(result);
    int ok = pdf != NULL && size > 0 && fwrite(pdf, 1, size, output) == size;
    if (fclose(output) != 0) ok = 0;
    zhtml2pdf_result_free(result);
    if (!ok) {
        fprintf(stderr, "Cannot write PDF\n");
        return 1;
    }
    return 0;
}
```

After the [shared-library build](../README.md#requirements), save this as
`supervised.c` and run on Linux as a non-root user:

```sh
cc -std=c11 -Izig-out/include supervised.c -Lzig-out/lib -lzhtml2pdf -o supervised
export LD_LIBRARY_PATH="$PWD/zig-out/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
./supervised output.pdf
```

Input is copied for the duration of the job. Images may be inline SVG/data
images or supplied through the resource-bundle route below. Local image files
remain disabled even if legacy options request them.
Null options/features/policy select defaults. A null `worker_path` starts the
matching worker image embedded in the shared library. Use a trusted absolute
override only for controlled packaging or diagnostics.

### Local stylesheet snapshots

For HTML referencing local CSS, read trusted files in the caller and pass their
UTF-8 contents as `zhtml2pdf_local_stylesheet` entries to
`zhtml2pdf_render_with_stylesheets()`. A name such as `css/report.css` matches
the corresponding relative or root-relative `<link>` or `@import`; relative
imports are resolved against the importing stylesheet. Names must be unique
canonical relative paths, without query strings or fragments. The worker receives only these snapshots,
not filesystem access. Missing or disallowed local references fail explicitly.
At most 256 stylesheets and 16 MiB of CSS may be supplied. The caller retains
the names and bytes until the call returns.

```c
const unsigned char css[] = "p { color: red }";
zhtml2pdf_local_stylesheet sheet = { "css/report.css", css, sizeof(css) - 1 };
zhtml2pdf_render_result* result = NULL;
zhtml2pdf_status status = zhtml2pdf_render_with_stylesheets(
    NULL, html, html_size, &sheet, 1, NULL, NULL, &policy, &result);
/* Check status, consume the PDF, then call zhtml2pdf_result_free(result). */
```

### Resource bundle snapshots

`zhtml2pdf_render_with_resources()` combines local stylesheet snapshots with
binary `zhtml2pdf_resource` snapshots:

```c
static const unsigned char logo_png[] = { /* PNG bytes */ };
zhtml2pdf_resource resources[] = {
    { "assets/logo.png", "image/png", logo_png, sizeof(logo_png) }
};
zhtml2pdf_status status = zhtml2pdf_render_with_resources(
    NULL, html, html_size, stylesheets, stylesheet_count,
    resources, 1, &options, NULL, &policy, &result);
```

`name` is a canonical relative URL path, identical to stylesheet snapshot
names; absolute paths, schemes, traversal, empty/duplicate names and NULs are
rejected. `media_type` is a nonempty `token/token` MIME value such as
`image/png`, `image/svg+xml`, `font/ttf` or `font/woff2`; `bytes` may contain
arbitrary binary data. The caller retains every pointed-to field until the call
returns.

At most 256 stylesheets and 256 resources may be supplied. Resources are
validated before IPC and encoded Base64 only for the private worker message, so
HTML `<img src>`, CSS `url(...)` and local `@font-face src: url(...)` references
consume the supplied bytes in memory. Relative URLs in supplied stylesheets
resolve from that stylesheet's canonical name. A worker never receives caller
filesystem access and `allow_local_images` is always forced to zero.

Image resources obey the configured per-image and aggregate image limits.
Fonts are limited to 16 MiB per resource, 64 MiB total and 32 loaded faces.
The entire binary bundle is bounded to 96 MiB, and the serialized worker
request is bounded to 192 MiB. Missing references fail rendering explicitly;
network references retain their existing ignore/block behavior.

### Native options and PDF features

Initialize `zhtml2pdf_pdf_options` with `zhtml2pdf_pdf_options_init()`, set
selected fields, and pass its address as the options argument to
`zhtml2pdf_render()`. Initialize additional `zhtml2pdf_pdf_features` with the
sized initializer and pass its address as the features argument.
The options type and initializer now use the `pdf_options` name. Their struct
layout and defaults are unchanged, but callers must update their source and
relink against the renamed initializer. No legacy initializer alias is exported.

Do not zero-initialize these structs: zero is not the default for every field.
Strings are borrowed UTF-8 and must remain valid until rendering returns.
Flags accept only 0 or 1. [Rendering](rendering.md) explains the supported values.

### Independent results and errors

Each result remains valid across other render calls until
`zhtml2pdf_result_free(result)`. The PDF pointer belongs to that result.
Free failed results too; `result_free(NULL)` is safe.

A failed call can leave the result pointer null, including validation/allocation
and some supervisory failures. Check the returned status first and never assume
that an error includes a result object.

| Status | Meaning |
| --- | --- |
| `OK` | A raw PDF is available |
| `INVALID_REQUEST` | Invalid input, struct ABI or configuration |
| `BUSY` | Worker capacity exhausted or task already in use |
| `TIMEOUT` / `CANCELLED` | Execution deadline exceeded / task cancelled |
| `SANDBOX_UNAVAILABLE` | Worker could not establish required isolation |
| `RESOURCE_LIMIT` | A document, memory or output budget was exceeded |
| `UNSUPPORTED` | Strict CSS/font policy rejected the document |
| `RENDER_FAILED` | Worker reported a rendering failure |
| `WORKER_FAILED` | Worker launch/termination did not produce an expected report |
| `INTERNAL_ERROR` | Other supervisory/internal failure |

### PDF/A, PDF/UA and PDF/X

`zhtml2pdf_pdf_features.conformance` selects `ZHTML2PDF_CONFORMANCE_PDFA_2B`,
`ZHTML2PDF_CONFORMANCE_PDFUA_1`,
`ZHTML2PDF_CONFORMANCE_PDFA_2B_PDFUA_1`, or
`ZHTML2PDF_CONFORMANCE_PDFX_4` (currently unavailable). PDF/UA mapping requires `<html lang>`,
a meaningful HTML title and accessible names for informative images;
decorative images can use `alt=""` or `role="presentation"`.
PDF/A and PDF/X do not allow
encryption. PDF/X-4 requests are rejected pending a printer color workflow;
PDF/A/PDF/UA require 1.7/AUTO.
See [PDF/A-2b and PDF/UA-1](rendering.md#pdfa-2b-and-pdfua-1) and
[PDF/X-4](rendering.md#pdfx-4) for structural and validation limits.

Named HTML form controls are converted to AcroForm widgets for ordinary,
unprofiled output. Conformance modes reject interactive forms.

Names in the header have the `ZHTML2PDF_` prefix. Use
`zhtml2pdf_result_message()` for available diagnostics; do not treat a failure
as an empty successful PDF or silently retry through another renderer.

### Preflight

`zhtml2pdf_preflight()` and `zhtml2pdf_preflight_with_resources()` use the same
isolated worker and finalization pipeline as rendering, but do not retain PDF
bytes. On both success and a document-validation failure, use
`zhtml2pdf_preflight_json()` to obtain a versioned JSON report with counts and
issues. A successful report may contain `warning` issues, including
`pdf_metadata_warning` when PDF finalization reports warnings; inspect them
even when `ok` is true. Successful render messages also include finalizer
warnings. Free the returned ordinary `zhtml2pdf_render_result` with
`zhtml2pdf_result_free()`.

### Tasks and cancellation

Create a task with `zhtml2pdf_task_create()`, pass it to `zhtml2pdf_render()`,
and cancel from another thread with `zhtml2pdf_task_cancel()`.
Cancellation is sticky; create a fresh task for a new uncancelled job.
One task supports one active render call.

Do not free a task while rendering or cancellation callers may still access it.
Wait for them to finish, then call `zhtml2pdf_task_free()`. It returns `BUSY` for
an active task, but this check does not replace application lifetime coordination.
The legacy global cancellation function does not cancel these tasks.

### Metrics

`zhtml2pdf_result_duration_ms()` and `zhtml2pdf_result_peak_rss()` describe each
worker execution; RSS may be zero when unavailable.
`zhtml2pdf_worker_stats()` fills a sized `zhtml2pdf_worker_metrics` struct with
capacity, active, submitted, completed, failure, timeout and busy counters.
Concurrent snapshots are approximate.

## WebKit comparison rendering

This second route is transitional, comparison-only and planned for removal.
It is absent from the default library. Build with
`-Dwebkit=true -Dwebkit-package=webkit2gtk-4.1` and define
`ZHTML2PDF_ENABLE_WEBKIT` before including the C header to use its declarations.
It requires GTK initialization and a display backend; Broadway permits headless
comparison runs. It is not the recommended production API or a native fallback.

```c
#include <stdio.h>
#define ZHTML2PDF_ENABLE_WEBKIT
#include "zhtml2pdf.h"

int main(int argc, char** argv) {
    if (argc != 2) {
        fprintf(stderr, "Usage: %s file:///absolute/path/document.html\n", argv[0]);
        return 1;
    }

    init_zhtml2pdf();
    zhtml2pdf(argv[1], NULL, NULL);
    const unsigned char* data = zhtml2pdf_base64_content();
    int size = zhtml2pdf_base64_content_size();
    int ok = data != NULL && size > 0 && fwrite(data, 1, (size_t)size, stdout) == (size_t)size && fflush(stdout) == 0;
    
    zhtml2pdf_base64_content_free();
    deinit_zhtml2pdf();

    if (!ok) {
        fprintf(stderr, "WebKit comparison failed; see diagnostics\n");
        return 1;
    }

    return 0;
}
```

Save as `comparison.c`, compile using the same library flags, and run on Linux:

```sh
cc -std=c11 -Izig-out/include comparison.c -Lzig-out/lib -lzhtml2pdf -o comparison
export LD_LIBRARY_PATH="$PWD/zig-out/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
broadwayd :5 &
server=$!
trap 'kill "$server" 2>/dev/null || true' EXIT
export GDK_BACKEND=broadway BROADWAY_DISPLAY=:5
./comparison "file://$PWD/tests/fixtures/invoice-standard.html" > comparison.base64
base64 --decode comparison.base64 > comparison.pdf
```

WebKit returns a shared Base64 buffer, not the native result object. Consume/copy
it and call `zhtml2pdf_base64_content_free()` before another conversion. Serialize
the full render/read/free sequence. Never free this buffer using the C allocator.
Do not assume the buffer is NUL-terminated.

Initialize/deinitialize GTK on the same thread, or use the dedicated
`init_loop_zhtml2pdf()`/`deinit_loop_zhtml2pdf()` lifecycle for a multithreaded
application. `zhtml2pdf_cancel()`, `zhtml2pdf_is_converting()` and
`zhtml2pdf_set_timeout_ms()` describe this legacy route, not native task handles.

## Migration

Direct native rendering exports `zhtml2pdf_fast`,
`zhtml2pdf_fast_with_options` and `zhtml2pdf_fast_with_pdf_features` have been
removed. Migrate callers to `zhtml2pdf_render()`: supply HTML bytes instead of a
URI, embed images, use mandatory isolation and release independent raw results.
This is an intentional C API break, not a compatibility wrapper that preserves
unsafe rendering. Internal direct-render regression helpers are test-only.
