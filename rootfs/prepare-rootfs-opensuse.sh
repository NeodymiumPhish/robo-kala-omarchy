#!/usr/bin/env bash
# Build an openSUSE Tumbleweed (KDE Plasma) root filesystem for the TW220 on an
# x86_64 host (WSL2 with qemu-user-static + binfmt). Run as root.
#
# Usage: rootfs/prepare-rootfs-opensuse.sh <rootfs-dir> <kernel-out-dir> [ssh-pubkey]
#   <kernel-out-dir> = out/ from kernel/build.sh (modules/, kernelrelease)
# Env:
#   TARBALL       openSUSE ARM KDE rootfs (download + sha256 check: see BRINGUP.md)
#   TW220_USER    login name (default tw220)
#   PWHASH_FILE   file holding a crypt(3) hash for TW220_USER (openssl passwd -6);
#                 without it the account has no password (SSH key login only)
#
# Produces <rootfs-dir>/boot/initramfs-<kver>.img for boot/make-uki.sh.
# openSUSE's own kernel is removed and locked: it has no TW220 support, and
# under Secure Boot only our MOK-signed UKI (kernel + TW220 DTB) can boot.
set -euo pipefail

ROOTFS=${1:?rootfs dir}
KOUT=${2:?kernel out dir}
detect_build_user() {
	if [ -n "${SUDO_USER:-}" ] && [ "$SUDO_USER" != "root" ]; then
		printf '%s\n' "$SUDO_USER"
		return
	fi
	local u
	u=$(awk -F: '$3 >= 1000 && $3 < 65534 && $7 !~ /(nologin|false)$/ {print $1; exit}' /etc/passwd)
	printf '%s\n' "${u:-root}"
}
BUILD_USER=${BUILD_USER:-$(detect_build_user)}
BUILD_HOME=$(getent passwd "$BUILD_USER" | cut -d: -f6 || true)
BUILD_HOME=${BUILD_HOME:-/home/$BUILD_USER}
RK=${RK:-$BUILD_HOME/rk}
PUBKEY=${3:-}
TARBALL=${TARBALL:-$RK/dl/opensuse/openSUSE-Tumbleweed-ARM-KDE.aarch64-rootfs.aarch64.tar.xz}
TW220_USER=${TW220_USER:-tw220}
PWHASH_FILE=${PWHASH_FILE:-}
HERE=$(cd "$(dirname "$0")" && pwd)
KVER=$(cat "$KOUT/kernelrelease" 2>/dev/null || true)

[ "$(id -u)" = 0 ] || { echo "run as root"; exit 1; }

# 1. Unpack openSUSE (once)
if ! grep -qs 'ID="opensuse-tumbleweed"' "$ROOTFS/usr/lib/os-release"; then
	[ -f "$TARBALL" ] || { echo "missing bootstrap tarball: $TARBALL (see BRINGUP.md)" >&2; exit 1; }
	mkdir -p "$ROOTFS"
	tar -xpf "$TARBALL" --numeric-owner --xattrs --xattrs-include='*' -C "$ROOTFS"
fi

# 2. Our kernel modules
if [ -n "$KVER" ] && [ -d "$KOUT/modules/lib/modules/$KVER" ]; then
	rm -rf "$ROOTFS/usr/lib/modules/$KVER"
	cp -a "$KOUT/modules/lib/modules/$KVER" "$ROOTFS/usr/lib/modules/"
	rm -f "$ROOTFS/usr/lib/modules/$KVER/build" "$ROOTFS/usr/lib/modules/$KVER/source"
else
	echo "note: no kernel modules yet; skipping modules + initramfs"
	KVER=
fi

# 3. Packages, inside an emulated chroot (arch-chroot handles the mounts and resolv.conf)
if ! mountpoint -q "$ROOTFS"; then
	mount --bind "$ROOTFS" "$ROOTFS"
	trap 'umount -R "$ROOTFS" 2>/dev/null || true' EXIT
fi
# The image ships no /etc/resolv.conf (NetworkManager creates it at runtime),
# and arch-chroot only binds the host's over an existing one. Use a temporary
# copy for the build and take it out again at the end.
if [ ! -e "$ROOTFS/etc/resolv.conf" ] && [ ! -L "$ROOTFS/etc/resolv.conf" ]; then
	cp -L /etc/resolv.conf "$ROOTFS/etc/resolv.conf"
	# marker so a failed run's copy is still recognised and removed next time
	echo "# tw220-build temporary" >> "$ROOTFS/etc/resolv.conf"
fi
trap 'grep -qs "tw220-build temporary" "$ROOTFS/etc/resolv.conf" && rm -f "$ROOTFS/etc/resolv.conf"; umount -R "$ROOTFS" 2>/dev/null || true' EXIT

arch-chroot "$ROOTFS" /bin/bash -euo pipefail <<'CHROOT'
export ZYPP_LOCK_TIMEOUT=60
# Our kernel replaces openSUSE's; keep zypper from ever reinstalling it.
for k in kernel-default kernel-default-base kernel-default-extra kernel-default-optional; do
	rpm -q "$k" >/dev/null 2>&1 && rpm -e --nodeps "$k"
	zypper -n -q al "$k" >/dev/null
