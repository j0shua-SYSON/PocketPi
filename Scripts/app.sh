#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
icons=work/resources/Assets.xcassets/AppIcon.appiconset
mkdir -p "$icons" work/cache/swift
cp LICENSE work/resources/GPL-3.0.txt
swift -module-cache-path "$PWD/work/cache/swift" Scripts/icon.swift "$icons/Icon.png"
echo '{"images":[{"filename":"Icon.png","idiom":"universal","platform":"ios","size":"1024x1024"}],"info":{"author":"j0shua-SYSON","version":1}}' > "$icons/Contents.json"
work/tools/xcodegen/bin/xcodegen generate
xcodebuild -quiet -project PocketPi.xcodeproj -scheme PocketPi -configuration Release -destination 'generic/platform=iOS' \
  -derivedDataPath work/device CODE_SIGNING_ALLOWED=NO build
mkdir -p work/package/Payload
ditto work/device/Build/Products/Release-iphoneos/PocketPi.app work/package/Payload/PocketPi.app
python3 - <<'PY'
import plistlib
from pathlib import Path
app = Path("work/package/Payload/PocketPi.app")
with (app / "Info.plist").open("rb") as stream:
    info = plistlib.load(stream)
assert info["CFBundleIdentifier"] == "io.github.j0shua-SYSON.PocketPi"
assert set(info["UIDeviceFamily"]) == {1, 2}
assert info["UIFileSharingEnabled"] and info["LSSupportsOpeningDocumentsInPlace"]
assert (app / "root.tar.gz").is_file()
PY
(cd work/package && /usr/bin/zip -qry ../PocketPi-unsigned.ipa Payload)
unzip -tq work/PocketPi-unsigned.ipa
unzip -Z1 work/PocketPi-unsigned.ipa | grep -Fx Payload/PocketPi.app/root.tar.gz
