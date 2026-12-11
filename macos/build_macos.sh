#!/bin/bash
set -euo pipefail
script_dir="$(cd "$(dirname "$0")" && pwd)"
app_dir="${1:-$script_dir/dist/Pukey Goddess Trainer.app}"
mkdir -p "$app_dir/Contents/MacOS" "$app_dir/Contents/Resources"
clang++ -std=c++17 -fobjc-arc -O2 -arch arm64 -arch x86_64 \
  -mmacosx-version-min=14.6 -Wall -Wextra -Werror \
  "$script_dir/TrainerApp.mm" -framework Cocoa -framework Foundation \
  -framework QuartzCore -framework Carbon -o "$app_dir/Contents/MacOS/Trainer"
cat > "$app_dir/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>io.github.zengyiqian2014-boop.pukeygoddess.trainer</string>
<key>CFBundleName</key><string>Pukey Goddess Trainer</string>
<key>CFBundleDisplayName</key><string>酒鬼女神修改器</string>
<key>CFBundleExecutable</key><string>Trainer</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.4.4</string>
<key>CFBundleVersion</key><string>8</string>
<key>LSMinimumSystemVersion</key><string>14.6</string>
<key>LSUIElement</key><true/>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
codesign --force --sign - "$app_dir"
codesign --verify --deep --strict "$app_dir"
printf '%s\n' "$app_dir"
