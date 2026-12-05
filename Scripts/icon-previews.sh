#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p work/icon-previews
ictool="$DEVELOPER_DIR/../Applications/Icon Composer.app/Contents/Executables/ictool"
if [[ ! -x "$ictool" ]]; then ictool="/Applications/Icon Composer.app/Contents/Executables/ictool"; fi
if [[ -x "$ictool" ]]; then
  for appearance in Default Dark ClearLight ClearDark TintedLight TintedDark; do
    args=(--platform iOS --rendition "$appearance" --width 1024 --height 1024 --scale 1)
    if [[ $appearance == Tinted* ]]; then args+=(--tint-color 0.25 --tint-strength 0.75); fi
    "$ictool" Artwork/PocketPi.icon --export-image --output-file "work/icon-previews/$appearance.png" "${args[@]}"
  done
else
  echo "This Xcode installation provides actool. Icon metadata is in icon-renditions.json."
fi
