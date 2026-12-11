#!/usr/bin/env bash
# build-rootfs.sh — bangun rootfs Ubuntu 26.04 LTS arm64 untuk sandbox Minis (Android/PRoot).
#
# Menggantikan Alpine minirootfs: Ubuntu Base resmi + paket sandbox setara
# (bash, Python 3.14 bawaan Resolute, git, curl, jq, openssh-client,
# busybox-static, dll), Node.js v26 LTS dari tarball resmi nodejs.org
# (repo Ubuntu masih Node 22), shim `apk` -> apt untuk perintah lama, lalu
# dikemas sebagai tar ustar (parser tar di aplikasi hanya mendukung ustar).
#
# Output: build/ubuntu-rootfs/rootfs.tar
# Butuh di host: curl, tar, xz, proot, qemu-aarch64-static.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
WORK="$ROOT/build/ubuntu-rootfs"
ROOTFS="$WORK/rootfs"
UBUNTU_VERSION="26.04.1"
UBUNTU_CODENAME="resolute"
BASE_URL="https://cdimage.ubuntu.com/ubuntu-base/releases/26.04/release"
BASE_FILE="ubuntu-base-${UBUNTU_VERSION}-base-arm64.tar.gz"
# Node.js v26 LTS (repo Ubuntu 26.04 masih Node 22). Tarball resmi arm64,
# hash dipin agar build reprodusibel dan terverifikasi.
NODE_VERSION="v26.15.0"
NODE_FILE="node-${NODE_VERSION}-linux-arm64.tar.xz"
NODE_SHA256="9e5b85bcf94d014fa1790a3215f9d72974ad5832fa9f9b9459fa01d415fd30af"

mkdir -p "$WORK"
cd "$WORK"

echo "== 1. Unduh + verifikasi Ubuntu Base $UBUNTU_VERSION arm64 =="
[ -f SHA256SUMS ] || curl -fsSL -o SHA256SUMS "$BASE_URL/SHA256SUMS"
[ -f "$BASE_FILE" ] || curl -fsSL -o "$BASE_FILE" "$BASE_URL/$BASE_FILE"
sha256sum -c SHA256SUMS --ignore-missing

echo "== 2. Ekstrak rootfs =="
rm -rf "$ROOTFS"; mkdir -p "$ROOTFS"
tar --no-same-owner -xzf "$BASE_FILE" -C "$ROOTFS"

