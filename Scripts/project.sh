#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
cp LICENSE work/resources/GPL-3.0.txt
for license in work/swiftterm/LICENSE work/swiftterm/LICENSE.md; do
  if [[ -f "$license" ]]; then cp "$license" work/resources/SwiftTerm-LICENSE.txt; break; fi
done
touch work/resources/LocalModel-Licenses.txt
work/tools/xcodegen/bin/xcodegen generate
mkdir -p PocketPi.xcodeproj/project.xcworkspace/xcshareddata/swiftpm
cp work/swiftterm/Package.resolved PocketPi.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/
python3 - <<'PY'
import os,plistlib,re
from pathlib import Path
path = Path("work/AppInfo.plist")
info = plistlib.loads(path.read_bytes())
distribution = os.environ.get("POCKETPI_DISTRIBUTION","sideload")
if distribution not in ("sideload","store"):
    raise SystemExit("Set POCKETPI_DISTRIBUTION to sideload or store.")
if distribution == "sideload":
    info["UIBackgroundModes"] = list(dict.fromkeys(info.get("UIBackgroundModes",[]) + ["location"]))
    info["PocketPiSideloadBackgroundLocation"] = True
    info["NSLocationWhenInUseUsageDescription"] = ("Background Location helps PocketPi stay active during tasks or, if you choose Always, while idle. "
                                                    "PocketPi discards those updates. Websites you visit can separately ask to use your location.")
classification = os.environ.get("POCKETPI_EXPORT_CLASSIFICATION", "").strip().lower()
if classification:
    if classification not in ("exempt", "non-exempt"):
        raise SystemExit("Set POCKETPI_EXPORT_CLASSIFICATION to exempt or non-exempt.")
    info["ITSAppUsesNonExemptEncryption"] = classification == "non-exempt"
path.write_bytes(plistlib.dumps(info,sort_keys=False))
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

# Resolve inside the project and ship license notices from these exact checkouts.
xcodebuild -resolvePackageDependencies -project PocketPi.xcodeproj -scheme PocketPi \
  -derivedDataPath "$PWD/work/resolution" -clonedSourcePackagesDirPath "$PWD/work/packages" \
  -packageCachePath "$PWD/work/cache/swiftpm" -skipPackagePluginValidation
python3 - <<'PY'
from pathlib import Path
root = Path('work/packages/checkouts')
packages = list(sorted(root.iterdir()))
packages.extend(root/'mlx-swift/Source/Cmlx'/name for name in ['mlx','mlx-c'])
with open('work/resources/LocalModel-Licenses.txt','w') as out:
    for package in packages:
        for file in sorted(package.glob('*')):
            if file.is_file() and file.stem.lower() in ('license','notice','licence'):
                print(package.name, file.name, file=out)
                print(file.read_text(encoding='utf-8',errors='replace'),file=out)
PY
