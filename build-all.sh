#!/usr/bin/env bash
# Full pipeline on the desktop: kernel -> rootfs + initramfs -> signed UKI -> ESP -> USB image.
# Run inside WSL/Linux as root:
#   wsl -d <wsl-distro> -u root -- bash /mnt/c/<path>/robo-kala-omarchy/build-all.sh
# Env overrides: DISTRO (omarchy | opensuse | arch; default omarchy),
#   BUILD_USER (auto-detected from SUDO_USER or first UID>=1000 user),
#   RK (~BUILD_USER/rk), KEYDIR ($RK/keys), EFIDL ($RK/dl/efi),
#   PUBKEY (optional path to SSH .pub file for login),
#   IMG_SIZE (auto >=16G Omarchy / 12G openSUSE / 8G Arch),
#   EXPORT (optional Windows/Linux path for .img.xz; empty = none),
#   TW220_USER / PWHASH_FILE (Omarchy default tw220 / openSUSE login)
set -euo pipefail

detect_build_user() {
	if [ -n "${SUDO_USER:-}" ] && [ "$SUDO_USER" != "root" ]; then
		printf '%s\n' "$SUDO_USER"
		return
	fi
	local u
	u=$(awk -F: '$3 >= 1000 && $3 < 65534 && $7 !~ /(nologin|false)$/ {print $1; exit}' /etc/passwd)
	printf '%s\n' "${u:-root}"
}

P=$(cd "$(dirname "$0")" && pwd)
[ -f "$P/kernel/VERSION" ] && source "$P/kernel/VERSION"
KERNEL_TAG=${KERNEL_TAG:-v7.4-rc7}
export KERNEL_TAG V4L2LOOPBACK_TAG
BUILD_USER=${BUILD_USER:-$(detect_build_user)}
BUILD_HOME=$(getent passwd "$BUILD_USER" | cut -d: -f6 || true)
BUILD_HOME=${BUILD_HOME:-/home/$BUILD_USER}
export BUILD_USER
RK=${RK:-$BUILD_HOME/rk}
export RK
KEYDIR=${KEYDIR:-$RK/keys}
EFIDL=${EFIDL:-$RK/dl/efi}
STUB=${STUB:-$EFIDL/sd/usr/lib/systemd/boot/efi/linuxaa64.efi.stub}
export KEYDIR EFIDL STUB

PUBKEY=${PUBKEY:-}
if [ -n "$PUBKEY" ] && [ ! -f "$PUBKEY" ]; then
	echo "ERROR: PUBKEY not found: $PUBKEY" >&2
	exit 1
fi
DISTRO=${DISTRO:-omarchy}
case $DISTRO in
opensuse) ROOTFS=$RK/rootfs-suse;    PREP=prepare-rootfs-opensuse.sh; IMG=$RK/tw220-suse.img
	ESP_DIR=$RK/esp; export OS_NAME="openSUSE Tumbleweed" OS_ID=opensuse-tumbleweed; DEF_SIZE=12G ;;
arch)     ROOTFS=$RK/rootfs;         PREP=prepare-rootfs.sh;          IMG=$RK/tw220-usb.img
	ESP_DIR=$RK/esp; export OS_NAME="Arch Linux ARM" OS_ID=archarm; DEF_SIZE=8G ;;
omarchy)  ROOTFS=$RK/rootfs-omarchy; PREP=prepare-rootfs-omarchy.sh;  IMG=$RK/tw220-omarchy.img
	ESP_DIR=$RK/esp-omarchy; export OS_NAME="Omarchy" OS_ID=omarchy; DEF_SIZE="" ;;
*) echo "DISTRO must be omarchy, opensuse, or arch"; exit 1 ;;
esac
IMG_SIZE=${IMG_SIZE:-$DEF_SIZE}
EXPORT=${EXPORT-}

[ "$(id -u)" = 0 ] || { echo "run as root (wsl -u root)"; exit 1; }
as_user() {
	if [ "$BUILD_USER" = root ]; then
		bash -c "$*"
	else
		su "$BUILD_USER" -c "$*"
	fi
}

mkdir -p "$RK"
chown "$BUILD_USER:$(id -gn "$BUILD_USER")" "$RK"

echo "== checking MOK + EFI loader binaries"
if [ ! -f "$KEYDIR/MOK.key" ]; then
	echo "generating MOK in $KEYDIR"
	as_user "bash '$P/boot/make-mok.sh' '$KEYDIR'"
fi
for f in "$KEYDIR/MOK.key" "$KEYDIR/MOK.crt" "$KEYDIR/MOK.cer"; do
	[ -f "$f" ] || { echo "ERROR: missing MOK file: $f" >&2; exit 1; }
done
SHIM="$EFIDL/suse/usr/share/efi/aarch64/shim-opensuse.efi"
MM="$EFIDL/suse/usr/share/efi/aarch64/MokManager.efi"
SDBOOT="$EFIDL/sd/usr/lib/systemd/boot/efi/systemd-bootaa64.efi"
missing_efi=()
for f in "$STUB" "$SHIM" "$MM" "$SDBOOT"; do
	[ -f "$f" ] || missing_efi+=("$f")
