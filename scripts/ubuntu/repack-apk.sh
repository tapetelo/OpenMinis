#!/usr/bin/env bash
# repack-apk.sh — ganti rootfs Alpine di APK resmi Minis menjadi Ubuntu.
#
# Metode repack: APK upstream tidak diubah kodenya; hanya asset
# assets/alpine-minirootfs.tar (diganti rootfs Ubuntu, nama asset sama agar
# runtime tetap mengenalnya) dan 3 file overlay default_mount versi Ubuntu
# (etc/profile.d/minis.sh, usr/local/bin/minis-mcp-cli,
# usr/local/lib/minis-mcp-cli/utils/deps.py). Lalu zipalign + tanda tangan
# keystore fork.
#
# Env:
#   UPSTREAM_TAG    tag rilis upstream (default: 0-beta-build48)
#   UPSTREAM_ASSET  nama file APK upstream
#   ROOTFS_TAR      path rootfs.tar hasil build-rootfs.sh
#   KEYSTORE, KEYSTORE_PASSWORD, KEY_ALIAS, KEY_PASSWORD
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
UPSTREAM_TAG="${UPSTREAM_TAG:-0-beta-build48}"
UPSTREAM_ASSET="${UPSTREAM_ASSET:-MinisApp-1.16-beta.10-build48-arm64-v8a.apk}"
ROOTFS_TAR="${ROOTFS_TAR:-$ROOT/build/ubuntu-rootfs/rootfs.tar}"
OVERLAY="$ROOT/scripts/ubuntu/overlay"
WORK="${RUNNER_TEMP:-/tmp}/minis-repack"
DIST="$ROOT/dist"
OUT="$DIST/Minis-ubuntu-arm64.apk"

: "${KEYSTORE:?KEYSTORE belum diset}"
: "${KEYSTORE_PASSWORD:?KEYSTORE_PASSWORD belum diset}"
: "${KEY_ALIAS:?KEY_ALIAS belum diset}"
: "${KEY_PASSWORD:?KEY_PASSWORD belum diset}"
[ -f "$ROOTFS_TAR" ] || { echo "rootfs tar tidak ada: $ROOTFS_TAR" >&2; exit 1; }

mkdir -p "$WORK" "$DIST"

echo "== 1. Unduh APK upstream $UPSTREAM_TAG =="
APK="$WORK/$UPSTREAM_ASSET"
[ -f "$APK" ] || curl -fsSL -o "$APK" "https://github.com/OpenMinis/OpenMinis/releases/download/$UPSTREAM_TAG/$UPSTREAM_ASSET"
sha256sum "$APK"

echo "== 2. Repack: ganti asset rootfs + 3 file overlay =="
python3 - "$APK" "$ROOTFS_TAR" "$OVERLAY" "$WORK/unsigned.apk" <<'PY'
import pathlib, sys, zipfile
apk, rootfs_tar, overlay, out = sys.argv[1:5]
overlay = pathlib.Path(overlay)
targets = {
    "assets/default_mount/etc/profile.d/minis.sh": overlay / "etc/profile.d/minis.sh",
    "assets/default_mount/usr/local/bin/minis-mcp-cli": overlay / "usr/local/bin/minis-mcp-cli",
    "assets/default_mount/usr/local/lib/minis-mcp-cli/utils/deps.py": overlay / "usr/local/lib/minis-mcp-cli/utils/deps.py",
}
zin = zipfile.ZipFile(apk)
names = set(zin.namelist())
assert "assets/alpine-minirootfs.tar" in names, "asset rootfs upstream tidak ditemukan"
for arc in targets:
    assert arc in names, f"overlay upstream tidak ditemukan: {arc}"
zout = zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED, compresslevel=9)
replaced = []
for item in zin.infolist():
    data = zin.read(item.filename)
    if item.filename == "assets/alpine-minirootfs.tar":
        data = pathlib.Path(rootfs_tar).read_bytes(); replaced.append(item.filename)
    elif item.filename in targets:
        data = targets[item.filename].read_bytes(); replaced.append(item.filename)
    zi = zipfile.ZipInfo(item.filename, date_time=item.date_time)
    zi.compress_type = item.compress_type
    zi.external_attr = item.external_attr
    zi.create_system = item.create_system
    zout.writestr(zi, data)
zout.close(); zin.close()
print("diganti:", replaced)
PY

echo "== 3. zipalign + tanda tangan =="
BT="$(ls -d "$ANDROID_HOME"/build-tools/*/ 2>/dev/null | sort -V | tail -1)"
[ -n "$BT" ] || { echo "Android build-tools tidak ditemukan (ANDROID_HOME=$ANDROID_HOME)" >&2; exit 1; }
"$BT/zipalign" -f -p 4 "$WORK/unsigned.apk" "$WORK/aligned.apk"
"$BT/zipalign" -c -p 4 "$WORK/aligned.apk" && echo "zipalign OK"
"$BT/apksigner" sign --ks "$KEYSTORE" --ks-key-alias "$KEY_ALIAS" \
  --ks-pass "pass:$KEYSTORE_PASSWORD" --key-pass "pass:$KEY_PASSWORD" \
  --v1-signing-enabled false --v2-signing-enabled true --v3-signing-enabled true \
  --out "$OUT" "$WORK/aligned.apk"

echo "== 4. Verifikasi =="
"$BT/apksigner" verify --verbose --print-certs "$OUT"
"$BT/aapt2" dump badging "$OUT" | head -3
python3 - "$OUT" <<'PY'
import io, sys, tarfile, zipfile
z = zipfile.ZipFile(sys.argv[1])
assert z.testzip() is None, "zip rusak"
data = z.read("assets/alpine-minirootfs.tar")
t = tarfile.open(fileobj=io.BytesIO(data))
names = t.getnames()
for want in ["./etc/os-release", "./usr/local/bin/apk", "./usr/bin/busybox", "./usr/bin/apt-get"]:
    assert want in names, f"kurang di rootfs: {want}"
print("rootfs di APK:", len(data), "byte;", len(names), "entri tar")
print(t.extractfile("./etc/os-release").read().decode().splitlines()[:2])
PY
cd "$DIST" && sha256sum "$(basename "$OUT")" | tee "$(basename "$OUT").sha256"
ls -lh "$OUT"
echo "SELESAI: $OUT"
