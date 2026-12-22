#!/usr/bin/env python3
"""Production API corpus, mutation tests, soak metrics and visual baselines."""
import argparse
import collections
import concurrent.futures
import ctypes
import gzip
import hashlib
import json
import math
import pathlib
import random
import subprocess
import time
import tempfile
import sys

import reporting

ROOT = pathlib.Path(__file__).resolve().parent.parent


class Policy(ctypes.Structure):
    _fields_ = [
        ("struct_size", ctypes.c_size_t), ("abi_version", ctypes.c_uint),
        ("timeout_ms", ctypes.c_uint), ("max_memory_bytes", ctypes.c_size_t),
        ("max_output_bytes", ctypes.c_size_t), ("max_nodes", ctypes.c_size_t),
        ("max_depth", ctypes.c_size_t), ("max_pages", ctypes.c_size_t),
        ("strict_css", ctypes.c_uint), ("strict_fonts", ctypes.c_uint),
        ("require_sandbox", ctypes.c_uint), ("worker_path", ctypes.c_char_p),
    ]


class Renderer:
    def __init__(self):
        self.lib = ctypes.CDLL(str(ROOT / "zig-out/lib/libzhtml2pdf.so"))
        self.lib.zhtml2pdf_render_policy_init.argtypes = [ctypes.POINTER(Policy), ctypes.c_size_t]
        self.lib.zhtml2pdf_render_policy_init.restype = ctypes.c_int
        self.lib.zhtml2pdf_render.argtypes = [
            ctypes.c_void_p, ctypes.c_void_p, ctypes.c_size_t, ctypes.c_void_p,
            ctypes.c_void_p, ctypes.POINTER(Policy), ctypes.POINTER(ctypes.c_void_p),
        ]
        self.lib.zhtml2pdf_render.restype = ctypes.c_int
        self.lib.zhtml2pdf_result_pdf.argtypes = [ctypes.c_void_p]
        self.lib.zhtml2pdf_result_pdf.restype = ctypes.c_void_p
        self.lib.zhtml2pdf_result_pdf_size.argtypes = [ctypes.c_void_p]
        self.lib.zhtml2pdf_result_pdf_size.restype = ctypes.c_size_t
        self.lib.zhtml2pdf_result_message.argtypes = [ctypes.c_void_p]
        self.lib.zhtml2pdf_result_message.restype = ctypes.c_char_p
        self.lib.zhtml2pdf_result_duration_ms.argtypes = [ctypes.c_void_p]
        self.lib.zhtml2pdf_result_duration_ms.restype = ctypes.c_uint64
        self.lib.zhtml2pdf_result_peak_rss.argtypes = [ctypes.c_void_p]
        self.lib.zhtml2pdf_result_peak_rss.restype = ctypes.c_size_t
        self.lib.zhtml2pdf_result_free.argtypes = [ctypes.c_void_p]
        self.lib.zhtml2pdf_result_free.restype = None
        self.policy = Policy()
        if self.lib.zhtml2pdf_render_policy_init(ctypes.byref(self.policy), ctypes.sizeof(Policy)) != 0:
            raise RuntimeError("C policy ABI mismatch")
        self.policy.worker_path = str(ROOT / "zig-out/bin/zhtml2pdf").encode()
        self.policy.timeout_ms = 3000
        self.policy.max_pages = 50
        self.policy.max_nodes = 10000

    def render(self, html):
        payload = html.encode()
        output = ctypes.c_void_p()
        status = self.lib.zhtml2pdf_render(
            None, payload, len(payload), None, None, ctypes.byref(self.policy), ctypes.byref(output),
        )
        try:
            message = self.lib.zhtml2pdf_result_message(output)
            diagnostic = message.decode() if message else "no result"
            duration = self.lib.zhtml2pdf_result_duration_ms(output)
            rss = self.lib.zhtml2pdf_result_peak_rss(output)
            pdf = ctypes.string_at(
                self.lib.zhtml2pdf_result_pdf(output), self.lib.zhtml2pdf_result_pdf_size(output),
            ) if status == 0 else b""
            if status == 0 and not pdf.startswith(b"%PDF-"):
                raise RuntimeError("successful result has no valid PDF")
            return status, duration, rss, diagnostic
        finally:
            self.lib.zhtml2pdf_result_free(output)


