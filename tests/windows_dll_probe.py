"""Diagnose renderer imports in the same AppContainer launch path used by CI."""

import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile


IMPORT = re.compile(r"^Import table entry for (.+):$", re.MULTILINE)


def collect_imports(worker, runtime, system):
    pending = [worker]
    visited = set()
    runtime_imports = {}
    unresolved = {}
    while pending:
        image = pending.pop()
        key = str(image).lower()
        if key in visited:
            continue
        visited.add(key)
        try:
            result = subprocess.run(
                ["zig", "objdump", "--imports", str(image)],
                check=True,
                capture_output=True,
                text=True,
            )
        except subprocess.CalledProcessError as error:
            raise RuntimeError(f"objdump failed for {image}: {error.stderr}") from error
        for name in IMPORT.findall(result.stdout):
            name = name.strip()
            if Path(name).name != name or "\t" in name:
                raise ValueError(f"invalid import name in {image}: {name!r}")
            lower = name.lower()
            if lower.startswith(("api-ms-win-", "ext-ms-win-")):
                continue
            candidate = runtime / name
            if candidate.is_file():
                if lower not in runtime_imports:
                    runtime_imports[lower] = (name, candidate)
                    pending.append(candidate)
            elif not (system / name).is_file():
                unresolved.setdefault(name, []).append(image.name)
    return runtime_imports, unresolved


def main():
    if len(sys.argv) != 4:
        raise SystemExit("usage: windows_dll_probe.py WORKER RUNTIME_BIN OUTPUT_DIR")
    worker, runtime, output = (Path(arg).resolve() for arg in sys.argv[1:])
    system = Path(os.environ["SystemRoot"]) / "System32"
    imports, unresolved = collect_imports(worker, runtime, system)
    print(f"Found {len(imports)} transitive runtime DLL imports.", flush=True)
    print("Probe checks static imports; error 5 means access denied, 126 can also mean a dependency is missing.", flush=True)
    for name, sources in sorted(unresolved.items()):
        print(f"Not found in runtime bin or System32: {name} (imported by {', '.join(sources)})", flush=True)
    if not imports:
        raise RuntimeError("no runtime imports found; DLL probe would be inconclusive")
    with tempfile.TemporaryDirectory(prefix="dll-probe-job-", dir=output) as directory:
        job = Path(directory)
        (job / "request.json").write_text("{}", encoding="ascii")
        with (job / "imports.txt").open("w", encoding="utf-8", newline="\n") as manifest:
            for name, path in sorted(imports.values()):
                manifest.write(f"{name}\t{path}\n")
        subprocess.run([str(output / "dll-probe.exe"), "--parent", str(job)], check=True)


if __name__ == "__main__":
    main()
