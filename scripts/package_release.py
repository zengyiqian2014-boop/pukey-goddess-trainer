#!/usr/bin/env python3
"""Package allowlisted release files; never reads a game installation."""
from pathlib import Path
import hashlib
import json
import shutil
import subprocess
import zipfile

ROOT = Path(__file__).resolve().parent.parent
VERSION = "0.4.4"
DIST = ROOT / "dist"


def common(target: Path) -> None:
    target.mkdir(parents=True, exist_ok=True)
    for name in ("LICENSE", "NOTICE.md", "README.md"):
        shutil.copy2(ROOT / name, target / name)
    shutil.copytree(ROOT / "backend", target / "backend")
    (target / "scripts").mkdir()
    shutil.copy2(ROOT / "scripts/install_backend.py", target / "scripts/install_backend.py")
    (target / "docs").mkdir()
    for name in ("RELEASE_NOTES_0.4.4.md", "LIMITATIONS.md", "validation-macos.json",
                 "validation-windows.json", "validation-windows-ui.json", "validation-windows-setup.json",
                 "validation-level.json", "validation-latency.json", "validation-macos-live.json", "capsule-macos.png", "panel-macos.png"):
        if (ROOT / "docs" / name).is_file():
            shutil.copy2(ROOT / "docs" / name, target / "docs" / name)


def main() -> None:
    DIST.mkdir(exist_ok=True)
    stage = DIST / "package-stage"
    if stage.exists():
        shutil.rmtree(stage)
    stage.mkdir()
    mac = stage / f"PukeyGoddessTrainer-macOS-v{VERSION}"
    win = stage / f"PukeyGoddessTrainer-Windows-v{VERSION}"
    common(mac)
    common(win)
    shutil.copytree(ROOT / "macos/dist/Pukey Goddess Trainer.app", mac / "Pukey Goddess Trainer.app")
    shutil.copy2(ROOT / "windows/dist/PukeyGoddessTrainer.exe", win / "PukeyGoddessTrainer.exe")
    (win / "third-party").mkdir()
    shutil.copy2(ROOT / "windows/vendor/nlohmann/LICENSE.MIT", win / "third-party/nlohmann-LICENSE.MIT")
    for name in ("安装修改器.cmd", "检查连接.cmd"):
        shutil.copy2(ROOT / name, win / name)
    for name in ("setup_windows.ps1", "WindowsSetup.psm1"):
        shutil.copy2(ROOT / "scripts" / name, win / "scripts" / name)
    runtime = ROOT / "third-party/ue4ss-v4.0.0"
    manifest = json.loads((runtime / "manifest.json").read_text())
    allowed_runtime = {"dwmapi.dll", "ue4ss/UE4SS.dll", "ue4ss/UE4SS-settings.ini",
                       "ue4ss/UE4SS_SDK_Backends/UE4SS.json", "ue4ss/UE4SS-LICENSE-MIT.txt"}
    if len(manifest["files"]) != 5 or {item["path"] for item in manifest["files"]} != allowed_runtime:
        raise SystemExit("Offline runtime file allowlist mismatch")
    runtime_target = win / "third-party/ue4ss-v4.0.0"
    for entry in manifest["files"]:
        payload = (runtime / entry["path"]).read_bytes()
        if hashlib.sha256(payload).hexdigest() != entry["sha256"]:
            raise SystemExit("Offline UE4SS runtime hash mismatch")
        target = runtime_target / entry["path"]
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_bytes(payload)
    shutil.copy2(runtime / "manifest.json", runtime_target / "manifest.json")
    mac_zip = DIST / f"PukeyGoddessTrainer-macOS-universal-v{VERSION}.zip"
    subprocess.run(["codesign", "--verify", "--deep", "--strict", str(mac / "Pukey Goddess Trainer.app")], check=True)
    subprocess.run(["ditto", "-c", "-k", "--sequesterRsrc", "--keepParent", str(mac), str(mac_zip)], check=True)
    win_zip = DIST / f"PukeyGoddessTrainer-Windows-x64-v{VERSION}.zip"
    with zipfile.ZipFile(win_zip, "w", zipfile.ZIP_DEFLATED) as archive:
        for item in sorted(win.rglob("*")):
            if item.is_file():
                archive.write(item, item.relative_to(stage))
    archives = [mac_zip, win_zip]
    (DIST / "SHA256SUMS.txt").write_text("".join(
        f"{hashlib.sha256(item.read_bytes()).hexdigest()}  {item.name}\n" for item in archives
    ), encoding="utf-8")
    for item in archives:
        print(f"{item.name}: {item.stat().st_size} bytes")


if __name__ == "__main__":
    main()