def parent_rss():
    for line in pathlib.Path("/proc/self/status").read_text().splitlines():
        if line.startswith("VmRSS:"):
            return int(line.split()[1]) * 1024
    raise RuntimeError("RSS measurement unavailable")


def workload(args):
    renderer = Renderer()
    rng = random.Random(args.seed)
    corpus = [
        (ROOT / "tests/fixtures" / name).read_text()
        for name in ("annual-report.html", "invoice-modern.html", "unicode-report.html")
    ]
    def case(index):
        html = corpus[index % len(corpus)]
        if args.mode == "fuzz":
            mutations = [
                lambda text: text[:rng.randrange(1, len(text))],
                lambda text: text.replace("12px", rng.choice(["0", "1e309px", "-99px", "99999999px"])),
                lambda text: "<div>" * rng.randrange(1, 220) + text + "</div>",
                lambda text: text.replace("<p>", "<p style='transform:rotate(2deg); width:calc(100% - 1px)'>"),
                lambda text: text.replace("</body>", "<img src='data:image/png;base64,!!!!'></body>"),
                lambda text: text.replace("<table", "<table><tr><td rowspan='99999999'></td></tr></table><table"),
            ]
            html = rng.choice(mutations)(html)
        return html
    for html in corpus:
        if renderer.render(html)[0] != 0:
            raise RuntimeError("warmup corpus failed")
    before = parent_rss()
    start = time.monotonic()
    histogram = collections.Counter()
    statuses = collections.Counter()
    unexpected = []
    peak_rss = 0
    count = 0
    with concurrent.futures.ThreadPoolExecutor(max_workers=args.workers) as pool:
        while (time.monotonic() - start < args.duration_seconds) if args.duration_seconds else (count < args.samples):
            size = args.workers * 4 if args.duration_seconds else min(args.workers * 4, args.samples - count)
            batch = [case(count + index) for index in range(size)]
            for index, result in enumerate(pool.map(renderer.render, batch)):
                status, duration, rss, diagnostic = result
                histogram[duration] += 1
                statuses[status] += 1
                peak_rss = max(peak_rss, rss)
                if status not in ({0, 1, 6, 7, 8} if args.mode == "fuzz" else {0}):
                    if len(unexpected) < 10:
                        unexpected.append((count + index, status, diagnostic, batch[index]))
            count += size
    elapsed = time.monotonic() - start
    after = parent_rss()
    def quantile(fraction):
        cumulative = 0
        for duration, frequency in sorted(histogram.items()):
            cumulative += frequency
            if cumulative >= math.ceil(count * fraction):
                return duration
        raise RuntimeError("empty timing histogram")
    report = {
        "mode": args.mode, "samples": count, "seed": args.seed, "workers": args.workers,
        "elapsed_seconds": elapsed, "documents_per_second": count / elapsed,
        "p50_ms": quantile(.5), "p95_ms": quantile(.95),
        "p99_ms": quantile(.99), "peak_worker_rss_bytes": peak_rss, "statuses": dict(statuses),
        "parent_rss_before": before, "parent_rss_after": after,
        "unexpected": [(index, status, diagnostic) for index, status, diagnostic, _ in unexpected],
    }
    output_report(args, report)
    if unexpected:
        failures = ROOT / "tests/previews/fuzz-failures"
        failures.mkdir(parents=True, exist_ok=True)
        for index, _, _, html in unexpected:
            (failures / f"seed-{args.seed}-case-{index}.html").write_text(html)
        raise RuntimeError("unexpected worker failures; reproductions saved")
    if after - before > args.max_parent_growth_mb * 1024 * 1024:
        raise RuntimeError("parent RSS growth exceeded the configured soak budget")


