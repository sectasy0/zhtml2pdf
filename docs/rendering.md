# Native rendering and PDF options

[README](../README.md) | [C API](c-api.md) | [Architecture](architecture.md)

## Supported document profile

Loom is a document layout engine, not a complete browser implementation.
Review PDFs from your actual templates and keep fonts/native-library versions
consistent between development and deployment.

| Area | Supported behavior |
| --- | --- |
| HTML | HTML5 parsing with Lexbor; headings, paragraphs, mixed inline/block text, line breaks, figures/captions, lists, nested lists, ordered `start`/`value`, preformatted/code content, small text, subscript/superscript, HTML5 named and numeric character references |
| Typography | Pango shaping, font-family fallback lists, size/weight/style, line height, letter spacing, alignment including justification, preserved whitespace, `pre-wrap`, underline/strikethrough, Unicode uppercase, embedded `@font-face` assets |
| Direction | HTML `dir`, CSS `direction`, RTL/LTR paragraphs and `text-align: start/end`; font fallback and missing-glyph diagnostics |
| Selectors | Element/class/id, compound selectors, descendant/child/sibling combinators, presence/equality attributes, child/type positional selectors, `:not()`, specificity, inline styles and `!important`; `::before`/`::after` text, `attr()` and decimal `counter()` |
| Print CSS | Media-type lists, `not`/`only` modifiers and page width/height/orientation conditions, `@page` size/margins, explicit page breaks, `break-inside: avoid`, `page-break-inside: avoid`, `widows` and `orphans` |
| Boxes | Margins, padding, borders, box sizing, widths/heights and minimum sizes, maximum width, shrink-to-fit inline blocks, floats/clear, relative offsets, absolutely positioned descendants of positioned containers, flex rows/columns/wrapping and bounded explicit grid placement |
| Decorations | Named/hex/RGB/RGBA colors, alpha, single-page block opacity and isolation contexts, simple linear gradients with evenly spaced stops, uniform corner radii and clipping, 2D transforms and flat 3D rotations/translations/scaling without perspective, positioned-child `z-index` ordering |
| Tables | Wrapping cells, captions, collapsed/separate borders, `border-spacing`, percentage column preferences, RTL column order, `colspan`/`rowspan`, vertical alignment, repeated leading `thead` rows and pagination of connected rowspan groups |
| Images | PNG/JPEG, data-image URIs, SVG through librsvg, dimensions/aspect ratio, `object-fit`, sized/repeated/layered CSS background images |
| Pages | A4/A5/Letter/Legal/custom sizes, orientation, text/table pagination |
| Furniture | Direct-body fixed headers/footers with `top`/`bottom` and optional `left`, repeated on each page or limited to the first/last page; logos can be included |
| Navigation | Active external and internal links, hierarchical PDF bookmarks from `h1`-`h6`, and generated tables of contents |
| Barcodes | Native linear and 2D barcode boxes encoded by Zint, including QR, Code 128/39/93, EAN/UPC, ITF, Codabar, PDF417, Data Matrix, Aztec, postal and composite symbologies |
| Forms | AcroForm text fields, multiline text, choice lists, checkboxes and radio groups generated from HTML controls |

### Barcode and QR elements

Add a normal box with the `barcode` class, a Zint symbology class, and
`data-value`:

```html
<div class="barcode barcode-code128"
     data-value="ZHTML-2026-001"
     style="width: 180pt; height: 48pt"></div>

<div class="barcode barcode-qr"
     data-value="https://example.com/report"
     data-ecc="m"
     data-alt="QR code for the online report"
     style="width: 96pt; height: 96pt"></div>
```

Barcodes are painted natively as vector geometry and participate in the normal
box model. `width`, `height`, `margin`, `padding`, `border`, position, page
placement and `color` come from CSS. Matrix codes default to 96 × 96 pt;
linear codes default to 180 × 48 pt. Without explicit dimensions, PDF417 uses
180 × 72 pt.

The preferred class names include:

- `barcode-code128`, `barcode-code128ab`, `barcode-gs1-128`, `barcode-code39`,
  `barcode-excode39`, `barcode-code93`, `barcode-code11`, `barcode-code32`;
- `barcode-ean8`, `barcode-ean13`, `barcode-ean14`, `barcode-upca`,
  `barcode-upce`, `barcode-isbn`;
- `barcode-itf`, `barcode-itf14`, `barcode-codabar`, `barcode-code25`,
  `barcode-msi`, `barcode-plessey`, `barcode-telepen`;
