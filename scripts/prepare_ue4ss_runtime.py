#!/usr/bin/env python3
"""Prepare the fixed, licensed official UE4SS runtime for offline ZIPs."""
from pathlib import Path
import argparse
import hashlib
import json
import tempfile
import urllib.request
import zipfile

ROOT = Path(__file__).resolve().parent.parent
URL = "https://github.com/UE4SS-RE/RE-UE4SS/releases/download/v4.0.0/UE4SS_v4.0.0.zip"
ARCHIVE_SHA256 = "251ad0d1381a241750e036f5918cbf2b5d7ec58ebc608cb2dd09d459d0c81e45"
ARCHIVE_SIZE = 8758673
FILES = {
    "dwmapi.dll": "dwmapi.dll",
    "ue4ss/UE4SS.dll": "ue4ss/UE4SS.dll",
    "ue4ss/UE4SS-settings.ini": "ue4ss/UE4SS-settings.ini",
    "ue4ss/UE4SS_SDK_Backends/UE4SS.json": "ue4ss/UE4SS_SDK_Backends/UE4SS.json",
    "ue4ss/LICENSE": "ue4ss/UE4SS-LICENSE-MIT.txt",
}


def prepare(archive: Path) -> None:
    payload = archive.read_bytes()
    if len(payload) != ARCHIVE_SIZE or hashlib.sha256(payload).hexdigest() != ARCHIVE_SHA256:
        raise SystemExit("Official UE4SS v4.0.0 archive size/SHA256 mismatch; nothing installed")
    bundle = ROOT / "third-party/ue4ss-v4.0.0"
    entries = []
    with zipfile.ZipFile(archive) as source:
        for name, destination in FILES.items():
            data = source.read(name)
            target = bundle / destination
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_bytes(data)
            entries.append({"path": destination, "sha256": hashlib.sha256(data).hexdigest()})
    manifest = {"version": "4.0.0", "source_url": URL, "source_sha256": ARCHIVE_SHA256,
                "source_size": ARCHIVE_SIZE, "files": entries}
    (bundle / "manifest.json").write_text(json.dumps(manifest, indent=2) + "\n", encoding="utf-8")
    print("Prepared 5 original UE4SS runtime/license files; no game files or bundled stock mods")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--archive", type=Path, help="Existing official v4.0.0 ZIP; otherwise download from the fixed official release")
    args = parser.parse_args()
    if args.archive:
        prepare(args.archive)
    else:
        with tempfile.TemporaryDirectory(prefix="pukey-ue4ss-") as folder:
            archive = Path(folder) / "UE4SS_v4.0.0.zip"
            request = urllib.request.Request(URL, headers={"User-Agent": "PukeyGoddessTrainer-runtime-preparation"})
            with urllib.request.urlopen(request, timeout=60) as response:
                data = response.read(ARCHIVE_SIZE + 1)
            archive.write_bytes(data)
            prepare(archive)


if __name__ == "__main__":
    main()
