#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
icons=work/resources/Assets.xcassets/AppIcon.appiconset
mkdir -p "$icons" work/cache/swift
swift -module-cache-path "$PWD/work/cache/swift" Scripts/icon.swift "$icons/Icon.png"
echo '{"images":[{"filename":"Icon.png","idiom":"universal","platform":"ios","size":"1024x1024"}],"info":{"author":"j0shua-SYSON","version":1}}' > "$icons/Contents.json"
work/tools/xcodegen/bin/xcodegen generate
xcodebuild -quiet -project PocketPi.xcodeproj -scheme PocketPi -configuration Release -destination 'generic/platform=iOS' \
  -derivedDataPath work/device CODE_SIGNING_ALLOWED=NO build
mkdir -p work/package/Payload
ditto work/device/Build/Products/Release-iphoneos/PocketPi.app work/package/Payload/PocketPi.app
(cd work/package && /usr/bin/zip -qry ../PocketPi-unsigned.ipa Payload)
unzip -tq work/PocketPi-unsigned.ipa
unzip -Z1 work/PocketPi-unsigned.ipa | grep -Fx Payload/PocketPi.app/root.tar.gz
