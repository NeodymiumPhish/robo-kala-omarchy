#!/usr/bin/env bash
# Package a built TW220 kernel tree (<kernel-out-dir>) into linux-tw220-*.pkg.tar.zst.
# Usage: pkg/build-linux-tw220.sh <kernel-out-dir> <out-repo-dir>
# Env overrides:
#   KERNEL_PKGVER, KERNEL_PKGREL, PACKAGER, GPG_KEY
set -euo pipefail

KOUT=${1:?usage: $0 <kernel-out-dir> <out-repo-dir>}
OUT_DIR=${2:?usage: $0 <kernel-out-dir> <out-repo-dir>}
HERE=$(cd "$(dirname "$0")" && pwd)
REPO_ROOT=$(cd "$HERE/.." && pwd)

# shellcheck disable=SC1091
source "$REPO_ROOT/kernel/VERSION"

KVER=$(cat "$KOUT/kernelrelease")
[ -n "$KVER" ] || { echo "ERROR: missing $KOUT/kernelrelease" >&2; exit 1; }
[ -f "$KOUT/Image" ] || { echo "ERROR: missing $KOUT/Image" >&2; exit 1; }
[ -f "$KOUT/sc8280xp-ntmer-tw220.dtb" ] || { echo "ERROR: missing $KOUT/sc8280xp-ntmer-tw220.dtb" >&2; exit 1; }
[ -d "$KOUT/modules/lib/modules/$KVER" ] || { echo "ERROR: missing $KOUT/modules/lib/modules/$KVER" >&2; exit 1; }

PKGVER=${KERNEL_PKGVER:?KERNEL_PKGVER unset}
PKGREL=${KERNEL_PKGREL:-1}
PACKAGER=${PACKAGER:-"TW220 Omarchy Maintainer <tw220@localhost>"}
GPG_KEY=${GPG_KEY:-}

STAGE=$(mktemp -d)
trap 'rm -rf "$STAGE"' EXIT

MOD_DST="$STAGE/usr/lib/modules/$KVER"
mkdir -p "$STAGE/usr/lib/modules"
cp -a "$KOUT/modules/lib/modules/$KVER" "$MOD_DST"
rm -f "$MOD_DST/build" "$MOD_DST/source" "$MOD_DST/pkgbase"

# Install kernel Image as vmlinuz and TW220 DTB under the module tree.
# Note: pkgbase is intentionally omitted so stock 90-mkinitcpio-install.hook and
# 91-omarchy-initcpio-rebuild.hook stay no-ops; 95-tw220-uki.hook triggers on
# usr/lib/modules/*tw220*/vmlinuz instead. modules.builtin IS owned by this package,
# so omarchy-update-restart accurately detects real kernel upgrades.
install -Dm644 "$KOUT/Image" "$MOD_DST/vmlinuz"
install -Dm644 "$KOUT/sc8280xp-ntmer-tw220.dtb" "$MOD_DST/dtb/sc8280xp-ntmer-tw220.dtb"

INSTALL_SCRIPT="$STAGE/../linux-tw220.install"
cat > "$INSTALL_SCRIPT" <<EOF
post_install() {
  depmod "$KVER" || true
}

post_upgrade() {
  depmod "$KVER" || true
  if [ "\$(uname -r 2>/dev/null || true)" != "$KVER" ]; then
    echo "==> linux-tw220 upgraded to $KVER. Reboot to run the new kernel."
  fi
}

post_remove() {
  rm -rf "/usr/lib/modules/$KVER"
}
EOF

gpg_args=()
[ -n "$GPG_KEY" ] && gpg_args+=(--gpg-key "$GPG_KEY")

python3 "$HERE/make-arch-pkg.py" \
	--root "$STAGE" \
	--out-dir "$OUT_DIR" \
	--pkgname linux-tw220 \
	--pkgbase linux-tw220 \
	--pkgver "$PKGVER" \
	--pkgrel "$PKGREL" \
	--pkgdesc "Linux kernel (${KVER}) + DTB + v4l2loopback for Robo & Kala / Ntmer TW220 (SC8280XP)" \
	--url "https://github.com/${TW220_REPO_OWNER}/${TW220_REPO_NAME}" \
	--arch aarch64 \
	--packager "$PACKAGER" \
	--license GPL-2.0-only \
	--depend coreutils \
	--depend kmod \
	--depend initramfs \
	--optdepend "tw220-support: automatic slim initramfs, MOK-signed UKI rebuild, and hardware configs" \
	--optdepend "linux-firmware-qcom: Qualcomm SoC firmware" \
	--provides "V4L2LOOPBACK-MODULE" \
	--install "$INSTALL_SCRIPT" \
	"${gpg_args[@]}"
