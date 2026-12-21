#!/usr/bin/env bash
# Build an Omarchy 4.6 (stable, aarch64) root filesystem for the TW220 on an
# x86_64 host (WSL2 with qemu-user-static + binfmt). Run as root.
#
# Usage: rootfs/prepare-rootfs-omarchy.sh <rootfs-dir> <kernel-out-dir> [ssh-pubkey]
#   <kernel-out-dir> = out/ from kernel/build.sh (modules/, kernelrelease)
# Env:
#   BUILD_USER    host build user (auto-detected if unset)
#   TARBALL       Arch Linux ARM aarch64 rootfs bootstrap tarball (auto-downloaded if missing)
#   TW220_USER    login name (default tw220)
#   PWHASH_FILE   file holding a crypt(3) hash for TW220_USER
#
# Produces <rootfs-dir>/boot/initramfs-<kver>.img for boot/make-uki.sh.
# Leaves the tablet's internal openSUSE/NVMe untouched; omits stock kernels,
# Limine, and Qualcomm first-boot scripts that blacklist qcom_q6v5_pas or
# pass clk_ignore_unused/pd_ignore_unused.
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
DL=${DL:-$RK/dl}
SRC=${SRC:-$RK/src}
ARCH_ROOTFS=${ARCH_ROOTFS:-$RK/rootfs}
TARBALL=${TARBALL:-$DL/alarm/ArchLinuxARM-aarch64-latest.tar.gz}
TW220_USER=${TW220_USER:-tw220}
PWHASH_FILE=${PWHASH_FILE:-}
HERE=$(cd "$(dirname "$0")" && pwd)
REPO_ROOT=$(cd "$HERE/.." && pwd)
[ -f "$REPO_ROOT/kernel/VERSION" ] && source "$REPO_ROOT/kernel/VERSION"
TW220_REPO_CHANNEL=${TW220_REPO_CHANNEL:-stable}
TW220_REPO_URL=${TW220_REPO_URL:-"${TW220_REPO_BASE_URL:-https://github.com/NeodymiumPhish/robo-kala-omarchy/releases/download}/repo-${TW220_REPO_CHANNEL}-\$arch"}
TW220_LOCAL_REPO=${TW220_LOCAL_REPO:-$RK/repo/aarch64}
INSTALL_MOK=${INSTALL_MOK:-0}
KEYDIR=${KEYDIR:-$RK/keys}
KVER=$(cat "$KOUT/kernelrelease" 2>/dev/null || true)

[ "$(id -u)" = 0 ] || { echo "run as root" >&2; exit 1; }

RESOLV_LINK_TARGET=""
cleanup() {
	set +e
	if [ -f "$ROOTFS/etc/resolv.conf" ] && grep -qs "tw220-build temporary" "$ROOTFS/etc/resolv.conf"; then
		rm -f "$ROOTFS/etc/resolv.conf"
		if [ -n "$RESOLV_LINK_TARGET" ]; then
			ln -s "$RESOLV_LINK_TARGET" "$ROOTFS/etc/resolv.conf"
		fi
	fi
	if mountpoint -q "$ROOTFS"; then
		umount -R "$ROOTFS" 2>/dev/null || true
	fi
}
trap cleanup EXIT

# 1. Unpack Arch Linux ARM bootstrap rootfs (once)
if [ ! -f "$ROOTFS/etc/arch-release" ]; then
	if [ ! -f "$TARBALL" ]; then
		mkdir -p "$(dirname "$TARBALL")"
		echo "Downloading Arch Linux ARM bootstrap tarball to $TARBALL..."
		curl -fsSL http://os.archlinuxarm.org/os/ArchLinuxARM-aarch64-latest.tar.gz -o "$TARBALL.part"
		mv "$TARBALL.part" "$TARBALL"
	fi
	mkdir -p "$ROOTFS"
	bsdtar -xpf "$TARBALL" -C "$ROOTFS"
fi

# 2. Validate kernel output (installed below via pacman package linux-tw220)
if [ -z "$KVER" ] || [ ! -d "$KOUT/modules/lib/modules/$KVER" ]; then
	echo "note: no kernel modules yet; skipping linux-tw220 + initramfs"
	KVER=
fi

# 3. Bind mount and DNS setup for arch-chroot
if ! mountpoint -q "$ROOTFS"; then
	mount --bind "$ROOTFS" "$ROOTFS"
fi

