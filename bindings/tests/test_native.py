"""Run all binding suites against the supervised renderer and verify PDF page counters."""

import argparse
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile


ROOT = Path(__file__).resolve().parents[2]
RUNNERS = (
    ("python", ROOT, ("python3", "-m", "unittest", "discover", "-s", "bindings/python/tests", "-v")),
    ("node", ROOT, ("node", "--test", "bindings/nodejs/zhtml2pdf.test.js")),
    ("php", ROOT, ("php", "bindings/php/tests/zhtml2pdf.php")),
    ("ruby", ROOT, ("ruby", "bindings/ruby/spec/converter_spec.rb")),
    ("go", ROOT / "bindings/go", ("go", "test", "-race", "-count=1", "./...")),
    ("rust", ROOT / "bindings/rust", ("cargo", "test")),
    ("java", ROOT / "bindings/java", ("mvn", "test")),
    ("dotnet", ROOT, ("dotnet", "run", "--project", "bindings/dotnet/ZHtml2Pdf.Tests")),
)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--library", type=Path, default=ROOT / "zig-out/lib/libzhtml2pdf.so")
    parser.add_argument("--worker", type=Path, default=ROOT / "zig-out/bin/zhtml2pdf")
    parser.add_argument("--dotnet-dll", type=Path, help="run prebuilt .NET tests instead of invoking the SDK")
    args = parser.parse_args()
    if sys.platform != "linux":
        parser.error("the supervised renderer requires Linux")
    paths = (args.library, args.worker) + ((args.dotnet_dll,) if args.dotnet_dll else ())
    for path in paths:
        if not path.is_file():
            parser.error(f"missing native executable/library: {path}")
    with tempfile.TemporaryDirectory(prefix="zhtml2pdf-bindings-") as directory:
        env = {
            **os.environ,
            "ZHTML2PDF_LIBRARY": str(args.library.resolve()),
            "ZHTML2PDF_WORKER": str(args.worker.resolve()),
            "ZHTML2PDF_FIXTURE": str(ROOT / "bindings/tests/page-counters.html"),
            "ZHTML2PDF_OUTPUT": directory,
            "DOTNET_CLI_TELEMETRY_OPTOUT": "1",
            "DOTNET_SKIP_FIRST_TIME_EXPERIENCE": "1",
        }
        for name, cwd, command in RUNNERS:
            print(f"\n=== {name}: supervised renderer ===", flush=True)
            if name == "dotnet" and args.dotnet_dll:
                command = ("dotnet", str(args.dotnet_dll.resolve()))
            subprocess.run(command, cwd=cwd, env=env, check=True)
            pdf = Path(directory) / f"{name}.pdf"
            if not pdf.is_file() or not pdf.read_bytes().startswith(b"%PDF-"):
                raise AssertionError(f"{name}: did not produce raw PDF bytes")
            text = subprocess.run(
                ("pdftotext", "-layout", str(pdf), "-"), check=True, capture_output=True, text=True
            ).stdout
            pages = text.split("\f")
            if not pages[-1].strip():
                pages.pop()
            if len(pages) != 2:
                raise AssertionError(f"{name}: expected 2 pages, got {len(pages)}")
            for number, page in enumerate(pages, 1):
                normalized = re.sub(r"\s+", " ", page)
                for marker in (f"Header {number} / 2", f"Footer A {number} / 2", f"Footer B {number} / 2"):
                    if marker not in normalized:
                        raise AssertionError(f"{name}: page {number} is missing {marker!r}; text={normalized!r}")
                if "CURRENT" in page or "TOTAL" in page:
                    raise AssertionError(f"{name}: unsubstituted page counter")
            if "Żółć" not in pages[0]:
                raise AssertionError(f"{name}: UTF-8 text was not preserved")
            print(f"{name}: raw PDF, UTF-8, 2 pages, all header/footer counters verified", flush=True)
    print("\nAll eight bindings passed native renderer validation.")


if __name__ == "__main__":
    main()
