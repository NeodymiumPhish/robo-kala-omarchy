#!/usr/bin/env bash
# Build an Arch Linux ARM root filesystem for the TW220 on an x86_64 host
# (WSL2 with qemu-user-static + binfmt). Run as root.
#
# Usage: rootfs/prepare-rootfs.sh <rootfs-dir> <kernel-out-dir> [ssh-pubkey]
#   <kernel-out-dir> = out/ from kernel/build.sh (modules/, kernelrelease)
#
# Produces <rootfs-dir>/boot/initramfs-<kver>.img for boot/make-uki.sh.
set -euo pipefail

ROOTFS=${1:?rootfs dir}
KOUT=${2:?kernel out dir}
PUBKEY=${3:-}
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
TARBALL=${TARBALL:-$RK/dl/alarm/ArchLinuxARM-aarch64-latest.tar.gz}
HERE=$(cd "$(dirname "$0")" && pwd)
KVER=$(cat "$KOUT/kernelrelease" 2>/dev/null || true)

[ "$(id -u)" = 0 ] || { echo "run as root"; exit 1; }

# 1. Unpack Arch Linux ARM (once)
if [ ! -f "$ROOTFS/etc/arch-release" ]; then
	mkdir -p "$ROOTFS"
	bsdtar -xpf "$TARBALL" -C "$ROOTFS"
fi

# 2. Our kernel modules (skipped until kernel/build.sh has produced them)
if [ -n "$KVER" ] && [ -d "$KOUT/modules/lib/modules/$KVER" ]; then
	rm -rf "$ROOTFS/usr/lib/modules/$KVER"
	cp -a "$KOUT/modules/lib/modules/$KVER" "$ROOTFS/usr/lib/modules/"
	rm -f "$ROOTFS/usr/lib/modules/$KVER/build" "$ROOTFS/usr/lib/modules/$KVER/source"
else
	echo "note: no kernel modules yet; skipping modules + initramfs"
	KVER=
fi

# 3. Packages, inside an emulated chroot
# pacman's download sandbox (Landlock) does not work under qemu-user.
grep -q '^DisableSandbox' "$ROOTFS/etc/pacman.conf" || \
	sed -i 's/^#\?DisableDownloadTimeout/DisableDownloadTimeout\nDisableSandbox/' "$ROOTFS/etc/pacman.conf"
grep -q '^DisableSandbox' "$ROOTFS/etc/pacman.conf" || \
	sed -i '/^\[options\]/a DisableSandbox' "$ROOTFS/etc/pacman.conf"

# arch-chroot/pacman need the rootfs to be a mountpoint (free-space check).
if ! mountpoint -q "$ROOTFS"; then
	mount --bind "$ROOTFS" "$ROOTFS"
	trap 'umount -R "$ROOTFS" 2>/dev/null || true' EXIT
fi

arch-chroot "$ROOTFS" /bin/bash -euo pipefail <<'CHROOT'
pacman-key --init >/dev/null
pacman-key --populate archlinuxarm >/dev/null
# Our kernel replaces the generic one.
if pacman -Q linux-aarch64 >/dev/null 2>&1; then
	pacman -Rdd --noconfirm linux-aarch64
fi
pacman -Syu --noconfirm --needed \
	openssh networkmanager iwd wireless-regdb mkinitcpio \
	linux-firmware-qcom linux-firmware-atheros linux-firmware-realtek \
	sudo vim less usbutils pciutils i2c-tools evtest libgpiod \
	brightnessctl alsa-utils dtc
systemctl enable sshd NetworkManager
CHROOT

# 4. System config
echo tw220 > "$ROOTFS/etc/hostname"
cat > "$ROOTFS/etc/fstab" <<'EOF'
PARTLABEL=tw220-root  /          ext4  rw,noatime  0 1
PARTLABEL=tw220-esp   /efi       vfat  rw,noatime,umask=0077,nofail  0 2
EOF
mkdir -p "$ROOTFS/efi"
sed -i 's/^#\?PermitRootLogin.*/PermitRootLogin no/' "$ROOTFS/etc/ssh/sshd_config"
echo '%wheel ALL=(ALL:ALL) ALL' > "$ROOTFS/etc/sudoers.d/wheel"
chmod 440 "$ROOTFS/etc/sudoers.d/wheel"
arch-chroot "$ROOTFS" usermod -aG wheel alarm
if [ -n "$PUBKEY" ]; then
	install -d -m700 -o 1000 -g 1000 "$ROOTFS/home/alarm/.ssh"
	install -m600 -o 1000 -g 1000 "$PUBKEY" "$ROOTFS/home/alarm/.ssh/authorized_keys"
fi
# Bring-up: keep the kernel log on screen and in the journal across reboots.
mkdir -p "$ROOTFS/var/log/journal"

