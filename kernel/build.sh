#!/usr/bin/env bash
# Cross-compile the TW220 kernel on an x86_64 Linux / WSL2 host.
# Usage: kernel/build.sh /path/to/linux [make targets...]
#   default targets: Image modules dtbs
# Output: <tree>/out/{Image,sc8280xp-ntmer-tw220.dtb,modules/}
set -euo pipefail

TREE=${1:?usage: $0 /path/to/linux [targets]}
shift || true
TARGETS=${*:-"Image modules qcom/sc8280xp-ntmer-tw220.dtb"}
HERE=$(cd "$(dirname "$0")" && pwd)
[ -f "$HERE/VERSION" ] && source "$HERE/VERSION"
V4L2LOOPBACK_TAG=${V4L2LOOPBACK_TAG:-v0.15.4}

export ARCH=arm64 CROSS_COMPILE="${CROSS_COMPILE:-aarch64-linux-gnu-}"
cd "$TREE"

if [ ! -f .config ] || [ "$HERE/tw220.config" -nt .config ]; then
	make -s defconfig
	scripts/kconfig/merge_config.sh -m -O . .config "$HERE/tw220.config" >/dev/null
	make -s olddefconfig
	# Report fragment options that did not stick (renamed or missing symbols)
	grep -E '^CONFIG_' "$HERE/tw220.config" | while IFS= read -r line; do
		sym=${line%%=*}; want=${line#*=}
		have=$(grep -E "^$sym=" .config | cut -d= -f2- || true)
		[ "$want" = "n" ] && { [ -z "$have" ] || [ "$have" = n ]; } && continue
		[ "$have" = "$want" ] || echo "config: $sym wanted $want, got ${have:-unset}"
	done
fi

make -j"$(nproc)" $TARGETS

mkdir -p out
[ -f arch/arm64/boot/Image ] && cp arch/arm64/boot/Image out/
cp arch/arm64/boot/dts/qcom/sc8280xp-ntmer-tw220.dtb out/
if [[ " $TARGETS " == *" modules "* ]]; then
	rm -rf out/modules
	make -s INSTALL_MOD_PATH="$PWD/out/modules" INSTALL_MOD_STRIP=1 modules_install

	V4L2LOOPBACK_DIR=${V4L2LOOPBACK_DIR:-$(dirname "$TREE")/src/v4l2loopback}
	if [ ! -d "$V4L2LOOPBACK_DIR/.git" ]; then
		mkdir -p "$(dirname "$V4L2LOOPBACK_DIR")"
		rm -rf "$V4L2LOOPBACK_DIR"
		git clone --depth 1 --branch "$V4L2LOOPBACK_TAG" https://github.com/v4l2loopback/v4l2loopback.git "$V4L2LOOPBACK_DIR"
	fi
	if compgen -G "$HERE/patches-v4l2loopback/*.patch" >/dev/null; then
		git -C "$V4L2LOOPBACK_DIR" apply --check "$HERE"/patches-v4l2loopback/*.patch 2>/dev/null &&
			git -C "$V4L2LOOPBACK_DIR" apply "$HERE"/patches-v4l2loopback/*.patch || true
	fi
	make -C "$TREE" M="$V4L2LOOPBACK_DIR" -j"$(nproc)" modules
	make -s -C "$TREE" M="$V4L2LOOPBACK_DIR" INSTALL_MOD_PATH="$PWD/out/modules" INSTALL_MOD_DIR=extra INSTALL_MOD_STRIP=1 modules_install
fi
make -s kernelrelease > out/kernelrelease
echo "kernel release: $(cat out/kernelrelease)"
ls -la out