def environment():
    packages = subprocess.check_output([
        "dpkg-query", "-W", "-f=${Package}=${Version}\n",
        "libcairo2", "libpango-1.0-0", "libfontconfig1", "libfreetype6",
        "librsvg2-2", "libqpdf29t64", "poppler-utils",
        "fonts-dejavu-core", "fonts-noto-core", "fonts-noto-cjk",
    ], text=True).splitlines()
    lexbor_version = subprocess.check_output(["pkg-config", "--modversion", "lexbor"], text=True).strip()
    packages.append(f"lexbor={lexbor_version}")
    packages.sort()
    fonts = {
        str(path): hashlib.sha256(path.read_bytes()).hexdigest()
        for directory in (pathlib.Path("/usr/share/fonts"), pathlib.Path("/etc/fonts"))
        for path in sorted(directory.rglob("*")) if path.is_file()
    }
    return {"packages": packages, "fonts": fonts}


def ppm(data):
    header, dimensions, maximum, pixels = data.split(b"\n", 3)
    width, height = dimensions.split()
    if header != b"P6" or maximum != b"255" or len(pixels) != int(width) * int(height) * 3:
        raise RuntimeError("invalid rendered PPM")
    return int(width), int(height), pixels


def visual(args):
    baseline = ROOT / "tests/baselines"
    manifest_path = baseline / "manifest.json"
    pdfs = sorted((ROOT / "tests/previews/native").glob("preview-*.pdf"))
    if not pdfs:
        raise RuntimeError("generate integration previews before running visual regression")
    current_environment = environment()
    if not args.update:
        manifest = json.loads(manifest_path.read_text())
        if manifest["environment"] != current_environment:
            raise RuntimeError("font/library environment changed; review and explicitly reapprove baselines")
        if sorted(manifest["documents"]) != [path.name for path in pdfs]:
            raise RuntimeError("visual corpus changed or documents are missing")
    else:
        baseline.mkdir(parents=True, exist_ok=True)
        manifest = {"environment": current_environment, "documents": {}}
    changed = []
    page_count = 0
    for path in pdfs:
        password = ["-opw", "test-only-owner"] if "aes256" in path.name else []
        info = subprocess.check_output(["pdfinfo", *password, str(path)], text=True)
        pages = int(next(line.split(":")[1] for line in info.splitlines() if line.startswith("Pages:")))
        if not args.update and pages != manifest["documents"][path.name]:
            raise RuntimeError(f"page count changed: {path.name}")
        manifest["documents"][path.name] = pages
        for page in range(1, pages + 1):
            actual = subprocess.check_output(["pdftoppm", *password, "-r", "72", "-f", str(page), "-singlefile", str(path)])
            target = baseline / f"{path.stem}-{page}.ppm.gz"
            if args.update:
                target.write_bytes(gzip.compress(actual, mtime=0))
            else:
                expected = gzip.decompress(target.read_bytes())
                if actual != expected:
                    width, height, actual_pixels = ppm(actual)
                    ew, eh, expected_pixels = ppm(expected)
                    if (width, height) != (ew, eh):
                        raise RuntimeError(f"raster dimensions changed: {path.name}/{page}")
                    differing = sum(
                        any(abs(a - b) > args.channel_tolerance for a, b in zip(actual_pixels[i:i+3], expected_pixels[i:i+3]))
                        for i in range(0, len(actual_pixels), 3)
                    )
                    fraction = differing / (width * height)
                    if fraction > args.max_changed_fraction:
                        folder = ROOT / "tests/previews/regression"
                        folder.mkdir(parents=True, exist_ok=True)
                        (folder / f"{path.stem}-{page}-actual.ppm").write_bytes(actual)
                        (folder / f"{path.stem}-{page}-expected.ppm").write_bytes(expected)
                        changed.append((path.name, page, fraction))
            page_count += 1
    if args.update:
        manifest_path.write_text(json.dumps(manifest, indent=2, sort_keys=True) + "\n")
    output_report(args, {"documents": len(pdfs), "pages": page_count, "changed": changed})
    if changed:
        raise RuntimeError("visual regression threshold exceeded")


