"""Filesystem-only installer tests. Never use a real game or IPC directory."""
import contextlib
import importlib.util
import io
import hashlib
import os
from pathlib import Path
import sys
import tempfile
import unittest
from unittest import mock

SCRIPT = Path(__file__).resolve().parents[1] / "scripts" / "install_backend.py"
SPEC = importlib.util.spec_from_file_location("install_backend", SCRIPT)
installer = importlib.util.module_from_spec(SPEC)
sys.modules[SPEC.name] = installer
SPEC.loader.exec_module(installer)


class InstallerTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory(prefix="bacchus-test-")
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)
        self.prefix = self.root / "酒鬼 女神 prefix"
        game = self.prefix / "drive_c" / "Games" / "Pukey" / "Win64"
        ue4ss = game / "ue4ss"
        mods = ue4ss / "Mods"
        mods.mkdir(parents=True)
        (game / installer.SHIPPING_NAME).write_bytes(b"fixture only, not an executable")
        (ue4ss / "UE4SS.dll").write_bytes(b"fixture only, not a DLL")
        self.where = installer.Layout(game, ue4ss, mods, mods / installer.MOD_NAME,
            mods / installer.MOD_NAME / "Scripts", mods / "mods.txt", self.prefix / "drive_c" / "codex_trainer")
        self.repository = self.root / "source"
        (self.repository / "backend").mkdir(parents=True)
        for name in installer.LUA_FILES:
            (self.repository / "backend" / name).write_bytes(("-- source " + name + "\n").encode())
        for name in installer.NOTICES:
            (self.repository / name).write_text("fixture notice\n", encoding="utf-8")

    def plan(self):
        return installer.plan(self.where, self.repository)

    def test_install_allowlist_and_no_markers(self):
        (self.repository / "backend" / "state.json").write_text("do not copy", encoding="utf-8")
        installer.install(self.where, self.plan())
        self.assertEqual(set(p.name for p in self.where.scripts.iterdir()), set(installer.LUA_FILES))
        self.assertEqual(list(self.where.ipc.iterdir()), [])
        self.assertEqual(self.where.mods_file.read_text(), "BacchusTrainer : 1\n")
        self.assertFalse(any(p.name in {"level-flow-verified.txt", "enable-level-test.txt", "reload.txt"}
            for p in self.root.rglob("*")))

    def test_preserve_other_mods_and_backup_originals(self):
        original = b"\xef\xbb\xbf; keep\r\nOtherMod : 0\r\nBacchusTrainer : 0 ; local comment\r\n"
        self.where.mods_file.write_bytes(original)
        self.where.scripts.mkdir(parents=True)
        old = self.where.scripts / "main.lua"
        old.write_bytes(b"-- older version\n")
        unknown = self.where.scripts / "my-extra-file.txt"
        unknown.write_bytes(b"preserve me")
        backup = installer.install(self.where, self.plan())
        self.assertEqual((backup / "Mods" / "mods.txt").read_bytes(), original)
        self.assertEqual((backup / "Mods" / installer.MOD_NAME / "Scripts" / "main.lua").read_bytes(), b"-- older version\n")
        self.assertIn(b"OtherMod : 0\r\n", self.where.mods_file.read_bytes())
        self.assertIn(b"BacchusTrainer : 1 ; local comment\r\n", self.where.mods_file.read_bytes())
        self.assertTrue(self.where.mods_file.read_bytes().startswith(b"\xef\xbb\xbf"))
        self.assertEqual(unknown.read_bytes(), b"preserve me")

    def test_reinstall_is_idempotent(self):
        installer.install(self.where, self.plan())
        self.assertEqual(self.plan(), [])
        self.assertIsNone(installer.install(self.where, self.plan()))

    def test_layout_rejects_missing_shipping_or_ue4ss(self):
        self.where.game.joinpath(installer.SHIPPING_NAME).unlink()
        with self.assertRaises(installer.InstallError):
            installer.layout(self.where.game, None)
        self.where.game.joinpath(installer.SHIPPING_NAME).write_bytes(b"fixture")
        self.where.ue4ss.joinpath("UE4SS.dll").unlink()
        with self.assertRaises(installer.InstallError):
            installer.layout(self.where.game, None)

    def test_dry_run_and_check_are_read_only(self):
        def contents():
            return {p.relative_to(self.root): p.read_bytes() for p in self.root.rglob("*") if p.is_file()}
        before = contents()
        args = ["--game-dir", str(self.where.game)]
        if os.name != "nt":
            args += ["--wine-prefix", str(self.prefix)]
        with contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(io.StringIO()):
            self.assertEqual(installer.main(args + ["--dry-run"]), 0)
            self.assertEqual(installer.main(args + ["--check"]), 1)
        self.assertEqual(contents(), before)
        self.assertFalse(self.where.mod.exists())
        self.assertFalse(self.where.ipc.exists())

    def test_invalid_mods_encoding_or_entry_fails_before_writes(self):
        for content in (b"\xff\xfeinvalid", b"OtherMod : 1\nBacchusTrainer : maybe\n"):
            self.where.mods_file.write_bytes(content)
            with self.assertRaises(installer.InstallError):
                self.plan()
            self.assertEqual(self.where.mods_file.read_bytes(), content)
            self.assertFalse(self.where.mod.exists())

    def test_write_failure_restores_previous_files(self):
        original = b"OtherMod : 0\nBacchusTrainer : 0\n"
        self.where.mods_file.write_bytes(original)
        self.where.scripts.mkdir(parents=True)
        self.where.scripts.joinpath("main.lua").write_bytes(b"old main")
        changes = self.plan()
        real = installer.atomic_write
        raised = False
        def fail_once(path, content):
            nonlocal raised
            if path.name == "bindings-rules.lua" and not raised:
                raised = True
                raise OSError("fixture write failure")
            return real(path, content)
        with mock.patch.object(installer, "atomic_write", side_effect=fail_once):
            with self.assertRaises(installer.InstallError):
                installer.install(self.where, changes)
        self.assertEqual(self.where.mods_file.read_bytes(), original)
        self.assertEqual(self.where.scripts.joinpath("main.lua").read_bytes(), b"old main")
        self.assertFalse(self.where.scripts.joinpath("trainer-core.lua").exists())

    def test_symlink_destination_is_rejected(self):
        self.where.scripts.mkdir(parents=True)
        outside = self.root / "outside.txt"
        outside.write_bytes(b"untouched")
        try:
            self.where.scripts.joinpath("main.lua").symlink_to(outside)
        except (OSError, NotImplementedError):
            self.skipTest("symbolic links are unavailable for this user")
        with self.assertRaises(installer.InstallError):
            self.plan()
        self.assertEqual(outside.read_bytes(), b"untouched")

    def test_level_marker_requires_approval_and_exact_fingerprint(self):
        fixture = self.where.game.joinpath(installer.SHIPPING_NAME).read_bytes()
        fingerprints = {(len(fixture), hashlib.sha256(fixture).hexdigest()): "27229662"}
        marker = self.where.ipc / installer.LEVEL_FLOW_MARKER
        with mock.patch.object(installer, "LEVEL_FLOW_BUILDS", fingerprints):
            with mock.patch.object(installer, "LEVEL_FLOW_RELEASE_APPROVED", False):
                self.assertIsNone(installer.level_flow_build(self.where))
                self.assertNotIn(marker, [change.target for change in self.plan()])
            with mock.patch.object(installer, "LEVEL_FLOW_RELEASE_APPROVED", True):
                self.assertEqual(installer.level_flow_build(self.where), "27229662")
                installer.install(self.where, self.plan())
                self.assertEqual(marker.read_bytes(), b"27229662")
                self.assertEqual(self.plan(), [])
                # Equal size is insufficient: changing even one byte must fail.
                self.where.game.joinpath(installer.SHIPPING_NAME).write_bytes(b"X" + fixture[1:])
                self.assertIsNone(installer.level_flow_build(self.where))
                self.assertNotIn(marker, [change.target for change in self.plan()])

    def test_level_marker_backup_and_failure_rollback(self):
        marker = self.where.ipc / installer.LEVEL_FLOW_MARKER
        self.where.ipc.mkdir()
        marker.write_bytes(b"old marker")
        with mock.patch.object(installer, "level_flow_build", return_value="27229662"):
            backup = installer.install(self.where, self.plan())
            self.assertEqual((backup / "IPC" / installer.LEVEL_FLOW_MARKER).read_bytes(), b"old marker")
            marker.write_bytes(b"newer previous marker")
            real = installer.atomic_write
            def fail_after_marker(path, content):
                real(path, content)
                if path == marker and content == b"27229662":
                    raise OSError("fixture error after flag replacement")
            with mock.patch.object(installer, "atomic_write", side_effect=fail_after_marker):
                with self.assertRaises(installer.InstallError):
                    installer.install(self.where, self.plan())
            self.assertEqual(marker.read_bytes(), b"newer previous marker")

    def test_approved_level_marker_dry_run_and_check_never_write(self):
        def files():
            return {p.relative_to(self.root): p.read_bytes() for p in self.root.rglob("*") if p.is_file()}
        before = files()
        args = ["--game-dir", str(self.where.game)]
        if os.name != "nt":
            args += ["--wine-prefix", str(self.prefix)]
        with mock.patch.object(installer, "LEVEL_FLOW_RELEASE_APPROVED", True), \
                mock.patch.object(installer, "level_flow_build", return_value="27229662"), \
                contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(io.StringIO()):
            self.assertEqual(installer.main(args + ["--dry-run"]), 0)
            self.assertEqual(installer.main(args + ["--check"]), 1)
        self.assertEqual(files(), before)
        self.assertFalse(self.where.ipc.exists())


if __name__ == "__main__":
    unittest.main()
