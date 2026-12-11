# Fork Minis Ubuntu

Fork ini mengganti sandbox Alpine Linux di Minis (Android) dengan
**Ubuntu 26.04 LTS arm64** ("Resolute Raccoon"), dijalankan tetap lewat
PRoot yang sama. Di dalamnya: **Python 3.14** (bawaan Ubuntu 26.04) dan
**Node.js v26 LTS** (tarball resmi nodejs.org, karena repo Ubuntu 26.04
masih menyediakan Node 22).

Basis rilis: upstream **1.16-beta.10 (build 48)**, tag `0-beta-build48`.
Rilis `ubuntu-v1.0.0` memakai Ubuntu 24.04; mulai `ubuntu-v1.1.0` memakai
Ubuntu 26.04 LTS + Python 3.14 + Node v26.

## Kenapa bisa diganti

Di Minis Android, Alpine adalah root filesystem yang dibundel di APK
(`assets/alpine-minirootfs.tar`, Alpine 3.21.3) dan diekstrak ke direktori
aplikasi saat pertama jalan, lalu dijalankan dengan PRoot. Overlay sandbox
berada terpisah di `assets/default_mount/` (21 file) dan diterapkan aplikasi
setiap boot. PRoot sendiri tidak bergantung distro tamu.

Titik yang benar-benar Alpine-spesifik hanya sedikit:

- `default_mount/usr/local/bin/minis-mcp-cli` — fallback `apk add python3 py3-pip`
- `default_mount/usr/local/lib/minis-mcp-cli/utils/deps.py` — resolver `apk add ...`
- `default_mount/etc/profile.d/minis.sh` — setelan shell ash (`.ash_history`, `ENV=.ashrc`)
- Runtime: auto-instal `apk add bash` bila bash belum ada, shim `top` memakai
  `/bin/busybox`, penulisan `etc/apk/repositories` (fitur mirror), dan teks
  system prompt yang menyebut Alpine/apk/musl.

## Metode build (repack)

`scripts/ubuntu/build-rootfs.sh` membangun rootfs Ubuntu dari Ubuntu Base
resmi 26.04.1: paket sandbox setara (bash, coreutils, curl, git, jq,
openssh-client, python3.14/pip/venv, python3-httpx, busybox-static, procps,
less, iproute2, iputils-ping, dll), Node.js v26 LTS dari tarball resmi
nodejs.org (hash dipin di skrip, dipasang ke `/usr/local` dengan symlink di
`/usr/bin`), shim `apk` -> apt untuk perintah lama, `/etc/pip.conf`
break-system-packages, dan placeholder `etc/apk/repositories` agar penulis
mirror bawaan aplikasi tidak gagal. Symlink coreutils diarahkan ke GNU
coreutils (sudah ada di base sebagai `gnu*`): coreutils Rust bawaan Ubuntu
26.04 gagal men-stat file baru di bawah proot+qemu saat build, dan GNU
coreutils berperilaku identik di perangkat. Rootfs dikemas sebagai tar
**ustar** dengan hardlink di-dereference (parser tar aplikasi hanya
mendukung ustar).

`scripts/ubuntu/repack-apk.sh` mengambil APK resmi upstream, mengganti
asset rootfs (nama asset dipertahankan agar runtime tetap mengenalnya) dan
3 file overlay di atas dengan versi Ubuntu di `scripts/ubuntu/overlay/`,
lalu zipalign dan menandatangani dengan keystore fork.

Rootfs Ubuntu jauh lebih besar dari Alpine (sekitar 500 MB terekstrak,
APK sekitar 150 MB), jadi siapkan ruang bebas beberapa GB sebelum memasang.

Catatan repack: teks system prompt bawaan aplikasi masih menyebut
Alpine/apk. Perintah `apk add ...` tetap bekerja lewat shim, dan bash sudah
terpasang sehingga auto-instal bash tidak terpicu. Mengganti teks prompt
secara bersih butuh build dari source (lihat Roadmap).

## Pasang

APK fork ditandatangani kunci fork, berbeda dari kunci APK resmi. Android
menolak memasangnya menimpa instalasi resmi, jadi:

1. Backup data Minis resmi bila perlu (fitur backup aplikasi).
2. Uninstall Minis resmi.
3. Pasang `Minis-ubuntu-arm64.apk` dari Releases fork ini.
4. Buka aplikasi; ekstraksi rootfs pertama butuh waktu. Di shell, cek
   `cat /etc/os-release` harus menunjukkan Ubuntu 26.04, `python3 --version`
   menunjukkan 3.14, dan `node --version` menunjukkan v26.

Catatan upgrade dari rilis fork 24.04: APK ditandatangani kunci yang sama
sehingga bisa dipasang menimpa, tetapi rootfs Ubuntu 24.04 yang sudah
terekstrak di perangkat tidak otomatis diganti 26.04 (aplikasi hanya
mengekstrak rootfs bila belum ada). Untuk benar-benar pindah ke 26.04,
backup data, lalu hapus data aplikasi / uninstall dan pasang bersih.

Update fork berikutnya memakai kunci yang sama, jadi bisa dipasang menimpa
tanpa uninstall.

## Secrets (untuk CI)

Workflow `.github/workflows/ubuntu-apk.yml` butuh 4 Actions Secrets:

- `ANDROID_KEYSTORE_BASE64` — keystore JKS terenkode base64
- `ANDROID_KEYSTORE_PASSWORD`
- `ANDROID_KEY_ALIAS`
- `ANDROID_KEY_PASSWORD`

Keystore tidak pernah disimpan di repo.

## Build lokal

```bash
sudo apt-get install -y proot qemu-user-static xz-utils binutils-aarch64-linux-gnu
bash scripts/ubuntu/build-rootfs.sh
KEYSTORE=... KEYSTORE_PASSWORD=... KEY_ALIAS=... KEY_PASSWORD=... \
  bash scripts/ubuntu/repack-apk.sh
```

`scripts/prepare_android_sandbox.sh` di fork ini juga sudah diarahkan ke
rootfs Ubuntu (menghasilkan `assets/alpine-minirootfs.tar.gz` berisi Ubuntu,
nama asset kompatibilitas untuk runtime saat ini), dan 3 file overlay di
`src/android/app/src/main/assets/default_mount/` sudah versi Ubuntu, jadi
build Gradle dari source menghasilkan sandbox Ubuntu yang sama.

## Roadmap build source penuh

- Ganti nama asset/direktori rootfs dari `alpine-*` menjadi `ubuntu-*`
  (RootfsManager) agar ekstraksi ulang terpicu bersih.
- Perbarui teks system prompt dan layar Rootfs/Mirror dari Alpine/apk/musl
  menjadi Ubuntu/apt/glibc (PRootKernel, AgentTools, RootfsManagementScreen,
  MirrorSettingsScreen).
- Hapus auto-instal `apk add bash` (bash sudah bawaan rootfs).
- Build Gradle penuh di CI (JDK 17, SDK 36, NDK r28+, proot + rclone).
