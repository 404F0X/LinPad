#!/bin/bash
# Apple Silicon Mac: compose only Alpine + Node/npm/git and the ST launcher.
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
ROOT=$(cd "$HERE/../.." && pwd)
OUT=$HERE/out
ISH=${ISH:-$ROOT/build-runtime/ish}
FAKEFSIFY=${FAKEFSIFY:-$ROOT/build-runtime/tools/fakefsify}
MINIROOTFS=${MINIROOTFS:-$OUT/alpine-minirootfs-3.21.0-aarch64.tar.gz}
EXPECTED=f31202c4070c4ef7de9e157e1bd01cb4da3a2150035d74ea5372c5e86f1efac1
export ISH_JIT=${ISH_JIT:-1}

[ -x "$ISH" ] && [ -x "$FAKEFSIFY" ] || {
    echo 'Build the ARM64 CLI and fakefsify first; see runtime/sillytavern/README.md.' >&2; exit 1;
}
mkdir -p "$OUT"
if [ ! -f "$MINIROOTFS" ]; then
    curl -fL https://dl-cdn.alpinelinux.org/alpine/v3.21/releases/aarch64/alpine-minirootfs-3.21.0-aarch64.tar.gz -o "$MINIROOTFS"
fi
actual=$(shasum -a 256 "$MINIROOTFS" | cut -d ' ' -f 1)
[ "$actual" = "$EXPECTED" ] || { echo 'Alpine minirootfs checksum mismatch.' >&2; exit 1; }
BUILD=$(mktemp -d "$OUT/rootfs-build.XXXXXX")
trap 'rm -rf "$BUILD"' EXIT
FS=$BUILD/fs
"$FAKEFSIFY" "$MINIROOTFS" "$FS"
"$ISH" -f "$FS" /bin/sh -s <<'GUEST'
set -eu
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
echo 'nameserver 1.1.1.1' > /etc/resolv.conf
printf '%s\n' \
    https://dl-cdn.alpinelinux.org/alpine/v3.21/main \
    https://dl-cdn.alpinelinux.org/alpine/v3.21/community > /etc/apk/repositories
apk add --no-cache ca-certificates bash curl git nodejs npm
node -e 'if (Number(process.versions.node.split(".")[0]) < 20) process.exit(1)'
mkdir -p /usr/local/bin /root/.local/share /proc /sys /dev/pts /run
cat > /etc/inittab <<'INIT'
::sysinit:/bin/mount -t proc proc /proc
::sysinit:/bin/mount -t devpts devpts /dev/pts
::shutdown:/bin/sync
INIT
GUEST
"$ISH" -f "$FS" /bin/sh -c 'cat > /usr/local/bin/linpad-sillytavern && chmod 755 /usr/local/bin/linpad-sillytavern' < "$HERE/linpad-sillytavern"
"$ISH" -f "$FS" /bin/sh -c 'mkdir -p /usr/local/share/linpad-sillytavern && cat > /usr/local/share/linpad-sillytavern/extensions.txt' < "$HERE/extensions.txt"
"$ISH" -f "$FS" /bin/sh -c 'cat > /etc/motd' <<'MOTD'
SillyTavern Runtime shell (Alpine Linux, ARM64)

  SillyTavern     /root/SillyTavern
  Extensions      /root/SillyTavern/public/scripts/extensions/third-party
  User data       /root/SillyTavern/data/default-user
  Server log      in the app: Log tab (share / search / copy)

MOTD

if [ "${LINPAD_ST_PREINSTALL:-1}" = 1 ]; then
    # Ship SillyTavern, its npm dependencies and the bundled extensions in the image:
    # the first launch on the iPad then needs no network and no emulated npm install.
    "$ISH" -f "$FS" /bin/sh -c 'HOME=/root LINPAD_ST_PREPARE_ONLY=1 /usr/local/bin/linpad-sillytavern' </dev/null

    # Start the real server once inside the emulator. This checks the runtime end to end
    # and pre-builds SillyTavern's frontend library bundle (data/_webpack), which is
    # otherwise compiled on the iPad's first start. Everything else the first start
    # creates in data/ (default user, secrets, cookie secret) is per-install and removed.
    "$ISH" -f "$FS" /bin/sh -s <<'GUEST'
set -eu
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin HOME=/root NODE_ENV=production
cd /root/SillyTavern
node server.js --listen false --autorun false --port 8000 > /tmp/st-smoke.log 2>&1 &
server=$!
ok=0
i=0
while [ $i -lt 900 ]; do
    if curl -fsS -o /dev/null http://127.0.0.1:8000/; then ok=1; break; fi
    kill -0 "$server" 2>/dev/null || break
    sleep 1
    i=$((i + 1))
done
check() { curl -fsS -o /dev/null "http://127.0.0.1:8000/$1" && echo "  OK  /$1" || { echo "  FAIL /$1"; ok=0; }; }
if [ $ok = 1 ]; then
    echo "SillyTavern answered after ${i}s"
    check lib.js
    while read -r name _rest; do
        case $name in ''|'#'*) continue ;; esac
        check "scripts/extensions/third-party/$name/manifest.json"
    done < /usr/local/share/linpad-sillytavern/extensions.txt
fi
kill -INT "$server" 2>/dev/null || true
wait "$server" 2>/dev/null || true
tail -n 60 /tmp/st-smoke.log
[ $ok = 1 ] || { echo 'SillyTavern smoke test failed' >&2; exit 1; }
find data -mindepth 1 -maxdepth 1 ! -name _webpack -exec rm -rf {} +
rm -f config.yaml /tmp/st-smoke.log
rm -rf /root/.local/share/linpad-sillytavern/npm-cache /root/.npm /root/.cache
ls -la data
GUEST
fi
"$ISH" -f "$FS" /bin/sh -c '
    cd /
    tar -czf /runtime-rootfs.tar.gz --exclude=./runtime-rootfs.tar.gz \
        --exclude="./proc/*" --exclude="./sys/*" --exclude="./dev/*" --exclude="./tmp/*" .
' </dev/null
mv "$FS/data/runtime-rootfs.tar.gz" "$OUT/root.tar.gz"
echo "Runtime image: $OUT/root.tar.gz"