echo "== 3. Siapkan rootfs untuk apt di bawah proot+qemu =="
cp /etc/resolv.conf "$ROOTFS/etc/resolv.conf" || true
printf '#!/bin/sh\nexit 101\n' > "$ROOTFS/usr/sbin/policy-rc.d"; chmod 755 "$ROOTFS/usr/sbin/policy-rc.d"
printf '[global]\nbreak-system-packages = true\n' > "$ROOTFS/etc/pip.conf"
mkdir -p "$ROOTFS/etc/dpkg/dpkg.cfg.d" "$ROOTFS/etc/apt/apt.conf.d" "$ROOTFS/etc/apt/sources.list.d"
cat > "$ROOTFS/etc/dpkg/dpkg.cfg.d/01_nodoc" <<'EOF'
path-exclude=/usr/share/man/*
path-exclude=/usr/share/info/*
path-exclude=/usr/share/doc/*/README*
path-exclude=/usr/share/doc/*/changelog*
path-exclude=/usr/share/locale/*
path-include=/usr/share/locale/en*
path-include=/usr/share/locale/id*
EOF
cat > "$ROOTFS/etc/apt/apt.conf.d/99sandbox-languages" <<'EOF'
Acquire::Languages "none";
APT::Sandbox::User "root";
EOF
# Build-time saja: lewati fsync dpkg agar instalasi di bawah proot+qemu jauh
# lebih cepat. Dihapus lagi sebelum rootfs dikemas (langkah 7).
printf 'force-unsafe-io\n' > "$ROOTFS/etc/dpkg/dpkg.cfg.d/02_unsafe_io"
# Build-time saja: lewati trigger dpkg. Trigger py3compile runtuh di bawah
# proot+qemu pada runner (exit 100 saat setup paket python3-*), padahal
# hasil .pyc-nya dibuang lagi saat slimming. Trigger yang benar-benar
# dibutuhkan (ldconfig, ca-certificates) dijalankan manual sesudah
# instalasi; trigger lain tetap pending dan akan diproses apt di
# perangkat. File ini dihapus sebelum rootfs dikemas (langkah 7).
printf 'DPkg::options { "--no-triggers"; };\n' > "$ROOTFS/etc/apt/apt.conf.d/99-no-triggers"
cat > "$ROOTFS/etc/apt/sources.list.d/ubuntu.sources" <<EOF
Types: deb
URIs: http://ports.ubuntu.com/ubuntu-ports/
Suites: $UBUNTU_CODENAME $UBUNTU_CODENAME-updates $UBUNTU_CODENAME-security
Components: main universe restricted multiverse
Signed-By: /usr/share/keyrings/ubuntu-archive-keyring.gpg
EOF
rm -f "$ROOTFS/etc/apt/sources.list"

# Ubuntu 26.04 memakai coreutils Rust (uutils) sebagai /usr/bin/chmod dkk.
# Di bawah proot+qemu, statx uutils gagal (ENOENT) untuk file yang baru
# dibuat, sehingga postinst ca-certificates (chmod *.crt.new) dan python3
# (mkdir /etc/python3) runtuh. Base juga membawa GNU coreutils (gnu*),
# jadi arahkan symlink ke versi GNU sebelum instalasi paket.
for f in "$ROOTFS"/usr/bin/gnu*; do
  n="$(basename "$f")"; t="${n#gnu}"
  [ -n "$t" ] && ln -sf "$n" "$ROOTFS/usr/bin/$t"
done

run_guest() {
  # TMPDIR=/dev/shm: apt 3.2 (Ubuntu 26.04) menyalin keyring Signed-By ke
  # file sementara di $TMPDIR lalu gpgv membacanya; di /tmp tamu, statx
  # proot+qemu gagal (add_keyblock_resource) sehingga verifikasi tanda
  # tangan runtuh. /dev/shm (tmpfs host) tidak terkena quirk itu.
  proot -0 -q /usr/bin/qemu-aarch64-static -r "$ROOTFS" -b /dev -b /proc -b /sys -w /root \
    /bin/bash -lc "export TMPDIR=/dev/shm; $1"
}

echo "== 4. apt update + pasang paket sandbox =="
export DEBIAN_FRONTEND=noninteractive LANG=C.UTF-8
run_guest 'apt-get update'
# Instalasi bisa gagal sesaat di bawah proot+qemu (quirk statx membuat
# py3compile/postinst sesekali runtuh dengan exit 100). apt/dpkg dapat
# dilanjutkan, jadi ulangi sampai 3 kali dengan dpkg --configure -a di
# antara percobaan.
PKGS='bash gnu-coreutils curl git jq openssh-client python3 python3-pip python3-venv ca-certificates tzdata procps file unzip zip xz-utils busybox-static less python3-httpx iproute2 iputils-ping libstdc++6 libatomic1'
attempt=1
until run_guest "apt-get install -y --no-install-recommends $PKGS"; do
  attempt=$((attempt+1))
  if [ "$attempt" -gt 3 ]; then
    echo "apt install gagal setelah 3 percobaan"
    exit 1
  fi
  echo "apt install gagal, percobaan ke-$attempt..."
  run_guest 'dpkg --configure -a --no-triggers || true'
done
# Trigger yang dilewati di atas: jalankan manual yang dibutuhkan rootfs.
run_guest 'ldconfig; update-ca-certificates'

echo "== 4b. Pasang Node.js $NODE_VERSION LTS (tarball resmi) =="
[ -f "$NODE_FILE" ] || curl -fsSL -o "$NODE_FILE" "https://nodejs.org/dist/$NODE_VERSION/$NODE_FILE"
echo "$NODE_SHA256  $NODE_FILE" | sha256sum -c -
tar --no-same-owner -xJf "$NODE_FILE" -C "$ROOTFS/usr/local" --strip-components=1
for b in node npm npx; do ln -sf "/usr/local/bin/$b" "$ROOTFS/usr/bin/$b"; done
# Binary node dari tarball tidak di-strip; strip bila cross-strip tersedia
# agar rootfs/APK tidak membengkak oleh info debug.
if command -v aarch64-linux-gnu-strip >/dev/null 2>&1; then
  aarch64-linux-gnu-strip "$ROOTFS/usr/local/bin/node" || true
fi

echo "== 5. Struktur sandbox + shim apk->apt =="
mkdir -p "$ROOTFS/etc/apk" "$ROOTFS/usr/local/bin" "$ROOTFS/var/minis"
printf '# Placeholder: sandbox Ubuntu memakai apt (/etc/apt/sources.list.d/ubuntu.sources).\n' > "$ROOTFS/etc/apk/repositories"
cat > "$ROOTFS/usr/local/bin/apk" <<'SHIM'
#!/bin/sh
# apk — shim kompatibilitas Alpine -> apt untuk sandbox Ubuntu Minis.
export DEBIAN_FRONTEND=noninteractive
map_pkg() {
  case "$1" in
    py3-pip) echo "python3-pip" ;;
    py3-*) echo "python3-${1#py3-}" ;;
    build-base) echo "build-essential" ;;
    musl-dev) echo "libc6-dev" ;;
    linux-headers) echo "linux-libc-dev" ;;
    openssh) echo "openssh-client" ;;
    *) echo "$1" ;;
  esac
}
cmd="$1"; [ $# -gt 0 ] && shift
case "$cmd" in
  add)
    pkgs=""
    for a in "$@"; do case "$a" in -*) ;; *) pkgs="$pkgs $(map_pkg "$a")" ;; esac; done
    [ -z "$pkgs" ] && { echo "apk(shim): tidak ada paket" >&2; exit 1; }
    apt-get update -qq || true
    # shellcheck disable=SC2086
    exec apt-get install -y --no-install-recommends $pkgs ;;
  update) exec apt-get update ;;
  upgrade) apt-get update -qq || true; exec apt-get upgrade -y ;;
  del|remove)
    pkgs=""; for a in "$@"; do case "$a" in -*) ;; *) pkgs="$pkgs $(map_pkg "$a")" ;; esac; done
    # shellcheck disable=SC2086
    exec apt-get remove -y $pkgs ;;
  search) exec apt-cache search "$@" ;;
  info) if [ $# -eq 0 ]; then exec dpkg -l; fi; exec apt-cache show "$@" ;;
  --version|version) echo "apk shim (apt backend) 1.0 — sandbox Ubuntu Minis" ;;
  *) echo "apk(shim): subcommand '$cmd' tidak didukung; gunakan apt/apt-get langsung." >&2; exit 1 ;;
esac
SHIM
chmod 755 "$ROOTFS/usr/local/bin/apk"
[ -e "$ROOTFS/usr/bin/ash" ] || ln -s busybox "$ROOTFS/usr/bin/ash"
echo "minis" > "$ROOTFS/etc/hostname"
printf 'nameserver 1.1.1.1\nnameserver 8.8.8.8\n' > "$ROOTFS/etc/resolv.conf"
ln -sf /usr/share/zoneinfo/Asia/Jakarta "$ROOTFS/etc/localtime"
echo "Asia/Jakarta" > "$ROOTFS/etc/timezone"
: > "$ROOTFS/etc/machine-id" 2>/dev/null || true
if ! grep -q 'MinisApp shell configuration (Ubuntu fork)' "$ROOTFS/etc/bash.bashrc" 2>/dev/null; then
  cat >> "$ROOTFS/etc/bash.bashrc" <<'EOF'

# MinisApp shell configuration (Ubuntu fork)
export PS1='\u@minis:\\w\$ '
export HISTFILE="$HOME/.bash_history"
export HISTSIZE=1000
export PAGER=less
export BROWSER=/usr/local/bin/minis-open
export UV_LINK_MODE=symlink
EOF
fi
if ! grep -q "PS1='\\\\u@minis" "$ROOTFS/root/.bashrc" 2>/dev/null; then
  cat >> "$ROOTFS/root/.bashrc" <<'EOF'

# MinisApp shell configuration (Ubuntu fork)
export PS1='\u@minis:\\w\$ '
export BROWSER=/usr/local/bin/minis-open
export UV_LINK_MODE=symlink
EOF
fi

echo "== 6. Uji cepat rootfs =="
# npm dipanggil lewat path eksplisit: resolusi symlink modul Node terkena
# quirk statx proot+qemu di harness build (di perangkat asli npm normal).
run_guest 'head -3 /etc/os-release; uname -m; python3 --version; node --version; node /usr/local/lib/node_modules/npm/bin/npm-cli.js --version; git --version; jq --version; apk --version; busybox echo BUSYBOX_OK; python3 -c "import httpx; print(httpx.__version__)"'
run_guest 'python3 --version | grep -q "Python 3.14" && echo PYTHON_314_OK'
run_guest 'node --version | grep -q "^v26\." && echo NODE_26_OK'
qemu-aarch64-static -L "$ROOTFS" "$ROOTFS/usr/local/bin/node" "$ROOTFS/usr/local/lib/node_modules/npm/bin/npm-cli.js" --version

echo "== 7. Slimming + kemas tar ustar =="
run_guest 'apt-get clean; rm -rf /var/lib/apt/lists/* /var/cache/apt/*.bin /root/.cache; find / -name __pycache__ -type d -prune -exec rm -rf {} + 2>/dev/null; true'
rm -f "$ROOTFS/etc/dpkg/dpkg.cfg.d/02_unsafe_io"
rm -f "$ROOTFS/etc/apt/apt.conf.d/99-no-triggers"
rm -rf "$ROOTFS/var/minis"
rm -f "$ROOTFS/usr/bin/qemu-aarch64-static"
# uutils multicall: 115 hardlink ke satu binary 10MB; --hard-dereference di
# bawah akan menggandakannya jadi >1GB di tar. Simpan satu salinan nyata
# bernama "coreutils", sisanya jadi symlink (dispatch via argv0 tetap jalan).
CU="$ROOTFS/usr/lib/cargo/bin/coreutils"
if [ -d "$CU" ]; then
  # -print -quit, bukan | head -1: dengan pipefail, head yang menutup pipa
  # lebih dulu membuat find mati Broken pipe dan set -e menggagalkan build.
  first="$(find "$CU" -type f -links +1 -print -quit)"
  if [ -n "$first" ]; then
    mv "$first" "$CU/coreutils"
    for f in "$CU"/*; do
      [ "$f" = "$CU/coreutils" ] && continue
      [ -f "$f" ] && ln -sf coreutils "$f"
    done
    ln -sf ../lib/cargo/bin/coreutils/coreutils "$ROOTFS/usr/bin/coreutils"
  fi
fi
# Parser tar di aplikasi hanya mendukung ustar; hardlink diekstrak tanpa bit
# executable, jadi dereference hardlink. Periksa path terpanjang dulu.
(cd "$ROOTFS" && find . -printf '%p\n' | awk '{print length, $0}' | sort -rn | awk 'NR<=3') || true
tar --format=ustar --hard-dereference --numeric-owner --owner=0 --group=0 -cf "$WORK/rootfs.tar" -C "$ROOTFS" .
ls -lh "$WORK/rootfs.tar"
tar -tf "$WORK/rootfs.tar" | grep -E '^\./etc/os-release$|^\./usr/local/bin/apk$|^\./usr/bin/busybox$|^\./usr/bin/apt-get$|^\./usr/local/bin/node$|^\./usr/bin/python3.14$'
echo "SELESAI: $WORK/rootfs.tar"
