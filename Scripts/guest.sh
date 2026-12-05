#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
source Scripts/pins.sh
mkdir -p work/{tmp,resources,guest/opt/pi}
export TMPDIR="$PWD/work/tmp" npm_config_cache="$PWD/work/npm-cache"
[[ $(git -C work/vdso-src rev-parse HEAD) == "$linuxkit_revision" ]]
if [[ ! -d work/pi/.git ]]; then
  git init -q work/pi
  git -C work/pi fetch -q --depth 1 https://github.com/earendil-works/pi.git "$pi_revision"
  git -C work/pi checkout -q --detach FETCH_HEAD
fi
[[ $(git -C work/pi rev-parse HEAD) == "$pi_revision" ]]
# Use Pi's own release installer lock, including integrity hashes for its CLI and provider SDKs.
cp work/pi/packages/coding-agent/install-lock/package*.json work/guest/opt/pi/
npm ci --prefix work/guest/opt/pi --ignore-scripts --no-fund --no-audit --os=linux --cpu=arm64 --libc=musl
pi=work/guest/opt/pi/node_modules/@earendil-works/pi-coding-agent
node "$pi/dist/bundle/cli.js" --version | grep '1.0.2'
cp AppSupport/stdio.mjs work/guest/opt/pi/
node Scripts/test-rpc.mjs
npm install --prefix work/bun-host --no-save --ignore-scripts --no-fund --no-audit @oven/bun-linux-x64@1.4.4
work/bun-host/node_modules/@oven/bun-linux-x64/bin/bun Scripts/test-rpc.mjs
bun="$PWD/work/bun-host/node_modules/@oven/bun-linux-x64/bin/bun"
if [[ ! -d work/ego-lite/.git ]]; then
  git init -q work/ego-lite
  git -C work/ego-lite fetch -q --depth 1 https://github.com/citrolabs/ego-lite.git "$ego_revision"
  git -C work/ego-lite checkout -q --detach FETCH_HEAD
fi
[[ $(git -C work/ego-lite rev-parse HEAD) == "$ego_revision" ]]
"$bun" Browser/build.ts
cp work/ego-lite/LICENSE work/resources/Ego-LICENSE.txt
mkdir -p work/browser-build work/guest/opt/pi/browser
cp Browser/package*.json Browser/server.mjs Browser/commands.mjs work/browser-build/
npm ci --prefix work/browser-build --ignore-scripts --no-audit --no-fund
"$bun" build work/browser-build/server.mjs --target=bun --format=esm --outfile=work/guest/opt/pi/browser/server.mjs
cp Browser/{pi,commands}.mjs work/guest/opt/pi/browser/
node Scripts/test-browser.mjs "$bun"
cp work/pi/LICENSE work/guest/opt/pi/Pi-LICENSE.txt
mkdir -p work/guest/usr/local/bin
cp work/vdso-src/scripts/guest/pi work/guest/usr/local/bin/pi
chmod 755 work/guest/usr/local/bin/pi
cp Browser/pocketpi-browser-mcp work/guest/usr/local/bin/
chmod 755 work/guest/usr/local/bin/pocketpi-browser-mcp
base=https://dl-cdn.alpinelinux.org/alpine/v3.24
curl -fLsS --retry 3 "$base/releases/aarch64/alpine-minirootfs-3.24.2-aarch64.tar.gz" -o work/base.tar.gz
curl -fLsS --retry 3 https://github.com/oven-sh/bun/releases/download/bun-v1.4.4/bun-linux-aarch64-musl.zip -o work/bun.zip
for name in libgcc libstdc++; do
  curl -fLsS --retry 3 "$base/main/aarch64/$name-15.2.0-r5.apk" -o "work/$name.apk"
done
python3 work/vdso-src/scripts/package-bun-rootfs.py work/base.tar.gz work/bun.zip work/bun-root.tar.gz \
  9bf70a7f18ea44094cbb5f70c58f9af129c8214745743db0e68e5502cc2ce773 work/libgcc.apk work/libstdc++.apk
gzip -dc work/bun-root.tar.gz > work/root.tar
# fakefs expects ordinary ustar/GNU entries. Preserve Alpine's own metadata.
tar --create --file=work/pi.tar --format=gnu --owner=0 --group=0 -C work/guest \
  --no-recursion opt opt/pi --recursion opt/pi/node_modules opt/pi/package.json \
  opt/pi/package-lock.json opt/pi/Pi-LICENSE.txt opt/pi/stdio.mjs opt/pi/browser usr/local/bin/pi usr/local/bin/pocketpi-browser-mcp
tar --concatenate --file=work/root.tar work/pi.tar
gzip -1c work/root.tar > work/resources/root.tar.gz
