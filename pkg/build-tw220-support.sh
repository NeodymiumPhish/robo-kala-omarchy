#!/usr/bin/env bash
# Package TW220 hardware configs, Omarchy tunings, systemd services, and UKI/MOK hooks
# into tw220-support-*.pkg.tar.zst (Architecture: any).
# Usage: pkg/build-tw220-support.sh <out-repo-dir>
# Env overrides: TW220_SUPPORT_PKGVER, TW220_SUPPORT_PKGREL, PACKAGER, GPG_KEY
set -euo pipefail

OUT_DIR=${1:?usage: $0 <out-repo-dir>}
HERE=$(cd "$(dirname "$0")" && pwd)
REPO_ROOT=$(cd "$HERE/.." && pwd)

# shellcheck disable=SC1091
source "$REPO_ROOT/kernel/VERSION"

PKGVER=${TW220_SUPPORT_PKGVER:?TW220_SUPPORT_PKGVER unset}
PKGREL=${TW220_SUPPORT_PKGREL:-1}
PACKAGER=${PACKAGER:-"TW220 Omarchy Maintainer <tw220@localhost>"}
GPG_KEY=${GPG_KEY:-}

STAGE=$(mktemp -d)
trap 'rm -rf "$STAGE"' EXIT

copy_tree() {
	local src=$1
	[ -d "$src" ] || return 0
	cp -r --no-preserve=mode,ownership "$src/." "$STAGE/"
}

copy_tree "$REPO_ROOT/rootfs/overlay"
copy_tree "$REPO_ROOT/rootfs/omarchy-overlay"

# Include migration script so existing or future users have it on PATH
if [ -f "$REPO_ROOT/scripts/tw220-migrate-to-repo.sh" ]; then
	install -Dm755 "$REPO_ROOT/scripts/tw220-migrate-to-repo.sh" "$STAGE/usr/local/bin/tw220-migrate-to-repo"
fi

# Strip CRLF on text configs/scripts copied from Windows worktrees
find "$STAGE" -type f -exec sed -i 's/\r$//' {} +