if [ -L "$ROOTFS/etc/resolv.conf" ] && [ ! -e "$ROOTFS/etc/resolv.conf" ]; then
	RESOLV_LINK_TARGET=$(readlink "$ROOTFS/etc/resolv.conf")
	rm -f "$ROOTFS/etc/resolv.conf"
fi
if [ ! -e "$ROOTFS/etc/resolv.conf" ]; then
	cp -L /etc/resolv.conf "$ROOTFS/etc/resolv.conf"
	echo "# tw220-build temporary" >> "$ROOTFS/etc/resolv.conf"
fi

# 4. Configure Omarchy 4.6 (stable, aarch64) repositories & DisableSandbox for qemu-user
mkdir -p "$DL/omarchy"
if [ ! -s "$DL/omarchy/omarchy.gpg" ]; then
	curl -fsSL https://raw.githubusercontent.com/omacom/omarchy-iso/quattro/builder/omarchy.gpg -o "$DL/omarchy/omarchy.gpg.part"
	mv "$DL/omarchy/omarchy.gpg.part" "$DL/omarchy/omarchy.gpg"
fi
mkdir -p "$ROOTFS/var/cache/tw220-build"
cp "$DL/omarchy/omarchy.gpg" "$ROOTFS/var/cache/tw220-build/omarchy.gpg"

cat > "$ROOTFS/etc/pacman.d/mirrorlist" <<'EOF'
# Omarchy's mirror of Arch Linux ARM, over HTTPS since the repository databases
# are unsigned. It keeps Arch Linux ARM's $arch/$repo layout.
Server = https://arm-stable-mirror.omarchy.org/$arch/$repo
EOF

write_pacman_conf() {
	local download_user_line="$1"
	local disable_sandbox_line="$2"
	local include_tw220_repo="${3:-0}"
	local tw220_sig="Optional DatabaseOptional"
	if [ -s "$REPO_ROOT/pkg/tw220-keyring/tw220.gpg" ]; then
		tw220_sig="Required DatabaseOptional"
	fi
	cat > "$ROOTFS/etc/pacman.conf" <<EOF
# TW220 Omarchy pacman configuration
[options]
Color
ILoveCandy
VerbosePkgLists
HoldPkg = pacman glibc
Architecture = aarch64
CheckSpace
ParallelDownloads = 5
${download_user_line}
${disable_sandbox_line}
IgnorePkg = linux-aarch64 linux-omarchy linux-omarchy-headers linux-omarchy-dtbs linux-omarchy-efi-signed linux-omarchy-v4l2loopback
SigLevel = Required DatabaseOptional
LocalFileSigLevel = Optional
EOF
	if [ "$include_tw220_repo" = 1 ]; then
		cat >> "$ROOTFS/etc/pacman.conf" <<EOF

[tw220]
SigLevel = ${tw220_sig}
Server = ${TW220_REPO_URL}
EOF
	fi
	cat >> "$ROOTFS/etc/pacman.conf" <<'EOF'

[omarchy]
Server = https://pkgs.omarchy.org/stable/$arch

[core]
Include = /etc/pacman.d/mirrorlist

[extra]
Include = /etc/pacman.d/mirrorlist

[alarm]
Include = /etc/pacman.d/mirrorlist

[aur]
SigLevel = Optional DatabaseOptional
Include = /etc/pacman.d/mirrorlist
EOF
}

write_pacman_conf "# DownloadUser = alpm" "DisableSandbox" 0

# 5. Install Omarchy + base + TW220 dependencies inside chroot
arch-chroot "$ROOTFS" /bin/bash -euo pipefail <<'CHROOT'
if pacman -Q linux-aarch64 >/dev/null 2>&1; then
	pacman -Rdd --noconfirm linux-aarch64
fi
if pacman -Q ex-vi-compat >/dev/null 2>&1; then
	pacman -Rdd --noconfirm ex-vi-compat
fi
pacman-key --init >/dev/null
pacman-key --populate archlinuxarm >/dev/null
pacman-key --add /var/cache/tw220-build/omarchy.gpg >/dev/null
for fpr in $(gpg --homedir /etc/pacman.d/gnupg --with-colons --show-keys /var/cache/tw220-build/omarchy.gpg 2>/dev/null | awk -F: '/^fpr:/{print $10}'); do
	pacman-key --lsign-key "$fpr" >/dev/null 2>&1 || true
