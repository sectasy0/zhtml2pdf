"""Run all binding suites against the supervised renderer and verify PDF page counters."""

import argparse
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile


ROOT = Path(__file__).resolve().parents[2]
RUNNERS = (
    ("python", ROOT, (sys.executable, "-m", "unittest", "discover", "-s", "bindings/python/tests", "-v")),
    ("node", ROOT, ("node", "--test", "bindings/nodejs/zhtml2pdf.test.js")),
    ("php", ROOT, ("php", "bindings/php/tests/zhtml2pdf.php")),
    ("ruby", ROOT, ("ruby", "bindings/ruby/spec/converter_spec.rb")),
    ("go", ROOT / "bindings/go", ("go", "test", "-race", "-count=1", "./...")),
    ("rust", ROOT / "bindings/rust", ("cargo", "test")),
    ("java", ROOT / "bindings/java", ("mvn", "test")),
    ("dotnet", ROOT, ("dotnet", "run", "--project", "bindings/dotnet/ZHtml2Pdf.Tests")),
)


def host_command(command):
    executable = shutil.which(command[0])
    if executable is None:
        raise FileNotFoundError(f"binding test command is not on PATH: {command[0]}")
    if sys.platform == "win32" and Path(executable).suffix.lower() in (".bat", ".cmd"):
        return (
            os.environ.get("COMSPEC", "cmd.exe"),
            "/d",
            "/s",
            "/c",
            subprocess.list2cmdline((executable, *command[1:])),
        )
    return (executable, *command[1:])


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--fake", action="store_true", help="run portable fake-backend binding tests")
    parser.add_argument("--library", type=Path)
    parser.add_argument("--worker", type=Path)
    parser.add_argument("--dotnet-dll", type=Path, help="run prebuilt .NET tests instead of invoking the SDK")
    args = parser.parse_args()
    if args.fake:
        for name, cwd, command in RUNNERS:
            print(f"\n=== {name}: fake backend ===", flush=True)
            subprocess.run(host_command(command), cwd=cwd, check=True)
        print("\nAll eight bindings passed portable fake-backend tests.")
        return
    if sys.platform == "darwin":
        default_library = ROOT / "zig-out/lib/libzhtml2pdf.dylib"
    elif sys.platform == "win32":
        default_library = ROOT / "zig-out/bin/zhtml2pdf.dll"
    else:
        default_library = ROOT / "zig-out/lib/libzhtml2pdf.so"
    args.library = args.library or default_library
    paths = (args.library,) + ((args.worker,) if args.worker else ()) + (
        (args.dotnet_dll,) if args.dotnet_dll else ()
    )
    for path in paths:
        if not path.is_file():
            parser.error(f"missing native executable/library: {path}")
    cache = ROOT / ".zig-cache"
    cache.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="zhtml2pdf-bindings-", dir=cache) as directory:
        env = {
            **os.environ,
            "ZHTML2PDF_LIBRARY": str(args.library.resolve()),
            "ZHTML2PDF_FIXTURE": str(ROOT / "bindings/tests/page-counters.html"),
            "ZHTML2PDF_OUTPUT": directory,
            "DOTNET_CLI_TELEMETRY_OPTOUT": "1",
            "DOTNET_SKIP_FIRST_TIME_EXPERIENCE": "1",
        }
        env.pop("ZHTML2PDF_WORKER", None)
        if args.worker:
            env["ZHTML2PDF_WORKER"] = str(args.worker.resolve())
        for name, cwd, command in RUNNERS:
            print(f"\n=== {name}: supervised renderer ===", flush=True)
            if name == "dotnet" and args.dotnet_dll:
                command = ("dotnet", str(args.dotnet_dll.resolve()))
            subprocess.run(host_command(command), cwd=cwd, env=env, check=True)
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
