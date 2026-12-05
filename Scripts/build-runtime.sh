#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
sdk=${1:?Specify iphoneos or iphonesimulator}
case "$sdk" in
  iphoneos) triple=arm64-apple-ios17.0 ;;
  iphonesimulator) triple=arm64-apple-ios17.0-simulator ;;
  *) exit 2 ;;
esac
export PATH="$PWD/work/venv/bin:$PATH" TMPDIR="$PWD/work/tmp"
python3 Scripts/runtime.py
sysroot=$(xcrun --sdk "$sdk" --show-sdk-path)
compiler=$(xcrun --sdk "$sdk" --find clang)
cat > "work/$sdk.ini" <<EOF
[binaries]
c = '$compiler'
ar = '/usr/bin/ar'
[host_machine]
system = 'darwin'
cpu_family = 'aarch64'
cpu = 'aarch64'
endian = 'little'
[built-in options]
c_args = ['-target', '$triple', '-isysroot', '$sysroot', '-fblocks']
c_link_args = ['-target', '$triple', '-isysroot', '$sysroot']
EOF
meson setup "work/lib-$sdk" work/runtime --cross-file "work/$sdk.ini" -Djit=false -Djit_emit=false --buildtype=release
ninja -C "work/lib-$sdk" libish.a libish_emu.a libfakefs.a
xcodebuild -quiet -project work/runtime/deps/libarchive.xcodeproj -target libarchive -configuration Release \
  -sdk "$sdk" ARCHS=arm64 "CONFIGURATION_BUILD_DIR=$PWD/work/lib-$sdk" \
  "OBJROOT=$PWD/work/obj-$sdk" CODE_SIGNING_ALLOWED=NO