done
rm -f /var/cache/tw220-build/omarchy.gpg

pacman -Syu --noconfirm
pacman -S --noconfirm --needed omarchy-keyring archlinuxarm-keyring
pacman-key --populate archlinuxarm omarchy >/dev/null
pacman -S --noconfirm --needed \
	omarchy omarchy-settings omarchy-nvim \
	base sudo linux-firmware mkinitcpio dosfstools zram-generator \
	pipewire pipewire-alsa pipewire-jack pipewire-pulse gst-plugin-pipewire libpulse wireplumber \
	base-devel git efibootmgr systemd-ukify lua51 luarocks
CHROOT

# Enable DownloadUser = alpm once pacman upgrade provides alpm
if arch-chroot "$ROOTFS" id alpm >/dev/null 2>&1; then
	write_pacman_conf "DownloadUser = alpm" "DisableSandbox" 0
fi

arch-chroot "$ROOTFS" /bin/bash -euo pipefail <<'CHROOT'
set -euo pipefail
export OMARCHY_PATH=/usr/share/omarchy

mapfile -t defaults < <(/usr/bin/omarchy-pkg-defaults aarch64-qualcomm)
declare -A skip_pkgs=(
	[omarchy-boot-secure]=1
	[qcom-firmware-extract]=1
	[systemd-stub-omarchy]=1
	[limine]=1
	[linux-aarch64]=1
	[linux-omarchy]=1
	[linux-omarchy-dtbs]=1
	[linux-omarchy-headers]=1
	[maplemono-nf-cn-basic]=1
	[snapper]=1
	[limine-snapper-sync]=1
)

# Available package names in synced repos (for fast batch prefilter + individual fallback)
mapfile -t all_repo_pkgs < <(pacman -Slq | sort -u)
declare -A repo_has=()
for p in "${all_repo_pkgs[@]}"; do repo_has["$p"]=1; done

extra_pkgs=(
	openssh opencv v4l-utils ydotool ghostty
	libcamera libcamera-ipa libcamera-tools pipewire-libcamera
	gst-plugin-libcamera gst-plugins-good python-gobject
	vulkan-freedreno linux-firmware-qcom
	alsa-ucm-conf alsa-utils lsp-plugins-lv2 brightnessctl i2c-tools usbutils pciutils dtc mokutil sbsigntools
	python jq meson ninja cmake protobuf protobuf-c libqmi libgudev polkit glib2 glib2-devel gobject-introspection
	wayland wayland-protocols cairo pango libxkbcommon scdoc
	rsync parted gptfdisk iio-sensor-proxy ufw ufw-docker
)
if [ -n "${repo_has[qrtr-git]:-}" ]; then
	extra_pkgs+=(qrtr-git)
elif [ -n "${repo_has[qrtr]:-}" ]; then
	extra_pkgs+=(qrtr)
fi

to_install=()
skipped_pkgs=()
declare -A seen=()
for p in "${defaults[@]}" "${extra_pkgs[@]}"; do
	[ -n "${skip_pkgs[$p]:-}" ] && continue
	[ -n "${seen[$p]:-}" ] && continue
	seen["$p"]=1
	if [ -n "${repo_has[$p]:-}" ] || pacman -Sp "$p" >/dev/null 2>&1; then
		to_install+=("$p")
	else
		skipped_pkgs+=("$p")
	fi
done

