#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
family=${1:?iPad or iPhone}
device=$(xcrun simctl list devices available -j | python3 -c 'import json,sys
families = [(k,v) for k,v in json.load(sys.stdin)["devices"].items() if ".iOS-26-" in k]
print(next(d["udid"] for _,devices in sorted(families,reverse=True) for d in devices if d["name"].startswith(sys.argv[1])))' "$family")
xcodebuild -project PocketPi.xcodeproj -scheme PocketPi -configuration Debug -destination "platform=iOS Simulator,id=$device" \
  -derivedDataPath work/simulator -resultBundlePath "work/$family.xcresult" -parallel-testing-enabled NO test
