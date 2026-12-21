#!/usr/bin/env bash
# Generate (and optionally GPG-sign) the [tw220] pacman repository database from a directory
# of .pkg.tar.zst packages. Produces flat copies (tw220.db, tw220.files, and .sig) suitable
# for static hosting on GitHub Releases (which does not support symlinks).
#
# Uses Arch alpm/vercmp version ordering so only the highest version of each package is
# indexed in tw220.db (preventing lexicographical globs like 7.4.0 vs 7.4rc7 or 7.4.9 vs
# 7.4.10 from indexing an older package over a newer one).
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

# Select the single highest Arch version per pkgname for repo-add, and optionally prune
# older versions beyond $PRUNE_KEEP (sorted by true Arch vercmp, never ASCII/mtime).
mapfile -t LATEST_PKGS < <(python3 - "$REPO_DIR" "$PRUNE_KEEP" <<'PY'
import functools, re, sys
from pathlib import Path

repo = Path(sys.argv[1])
keep = int(sys.argv[2])
pat = re.compile(r"^(.+)-([^-]+)-([^-]+)-(aarch64|any)\.pkg\.tar\.zst$")

def rpmvercmp(a: str, b: str) -> int:
    """Arch libalpm rpmvercmp implementation."""
    if a == b:
        return 0
    ia = ib = 0
    la, lb = len(a), len(b)
    while ia < la and ib < lb:
        while ia < la and not a[ia].isalnum():
            ia += 1
        while ib < lb and not b[ib].isalnum():
            ib += 1
        if ia >= la or ib >= lb:
            break
        # Check separator count if different
        isnum = a[ia].isdigit()
        if isnum:
            ja = ia
            while ja < la and a[ja].isdigit():
                ja += 1
            jb = ib
            while jb < lb and b[jb].isdigit():
                jb += 1
            if jb == ib:
                return 1  # numeric segment beats alpha segment
            sa = a[ia:ja].lstrip("0") or "0"
            sb = b[ib:jb].lstrip("0") or "0"
            if len(sa) != len(sb):
                return 1 if len(sa) > len(sb) else -1
            if sa != sb:
                return 1 if sa > sb else -1
        else:
            ja = ia
            while ja < la and a[ja].isalpha():
                ja += 1
            jb = ib
            while jb < lb and b[jb].isalpha():
                jb += 1
            if jb == ib:
                return -1  # alpha segment loses to numeric segment
            sa, sb = a[ia:ja], b[ib:jb]
            if sa != sb:
                return 1 if sa > sb else -1
        ia, ib = ja, jb
    if ia >= la and ib >= lb:
        return 0
    # Remaining characters: Arch treats trailing alpha (e.g. rc1) as LESS than no suffix,
    # whereas trailing non-alpha/numeric (e.g. .1) is GREATER.
    if ia < la:
        return -1 if a[ia].isalpha() else 1
    return 1 if b[ib].isalpha() else -1

def split_evr(ver: str) -> tuple[int, str, str]:
    epoch = 0
    if ":" in ver:
        ep, ver = ver.split(":", 1)
        epoch = int(ep)
    if "-" in ver:
        pkgver, pkgrel = ver.rsplit("-", 1)
    else:
        pkgver, pkgrel = ver, ""
    return epoch, pkgver, pkgrel

def vercmp(a: str, b: str) -> int:
    ea, va, ra = split_evr(a)
    eb, vb, rb = split_evr(b)
    if ea != eb:
        return 1 if ea > eb else -1
    rc = rpmvercmp(va, vb)
    if rc != 0:
        return rc
    if ra and rb:
        return rpmvercmp(ra, rb)
    return 0

groups: dict[str, list[tuple[str, Path]]] = {}
for p in repo.glob("*.pkg.tar.zst"):
    m = pat.match(p.name)
    if not m:
        continue
    pkgname, pkgver, pkgrel = m.group(1), m.group(2), m.group(3)
    groups.setdefault(pkgname, []).append((f"{pkgver}-{pkgrel}", p))

def cmp_item(x: tuple[str, Path], y: tuple[str, Path]) -> int:
    c = vercmp(x[0], y[0])
    if c != 0:
        return c
    return 1 if x[1].name > y[1].name else (-1 if x[1].name < y[1].name else 0)

selected: list[Path] = []
for pkgname in sorted(groups):
    items = sorted(groups[pkgname], key=functools.cmp_to_key(cmp_item), reverse=True)
    selected.append(items[0][1])
    if keep > 0:
        for _, stale in items[keep:]:
            print(f"pruning old package: {stale.name}", file=sys.stderr)
            stale.unlink(missing_ok=True)
            Path(str(stale) + ".sig").unlink(missing_ok=True)

for p in selected:
    print(p)
PY
)

(( ${#LATEST_PKGS[@]} > 0 )) || { echo "ERROR: no .pkg.tar.zst files in $REPO_DIR" >&2; exit 1; }

shopt -s nullglob
ALL_PKGS=("$REPO_DIR"/*.pkg.tar.zst)

# Sign any unsigned packages if GPG_KEY is provided
if [ -n "$GPG_KEY" ]; then
	for p in "${ALL_PKGS[@]}"; do
		if [ ! -f "$p.sig" ] || [ "$p" -nt "$p.sig" ]; then
			rm -f "$p.sig"
			gpg --batch --yes --detach-sign --use-agent --no-armor -u "$GPG_KEY" -o "$p.sig" "$p"
		fi
	done
fi

# Remove stale DB files so removed/pruned/older packages never linger
rm -f "$REPO_DIR/$REPO_NAME".{db,files}*

run_repo_add() {
	if command -v repo-add >/dev/null 2>&1; then
		repo-add "$REPO_DIR/$REPO_NAME.db.tar.gz" "${LATEST_PKGS[@]}"
	elif [ -n "$CHROOT" ] && [ -d "$CHROOT" ]; then
		local tmp_rel="/var/cache/tw220-repoadd"
		local tmp_abs="$CHROOT$tmp_rel"
		rm -rf "$tmp_abs"
		mkdir -p "$tmp_abs"
		local p
		local chroot_pkgs=()
		for p in "${LATEST_PKGS[@]}"; do
			cp -a "$p" "$tmp_abs/"
			[ -f "$p.sig" ] && cp -a "$p.sig" "$tmp_abs/"
			chroot_pkgs+=("$tmp_rel/$(basename "$p")")
		done
		arch-chroot "$CHROOT" repo-add "$tmp_rel/$REPO_NAME.db.tar.gz" "${chroot_pkgs[@]}"
		cp -L "$tmp_abs/$REPO_NAME.db.tar.gz" "$REPO_DIR/$REPO_NAME.db.tar.gz"
		cp -L "$tmp_abs/$REPO_NAME.files.tar.gz" "$REPO_DIR/$REPO_NAME.files.tar.gz"
		rm -rf "$tmp_abs"
	elif command -v docker >/dev/null 2>&1; then
		local p
		local docker_pkgs=()
		for p in "${LATEST_PKGS[@]}"; do
			docker_pkgs+=("/repo/$(basename "$p")")
		done
		docker run --rm -v "$REPO_DIR:/repo" archlinux:latest \
			repo-add "/repo/$REPO_NAME.db.tar.gz" "${docker_pkgs[@]}"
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

echo "==> Repository $REPO_NAME ready in $REPO_DIR (indexed ${#LATEST_PKGS[@]} latest packages):"
ls -lh "$REPO_DIR"