- `barcode-qr`, `barcode-microqr`, `barcode-rmqr`, `barcode-datamatrix`,
  `barcode-pdf417`, `barcode-micropdf417`, `barcode-aztec`, `barcode-maxicode`,
  `barcode-dotcode`, `barcode-hanxin`, `barcode-gridmatrix`, `barcode-ultracode`;
- postal/industry identifiers such as `barcode-postnet`, `barcode-planet`,
  `barcode-usps-imail`, `barcode-rm4scc`, `barcode-kix`, `barcode-mailmark`,
  `barcode-japanpost`, `barcode-koreapost`, `barcode-auspost`, `barcode-upu-s10`,
  `barcode-vin`, `barcode-hibc-*`, `barcode-dbar-*` and `barcode-gs1-128-cc`.

Every Zint symbology can also be selected without an alias by
`class="barcode barcode-id-<id>"`, `data-symbology="<id or name>"` or
`data-type="<id or name>"`. This deliberately exposes the full current Zint
set instead of limiting HTML to a short list.

Supported attributes are:

- `data-value` (required); if absent, trimmed element text is used;
- `data-ecc` = `l`/`m`/`q`/`h` or `1`–`4` for QR family;
- `data-primary` for composite/MaxiCode primary data;
- `data-gs1="true"`, `data-eci`;
- `data-option-1`, `data-option-2`, `data-option-3` for symbology-specific Zint
  options;
- `data-hrt`, `data-quiet-zone`, `data-whitespace-width`,
  `data-whitespace-height`, `data-border-width`, `data-rotate`;
- `data-alt`, required for `PDF/UA-1`; decorative barcodes may use
  `role="presentation"` or `data-alt=""`.

Invalid data, a wrong checksum, unsupported combinations and invalid Zint
options fail the render explicitly. Binary values are UTF-8; the normal
document input limit applies. Human-readable text, foreground vector color and
the quiet-zone background are painted inside the PDF page bounds.

### Interactive form controls

Named HTML form controls become real AcroForm widgets. The supported elements
are `<input>` (ordinary text types), `<textarea>`, `<input type="checkbox">`,
`<input type="radio">` and `<select>`. Every control requires a nonempty `name`.
`value`, `checked`, `selected`, `required`, `readonly`, `disabled` and textarea
content are transferred to the PDF field.

```html
<label>Reference
  <input name="reference" value="ORD-42" required>
</label>
<textarea name="notes">Customer notes</textarea>
<input type="checkbox" name="approved" checked>
<input type="radio" name="finish" value="matte" checked>
<input type="radio" name="finish" value="gloss">
<select name="stock">
  <option selected>Uncoated</option>
  <option>Coated</option>
</select>
```

CSS controls the visible box size and placement. Radio controls sharing a
`name` become one field group. Missing names, duplicate incompatible fields and
invalid rectangles fail the render. Interactive fields are deliberately not
combined with PDF/A, PDF/X or PDF/UA conformance until dedicated appearance
streams and accessibility structure are available for the selected profile.

## Public preflight API

Preflight runs the same supervised render, PDF finalization and conformance
checks as a normal conversion, but discards the PDF bytes. It returns a
machine-readable report instead:

```json
{
  "schema_version": 1,
  "ok": true,
  "status": "ok",
  "pages": 2,
  "unsupported_css": 0,
  "missing_glyphs": 0,
  "form_fields": 13,
  "issues": []
}
```

On validation failure the native status remains the corresponding render
status, while the result still carries an `ok: false` report. Every issue has a
stable `code`, `severity`, human-readable `message`, and optional `page`/`field`.
An `ok: true` report can contain `warning` issues: `pdf_metadata_warning`
indicates that QPDF reported warnings while finalizing the PDF. Inspect these
warnings even when the status is successful.
The C entry points are `zhtml2pdf_preflight()` and
`zhtml2pdf_preflight_with_resources()`; read the owned JSON with
`zhtml2pdf_preflight_json()`, then release the ordinary render result.

The Python, Node.js, PHP, Ruby, Go, Rust, Java and .NET bindings expose
`preflight` with their existing options, features, policy, stylesheets and
resources inputs. Python, Node.js, PHP, Ruby and Go return decoded report
objects; Rust, Java and .NET return the versioned JSON string for explicit
deserialization.

In the native profile, `<small>` renders at 83% of its inherited font size;
an explicit CSS `font-size` takes precedence.
`list-style-position: inside` puts list markers in the text flow; outside
markers retain the existing hanging layout.

Separate-border tables default to 2px border spacing, and cells default to 1px
padding. Use `border-spacing: 0` and `td, th { padding: 0; }` for a reset.
Percentage cell widths are preferences rather than minimum content widths;
overcommitted percentages must not force an otherwise fitting table off-page.

