import tempfile
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch

import windows_dll_probe
from windows_dll_probe import collect_imports


class WindowsDllProbeTests(unittest.TestCase):
    def test_collects_transitive_imports_and_reports_unresolved(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            runtime = root / "bin"
            system = root / "system32"
            runtime.mkdir()
            system.mkdir()
            worker = root / "worker.exe"
            for path in (worker, runtime / "a.dll", runtime / "b.dll", system / "kernel32.dll"):
                path.touch()
            imports = {
                "worker.exe": ["a.dll", "kernel32.dll", "api-ms-win-test.dll"],
                "a.dll": ["b.dll", "missing.dll"],
                "b.dll": ["a.dll"],
            }

            def objdump(args, **kwargs):
                names = imports[Path(args[-1]).name]
                return SimpleNamespace(stdout="".join(f"Import table entry for {name}:\n" for name in names))

            with patch("windows_dll_probe.subprocess.run", side_effect=objdump) as run:
                found, unresolved = collect_imports(worker, runtime, system)
            self.assertEqual({"a.dll", "b.dll"}, set(found))
            self.assertEqual({"missing.dll": ["a.dll"]}, unresolved)
            self.assertEqual(3, run.call_count)

    def test_probe_uses_fresh_job_despite_cached_directory(self):
        with tempfile.TemporaryDirectory() as directory:
            output = Path(directory).resolve()
            cached = output / "dll-probe-job"
            cached.mkdir()
            marker = cached / "existing"
            marker.write_text("unchanged", encoding="ascii")
            library = output / "a.dll"
            jobs = []

            def run_probe(args, **kwargs):
                job = Path(args[-1])
                self.assertEqual(output, job.parent)
                self.assertEqual("{}", (job / "request.json").read_text(encoding="ascii"))
                self.assertEqual(f"a.dll\t{library}\n", (job / "imports.txt").read_text(encoding="utf-8"))
                jobs.append(job)

            with patch("windows_dll_probe.collect_imports", return_value=({"a.dll": ("a.dll", library)}, {})), \
                 patch("windows_dll_probe.subprocess.run", side_effect=run_probe), \
                 patch("sys.argv", ["probe", str(output / "worker.exe"), str(output), str(output)]), \
                 patch.dict("os.environ", {"SystemRoot": str(output)}):
                windows_dll_probe.main()
                windows_dll_probe.main()

            self.assertEqual(2, len(jobs))
            self.assertTrue(all(not job.exists() for job in jobs))
            self.assertEqual("unchanged", marker.read_text(encoding="ascii"))


if __name__ == "__main__":
    unittest.main()
