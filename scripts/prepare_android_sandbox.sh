#!/usr/bin/env bash
#
# Prepare Android sandbox assets in src/android/app/src/main/assets/:
#   1. Build the Ubuntu 26.04 LTS arm64 rootfs (fork ini mengganti Alpine)
#   2. Check that the PRoot binary is present
#
# The PRoot binary (assets/proot-aarch64) is produced by deps/build_proot.sh,
# which must run first.
#
# Nama asset dipertahankan `alpine-minirootfs.tar.gz` untuk kompatibilitas
# runtime saat ini (RootfsManager mencari nama itu); isinya rootfs Ubuntu
# hasil scripts/ubuntu/build-rootfs.sh. Lihat docs/ubuntu-fork.md.
#
# Usage: ./deps/build_proot.sh && ./scripts/prepare_android_sandbox.sh
#

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
ASSETS_DIR="$PROJECT_ROOT/src/android/app/src/main/assets"

mkdir -p "$ASSETS_DIR"

ROOTFS_FILE="$ASSETS_DIR/alpine-minirootfs.tar.gz"
PROOT_FILE="$ASSETS_DIR/proot-aarch64"

# --- Ubuntu rootfs ---
if [ -f "$ROOTFS_FILE" ]; then
    echo "✓ Ubuntu rootfs already exists: $ROOTFS_FILE"
else
    echo "Building Ubuntu 26.04 LTS arm64 rootfs..."
    bash "$PROJECT_ROOT/scripts/ubuntu/build-rootfs.sh"
    gzip -c "$PROJECT_ROOT/build/ubuntu-rootfs/rootfs.tar" > "$ROOTFS_FILE"
    echo "✓ Built: $ROOTFS_FILE ($(du -h "$ROOTFS_FILE" | cut -f1))"
fi

# --- PRoot binary ---
if [ -f "$PROOT_FILE" ]; then
    echo "✓ PRoot binary present: $PROOT_FILE"
else
    echo "Error: $PROOT_FILE is missing." >&2
    echo "       It is built from source by ./deps/build_proot.sh — run that first," >&2
    echo "       then rerun this script." >&2
    exit 1
fi

echo ""
echo "Assets ready in: $ASSETS_DIR"
ls -lh "$ASSETS_DIR"
