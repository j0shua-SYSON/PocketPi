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
test "$(node "$pi/dist/bundle/cli.js" --version)" = '1.8.0'
node Scripts/provider-presets.mjs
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
"$bun" Scripts/test-parallel.mjs
"$bun" Scripts/test-local-pi.mjs
"$bun" Browser/build.ts
cp work/ego-lite/LICENSE work/resources/Ego-LICENSE.txt
# Offline libraries for the Live Canvas, pinned by AppSupport/canvas-libraries/package-lock.json.
mkdir -p work/canvas-libraries
cp AppSupport/canvas-libraries/package*.json work/canvas-libraries/
npm ci --prefix work/canvas-libraries --ignore-scripts --no-audit --no-fund
cp work/canvas-libraries/node_modules/chart.js/dist/chart.umd.js work/resources/CanvasLib-chart.js
cp work/canvas-libraries/node_modules/marked/lib/marked.umd.js work/resources/CanvasLib-marked.js
cp work/canvas-libraries/node_modules/chart.js/LICENSE.md work/resources/CanvasLib-Chart-LICENSE.txt
cp work/canvas-libraries/node_modules/marked/LICENSE work/resources/CanvasLib-Marked-LICENSE.txt
mkdir -p work/browser-build work/guest/opt/pi/browser
cp Browser/package*.json Browser/server.mjs Browser/commands.mjs work/browser-build/
npm ci --prefix work/browser-build --ignore-scripts --no-audit --no-fund
"$bun" build work/browser-build/server.mjs --target=bun --format=esm --outfile=work/guest/opt/pi/browser/server.mjs
cp Browser/{pi,commands,checkpoints,local}.mjs work/guest/opt/pi/browser/
cp AppSupport/login.mjs work/guest/opt/pi/browser/
if [[ ! -d work/pi-memory/.git ]]; then
  git init -q work/pi-memory
  git -C work/pi-memory fetch -q --depth 1 https://github.com/josephkern/pi-memory.git "$memory_revision"
  git -C work/pi-memory checkout -q --detach FETCH_HEAD
fi
[[ $(git -C work/pi-memory rev-parse HEAD) == "$memory_revision" ]]
mkdir -p work/memory-build
cp work/pi-memory/src/*.ts work/memory-build/
python3 - <<'PY'
from pathlib import Path
p = Path("work/memory-build/storage.ts")
source = p.read_text()
old = 'return join(homedir(), ".pi", "agent", "memory");'
assert source.count(old) == 1
p.write_text(source.replace(old, 'return join(process.env.PI_CODING_AGENT_DIR || join(homedir(), ".pi", "agent"), "memory");'))
PY
"$bun" build work/memory-build/index.ts --target=node --format=esm --outfile=work/guest/opt/pi/browser/pi-memory.mjs
cp Browser/memory.mjs work/guest/opt/pi/browser/
cp work/pi-memory/LICENSE work/resources/PiMemory-LICENSE.txt
node Scripts/test-memory.mjs
node Scripts/test-checkpoints.mjs
node Scripts/test-permissions.mjs
node Scripts/test-login.mjs
"$bun" Scripts/test-login.mjs
"$bun" Scripts/test-packages.mjs
mkdir -p work/NativeTools
cp work/guest/opt/pi/browser/{pi,commands,checkpoints,local,server,login,pi-memory,memory}.mjs work/NativeTools/
node Scripts/test-browser.mjs "$bun"
cp work/pi/LICENSE work/guest/opt/pi/Pi-LICENSE.txt
cp work/pi/LICENSE work/resources/Pi-LICENSE.txt
mkdir -p work/guest/usr/local/bin
cp work/vdso-src/scripts/guest/pi work/guest/usr/local/bin/pi
chmod 755 work/guest/usr/local/bin/pi
cp Browser/pocketpi-browser-mcp work/guest/usr/local/bin/
chmod 755 work/guest/usr/local/bin/pocketpi-browser-mcp
# Pi discovers its search tools on PATH when startup downloads are disabled.
fd_archive=fd-v10.5.2-aarch64-unknown-linux-musl
rg_archive=ripgrep-16.0.0-aarch64-unknown-linux-musl
curl -fLsS --retry 3 "https://github.com/sharkdp/fd/releases/download/v10.5.2/$fd_archive.tar.gz" -o work/fd.tar.gz
curl -fLsS --retry 3 "https://github.com/BurntSushi/ripgrep/releases/download/16.0.0/$rg_archive.tar.gz" -o work/rg.tar.gz
echo '63ea52cb31586e6d98efa2f06d73d542f16c7d0c4af0f07b579aaf9714cf907a  work/fd.tar.gz' | sha256sum -c -
echo '374f1886be881e8e8683d7107278f7af1b6017fda75eb97de71f5783f42b0110  work/rg.tar.gz' | sha256sum -c -
tar -xzOf work/fd.tar.gz "$fd_archive/fd" > work/guest/usr/local/bin/fd
tar -xzOf work/rg.tar.gz "$rg_archive/rg" > work/guest/usr/local/bin/rg
chmod 755 work/guest/usr/local/bin/{fd,rg}
licenses=work/guest/opt/pi/search-licenses
mkdir -p "$licenses"
for file in LICENSE-APACHE LICENSE-MIT; do tar -xzOf work/fd.tar.gz "$fd_archive/$file" > "$licenses/fd-$file"; done
for file in LICENSE-MIT UNLICENSE COPYING; do tar -xzOf work/rg.tar.gz "$rg_archive/$file" > "$licenses/rg-$file"; done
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
  opt/pi/package-lock.json opt/pi/Pi-LICENSE.txt opt/pi/stdio.mjs opt/pi/browser opt/pi/search-licenses \
  usr/local/bin/pi usr/local/bin/pocketpi-browser-mcp usr/local/bin/fd usr/local/bin/rg
tar --concatenate --file=work/root.tar work/pi.tar
gzip -1c work/root.tar > work/resources/root.tar.gz