Background images use the same image policy and resource budgets as `<img>`.
Use `background-image`, `background-position`, `background-size` and
`background-repeat` for independent layers; the first image is painted on top.
Supported repeat modes are `repeat`, `repeat-x`, `repeat-y` and `no-repeat`.
Sizes accept lengths, percentages, `auto`, `contain` and `cover`.
Layers are clipped to the box; excessive tile counts fail within the resource
budget. The existing single-image `background: url(...) ... no-repeat` shorthand
remains supported. Absolute legends do not consume normal-flow height.

### Links, bookmarks and tables of contents

Links with `http:`, `https:`, `mailto:` and `tel:` destinations become active PDF
URI annotations. Fragment links such as `href="#details"` target elements with a
matching `id`. Unsafe or unsupported URI schemes are not fetched or emitted as
PDF actions.

### Paged media

Loom supports a focused native paged-media profile:

- named page families with `page: <identifier>` and `@page <identifier>`;
- `@top-left`, `@top-center`, `@top-right`, `@bottom-left`,
  `@bottom-center`, `@bottom-right`, left/right corner and side margin boxes;
- `position: running(<name>)` with `content: element(<name>)`;
- `string-set: <name> content()` with `content: string(<name>)`;
- `counter(page)`, `counter(pages)` and nested `counters(name, separator)`;
- `float: footnote`, painted in the page's bottom area;
- `column-count`, `column-width` and `column-gap` for balanced block flow.

```css
@page report {
  margin: 20mm;
  @top-left { content: element(report-header); }
  @top-right { content: "Page " counter(page) " / " counter(pages); }
  @bottom-left { content: string(chapter); }
}

.report { page: report; }
.report-header { position: running(report-header); }
.chapter { string-set: chapter content(); }
.article { column-count: 2; column-gap: 18pt; }
.note { float: footnote; }
```

Page rules use the same `size` and margin syntax as the existing `@page`
profile. Margin boxes support the ordinary text/color/font declarations.
Column layout fragments block-level children into balanced columns; arbitrary
inline fragmentation through columns is not yet supported.

Every `h1` through `h6` in a static, untransformed heading context with rendered
text becomes a hierarchical PDF bookmark. Bookmark nesting follows heading
levels. Headings inside positioned, transformed, opacity or isolation contexts
remain visible but do not receive Cairo destination tags, avoiding invalid PDF
tag nesting. Headings retain an existing `id` or receive an internal destination
name. Text from links and bookmarks remains ordinary selectable PDF text.

To generate a table of contents, place an empty element with
`class="table-of-contents"` or `data-toc` before the document's headings:

```html
<div class="table-of-contents"></div>

<h1 id="overview">Overview</h1>
<h2>Results</h2>
```

The placeholder's existing children are replaced with an ordered list. Entries
are links to the headings and include the final page number. Headings without
an `id` receive a collision-free `zhtml2pdf-toc-*` identifier. Generated nodes
use `toc-list`, `toc-entry`, `toc-level-N` and `toc-page-number` classes so
stylesheets can control numbering, indentation and separators.
Add `data-toc-exclude` to headings that should remain in the PDF outline but not
appear in the generated table of contents, such as a cover title or card labels.

Table-of-contents pagination is resolved iteratively. If the page numbers or
the number of pages do not stabilize within the renderer's bounded passes, the
render fails explicitly instead of producing an inconsistent table.

### Layout and stylesheet compatibility

Floated sibling elements exclude text on their left or right, including
individual lines that return to full width below a float. `clear: left`,
`right` and `both` start following blocks below the matching floats.

Flex supports row/column direction and reversal, wrapping and wrap reversal,
grow/shrink/basis, `order`, main-axis distribution, cross-axis alignment and
row/column gaps. The browser default is content-sized items (`flex: 0 1 auto`),
not equal-width columns. Set `flex: 1; min-width: 0` explicitly for equal shares.

