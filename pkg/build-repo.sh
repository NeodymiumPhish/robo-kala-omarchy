#!/usr/bin/env bash
# Generate (and optionally GPG-sign) the [tw220] pacman repository database from a directory
# of .pkg.tar.zst packages. Produces flat copies (tw220.db, tw220.files, and .sig) suitable
# for static hosting on GitHub Releases (which does not support symlinks).
#
# Usage:
#   pkg/build-repo.sh <repo-dir> [--name tw220] [--chroot <arm64-chroot>] [--gpg-key <fpr>] [--prune <keep-n>]
set -euo pipefail

REPO_DIR=${1:?usage: $0 <repo-dir> [--name tw220] [--chroot <dir>] [--gpg-key <fpr>] [--prune <n>]}
shift

REPO_NAME="tw220"
CHROOT=""
GPG_KEY="${GPG_KEY:-}"
PRUNE_KEEP=0

while (($#)); do
	case "$1" in
	--name)    REPO_NAME=${2:?}; shift ;;
	--chroot)  CHROOT=${2:?}; shift ;;
	--gpg-key) GPG_KEY=${2:?}; shift ;;
	--prune)   PRUNE_KEEP=${2:?}; shift ;;
	*) echo "unknown option: $1" >&2; exit 2 ;;
	esac
	shift
done

REPO_DIR=$(cd "$REPO_DIR" && pwd)

# Optional pruning: keep only the newest $PRUNE_KEEP versions per pkgname
if (( PRUNE_KEEP > 0 )); then
	python3 - "$REPO_DIR" "$PRUNE_KEEP" <<'PY'
import re, sys
from pathlib import Path

repo = Path(sys.argv[1])
keep = int(sys.argv[2])
pat = re.compile(r"^(.+)-([^-]+)-([^-]+)-(aarch64|any)\.pkg\.tar\.zst$")

groups: dict[str, list[Path]] = {}
for p in repo.glob("*.pkg.tar.zst"):
    m = pat.match(p.name)
    if not m:
        continue
    groups.setdefault(m.group(1), []).append(p)

for pkgname, files in groups.items():
    files.sort(key=lambda p: (p.stat().st_mtime, p.name), reverse=True)
    for stale in files[keep:]:
        print(f"pruning old package: {stale.name}")
        stale.unlink(missing_ok=True)
        Path(str(stale) + ".sig").unlink(missing_ok=True)
PY
fi

shopt -s nullglob
PKGS=("$REPO_DIR"/*.pkg.tar.zst)
(( ${#PKGS[@]} > 0 )) || { echo "ERROR: no .pkg.tar.zst files in $REPO_DIR" >&2; exit 1; }

# Sign any unsigned packages if GPG_KEY is provided
if [ -n "$GPG_KEY" ]; then
	for p in "${PKGS[@]}"; do
		if [ ! -f "$p.sig" ] || [ "$p" -nt "$p.sig" ]; then
			rm -f "$p.sig"
			gpg --batch --yes --detach-sign --use-agent --no-armor -u "$GPG_KEY" -o "$p.sig" "$p"
		fi
	done
fi

# Remove stale DB files so removed/pruned packages never linger
rm -f "$REPO_DIR/$REPO_NAME".{db,files}*

run_repo_add() {
	if command -v repo-add >/dev/null 2>&1; then
		repo-add "$REPO_DIR/$REPO_NAME.db.tar.gz" "${PKGS[@]}"
	elif [ -n "$CHROOT" ] && [ -d "$CHROOT" ]; then
		local tmp_rel="/var/cache/tw220-repoadd"
		local tmp_abs="$CHROOT$tmp_rel"
		rm -rf "$tmp_abs"
		mkdir -p "$tmp_abs"
		cp -a "$REPO_DIR"/*.pkg.tar.zst "$tmp_abs/"
		cp -a "$REPO_DIR"/*.pkg.tar.zst.sig "$tmp_abs/" 2>/dev/null || true
		arch-chroot "$CHROOT" bash -euo pipefail -c "repo-add '$tmp_rel/$REPO_NAME.db.tar.gz' '$tmp_rel'/*.pkg.tar.zst"
		cp -L "$tmp_abs/$REPO_NAME.db.tar.gz" "$REPO_DIR/$REPO_NAME.db.tar.gz"
		cp -L "$tmp_abs/$REPO_NAME.files.tar.gz" "$REPO_DIR/$REPO_NAME.files.tar.gz"
		rm -rf "$tmp_abs"
	elif command -v docker >/dev/null 2>&1; then
		docker run --rm -v "$REPO_DIR:/repo" archlinux:latest \
			bash -euo pipefail -c "repo-add /repo/$REPO_NAME.db.tar.gz /repo/*.pkg.tar.zst"
	else
		echo "ERROR: repo-add not found (pass --chroot <arm64-chroot> or run with docker/Arch)" >&2
		exit 1
	fi
}

run_repo_add

# Replace symlinks with flat copies so GitHub Releases serves tw220.db and tw220.files directly
rm -f "$REPO_DIR/$REPO_NAME.db" "$REPO_DIR/$REPO_NAME.files"
cp "$REPO_DIR/$REPO_NAME.db.tar.gz" "$REPO_DIR/$REPO_NAME.db"
cp "$REPO_DIR/$REPO_NAME.files.tar.gz" "$REPO_DIR/$REPO_NAME.files"

if [ -n "$GPG_KEY" ]; then
	for f in "$REPO_NAME.db.tar.gz" "$REPO_NAME.files.tar.gz"; do
		gpg --batch --yes --detach-sign --use-agent --no-armor -u "$GPG_KEY" -o "$REPO_DIR/$f.sig" "$REPO_DIR/$f"
	done
	cp "$REPO_DIR/$REPO_NAME.db.tar.gz.sig" "$REPO_DIR/$REPO_NAME.db.sig"
	cp "$REPO_DIR/$REPO_NAME.files.tar.gz.sig" "$REPO_DIR/$REPO_NAME.files.sig"
fi

echo "==> Repository $REPO_NAME ready in $REPO_DIR:"
ls -lh "$REPO_DIR"