done
if (( ${#missing_efi[@]} > 0 )); then
	echo "ERROR: missing EFI loader binaries under EFIDL=$EFIDL:" >&2
	printf '  %s\n' "${missing_efi[@]}" >&2
	echo "Extract systemd-boot-efi (arm64) -> $EFIDL/sd and openSUSE shim/MokManager -> $EFIDL/suse (see README.md)." >&2
	exit 1
fi

echo "== patches + kernel ($KERNEL_TAG)"
if [ ! -d "$RK/linux/.git" ]; then
	echo "cloning Linux $KERNEL_TAG into $RK/linux"
	if ! as_user "git clone --depth 1 --branch '$KERNEL_TAG' https://git.kernel.org/pub/scm/linux/kernel/git/stable/linux.git '$RK/linux' 2>/dev/null"; then
		as_user "git clone --depth 1 --branch '$KERNEL_TAG' https://git.kernel.org/pub/scm/linux/kernel/git/torvalds/linux.git '$RK/linux'"
	fi
fi
KSRC="$P/kernel"
[ -d "$KSRC" ] || KSRC="$P/upstream/robo-kala-ntmer-tw220/kernel"
as_user "bash '$KSRC/apply-patches.sh' '$RK/linux'"
as_user "bash '$KSRC/build.sh' '$RK/linux'" > "$RK/build.log" 2>&1 || { tail -30 "$RK/build.log"; exit 1; }
KVER=$(cat "$RK/linux/out/kernelrelease")
echo "kernel $KVER"

echo "== rootfs (snapshot copy so edits during a run can't break it)"
snap=$(mktemp -d)
cp -a "$P/rootfs" "$snap/rootfs"
cp -a "$P/pkg" "$snap/pkg"
cp -a "$P/scripts" "$snap/scripts"
mkdir -p "$snap/kernel"
cp -a "$P/kernel/VERSION" "$P/kernel/tw220.config" "$snap/kernel/" 2>/dev/null || true
ln -s "$P/upstream" "$snap/upstream"
ln -s "$P/firmware" "$snap/firmware"
pub=""
if [ -n "$PUBKEY" ]; then
	pub=$(mktemp)
	cp "$PUBKEY" "$pub"
fi
bash "$snap/rootfs/$PREP" "$ROOTFS" "$RK/linux/out" "$pub" > "$RK/rootfs.log" 2>&1 || {
	tail -40 "$RK/rootfs.log"; rm -rf "$snap" "$pub"; exit 1; }
grep -E "WARNING|ERROR|optional package|Skipped unavailable" "$RK/rootfs.log" || true
rm -rf "$snap" "$pub"

echo "== UKI + ESP"
if [ "$DISTRO" = omarchy ]; then
	UKI_USB="$RK/tw220-$KVER-omarchy-usb.efi"
	UKI_INT="$RK/tw220-$KVER-omarchy-internal.efi"
	as_user "OS_NAME='$OS_NAME' OS_ID='$OS_ID' bash '$P/boot/make-uki.sh' '$RK/linux/out' '$ROOTFS/boot/initramfs-$KVER.img' '$UKI_USB'"
	as_user "ROOT=PARTLABEL=tw220-linux OS_NAME='$OS_NAME internal' OS_ID='$OS_ID' bash '$P/boot/make-uki.sh' '$RK/linux/out' '$ROOTFS/boot/initramfs-$KVER.img' '$UKI_INT'"
	install -Dm644 -o root -g root "$UKI_INT" "$ROOTFS/usr/share/tw220/tw220-omarchy-internal.efi"
	if [ -z "$IMG_SIZE" ]; then
		rootfs_mb=$(du -sm "$ROOTFS" | cut -f1)
		calc_gb=$(( (rootfs_mb + 4608 + 1023) / 1024 ))
		[ "$calc_gb" -ge 16 ] || calc_gb=16
		IMG_SIZE="${calc_gb}G"
	fi
else
	UKI_USB="$RK/tw220-$KVER.efi"
	UKI_INT="$RK/tw220-$KVER-internal.efi"
	as_user "OS_NAME='$OS_NAME' OS_ID='$OS_ID' bash '$P/boot/make-uki.sh' '$RK/linux/out' '$ROOTFS/boot/initramfs-$KVER.img' '$UKI_USB'"
	# Same kernel and initramfs for the internal install (partition label tw220-linux,
	# see BRINGUP.md section E). Installed as EFI\Linux\tw220-opensuse-internal.efi.
	as_user "ROOT=PARTLABEL=tw220-linux OS_NAME='$OS_NAME internal' OS_ID='$OS_ID' bash '$P/boot/make-uki.sh' '$RK/linux/out' '$ROOTFS/boot/initramfs-$KVER.img' '$UKI_INT'"
fi
rm -rf "$ESP_DIR"
as_user "bash '$P/boot/make-esp.sh' '$ESP_DIR' '$UKI_USB'" >/dev/null

echo "== image ($IMG_SIZE)"
bash "$P/rootfs/make-image.sh" "$IMG" "$ESP_DIR" "$ROOTFS" "$IMG_SIZE" | tail -4
if [ -n "$EXPORT" ]; then
	xz -T0 -3 -k -f -c "$IMG" > "$EXPORT"
	sha256sum "$EXPORT"
fi