Grid supports up to 32 total columns with lengths, percentages, weighted
`fr`, `auto`, numeric `repeat()` and length- or percentage-minimum `minmax()` tracks.
Column tracks also support `min-content` and `max-content`, including items
spanning matching intrinsic tracks and fixed-size tracks. Mixed intrinsic types
and intrinsic and flexible tracks in one span are not yet supported.
`minmax(auto, <flex>)` is also supported.
Flexible columns, and flexible rows in a definite-height grid, honor their minima and
leave unused space when their `fr` factors sum to less than one.
In definite-height grids, `align-content` distributes row tracks and stretches
`auto` rows, including implicit rows.
`justify-content` distributes column tracks and stretches `auto` columns for
`normal` or `stretch`.
Zero-factor tracks and automatic minimum contributions of non-spanning
fractional-grid items are supported.
Fixed-maximum `minmax()` tracks grow from their minimum up to the maximum
when space is available.
Positive and negative `grid-column`/`grid-row` line numbers, their `-start` and
`-end` longhands, numeric `grid-area` shorthand, and numeric or named `span` place items
across tracks; negative lines count from the end of the explicit grid. Placement
requiring lines before the explicit grid is rejected.
Implicit columns and rows support `grid-auto-columns` and `grid-auto-rows`
track lists that repeat across implicit tracks, using the same supported track
sizes as explicit tracks.
Explicit rows, row/column auto-flow, dense placement
and item alignment are supported, with at most 4096 implicit rows.
Named rectangular areas in `grid-template-areas` (up to 32 names), their implicit
start/end lines and explicit named lines (up to 256 names per axis) are supported
with simple ASCII identifiers. Explicit `grid-template-columns` tracks support
`fit-content(<length>)` with `px`, `pt`, `mm`, `cm`, `in`, `em` and percentage
lengths (including unitless zero). Percentages resolve against the available
grid width. The automatic minimum can exceed the requested cap when min-content
requires it. Spanning items across fit-content tracks are rejected.
`calc()` arguments, implicit `grid-auto-columns`, `grid-template-rows`,
intrinsic row tracks, subgrid and intrinsic `minmax()` sizing remain
unsupported.

Flat 3D transforms support `rotateX`, `rotateY`, `rotateZ`, `rotate3d`,
`translateZ`, `translate3d`, `scaleZ`, `scale3d` and affine `matrix3d`,
including compositions with supported 2D transforms and a length-valued 3D
transform origin. Perspective matrices and preserved 3D scenes remain unsupported.
Single-page stacking contexts order relatively positioned `z-index` descendants
through intervening static, untransformed blocks alongside positioned siblings.
Single-page block borders are painted before their positioned descendants,
including descendants with a negative `z-index`.
Within supported single-page contexts, transformed boxes create a stacking
context and a containing block for absolute descendants. Positioned
`z-index: auto` blocks can promote supported descendants to an accessible
ancestor context.
Supported single-page block `opacity` contexts composite their descendants as
a group and isolate their stacking order. `isolation: isolate` creates an
isolated stacking context without changing opacity. Neither establishes an
absolute-position containing block. Root-element opacity is composited as a
single group on single-page documents; documents that need pagination or
fragmentation controls are rejected. Unsupported nested arrangements are also
rejected. In eligible multi-page documents, positive
and zero-level positioned stacking items are replayed on each page so they can
paint above earlier in-flow content. Transformed and opacity/isolation stacking
items are replayed across page recordings, including transformed boxes taller
than a printable page, which are clipped at page edges. Eligible positioned
opacity/isolation contexts can span pages and are composited per page.
Page-number and page-count furniture is refreshed for each page alongside
buffered stacking, including in z-indexed fixed boxes. `page-break-before` and
`page-break-after` are honored on
positive and negative stacking items in normal flow; `page-break-inside: avoid`
on oversized items remains unsupported. Page-break controls on absolutely
positioned and fixed boxes are ignored, as required for out-of-flow boxes.
In buffered documents, tall absolute-positioned text boxes are replayed and
clipped across page recordings. Normal-flow break controls inside replayed
stacking boxes are scheduled before replay. `page-break-inside: avoid` keeps
positive and negative normal-flow
stacking items together when they fit on a page. Text layouts in positive and
negative normal-flow stacking items are fragmented across buffered pages with
their `widows` and `orphans` constraints. Eligible multi-page documents replay
root-level negative items behind in-flow content;
negative items nested in replayed stacking items and transparent normal-flow
owners are replayed on later pages as well. Backgrounds and border edges on
decorated normal-flow owners replay with their page fragments, including
negative stacking owners; root-level negative items also replay over the root
background.
Positioned relative inline elements with explicit `z-index` can fragment simple
text across lines when text alignment is `start` or `left`. This path requires
zero margin, padding and border and does not support nested inline stacking,
or transforms. Opacity and isolation are supported for these fragments when
there are no nested inline stacking contexts. Single-line inline opacity and
isolation contexts remain supported.
static grid and flex items with `z-index` are ordered in an accessible
single-page stacking context, including items whose `order` changes their
layout. Static grid/flex item stacking also replays across buffered pages when
the item and its stacking owner fit within one printable page. Equal-`z-index`
layers follow DOM order, matching the tested WebKitGTK print backend. Relatively and
absolutely positioned descendants with `z-index` remain inside their item's
context; absolute positioning still uses the appropriate containing block.
Supported transformed and relatively positioned `z-index: auto` descendants
can contain positioned layers inside the item context.
Absolute descendants with `z-index: auto` can promote supported positioned
descendants into an accessible positioned context or grid/flex item context.
Transformed absolute boxes remain isolated. Unsupported nested arrangements
are rejected.
For documents with an untransformed static body, direct body children with
`position: fixed` and an explicitly declared `z-index` participate in the root
stacking order. This opt-in includes `z-index: auto`. Fixed elements with
`opacity` or `isolation` also join the root order at the auto level when no
`z-index` is declared, since they establish their own stacking contexts.
Direct fixed page furniture without `z-index`, `opacity` or `isolation` retains
its existing behavior unless a nested fixed element activates root stacking.
Fixed descendants beneath unpositioned block ancestors also join the root
stacking order and remain viewport-relative. A fixed element directly inside a
transformed block is positioned relative to that block in single-page
documents; this transformed-containing-block case is not supported in buffered
multi-page documents. Indirect transformed ancestors, fixed ancestors,
opacity/isolation ancestors and positioned ancestors with a `z-index` remain
unsupported. In eligible buffered multi-page documents, fixed
`z-index` boxes replay at the same viewport position on every page and are
clipped at page edges, including when taller than the printable page. Page
counters in z-indexed fixed boxes are refreshed for each buffered page.
Intervening inline ancestors are rejected. Width stretching is supported when
the fixed element declares `z-index` or creates an opacity/isolation context;
over-constrained RTL offsets are rejected.
Fixed page furniture without a `z-index` is repeated on buffered pages when it
fits in the page margins; overlap with content or paper edges remains invalid.
This does not implement complete CSS stacking or general positioned-element
fragmentation; unsupported cross-page arrangements are rejected.