def memory(args):
    failures = []
    for name in ("annual-report.html", "unicode-report.html"):
        with tempfile.TemporaryDirectory(prefix="zhtml2pdf-memcheck-") as directory:
            request = {
                "html": (ROOT / "tests/fixtures" / name).read_text(),
                "options": {}, "features": {}, "policy": {},
            }
            pathlib.Path(directory, "request.json").write_text(json.dumps(request))
            code = reporting.run_command(f"memory/{name}", [
                "valgrind", "--error-exitcode=99", "--leak-check=full",
                "--show-leak-kinds=definite,indirect,possible", "--track-origins=yes",
                str(ROOT / "zig-out/bin/zhtml2pdf-prism"), directory,
            ], stream=sys.stderr if args.json else None)
            if code:
                failures.append((name, code))
    output_report(args, {"fixtures": 2, "failures": failures})
    if failures:
        raise RuntimeError(f"native dependency diagnostics failed: {failures}")


def output_report(args, report):
    if args.json:
        print(json.dumps(report, indent=2))
    elif args.mode == "visual":
        reporting.emit("INFO", f"visual: documents={report['documents']} pages={report['pages']} changed={len(report['changed'])}")
        for name, page, fraction in report["changed"]:
            reporting.emit("DIAG", f"visual: {name} page={page} changed={fraction:.3%}")
    elif args.mode == "memory":
        reporting.emit("INFO", f"memory: fixtures={report['fixtures']} failures={len(report['failures'])}")
    else:
        reporting.emit("INFO", f"{args.mode}: samples={report['samples']} workers={report['workers']} seed={report['seed']} "
                       f"elapsed={report['elapsed_seconds']:.2f}s docs/s={report['documents_per_second']:.2f}")
        reporting.emit("INFO", f"{args.mode}: latency p50={report['p50_ms']}ms p95={report['p95_ms']}ms p99={report['p99_ms']}ms")
        reporting.emit("INFO", f"{args.mode}: worker_peak_rss={report['peak_worker_rss_bytes']}B "
                       f"parent_rss={report['parent_rss_before']}B -> {report['parent_rss_after']}B")
        reporting.emit("INFO", f"{args.mode}: statuses={report['statuses']}")
        for case in report["unexpected"]:
            reporting.emit("DIAG", f"{args.mode}: unexpected={case}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("mode", choices=("soak", "fuzz", "visual", "manifest", "memory"))
    parser.add_argument("--samples", type=int, default=1000)
    parser.add_argument("--duration-seconds", type=float, help="run a bounded-memory workload for this wall-clock duration")
    parser.add_argument("--workers", type=int, choices=range(1, 5), default=4)
    parser.add_argument("--seed", type=int, default=2026)
    parser.add_argument("--max-parent-growth-mb", type=int, default=64)
    parser.add_argument("--update", action="store_true", help="explicitly approve current visual outputs")
    parser.add_argument("--json", action="store_true", help="write machine-readable report JSON to stdout")
    parser.add_argument("--channel-tolerance", type=int, default=2)
    parser.add_argument("--max-changed-fraction", type=float, default=.001)
    args = parser.parse_args()
    if args.samples <= 0 or (args.duration_seconds is not None and args.duration_seconds <= 0) or not 0 <= args.max_changed_fraction <= 1 or not 0 <= args.channel_tolerance <= 255:
        parser.error("invalid sample count or visual thresholds")
    if args.mode == "manifest":
        print(json.dumps(environment(), indent=2, sort_keys=True))
        return 0
    stream = sys.stderr if args.json else sys.stdout
    reporting.emit("RUN", args.mode, stream)
    try:
        if args.mode == "visual":
            visual(args)
        elif args.mode == "memory":
            memory(args)
        else:
            workload(args)
    except (RuntimeError, OSError, subprocess.CalledProcessError) as error:
        reporting.emit("FAIL", f"{args.mode}: {error}", stream)
        reporting.emit("SUMMARY", f"{args.mode}: FAIL", stream)
        return 1
    reporting.emit("PASS", args.mode, stream)
    reporting.emit("SUMMARY", f"{args.mode}: PASS", stream)
    return 0


if __name__ == "__main__":
    sys.exit(main())
