#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
cp LICENSE work/resources/GPL-3.0.txt
work/tools/xcodegen/bin/xcodegen generate
mkdir -p PocketPi.xcodeproj/project.xcworkspace/xcshareddata/swiftpm
cp work/swiftterm/Package.resolved PocketPi.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/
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
