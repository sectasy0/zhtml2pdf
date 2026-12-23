# Roadmap to 1.0 Production Readiness

This roadmap defines the release gates for `zhtml2pdf` 1.0. It is an ordered
checklist, not a release schedule. A feature being implemented or a test passing
in a diagnostic image does not by itself satisfy a release gate.

## 1.0 scope

Version 1.0 will mean that the supervised native renderer and its documented
public API have been validated for the explicitly supported deployment
environments. It will not mean that arbitrary HTML is safe, that every PDF
profile is certified, or that this repository provides a complete rendering
service.

The production route is the native `zhtml2pdf_render()` API and its supported
bindings. The transitional WebKit comparison route is out of scope for
production support. JavaScript execution and an HTTP service, authentication,
queueing, and application-level backpressure are also out of scope.

## Existing capabilities

The following are implemented capabilities, not roadmap promises. Exact syntax,
limits, and examples are documented in [Rendering](docs/rendering.md) and the
[C API guide](docs/c-api.md).

| Area | Available today |
| --- | --- |
| Native rendering | Loom parses static HTML with Lexbor and renders PDF directly with Pango, Cairo, and QPDF. The default C API runs the renderer in a supervised worker; it does not start a browser or execute JavaScript. |
| Document layout | Print-oriented HTML elements, CSS selectors and generated content; page sizing and print media queries; typography, tables, lists, flex layouts, bounded grid layouts, floats, positioning, transforms, and multi-page pagination. This is a documented subset, not browser-equivalent HTML/CSS. |
| Typography and languages | Pango text shaping, font fallback, embedded or snapshotted font resources, Unicode text, right-to-left direction, and missing-glyph diagnostics. Output depends on installed fonts and native library versions. |
| Images and resources | PNG, JPEG, SVG, data-image URIs, CSS backgrounds, and caller-supplied stylesheet/resource snapshots. The supervised worker does not fetch arbitrary external resources or read local image files. |
| PDF options | Page geometry, metadata and date controls, compression, object streams, linearization, PDF versions, and AES-256 revision 6 encryption. |
| PDF profiles and forms | PDF/A-2b and PDF/UA-1 structural output and preflight checks; HTML controls can produce AcroForm fields. PDF/X-4 is currently rejected pending a suitable color workflow. Profile output is not a blanket conformance certification. |
| Barcodes | Native vector output for Zint-supported linear and 2D symbologies, including QR codes, with validation of data and options. |
| API and supervision | C ABI for rendering, independent result ownership, policy limits, cancellation, resource bundles, preflight JSON reports, and per-render diagnostics/metrics. The library limits each instance to four active workers and reports excess work as `BUSY`. |
| Language bindings | Wrappers and tests exist for Python, Node.js, PHP, Ruby, Go, Rust, Java, and .NET. Feature parity with the newest native API is not guaranteed; see the binding documentation and the capability audit in F3. |
| Deployment | A browser-free standalone worker image and deployment guidance for Linux, macOS, and Windows. The Docker image is a worker, not a network service; applications must provide transport, authentication, queueing, and service-level limits. |

Important boundaries: JavaScript is not run; external network resources are not
loaded; full HTML5 parsing, complete CSS support, arbitrary stacking and
positioned-element fragmentation are not provided. Consult the supported profile
before treating an existing browser template as compatible.

## Functional roadmap

The renderer already supports a substantial print-focused HTML/CSS and PDF
profile. The goal is to improve useful document workflows, not to become a
general-purpose web browser. The current feature inventory and exact supported
syntax are maintained in [Rendering](docs/rendering.md); do not duplicate that
inventory here or treat existing capabilities as unimplemented roadmap items.

### F1. Extend the existing print-layout profile

Prioritize these bounded gaps according to real template and user demand:

- [x] Add `fit-content(<length>)` to explicit `grid-template-columns` tracks;
  define argument units, automatic minimum behavior, and spanning-item limits.
- [x] Add `prefers-color-scheme` and `prefers-reduced-motion` to the finite
  print-media profile with deterministic defaults and explicit non-matches.