# Overlay files from the project (diag tools etc.)
# (the project lives on NTFS: don't carry its uid/mode bits into the image)
cp -r --no-preserve=mode,ownership "$HERE/overlay/." "$ROOTFS/"
( cd "$HERE/overlay" && find . -mindepth 1 -type d ) | while read -r d; do
	chown root:root "$ROOTFS/$d"; chmod 755 "$ROOTFS/$d"
done
( cd "$HERE/overlay" && find . -type f ) | while read -r f; do
	chown root:root "$ROOTFS/$f"; chmod 644 "$ROOTFS/$f"
done
chmod 755 "$ROOTFS/usr/local/bin/"*

# 5. Wi-Fi board data: add the TW220 variant (maps to the X13s data, as upstream does)
WIFI=$ROOTFS/usr/lib/firmware/updates/ath11k/WCN6855/hw2.0
if [ ! -f "$WIFI/board-2.bin" ]; then
	tmp=$(mktemp -d)
	(
		cd "$tmp"
		curl -sfLO https://git.kernel.org/pub/scm/linux/kernel/git/firmware/linux-firmware.git/plain/ath11k/WCN6855/hw2.0/board-2.bin
		curl -sfLO https://raw.githubusercontent.com/qca/qca-swiss-army-knife/refs/heads/master/tools/scripts/ath11k/ath11k-bdencoder
		python3 -I ath11k-bdencoder -e board-2.bin >/dev/null
		# Same mapping as upstream wifi/add-tw220-board-file.patch, done in Python
		# so it survives linux-firmware reordering board-2.json.
		python3 -I - <<'PY'
import json
j = json.load(open("board-2.json"))
boards = j[0]["board"]
base = "bus=pci,vendor=17cb,device=1103,subsystem-vendor=17cb,subsystem-device=0108,qmi-chip-id=18"
src = next(b for b in boards if b["names"] == [base + ",qmi-board-id=140,variant=LE_X13S"])
name = base + ",qmi-board-id=255,variant=TW220"
if not any(name in b["names"] for b in boards):
    boards.append({"names": [name], "data": src["data"]})
json.dump(j, open("board-2.json", "w"), indent=4)
PY
		python3 -I ath11k-bdencoder -c board-2.json >/dev/null
	)
	install -Dm644 "$tmp/board-2.bin" "$WIFI/board-2.bin"
	rm -rf "$tmp"
fi

# 6. Device firmware copied from the tablet's Windows install (see firmware/README.md)
FWSRC="$HERE/../firmware/tw220"
FWDST="$ROOTFS/usr/lib/firmware/qcom/sc8280xp/Ntmer/tw220"
mkdir -p "$FWDST"
if compgen -G "$FWSRC/*.mbn" >/dev/null; then
	install -m644 "$FWSRC"/*.mbn "$FWSRC"/*.jsn "$FWDST/" 2>/dev/null || install -m644 "$FWSRC"/*.mbn "$FWDST/"
else
	echo "WARNING: no device firmware in $FWSRC yet (ADSP/CDSP/SLPI/GPU/video will not start)"
fi

# 7. Generic initramfs (no autodetect: the chroot would detect the build host)
cat > "$ROOTFS/etc/mkinitcpio.conf.d/tw220.conf" <<'EOF'
# Root lives on a USB-C drive: the USB PHYs, Type-C stack and the ADSP (which
# runs pmic_glink: VBUS, orientation, UCSI) must be up before root is mounted.
MODULES=(phy_qcom_snps_femto_v2 phy_qcom_qmp_combo phy_qcom_qmp_usb
	onboard_usb_dev typec gpio_sbu_mux
	qrtr qrtr_smd qcom_glink_smem qcom_pdr_msg pdr_interface qcom_pd_mapper
	qcom_sysmon qcom_q6v5_pas pmic_glink pmic_glink_altmode ucsi_glink typec_ucsi
	qcom_battmgr nvme)
# No qccdsp8280.mbn: starting the CDSP hangs the TW220 (watchdog reset),
# so it must not be reachable while remoteproc probes.
FILES=(/usr/lib/firmware/qcom/sc8280xp/Ntmer/tw220/qcadsp8280.mbn
	/usr/lib/firmware/qcom/sc8280xp/Ntmer/tw220/qcslpi8280.mbn
	/usr/lib/firmware/qcom/sc8280xp/Ntmer/tw220/*adsp*.jsn
	/usr/lib/firmware/qcom/sc8280xp/Ntmer/tw220/*battmgr*.jsn)
HOOKS=(base udev modconf keyboard block filesystems fsck)
COMPRESSION="zstd"
EOF
if [ -n "$KVER" ]; then
	arch-chroot "$ROOTFS" mkinitcpio -k "$KVER" -g "/boot/initramfs-$KVER.img" || true
	chmod 644 "$ROOTFS/boot/initramfs-$KVER.img"
	ls -la "$ROOTFS/boot/"
	echo "rootfs ready: $ROOTFS (kernel $KVER)"
else
	echo "rootfs packages ready; rerun after the kernel build for modules + initramfs"
fi