done
# The image's first-boot wizards would block the console and SSH bring-up.
for p in jeos-firstboot yast2-firstboot; do
	rpm -q "$p" >/dev/null 2>&1 && zypper -n -q rm -u "$p" || true
done
zypper -n -q ref
zypper -n -q in --no-recommends \
	openssh-server NetworkManager sudo sudo-policy-wheel-auth-self \
	dracut kernel-firmware-qcom kernel-firmware-ath11k wireless-regdb
# Nice to have: names differ between snapshots, so one at a time.
for p in kernel-firmware-bluetooth kernel-firmware-realtek qrtr maliit-keyboard \
	iio-sensor-proxy usbutils pciutils i2c-tools evtest libgpiod-utils dtc \
	alsa-utils brightnessctl vim less mokutil zram-generator; do
	zypper -n -q in --no-recommends "$p" >/dev/null 2>&1 || echo "optional package not installed: $p"
done
systemctl enable sshd NetworkManager
systemctl enable display-manager.service 2>/dev/null || systemctl enable sddm 2>/dev/null || true
systemctl set-default graphical.target
CHROOT

# 4. System config
echo tw220 > "$ROOTFS/etc/hostname"
cat > "$ROOTFS/etc/fstab" <<'EOF'
PARTLABEL=tw220-root  /          ext4  rw,noatime  0 1
PARTLABEL=tw220-esp   /efi       vfat  rw,noatime,umask=0077,nofail  0 2
EOF
mkdir -p "$ROOTFS/efi"
mkdir -p "$ROOTFS/etc/ssh/sshd_config.d"
cat > "$ROOTFS/etc/ssh/sshd_config.d/10-tw220.conf" <<'EOF'
PasswordAuthentication no
KbdInteractiveAuthentication no
PermitRootLogin no
EOF
arch-chroot "$ROOTFS" /bin/bash -euo pipefail -s "$TW220_USER" <<'CHROOT'
u=$1
id "$u" >/dev/null 2>&1 || useradd -m -G wheel,video,audio,input -s /bin/bash "$u"
passwd -l root >/dev/null
CHROOT
if [ -n "$PWHASH_FILE" ]; then
	printf '%s:%s\n' "$TW220_USER" "$(head -1 "$PWHASH_FILE")" | arch-chroot "$ROOTFS" chpasswd -e
fi
uid=$(arch-chroot "$ROOTFS" id -u "$TW220_USER"); gid=$(arch-chroot "$ROOTFS" id -g "$TW220_USER")
if [ -n "$PUBKEY" ]; then
	install -d -m700 -o "$uid" -g "$gid" "$ROOTFS/home/$TW220_USER/.ssh"
	install -m600 -o "$uid" -g "$gid" "$PUBKEY" "$ROOTFS/home/$TW220_USER/.ssh/authorized_keys"
fi
mkdir -p "$ROOTFS/var/log/journal"

# Overlay files from the project (diag tools etc.), as in prepare-rootfs.sh
cp -r --no-preserve=mode,ownership "$HERE/overlay/." "$ROOTFS/"
( cd "$HERE/overlay" && find . -mindepth 1 -type d ) | while read -r d; do
	chown root:root "$ROOTFS/$d"; chmod 755 "$ROOTFS/$d"
done
( cd "$HERE/overlay" && find . -type f ) | while read -r f; do
	chown root:root "$ROOTFS/$f"; chmod 644 "$ROOTFS/$f"
done
chmod 755 "$ROOTFS/usr/local/bin/"*
arch-chroot "$ROOTFS" systemctl enable tw220-cdsp.service

# 5. Wi-Fi board data: reuse the Arch build's patched board-2.bin when present
WIFI=usr/lib/firmware/updates/ath11k/WCN6855/hw2.0
if [ ! -f "$ROOTFS/$WIFI/board-2.bin" ]; then
	if [ -f "${ARCH_ROOTFS:-$RK/rootfs}/$WIFI/board-2.bin" ]; then
		install -Dm644 "${ARCH_ROOTFS:-$RK/rootfs}/$WIFI/board-2.bin" "$ROOTFS/$WIFI/board-2.bin"
	else
		echo "WARNING: no TW220 Wi-Fi board file; run prepare-rootfs.sh once or copy it in"
	fi
fi
# The driver asks for hw2.1/board-2.bin. On Arch hw2.1 is a symlink to hw2.0; on
# openSUSE it is a real directory, so point updates/hw2.1 at our file too.
if [ -f "$ROOTFS/$WIFI/board-2.bin" ]; then
	mkdir -p "$ROOTFS/${WIFI%/hw2.0}/hw2.1"
	ln -sfn ../hw2.0/board-2.bin "$ROOTFS/${WIFI%/hw2.0}/hw2.1/board-2.bin"
fi

