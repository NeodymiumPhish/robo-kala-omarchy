#!/usr/bin/env bash
# Build a bootable GPT disk image for a USB drive: ESP (FAT32) + root (ext4).
# No loop devices or mounts needed (mke2fs -d + mtools), so it runs in WSL.
# Run as root (so file ownership in the rootfs is preserved).
#
# Usage: rootfs/make-image.sh <out.img> <esp-staging-dir> <rootfs-dir> [size]
#   size defaults to 8G; ESP is 512 MiB. Partition labels: tw220-esp, tw220-root
set -euo pipefail

IMG=${1:?out.img}
ESPDIR=${2:?esp staging dir}
ROOTFS=${3:?rootfs dir}
SIZE=${4:-8G}

[ "$(id -u)" = 0 ] || { echo "run as root"; exit 1; }

ESP_MIB=512
START_MIB=1
TOTAL_MIB=$(( $(numfmt --from=iec "$SIZE") / 1048576 ))
ROOT_MIB=$(( TOTAL_MIB - START_MIB - ESP_MIB - 1 ))   # leave 1 MiB for the backup GPT

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

# ESP
mkfs.vfat -F 32 -n TW220-ESP -C "$tmp/esp.img" $(( ESP_MIB * 1024 )) >/dev/null
( cd "$ESPDIR" && mcopy -s -i "$tmp/esp.img" ./* ::/ )

# Root (populated straight from the directory)
mkfs.ext4 -q -L tw220-root -d "$ROOTFS" "$tmp/root.img" "${ROOT_MIB}M"

# Assemble
rm -f "$IMG"
truncate -s "$SIZE" "$IMG"
sgdisk -Z "$IMG" >/dev/null
sgdisk \
	-n 1:${START_MIB}M:+${ESP_MIB}M -t 1:ef00 -c 1:tw220-esp \
	-n 2:0:+${ROOT_MIB}M           -t 2:8305 -c 2:tw220-root \
	"$IMG" >/dev/null
dd if="$tmp/esp.img"  of="$IMG" bs=1M seek=$START_MIB conv=notrunc,sparse status=none
dd if="$tmp/root.img" of="$IMG" bs=1M seek=$(( START_MIB + ESP_MIB )) conv=notrunc,sparse status=none
sgdisk -p "$IMG"
echo "image: $IMG"