# Convert /usr/local/bin -> /usr/bin, /etc/pacman.d/hooks -> /usr/share/libalpm/hooks,
# and /etc/systemd/{system,user} -> /usr/lib/systemd/{system,user} for clean Arch packaging
# (while keeping rootfs/overlay intact for non-Omarchy openSUSE/Arch image builds).
if [ -d "$STAGE/usr/local/bin" ]; then
	mkdir -p "$STAGE/usr/bin"
	mv "$STAGE"/usr/local/bin/* "$STAGE/usr/bin/"
	rmdir "$STAGE/usr/local/bin" 2>/dev/null || true
fi
if [ -d "$STAGE/usr/local/share/tw220" ]; then
	mkdir -p "$STAGE/usr/share/tw220"
	cp -a "$STAGE/usr/local/share/tw220/." "$STAGE/usr/share/tw220/"
	rm -rf "$STAGE/usr/local/share/tw220"
	rmdir "$STAGE/usr/local/share" "$STAGE/usr/local" 2>/dev/null || true
fi
if [ -d "$STAGE/etc/pacman.d/hooks" ]; then
	mkdir -p "$STAGE/usr/share/libalpm/hooks"
	mv "$STAGE"/etc/pacman.d/hooks/*.hook "$STAGE/usr/share/libalpm/hooks/"
	rmdir "$STAGE/etc/pacman.d/hooks" "$STAGE/etc/pacman.d" 2>/dev/null || true
fi
if [ -d "$STAGE/etc/systemd/system" ]; then
	mkdir -p "$STAGE/usr/lib/systemd/system"
	cp -a "$STAGE/etc/systemd/system/." "$STAGE/usr/lib/systemd/system/"
	rm -rf "$STAGE/etc/systemd/system"
fi
if [ -d "$STAGE/etc/systemd/user" ]; then
	mkdir -p "$STAGE/usr/lib/systemd/user"
	cp -a "$STAGE/etc/systemd/user/." "$STAGE/usr/lib/systemd/user/"
	rm -rf "$STAGE/etc/systemd/user"
fi

# Point packaged systemd units and hooks at packaged /usr paths
find "$STAGE/usr/lib/systemd" "$STAGE/usr/share/libalpm/hooks" "$STAGE/usr/bin" -type f -exec sed -i \
	-e 's|/usr/local/bin/tw220-|/usr/bin/tw220-|g' \
	-e 's|/usr/local/bin/hexagonrpcd|/usr/bin/hexagonrpcd|g' \
	-e 's|/usr/local/libexec/iio-sensor-proxy|/usr/lib/tw220/iio-sensor-proxy|g' \
	{} +

# Ship the slim TW220 mkinitcpio config as part of tw220-support
mkdir -p "$STAGE/etc/mkinitcpio.conf.d"
cat > "$STAGE/etc/mkinitcpio.conf.d/90-tw220.conf" <<'EOF'
MODULES=(phy_qcom_snps_femto_v2 phy_qcom_qmp_combo phy_qcom_qmp_usb phy_qcom_qmp_pcie
	onboard_usb_dev typec gpio_sbu_mux
	qrtr qrtr_smd qcom_glink_smem qcom_pdr_msg pdr_interface qcom_pd_mapper
	qcom_sysmon qcom_q6v5_pas pmic_glink pmic_glink_altmode ucsi_glink typec_ucsi
	qcom_battmgr nvme pwrseq_qcom_wcn pci_pwrctrl_pwrseq)
# USB-C / VBUS / battery need ADSP; keep qccdsp8280.mbn and qcslpi8280.mbn out of initramfs.
FILES=(/usr/lib/firmware/qcom/sc8280xp/Ntmer/tw220/qcadsp8280.mbn
	/usr/lib/firmware/qcom/sc8280xp/Ntmer/tw220/adspr.jsn
	/usr/lib/firmware/qcom/sc8280xp/Ntmer/tw220/adspua.jsn
	/usr/lib/firmware/qcom/sc8280xp/Ntmer/tw220/battmgr.jsn)
HOOKS=(base udev modconf keyboard block filesystems fsck)
COMPRESSION="zstd"
EOF

# Normalize permissions
find "$STAGE" -type d -exec chmod 755 {} +
find "$STAGE" -type f -exec chmod 644 {} +
chmod 755 "$STAGE"/usr/bin/*
if [ -d "$STAGE/usr/lib/systemd/system-sleep" ]; then
	chmod 755 "$STAGE"/usr/lib/systemd/system-sleep/*
fi

INSTALL_SCRIPT="$STAGE/../tw220-support.install"
cat > "$INSTALL_SCRIPT" <<'EOF'
post_install() {
  rm -f /usr/local/lib/systemd/system/hexagonrpcd-*.service
  if [ -x /usr/bin/tw220-apply-monitor-scales ]; then
    /usr/bin/tw220-apply-monitor-scales || true
  fi
  systemctl enable \
    tw220-cdsp.service tw220-slpi.service \
    hexagonrpcd-sdsp.service tw220-ir-camera.service \
    iio-sensor-proxy.service >/dev/null 2>&1 || true
}

post_upgrade() {
  rm -f /usr/local/lib/systemd/system/hexagonrpcd-*.service
  if [ -x /usr/bin/tw220-apply-monitor-scales ]; then
    /usr/bin/tw220-apply-monitor-scales || true
  fi
  if [ -d /run/systemd/system ]; then
    systemctl daemon-reload >/dev/null 2>&1 || true
  fi
}
EOF

gpg_args=()
[ -n "$GPG_KEY" ] && gpg_args+=(--gpg-key "$GPG_KEY")

python3 "$HERE/make-arch-pkg.py" \
	--root "$STAGE" \
	--out-dir "$OUT_DIR" \
	--pkgname tw220-support \
	--pkgbase tw220-support \
	--pkgver "$PKGVER" \
	--pkgrel "$PKGREL" \
	--pkgdesc "Hardware configs, audio/camera tunings, systemd units, and MOK UKI hooks for Ntmer TW220" \
	--url "https://github.com/${TW220_REPO_OWNER}/${TW220_REPO_NAME}" \
	--arch any \
	--packager "$PACKAGER" \
	--license MIT \
	--depend bash \
	--depend mkinitcpio \
	--depend systemd-ukify \
	--depend sbsigntools \
	--depend mokutil \
	--depend v4l-utils \
	--depend alsa-ucm-conf \
	--depend lsp-plugins-lv2 \
	--depend wireplumber \
	--depend libcamera \
	--depend libcamera-ipa \
	--depend gst-plugin-libcamera \
	--depend gst-plugins-good \
	--depend python-gobject \
	--depend ydotool \
	--depend zram-generator \
	--optdepend "linux-tw220: custom TW220 kernel + DTB + v4l2loopback" \
	--optdepend "tw220-sensors: SSC accelerometer/auto-rotate daemon stack" \
	--optdepend "wvkbd-mobintl: on-screen keyboard for omarchy-tablet" \
	--optdepend "omaface-tw220: IR face unlock patched for TW220 ov9234" \
	--backup etc/tw220/uki.conf \
	--backup etc/tw220/sleep.conf \
	--backup etc/omaface/config \
	--backup etc/mkinitcpio.conf.d/90-tw220.conf \
	--backup etc/wireplumber/wireplumber.conf.d/50-tw220-cameras.conf \
	--install "$INSTALL_SCRIPT" \
	"${gpg_args[@]}"
