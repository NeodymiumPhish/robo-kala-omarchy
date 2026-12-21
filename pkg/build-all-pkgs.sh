#!/usr/bin/env bash
# Build the entire TW220 Arch ARM package suite and local [tw220] pacman repository.
# Usage:
#   sudo pkg/build-all-pkgs.sh <kernel-out-dir> <arm64-chroot-dir> <out-repo-dir>
# Env:
#   GPG_KEY (optional GPG fingerprint for signing packages & repo DB)
#   PACKAGER (optional packager string)
#   SKIP_USERSPACE=1 (only rebuild linux-tw220 + tw220-support + tw220-keyring)
set -euo pipefail

[ "$(id -u)" = 0 ] || { echo "run as root" >&2; exit 1; }

KOUT=${1:?usage: $0 <kernel-out-dir> <arm64-chroot-dir> <out-repo-dir>}
CHROOT=${2:?usage: $0 <kernel-out-dir> <arm64-chroot-dir> <out-repo-dir>}
OUT_DIR=${3:?usage: $0 <kernel-out-dir> <arm64-chroot-dir> <out-repo-dir>}

HERE=$(cd "$(dirname "$0")" && pwd)
mkdir -p "$OUT_DIR"

echo "==> [1/4] Building linux-tw220"
bash "$HERE/build-linux-tw220.sh" "$KOUT" "$OUT_DIR"

echo "==> [2/4] Building tw220-support & tw220-keyring"
bash "$HERE/build-tw220-support.sh" "$OUT_DIR"
bash "$HERE/build-tw220-keyring.sh" "$OUT_DIR"

if [ "${SKIP_USERSPACE:-0}" != 1 ]; then
	echo "==> [3/4] Building native aarch64 userspace packages"
	bash "$HERE/build-userspace-pkgs.sh" "$CHROOT" "$OUT_DIR"
fi

echo "==> [4/4] Building [tw220] repository database"
repo_args=(--name tw220 --chroot "$CHROOT")
[ -n "${GPG_KEY:-}" ] && repo_args+=(--gpg-key "$GPG_KEY")
bash "$HERE/build-repo.sh" "$OUT_DIR" "${repo_args[@]}"
