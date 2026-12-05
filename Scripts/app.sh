#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
cp LICENSE work/resources/GPL-3.0.txt
work/tools/xcodegen/bin/xcodegen generate
grep -q 'folder.iconcomposer.icon' PocketPi.xcodeproj/project.pbxproj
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
for key in ["CFBundleIcons", "CFBundleIcons~ipad"]:
    assert info[key]["CFBundlePrimaryIcon"]["CFBundleIconName"] == "PocketPi"
assert (app / "Assets.car").stat().st_size > 0
assert (app / "root.tar.gz").is_file()
PY
(cd work/package && /usr/bin/zip -qry ../PocketPi-unsigned.ipa Payload)
unzip -tq work/PocketPi-unsigned.ipa
unzip -Z1 work/PocketPi-unsigned.ipa | grep -Fx Payload/PocketPi.app/root.tar.gz
xcrun assetutil --info work/package/Payload/PocketPi.app/Assets.car > work/icon-renditions.json
