#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
xcodebuild -quiet -project PocketPi.xcodeproj -scheme PocketPi -configuration Release -destination 'generic/platform=iOS' \
  -derivedDataPath work/device -clonedSourcePackagesDirPath "$PWD/work/packages" -packageCachePath "$PWD/work/cache/swiftpm" \
  -skipPackagePluginValidation CODE_SIGNING_ALLOWED=NO CURRENT_PROJECT_VERSION="${GITHUB_RUN_NUMBER:-1}" build
python3 - <<'PY'
import shutil
from pathlib import Path
payload = Path("work/package/Payload")
if payload.exists():
    shutil.rmtree(payload)
Path("work/PocketPi-unsigned.ipa").unlink(missing_ok=True)
PY
mkdir -p work/package/Payload
ditto work/device/Build/Products/Release-iphoneos/PocketPi.app work/package/Payload/PocketPi.app
python3 - <<'PY'
import filecmp,os,plistlib
from pathlib import Path
app = Path("work/package/Payload/PocketPi.app")
with (app / "Info.plist").open("rb") as stream:
    info = plistlib.load(stream)
assert info["CFBundleIdentifier"] == "com.j0shua.PocketPi"
assert str(info["CFBundleVersion"]) == os.environ.get("GITHUB_RUN_NUMBER","1")
assert (app / "PrivacyInfo.xcprivacy").is_file()
for name in ("Share","Status"):
    extension = app / "PlugIns" / ("PocketPi" + name + ".appex")
    assert plistlib.loads((extension / "Info.plist").read_bytes())["CFBundleIdentifier"] == "com.j0shua.PocketPi." + name
assert set(info["UIDeviceFamily"]) == {1, 2}
assert info["UIFileSharingEnabled"] and info["LSSupportsOpeningDocumentsInPlace"]
for key in ["CFBundleIcons", "CFBundleIcons~ipad"]:
    assert info[key]["CFBundlePrimaryIcon"]["CFBundleIconName"] == "PocketPi"
assert (app / "Assets.car").stat().st_size > 0
assert (app / "root.tar.gz").is_file()
assert (app / "SwiftTerm-LICENSE.txt").is_file()
assert (app / "PiMemory-LICENSE.txt").stat().st_size > 0
# Upgraded installations receive the bundled extensions from this read-only mount.
for name in ("pi.mjs", "commands.mjs", "local.mjs", "checkpoints.mjs", "server.mjs", "login.mjs", "memory.mjs", "pi-memory.mjs"):
    expected = Path("work/NativeTools") / name
    bundled = app / "NativeTools" / name
    assert bundled.is_file() and filecmp.cmp(expected, bundled, shallow=False), name
for name in ("pair.html", "workspace.html", "desktop.css", "desktop.js", "mark.svg"):
    assert filecmp.cmp(Path("Desktop") / name, app / "Desktop" / name, shallow=False), name
executable = (app / info["CFBundleExecutable"]).read_bytes()
assert b"-e /opt/pi/browser/memory.mjs" in executable
PY
PI_CODING_AGENT_DIR="$PWD/work/tmp/ipa-extension-check" node --input-type=module <<'JS'
import assert from "node:assert/strict";
import register from "./work/package/Payload/PocketPi.app/NativeTools/pi.mjs";
import memory from "./work/package/Payload/PocketPi.app/NativeTools/memory.mjs";
const tools = new Map(), hooks = new Map(), commands = new Set();
register({registerTool:tool=>tools.set(tool.name,tool), on:(event,fn)=>hooks.set(event,fn)});
assert(tools.get("ios_device").parameters.properties.action.enum.includes("write"));
assert.match(hooks.get("before_agent_start")({systemPrompt:"Pi"}).systemPrompt, /\.pocketpi\/canvas\/index\.html/);
assert(tools.get("canvas").parameters.properties.appearance.enum.includes("dark"));
assert(tools.get("phone").parameters.properties.action.enum.includes("calendar_events"));
assert.match(hooks.get("before_agent_start")({systemPrompt:"Pi"}).systemPrompt, /\/_pocketpi\/chart\.js/);
memory({registerFlag(){}, registerCommand:name=>commands.add(name), on(){}});
assert(commands.has("memory"));
JS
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
