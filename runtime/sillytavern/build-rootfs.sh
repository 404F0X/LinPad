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
"$ISH" -f "$FS" /bin/sh -c '
    cd /
    tar -czf /runtime-rootfs.tar.gz --exclude=./runtime-rootfs.tar.gz \
        --exclude="./proc/*" --exclude="./sys/*" --exclude="./dev/*" --exclude="./tmp/*" .
' </dev/null
mv "$FS/data/runtime-rootfs.tar.gz" "$OUT/root.tar.gz"
echo "Runtime image: $OUT/root.tar.gz"
