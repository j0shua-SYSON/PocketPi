#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
family=${1:?iPad or iPhone}
device=$(xcrun simctl list devices available -j | python3 -c 'import json,sys
families = [(k,v) for k,v in json.load(sys.stdin)["devices"].items() if ".iOS-26-" in k]
print(next(d["udid"] for _,devices in sorted(families,reverse=True) for d in devices if d["name"].startswith(sys.argv[1])))' "$family")
settings=(-project PocketPi.xcodeproj -scheme PocketPi -configuration Debug -destination "platform=iOS Simulator,id=$device" -derivedDataPath work/simulator)
xcodebuild -quiet "${settings[@]}" build-for-testing
xcrun simctl bootstatus "$device" -b
app=work/simulator/Build/Products/Debug-iphonesimulator/PocketPi.app
xcrun simctl install "$device" "$app"
log="$PWD/work/$family-stderr.log"
launch=$(xcrun simctl launch --stderr="$log" "$device" io.github.j0shua-SYSON.PocketPi)
pid=${launch##*: }
diagnose() {
  tail -c 8000 "$log" || true
  xcrun simctl io "$device" screenshot "work/$family-failure.png" || true
  sample "$pid" 1 -file "work/$family-sample.txt" >/dev/null 2>&1 || true
  find "$HOME/Library/Logs/DiagnosticReports" -name 'PocketPi*.ips' -exec cp {} work/ \; || true
  xcrun simctl spawn "$device" log show --last 6m --style compact --predicate 'subsystem == "io.github.j0shua-SYSON.PocketPi"' | tail -30 || true
}
for _ in {1..150}; do
  if grep -q 'PocketPi received Pi RPC state' "$log" 2>/dev/null; then break; fi
  if ! kill -0 "$pid" 2>/dev/null || grep -q 'Pi exited (wait status' "$log" 2>/dev/null; then diagnose; exit 1; fi
  sleep 2
done
if ! grep -q 'PocketPi received Pi RPC state' "$log"; then diagnose; exit 1; fi
if ! xcodebuild "${settings[@]}" -resultBundlePath "work/$family.xcresult" -parallel-testing-enabled NO test-without-building; then
  diagnose
  exit 1
fi
xcrun simctl shutdown "$device"
