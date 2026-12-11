"""Run the real Lua core against an in-memory filesystem and timer, never a game."""
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[1]


class CorePingTests(unittest.TestCase):
    def test_real_core_ping_polling_without_game_or_real_ipc(self):
        lua = os.environ.get("LUA") or shutil.which("lua5.4") or shutil.which("lua")
        if not lua:
            self.skipTest("Lua 5.4 is required for the isolated core polling test")
        with tempfile.TemporaryDirectory(prefix="bacchus-ping-test-") as temporary:
            result = subprocess.run(
                [lua, str(ROOT / "tests" / "check_core_ping.lua"), str(ROOT / "backend")],
                cwd=temporary, text=True, capture_output=True, timeout=15,
            )
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertIn("all ping paths called zero business handlers", result.stdout)
            self.assertEqual(list(Path(temporary).iterdir()), [])


if __name__ == "__main__":
    unittest.main()
