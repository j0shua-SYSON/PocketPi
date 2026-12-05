#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
cp LICENSE work/resources/GPL-3.0.txt
work/tools/xcodegen/bin/xcodegen generate
python3 - <<'PY'
import re
from pathlib import Path
project = Path("PocketPi.xcodeproj/project.pbxproj")
text = project.read_text()
ref = re.compile(r'(?m)^.*?/\* PocketPi\.icon \*/ = \{isa = PBXFileReference;[^\n]*$')
row, = ref.findall(text)
# XcodeGen can emit a generic folder or file reference for an opaque package.
if 'folder.iconcomposer.icon' not in row:
    typed = re.sub(r'(?:lastKnownFileType|explicitFileType) = [^;]+;\s*', '', row)
    typed = typed.replace('isa = PBXFileReference;', 'isa = PBXFileReference; lastKnownFileType = folder.iconcomposer.icon;')
    project.write_text(text.replace(row, typed))
PY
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
python3 - <<'PY'
import json
from pathlib import Path
assets = json.loads(Path("work/icon-renditions.json").read_bytes())
for idiom in ["phone", "pad"]:
    icons = [a["RenditionName"] for a in assets if a.get("AssetType") == "Icon Image"
             and a.get("Name") == "PocketPi" and a.get("Idiom") == idiom]
    for appearance in ["UIAppearanceAny", "UIAppearanceDark", "ISAppearanceTintable"]:
        assert any(appearance in name for name in icons), (idiom, appearance)
names = {a.get("Name") for a in assets}
assert {"PocketPi/Front pocket", "PocketPi/Pi", "PocketPi/Pocket opening"} <= names
PY
