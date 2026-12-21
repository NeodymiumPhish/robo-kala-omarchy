#!/usr/bin/env bash
# Package the [tw220] repository GPG keyring (pkg/tw220-keyring/tw220.gpg + tw220-trusted)
# into tw220-keyring-*.pkg.tar.zst.
# Usage: pkg/build-tw220-keyring.sh <out-repo-dir>
set -euo pipefail

OUT_DIR=${1:?usage: $0 <out-repo-dir>}
HERE=$(cd "$(dirname "$0")" && pwd)
REPO_ROOT=$(cd "$HERE/.." && pwd)

# shellcheck disable=SC1091
source "$REPO_ROOT/kernel/VERSION"

KEY_DIR="$HERE/tw220-keyring"
if [ ! -s "$KEY_DIR/tw220.gpg" ] || [ ! -s "$KEY_DIR/tw220-trusted" ]; then
	echo "NOTE: $KEY_DIR/tw220.gpg not initialized yet (run pkg/init-repo-key.sh to generate a repo signing key); skipping tw220-keyring." >&2
	exit 0
fi

PKGVER=${TW220_KEYRING_PKGVER:?TW220_KEYRING_PKGVER unset}
PKGREL=${TW220_KEYRING_PKGREL:-1}
PACKAGER=${PACKAGER:-"TW220 Omarchy Maintainer <tw220@localhost>"}
GPG_KEY=${GPG_KEY:-}

STAGE=$(mktemp -d)
trap 'rm -rf "$STAGE"' EXIT

install -Dm644 "$KEY_DIR/tw220.gpg" "$STAGE/usr/share/pacman/keyrings/tw220.gpg"
install -Dm644 "$KEY_DIR/tw220-trusted" "$STAGE/usr/share/pacman/keyrings/tw220-trusted"
[ -f "$KEY_DIR/tw220-revoked" ] && install -Dm644 "$KEY_DIR/tw220-revoked" "$STAGE/usr/share/pacman/keyrings/tw220-revoked"

INSTALL_SCRIPT="$STAGE/../tw220-keyring.install"
cat > "$INSTALL_SCRIPT" <<'EOF'
post_install() {
  if [ -x /usr/bin/pacman-key ]; then
    pacman-key --populate tw220 >/dev/null 2>&1 || true
  fi
}

post_upgrade() {
  post_install
}
EOF

gpg_args=()
[ -n "$GPG_KEY" ] && gpg_args+=(--gpg-key "$GPG_KEY")

python3 "$HERE/make-arch-pkg.py" \
	--root "$STAGE" \
	--out-dir "$OUT_DIR" \
	--pkgname tw220-keyring \
	--pkgbase tw220-keyring \
	--pkgver "$PKGVER" \
	--pkgrel "$PKGREL" \
	--pkgdesc "PGP keyring for the TW220 Omarchy pacman repository" \
	--url "https://github.com/${TW220_REPO_OWNER}/${TW220_REPO_NAME}" \
	--arch any \
	--packager "$PACKAGER" \
	--license MIT \
	--install "$INSTALL_SCRIPT" \
	"${gpg_args[@]}"
