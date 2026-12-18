#!/usr/bin/env bash
# Assemble the ESP files. The same shim/MokManager/systemd-boot/cert set goes
# in two places:
#   EFI/BOOT/   removable-media layout (BOOTAA64.EFI) for other machines
#   EFI/tw220/  internal-ESP layout (shimaa64.efi). The TW220 firmware does not
#               boot USB media and ignores BootNext, so on the tablet these are
#               copied to the internal ESP by boot/install-internal-esp.ps1.
#   EFI/Linux/*.efi        signed UKIs (systemd-boot finds them automatically)
#   loader/loader.conf
# shim: openSUSE shim 16.1 reduced to its Microsoft UEFI CA 2023 signature only,
# because the TW220 firmware checks only the first signature (see
# boot/shim-keep-signature.py).
# Usage: boot/make-esp.sh <esp-staging-dir> <uki.efi>...
set -euo pipefail

ESP=${1:?esp staging dir}
shift
KEYDIR=${KEYDIR:-$HOME/rk/keys}
EFIDL=${EFIDL:-$HOME/rk/dl/efi}
SHIM=$EFIDL/suse/usr/share/efi/aarch64/shim-opensuse.efi
MM=$EFIDL/suse/usr/share/efi/aarch64/MokManager.efi
SDBOOT=$EFIDL/sd/usr/lib/systemd/boot/efi/systemd-bootaa64.efi

HERE=$(cd "$(dirname "$0")" && pwd)
mkdir -p "$ESP/EFI/BOOT" "$ESP/EFI/tw220" "$ESP/EFI/Linux" "$ESP/loader"
# Signature #2 (index 1) is Microsoft UEFI CA 2023; check before trusting it.
python3 -I "$HERE/shim-keep-signature.py" "$SHIM" "$ESP/EFI/tw220/shimaa64.efi" 1
sbverify --list "$ESP/EFI/tw220/shimaa64.efi" | grep -q 'CN=Microsoft UEFI CA 2023' ||
	{ echo "kept shim signature is not the Microsoft UEFI CA 2023 one" >&2; exit 1; }
install -m644 "$MM" "$ESP/EFI/tw220/MokManager.efi"
sbsign --key "$KEYDIR/MOK.key" --cert "$KEYDIR/MOK.crt" \
	--output "$ESP/EFI/tw220/grub.efi" "$SDBOOT"
install -m644 "$KEYDIR/MOK.cer" "$ESP/EFI/tw220/TW220-MOK.cer"
cp "$ESP/EFI/tw220/shimaa64.efi" "$ESP/EFI/BOOT/BOOTAA64.EFI"
cp "$ESP/EFI/tw220/MokManager.efi" "$ESP/EFI/tw220/grub.efi" "$ESP/EFI/tw220/TW220-MOK.cer" "$ESP/EFI/BOOT/"

for uki in "$@"; do
	install -m644 "$uki" "$ESP/EFI/Linux/"
done

cat > "$ESP/loader/loader.conf" <<'EOF'
timeout 10
console-mode keep
editor yes
EOF

find "$ESP" -type f | sort