if (( ${#skipped_pkgs[@]} > 0 )); then
	echo "Skipped unavailable packages on aarch64: ${skipped_pkgs[*]}"
fi

# Prefer omarchy-chromium-bin / chromium if google-chrome was skipped on ARM
if [[ " ${skipped_pkgs[*]} " == *" google-chrome "* ]]; then
	for b in omarchy-chromium-bin chromium; do
		if [ -n "${repo_has[$b]:-}" ] && [ -z "${seen[$b]:-}" ]; then
			to_install+=("$b")
			seen["$b"]=1
			break
		fi
	done
fi

if ! pacman -S --noconfirm --needed "${to_install[@]}"; then
	echo "Batch install failed; resolving individual packages..."
	for p in "${to_install[@]}"; do
		pacman -S --noconfirm --needed "$p" || echo "WARNING: failed to install $p"
	done
fi
pacman -D --asexplicit opencv >/dev/null 2>&1 || true
CHROOT

# 6-8. Build and install pacman-managed TW220 packages (linux-tw220, tw220-support,
#      tw220-sensors, wvkbd-mobintl, omaface-tw220, and optional tw220-keyring).
echo "==> Building TW220 pacman packages into $TW220_LOCAL_REPO"
mkdir -p "$TW220_LOCAL_REPO"
if [ -n "$KVER" ]; then
	bash "$REPO_ROOT/pkg/build-linux-tw220.sh" "$KOUT" "$TW220_LOCAL_REPO"
fi
bash "$REPO_ROOT/pkg/build-tw220-support.sh" "$TW220_LOCAL_REPO"
bash "$REPO_ROOT/pkg/build-tw220-keyring.sh" "$TW220_LOCAL_REPO"
bash "$REPO_ROOT/pkg/build-userspace-pkgs.sh" "$ROOTFS" "$TW220_LOCAL_REPO"
bash "$REPO_ROOT/pkg/build-repo.sh" "$TW220_LOCAL_REPO" --name tw220 --chroot "$ROOTFS"

# Clean any legacy unpackaged copies on incremental rootfs rebuilds before pacman -U
rm -rf "$ROOTFS/usr/local/lib/omaface" "$ROOTFS/usr/local/share/omaface" "$ROOTFS/usr/local/src/omaface" \
	"$ROOTFS/usr/local/bin/omaface" "$ROOTFS/etc/pacman.d/hooks/omaface.hook" \
	"$ROOTFS/etc/systemd/system/omaface.socket" "$ROOTFS/etc/systemd/system/omaface@.service" \
	"$ROOTFS/etc/systemd/system/omaface@.service.d" "$ROOTFS/etc/tmpfiles.d/omaface.conf" \
	"$ROOTFS/etc/pacman.d/hooks/95-tw220-monitor-scales.hook" \
	"$ROOTFS/etc/pacman.d/hooks/95-tw220-uki.hook" \
	"$ROOTFS/usr/local/bin/wvkbd-mobintl" "$ROOTFS/usr/local/bin/hexagonrpcd" \
	"$ROOTFS/usr/local/libexec/iio-sensor-proxy"
rm -f "$ROOTFS"/usr/local/bin/tw220-* "$ROOTFS"/usr/local/lib/libhexagonrpc* "$ROOTFS"/usr/local/lib/libssc* \
	"$ROOTFS"/usr/local/lib/systemd/system/hexagonrpcd-*.service
rm -rf "$ROOTFS/usr/local/libexec/hexagonrpc"
[ -n "$KVER" ] && rm -rf "$ROOTFS/usr/lib/modules/$KVER"

mkdir -p "$ROOTFS/var/cache/tw220-local-pkgs"
rm -f "$ROOTFS/var/cache/tw220-local-pkgs/"*
cp -a "$TW220_LOCAL_REPO"/*.pkg.tar.zst "$ROOTFS/var/cache/tw220-local-pkgs/"

arch-chroot "$ROOTFS" /bin/bash -euo pipefail <<'CHROOT'
shopt -s nullglob
pkgs=(/var/cache/tw220-local-pkgs/*.pkg.tar.zst)
pacman -U --noconfirm --overwrite '/usr/share/omarchy/*' --overwrite '/usr/share/alsa/ucm2/Ntmer/*' "${pkgs[@]}"
if [ -x /usr/bin/tw220-apply-monitor-scales ]; then
	/usr/bin/tw220-apply-monitor-scales
fi
CHROOT
rm -rf "$ROOTFS/var/cache/tw220-local-pkgs"

# Optionally copy build-host MOK into the rootfs for personal single-user builds only
if [ "$INSTALL_MOK" = 1 ] && [ -f "$KEYDIR/MOK.key" ] && [ -f "$KEYDIR/MOK.crt" ]; then
	install -d -m700 -o root -g root "$ROOTFS/etc/tw220/keys"
	install -m600 -o root -g root "$KEYDIR/MOK.key" "$ROOTFS/etc/tw220/keys/MOK.key"
	install -m644 -o root -g root "$KEYDIR/MOK.crt" "$ROOTFS/etc/tw220/keys/MOK.crt"
	[ -f "$KEYDIR/MOK.cer" ] && install -m644 -o root -g root "$KEYDIR/MOK.cer" "$ROOTFS/etc/tw220/keys/MOK.cer"
fi

# 9. Wi-Fi board-2.bin
WIFI_REL=usr/lib/firmware/updates/ath11k/WCN6855/hw2.0
mkdir -p "$ROOTFS/$WIFI_REL"
if [ -f "$ARCH_ROOTFS/$WIFI_REL/board-2.bin" ]; then
	install -Dm644 "$ARCH_ROOTFS/$WIFI_REL/board-2.bin" "$ROOTFS/$WIFI_REL/board-2.bin"
else
	echo "Synthesizing TW220 ath11k board-2.bin..."
	tmp=$(mktemp -d)
	(
		cd "$tmp"
		curl -sfLO https://git.kernel.org/pub/scm/linux/kernel/git/firmware/linux-firmware.git/plain/ath11k/WCN6855/hw2.0/board-2.bin
		curl -sfLO https://raw.githubusercontent.com/qca/qca-swiss-army-knife/refs/heads/master/tools/scripts/ath11k/ath11k-bdencoder
		python3 -I ath11k-bdencoder -e board-2.bin >/dev/null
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
	install -Dm644 "$tmp/board-2.bin" "$ROOTFS/$WIFI_REL/board-2.bin"
	rm -rf "$tmp"
fi
mkdir -p "$ROOTFS/${WIFI_REL%/hw2.0}/hw2.1"
ln -sfn ../hw2.0/board-2.bin "$ROOTFS/${WIFI_REL%/hw2.0}/hw2.1/board-2.bin"

# 10. Device firmware, AudioReach topology, and Windows SSC sensor registry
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

TPLG_SRC=$(ls -1 "$ROOTFS"/usr/lib/firmware/qcom/sc8280xp/SC8280XP-LENOVO-X13S-tplg.bin* 2>/dev/null | head -n 1 || true)
if [ -n "$TPLG_SRC" ]; then
	mkdir -p "$ROOTFS/usr/lib/firmware/updates/qcom/sc8280xp"
	case "$TPLG_SRC" in
	*.zst)
		ln -sfn ../../../qcom/sc8280xp/"$(basename "$TPLG_SRC")" \
			"$ROOTFS/usr/lib/firmware/updates/qcom/sc8280xp/SC8280XP-NTMER-TW220-tplg.bin.zst"
		;;
	*.xz)
		ln -sfn ../../../qcom/sc8280xp/"$(basename "$TPLG_SRC")" \
			"$ROOTFS/usr/lib/firmware/updates/qcom/sc8280xp/SC8280XP-NTMER-TW220-tplg.bin.xz"
		;;
	*)
		ln -sfn ../../../qcom/sc8280xp/"$(basename "$TPLG_SRC")" \
			"$ROOTFS/usr/lib/firmware/updates/qcom/sc8280xp/SC8280XP-NTMER-TW220-tplg.bin"
		;;
	esac
else
	echo "WARNING: X13S AudioReach topology missing in $ROOTFS/usr/lib/firmware/qcom/sc8280xp"
fi

SENSOR_SRC="$FWSRC/sensors-rootfs"
SENSOR_DST="$ROOTFS/usr/share/qcom/sc8280xp/Ntmer/tw220"
if [ -d "$SENSOR_SRC/sensors" ] && [ -d "$SENSOR_SRC/socinfo" ]; then
	mkdir -p "$SENSOR_DST"
	cp -a "$SENSOR_SRC/sensors" "$SENSOR_SRC/socinfo" "$SENSOR_DST/"
	chown -R root:root "$SENSOR_DST"
	find "$SENSOR_DST" -type d -exec chmod 755 {} +
	find "$SENSOR_DST" -type f -exec chmod 644 {} +
	chmod 775 "$SENSOR_DST/sensors/registry"
	[ -f "$SENSOR_DST/sensors/sns_reg.conf" ] && chmod 755 "$SENSOR_DST/sensors/sns_reg.conf"
else
	echo "WARNING: TW220 SSC sensor files missing in $SENSOR_SRC"
fi

# 11. System config, user creation, and safe Omarchy finalizers
echo tw220 > "$ROOTFS/etc/hostname"
echo "KEYMAP=us" > "$ROOTFS/etc/vconsole.conf"
cat > "$ROOTFS/etc/fstab" <<'EOF'
PARTLABEL=tw220-root  /     ext4  rw,noatime  0 1
PARTLABEL=tw220-esp   /efi  vfat  rw,noatime,umask=0077,nofail  0 2
EOF
mkdir -p "$ROOTFS/efi" "$ROOTFS/var/log/journal" "$ROOTFS/usr/share/tw220"

mkdir -p "$ROOTFS/etc/ssh/sshd_config.d"
cat > "$ROOTFS/etc/ssh/sshd_config.d/10-tw220.conf" <<'EOF'
PasswordAuthentication no
KbdInteractiveAuthentication no
PermitRootLogin no
EOF

echo '%wheel ALL=(ALL:ALL) ALL' > "$ROOTFS/etc/sudoers.d/wheel"
chmod 440 "$ROOTFS/etc/sudoers.d/wheel"

# Temporary image manifest lets omarchy-hw-platform resolve aarch64-qualcomm inside x86_64 chroot
mkdir -p "$ROOTFS/var/lib/omarchy/image"
chmod 755 "$ROOTFS/var/lib/omarchy/image"
cat > "$ROOTFS/var/lib/omarchy/image/target" <<'EOF'
format=1
platform=aarch64-qualcomm
EOF
chown root:root "$ROOTFS/var/lib/omarchy/image" "$ROOTFS/var/lib/omarchy/image/target"
chmod 644 "$ROOTFS/var/lib/omarchy/image/target"

arch-chroot "$ROOTFS" /bin/bash -euo pipefail -s "$TW220_USER" <<'CHROOT'
u=$1
if id alarm >/dev/null 2>&1 && [ "$u" != "alarm" ]; then
	userdel -r alarm >/dev/null 2>&1 || true
fi
id "$u" >/dev/null 2>&1 || useradd -m -G wheel,video,audio,input,render -s /bin/bash "$u"
usermod -aG wheel,video,audio,input,render "$u"
passwd -l root >/dev/null

export OMARCHY_INSTALL_USER="$u"
export OMARCHY_FIRST_INSTALL=1
export OMARCHY_UPGRADE=0
export OMARCHY_PATH=/usr/share/omarchy
export OMARCHY_INSTALL=/usr/share/omarchy/install
export OMARCHY_FIREWALL_RULES_ONLY=1
export PATH="$OMARCHY_PATH/bin:$PATH"
export LANG=C.UTF-8

for s in theme-system browser-policy increase-lockout-limit lockscreen-pam \
	ssh-command-path ssh-keepalive docker ntsync locale language region \
	enable-services; do
	echo "--> config/$s.sh"
	bash -e "$OMARCHY_INSTALL/config/$s.sh"
done

echo "--> config/firewall.sh (temporary xtables-legacy symlink for chroot ufw)"
(
	restore_ipt() {
		ln -sfn xtables-nft-multi /usr/bin/iptables
		ln -sfn xtables-nft-multi /usr/bin/ip6tables
	}
	trap restore_ipt EXIT
	ln -sfn xtables-legacy-multi /usr/bin/iptables
	ln -sfn xtables-legacy-multi /usr/bin/ip6tables
	sed -i 's/^ENABLED=.*/ENABLED=no/' /etc/ufw/ufw.conf
	bash -e "$OMARCHY_INSTALL/config/firewall.sh"
	ufw allow 22/tcp >/dev/null
)
[ "$(readlink /usr/bin/iptables)" = "xtables-nft-multi" ] || { echo "iptables symlink not restored" >&2; exit 1; }
[ "$(readlink /usr/bin/ip6tables)" = "xtables-nft-multi" ] || { echo "ip6tables symlink not restored" >&2; exit 1; }
grep -Eq -- '--dport 22([[:space:]]|$)' /etc/ufw/user.rules || { echo "SSH port 22 rule missing in /etc/ufw/user.rules" >&2; exit 1; }
sed -i 's/^ENABLED=.*/ENABLED=yes/' /etc/ufw/ufw.conf
systemctl enable ufw >/dev/null

# Safe Qualcomm hardware drops (NEVER firmware.sh / dtb-uki.sh / kernel-params.sh / initramfs.sh)
for s in reboot-watchdog hibernation npu camera; do
	[ -f "$OMARCHY_INSTALL/hardware/qualcomm/$s.sh" ] || continue
	echo "--> hardware/qualcomm/$s.sh"
	bash -e "$OMARCHY_INSTALL/hardware/qualcomm/$s.sh"
done

bash -e "$OMARCHY_INSTALL/login/greetd.sh"
omarchy-system-login "$u"
bash -e "$OMARCHY_INSTALL/post-install/udev.sh" || true

# Per-user Omarchy provisioning
echo "--> omarchy-provision-user"
runuser -u "$u" -- env HOME="/home/$u" USER="$u" OMARCHY_SETUP_CONTEXT=iso-chroot \
	/usr/bin/omarchy-provision-user --force --first-install || true
for us in "$OMARCHY_INSTALL"/user/hardware/qualcomm/video-decode.sh "$OMARCHY_INSTALL"/user/hardware/qualcomm/camera.sh; do
	[ -f "$us" ] && runuser -u "$u" -- env HOME="/home/$u" USER="$u" \
		OMARCHY_PATH="$OMARCHY_PATH" PATH="$OMARCHY_PATH/bin:$PATH" bash "$us" || true
done

systemctl enable \
	sshd.service NetworkManager.service greetd.service bluetooth.service \
	iio-sensor-proxy.service tw220-cdsp.service tw220-slpi.service \
	hexagonrpcd-sdsp.service tw220-ir-camera.service >/dev/null
systemctl set-default graphical.target >/dev/null
CHROOT

# Remove temporary image manifest so omarchy-provision-hardware is never armed on first boot
rm -rf "$ROOTFS/var/lib/omarchy/image"
rm -f "$ROOTFS/etc/modprobe.d/qualcomm-adsp-nofw.conf"

if [ -n "$PWHASH_FILE" ] && [ -s "$PWHASH_FILE" ]; then
	printf '%s:%s\n' "$TW220_USER" "$(head -1 "$PWHASH_FILE")" | arch-chroot "$ROOTFS" chpasswd -e
fi

uid=$(arch-chroot "$ROOTFS" id -u "$TW220_USER")
gid=$(arch-chroot "$ROOTFS" id -g "$TW220_USER")
if [ -n "$PUBKEY" ] && [ -f "$PUBKEY" ]; then
	install -d -m700 -o "$uid" -g "$gid" "$ROOTFS/home/$TW220_USER/.ssh"
	install -m600 -o "$uid" -g "$gid" "$PUBKEY" "$ROOTFS/home/$TW220_USER/.ssh/authorized_keys"
fi

# 12. Ensure omaface.socket is enabled (omaface-tw220 package already installed in step 6-8)
arch-chroot "$ROOTFS" systemctl enable omaface.socket >/dev/null 2>&1 || true

# 13. Stage cryptob1/omarchy-tablet offline for TW220_USER (finished inside live session via tw220-omarchy-firstboot)
if [ ! -d "$DL/omarchy-tablet/.git" ]; then
	rm -rf "$DL/omarchy-tablet"
	git clone --depth 1 https://github.com/cryptob1/omarchy-tablet "$DL/omarchy-tablet"
fi
USER_HOME="$ROOTFS/home/$TW220_USER"
rm -rf "$USER_HOME/.local/src/omarchy-tablet"
mkdir -p "$USER_HOME/.local/src" "$USER_HOME/.local/bin" "$USER_HOME/.local/share/omarchy-tablet" \
	"$USER_HOME/.config/omarchy/plugins" "$USER_HOME/.config/hypr" \
	"$USER_HOME/.config/systemd/user" "$USER_HOME/.config/tablet-mode"
cp -a "$DL/omarchy-tablet" "$USER_HOME/.local/src/omarchy-tablet"

for b in "$DL/omarchy-tablet/bin/"*; do
	install -m755 "$b" "$USER_HOME/.local/bin/$(basename "$b")"
done
install -m644 "$DL/omarchy-tablet/sounds/tap.wav" "$USER_HOME/.local/share/omarchy-tablet/tap.wav"
install -m644 "$DL/omarchy-tablet/sounds/warm.wav" "$USER_HOME/.local/share/omarchy-tablet/warm.wav"
for p in tablet.rail tablet.screenoff; do
	rm -rf "$USER_HOME/.config/omarchy/plugins/$p"
	mkdir -p "$USER_HOME/.config/omarchy/plugins/$p"
	install -m644 "$DL/omarchy-tablet/shell/plugins/$p"/* "$USER_HOME/.config/omarchy/plugins/$p/"
done
install -m644 "$DL/omarchy-tablet/hypr/omarchy-tablet.lua" "$USER_HOME/.config/hypr/omarchy-tablet.lua"
if [ -f "$USER_HOME/.config/hypr/hyprland.lua" ] && ! grep -qF 'require("hypr.omarchy-tablet")' "$USER_HOME/.config/hypr/hyprland.lua"; then
	printf '\n-- omarchy-tablet (https://github.com/cryptob1/omarchy-tablet)\nrequire("hypr.omarchy-tablet")\n' >> "$USER_HOME/.config/hypr/hyprland.lua"
fi
if [ -f "$USER_HOME/.config/ghostty/config" ] && ! grep -qE '^[[:space:]]*scrollbar[[:space:]]*=' "$USER_HOME/.config/ghostty/config"; then
	printf '\n# omarchy-tablet: touch scrolling handled by tablet-gestures\nscrollbar = never\n' >> "$USER_HOME/.config/ghostty/config"
fi
for u in "$DL/omarchy-tablet/systemd/user/"*.service; do
	install -m644 "$u" "$USER_HOME/.config/systemd/user/$(basename "$u")"
done
printf '3499:1001   # Robo&Kala KB051 detachable pogo keyboard\n' > "$USER_HOME/.config/tablet-mode/keyboards"

mkdir -p "$USER_HOME/.local/state/omarchy/monitors"
if [ ! -f "$USER_HOME/.local/state/omarchy/monitors/settings" ] || ! grep -qE $'\tDSI-1$' "$USER_HOME/.local/state/omarchy/monitors/settings"; then
	printf '\t\t1.33333\t0\tDSI-1\n' >> "$USER_HOME/.local/state/omarchy/monitors/settings"
fi

if [ ! -f "$USER_HOME/.config/hypr/input.lua" ] || ! grep -qF 'ydotoold-virtual-device' "$USER_HOME/.config/hypr/input.lua"; then
	cat >> "$USER_HOME/.config/hypr/input.lua" <<'EOF'

-- Keep omarchy-tablet's ydotool virtual keyboard on US QWERTY regardless of physical layout.
hl.device({
  name = "ydotoold-virtual-device",
  kb_layout = "us",
  kb_variant = "",
  kb_options = "",
})
EOF
fi

chown -R "$uid:$gid" "$USER_HOME"

# 14. Build slim mkinitcpio initramfs (/etc/mkinitcpio.conf.d/90-tw220.conf is owned by tw220-support)
mkdir -p "$ROOTFS/boot"

if [ -n "$KVER" ]; then
	arch-chroot "$ROOTFS" mkinitcpio -k "$KVER" -c /etc/mkinitcpio.conf.d/90-tw220.conf -g "/boot/initramfs-$KVER.img"
	chmod 644 "$ROOTFS/boot/initramfs-$KVER.img"
	echo "--> initramfs firmware check"
	initrd_list=$(arch-chroot "$ROOTFS" lsinitcpio "/boot/initramfs-$KVER.img")
	grep -q 'qcadsp8280\.mbn' <<<"$initrd_list" || { echo "ERROR: qcadsp8280.mbn missing from initramfs" >&2; exit 1; }
	if grep -qE 'qccdsp8280\.mbn|qcslpi8280\.mbn' <<<"$initrd_list"; then
		echo "ERROR: qccdsp8280.mbn or qcslpi8280.mbn leaked into initramfs" >&2
		exit 1
	fi
	ls -lh "$ROOTFS/boot/initramfs-$KVER.img"
	echo "rootfs ready: $ROOTFS (kernel $KVER)"
else
	echo "rootfs packages ready; rerun after the kernel build for modules + initramfs"
fi

# 15. Configure runtime pacman sandbox + [tw220] repo stanza and clear package cache
SANDBOX_LINE="DisableSandboxFilesystem"
KCFG_REF="$HERE/../kernel/tw220.config"
[ -f "$KCFG_REF" ] || KCFG_REF="$HERE/../upstream/robo-kala-ntmer-tw220/kernel/tw220.config"
if [ -f "$KCFG_REF" ] && grep -q '^CONFIG_SECURITY_LANDLOCK=y$' "$KCFG_REF"; then
	SANDBOX_LINE="# Sandbox enabled on native hardware"
fi
if arch-chroot "$ROOTFS" id alpm >/dev/null 2>&1; then
	write_pacman_conf "DownloadUser = alpm" "$SANDBOX_LINE" 1
else
	write_pacman_conf "# DownloadUser = alpm" "$SANDBOX_LINE" 1
fi
rm -rf "$ROOTFS/var/cache/pacman/pkg/"* "$ROOTFS/var/cache/tw220-build" "$ROOTFS/tmp/"*
