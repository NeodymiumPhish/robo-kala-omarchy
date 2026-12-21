#!/usr/bin/env bash
# Build native aarch64 TW220 userspace packages (tw220-sensors, wvkbd-mobintl, omaface-tw220)
# inside an Arch Linux ARM chroot (using qemu-user-static on x86_64) and pack them as
# Arch .pkg.tar.zst files via pkg/make-arch-pkg.py.
#
# Usage:
#   sudo pkg/build-userspace-pkgs.sh <arm64-chroot-dir> <out-repo-dir> [pkg...]
#   pkg filter (default: all): tw220-sensors wvkbd-mobintl omaface-tw220
# Env:
#   DL, SRC, PACKAGER, GPG_KEY
set -euo pipefail

[ "$(id -u)" = 0 ] || { echo "run as root (arch-chroot required)" >&2; exit 1; }

CHROOT=${1:?usage: $0 <arm64-chroot-dir> <out-repo-dir> [pkgs...]}
OUT_DIR=${2:?usage: $0 <arm64-chroot-dir> <out-repo-dir> [pkgs...]}
shift 2
WANT_PKGS=("$@")
if (( ${#WANT_PKGS[@]} == 0 )); then
	WANT_PKGS=(tw220-sensors wvkbd-mobintl omaface-tw220)
fi

HERE=$(cd "$(dirname "$0")" && pwd)
REPO_ROOT=$(cd "$HERE/.." && pwd)

# shellcheck disable=SC1091
source "$REPO_ROOT/kernel/VERSION"

BUILD_USER=${BUILD_USER:-${SUDO_USER:-$(awk -F: '$3 >= 1000 && $3 < 65534 && $7 !~ /(nologin|false)$/ {print $1; exit}' /etc/passwd)}}
BUILD_HOME=$(getent passwd "${BUILD_USER:-root}" | cut -d: -f6 || echo /root)
RK=${RK:-$BUILD_HOME/rk}
DL=${DL:-$RK/dl}
SRC=${SRC:-$RK/src}
PACKAGER=${PACKAGER:-"TW220 Omarchy Maintainer <tw220@localhost>"}
GPG_KEY=${GPG_KEY:-}

want_pkg() {
	local p
	for p in "${WANT_PKGS[@]}"; do
		[ "$p" = "$1" ] && return 0
	done
	return 1
}

mkdir -p "$OUT_DIR" "$DL" "$SRC"

RESOLV_LINK_TARGET=""
DID_BIND=0
cleanup() {
	set +e
	rm -rf "$CHROOT/var/cache/tw220-pkgbuild"
	if [ -f "$CHROOT/etc/resolv.conf" ] && grep -qs "tw220-pkgbuild temporary" "$CHROOT/etc/resolv.conf"; then
		rm -f "$CHROOT/etc/resolv.conf"
		[ -n "$RESOLV_LINK_TARGET" ] && ln -s "$RESOLV_LINK_TARGET" "$CHROOT/etc/resolv.conf"
	fi
	if [ "$DID_BIND" = 1 ] && mountpoint -q "$CHROOT"; then
		umount -R "$CHROOT" 2>/dev/null || true
	fi
}
trap cleanup EXIT

if ! mountpoint -q "$CHROOT"; then
	mount --bind "$CHROOT" "$CHROOT"
	DID_BIND=1
fi
if [ -L "$CHROOT/etc/resolv.conf" ] && [ ! -e "$CHROOT/etc/resolv.conf" ]; then
	RESOLV_LINK_TARGET=$(readlink "$CHROOT/etc/resolv.conf")
	rm -f "$CHROOT/etc/resolv.conf"
fi
if [ ! -e "$CHROOT/etc/resolv.conf" ]; then
	cp -L /etc/resolv.conf "$CHROOT/etc/resolv.conf"
	echo "# tw220-pkgbuild temporary" >> "$CHROOT/etc/resolv.conf"
fi

gpg_args=()
[ -n "$GPG_KEY" ] && gpg_args+=(--gpg-key "$GPG_KEY")

WORK="$CHROOT/var/cache/tw220-pkgbuild"
rm -rf "$WORK"
mkdir -p "$WORK"

# ---------------------------------------------------------------------------
# 1. tw220-sensors (hexagonrpc + libssc + SSC-enabled iio-sensor-proxy)
# ---------------------------------------------------------------------------
if want_pkg tw220-sensors; then
	echo "==> Building tw220-sensors (${TW220_SENSORS_PKGVER}-${TW220_SENSORS_PKGREL})"
	declare -A sensor_repos=(
		[hexagonrpc]="https://github.com/linux-msm/hexagonrpc.git"
		[iio-sensor-proxy]="https://gitlab.freedesktop.org/hadess/iio-sensor-proxy.git"
	)
	mkdir -p "$WORK/sensors-src" "$WORK/sensors-stage"
	for repo in hexagonrpc iio-sensor-proxy; do
		if [ ! -d "$SRC/$repo/.git" ]; then
			rm -rf "$SRC/$repo"
			if [ "$repo" = iio-sensor-proxy ]; then
				git clone --depth 1 --branch "${IIO_SENSOR_PROXY_TAG:-3.9}" "${sensor_repos[$repo]}" "$SRC/$repo"
			else
				git clone --depth 1 "${sensor_repos[$repo]}" "$SRC/$repo"
			fi
		fi
		cp -a "$SRC/$repo" "$WORK/sensors-src/$repo"
		rm -rf "$WORK/sensors-src/$repo/build"
	done

	arch-chroot "$CHROOT" /bin/bash -euo pipefail <<'CHROOT_EOF'
STAGE=/var/cache/tw220-pkgbuild/sensors-stage
SRCROOT=/var/cache/tw220-pkgbuild/sensors-src
rm -rf "$STAGE"
mkdir -p "$STAGE"

cd "$SRCROOT/hexagonrpc"
meson setup build --prefix=/usr --libdir=lib --buildtype=release
DESTDIR="$STAGE" ninja -C build install

# Arch Linux ARM already packages libssc; build SSC-enabled iio-sensor-proxy against system libssc
# into /usr/lib/tw220/iio-sensor-proxy so it coexists cleanly with both libssc and stock iio-sensor-proxy.
cd "$SRCROOT/iio-sensor-proxy"
meson setup build --prefix=/usr --libdir=lib --libexecdir=lib/tw220 --buildtype=release \
	-Dssc-support=enabled -Dgtk-tests=false -Dgtk_doc=false -Dtests=false
ninja -C build src/iio-sensor-proxy
install -Dm0755 build/src/iio-sensor-proxy "$STAGE/usr/lib/tw220/iio-sensor-proxy"

# Drop upstream generic hexagonrpcd systemd units; tw220-support ships the TW220-specific
# hexagonrpcd-sdsp.service (-R /usr/share/qcom/sc8280xp/Ntmer/tw220).
rm -rf "$STAGE/usr/lib/systemd"
find "$STAGE/usr/bin" "$STAGE/usr/lib" -maxdepth 2 -type f -executable -exec strip --strip-unneeded {} + 2>/dev/null || true
CHROOT_EOF

	python3 "$HERE/make-arch-pkg.py" \
		--root "$WORK/sensors-stage" \
		--out-dir "$OUT_DIR" \
		--pkgname tw220-sensors \
		--pkgbase tw220-sensors \
		--pkgver "$TW220_SENSORS_PKGVER" \
		--pkgrel "$TW220_SENSORS_PKGREL" \
		--pkgdesc "Qualcomm SSC sensor daemon (hexagonrpc + SSC-enabled iio-sensor-proxy) for TW220" \
		--url "https://github.com/${TW220_REPO_OWNER}/${TW220_REPO_NAME}" \
		--arch aarch64 \
		--packager "$PACKAGER" \
		--license GPL-3.0-or-later \
		--depend iio-sensor-proxy \
		--depend libssc \
		--depend json-c \
		--depend libgudev \
		--depend glib2 \
		--depend polkit \
		"${gpg_args[@]}"
fi

# ---------------------------------------------------------------------------
# 2. wvkbd-mobintl
# ---------------------------------------------------------------------------
if want_pkg wvkbd-mobintl; then
	echo "==> Building wvkbd-mobintl (${WVKBD_MOBINTL_PKGVER}-${WVKBD_MOBINTL_PKGREL})"
	if [ ! -d "$DL/wvkbd/.git" ]; then
		rm -rf "$DL/wvkbd"
		git clone --depth 1 https://github.com/jjsullivan5196/wvkbd "$DL/wvkbd"
	fi
	mkdir -p "$WORK/wvkbd-stage"
	cp -a "$DL/wvkbd" "$WORK/wvkbd-src"

	arch-chroot "$CHROOT" /bin/bash -euo pipefail <<'CHROOT_EOF'
cd /var/cache/tw220-pkgbuild/wvkbd-src
make LAYOUT=mobintl clean wvkbd-mobintl
install -Dm0755 wvkbd-mobintl /var/cache/tw220-pkgbuild/wvkbd-stage/usr/bin/wvkbd-mobintl
strip --strip-unneeded /var/cache/tw220-pkgbuild/wvkbd-stage/usr/bin/wvkbd-mobintl || true
CHROOT_EOF

	python3 "$HERE/make-arch-pkg.py" \
		--root "$WORK/wvkbd-stage" \
		--out-dir "$OUT_DIR" \
		--pkgname wvkbd-mobintl \
		--pkgbase wvkbd-mobintl \
		--pkgver "$WVKBD_MOBINTL_PKGVER" \
		--pkgrel "$WVKBD_MOBINTL_PKGREL" \
		--pkgdesc "Wayland on-screen keyboard (mobintl layout) for omarchy-tablet on TW220" \
		--url "https://github.com/jjsullivan5196/wvkbd" \
		--arch aarch64 \
		--packager "$PACKAGER" \
		--license GPL-3.0-or-later \
		--depend wayland \
		--depend cairo \
		--depend pango \
		--depend libxkbcommon \
		--provides wvkbd \
		"${gpg_args[@]}"
fi

# ---------------------------------------------------------------------------
# 3. omaface-tw220 (L0adn9/omaface + TW220 V4L2_CAP_VIDEO_CAPTURE_MPLANE patch)
# ---------------------------------------------------------------------------
if want_pkg omaface-tw220; then
	echo "==> Building omaface-tw220 (${OMAFACE_TW220_PKGVER}-${OMAFACE_TW220_PKGREL})"
	if [ ! -d "$DL/omaface/.git" ]; then
		rm -rf "$DL/omaface"
		if ! git clone --depth 1 --branch "$OMAFACE_TW220_TAG" https://github.com/L0adn9/omaface "$DL/omaface" 2>/dev/null; then
			git clone --depth 1 https://github.com/L0adn9/omaface "$DL/omaface"
		fi
	fi
	mkdir -p "$DL/omaface-models"
	cp "$DL/omaface/models/SHA256SUMS" "$DL/omaface-models/"
	while read -r sum name; do
		[ -n "$sum" ] || continue
		if [ ! -f "$DL/omaface-models/$name" ] || [ "$(sha256sum "$DL/omaface-models/$name" | cut -d' ' -f1)" != "$sum" ]; then
			url=$(awk -v n="$name" '$1 == n { print $2 }' "$DL/omaface/models/URLS")
			[ -n "$url" ] || { echo "missing URL for omaface model $name" >&2; exit 1; }
			echo "Downloading omaFace model $name..."
			curl -fsSL "$url" -o "$DL/omaface-models/$name.part"
			mv "$DL/omaface-models/$name.part" "$DL/omaface-models/$name"
		fi
	done < "$DL/omaface/models/SHA256SUMS"
	( cd "$DL/omaface-models" && sha256sum -c --quiet SHA256SUMS )

	cp -a "$DL/omaface" "$WORK/omaface-src"
	cp -a "$DL/omaface-models" "$WORK/omaface-models"
	OMAFACE_PATCH="$REPO_ROOT/rootfs/omarchy-overlay/usr/local/share/tw220/patches/omaface-tw220-mplane.patch"
	cp "$OMAFACE_PATCH" "$WORK/omaface-tw220-mplane.patch"
	sed -i 's/\r$//' "$WORK/omaface-tw220-mplane.patch"
	patch -d "$WORK/omaface-src" -p1 < "$WORK/omaface-tw220-mplane.patch"

	mkdir -p "$WORK/omaface-stage"
	arch-chroot "$CHROOT" /bin/bash -euo pipefail <<'CHROOT_EOF'
SRC=/var/cache/tw220-pkgbuild/omaface-src
MODELS=/var/cache/tw220-pkgbuild/omaface-models
STAGE=/var/cache/tw220-pkgbuild/omaface-stage

make -C "$SRC/engine" PREFIX=/usr clean all
bash "$SRC/system/install-files.sh" "$SRC" "$SRC/engine" "$MODELS" "$STAGE" /usr /usr/lib/systemd/system /usr/lib/tmpfiles.d
install -Dm0644 "$SRC/LICENSE" "$STAGE/usr/share/licenses/omaface-tw220/LICENSE"
install -Dm0644 "$SRC/NOTICE" "$STAGE/usr/share/licenses/omaface-tw220/NOTICE"
install -Dm0644 "$SRC/models/SOURCES" "$STAGE/usr/share/licenses/omaface-tw220/MODELS"

# Ship patched engine sources + OpenCV rebuild hook so Arch OpenCV soname upgrades
# rebuild omaface-engine automatically with the TW220 MPLANE patch intact even
# before a new omaface-tw220 package is published.
install -d -m0755 "$STAGE/usr/share/omaface/src/engine" "$STAGE/usr/share/libalpm/hooks"
install -m0644 "$SRC/engine/omaface-engine.cpp" "$SRC/engine/omaface-pam.c" "$SRC/engine/Makefile" \
	"$STAGE/usr/share/omaface/src/engine/"
cat > "$STAGE/usr/lib/omaface/rebuild" <<'REBUILD'
#!/bin/bash
SRC=/usr/share/omaface/src/engine
LIB=/usr/lib/omaface

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cp -a "$SRC/." "$tmp/"
if ! make -C "$tmp" PREFIX=/usr -s omaface-engine >"$tmp/build.log" 2>&1; then
  install -m0644 "$tmp/build.log" /var/log/omaface-rebuild.log
  echo "omaface: engine rebuild failed (see /var/log/omaface-rebuild.log); passwords still work everywhere."
  exit 0
fi
if ! OPENCV_LOG_LEVEL=ERROR "$tmp/omaface-engine" selftest >/dev/null 2>&1; then
  echo "omaface: rebuilt engine failed its self-test; kept the previous one. Passwords still work."
  exit 0
fi
install -m0755 -o root -g root "$tmp/omaface-engine" "$LIB/omaface-engine.new"
mv -f "$LIB/omaface-engine.new" "$LIB/omaface-engine"
rm -f /var/log/omaface-rebuild.log
echo "omaface: engine rebuilt for opencv $(pacman -Q opencv 2>/dev/null | cut -d' ' -f2)"
REBUILD
chmod 0755 "$STAGE/usr/lib/omaface/rebuild"

cat > "$STAGE/usr/share/libalpm/hooks/90-omaface-opencv.hook" <<'HOOK'
[Trigger]
Operation = Install
Operation = Upgrade
Type = Package
Target = opencv

[Action]
Description = Rebuilding TW220 omaFace engine against the new OpenCV...
When = PostTransaction
Exec = /usr/lib/omaface/rebuild
HOOK
CHROOT_EOF

	OMAFACE_INSTALL="$WORK/omaface-tw220.install"
	cat > "$OMAFACE_INSTALL" <<'EOF'
post_install() {
  for pamf in /etc/pam.d/*; do
    [ -f "$pamf" ] && grep -q '/usr/local/lib/omaface/omaface-pam' "$pamf" 2>/dev/null \
      && sed -i 's|/usr/local/lib/omaface/omaface-pam|/usr/lib/omaface/omaface-pam|g' "$pamf" || true
  done
  systemctl enable omaface.socket >/dev/null 2>&1 || true
  if [ -d /run/systemd/system ]; then
    systemctl daemon-reload >/dev/null 2>&1 || true
    systemctl start omaface.socket >/dev/null 2>&1 || true
  fi
  cat <<'MSG'
==> omaface-tw220 installed. Run `omaface setup` and `omaface enroll` as your user if not yet configured.
MSG
}

post_upgrade() {
  for pamf in /etc/pam.d/*; do
    [ -f "$pamf" ] && grep -q '/usr/local/lib/omaface/omaface-pam' "$pamf" 2>/dev/null \
      && sed -i 's|/usr/local/lib/omaface/omaface-pam|/usr/lib/omaface/omaface-pam|g' "$pamf" || true
  done
  /usr/lib/omaface/migrate-config || true
  if [ -d /run/systemd/system ]; then
    systemctl daemon-reload >/dev/null 2>&1 || true
    systemctl try-restart omaface.socket >/dev/null 2>&1 || true
  fi
  if grep -q omaface-pam /etc/pam.d/sudo 2>/dev/null; then
    echo "==> omaface-tw220 updated. Rebuild the shell plugin as your user if needed: omaface sync"
  fi
}

pre_remove() {
  /usr/lib/omaface/teardown --keep-data >/dev/null 2>&1 || true
}
EOF

	python3 "$HERE/make-arch-pkg.py" \
		--root "$WORK/omaface-stage" \
		--out-dir "$OUT_DIR" \
		--pkgname omaface-tw220 \
		--pkgbase omaface-tw220 \
		--pkgver "$OMAFACE_TW220_PKGVER" \
		--pkgrel "$OMAFACE_TW220_PKGREL" \
		--pkgdesc "Face unlock for Omarchy patched for TW220 ov9234 multi-planar IR camera" \
		--url "https://github.com/L0adn9/omaface" \
		--arch aarch64 \
		--packager "$PACKAGER" \
		--license MIT \
		--license Apache-2.0 \
		--depend opencv \
		--depend pam \
		--depend polkit \
		--depend systemd \
		--depend systemd-libs \
		--depend python \
		--depend jq \
		--depend glibc \
		--depend gcc-libs \
		--provides omaface \
		--conflict omaface \
		--install "$OMAFACE_INSTALL" \
		"${gpg_args[@]}"
fi