Stylesheet links and imports can use `data:text/css` URLs or explicitly
supplied local stylesheet snapshots via the supervised C API. Embedded
`@font-face` uses data-font URLs, a private document Fontconfig configuration
and memory-backed font files. `zhtml2pdf_render_with_resources()` additionally
supplies named binary image and font snapshots. HTML `<img src>`, CSS
background `url(...)`, and `@font-face` local URLs resolve those snapshots
against the document or importing stylesheet name; bytes are never copied from
the caller into a worker-visible caller path.

Network stylesheet and font URLs are ignored and reported in CSS diagnostics
(or rejected in strict mode); the legacy renderer logs a warning. Missing local
resources and filesystem stylesheet/font references without a supplied snapshot
fail explicitly; they do not widen the worker sandbox. `allow_local_images`
remains forced to zero in the production worker even when a resource bundle is
present.

Embedded and snapshot fonts are limited to 16 MiB per font, 64 MiB total and
32 faces per document. Snapshot image bytes obey the configured per-image,
pixel and aggregate limits. Resource names must be canonical unique relative
URL paths, media types use `token/token` MIME syntax, at most 256 resources are
accepted, and total binary snapshot input is capped at 96 MiB. Font loading
never changes the process-global Fontconfig configuration.
Media queries apply to `@media`, `<style media>`, `<link media>` and `@import`.
The supported features are `width`, `height`, `aspect-ratio`, their
`min-`/`max-` forms, `orientation`, `color`, `monochrome`, `color-index`,
`resolution`, `grid` (the PDF output is a non-grid device), and `hover` and
`any-hover` (the print profile has no hover capability), combined with nested `and`, `or`, and
`not` conditions. Numeric features also support range comparisons and typed
`calc()`, `min()`, `max()` and `clamp()` arithmetic with supported absolute and font-relative units. Dimensions refer to the output page box
after page sizing independent of viewport features and explicit options. Page
sizes declared inside viewport-dependent queries do not affect the page. Other media features
and query syntax are reported through CSS diagnostics (or rejected in strict mode).
The PDF output profile reports eight color bits per component, zero monochrome
and palette bits, and a 300 dpi print resolution.
It also reports `prefers-color-scheme: light` and
`prefers-reduced-motion: reduce`; `dark` and `no-preference` are valid
non-matches. These are fixed document-output defaults, not configurable host
preferences.
Keep linked image URLs embedded as well. Generated content supports quoted
strings, `attr()`, decimal `counter()`, `counter-reset` and `counter-increment`;
it does not implement arbitrary browser-generated content or `counters()`.

CSS delimiter scanning respects quoted text, escapes, comments and nested
blocks/functions. Malformed strings or mismatched delimiters encountered by
the scanner fail explicitly; nesting is limited to 128 levels. This is not a
complete CSS Syntax tokenizer: the supported selector and value subsets above
still apply, and CSS escapes are not universally decoded.

