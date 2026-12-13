#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
family=${1:?iPad or iPhone}
device=$(xcrun simctl list devices available -j | python3 -c 'import json,sys
families = [(k,v) for k,v in json.load(sys.stdin)["devices"].items() if ".iOS-26-" in k]
print(next(d["udid"] for _,devices in sorted(families,reverse=True) for d in devices if d["name"].startswith(sys.argv[1])))' "$family")
if [[ ${2:-} == --boot ]]; then
  xcrun simctl bootstatus "$device" -b > "work/$family-boot.log" 2>&1 &
  exit 0
fi
settings=(-project PocketPi.xcodeproj -configuration Debug -destination "platform=iOS Simulator,id=$device" -derivedDataPath work/simulator
  -clonedSourcePackagesDirPath "$PWD/work/packages" -packageCachePath "$PWD/work/cache/swiftpm" -skipPackagePluginValidation)
xcodebuild -quiet "${settings[@]}" -scheme PocketPi build-for-testing
xcodebuild -quiet "${settings[@]}" -scheme FilesFixture build
xcrun simctl bootstatus "$device" -b
if [[ $family == iPad ]]; then xcrun simctl ui "$device" appearance dark; else xcrun simctl ui "$device" appearance light; fi
app=work/simulator/Build/Products/Debug-iphonesimulator/PocketPi.app
xcrun simctl install "$device" "$app"
fixture_bundle=com.j0shua.PocketPi.FilesFixture
xcrun simctl install "$device" work/simulator/Build/Products/Debug-iphonesimulator/FilesFixture.app
fixture_data=$(xcrun simctl get_app_container "$device" "$fixture_bundle" data)
mount_fixture="$fixture_data/Documents"
mkdir -p "$mount_fixture/Clipboard project"
echo 'Folder copy proof.' > "$mount_fixture/Clipboard project/proof.txt"
xcrun simctl launch "$device" "$fixture_bundle"
log="$PWD/work/$family-stderr.log"
bundle=com.j0shua.PocketPi
xcrun simctl privacy "$device" grant location "$bundle"
xcrun simctl location "$device" set 37.3349,-122.0090
data=$(xcrun simctl get_app_container "$device" "$bundle" data)
state="$data/Library/Application Support/Pi"
if [[ $family == iPad ]]; then
  # Exercise the preview upgrade against an installed guest with an obsolete CLI.
  support="$data/Library/Application Support"
  fresh="$support/Linux-1.8.0-v1"
  previous="$support/Linux-1.0.2-v3"
  test ! -e "$previous"
  xcrun simctl launch "$device" "$bundle"
  for _ in {1..120}; do [[ -d "$fresh" ]] && break; sleep 1; done
  test -f "$fresh/meta.db"
  xcrun simctl terminate "$device" "$bundle"
  mv "$fresh" "$previous"
  echo 'throw Error("Previous Pi package is still active")' > "$previous/data/opt/pi/node_modules/@earendil-works/pi-coding-agent/dist/bundle/cli.js"
fi
mkdir -p "$state"
mkdir -p "$state/prompts"
mkdir -p "$state/extensions"
cp Scripts/session-confirmation.js "$state/extensions/session-confirmation.js"
echo 'Summarize this workspace.' > "$state/prompts/check-project.md"
mkdir -p "$data/Documents/Local project"
echo 'PocketPi attachment proof.' > "$data/Documents/Attach fixture.txt"
python3 - <<'PY'
import struct,zlib
def chunk(kind,payload):
    return struct.pack('!I',len(payload))+kind+payload+struct.pack('!I',zlib.crc32(kind+payload))
header=struct.pack('!2I5B',256,256,8,2,0,0,0)
rows=b''.join(b'\0'+bytes((x,100,180))*256 for x in range(256))
open('work/picker-proof.png','wb').write(b'\x89PNG\r\n\x1a\n'+chunk(b'IHDR',header)+chunk(b'IDAT',zlib.compress(rows))+chunk(b'IEND',b''))
PY
xcrun simctl addmedia "$device" work/picker-proof.png
echo 'Folder-mounted.' > "$mount_fixture/source.txt"
POCKETPI_FIXTURE_PORT=18397 node Scripts/fixture.mjs "$state/models.json" > "work/$family-provider.log" 2>&1 &
fixture=$!
trap 'kill "$fixture" 2>/dev/null || true' EXIT
for _ in {1..120}; do [[ -s "$state/models.json" ]] && break; kill -0 "$fixture" || exit 1; sleep 0.5; done
test -s "$state/models.json"
python3 - "$state" <<'PY'
from pathlib import Path
import json,sys
state=Path(sys.argv[1])
models=json.loads((state/'models.json').read_bytes())
(state/'pocketpi-controls.json').write_text(json.dumps({'webSearch':True,'fileChanges':'allow','browserChanges':'allow'}))
endpoint=models['providers']['fixture']['baseUrl'].removesuffix('/v1')
(state/'test-package-registry').write_text(endpoint+'/\n')
# Exercise Google's real model catalog while keeping simulator model calls on loopback.
models['providers']['google']={'baseUrl':endpoint}
# A built-in provider with both an imported model and saved multi-field credentials.
models['providers']['cloudflare-workers-ai']={'baseUrl':endpoint+'/v1','api':'openai-completions','models':[{'id':'fixture-import'}]}
(state/'models.json').write_text(json.dumps(models))
(state.parent/'WebSearch.json').write_text(json.dumps({'engine':'SearXNG','server':endpoint,'key':''}))
PY
echo '{"fixture":{"type":"api_key","key":"test-only"},"google":{"type":"api_key","key":"fixture-catalog-only"},"cloudflare-workers-ai":{"type":"api_key","key":"fixture-only","env":{"CLOUDFLARE_ACCOUNT_ID":"fixture-account"}}}' > "$state/auth.json"
echo '{"defaultProvider":"fixture","defaultModel":"offline-test"}' > "$state/settings.json"
cp Scripts/trace-start.mjs "$state/trace.mjs"
mkdir -p "$data/Documents/.pocketpi/canvas"
cat > "$data/Documents/.pocketpi/canvas/index.html" <<'HTML'
<!doctype html><html><head><meta name="viewport" content="width=device-width,initial-scale=1"></head><body>
<h1>Canvas before update</h1><button onclick='window.pocketpi.emit("canvas-fixture",{count:2})'>Update dashboard</button>
</body></html>
HTML
launch=$(xcrun simctl launch --stderr="$log" "$device" "$bundle")
pid=$(echo "$launch" | awk '/: [0-9]+$/ {print $NF}' | tail -1)
echo "Simulator $device launched $bundle as $pid"
inspect_mount() {
  local current
  current=$(xcrun simctl get_app_container "$device" "$fixture_bundle" data) || return
  ls -ldi "$mount_fixture" "$current/Documents" || true
  ls -la "$current/Documents" || true
  find "$HOME/Library/Developer/CoreSimulator/Devices/$device/data/Containers" -name guest-proof.txt -print || true
}
diagnose() {
  inspect_mount
  tail -c 8000 "$log" || true
  if grep -q 'Pi exited (wait status' "$log" 2>/dev/null; then
    local retry="$PWD/work/$family-retry.log"
    SIMCTL_CHILD_POCKETPI_TRACE_START=1 xcrun simctl launch --terminate-running-process --stderr="$retry" "$device" "$bundle" || true
    for _ in {1..100}; do
      if grep -Eq 'Exit event|stdout error' "$state/trace.log" 2>/dev/null || grep -q 'received Pi RPC state' "$retry" 2>/dev/null; then break; fi
      sleep 2
    done
  fi
  for trace in "$state/guest-stderr.log" "$state/trace.log"; do
    if [[ -f "$trace" ]]; then tail -c 10000 "$trace" | tee "work/$family-$(basename "$trace")"; fi
  done
  xcrun simctl io "$device" screenshot "work/$family-failure.png" || true
  sample "$pid" 1 -file "work/$family-sample.txt" >/dev/null 2>&1 || true
  data=$(xcrun simctl get_app_container "$device" "$bundle" data)
  du -h -d 2 "$data/Library/Application Support" 2>/dev/null | tail -15 || true
  xcrun simctl spawn "$device" log show --info --debug --last 6m --style compact --predicate 'process == "PocketPi" OR eventMessage CONTAINS[c] "PocketPi"' > "work/$family-system.log" || true
  grep -Ei 'error|dyld|termination|watchdog|crash|killed|fault' "work/$family-system.log" | tail -30 || true
  find "$HOME/Library/Logs/DiagnosticReports" "$HOME/Library/Developer/CoreSimulator/Devices/$device/data/Library/Logs" -iname '*PocketPi*ips' -exec cp {} work/ \; || true
  if ! kill -0 "$pid" 2>/dev/null; then
    debug=$(xcrun simctl launch --wait-for-debugger "$device" "$bundle" | awk '/: [0-9]+$/ {print $NF}' | tail -1)
    if [[ -n "$debug" ]]; then
      lldb -b -p "$debug" -o continue -o 'bt' -o 'thread backtrace all' -k 'bt' > "work/$family-debugger.log" 2>&1 &
      debugger=$!
      for _ in {1..60}; do kill -0 "$debugger" 2>/dev/null || break; sleep 1; done
      kill "$debugger" 2>/dev/null || true
      head -80 "work/$family-debugger.log" || true
    fi
  fi
}
for _ in {1..150}; do
  if grep -q 'PocketPi received Pi RPC state' "$log" 2>/dev/null; then break; fi
  if ! kill -0 "$pid" 2>/dev/null || grep -q 'Pi exited (wait status' "$log" 2>/dev/null; then diagnose; exit 1; fi
  sleep 2
done
if ! grep -q 'PocketPi received Pi RPC state' "$log"; then diagnose; exit 1; fi
data=$(xcrun simctl get_app_container "$device" "$bundle" data)
if [[ $family == iPad ]]; then
  # The upgrade from the obsolete guest happens at launch, so it gates the build like the unit tests.
  support="$data/Library/Application Support"
  test -f "$support/Linux-1.0.2-v3/meta.db"
  test ! -e "$support/Linux-1.8.0-v1"
  test -f "$support/PiModules-1.8.0/@earendil-works/pi-coding-agent/dist/bundle/cli.js"
fi

# Gate the pure XCTest classes compiled in the UI target as well.
unit_filters=()
ui_filters=()
for suite in ConversationHistoryTests FilesImportTests GalleryPackageTests PiSettingsFileTests BackgroundLocationModeTests ProviderLibraryTests; do
  unit_filters+=("-only-testing:PocketPiTests/$suite")
  ui_filters+=("-skip-testing:PocketPiTests/$suite")
done
if ! xcodebuild "${settings[@]}" -scheme PocketPi -resultBundlePath "work/$family-unit.xcresult" \
    -parallel-testing-enabled NO -test-timeouts-enabled YES \
    -only-testing:PocketPiCoreTests "${unit_filters[@]}" test-without-building; then
  diagnose
  exit 1
fi

# Run a small mandatory UI suite before the longer integration cases. It
# uses the same built app and a separate result bundle for diagnostics.
smoke_failed=0
if ! xcodebuild "${settings[@]}" -scheme PocketPi -resultBundlePath "work/$family-smoke.xcresult" \
    -parallel-testing-enabled NO -test-timeouts-enabled YES \
    -retry-tests-on-failure -test-iterations 2 \
    -only-testing:PocketPiTests/WorkstationSmokeTests test-without-building; then
  smoke_failed=1
fi
if ! python3 - "work/$family-smoke.xcresult" "$family" <<'PY'
import json, os, subprocess, sys
bundle, family = sys.argv[1:]
summary = json.loads(subprocess.check_output([
    "xcrun","xcresulttool","get","test-results","summary","--path",bundle
]))
passed = summary.get("passedTests",0)
failed = summary.get("failedTests",0)
message = f"**{family} workstation smoke tests** — {passed} passed, {failed} failed."
print(message)
if os.environ.get("GITHUB_STEP_SUMMARY"):
    with open(os.environ["GITHUB_STEP_SUMMARY"],"a") as out:
        out.write(message + "\n\n")
if not passed or failed or summary.get("skippedTests",0):
    sys.exit(1)
PY
then
  smoke_failed=1
fi
# Still collect every other result on a smoke failure.
ui_failed=0
results=()
run_integration() {
  local name=$1
  shift
  local result="work/$name.xcresult"
  results+=("$result")
  if ! xcodebuild "${settings[@]}" -scheme PocketPi -resultBundlePath "$result" \
      -parallel-testing-enabled NO -test-timeouts-enabled YES \
      -retry-tests-on-failure -test-iterations 2 "$@" test-without-building; then
    ui_failed=1
  fi
  xcrun xcresulttool export attachments --path "$result" --output-path "work/$family-screenshots/$name" || true
}
mkdir -p "work/$family-screenshots"
# Give Photos, Files and the background checks a fresh system UI process on
# iPad. Preserve all app data and keep both result bundles mandatory.
device_tests=()
if [[ $family == iPad ]]; then
  for test in testSelectedPhotosReachPi testTurnInBackground testWebAccountSignIn testWorkingFolderFromFiles \
              testWorkspaceAndSystemAttachmentsReferToOriginal testWorkspacePasteFromAnotherApp; do
    path="PocketPiTests/PocketPiTests/$test"
    device_tests+=("-only-testing:$path")
    ui_filters+=("-skip-testing:$path")
  done
fi
run_integration "$family" -only-testing:PocketPiTests -skip-testing:PocketPiTests/WorkstationSmokeTests "${ui_filters[@]}"
if [[ $family == iPad ]]; then
  xcrun simctl shutdown "$device"
  xcrun simctl bootstatus "$device" -b
  xcrun simctl ui "$device" appearance dark
  run_integration "$family-device" "${device_tests[@]}"
fi

# Files the UI tests should have left behind. Each check returns instead of exiting, so a miss is reported like a UI failure.
ui_effects() {
  local data fixture_data
  data=$(xcrun simctl get_app_container "$device" "$bundle" data) || return 1
  fixture_data=$(xcrun simctl get_app_container "$device" "$fixture_bundle" data) || return 1
  if [[ ! -f "$fixture_data/Documents/guest-proof.txt" ]]; then
    echo "Verification could not find the guest write in the fixture's current Documents directory."
    inspect_mount
  fi
  [[ "$(cat "$fixture_data/Documents/guest-proof.txt" 2>/dev/null)" == 'Folder-mounted.' ]] || return 1
  [[ "$(cat "$data/Documents/Clipboard project/proof.txt" 2>/dev/null)" == 'Folder copy proof.' ]] || return 1
  python3 - "$data/Documents" <<'PY' || return 1
from pathlib import Path
import sys
docs = Path(sys.argv[1])
assert (docs / 'Attach fixture.txt').read_text() == 'PocketPi attachment proof.\n'
assert not list((docs / 'Attachments').glob('*/Attach fixture.txt'))
PY
  python3 - "$data/Library/Application Support/Pi" <<'PY' || return 1
from pathlib import Path
import json,sys
state=Path(sys.argv[1])
auth=json.loads((state/'auth.json').read_bytes())
assert 'ui-check' not in auth and 'fixture' in auth
assert 'ui-check' not in json.loads((state/'models.json').read_bytes())['providers']
settings=json.loads((state/'settings.json').read_bytes())
assert settings['retry']['enabled'] is False
assert settings['images']['autoResize'] is False
PY
}
if ! ui_effects; then
  echo "The expected files or settings are missing."
  ui_failed=2
fi

# A short report for the run page: which UI tests failed, if any.
python3 - "$family" "$ui_failed" "${results[@]}" <<'PY' || ui_failed=1
import json, os, subprocess, sys
family, failed, *bundles = sys.argv[1:]
failed = int(failed)
lines = []
for bundle in bundles:
    name = os.path.basename(bundle).removesuffix(".xcresult")
    try:
        summary = json.loads(subprocess.run(["xcrun", "xcresulttool", "get", "test-results", "summary", "--path", bundle],
                                            capture_output=True, text=True, check=True).stdout)
        minimum = 6 if name.endswith("-device") else (14 if family == "iPad" else 20)
        if summary.get("passedTests",0) < minimum or summary.get("failedTests", 0) or summary.get("skippedTests",0):
            failed = 1
        lines.append(f"**{name} UI tests:** {summary.get('passedTests', '?')} passed, {summary.get('failedTests', '?')} failed, "
                     f"{summary.get('skippedTests', 0)} skipped.")
        for failure in summary.get("testFailures", [])[:30]:
            text = " ".join(str(failure.get("failureText", "")).split())[:220]
            lines.append(f"- {failure.get('testName', '?')}: {text}")
    except Exception as error:
        failed = 1
        lines.append(f"**{name} UI tests:** no summary available ({error}).")
if failed == 2:
    lines.append("- Required files or settings were missing.")
report = "\n".join(lines)
print(report)
if os.environ.get("GITHUB_STEP_SUMMARY"):
    with open(os.environ["GITHUB_STEP_SUMMARY"], "a") as out:
        out.write(report + "\n\n")
sys.exit(failed)
PY
if [[ $ui_failed != 0 ]]; then
  diagnose || true
  echo "::error title=$family UI tests::Integration checks failed; see the job summary and the $family-screenshots and $family-diagnostics artifacts."
fi
xcrun simctl shutdown "$device"
if [[ $ui_failed != 0 ]]; then exit 1; fi
if [[ $smoke_failed != 0 ]]; then
  echo "::error title=$family UI smoke tests::The mandatory workstation checks failed. See $family-smoke.xcresult."
  exit 1
fi
