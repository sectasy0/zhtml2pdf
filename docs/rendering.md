# Native rendering and PDF options

[README](../README.md) | [C API](c-api.md) | [Architecture](architecture.md)

## Supported document profile

Loom is a document layout engine, not a complete browser implementation.
Review PDFs from your actual templates and keep fonts/native-library versions
consistent between development and deployment.

| Area | Supported behavior |
| --- | --- |
| HTML | Headings, paragraphs, mixed inline/block text, line breaks, figures/captions, lists, nested lists, ordered `start`/`value`, preformatted/code content, subscript/superscript |
| Typography | Pango shaping, family/size/weight/style, line height, letter spacing, text alignment, preserved whitespace, `pre-wrap`, underline/strikethrough, Unicode uppercase |
| Direction | HTML `dir`, CSS `direction`, RTL/LTR paragraphs and `text-align: start/end`; font fallback and missing-glyph diagnostics |
| Selectors | Element/class/id, compound selectors, descendant/child combinators, presence/equality attributes, `first-child`, `last-child`, `nth-child(an+b)`, specificity, inline styles and `!important` |
| Print CSS | Exact `@media print`/`all` blocks, `@page` size/margins, explicit page breaks |
| Boxes | Margins, padding, borders, box sizing, widths/heights and minimum sizes, maximum width, simple horizontal flex layouts and equal-column grids |
| Decorations | Named/hex/RGB/RGBA colors, alpha, simple linear gradients with evenly spaced stops, uniform corner radii and clipping |
| Tables | Wrapping cells, captions, collapsed borders, RTL column order, `colspan`/`rowspan`, vertical alignment, repeated leading `thead` rows and pagination of connected rowspan groups |
| Images | PNG/JPEG, data-image URIs, SVG through librsvg, dimensions/aspect ratio and `object-fit` |
| Pages | A4/A5/Letter/Legal/custom sizes, orientation, text/table pagination |
| Furniture | Direct-body fixed headers/footers with `top`/`bottom` and optional `left`, repeated on each page or limited to the first/last page; logos can be included |

Inside HTML `<header>` and `<footer>` elements, use `page-number` for the
current page number (starting at 1) and `page-count` for the total number of
PDF pages. All matching elements are substituted, including nested elements
and multiple occurrences in repeated fixed headers and footers. Their original
contents are replaced. Outside `<header>`/`<footer>`, these classes have no
special effect and the original contents remain unchanged. Values are inserted
into the parsed HTML before laying out each header/footer, so text shaping,
spacing, alignment and CSS apply normally; counters are not overlays on the PDF.

```html
<footer style="position:fixed;bottom:-24pt">
  Page <span class="page-number"></span>
  of <span class="page-count"></span>
</footer>
```

For fixed elements that are direct children of `<body>`, add
`class="header-first-page"` to a `<header>` to show it only on the first page,
and/or `class="footer-last-page"` to a `<footer>` to show it only on the last.
The options are independent; on a single-page document both are shown.
Other fixed elements and non-fixed headers/footers are unaffected. Multiple
headers or footers can use these classes, including alongside counter classes:

```html
<header class="header-first-page" style="position:fixed;top:-24pt">
  Report
</header>
<footer class="footer-last-page" style="position:fixed;bottom:-24pt">
  Page <span class="page-number"></span> of <span class="page-count"></span>
</footer>
```

Reserve sufficient page margins for fixed headers/footers. The total includes
automatic text/table pagination and explicit page breaks; trailing page breaks
do not add blank pages. A preliminary pagination pass runs only when an active
`page-count` placeholder needs the total. If inserting the total changes
in-flow header/footer geometry, pagination is recalculated until stable;
non-converging templates fail explicitly. Hidden elements and fixed furniture
disabled by `print_fixed_elements=0` do not render counters.

SVG styles must be self-contained; the surrounding HTML stylesheet is not
injected into SVG shapes. Vectors remain vectors where possible; filters may
rasterize. Other raster formats depend on installed GdkPixbuf loaders, while
the regression suite explicitly covers PNG/JPEG/SVG.