### Legacy wkhtmltopdf print profile

For templates migrated from patched-Qt wkhtmltopdf 0.12.6, opt in explicitly:

```html
<style>
  @page {
    size: A4;
    margin: 10mm;
    -loom-print-profile: wkhtmltopdf;
  }
</style>
```

This remains native Loom rendering; it does not invoke or require wkhtmltopdf.
The profile reproduces Qt's 96-dpi paper/margin rounding, initial 1.25x print
viewport and overflow-dependent shrinking (limited to 2x), integer CSS font
sizes, normal line metrics, word measurements, table-column rounding and
parent/child margin collapse. It also uses Qt's 5/6 default `<small>` size and
primary-font line metrics when a fallback font supplies a glyph. Negative
image margins contribute their actual ink overflow to the shrink calculation.
CSS points are still points before the final print transform; no document-specific
scale or row-height multiplier is applied.

The default is `-loom-print-profile: native`, retaining the unscaled native
profile. The property also works through Ruby/Rails because it is part of the
input stylesheet; no binding option or ABI change is required. Install the same
fonts as the original deployment: the Linux image includes URW Base35 for
Arial/Times aliases and Droid Sans Fallback for legacy CJK fallback.

This is a compatibility profile for the supported document subset, not a
complete Qt/WebKit implementation. Compare the entire PDF, including wrapping,
checkbox images and footers, with the original output. Identical geometry does
not imply byte-identical PDFs or identical font rasterization.

### Page counters and furniture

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
Base64 data-image payloads may contain percent-encoded characters, as produced
by Rails' Wicked PDF asset helper.

Missing, corrupt, disallowed and oversized images fail rather than disappearing.
In the native C API, use embedded images only; local sources are disabled.
Core local-source confinement remains covered by internal regression tests,
but is not an application-facing native rendering route.

## Limits of the profile

Loom is a print-focused renderer, not a complete CSS engine or browser.
The following are unsupported or only partially supported:

- **Stacking and fragmentation:** arbitrary nested stacking contexts and
  general fragmentation of positioned elements. Multiline inline stacking
  supports only simple relative text with explicit `z-index`, start/left
  alignment, and no margin, padding, border, transform, or nested inline
  stacking contexts. Root-element opacity is limited to single-page documents;
  root opacity that requires pagination or fragmentation controls is rejected.
  Direct fixed children inside transformed blocks are supported in both
  single-page and buffered multi-page documents; in buffered output they are
  painted only on the page containing their transformed owner. Indirect
  transformed ancestors, fixed or opacity/isolation
  ancestors, positioned `z-index` ancestors, and intervening inline ancestors
  remain unsupported. `page-break-inside: avoid` cannot keep an oversized
  stacking item on one page.
- **3D transforms:** perspective, perspective matrices, and preserved 3D scenes.
  Only the documented flat 3D transforms are supported.
- **Grid sizing and placement:** `subgrid`, intrinsic row tracks, intrinsic
  `minmax()` sizing, `fit-content()` outside explicit columns, spanning items
  across fit-content tracks, unsupported mixtures of intrinsic and flexible
  tracks, and placement that needs grid lines before the explicit grid. See
  the grid profile above for supported track sizes and limits.
- **Media queries:** arbitrary media features and host-configurable preference
  values. Print preferences use the fixed defaults documented above; all other
  supported media features are listed in the print-query profile.
- **External resources:** network stylesheets and fonts are not fetched. Use
  inline/data CSS or explicitly supplied local stylesheet snapshots; filesystem
  font references fail explicitly.
- **Intentional scope and document features:** JavaScript is not executed and
  is not part of the project scope; rendering uses static HTML. Lexbor provides
  HTML5 parsing and error recovery, but this does not imply complete browser
  behavior or support for every HTML, SVG, or CSS feature.
- **Other partial CSS behavior:** floats, flex, and grid do not cover every
  browser formatting-context or intrinsic-sizing interaction. Gradients do not
  support arbitrary stop positions; corner radii are uniform; mixed-side
  borders remain straight.

Outside eligible buffered stacking replay, transformed blocks must fit on one
page. Break avoidance cannot keep an oversized block on a single page;
constraints must yield when they cannot fit. This list describes known profile
limits, not an exhaustive CSS specification validator: unsupported declarations
are reported only when detected, and `strict_css=1` rejects the first detected
omission.

### Bounded future increments

Any future expansion remains an independently testable subset, not a commitment
to implement the full CSS specifications:

