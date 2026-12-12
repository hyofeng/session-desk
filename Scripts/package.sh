#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."
swift build -c release
bin="$(swift build -c release --show-bin-path)"
app="dist/Session Desk.app"
icons=".build/AppIcon.iconset"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$icons"
swift Scripts/Icon.swift "$icons"
iconutil -c icns "$icons" -o "$app/Contents/Resources/AppIcon.icns"
install -m 755 "$bin/SessionDesk" "$app/Contents/MacOS/SessionDesk"
install -m 644 Packaging/Info.plist "$app/Contents/Info.plist"
install -m 644 Packaging/Zstandard-LICENSE.txt "$app/Contents/Resources/Zstandard-LICENSE.txt"
install -m 644 Packaging/simdjson-LICENSE.txt "$app/Contents/Resources/simdjson-LICENSE.txt"
install -m 644 Packaging/libyaml-LICENSE.txt "$app/Contents/Resources/libyaml-LICENSE.txt"
install -m 644 Packaging/CC-Switch-LICENSE.txt "$app/Contents/Resources/CC-Switch-LICENSE.txt"
plutil -lint "$app/Contents/Info.plist"
codesign --force --sign - --timestamp=none "$app"
codesign --verify --strict --verbose=2 "$app"
printf '已生成 %s/%s\n' "$PWD" "$app"
