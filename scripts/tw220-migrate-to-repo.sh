#!/usr/bin/env bash
# Migrate an existing TW220 Omarchy install onto the pacman-managed [tw220] repository
# (linux-tw220, tw220-support, tw220-sensors, wvkbd-mobintl, omaface-tw220, tw220-keyring).
#
# Preserves enrolled omaFace data (/var/lib/omaface), /etc/omaface/config, user configs,
# and Windows EFI partitions. Safe to re-run.
#
# Usage:
#   sudo bash scripts/tw220-migrate-to-repo.sh [options]
# Options:
#   --testing               Subscribe to repo-testing-aarch64 instead of repo-stable-aarch64
#   --local-repo <dir>      Install from a local repo directory instead of GitHub Releases
#   --mok-dir <dir>         Import an existing enrolled MOK.key + MOK.crt into /etc/tw220/keys
#   --skip-uki              Skip rebuilding the UKI at the end
#   --yes                   Non-interactive confirmation
set -euo pipefail

[ "$(id -u)" = 0 ] || { echo "run with sudo: sudo $0 $*" >&2; exit 1; }

CHANNEL="stable"
LOCAL_REPO=""
MOK_DIR=""
SKIP_UKI=0
YES=0
REPO_OWNER="${TW220_REPO_OWNER:-NeodymiumPhish}"
REPO_NAME="${TW220_REPO_NAME:-robo-kala-omarchy}"

while (($#)); do
	case "$1" in
	--testing)    CHANNEL="testing" ;;
	--local-repo) LOCAL_REPO=${2:?--local-repo requires a directory}; shift ;;
	--mok-dir)    MOK_DIR=${2:?--mok-dir requires a directory}; shift ;;
	--skip-uki)   SKIP_UKI=1 ;;
	--yes)        YES=1 ;;
	-h|--help)
		sed -n '2,15p' "$0"
		exit 0
		;;
	*) echo "unknown option: $1" >&2; exit 2 ;;
	esac
	shift
done

if [ -n "$LOCAL_REPO" ]; then
	LOCAL_REPO=$(cd "$LOCAL_REPO" && pwd)
	REPO_URL="file://${LOCAL_REPO}"
else
	REPO_URL="https://github.com/${REPO_OWNER}/${REPO_NAME}/releases/download/repo-${CHANNEL}-\$arch"
fi

echo "TW220 -> [tw220] pacman repository migration"
echo "  Repository URL : $REPO_URL"
echo "  Running kernel : $(uname -r)"
echo "  Root device    : $(findmnt -n -o SOURCE / || echo unknown)"
echo
if [ "$YES" != 1 ]; then
	read -r -p "Continue migration? [y/N] " ans
	case "${ans:-n}" in
	y|Y|yes|YES) ;;
	*) echo "aborted"; exit 1 ;;
	esac
fi