- **Grid:** `subgrid`, intrinsic row sizing, and `fit-content()` in implicit
  columns or row tracks require separate design and regression work.
- **Media queries:** add a feature only for a concrete print-template use case,
  with a deterministic output value and matching/non-matching tests.
- **Stacking:** indirect transformed ancestors, general nested stacking
  contexts, and arbitrary positioned-element fragmentation remain separate
  work.

Each increment should list its exact accepted syntax and combinations, reject
unsupported combinations explicitly, and add rendering regressions before the
profile documentation is updated.

Matching paper size and font names alone does not establish pixel parity with
a wkhtmltopdf PDF. Use the opt-in legacy print profile where appropriate.
Migration comparisons need equivalent rendered HTML, assets and print settings;
WebKitGTK previews are not a substitute for the original Qt reference.

The renderer produces PDF/A-2b and PDF/UA-1 structures for the supported profile,
but it does not claim external certification. It does not implement digital
signatures or every interactive PDF feature; PDF bookmarks are limited to the
documented `h1`-`h6` outline behavior.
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
| `font_family` | `NULL` | Inherited base font; `NULL` selects `serif`. A supplied family must not be empty/whitespace-only. Comma-separated fallback families are passed to Pango in order. |
| `font_size_pt` | `10` | Inherited base font size in points; must be `>= 0.1` and fit native layout coordinates. |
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
| `include_dates` | `1` | `1` writes dates; `0` removes creation/modification dates and requires both date pointers to be `NULL`. PDF/X-4 requires `1`. |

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
| `worker_path` | `NULL` | `NULL` selects the native name `zhtml2pdf`. The language bindings set `zhtml2pdf.exe` on Windows and `zhtml2pdf` on Linux/macOS. Prefer a trusted absolute executable path in deployments. Borrowed NUL-terminated string; application configuration only, never HTML/user-controlled document data. |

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

