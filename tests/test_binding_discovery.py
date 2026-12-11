"""Current-world discovery regressions using real Lua binding functions and mocks."""
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]


class BindingDiscoveryTests(unittest.TestCase):
    def test_current_world_and_target_ability_lookup_without_global_scan(self):
        lua = os.environ.get("LUA") or shutil.which("lua5.4") or shutil.which("lua")
        if not lua:
            self.skipTest("Lua 5.4 is required for isolated binding discovery")
        with tempfile.TemporaryDirectory(prefix="bacchus-discovery-") as temporary:
            result = subprocess.run(
                [lua, str(ROOT / "tests/check_binding_discovery.lua"), str(ROOT / "backend")],
                cwd=temporary, text=True, capture_output=True, timeout=15,
            )
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertIn("no global scans, cross-world guesses, or gameplay writes", result.stdout)
            self.assertEqual(list(Path(temporary).iterdir()), [])


if __name__ == "__main__":
    unittest.main()
