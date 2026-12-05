#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
source Scripts/pins.sh
mkdir -p work/vdso-src
git -C work/vdso-src init -q
git -C work/vdso-src fetch -q --depth 1 https://github.com/rcarmo/ios-linuxkit.git "$linuxkit_revision"
git -C work/vdso-src checkout -q --detach FETCH_HEAD
v=work/vdso-src/vdso/arm64
clang --target=aarch64-linux-gnu -fuse-ld=lld -ffreestanding -nostdlib -shared -fPIC -Wl,-T,"$v/vdso.lds",--hash-style=sysv "$v/vdso.S" "$v/vdso.c" -o work/libvdso.so.elf
file work/libvdso.so.elf | grep 'ARM aarch64'