int main(void) {

  zhtml2pdf_pdf_options options = report_options();
  zhtml2pdf_pdf_features features;
  zhtml2pdf_pdf_features_init(&features, sizeof(features));
  features.object_streams = ZHTML2PDF_OBJECT_STREAMS_GENERATE;

  zhtml2pdf_render_policy policy;
  if (zhtml2pdf_render_policy_init(&policy, sizeof(policy)) != ZHTML2PDF_OK) {
    fprintf(stderr, "Incompatible render policy ABI\n");
    return 1;
  }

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

Save as `custom-report.c`, build the [shared library](../README.md#requirements),
and run on Linux as a non-root user:

```sh
cc -std=c11 -Izig-out/include custom-report.c -Lzig-out/lib -lzhtml2pdf -o custom-report
export LD_LIBRARY_PATH="$PWD/zig-out/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
./custom-report > report.pdf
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
| `conformance` | `ZHTML2PDF_CONFORMANCE_NONE` | `PDFA_2B`, `PDFUA_1`, `PDFX_4`, or PDF/A + PDF/UA. PDF/X-4 is currently unavailable. Archival profiles reject encryption and interactive fields. |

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

## PDF/A-2b and PDF/UA-1

PDF/A and PDF/UA solve different problems. **PDF/A-2b** is an archival profile:
it requires self-contained PDF 1.7 data, embedded fonts, XMP identification and
an ICC output intent. Encryption, JavaScript and external dependencies are
incompatible with the archival profile. **PDF/UA-1** is a universal-accessibility
profile: it requires tagged semantic content, a logical structure tree, document
language, a real title, marked content and text alternatives for informative
images.

Set `PdfFeatures.conformance` (or the equivalent binding field) to:

| Value | Output profile |
| --- | --- |
| `NONE` | Existing unprofiled PDF |
| `PDFA_2B` | PDF/A-2b output |
| `PDFUA_1` | PDF/UA-1 output |
| `PDFA_2B_PDFUA_1` | Both profiles |

The renderer embeds an sRGB IEC 61966-2.1 output intent, writes XMP
`pdfaid`/`pdfuaid` identification, forces PDF 1.7 for these profiles and marks
the catalog for tagged PDF. HTML elements are mapped to PDF structure tags such
as `Document`, `H1`-`H6`, `P`, `L`/`LI`, `Table`/`TR`/`TH`/`TD`, `Figure`,
`Caption` and `Sect`. The document language comes from `<html lang>` and defaults
to `en`; supply the correct language in templates.
The embedded ICC is LittleCMS's permission-free built-in sRGB matrix profile
(`No copyright, use freely`).
HTML `<article>` and `role="article"` map to PDF `Art`. Table cells are nested
under their corresponding `TR` elements with their effective row and column
spans. Table headers with `scope="row"` or `scope="col"` retain that scope;
otherwise headers in the first row or `thead` are treated as column headers,
and headers in the first column of subsequent rows as row headers. Other
automatic header positions, explicit `auto`/`rowgroup`/`colgroup` scope, and
explicit `headers` associations are rejected in PDF/UA mode. List markers outside the
body use `Lbl`, list content uses `LBody`, and notes receive unique IDs.
Images and barcodes marked
`aria-hidden="true"`, including those with an `aria-hidden` ancestor, are
artifacts and do not require alternative text.

Every informative `<img>` must have a nonempty `aria-label` or `alt`; inline
`<svg>` must have a nonempty `aria-label` or a direct text-only child `<title>`.
`aria-label` takes precedence over `alt` and SVG `<title>`. An explicitly empty
`alt=""` without `aria-label` or `aria-labelledby`, or
`role="presentation"`/`role="none"`, marks the image as an artifact.
Whitespace-only alternatives do not provide an accessible name. An empty
`alt` with an unresolved or empty ARIA name is rejected instead of treated as
decorative. Image
`aria-labelledby` can reference up to 32 elements and takes
precedence over `aria-label`. Missing references are ignored; if none yields a
name, the renderer falls back to `aria-label`, `alt` or SVG `<title>`.
An image can reference its own ID: its `aria-label`, `alt` or SVG `<title>`
then contributes at that position, before or after other references. Nested
text, simple literal generated text, HTML images with an `alt` attribute,
SVG images with a direct text-only `<title>`, and supported inline or block
display are handled;
hidden descendants are excluded unless the directly referenced element is
itself hidden. Referenced subtrees containing form controls, other graphics,
HTML images without `alt`, SVG without a direct text-only `<title>`, explicit
roles, ARIA name overrides, indirect references, `visibility`, or unsupported
`display` values are rejected in PDF/UA mode. SVG titles used as names, including
an image's own title, reject nested elements, ARIA name overrides, roles, and
CSS generated content. For an image's own title, preflight reports
`unsupported_svg_title`; other unsupported reference content reports
`unsupported_image_label_reference`. Referenced names and SVG title names are limited to
16 KiB and 32,768 visited nodes. Missing
alternative text fails a PDF/UA render. A missing document `<title>` receives the
fallback title `Untitled document`; production documents should provide a
meaningful title.

For example, `<svg><title>Revenue</title>...</svg>` was previously rejected
without an `aria-label`. It now produces a Figure with alternative text
`Revenue`, without changing the image. This does not replace a reading-order
review with assistive technology.

For example, `<span id="label" hidden>Annual <img alt="sales"> report</span>`
can label an image with `aria-labelledby="label"`: its resulting alternative
text is `Annual sales report`.

PDF/A-2b cannot be combined with encryption. PDF/UA-1 alone can currently use
the existing supported encryption rules, although encrypted documents still
need a viewer that exposes their accessibility structure. PDF/A-2u is not
implemented because it requires additional Unicode mapping validation. PDF/UA-2
is not implemented because it targets PDF 2.0 and a newer structure model.

These modes produce the required internal structures and are covered by
structural tests. They are not a certification claim: formal conformance must be
checked with an approved PDF/A/PDF/UA validator and reviewed with assistive
technology, especially for reading order and complex layouts.
Independent validation still finds untagged decorative drawing operations in
complex documents. For some artifact tags Cairo emits an invalid intermediate
cross-reference table; QPDF reports warnings and reconstructs it during
finalization. Successful supervised renders include the warning in their
result message, and preflight exposes a `pdf_metadata_warning` issue.
PDF/UA mode rejects opacity groups and inside-positioned
list markers, as well as navigation inside artifacts, including inline links
marked `aria-hidden`. If Cairo cannot associate a Figure with marked content,
the render is rejected with `UnsupportedPdfUaFigure`; this can affect
standalone block images and vector barcodes. Do not assume that a successful
render or preflight proves PDF/UA conformance.

## PDF/X-4

`ZHTML2PDF_CONFORMANCE_PDFX_4` is currently unavailable. Requests with dates
enabled fail with `PdfXColorWorkflowUnavailable`; supervised rendering and
preflight return `UNSUPPORTED`, and preflight reports
`pdfx_color_workflow_unavailable`. Requests with `include_dates=0` instead
report `PdfXDatesRequired`, since PDF/X requires dates.

Independent validation found that the previous output used a monitor-class
sRGB profile, not a printer output profile. PDF/X generation is disabled until
a suitable printer profile and color workflow are implemented and independently
validated. Select another mode if PDF/X is not required; ordinary PDF output
is not a substitute for a conforming print-exchange file.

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
