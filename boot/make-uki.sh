#!/usr/bin/env bash
# Build and sign a Unified Kernel Image (kernel + DTB + initramfs + cmdline).
# Usage: boot/make-uki.sh <kernel-out-dir> <initramfs> <output.efi> [extra cmdline...]
#   <kernel-out-dir> is the out/ folder kernel/build.sh produces (Image + dtb).
# Env: KEYDIR (default ~/rk/keys), STUB (arm64 systemd stub), ROOT (root= spec)
#      IGNORE_UNUSED (default empty; native msm + patch 0038 boot cleanly and
#        enter AOSD deep sleep without clk_ignore_unused/pd_ignore_unused; set
#        "clk_ignore_unused pd_ignore_unused" only for early efifb bring-up),
#      DEBUG_ARGS (default empty for quiet logs; e.g.
#        "drm.debug=0x1e log_buf_len=16M"), OS_NAME/OS_ID (menu title)
set -euo pipefail

OUT=${1:?kernel out dir}
INITRD=${2:?initramfs}
UKI=${3:?output .efi}
shift 3
KEYDIR=${KEYDIR:-$HOME/rk/keys}
STUB=${STUB:-$HOME/rk/dl/efi/sd/usr/lib/systemd/boot/efi/linuxaa64.efi.stub}
ROOT=${ROOT:-PARTLABEL=tw220-root}

# Release cmdline:
#  IGNORE_UNUSED                      - empty by default; native msm + patch 0038 (adreno-gmu)
#                                       boot and enter AOSD cleanly without clk_ignore_unused or
#                                       pd_ignore_unused. Pass IGNORE_UNUSED="clk_ignore_unused
#                                       pd_ignore_unused" only if needed for early efifb bring-up.
#  arm64.nopauth efi=noruntime        - same as gaokun3 (sc8280xp firmware quirks)
#  DEBUG_ARGS                         - empty by default; override for DRM/boot debugging
IGNORE_UNUSED=${IGNORE_UNUSED-}
DEBUG_ARGS=${DEBUG_ARGS-}
CMDLINE="root=$ROOT rw rootwait console=tty0 $IGNORE_UNUSED arm64.nopauth efi=noruntime $DEBUG_ARGS $*"
CMDLINE=$(echo $CMDLINE)

KREL=$(cat "$OUT/kernelrelease" 2>/dev/null || echo unknown)
# Menu title in systemd-boot. Without this ukify uses the build host's
# /etc/os-release (Debian in WSL).
OS_NAME=${OS_NAME:-Arch Linux ARM}
OS_ID=${OS_ID:-archarm}
OSREL=$(printf 'NAME="%s"\nID=%s\nPRETTY_NAME="%s (TW220, %s)"\n' "$OS_NAME" "$OS_ID" "$OS_NAME" "$KREL")

UNSIGNED=$(mktemp --suffix=.efi)
trap 'rm -f "$UNSIGNED"' EXIT

ukify build \
	--stub "$STUB" \
	--efi-arch aa64 \
	--linux "$OUT/Image" \
	--devicetree "$OUT/sc8280xp-ntmer-tw220.dtb" \
	--initrd "$INITRD" \
	--cmdline "$CMDLINE" \
	--uname "$KREL" \
	--os-release "$OSREL" \
	--output "$UNSIGNED"

sbsign --key "$KEYDIR/MOK.key" --cert "$KEYDIR/MOK.crt" --output "$UKI" "$UNSIGNED"
sbverify --cert "$KEYDIR/MOK.crt" "$UKI"
echo "cmdline: $CMDLINE"
