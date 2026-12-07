#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
source Scripts/pins.sh
mkdir -p work/{tmp,cache,resources}
export TMPDIR="$PWD/work/tmp" PIP_CACHE_DIR="$PWD/work/cache/pip"
if [[ ! -d work/linuxkit/.git ]]; then
  git init -q work/linuxkit
  git -C work/linuxkit fetch -q --depth 1 https://github.com/rcarmo/ios-linuxkit.git "$linuxkit_revision"
  git -C work/linuxkit checkout -q --detach FETCH_HEAD
fi
[[ $(git -C work/linuxkit rev-parse HEAD) == "$linuxkit_revision" ]]
if [[ ! -d work/swiftterm/.git ]]; then
  git init -q work/swiftterm
  git -C work/swiftterm fetch -q --depth 1 https://github.com/migueldeicaza/SwiftTerm.git "$swiftterm_revision"
  git -C work/swiftterm checkout -q --detach FETCH_HEAD
fi
[[ $(git -C work/swiftterm rev-parse HEAD) == "$swiftterm_revision" ]]
caret_patch="$PWD/AppSupport/swiftterm-reduce-motion.patch"
caret_source=Sources/SwiftTerm/iOS/iOSCaretView.swift
# Upgrade the previous PocketPi caret patch in an existing dependency checkout.
if [[ $(git -C work/swiftterm hash-object "$caret_source") == 461d357bb3a2a16c3ddd282c2adae171d43f1c7b ]]; then
  git -C work/swiftterm restore --source=HEAD --worktree -- "$caret_source"
fi
input_patch="$PWD/AppSupport/swiftterm-input.patch"
menu_source=work/swiftterm/Sources/SwiftTerm/iOS/iOSTerminalView.swift
# Upgrade the original PocketPi edit-menu conformance in existing dependency checkouts.
python3 - "$menu_source" <<'PY'
from pathlib import Path
import sys
p = Path(sys.argv[1])
old = b"extension TerminalView:UIEditMenuInteractionDelegate {"
source = p.read_bytes()
if old in source:
    p.write_bytes(source.replace(old,b"extension TerminalView: @MainActor UIEditMenuInteractionDelegate {",1))
PY
if ! git -C work/swiftterm apply --reverse --check "$input_patch" 2>/dev/null; then
  if git -C work/swiftterm apply --check "$caret_patch" 2>/dev/null; then
    git -C work/swiftterm apply "$caret_patch"
  else
    git -C work/swiftterm apply --reverse --check "$caret_patch"
  fi
  git -C work/swiftterm apply "$input_patch"
fi
cp work/swiftterm/LICENSE work/resources/SwiftTerm-LICENSE.txt
python3 -m venv work/venv
work/venv/bin/pip install --disable-pip-version-check meson==1.7.2 ninja==1.11.1.4
cp work/linuxkit/LICENSE.IOS work/resources/
cp work/linuxkit/LICENSE.md work/resources/LinuxKit-license.txt
curl -fLsS --retry 3 https://github.com/yonaskolb/XcodeGen/releases/download/2.49.0/xcodegen.zip -o work/xcodegen.zip
echo 'ae5598b33a19ad1e23e775d6648f97375c3529c970905f489358a21055b65e53  work/xcodegen.zip' | shasum -a 256 -c -
unzip -oq work/xcodegen.zip -d work/tools
