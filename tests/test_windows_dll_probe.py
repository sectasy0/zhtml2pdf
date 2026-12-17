import tempfile
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch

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


if __name__ == "__main__":
    unittest.main()