- [x] Support a direct fixed child of a transformed block, scoped to the page
  containing that owner in buffered multi-page output.

These increments are now implemented with bounded syntax and explicit
rejections. They do not imply complete CSS Grid, arbitrary media queries, or
general positioned-element fragmentation.

**Exit criteria per increment:** Focused layout tests cover positive, negative,
boundary, and multi-page cases; approved visual regressions pass; unsupported
combinations remain diagnosable; the rendering guide is updated.

### F2. Improve fidelity of existing document and PDF features

- [ ] Use representative customer-style templates to identify the highest-cost
  gaps in tables, pagination, typography, images, links/bookmarks, barcodes, and
  AcroForm behavior.
- [x] Prioritize accessibility improvements within the supported tagged-PDF and
  PDF/UA profile, including semantic structure and alternative-text handling;
  see the progress and remaining review below.
- [ ] Validate claimed PDF/A, PDF/UA, and PDF/X behavior with suitable independent
  validators; report unsupported cases rather than implying universal
  conformance.

Progress:

- [x] Check PDF/A and PDF/UA samples with veraPDF and the previous experimental
  PDF/X output with proof-pdf; document failures and unsupported cases. These
  sample checks do not complete profile validation; see
  [independent validation](docs/contributing.md#independent-pdf-profile-validation).
- [x] Repair PDF/A stream delimiters and PDF/UA font mappings and XMP extension
  metadata found by veraPDF; provide a repeatable independent validation command.
- [x] Preserve article and table-row semantics in tagged output, and treat
  `aria-hidden` graphics as artifacts, with focused regressions.
- [x] Preserve list bodies and labels, cell spans and header scopes, and unique
  note IDs; reject unsupported list, table, opacity and hidden-navigation cases.
- [x] Support image `aria-label`, SVG `<title>` and text-only `aria-labelledby`
  alternatives with explicit diagnostics for unsupported references.
- [x] Resolve image self-references in `aria-labelledby` using the image's own
  accessible name, in reference order.
- [x] Support nested and simple literal generated text in image label references, including
  hidden descendants and block/inline spacing, with bounded traversal.
- [x] Include simple HTML image `alt` text in image label references, preserving
  hidden-content rules, spacing and name-size limits.
- [x] Include direct text-only SVG titles in image label references with the
  same hidden-content and resource limits.
- [x] Apply the same bounded SVG title validation to an image's own accessible
  name, including self-references, instead of silently accepting complex titles.
- [x] Avoid adding synthetic punctuation to extracted text when tagging
  images and barcodes; independently validate the hidden-graphics specimen.
- [x] Surface QPDF finalization warnings in supervised render diagnostics and
  preflight reports, including when a render succeeds.
- [x] Independently check PDF/X-4 output with proof-pdf 0.5.0; the check
  identified a monitor-class ICC profile and XMP errors. The
  conformance runner also reports preflight warnings for passing samples.
- [x] Correct PDF/X identification, trapping and document-management XMP in
  the experimental date-enabled output; retain optional dates for other modes.
- [ ] Resolve untagged PDF/UA decorative drawing operations and review reading
  order with assistive technology.
- [x] Reject PDF/X requests that disable required dates, including in preflight.
- [x] Reject remaining PDF/X requests until a printer color workflow is available,
  rather than emit output known to fail independent validation.
- [ ] Use a genuine printer output profile with an appropriate colour workflow
  for PDF/X; independently validate the result.

An experimental CMYK printer-profile workflow passed proof-pdf 0.5.0 on a
simple text sample, but a two-page sample with gradients, transparency, PNG and
SVG failed its print-production checks for RGB transparency blending, RGB
images and low image resolution. These checks include production policy, not
just PDF/X syntax. The experiment is not enabled; a printer-approved color
workflow and representative independent validation are still required.

Cairo can emit a damaged intermediate cross-reference table for artifact tags;
QPDF reports and repairs it during finalization. A clean intermediate and
correct artifact tagging of decorative drawing operations remain required,
even when a repaired final PDF passes a structural check.

This phase improves existing capabilities; it does not imply that these
features are absent today. Feature requests should be ranked by document impact
and compatibility with the bounded, deterministic renderer.

**Exit criteria:** Each selected improvement has a documented before/after
example, regression coverage, and independently reviewed output where a
conformance claim is involved.

### F3. Close public API and binding feature gaps

- [x] Inventory which maintained bindings expose the supervised renderer and
  which expose the newer policy, cancellation, resource-snapshot, and preflight
  capabilities; see [language bindings](bindings/README.md#runtime-requirements).
- [ ] Agree on a supported capability set per binding, then fill the highest
  impact gaps with idiomatic APIs and matching examples.
- [ ] Add binding tests for ownership/lifetimes, errors, resource limits, and
  cancellation where the capability is exposed.

Do not promise identical APIs where a language runtime cannot safely or
naturally expose a capability. Document deliberate differences and migration
paths instead.

**Exit criteria:** The capability matrix is published, every supported binding
has tested examples for its promised features, and no wrapper silently falls
back to an unsupervised renderer.

### Feature scope boundaries

Unless user demand changes the product direction, 1.0 and the follow-on feature
work remain static-document rendering. JavaScript execution, network fetching
of document resources, full HTML5 parsing, complete browser CSS compatibility,
and arbitrary stacking/fragmentation are not goals. Resource snapshots and
explicitly supported CSS are the intended integration model.

Feature acceptance requires an explicit use case, bounded implementation
scope, resource/security review, API and documentation impact, regression
coverage, and a decision about compatibility before work starts.

## Release gates

### 1. Define and freeze the support contract

- [ ] Publish the exact supported OS, architecture, minimum OS/kernel, compiler,
  and native dependency combinations for 1.0.
- [ ] State the supported API and binding versions, compatibility guarantees,
  and deprecation policy.
- [ ] Document the threat model, supported input/resource limits, sandbox
  requirements, and differences in resource enforcement across operating
  systems.
- [ ] Define deployment-level throughput, latency, memory, and availability
  targets, with the workload and hardware used to measure them.
- [ ] Mark unsupported platforms, configurations, and the WebKit route clearly
  in user-facing documentation.

**Exit criteria:** The support matrix and operational targets are reviewed and
specific enough to turn into automated release checks.

### 2. Close native dependency diagnostics

- [ ] Run memory and race diagnostics against the same dependency versions,
  build options, and runtime configuration shipped to production; do not treat
  diagnostic-only patched dependencies as evidence about the production image.
- [ ] Resolve or explicitly disposition every unsuppressed native diagnostic
  that can affect the supported native rendering path. Record upstream status,
  impact, mitigation, and owner for any accepted residual risk.
- [ ] Exercise the production worker and supervisor under the supported
  diagnostic toolchains, including repeated renders, cancellation, timeouts,
  worker failure, and cleanup.
- [ ] Make the required native diagnostics reproducible and retain their
  machine-readable results with the build artifacts.

The current native diagnostics report meaningful progress, but the deployment
guide explicitly says broader instrumented dependency verification is still
required. The known WebKit diagnostics are not a production-path gate while
WebKit remains excluded from the 1.0 support contract.

**Exit criteria:** No unresolved high-impact memory or race finding affects the
shipping native path, and the evidence is reproducible against the shipping
dependency set.

### 3. Prove isolation and failure behavior on every supported platform

- [ ] Verify on real supported hosts that the worker fails closed when required
  sandbox features are unavailable; demonstrate that no unsandboxed fallback
  can render a document.
- [ ] Test filesystem, network, process-creation, descriptor/handle inheritance,
  temporary-file cleanup, and private-job-directory boundaries for each OS.
- [ ] Validate least-privilege execution and the documented Windows AppContainer,
  macOS Seatbelt, and Linux Landlock/seccomp behavior in their supported
  configurations.
- [ ] Test hostile and malformed HTML, CSS, SVG, images, fonts, resource names,
  and oversized inputs at the public API boundary.
- [ ] Review the C ABI, ownership/lifetime rules, error reporting, cancellation,
  and all supported binding wrappers for consistent fail-closed behavior.

**Exit criteria:** Required controls pass on each supported OS/architecture
combination, and CI records the platform, kernel/runtime, and test result.

### 4. Validate reliability and capacity against declared targets

- [ ] Run the deterministic mutation corpus and soak workload on deployment
  hardware, including the documented long-duration soak profile.
- [ ] Measure end-to-end render latency, queue wait, throughput, worker RSS,
  parent RSS, timeout/error rates, and saturation at and above expected peak
  concurrency.
- [ ] Confirm results stay within the published capacity and resource budgets,
  with no unexplained failures, leaks, or unbounded memory growth.
- [ ] Exercise recovery after `BUSY`, timeout, cancellation, worker crash, and
  temporary storage exhaustion; verify that subsequent valid jobs still work.
- [ ] Review visual regression baselines for the supported document corpus,
  fonts, and dependency environment. Require explicit human approval for
  baseline changes.

**Exit criteria:** The measured workload meets the published service targets,
and failure/recovery behavior is demonstrated without relying on unbounded
application retries or queues.

### 5. Verify output claims and compatibility

- [ ] Validate ordinary PDF output with independent PDF readers and structural
  checks on the supported corpus.
- [ ] For each advertised PDF/A, PDF/UA, and PDF/X profile, check representative
  outputs with appropriate independent validators and document known limits.
  Do not describe a profile as certified unless the required external
  conformance process has actually been completed.
- [x] Test barcode/QR output, forms, metadata, encryption, fonts, Unicode/RTL,
  images, pagination, and resource bundles where those capabilities are
  supported. The Linux [integration](tests/integration.zig) and
  [visual](tests/production_quality.py) checks include barcode specimens, but
  do not establish scanner readability across devices.
- [ ] Run ABI and binding compatibility tests from clean environments for every
  binding included in 1.0.
- [ ] Define the supported HTML/CSS subset and ensure unsupported features
  produce documented diagnostics rather than silently misleading output.

**Exit criteria:** Every published capability has a repeatable test and
reviewed evidence; public API and binding compatibility expectations are
documented.

### 6. Make builds and releases supportable

- [ ] Produce versioned release artifacts for the supported platform matrix,
  with checksums, dependency/font manifests, and an SBOM.
- [ ] Establish a dependency update and vulnerability triage policy; test
  updates against functional, security, memory, and visual gates before
  adoption.
- [ ] Document immutable image deployment, least-privilege container settings,
  private writable storage, resource budgets, monitoring, incident response,
  and rollback.
- [x] Publish operational guidance for queue limits, the four-worker-per-library
  capacity, timeouts, result-buffer ownership, and sensitive diagnostics; see
  [deployment](docs/deployment.md#default-policy) and [C API ownership](docs/c-api.md#independent-results-and-errors).
- [ ] Add release notes, a versioning policy, and a reproducible release process.

**Exit criteria:** A release can be rebuilt and verified from recorded inputs,
deployed by immutable artifact identity, monitored, and rolled back using the
published procedure.

## 1.0 go/no-go checklist

Cut 1.0 only when all of the following are true:

- [ ] The supported contract and workload targets are approved.
- [ ] All required CI jobs pass on the exact release commit for every supported
  platform and binding.
- [ ] Production-path isolation and dependency diagnostics meet the gates above;
  accepted residual risks are documented and approved.
- [ ] Reliability, capacity, and output-claim evidence meets the published
  targets.
- [ ] Release artifacts, SBOM, checksums, operational documentation, and
  rollback procedure are available.

Any waived criterion must name the risk, affected users/configurations,
mitigation, approver, and follow-up milestone. A waiver must not be presented as
a passed gate.

## Current baseline

The repository already has a supervised native API, mandatory sandboxing,
resource limits, broad integration coverage, cross-platform build/test jobs,
and production-oriented corpus, fuzz, soak, visual, and memory checks. The
remaining work is to turn those checks into evidence against the exact supported
production environments and explicit release targets. The deployment guide
records the current diagnostic limitations; review it alongside this roadmap
when updating release status.