# 6. Device firmware from the tablet's Windows install. Patch 0044 fixes CDSP
#    boot via cx/mxc proxy PDs, and tw220-cdsp.service starts it after root
#    is mounted. Keep qccdsp8280.mbn and qcslpi8280.mbn out of the initramfs;
#    do not enable tw220-slpi.service until hexagonrpcd + SSC registry are set up.
FWSRC="$HERE/../firmware/tw220"
FWDST="$ROOTFS/usr/lib/firmware/qcom/sc8280xp/Ntmer/tw220"
mkdir -p "$FWDST"
if compgen -G "$FWSRC/*.mbn" >/dev/null; then
	for f in "$FWSRC"/*.mbn "$FWSRC"/*.jsn; do
		[ -e "$f" ] || continue
		install -m644 "$f" "$FWDST/"
	done
else
	echo "WARNING: no device firmware in $FWSRC yet (ADSP/CDSP/SLPI/GPU/video will not start)"
fi

# Audio topology: there is no TW220 one, but the X13s topology (from kernel-firmware-qcom)
# works for its WSA speaker and VA mic links. The UCM profile is in the overlay
# (usr/share/alsa/ucm2/Ntmer/TW220). Needs CONFIG_FW_LOADER_COMPRESS_XZ.
TPLG=usr/lib/firmware/qcom/sc8280xp/SC8280XP-LENOVO-X13S-tplg.bin.xz
if [ -f "$ROOTFS/$TPLG" ]; then
	mkdir -p "$ROOTFS/usr/lib/firmware/updates/qcom/sc8280xp"
	ln -sfn ../../../qcom/sc8280xp/SC8280XP-LENOVO-X13S-tplg.bin.xz \
		"$ROOTFS/usr/lib/firmware/updates/qcom/sc8280xp/SC8280XP-NTMER-TW220-tplg.bin.xz"
else
	echo "WARNING: $TPLG missing (kernel-firmware-qcom); no audio"
fi

# 7. Generic initramfs (dracut, no host-only: the chroot would detect the build host).
#    Root is on a USB-C drive: the USB PHYs, Type-C stack and the ADSP (pmic_glink:
#    VBUS, orientation, UCSI) must be up before root is mounted.
cat > "$ROOTFS/etc/dracut.conf.d/90-tw220.conf" <<'EOF'
hostonly="no"
compress="zstd"
omit_dracutmodules+=" plymouth btrfs lvm mdraid dmraid multipath iscsi nfs crypt network network-manager "
# Exactly these modules (plus their dependencies). Without this, a no-host-only
# initramfs pulls in the GPU, video and Wi-Fi drivers with ~60 MB of firmware,
# and the UKI no longer fits the 260 MB internal ESP next to Windows.
# USB host, UAS/usb-storage, sd, ext4 and vfat are built into our kernel.
# pwrseq_qcom_wcn + pci_pwrctrl_pwrseq: the Wi-Fi PCIe controller defers until
# both are bound; loading them here avoids ~10 deferred probes at boot.
drivers=" phy_qcom_snps_femto_v2 phy_qcom_qmp_combo phy_qcom_qmp_usb phy_qcom_qmp_pcie onboard_usb_dev typec gpio_sbu_mux qrtr qrtr_smd qcom_glink_smem qcom_pdr_msg pdr_interface qcom_pd_mapper qcom_sysmon qcom_q6v5_pas pmic_glink pmic_glink_altmode ucsi_glink typec_ucsi qcom_battmgr nvme pwrseq_qcom_wcn pci_pwrctrl_pwrseq "
# Firmware: dracut would add every file the included drivers can request (all
# Qualcomm DSP images in kernel-firmware-qcom, ~60 MB). Search an empty dir
# instead and list the ADSP files (USB-C/VBUS needs the ADSP) explicitly;
# keep qccdsp8280.mbn and qcslpi8280.mbn out of the initramfs.
fw_dir="/usr/lib/firmware/tw220-initrd-empty"
install_items+=" /usr/lib/firmware/qcom/sc8280xp/Ntmer/tw220/qcadsp8280.mbn /usr/lib/firmware/qcom/sc8280xp/Ntmer/tw220/adspr.jsn /usr/lib/firmware/qcom/sc8280xp/Ntmer/tw220/adspua.jsn /usr/lib/firmware/qcom/sc8280xp/Ntmer/tw220/battmgr.jsn "
EOF
if [ -n "$KVER" ]; then
	mkdir -p "$ROOTFS/boot" "$ROOTFS/usr/lib/firmware/tw220-initrd-empty"
	arch-chroot "$ROOTFS" dracut -f --kver "$KVER" "/boot/initramfs-$KVER.img"
	chmod 644 "$ROOTFS/boot/initramfs-$KVER.img"
	ls -la "$ROOTFS/boot/initramfs-$KVER.img"
	echo "rootfs ready: $ROOTFS (kernel $KVER)"
else
	echo "rootfs packages ready; rerun after the kernel build for modules + initramfs"
fi