Missing, corrupt, disallowed and oversized images fail rather than disappearing.
In the native C API, use embedded images only; local sources are disabled.
Core local-source confinement remains covered by internal regression tests,
but is not an application-facing native rendering route.

## Limits of the profile

General positioning, transforms, flex wrapping, arbitrary grid placement,
background images, external stylesheets/web fonts, arbitrary media queries,
browser scripting and complete HTML5/SVG integration are not implemented.
Libxml2 recovery is not HTML5 parsing. Gradients do not implement arbitrary stop
positions; corner radii are uniform and mixed-side borders remain straight.

The renderer does not certify PDF/A or PDF/UA, produce tagged PDFs, implement
signatures, bookmarks or every interactive PDF feature.
Unicode tests cover selected scripts, not every bidi embedding or language-specific
casing rule. Fonts must cover your actual text.
The [language comparison corpus](contributing.md#pdf-previews-and-visual-regression)
includes Arabic/Hebrew RTL, Chinese, Japanese, Korean, Hindi, Thai and Georgian,
with two-page native/WebKit previews and script/font/direction assertions.
Tables with inherited or explicit `direction: rtl` place the first logical column
on the right, including merged cells. Row/cell text direction does not change
the table's column order; nested tables use their own inherited/explicit direction.
The comparison guide also records WebKit's Hindi PDF text-extraction limitation;
native text checks do not accept that loss.

With supervised `strict_css=0`, detected omissions are reported; `strict_css=1`
rejects the first detected omission. This is not an exhaustive CSS specification
validator. `strict_fonts=1` rejects missing glyphs, not every font substitution.
Internal direct-render regression helpers are not public C exports.

## Render options

The following reference covers every field of `zhtml2pdf_pdf_options` in the
[public header](../zhtml2pdf.h). Initialize it with
`zhtml2pdf_pdf_options_init(&options)`, not zero initialization.
Defaults and validators are defined in [stencil.zig](../src/stencil.zig).
Passing `NULL` as the `options`, `features` or `policy` argument to
`zhtml2pdf_render()` selects the corresponding initialized defaults.

All string fields are borrowed, NUL-terminated UTF-8 and must remain valid until
the call returns; passwords have the narrower ASCII rules below. All flags are
unsigned integers accepting **only `0` or `1`**. All floating-point values must
be finite: NaN and infinity are invalid. Unknown enum values are invalid.
MiB means `1024 * 1024` bytes; GiB means `1024 * 1024 * 1024` bytes.

### ABI and page geometry

| Field | Default | Meaning and accepted values |
| --- | --- | --- |
| `struct_size` | `sizeof(zhtml2pdf_pdf_options)` | ABI buffer size in bytes; must match exactly. Set by the initializer; do not modify. |
| `abi_version` | `1` | Must be `1`; set by the initializer. |
| `paper` | `ZHTML2PDF_PAPER_AUTO` | Paper selection; all values are listed below. Explicit paper overrides CSS `@page` size. |
| `orientation` | `ZHTML2PDF_ORIENTATION_AUTO` | Controls width/height ordering; all values are listed below. |
| `page_width_mm` | `210` | Custom width in millimeters, used only with `ZHTML2PDF_PAPER_CUSTOM`. Must be positive even when a preset ignores it. |
| `page_height_mm` | `297` | Custom height in millimeters, used only with `ZHTML2PDF_PAPER_CUSTOM`. Must be positive even when a preset ignores it. |
| `margin_top_mm` | `-1` | Top margin: `-1` retains CSS/defaults; a value `>= 0` overrides them in millimeters. |
| `margin_right_mm` | `-1` | Right margin: `-1` retains CSS/defaults; a value `>= 0` overrides them in millimeters. |
| `margin_bottom_mm` | `-1` | Bottom margin: `-1` retains CSS/defaults; a value `>= 0` overrides them in millimeters. |
| `margin_left_mm` | `-1` | Left margin: `-1` retains CSS/defaults; a value `>= 0` overrides them in millimeters. |

Without `@page` or explicit overrides, the page is A4 with 36 pt margins
(12.7 mm). Other negative margin values are invalid. Final geometry must fit
native layout coordinates and leave at least 1 pt of printable width and height;
positive dimensions alone do not guarantee a valid page.

All `zhtml2pdf_paper` values:

| Constant | Value | Meaning |
| --- | --- | --- |
| `ZHTML2PDF_PAPER_AUTO` | `0` | Retain CSS `@page` size, or the default A4 page. |
| `ZHTML2PDF_PAPER_A4` | `1` | A4, approximately 210 x 297 mm. |
| `ZHTML2PDF_PAPER_A5` | `2` | A5, approximately 148 x 210 mm. |
| `ZHTML2PDF_PAPER_LETTER` | `3` | US Letter, 215.9 x 279.4 mm. |
| `ZHTML2PDF_PAPER_LEGAL` | `4` | US Legal, 215.9 x 355.6 mm. |
| `ZHTML2PDF_PAPER_CUSTOM` | `5` | Use `page_width_mm` and `page_height_mm`. |

All `zhtml2pdf_orientation` values:

| Constant | Value | Meaning |
| --- | --- | --- |
| `ZHTML2PDF_ORIENTATION_AUTO` | `0` | Retain CSS orientation for AUTO/built-in paper; custom paper retains the supplied width/height order. |
| `ZHTML2PDF_ORIENTATION_PORTRAIT` | `1` | Swap dimensions if necessary so width is no greater than height. |
| `ZHTML2PDF_ORIENTATION_LANDSCAPE` | `2` | Swap dimensions if necessary so width is no less than height. |

### Typography, colors and painting

| Field | Default | Meaning and accepted values |
| --- | --- | --- |
| `font_family` | `NULL` | Inherited base font; `NULL` selects `serif`. A supplied family must not be empty/whitespace-only. The first comma-separated family is selected; installed-font fallback is handled by Pango. |
| `font_size_pt` | `12` | Inherited base font size in points; must be `>= 0.1` and fit native layout coordinates. |
| `line_height` | `0` | `0` uses automatic font spacing. A positive value is a multiplier of the font size, e.g. `1.4`; negative values are invalid. The resulting height must fit native layout coordinates. |
| `text_color` | `{0, 0, 0, 1}` | Inherited text RGBA: red, green, blue, alpha, each in `[0,1]`. |
| `page_background` | `{1, 1, 1, 0}` | Independent full-page RGBA fill, including margins; alpha `0` means no fill. Each component must be in `[0,1]`. |
| `print_backgrounds` | `1` | `1` paints CSS backgrounds/gradients; `0` omits them. Does not disable `page_background`. |
| `print_fixed_elements` | `1` | `1` paints supported repeated fixed headers/footers; `0` omits them. |
| `css_override` | `NULL` | Optional additional stylesheet, applied with CSS specificity and `!important` rules. Explicit page options still take precedence over `@page`. |

Font, line-height and text-color options are inherited defaults, not forced
values for every element; document/override CSS can change them.

### Metadata and dates

| Field | Default | Meaning and accepted values |
| --- | --- | --- |
| `title` | `NULL` | PDF title override. `NULL` retains the HTML `<title>` if present. |
| `author` | `NULL` | Optional PDF author. |
| `subject` | `NULL` | Optional PDF subject/description. |
| `keywords` | `NULL` | Optional PDF keywords string; no list parsing is performed. |
| `creator` | `NULL` | Optional name of the application creating the document; independent of `Producer`, which is always `zhtml2pdf`. |
| `creation_date` | `NULL` | Creation timestamp: `NULL` uses the current UTC time when dates are enabled; a supplied value must be an accepted ISO 8601 timestamp. |
| `modification_date` | `NULL` | Modification timestamp: `NULL` uses the current UTC time when dates are enabled; a supplied value must be an accepted ISO 8601 timestamp. |
| `include_dates` | `1` | `1` writes dates; `0` removes creation/modification dates and requires both date pointers to be `NULL`. |

Explicit dates are parsed by GLib and normalized to UTC; a missing timezone
means UTC. For example, `"2026-01-31T10:20:30Z"` or
`"2026-01-31T11:20:30+01:00"` describes the same instant.
Disabling dates does not guarantee byte-identical PDFs.

### PDF encoding

| Field | Default | Meaning and accepted values |
| --- | --- | --- |
| `pdf_version` | `ZHTML2PDF_PDF_AUTO` | Final PDF version; every constant and its compatibility rules are listed under [PDF versions and features](#pdf-versions-and-features). |
| `compression` | `ZHTML2PDF_COMPRESSION_PRESERVE` | Generalized-stream compression mode; all values are listed below. Does not expose JPEG quality or re-encode every image format. |
| `linearize` | `0` | `1` produces a linearized PDF for incremental viewing; `0` leaves linearization disabled. Can be combined with compression, object streams and AES. |

All `zhtml2pdf_compression` values:

| Constant | Value | Meaning |
| --- | --- | --- |
| `ZHTML2PDF_COMPRESSION_PRESERVE` | `0` | Preserve the generated generalized-stream compression. |
| `ZHTML2PDF_COMPRESSION_COMPRESS` | `1` | Compress generalized streams through QPDF. |
| `ZHTML2PDF_COMPRESSION_UNCOMPRESSED` | `2` | Uncompress generalized streams through QPDF; specialized image encodings can remain compressed. |

### Input and image budgets

These caps can be tightened, not raised above the listed hard maxima. Every cap
must be a positive integer; `0` does **not** mean unlimited.

| Field | Default / hard maximum | Meaning |
| --- | --- | --- |
| `max_input_bytes` | `32 MiB` | Exclusive HTML byte limit: input must be nonempty and strictly smaller than this value. Each supplied options string must also be no longer than this value. |
| `max_image_bytes` | `8 MiB` | Exclusive per-image payload byte limit, after data-URI decoding and before image decoding. |
| `max_total_image_bytes` | `32 MiB` | Inclusive aggregate loaded-image payload budget in bytes. |
| `max_image_pixels` | `16 * 1024 * 1024` | Inclusive per-image pixel budget, not bytes. |
| `max_total_image_pixels` | `32 * 1024 * 1024` | Inclusive aggregate image pixel budget, not bytes. |
| `max_image_dimension` | `32768` | Inclusive maximum image width or height in pixels. |
| `allow_local_images` | `1` | Historical ABI field accepting `0/1`; the supervised worker always forces it to `0`. Setting `1` does not enable local-file access. |
| `allow_data_images` | `1` | `1` allows supported embedded `data:` images; `0` rejects them. With local images disabled, use `1` for documents containing images. |

Image-source switches do not independently sandbox nested SVG resources.
The native API's mandatory sandbox remains the confinement boundary.

## Render policy

`zhtml2pdf_render_policy` controls supervised execution rather than document
appearance. Initialize it with
`zhtml2pdf_render_policy_init(&policy, sizeof(policy))` and check for
`ZHTML2PDF_OK`. An incorrect size or `NULL` destination returns
`ZHTML2PDF_INVALID_REQUEST` without initializing the buffer.
Defaults and validation are defined in [maestro.zig](../src/maestro.zig).

Every numeric range below is inclusive. Policy flags use `0/1`, except
`require_sandbox`, which accepts **only `1`**. There are no policy enum fields
and no zero/unlimited budget values.

| Field | Default | Meaning and accepted values |
| --- | --- | --- |
| `struct_size` | `sizeof(zhtml2pdf_render_policy)` | ABI buffer size in bytes; must match exactly. Set by the initializer; do not modify. |
| `abi_version` | `1` | Must be `1`; set by the initializer. |
| `timeout_ms` | `60000` | Supervised worker wall-clock deadline in milliseconds; `1..3600000` (at most one hour). The worker is terminated on timeout; not the legacy WebKit timeout setting. |
| `max_memory_bytes` | `2 GiB` | Worker virtual-address-space limit (`RLIMIT_AS`), not RSS; `64 MiB..8 GiB`. Native fonts/images/libraries must fit within it. |
| `max_output_bytes` | `64 MiB` | Maximum final PDF size in bytes; `1024..256 MiB`. Also sets the worker's per-file size limit (`RLIMIT_FSIZE`), including snapshot/intermediate files, not only the final PDF. |
| `max_nodes` | `100000` | `1..1000000`; bounds DOM node traversal, generated layout boxes and CSS rule counts. These are separately checked against the same cap, not one combined sum. |
| `max_depth` | `128` | `1..256`; bounds DOM nesting and nested CSS parsing depth. |
| `max_pages` | `1000` | `1..10000`; maximum generated PDF page count. |
| `strict_css` | `0` | `0` reports detected unsupported/omitted CSS in result diagnostics; `1` rejects it with `ZHTML2PDF_UNSUPPORTED`. Not an exhaustive CSS conformance check. |
| `strict_fonts` | `0` | `0` reports missing glyphs; `1` rejects them with `ZHTML2PDF_UNSUPPORTED`. Font substitution alone is not rejected. |
| `require_sandbox` | `1` | Mandatory Landlock/seccomp isolation and a non-root worker. `0` is invalid, not a fallback or diagnostic mode; unavailable isolation yields `ZHTML2PDF_SANDBOX_UNAVAILABLE`. |
| `worker_path` | `NULL` | `NULL` selects the executable name `zhtml2pdf`. Prefer a trusted absolute executable path in deployments. Borrowed NUL-terminated string; application configuration only, never HTML/user-controlled document data. |

Budget exhaustion is reported explicitly, generally as `ZHTML2PDF_RESOURCE_LIMIT`;
the supervisor deadline returns `ZHTML2PDF_TIMEOUT`. Inspect the returned status
and result diagnostic instead of assuming every failed render has the same cause.
There is no in-process or unsandboxed fallback.
The library admits at most four active workers; that capacity is not a policy
field. Queue/retry `ZHTML2PDF_BUSY` through a bounded application queue.

## Creating your own render profile

Start with the initializer, change only the fields your application owns, and
pass the resulting struct to `zhtml2pdf_render()`. Do not build an options struct
by zeroing it or setting only `struct_size`: the initializer also supplies the
ABI version and meaningful defaults.

The complete example below defines a reusable report profile with:

- custom 200 x 260 mm paper, landscape output (260 x 200 mm), asymmetric margins;
- DejaVu Serif at 11 pt, custom text/page colors and a stylesheet override;
- application metadata with automatic dates disabled;
- PDF 2.0, compressed streams, generated object streams and linearization;
- smaller input/image budgets and a strict, bounded worker policy.

```c
#include <stdio.h>
#include <stdlib.h>
#include "zhtml2pdf.h"

zhtml2pdf_pdf_options report_options(void)
{
    zhtml2pdf_pdf_options options;
    zhtml2pdf_pdf_options_init(&options);
    options.paper = ZHTML2PDF_PAPER_CUSTOM;
    options.page_width_mm = 200;
    options.page_height_mm = 260;
    options.orientation = ZHTML2PDF_ORIENTATION_LANDSCAPE;
    options.margin_top_mm = 14;
    options.margin_right_mm = 12;
    options.margin_bottom_mm = 18;
    options.margin_left_mm = 20;
    options.font_family = "DejaVu Serif";
    options.font_size_pt = 11;
    options.line_height = 1.4;
    options.text_color[0] = 0.10;
    options.text_color[1] = 0.16;
    options.text_color[2] = 0.24;
    options.page_background[0] = 0.96;
    options.page_background[1] = 0.98;
    options.page_background[2] = 1.0;
    options.page_background[3] = 1.0;
    options.css_override =
        "h1 { font-size:20pt; color:#183a61; }"
        "table { width:100%; border-collapse:collapse; }"
        "th, td { padding:4pt; border:1pt solid #ced6e0; }"
        ".amount { text-align:right; }";
    options.title = "Quarterly report";
    options.author = "Reporting service";
    options.subject = "Custom native rendering profile";
    options.creator = "Report generator";
    options.include_dates = 0;
    options.pdf_version = ZHTML2PDF_PDF_2_0;
    options.compression = ZHTML2PDF_COMPRESSION_COMPRESS;
    options.linearize = 1;
    options.max_input_bytes = 8 * 1024 * 1024;
    options.max_image_bytes = 2 * 1024 * 1024;
    options.max_total_image_bytes = 8 * 1024 * 1024;
    options.max_image_pixels = 4 * 1024 * 1024;
    options.max_total_image_pixels = 8 * 1024 * 1024;
    options.max_image_dimension = 4096;
    return options;
}

int main(int argc, char** argv) {
    if (argc != 2) {
      fprintf(stderr, "Usage: %s /absolute/path/zhtml2pdf\n", argv[0]);
      return 1;
    }
    zhtml2pdf_pdf_options options = report_options();
    zhtml2pdf_pdf_features features;
    zhtml2pdf_pdf_features_init(&features, sizeof(features));
    features.object_streams = ZHTML2PDF_OBJECT_STREAMS_GENERATE;

    zhtml2pdf_render_policy policy;
    if (zhtml2pdf_render_policy_init(&policy, sizeof(policy)) != ZHTML2PDF_OK) {
      fprintf(stderr, "Incompatible render policy ABI\n");
      return 1;
    }
    policy.worker_path = argv[1];
    policy.timeout_ms = 5000;
    policy.max_memory_bytes = 512 * 1024 * 1024;
    policy.max_output_bytes = 4 * 1024 * 1024;
    policy.max_nodes = 2000;
    policy.max_depth = 32;
    policy.max_pages = 10;
    policy.strict_css = 1;
    policy.strict_fonts = 1;

    const unsigned char html[] =
      "<html><head><title>Source title</title></head><body>"
      "<h1>Quarterly report</h1><p>Custom layout and typography.</p>"
      "<table><tr><th>Item</th><th>Total</th></tr>"
      "<tr><td>Consulting</td><td class='amount'>1200.00</td></tr>"
      "</table></body></html>";
    zhtml2pdf_render_result* result = NULL;
    zhtml2pdf_status status = zhtml2pdf_render(NULL, html, sizeof(html) - 1, &options, &features, &policy, &result);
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

Save as `custom-report.c`, build the [shared library and worker](../README.md#requirements),
and run on Linux as a non-root user:

```sh
cc -std=c11 -Izig-out/include custom-report.c -Lzig-out/lib -lzhtml2pdf -o custom-report
export LD_LIBRARY_PATH="$PWD/zig-out/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
./custom-report "$PWD/zig-out/bin/zhtml2pdf" > report.pdf
pdfinfo report.pdf
```

`pdfinfo` is optional inspection tooling from Poppler (`poppler-utils` on
Debian/Ubuntu).

### Deriving an economy print profile

Copy an initialized profile instead of duplicating every field. This function
changes paper, typography and painting while retaining the report's metadata,
encoding and resource budgets:

```c
zhtml2pdf_pdf_options economy_options(void) {
  zhtml2pdf_pdf_options options = report_options();
  options.paper = ZHTML2PDF_PAPER_A5;
  options.orientation = ZHTML2PDF_ORIENTATION_PORTRAIT;
  options.margin_top_mm = 10;
  options.margin_right_mm = 10;
  options.margin_bottom_mm = 10;
  options.margin_left_mm = 10;
  options.font_size_pt = 10;
  options.line_height = 1.25;
  options.text_color[0] = 0;
  options.text_color[1] = 0;
  options.text_color[2] = 0;
  options.page_background[3] = 0;
  options.print_backgrounds = 0;
  options.print_fixed_elements = 0;
  options.css_override = "h1 { font-size:16pt; color:#000000; }";
  return options;
}
```

Add this function before `main()` and replace its `report_options()` call with
`economy_options()`. Built-in paper presets ignore the custom dimensions left in
the copied struct. Disabling CSS backgrounds does not disable the independent
page background, so its alpha is explicitly cleared too.

### Adding an encrypted distribution profile

PDF features are separate from layout options. This factory enables AES-256/R6
and requests restricted copying/modification and low-resolution printing:

```c
zhtml2pdf_pdf_features encrypted_features(const char* reader_password, const char* owner_password) {
  zhtml2pdf_pdf_features features;
  zhtml2pdf_pdf_features_init(&features, sizeof(features));
  features.object_streams = ZHTML2PDF_OBJECT_STREAMS_GENERATE;
  features.encryption = ZHTML2PDF_ENCRYPTION_AES_256;
  features.user_password = reader_password;
  features.owner_password = owner_password;
  features.allow_copy = 0;
  features.allow_modify = 0;
  features.printing = ZHTML2PDF_PRINT_LOW_RESOLUTION;
  return features;
}
```

Add the factory before `main()`. After its initial feature configuration, obtain
passwords from application secret management and assign the encrypted profile.
For a local demonstration, environment variables can supply them without
putting passwords in source code or command-line arguments:

```c
const char* reader_password = getenv("PDF_READER_PASSWORD");
const char* owner_password = getenv("PDF_OWNER_PASSWORD");
if (reader_password == NULL || owner_password == NULL) {
  fprintf(stderr, "Both PDF password environment variables are required\n");
  return 1;
}
features = encrypted_features(reader_password, owner_password);
```

Keep the example's PDF 2.0 setting; AES-256/R6 is incompatible with explicit
PDF 1.4/1.5/1.6. Passwords must be distinct, nonempty printable ASCII strings of
1..127 bytes. Permission flags depend on reader enforcement, not the worker
sandbox. Metadata stays encrypted by default.

### Ownership, overrides and policy tuning

- A struct copy is shallow: string fields remain borrowed pointers. The example's
  string literals have static lifetime. For dynamic titles/CSS/passwords, keep
  their storage alive until `zhtml2pdf_render()` returns.
- Create a local options copy for each job; do not mutate a shared profile while
  another thread renders with it. Keep `struct_size` and `abi_version` intact.
- Explicit paper/orientation/margins win over `@page`. Font/color options are
  inherited defaults; document CSS can override them. Use `css_override` for
  selected template rules, respecting CSS specificity and `!important`.
- `include_dates=0` removes automatic dates, but is not a guarantee of
  byte-for-byte deterministic PDFs. For explicit dates, enable dates and set
  ISO 8601 `creation_date`/`modification_date` instead.
- The policy above is an example budget, not a universal deployment setting.
  `max_memory_bytes` limits virtual address space, not RSS; tune it and the
  deadline with your fonts, images and workload. Strict CSS/fonts reject detected
  omissions/missing glyphs instead of accepting partial output.
- Isolation remains mandatory (`require_sandbox=1` from the initializer).
  Embed images; setting `allow_local_images=1` does not enable filesystem access.

## PDF versions and features

Selecting a version does not enable every capability in that PDF specification.
QPDF enforces final output versions after rendering.

All `zhtml2pdf_pdf_version` values:

| Constant | Value | Version and implemented capabilities |
| --- | --- | --- |
| `ZHTML2PDF_PDF_AUTO` | `0` | Retain the generated version; QPDF can raise it for object streams. AES-256 selects PDF 2.0. |
| `ZHTML2PDF_PDF_1_4` | `1` | PDF 1.4: text/vector/raster content and transparency; object-stream generation and AES-256 rejected. |
| `ZHTML2PDF_PDF_1_5` | `2` | PDF 1.5: above plus optional object and cross-reference streams; AES-256 rejected. |
| `ZHTML2PDF_PDF_1_6` | `3` | PDF 1.6: inherits the implemented 1.5 capabilities; AES-256 rejected. |
| `ZHTML2PDF_PDF_1_7` | `4` | PDF 1.7: above plus AES-256/R6 with Adobe extension level 8 recorded in the catalog when encryption is enabled. |
| `ZHTML2PDF_PDF_2_0` | `5` | PDF 2.0: implemented document/object-stream capabilities and standard AES-256/R6. |

The separate `zhtml2pdf_pdf_features` struct preserves the options ABI.
Initialize it with `zhtml2pdf_pdf_features_init(&features, sizeof(features))`.
An incompatible initializer size is rejected without writing to the buffer.

### PDF feature fields

| Field | Default | Meaning and accepted values |
| --- | --- | --- |
| `struct_size` | `sizeof(zhtml2pdf_pdf_features)` | ABI buffer size in bytes; must match exactly. Set by the initializer; do not modify. |
| `abi_version` | `1` | Must be `1`; set by the initializer. |
| `object_streams` | `ZHTML2PDF_OBJECT_STREAMS_PRESERVE` | Object-stream mode; all values are listed below. Generation requires PDF 1.5 or newer; AUTO is allowed. |
| `encryption` | `ZHTML2PDF_ENCRYPTION_NONE` | Encryption mode; all values are listed below. |
| `user_password` | `NULL` | Reader/opening password. Must be `NULL` without encryption; required with AES-256. |
| `owner_password` | `NULL` | Owner password for unrestricted access. Must be `NULL` without encryption; required with AES-256 and must differ from the user password. |
| `allow_copy` | `1` | `1` permits copying/extraction; `0` requests its restriction. Requires encryption when set to `0`; accessibility extraction remains allowed. |
| `allow_modify` | `1` | `1` permits modifications; `0` restricts document assembly, annotations, forms and other editing categories together. Requires encryption when set to `0`. |
| `printing` | `ZHTML2PDF_PRINT_FULL` | Printing permission; all values are listed below. Restrictions require encryption. |
| `encrypt_metadata` | `1` | `1` encrypts metadata when encryption is enabled; `0` requires encryption and excludes metadata from encryption. Does not make every information-dictionary string public. |

AES passwords must be distinct, nonempty, NUL-terminated printable ASCII
strings of 1..127 bytes (characters `0x20..0x7e`). Unicode password normalization
is not implemented. Their storage is borrowed until rendering returns; obtain
real passwords from application secret management.

All `zhtml2pdf_object_streams` values:

| Constant | Value | Meaning |
| --- | --- | --- |
| `ZHTML2PDF_OBJECT_STREAMS_PRESERVE` | `0` | Preserve object streams from the generated PDF; do not request generation. |
| `ZHTML2PDF_OBJECT_STREAMS_DISABLE` | `1` | Write objects without object streams. |
| `ZHTML2PDF_OBJECT_STREAMS_GENERATE` | `2` | Generate object streams for eligible objects; incompatible with explicit PDF 1.4. |

All `zhtml2pdf_encryption` values:

| Constant | Value | Meaning |
| --- | --- | --- |
| `ZHTML2PDF_ENCRYPTION_NONE` | `0` | No encryption. Both password pointers must be `NULL`, `allow_copy=1`, `allow_modify=1`, `printing=ZHTML2PDF_PRINT_FULL` and `encrypt_metadata=1`. |
| `ZHTML2PDF_ENCRYPTION_AES_256` | `1` | AES-256, revision 6 (R6); requires both passwords and AUTO/PDF 1.7/PDF 2.0. RC4 and revision 5 are not options. |

All `zhtml2pdf_printing` values:

| Constant | Value | Meaning |
| --- | --- | --- |
| `ZHTML2PDF_PRINT_FULL` | `0` | Permit full-resolution printing. |
| `ZHTML2PDF_PRINT_LOW_RESOLUTION` | `1` | Request low-resolution-only printing; requires encryption. |
| `ZHTML2PDF_PRINT_NONE` | `2` | Request no printing; requires encryption. |

Restrictions and nondefault metadata-encryption settings require encryption.
AES requires auto/1.7/2.0; older explicit versions fail rather than silently
upgrading. Compression, linearization and object streams can be combined with
AES. JPEG-quality settings are not exposed.

The owner password permits unrestricted access. PDF permission flags depend on
reader enforcement and are not a security boundary against a reader that ignores
them. Opening-password encryption provides confidentiality.

## Reviewing output

[Contributor instructions](contributing.md#pdf-previews-and-visual-regression)
explain how to generate native previews and check pixel baselines.
Encrypted feature previews use the intentionally public test passwords
`test-only-reader` and `test-only-owner`; never use them for real documents.
WebKit comparisons are transitional and expose differences rather than establish
pixel-identical output.
