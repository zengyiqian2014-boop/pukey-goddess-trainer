"""Fresh-package dependency checks; all installation targets are temporary."""
import importlib.util
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
SPEC = importlib.util.spec_from_file_location("backend_load_installer", ROOT / "scripts" / "install_backend.py")
installer = importlib.util.module_from_spec(SPEC)
sys.modules[SPEC.name] = installer
SPEC.loader.exec_module(installer)


class BackendLoadTests(unittest.TestCase):
    def test_literal_requires_are_in_installed_allowlist(self):
        allowed = {Path(name).stem for name in installer.LUA_FILES}
        pattern = re.compile(r"\brequire\s*\(?\s*[\"']([^\"']+)[\"']")
        for filename in installer.LUA_FILES:
            source = (ROOT / "backend" / filename).read_text(encoding="utf-8")
            for dependency in pattern.findall(source):
                self.assertIn(dependency, allowed, f"{filename} requires missing {dependency}")

    def test_fresh_installed_modules_load_without_game_calls(self):
        lua = os.environ.get("LUA") or shutil.which("lua5.4") or shutil.which("lua")
        if not lua:
            self.skipTest("Lua 5.4 is required for the isolated module-load check")
        with tempfile.TemporaryDirectory(prefix="bacchus-lua-test-") as temporary:
            root = Path(temporary)
            game = root / "prefix" / "drive_c" / "Games" / "Pukey" / "Win64"
            ue4ss = game / "ue4ss"
            mods = ue4ss / "Mods"
            mods.mkdir(parents=True)
            (game / installer.SHIPPING_NAME).write_bytes(b"fixture, not executable")
            (ue4ss / "UE4SS.dll").write_bytes(b"fixture, not DLL")
            where = installer.Layout(game, ue4ss, mods, mods / installer.MOD_NAME,
                mods / installer.MOD_NAME / "Scripts", mods / "mods.txt",
                root / "prefix" / "drive_c" / "codex_trainer")
            installer.install(where, installer.plan(where))
            result = subprocess.run([lua, str(ROOT / "tests" / "check_backend_load.lua"), str(where.scripts)],
                cwd=root, text=True, capture_output=True, timeout=15)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertIn("no game calls or file writes", result.stdout)
            self.assertEqual(list(where.ipc.iterdir()), [])


if __name__ == "__main__":
    unittest.main()