# 1. Back up pacman.conf and current ESP UKIs
BAK="/var/backups/tw220-migration-$(date +%Y%m%d-%H%M%S)"
mkdir -p "$BAK"
cp -a /etc/pacman.conf "$BAK/pacman.conf"
if [ -d /efi/EFI/Linux ]; then
	mkdir -p "$BAK/efi-linux"
	cp -a /efi/EFI/Linux/*.efi "$BAK/efi-linux/" 2>/dev/null || true
fi
echo "==> Backups saved to $BAK"

# 2. Update /etc/pacman.conf: expand IgnorePkg and configure [tw220]
WANT_IGNORE="linux-aarch64 linux-omarchy linux-omarchy-headers linux-omarchy-dtbs linux-omarchy-efi-signed linux-omarchy-v4l2loopback"
if grep -qE '^[[:space:]]*IgnorePkg[[:space:]]*=' /etc/pacman.conf; then
	sed -i -E "s|^[[:space:]]*IgnorePkg[[:space:]]*=.*|IgnorePkg = ${WANT_IGNORE}|" /etc/pacman.conf
else
	sed -i "/^\[options\]/a IgnorePkg = ${WANT_IGNORE}" /etc/pacman.conf
fi

# Determine SigLevel: Required when signed DB exists, Optional DatabaseOptional for unsigned local testing
SIG_LEVEL="Optional DatabaseOptional"
if [ -n "$LOCAL_REPO" ] && [ -f "$LOCAL_REPO/tw220.db.sig" ]; then
	SIG_LEVEL="Required DatabaseOptional"
elif [ -z "$LOCAL_REPO" ]; then
	# Check whether the remote repo publishes a .sig (and whether tw220 keyring is already populated)
	if curl -fsI "${REPO_URL/\$arch/aarch64}/tw220.db.sig" >/dev/null 2>&1; then
		SIG_LEVEL="Required DatabaseOptional"
	fi
fi

# Replace or append [tw220] section cleanly
python3 - /etc/pacman.conf "$REPO_URL" "$SIG_LEVEL" <<'PY'
import re, sys
from pathlib import Path

conf_path = Path(sys.argv[1])
url = sys.argv[2]
sig = sys.argv[3]
text = conf_path.read_text(encoding="utf-8")

# Remove any existing [tw220] block
text = re.sub(r"(?ms)^\s*\[tw220\]\s*\n.*?(?=^\s*\[|\Z)", "", text).rstrip() + "\n"

block = f"\n[tw220]\nSigLevel = {sig}\nServer = {url}\n"
# Insert right before [omarchy] if present, otherwise append
m = re.search(r"(?m)^\[omarchy\]\s*$", text)
if m:
    text = text[:m.start()] + block.lstrip("\n") + "\n" + text[m.start():]
else:
    text = text + block

conf_path.write_text(text, encoding="utf-8")
PY

# 3. Bootstrap tw220 GPG key if published and repo is signed
if [ "$SIG_LEVEL" = "Required DatabaseOptional" ]; then
	KEY_URL="https://raw.githubusercontent.com/${REPO_OWNER}/${REPO_NAME}/main/pkg/tw220-keyring/tw220.gpg"
	TMP_KEY=$(mktemp)
	if curl -fsSL "$KEY_URL" -o "$TMP_KEY" && [ -s "$TMP_KEY" ]; then
		pacman-key --add "$TMP_KEY" >/dev/null
		for fpr in $(gpg --homedir /etc/pacman.d/gnupg --with-colons --show-keys "$TMP_KEY" 2>/dev/null | awk -F: '/^fpr:/{print $10}'); do
			pacman-key --lsign-key "$fpr" >/dev/null 2>&1 || true
		done
	fi
	rm -f "$TMP_KEY"
fi

# 4. Sync repo databases
echo "==> Syncing pacman databases"
pacman -Sy --noconfirm

# 5. Remove legacy unpackaged /usr/local/ copies & legacy hooks so packaged /usr binaries take precedence
#    (keeps /etc/omaface/config and /var/lib/omaface enrolled faces completely intact!)
echo "==> Cleaning up legacy unpackaged /usr/local/ TW220 files"
if [ -d /usr/local/lib/omaface ]; then
	cp -a /etc/omaface/config "$BAK/omaface-config" 2>/dev/null || true
	rm -rf /usr/local/lib/omaface /usr/local/share/omaface /usr/local/src/omaface \
		/usr/local/bin/omaface /etc/pacman.d/hooks/omaface.hook \
		/etc/systemd/system/omaface.socket /etc/systemd/system/omaface@.service \
		/etc/systemd/system/omaface@.service.d \
		/etc/tmpfiles.d/omaface.conf
fi
rm -f /usr/local/bin/wvkbd-mobintl \
	/usr/local/bin/hexagonrpcd \
	/usr/local/libexec/iio-sensor-proxy \
	/usr/local/bin/tw220-* \
	/etc/pacman.d/hooks/95-tw220-monitor-scales.hook \
	/etc/pacman.d/hooks/95-tw220-uki.hook \
	/etc/systemd/system/tw220-cdsp.service \
	/etc/systemd/system/tw220-slpi.service \
	/etc/systemd/system/hexagonrpcd-sdsp.service \
	/etc/systemd/system/tw220-ir-camera.service \
	/etc/systemd/system/iio-sensor-proxy.service.d/10-local-ssc.conf \
	/etc/systemd/user/tw220-back-camera-relay.service \
	/etc/systemd/user/tw220-back-camera-guard.service
rm -f /usr/local/lib/libhexagonrpc* /usr/local/lib/libssc* \
	/usr/local/lib/pkgconfig/hexagonrpc* /usr/local/lib/pkgconfig/libssc* \
	/usr/local/lib/systemd/system/hexagonrpcd-*.service
rm -rf /usr/local/libexec/hexagonrpc
ldconfig

# 6. Install the full [tw220] package suite
PKGS=(linux-tw220 tw220-support tw220-sensors wvkbd-mobintl omaface-tw220)
if pacman -Si tw220/tw220-keyring >/dev/null 2>&1; then
	PKGS+=(tw220-keyring)
fi

# --overwrite handles the one-time handoff of previously unpackaged TW220 files
# (existing /usr/lib/modules/*tw220*, /usr/share/alsa/ucm2/Ntmer/*, tunings, udev rules)
echo "==> Installing [tw220] packages: ${PKGS[*]}"
pacman -S --noconfirm --needed \
	--overwrite '/usr/lib/modules/*tw220*/*' \
	--overwrite '/usr/share/alsa/ucm2/Ntmer/*' \
	--overwrite '/usr/share/alsa/ucm2/conf.d/sc8280xp/NtmerCorporation-TW220*' \
	--overwrite '/usr/share/omarchy/default/audio/tunings/ntmer-tw220/*' \
	--overwrite '/usr/share/omarchy/default/camera/tunings/ntmer-tw220/*' \
	--overwrite '/usr/share/tw220/*' \
	--overwrite '/etc/mkinitcpio.conf.d/90-tw220.conf' \
	--overwrite '/etc/wireplumber/wireplumber.conf.d/50-tw220-cameras.conf' \
	--overwrite '/etc/omaface/config' \
	--overwrite '/etc/udev/rules.d/*tw220*' \
	--overwrite '/etc/modules-load.d/tw220-*' \
	--overwrite '/etc/modprobe.d/tw220-*' \
	--overwrite '/etc/systemd/zram-generator.conf' \
	--overwrite '/usr/share/polkit-1/actions/local.omaface.policy' \
	--overwrite '/usr/share/sddm/themes/omaface/*' \
	--overwrite '/usr/share/applications/omaface.desktop' \
	--overwrite '/usr/share/icons/hicolor/scalable/apps/omaface.svg' \
	"${PKGS[@]}"

# Restore preserved omaface config if pacman created a .pacnew or touched it
if [ -f "$BAK/omaface-config" ]; then
	install -Dm644 "$BAK/omaface-config" /etc/omaface/config
fi

# Update any existing PAM / polkit references from legacy /usr/local/lib/omaface -> /usr/lib/omaface
for pamf in /etc/pam.d/sudo /etc/pam.d/polkit-1 /etc/pam.d/hyprlock /etc/pam.d/sddm /etc/pam.d/greetd; do
	[ -f "$pamf" ] && sed -i 's|/usr/local/lib/omaface/omaface-pam|/usr/lib/omaface/omaface-pam|g' "$pamf"
done

systemctl daemon-reload || true
systemctl enable --now omaface.socket >/dev/null 2>&1 || true

# 7. Configure /etc/tw220/uki.conf and local MOK
if [ -n "$MOK_DIR" ]; then
	tw220-mok-init --import "$MOK_DIR"
fi

if [ "$SKIP_UKI" != 1 ]; then
	if [ -f /etc/tw220/keys/MOK.key ] && [ -f /etc/tw220/keys/MOK.crt ]; then
		echo "==> Rebuilding and signing UKI with local MOK"
		tw220-rebuild-uki
	else
		echo
		echo "NOTE: /etc/tw220/keys/MOK.key is not set up yet, so your existing UKI was left untouched."
		echo "  To finish enabling automatic signed UKI updates on every 'omarchy update':"
		echo "    - Reuse your already-enrolled build MOK: sudo tw220-mok-init --import /path/to/keys"
		echo "    - Or generate a new per-device MOK:      sudo tw220-mok-init"
		echo "  Then run: sudo tw220-rebuild-uki"
	fi
fi

echo
echo "==> Verification:"
pacman -Q "${PKGS[@]}"
if pacman -Qo "/usr/lib/modules/$(uname -r)/modules.builtin" >/dev/null 2>&1; then
	echo "OK: running kernel modules.builtin is owned by $(pacman -Qoq "/usr/lib/modules/$(uname -r)/modules.builtin")"
else
	echo "NOTE: running kernel ($(uname -r)) differs from newly installed linux-tw220; reboot once UKI is updated."
fi
echo "Migration complete. Future updates run automatically via 'omarchy update'."
